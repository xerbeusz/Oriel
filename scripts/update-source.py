#!/usr/bin/env python3
"""Update an unchanged Oriel source export in place, keeping its local build tools."""

import argparse
from contextlib import contextmanager
import fcntl
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import time
import urllib.parse
import urllib.request
import zipfile


REPOSITORY = "xerbeusz/Oriel"
BASE_TREES = (
    "ed6a344a9e6a85a2709d21534c690a32430958b5",  # Previous failed macOS package build (ab8afbd0).
    "c47c1979294386211c4c8d4b549a20a15b69a7fd",  # Installed inline Studio and UI feedback update (095dcddf).
    "c75773215fac20f90c00c60837e5c16bcacabf87",  # Delivered bounded process sampling update (6798f8b0).
    "b7c3357727a6c61536a1c07c53d14a224f044f06",  # Delivered in-place update command (923c9660).
    "98d20e9b6a1eac93321bcd2012f038cbad3ac3ec",  # Installed notification and settings update.
    "cb3e0503f263dc202d4868b16e50c40e78af019a",  # Installed authentication and performance update.
    "9180f2091f6d5eaec5713893ea41fbec47ed9304",  # Delivered authentication update.
    "6ea31ed3c916d9f2f6549e51e629c0fc1c5e73fb",  # Previous WASM repair.
)
HEX = re.compile(r"[0-9a-f]{40}")
MANIFEST = "SOURCE-MANIFEST.json"
MAX_FILES, MAX_BYTES = 4096, 128 * 1024**2
RESERVED = {".git", ".build-tools", "target", "dist", "build", "profiles", "user-data",
            "cache", ".oriel-update-backups"}


def require(condition, message):
    if not condition:
        raise ValueError(message)


def source_path(name):
    require(isinstance(name, str) and name and not any(ord(c) < 32 or ord(c) == 127 or
            0xD800 <= ord(c) <= 0xDFFF or c in "\\:" for c in name),
            "Unsafe source path")
    parts = name.split("/")
    require(all(p not in ("", ".", "..") and p.casefold() != ".git" for p in parts),
            f"Unsafe source path: {name!r}")
    require(parts[0].casefold() not in RESERVED and name.casefold() != MANIFEST.casefold(),
            f"Source archive contains a reserved path: {name!r}")
    return parts


def object_hash(kind, data):
    return hashlib.sha1(f"{kind} {len(data)}\0".encode() + data).hexdigest()


def tree_hash(files):
    root = {}
    for name, entry in files.items():
        node = root
        parts = source_path(name)
        for index, part in enumerate(parts):
            require(not any(k != part and k.casefold() == part.casefold() for k in node),
                    f"Case-colliding source path: {name}")
            if index == len(parts) - 1:
                require(part not in node, f"Duplicate source path: {name}")
                require(entry["mode"] in ("100644", "100755") and
                        isinstance(entry["sha"], str) and HEX.fullmatch(entry["sha"]),
                        f"Unsupported Git entry: {name}")
                node[part] = (entry["mode"], entry["sha"])
            else:
                node = node.setdefault(part, {})
                require(isinstance(node, dict), f"Source file is also a directory: {name}")

    def digest(node):
        rows = []
        for name in sorted(node, key=lambda n: n.encode() + (b"/" if isinstance(node[n], dict) else b"")):
            value = node[name]
            mode, sha = ("40000", digest(value)) if isinstance(value, dict) else value
            rows.append(mode.encode() + b" " + name.encode() + b"\0" + bytes.fromhex(sha))
        return object_hash("tree", b"".join(rows))

    return digest(root)


def download(url, target, limit):
    request = urllib.request.Request(url, headers={"User-Agent": "Oriel-source-update"})
    deadline = time.monotonic() + 120
    with urllib.request.urlopen(request, timeout=30) as response, target.open("xb") as output:
        final = urllib.parse.urlsplit(response.url)
        require(final.scheme == "https" and final.hostname in {"api.github.com", "github.com", "codeload.github.com"},
                "Unexpected download destination")
        size = 0
        while chunk := response.read1(128 * 1024):
            size += len(chunk)
            require(time.monotonic() < deadline, "Source download deadline exceeded")
            require(size <= limit, "Download exceeds the source-update size limit")
            output.write(chunk)


def fetch_tree(expected, directory):
    path = directory / (expected + ".json")
    download(f"https://api.github.com/repos/{REPOSITORY}/git/trees/{expected}?recursive=1", path, 2 * 1024**2)
    record = json.loads(path.read_bytes())
    require(isinstance(record, dict) and record.get("sha") == expected and record.get("truncated") is False,
            "Incomplete baseline Git tree")
    rows = record.get("tree", [])
    require(isinstance(rows, list) and 0 < len(rows) <= MAX_FILES, "Invalid baseline inventory")
    files = {}
    for row in rows:
        require(isinstance(row, dict) and row.get("type") in ("tree", "blob"), "Unsupported baseline object")
        if row["type"] == "blob":
            name = row["path"]
            require(name not in files and type(row.get("size")) is int and 0 <= row["size"] <= MAX_BYTES,
                    "Invalid baseline file")
            files[name] = {key: row[key] for key in ("mode", "sha", "size")}
    require(tree_hash(files) == expected, "Baseline inventory does not match the pinned Git tree")
    return files


def unpack(archive, directory, commit, expected):
    prefix, files, seen, total = f"Oriel-{commit}/", {}, set(), 0
    require(archive.stat().st_size <= 32 * 1024**2, "Source ZIP is too large")
    with zipfile.ZipFile(archive) as source:
        require(len(source.infolist()) <= MAX_FILES, "Too many source ZIP entries")
        for item in source.infolist():
            name = item.filename
            require(item.orig_filename == name and name.startswith(prefix) and name not in seen,
                    "Unexpected or duplicate ZIP path")
            seen.add(name)
            relative = name[len(prefix):].removesuffix("/")
            if not relative:
                require(item.is_dir(), "Invalid source ZIP root")
                continue
            source_path(relative)
            mode = item.external_attr >> 16
            require(not item.flag_bits & 1 and not mode & 0o7000,
                    "Encrypted or specially permissioned source entry")
            require(stat.S_IFMT(mode) in (0, stat.S_IFDIR if item.is_dir() else stat.S_IFREG),
                    "Source ZIP must contain only regular files and directories")
            if item.is_dir():
                require(item.file_size == 0, "Nonempty ZIP directory")
                continue
            total += item.file_size
            require(item.file_size <= 32 * 1024**2 and total <= MAX_BYTES, "Expanded source ZIP is too large")
            target = directory / relative
            target.parent.mkdir(parents=True, exist_ok=True)
            blob = hashlib.sha1(f"blob {item.file_size}\0".encode())
            checksum, size = hashlib.sha256(), 0
            with source.open(item) as incoming, target.open("xb") as output:
                while chunk := incoming.read(128 * 1024):
                    size += len(chunk)
                    require(size <= item.file_size, "Source entry exceeds its declared size")
                    output.write(chunk)
                    blob.update(chunk)
                    checksum.update(chunk)
            require(size == item.file_size, "Truncated source entry")
            executable = bool(mode & stat.S_IXUSR)
            target.chmod(0o755 if executable else 0o644)
            files[relative] = dict(mode="100755" if executable else "100644", sha=blob.hexdigest(),
                                   size=size, sha256=checksum.hexdigest())
    require(tree_hash(files) == expected, "Downloaded source does not match the pinned Git tree")
    return files


def load_inventory(staged):
    spec = importlib.util.spec_from_file_location("oriel_verified_inventory", staged / "scripts/source_inventory.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def mismatch(root, files, inventory):
    for name, entry in files.items():
        try:
            with inventory._open_export_file(root, source_path(name)) as (source, info):
                if info.st_size != entry["size"] or bool(info.st_mode & stat.S_IXUSR) != (entry["mode"] == "100755"):
                    return name
                blob = hashlib.sha1(f"blob {info.st_size}\0".encode())
                for chunk in iter(lambda: source.read(128 * 1024), b""):
                    blob.update(chunk)
                if blob.hexdigest() != entry["sha"]:
                    return name
        except OSError:
            return name
    return None


@contextmanager
def parent_directory(root, name, create=False):
    descriptor = os.open(root, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        parts = name.split("/")
        for part in parts[:-1]:
            if create:
                try:
                    os.mkdir(part, dir_fd=descriptor)
                except FileExistsError:
                    pass
            names = os.listdir(descriptor)
            if part not in names:
                require(not any(n.casefold() == part.casefold() for n in names),
                        f"Source directory spelling changed: {name}")
                raise FileNotFoundError(part)
            child = os.open(part, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=descriptor)
            os.close(descriptor)
            descriptor = child
        yield descriptor, parts[-1]
    finally:
        os.close(descriptor)


def install(root, staged, old, new, manifest, inventory, backup_parent):
    changed = sorted(name for name in old.keys() | new.keys()
                     if (old.get(name, {}).get("mode"), old.get(name, {}).get("sha")) !=
                     (new.get(name, {}).get("mode"), new.get(name, {}).get("sha")))
    for name in new.keys() - old.keys():
        # Refuse unrelated files and symlinked parent directories before any replacement.
        try:
            with parent_directory(root, name) as (parent, leaf):
                require(leaf not in os.listdir(parent), f"New source path already exists: {name}")
                require(not any(x.casefold() == leaf.casefold() for x in os.listdir(parent)),
                        f"New source path collides by case: {name}")
        except FileNotFoundError:
            pass
    require(mismatch(root, old, inventory) is None, "Source changed while preparing the update")
    payload = (json.dumps(manifest, ensure_ascii=False, indent=2) + "\n").encode()
    try:
        with inventory._open_export_file(root, [MANIFEST]) as (source, _):
            old_manifest = source.read(2 * 1024**2 + 1)
        require(len(old_manifest) <= 2 * 1024**2, "Existing source manifest is too large")
    except FileNotFoundError:
        old_manifest = None
    if old_manifest != payload:
        changed.append(MANIFEST)
        (staged / MANIFEST).write_bytes(payload)
    if not changed:
        print("Źródła są już aktualne.")
        return None
    backup = Path(tempfile.mkdtemp(prefix="source-", dir=backup_parent))
    backup_files = backup / "files"
    backup_files.mkdir(mode=0o700)
    for name in changed:
        if name in old or (name == MANIFEST and old_manifest is not None):
            target = backup_files / name
            target.parent.mkdir(parents=True, exist_ok=True)
            with inventory._open_export_file(root, name.split("/")) as (source, info), target.open("xb") as output:
                shutil.copyfileobj(source, output, 128 * 1024)
                os.fchmod(output.fileno(), info.st_mode & 0o777)
    (backup / "update.json").write_text(json.dumps({"target": manifest["commit"], "files": changed}, indent=2) + "\n")
    applied = []
    try:
        require(mismatch(root, old, inventory) is None, "Source changed before replacement")
        for name in changed:
            with parent_directory(root, name, create=True) as (parent, leaf):
                applied.append(name)
                if name in new or name == MANIFEST:
                    os.replace(staged / name, leaf, dst_dir_fd=parent)
                else:
                    os.unlink(leaf, dir_fd=parent)
        inventory._verify_files(root, inventory._manifest_paths(manifest))
    except BaseException as failure:
        try:
            for name in reversed(applied):
                with parent_directory(root, name, create=True) as (parent, leaf):
                    previous = backup_files / name
                    if previous.exists():
                        os.replace(previous, leaf, dst_dir_fd=parent)
                    else:
                        try:
                            os.unlink(leaf, dir_fd=parent)
                        except FileNotFoundError:
                            pass
        except OSError as recovery:
            raise RuntimeError(f"Update failed ({failure}); recovery failed ({recovery}). Backup: {backup}") from failure
        raise
    print(f"Zaktualizowano źródła. Kopia poprzednich plików: {backup}")
    return backup


def update(root, archive, commit, expected, directory, build=False, get_tree=fetch_tree):
    require(HEX.fullmatch(commit) and HEX.fullmatch(expected), "Use full immutable commit and tree IDs")
    require(root.is_dir() and not os.path.lexists(root / ".git"), "Updater requires a source export, not a Git checkout")
    staged = directory / "source"
    staged.mkdir()
    new = unpack(archive, staged, commit, expected)
    require({"Cargo.toml", "qml/Main.qml", "scripts/source_inventory.py", "scripts/check-node.sh", "scripts/build-macos.sh"} <= new.keys(),
            "The archive is not a complete Oriel source tree")
    inventory = load_inventory(staged)  # Execute only code already verified against the pinned tree.
    old = new if mismatch(root, new, inventory) is None else None
    if old is None:
        for baseline in BASE_TREES:
            candidate = get_tree(baseline, directory)
            if mismatch(root, candidate, inventory) is None:
                old = candidate
                break
    require(old is not None, "Local sources differ from the supported versions; no source files were changed")
    if build:
        require(sys.platform == "darwin", "Building this app requires macOS")
        subprocess.run(["bash", staged / "scripts/check-node.sh"], check=True)
    manifest = dict(schema_version=1, commit=commit, tree=expected,
                    files=[dict(path=name, **{k: new[name][k] for k in ("mode", "size", "sha256")}) for name in sorted(new)])
    backup_parent = root / ".oriel-update-backups"
    backup_parent.mkdir(mode=0o700, exist_ok=True)
    require(not backup_parent.is_symlink() and backup_parent.is_dir(), "Unsafe update backup directory")
    lock = os.open(backup_parent / "update.lock", os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600)
    try:
        require(stat.S_ISREG(os.fstat(lock).st_mode), "Unsafe update lock file")
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        install(root, staged, old, new, manifest, inventory, backup_parent)
        if build:
            subprocess.run(["bash", root / "scripts/build-macos.sh"], cwd=root, check=True)
    finally:
        os.close(lock)
    return manifest


def require_python():
    if sys.version_info >= (3, 11):
        return
    requested = os.environ.get("ORIEL_PYTHON")
    candidates = [requested] if requested else [
        "/opt/homebrew/bin/python3", "/usr/local/bin/python3",
        "python3.14", "python3.13", "python3.12", "python3.11",
    ]
    for candidate in candidates:
        executable = shutil.which(candidate)
        if not executable or Path(executable).resolve() == Path(sys.executable).resolve():
            continue
        try:
            supported = subprocess.run(
                [executable, "-c", "import sys; sys.exit(0 if sys.version_info >= (3, 11) else 1)"],
                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=5,
            ).returncode == 0
        except (OSError, subprocess.SubprocessError):
            continue
        if supported:
            os.execve(executable, [executable, str(Path(__file__).resolve()), *sys.argv[1:]],
                      dict(os.environ, ORIEL_PYTHON=executable))
    raise ValueError("Python 3.11 or newer is required; set ORIEL_PYTHON to its executable")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=Path.cwd())
    parser.add_argument("--commit", required=True)
    parser.add_argument("--tree", required=True)
    parser.add_argument("--build", action="store_true")
    args = parser.parse_args()
    require_python()
    require(HEX.fullmatch(args.commit) and HEX.fullmatch(args.tree), "Use full immutable commit and tree IDs")
    root = args.root.expanduser().resolve(strict=True)
    require(not os.path.lexists(root / ".git"), "Updater requires a source export, not a Git checkout")
    with tempfile.TemporaryDirectory(prefix=".oriel-source-update-", dir=root.parent) as temp:
        directory = Path(temp)
        archive = directory / "source.zip"
        print("Pobieranie i sprawdzanie źródeł Oriel…", flush=True)
        download(f"https://github.com/{REPOSITORY}/archive/{args.commit}.zip", archive, 32 * 1024**2)
        update(root, archive, args.commit, args.tree, directory, args.build)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, RuntimeError, subprocess.SubprocessError, zipfile.BadZipFile) as error:
        raise SystemExit(f"Aktualizacja przerwana: {error}")
