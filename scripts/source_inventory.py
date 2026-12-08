"""List working sources in this checkout or verify an unchanged source export."""

from contextlib import contextmanager
import hashlib
import json
import os
from pathlib import Path
import re
import stat
import subprocess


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


def _has_project_checkout(root):
    # An export can sit inside an unrelated repository. A checkout (including a
    # worktree) has its own .git marker, although the marker alone is not proof.
    try:
        (root / ".git").lstat()
    except FileNotFoundError:
        return False
    top = os.fsdecode(_git(root, "rev-parse", "--show-toplevel").removesuffix(b"\n"))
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


@contextmanager
def _open_export_file(root, parts):
    # Open each component without following symlinks. Nonblocking avoids waiting
    # on a FIFO masquerading as a source file before checking its type.
    directory_flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
    directory = os.open(root, directory_flags)
    try:
        for part in parts[:-1]:
            child = os.open(part, directory_flags, dir_fd=directory)
            os.close(directory)
            directory = child
        descriptor = os.open(
            parts[-1], os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=directory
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


def _verify_manifest(root, record):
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
        paths[name] = parts
    if list(paths) != sorted(paths):
        raise _manifest_error("files must be sorted by path")

    for entry in files:
        name = entry["path"]
        try:
            with _open_export_file(root, paths[name]) as (source, info):
                if bool(info.st_mode & stat.S_IXUSR) != (entry["mode"] == "100755"):
                    raise _manifest_error(f"executable mode mismatch for {name!r}")
                if info.st_size != entry["size"]:
                    raise _manifest_error(f"byte size mismatch for {name!r}")
                if hashlib.file_digest(source, "sha256").hexdigest() != entry["sha256"]:
                    raise _manifest_error(f"SHA-256 mismatch for {name!r}")
        except OSError as error:
            raise _manifest_error(
                f"cannot read {name!r} as a regular file without symlinks: {error}"
            ) from error
    return list(paths)


def source_files(root):
    """Return tracked working paths or verified manifest paths, never a directory walk."""
    if _has_project_checkout(root):
        files = _git(root, "ls-files", "-z").decode("utf-8").split("\0")[:-1]
        if not files:
            raise SourceInventoryError("Git index has no tracked source files")
        origin = "Git index"
    else:
        record, _ = _read_manifest(root)
        files = _verify_manifest(root, record)
        origin = f"verified {MANIFEST}"
    print(f"Source inventory ({origin}): {len(files)} files", flush=True)
    return files


def source_provenance(root):
    """Record what the runner can establish without requiring an unchanged export."""
    if _has_project_checkout(root):
        return {
            "sourceRevision": _git(root, "rev-parse", "HEAD").decode().strip(),
            "sourceTree": _git(root, "rev-parse", "HEAD^{tree}").decode().strip(),
            "sourceDirty": bool(_git(root, "status", "--porcelain")),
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
        _verify_manifest(root, record)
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
