#!/usr/bin/env python3
"""Compile and run the real extension gate against one selected native Qt SDK.

No PySide runtime, personal browser profile, certificate override or disabled
Chromium sandbox is used. A zero exit code alone is not a successful gate.
"""

import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
CASES = {"browserApi", "profileAndPermissions", "actionsAndStorage", "activeTabLifecycle", "signedCrx"}
MARKER = "ORIEL_EXTENSION_ENGINE_OK_v1"
MARKERS = {MARKER, "ORIEL_EXTENSION_ACTION_OK_v1", "ORIEL_EXTENSION_STORAGE_SYNC_OK_v1",
           "ORIEL_EXTENSION_CRX_OK_v1"}


def source_digest():
    digest = hashlib.sha256()
    verification = ROOT / "engine/verification"
    extension, fixtures = verification / "extension", verification / "fixtures"
    # Hash actual test inputs, not documentation, generators or filesystem metadata.
    paths = [Path(__file__), verification / "CMakeLists.txt", verification / "extension_engine_test.cpp",
             fixtures / "metadata.json", *fixtures.glob("*.crx"), *fixtures.glob("*.zip")]
    paths.extend(path for path in extension.rglob("*") if path.is_file()
                 and not any(part.startswith(".") for part in path.relative_to(extension).parts))
    for path in sorted(paths):
        digest.update(path.relative_to(ROOT).as_posix().encode() + b"\0")
        digest.update(path.read_bytes())
    return digest.hexdigest()


def checked_result(text, returncode):
    if returncode != 0:
        raise RuntimeError(f"Native extension gate exited with {returncode}")
    if re.search(r"^(?:FAIL!|SKIP\s*:|QFATAL\s*:|XFAIL\s*:|XPASS\s*:)", text, re.MULTILINE):
        raise RuntimeError("Native extension gate failed or skipped a required assertion")
    passed = set(re.findall(r"^PASS\s*:\s+\w+::(\w+)\(\)", text, re.MULTILINE))
    missing = CASES - passed
    found = set(re.findall(r"^(?:QINFO\s*:\s+\w+::\w+\(\)\s+)?(ORIEL_EXTENSION_[A-Z_]+_v1)\s*$",
                           text, re.MULTILINE)) & MARKERS
    if missing or found != MARKERS:
        raise RuntimeError(f"Incomplete native gate: missing cases {sorted(missing)}, "
                           f"markers {sorted(MARKERS - found)}")
    return {"passed": True, "marker": MARKER, "markers": sorted(found),
            "tests": sorted(passed - {"initTestCase", "cleanupTestCase"})}


def write_report(path, report):
    temporary = path.with_suffix(".tmp")
    temporary.write_text(json.dumps(report, indent=2, sort_keys=True) + "\n")
    temporary.replace(path)


def isolated_environment(qt, runtime):
    env = dict(os.environ)
    # Neither a caller's old SDK nor relaxed Chromium flags may satisfy this gate.
    for key in ("QTWEBENGINE_CHROMIUM_FLAGS", "QTWEBENGINE_DISABLE_SANDBOX",
                "QTWEBENGINEPROCESS_PATH", "QTWEBENGINE_RESOURCES_PATH", "QTWEBENGINE_LOCALES_PATH",
                "QTWEBENGINE_REMOTE_DEBUGGING", "QT_MESSAGE_PATTERN",
                "QML_IMPORT_PATH", "QML2_IMPORT_PATH", "QT_QPA_PLATFORM_PLUGIN_PATH"):
        env.pop(key, None)
    for key, name in (("XDG_DATA_HOME", "data"), ("XDG_CONFIG_HOME", "config"),
                      ("XDG_CACHE_HOME", "cache"), ("XDG_RUNTIME_DIR", "run"),
                      ("TMPDIR", "tmp"), ("TEMP", "tmp"), ("TMP", "tmp")):
        path = runtime / name
        path.mkdir(parents=True, exist_ok=True, mode=0o700)
        env[key] = str(path)
    env.update(ORIEL_EXTENSION_TEST_ROOT=str(runtime), QT_PLUGIN_PATH=str(qt / "plugins"),
               PATH=str(qt / "bin") + os.pathsep + env.get("PATH", ""))
    if platform.system() == "Linux":
        env.update(QT_QPA_PLATFORM="offscreen", QT_QUICK_BACKEND="software",
                   LD_LIBRARY_PATH=str(qt / "lib"))
    elif platform.system() == "Darwin":
        env.update(DYLD_FRAMEWORK_PATH=str(qt / "lib"), DYLD_LIBRARY_PATH=str(qt / "lib"))
    return env


def run(args, work, env, log, timeout):
    print("Running:", " ".join(str(arg) for arg in args), flush=True)
    with log.open("wb") as stream:
        result = subprocess.run([str(arg) for arg in args], cwd=work, env=env,
                                stdout=stream, stderr=subprocess.STDOUT, timeout=timeout, check=False)
    if result.returncode:
        print(log.read_text(errors="replace")[-16000:], file=sys.stderr)
        raise RuntimeError(f"Command failed ({result.returncode}); see {log}")
    return result.returncode


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--qt-root", required=True, type=Path)
    parser.add_argument("--work-dir", required=True, type=Path)
    args = parser.parse_args()
    qt, work = args.qt_root.resolve(), args.work_dir.resolve()
    if qt == work or work.is_relative_to(qt) or qt.is_relative_to(work):
        raise RuntimeError("Verification work and Qt SDK must be separate trees")
    owner = work / ".oriel-extension-verification"
    if work.exists() and any(work.iterdir()) and not owner.is_file():
        raise RuntimeError(f"Refusing an unowned nonempty verification directory: {work}")
    work.mkdir(parents=True, exist_ok=True)
    owner.touch(exist_ok=True)
    report_path = work / "verification.json"
    report = {"schema": 1, "passed": False, "qt_root": str(qt), "source_sha256": source_digest()}
    write_report(report_path, report)
    try:
        for path in (qt / "bin/qt-cmake", ROOT / "engine/verification/CMakeLists.txt"):
            if not path.is_file():
                raise RuntimeError(f"Required native verification input is missing: {path}")
        version = subprocess.check_output([qt / "bin/qmake", "-query", "QT_VERSION"], text=True).strip()
        if version != "6.12.1":
            raise RuntimeError(f"Expected Qt 6.12.1; selected SDK reports {version}")
        env = isolated_environment(qt, work / "runtime")
        build = work / "build"
        flags = []
        if platform.system() == "Darwin":
            flags = [f"-DCMAKE_OSX_ARCHITECTURES={platform.machine()}", "-DCMAKE_OSX_DEPLOYMENT_TARGET=14.4"]
        run([qt / "bin/qt-cmake", "-S", ROOT / "engine/verification", "-B", build, "-G", "Ninja",
             "-DCMAKE_BUILD_TYPE=Release", f"-DCMAKE_PREFIX_PATH={qt}",
             f"-DQt6_DIR={qt / 'lib/cmake/Qt6'}", f"-DCMAKE_BUILD_RPATH={qt / 'lib'}", *flags],
            work, env, work / "configure.log", 600)
        run(["cmake", "--build", build, "--parallel", "2", "--target", "oriel-extension-engine-test"],
            work, env, work / "build.log", 600)
        binary = build / "oriel-extension-engine-test"
        runtime_log = work / "runtime.log"
        exitcode = run([binary, "-o", "-,txt"], work, env, runtime_log, 300)
        report.update(checked_result(runtime_log.read_text(errors="replace"), exitcode))
        report.update(qt_version=version, binary_sha256=hashlib.sha256(binary.read_bytes()).hexdigest())
        write_report(report_path, report)
        print(f"Native extension gate passed: {report_path}", flush=True)
    except (RuntimeError, OSError, subprocess.SubprocessError) as error:
        report.update(passed=False, error=str(error))
        write_report(report_path, report)
        raise


if __name__ == "__main__":
    try:
        main()
    except (RuntimeError, OSError, ValueError, subprocess.SubprocessError) as error:
        print(f"Native extension verification stopped: {error}", file=sys.stderr)
        sys.exit(1)
