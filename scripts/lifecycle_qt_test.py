"""Run production QML lifecycle bindings with deterministic view doubles, then a native download.

Requires PySide6/Qt WebEngine. For headless Linux use QT_QPA_PLATFORM=offscreen
and QT_QUICK_BACKEND=software with Chromium's sandbox enabled.
"""

import http.server
import tempfile
import threading
import time
import unittest
from pathlib import Path

from PySide6.QtCore import QUrl
from PySide6.QtGui import QGuiApplication
from PySide6.QtQml import QQmlApplicationEngine, QQmlExpression, qmlContext
from PySide6.QtTest import QTest
from PySide6.QtWebEngineQuick import QtWebEngineQuick

SCRIPTS = Path(__file__).resolve().parent
QML = SCRIPTS.parent / "qml"


def wait_until(predicate, seconds):
    deadline = time.monotonic() + seconds
    while not predicate() and time.monotonic() < deadline:
        QTest.qWait(20)
    return predicate()


def section(filename, first, after):
    source = (QML / filename).read_text()
    start = source.index(first)
    return source[start:source.index(after, start)]


def lifecycle_harness(directory):
    fixture = (SCRIPTS / "fixtures/LifecycleHarness.qml.in").read_text()
    sections = {
        "PROFILE_KEY": ("Main.qml", "function profileKey(", "function profileFor("),
        "PROFILE_CLEANUP": ("Main.qml", "function cleanPrivateProfiles(", "function layoutPanes("),
        "JOB_STATE": ("TranslationController.qml", "property bool busy:", "readonly property var languages:"),
        "TRANSLATION_METHODS": ("TranslationController.qml", "function hasJobForView(", "function restore("),
        "TRANSLATION_CONNECTIONS": ("TranslationController.qml", "    Connections {", "    WebEngineProfile {"),
        "LIFECYCLE": ("TabSurface.qml", "readonly property bool requiresActive:", "function wake("),
    }
    for marker, bounds in sections.items():
        fixture = fixture.replace("// PRODUCTION_" + marker, section(*bounds))
    fixture = fixture.replace('"../../qml"', f'"{QML.as_uri()}"')
    counter = f'''.pragma library
.import "{(QML / 'MemoryPolicy.js').as_uri()}" as Production
var evaluations = 0;
var pinnedReads = 0;
function eligible(facts) {{ ++evaluations; return Production.eligible(facts); }}
function calls() {{ return evaluations; }}
function reads() {{ return pinnedReads; }}
function readPinned() {{ ++pinnedReads; return false; }}
function reset() {{ evaluations = 0; pinnedReads = 0; }}
'''
    (directory / "PolicyCounter.js").write_text(counter)
    path = directory / "LifecycleHarness.qml"
    path.write_text(fixture)
    return path


class LifecycleTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(cls.tmp.cleanup)
        cls.harness = lifecycle_harness(Path(cls.tmp.name))

    def setUp(self):
        self.engine = QQmlApplicationEngine()
        self.engine.load(QUrl.fromLocalFile(str(self.harness)))
        self.assertTrue(self.engine.rootObjects())
        self.root = self.engine.rootObjects()[0]

    def js(self, code):
        expression = QQmlExpression(qmlContext(self.root), self.root, code)
        value, _ = expression.evaluate()
        self.assertFalse(expression.hasError(), expression.error().toString())
        return value

    def check(self, code):
        self.assertTrue(self.js(code), code)

    def test_owned_downloads(self):
        self.js("addDownload(a)")
        self.check("a.webView.lifecycleState === active && !a.maySleep && !a.scheduled")
        self.check("[b, other, container, priv].every(s => s.webView.lifecycleState === frozen && s.maySleep && !s.scheduled)")
        self.js("addDownload(a); downloads.togglePause(requests[1]); requests[0].isFinished = true")
        self.check("requests[1].isPaused && !a.maySleep && downloads.activeCount() === 1")
        self.check("downloads.hasActiveForProfileKey(profileKey(a.tabState))")
        self.js("requests[1].cancel()")
        self.check("a.maySleep && a.scheduled && downloads.activeCount() === 0")
        self.check("!downloads.hasActiveForProfileKey(profileKey(a.tabState)) && downloads.entries.length === 2")
        self.check("!b.scheduled && b.webView.lifecycleState === frozen")

    def test_translation_completion_and_cancellation(self):
        self.js("translate(a)")
        self.check("translation.busy && a.webView.lifecycleState === active && !a.maySleep")
        self.check("[b, other, container, priv].every(s => s.webView.lifecycleState === frozen && s.maySleep)")
        self.check("!translation.hasJobForView('two', 'a', a.webView) && !translation.hasJobForView('one', 'b', a.webView)")
        self.check("!translation.hasJobForView('one', 'a', b.webView)")
        self.js("completeTranslation()")
        self.check("!translation.busy && !translation.job && a.maySleep && a.scheduled")
        self.js("addDownload(a); translate(a); translation.cancel()")
        self.check("!translation.busy && !translation.job && !a.maySleep && !a.scheduled")
        self.js("requests[0].cancel()")
        self.check("a.maySleep && a.scheduled")

    def test_navigation_cancels_only_the_owning_translation_during_consent(self):
        self.js("translate(a); translation.backend.translationResult(translation.requestId, "
                "JSON.stringify({status:'permission_required', download_bytes:1024}))")
        request_id = self.js("translation.requestId")
        self.check("translation.busy && translation.phase === 'consent' && !translation.poll.running")
        self.js("b.webView.url = 'https://other.test/'; a.webView.loading = true; "
                "a.tabState = Object.assign({}, a.tabState, {title:'New title', loading:true}); "
                "a.webView.loading = false")
        self.check("translation.busy && translation.consent && translation.backend.cancellations === 0")
        self.js("a.webView.url = 'https://example.test/next'")
        self.check("!translation.busy && translation.phase === 'idle' && !translation.consent && !translation.job")
        self.check("a.maySleep && translation.backend.cancellations === 1")
        self.assertEqual(self.js("translation.backend.cancelledId"), request_id)
        self.js("translate(b); a.webView.url = 'https://example.test/again'")
        self.check("translation.busy && translation.job.view === b.webView && translation.backend.cancellations === 1")
        self.js("b.webView.url = 'https://other.test/next'; b.webView.url = 'https://other.test/again'")
        self.check("!translation.busy && translation.backend.cancellations === 2")

    def test_unknown_origin_defers_without_waking(self):
        self.js("a.selected = true; a.selected = false")
        self.check("a.scheduled && b.mayDeepSleep")
        self.js("addDownload(b, true)")
        self.check("!a.maySleep && !a.scheduled && !b.maySleep && !b.mayDeepSleep")
        self.check("a.webView.lifecycleState === active && b.webView.lifecycleState === frozen")
        self.check("[other, container, priv].every(s => s.maySleep && s.webView.lifecycleState === frozen)")
        self.js("requests[0].cancel()")
        self.check("a.maySleep && a.scheduled && b.mayDeepSleep && !b.scheduled")

    def test_positive_wake_during_unknown_download(self):
        self.js("addDownload(b, true)")
        for positive, clear in [
            ("addDownload(b)", "requests[1].cancel()"),
            ("translate(b)", "translation.cancel()"),
            ("b.webView.recentlyAudible = true", "b.webView.recentlyAudible = false"),
            ("b.webView.recommendedState = active", "b.webView.recommendedState = discarded"),
            ("b.selected = true", "b.selected = false"),
            ("b.visible = true", "b.visible = false"),
            ("b.readerPending = true", "b.readerPending = false"),
            ("b.readerActive = true", "b.readerActive = false"),
            ("b.inPictureInPicture = true", "b.inPictureInPicture = false"),
            ("pipPendingTabId = b.tabId", "pipPendingTabId = ''"),
            ("b.webView.loading = true", "b.webView.loading = false"),
            ("b.homeShown = true", "b.homeShown = false"),
        ]:
            with self.subTest(positive=positive):
                self.js("b.webView.lifecycleState = frozen")
                self.js(positive)
                self.check("b.webView.lifecycleState === active && !b.maySleep && !b.scheduled")
                self.check("a.webView.lifecycleState === frozen")
                self.js(clear)
                self.check("!b.maySleep && !b.requiresActive && !b.scheduled")
        self.js("b.webView.lifecycleState = discarded; addDownload(b)")
        self.check("b.webView.lifecycleState === discarded")
        self.js("requests[0].cancel()")
        self.check("!b.maySleep && a.maySleep")

    def test_private_profile_outlives_closed_owner(self):
        self.js("closePrivateOwner()")
        self.assertTrue(wait_until(lambda: self.js("!otherProfile && !requests[0].view"), 2))
        self.check("!!retainedProfile")
        self.js("priv = addSurface('priv', 'one', 'main', true)")
        self.check("priv.maySleep && priv.webView.lifecycleState === frozen")
        self.check("!downloads.hasActiveForView(profileKey(priv.tabState), null)")
        self.js("delete tabViews.priv; priv.destroy(); cleanPrivateProfiles()")
        self.check("!!retainedProfile && downloads.entries.length === 1")
        self.js("requests[0].isFinished = true; Qt.callLater(cleanPrivateProfiles)")
        self.assertTrue(wait_until(lambda: self.js("!retainedProfile"), 2))
        self.check("downloads.entries.length === 0")

    def test_deep_sleep_guard_and_current_facts(self):
        self.js("deepSleep = false; resetCalls(); countPinnedReads()")
        self.js("state = {active_id: 'changed'}; a.webView.url = 'https://example.test/new'; a.authRequest = ({})")
        self.check("!a.mayDeepSleep && policyCalls() === 0 && pinnedReads() === 0")
        self.js("deepSleep = true")
        self.check("!a.mayDeepSleep && b.mayDeepSleep && policyCalls() > 0 && pinnedReads() > 0")
        self.js("a.authRequest = null")
        self.check("a.mayDeepSleep")
        self.js("a.tabState = Object.assign({}, a.tabState, {pinned: true})")
        self.check("!a.mayDeepSleep")
        self.js("deepSleep = false; resetCalls(); a.tabState = Object.assign({}, a.tabState, {pinned: false})")
        self.check("!a.mayDeepSleep && policyCalls() === 0 && pinnedReads() === 0")
        self.js("smartSleep = false")
        self.check("a.webView.lifecycleState === active && !a.maySleep")

    def test_discard_rechecks_authentication_after_detach(self):
        self.js("a.authenticateOnDetach = true")
        self.check("a.mayDeepSleep && !a.discardForMemory()")
        self.check("a.channelReattached && a.webView.lifecycleState === frozen && a.permissionEpoch === 0")
        self.js("a.authRequest = null; a.authenticateOnDetach = false")
        self.check("a.discardForMemory() && a.webView.lifecycleState === discarded && a.permissionEpoch === 1")


class Attachment(http.server.BaseHTTPRequestHandler):
    payload = b"Oriel native download fixture\n"

    def do_GET(self):
        if self.path != "/attachment":
            self.send_error(404)
            return
        self.send_response(200)
        self.send_header("Content-Type", "application/octet-stream")
        self.send_header("Content-Disposition", 'attachment; filename="fixture.txt"')
        self.send_header("Content-Length", str(len(self.payload)))
        self.end_headers()
        self.wfile.write(self.payload)

    def log_message(self, fmt, *args):
        pass


class NativeDownloadTest(unittest.TestCase):
    def test_native_origin_accept_and_finish(self):
        fixture = """
import QtQuick
import QtWebEngine
import "../qml" as Oriel
Window {
    id: root
    width: 240; height: 160; visible: true
    property string directory
    property bool matched: false
    property bool completed: false
    readonly property int activeDownloads: downloads.activeCount()
    function toast(message) {}
    function navigate(url) { page.url = url }
    Oriel.DownloadsModel { id: downloads; app: root }
    WebEngineProfile {
        id: privateProfile
        offTheRecord: true
        onDownloadRequested: function(request) {
            request.downloadDirectory = root.directory
            downloads.accept(request, "one", "one:main:private", true)
            root.matched = request.view === page && downloads.hasActiveForView("one:main:private", page)
        }
        onDownloadFinished: function(request) {
            root.completed = request.state === WebEngineDownloadRequest.DownloadCompleted
        }
    }
    WebEngineView { id: page; anchors.fill: parent; profile: privateProfile }
}
"""
        with http.server.ThreadingHTTPServer(("127.0.0.1", 0), Attachment) as server, tempfile.TemporaryDirectory() as directory:
            threading.Thread(target=server.serve_forever, daemon=True).start()
            try:
                engine = QQmlApplicationEngine()
                engine.loadData(fixture.encode(), QUrl.fromLocalFile(str(SCRIPTS / "NativeDownload.qml")))
                self.assertTrue(engine.rootObjects())
                window = engine.rootObjects()[0]
                window.setProperty("directory", directory)
                window.navigate(f"http://127.0.0.1:{server.server_port}/attachment")
                completed = wait_until(lambda: window.property("completed"), 15)
                self.assertTrue(window.property("matched"), "Native request did not retain the originating WebEngineView")
                self.assertTrue(completed, "Accepted native download did not complete")
                self.assertEqual(window.property("activeDownloads"), 0)
                self.assertEqual((Path(directory) / "fixture.txt").read_bytes(), Attachment.payload)
            finally:
                server.shutdown()


if __name__ == "__main__":
    QtWebEngineQuick.initialize()
    app = QGuiApplication([])
    unittest.main()
