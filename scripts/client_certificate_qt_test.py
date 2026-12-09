"""Real TLS client-certificate consent using the production QML controller.

Requires PySide6 QtWebEngine, OpenSSL and a Qt platform plugin. Test identities
exist only in a temporary directory and a fresh in-memory WebEngine profile;
no certificate, private key or CA is installed in the system store.
Run: python3 scripts/client_certificate_qt_test.py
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

from PySide6.QtCore import QByteArray, QObject, QPointF, QUrl, Qt, qInstallMessageHandler
from PySide6.QtGui import QGuiApplication
from PySide6.QtNetwork import QSsl, QSslCertificate, QSslKey
from PySide6.QtQml import QQmlApplicationEngine
from PySide6.QtQuick import QQuickItem
from PySide6.QtTest import QTest
from PySide6.QtWebEngineQuick import QQuickWebEngineProfile, QtWebEngineQuick

from full_app_auth_qt_test import make_certificates
from password_offer_qt_test import Driver, LOGS, ROOT, qt_message


class CertificateServer(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        peer = self.connection.getpeercert()
        if self.path.startswith('/identity'):
            self.server.identities.append(peer)
        body = b'<!doctype html><h1>Identity received</h1>'
        self.send_response(200)
        self.send_header('Content-Type', 'text/html')
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)


class ClientCertificateTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        qInstallMessageHandler(qt_message)
        QtWebEngineQuick.initialize()
        cls.application = QGuiApplication(['oriel-certificate-fixture'])
        cls.directory = tempfile.TemporaryDirectory(prefix='oriel-certificate-')
        cls.addClassCleanup(cls.directory.cleanup)
        folder = Path(cls.directory.name)
        ca, cert, key = make_certificates(folder)
        cls.client_cert, cls.client_key = folder / 'client.pem', folder / 'client.key'
        extension = folder / 'client.ext'
        extension.write_text('basicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=clientAuth\n')
        commands = [
            ['openssl', 'req', '-new', '-newkey', 'rsa:2048', '-nodes', '-subj', '/CN=Oriel synthetic identity',
             '-keyout', str(cls.client_key), '-out', str(folder / 'client.csr')],
            ['openssl', 'x509', '-req', '-in', str(folder / 'client.csr'), '-CA', str(ca),
             '-CAkey', str(folder / 'fixture-ca.key'), '-CAcreateserial', '-days', '1',
             '-extfile', str(extension), '-out', str(cls.client_cert)]
        ]
        for command in commands:
            subprocess.run(command, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, timeout=30)
        cls.client_key.chmod(0o600)
        cls.server = ThreadingHTTPServer(('127.0.0.1', 0), CertificateServer)
        cls.server.daemon_threads = True
        cls.server.identities = []
        tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        tls.load_cert_chain(cert, key)
        tls.load_verify_locations(cafile=ca)
        tls.verify_mode = ssl.CERT_OPTIONAL
        cls.server.socket = tls.wrap_socket(cls.server.socket, server_side=True)
        cls.origin = f'https://127.0.0.1:{cls.server.server_port}'
        threading.Thread(target=cls.server.serve_forever, daemon=True).start()
        cls.addClassCleanup(cls.server.shutdown)
        cls.addClassCleanup(cls.server.server_close)

    def setUp(self):
        LOGS.clear()
        self.server.identities.clear()
        self.driver = Driver()
        self.engine = QQmlApplicationEngine()
        self.profile = QQuickWebEngineProfile(self.engine)
        self.profile.setOffTheRecord(True)
        certificate = QSslCertificate(QByteArray(self.client_cert.read_bytes()))
        key = QSslKey(QByteArray(self.client_key.read_bytes()), QSsl.KeyAlgorithm.Rsa)
        self.assertFalse(certificate.isNull())
        self.assertFalse(key.isNull())
        self.profile.clientCertificateStore().add(certificate, key)
        self.engine.rootContext().setContextProperty('fixtureProfile', self.profile)
        self.engine.rootContext().setContextProperty('fixtureOrigin', self.origin)
        self.engine.rootContext().setContextProperty('fixtureDriver', self.driver)
        self.engine.load(QUrl.fromLocalFile(str(ROOT / 'scripts/fixtures/ClientCertificateHarness.qml')))
        self.assertTrue(self.engine.rootObjects(), '\n'.join(LOGS))
        self.window = self.engine.rootObjects()[0]
        self.controller = self.window.findChild(QQuickItem, 'certificateController')
        self.window.requestActivate()

    def tearDown(self):
        self.controller.cancel()
        self.window.close()
        self.engine.deleteLater()
        QTest.qWait(100)

    def wait(self, predicate, description, timeout=10000):
        deadline = time.monotonic() + timeout / 1000
        while time.monotonic() < deadline:
            if predicate():
                return
            QTest.qWait(20)
        self.fail(description + '; requests=' + str(self.window.property('requests'))
                  + '; host=' + str(self.window.property('requestHost'))
                  + '; certificates=' + str(self.window.property('eligibleCertificates'))
                  + '; allowed=' + str(self.controller.property('contextAllowed'))
                  + '; pending=' + str(self.controller.property('requestingOrigin'))
                  + '; peers=' + repr(self.server.identities) + '; logs=' + repr(LOGS))

    def request_identity(self):
        self.window.navigate('/identity')
        self.wait(lambda: bool(self.controller.property('requestingOrigin')), 'native identity request')
        self.assertEqual(self.controller.property('requestingOrigin'), self.origin)
        self.assertEqual(self.window.property('requests'), 1)
        self.assertEqual(self.server.identities, [], 'no TLS identity before consent')

    def test_native_choice_sends_the_selected_identity(self):
        self.request_identity()
        def choices():
            return json.loads(self.window.choicePositions())
        self.wait(lambda: bool(choices()), 'native certificate choice is visible')
        # A first popup frame polishes layouts after delegate creation. Measure
        # the actual rendered button, not its provisional creation coordinates.
        self.assertFalse(self.window.grabWindow().isNull())
        points = choices()
        self.assertEqual(len(points), 1)
        center = QPointF(*points[0])
        QTest.mouseClick(self.window, Qt.MouseButton.LeftButton, Qt.KeyboardModifier.NoModifier, center.toPoint())
        self.wait(lambda: bool(self.server.identities), 'TLS client identity received')
        peer = self.server.identities[-1]
        self.assertIn((('commonName', 'Oriel synthetic identity'),), peer['subject'])
        self.assertEqual(self.controller.property('requestingOrigin'), '')

    def test_cancel_continues_without_a_certificate(self):
        self.request_identity()
        QTest.keyClick(self.window, Qt.Key.Key_Escape)
        self.wait(lambda: bool(self.server.identities), 'TLS continues without identity')
        self.assertEqual(self.server.identities[-1], None)
        self.assertEqual(self.controller.property('requestingOrigin'), '')

    def test_switching_tabs_rejects_pending_identity_request(self):
        self.request_identity()
        self.window.deactivateTab()
        self.wait(lambda: bool(self.server.identities), 'inactive tab declines identity')
        self.assertEqual(self.server.identities[-1], None)
        self.assertEqual(self.controller.property('requestingOrigin'), '')


if __name__ == '__main__':
    unittest.main(verbosity=2)
