"""Test inventory, source copying and provenance against real project trees."""

from contextlib import redirect_stdout
import hashlib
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

import full_app_auth_qt_test as auth
import performance_smoke as smoke
import source_inventory as inventory
from python_test_launcher import python_launcher
from source_inventory import MANIFEST, SourceInventoryError, source_files, source_provenance


SCRIPTS = Path(__file__).resolve().parent
PACKAGE = "qml/PackageSmoke.qml"
DRIVER = "scripts/fixtures/FullAppAuthSmoke.qml"
LINKER = "scripts/macos_linker.py"
COMMIT = "a" * 40
TREE = "b" * 40


class SourceInventoryTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.parent = Path(temporary.name).resolve()
        self.root = self.parent / "oriel source"
        self.root.mkdir()

    def write(self, name, content, executable=False):
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content)
        path.chmod(0o755 if executable else 0o644)
        return path

    def manifest(self, *names):
        entries = []
        for name in sorted(names):
            file = self.root / name
            data = file.read_bytes()
            entries.append({
                "path": name,
                "mode": "100755" if file.stat().st_mode & stat.S_IXUSR else "100644",
                "size": len(data),
                "sha256": hashlib.sha256(data).hexdigest(),
            })
        return {"schema_version": 1, "commit": COMMIT, "tree": TREE, "files": entries}

    def write_manifest(self, record):
        return self.write(MANIFEST, json.dumps(record) + "\n")

    def git(self, root, *args):
        return subprocess.run(
            ["git", *args], cwd=root, check=True, capture_output=True, text=True
        ).stdout.strip()

    def git_commit(self, root):
        self.git(
            root, "-c", "user.name=Fixture", "-c", "user.email=fixture@example.test",
            "-c", "commit.gpgSign=false", "commit", "-m", "fixture source"
        )

    def assert_inventory(self, names, origin, root=None):
        output = io.StringIO()
        with redirect_stdout(output):
            self.assertEqual(source_files(root or self.root), sorted(names))
        self.assertIn(f"({origin}): {len(names)} files", output.getvalue())

    def test_checkout_and_worktree_list_tracked_working_files_and_report_dirty_state(self):
        tracked = self.write("tracked file.py", "pass\n")
        self.git(self.root, "init", "-q")
        self.git(self.root, "add", tracked.name)
        self.git_commit(self.root)
        worktree = self.parent / "worktree"
        self.git(self.root, "worktree", "add", "--detach", str(worktree))
        self.assertTrue((worktree / ".git").is_file())
        self.assert_inventory([tracked.name], "Git index", worktree)
        self.assertFalse(source_provenance(worktree)["sourceDirty"])
        tracked.write_text("# working edit\n")
        self.write_manifest({"deliberately": "invalid"})
        self.assert_inventory([tracked.name], "Git index")
        self.assertEqual(source_provenance(self.root), {
            "sourceRevision": self.git(self.root, "rev-parse", "HEAD"),
            "sourceTree": self.git(self.root, "rev-parse", "HEAD^{tree}"),
            "sourceDirty": True,
        })

    def test_identity_git_drains_large_status_without_retaining_the_listing(self):
        launcher = python_launcher(
            "import os,sys\n"
            "sys.stderr.buffer.write(b'diagnostic' * 100000)\n"
            "sys.stdout.buffer.write(b' M fixture\\n' * 100000)\n"
            "sys.exit(int(os.environ['GIT_FIXTURE_EXIT']))\n"
        )
        self.write("git", launcher, executable=True)
        env = {"PATH": str(self.root) + os.pathsep + os.environ["PATH"], "GIT_FIXTURE_EXIT": "0"}
        with patch.dict(os.environ, env):
            result = inventory._identity_git(self.root, "status", "--porcelain", check_stop=lambda: None)
            self.assertEqual(result, b" ")
            with self.assertRaisesRegex(SourceInventoryError, "oversized identity"):
                inventory._identity_git(self.root, "rev-parse", "HEAD", check_stop=lambda: None)
            with patch.dict(os.environ, GIT_FIXTURE_EXIT="7"):
                with self.assertRaisesRegex(SourceInventoryError, "diagnostic") as caught:
                    inventory._identity_git(self.root, "status", "--porcelain", check_stop=lambda: None)
                self.assertLess(len(str(caught.exception)), 4500)

    def test_project_git_error_does_not_fall_back_to_valid_manifest(self):
        path = self.write("source.py", "pass\n")
        self.write_manifest(self.manifest(path.name))
        self.git(self.root, "init", "-q")
        self.git(self.root, "add", path.name)
        (self.root / ".git/index").write_text("invalid index\n")
        with self.assertRaisesRegex(SourceInventoryError, "Git ls-files -z failed"):
            source_files(self.root)
        (self.root / ".git/config").write_text("invalid config\n")
        with self.assertRaisesRegex(SourceInventoryError, "Git rev-parse --show-toplevel failed"):
            source_files(self.root)

    def test_export_inside_unrelated_repository_uses_manifest_only(self):
        self.git(self.parent, "init", "-q")
        name = "unlisted.py"
        self.write(name, "private fixture\n")
        self.git(self.parent, "add", str(self.root / name))
        tracked = self.write("source.py", "pass\n")
        self.write_manifest(self.manifest(tracked.name))
        self.assert_inventory([tracked.name], f"verified {MANIFEST}")
        self.assertEqual(source_provenance(self.root)["sourceManifestCommit"], COMMIT)
        (self.root / MANIFEST).unlink()
        with self.assertRaisesRegex(SourceInventoryError, "manifest is missing"):
            source_files(self.root)

    def test_malformed_schema_and_file_fields_fail(self):
        path = self.write("source.py", "pass\n")
        for changes, reason in (
            ({"schema_version": True}, "integer schema_version"),
            ({"schema_version": 2}, "integer schema_version"),
            ({"commit": COMMIT.upper()}, "lowercase commit and tree IDs"),
            ({"tree": True}, "lowercase commit and tree IDs"),
            ({"files": []}, "nonempty files list"),
            ({"extra": 1}, "exactly schema_version"),
        ):
            with self.subTest(changes=changes):
                self.write_manifest(self.manifest(path.name) | changes)
                with self.assertRaisesRegex(SourceInventoryError, reason):
                    source_files(self.root)
        for changes, reason in (
            ({"size": True}, "invalid size"),
            ({"size": -1}, "invalid size"),
            ({"mode": 100644}, "invalid Git mode"),
            ({"mode": "120000"}, "invalid Git mode"),
            ({"sha256": "X" * 64}, "invalid SHA-256"),
            ({"extra": 1}, "each file must have exactly"),
        ):
            with self.subTest(changes=changes):
                record = self.manifest(path.name)
                record["files"][0].update(changes)
                self.write_manifest(record)
                with self.assertRaisesRegex(SourceInventoryError, reason):
                    source_files(self.root)
        self.write(MANIFEST, '{"schema_version": 1, "schema_version": 1}')
        with self.assertRaisesRegex(SourceInventoryError, "duplicate JSON key"):
            source_files(self.root)

    def test_paths_must_be_safe_unique_and_sorted(self):
        original = self.write("source.py", "pass\n")
        for name in ("", "/secret", "../secret", "dir/../secret", "./file", "dir//file",
                     "file/", "C:/file", "dir\\file", "file\x00name", ".git/config", MANIFEST):
            with self.subTest(path=name):
                record = self.manifest(original.name)
                record["files"][0]["path"] = name
                self.write_manifest(record)
                with self.assertRaisesRegex(SourceInventoryError, "unsafe path|cannot list itself"):
                    source_files(self.root)
        other = self.write("another.py", "pass\n")
        for names, reason in (([original.name, original.name], "duplicate path"),
                              ([original.name, other.name], "sorted by path")):
            with self.subTest(names=names):
                record = self.manifest(*names)
                record["files"].reverse()
                self.write_manifest(record)
                with self.assertRaisesRegex(SourceInventoryError, reason):
                    source_files(self.root)

    def test_exact_spelling_is_checked_in_the_directory_used_for_each_lookup(self):
        self.write("Sources/Cargo.lock", "contents\n")
        original_open = os.open
        for declared, actual, incorrect_path in (
            ("sources", "Sources", "sources/Cargo.lock"),
            ("cargo.lock", "Cargo.lock", "Sources/cargo.lock"),
        ):
            with self.subTest(path=incorrect_path):
                record = self.manifest("Sources/Cargo.lock")
                record["files"][0]["path"] = incorrect_path
                self.write_manifest(record)

                def aliased_open(name, flags, *, dir_fd=None):
                    # Model a successful case-insensitive lookup against these
                    # real files even when the test volume distinguishes case.
                    if dir_fd is not None and name == declared:
                        name = actual
                    return original_open(name, flags, dir_fd=dir_fd)

                with patch.object(inventory.os, "open", side_effect=aliased_open):
                    with self.assertRaisesRegex(SourceInventoryError, "no entry with exact spelling"):
                        source_files(self.root)

    def test_case_insensitive_volume_rejects_alias_records_and_case_only_rename(self):
        lockfile = self.write("Cargo.lock", "contents\n")
        lower = self.root / "cargo.lock"
        if not lower.is_file():
            self.skipTest("temporary volume distinguishes case")
        record = self.manifest(lockfile.name)
        alias = record["files"][0] | {"path": lower.name}
        self.write_manifest(record | {"files": [*record["files"], alias]})
        with self.assertRaisesRegex(SourceInventoryError, "no entry with exact spelling"):
            source_files(self.root)
        self.write_manifest(record)
        temporary = self.root / "renaming"
        lockfile.rename(temporary)
        temporary.rename(lower)
        with self.assertRaisesRegex(SourceInventoryError, "no entry with exact spelling"):
            source_files(self.root)

    def test_missing_file_changed_size_bytes_or_executable_class_are_rejected(self):
        path = self.write(LINKER, "original\n", executable=True)
        self.write_manifest(self.manifest(LINKER))
        path.chmod(0o700)
        self.assert_inventory([LINKER], f"verified {MANIFEST}")
        path.chmod(0o644)
        with self.assertRaisesRegex(SourceInventoryError, "executable mode mismatch"):
            source_files(self.root)
        self.write(LINKER, "short\n", executable=True)
        with self.assertRaisesRegex(SourceInventoryError, "byte size mismatch"):
            source_files(self.root)
        self.write(LINKER, "modified\n", executable=True)
        with self.assertRaisesRegex(SourceInventoryError, "SHA-256 mismatch"):
            source_files(self.root)
        path.unlink()
        with self.assertRaisesRegex(SourceInventoryError, "cannot read.*macos_linker.py"):
            source_files(self.root)

    def test_symlink_components_and_nonregular_files_are_rejected(self):
        path = self.write("code/source.py", "pass\n")
        manifest = self.write_manifest(self.manifest("code/source.py"))
        moved = self.parent / "outside"
        path.parent.rename(moved)
        path.parent.symlink_to(moved, target_is_directory=True)
        with self.assertRaisesRegex(SourceInventoryError, "without symlinks"):
            source_files(self.root)
        path.parent.unlink()
        path.parent.mkdir()
        path.symlink_to(moved / path.name)
        with self.assertRaisesRegex(SourceInventoryError, "without symlinks"):
            source_files(self.root)
        path.unlink()
        os.mkfifo(path)
        with self.assertRaisesRegex(SourceInventoryError, "expected a regular file"):
            source_files(self.root)
        manifest.rename(moved / MANIFEST)
        manifest.symlink_to(moved / MANIFEST)
        with self.assertRaisesRegex(SourceInventoryError, "cannot read the manifest"):
            source_files(self.root)
        observed = source_provenance(self.root)
        self.assertFalse(observed["sourceManifestVerified"])
        self.assertNotIn("sourceManifestDeclaredCommit", observed)

    def test_auth_copies_only_verified_sources_and_keeps_the_executable(self):
        original = self.write(PACKAGE, "original package smoke\n")
        driver = self.write(DRIVER, "auth smoke\n")
        linker = self.write(LINKER, "linker\n", executable=True)
        self.write_manifest(self.manifest(PACKAGE, DRIVER, LINKER))
        self.write("profiles/private-data", "a disposable unlisted fixture\n")
        self.write(".build-tools/download", "generated\n")
        destination = self.parent / "copy"
        destination.mkdir()
        with patch.object(auth, "ROOT", self.root), redirect_stdout(io.StringIO()):
            auth.copy_sources(destination)
            copied = sorted(
                path.relative_to(destination).as_posix()
                for path in destination.rglob("*")
                if path.is_file()
            )
            self.assertEqual(copied, sorted([PACKAGE, DRIVER, LINKER]))
            self.assertEqual((destination / PACKAGE).read_bytes(), driver.read_bytes())
            self.assertEqual(original.read_text(), "original package smoke\n")
            self.assertEqual((destination / LINKER).stat().st_mode, linker.stat().st_mode)
            original.write_text("modified package smoke\n")
            unchanged = self.parent / "empty"
            unchanged.mkdir()
            with self.assertRaisesRegex(SourceInventoryError, "unchanged archived source"):
                auth.copy_sources(unchanged)
            self.assertEqual(list(unchanged.iterdir()), [])
            self.write_manifest(self.manifest(PACKAGE, LINKER))
            with self.assertRaisesRegex(SourceInventoryError, "missing required files: .*FullAppAuthSmoke.qml"):
                auth.copy_sources(unchanged)
            self.assertEqual(list(unchanged.iterdir()), [])

    def assert_auth_rejects_copy_change(self, interfere, reason):
        self.write(PACKAGE, "original package smoke\n")
        driver = self.write(DRIVER, "auth smoke\n")
        self.write(LINKER, "linker\n", executable=True)
        self.write_manifest(self.manifest(PACKAGE, DRIVER, LINKER))
        destination = self.parent / "empty"
        destination.mkdir()
        verified = False
        copying = False
        original_verify = inventory._verify_files

        def verify_then_interfere(root, paths, destination=None):
            nonlocal verified, copying
            if destination is None:
                original_verify(root, paths)
                verified = True
            else:
                self.assertTrue(verified)
                copying = True
                interfere(driver)
                original_verify(root, paths, destination)

        with patch.object(auth, "ROOT", self.root), patch.object(
            inventory, "_verify_files", side_effect=verify_then_interfere
        ):
            with self.assertRaisesRegex(SourceInventoryError, reason):
                auth.copy_sources(destination)
        self.assertTrue(copying)
        self.assertEqual(list(destination.iterdir()), [])
        self.assertEqual(list(self.parent.glob(".source-copy-*")), [])
        self.assertEqual((self.root / PACKAGE).read_text(), "original package smoke\n")

    def test_auth_rejects_symlink_substituted_after_archive_verification(self):
        unlisted = self.parent / "unlisted"
        unlisted.mkdir()
        (unlisted / "FullAppAuthSmoke.qml").write_text("auth smoke\n")

        def substitute(driver):
            driver.parent.rename(self.parent / "original-driver")
            driver.parent.symlink_to(unlisted, target_is_directory=True)

        self.assert_auth_rejects_copy_change(substitute, "without symlinks")

    def test_auth_rejects_changed_bytes_after_archive_verification(self):
        self.assert_auth_rejects_copy_change(
            lambda driver: driver.write_text("fake smoke\n"), "SHA-256 mismatch"
        )

    def test_auth_checks_the_bytes_read_from_the_open_copy_descriptor(self):
        self.write(PACKAGE, "original package smoke\n")
        driver = self.write(DRIVER, "auth smoke\n")
        self.write_manifest(self.manifest(PACKAGE, DRIVER))
        destination = self.parent / "empty"
        destination.mkdir()
        original_copy = inventory._copy_regular_file

        def mutate_open_file(source, info, entry, target):
            if entry["path"] == DRIVER:
                self.assertEqual(os.fstat(source.fileno()).st_ino, driver.stat().st_ino)
                driver.write_text("fake smoke\n")
            return original_copy(source, info, entry, target)

        with patch.object(auth, "ROOT", self.root), patch.object(
            inventory, "_copy_regular_file", side_effect=mutate_open_file
        ):
            with self.assertRaisesRegex(SourceInventoryError, "SHA-256 mismatch"):
                auth.copy_sources(destination)
        self.assertEqual(list(destination.iterdir()), [])
        self.assertEqual(list(self.parent.glob(".source-copy-*")), [])

    def test_auth_rejects_file_removed_after_archive_verification(self):
        self.assert_auth_rejects_copy_change(Path.unlink, "cannot read .*FullAppAuthSmoke.qml")

    def test_auth_rejects_changed_mode_after_archive_verification(self):
        self.assert_auth_rejects_copy_change(
            lambda driver: driver.chmod(0o755), "executable mode mismatch"
        )

    def test_auth_checkout_copy_uses_edited_working_files(self):
        self.write(PACKAGE, "original package smoke\n")
        self.write(DRIVER, "auth smoke\n")
        self.write(LINKER, "linker\n", executable=True)
        removed = self.write("removed.py", "pass\n")
        self.git(self.root, "init", "-q")
        self.git(self.root, "add", ".")
        self.write(DRIVER, "edited working driver\n")
        self.write(LINKER, "edited working linker\n", executable=True)
        removed.unlink()
        self.write("unlisted.py", "pass\n")
        destination = self.parent / "copy"
        with patch.object(auth, "ROOT", self.root), redirect_stdout(io.StringIO()):
            auth.copy_sources(destination)
        self.assertEqual((destination / PACKAGE).read_text(), "edited working driver\n")
        self.assertEqual((destination / LINKER).read_text(), "edited working linker\n")
        self.assertTrue((destination / LINKER).stat().st_mode & stat.S_IXUSR)
        self.assertFalse((destination / "removed.py").exists())
        self.assertFalse((destination / "unlisted.py").exists())

    def test_runner_reports_archive_verification_and_declared_only_source_ids(self):
        binary = self.write("program", "binary fixture\n", executable=True)
        path = self.write("source.py", "pass\n")
        record = self.manifest(path.name)
        manifest = self.write_manifest(record)
        with patch.object(smoke, "ROOT", self.root):
            verified = smoke.provenance(binary, None, None)
            self.assertTrue(verified["sourceManifestVerified"])
            self.assertEqual(verified["sourceManifestCommit"], COMMIT)
            self.assertEqual(verified["sourceManifestTree"], TREE)
            self.assertEqual(
                verified["sourceManifestSha256"], hashlib.sha256(manifest.read_bytes()).hexdigest()
            )
            self.assertEqual(
                verified["binarySha256"], hashlib.sha256(binary.read_bytes()).hexdigest()
            )
            path.write_text("some local changes\n")
            changed = smoke.provenance(binary, None, None)
            self.assertFalse(changed["sourceManifestVerified"])
            self.assertEqual(changed["sourceRevision"], "unknown")
            self.assertEqual(changed["sourceManifestDeclaredCommit"], COMMIT)
            self.assertEqual(changed["sourceManifestDeclaredTree"], TREE)
            self.assertIn("byte size mismatch", changed["sourceManifestIntegrityReason"])
            self.assertNotIn("sourceManifestCommit", changed)
            self.assertNotIn("sourceManifestTree", changed)
            record["files"][0]["path"] = "../unsafe"
            self.write_manifest(record)
            unsafe = smoke.provenance(binary, None, None)
            self.assertIn("unsafe path", unsafe["sourceManifestIntegrityReason"])
            self.assertEqual(unsafe["sourceManifestDeclaredCommit"], COMMIT)
            self.write_manifest(record | {"tree": "not a tree ID"})
            partially_declared = smoke.provenance(binary, None, None)
            self.assertEqual(partially_declared["sourceManifestDeclaredCommit"], COMMIT)
            self.assertNotIn("sourceManifestDeclaredTree", partially_declared)
            manifest.write_text("this is invalid JSON\n")
            malformed = smoke.provenance(binary, None, None)
            self.assertFalse(malformed["sourceManifestVerified"])
            self.assertIn("invalid JSON", malformed["sourceManifestIntegrityReason"])
            self.assertNotIn("sourceManifestDeclaredCommit", malformed)
            manifest.unlink()
            missing = smoke.provenance(binary, None, None)
            self.assertFalse(missing["sourceManifestVerified"])
            self.assertEqual(missing["sourceRevision"], "unknown")
            self.assertIn("manifest is missing", missing["sourceManifestIntegrityReason"])

    def test_check_source_cli_uses_export_inventory_and_preserves_existing_exclusions(self):
        scripts = self.root / "scripts"
        scripts.mkdir()
        for script in ("check-source.py", "source_inventory.py"):
            shutil.copy2(SCRIPTS / script, scripts / script)
        first_party = self.write("first.py", "pass\n")
        vendor = self.write("assets/translation/vendor/fixture/skip.py", "unclosed vendor (\n")
        legal = self.write("legal/skip.py", "unclosed legal (\n")
        self.write("unlisted.py", "unclosed unlisted (\n")
        self.write_manifest(self.manifest(
            "scripts/check-source.py", "scripts/source_inventory.py", first_party.name,
            vendor.relative_to(self.root).as_posix(), legal.relative_to(self.root).as_posix(),
        ))
        command = [sys.executable, scripts / "check-source.py"]
        result = subprocess.run(command, capture_output=True, text=True, check=True)
        self.assertIn(f"Source inventory (verified {MANIFEST}): 5 files", result.stdout)
        self.assertIn("PASS: syntax checked in 3", result.stdout)
        first_party.write_text("# permitted local edit for an ordinary build\n")
        result = subprocess.run(command, capture_output=True, text=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("unchanged archived source", result.stderr)
        self.assertNotIn("PASS", result.stdout)


if __name__ == "__main__":
    unittest.main()
