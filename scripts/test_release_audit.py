"""Lockfile archive inventory regressions. All fixtures are local, synthetic crates."""

import hashlib
import io
import json
from pathlib import Path
import tarfile
import tempfile
import unittest
from unittest import mock

import release_audit as audit


class ArchiveInventoryTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.cache = self.root / "cargo/registry/cache/index-fixture"
        self.cache.mkdir(parents=True)
        self.report = self.root / "report"
        self.report.mkdir()
        env = mock.patch.dict("os.environ", {"CARGO_HOME": str(self.root / "cargo")})
        env.start()
        self.addCleanup(env.stop)

    def crate(self, files=None, name="testcrate", version="1.0.0", extra="", manifest_name=None):
        label = f"{name}-{version}"
        path = self.cache / f"{label}.crate"
        entries = {
            "Cargo.toml": f'[package]\nname="{manifest_name or name}"\nversion="{version}"\nlicense="MIT"\nrepository="https://github.com/example/testcrate"\n{extra}\n'.encode()
        }
        entries.update(files or {})
        with tarfile.open(path, "w:gz") as tar:
            for rel, data in entries.items():
                member = tarfile.TarInfo(f"{label}/{rel}")
                member.size = len(data)
                tar.addfile(member, io.BytesIO(data))
        return {
            "name": name,
            "version": version,
            "source": "registry+https://github.com/rust-lang/crates.io-index",
            "checksum": hashlib.sha256(path.read_bytes()).hexdigest(),
        }

    def inventory(self, packages, resolved=(), metadata_rc=0, online=False):
        blockers = []
        with mock.patch.object(
            audit, "run", return_value=(metadata_rc, json.dumps({"packages": list(resolved)}))
        ):
            rows = audit.dependency_metadata(self.root, self.report, packages, online, blockers)
        return rows, blockers

    def test_locked_only_crate_inventoried(self):
        p = self.crate({"LICENSE-MIT": b"fixture license"})
        rows, blockers = self.inventory([p])
        self.assertEqual(blockers, [])
        self.assertEqual(len(rows), 1)
        self.assertFalse(rows[0]["in_cargo_metadata"])
        self.assertTrue(rows[0]["archive_verified"])
        notice = rows[0]["notices"][0]
        self.assertEqual((self.report / notice["file"]).read_bytes(), b"fixture license")
        self.assertEqual(notice["sha256"], hashlib.sha256(b"fixture license").hexdigest())

    def test_license_directory_and_explicit_nested_file(self):
        p = self.crate(
            {
                "LICENSES/MIT.txt": b"MIT fixture",
                "docs/terms.txt": b"custom fixture",
                "src/vendor/LICENSE": b"not crate license",
            },
            extra='license-file="docs/terms.txt"',
        )
        rows, blockers = self.inventory([p], [p])
        self.assertEqual(blockers, [])
        self.assertTrue(rows[0]["in_cargo_metadata"])
        self.assertEqual(
            {x["crate_path"] for x in rows[0]["notices"]}, {"LICENSES/MIT.txt", "docs/terms.txt"}
        )
        self.assertEqual(rows[0]["other_license_paths"], ["src/vendor/LICENSE"])

    def test_missing_license_remains_blocked(self):
        vcs = {"git": {"sha1": "a" * 40}, "path_in_vcs": "crate"}
        p = self.crate(
            {
                "src/vendor/LICENSE": b"unrelated",
                "NOTICE": b"notice only",
                ".cargo_vcs_info.json": json.dumps(vcs).encode(),
            }
        )
        rows, blockers = self.inventory([p], [p])
        self.assertEqual(rows[0]["crate_vcs_info_unverified"], vcs)
        self.assertTrue(any(x.startswith("No local license text collected:") for x in blockers))
        self.assertEqual([x["crate_path"] for x in rows[0]["notices"]], ["NOTICE"])

    def test_bad_checksum_rejected(self):
        p = self.crate({"LICENSE": b"fixture"})
        p["checksum"] = "0" * 64
        rows, blockers = self.inventory([p])
        self.assertEqual(rows, [])
        self.assertTrue(any("not inventoried" in x for x in blockers))

    def test_path_escape_rejected(self):
        p = self.crate({"../LICENSE": b"bad"})
        rows, blockers = self.inventory([p])
        self.assertEqual(rows, [])
        self.assertTrue(any("unexpected path" in x for x in blockers))
        self.assertFalse((self.root / "LICENSE").exists())

    def test_wrong_manifest_rejected(self):
        p = self.crate({"LICENSE": b"fixture"}, manifest_name="wrong")
        rows, blockers = self.inventory([p])
        self.assertEqual(rows, [])
        self.assertTrue(any("identity differs" in x for x in blockers))

    def test_metadata_failure_still_blocked(self):
        p = self.crate({"LICENSE": b"fixture"})
        rows, blockers = self.inventory([p], metadata_rc=101)
        self.assertEqual(len(rows), 1)
        self.assertTrue(any("Cargo metadata" in x for x in blockers))

    def test_symlink_output_rejected(self):
        p = self.crate({"LICENSES/MIT.txt": b"fixture"})
        outside = self.root / "outside"
        outside.mkdir()
        base = self.report / "rust-license-texts" / "testcrate-1.0.0"
        base.mkdir(parents=True)
        (base / "LICENSES").symlink_to(outside, target_is_directory=True)
        rows, blockers = self.inventory([p])
        self.assertEqual(rows, [])
        self.assertTrue(any("linked license output" in x for x in blockers))
        self.assertEqual(list(outside.iterdir()), [])

    def test_declared_license_missing_blocked(self):
        p = self.crate({"LICENSE": b"fixture"}, extra='license-file="missing.txt"')
        rows, blockers = self.inventory([p])
        self.assertEqual(len(rows), 1)
        self.assertTrue(any("Declared license file not collected" in x for x in blockers))

    def test_online_missing_archive_download_verified(self):
        p = self.crate({"LICENSE": b"fixture"})
        archive = self.cache / "testcrate-1.0.0.crate"
        payload = archive.read_bytes()
        archive.unlink()

        class Response(io.BytesIO):
            def geturl(self):
                return "https://static.crates.io/crates/testcrate/testcrate-1.0.0.crate"

        with mock.patch.object(
            audit.urllib.request, "urlopen", return_value=Response(payload)
        ) as request:
            rows, blockers = self.inventory([p], online=True)
        self.assertEqual(blockers, [])
        self.assertEqual(len(rows), 1)
        request.assert_called_once_with(
            "https://static.crates.io/crates/testcrate/testcrate-1.0.0.crate", timeout=30
        )

    def test_online_bad_download_rejected(self):
        p = self.crate({"LICENSE": b"fixture"})
        (self.cache / "testcrate-1.0.0.crate").unlink()

        class Response(io.BytesIO):
            def geturl(self):
                return "https://static.crates.io/crates/testcrate/testcrate-1.0.0.crate"

        with mock.patch.object(audit.urllib.request, "urlopen", return_value=Response(b"bad")):
            rows, blockers = self.inventory([p], online=True)
        self.assertEqual(rows, [])
        self.assertTrue(any("checksum differs" in x for x in blockers))


if __name__ == "__main__":
    unittest.main()
