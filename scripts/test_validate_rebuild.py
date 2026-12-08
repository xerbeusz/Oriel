"""Exercise the gate with real disposable child processes and bounded local diagnostics."""
import argparse
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import time
import unittest

import validate_rebuild as gate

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
            self.assertEqual(command[command.index("--binary")+1], self.binary)
            self.assertEqual(command[command.index("--seconds")+1], "180")
            self.assertIn("--pdfjs-dir", command)
            self.assertIn("--model-fixtures", command)
            required, captures = gate.expected_workload(True, True, False)
            summary = dict(gate.provenance(self.binary, None, None), run=env["ORIEL_REBUILD_RUN_ID"],
                           passed=sorted(required), captures=dict.fromkeys(captures, {}),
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
            self.assertEqual(command[:5], ["cargo", "test", "--locked", "-p", "oriel-core"])
        gate.run_child([sys.executable, "-c", code], log, 5, check, env, phase)

    def validate(self, output):
        args = argparse.Namespace(output=output, app=None, binary=self.binary, fixture_cache=self.root / "cache")
        return gate.validate(args, lambda: None, child=self.fixture_child)

    def test_valid_and_reject_nonempty_before_launch(self):
        out = self.root / "run"
        report = self.validate(out)
        self.assertEqual(self.calls, ["core", "fixtures", "native"])
        self.assertEqual(report["result"], "passed")
        self.assertEqual(report["native"]["captures"], 18)
        self.assertEqual([p["exitCode"] for p in report["phases"]], [None, 0, 0, 0])
        with self.assertRaisesRegex(ValueError, "new or empty"):
            self.validate(out)
        self.assertEqual(self.calls, ["core", "fixtures", "native"])

    def test_distinguish_child_failure_and_rejected_summary(self):
        for mode in ("core-error", "fixtures-error", "native-error", "missing", "malformed", "failed", "stale",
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
