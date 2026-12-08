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

ROOT = Path(__file__).resolve().parents[1]
PDFJS_DIR = None
PDFJS_HASHES = {
    "build/pdf.mjs": "e668546e4f396e7769e141b7b0d09aed91c84e1752c7642a2fe87f335dfab84f",
    "build/pdf.worker.mjs": "a6a52b63b21b901a70c28d662c72716df14ffbfc4b54436747df333add0649cb",
}
VIEWER = b"""<!doctype html><meta charset=utf-8>
<style>html,body{margin:0;background:#eef3f8}canvas{display:block;margin:20px auto;background:white}</style>
<canvas id=page></canvas><script type=module>
import * as pdfjs from '/pdfjs/build/pdf.mjs';
pdfjs.GlobalWorkerOptions.workerSrc = '/pdfjs/build/pdf.worker.mjs';
const result = window.pdfProbe = {
    token:new URL(location.href).searchParams.get('token'),
    origin:location.origin, done:false
};
try {
    const pdf = await pdfjs.getDocument({
        url:'/font.pdf', standardFontDataUrl:'/pdfjs/standard_fonts/',
        cMapUrl:'/pdfjs/cmaps/', cMapPacked:true, wasmUrl:'/pdfjs/wasm/'
    }).promise;
    const page = await pdf.getPage(1);
    const viewport = page.getViewport({scale:1});
    const canvas = document.getElementById('page');
    canvas.width = Math.ceil(viewport.width);
    canvas.height = Math.ceil(viewport.height);
    await page.render({canvasContext:canvas.getContext('2d'),viewport}).promise;
    result.render = 'completed';
} catch (error) {
    result.render = 'error';
    result.error = {name:error.name,message:error.message,stack:error.stack};
} finally {
    result.rect = document.getElementById('page').getBoundingClientRect().toJSON();
    result.done = true;
}
</script>"""


def font_pdf():
    """Explicit narrow glyph widths trigger PDF.js's canvas readback path."""
    drawing = [
        "1 1 1 rg 0 0 540 720 re f",
        "0 0 0 rg BT /F1 14 Tf 76 672 Td (STANDARD FONT HEADER) Tj ET",
        "0.85 0.5 0 RG 1 w 80 620 m 210 620 l S 80 400 m 230 400 l S",
    ]
    for y in range(380, 100, -40):
        drawing.append(f"0 0 0 rg 78 {y} 3 3 re f")
    for index, y in enumerate(range(580, 120, -40)):
        drawing.append(
            f"0 0 0 rg BT /F2 18 Tf 100 {y} Td "
            f"(Wide glyphs with narrow PDF metrics - BODY LINE {index + 1}) Tj ET"
        )
    content = ("\n".join(drawing) + "\n").encode("ascii")
    widths = " ".join(["100"] * 95)
    objects = [
        b"<< /Type /Catalog /Pages 2 0 R >>",
        b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 540 720] "
        b"/Resources << /Font << /F1 4 0 R /F2 5 0 R >> >> /Contents 7 0 R >>",
        b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
        (
            "<< /Type /Font /Subtype /Type1 /BaseFont /ArialNarrow "
            "/Encoding /WinAnsiEncoding /FirstChar 32 /LastChar 126 "
            f"/Widths [{widths}] /FontDescriptor 6 0 R >>"
        ).encode(),
        b"<< /Type /FontDescriptor /FontName /ArialNarrow /Flags 32 "
        b"/FontBBox [-166 -225 1000 931] /ItalicAngle 0 /Ascent 905 "
        b"/Descent -212 /CapHeight 718 /StemV 80 /MissingWidth 100 >>",
        f"<< /Length {len(content)} >>\nstream\n".encode() + content + b"endstream",
    ]
    data = bytearray(b"%PDF-1.4\n")
    offsets = []
    for number, obj in enumerate(objects, 1):
        offsets.append(len(data))
        data.extend(f"{number} 0 obj\n".encode() + obj + b"\nendobj\n")
    xref = len(data)
    data.extend(f"xref\n0 {len(objects) + 1}\n0000000000 65535 f \n".encode())
    for offset in offsets:
        data.extend(f"{offset:010d} 00000 n \n".encode())
    data.extend(
        f"trailer\n<< /Size {len(objects) + 1} /Root 1 0 R >>\n"
        f"startxref\n{xref}\n%%EOF\n".encode()
    )
    return bytes(data)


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
