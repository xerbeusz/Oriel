"""Build and exercise the complete Oriel application against an isolated HTTPS fixture.

Requires the project's supported C++ Qt SDK, Rust and OpenSSL. Run from a Git
checkout or an unchanged source archive with the desktop QMAKE/build environment:
    python3 scripts/full_app_auth_qt_test.py --work-dir /absolute/new/test-directory

Only PackageSmoke.qml is replaced in a temporary source copy, with an in-process
QtTest driver. Main, TabSurface, CXX-Qt, the worker and the encrypted vault remain
production code. A test-only profile trusts an ephemeral CA through Qt's normal
profile API. No certificate-error override or Chromium startup flag is used.
This test does not exercise macOS Keychain or physical passkey authenticators.
"""

from __future__ import annotations

import argparse
import http.server
import json
import os
from pathlib import Path
import shutil
import signal
import ssl
import subprocess
import sys
import tempfile
import threading
from urllib.parse import parse_qs, urlsplit
import uuid

from source_inventory import SourceInventoryError, copy_source_files


ROOT = Path(__file__).resolve().parents[1]
USER = "fixtureuser"
PASSWORD = "fixturepassword"
MASTER = "Oriel full flow master password 2026"
MARKER = "ORIEL_FULL_AUTH_OK_v1"
POPUP_MARKER = "ORIEL_FULL_AUTH_POPUP_OK_v1"


class FixturePage(http.server.BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def handle(self):
        try:
            super().handle()
        except (BrokenPipeError, ConnectionResetError, ssl.SSLError):
            pass

    def page(self, content, status=200, location=None):
        body = content.encode()
        self.send_response(status)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        if location:
            self.send_header("Location", location)
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        path = urlsplit(self.path).path
        if path in {"/", "/login"}:
            self.page("""<!doctype html><meta charset=utf-8><title>Oriel full authentication fixture</title>
                <style>body{margin:30px}input,button{display:block;width:240px;height:40px;margin-bottom:20px}</style>
                <form method=post action=/session><input id=u name=username autocomplete=username>
                <input id=p name=password type=password autocomplete=current-password>
                <button id=go>Sign in</button></form>""")
        elif path == "/done":
            self.page("<!doctype html><meta charset=utf-8><h1>Signed in</h1>")
        elif path == "/popup-opener":
            self.server.popup_opener_count += 1
            self.page("""<!doctype html><meta charset=utf-8><title>Oriel popup opener fixture</title>
                <style>body{margin:30px}button{display:block;width:260px;height:40px;margin-bottom:20px}</style>
                <button id=open-popup>Open identity window</button>
                <button id=close-ordinary>Try closing this ordinary tab</button>
                <output id=popup-result>waiting</output>
                <script>
                document.querySelector('#open-popup').addEventListener('click', event => {
                    window.__popupTrusted = event.isTrusted;
                    window.__popup = window.open('/popup-child', '_blank', 'popup,width=420,height=280');
                });
                window.addEventListener('message', event => {
                    if (event.origin === location.origin && event.source === window.__popup
                            && event.data === 'fixture-popup-finished')
                        document.querySelector('#popup-result').textContent = 'finished';
                });
                document.querySelector('#close-ordinary').addEventListener('click', event => {
                    window.__ordinaryCloseTrusted = event.isTrusted;
                    window.close();
                });
                </script>""")
        elif path == "/popup-child":
            self.server.popup_child_count += 1
            self.page("""<!doctype html><meta charset=utf-8><title>Oriel identity window fixture</title>
                <style>body{margin:30px}button{width:260px;height:40px}</style>
                <button id=finish-popup>Finish identity flow</button>
                <script>
                document.querySelector('#finish-popup').addEventListener('click', event => {
                    if (event.isTrusted && window.opener) {
                        window.opener.postMessage('fixture-popup-finished', location.origin);
                        window.close();
                    }
                });
                </script>""")
        elif path == "/favicon.ico":
            self.page("", status=204)
        else:
            self.page("Not found", status=404)

    def do_POST(self):
        if self.path != "/session":
            self.page("Not found", status=404)
            return
        size = int(self.headers.get("Content-Length", "0"))
        if not 0 < size <= 8192:
            self.page("Invalid request", status=400)
            return
        values = parse_qs(self.rfile.read(size).decode())
        self.server.post_count += 1
        if values.get("username") == [USER] and values.get("password") == [PASSWORD]:
            self.server.success_count += 1
            self.page("", status=303, location="/done")
        else:
            self.page("<!doctype html><p role=alert>Incorrect username or password</p>")


def make_certificates(work: Path):
    """A per-test CA and a localhost leaf; never install either system-wide."""
    ca, ca_key = work / "fixture-ca.pem", work / "fixture-ca.key"
    key, csr, cert = work / "localhost.key", work / "localhost.csr", work / "localhost.pem"
    extension = work / "localhost.ext"
    extension.write_text(
        "\n".join(
            [
                "basicConstraints=critical,CA:FALSE",
                "keyUsage=critical,digitalSignature,keyEncipherment",
                "extendedKeyUsage=serverAuth",
                "subjectAltName=DNS:localhost,IP:127.0.0.1",
                "",
            ]
        )
    )
    commands = [
        [
            "openssl",
            "req",
            "-x509",
            "-newkey",
            "rsa:2048",
            "-nodes",
            "-sha256",
            "-days",
            "1",
            "-subj",
            "/CN=Oriel isolated authentication fixture CA",
            "-keyout",
            str(ca_key),
            "-out",
            str(ca),
            "-addext",
            "basicConstraints=critical,CA:TRUE,pathlen:0",
            "-addext",
            "keyUsage=critical,keyCertSign,cRLSign",
        ],
        [
            "openssl",
            "req",
            "-new",
            "-newkey",
            "rsa:2048",
            "-nodes",
            "-sha256",
            "-subj",
            "/CN=localhost",
            "-keyout",
            str(key),
            "-out",
            str(csr),
        ],
        [
            "openssl",
            "x509",
            "-req",
            "-in",
            str(csr),
            "-CA",
            str(ca),
            "-CAkey",
            str(ca_key),
            "-CAcreateserial",
            "-days",
            "1",
            "-sha256",
            "-extfile",
            str(extension),
            "-out",
            str(cert),
        ],
    ]
    for command in commands:
        subprocess.run(
            command, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, timeout=30
        )
    for private in (key, ca_key):
        private.chmod(0o600)
    return ca, cert, key


def copy_sources(destination: Path):
    """Copy the source inventory before substituting the test-only QML driver."""
    driver = "scripts/fixtures/FullAppAuthSmoke.qml"
    package_smoke = "qml/PackageSmoke.qml"
    copy_source_files(ROOT, destination, required=(driver, package_smoke))
    shutil.copy2(destination / driver, destination / package_smoke)


def run(work: Path, binary: Path | None, timeout: int):
    work.mkdir(parents=True, exist_ok=True)
    if any(work.iterdir()):
        raise RuntimeError("The work directory must be empty")
    work.chmod(0o700)
    environment = os.environ.copy()
    # These are standard rendering choices only; production rejects engine
    # security overrides, including externally enabled remote debugging.
    if (
        sys.platform.startswith("linux")
        and not environment.get("DISPLAY")
        and not environment.get("WAYLAND_DISPLAY")
    ):
        environment.setdefault("QT_QPA_PLATFORM", "offscreen")
        environment.setdefault("QT_QUICK_BACKEND", "software")
    environment.update({"NO_PROXY": "localhost,127.0.0.1", "no_proxy": "localhost,127.0.0.1"})
    if binary is None:
        source = work / "source"
        source.mkdir()
        copy_sources(source)
        target = Path(environment.get("CARGO_TARGET_DIR", str(ROOT / "target"))).resolve()
        environment["CARGO_TARGET_DIR"] = str(target)
        target_binary = target / "debug/oriel-browser"
        previous_binary = work / "previous-target-binary"
        if target_binary.is_file():
            shutil.copy2(target_binary, previous_binary)
        print(
            "Building the production application with the isolated in-process test driver…",
            flush=True,
        )
        try:
            with (work / "build.log").open("w") as log:
                subprocess.run(
                    ["cargo", "build", "--locked", "-p", "oriel-desktop", "--bin", "oriel-browser"],
                    cwd=source,
                    env=environment,
                    stdout=log,
                    stderr=subprocess.STDOUT,
                    check=True,
                )
            # Keep the test executable separate from an ordinary development build.
            binary = work / "oriel-auth-test-browser"
            shutil.copy2(target_binary, binary)
        finally:
            if previous_binary.exists():
                # Replace the directory entry, not a potential Cargo hard link.
                os.replace(previous_binary, target_binary)
            elif target_binary.exists():
                target_binary.unlink()
    else:
        binary = binary.resolve()

    ca, cert, key = make_certificates(work)
    data = work / "profile"
    data.mkdir(mode=0o700)
    environment.update(
        {"ORIEL_PACKAGE_SMOKE_ID": uuid.uuid4().hex, "ORIEL_PACKAGE_SMOKE_DATA_DIR": str(data)}
    )
    with http.server.ThreadingHTTPServer(("127.0.0.1", 0), FixturePage) as server:
        server.daemon_threads = True
        server.post_count = server.success_count = 0
        server.popup_opener_count = server.popup_child_count = 0
        tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        tls.load_cert_chain(cert, key)
        server.socket = tls.wrap_socket(server.socket, server_side=True)
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        url = f"https://localhost:{server.server_port}/"
        command = [str(binary), "--oriel-package-smoke-test", url, str(ca), "--oriel-auth-debug"]
        log_path = work / "application.log"
        try:
            with (
                log_path.open("w") as log,
                subprocess.Popen(
                    command,
                    cwd=work,
                    env=environment,
                    stdout=log,
                    stderr=subprocess.STDOUT,
                    start_new_session=True,
                ) as process,
            ):
                try:
                    status = process.wait(timeout=timeout)
                except subprocess.TimeoutExpired:
                    os.killpg(process.pid, signal.SIGTERM)
                    try:
                        process.wait(timeout=5)
                    except subprocess.TimeoutExpired:
                        os.killpg(process.pid, signal.SIGKILL)
                        process.wait()
                    raise RuntimeError(f"Full application test timed out; inspect {log_path}")
        finally:
            server.shutdown()
            thread.join(timeout=5)
    output = log_path.read_text(errors="replace")
    if status != 0 or MARKER not in output or POPUP_MARKER not in output:
        raise RuntimeError(
            f"Full application authentication test failed (exit {status}); inspect {log_path}"
        )
    if server.post_count != 1 or server.success_count != 1:
        raise RuntimeError("Unexpected form submissions: filling must never submit automatically")
    if server.popup_opener_count != 1 or server.popup_child_count != 1:
        raise RuntimeError("The complete native popup lifecycle did not reach both HTTPS documents")
    files = list(data.rglob("password-vault.json")) + list(data.rglob("password-vault.json.bak"))
    if len(files) != 2:
        raise RuntimeError("The real application did not persist both encrypted vault copies")
    for path in files:
        contents = path.read_bytes()
        if any(secret.encode() in contents for secret in (USER, PASSWORD, MASTER)):
            raise RuntimeError("Plaintext appeared in the application's persisted vault")
        if not isinstance(json.loads(contents), dict):
            raise RuntimeError("Invalid persisted vault envelope")
    print(
        "PASS: full Main/TabSurface/CXX-Qt/worker/vault authentication flow, one trusted HTTPS POST, "
        "native Save, lock/unlock, stored-credential fill, encrypted primary/backup files, "
        "trusted popup creation/close and ordinary-tab close protection.",
        flush=True,
    )
    print(f"Test diagnostics: {log_path}", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--work-dir",
        type=Path,
        help="New/empty directory to retain the source copy and diagnostics",
    )
    parser.add_argument(
        "--binary", type=Path, help="Reuse a binary already built with FullAppAuthSmoke.qml"
    )
    parser.add_argument(
        "--timeout", type=int, default=180, help="Application test timeout in seconds"
    )
    args = parser.parse_args()
    if args.work_dir:
        run(args.work_dir.resolve(), args.binary, args.timeout)
    else:
        with tempfile.TemporaryDirectory(prefix="oriel-full-auth-") as temporary:
            run(Path(temporary), args.binary, args.timeout)


if __name__ == "__main__":
    try:
        main()
    except SourceInventoryError as error:
        raise SystemExit(str(error)) from None
