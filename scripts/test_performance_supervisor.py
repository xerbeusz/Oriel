"""Stop only disposable performance-smoke groups, including during Popen handoff."""
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import time
import unittest

SCRIPTS = Path(__file__).resolve().parent


class PerformanceSupervisorTests(unittest.TestCase):
    def exercise_stop(self, signum, during_spawn):
        with tempfile.TemporaryDirectory() as work:
            root = Path(work)
            browser = root / "idle-browser"
            browser.write_text(
                f"#!{sys.executable}\n"
                "import os, signal, subprocess, sys, time\n"
                "from pathlib import Path\n"
                "child = subprocess.Popen([sys.executable, '-c', 'import time; time.sleep(60)'])\n"
                "def stop(*_):\n"
                "    child.wait(timeout=3)\n"
                "    sys.exit(0)\n"
                "signal.signal(signal.SIGTERM, stop)\n"
                "Path(os.environ['FIXTURE_READY']).write_text(str(os.getpid()))\n"
                "time.sleep(60)\n"
            )
            browser.chmod(0o700)
            ready = root / "ready"
            output = root / "out"
            env = dict(os.environ, TMPDIR=str(root), FIXTURE_READY=str(ready))
            runner = str(SCRIPTS / "performance_smoke.py")
            command = [sys.executable, runner]
            handoff = root / "spawn.pid"
            if during_spawn:
                # The actual child has started its own session. Signal the supervisor
                # precisely before the real Popen result returns to run().
                wrapper = (
                    "import os, runpy, signal, subprocess, sys\n"
                    "from pathlib import Path\n"
                    "create = subprocess.Popen\n"
                    "def spawn(*args, **kwargs):\n"
                    "    proc = create(*args, **kwargs)\n"
                    "    if kwargs.get('start_new_session') and args[0][0] == os.environ['FIXTURE_BROWSER']:\n"
                    "        Path(os.environ['HANDOFF']).write_text(str(proc.pid))\n"
                    "        os.kill(os.getpid(), int(os.environ['STOP_SIGNAL']))\n"
                    "    return proc\n"
                    "subprocess.Popen = spawn\n"
                    "sys.path.insert(0, str(Path(sys.argv[1]).parent))\n"
                    "sys.argv = sys.argv[1:]\n"
                    "runpy.run_path(sys.argv[0], run_name='__main__')\n"
                )
                env.update(HANDOFF=str(handoff), STOP_SIGNAL=str(int(signum)), FIXTURE_BROWSER=str(browser.resolve()))
                command = [sys.executable, "-c", wrapper, runner]
            command += ["--binary", str(browser), "--seconds", "1", "--output", str(output)]
            proc = subprocess.Popen(command, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
            group = None
            group_gone = False
            try:
                if not during_spawn:
                    deadline = time.monotonic() + 10
                    while not (ready.exists() and ready.stat().st_size and (output / "process.json").exists()):
                        self.assertIsNone(proc.poll(), "runner exited before disposable child started")
                        self.assertLess(time.monotonic(), deadline, "disposable child startup deadline")
                        time.sleep(.02)
                    group = int(ready.read_text())
                    self.assertEqual(os.getpgid(group), group)
                    proc.send_signal(signum)
                result, _ = proc.communicate(timeout=10)
                if during_spawn:
                    group = int(handoff.read_text())
                self.assertNotEqual(proc.returncode, 0)
                self.assertIn(f"interrupted by {signum.name}", result)
                self.assertEqual(json.loads((output / "summary.json").read_text())["result"], "failed")
                with self.assertRaises(ProcessLookupError):
                    os.killpg(group, 0)
                group_gone = True
                self.assertEqual(list(root.glob("oriel-native-*")), [])
            finally:
                if proc.poll() is None:
                    proc.kill()
                proc.communicate(timeout=5)
                marker = handoff if during_spawn else ready
                if group is None and marker.exists():
                    group = int(marker.read_text())
                if not group_gone and group is not None:
                    try:
                        os.killpg(group, signal.SIGKILL)
                    except ProcessLookupError:
                        pass

    def test_normal_termination_reaps_its_group_and_removes_profile(self):
        for sig in (signal.SIGTERM, signal.SIGHUP):
            with self.subTest(signal=sig):
                self.exercise_stop(sig, False)

    def test_signal_during_real_child_spawn_is_deferred_to_cleanup(self):
        self.exercise_stop(signal.SIGTERM, True)


if __name__ == "__main__":
    unittest.main()
