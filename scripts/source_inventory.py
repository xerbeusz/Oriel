"""List working sources in this checkout or verify an unchanged source export."""

from contextlib import contextmanager
import errno
import hashlib
import json
import os
from pathlib import Path
import re
import selectors
import shutil
import signal
import stat
import subprocess
import tempfile
import time


GIT_IDENTITY_SECONDS = 30
MANIFEST = "SOURCE-MANIFEST.json"
GIT_ID = re.compile(r"[0-9a-f]{40}")
SHA256 = re.compile(r"[0-9a-f]{64}")


class SourceInventoryError(RuntimeError):
    """Source inventory or identity could not be established."""


def _git(root, *args):
    try:
        return subprocess.run(
            ["git", *args], cwd=root, capture_output=True, check=True
        ).stdout
    except subprocess.CalledProcessError as error:
        reason = os.fsdecode(error.stderr).strip() or f"exit {error.returncode}"
    except OSError as error:
        reason = str(error)
    raise SourceInventoryError(f"Git {' '.join(args)} failed for the project checkout: {reason}")


def _identity_git(root, *args, check_stop):
    # Only status needs arbitrary-length output. Keep its first byte for the
    # dirty flag and drain the rest, still requiring a successful Git exit.
    status = args[0] == "status"
    output = bytearray()
    errors = bytearray()
    deadline = time.monotonic() + GIT_IDENTITY_SECONDS
    check_stop()
    try:
        proc = subprocess.Popen(
            ["git", *args], cwd=root, env=dict(os.environ, GIT_OPTIONAL_LOCKS="0"),
            stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            start_new_session=True,
        )
    except OSError as error:
        raise SourceInventoryError(f"Git {' '.join(args)} failed for the project checkout: {error}") from error
    try:
        with selectors.DefaultSelector() as selector:
            selector.register(proc.stdout, selectors.EVENT_READ)
            selector.register(proc.stderr, selectors.EVENT_READ)
            while selector.get_map() or proc.poll() is None:
                check_stop()
                if time.monotonic() >= deadline:
                    raise SourceInventoryError(f"Git {' '.join(args)} exceeded the provenance deadline")
                for key, _ in selector.select(.1):
                    block = os.read(key.fd, 65536)
                    if not block:
                        selector.unregister(key.fileobj)
                    elif key.fileobj is proc.stderr:
                        errors.extend(block[:4096 - len(errors)])
                    elif status:
                        output.extend(block[:1 - len(output)])
                    elif len(output) + len(block) > 65536:
                        raise SourceInventoryError(f"Git {' '.join(args)} returned oversized identity data")
                    else:
                        output.extend(block)
        if proc.returncode:
            detail = os.fsdecode(bytes(errors)).strip() or f"exit {proc.returncode}"
            raise SourceInventoryError(f"Git {' '.join(args)} failed for the project checkout: {detail}")
        return bytes(output)
    finally:
        # Reap the owned Git group even when a descendant holds a pipe open.
        # The parent hasn't been reaped while any registered pipe is open.
        if proc.returncode is None:
            try:
                os.killpg(proc.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            proc.wait(timeout=5)
        proc.stdout.close()
        proc.stderr.close()


def _has_project_checkout(root, git=_git):
    # An export can sit inside an unrelated repository. A checkout (including a
    # worktree) has its own .git marker, although the marker alone is not proof.
    try:
        (root / ".git").lstat()
    except FileNotFoundError:
        return False
    top = os.fsdecode(git(root, "rev-parse", "--show-toplevel").removesuffix(b"\n"))
    return Path(top).resolve() == root.resolve()


def _manifest_error(reason):
    return SourceInventoryError(f"{MANIFEST} cannot verify unchanged archived source: {reason}")


def _unique_keys(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError(f"duplicate JSON key {key!r}")
        result[key] = value
    return result


def _open_exact(directory, name, flags):
    descriptor = os.open(name, flags, dir_fd=directory)
    try:
        # A case-insensitive lookup can open an entry with a different spelling.
        # Check the immediate directory used for that lookup and the opened inode.
        if name not in os.listdir(directory):
            raise FileNotFoundError(errno.ENOENT, "no entry with exact spelling", name)
        current = os.stat(name, dir_fd=directory, follow_symlinks=False)
        if not os.path.samestat(current, os.fstat(descriptor)):
            raise OSError(f"entry changed during lookup: {name!r}")
    except BaseException:
        os.close(descriptor)
        raise
    return descriptor


@contextmanager
def _open_export_file(root, parts):
    # Open each component without following symlinks. Nonblocking avoids waiting
    # on a FIFO masquerading as a source file before checking its type.
    directory_flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
    directory = os.open(root, directory_flags)
    try:
        for part in parts[:-1]:
            child = _open_exact(directory, part, directory_flags)
            os.close(directory)
            directory = child
        descriptor = _open_exact(
            directory, parts[-1], os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK
        )
    finally:
        os.close(directory)
    try:
        info = os.fstat(descriptor)
        if not stat.S_ISREG(info.st_mode):
            raise OSError("expected a regular file without symlinks")
        os.set_blocking(descriptor, True)
        with os.fdopen(descriptor, "rb", closefd=False) as source:
            yield source, info
    finally:
        os.close(descriptor)


def _read_manifest(root):
    try:
        with _open_export_file(root, [MANIFEST]) as (source, _):
            data = source.read()
    except FileNotFoundError as error:
        raise _manifest_error(
            "manifest is missing. Use the original source archive or a Git checkout."
        ) from error
    except OSError as error:
        raise _manifest_error(f"cannot read the manifest: {error}") from error
    try:
        record = json.loads(data.decode("utf-8"), object_pairs_hook=_unique_keys)
    except (ValueError, RecursionError) as error:
        raise _manifest_error(f"invalid JSON: {error}") from error
    return record, hashlib.sha256(data).hexdigest()


def _valid_hex(value, pattern):
    return isinstance(value, str) and pattern.fullmatch(value) is not None


def _source_path(name):
    if not isinstance(name, str) or any(
        char in "\\:" or ord(char) < 32 or ord(char) == 127 or 0xD800 <= ord(char) <= 0xDFFF
        for char in name
    ):
        raise _manifest_error(f"unsafe path {name!r}")
    parts = name.split("/")
    if any(part.casefold() in {"", ".", "..", ".git"} for part in parts):
        raise _manifest_error(f"unsafe path {name!r}")
    if name.casefold() == MANIFEST.casefold():
        raise _manifest_error("the manifest cannot list itself")
    return parts


def _manifest_paths(record):
    if not isinstance(record, dict) or set(record) != {"schema_version", "commit", "tree", "files"}:
        raise _manifest_error("expected exactly schema_version, commit, tree and files")
    if type(record["schema_version"]) is not int or record["schema_version"] != 1:
        raise _manifest_error("expected integer schema_version 1")
    if not all(_valid_hex(record[field], GIT_ID) for field in ("commit", "tree")):
        raise _manifest_error("expected full lowercase commit and tree IDs")
    files = record["files"]
    if not isinstance(files, list) or not files:
        raise _manifest_error("expected a nonempty files list")

    paths = {}
    for entry in files:
        if not isinstance(entry, dict) or set(entry) != {"path", "mode", "size", "sha256"}:
            raise _manifest_error("each file must have exactly path, mode, size and sha256")
        name = entry["path"]
        parts = _source_path(name)
        if name in paths:
            raise _manifest_error(f"duplicate path {name!r}")
        if entry["mode"] not in ("100644", "100755"):
            raise _manifest_error(f"invalid Git mode for {name!r}")
        if type(entry["size"]) is not int or entry["size"] < 0:
            raise _manifest_error(f"invalid size for {name!r}")
        if not _valid_hex(entry["sha256"], SHA256):
            raise _manifest_error(f"invalid SHA-256 for {name!r}")
        paths[name] = parts, entry
    if list(paths) != sorted(paths):
        raise _manifest_error("files must be sorted by path")
    return paths


def _verify_files(root, paths, destination=None):
    for name, (parts, entry) in paths.items():
        try:
            with _open_export_file(root, parts) as (source, info):
                if bool(info.st_mode & stat.S_IXUSR) != (entry["mode"] == "100755"):
                    raise _manifest_error(f"executable mode mismatch for {name!r}")
                if info.st_size != entry["size"]:
                    raise _manifest_error(f"byte size mismatch for {name!r}")
                if destination is None:
                    checksum = hashlib.file_digest(source, "sha256").hexdigest()
                else:
                    checksum = _copy_regular_file(source, info, entry, destination / name)
                if checksum != entry["sha256"]:
                    raise _manifest_error(f"SHA-256 mismatch for {name!r}")
        except OSError as error:
            raise _manifest_error(
                f"cannot read {name!r} as a regular file without symlinks: {error}"
            ) from error


def _copy_regular_file(source, info, entry, target):
    target.parent.mkdir(parents=True, exist_ok=True)
    checksum = hashlib.sha256()
    expected_size = entry["size"]
    copied_size = 0
    with target.open("xb") as copy:
        for chunk in iter(lambda: source.read(1024 * 1024), b""):
            copied_size += len(chunk)
            if copied_size > expected_size:
                raise _manifest_error(f"byte size mismatch for {entry['path']!r} while copying")
            copy.write(chunk)
            checksum.update(chunk)
        if copied_size != expected_size:
            raise _manifest_error(f"byte size mismatch for {entry['path']!r} while copying")
        # Keep Unix read/write/execute permissions from this opened source.
        os.fchmod(copy.fileno(), info.st_mode & 0o777)
    return checksum.hexdigest()


def _require_paths(paths, required):
    missing = [name for name in required if name not in paths]
    if missing:
        raise SourceInventoryError(f"Source inventory is missing required files: {', '.join(missing)}")


def _git_source_files(root):
    files = _git(root, "ls-files", "-z").decode("utf-8").split("\0")[:-1]
    if not files:
        raise SourceInventoryError("Git index has no tracked source files")
    print(f"Source inventory (Git index): {len(files)} files", flush=True)
    return files


def _export_source_files(root, destination=None, required=()):
    record, _ = _read_manifest(root)
    paths = _manifest_paths(record)
    _require_paths(paths, required)
    _verify_files(root, paths)
    if destination is not None:
        # Verify the same manifest against the bytes read for the copy. Publish
        # the derived tree only after all of its staged files have matched.
        with tempfile.TemporaryDirectory(prefix=".source-copy-", dir=destination.parent) as temp:
            staged = Path(temp) / "source"
            _verify_files(root, paths, destination=staged)
            staged.replace(destination)
    print(f"Source inventory (verified {MANIFEST}): {len(paths)} files", flush=True)
    return list(paths)


def source_files(root):
    """Return tracked working paths or verified manifest paths, never a directory walk."""
    if _has_project_checkout(root):
        return _git_source_files(root)
    return _export_source_files(root)


def copy_source_files(root, destination, *, required):
    """Copy tracked working files or an unchanged archive into an empty tree."""
    if not _has_project_checkout(root):
        _export_source_files(root, destination, required)
        return

    files = _git_source_files(root)
    _require_paths(files, required)
    for name in files:
        if name == MANIFEST:
            continue
        relative = Path(name)
        if relative.is_absolute() or ".." in relative.parts:
            raise SourceInventoryError("Invalid source path in Git index")
        source, target = root / relative, destination / relative
        if not source.is_file() and not source.is_symlink():
            continue
        target.parent.mkdir(parents=True, exist_ok=True)
        if source.is_symlink():
            target.symlink_to(os.readlink(source))
        else:
            shutil.copy2(source, target)


def source_provenance(root, check_stop=lambda: None):
    """Record what the runner can establish without requiring an unchanged export."""
    def git(directory, *args):
        return _identity_git(directory, *args, check_stop=check_stop)

    if _has_project_checkout(root, git):
        return {
            "sourceRevision": git(root, "rev-parse", "HEAD").decode().strip(),
            "sourceTree": git(root, "rev-parse", "HEAD^{tree}").decode().strip(),
            "sourceDirty": bool(git(root, "status", "--porcelain")),
        }

    evidence = {"sourceManifestVerified": False, "sourceRevision": "unknown"}
    identities = {}
    try:
        record, evidence["sourceManifestSha256"] = _read_manifest(root)
        if isinstance(record, dict):
            identities = {
                field.title(): record[field]
                for field in ("commit", "tree")
                if _valid_hex(record.get(field), GIT_ID)
            }
        paths = _manifest_paths(record)
        _verify_files(root, paths)
    except SourceInventoryError as error:
        evidence["sourceManifestIntegrityReason"] = str(error)
        evidence.update(
            {f"sourceManifestDeclared{field}": value for field, value in identities.items()}
        )
    else:
        evidence.pop("sourceRevision")
        evidence["sourceManifestVerified"] = True
        evidence.update({f"sourceManifest{field}": value for field, value in identities.items()})
    return evidence
