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
from urllib.parse import parse_qs, urlsplit

from PySide6.QtCore import QObject, QPoint, QPointF, QUrl, Qt, Slot, qInstallMessageHandler
from PySide6.QtGui import QGuiApplication
from PySide6.QtQml import QQmlApplicationEngine
from PySide6.QtQuick import QQuickItem
from PySide6.QtTest import QTest
from PySide6.QtWebEngineQuick import QtWebEngineQuick

ROOT = Path(__file__).resolve().parents[1]
USER = "fixtureuser"
PASSWORD = "fixturepassword"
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

    def do_GET(self):
        if self.path.startswith("/login"):
            query = urlsplit(self.path).query
            action = "/session" + ("?" + query if query else "")
            username_attrs = f'value="{USER}" readonly' if "readonly" in query else ""
            auxiliary = '<iframe src="/slow-frame"></iframe>' if "slow" in query else ""
            self.send(f'''<!doctype html><meta charset=utf-8>
                <style>body{{margin:30px}}input,button{{display:block;width:240px;height:40px;margin-bottom:20px}}</style>
                <form method=post action="{action}"><input id=u name=username autocomplete=username {username_attrs}>
                <input id=p name=password type=password autocomplete=current-password>
                <button id=go>Sign in</button></form>{auxiliary}''')
        elif self.path.startswith("/done"):
            frames = (
                "".join(
                    f'<iframe src="/blank?frame={i}" width=80 height=40></iframe>'
                    for i in range(30)
                )
                if "frames" in self.path
                else ""
            )
            self.send("<!doctype html><h1>Signed in</h1>" + frames)
        elif self.path == "/identifier":
            self.send("""<!doctype html><style>body{margin:30px}input,button{display:block;width:240px;height:40px;margin-bottom:20px}</style>
                <form method=post action=/identity-session><input id=u name=username autocomplete=username>
                <button id=go>Continue</button></form>""")
        elif self.path == "/password":
            self.send("""<!doctype html><style>body{margin:30px}input,button{display:block;width:240px;height:40px;margin-bottom:20px}</style>
                <form method=post action=/session><input id=p name=password type=password autocomplete=current-password>
                <button id=go>Sign in</button></form>""")
        elif self.path == "/iframe-host":
            self.send('<!doctype html><iframe src="/login" width=800 height=600></iframe>')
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
        self.server.submissions.append(parse_qs(data.decode()))
        if self.path == "/identity-session":
            self.send("", 303, "/password")
            return
        query = urlsplit(self.path).query
        destination = "/login" if "rejected" in query else "/done"
        self.send("", 303, destination + ("?" + query if query else ""))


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
        cls.server.slow_frame_release = threading.Event()
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(cert, key)
        cls.server.socket = context.wrap_socket(cls.server.socket, server_side=True)
        cls.origin = f"https://127.0.0.1:{cls.server.server_port}"
        threading.Thread(target=cls.server.serve_forever, daemon=True).start()
        cls.addClassCleanup(cls.server.shutdown)
        cls.addClassCleanup(cls.server.server_close)

    def setUp(self):
        LOGS.clear()
        self.server.slow_frame_release.clear()
        self.driver = Driver()
        self.engine = QQmlApplicationEngine()
        self.engine.rootContext().setContextProperty("fixtureOrigin", self.origin)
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

    def expect_offer(self, classification="new"):
        self.wait(
            lambda: self.offer.property("classification") == classification,
            "Vault classification reached",
        )
        self.assertTrue(self.popup_visible(), "Native password popup must be visible")

    def test_real_post_navigation_shows_native_offer(self):
        self.login()
        self.expect_offer()
        self.assertEqual([operation for operation, _ in self.driver.calls], ["frame_login_inspect"])
        record = self.driver.calls[0][1]["record"]
        self.assertEqual(record["origin"], self.origin)
        self.assertEqual(record["username"], USER)
        self.assertEqual(record["password"], PASSWORD)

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
        self.assertEqual(self.driver.calls[-1][1]["record"], record)
        self.wait(lambda: not self.popup_visible(), "Successful save closes native popup")

    def test_auxiliary_frame_limit_does_not_hide_main_offer(self):
        self.login("frames=30")
        self.expect_offer()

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

    @unittest.expectedFailure
    def test_iframe_post_navigation_shows_native_offer(self):
        # Known unsupported path: Qt WebChannel transports only the primary
        # main frame, and polling cannot recover a destroyed iframe document.
        self.load("/iframe-host")
        QTest.qWait(900)
        self.type("#u", USER, child=True)
        self.type("#p", PASSWORD, child=True)
        self.click("#go", child=True)
        self.wait(
            lambda: self.evaluate("location.pathname", child=True) == "/done",
            "Iframe POST navigation completes",
        )
        self.expect_offer()

    def test_rejected_login_does_not_offer_to_save(self):
        self.login("rejected=1")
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
