"""Native PDF.js regression for TabSurface's actual canvas/WebRTC bindings.

Requires PySide6/Qt WebEngine 6.12.1 and an external, unpacked official
pdfjs-dist@5.4.624 package; nothing is vendored or installed by this test.
Run: python scripts/pdf_canvas_qt_test.py --pdfjs-dir /path/to/package
Headless hosts: QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software.
The synthetic narrow-font PDF exercises real PDF.js glyph remeasurement.
"""

import argparse
import hashlib
import http.server
import json
import mimetypes
import re
import threading
import time
import unittest
from pathlib import Path
from urllib.parse import parse_qs, urlsplit

from PySide6.QtCore import QUrl, Qt
from PySide6.QtGui import QGuiApplication, QImage
from PySide6.QtQml import QQmlApplicationEngine
from PySide6.QtQuick import QQuickWindow
from PySide6.QtTest import QTest
from PySide6.QtWebEngineQuick import QtWebEngineQuick

from pdf_render_fixture import PDFJS_HASHES, VIEWER, font_pdf

ROOT = Path(__file__).resolve().parents[1]
PDFJS_DIR = None


def harness():
    source = (ROOT / "qml/TabSurface.qml").read_text()
    bindings = []
    for name in ("readingFromCanvasEnabled", "webRTCPublicInterfacesOnly"):
        matches = re.findall(rf"^[ \t]*(settings\.{name}:[^\r\n]+)$", source, re.MULTILINE)
        if len(matches) != 1:
            raise RuntimeError(f"Expected exactly one production {name} binding")
        bindings.append(matches[0])
    return """
import QtQuick
import QtWebEngine
Window {
    id: harness
    width: 900; height: 900; visible: true
    property alias privacyLimit: fixtureApp.limitFingerprint
    property bool embedded: false
    property string inspected: ""
    readonly property bool canvasReads: page.settings.readingFromCanvasEnabled
    readonly property bool webRtcRestricted: page.settings.webRTCPublicInterfacesOnly
    function navigate(address) { page.url = address }
    function inspect() {
        inspected = ""
        const expression = "JSON.stringify(window.pdfProbe || null)"
        const callback = function(value) { harness.inspected = value || "" }
        if (embedded) {
            const frames = page.mainFrame.children
            if (frames.length)
                frames[0].runJavaScript(expression, callback)
        } else {
            page.runJavaScript(expression, callback)
        }
    }
    QtObject { id: fixtureApp; property bool limitFingerprint: false }
    QtObject { id: surface; property var app: fixtureApp }
    WebEngineView {
        id: page
        anchors.fill: parent
        profile: WebEngineProfile { offTheRecord: true }
        settings.localContentCanAccessFileUrls: false
        settings.localContentCanAccessRemoteUrls: false
        %s
    }
}
""" % "\n        ".join(bindings)


class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        parsed = urlsplit(self.path)
        if parsed.path == "/viewer":
            payload, mime = VIEWER, "text/html; charset=utf-8"
        elif parsed.path == "/embedded":
            token = parse_qs(parsed.query)["token"][0]
            payload = (
                "<!doctype html><style>html,body{margin:0}"
                "iframe{display:block;width:100vw;height:100vh;border:0}</style>"
                f'<iframe src="{self.server.viewer_origin}/viewer?token={token}"></iframe>'
            ).encode()
            mime = "text/html; charset=utf-8"
        elif parsed.path == "/font.pdf":
            payload, mime = self.server.pdf, "application/pdf"
        elif parsed.path.startswith("/pdfjs/"):
            file = (PDFJS_DIR / parsed.path[len("/pdfjs/"):]).resolve()
            if not file.is_relative_to(PDFJS_DIR) or not file.is_file():
                self.send_error(404)
                return
            payload = file.read_bytes()
            mime = "application/javascript" if file.suffix == ".mjs" else (
                mimetypes.guess_type(str(file))[0] or "application/octet-stream"
            )
        else:
            self.send_error(404)
            return
        self.send_response(200)
        self.send_header("Content-Type", mime)
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    def log_message(self, *_):
        pass


class PdfCanvasTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        package = json.loads((PDFJS_DIR / "package.json").read_text())
        if package["name"] != "pdfjs-dist" or package["version"] != "5.4.624":
            raise RuntimeError("The external fixture must be official pdfjs-dist@5.4.624")
        for name, expected in PDFJS_HASHES.items():
            if hashlib.sha256((PDFJS_DIR / name).read_bytes()).hexdigest() != expected:
                raise RuntimeError(f"PDF.js fixture source was modified: {name}")
        QtWebEngineQuick.initialize()
        cls.app = QGuiApplication.instance() or QGuiApplication([])
        cls.servers = []
        for _ in range(2):
            server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
            server.daemon_threads = True
            server.pdf = font_pdf()
            cls.servers.append(server)
            threading.Thread(target=server.serve_forever, daemon=True).start()
        cls.origins = [f"http://127.0.0.1:{server.server_address[1]}" for server in cls.servers]
        cls.servers[0].viewer_origin = cls.origins[1]

    @classmethod
    def tearDownClass(cls):
        for server in cls.servers:
            server.shutdown()
            server.server_close()

    def test_pdf_body_survives_both_privacy_preferences(self):
        engine = QQmlApplicationEngine()
        engine.loadData(harness().encode(), QUrl.fromLocalFile(str(ROOT / "scripts/PdfCanvas.qml")))
        self.assertTrue(engine.rootObjects(), "Production settings fixture failed to load")
        window = engine.rootObjects()[0]
        try:
            for enabled in (False, True):
                for embedded in (False, True):
                    with self.subTest(limitFingerprint=enabled, crossOriginIframe=embedded):
                        token = f"privacy-{int(enabled)}-embedded-{int(embedded)}"
                        window.setProperty("privacyLimit", enabled)
                        window.setProperty("embedded", embedded)
                        route = "embedded" if embedded else "viewer"
                        window.navigate(f"{self.origins[0]}/{route}?token={token}")
                        result = None
                        deadline = time.monotonic() + 15
                        while time.monotonic() < deadline:
                            window.inspect()
                            QTest.qWait(100)
                            raw = window.property("inspected")
                            result = json.loads(raw) if raw else None
                            if result and result.get("token") == token and result.get("done"):
                                break
                        self.assertIsNotNone(result, "PDF.js did not report a render result")
                        self.assertEqual(
                            result.get("token"), token, "Result belongs to an old document"
                        )
                        self.assertTrue(result.get("done"), result)
                        self.assertEqual(result["origin"], self.origins[1 if embedded else 0])
                        QTest.qWait(150)
                        rect = result["rect"]
                        # DOM geometry uses logical pixels, including on Retina displays.
                        screenshot = window.grabWindow().scaled(
                            window.width(),
                            window.height(),
                            Qt.AspectRatioMode.IgnoreAspectRatio,
                            Qt.TransformationMode.SmoothTransformation,
                        )
                        page = screenshot.copy(
                            round(rect["x"]),
                            round(rect["y"]),
                            round(rect["width"]),
                            round(rect["height"]),
                        )
                        # Exclude the surviving header, rules, and bullet column.
                        body = page.copy(95, 110, 410, 500).convertToFormat(
                            QImage.Format.Format_RGBA8888
                        )
                        pixels = bytes(body.constBits())
                        dark_pixels = sum(
                            max(pixels[offset : offset + 3]) < 90
                            for offset in range(0, len(pixels), 4)
                        )
                        print(json.dumps({
                            "case": token, "actualCanvasReads": window.property("canvasReads"),
                            "actualWebRtcRestriction": window.property("webRtcRestricted"),
                            "bodyDarkPixels": dark_pixels, "pdfjs": result,
                        }), flush=True)
                        self.assertEqual(window.property("webRtcRestricted"), enabled)
                        self.assertEqual(result["render"], "completed", result.get("error"))
                        self.assertTrue(window.property("canvasReads"))
                        self.assertGreater(dark_pixels, 100, "PDF body text was not painted")
        finally:
            window.close()
            engine.deleteLater()
            self.app.processEvents()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--pdfjs-dir", type=Path, required=True)
    options, remaining = parser.parse_known_args()
    PDFJS_DIR = options.pdfjs_dir.resolve()
    unittest.main(argv=[__file__, *remaining])
