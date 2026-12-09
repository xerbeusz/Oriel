"""Native Qt/WebEngine password-offer regression using a local HTTPS fixture.

Requires PySide6 with Qt WebEngine, OpenSSL, and a working Qt platform plugin.
Run: python3 scripts/password_offer_qt_test.py
On a headless host: QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software ...
The production controller, isolated agent, WebChannel, and Popup are loaded.
Only the vault service is replaced with an in-memory classification/save stub.
The harness wires TabSurface's navigation/loading callbacks; it does not launch
the complete Main/TabSurface application or the Rust backend.
No real credentials, installed profile, Keychain, or external sites are used.
"""

import json
import ssl
import subprocess
import tempfile
import threading
import time
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlencode, urlsplit

from PySide6.QtCore import QObject, QPoint, QPointF, QUrl, Qt, Slot, qInstallMessageHandler
from PySide6.QtGui import QGuiApplication
from PySide6.QtQml import QQmlApplicationEngine
from PySide6.QtQuick import QQuickItem
from PySide6.QtTest import QTest
from PySide6.QtWebEngineQuick import QtWebEngineQuick

ROOT = Path(__file__).resolve().parents[1]
USER = "fixtureuser"
PASSWORD = "fixturepassword"
NEW_PASSWORD = "newfixturepassword"
LOGS = []


def qt_message(kind, context, message):
    LOGS.append(message)
    if "ORIEL_AUTH" in message or "Error" in message or "error" in message:
        print(message, flush=True)


class Driver(QObject):
    def __init__(self):
        super().__init__()
        self.calls = []
        self.events = []
        self.navigations = []

    @Slot(str, result=str)
    def originForUrl(self, url):
        parsed = urlsplit(url)
        if parsed.scheme != "https" or not parsed.hostname:
            return ""
        return f"https://{parsed.hostname}" + (
            f":{parsed.port}" if parsed.port and parsed.port != 443 else ""
        )

    @Slot(str, str)
    def vaultCall(self, operation, args):
        self.calls.append((operation, json.loads(args)))

    @Slot(str)
    def event(self, event):
        self.events.append(event)

    @Slot(int, bool, bool, bool)
    def navigation(self, kind, main, form_data, user_initiated):
        self.navigations.append({"type": kind, "main": main, "hasFormData": form_data,
                                 "userInitiated": user_initiated})


class FixtureHandler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *_):
        pass

    def handle(self):
        try:
            super().handle()
        except (BrokenPipeError, ConnectionResetError, ssl.SSLError):
            # Closing the ephemeral view aborts outstanding fixture connections.
            pass

    def send(self, body, status=200, location=None):
        data = body.encode()
        self.send_response(status)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        if location:
            self.send_header("Location", location)
        self.end_headers()
        self.wfile.write(data)

    def return_form(self, destination, method="post"):
        self.send(f'''<!doctype html><meta charset=utf-8>
            <form id=return method="{method}" action="{destination}">
            <input type=hidden name=response value=opaque-fixture-response></form>
            <script>document.getElementById('return').submit()</script>''')

    def do_GET(self):
        if self.path.startswith("/async-login") or self.path.startswith("/async-password"):
            query = urlsplit(self.path).query
            control = parse_qs(query).get("control", [""])[0]
            submit = {
                "button": '<button id=go type=button onclick="this.form.requestSubmit()">Next</button>',
                "anchor": '<a id=go role=button href="#" onclick="event.preventDefault();this.closest(\'form\').requestSubmit()">Next</a>',
            }.get(control, '<button id=go>Sign in</button>')
            username = ('' if self.path.startswith("/async-password") else
                        '<input id=u name=username autocomplete=username>')
            self.send(f'''<!doctype html><meta charset=utf-8>
                <style>body{{margin:30px}}input,button{{display:block;width:240px;height:40px;margin-bottom:20px}}</style>
                <form method=post action="/async-session?{query}">{username}
                <input id=p name=password type=password autocomplete=current-password>
                {submit}</form><p id=result></p>
                <script>
                document.querySelector('form').addEventListener('submit', async event => {{
                    event.preventDefault();
                    const form = event.target;
                    const response = await fetch(form.action, {{
                        method: 'POST', body: new URLSearchParams(new FormData(form))
                    }});
                    const result = await response.text();
                    if (!response.ok) {{
                        document.getElementById('result').setAttribute('role', 'alert');
                        document.getElementById('result').textContent = 'Incorrect password. Try again.';
                        return;
                    }}
                    location.assign(result);
                }});
                </script>''')
        elif self.path.startswith("/new-password"):
            query = urlsplit(self.path).query
            options = parse_qs(query)
            mode = options.get("mode", ["register"])[0]
            label = {"register": "Create account", "reset": "Reset password", "change": "Change password"}[mode]
            current = ('<input id=old name=old type=password autocomplete=current-password>'
                       if mode == "change" else "")
            confirmation = ('' if "single" in options else
                            '<input id=confirm name=confirmation type=password autocomplete=new-password>')
            reveal_confirmation = ('' if "single" in options else
                                   '''<button id=reveal-confirm type=button
                                   onclick="this.form.elements.confirmation.type='text'">Show confirmation</button>''')
            hold = ' onsubmit="event.preventDefault()"' if "hold" in options else ""
            self.send(f'''<!doctype html><meta charset=utf-8>
                <style>body{{margin:30px}}input,button{{display:block;width:240px;height:40px;margin-bottom:20px}}</style>
                <form method=post{hold} action="/new-password-session?{query}">
                <input id=u name=username autocomplete=username>{current}
                <input id=p name=password type=password autocomplete=new-password>{confirmation}
                <button id=reveal-all type=button
                onclick="this.form.querySelectorAll('input[type=password]').forEach(field=>field.type='text')">Show passwords</button>
                {reveal_confirmation}
                <button id=go>{label}</button></form>''')
        elif self.path.startswith("/login"):
            query = urlsplit(self.path).query
            action = "/session" + ("?" + query if query else "")
            target = ' target="_top"' if "target_top=1" in query else ""
            hold = ' onsubmit="event.preventDefault()"' if "hold=1" in query else ""
            leave = (f'<a id=leave href="{self.server.other_origin}/done?explicit=1">Leave sign in</a>'
                     if hold else "")
            if hold and "leave=button" in query:
                leave = f'''<button id=leave type=button onclick='location.assign("{self.server.other_origin}/done?explicit=1")'>Cancel</button>'''
            elif hold and "leave=role" in query:
                leave = f'''<span id=leave role=link tabindex=0 onclick='location.assign("{self.server.other_origin}/done?explicit=1")'>Cancel</span>'''
            elif hold and "leave=guest" in query:
                leave = f'''<button id=leave type=button onclick='location.assign("{self.server.other_origin}/done?explicit=1")'>Continue as guest</button>'''
            username_attrs = f'value="{USER}" readonly' if "readonly" in query else ""
            password_attrs = ('name=challenge type=password aria-label="Security code"'
                              if "masked_otp=1" in query else
                              'name=password type=password autocomplete=current-password')
            auxiliary = '<iframe src="/slow-frame"></iframe>' if "slow" in query else ""
            self.send(f'''<!doctype html><meta charset=utf-8>
                <style>body{{margin:30px}}input,button{{display:block;width:240px;height:40px;margin-bottom:20px}}</style>
                <form method=post{target}{hold} action="{action}"><input id=u name=username autocomplete=username {username_attrs}>
                <input id=p {password_attrs}>
                <button id=go>Sign in</button></form>{auxiliary}{leave}''')
        elif self.path.startswith("/done"):
            if parse_qs(urlsplit(self.path).query).get("response") == ["opaque-fixture-response"]:
                self.server.authentication_responses.append({"method": "GET", "path": "/done"})
            frames = (
                "".join(
                    f'<iframe src="/blank?frame={i}" width=80 height=40></iframe>'
                    for i in range(30)
                )
                if "frames" in self.path
                else ""
            )
            state = parse_qs(urlsplit(self.path).query).get("state", [""])[0]
            challenge = {
                "login": '<input id=remaining-password type=password autocomplete=current-password>',
                "otp": '<label>Verification code<input id=otp autocomplete=one-time-code></label>',
                "error": '<p role=alert>Incorrect password. Try again.</p>',
            }.get(state, "")
            if challenge and "delayed=1" in self.path:
                challenge = ("<script>setTimeout(()=>document.body.insertAdjacentHTML('beforeend',"
                             + json.dumps(challenge) + "),1100)</script>")
            detach = '<script>frameElement.remove()</script>' if "remove=1" in self.path else ""
            self.send("<!doctype html><h1>Session result</h1>" + frames + challenge + detach)
        elif self.path == "/handoff?chain_return=1":
            self.server.handoffs += 1
            self.send("", 303, self.server.primary_origin + "/done?chain_return=1")
        elif self.path == "/relay?form_post_chain=1":
            self.return_form(self.server.primary_origin + "/consume?form_post_chain=1")
        elif self.path.startswith("/identifier"):
            action = "/identity-session?async=1" if "async=1" in self.path else "/identity-session"
            self.send(f'''<!doctype html><style>body{{margin:30px}}input,button{{display:block;width:240px;height:40px;margin-bottom:20px}}</style>
                <form method=post action="{action}"><input id=u name=username autocomplete=username>
                <button id=go>Continue</button></form>''')
        elif self.path == "/password":
            self.send("""<!doctype html><style>body{margin:30px}input,button{display:block;width:240px;height:40px;margin-bottom:20px}</style>
                <form method=post action=/session><input id=p name=password type=password autocomplete=current-password>
                <button id=go>Sign in</button></form>""")
        elif self.path.startswith("/iframe-host"):
            query = urlsplit(self.path).query
            child = (self.server.other_origin + "/relay-frame" if query == "nested=1"
                     else "/login" + ("?" + query if query else ""))
            self.send(f'<!doctype html><style>body{{margin:0}}iframe{{border:0}}</style>'
                      f'<iframe src="{child}" width=800 height=600></iframe>')
        elif self.path == "/relay-frame":
            self.send('<!doctype html><style>body{margin:0}iframe{border:0}</style>'
                      f'<iframe src="{self.server.primary_origin}/login" width=800 height=600></iframe>')
        elif self.path.startswith("/blank"):
            self.send("<!doctype html><p>Auxiliary content</p>")
        elif self.path == "/slow-frame":
            self.server.slow_frame_release.wait(8)
            try:
                self.send("<!doctype html><p>Auxiliary content loaded</p>")
            except (BrokenPipeError, ConnectionResetError, ssl.SSLError):
                pass  # The top document may have navigated before this frame.
        else:
            self.send("", 404)

    def do_POST(self):
        data = self.rfile.read(int(self.headers.get("Content-Length", "0")))
        values = parse_qs(data.decode())
        if self.path in {"/done?form_post=1", "/consume?form_post_chain=1"}:
            self.server.authentication_responses.append({"method": "POST", "path": self.path, "fields": values})
            if values != {"response": ["opaque-fixture-response"]}:
                self.send("Invalid response", 400)
            elif self.path.startswith("/consume"):
                self.send("", 303, self.server.other_origin + "/done?form_post_chain=1")
            else:
                self.send("<!doctype html><h1>Signed in</h1>")
            return
        self.server.submissions.append(values)
        if self.path.startswith("/async-session?"):
            query = urlsplit(self.path).query
            if "rejected=1" in query:
                self.send("Rejected", 401)
            else:
                destination = (self.server.http_origin if "downgrade=1" in query
                               else self.server.primary_origin if "same=1" in query
                               else self.server.other_origin)
                self.send(destination + "/done" + ("?" + query if query else ""))
            return
        if self.path.startswith("/new-password-session?"):
            query = urlsplit(self.path).query
            destination = "/new-password" if "rejected=1" in query else "/done"
            self.send("", 303, destination + "?" + query)
            return
        if self.path.startswith("/identity-session"):
            self.send("", 303, "/async-password" if "async=1" in self.path else "/password")
            return
        query = urlsplit(self.path).query
        if "form_post=1" in query:
            self.return_form(self.server.other_origin + "/done?form_post=1")
            return
        if "form_post_chain=1" in query:
            self.send("", 303, self.server.other_origin + "/relay?form_post_chain=1")
            return
        if "form_get=1" in query:
            self.return_form(self.server.other_origin + "/done", "get")
            return
        destination = "/login" if "rejected" in query else "/done"
        destination += "?" + query if query else ""
        if "cross=1" in query:
            destination = self.server.other_origin + destination
        elif "chain_return=1" in query:
            destination = self.server.other_origin + "/handoff?chain_return=1"
        elif "downgrade=1" in query:
            destination = self.server.http_origin + destination
        self.send("", 303, destination)


class NativeOfferTests(unittest.TestCase):
    HARNESS = ROOT / "scripts/fixtures/LoginOfferHarness.qml"
    SERVER_HANDLER = FixtureHandler

    @classmethod
    def setUpClass(cls):
        qInstallMessageHandler(qt_message)
        QtWebEngineQuick.initialize()
        cls.application = QGuiApplication(["oriel-auth-fixture", "--oriel-auth-debug"])
        cls.directory = tempfile.TemporaryDirectory(prefix="oriel-auth-qt-")
        cls.addClassCleanup(cls.directory.cleanup)
        folder = Path(cls.directory.name)
        cert, key = folder / "cert.pem", folder / "key.pem"
        subprocess.run(
            [
                "openssl",
                "req",
                "-x509",
                "-newkey",
                "rsa:2048",
                "-nodes",
                "-keyout",
                str(key),
                "-out",
                str(cert),
                "-days",
                "1",
                "-subj",
                "/CN=localhost",
                "-addext",
                "subjectAltName=DNS:localhost,IP:127.0.0.1",
            ],
            check=True,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        cls.server = ThreadingHTTPServer(("127.0.0.1", 0), cls.SERVER_HANDLER)
        cls.server.daemon_threads = True
        cls.server.submissions = []
        cls.server.authentication_responses = []
        cls.server.slow_frame_release = threading.Event()
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(cert, key)
        cls.server.socket = context.wrap_socket(cls.server.socket, server_side=True)
        cls.origin = f"https://127.0.0.1:{cls.server.server_port}"
        cls.other_origin = f"https://localhost:{cls.server.server_port}"
        cls.server.primary_origin = cls.origin
        cls.server.other_origin = cls.other_origin
        cls.server.handoffs = 0
        threading.Thread(target=cls.server.serve_forever, daemon=True).start()
        cls.addClassCleanup(cls.server.shutdown)
        cls.addClassCleanup(cls.server.server_close)
        # A separate plaintext fixture verifies that a successful HTTP landing
        # page cannot inherit a pending HTTPS credential offer.
        http_server = ThreadingHTTPServer(("127.0.0.1", 0), cls.SERVER_HANDLER)
        http_server.daemon_threads = True
        cls.http_origin = f"http://127.0.0.1:{http_server.server_port}"
        cls.server.http_origin = cls.http_origin
        threading.Thread(target=http_server.serve_forever, daemon=True).start()
        cls.addClassCleanup(http_server.shutdown)
        cls.addClassCleanup(http_server.server_close)

    def setUp(self):
        LOGS.clear()
        self.server.slow_frame_release.clear()
        self.driver = Driver()
        self.engine = QQmlApplicationEngine()
        self.engine.rootContext().setContextProperty("fixtureOrigin", self.origin)
        self.engine.rootContext().setContextProperty("fixtureOtherOrigin", self.other_origin)
        self.engine.rootContext().setContextProperty("fixtureDriver", self.driver)
        self.engine.rootContext().setContextProperty(
            "fixtureWebAuthGuardEnabled", getattr(self, "WEB_AUTH_GUARD", True)
        )
        self.engine.load(QUrl.fromLocalFile(str(self.HARNESS)))
        self.assertTrue(self.engine.rootObjects(), "QML harness failed to load: " + "\n".join(LOGS))
        self.window = self.engine.rootObjects()[0]
        self.offer = self.window.findChild(QQuickItem, "loginOffer")
        self.window.requestActivate()
        self.window.focusPage()

    def tearDown(self):
        self.server.slow_frame_release.set()
        self.window.close()
        self.engine.deleteLater()
        QTest.qWait(50)

    def wait(self, predicate, description, timeout=10000):
        deadline = time.monotonic() + timeout / 1000
        while time.monotonic() < deadline:
            if predicate():
                return
            QTest.qWait(25)
        self.fail(description + "; events=" + repr(self.driver.events) + "; logs=" + repr(LOGS))

    def evaluate(self, expression, world=0, child=False):
        (self.window.evaluateChild if child else self.window.evaluate)(expression, world)
        self.wait(lambda: self.window.property("jsResult") != "", "JavaScript result")
        result = json.loads(self.window.property("jsResult"))
        self.assertNotIn("error", result)
        return result.get("value")

    def click(self, selector, child=False):
        point = self.evaluate(
            f"(()=>{{const r=document.querySelector({json.dumps(selector)}).getBoundingClientRect();return [r.x+r.width/2,r.y+r.height/2]}})()",
            child=child,
        )
        if child:
            offset = self.evaluate(
                "(()=>{const f=document.querySelector('iframe'),r=f.getBoundingClientRect();return [r.x+f.clientLeft,r.y+f.clientTop]})()"
            )
            point = [point[0] + offset[0], point[1] + offset[1]]
        QTest.mouseClick(
            self.window,
            Qt.MouseButton.LeftButton,
            Qt.KeyboardModifier.NoModifier,
            QPoint(round(point[0]), round(point[1])),
        )
        QTest.qWait(50)

    def type(self, selector, text, child=False):
        self.click(selector, child=child)
        for character in text:
            QTest.keyClick(
                self.window, Qt.Key(ord(character.upper())), Qt.KeyboardModifier.NoModifier
            )
        QTest.qWait(50)

    def load(self, path):
        self.window.navigate(path)
        self.wait(
            lambda: (
                not self.window.property("pageLoading")
                and str(self.window.property("pageUrl")).endswith(path)
            ),
            "Login page loads",
        )
        self.wait(lambda: bool(self.offer.property("scopeToken")), "Controller armed")
        self.wait(
            lambda: self.evaluate("Boolean(globalThis.__orielPasswordAgent)", 2),
            "Isolated agent installed",
        )
        self.assertIsNone(self.evaluate("globalThis.__orielPasswordAgent"))
        self.assertEqual(self.evaluate("typeof QWebChannel", 2), "function")
        self.assertTrue(self.evaluate("typeof qt === 'object' && !!qt.webChannelTransport", 2))
        self.assertEqual(self.evaluate("typeof qt"), "undefined")
        self.assertTrue(
            self.evaluate("document.hasFocus()"), "Native WebEngine view must have focus"
        )

    def login(self, query="", polling_gap=False):
        path = "/login" + ("?" + query if query else "")
        self.load(path)
        if "readonly" not in query:
            self.type("#u", USER)
        self.type("#p", PASSWORD)
        if polling_gap:
            # The renderer's lease timer keeps running while the native event
            # loop is occupied. No new trusted edit happens after rearming.
            time.sleep(3.8)
            QTest.qWait(1000)
        previous_submissions = len(self.server.submissions)
        self.click("#go")
        destination = "/login" if "rejected" in query else "/done"
        destination += "?" + query if query else ""
        self.wait(
            lambda: (
                len(self.server.submissions) > previous_submissions
                and str(self.window.property("pageUrl")).endswith(destination)
                and not self.window.property("pageLoading")
            ),
            "Actual POST and redirect complete",
        )
        self.assertEqual(self.server.submissions[-1], {"username": [USER], "password": [PASSWORD]})

    def popup_visible(self):
        popups = [
            obj
            for obj in self.offer.findChildren(QObject)
            if obj.metaObject().indexOfProperty("popupType") >= 0
        ]
        return any(obj.property("visible") for obj in popups)

    def reveal_password_fields(self, confirmation_only=False):
        self.click("#reveal-confirm" if confirmation_only else "#reveal-all")
        if confirmation_only:
            self.assertEqual(self.evaluate("[document.querySelector('#p').type,document.querySelector('#confirm').type]"),
                             ["password", "text"])
        else:
            self.assertTrue(self.evaluate(
                "Array.from(document.querySelectorAll('input[autocomplete$=password]')).every(field=>field.type==='text')"))

    def submit_new_password(self, mode="register", single=False, password=NEW_PASSWORD,
                            confirmation=None, rejected=False, reveal=""):
        options = {"mode": mode}
        if single:
            options["single"] = "1"
        if rejected:
            options["rejected"] = "1"
        query = urlencode(options)
        self.load("/new-password?" + query)
        self.type("#u", USER)
        if mode == "change":
            self.type("#old", PASSWORD)
        self.type("#p", password)
        if not single:
            self.type("#confirm", password if confirmation is None else confirmation)
        if reveal:
            self.reveal_password_fields(confirmation_only=reveal == "confirmation")
        previous = len(self.server.submissions)
        self.click("#go")
        destination = "/new-password" if rejected else "/done"
        self.wait(lambda: len(self.server.submissions) > previous
                  and str(self.window.property("pageUrl")).endswith(destination + "?" + query)
                  and not self.window.property("pageLoading"), "Actual new-password POST completes")
        self.assertEqual(self.server.submissions[-1]["password"], [password])

    def expect_offer(self, classification="new"):
        self.wait(
            lambda: self.offer.property("classification") == classification,
            "Vault classification reached",
        )
        self.assertTrue(self.popup_visible(), "Native password popup must be visible")

    def save_offer(self):
        buttons = [
            obj
            for obj in self.offer.findChildren(QQuickItem)
            if obj.metaObject().indexOfProperty("down") >= 0
            and obj.property("text") == "Zapisz"
            and obj.isVisible()
        ]
        self.assertEqual(len(buttons), 1)
        button = buttons[0]
        center = button.mapToScene(QPointF(button.width() / 2, button.height() / 2))
        QTest.mouseClick(
            self.window, Qt.MouseButton.LeftButton, Qt.KeyboardModifier.NoModifier, center.toPoint()
        )
        self.wait(
            lambda: any(operation == "frame_login_save" for operation, _ in self.driver.calls),
            "Explicit native Save sends vault request",
        )
        self.wait(lambda: not self.popup_visible(), "Successful save closes native popup")
        return self.driver.calls[-1][1]

    def test_real_post_navigation_shows_native_offer(self):
        self.login()
        self.expect_offer()
        self.assertEqual([operation for operation, _ in self.driver.calls], ["frame_login_inspect"])
        record = self.driver.calls[0][1]["record"]
        self.assertEqual(record["origin"], self.origin)
        self.assertEqual(record["username"], USER)
        self.assertEqual(record["password"], PASSWORD)
        self.assertEqual(self.save_offer()["record"], record)

    def test_ready_notification_keeps_capture_without_repeated_dom_scans(self):
        self.window.setProperty("notificationHost", True)
        self.login()
        self.wait(lambda: self.offer.property("notificationAvailable"), "Hosted offer is ready")
        self.assertFalse(self.popup_visible())
        original_token = self.offer.property("notificationToken")
        self.evaluate("""(() => {
            globalThis.__orielFixtureDomQueries = 0;
            const query = Document.prototype.querySelectorAll;
            Document.prototype.querySelectorAll = function(selector) {
                ++globalThis.__orielFixtureDomQueries;
                return query.call(this, selector);
            };
            return true;
        })()""", 2)
        # Longer than the renderer's 3.5-second lease: the ready card must not
        # cause full scans, while the existing timer must still renew capture.
        QTest.qWait(4000)
        self.assertEqual(self.evaluate("globalThis.__orielFixtureDomQueries", 2), 0)
        self.assertEqual(self.offer.property("notificationToken"), original_token)
        self.assertTrue(self.offer.property("notificationAvailable"))
        self.evaluate("""(() => {
            const form = document.createElement('form');
            form.method = 'post'; form.action = '/async-session';
            form.innerHTML = '<input id=u name=username autocomplete=username>' +
                '<input id=p name=password type=password autocomplete=current-password>' +
                '<button id=go>Sign in</button>';
            form.addEventListener('submit', async event => {
                event.preventDefault();
                await fetch('/async-session?stay=1', {
                    method: 'POST', body: new URLSearchParams(new FormData(form))
                });
                form.remove();
            });
            document.body.append(form);
            return true;
        })()""")
        self.type("#u", USER + "next")
        self.type("#p", NEW_PASSWORD)
        previous = len(self.server.submissions)
        self.click("#go")
        self.wait(lambda: len(self.server.submissions) > previous, "New real password POST")
        self.wait(lambda: self.offer.property("notificationAvailable")
                  and self.offer.property("notificationToken") != original_token,
                  "A new trusted login replaces the outstanding offer")
        record = self.driver.calls[-1][1]["record"]
        self.assertEqual(record["username"], USER + "next")
        self.assertEqual(record["password"], NEW_PASSWORD)
        self.assertEqual(record["origin"], self.origin)

    def test_auxiliary_frame_limit_does_not_hide_main_offer(self):
        self.login("frames=30")
        self.expect_offer()

    def test_main_document_top_target_post_shows_native_offer(self):
        self.login("target_top=1")
        self.expect_offer()
        self.assertEqual([operation for operation, _ in self.driver.calls], ["frame_login_inspect"])
        self.assertEqual(self.driver.calls[0][1]["record"]["origin"], self.origin)

    def expect_saved_origin(self, destination):
        self.expect_offer()
        self.assertEqual([operation for operation, _ in self.driver.calls], ["frame_login_inspect"])
        inspected = self.driver.calls[0][1]
        self.assertEqual(inspected["record"]["origin"], self.origin)
        self.assertEqual(inspected["top_origin"], destination)
        saved = self.save_offer()
        self.assertEqual(saved["record"], inspected["record"])
        self.assertEqual(saved["top_origin"], destination)

    def test_cross_origin_redirect_saves_for_original_login_origin(self):
        self.login("cross=1")
        self.assertTrue(str(self.window.property("pageUrl")).startswith(self.other_origin + "/"))
        self.expect_saved_origin(self.other_origin)

    def async_login(self, query="", identifier_first=False):
        if identifier_first:
            self.load("/identifier?async=1")
            self.type("#u", USER)
            self.click("#go")
            self.wait(lambda: str(self.window.property("pageUrl")).endswith("/async-password")
                      and not self.window.property("pageLoading"), "Identifier-first password document")
            self.wait(lambda: "ORIEL_AUTH username-stage-accepted" in LOGS,
                      "Native username handoff is accepted")
            QTest.qWait(900)
        else:
            self.load("/async-login" + ("?" + query if query else ""))
            self.type("#u", USER)
        self.type("#p", PASSWORD)
        before = len(self.server.submissions)
        self.click("#go")
        self.wait(lambda: len(self.server.submissions) > before, "Actual async password POST")
        expected = {"password": [PASSWORD]}
        if not identifier_first:
            expected["username"] = [USER]
        self.assertEqual(self.server.submissions[-1], expected)
        if "rejected=1" not in query:
            target_origin = (self.http_origin if "downgrade=1" in query
                             else self.origin if "same=1" in query else self.other_origin)
            destination = target_origin + "/done" + ("?" + query if query else "")
            self.wait(lambda: str(self.window.property("pageUrl")) == destination
                      and not self.window.property("pageLoading"), "Scripted authentication handoff")

    def test_async_password_post_and_scripted_cross_origin_return_offer_save(self):
        self.async_login()
        self.assertTrue(any(n["main"] and n["type"] in (0, 5) and not n["hasFormData"]
                            for n in self.driver.navigations), self.driver.navigations)
        self.expect_saved_origin(self.other_origin)

    def test_identifier_first_async_password_return_keeps_original_account(self):
        self.async_login(identifier_first=True)
        self.expect_saved_origin(self.other_origin)
        self.assertEqual(self.driver.calls[-1][1]["record"]["username"], USER)

    def test_async_same_origin_navigation_still_offers_the_original_password(self):
        self.async_login("same=1")
        self.expect_saved_origin(self.origin)

    def test_async_semantic_next_buttons_preserve_the_submitted_password(self):
        for control in ("button", "anchor"):
            with self.subTest(control=control):
                self.driver.calls.clear()
                self.async_login("control=" + control)
                self.expect_saved_origin(self.other_origin)

    def test_delayed_same_origin_login_and_cross_origin_challenge_reset_success_evidence(self):
        for query in ("same=1&state=login&delayed=1", "state=otp&delayed=1"):
            with self.subTest(query=query):
                self.async_login(query)
                QTest.qWait(4000)
                self.assertFalse(self.popup_visible())
                self.assertEqual(self.driver.calls, [])

    def test_async_rejection_or_destination_challenge_never_offers_save(self):
        for query in ("rejected=1", "state=login", "state=otp", "state=error", "downgrade=1"):
            with self.subTest(query=query):
                self.async_login(query)
                QTest.qWait(4000)
                self.assertFalse(self.popup_visible())
                self.assertEqual(self.driver.calls, [])

    def test_two_redirects_back_to_source_preserve_original_login(self):
        handoffs = self.server.handoffs
        self.login("chain_return=1")
        self.assertEqual(self.server.handoffs, handoffs + 1)
        self.assertTrue(str(self.window.property("pageUrl")).startswith(self.origin + "/"))
        self.expect_saved_origin(self.origin)

    def assert_response_post(self, start, path):
        self.assertEqual(self.server.authentication_responses[start:], [
            {"method": "POST", "path": path, "fields": {"response": ["opaque-fixture-response"]}}
        ])
        forms = [n for n in self.driver.navigations
                 if n["main"] and n["type"] in (2, 5) and n["hasFormData"]]
        self.assertGreaterEqual(len(forms), 2, "Initial password POST and native response form")

    def test_auto_submit_https_response_post_preserves_original_login(self):
        start = len(self.server.authentication_responses)
        self.login("form_post=1")
        self.assert_response_post(start, "/done?form_post=1")
        self.expect_saved_origin(self.other_origin)

    def test_redirect_post_redirect_preserves_original_login(self):
        start = len(self.server.authentication_responses)
        self.login("form_post_chain=1")
        self.assert_response_post(start, "/consume?form_post_chain=1")
        self.expect_saved_origin(self.other_origin)

    def test_native_get_return_preserves_only_the_previously_captured_login(self):
        # Qt reports form metadata for GET and POST alike. This candidate came
        # from a trusted password POST; the GET carries only a fixture response.
        start = len(self.server.authentication_responses)
        self.load("/login?form_get=1")
        self.type("#u", USER)
        self.type("#p", PASSWORD)
        self.click("#go")
        self.wait(lambda: str(self.window.property("pageUrl")).startswith(self.other_origin + "/done?")
                  and not self.window.property("pageLoading"), "Native GET form completion")
        self.assertEqual(self.server.authentication_responses[start:], [{"method": "GET", "path": "/done"}])
        forms = [n for n in self.driver.navigations
                 if n["main"] and n["type"] in (2, 5) and n["hasFormData"]]
        self.assertGreaterEqual(len(forms), 2)
        self.expect_saved_origin(self.other_origin)

    def test_masked_security_code_does_not_offer_password_save(self):
        self.load("/login?masked_otp=1")
        self.type("#u", USER)
        self.type("#p", "123456")
        self.click("#go")
        self.wait(lambda: str(self.window.property("pageUrl")).endswith("/done?masked_otp=1")
                  and not self.window.property("pageLoading"), "Masked challenge submit completes")
        self.assertEqual(self.server.submissions[-1], {"username": [USER], "challenge": ["123456"]})
        QTest.qWait(4000)
        self.assertFalse(self.popup_visible())
        self.assertEqual(self.driver.calls, [])

    def test_registration_and_single_field_reset_offer_the_new_password(self):
        for mode, single in (("register", False), ("reset", True)):
            with self.subTest(mode=mode):
                self.submit_new_password(mode=mode, single=single)
                self.expect_offer()
                saved = self.save_offer()
                self.assertEqual(saved["record"]["password"], NEW_PASSWORD)
                self.assertEqual(saved["record"]["username"], USER)
                self.assertEqual(saved["record"]["origin"], self.origin)

    def test_new_password_mismatch_and_failed_result_do_not_offer_save(self):
        for mismatch, rejected, reveal in ((True, False, ""), (True, False, "confirmation"), (False, True, "")):
            with self.subTest(mismatch=mismatch, rejected=rejected, reveal=reveal):
                # The mismatch fixture deliberately returns a success document;
                # a remaining form must not mask accidental candidate capture.
                self.submit_new_password(confirmation="differentfixture" if mismatch else None,
                                         rejected=rejected, reveal=reveal)
                QTest.qWait(4000)
                self.assertFalse(self.popup_visible())
                self.assertEqual(self.driver.calls, [])

    def test_revealed_new_password_form_remaining_visible_does_not_offer_save(self):
        path = "/new-password?mode=register&hold=1"
        self.load(path)
        self.type("#u", USER)
        self.type("#p", NEW_PASSWORD)
        self.type("#confirm", NEW_PASSWORD)
        self.reveal_password_fields()
        prior = len(self.server.submissions)
        self.click("#go")
        self.wait(lambda: any("candidate-accepted" in message for message in LOGS),
                  "Trusted new-password submission reaches native controller")
        QTest.qWait(4000)
        self.assertTrue(str(self.window.property("pageUrl")).endswith(path))
        self.assertEqual(len(self.server.submissions), prior, "Fixture keeps the submitted form visible")
        self.assertEqual(self.evaluate("document.querySelector('#p').value"), NEW_PASSWORD)
        self.assertFalse(self.popup_visible())
        self.assertEqual(self.driver.calls, [], "Visible authored password fields still block success")

    def test_cross_origin_login_otp_and_error_do_not_offer_to_save(self):
        for state in ("login", "otp", "error"):
            with self.subTest(state=state):
                self.login("cross=1&state=" + state)
                self.assertTrue(str(self.window.property("pageUrl")).startswith(self.other_origin + "/"))
                QTest.qWait(4000)
                self.assertFalse(self.popup_visible())
                self.assertEqual(self.driver.calls, [])

    def test_http_redirect_does_not_offer_to_save(self):
        self.login("downgrade=1")
        self.assertTrue(str(self.window.property("pageUrl")).startswith(self.http_origin + "/"))
        QTest.qWait(4000)
        self.assertFalse(self.popup_visible())
        self.assertEqual(self.driver.calls, [])

    def test_explicit_cross_origin_link_clears_pending_offer(self):
        self.load("/login?hold=1")
        self.type("#u", USER)
        self.type("#p", PASSWORD)
        self.click("#go")
        self.wait(lambda: "ORIEL_AUTH candidate-accepted" in LOGS, "Trusted submission is captured")
        self.click("#leave")
        self.wait(lambda: str(self.window.property("pageUrl")).startswith(self.other_origin + "/")
                  and not self.window.property("pageLoading"), "Explicit navigation completes")
        QTest.qWait(4000)
        self.assertFalse(self.popup_visible())
        self.assertEqual(self.driver.calls, [])

    def test_explicit_cancel_button_and_role_link_clear_pending_offer(self):
        for control in ("button", "role", "guest"):
            with self.subTest(control=control):
                self.load("/login?hold=1&leave=" + control)
                self.type("#u", USER)
                self.type("#p", PASSWORD)
                self.click("#go")
                self.wait(lambda: "ORIEL_AUTH candidate-accepted" in LOGS, "Trusted submission is captured")
                self.click("#leave")
                self.wait(lambda: str(self.window.property("pageUrl")).startswith(self.other_origin + "/")
                          and not self.window.property("pageLoading"), "Explicit cancellation navigation completes")
                QTest.qWait(4000)
                self.assertFalse(self.popup_visible())
                self.assertEqual(self.driver.calls, [])

    def test_locked_vault_still_shows_native_offer(self):
        self.window.setVaultLocked(True)
        self.login()
        self.expect_offer("locked")
        self.assertEqual(self.driver.calls, [])

    def test_existing_entry_does_not_show_duplicate_offer(self):
        self.window.setProperty("inspectKind", "same")
        self.login()
        self.wait(lambda: bool(self.driver.calls), "Existing entry is inspected")
        QTest.qWait(250)
        self.assertFalse(self.popup_visible())
        self.assertEqual([operation for operation, _ in self.driver.calls], ["frame_login_inspect"])

    def test_changed_password_shows_update_offer(self):
        self.window.setProperty("inspectKind", "update")
        self.login()
        self.expect_offer("update")
        self.assertEqual([operation for operation, _ in self.driver.calls], ["frame_login_inspect"])

    def test_idle_lock_during_inspection_still_shows_native_offer(self):
        self.window.setProperty("lockOnInspect", True)
        self.login()
        self.expect_offer("locked")
        self.assertEqual([operation for operation, _ in self.driver.calls], ["frame_login_inspect"])

    def test_readonly_remembered_username_can_be_saved(self):
        self.login("readonly=1")
        self.expect_offer()
        self.assertEqual(self.driver.calls[0][1]["record"]["username"], USER)

    def test_polling_gap_does_not_forget_trusted_typing(self):
        self.login(polling_gap=True)
        self.expect_offer()

    def test_two_post_documents_preserve_explicit_username(self):
        self.load("/identifier")
        self.type("#u", USER)
        self.click("#go")
        self.wait(
            lambda: (
                str(self.window.property("pageUrl")).endswith("/password")
                and not self.window.property("pageLoading")
            ),
            "Username step navigates to password document",
        )
        QTest.qWait(900)
        self.assertFalse(self.popup_visible())
        self.assertEqual(self.driver.calls, [])
        self.type("#p", PASSWORD)
        self.click("#go")
        self.wait(
            lambda: (
                str(self.window.property("pageUrl")).endswith("/done")
                and not self.window.property("pageLoading")
            ),
            "Password step completes POST navigation",
        )
        self.expect_offer()
        self.assertEqual(self.driver.calls[0][1]["record"]["username"], USER)
        self.assertEqual(self.driver.calls[0][1]["record"]["password"], PASSWORD)

    def login_while_auxiliary_frame_loads(self, finish_before_submit):
        # Capture may start early, but enabling autofill must not cause vault
        # queries or fill requests before the page finishes loading.
        self.window.setAutofillEnabled(True)
        self.window.navigate("/login?slow=1")
        self.wait(
            lambda: self.evaluate("!!document.querySelector('#p')"),
            "Main form is usable before auxiliary frame load",
        )
        self.assertTrue(self.window.property("pageLoading"))
        self.wait(
            lambda: self.window.mainHasScan(),
            "Main document scanned while auxiliary frame is loading",
            timeout=2000,
        )
        self.assertTrue(self.window.property("pageLoading"))
        self.assertEqual(self.driver.calls, [], "No autofill/vault operations while loading")
        self.type("#u", USER)
        self.type("#p", PASSWORD)
        QTest.qWait(900)
        self.assertTrue(self.window.property("pageLoading"))
        self.assertEqual(
            self.driver.calls, [], "Focused fields still cannot trigger autofill while loading"
        )
        if finish_before_submit:
            self.server.slow_frame_release.set()
            self.wait(
                lambda: not self.window.property("pageLoading"),
                "Auxiliary frame completes before submit",
            )
            QTest.qWait(900)
        self.click("#go")
        self.server.slow_frame_release.set()
        self.wait(
            lambda: (
                str(self.window.property("pageUrl")).endswith("/done?slow=1")
                and not self.window.property("pageLoading")
            ),
            "Actual POST completes despite original slow frame",
        )
        self.expect_offer()
        inspections = [
            args for operation, args in self.driver.calls if operation == "frame_login_inspect"
        ]
        self.assertEqual(len(inspections), 1)
        self.assertEqual(inspections[0]["record"]["username"], USER)
        self.assertEqual(inspections[0]["record"]["password"], PASSWORD)

    def test_submit_before_auxiliary_frame_finishes_loading(self):
        self.login_while_auxiliary_frame_loads(finish_before_submit=False)

    def test_typing_during_load_survives_load_completion(self):
        self.login_while_auxiliary_frame_loads(finish_before_submit=True)

    def test_iframe_post_navigation_shows_native_offer(self):
        # The isolated same-origin relay delivers before child document teardown.
        self.load("/iframe-host")
        QTest.qWait(900)
        self.assertEqual(self.evaluate("typeof globalThis.__orielPasswordAgent", child=True), "undefined")
        self.assertEqual(self.evaluate("typeof window.top.__orielPasswordAgent", child=True), "undefined")
        self.type("#u", USER, child=True)
        self.type("#p", PASSWORD, child=True)
        self.click("#go", child=True)
        self.wait(
            lambda: self.evaluate("location.pathname", child=True) == "/done",
            "Iframe POST navigation completes",
        )
        self.expect_offer()
        inspection = [args for operation, args in self.driver.calls if operation == "frame_login_inspect"]
        self.assertEqual(len(inspection), 1)
        self.assertEqual(inspection[0]["record"], {
            "origin": self.origin, "container_id": "fixture-container", "username": USER, "password": PASSWORD
        })

    def test_removed_same_origin_iframe_preserves_native_offer(self):
        self.load("/iframe-host?remove=1")
        QTest.qWait(900)
        self.type("#u", USER, child=True)
        self.type("#p", PASSWORD, child=True)
        previous = len(self.server.submissions)
        self.click("#go", child=True)
        self.wait(lambda: len(self.server.submissions) > previous
                  and self.evaluate("document.querySelector('iframe') === null"),
                  "Successful iframe POST removes its own frame")
        self.expect_offer()

    def test_same_origin_iframe_through_foreign_ancestor_preserves_offer(self):
        self.window.setProperty("childDepth", 2)
        self.load("/iframe-host?nested=1")
        QTest.qWait(900)
        self.assertEqual(self.evaluate("location.origin", child=True), self.origin)
        self.type("#u", USER, child=True)
        self.type("#p", PASSWORD, child=True)
        self.click("#go", child=True)
        self.wait(lambda: self.evaluate("location.pathname", child=True) == "/done",
                  "Nested same-origin iframe POST completes")
        self.expect_offer()

    def test_rejected_iframe_post_does_not_offer_to_save(self):
        self.load("/iframe-host?rejected=1")
        QTest.qWait(900)
        self.type("#u", USER, child=True)
        self.type("#p", PASSWORD, child=True)
        previous = len(self.server.submissions)
        self.click("#go", child=True)
        self.wait(lambda: len(self.server.submissions) > previous
                  and self.evaluate("location.pathname", child=True) == "/login",
                  "Rejected iframe POST returns to the login form")
        QTest.qWait(3000)
        self.assertFalse(self.popup_visible())
        self.assertEqual(self.driver.calls, [])

    def test_rejected_login_does_not_offer_to_save(self):
        self.login("rejected=1")
        QTest.qWait(4000)
        self.assertFalse(self.popup_visible())
        self.assertEqual(self.driver.calls, [])

    def test_rejected_top_target_login_does_not_offer_to_save(self):
        self.login("target_top=1&rejected=1")
        QTest.qWait(4000)
        self.assertFalse(self.popup_visible())
        self.assertEqual(self.driver.calls, [])

    def manual_fill(self, path="/login", private=False, username=USER):
        self.window.setProperty("manualButtonVisible", True)
        self.window.setProperty("fillUsername", username)
        self.window.setPrivate(private)
        self.window.navigate(path)
        self.wait(
            lambda: (
                not self.window.property("pageLoading")
                and str(self.window.property("pageUrl")).endswith(path)
            ),
            "Manual-fill target loads",
        )
        self.wait(
            lambda: (
                self.evaluate("!!document.querySelector('form')")
                and not self.window.property("pageLoading")
            ),
            "Actual manual-fill form document is loaded",
        )
        QTest.qWait(900)
        self.assertEqual(self.driver.calls, [], "Disabled automatic fill makes no vault queries")
        submissions = len(self.server.submissions)
        button = self.window.findChild(QQuickItem, "manualFillButton")
        point = button.mapToScene(QPointF(button.width() / 2, button.height() / 2))
        QTest.mouseClick(
            self.window, Qt.MouseButton.LeftButton, Qt.KeyboardModifier.NoModifier, point.toPoint()
        )
        self.wait(
            lambda: any(operation == "frame_fill" for operation, _ in self.driver.calls),
            "Explicit native action requests the selected account",
        )
        self.wait(lambda: "toast" in self.driver.events, "Manual fill finishes")
        self.assertEqual([operation for operation, _ in self.driver.calls], ["frame_fill"])
        self.assertTrue(self.driver.calls[0][1]["manual"])
        self.assertEqual(
            len(self.server.submissions), submissions, "Manual fill never submits the form"
        )

    def test_manual_fill_works_with_automatic_fill_disabled(self):
        self.manual_fill()
        self.assertEqual(
            self.evaluate(
                "[document.querySelector('#u').value,document.querySelector('#p').value]"
            ),
            [USER, PASSWORD],
        )

    def test_private_tab_explicit_fill_does_not_enable_automatic_capture(self):
        self.manual_fill(private=True)
        self.assertEqual(
            self.evaluate(
                "[document.querySelector('#u').value,document.querySelector('#p').value]"
            ),
            [USER, PASSWORD],
        )
        self.assertFalse(self.offer.property("captureEnabled"))
        self.assertFalse(self.offer.property("fillEnabled"))
        self.assertFalse(self.popup_visible())

    def test_manual_fill_rejects_mismatched_readonly_identity(self):
        self.manual_fill(path="/login?readonly=1", username="differentuser")
        self.assertEqual(
            self.evaluate(
                "[document.querySelector('#u').value,document.querySelector('#p').value]"
            ),
            [USER, ""],
        )

    def test_manual_fill_supports_username_only_stage(self):
        self.manual_fill(path="/identifier")
        self.assertEqual(self.evaluate("document.querySelector('#u').value"), USER)


if __name__ == "__main__":
    unittest.main(verbosity=2)
