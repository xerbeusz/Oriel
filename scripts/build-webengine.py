#!/usr/bin/env python3
"""Build the pinned extension engine in an owned SDK copy, then run its native gate.

40 GiB free is a conservative starting policy, not a measured Qt requirement.
The build may need more. Stop with 8 GiB still free; preserve partial work for
inspection/resumption and never alter the input SDK or installed application.
"""

import argparse
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import platform
import re
import selectors
import shutil
import signal
import subprocess
import sys
import tarfile
import tempfile
import time

from test_extension_engine import CASES, MARKERS, source_digest as verification_source_digest

ROOT = Path(__file__).resolve().parents[1]
GIB = 1024 ** 3
START_FREE = 40 * GIB
RESERVE_FREE = 8 * GIB
FEATURES = [
    "-DCMAKE_BUILD_TYPE=Release", "-DQT_BUILD_TESTS=OFF", "-DQT_BUILD_EXAMPLES=OFF",
    "-DFEATURE_qtwebengine_quick_build=ON", "-DFEATURE_qtwebengine_widgets_build=OFF",
    "-DFEATURE_qtpdf_build=OFF", "-DFEATURE_webenginedriver=OFF",
    "-DFEATURE_webengine_extensions=ON", "-DFEATURE_webengine_printing_and_pdf=ON",
    "-DFEATURE_webengine_jumbo_build=8", "-DFEATURE_webengine_full_debug_info=OFF",
]


def sha256(path):
    digest = hashlib.sha256()
    with Path(path).open("rb") as source:
        for chunk in iter(lambda: source.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def write_json(path, value):
    temporary = path.with_suffix(path.suffix + ".tmp")
    temporary.write_text(json.dumps(value, indent=2, sort_keys=True) + "\n")
    temporary.replace(path)


def output(args, cwd=None):
    return subprocess.check_output([str(a) for a in args], cwd=cwd, text=True, timeout=30).strip()


def disk_guard(path, minimum=RESERVE_FREE):
    existing = Path(path)
    while not existing.exists():
        existing = existing.parent
    free = shutil.disk_usage(existing).free
    if free < minimum:
        raise RuntimeError(f"Only {free / GIB:.1f} GiB free at {existing}; this phase requires "
                           f"{minimum / GIB:.0f} GiB free. Partial work is preserved. "
                           "The final WebEngine disk usage is not yet measured.")
    return free


def own_work(path):
    marker = path / ".oriel-engine-work.json"
    expected = {"owner": "oriel-webengine", "schema": 1}
    if marker.is_file():
        if json.loads(marker.read_text()) != expected:
            raise RuntimeError(f"Unrecognized work directory: {path}")
        return
    if path.exists() and any(path.iterdir()):
        raise RuntimeError(f"Work directory is not empty or owned by this tool: {path}")
    path.mkdir(parents=True, exist_ok=True)
    write_json(marker, expected)


class Build:
    def __init__(self, work, env):
        self.work, self.env = work, env
        self.log = (work / "build.log").open("ab", buffering=0)

    def run(self, args, cwd=None):
        disk_guard(self.work)
        print("Running:", " ".join(str(a) for a in args), flush=True)
        process = subprocess.Popen([str(a) for a in args], cwd=cwd, env=self.env,
                                   stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                   start_new_session=True)
        try:
            with selectors.DefaultSelector() as selector:
                selector.register(process.stdout, selectors.EVENT_READ)
                last_check = 0
                while selector.get_map() or process.poll() is None:
                    for key, _ in selector.select(timeout=2):
                        data = os.read(key.fd, 65536)
                        if not data:
                            selector.unregister(key.fileobj)
                            continue
                        self.log.write(data)
                        sys.stdout.buffer.write(data)
                        sys.stdout.buffer.flush()
                    if time.monotonic() - last_check >= 1:
                        disk_guard(self.work)
                        last_check = time.monotonic()
            if process.wait() != 0:
                raise RuntimeError(f"Command failed ({process.returncode}); see {self.work / 'build.log'}")
            disk_guard(self.work)
        except BaseException:
            if process.poll() is None:
                try:
                    os.killpg(process.pid, signal.SIGTERM)
                except ProcessLookupError:
                    pass
                try:
                    process.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    os.killpg(process.pid, signal.SIGKILL)
                    process.wait()
            raise
        finally:
            process.stdout.close()


def source_recipe():
    manifest = json.loads((ROOT / "engine/source.json").read_text())
    if manifest.get("schema") != 1 or manifest.get("qt_version") != "6.12.1":
        raise RuntimeError("Unsupported engine/source.json schema or base Qt version")
    patches = {}
    for name in ("qtwebengine", "chromium"):
        item = manifest[name]
        if not re.fullmatch(r"[0-9a-f]{40}", item["commit"]):
            raise RuntimeError(f"{name} must use a full commit SHA")
        patch = (ROOT / "engine" / item["patch"]).resolve()
        if not patch.is_relative_to(ROOT / "engine/patches") or not patch.is_file() or not patch.read_bytes().strip():
            raise RuntimeError(f"Missing or invalid required engine patch: {patch}")
        patches[name] = patch
        item["patch_sha256"] = sha256(patch)
    return manifest, patches


def tool_version(name, minimum):
    found = shutil.which(name)
    if not found:
        raise RuntimeError(f"Missing build tool: {name}")
    text = output([found, "--version"])
    match = re.search(r"(\d+)\.(\d+)(?:\.(\d+))?", text)
    if not match or tuple(int(n or 0) for n in match.groups()) < minimum:
        raise RuntimeError(f"{name} must be at least {'.'.join(map(str, minimum))}: {text}")
    return text.splitlines()[0]


def preflight(qt, jobs):
    host, arch = platform.system(), platform.machine()
    if (host, arch) not in {("Darwin", "arm64"), ("Darwin", "x86_64"), ("Linux", "x86_64")}:
        raise RuntimeError("Build natively on macOS arm64/x86_64 or Linux x86_64")
    if output([qt / "bin/qmake", "-query", "QT_VERSION"]) != "6.12.1":
        raise RuntimeError("The input SDK must be Qt 6.12.1")
    for relative in ("bin/qt-configure-module", "lib/cmake/Qt6BuildInternals/Qt6BuildInternalsConfig.cmake",
                     "lib/cmake/Qt6Quick/Qt6QuickConfig.cmake", "lib/cmake/Qt6WebChannel/Qt6WebChannelConfig.cmake"):
        if not (qt / relative).is_file():
            raise RuntimeError(f"Incomplete base SDK: {qt / relative}")
    versions = {name: tool_version(name, minimum) for name, minimum in
                (("cmake", (3, 25, 0)), ("ninja", (1, 7, 2)), ("node", (20, 0, 0)))}
    for tool in ("git", "bison", "flex", "gperf", "perl") + (("pkg-config",) if host == "Linux" else ()):
        if not shutil.which(tool):
            raise RuntimeError(f"Missing build tool: {tool}. Install it or add its existing bin directory to PATH, "
                               "then rerun this command; no source download has started.")
    if not importlib.util.find_spec("html5lib"):
        raise RuntimeError(f"Install html5lib for the build interpreter: {sys.executable}")
    flags = []
    if host == "Darwin":
        try:
            xcode = output(["xcodebuild", "-version"])
            sdk_version = output(["xcrun", "--sdk", "macosx", "--show-sdk-version"])
        except (OSError, subprocess.SubprocessError) as error:
            raise RuntimeError("The engine needs full Xcode 16+ with macOS SDK 15+. Open Xcode once and "
                               "select it in Xcode > Settings > Locations > Command Line Tools; "
                               "the separate Command Line Tools package is not sufficient.") from error
        version = re.search(r"Xcode (\d+)", xcode)
        if not version or int(version.group(1)) < 16 or int(sdk_version.split(".")[0]) < 15:
            raise RuntimeError("Engine compilation needs Xcode 16+ and macOS SDK 15+")
        translated = subprocess.run(["sysctl", "-in", "sysctl.proc_translated"],
                                    capture_output=True, text=True, check=False)
        if translated.returncode == 0 and translated.stdout.strip() == "1":
            raise RuntimeError("Run the build natively, without Rosetta")
        metal = subprocess.run(["xcrun", "--sdk", "macosx", "metal", "--version"],
                               capture_output=True, text=True, check=False, timeout=30)
        if metal.returncode or not re.search(r"Apple metal version \d+\.\d+", metal.stdout):
            raise RuntimeError("Xcode's Metal compiler is not usable. Install Metal Toolchain in "
                               "Xcode > Settings > Components, or run "
                               "'xcodebuild -downloadComponent metalToolchain', then rerun this command.")
        memory = int(output(["sysctl", "-n", "hw.memsize"]))
        versions.update(xcode=xcode, macos_sdk=sdk_version)
        flags = [f"-DCMAKE_OSX_ARCHITECTURES={arch}", "-DCMAKE_OSX_DEPLOYMENT_TARGET=14.4"]
    else:
        versions["c_compiler"] = tool_version("gcc", (10, 0, 0))
        versions["compiler"] = tool_version("g++", (10, 0, 0))
        memory = int(re.search(r"MemAvailable:\s+(\d+)", Path("/proc/meminfo").read_text()).group(1)) * 1024
        flags = [f"-DCMAKE_C_COMPILER={shutil.which('gcc')}", f"-DCMAKE_CXX_COMPILER={shutil.which('g++')}"]
    if memory < 8 * GIB:
        jobs = 1
    print(f"Host {host}/{arch}; memory checked {memory / GIB:.1f} GiB; jobs {jobs}. "
          "This is not a guarantee that Chromium will fit in memory or on disk.", flush=True)
    return host, arch, jobs, versions, flags


def checkout(build, destination, entry):
    if destination.resolve() != destination or (destination / ".git").is_symlink():
        raise RuntimeError(f"Source cache contains a redirected path: {destination}")
    if not (destination / ".git").exists():
        if destination.exists() and any(destination.iterdir()):
            raise RuntimeError(f"Source destination is not empty: {destination}")
        destination.mkdir(parents=True, exist_ok=True)
        build.run(["git", "init", destination])
        build.run(["git", "-C", destination, "remote", "add", "origin", entry["url"]])
    try:
        head = output(["git", "-C", destination, "rev-parse", "HEAD"])
    except subprocess.CalledProcessError:
        build.run(["git", "-C", destination, "fetch", "--depth", "1", "origin", entry["commit"]])
        build.run(["git", "-C", destination, "checkout", "--detach", "FETCH_HEAD"])
        head = output(["git", "-C", destination, "rev-parse", "HEAD"])
    if head != entry["commit"]:
        raise RuntimeError(f"Cached source has an unexpected commit: {destination}")


def apply_patch(build, repository, patch):
    marker = repository / ".git/oriel-patch.json"
    diff = output(["git", "-C", repository, "diff", "--binary", "HEAD", "--ignore-submodules=all"])
    untracked = output(["git", "-C", repository, "ls-files", "--others", "--exclude-standard"])
    digest = hashlib.sha256(diff.encode()).hexdigest()
    expected = {"patch_sha256": sha256(patch), "diff_sha256": digest}
    if marker.is_file():
        if json.loads(marker.read_text()) != expected or untracked:
            raise RuntimeError(f"Cached patched source was changed; preserved without reset: {repository}")
        return
    if diff or untracked:
        raise RuntimeError(f"Source is not clean; refusing to overwrite changes: {repository}")
    build.run(["git", "-C", repository, "apply", "--check", "--index", patch])
    build.run(["git", "-C", repository, "apply", "--index", patch])
    diff = output(["git", "-C", repository, "diff", "--binary", "HEAD", "--ignore-submodules=all"])
    expected["diff_sha256"] = hashlib.sha256(diff.encode()).hexdigest()
    write_json(marker, expected)


def copy_sdk(build, source, sdk, host):
    if sdk.resolve() != sdk:
        raise RuntimeError(f"SDK copy must not redirect to another directory: {sdk}")
    marker = sdk.parent / "sdk-copy.json"
    if marker.is_file():
        if json.loads(marker.read_text()) != {"source": str(source)} or not (sdk / "bin/qmake").is_file():
            raise RuntimeError(f"Incomplete cached SDK: {sdk}")
        return
    if sdk.exists():
        raise RuntimeError(f"Unrecognized SDK copy; preserved without replacement: {sdk}")
    sdk.parent.mkdir(parents=True, exist_ok=True)
    stage = Path(tempfile.mkdtemp(prefix="sdk-copy-", dir=sdk.parent))
    if host == "Darwin":
        # Apple's cp clones on APFS and falls back to copying across filesystems.
        args = ["/bin/cp", "-cRp", str(source) + "/.", stage]
    else:
        args = ["cp", "-a", "--reflink=auto", str(source) + "/.", stage]
    build.run(args)
    (stage / "bin/qt.conf").write_text("[Paths]\nPrefix=..\n")
    stage.rename(sdk)
    if Path(output([sdk / "bin/qmake", "-query", "QT_INSTALL_PREFIX"])).resolve() != sdk:
        raise RuntimeError("The copied SDK did not relocate; input SDK has not been changed")
    write_json(marker, {"source": str(source)})


def engine_files(sdk, build_dir):
    entries = set()
    for line in (build_dir / "install_manifest.txt").read_text().splitlines():
        path = Path(line)
        if not path.is_relative_to(sdk):
            raise RuntimeError(f"Install manifest escaped the owned SDK: {path}")
        relative = path.relative_to(sdk)
        # A framework install includes symlinks omitted by some CMake manifests.
        framework = next((p for p in path.parents if p.name.endswith(".framework")), None)
        if framework:
            entries.add(framework.relative_to(sdk))
        else:
            entries.add(relative)
    files = set()
    for relative in entries:
        path = sdk / relative
        if path.is_dir() and not path.is_symlink():
            files.update(p.relative_to(sdk) for p in path.rglob("*") if p.is_file() or p.is_symlink())
        else:
            files.add(relative)
    result = []
    for relative in sorted(files):
        path = sdk / relative
        if not path.resolve().is_relative_to(sdk):
            raise RuntimeError(f"Installed engine path escapes the SDK: {path}")
        if path.is_symlink():
            result.append({"path": relative.as_posix(), "link": os.readlink(path)})
        elif path.is_file():
            result.append({"path": relative.as_posix(), "sha256": sha256(path)})
        else:
            raise RuntimeError(f"Missing installed engine file: {path}")
    if not result:
        raise RuntimeError("CMake produced an empty engine install manifest")
    return result


def verified_sdk(work, manifest):
    """Select only an intact, natively tested copy for this checkout and host."""
    owner = work / ".oriel-engine-work.json"
    if not owner.is_file() or json.loads(owner.read_text()) != {"owner": "oriel-webengine", "schema": 1}:
        raise RuntimeError(f"No owned engine work directory: {work}")
    candidates = work / "oriel-engine-sdk"
    for ready in sorted(candidates.glob("*/ready.json"), reverse=True):
        data = json.loads(ready.read_text())
        recipe, proof = data.get("recipe", {}), data.get("verification", {})
        if (data.get("schema") != 1 or data.get("state") != "ready"
                or recipe.get("source") != manifest or recipe.get("host") != platform.system()
                or recipe.get("arch") != platform.machine()
                or recipe.get("flags", [])[:len(FEATURES)] != FEATURES):
            continue
        sdk = ready.parent / "sdk"
        if (data.get("sdk") != str(sdk) or proof.get("passed") is not True
                or proof.get("qt_root") != str(sdk) or sdk.resolve() != sdk):
            continue
        if (proof.get("source_sha256") != verification_source_digest()
                or not CASES.issubset(proof.get("tests", []))
                or not MARKERS.issubset(proof.get("markers", []))):
            continue
        files = data.get("files", [])
        if not files:
            continue
        seen = set()
        for entry in files:
            relative = Path(entry["path"])
            path = sdk / relative
            if (relative.is_absolute() or ".." in relative.parts or relative in seen
                    or not path.resolve().is_relative_to(sdk)):
                raise RuntimeError(f"Invalid verified SDK file path in {ready}: {relative}")
            seen.add(relative)
            if "link" in entry:
                valid = path.is_symlink() and os.readlink(path) == entry["link"]
            else:
                valid = path.is_file() and not path.is_symlink() and sha256(path) == entry.get("sha256")
            if not valid:
                raise RuntimeError(f"Verified SDK file changed: {path}; cache was preserved")
        if not (sdk / "bin/qmake").is_file():
            raise RuntimeError(f"Verified SDK has no qmake: {sdk}")
        if Path(output([sdk / "bin/qmake", "-query", "QT_INSTALL_PREFIX"])).resolve() != sdk:
            raise RuntimeError(f"Verified SDK's qmake points outside its copy: {sdk}")
        return sdk
    raise RuntimeError(f"No verified engine SDK for the current patches and native host in {candidates}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--qt-root", type=Path, help="Unmodified base Qt 6.12.1 SDK; required for a build")
    parser.add_argument("--work-dir", required=True, type=Path)
    parser.add_argument("--jobs", type=int, choices=(1, 2), default=2)
    parser.add_argument("--configure-only", action="store_true", help="Configure only; never produce ready.json")
    parser.add_argument("--select-only", action="store_true", help="Print an intact verified SDK path; never build")
    args = parser.parse_args()
    work = args.work_dir.resolve()
    manifest, patches = source_recipe()
    if args.select_only:
        print(verified_sdk(work, manifest))
        return
    if args.qt_root is None:
        parser.error("--qt-root is required unless --select-only is used")
    qt = args.qt_root.resolve()
    if qt == work or qt.is_relative_to(work) or work.is_relative_to(qt):
        raise RuntimeError("The input SDK and work directory must be separate trees")
    gate = ROOT / "scripts/test_extension_engine.py"
    if not args.configure_only and (not gate.is_file() or not (ROOT / "engine/verification/CMakeLists.txt").is_file()):
        raise RuntimeError("Required native extension gate is missing; no engine will be reported ready")
    host, arch, jobs, versions, flags = preflight(qt, args.jobs)
    recipe = {"source": manifest, "host": host, "arch": arch, "base_sdk": str(qt),
              "flags": FEATURES + flags, "tools": versions}
    key = hashlib.sha256(json.dumps(recipe, sort_keys=True).encode()).hexdigest()[:20]
    source = work / "sources" / key
    build_dir = work / "build" / key
    result_dir = work / "oriel-engine-sdk" / key
    sdk = result_dir / "sdk"
    cached = (source / ".git/oriel-patch.json").is_file() and (source / "src/3rdparty/.git/oriel-patch.json").is_file()
    free = disk_guard(work, RESERVE_FREE if cached else START_FREE)
    print(f"Free space: {free / GIB:.1f} GiB. Guard retains 8 GiB; actual final usage is unknown.", flush=True)
    own_work(work)
    env = dict(os.environ, NINJAFLAGS=f"-j{jobs} -l{jobs}", QTWEBENGINE_GN_THREADS=str(jobs))
    if host == "Darwin":
        env["MACOSX_DEPLOYMENT_TARGET"] = "14.4"
    build = Build(work, env)
    try:
        checkout(build, source, manifest["qtwebengine"])
        gitlink = output(["git", "-C", source, "ls-tree", "HEAD", "src/3rdparty"]).split()
        if gitlink[:3] != ["160000", "commit", manifest["chromium"]["commit"]]:
            raise RuntimeError("The wrapper's Chromium gitlink does not match the pinned source manifest")
        checkout(build, source / "src/3rdparty", manifest["chromium"])
        apply_patch(build, source, patches["qtwebengine"])
        apply_patch(build, source / "src/3rdparty", patches["chromium"])
        copy_sdk(build, qt, sdk, host)
        result_dir.mkdir(parents=True, exist_ok=True)
        if build_dir.resolve() != build_dir:
            raise RuntimeError(f"Build cache contains a redirected path: {build_dir}")
        build_dir.mkdir(parents=True, exist_ok=True)
        ready = result_dir / "ready.json"
        if ready.exists():
            ready.replace(result_dir / "ready.previous.json")
        status = {"schema": 1, "state": "unverified", "sdk": str(sdk), "recipe": recipe}
        write_json(result_dir / "unverified.json", status)
        build.run([sdk / "bin/qt-configure-module", source, "--", "-G", "Ninja", *FEATURES, *flags,
                   f"-DPython3_EXECUTABLE={sys.executable}", f"-DCMAKE_INSTALL_PREFIX={sdk}",
                   f"-DCMAKE_PREFIX_PATH={sdk}", f"-DQt6_DIR={sdk / 'lib/cmake/Qt6'}"], cwd=build_dir)
        if args.configure_only:
            print(f"Configured only; SDK is NOT verified: {result_dir / 'unverified.json'}")
            return
        build.run(["cmake", "--build", build_dir, "--parallel", str(jobs)])
        build.run(["cmake", "--install", build_dir])
        verification = work / "verification" / key
        build.run([sys.executable, gate, "--qt-root", sdk, "--work-dir", verification])
        report = json.loads((verification / "verification.json").read_text())
        if report.get("passed") is not True or report.get("marker") != "ORIEL_EXTENSION_ENGINE_OK_v1":
            raise RuntimeError("Native extension verification did not pass")
        status.update(state="ready", verification=report, files=engine_files(sdk, build_dir))
        artifacts = work / "artifacts" / key
        artifacts.mkdir(parents=True, exist_ok=True)
        metadata = artifacts / "engine-manifest.json"
        write_json(metadata, status)
        archive = artifacts / "engine.tar.gz"
        temporary = archive.with_suffix(".part")
        with tarfile.open(temporary, "w:gz", compresslevel=1) as bundle:
            bundle.add(metadata, arcname="engine-manifest.json")
            for entry in status["files"]:
                disk_guard(work)
                bundle.add(sdk / entry["path"], arcname=entry["path"], recursive=False)
        disk_guard(work)
        temporary.replace(archive)
        status["archive"] = {"path": str(archive), "sha256": sha256(archive)}
        write_json(ready, status)
        print(f"Verified engine SDK: {sdk}\nReady manifest: {ready}\nEngine archive: {archive}", flush=True)
    finally:
        build.log.close()


if __name__ == "__main__":
    try:
        main()
    except (RuntimeError, OSError, ValueError, subprocess.SubprocessError) as error:
        print(f"Engine build stopped: {error}", file=sys.stderr)
        sys.exit(1)
    except KeyboardInterrupt:
        print("Engine build stopped; partial work and the input SDK are preserved.", file=sys.stderr)
        sys.exit(130)
