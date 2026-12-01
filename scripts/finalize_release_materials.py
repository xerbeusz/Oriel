"""Assemble the remaining source and license materials in the private draft.

No application build, release publication, or visibility changes.
"""
import io
import json
import os
from pathlib import Path, PurePosixPath
import subprocess
import tarfile
import tempfile
import zipfile

from stage_release_candidate import REPO, TARGET, APP, APP_SHA, draft, gh, sha, upload

ROOT = Path(__file__).resolve().parents[1]
BERGAMOT = "8cc5d0495479c9ec56eafafd6bcd7fb5b929ca98"
QT_ASSETS = {
    "qt-everywhere-src-6.12.1.tar.xz": "cedb7a6dd4aec5d1c9d03df46028a523c9a274869528a6f3041667f47d14966f",
    "qtwebengine-everywhere-src-6.140.0.tar.xz": "82352854a1d01dfe6abeefaf023554e4722c1d7df48ba3ce0078f6c0a9c7e1a3",
}
QT_MODULES = {"qtbase", "qtdeclarative", "qtpositioning", "qtserialport", "qtsvg", "qtwebchannel"}
ROOT_DEPS = ["3rd_party/marian-dev", "3rd_party/ssplit-cpp", "3rd_party/pybind11"]
MARIAN_DEPS = ["src/3rd_party/" + name for name in (
    "fbgemm", "intgemm", "nccl", "onnxjs", "sentencepiece", "simple-websocket-server",
)]

def git(path, *args):
    env = dict(os.environ, GIT_ALLOW_PROTOCOL="https", GIT_TERMINAL_PROMPT="0")
    return subprocess.check_output(["git", "-C", str(path), *args], env=env)

def add_bytes(archive, name, data):
    member = tarfile.TarInfo(name)
    member.size = len(data)
    member.mode = 0o644
    archive.addfile(member, io.BytesIO(data))

def git_source(work):
    source = work / "bergamot"
    source.mkdir()
    git(source, "init", "-q")
    git(source, "remote", "add", "origin", "https://github.com/browsermt/bergamot-translator.git")
    git(source, "fetch", "--depth=1", "origin", BERGAMOT)
    git(source, "checkout", "--detach", BERGAMOT)
    git(source, "submodule", "update", "--init", "--depth=1", "--", *ROOT_DEPS)
    git(source / ROOT_DEPS[0], "submodule", "update", "--init", "--recursive", "--depth=1", "--", *MARIAN_DEPS)
    git(source, "submodule", "update", "--init", "--recursive", "--depth=1", "--", *ROOT_DEPS[1:])
    status = git(source, "submodule", "status", "--recursive").decode()
    paths = [source]
    omitted = {"bergamot-translator-tests", "3rd_party/marian-dev/examples", "3rd_party/marian-dev/regression-tests"}
    for line in status.splitlines():
        state, parts = line[0], line[1:].split()
        if state == "-" and parts[1] in omitted:
            continue
        if state != " ":
            raise RuntimeError("Missing or mismatched source submodule: " + line)
        paths.append(source / parts[1])
    path = work / "Bergamot-0.4.9-corresponding-source.tar.gz"
    with tarfile.open(path, "w:gz") as result:
        for directory in paths:
            prefix = "bergamot-src/" + (directory.relative_to(source).as_posix() + "/" if directory != source else "")
            intermediate = work / "git-tree.tar"
            with intermediate.open("wb") as stream:
                subprocess.run(["git", "-C", str(directory), "archive", "--format=tar", "--prefix=" + prefix, "HEAD"], stdout=stream, check=True)
            with tarfile.open(intermediate, "r:") as tree:
                for member in tree:
                    result.addfile(member, tree.extractfile(member) if member.isfile() else None)
            intermediate.unlink()
        add_bytes(result, "SOURCE-REVISIONS.txt", (BERGAMOT + "\n" + status).encode())
        for relative in (
            "assets/translation/engine.mjs",
            "assets/translation/ORIEL-NOTICE.md",
            "assets/translation/vendor/bergamot/GLASS-NOTICE.txt",
            "assets/translation/vendor/bergamot/LICENSE",
            "assets/translation/vendor/bergamot/worker/translator-worker.js",
            "assets/translation/vendor/bergamot/worker/package.json",
        ):
            result.add(ROOT / relative, arcname="oriel/" + relative, recursive=False)
        add_bytes(result, "README-SOURCE.txt", (
            "Bergamot Translator 0.4.9, MPL-2.0. Upstream commit " + BERGAMOT + ".\n"
            "The shipped WASM matches the official npm package; the modified worker and Oriel adapter are included separately.\n"
            "Upstream build instructions: bergamot-src/wasm/module/package.json (Emscripten 3.1.8; COMPILE_WASM=ON; WORMHOLE=off).\n"
            "The optional test-data and example repositories listed with '-' in SOURCE-REVISIONS.txt are not included.\n"
            "The source archive has not been used to reproduce the WASM byte-for-byte. Preserve upstream license notices.\n"
        ).encode())
    upload(path)
    return path

def qt_notices(work):
    package = work / "Qt-6.12.1-WebEngine-6.140.0-Notices.zip"
    counts = {}
    with zipfile.ZipFile(package, "w", compression=zipfile.ZIP_DEFLATED) as out:
        for name, expected in QT_ASSETS.items():
            subprocess.run(["gh", "release", "download", "v0.1.1", "--repo", REPO,
                            "--pattern", name, "--dir", str(work)], check=True)
            source = work / name
            if sha(source) != expected:
                raise RuntimeError("Qt source digest mismatch: " + name)
            count = 0
            seen = set()
            total = 0
            with tarfile.open(source, "r|xz") as archive:
                for member in archive:
                    p = PurePosixPath(member.name)
                    if p.is_absolute() or ".." in p.parts or not member.isfile():
                        continue
                    parts = p.parts
                    if not name.startswith("qtwebengine-") and len(parts) > 1 and parts[1] not in QT_MODULES and parts[1] != "LICENSES":
                        continue
                    if len(parts) > 1:
                        seen.add(parts[1])
                    basename = p.name.lower()
                    if not ("LICENSES" in parts or basename.startswith(("license", "copying", "copyright", "notice", "authors"))
                            or basename in {"qt_attribution.json", "readme.chromium"}):
                        continue
                    if member.size > 2_000_000 or total + member.size > 160_000_000:
                        raise RuntimeError("Unexpected notice size: " + member.name)
                    out.writestr(member.name, archive.extractfile(member).read())
                    count += 1
                    total += member.size
            if count == 0 or (not name.startswith("qtwebengine-") and not QT_MODULES.issubset(seen)):
                raise RuntimeError("Expected Qt module source or notices missing: " + name)
            counts[name] = count
            source.unlink()
        out.writestr("SOURCE-ARCHIVES.json", json.dumps({"sha256": QT_ASSETS, "notice_file_counts": counts}, indent=2))
    upload(package)
    return package

def main():
    release = draft()
    if any(a["name"] == APP and a.get("digest") == "sha256:" + APP_SHA for a in release["assets"]) is False:
        raise RuntimeError("The exact tested application is not staged.")
    with tempfile.TemporaryDirectory(prefix="oriel-final-") as directory:
        work = Path(directory)
        git_source(work)
        qt_notices(work)
        notes = ROOT / "scripts/release-v0.1.1-notes.md"
        draft()
        subprocess.run(["gh", "release", "edit", "v0.1.1", "--repo", REPO,
                        "--draft=true", "--prerelease", "--notes-file", str(notes)], check=True)
        print("Release materials staged and notes updated. No public release was published.")

if __name__ == "__main__":
    main()
