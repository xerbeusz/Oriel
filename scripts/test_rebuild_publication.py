"""Run the packager's real publication path with disposable files and Mac platform substitutes."""
import contextlib
import hashlib
import io
import json
import os
from pathlib import Path
import shutil
import sys
import tarfile
import tempfile
import unittest
from unittest.mock import patch
import zipfile

import macos_bundle as bundle
from pdf_render_fixture import PDFJS_HASHES
from validate_rebuild import AUTH_TESTS

SCRIPTS = Path(__file__).resolve().parent


@unittest.skipUnless(sys.version_info >= (3, 11) and shutil.which("cargo") and shutil.which("node"),
                     "publication integration launches the Python 3.11+ gate, ordinary Cargo and Node")
class PublicationTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="oriel publish ")
        self.addCleanup(temp.cleanup)
        root = self.root = Path(temp.name)
        src = self.src = root / "source"
        scripts = src / "scripts"
        scripts.mkdir(parents=True)
        for name in ["validate_rebuild", "source_inventory", "oriel_runtime_deploy", "pdf_render_fixture"]:
            shutil.copyfile(SCRIPTS / (name+".py"), scripts / (name+".py"))
        shutil.copyfile(SCRIPTS / "performance_smoke.py", scripts / "native.py")
        shutil.copyfile(SCRIPTS / "rebuild_fixtures.py", scripts / "objects.py")
        # Keep process supervision, result validation, Rust tests and verified
        # acquisition real. Only the Mac rendering job uses a synthetic result.
        (scripts / "performance_smoke.py").write_text(
            "from native import *\n"
            "if __name__ == '__main__':\n"
            " app=Path(sys.argv[sys.argv.index('--app')+1]); binary=app/'Contents/MacOS/oriel-browser'\n"
            " if binary.read_bytes()==b'fail workload': sys.exit(8)\n"
            " output=Path(sys.argv[sys.argv.index('--output')+1]); output.mkdir()\n"
            " phases,captures=expected_workload(True,True,False)\n"
            " records={name:dict(width=800,height=600,pageScale=[1.0,1.0],"
            "bodyDarkPixels=0 if 'control-empty' in name else 130) for name in captures}\n"
            " summary=dict(provenance(binary.resolve(),app,None),run=os.environ['ORIEL_REBUILD_RUN_ID'],\n"
            "   mode='performance',result='passed',exitCode=0,requestedSeconds=180,\n"
            "   passed=sorted(phases),captures=records)\n"
            " write_json(output/'summary.json',summary)\n"
        )
        # Small local crates and verified tar/model objects keep these filesystem
        # tests independent of SDKs, network access and a build of the real browser.
        (src / "Cargo.toml").write_text(
            '[workspace]\nmembers=["crates/oriel-core", "crates/oriel-translation"]\nresolver="2"\n')
        lock = "version = 3\n"
        for name in ("oriel-core", "oriel-translation"):
            crate = src / "crates" / name
            (crate / "src").mkdir(parents=True)
            (crate / "Cargo.toml").write_text(f'[package]\nname="{name}"\nversion="0.1.0"\nedition="2021"\n')
            body = ('assert_ne!(std::env::var("ORIEL_PUBLICATION_TEST_MODE").as_deref(), Ok("translation"));'
                    if name == "oriel-translation" else "")
            (crate / "src/lib.rs").write_text(f"#[test] fn public_fixture() {{ {body} }}\n")
            lock += f'[[package]]\nname = "{name}"\nversion = "0.1.0"\n'
        (src / "Cargo.lock").write_text(lock)
        # Exercise the real Node child and its exit status with tiny local
        # regressions. Production authentication behavior has separate suites.
        for name in AUTH_TESTS:
            (scripts / name).write_text(
                "const test = require('node:test');\n"
                "const assert = require('node:assert/strict');\n"
                "test('publication fixture', () => {\n"
                "  assert.notEqual(process.env.ORIEL_PUBLICATION_TEST_MODE, 'authentication');\n"
                "});\n"
            )
        cache = root / "cache"
        cache.mkdir(mode=0o700)
        tar = root / "pdf.tgz"
        with tarfile.open(tar, "w:gz") as stream:
            for name in ["package.json", *PDFJS_HASHES, "cmaps/file", "standard_fonts/font", "wasm/module"]:
                stream.addfile(tarfile.TarInfo("package/" + name), io.BytesIO(b""))
        sha = bundle.sha256_file(tar)
        size = tar.stat().st_size
        tar.rename(cache / (sha+".bin"))
        (scripts / "rebuild_fixtures.py").write_text(
            "import objects\nfrom objects import *\n"
            f"objects.PDF=Pin('tiny','https://example.invalid/pdf',{size},{sha!r})\n"
            f"def default_cache(): return Path({str(cache)!r})\n"
            "if __name__=='__main__': prepare(Path(sys.argv[1]),Path(sys.argv[2]))\n"
        )
        registry = {}
        for role in ("model", "lex", "vocab"):
            data = role.encode()
            sha = hashlib.sha256(data).hexdigest()
            (cache / (sha+".bin")).write_bytes(data)
            registry[role] = dict(size=len(data), expectedSha256Hash=sha,
                                  name="https://storage.googleapis.com/bergamot-models-sandbox/" + role)
        assets = src / "assets/translation"
        assets.mkdir(parents=True)
        (assets / "translation-models.json").write_text(json.dumps({"enpl": registry}))
        self.dist = root / "dist"
        self.dist.mkdir()
        self.prior = self.dist / "prior.zip"
        self.prior.write_bytes(b"earlier successful build")
        self.prior.with_suffix(".build.json").write_text("earlier record")

    def exercise(self, mode):
        stage = self.root / mode
        stage.mkdir()
        logs = stage / "logs"
        logs.mkdir()
        output = stage / "relocated" / "Oriel Browser.app"
        output.parent.mkdir()
        executable = output / "Contents/MacOS/oriel-browser"
        archive = self.dist / (mode + ".zip")
        staged_zip = stage / archive.name
        with zipfile.ZipFile(staged_zip, "w") as z:
            z.writestr("Oriel Browser.app/Contents/MacOS/oriel-browser",
                       b"fail workload" if mode == "native" else b"synthetic executable")
        checks = []
        def mac_tool(argv, **kwargs):
            if argv[0] == "ditto":
                with zipfile.ZipFile(staged_zip) as z:
                    z.extractall(output.parent)
                executable.chmod(0o700)
            elif argv[0] == "codesign":
                checks.append("codesign")
                self.assertEqual(json.loads((logs / "rebuild/rebuild.json").read_bytes())["result"], "passed")
                if mode == "codesign":
                    raise RuntimeError("signature failure")
                if mode == "digest":
                    executable.write_bytes(b"changed")
            else:
                self.fail(f"unexpected platform command {argv}")
        stdout, stderr = io.StringIO(), io.StringIO()
        with contextlib.ExitStack() as stack:
            for obj, method in [(bundle.runtime,"clean_metadata"), (bundle.runtime,"verify_modules"),
                                (bundle,"verify_bundle")]:
                stack.enter_context(patch.object(obj, method))
            stack.enter_context(patch.object(bundle.runtime, "verify_clean_launch",
                                            side_effect=lambda *args: checks.append("clean launch")))
            stack.enter_context(patch.object(bundle, "run", side_effect=mac_tool))
            stack.enter_context(patch.dict(os.environ, {"CARGO_TARGET_DIR":str(self.root / "cargo-target"),
                                                       "ORIEL_PUBLICATION_TEST_MODE":mode}))
            stack.enter_context(contextlib.redirect_stdout(stdout))
            stack.enter_context(contextlib.redirect_stderr(stderr))
            if mode != "success":
                stack.enter_context(self.assertRaises(RuntimeError))
            bundle.verify_and_publish(self.src, logs, stage, [], "arm64", [], [], output,
                                      staged_zip, archive, {"architecture":"arm64"})
        self.assertEqual(self.prior.read_bytes(), b"earlier successful build")
        self.assertEqual(self.prior.with_suffix(".build.json").read_text(), "earlier record")
        report = logs / "rebuild/rebuild.json"
        self.assertTrue(report.is_file(), (logs / "advanced.log").read_text())
        if mode == "success":
            self.assertIn("PASS — standalone candidate", stdout.getvalue())
            data = json.loads(archive.with_suffix(".build.json").read_bytes())
            self.assertEqual(data["sha256"],bundle.sha256_file(archive))
            self.assertEqual(archive.read_bytes(),staged_zip.read_bytes())
            self.assertEqual(data["advanced_rebuild"]["binarySha256"],bundle.sha256_file(executable))
            self.assertEqual(data["advanced_rebuild"]["reportSha256"],bundle.sha256_file(report))
            self.assertEqual(checks, ["clean launch","codesign"])
        else:
            self.assertFalse(output.parent.exists())
            self.assertFalse(archive.exists())
            self.assertFalse(archive.with_suffix(".build.json").exists())
            self.assertNotIn("PASS — standalone candidate", stdout.getvalue())
            self.assertIn(str(logs), stderr.getvalue())
            self.assertEqual(checks, ["clean launch"] if mode in ("native", "translation", "authentication")
                             else ["clean launch","codesign"])
            result = json.loads(report.read_bytes())
            self.assertEqual(result["result"], "failed" if mode in ("native", "translation", "authentication") else "passed")
            if mode == "translation":
                self.assertEqual([phase["status"] for phase in result["phases"]],
                                 ["passed", "failed", "pending", "pending", "pending"])
                self.assertIn("oriel-translation", (logs / "rebuild/core.log").read_text())
            elif mode == "authentication":
                self.assertEqual([phase["status"] for phase in result["phases"]],
                                 ["passed", "passed", "failed", "pending", "pending"])
                self.assertNotEqual(result["phases"][2]["exitCode"], 0)
                self.assertIn("publication fixture", (logs / "rebuild/authentication.log").read_text())

    def test_publish_only_after_workload_and_final_verification(self):
        for mode in ("success","translation","authentication","native","codesign","digest"):
            with self.subTest(mode=mode):
                self.exercise(mode)
