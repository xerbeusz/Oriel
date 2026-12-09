"""Exercise the installed-app transaction on disposable directories, without macOS."""

from pathlib import Path
import shlex
import subprocess
import tempfile
import unittest


SCRIPT = Path(__file__).with_name("update-installed-macos.sh")
SOURCE = SCRIPT.read_text()
FUNCTIONS = SOURCE.rsplit('\noriel_main "$@"\n', 1)[0]


def shell_variables(values):
    return "\n".join(f"{key}={shlex.quote(str(value))}" for key, value in values.items())


class InstalledUpdateTests(unittest.TestCase):
    def run_transaction(self, signature, *, missing_candidate=False, expected=0):
        with tempfile.TemporaryDirectory(prefix="oriel transaction ") as temporary:
            root = Path(temporary)
            target = root / "User Apps" / "Oriel Browser.app"
            stage = target.parent / ".oriel-install.unique"
            backup = target.parent / ".oriel-backup.unique"
            old = backup / target.name
            download = root / "download temporary"
            target.mkdir(parents=True)
            (target / "version").write_text("old")
            for path in (stage, backup, download):
                path.mkdir()
            if not missing_candidate:
                (stage / "ready.app").mkdir()
                (stage / "ready.app/version").write_text("new")
            script = FUNCTIONS + "\n" + shell_variables(dict(
                oriel_target=target, oriel_stage=stage, oriel_backup_dir=backup,
                oriel_old=old, oriel_tmp=download))
            if not missing_candidate:
                script += '\noriel_candidate_identity="$(oriel_identity "$oriel_stage/ready.app")"\n'
            script += "\noriel_check_signature() { " + signature + "; }\noriel_replace_bundle\n"
            result = subprocess.run(["bash"], input=script, text=True, capture_output=True)
            self.assertEqual(result.returncode, expected, result.stderr)
            self.assertTrue(target.is_dir(), "Current app vanished")
            self.assertEqual((target / "version").read_text(), "new" if expected == 0 else "old")
            if expected == 0:
                self.assertEqual((old / "version").read_text(), "old")
            self.assertFalse(stage.exists(), "Stage was not cleaned")
            self.assertFalse(download.exists(), "Download temporary directory was not cleaned")

    def test_successful_replacement_keeps_old_application(self):
        self.run_transaction("return 0")

    def test_post_install_verification_failure_restores_old_application(self):
        self.run_transaction("return 7", expected=7)

    def test_second_rename_failure_restores_old_application(self):
        self.run_transaction("return 0", missing_candidate=True, expected=1)

    def test_termination_during_verification_restores_old_application(self):
        self.run_transaction('kill -TERM "$$"', expected=143)

    def test_concurrent_replacement_is_preserved_with_recovery_files(self):
        with tempfile.TemporaryDirectory(prefix="oriel concurrent ") as temporary:
            root = Path(temporary)
            target, stage, backup = root / "Oriel.app", root / "stage", root / "backup"
            target.mkdir()
            (target / "version").write_text("old")
            (stage / "ready.app").mkdir(parents=True)
            (stage / "ready.app/version").write_text("new")
            backup.mkdir()
            script = FUNCTIONS + "\n" + shell_variables(dict(
                oriel_target=target, oriel_stage=stage, oriel_backup_dir=backup,
                oriel_old=backup / "Oriel.app"))
            script += '''
oriel_candidate_identity="$(oriel_identity "$oriel_stage/ready.app")"
oriel_check_signature() { return 0; }
oriel_rename() {
  "$oriel_python" -c 'import os,sys; os.rename(sys.argv[1], sys.argv[2])' "$1" "$2"
  if [[ "$1" == "$oriel_target" && "$2" == "$oriel_old" ]]; then
    mkdir "$oriel_target"
    printf '%s' concurrent > "$oriel_target/version"
  fi
  return 0
}
oriel_replace_bundle
'''
            result = subprocess.run(["bash"], input=script, text=True, capture_output=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual((target / "version").read_text(), "concurrent")
            self.assertEqual((backup / "Oriel.app/version").read_text(), "old")
            self.assertEqual((stage / "ready.app/version").read_text(), "new")

    def test_physical_path_alias_is_rejected(self):
        check = SOURCE.split("<<'ORIEL_PATHS'\n", 1)[1].split("\nORIEL_PATHS", 1)[0]
        with tempfile.TemporaryDirectory(prefix="oriel aliases ") as temporary:
            root = Path(temporary)
            builds = root / "Oriel Builds"
            candidate = builds / "Oriel-new/Oriel Browser.app"
            candidate.mkdir(parents=True)
            alias = root / "alias"
            alias.symlink_to(builds, target_is_directory=True)
            result = subprocess.run([
                "python3", "-c", check, str(candidate), str(alias / "Oriel-new" / candidate.name),
                str(builds)], capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertTrue(candidate.is_dir())

    def test_missing_or_unpinned_identity_fails_before_platform_or_ui_calls(self):
        for args in ([], ["main", "b" * 40, "c" * 64], ["a" * 40, "b" * 40, "bad"]):
            with self.subTest(args=args):
                result = subprocess.run(["bash", str(SCRIPT), *args], capture_output=True, text=True)
                self.assertEqual(result.returncode, 2, result.stderr)
                self.assertNotIn("macOS", result.stderr)


if __name__ == "__main__":
    unittest.main()
