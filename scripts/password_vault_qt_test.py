"""Optional Qt-to-production-Rust password persistence integration.

Build scripts/auth_backend_probe first (see its README). Requires PySide6 with
QtWebEngine and OpenSSL. Run: python3 scripts/password_vault_qt_test.py
Set ORIEL_AUTH_BACKEND_PROBE to override the default compiled probe path.
On a headless host use QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software.

Real code: LoginSaveOffer, PasswordAgent/Fathom, isolated WebChannel, native
popup, backend context guards, vault operations/fill script, oriel-vault, and
encrypted on-disk files. Only synthetic local HTTPS credentials are used.
Substitutes: the small app/tab snapshot and JSON-lines adapter replace the
full Main/TabSurface/cxx-qt worker/epoch transport. Keychain is unavailable in
the probe. This is not a full application or macOS integration test.
"""

from concurrent.futures import ThreadPoolExecutor
import copy
import json
import os
from pathlib import Path
import select
import subprocess
import tempfile
import threading
import time
import unittest

from PySide6.QtCore import QPointF, QUrl, Qt, Signal, Slot
from PySide6.QtQml import QQmlApplicationEngine
from PySide6.QtQuick import QQuickItem
from PySide6.QtTest import QTest

import password_offer_qt_test as fixture

ROOT = Path(__file__).resolve().parents[1]
PROFILE = "e9132d53-ff18-4e51-9a7a-fb6b34c94b57"
CONTAINER = "68b3b76d-4c50-435a-87e0-0d234d07349c"
TAB = "2431d42b-9da4-4749-8380-7da65bc9b71a"
MASTER = "fixturemasterpassword"
UPDATED_PASSWORD = "updatedfixturepassword"


class BackendProcess:
    """One serialized native worker with bounded JSON-lines test transport."""

    def __init__(self, binary, root):
        self.binary = str(binary)
        self.root = Path(root)
        self.executor = ThreadPoolExecutor(max_workers=1)
        self.sequence = 0
        self.sequence_lock = threading.Lock()
        self.process = None
        self.start()

    def start(self):
        self.process = subprocess.Popen(
            [self.binary, "--root", str(self.root)],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            bufsize=1,
        )

    def submit(self, action, payload=None, snapshot=None, profile=PROFILE):
        with self.sequence_lock:
            self.sequence += 1
            identifier = self.sequence
        request = {
            "request_id": identifier,
            "action": action,
            "payload": payload or {},
            "snapshot": snapshot or {"active_profile": profile},
            "profile": profile,
        }
        return identifier, self.executor.submit(self.exchange, request)

    def exchange(self, request):
        self.process.stdin.write(json.dumps(request) + "\n")
        self.process.stdin.flush()
        if not select.select([self.process.stdout], [], [], 45)[0]:
            raise TimeoutError("Native vault probe did not reply within 45 seconds")
        line = self.process.stdout.readline()
        if not line:
            raise RuntimeError("Native vault probe exited without a JSON reply")
        result = json.loads(line)
        if result.get("request_id") != request["request_id"]:
            raise RuntimeError("Native vault reply ID mismatch")
        return result

    @staticmethod
    def wait(future):
        deadline = time.monotonic() + 46
        while not future.done() and time.monotonic() < deadline:
            QTest.qWait(20)
        return future.result(timeout=0)

    def call(self, action, payload=None, snapshot=None, profile=PROFILE):
        return self.wait(self.submit(action, payload, snapshot, profile)[1])

    def stop(self):
        # All queued operations finish before closing the process. A failing
        # fixture still cleans up the process and its exclusive vault lock.
        if self.process is None:
            return
        self.process.stdin.close()
        try:
            self.process.wait(timeout=5)
        except subprocess.TimeoutExpired:
            self.process.terminate()
            self.process.wait(timeout=5)
        self.process.stdout.close()
        self.process.stderr.close()
        self.process = None

    def restart(self):
        self.wait(self.executor.submit(self.stop))
        self.start()

    def close(self):
        self.executor.shutdown(wait=True)
        self.stop()


class RealVaultDriver(fixture.Driver):
    vaultResult = Signal(int, str)

    def __init__(self, backend):
        super().__init__()
        self.backend = backend
        self.replies = []
        self.canonical_origins = {"": "", "about:blank": ""}

    @Slot(str, result=str)
    def originForUrl(self, url):
        if url not in self.canonical_origins:
            # Canonicalization uses the actual vault helper. It is cached per
            # fixture URL; the native context guard independently checks every
            # operation against the current WebEngine URL again.
            _, future = self.backend.submit("__probe_canonical_origin", {"url": url})
            reply = future.result(timeout=45)
            self.canonical_origins[url] = reply["result"].get("origin", "")
        return self.canonical_origins[url]

    @Slot(str, str, str, result=int)
    def dispatch(self, action, payload_json, snapshot_json):
        payload = json.loads(payload_json)
        snapshot = json.loads(snapshot_json)
        self.calls.append((action, copy.deepcopy(payload)))
        identifier, future = self.backend.submit(action, payload, snapshot)

        def finish(completed):
            try:
                reply = completed.result()
            except Exception as error:
                reply = {
                    "result": {"ok": False, "error": type(error).__name__},
                    "status": {
                        "unlocked": False,
                        "exists": True,
                        "busy": False,
                        "profile_id": PROFILE,
                    },
                }
            self.replies.append((action, reply))
            self.vaultResult.emit(identifier, json.dumps(reply))

        future.add_done_callback(finish)
        return identifier


class RealVaultQtTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.binary = Path(
            os.environ.get(
                "ORIEL_AUTH_BACKEND_PROBE",
                str(ROOT / "scripts/auth_backend_probe/target/debug/oriel-auth-backend-probe"),
            )
        )
        if not cls.binary.is_file():
            raise unittest.SkipTest(
                "Build scripts/auth_backend_probe first, or set ORIEL_AUTH_BACKEND_PROBE"
            )
        # Compose the existing native input/HTTPS helpers without inheriting
        # their stub-only regression test methods into this suite.
        cls.fixture_type = type("RealVaultFixture", (fixture.NativeOfferTests,), {})
        cls.fixture_type.setUpClass()
        cls.addClassCleanup(cls.fixture_type.doClassCleanups)

    def setUp(self):
        self.directory = tempfile.TemporaryDirectory(prefix="oriel-real-vault-qt-")
        self.addCleanup(self.directory.cleanup)
        self.backend = BackendProcess(self.binary, self.directory.name)
        self.addCleanup(self.backend.close)
        initial = self.backend.call("unlock", {"password": MASTER, "remember_keychain": False})
        self.assertTrue(initial["result"]["ok"])
        self.assertTrue(initial["status"]["unlocked"])
        self.assertFalse(initial["keychain_available"])

        case = self.fixture = self.fixture_type("test_real_post_navigation_shows_native_offer")
        fixture.LOGS.clear()
        case.server.slow_frame_release.clear()
        case.driver = RealVaultDriver(self.backend)
        case.engine = QQmlApplicationEngine()
        for name, value in {
            "fixtureOrigin": case.origin,
            "fixtureDriver": case.driver,
            "fixtureProfile": PROFILE,
            "fixtureContainer": CONTAINER,
            "fixtureTab": TAB,
            "fixtureInitialVaultStatus": json.dumps(initial["status"]),
            "fixtureCertificate": str(Path(case.directory.name) / "cert.pem"),
            "fixtureWebProfilePath": str(Path(self.directory.name) / "web-profile"),
            "fixtureWebCachePath": str(Path(self.directory.name) / "web-cache"),
        }.items():
            case.engine.rootContext().setContextProperty(name, value)
        case.engine.load(QUrl.fromLocalFile(str(ROOT / "scripts/fixtures/RealVaultHarness.qml")))
        self.assertTrue(
            case.engine.rootObjects(), "QML harness failed to load: " + "\n".join(fixture.LOGS)
        )
        case.window = case.engine.rootObjects()[0]
        case.offer = case.window.findChild(QQuickItem, "loginOffer")
        case.window.requestActivate()
        case.window.focusPage()
        self.addCleanup(case.tearDown)

    def call(self, action, payload=None, snapshot=None, publish=True):
        case = self.fixture
        reply = self.backend.call(
            action, payload, snapshot or json.loads(case.window.snapshotJson())
        )
        if publish:
            case.window.applyVaultStatus(json.dumps(reply["status"]))
        return reply

    def click_item(self, item):
        point = item.mapToScene(QPointF(item.width() / 2, item.height() / 2))
        QTest.mouseClick(
            self.fixture.window,
            Qt.MouseButton.LeftButton,
            Qt.KeyboardModifier.NoModifier,
            point.toPoint(),
        )
        QTest.qWait(30)

    def click_offer_button(self, text):
        QTest.qWait(50)  # Let the native popup layout settle after visibility changes.
        buttons = [
            item
            for item in self.fixture.offer.findChildren(QQuickItem)
            if item.metaObject().indexOfProperty("down") >= 0
            and item.property("text") == text
            and item.isVisible()
        ]
        self.assertEqual(len(buttons), 1, "Expected one visible native popup action")
        self.click_item(buttons[0])

    def save_current_offer(self, update=False):
        case = self.fixture
        prior = len(
            [operation for operation, _ in case.driver.replies if operation == "frame_login_save"]
        )
        self.click_offer_button("Aktualizuj" if update else "Zapisz")
        case.wait(
            lambda: (
                len(
                    [
                        operation
                        for operation, _ in case.driver.replies
                        if operation == "frame_login_save"
                    ]
                )
                > prior
            ),
            "Production vault replies to explicit native Save",
        )
        reply = [
            reply for operation, reply in case.driver.replies if operation == "frame_login_save"
        ][-1]
        self.assertTrue(reply["result"]["ok"])
        case.wait(lambda: not case.popup_visible(), "Persisted save closes native popup")

    def enter_login(self, password=fixture.PASSWORD):
        case = self.fixture
        case.load("/login")
        case.type("#u", fixture.USER)
        case.type("#p", password)
        previous = len(case.server.submissions)
        case.click("#go")
        case.wait(
            lambda: (
                len(case.server.submissions) > previous
                and str(case.window.property("pageUrl")).endswith("/done")
                and not case.window.property("pageLoading")
            ),
            "Actual HTTPS POST and redirect complete",
        )
        self.assertEqual(
            case.server.submissions[-1], {"username": [fixture.USER], "password": [password]}
        )
        self.assertNotIn(
            "certificate-error", case.driver.events, "Fixture CA must pass normal TLS validation"
        )

    def capture_and_save(self):
        self.enter_login()
        self.fixture.expect_offer()
        self.assertEqual(
            self.call("list")["result"]["records"],
            [],
            "No secret is persisted before native Save consent",
        )
        self.save_current_offer()
        records = self.call("list")["result"]["records"]
        self.assertEqual(len(records), 1)
        self.assertNotIn("password", records[0], "Vault list exposes metadata only")
        return records[0]

    def vault_files(self):
        folder = Path(self.directory.name) / "profiles" / PROFILE / "vault"
        return [folder / "password-vault.json", folder / "password-vault.json.bak"]

    def assert_encrypted_files(self, *passwords):
        files = self.vault_files()
        blobs = [path.read_bytes() for path in files]
        self.assertEqual(
            blobs[0], blobs[1], "Both recovery copies acknowledge the same encrypted revision"
        )
        for path, data in zip(files, blobs):
            envelope = json.loads(data)
            self.assertEqual(envelope["format"], "glass-security-vault")
            self.assertEqual(envelope["version"], 2)
            self.assertTrue(envelope["data"])
            for value in (fixture.USER, self.fixture.origin, MASTER, *passwords):
                self.assertNotIn(
                    value.encode(), data, "Fixture credentials must not occur in encrypted files"
                )
            if os.name == "posix":
                self.assertEqual(path.stat().st_mode & 0o777, 0o600)
        return blobs

    def manual_fill(self, record, private=False, path="/login"):
        case = self.fixture
        case.window.setAutofillEnabled(False)
        case.window.setPrivate(private)
        case.window.setProperty("manualButtonVisible", True)
        case.window.setProperty("selectedRecordId", record["id"])
        case.window.navigate(path)
        case.wait(
            lambda: (
                not case.window.property("pageLoading")
                and str(case.window.property("pageUrl")).endswith(path)
                and case.evaluate("!!document.querySelector('form')")
            ),
            "Manual-fill form loads",
        )
        baseline_calls = len(case.driver.calls)
        QTest.qWait(900)
        self.assertEqual(
            len(case.driver.calls),
            baseline_calls,
            "Disabled automatic fill makes no vault requests",
        )
        baseline_submissions = len(case.server.submissions)
        baseline_events = len(case.driver.events)
        self.click_item(case.window.findChild(QQuickItem, "manualFillButton"))
        case.wait(
            lambda: "toast" in case.driver.events[baseline_events:],
            "Real stored account fill completes",
        )
        new_calls = case.driver.calls[baseline_calls:]
        self.assertEqual([action for action, _ in new_calls], ["frame_fill"])
        self.assertTrue(new_calls[0][1]["manual"])
        self.assertEqual(
            len(case.server.submissions), baseline_submissions, "Filling never submits the form"
        )
        return new_calls[0][1]

    def fields(self):
        return self.fixture.evaluate(
            "[document.querySelector('#u').value,document.querySelector('#p').value]"
        )

    def test_masked_code_rejects_stored_password_fill_and_save(self):
        case = self.fixture
        record = self.capture_and_save()
        # The same encrypted record fills an ordinary password field first.
        self.manual_fill(record)
        self.assertEqual(self.fields(), [fixture.USER, fixture.PASSWORD])
        case.window.setProperty("manualButtonVisible", False)
        case.window.setAutofillEnabled(True)
        baseline = len(case.driver.calls)
        case.load("/login?masked_otp=1")
        case.click("#p")
        QTest.qWait(1800)
        self.assertEqual(self.fields(), ["", ""])
        self.assertEqual(case.driver.calls[baseline:], [], "Masked code triggers no account lookup or autofill")

        case.window.setAutofillEnabled(False)
        case.window.setProperty("selectedRecordId", record["id"])
        case.window.setProperty("manualButtonVisible", True)
        baseline_events = len(case.driver.events)
        self.click_item(case.window.findChild(QQuickItem, "manualFillButton"))
        case.wait(lambda: "toast" in case.driver.events[baseline_events:], "Manual code-field fill is declined")
        self.assertEqual(self.fields(), ["", ""])
        self.assertEqual(case.driver.calls[baseline:], [], "Explicit selection cannot fill a stored password into a code")
        case.window.setProperty("manualButtonVisible", False)
        case.type("#u", fixture.USER)
        case.type("#p", "123456")
        case.click("#go")
        case.wait(lambda: str(case.window.property("pageUrl")).endswith("/done?masked_otp=1")
                  and not case.window.property("pageLoading"), "Actual code submission completes")
        QTest.qWait(4000)
        self.assertFalse(case.popup_visible())
        self.assertEqual(case.driver.calls[baseline:], [], "A submitted code must not replace the stored password")
        self.assertEqual(self.call("list")["result"]["records"], [record])
        self.assert_encrypted_files(fixture.PASSWORD, "123456")

    def test_response_post_persists_original_credential_origin(self):
        case = self.fixture
        case.login("form_post=1")
        case.expect_offer()
        self.assertEqual(self.call("list")["result"]["records"], [])
        self.save_current_offer()
        requests = [(operation, payload) for operation, payload in case.driver.calls
                    if operation in {"frame_login_inspect", "frame_login_save"}]
        self.assertEqual([operation for operation, _ in requests], ["frame_login_inspect", "frame_login_save"])
        for operation, payload in requests:
            self.assertEqual(payload["record"]["origin"], case.origin, operation)
            self.assertEqual(payload["top_origin"], case.other_origin, operation)
        records = self.call("list")["result"]["records"]
        self.assertEqual(len(records), 1)
        self.assertEqual(records[0]["origin"], case.origin)
        self.assertEqual(records[0]["username"], fixture.USER)
        self.assertNotIn("certificate-error", case.driver.events)
        self.assert_encrypted_files(fixture.PASSWORD)

    def test_password_change_never_fills_new_fields_and_updates_only_new_secret(self):
        case = self.fixture
        record = self.capture_and_save()
        baseline = len(case.driver.calls)
        case.window.setAutofillEnabled(True)
        case.load("/new-password?mode=change")
        case.reveal_password_fields()
        case.click("#p")
        QTest.qWait(1800)
        new_fields = lambda: case.evaluate(
            "[document.querySelector('#p').value,document.querySelector('#confirm').value]")
        self.assertEqual(new_fields(), ["", ""])
        self.assertEqual(case.driver.calls[baseline:], [], "Old password is not offered for new-password inputs")
        case.window.setAutofillEnabled(False)
        case.window.setProperty("manualButtonVisible", True)
        case.window.setProperty("selectedRecordId", record["id"])
        events = len(case.driver.events)
        self.click_item(case.window.findChild(QQuickItem, "manualFillButton"))
        case.wait(lambda: "toast" in case.driver.events[events:], "Manual new-password fill is declined")
        self.assertEqual(new_fields(), ["", ""])
        self.assertEqual(case.driver.calls[baseline:], [])
        case.window.setProperty("manualButtonVisible", False)

        case.submit_new_password(mode="change", password=UPDATED_PASSWORD, reveal="all")
        case.expect_offer("update")
        self.save_current_offer(update=True)
        requests = [(operation, payload) for operation, payload in case.driver.calls[baseline:]
                    if operation in {"frame_login_inspect", "frame_login_save"}]
        self.assertEqual([operation for operation, _ in requests], ["frame_login_inspect", "frame_login_save"])
        for operation, payload in requests:
            self.assertEqual(payload["record"]["password"], UPDATED_PASSWORD, operation)
        records = self.call("list")["result"]["records"]
        self.assertEqual(len(records), 1)
        self.assertEqual(records[0]["id"], record["id"])
        self.assert_encrypted_files(fixture.PASSWORD, UPDATED_PASSWORD)
        self.manual_fill(records[0])
        self.assertEqual(self.fields(), [fixture.USER, UPDATED_PASSWORD])

    def test_native_save_encrypted_restart_manual_and_automatic_fill(self):
        case = self.fixture
        record = self.capture_and_save()
        self.assertEqual(record["origin"], case.origin)
        self.assertEqual(record["username"], fixture.USER)
        self.assertEqual(record["container_id"], CONTAINER)
        encrypted = self.assert_encrypted_files(fixture.PASSWORD)

        self.backend.restart()
        status = self.call("status")["status"]
        self.assertTrue(status["exists"])
        self.assertFalse(status["unlocked"], "Restart never retains an in-memory key")
        self.assertFalse(self.call("list")["result"]["ok"])
        rejected = self.call("unlock", {"password": "wrongfixturemaster"})
        self.assertFalse(rejected["result"]["ok"])
        self.assertFalse(rejected["status"]["unlocked"])
        self.assertEqual([path.read_bytes() for path in self.vault_files()], encrypted)
        unlocked = self.call("unlock", {"password": MASTER, "remember_keychain": False})
        self.assertTrue(unlocked["result"]["ok"])
        self.assertEqual(self.call("list")["result"]["records"], [record])

        self.manual_fill(record)
        self.assertEqual(self.fields(), [fixture.USER, fixture.PASSWORD])
        self.assertFalse(case.popup_visible())

        case.window.setProperty("manualButtonVisible", False)
        baseline_calls = len(case.driver.calls)
        baseline_submissions = len(case.server.submissions)
        case.window.setAutofillEnabled(True)
        case.load("/login?automatic=1")
        case.click("#u")
        case.wait(
            lambda: self.fields() == [fixture.USER, fixture.PASSWORD],
            "Actual stored account autofills after trusted interaction",
        )
        calls = [action for action, _ in case.driver.calls[baseline_calls:]]
        self.assertIn("frame_accounts", calls)
        self.assertIn("frame_autofill", calls)
        self.assertEqual(len(case.server.submissions), baseline_submissions)

    def test_actual_duplicate_and_update_keep_one_record(self):
        case = self.fixture
        record = self.capture_and_save()
        baseline = len(case.driver.replies)
        self.enter_login()
        case.wait(
            lambda: any(
                action == "frame_login_inspect" for action, _ in case.driver.replies[baseline:]
            ),
            "Existing password is inspected by real vault",
        )
        result = [
            reply
            for action, reply in case.driver.replies[baseline:]
            if action == "frame_login_inspect"
        ][-1]["result"]
        self.assertEqual(result["kind"], "same")
        QTest.qWait(100)
        self.assertFalse(case.popup_visible())

        self.enter_login(UPDATED_PASSWORD)
        case.expect_offer("update")
        self.save_current_offer(update=True)
        records = self.call("list")["result"]["records"]
        self.assertEqual(len(records), 1)
        self.assertEqual(records[0]["id"], record["id"])
        self.assert_encrypted_files(fixture.PASSWORD, UPDATED_PASSWORD)
        self.backend.restart()
        self.call("status")
        self.assertTrue(self.call("unlock", {"password": MASTER})["result"]["ok"])
        self.manual_fill(records[0])
        self.assertEqual(self.fields(), [fixture.USER, UPDATED_PASSWORD])

    def test_locked_native_unlock_private_fill_and_context_denial(self):
        case = self.fixture
        self.assertTrue(self.call("lock")["result"]["ok"])
        self.enter_login()
        case.expect_offer("locked")
        QTest.qWait(100)
        self.assertEqual(
            case.driver.calls, [], "Locked capture does not inspect stored credentials"
        )
        master_fields = [
            item
            for item in case.offer.findChildren(QQuickItem)
            if item.metaObject().indexOfProperty("echoMode") >= 0
            and item.property("placeholderText") == "Hasło główne"
            and item.isVisible()
        ]
        self.assertEqual(len(master_fields), 1)
        for password, succeeds in [("wrongfixturemaster", False), (MASTER, True)]:
            case.wait(
                lambda: master_fields[0].isEnabled() and not case.offer.property("busy"),
                "Native unlock result re-enables its input",
            )
            QTest.qWait(50)
            self.click_item(master_fields[0])
            for character in password:
                QTest.keyClick(
                    case.window, Qt.Key(ord(character.upper())), Qt.KeyboardModifier.NoModifier
                )
            self.assertEqual(
                master_fields[0].property("text"),
                password,
                "Trusted native input reaches the master field",
            )
            baseline = len(case.driver.replies)
            self.click_offer_button("Odblokuj")
            case.wait(
                lambda: any(action == "unlock" for action, _ in case.driver.replies[baseline:]),
                "Native master-password field receives actual unlock result",
                timeout=45000,
            )
            case.wait(
                lambda: not case.offer.property("busy"), "Queued native unlock callback is applied"
            )
            reply = [
                reply for action, reply in case.driver.replies[baseline:] if action == "unlock"
            ][-1]
            self.assertEqual(reply["result"]["ok"], succeeds)
            self.assertEqual(
                master_fields[0].property("text"),
                "",
                "Native master field is cleared after submission",
            )
            if not succeeds:
                self.assertTrue(case.popup_visible())
                self.assertEqual(case.offer.property("classification"), "locked")
        case.expect_offer()
        self.save_current_offer()
        record = self.call("list")["result"]["records"][0]
        fill_payload = self.manual_fill(record, private=True)
        self.assertEqual(self.fields(), [fixture.USER, fixture.PASSWORD])
        self.assertFalse(case.offer.property("captureEnabled"))
        self.assertFalse(case.offer.property("fillEnabled"))

        snapshot = json.loads(case.window.snapshotJson())
        invalid_cases = []
        inactive = copy.deepcopy(snapshot)
        inactive["active_id"] = "1384c04b-6507-4df1-af80-237ed021a75b"
        invalid_cases.append((fill_payload, inactive))
        foreign = copy.deepcopy(fill_payload)
        foreign["origin"] = "https://different.example"
        invalid_cases.append((foreign, snapshot))
        no_intent = copy.deepcopy(fill_payload)
        no_intent["manual"] = False
        invalid_cases.append((no_intent, snapshot))
        other_container = copy.deepcopy(fill_payload)
        other_container["container_id"] = "24087089-2335-47ba-972d-6a5a71ba353a"
        invalid_cases.append((other_container, snapshot))
        for payload, context in invalid_cases:
            result = self.call("frame_fill", payload, context, publish=False)["result"]
            self.assertFalse(result["ok"])
            self.assertNotIn(
                "script", result, "Rejected native context never returns stored secrets"
            )
        self.call("lock")
        result = self.call("frame_fill", fill_payload, snapshot)["result"]
        self.assertFalse(result["ok"])
        self.assertNotIn("script", result)


if __name__ == "__main__":
    unittest.main(verbosity=2)
