#!/usr/bin/env python3
"""Gate ordinary builds on Core/auth regressions and the signed candidate's native workload."""
import argparse
import contextlib
import json
import os
from pathlib import Path
import selectors
import signal
import subprocess
import sys
import time
import uuid

from performance_smoke import ROOT, digest, expected_workload, provenance, valid_public_capture
from rebuild_fixtures import default_cache

AUTH_TESTS = (
    "test_password_agent.js", "test_login_offer.js", "test_identity_offer.js", "test_login_accounts.js",
    "test_manual_fill.js", "test_webauth_dialog.js", "test_webauth_capabilities.js",
    "test_client_certificate.js", "test_window_requests.js", "test_notifications.js", "test_ui_feedback.js",
    "test_extension_host.js",
)
PHASES = ("identity", "core", "authentication", "fixtures", "native")


class Interrupted(RuntimeError):
    pass


@contextlib.contextmanager
def stop_signals():
    pending = None

    def stop(signum, frame):
        nonlocal pending
        pending = signal.Signals(signum).name

    def check():
        if pending:
            raise Interrupted(f"interrupted by {pending}")

    previous = {}
    try:
        for sig in (signal.SIGHUP, signal.SIGINT, signal.SIGTERM):
            previous[sig] = signal.signal(sig, stop)
        yield check
    finally:
        for sig, handler in previous.items():
            signal.signal(sig, handler)


def run_child(command, log, timeout, check, env, phase):
    deadline = time.monotonic() + timeout
    with log.open("xb") as output, selectors.DefaultSelector() as selector:
        check()
        proc = subprocess.Popen(command, cwd=ROOT, env=env, stdin=subprocess.DEVNULL,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, start_new_session=True)
        try:
            selector.register(proc.stdout, selectors.EVENT_READ)
            while selector.get_map() or proc.poll() is None:
                check()
                if time.monotonic() >= deadline:
                    raise TimeoutError(f"{phase['name']} deadline ({timeout} seconds)")
                if selector.select(.25):
                    block = os.read(proc.stdout.fileno(), 65536)
                    if not block:
                        selector.unregister(proc.stdout)
                    else:
                        remaining = 1024**2 - output.tell()
                        output.write(block[:remaining])
        except BaseException:
            # The native runner owns a separate browser group. Allow it to receive
            # TERM and finish its own cleanup before escalating its supervisor group.
            with contextlib.suppress(ProcessLookupError):
                os.killpg(proc.pid, signal.SIGTERM)
            try:
                proc.wait(timeout=12)
            except subprocess.TimeoutExpired:
                pass
            with contextlib.suppress(ProcessLookupError):
                os.killpg(proc.pid, signal.SIGKILL)
            proc.wait(timeout=5)
            raise
        finally:
            proc.stdout.close()
            phase["exitCode"] = proc.returncode
        if proc.returncode:
            output.flush()
            with log.open("rb") as transcript:
                transcript.seek(max(0, output.tell() - 1024))
                lines = transcript.read().decode("utf-8", "replace").strip().splitlines()
            detail = ": " + lines[-1][:350] if lines else ""
            raise RuntimeError(f"{phase['name']} exited {proc.returncode} (see {log.name}){detail}")


def read_native(path, identity, run_id):
    if path.stat().st_size > 1024**2:
        raise ValueError("oversized native summary")
    summary = json.loads(path.read_bytes())
    expected = dict(identity, run=run_id, mode="performance", requestedSeconds=180, result="passed", exitCode=0)
    if not isinstance(summary, dict):
        raise ValueError("malformed native summary")
    for key, value in expected.items():
        if type(summary.get(key)) is not type(value) or summary[key] != value:
            raise ValueError(f"native summary mismatch: {key}")
    if {k for k in summary if k.startswith("source")} != {k for k in identity if k.startswith("source")}:
        raise ValueError("native source identity mismatch")
    passed = summary.get("passed")
    captures = summary.get("captures")
    if (not isinstance(passed, list) or not passed
            or any(not isinstance(p, str) or not p or "skipped" in p for p in passed)
            or not isinstance(captures, dict) or not captures):
        raise ValueError("native workload missing results or skipped phases")
    required, expected_captures = expected_workload(True, True, False)
    if required.difference(passed) or set(captures) != expected_captures:
        raise ValueError("incomplete native phases or captures")
    for name, record in captures.items():
        if not valid_public_capture(record):
            raise ValueError(f"invalid public capture record: {name}")
    return {"passedPhases": passed, "captures": len(captures), "summarySha256": digest(path)}


def validate(args, check, child=run_child):
    output = args.output.absolute()
    output.mkdir(mode=0o700, parents=True, exist_ok=True)
    if any(output.iterdir()):
        raise ValueError("output must be new or empty")
    output.chmod(0o700)
    path = output / "rebuild.json"
    env = dict(os.environ, ORIEL_REBUILD_RUN_ID=uuid.uuid4().hex)
    phases = [{"name": name, "status": "pending", "elapsedSeconds": None, "exitCode": None}
              for name in PHASES]
    report = {"schemaVersion": 1, "run": env["ORIEL_REBUILD_RUN_ID"], "result": "running",
              "observationSeconds": 180, "phases": phases}

    def save(first=False):
        temporary = output / ("." + report["run"] + ".tmp")
        temporary.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
        if first:
            try:
                # Two callers racing for the same empty output must never share a report.
                os.link(temporary, path)
            finally:
                temporary.unlink()
        else:
            temporary.replace(path)

    save(first=True)
    cache = (args.fixture_cache or default_cache()).expanduser().absolute()
    for phase in phases:
        started = time.monotonic()
        name = phase["name"]
        phase["status"] = "running"
        save()
        try:
            check()
            if name == "identity":
                binary = (args.binary or args.app / "Contents/MacOS/oriel-browser").resolve(strict=True)
                if not binary.is_file() or not os.access(binary, os.X_OK):
                    raise ValueError("expected an executable file")
                identity = provenance(binary, args.app, None, check)
                report["identity"] = identity
            else:
                log = output / (name + ".log")
                phase["log"] = log.name
                if name == "core":
                    command = ["cargo", "test", "--locked", "-p", "oriel-core", "-p", "oriel-translation",
                               "--", "--nocapture"]
                    timeout = 1800
                elif name == "authentication":
                    # The same production JS/QML handlers used by this source
                    # candidate must pass capture, fill, origin and lifecycle
                    # regressions. Native TLS/GUI coverage is a separate suite.
                    command = ["node", "--test", *(ROOT / "scripts" / test for test in AUTH_TESTS)]
                    timeout = 120
                elif name == "fixtures":
                    command = [sys.executable, ROOT / "scripts/rebuild_fixtures.py", cache, output / "pdfjs"]
                    timeout = 200
                else:
                    phase["summary"] = "native/summary.json"
                    source = ["--app", args.app.resolve()] if args.app else ["--binary", binary]
                    command = [sys.executable, ROOT / "scripts/performance_smoke.py", *source, "--seconds", "180",
                               "--pdfjs-dir", output / "pdfjs", "--model-fixtures", cache, "--output", output / "native"]
                    timeout = 630
                child(command, log, timeout, check, env, phase)
                if name == "native":
                    report["native"] = read_native(output / phase["summary"], identity, report["run"])
                    if digest(binary) != identity["binarySha256"]:
                        raise ValueError("tested executable changed during workload")
            check()
            phase["status"] = "passed"
        except Exception as error:
            phase["status"] = "interrupted" if isinstance(error, Interrupted) else "failed"
            report.update(result=phase["status"], reason=str(error)[:500])
            raise
        finally:
            phase["elapsedSeconds"] = round(time.monotonic() - started, 3)
            save()
    report["result"] = "passed"
    save()
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    target = parser.add_mutually_exclusive_group(required=True)
    target.add_argument("--binary", type=Path)
    target.add_argument("--app", type=Path)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--fixture-cache", type=Path)
    args = parser.parse_args()
    if sys.version_info < (3, 11):
        parser.error("Python 3.11 or newer is required")
    os.umask(0o077)
    with stop_signals() as check:
        validate(args, check)
    print(f"Advanced regression gate passed: {args.output / 'rebuild.json'}")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, RuntimeError, subprocess.SubprocessError) as error:
        sys.exit(f"Advanced rebuild failed: {error}")
