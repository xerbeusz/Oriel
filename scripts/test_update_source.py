"""Exercise the archive updater on disposable source trees without running a Mac build."""

import ast
import hashlib
import importlib.util
import io
import json
import os
from pathlib import Path
import shutil
import stat
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
import zipfile


SCRIPTS = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location("oriel_update_source", SCRIPTS / "update-source.py")
updater = importlib.util.module_from_spec(spec)
spec.loader.exec_module(updater)
COMMIT = "a" * 40


def inventory(files):
    return {name: dict(mode=mode, size=len(data), sha=updater.object_hash("blob", data))
            for name, (mode, data) in files.items()}


class UpdateTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="oriel source update ")
        self.addCleanup(temporary.cleanup)
        self.directory = Path(temporary.name)
        self.root = self.directory / "existing export"
        self.root.mkdir()
        self.old = {
            "Cargo.toml": ("100644", b"[workspace]\n"),
            "qml/Main.qml": ("100644", b"old main\n"),
            "docs/obsolete.txt": ("100644", b"old documentation\n"),
            "scripts/source_inventory.py": ("100644", (SCRIPTS / "source_inventory.py").read_bytes()),
            "scripts/check-node.sh": ("100755", b"#!/bin/sh\nexit 0\n"),
            "scripts/build-macos.sh": ("100755", b"#!/bin/sh\nexit 0\n"),
        }
        self.new = dict(self.old)
        self.new["qml/Main.qml"] = ("100644", b"new main\n")
        self.new["assets/new.txt"] = ("100644", b"new source asset\n")
        del self.new["docs/obsolete.txt"]
        self.baseline = inventory(self.old)
        self.tree = updater.tree_hash(inventory(self.new))
        self.write_files(self.root, self.old)
        (self.root / updater.MANIFEST).write_bytes(b"old manifest retained until update\n")
        for folder in ("target", ".build-tools", "dist"):
            (self.root / folder).mkdir()
            (self.root / folder / "cache").write_bytes(b"preserve this cache\n")
        self.archive = self.directory / "source.zip"
        self.write_zip()
        self.calls = []

    def write_files(self, root, files):
        for name, (mode, data) in files.items():
            target = root / name
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(data)
            target.chmod(int(mode, 8) & 0o777)

    def write_zip(self, files=None, additions=()):
        with zipfile.ZipFile(self.archive, "w", compression=zipfile.ZIP_DEFLATED) as archive:
            for name, (mode, data) in (files or self.new).items():
                info = zipfile.ZipInfo(f"Oriel-{COMMIT}/{name}")
                info.create_system, info.external_attr = 3, int(mode, 8) << 16
                archive.writestr(info, data)
            for name, mode in additions:
                info = zipfile.ZipInfo(name)
                info.create_system, info.external_attr = 3, mode << 16
                archive.writestr(info, b"untrusted extra entry")

    def get_tree(self, expected, _directory):
        self.calls.append(expected)
        return self.baseline

    def update(self, build=False):
        work = Path(tempfile.mkdtemp(dir=self.directory))
        return updater.update(self.root, self.archive, COMMIT, self.tree, work,
                              build=build, get_tree=self.get_tree)

    def assert_files(self, files):
        for name, (mode, data) in files.items():
            self.assertEqual((self.root / name).read_bytes(), data, name)
            self.assertEqual(bool((self.root / name).stat().st_mode & stat.S_IXUSR), mode == "100755", name)
        for folder in ("target", ".build-tools", "dist"):
            self.assertEqual((self.root / folder / "cache").read_bytes(), b"preserve this cache\n")

    def test_update_preserves_cache_writes_verified_manifest_and_is_idempotent(self):
        manifest = self.update()
        self.assert_files(self.new)
        self.assertFalse((self.root / "docs/obsolete.txt").exists())
        self.assertEqual(manifest, json.loads((self.root / updater.MANIFEST).read_bytes()))
        for item in manifest["files"]:
            self.assertEqual(item["sha256"], hashlib.sha256(self.new[item["path"]][1]).hexdigest())
        backups = list((self.root / ".oriel-update-backups").glob("source-*"))
        self.assertEqual(len(backups), 1)
        self.assertEqual((backups[0] / "files/qml/Main.qml").read_bytes(), self.old["qml/Main.qml"][1])
        self.calls.clear()
        self.update()
        self.assertFalse(self.calls, "An exact current source does not need baseline downloads")
        self.assertEqual(list((self.root / ".oriel-update-backups").glob("source-*")), backups)

    def test_current_delivered_export_reuses_verified_engine_after_ui_update(self):
        project = SCRIPTS.parent
        paths = [SCRIPTS / "build-webengine.py", SCRIPTS / "test_extension_engine.py",
                 *sorted((project / "engine").rglob("*"))]
        for path in paths:
            if path.is_file():
                self.old[path.relative_to(project).as_posix()] = ("100644", path.read_bytes())
        self.new.update({name: value for name, value in self.old.items()
                         if name.startswith("engine/") or name in
                         {"scripts/build-webengine.py", "scripts/test_extension_engine.py"}})
        self.new["engine/verification/fixtures/README.md"] = ("100644", b"Updated fixture documentation\n")
        self.write_files(self.root, self.old)
        self.baseline = inventory(self.old)
        self.tree = updater.tree_hash(inventory(self.new))
        self.write_zip()
        self.assertFalse((self.root / ".git").exists())

        spec = importlib.util.spec_from_file_location("export_engine_gate", self.root / "scripts/test_extension_engine.py")
        gate = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(gate)
        proof_digest = gate.source_digest()
        # A local filesystem sidecar is outside the runtime fixture inputs.
        (self.root / "engine/verification/extension/.DS_Store").write_bytes(b"local metadata")
        self.assertEqual(gate.source_digest(), proof_digest)
        recipe = json.loads((self.root / "engine/source.json").read_text())
        for name in ("qtwebengine", "chromium"):
            recipe[name]["patch_sha256"] = hashlib.sha256(
                (self.root / "engine" / recipe[name]["patch"]).read_bytes()).hexdigest()
        work = (self.root / ".build-tools/extension-engine").resolve()
        sdk = work / "oriel-engine-sdk/fixture/sdk"
        (sdk / "bin").mkdir(parents=True)
        (sdk / "bin/qmake").write_text("#!/usr/bin/env python3\nfrom pathlib import Path\n"
                                       "print(Path(__file__).resolve().parents[1])\n")
        (sdk / "bin/qmake").chmod(0o755)
        library = sdk / "engine.so"
        library.write_bytes(b"verified fixture engine")
        owner = work / ".oriel-engine-work.json"
        owner.write_text(json.dumps({"owner": "oriel-webengine", "schema": 1}))
        # Read the production flags without executing the build supervisor.
        module = ast.parse((SCRIPTS / "build-webengine.py").read_text())
        flags = next(ast.literal_eval(node.value) for node in module.body if isinstance(node, ast.Assign)
                     and any(isinstance(target, ast.Name) and target.id == "FEATURES" for target in node.targets))
        record = {
            "schema": 1, "state": "ready", "sdk": str(sdk),
            "recipe": {"source": recipe, "host": gate.platform.system(),
                       "arch": gate.platform.machine(), "flags": flags},
            "verification": {"passed": True, "qt_root": str(sdk), "source_sha256": proof_digest,
                             "markers": sorted(gate.MARKERS), "tests": sorted(gate.CASES)},
            "files": [{"path": "engine.so", "sha256": hashlib.sha256(library.read_bytes()).hexdigest()}],
        }
        ready = sdk.parent / "ready.json"
        ready.write_text(json.dumps(record))
        unchanged = ready.read_bytes(), library.stat().st_ino
        command = [sys.executable, str(self.root / "scripts/build-webengine.py"),
                   "--work-dir", str(work), "--select-only"]
        self.assertEqual(subprocess.check_output(command, text=True).strip(), str(sdk))

        delivered_tree = "c47c1979294386211c4c8d4b549a20a15b69a7fd"
        def delivered_baseline(tree, _directory):
            self.assertEqual(tree, delivered_tree, "The current delivered version must be recognized first")
            return self.baseline

        temporary = Path(tempfile.mkdtemp(dir=self.directory))
        updater.update(self.root, self.archive, COMMIT, self.tree, temporary, get_tree=delivered_baseline)
        self.assertEqual(subprocess.check_output(command, text=True).strip(), str(sdk))
        self.assertEqual((ready.read_bytes(), library.stat().st_ino), unchanged)
        self.assertFalse((work / "build.log").exists(), "Cache selection unexpectedly started a build")
        self.assertEqual((self.root / "qml/Main.qml").read_bytes(), self.new["qml/Main.qml"][1])

    def test_local_edit_and_new_path_collision_are_rejected_before_replacement(self):
        for name in ("qml/Main.qml", "assets/new.txt"):
            with self.subTest(path=name):
                target = self.root / name
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_bytes(b"local work\n")
                with self.assertRaises(ValueError):
                    self.update()
                self.assertEqual(target.read_bytes(), b"local work\n")
                if name in self.old:
                    target.write_bytes(self.old[name][1])
                else:
                    target.unlink()
                self.assert_files(self.old)
                self.assertEqual((self.root / updater.MANIFEST).read_bytes(), b"old manifest retained until update\n")

    def test_byte_and_executable_mode_mismatch_cannot_pass_the_pinned_tree(self):
        for value in (("100644", b"tampered main\n"), ("100755", b"new main\n")):
            with self.subTest(value=value):
                changed = dict(self.new, **{"qml/Main.qml": value})
                self.write_zip(changed)
                with self.assertRaisesRegex(ValueError, "pinned Git tree"):
                    self.update()
                self.assert_files(self.old)

    def test_zip_paths_symlinks_reserved_paths_and_case_collisions_are_rejected(self):
        for path, mode in (
            (f"Oriel-{COMMIT}/../outside", 0o100644),
            (f"Oriel-{COMMIT}/.git/config", 0o100644),
            (f"Oriel-{COMMIT}/target/overwrite", 0o100644),
            (f"Oriel-{COMMIT}/assets/link", 0o120777),
            (f"Oriel-{COMMIT}/QML/another.qml", 0o100644),
            (f"wrong-prefix/another.txt", 0o100644),
        ):
            with self.subTest(path=path):
                self.write_zip(additions=[(path, mode)])
                with self.assertRaises((ValueError, OSError)):
                    self.update()
                self.assert_files(self.old)

    def test_symlinked_destination_parent_and_git_checkout_are_rejected(self):
        outside = self.directory / "unrelated"
        outside.mkdir()
        (outside / "keep").write_bytes(b"untouched")
        (self.root / "assets").symlink_to(outside, target_is_directory=True)
        with self.assertRaises(OSError):
            self.update()
        self.assertEqual(list(outside.iterdir()), [outside / "keep"])
        (self.root / "assets").unlink()
        (self.root / ".git").write_text("gitdir: elsewhere")
        with self.assertRaisesRegex(ValueError, "Git checkout"):
            self.update()
        self.assert_files(self.old)

    def test_partial_write_failure_restores_old_sources_and_manifest(self):
        replace, calls = os.replace, 0

        def fail_once(*args, **kwargs):
            nonlocal calls
            calls += 1
            if calls == 2:
                raise OSError("synthetic replacement failure")
            return replace(*args, **kwargs)

        with patch.object(updater.os, "replace", side_effect=fail_once):
            with self.assertRaisesRegex(OSError, "synthetic replacement failure"):
                self.update()
        self.assert_files(self.old)
        self.assertFalse((self.root / "assets/new.txt").exists())
        self.assertEqual((self.root / updater.MANIFEST).read_bytes(), b"old manifest retained until update\n")

    def test_backup_metadata_cannot_shadow_an_old_or_new_source_file(self):
        for existed in (False, True):
            with self.subTest(existed=existed):
                if existed:
                    self.old["update.json"] = ("100644", b"old source named update.json\n")
                    self.write_files(self.root, {"update.json": self.old["update.json"]})
                self.new["update.json"] = ("100644", b"new source named update.json\n")
                self.baseline = inventory(self.old)
                self.tree = updater.tree_hash(inventory(self.new))
                self.write_zip()
                replace, failed = os.replace, False

                def fail_before_manifest(*args, **kwargs):
                    nonlocal failed
                    if Path(args[0]).name == updater.MANIFEST and not failed:
                        failed = True
                        raise OSError("synthetic late replacement failure")
                    return replace(*args, **kwargs)

                with patch.object(updater.os, "replace", side_effect=fail_before_manifest):
                    with self.assertRaisesRegex(OSError, "synthetic late replacement failure"):
                        self.update()
                self.assert_files(self.old)
                self.assertEqual((self.root / "update.json").exists(), existed)
                self.assertFalse((self.root / "assets/new.txt").exists())
                self.assertEqual((self.root / updater.MANIFEST).read_bytes(), b"old manifest retained until update\n")

    def test_node_preflight_fails_before_mutation_and_build_uses_updated_source(self):
        with patch.object(updater.sys, "platform", "darwin"):
            with patch.object(updater.subprocess, "run", side_effect=subprocess.CalledProcessError(2, "node")):
                with self.assertRaises(subprocess.CalledProcessError):
                    self.update(build=True)
            self.assert_files(self.old)
            self.assertFalse((self.root / ".oriel-update-backups").exists())
            phases = []

            def observe(command, **kwargs):
                phases.append(Path(command[1]).name)
                if phases[-1] == "check-node.sh":
                    self.assert_files(self.old)
                else:
                    self.assertEqual(phases[-1], "build-macos.sh")
                    self.assertEqual(kwargs["cwd"], self.root)
                    self.assert_files(self.new)

            with patch.object(updater.subprocess, "run", side_effect=observe):
                self.update(build=True)
            self.assertEqual(phases, ["check-node.sh", "build-macos.sh"])

    def test_baseline_tree_rejects_truncation_or_changed_inventory(self):
        expected = updater.tree_hash(self.baseline)
        record = {"sha": expected, "truncated": False,
                  "tree": [dict(path=n, type="blob", **e) for n, e in self.baseline.items()]}
        for mode in ("valid", "truncated", "changed"):
            with self.subTest(mode=mode):
                value = json.loads(json.dumps(record))
                if mode == "truncated":
                    value["truncated"] = True
                elif mode == "changed":
                    value["tree"][0]["sha"] = "0" * 40

                def local_download(_url, target, _limit):
                    target.write_text(json.dumps(value))

                work = Path(tempfile.mkdtemp(dir=self.directory))
                with patch.object(updater, "download", side_effect=local_download):
                    if mode == "valid":
                        self.assertEqual(updater.fetch_tree(expected, work), self.baseline)
                    else:
                        with self.assertRaises(ValueError):
                            updater.fetch_tree(expected, work)

    def test_download_checks_redirect_scheme_size_and_overall_deadline(self):
        for mode in ("valid", "scheme", "size", "deadline"):
            with self.subTest(mode=mode):
                response = io.BytesIO(b"fixture bytes")
                response.url = "http://api.github.com/tree" if mode == "scheme" else "https://api.github.com/tree"
                target = self.directory / (mode + ".download")
                times = [0, 121] if mode == "deadline" else [0, 1]
                with patch.object(updater.urllib.request, "urlopen", return_value=response), \
                        patch.object(updater.time, "monotonic", side_effect=times):
                    if mode == "valid":
                        updater.download("https://api.github.com/tree", target, 64)
                        self.assertEqual(target.read_bytes(), b"fixture bytes")
                    else:
                        with self.assertRaises(ValueError):
                            updater.download("https://api.github.com/tree", target, 4 if mode == "size" else 64)

    def test_old_python_bootstrap_reexecutes_supported_interpreter_for_the_build(self):
        # macOS CLT may put Python 3.9 ahead of an installed supported version.
        ast.parse((SCRIPTS / "update-source.py").read_text(), feature_version=(3, 9))
        with patch.dict(os.environ), patch.object(updater.sys, "version_info", (3, 9)), \
                patch.object(updater.sys, "executable", "/usr/bin/python3"), \
                patch.object(updater.shutil, "which", return_value="/opt/homebrew/bin/python3"), \
                patch.object(updater.subprocess, "run", return_value=subprocess.CompletedProcess([], 0)), \
                patch.object(updater.os, "execve", side_effect=RuntimeError("reexecuted")) as execute:
            os.environ.pop("ORIEL_PYTHON", None)
            with self.assertRaisesRegex(RuntimeError, "reexecuted"):
                updater.require_python()
            command, arguments, environment = execute.call_args.args
            self.assertEqual(command, "/opt/homebrew/bin/python3")
            self.assertEqual(arguments[:2], [command, str(SCRIPTS / "update-source.py")])
            self.assertEqual(environment["ORIEL_PYTHON"], command)

    def test_explicit_unsupported_python_is_not_replaced_by_an_implicit_choice(self):
        with patch.dict(os.environ, {"ORIEL_PYTHON": "/explicit/python"}), \
                patch.object(updater.sys, "version_info", (3, 9)), \
                patch.object(updater.shutil, "which", return_value="/explicit/python") as locate, \
                patch.object(updater.subprocess, "run", return_value=subprocess.CompletedProcess([], 1)), \
                patch.object(updater.os, "execve") as execute:
            with self.assertRaisesRegex(ValueError, "Python 3.11"):
                updater.require_python()
            locate.assert_called_once_with("/explicit/python")
            execute.assert_not_called()

    @unittest.skipUnless(shutil.which("git"), "Cross-check requires Git")
    def test_tree_algorithm_matches_git_for_the_actual_committed_project(self):
        repo = SCRIPTS.parent
        if not (repo / ".git").exists():
            self.skipTest("This source export has no Git object database")
        rows = subprocess.check_output(["git", "ls-tree", "-r", "-z", "HEAD"], cwd=repo)
        files = {}
        for row in rows.split(b"\0"):
            if row:
                header, name = row.split(b"\t", 1)
                mode, kind, sha = header.decode().split()
                self.assertEqual(kind, "blob")
                files[name.decode()] = dict(mode=mode, sha=sha)
        expected = subprocess.check_output(["git", "rev-parse", "HEAD^{tree}"], cwd=repo).decode().strip()
        self.assertEqual(updater.tree_hash(files), expected)


if __name__ == "__main__":
    unittest.main()
