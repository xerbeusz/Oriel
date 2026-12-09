"""Exercise the gate with real disposable child processes and bounded local diagnostics."""
import argparse
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import unittest

import validate_rebuild as gate
from python_test_launcher import python_launcher

SCRIPTS = Path(__file__).resolve().parent


class GateTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="oriel gate ")
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.binary = self.root / "ordinary binary"
        self.binary.write_bytes(b"fixture")
        self.binary.chmod(0o700)
        self.calls = []
        self.mode = "valid"

    def fixture_child(self, command, log, timeout, check, env, phase):
        name = phase["name"]
        self.calls.append(name)
        code = "print('synthetic child')"
        if self.mode == name + "-error":
            code = "import sys; sys.exit(9)"
        elif name == "native":
            output = Path(command[command.index("--output")+1])
            self.assertEqual(command[:2], [sys.executable, gate.ROOT / "scripts/performance_smoke.py"])
            target = command[command.index("--binary")+1]
            self.assertEqual(target, self.binary.resolve())
            self.assertEqual(command[command.index("--seconds")+1], "180")
            self.assertIn("--pdfjs-dir", command)
            self.assertIn("--model-fixtures", command)
            required, captures = gate.expected_workload(True, True, False)
            records = {name: {"width": 800, "height": 600, "pageScale": [1.0, 1.0],
                              "bodyDarkPixels": 0 if "control-empty" in name else 130} for name in captures}
            summary = dict(gate.provenance(target, None, None), run=env["ORIEL_REBUILD_RUN_ID"],
                           passed=sorted(required), captures=records,
                           requestedSeconds=180, result="passed", exitCode=0, mode="performance")
            edit = {"failed": ("result", "failed"), "stale": ("run", "0"*32), "wrongsha": ("binarySha256", "f"*64),
                    "duration": ("requestedSeconds", 179), "mode": ("mode", "package"), "exit": ("exitCode", 1),
                    "skip": ("passed", sorted(required) + ["pdfjs-skipped"]), "missing-phase": ("passed", []),
                    "partial": ("passed", sorted(required)[1:]), "capture": ("captures", {}),
                    "wrongsource": ("sourceRevision", "wrong"), "false-exit": ("exitCode", False)}
            if self.mode in edit:
                key, value = edit[self.mode]
                summary[key] = value
            payload = "{" if self.mode == "malformed" else json.dumps(summary)
            if self.mode != "missing":
                code = ("import sys; from pathlib import Path; p=Path(sys.argv[1]); p.mkdir(); "
                        "(p/'summary.json').write_text(sys.argv[2])")
                return gate.run_child([sys.executable, "-c", code, output, payload], log, 5, check, env, phase)
        elif name == "core":
            self.assertEqual(command, ["cargo", "test", "--locked", "-p", "oriel-core", "-p", "oriel-translation",
                                       "--", "--nocapture"])
        elif name == "authentication":
            self.assertEqual(command[:2], ["node", "--test"])
            self.assertEqual(command[2:], [gate.ROOT / "scripts" / name for name in gate.AUTH_TESTS])
            self.assertIn(gate.ROOT / "scripts/test_password_agent.js", command)
            self.assertIn(gate.ROOT / "scripts/test_login_offer.js", command)
        gate.run_child([sys.executable, "-c", code], log, 5, check, env, phase)

    def validate(self, output):
        args = argparse.Namespace(output=output, app=None, binary=self.binary, fixture_cache=self.root / "cache")
        return gate.validate(args, lambda: None, child=self.fixture_child)

    def test_valid_and_reject_nonempty_before_launch(self):
        out = self.root / "run"
        report = self.validate(out)
        self.assertEqual(self.calls, ["core", "authentication", "fixtures", "native"])
        self.assertEqual(report["result"], "passed")
        self.assertEqual(report["native"]["captures"], 18)
        self.assertEqual([p["exitCode"] for p in report["phases"]], [None, 0, 0, 0, 0])
        with self.assertRaisesRegex(ValueError, "new or empty"):
            self.validate(out)
        self.assertEqual(self.calls, ["core", "authentication", "fixtures", "native"])

    def test_distinguish_child_failure_and_rejected_summary(self):
        for mode in ("core-error", "authentication-error", "fixtures-error", "native-error", "missing", "malformed", "failed", "stale",
                     "wrongsha", "wrongsource", "partial", "duration", "mode", "exit", "false-exit",
                     "skip", "missing-phase", "capture"):
            self.mode = mode
            out = self.root / mode
            self.calls.clear()
            with self.subTest(mode=mode):
                with self.assertRaises((ValueError, RuntimeError, OSError)):
                    self.validate(out)
                report = json.loads((out / "rebuild.json").read_bytes())
                self.assertEqual(report["result"], "failed")
                failed, = [p for p in report["phases"] if p["status"] == "failed"]
                self.assertEqual(failed["exitCode"], 9 if mode.endswith("-error") else 0)
                self.assertTrue(report["reason"])
                self.assertEqual(self.calls[-1], failed["name"])
                if mode == "core-error":
                    self.assertEqual(self.calls, ["core"])
                    self.assertEqual(report["phases"][2]["status"], "pending")

    def test_public_capture_records_require_dimensions_body_count_and_scale(self):
        record = {"width": 800, "height": 600, "bodyDarkPixels": 130, "pageScale": [1.0, 1.0]}
        identity = gate.provenance(self.binary.resolve(), None, None)
        required, captures = gate.expected_workload(True, True, False)
        summary = dict(identity, run="a"*32, result="passed", exitCode=0, mode="performance",
                       requestedSeconds=180, passed=sorted(required), captures=dict.fromkeys(captures, record))
        path = self.root / "summary.json"
        for bad in (None, {}, {"privateCapture": True}, dict(record, width=True), dict(record, height=0),
                    dict(record, bodyDarkPixels=-1), dict(record, bodyDarkPixels=500000),
                    dict(record, pageScale=[1.0]), dict(record, pageScale=[0, 1]),
                    dict(record, pageScale=[float("nan"), 1]), dict(record, pageScale=[1, float("inf")])):
            with self.subTest(record=bad):
                summary["captures"]["initial-raw-0"] = bad
                path.write_text(json.dumps(summary))
                with self.assertRaisesRegex(ValueError, "invalid public capture record: initial-raw-0"):
                    gate.read_native(path, identity, summary["run"])

    def test_valid_under_symlinked_tmpdir(self):
        alias = self.root / "aliased temp"
        alias.symlink_to(self.root, target_is_directory=True)
        command = [sys.executable, "-m", "unittest",
                   "test_validate_rebuild.GateTests.test_valid_and_reject_nonempty_before_launch"]
        result = subprocess.run(command, cwd=SCRIPTS, env=dict(os.environ, TMPDIR=str(alias)),
                                capture_output=True, text=True, timeout=20)
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_git_identity_deadline_and_interrupt_reap_stalled_status(self):
        # Even from a verified export this child observes a real disposable checkout.
        checkout = self.root / "checkout"
        subprocess.run(["git", "init", "-q", checkout], check=True)
        subprocess.run(["git", "-c", "user.name=Test", "-c", "user.email=test@example.test",
                        "-c", "commit.gpgSign=false", "commit", "--allow-empty", "-qm", "fixture"],
                       cwd=checkout, check=True)
        git = self.root / "git"
        git.write_text(python_launcher(
            "import os,sys,time\nfrom pathlib import Path\n"
            "if sys.argv[1] != 'status': os.execv(os.environ['REAL_GIT'], [os.environ['REAL_GIT'], *sys.argv[1:]])\n"
            "Path(os.environ['READY']).write_text(str(os.getpid()))\n"
            "time.sleep(60)\n"
        ))
        git.chmod(0o700)
        wrapper = (
            "import os; from pathlib import Path; import performance_smoke,source_inventory,validate_rebuild\n"
            "performance_smoke.ROOT=Path(os.environ['CHECKOUT'])\n"
            "source_inventory.GIT_IDENTITY_SECONDS=float(os.environ['DEADLINE'])\n"
            "validate_rebuild.main()\n"
        )
        for mode, signum in (("deadline", None), ("term", signal.SIGTERM), ("hangup", signal.SIGHUP)):
            with self.subTest(mode=mode):
                output, ready = self.root / mode, self.root / (mode + ".ready")
                env = dict(os.environ, PATH=str(self.root) + os.pathsep + os.environ["PATH"],
                           REAL_GIT=shutil.which("git"), READY=str(ready), CHECKOUT=str(checkout),
                           DEADLINE="0.75" if signum is None else "30")
                command = [sys.executable, "-c", wrapper, "--binary", self.binary, "--output", output]
                with subprocess.Popen(command, cwd=SCRIPTS, env=env, stdout=subprocess.PIPE,
                                      stderr=subprocess.STDOUT) as proc:
                    group = None
                    try:
                        deadline = time.monotonic() + 5
                        while not ready.exists() or not ready.stat().st_size:
                            self.assertIsNone(proc.poll(), "gate exited before git status")
                            self.assertLess(time.monotonic(), deadline)
                            time.sleep(.01)
                        group = int(ready.read_text())
                        self.assertEqual(os.getpgid(group), group)
                        if signum is not None:
                            proc.send_signal(signum)
                        stdout, _ = proc.communicate(timeout=5)
                        self.assertNotEqual(proc.returncode, 0, stdout)
                        with self.assertRaises(ProcessLookupError):
                            os.killpg(group, 0)
                        group = None
                    finally:
                        if proc.poll() is None:
                            proc.kill()
                        if group is not None:
                            try:
                                os.killpg(group, signal.SIGKILL)
                            except ProcessLookupError:
                                pass
                report = json.loads((output / "rebuild.json").read_bytes())
                state = "interrupted" if signum is not None else "failed"
                self.assertEqual(report["result"], state)
                self.assertEqual([p["status"] for p in report["phases"]], [state, "pending", "pending", "pending", "pending"])
                self.assertIn(signum.name if signum is not None else "provenance deadline", report["reason"])

    def test_signal_propagation_to_disposable_process_group(self):
        for signum in (signal.SIGHUP, signal.SIGTERM):
            with self.subTest(signum=signum):
                marker = self.root / signum.name
                child = ("import sys,os,time; from pathlib import Path; "
                         "Path(sys.argv[1]).write_text(str(os.getpid())); time.sleep(60)")
                wrapper = ("import os,sys; from pathlib import Path; import validate_rebuild as g\n"
                           "try:\n with g.stop_signals() as check:\n"
                           "  g.run_child([sys.executable,'-c',sys.argv[1],sys.argv[2]],"
                           "Path(sys.argv[2]+'.log'),30,check,os.environ,{'name':'signal'})\n"
                           "except g.Interrupted as e:\n print(e); sys.exit(3)")
                with subprocess.Popen([sys.executable, "-c", wrapper, child, marker], cwd=SCRIPTS,
                                      stdout=subprocess.PIPE, stderr=subprocess.STDOUT) as proc:
                    group_gone = False
                    try:
                        deadline = time.monotonic()+5
                        while not marker.exists() or not marker.stat().st_size:
                            self.assertIsNone(proc.poll())
                            self.assertLess(time.monotonic(), deadline)
                            time.sleep(.01)
                        group = int(marker.read_text())
                        self.assertEqual(os.getpgid(group), group)
                        proc.send_signal(signum)
                        stdout, _ = proc.communicate(timeout=8)
                        self.assertEqual(proc.returncode, 3, stdout)
                        self.assertIn(signum.name.encode(), stdout)
                        with self.assertRaises(ProcessLookupError):
                            os.killpg(group, 0)
                        group_gone = True
                    finally:
                        if proc.poll() is None:
                            proc.kill()
                        if not group_gone and marker.exists() and marker.stat().st_size:
                            try:
                                os.killpg(int(marker.read_text()), signal.SIGKILL)
                            except ProcessLookupError:
                                pass

    def test_deadline_and_bounded_output(self):
        log = self.root / "bounded.log"
        phase = {"name": "core"}
        command = [sys.executable, "-c", "import sys,time; sys.stdout.buffer.write(b'x'*2000000); "
                   "sys.stdout.flush(); time.sleep(10)"]
        with self.assertRaisesRegex(TimeoutError, "deadline"):
            gate.run_child(command, log, .5, lambda: None, os.environ, phase)
        self.assertEqual(phase["exitCode"], -signal.SIGTERM)
        self.assertEqual(log.stat().st_size, 1024**2)
