"""Optional real Qt WebAuthn API/UX test using an ephemeral virtual authenticator.

Requires PySide6 (with QtWebEngine), websockets, cryptography and OpenSSL.
Run: python3 scripts/webauthn_qt_test.py
Remote debugging is enabled only on a temporary localhost port in this test
process. No real credentials, production profile or platform Keychain is used.
These tests prove Chromium/Qt integration, not macOS Touch ID/iCloud support.
"""

import base64
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import os
from pathlib import Path
import secrets
import socket
import time
import unittest
from urllib.request import urlopen

from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from PySide6.QtCore import QObject, QPointF, Qt
from PySide6.QtQuick import QQuickItem
from PySide6.QtTest import QTest
from websockets.sync.client import connect

import password_offer_qt_test as fixture

ROOT = Path(__file__).resolve().parents[1]


class WebAuthnHandler(fixture.FixtureHandler):
    def do_GET(self):
        if self.path != "/webauthn":
            return super().do_GET()
        self.send(
            """<!doctype html><meta charset=utf-8><title>Oriel WebAuthn fixture</title>
        <style>body{margin:30px}button{display:block;width:240px;height:40px;margin-bottom:20px}</style>
        <button id=create onclick="createCredential()">Create fixture passkey</button>
        <button id=get onclick="getCredential()">Use fixture passkey</button>
        <script>
        const bytes=s=>Uint8Array.from(atob(s),c=>c.charCodeAt(0));
        const encoded=b=>btoa(String.fromCharCode(...new Uint8Array(b)));
        window.result={status:'idle'};
        async function createCredential(){
          window.result={status:'pending'};
          try {
            const credential=await navigator.credentials.create({publicKey:{
              challenge:bytes("""
            + json.dumps(self.server.create_challenge)
            + """),
              rp:{name:'Oriel fixture',id:window.testRpId||'localhost'},
              user:{id:new Uint8Array([1,2,3,4]),name:'fixtureuser',displayName:'Fixture User'},
              pubKeyCredParams:[{type:'public-key',alg:-7},{type:'public-key',alg:-257}],
              authenticatorSelection:{authenticatorAttachment:window.testAttachment||'platform',residentKey:'required',userVerification:'required'},
              attestation:'none',timeout:15000}});
            window.credentialId=credential.id;
            window.rawCredentialId=credential.rawId;
            window.result={status:'created',id:credential.id,clientData:encoded(credential.response.clientDataJSON),
              publicKey:encoded(credential.response.getPublicKey()),authenticatorData:encoded(credential.response.getAuthenticatorData())};
          } catch(error){window.result={status:'error',name:error.name,message:error.message};}
        }
        async function getCredential(){
          window.result={status:'pending'};
          try {
            const credential=await navigator.credentials.get({mediation:'required',publicKey:{
              challenge:bytes("""
            + json.dumps(self.server.get_challenge)
            + """),
              rpId:'localhost',allowCredentials:window.discoverableGet ? [] : [{type:'public-key',id:window.rawCredentialId}],
              userVerification:'required',timeout:15000}});
            window.result={status:'asserted',id:credential.id,clientData:encoded(credential.response.clientDataJSON),
              signature:encoded(credential.response.signature),authenticatorData:encoded(credential.response.authenticatorData)};
          } catch(error){window.result={status:'error',name:error.name,message:error.message};}
        }
        </script>"""
        )


class Cdp:
    """Keep CDP I/O in one worker while Qt's main event loop keeps running."""

    def __init__(self, case, port, origin):
        self.case = case
        self.executor = ThreadPoolExecutor(max_workers=1)
        self.sequence = 0
        self.socket = self.wait(self.executor.submit(self.open, port, origin))

    @staticmethod
    def open(port, origin):
        with urlopen(f"http://127.0.0.1:{port}/json/list", timeout=5) as response:
            targets = json.load(response)
        target = next(
            item
            for item in targets
            if item.get("type") == "page" and item.get("url", "").startswith(origin)
        )
        return connect(target["webSocketDebuggerUrl"], open_timeout=5)

    def wait(self, future):
        deadline = time.monotonic() + 10
        while not future.done() and time.monotonic() < deadline:
            QTest.qWait(20)
        return future.result(timeout=0)

    def call(self, method, params=None):
        return self.wait(self.executor.submit(self.send, method, params or {}))

    def send(self, method, params):
        self.sequence += 1
        identifier = self.sequence
        self.socket.send(json.dumps({"id": identifier, "method": method, "params": params}))
        while True:
            message = json.loads(self.socket.recv(timeout=8))
            if message.get("id") == identifier:
                if "error" in message:
                    raise RuntimeError(f"{method}: {message['error']}")
                return message.get("result", {})

    def close(self):
        self.wait(self.executor.submit(self.socket.close))
        self.executor.shutdown(wait=True)


class WebAuthnTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        with socket.socket() as reservation:
            reservation.bind(("127.0.0.1", 0))
            cls.debug_port = reservation.getsockname()[1]
        os.environ["QTWEBENGINE_REMOTE_DEBUGGING"] = f"127.0.0.1:{cls.debug_port}"
        os.environ["QTWEBENGINE_CHROMIUM_FLAGS"] = (
            os.environ.get("QTWEBENGINE_CHROMIUM_FLAGS", "")
            + f" --remote-allow-origins=http://127.0.0.1:{cls.debug_port}"
        )
        cls.fixture_type = type(
            "WebAuthnFixture",
            (fixture.NativeOfferTests,),
            {
                "HARNESS": ROOT / "scripts/fixtures/WebAuthnHarness.qml",
                "SERVER_HANDLER": WebAuthnHandler,
            },
        )
        cls.fixture_type.setUpClass()
        cls.addClassCleanup(cls.fixture_type.doClassCleanups)
        cls.fixture_type.origin = cls.fixture_type.origin.replace("127.0.0.1", "localhost")
        cls.fixture_type.server.create_challenge = base64.b64encode(
            secrets.token_bytes(32)
        ).decode()
        cls.fixture_type.server.get_challenge = base64.b64encode(secrets.token_bytes(32)).decode()

    def setUp(self):
        self.fixture = self.fixture_type("test_real_post_navigation_shows_native_offer")
        self.fixture.WEB_AUTH_GUARD = self._testMethodName != "test_raw_engine_capabilities"
        self.fixture.setUp()
        self.addCleanup(self.fixture.tearDown)
        self.fixture.window.navigate("/webauthn")
        self.fixture.wait(
            lambda: (
                not self.fixture.window.property("pageLoading")
                and str(self.fixture.window.property("pageUrl")).endswith("/webauthn")
            ),
            "WebAuthn fixture loads",
        )
        self.controller = self.fixture.window.findChild(QQuickItem, "webAuthDialog")
        self.cdp = Cdp(self, self.debug_port, self.fixture_type.origin)
        self.addCleanup(self.cdp.close)
        # The fixture is fully loaded. Prevent related-origin discovery or any
        # other ceremony from issuing a request outside this local test page.
        self.cdp.call("Network.enable")
        self.cdp.call("Network.setBlockedURLs", {"urls": ["http://*", "https://*"]})
        if self._testMethodName.endswith("_capabilities"):
            return  # Keep capability queries separate from virtual ceremonies.
        self.cdp.call("WebAuthn.enable", {"enableUI": True})
        self.authenticator = self.add_authenticator("internal")
        self.addCleanup(
            lambda: self.cdp.call(
                "WebAuthn.removeVirtualAuthenticator", {"authenticatorId": self.authenticator}
            )
        )
        self.account_selected = False

    def add_authenticator(self, transport):
        return self.cdp.call(
            "WebAuthn.addVirtualAuthenticator",
            {
                "options": {
                    "protocol": "ctap2",
                    "ctap2Version": "ctap2_1",
                    "hasResidentKey": True,
                    "hasUserVerification": True,
                    "isUserVerified": True,
                    "automaticPresenceSimulation": True,
                    "transport": transport,
                }
            },
        )["authenticatorId"]

    def result(self):
        return self.fixture.evaluate("window.result")

    def wait_result(self, select_account=False, timeout=10000):
        def complete():
            if (
                select_account
                and not self.account_selected
                and self.fixture.window.property("webAuthState") == 1
            ):
                buttons = [
                    obj
                    for obj in self.controller.findChildren(QQuickItem)
                    if obj.metaObject().indexOfProperty("down") >= 0
                    and obj.property("text") == "fixtureuser"
                    and obj.isVisible()
                ]
                if buttons:
                    button = buttons[0]
                    point = button.mapToScene(QPointF(button.width() / 2, button.height() / 2))
                    QTest.mouseClick(
                        self.fixture.window,
                        Qt.MouseButton.LeftButton,
                        Qt.KeyboardModifier.NoModifier,
                        point.toPoint(),
                    )
                    self.account_selected = True
            return self.result().get("status") != "pending"

        self.fixture.wait(complete, "WebAuthn promise completes", timeout=timeout)
        return self.result()

    def check_data(self, result, ceremony, challenge):
        client_bytes = base64.b64decode(result["clientData"])
        client = json.loads(client_bytes)
        self.assertEqual(client["type"], ceremony)
        self.assertEqual(client["origin"], self.fixture_type.origin)
        expected_challenge = (
            base64.urlsafe_b64encode(base64.b64decode(challenge)).decode().rstrip("=")
        )
        self.assertEqual(client["challenge"], expected_challenge)
        data = base64.b64decode(result["authenticatorData"])
        self.assertEqual(data[:32], hashlib.sha256(b"localhost").digest())
        self.assertEqual(data[32] & 5, 5, "User presence and user verification flags are required")
        return data, client_bytes

    def create_and_get(self, discoverable=False):
        self.assertTrue(self.fixture.evaluate("window.isSecureContext"))
        self.fixture.click("#create")
        created = self.wait_result()
        self.assertEqual(created["status"], "created", created)
        self.check_data(created, "webauthn.create", self.fixture_type.server.create_challenge)
        credentials = self.cdp.call(
            "WebAuthn.getCredentials", {"authenticatorId": self.authenticator}
        )["credentials"]
        self.assertEqual(len(credentials), 1)
        self.assertTrue(credentials[0]["isResidentCredential"])
        self.fixture.evaluate("window.discoverableGet=" + json.dumps(discoverable))
        self.fixture.click("#get")
        asserted = self.wait_result(select_account=True, timeout=4000 if discoverable else 10000)
        self.assertEqual(asserted["status"], "asserted", asserted)
        self.assertEqual(asserted["id"], created["id"])
        auth_data, client_data = self.check_data(
            asserted, "webauthn.get", self.fixture_type.server.get_challenge
        )
        key = serialization.load_der_public_key(base64.b64decode(created["publicKey"]))
        key.verify(
            base64.b64decode(asserted["signature"]),
            auth_data + hashlib.sha256(client_data).digest(),
            ec.ECDSA(hashes.SHA256()),
        )
        print("WebAuthn UX events:", self.fixture.driver.events, flush=True)

    def test_create_and_get_passkey_with_explicit_credential(self):
        self.create_and_get()

    @unittest.expectedFailure
    def test_usb_discoverable_passkey_with_native_account_selection(self):
        # Known bound in this Qt virtual-authenticator fixture: registration
        # works, but an empty-allowlist assertion reaches neither a native
        # account chooser nor completion within the bounded observation.
        self.cdp.call(
            "WebAuthn.removeVirtualAuthenticator", {"authenticatorId": self.authenticator}
        )
        self.authenticator = self.add_authenticator("usb")
        self.fixture.evaluate("window.testAttachment='cross-platform'")
        self.create_and_get(discoverable=True)

    def test_cancel_pending_registration_from_native_dialog(self):
        self.cdp.call(
            "WebAuthn.setAutomaticPresenceSimulation",
            {"authenticatorId": self.authenticator, "enabled": False},
        )
        self.fixture.click("#create")
        self.fixture.wait(
            lambda: self.fixture.window.property("webAuthState") >= 0,
            "Native WebAuthn request starts",
        )
        popups = [
            obj
            for obj in self.controller.findChildren(QObject)
            if obj.metaObject().indexOfProperty("popupType") >= 0
        ]
        self.assertTrue(
            any(obj.property("visible") for obj in popups), "Native WebAuthn dialog must be visible"
        )
        message = self.controller.statusMessage()
        self.assertTrue(message)
        self.assertTrue(
            any(
                obj.property("text") == message and obj.isVisible()
                for obj in self.controller.findChildren(QQuickItem)
            ),
            "Discovery/presence instructions must be visible",
        )
        QTest.keyClick(self.fixture.window, Qt.Key.Key_Escape)
        result = self.wait_result()
        self.assertEqual(result["status"], "error")
        self.assertEqual(result["name"], "NotAllowedError")
        self.assertEqual(self.fixture.window.property("webAuthState"), -1)

    def test_foreign_relying_party_is_rejected(self):
        self.fixture.evaluate("window.testRpId='unrelated-fixture.invalid'")
        self.fixture.click("#create")
        result = self.wait_result()
        self.assertEqual(result["status"], "error")
        self.assertEqual(result["name"], "SecurityError")
        self.assertNotIn("webauth-request", self.fixture.driver.events)

    def read_capabilities(self):
        self.fixture.evaluate("""window.capabilityProbe={platform:'pending',conditional:'pending',client:'pending'}; setTimeout(()=>{
          for (const [name, operation] of Object.entries({
            platform:()=>PublicKeyCredential.isUserVerifyingPlatformAuthenticatorAvailable(),
            conditional:()=>PublicKeyCredential.isConditionalMediationAvailable(),
            client:()=>PublicKeyCredential.getClientCapabilities ? PublicKeyCredential.getClientCapabilities() : null})) {
              Promise.resolve().then(operation).then(value=>window.capabilityProbe[name]=value,
                error=>window.capabilityProbe[name]={error:error.name,message:error.message});
          }},0);""")
        deadline = time.monotonic() + 2
        while time.monotonic() < deadline:
            if all(
                value != "pending"
                for value in self.fixture.evaluate("window.capabilityProbe").values()
            ):
                break
            QTest.qWait(20)
        return self.fixture.evaluate("window.capabilityProbe")

    def test_raw_engine_capabilities(self):
        report = self.read_capabilities()
        print("Native capability report without virtual authenticator:", report, flush=True)
        self.assertIsInstance(report["platform"], bool)
        self.assertIsInstance(report["conditional"], bool)

    def test_guarded_capabilities(self):
        report = self.read_capabilities()
        print("Application capability report without virtual authenticator:", report, flush=True)
        self.assertIs(report["conditional"], False)
        if isinstance(report["client"], dict) and "conditionalGet" in report["client"]:
            self.assertIs(report["client"]["conditionalGet"], False)


if __name__ == "__main__":
    unittest.main(verbosity=2)
