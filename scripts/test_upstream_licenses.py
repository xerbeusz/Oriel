"""Independent regressions for pinned upstream evidence; no live downloads."""

import hashlib
import json
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import release_audit as audit
import test_release_audit as fixture_module


class UpstreamTests(unittest.TestCase):
    def setUp(self):
        # Reuse the original synthetic-crate fixture without changing its assertions.
        self.fixture = fixture_module.ArchiveInventoryTests("test_missing_license_remains_blocked")
        self.fixture.setUp()
        self.addCleanup(self.fixture.doCleanups)
        self.root = self.fixture.root
        self.base = self.root / "legal/rust-upstream"
        self.base.mkdir(parents=True)
        self.data = b"fixture upstream license"
        self.vcs = {"git": {"sha1": "a" * 40}, "path_in_vcs": "crate"}
        self.package = self.fixture.crate({".cargo_vcs_info.json": json.dumps(self.vcs).encode()})
        self.key = "fixture/LICENSE"
        self.path = self.base / self.key
        self.path.parent.mkdir()
        self.path.write_bytes(self.data)
        self.spec = {
            **self.package,
            "license": "MIT",
            "license_file": None,
            "repository": "https://github.com/example/testcrate",
            "crate_vcs_info_unverified": self.vcs,
            "files": [self.key],
            "upstream_manifest": None,
            "candidate_license_choice": None,
            "provenance": "commit_recorded_in_checksum_verified_crate",
        }
        self.catalog = {
            "schema": 1,
            "packages": {"testcrate-1.0.0": self.spec},
            "files": {
                self.key: {
                    "repository": "example/testcrate",
                    "commit": "a" * 40,
                    "path": "LICENSE",
                    "url": "https://github.com/example/testcrate/blob/" + ("a" * 40) + "/LICENSE",
                    "git_blob_sha1": hashlib.sha1(
                        f"blob {len(self.data)}\0".encode() + self.data
                    ).hexdigest(),
                    "sha256": hashlib.sha256(self.data).hexdigest(),
                }
            },
        }

    def inventory(self, corrupt_catalog=False):
        data = json.dumps(self.catalog).encode()
        (self.base / "manifest.json").write_bytes(data)
        expected = "0" * 64 if corrupt_catalog else hashlib.sha256(data).hexdigest()
        with mock.patch.object(audit, "UPSTREAM_CATALOG_SHA256", expected):
            return self.fixture.inventory([self.package])

    def test_exact_upstream_notice_collected_but_not_approved(self):
        rows, blockers = self.inventory()
        self.assertEqual(blockers, [])
        (notice,) = rows[0]["notices"]
        self.assertEqual(notice["origin"], "upstream")
        self.assertIsNone(notice["crate_path"])
        self.assertEqual(notice["upstream_commit"], "a" * 40)
        self.assertEqual((self.fixture.report / notice["file"]).read_bytes(), self.data)
        self.assertTrue(rows[0]["upstream_license_evidence"]["manual_review_required"])

    def test_modified_notice_blocked(self):
        self.path.write_bytes(b"wrong")
        rows, blockers = self.inventory()
        self.assertTrue(any("Git blob mismatch" in b for b in blockers))
        self.assertTrue(any("No local license text" in b for b in blockers))
        self.assertEqual(rows[0]["notices"], [])

    def test_wrong_package_checksum_blocked(self):
        self.spec["checksum"] = "0" * 64
        rows, blockers = self.inventory()
        self.assertTrue(any("verified crate: checksum" in b for b in blockers))
        self.assertEqual(rows[0]["notices"], [])

    def test_wrong_commit_blocked(self):
        self.catalog["files"][self.key]["commit"] = "b" * 40
        rows, blockers = self.inventory()
        self.assertTrue(any("commit does not match" in b for b in blockers))
        self.assertEqual(rows[0]["notices"], [])

    def test_missing_evidence_blocked(self):
        self.path.unlink()
        rows, blockers = self.inventory()
        self.assertTrue(any("missing or oversized" in b for b in blockers))
        self.assertEqual(rows[0]["notices"], [])

    def test_modified_catalog_blocked(self):
        rows, blockers = self.inventory(corrupt_catalog=True)
        self.assertTrue(any("catalog digest mismatch" in b for b in blockers))
        self.assertEqual(rows[0]["notices"], [])

    def test_linked_evidence_blocked(self):
        outside = self.root / "outside"
        outside.write_bytes(self.data)
        self.path.unlink()
        self.path.symlink_to(outside)
        rows, blockers = self.inventory()
        self.assertTrue(any("linked upstream evidence" in b for b in blockers))
        self.assertEqual(rows[0]["notices"], [])

    def test_same_version_manifest_not_exact_published_commit(self):
        self.package = self.fixture.crate({})
        self.spec.update(
            checksum=self.package["checksum"],
            crate_vcs_info_unverified=None,
            upstream_manifest="fixture/Cargo.toml",
            provenance="same_version_upstream_manifest_published_commit_unknown",
        )
        content = b'[package]\nname="testcrate"\nversion="1.0.0"\nlicense="MIT"\nrepository="https://github.com/example/testcrate"\n'
        key = self.spec["upstream_manifest"]
        (self.base / key).write_bytes(content)
        self.spec["files"].append(key)
        self.catalog["files"][key] = {
            **self.catalog["files"][self.key],
            "path": "Cargo.toml",
            "git_blob_sha1": hashlib.sha1(f"blob {len(content)}\0".encode() + content).hexdigest(),
            "sha256": hashlib.sha256(content).hexdigest(),
        }
        rows, blockers = self.inventory()
        self.assertEqual(blockers, [])
        self.assertEqual(
            rows[0]["upstream_license_evidence"]["provenance"],
            "same_version_upstream_manifest_published_commit_unknown",
        )
        self.assertTrue(rows[0]["upstream_license_evidence"]["manual_review_required"])

    def test_wrong_upstream_manifest_version_blocked(self):
        self.package = self.fixture.crate({})
        self.spec.update(
            checksum=self.package["checksum"],
            crate_vcs_info_unverified=None,
            upstream_manifest="fixture/Cargo.toml",
            provenance="same_version_upstream_manifest_published_commit_unknown",
        )
        key = self.spec["upstream_manifest"]
        content = b'[package]\nname="testcrate"\nversion="2.0.0"\nlicense="MIT"\nrepository="https://github.com/example/testcrate"\n'
        (self.base / key).write_bytes(content)
        self.spec["files"].append(key)
        self.catalog["files"][key] = {
            **self.catalog["files"][self.key],
            "path": "Cargo.toml",
            "git_blob_sha1": hashlib.sha1(f"blob {len(content)}\0".encode() + content).hexdigest(),
            "sha256": hashlib.sha256(content).hexdigest(),
        }
        rows, blockers = self.inventory()
        self.assertTrue(any("upstream package manifest mismatch: version" in b for b in blockers))
        self.assertEqual(rows[0]["notices"], [])
