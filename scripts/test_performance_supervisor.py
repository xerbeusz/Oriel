"""Stop only disposable performance-smoke groups, including during Popen handoff."""
from contextlib import suppress
import errno
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import time
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch

import performance_smoke as smoke
from python_test_launcher import python_launcher

SCRIPTS = Path(__file__).resolve().parent


class PerformanceSupervisorTests(unittest.TestCase):
    def test_darwin_reaps_and_observes_group_disappearance_before_enumerating(self):
        proc = Mock(pid=999999, poll=Mock(return_value=0))
        denied = PermissionError(errno.EPERM, "Operation not permitted")
        missing = ProcessLookupError(errno.ESRCH, "No such process")
        with patch.object(smoke.sys, "platform", "darwin"), \
                patch.object(smoke.os, "killpg", side_effect=[denied, missing]), \
                patch.object(smoke.subprocess, "run") as listing:
            smoke.cleanup(proc)
        listing.assert_not_called()
        self.assertTrue(proc.wait.called)

    def test_darwin_accepts_only_an_exited_child_and_empty_or_zombie_group(self):
        supervisor = f"{os.getpid()} {os.getpgrp()} S\n"
        for members in ("", "999998 999999 Z\n999997 999999 Z+\n"):
            with self.subTest(members=members):
                proc = Mock(pid=999999, poll=Mock(return_value=0))
                with patch.object(smoke.sys, "platform", "darwin"), \
                        patch.object(smoke, "GROUP_EXIT_GRACE_SECONDS", 0), \
                        patch.object(smoke.os, "killpg", side_effect=PermissionError(errno.EPERM, "denied")), \
                        patch.object(smoke.subprocess, "run", return_value=SimpleNamespace(stdout=supervisor + members)) as listing:
                    smoke.cleanup(proc)
                listing.assert_called_once()
                self.assertEqual(listing.call_args.kwargs["timeout"], smoke.GROUP_STATE_SECONDS)

    def test_darwin_live_members_or_live_leader_keep_permission_denial_fatal(self):
        supervisor = f"{os.getpid()} {os.getpgrp()} S\n"
        for child_status, members in ((0, "999998 999999 S\n"), (None, "999999 999999 Z\n")):
            with self.subTest(child_status=child_status):
                proc = Mock(pid=999999, poll=Mock(return_value=child_status))
                with patch.object(smoke.sys, "platform", "darwin"), \
                        patch.object(smoke, "GROUP_EXIT_GRACE_SECONDS", 0), \
                        patch.object(smoke.os, "killpg", side_effect=PermissionError(errno.EPERM, "real denial")), \
                        patch.object(smoke.subprocess, "run", return_value=SimpleNamespace(stdout=supervisor + members)):
                    with self.assertRaises(PermissionError):
                        smoke.cleanup(proc)

    def test_failed_or_incomplete_group_inspection_cannot_pass_cleanup(self):
        for listing in ("", "999998 999999 Z\n", "not a process row\n", None):
            with self.subTest(listing=listing):
                proc = Mock(pid=999999, poll=Mock(return_value=0))
                outcome = ({"side_effect": subprocess.TimeoutExpired("ps", 1)} if listing is None
                           else {"return_value": SimpleNamespace(stdout=listing)})
                with patch.object(smoke.sys, "platform", "darwin"), \
                        patch.object(smoke, "GROUP_EXIT_GRACE_SECONDS", 0), \
                        patch.object(smoke.os, "killpg", side_effect=PermissionError(errno.EPERM, "denied")), \
                        patch.object(smoke.subprocess, "run", **outcome):
                    with self.assertRaises((RuntimeError, subprocess.TimeoutExpired)):
                        smoke.cleanup(proc)

    def test_other_platforms_and_other_permission_errors_are_not_suppressed(self):
        for platform, number in (("linux", errno.EPERM), ("darwin", errno.EACCES)):
            with self.subTest(platform=platform, errno=number):
                proc = Mock(pid=999999, poll=Mock(return_value=0))
                with patch.object(smoke.sys, "platform", platform), \
                        patch.object(smoke.os, "killpg", side_effect=PermissionError(number, "denied")), \
                        patch.object(smoke.subprocess, "run") as listing:
                    with self.assertRaises(PermissionError):
                        smoke.cleanup(proc)
                listing.assert_not_called()

    def test_cleanup_stops_live_group_members_after_leader_exits(self):
        with tempfile.TemporaryDirectory() as work:
            ready = Path(work) / "ready"
            leader = subprocess.Popen([sys.executable, "-c", "import sys; sys.stdin.read()"],
                                      stdin=subprocess.PIPE, stdout=subprocess.DEVNULL,
                                      stderr=subprocess.DEVNULL, process_group=0)
            member = None
            try:
                member = subprocess.Popen(
                    [sys.executable, "-c", "import signal, sys, time; from pathlib import Path; "
                     "signal.signal(signal.SIGTERM, signal.SIG_IGN); "
                     "Path(sys.argv[1]).write_text('ready'); time.sleep(60)", str(ready)],
                    stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, process_group=leader.pid,
                )
                deadline = time.monotonic() + 5
                while not ready.exists():
                    self.assertIsNone(member.poll())
                    self.assertLess(time.monotonic(), deadline)
                    time.sleep(.02)
                leader.stdin.close()
                self.assertEqual(leader.wait(timeout=2), 0)
                self.assertIsNone(member.poll())
                smoke.cleanup(leader)
                self.assertEqual(member.wait(timeout=2), -signal.SIGKILL)
            finally:
                with suppress(ProcessLookupError):
                    os.killpg(leader.pid, signal.SIGKILL)
                if leader.stdin and not leader.stdin.closed:
                    leader.stdin.close()
                leader.wait(timeout=3)
                if member:
                    member.wait(timeout=3)

    def exercise_cleanup_failure(self, workload_fails, interrupt_during_cleanup=False):
        with tempfile.TemporaryDirectory() as work:
            root = Path(work)
            browser = root / "browser"
            reason = "translated-dom-1: timeout: translated-dom-1; controller=idle"
            if workload_fails:
                body = ("import json, os\n"
                        "event = {'run': os.environ['ORIEL_PACKAGE_SMOKE_ID'], "
                        "'phase': 'translated-dom-1', 'event': 'failed', "
                        "'reason': 'timeout: translated-dom-1; controller=idle'}\n"
                        "print('qml: ORIEL_PERF_EVENT ' + json.dumps(event), flush=True)\n")
            else:
                body = "print(" + repr("\n".join(smoke.PACKAGE_MARKERS)) + ", flush=True)\n"
            browser.write_text(python_launcher(body))
            browser.chmod(0o700)
            output = root / "output"
            args = SimpleNamespace(binary=browser, app=None, output=output, build_report=None,
                                   seconds=1, package=not workload_fails, pdfjs_dir=None,
                                   model_fixtures=None, private_pdf=None, private_page=1)
            original_cleanup = smoke.cleanup
            stopped = False

            def cleanup_then_fail(proc):
                nonlocal stopped
                original_cleanup(proc)
                stopped = interrupt_during_cleanup
                raise PermissionError(errno.EPERM, "Operation not permitted")

            def check_stop():
                if stopped:
                    raise RuntimeError("interrupted by SIGHUP")

            with patch.object(smoke, "cleanup", side_effect=cleanup_then_fail):
                with self.assertRaises(RuntimeError) as caught:
                    smoke.run(args, check_stop)
            summary = json.loads((output / "summary.json").read_text())
            self.assertEqual(summary["result"], "failed")
            self.assertIn("cleanup failed", summary["cleanupError"])
            self.assertIn("Operation not permitted", str(caught.exception))
            if workload_fails:
                self.assertEqual(summary["reason"], reason)
                self.assertEqual(summary["lastPhase"], "translated-dom-1")
                self.assertTrue(str(caught.exception).startswith(reason))
            else:
                self.assertEqual(summary["reason"], summary["cleanupError"])
            self.assertIsNotNone(summary["exitCode"])

    def test_cleanup_failure_preserves_workload_failure_and_failed_summary(self):
        self.exercise_cleanup_failure(True)

    def test_cleanup_failure_cannot_turn_a_passed_workload_into_success(self):
        self.exercise_cleanup_failure(False)

    def test_late_signal_does_not_replace_the_original_workload_failure(self):
        self.exercise_cleanup_failure(True, interrupt_during_cleanup=True)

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
