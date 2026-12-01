"""Collect third-party source candidates; do not certify redistribution."""
import base64
import hashlib
import html
import json
from pathlib import Path
import re
import subprocess
import sys
import tarfile
import tempfile
import zipfile

from stage_release_candidate import draft, sha, upload
import release_audit as audit

ROOT = Path(__file__).resolve().parents[1]
QT_SOURCES = (
    "https://download.qt.io/official_releases/qt/6.12/6.12.1/single/qt-everywhere-src-6.12.1.tar.xz",
    "https://download.qt.io/official_releases/qtwebengine/6.140/6.140.0/src/qtwebengine-everywhere-src-6.140.0.tar.xz",
)

def curl(url, dest, limit):
    subprocess.run(["curl", "--fail", "--silent", "--show-error", "--location",
                    "--proto", "=https", "--proto-redir", "=https",
                    "--retry", "2", "--max-time", "900", "--max-filesize", str(limit),
                    "--output", str(dest), url], check=True)

def source_checksum(url, directory):
    metadata = directory / "checksum-metadata"
    try:
        curl(url + ".sha256", metadata, 1000000)
        text = metadata.read_text()
        match = re.fullmatch(r"\s*([0-9a-fA-F]{64})(?:[ \t]+[^\r\n]+)?\s*", text)
        if match:
            return match.group(1).lower()
    except (subprocess.CalledProcessError, UnicodeError):
        pass
    curl(url + ".mirrorlist", metadata, 2000000)
    text = html.unescape(re.sub(r"<[^>]+>", " ", metadata.read_text()))
    match = re.search(r"SHA-256\s+Hash\s*:\s*([0-9a-fA-F]{64})", text, re.I)
    if not match:
        raise RuntimeError("No official SHA-256 metadata: " + url)
    return match.group(1).lower()

def qt_sources(directory):
    records = []
    for url in QT_SOURCES:
        expected = source_checksum(url, directory)
        path = directory / url.rsplit("/", 1)[-1]
        curl(url, path, 1500000000)
        if sha(path) != expected:
            raise RuntimeError("Qt source checksum mismatch: " + path.name)
        # Keep upstream archives unchanged. Their version and integrity are evidence,
        # not proof of the exact official SDK's build configuration.
        upload(path)
        records.append({"url": url, "sha256": expected, "file": path.name})
    return records

def rust_notices(directory):
    output = directory / "rust"
    output.mkdir()
    blockers = []
    locked = audit.locked_packages(ROOT, blockers)
    inventory = audit.dependency_metadata(ROOT, output, locked, True, blockers)
    if blockers or len(inventory) != 214:
        raise RuntimeError("Rust notice inventory incomplete: " + repr(blockers))
    for entry in inventory:
        if not entry["archive_verified"] or not entry["notices"]:
            raise RuntimeError("Missing notice: " + entry["name"])
        for notice in entry["notices"]:
            if sha(output / notice["file"]) != notice["sha256"]:
                raise RuntimeError("Rust notice hash mismatch.")
    (output / "inventory.json").write_text(json.dumps(inventory, indent=2) + "\n")
    package = directory / "Oriel-v0.1.1-Rust-Notices.zip"
    with zipfile.ZipFile(package, "w", compression=zipfile.ZIP_DEFLATED) as z:
        z.write(ROOT / "Cargo.lock", "Cargo.lock")
        for path in sorted(output.rglob("*")):
            if path.is_file():
                z.write(path, path.relative_to(output).as_posix())
    upload(package)
    return {"file": package.name, "sha256": sha(package), "dependencies": len(inventory)}

def bergamot_evidence(directory):
    # Retrieve registry metadata and original npm package without executing npm scripts.
    metadata = directory / "bergamot-registry.json"
    curl("https://registry.npmjs.org/@browsermt%2fbergamot-translator/0.4.9", metadata, 4000000)
    data = json.loads(metadata.read_text())
    if data["name"] != "@browsermt/bergamot-translator" or data["version"] != "0.4.9":
        raise RuntimeError("Unexpected Bergamot registry response.")
    dist = data["dist"]
    url = dist["tarball"]
    if not url.startswith("https://registry.npmjs.org/"):
        raise RuntimeError("Unexpected npm tarball host.")
    package = directory / "bergamot-npm-0.4.9.tgz"
    curl(url, package, 40000000)
    integrity = "sha512-" + base64.b64encode(hashlib.sha512(package.read_bytes()).digest()).decode()
    if integrity not in dist["integrity"].split():
        raise RuntimeError("Npm tarball integrity mismatch.")
    vendor = ROOT / "assets/translation/vendor/bergamot"
    files = {}
    with tarfile.open(package, "r:gz") as archive:
        for path in sorted(vendor.rglob("*")):
            if not path.is_file():
                continue
            name = path.relative_to(vendor).as_posix()
            try:
                member = archive.getmember("package/" + name)
            except KeyError:
                files[name] = "not in npm archive"
                continue
            if not member.isfile() or member.size > 20000000:
                raise RuntimeError("Unexpected npm archive member.")
            with archive.extractfile(member) as stream:
                original = hashlib.sha256(stream.read()).hexdigest()
            files[name] = "identical" if original == sha(path) else "modified"
    if files.get("worker/bergamot-translator-worker.wasm") != "identical":
        raise RuntimeError("Vendored WASM does not match the npm package.")
    commit = data.get("gitHead")
    result = {"npm_integrity": integrity, "npm_tarball": url, "gitHead": commit, "files": files}
    if not isinstance(commit, str) or not re.fullmatch(r"[a-f0-9]{40}", commit):
        result["source_status"] = "Unresolved: npm does not identify a source commit."
        return result
    repository = directory / "bergamot"
    subprocess.run(["git", "init", "-q", str(repository)], check=True)
    subprocess.run(["git", "-C", str(repository), "remote", "add", "origin",
                    "https://github.com/browsermt/bergamot-translator.git"], check=True)
    subprocess.run(["git", "-C", str(repository), "fetch", "--depth=1", "origin", commit], check=True)
    actual = subprocess.check_output(["git", "-C", str(repository), "rev-parse", "FETCH_HEAD"], text=True).strip()
    if actual != commit:
        raise RuntimeError("Bergamot source commit mismatch.")
    result["source_status"] = "Commit exists upstream; corresponding source and recursive submodules still require review."
    result["source_url"] = "https://github.com/browsermt/bergamot-translator/tree/" + commit
    return result

def main():
    draft()
    with tempfile.TemporaryDirectory(prefix="oriel-source-evidence-") as work:
        directory = Path(work)
        mode = sys.argv[1]
        if mode == "rust":
            print(json.dumps(rust_notices(directory), indent=2))
        elif mode == "qt":
            print(json.dumps(qt_sources(directory), indent=2))
        elif mode == "bergamot":
            print(json.dumps(bergamot_evidence(directory), indent=2))
        else:
            raise SystemExit("Unknown collection mode.")

if __name__ == "__main__":
    main()
