#!/usr/bin/env python3
"""Exercise the compiled Oriel app with disposable, local-only test profiles."""
import argparse
import contextlib
import errno
import hashlib
import http.server
import json
import mimetypes
import os
from pathlib import Path
import platform
import re
import selectors
import shutil
import signal
import statistics
import subprocess
import sys
import tempfile
import threading
import time
from urllib.parse import parse_qs, urlencode, urlsplit
import uuid

from oriel_runtime_deploy import SmokePage, clean_env
from pdf_render_fixture import PDFJS_HASHES, VIEWER, font_pdf
from source_inventory import source_provenance

ROOT = Path(__file__).resolve().parents[1]
PROCESS_SAMPLE_SECONDS = 3
GROUP_EXIT_GRACE_SECONDS = .25
GROUP_STATE_SECONDS = 1
ATTACHMENT = bytes(range(256)) * 1024
ENGLISH = "The dog is in the garden."
PACKAGE_MARKERS = {
    "ORIEL_PACKAGE_SMOKE_WEBENGINE_OK_v1", "ORIEL_MEMORY_SMOKE_OK_v1", "ORIEL_PDF_INLINE_SMOKE_OK_v1"
}


def digest(path):
    h = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


class Fixture(SmokePage):
    def do_GET(self):
        if self.headers.get("Host") != f"127.0.0.1:{self.server.server_port}":
            self.send_error(403)
            return
        path = urlsplit(self.path).path
        fixture = self.server.fixture
        config = fixture["config"]
        mime = "text/html; charset=utf-8"
        if path in {"/config", "/status"}:
            body = json.dumps(config if path == "/config" else {"models": fixture["installed"]}).encode()
            mime = "application/json"
        elif re.fullmatch(r"/page/[a-z0-9-]{1,32}", path):
            token = path.split("/")[-1]
            body = (f'<!doctype html><html lang="en"><title>{token}</title>'
                    f'<body data-token="{token}"><p id="sample">{ENGLISH}</p></body>').encode()
        elif path in {"/attachment/complete", "/attachment/cancel"}:
            kind = path.split("/")[-1]
            self.send_response(200)
            self.send_header("Content-Type", "application/octet-stream")
            self.send_header("Content-Disposition", f'attachment; filename="{kind}.bin"')
            self.send_header("Content-Length", str(len(ATTACHMENT)))
            self.end_headers()
            try:
                self.wfile.write(ATTACHMENT[:8192])
                self.wfile.flush()
                if fixture["release"][kind].wait(40):
                    self.wfile.write(ATTACHMENT[8192:])
            except (BrokenPipeError, ConnectionResetError):
                pass
            return
        elif path.startswith("/case/"):
            kind = path.removeprefix("/case/")
            private = kind.startswith("private-")
            kind = kind.removeprefix("private-")
            if private and not config["privatePdf"]:
                self.send_error(404)
                return
            if kind in {"raw-frame", "viewer-frame"}:
                route = path.removesuffix("-frame")
                # Issue a distinct navigation token on the actual inner document too.
                query = parse_qs(urlsplit(self.path).query)
                token = query.get("token", [""])[0]
                target = fixture["other"] + route + "?" + urlencode({"token": token})
                if private and kind == "raw-frame":
                    target += "#page=" + str(config["privatePage"]) + "&view=Fit"
                body = ('<!doctype html><style>*{margin:0}iframe{display:block;width:100vw;height:100vh;border:0}</style>'
                        f'<iframe src="{target}"></iframe>').encode()
            elif kind in {"raw", "control-empty"}:
                mime = "application/pdf"
                body = fixture["private"] if private else font_pdf(body=kind == "raw", registration=True)
            elif kind == "viewer" and config["pdfjs"]:
                body = VIEWER.replace(b"/font.pdf", b"/case/private-raw" if private else b"/case/raw")
                if private:
                    body = body.replace(b"getPage(1)", f"getPage({config['privatePage']})".encode())
            else:
                self.send_error(404)
                return
        elif path.startswith("/pdfjs/") and config["pdfjs"]:
            rel = path.removeprefix("/pdfjs/")
            allowed = rel in PDFJS_HASHES or re.fullmatch(r"(?:standard_fonts|cmaps|wasm)/[\w.-]+", rel)
            file = (fixture["pdfjs"] / rel).resolve()
            if not allowed or not file.is_relative_to(fixture["pdfjs"]) or not file.is_file():
                self.send_error(404)
                return
            body = file.read_bytes()
            mime = "application/javascript" if file.suffix == ".mjs" else mimetypes.guess_type(file)[0] or "application/octet-stream"
        else:
            return super().do_GET()
        self.send_response(200)
        self.send_header("Content-Type", mime)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        try:
            self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError):
            pass


@contextlib.contextmanager
def servers(fixture):
    instances = []
    try:
        for _ in range(2):
            server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Fixture)
            server.daemon_threads = True
            server.fixture = fixture
            instances.append(server)
            threading.Thread(target=server.serve_forever, daemon=True).start()
        fixture["other"] = f"http://127.0.0.1:{instances[1].server_port}"
        fixture["config"]["otherOrigin"] = fixture["other"]
        yield f"http://127.0.0.1:{instances[0].server_port}/"
    finally:
        for release in fixture["release"].values():
            release.set()
        for server in instances:
            server.shutdown()
            server.server_close()


def validated_fixtures(args, run):
    pdfjs = args.pdfjs_dir.resolve() if args.pdfjs_dir else None
    if pdfjs:
        manifest = json.loads((pdfjs / "package.json").read_text())
        if (manifest["name"], manifest["version"]) != ("pdfjs-dist", "5.4.624"):
            raise ValueError("expected pdfjs-dist 5.4.624")
        for path, expected in PDFJS_HASHES.items():
            if digest(pdfjs / path) != expected:
                raise ValueError(f"PDF.js module digest mismatch: {path}")
    models = []
    if args.model_fixtures:
        entries = json.loads((ROOT / "assets/translation/translation-models.json").read_text())["enpl"]
        for role in ("model", "lex", "vocab"):
            entry = entries[role]
            sha = entry["expectedSha256Hash"]
            file = args.model_fixtures / (sha + ".bin")
            if file.stat().st_size != entry["size"] or digest(file) != sha:
                raise ValueError(f"model fixture mismatch: {role}")
            models.append(file)
    private = None
    if args.private_pdf:
        if not 0 < args.private_pdf.stat().st_size <= 64 * 1024 * 1024:
            raise ValueError("private PDF must be at most 64 MiB")
        private = args.private_pdf.read_bytes()
        if not private.startswith(b"%PDF-"):
            raise ValueError("invalid private PDF")
    return {"pdfjs": pdfjs, "private": private, "models": models, "installed": False,
            "release": {kind: threading.Event() for kind in ("complete", "cancel")},
            "config": {"run": run, "pdfjs": bool(pdfjs), "privatePdf": private is not None, "models": bool(models),
                       "english": ENGLISH, "privatePage": args.private_page, "attachmentSize": len(ATTACHMENT)}}


def ppm_pixels(path):
    if path.stat().st_size > 64 * 1024 * 1024:
        raise ValueError("oversized PPM")
    data = path.read_bytes()
    header = re.match(rb"P6\s+(\d+)\s+(\d+)\s+255\r?\n", data)
    if not header:
        raise ValueError("invalid binary PPM header")
    width, height = map(int, header.groups())
    rgb = data[header.end():]
    if not width or not height or len(rgb) != 3 * width * height:
        raise ValueError("invalid PPM dimensions/length")
    return width, height, rgb


def image_score(path, empty):
    # Both squares have known page coordinates. This works for browser zoom,
    # Retina and Chromium PDF viewer margins without counting the viewer chrome.
    width, height, rgb = ppm_pixels(path)

    def anchor(color):
        # Pixel-aligned three-pixel runs exclude incidental antialiasing.
        matches = [m.start() // 3 for m in re.finditer(color * 3, rgb) if m.start() % 3 == 0]
        if len(matches) < 3:
            raise ValueError("missing PDF registration mark")
        return statistics.median(i % width for i in matches) + 1, statistics.median(i // width for i in matches)

    x, y = anchor(b'\x00\xff\x00')
    xx, yy = anchor(b'\xff\x00\xff')
    sx, sy = (xx - x) / 108, (yy - y) / 140
    if min(sx, sy) < .3 or abs(sx / sy - 1) > .12:
        raise ValueError("inconsistent registration geometry")
    # Body lines at y=580,540,500; exclude rule at y=620 and all bullets at x=78.
    left, right = round(x + 6*sx), round(x + 91*sx)
    top, bottom = round(y + 21*sy), round(y + 126*sy)
    if not (0 <= left < right <= width and 0 <= top < bottom <= height):
        raise ValueError("body glyph crop outside image")
    dark = 0
    for row in range(top, bottom):
        for i in range(3*(row*width+left), 3*(row*width+right), 3):
            dark += max(rgb[i:i+3]) < 100
    if (empty and dark > 2) or (not empty and dark < max(12, 35*sx*sy)):
        raise ValueError(f"body glyph assertion failed: {dark} dark pixels, empty={empty}")
    return {"width": width, "height": height, "bodyDarkPixels": dark, "pageScale": [sx, sy]}


def valid_public_capture(record):
    if not isinstance(record, dict) or set(record) != {"width", "height", "bodyDarkPixels", "pageScale"}:
        return False
    width, height, dark = record["width"], record["height"], record["bodyDarkPixels"]
    scale = record["pageScale"]
    return (all(type(n) is int for n in (width, height, dark))
            and width > 0 and height > 0 and 0 <= dark <= width * height
            and isinstance(scale, list) and len(scale) == 2
            and all(type(n) in (float, int) and 0 < n < float("inf") for n in scale))


def sample(group, phase, elapsed, tab_renderers, check_stop=lambda: None):
    deadline = time.monotonic() + PROCESS_SAMPLE_SECONDS
    with subprocess.Popen(["ps", "-ww", "-axo", "pid=,ppid=,pgid=,rss=,time=,args="],
                          stdout=subprocess.PIPE, text=True, start_new_session=True) as sampler:
        try:
            while True:
                check_stop()
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    raise TimeoutError("ps exceeded the process sampling deadline")
                try:
                    listing, _ = sampler.communicate(timeout=min(.1, remaining))
                    break
                except subprocess.TimeoutExpired:
                    continue
            if sampler.returncode:
                raise RuntimeError(f"ps exited {sampler.returncode}")
        finally:
            if sampler.returncode is None:
                # The sampler owns a separate session, including any child holding stdout.
                with contextlib.suppress(ProcessLookupError):
                    os.killpg(sampler.pid, signal.SIGKILL)
                sampler.wait()
    members = []
    for line in listing.splitlines():
        parts = line.split(None, 5)
        if len(parts) != 6 or parts[2] != str(group):
            continue
        pid, _, _, rss, clock, command = parts
        days, _, clock = clock.rpartition("-")
        seconds = float(days or 0) * 86400
        for position, field in enumerate(reversed(clock.split(":"))):
            seconds += float(field) * 60**position
        pss = None
        if sys.platform.startswith("linux"):
            try:
                contents = Path(f"/proc/{pid}/smaps_rollup").read_text()
                pss = int(re.search(r"^Pss:\s+(\d+) kB$", contents, re.M)[1])
            except (OSError, TypeError):
                pass
        role_match = re.search(r"(?:^|\s)--type=([a-z-]+)(?:\s|$)", command)
        role = role_match[1] if role_match else "unspecified"
        renderer = int(pid) in tab_renderers or role == "renderer"
        members.append((int(pid), int(rss), seconds, pss, renderer, role))
    parent = next((p for p in members if p[0] == group), None)
    if not parent:
        return None
    return {"elapsed": round(elapsed, 2), "qtTabRendererPids": sorted(tab_renderers & {p[0] for p in members}),
            "osRoles": {name: sum(p[5] == name for p in members) for name in sorted({p[5] for p in members})}, "phase": phase, "parentPid": group, "parentCount": 1,
            "parentRssKiB": parent[1], "parentCpuSeconds": parent[2], "processCount": len(members),
            "rendererPids": sorted(p[0] for p in members if p[4]), "rendererCount": sum(p[4] for p in members),
            "rendererRssKiB": sum(p[1] for p in members if p[4]),
            "liveRendererCpuSeconds": round(sum(p[2] for p in members if p[4]), 2),
            "treeRssKiB": sum(p[1] for p in members), "liveTreeCpuSeconds": round(sum(p[2] for p in members), 2),
            "treePssKiB": sum(p[3] for p in members) if all(p[3] is not None for p in members) else None,
            "pssReadableProcesses": sum(p[3] is not None for p in members)}


def _darwin_group_exited(proc):
    # XNU can return EPERM for a group containing only unreaped zombies. Reap
    # our child first; its exit alone says nothing about surviving descendants.
    deadline = time.monotonic() + GROUP_EXIT_GRACE_SECONDS
    while True:
        proc.poll()
        try:
            os.killpg(proc.pid, 0)
        except ProcessLookupError:
            return proc.poll() is not None
        except PermissionError as error:
            if error.errno != errno.EPERM:
                raise
        else:
            return False
        if time.monotonic() >= deadline:
            break
        time.sleep(.025)
    if proc.poll() is None:
        return False

    # Only the exceptional Darwin path enumerates processes. A failed or
    # incomplete listing cannot establish successful cleanup.
    listing = subprocess.run(
        ["/bin/ps", "-axo", "pid=,pgid=,stat="], check=True, capture_output=True,
        text=True, timeout=GROUP_STATE_SECONDS, env=dict(os.environ, LC_ALL="C"),
    ).stdout
    if len(listing) > 1024 * 1024:
        raise RuntimeError("oversized process-group cleanup listing")
    supervisor_seen = False
    live = False
    for line in listing.splitlines():
        fields = line.split()
        if len(fields) != 3 or not all(field.isdecimal() for field in fields[:2]):
            raise RuntimeError("malformed process-group cleanup listing")
        pid, group = map(int, fields[:2])
        supervisor_seen |= pid == os.getpid()
        if group == proc.pid and not fields[2].startswith("Z"):
            live = True
    if not supervisor_seen:
        raise RuntimeError("process-group cleanup listing omitted the supervisor")
    return not live


def _signal_owned_group(proc, sig):
    proc.poll()
    try:
        os.killpg(proc.pid, sig)
    except ProcessLookupError:
        return False
    except PermissionError as error:
        if (error.errno != errno.EPERM or sys.platform != "darwin"
                or not _darwin_group_exited(proc)):
            raise
        return False
    return True


def cleanup(proc):
    for sig in (signal.SIGTERM, signal.SIGKILL):
        if not _signal_owned_group(proc, sig):
            break
        if sig == signal.SIGTERM:
            try:
                proc.wait(timeout=2)
            except subprocess.TimeoutExpired:
                pass
    proc.wait(timeout=2)


def write_json(path, value):
    path.write_text(json.dumps(value, indent=2) + "\n")


def provenance(binary, app, build_report, check_stop=lambda: None):
    env = clean_env() if app else os.environ
    # platform.platform() shells out to uname/file on supported Unix hosts.
    # Use the kernel's own identity so only our supervised Git queries start children.
    system = os.uname()
    platform_label = f"{system.sysname}-{system.release}-{system.machine}"
    if system.sysname == "Darwin" and (mac_version := platform.mac_ver()[0]):
        platform_label = f"macOS-{mac_version}-{system.machine}"
    elif system.sysname == "Linux" and "CS_GNU_LIBC_VERSION" in os.confstr_names:
        libc = os.confstr("CS_GNU_LIBC_VERSION")
        if libc:
            platform_label += "-with-" + libc.replace(" ", "")
    build = {"binary": str(binary), "binarySha256": digest(binary), "machine": system.machine,
             "platform": platform_label, "python": platform.python_version(),
             "session": env.get("QT_QPA_PLATFORM", "default"), "backend": env.get("QT_QUICK_BACKEND", "default")}
    if app:
        build["app"] = str(app.resolve())
    if build_report:
        build["suppliedBuildReportSha256"] = digest(build_report)
    build.update(source_provenance(ROOT, check_stop))
    return build


def expected_workload(pdfjs, models, private):
    required = {"restored-reject-other-query", "restored-reject-other-fragment", "scopes", "local-page-publication", "close-metadata", "accelerated-control-discard", "translation-navigation-cancel",
                "download-complete-terminal", "download-cancel-terminal", "soak-observe", "natural-result", "cleanup", "quiet-final"}
    required.update({"translated-dom-1", "translated-dom-2", "original-dom-1", "original-dom-2", "translation-cancel"}
                    if models else {"translation-inference-skipped"})
    modes = ["raw", "raw-frame"]
    if pdfjs:
        modes += ["viewer", "viewer-frame"]
    else:
        required.add("pdfjs-skipped")
    if private:
        modes += ["private-" + m for m in modes]
    expected = {f"{p}-{m}-{i}" for p in ("initial", "restored") for m in modes for i in (0, 1)}
    expected.update(["initial-control-empty-0", "initial-control-empty-1"])
    return required, expected


def run(args, check_stop):
    binary = (args.binary or args.app / "Contents/MacOS/oriel-browser").resolve(strict=True)
    if not os.access(binary, os.X_OK):
        raise ValueError("expected an executable binary")
    out = args.output.resolve()
    out.mkdir(mode=0o700, parents=True, exist_ok=True)
    if any(out.iterdir()):
        raise ValueError("output must be new or empty")
    out.chmod(0o700)
    run_id = os.environ.get("ORIEL_REBUILD_RUN_ID") or uuid.uuid4().hex
    if not re.fullmatch(r"[0-9a-f]{32}", run_id):
        raise ValueError("invalid native run identity")
    fixture = validated_fixtures(args, run_id)
    info = provenance(binary, args.app, args.build_report, check_stop)
    info.update(run=run_id, requestedSeconds=args.seconds, mode="package" if args.package else "performance")
    events, samples, passed, captures, markers = [], [], set(), {}, set()
    started = time.monotonic()
    phase = "startup"
    tab_renderers = set()
    status = "failed"
    message = ""
    cleanup_error = ""
    with tempfile.TemporaryDirectory(prefix="oriel-native-") as work, servers(fixture) as origin:
        data, downloads = (Path(work) / name for name in ("data", "downloads"))
        data.mkdir(mode=0o700)
        downloads.mkdir(mode=0o700)
        env = dict(clean_env() if args.app else os.environ, ORIEL_PACKAGE_SMOKE_ID=run_id,
                   ORIEL_PACKAGE_SMOKE_DATA_DIR=str(data), QT_MESSAGE_PATTERN="%{category}: %{message}",
                   NO_PROXY="localhost,127.0.0.1", no_proxy="localhost,127.0.0.1")
        # Isolate all ancillary Qt/Chromium caches and preferences for this process.
        for var, directory in [("HOME", "home"), ("XDG_CONFIG_HOME", "config"),
                               ("XDG_DATA_HOME", "xdg-data"), ("XDG_CACHE_HOME", "cache")]:
            path = Path(work) / directory
            path.mkdir(mode=0o700)
            env[var] = str(path)
        command = [str(binary), "--oriel-package-smoke-test", origin, str(downloads)]
        if not args.package:
            command += ["--oriel-performance-check", str(args.seconds)]
        check_stop()
        proc = subprocess.Popen(command, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, start_new_session=True)
        try:
            check_stop()
            info["pid"] = proc.pid
            write_json(out / "process.json", info)
            print(f"Oriel PID {proc.pid}   {out / 'process.json'}", flush=True)
            deadline = started + (125 if args.package else args.seconds + 420)
            next_sample = started
            interval = 5 if args.seconds < 900 else 15
            buffer = b""
            with selectors.DefaultSelector() as selector, (out / "events.jsonl").open("w") as records, (out / "samples.jsonl").open("w") as series, (out / "application.log").open("w") as log:
                selector.register(proc.stdout, selectors.EVENT_READ)
                while True:
                    check_stop()
                    now = time.monotonic()
                    if now >= deadline:
                        raise RuntimeError(f"application deadline in {phase}")
                    if now >= next_sample:
                        row = sample(proc.pid, phase, now - started, tab_renderers, check_stop)
                        if row:
                            samples.append(row)
                            series.write(json.dumps(row) + "\n")
                            series.flush()
                        next_sample = now + interval
                    if not selector.select(timeout=min(1, max(.05, next_sample - now))):
                        continue
                    chunk = os.read(proc.stdout.fileno(), 65536)
                    buffer += chunk
                    if len(buffer) > 1024 * 1024:
                        raise RuntimeError("unbounded output line")
                    lines = buffer.split(b"\n")
                    buffer = lines.pop()
                    for raw in lines:
                        line = raw.decode("utf-8", "replace")
                        if log.tell() < 512 * 1024:
                            log.write(line[:2000] + "\n")
                            log.flush()
                        if "ORIEL_PACKAGE_SMOKE_FAILED" in line or "ORIEL_PERFORMANCE_ARGUMENT_ERROR" in line:
                            raise RuntimeError(line[-500:])
                        markers.update(m for m in PACKAGE_MARKERS if m in line)
                        if not line.startswith("qml: ORIEL_PERF_EVENT "):
                            continue
                        event = json.loads(line.split("ORIEL_PERF_EVENT ", 1)[1])
                        if event["run"] != run_id or len(events) >= 4096:
                            raise RuntimeError("event identity/count mismatch")
                        event["elapsed"] = round(now-started, 3)
                        events.append(event)
                        records.write(json.dumps(event) + "\n")
                        records.flush()
                        phase, kind = event["phase"], event["event"]
                        if kind == "failed":
                            raise RuntimeError(f"{phase}: {event['reason']}")
                        if kind == "tab-renderers":
                            pids = event["pids"]
                            if not isinstance(pids, list) or len(pids) > 128 or any(type(p) is not int or p <= 0 for p in pids):
                                raise RuntimeError("invalid native renderer identity")
                            tab_renderers = set(pids)
                        if kind == "pass":
                            passed.add(phase)
                            if phase.startswith("quiet-"):
                                row = sample(proc.pid, phase, time.monotonic() - started, tab_renderers, check_stop)
                                if row:
                                    samples.append(row)
                                    series.write(json.dumps(row) + "\n")
                                    series.flush()
                        if kind == "provision-models":
                            target = data / "translation-models"
                            target.mkdir(mode=0o700, exist_ok=True)
                            for model in fixture["models"]:
                                file = target / model.name
                                shutil.copyfile(model, file)
                                file.chmod(0o600)
                            fixture["installed"] = True
                        if kind == "release-attachment":
                            fixture["release"][event["kind"]].set()
                        if kind == "capture":
                            name = event["name"]
                            if not re.fullmatch(r"(initial|restored)-(private-)?(control-empty|raw|viewer)(-frame)?-[01]", name) or name in captures:
                                raise RuntimeError("invalid/duplicate capture identity")
                            file = downloads / (name + ".ppm")
                            if "-private-" in name:
                                width, height, _ = ppm_pixels(file)
                                shutil.move(file, out / file.name)
                                captures[name] = {"width": width, "height": height, "privateCapture": True,
                                                  "bodyCheck": "requires document-specific analysis"}
                            else:
                                try:
                                    captures[name] = image_score(file, "control-empty" in name)
                                except ValueError:
                                    shutil.move(file, out / ("failed-" + file.name))
                                    raise
                                file.unlink()
                    if not chunk:
                        break
            code = proc.wait(timeout=5)
            if code:
                raise RuntimeError(f"application exited {code}")
            if args.package:
                if missing := PACKAGE_MARKERS - markers:
                    raise RuntimeError(f"missing package markers: {sorted(missing)}")
            else:
                required, expected = expected_workload(args.pdfjs_dir, args.model_fixtures, args.private_pdf)
                if required - passed or set(captures) != expected or not events or events[-1]["event"] != "done":
                    raise RuntimeError(f"incomplete workload phases {required-passed}, captures {expected-set(captures)}")
                if not any(r["rendererCount"] and r["qtTabRendererPids"] for r in samples):
                    raise RuntimeError("no native tab renderer confirmed in the monitored process group")
                if (downloads / "complete.bin").read_bytes() != ATTACHMENT or list(downloads.iterdir()) != [downloads / "complete.bin"]:
                    raise RuntimeError("completed bytes or cancelled-download cleanup mismatch")
                observation = [e["elapsed"] for e in events if (e["phase"], e["event"]) in {("soak-start","begin"),("soak-observe","pass")}]
                if len(observation) != 2 or observation[1] - observation[0] + 1 < args.seconds:
                    raise RuntimeError("requested observation interval incomplete")
            check_stop()
            status = "passed"
        except (OSError, ValueError, RuntimeError, subprocess.SubprocessError) as error:
            message = str(error)
        finally:
            try:
                cleanup(proc)
            except (OSError, ValueError, RuntimeError, subprocess.SubprocessError) as error:
                cleanup_error = f"native process cleanup failed: {error}"
                message = message or cleanup_error
                status = "failed"
            finally:
                proc.stdout.close()
            quiet = {}
            for name in dict.fromkeys(r["phase"] for r in samples if r["phase"].startswith("quiet-")):
                values = [r["treeRssKiB"] for r in samples if r["phase"] == name]
                if values:
                    quiet[name] = {"n": len(values), "min": min(values), "median": statistics.median(values), "max": max(values)}
            rounds = [row["median"] for name, row in quiet.items() if name.startswith("quiet-round-")]
            trend = rounds[-1] - rounds[0] if len(rounds) >= 2 else None
    try:
        check_stop()
    except RuntimeError as error:
        status, message = "failed", message or str(error)
    write_json(out / "summary.json", {**info, "result": status, "reason": message, "lastPhase": phase,
               "cleanupError": cleanup_error,
               "exitCode": proc.returncode, "elapsed": round(time.monotonic()-started, 2),
               "markers": sorted(markers), "passed": sorted(passed), "captures": captures, "quietTreeRssKiB": quiet,
               "matchedQuietMedianChangeKiB": trend, "peakTreeRssKiB": max((r["treeRssKiB"] for r in samples), default=None),
               "measurement": "Summed RSS includes shared pages repeatedly. CPU is cumulative for currently live processes."})
    if status != "passed":
        detail = f"; {cleanup_error}" if cleanup_error and cleanup_error != message else ""
        raise RuntimeError(message + detail)
    print(f"PASS {out / 'summary.json'}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    source = parser.add_mutually_exclusive_group(required=True)
    source.add_argument("--binary", type=Path)
    source.add_argument("--app", type=Path)
    parser.add_argument("--seconds", type=int, default=180)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--build-report", type=Path, help="record the digest of the matching local build report")
    parser.add_argument("--pdfjs-dir", type=Path)
    parser.add_argument("--model-fixtures", type=Path)
    parser.add_argument("--private-pdf", type=Path)
    parser.add_argument("--private-page", type=int, default=1, help="1-based private document page")
    parser.add_argument("--package", action="store_true", help="run ordinary package smoke on this exact binary")
    args = parser.parse_args()
    if not 1 <= args.seconds <= 7200:
        parser.error("--seconds must be in [1, 7200]")
    if not 1 <= args.private_page <= 10000 or (args.private_page != 1 and not args.private_pdf):
        parser.error("--private-page requires a private PDF and a page number in [1, 10000]")
    os.umask(0o077)
    stopping = None

    def request_stop(signum, _frame):
        # Defer unwinding so a signal during Popen cannot strand the new session
        # before the supervisor obtains its PID and enters its cleanup block.
        nonlocal stopping
        stopping = signum

    def check_stop():
        if stopping is not None:
            raise RuntimeError(f"interrupted by {signal.Signals(stopping).name}")

    previous = {}
    try:
        for sig in (signal.SIGTERM, signal.SIGHUP, signal.SIGINT):
            previous[sig] = signal.signal(sig, request_stop)
        run(args, check_stop)
    finally:
        for sig, handler in previous.items():
            signal.signal(sig, handler)


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, ValueError) as error:
        sys.exit(f"Oriel smoke failed: {error}")
