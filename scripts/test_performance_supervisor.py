"""Stop only disposable performance-smoke groups, including during Popen handoff."""
from contextlib import suppress
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

from python_test_launcher import python_launcher

SCRIPTS = Path(__file__).resolve().parent


class PerformanceSupervisorTests(unittest.TestCase):
    def exercise_stop(self, signum, during_spawn=False, slow_sampler=False):
        with tempfile.TemporaryDirectory() as work:
            root = Path(work)
            browser = root / "idle-browser"
            browser.write_text(python_launcher(
                "import os, signal, subprocess, sys, time\n"
                "from pathlib import Path\n"
                "child = subprocess.Popen([sys.executable, '-c', 'import time; time.sleep(60)'])\n"
                "def stop(*_):\n"
                "    child.wait(timeout=3)\n"
                "    sys.exit(0)\n"
                "signal.signal(signal.SIGTERM, stop)\n"
                "Path(os.environ['FIXTURE_READY']).write_text(str(os.getpid()))\n"
                "time.sleep(60)\n"
            ))
            browser.chmod(0o700)
            ready = root / "ready"
            output = root / "out"
            env = dict(os.environ, TMPDIR=str(root), FIXTURE_READY=str(ready))
            runner = str(SCRIPTS / "performance_smoke.py")
            command = [sys.executable, runner]
            handoff = root / "spawn.pid"
            sampler_ready = root / "sampler.pid"
            if slow_sampler:
                sampler = root / "ps"
                sampler.write_text(python_launcher(
                    "import os, signal, time\nfrom pathlib import Path\n"
                    "signal.signal(signal.SIGTERM, signal.SIG_IGN)\n"
                    "Path(os.environ['SAMPLER_READY']).write_text(str(os.getpid()))\n"
                    "time.sleep(60)\n"
                ))
                sampler.chmod(0o700)
                env.update(PATH=str(root) + os.pathsep + env["PATH"], SAMPLER_READY=str(sampler_ready))
                if signum:
                    # Cancellation must finish before the sampler's own deadline.
                    command = [sys.executable, "-c", "import performance_smoke as smoke; "
                               "smoke.PROCESS_SAMPLE_SECONDS = 60; smoke.main()"]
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
            proc = subprocess.Popen(command, cwd=SCRIPTS, env=env, stdout=subprocess.PIPE,
                                    stderr=subprocess.STDOUT, text=True)
            group = None
            group_gone = False
            sampler_gone = False
            try:
                if not during_spawn:
                    deadline = time.monotonic() + 10
                    markers = [ready, output / "process.json"]
                    if slow_sampler:
                        markers.append(sampler_ready)
                    while not all(p.exists() and p.stat().st_size for p in markers):
                        self.assertIsNone(proc.poll(), "runner exited before disposable child started")
                        self.assertLess(time.monotonic(), deadline, "disposable child startup deadline")
                        time.sleep(.02)
                    group = int(ready.read_text())
                    self.assertEqual(os.getpgid(group), group)
                    if slow_sampler:
                        sampler_pid = int(sampler_ready.read_text())
                        self.assertEqual(os.getpgid(sampler_pid), sampler_pid)
                    if signum:
                        proc.send_signal(signum)
                result, _ = proc.communicate(timeout=10)
                if during_spawn:
                    group = int(handoff.read_text())
                self.assertNotEqual(proc.returncode, 0)
                reason = f"interrupted by {signum.name}" if signum else "process sampling deadline"
                self.assertIn(reason, result)
                summary = json.loads((output / "summary.json").read_text())
                self.assertEqual(summary["result"], "failed")
                self.assertIn(reason, summary["reason"])
                if slow_sampler:
                    with self.assertRaises(ProcessLookupError):
                        os.killpg(sampler_pid, 0)
                    sampler_gone = True
                with self.assertRaises(ProcessLookupError):
                    os.killpg(group, 0)
                group_gone = True
                self.assertEqual(list(root.glob("oriel-native-*")), [])
            finally:
                if proc.poll() is None:
                    proc.kill()
                if slow_sampler and not sampler_gone and sampler_ready.exists() and sampler_ready.stat().st_size:
                    sampler_pid = int(sampler_ready.read_text())
                    with suppress(ProcessLookupError):
                        if os.getpgid(sampler_pid) == sampler_pid:
                            os.killpg(sampler_pid, signal.SIGKILL)
                        else:
                            os.kill(sampler_pid, signal.SIGKILL)
                marker = handoff if during_spawn else ready
                if group is None and marker.exists():
                    group = int(marker.read_text())
                if not group_gone and group is not None:
                    with suppress(ProcessLookupError):
                        os.killpg(group, signal.SIGKILL)
                proc.communicate(timeout=5)

    def test_normal_termination_reaps_its_group_and_removes_profile(self):
        for sig in (signal.SIGTERM, signal.SIGHUP):
            with self.subTest(signal=sig):
                self.exercise_stop(sig, False)

    def test_stalled_sampler_is_reaped_on_interrupt_and_deadline(self):
        for sig in (signal.SIGTERM, None):
            with self.subTest(signal=sig):
                self.exercise_stop(sig, slow_sampler=True)

    def test_selected_interpreter_and_arguments_with_spaces(self):
        with tempfile.TemporaryDirectory(prefix="fixture interpreter ") as work:
            interpreter = Path(work) / "chosen python"
            interpreter.symlink_to(sys.executable)
            fixture = Path(work) / "fixture"
            with patch.object(sys, "executable", str(interpreter)):
                fixture.write_text(python_launcher(
                    "import json, sys; print(json.dumps([sys.executable, *sys.argv[1:]]))"
                ))
            fixture.chmod(0o700)
            result = subprocess.check_output([fixture, "a b", "'c'"], text=True, timeout=5)
            self.assertEqual(json.loads(result), [str(interpreter), "a b", "'c'"])

    def test_signal_during_real_child_spawn_is_deferred_to_cleanup(self):
        self.exercise_stop(signal.SIGTERM, True)


if __name__ == "__main__":
    unittest.main()
