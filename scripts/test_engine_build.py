"""Focused build ownership, interruption and native-gate regressions; no SDK download."""

import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]


def load(name, filename):
    spec = importlib.util.spec_from_file_location(name, ROOT / "scripts" / filename)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


builder = load("engine_builder", "build-webengine.py")
gate = load("engine_gate", "test_extension_engine.py")


class DirectCommands:
    def __init__(self):
        self.calls = 0

    def run(self, args, cwd=None):
        self.calls += 1
        subprocess.run([str(a) for a in args], cwd=cwd, check=True, capture_output=True)


class EngineBuildTest(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name).resolve()

    def test_patch_reuses_exact_result_and_rejects_later_edits(self):
        repository = self.root / "source"
        repository.mkdir()
        commands = DirectCommands()
        commands.run(["git", "init", repository])
        commands.run(["git", "-C", repository, "config", "user.name", "Fixture"])
        commands.run(["git", "-C", repository, "config", "user.email", "fixture@invalid.test"])
        source = repository / "source.txt"
        source.write_text("original\n")
        commands.run(["git", "-C", repository, "add", "."])
        commands.run(["git", "-C", repository, "commit", "-m", "Fixture"])
        source.write_text("patched\n")
        change = self.root / "engine.patch"
        change.write_bytes(subprocess.check_output(["git", "-C", repository, "diff"]))
        source.write_text("original\n")
        builder.apply_patch(commands, repository, change)
        calls = commands.calls
        builder.apply_patch(commands, repository, change)
        self.assertEqual(commands.calls, calls)
        self.assertEqual(source.read_text(), "patched\n")
        source.write_text("later user edit\n")
        with self.assertRaisesRegex(RuntimeError, "preserved without reset"):
            builder.apply_patch(commands, repository, change)
        self.assertEqual(source.read_text(), "later user edit\n")

    def test_recipe_requires_both_real_patches_and_records_their_content(self):
        engine = self.root / "engine"
        (engine / "patches").mkdir(parents=True)
        manifest = json.loads((ROOT / "engine/source.json").read_text())
        (engine / "source.json").write_text(json.dumps(manifest))
        with patch.object(builder, "ROOT", self.root):
            with self.assertRaisesRegex(RuntimeError, "Missing or invalid"):
                builder.source_recipe()
            for name in ("qtwebengine", "chromium"):
                (engine / manifest[name]["patch"]).write_text(f"fixture-{name}\n")
            first, paths = builder.source_recipe()
            self.assertEqual(first["chromium"]["patch_sha256"], builder.sha256(paths["chromium"]))
            paths["chromium"].write_text("changed patch\n")
            second, _ = builder.source_recipe()
            self.assertNotEqual(first["chromium"]["patch_sha256"], second["chromium"]["patch_sha256"])
            paths["chromium"].write_text(" \n")
            with self.assertRaisesRegex(RuntimeError, "Missing or invalid"):
                builder.source_recipe()

    def test_unowned_directories_are_preserved(self):
        keep = self.root / "user-file"
        keep.write_text("keep")
        with self.assertRaisesRegex(RuntimeError, "not empty"):
            builder.own_work(self.root)
        with self.assertRaisesRegex(RuntimeError, "not empty"):
            builder.checkout(DirectCommands(), self.root, {})
        self.assertEqual(keep.read_text(), "keep")

    def test_sdk_is_copied_relocated_and_reused_without_changing_original(self):
        source = self.root / "input-sdk"
        (source / "bin").mkdir(parents=True)
        qmake = source / "bin/qmake"
        qmake.write_text("#!/usr/bin/env python3\nfrom pathlib import Path\n"
                         "print(Path(__file__).resolve().parents[1])\n")
        qmake.chmod(0o755)
        original_hash = builder.sha256(qmake)
        sdk = self.root / "owned-result/sdk"
        commands = DirectCommands()
        builder.copy_sdk(commands, source, sdk, "Linux")
        calls = commands.calls
        builder.copy_sdk(commands, source, sdk, "Linux")
        self.assertEqual(commands.calls, calls)
        self.assertEqual(builder.sha256(qmake), original_hash)
        self.assertFalse((source / "bin/qt.conf").exists())
        self.assertIn("Prefix=..", (sdk / "bin/qt.conf").read_text())

    def test_disk_reserve_terminates_the_running_child(self):
        pidfile = self.root / "child.pid"
        build = builder.Build(self.root, dict(os.environ))
        self.addCleanup(build.log.close)
        code = ("import os,time; from pathlib import Path; "
                f"Path({str(pidfile)!r}).write_text(str(os.getpid())); "
                "print('fixture child started', flush=True); os.close(1); os.close(2); time.sleep(20)")
        with patch.object(builder, "disk_guard", side_effect=[40 * builder.GIB, 9 * builder.GIB,
                                                             RuntimeError("reserve reached")]):
            with self.assertRaisesRegex(RuntimeError, "reserve reached"):
                build.run([sys.executable, "-c", code])
        with self.assertRaises(ProcessLookupError):
            os.kill(int(pidfile.read_text()), 0)
        self.assertFalse((self.root / "ready.json").exists())

    def test_install_manifest_rejects_symlink_ancestor_escape(self):
        sdk, build = self.root / "sdk", self.root / "build"
        sdk.mkdir()
        build.mkdir()
        outside = self.root / "outside"
        outside.mkdir()
        (outside / "lib.so").write_text("foreign")
        (sdk / "lib").symlink_to(outside, target_is_directory=True)
        (build / "install_manifest.txt").write_text(str(sdk / "lib/lib.so") + "\n")
        with self.assertRaisesRegex(RuntimeError, "escapes the SDK"):
            builder.engine_files(sdk, build)

    def test_sdk_cache_cannot_redirect_installation_to_the_input_sdk(self):
        source = self.root / "input-sdk"
        source.mkdir()
        sentinel = source / "original"
        sentinel.write_text("untouched")
        result = self.root / "result"
        result.mkdir()
        (result / "sdk").symlink_to(source, target_is_directory=True)
        builder.write_json(result / "sdk-copy.json", {"source": str(source)})
        with self.assertRaisesRegex(RuntimeError, "must not redirect"):
            builder.copy_sdk(DirectCommands(), source, result / "sdk", "Linux")
        self.assertEqual(sentinel.read_text(), "untouched")

    def test_mac_preflight_requires_an_executable_metal_toolchain(self):
        qt = self.root / "sdk"
        for name in ("bin/qt-configure-module", "lib/cmake/Qt6BuildInternals/Qt6BuildInternalsConfig.cmake",
                     "lib/cmake/Qt6Quick/Qt6QuickConfig.cmake", "lib/cmake/Qt6WebChannel/Qt6WebChannelConfig.cmake"):
            path = qt / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.touch()

        def metadata(args, cwd=None):
            if args[0] == qt / "bin/qmake":
                return "6.12.1"
            return {"xcodebuild": "Xcode 16.4\nBuild version fixture", "xcrun": "15.5",
                    "sysctl": str(16 * builder.GIB)}[args[0]]

        for mode in ("launcher-only", "execution-failed", "usable"):
            def execute(args, **kwargs):
                if args[0] == "sysctl":
                    return subprocess.CompletedProcess(args, 0, stdout="0", stderr="")
                if args[-1] == "--version":
                    text = "Apple metal version 32023.620" if mode == "usable" else "/Xcode/metal"
                    return subprocess.CompletedProcess(args, int(mode == "execution-failed"), stdout=text, stderr="")
                return subprocess.CompletedProcess(args, 0, stdout="/Xcode/metal", stderr="")

            with self.subTest(mode=mode), patch.object(builder.platform, "system", return_value="Darwin"), \
                    patch.object(builder.platform, "machine", return_value="arm64"), \
                    patch.object(builder, "output", side_effect=metadata), \
                    patch.object(builder, "tool_version", return_value="fixture tool"), \
                    patch.object(builder.shutil, "which", side_effect=lambda name: "/tools/" + name), \
                    patch.object(builder.importlib.util, "find_spec", return_value=True), \
                    patch.object(builder.subprocess, "run", side_effect=execute):
                if mode == "usable":
                    self.assertEqual(builder.preflight(qt, 2)[:3], ("Darwin", "arm64", 2))
                else:
                    with self.assertRaisesRegex(RuntimeError, "Metal compiler is not usable"):
                        builder.preflight(qt, 2)

    def test_gate_requires_real_cases_markers_and_no_failure_or_skip(self):
        success = "\n".join(f"PASS   : ExtensionEngineTest::{name}()" for name in sorted(gate.CASES))
        success += "\n" + gate.MARKER + "\n"
        success += "\n".join("QINFO  : ExtensionEngineTest::actionsAndStorage() " + marker
                              for marker in sorted(gate.MARKERS - {gate.MARKER})) + "\n"
        self.assertTrue(gate.checked_result(success, 0)["passed"])
        for value, code in (("Totals: 0 passed, 0 failed\n", 0), (success, 1),
                            (success.replace("PASS   : ExtensionEngineTest::signedCrx()", ""), 0),
                            (success.replace(gate.MARKER, ""), 0),
                            (success + "SKIP   : ExtensionEngineTest::signedCrx() unsupported\n", 0),
                            (success + "FAIL!  : ExtensionEngineTest::browserApi() failed\n", 0)):
            with self.subTest(value=value[-90:], code=code), self.assertRaises(RuntimeError):
                gate.checked_result(value, code)

    def test_selection_rejects_stale_gate_wrong_host_and_changed_engine(self):
        builder.own_work(self.root)
        sdk = self.root / "oriel-engine-sdk/fixture/sdk"
        (sdk / "bin").mkdir(parents=True)
        (sdk / "bin/qmake").write_text("#!/usr/bin/env python3\nfrom pathlib import Path\n"
                                       "print(Path(__file__).resolve().parents[1])\n")
        (sdk / "bin/qmake").chmod(0o755)
        library = sdk / "engine.so"
        library.write_text("verified engine")
        manifest = {"fixture": "pinned sources and patches"}
        record = {
            "schema": 1, "state": "ready", "sdk": str(sdk),
            "recipe": {"source": manifest, "host": builder.platform.system(),
                       "arch": builder.platform.machine(), "flags": builder.FEATURES},
            "verification": {"passed": True, "qt_root": str(sdk), "source_sha256": "current-gate",
                             "markers": sorted(gate.MARKERS), "tests": sorted(gate.CASES)},
            "files": [{"path": "engine.so", "sha256": builder.sha256(library)}],
        }
        ready = sdk.parent / "ready.json"
        with patch.object(builder, "verification_source_digest", return_value="current-gate"):
            builder.write_json(ready, record)
            self.assertEqual(builder.verified_sdk(self.root, manifest), sdk)
            for field, value in (("source_sha256", "old-gate"), ("tests", []), ("markers", [])):
                original = record["verification"][field]
                record["verification"][field] = value
                builder.write_json(ready, record)
                with self.assertRaisesRegex(RuntimeError, "No verified"):
                    builder.verified_sdk(self.root, manifest)
                record["verification"][field] = original
            native = record["recipe"]["arch"]
            record["recipe"]["arch"] = "foreign-architecture"
            builder.write_json(ready, record)
            with self.assertRaisesRegex(RuntimeError, "No verified"):
                builder.verified_sdk(self.root, manifest)
            record["recipe"]["arch"] = native
            builder.write_json(ready, record)
            library.write_text("modified after gate")
            with self.assertRaisesRegex(RuntimeError, "file changed"):
                builder.verified_sdk(self.root, manifest)
            self.assertEqual(library.read_text(), "modified after gate")

    def test_gate_isolates_sdk_and_browser_paths_without_disabling_sandbox(self):
        qt = self.root / "sdk"
        with patch.dict(os.environ, {"QTWEBENGINE_DISABLE_SANDBOX": "1",
                                     "QTWEBENGINE_CHROMIUM_FLAGS": "--ignore-certificate-errors",
                                     "QTWEBENGINEPROCESS_PATH": "/old-sdk/helper"}):
            env = gate.isolated_environment(qt, self.root / "runtime")
        self.assertNotIn("QTWEBENGINE_DISABLE_SANDBOX", env)
        self.assertNotIn("QTWEBENGINE_CHROMIUM_FLAGS", env)
        self.assertNotIn("QTWEBENGINEPROCESS_PATH", env)
        self.assertEqual(env.get("HOME"), os.environ.get("HOME"))
        self.assertEqual(env["QT_PLUGIN_PATH"], str(qt / "plugins"))
        self.assertTrue(Path(env["XDG_CACHE_HOME"]).is_relative_to(self.root / "runtime"))


if __name__ == "__main__":
    unittest.main()
