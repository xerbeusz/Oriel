"""Focus regressions with production TabSurface and BrowserToolbar.

Two real local WebEngine pages and two native Qt windows exercise hidden-page
navigation, window reactivation, editable address text and Pane View selection.
This is a Qt regression, not a macOS application-switching hardware test.
"""
import os
from pathlib import Path
import threading
import time
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

from PySide6.QtCore import QCoreApplication, QEvent, QObject, QPointF, QUrl, Qt
from PySide6.QtGui import QGuiApplication
from PySide6.QtQml import QQmlApplicationEngine, QQmlExpression, qmlContext
from PySide6.QtQuick import QQuickItem
from PySide6.QtTest import QTest
from PySide6.QtWebEngineQuick import QtWebEngineQuick

ROOT = Path(__file__).resolve().parents[1]
HARNESS = r'''
import QtQuick
import QtQuick.Controls
import QtWebEngine
import "../qml" as Oriel
ApplicationWindow {
    id: harness; width: 1100; height: 700; visible: true
    property bool panes: false
    property string pageFocus: ""
    property alias selectedId: fixture.selectedId
    property alias activationCount: fixture.activationCount
    property alias surfaceA: a
    property alias surfaceB: b
    property alias toolbar: toolbar
    property alias external: external
    Oriel.Theme { id: palette; motionEnabled: false }
    WebEngineProfile { id: ephemeral; offTheRecord: true }
    QtObject { id: stockExtensions; readonly property bool available: false }
    Window { id: external; objectName: "otherWindow"; transientParent: null; width: 200; height: 100; visible: true }
    QtObject {
        id: fixture
        property var theme: palette
        property string selectedId: "a"
        property int activationCount: 0
        property var state: ({active_id: selectedId, active_profile: "profile", active_space: "space",
            route: "browser", mode: harness.panes ? "split" : "single", bookmarks: [], settings: {}, tabs: [a.tabState, b.tabState]})
        property var activeTab: selectedId === "a" ? a.tabState : b.tabState
        property var activeSurface: selectedId === "a" ? a : b
        property var activeWebView: activeSurface.webView
        property var presentedPaneIds: harness.panes ? ["a", "b"] : [selectedId]
        property var tabViews: ({a: a, b: b})
        property var extensionProfile: ({extensions: stockExtensions})
        property bool active: harness.active
        property real uiScale: 1
        property real width: harness.width
        property real height: harness.height
        property bool pageFullscreen: false
        property bool pageZoomAvailable: false
        property int pageZoomPercent: 100
        property bool pipPending: false
        property string pipTabId: ""
        property string pipPendingTabId: ""
        property string fullscreenTabId: ""
        property bool sidebarCollapsedByChoice: false
        property bool smartSleep: false
        property bool deepSleep: false
        property bool limitFingerprint: true
        property bool blockTrackers: true
        property bool siteMediaSaver: false
        property bool autoFillEnabled: false
        property bool offerPasswordsEnabled: false
        property bool passwordNotificationsEnabled: true
        property var vaultStatus: ({})
        property var notifications: notices
        property var downloads: ({visibleEntries: function(){return []}, hasActiveForView: function(){return false}})
        property var dialogs: ({})
        property var translation: ({busy: false, hasJobForView: function(){return false}})
        function act(action, data) { if (action === "activate") { ++activationCount; selectedId = data.id } }
        function actWithSound(action, data) { act(action, data) }
        function updatePage(data) {}
        function isBookmarked(url) { return false }
        function isHome(url) { return false }
        function addressText() { return activeTab.url }
        function connectionDescription() { return "Local fixture" }
        function localSuggestions(value) { return [] }
        function notificationContext() { return "profile" }
        function notificationContextForView(view) { return "profile" }
        function originForUrl(url) { return "" }
        function profileFor(tab) { return ephemeral }
        function profileKey(tab) { return "profile:default:normal" }
        function toast(message) {}
        function focusPage() { if (activeWebView) activeWebView.forceActiveFocus() }
        function focusAddress() { toolbar.focusAddress() }
    }
    Oriel.NotificationStore { id: notices; contextKey: "profile" }
    Oriel.BrowserToolbar { id: toolbar; app: fixture; width: harness.width; height: 48 }
    Oriel.TabSurface {
        id: a; app: fixture; tabId: "a"; selected: fixture.selectedId === tabId
        tabState: ({id: tabId, profile_id: "profile", container_id: "default", private: false, title: "A", url: fixtureOrigin + "/a", navigation_seq: 1})
        x: 0; y: 60; width: harness.panes ? 540 : harness.width; height: 630
        visible: fixture.presentedPaneIds.indexOf(tabId) >= 0; inPane: harness.panes
    }
    Oriel.TabSurface {
        id: b; app: fixture; tabId: "b"; selected: fixture.selectedId === tabId
        tabState: ({id: tabId, profile_id: "profile", container_id: "default", private: false, title: "B", url: fixtureOrigin + "/b", navigation_seq: 1})
        x: harness.panes ? 560 : 0; y: 60; width: harness.panes ? 540 : harness.width; height: 630
        visible: fixture.presentedPaneIds.indexOf(tabId) >= 0; inPane: harness.panes
    }
}
'''


class Page(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        body = b'<!doctype html><title>Local page</title><input id="field" value="page input"><p>Focus fixture</p>'
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


class FocusTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        assert not os.environ.get("QTWEBENGINE_DISABLE_SANDBOX")
        assert "no-sandbox" not in os.environ.get("QTWEBENGINE_CHROMIUM_FLAGS", "")
        QtWebEngineQuick.initialize()
        cls.app = QGuiApplication.instance() or QGuiApplication([])
        cls.server = ThreadingHTTPServer(("127.0.0.1", 0), Page)
        cls.thread = threading.Thread(target=cls.server.serve_forever, daemon=True)
        cls.thread.start()
        cls.origin = "http://127.0.0.1:" + str(cls.server.server_port)

    @classmethod
    def tearDownClass(cls):
        cls.server.shutdown()
        cls.server.server_close()
        cls.thread.join()

    def js(self, source):
        expression = QQmlExpression(qmlContext(self.window), self.window, source)
        value, _ = expression.evaluate()
        self.assertFalse(expression.hasError(), expression.error().toString())
        return value

    def wait(self, predicate, timeout=10000):
        deadline = time.monotonic() + timeout / 1000
        while time.monotonic() < deadline:
            if predicate():
                return
            QTest.qWait(20)
        self.assertTrue(predicate(), "Qt focus/navigation did not settle")

    def setUp(self):
        self.engine = QQmlApplicationEngine()
        self.engine.rootContext().setContextProperty("fixtureOrigin", self.origin)
        self.engine.loadData(HARNESS.encode(), QUrl.fromLocalFile(str(ROOT / "scripts/focus_test.qml")))
        self.assertTrue(self.engine.rootObjects(), "Production QML failed to load")
        self.window = self.engine.rootObjects()[0]
        self.window.requestActivate()
        self.wait(lambda: self.window.isActive())
        self.wait(lambda: self.js("surfaceA.webView && !surfaceA.webView.loading"))
        self.js("selectedId = 'b'; surfaceB.ensureLoaded(false)")
        self.wait(lambda: self.js("surfaceB.webView && !surfaceB.webView.loading"))
        self.js("selectedId = 'a'")
        self.field = self.window.findChild(QObject, "orielAddressInput")

    def tearDown(self):
        self.js("external.close()")
        self.window.close()
        self.engine.deleteLater()
        QCoreApplication.sendPostedEvents(None, QEvent.DeferredDelete)
        self.app.processEvents()

    def click(self, item, point=None):
        QTest.qWait(30) # Let the real layout polish before mapping the click.
        point = item.mapToScene(point or QPointF(item.width() / 2, item.height() / 2)).toPoint()
        QTest.mouseClick(self.window, Qt.LeftButton, Qt.NoModifier, point)
        self.app.processEvents()

    def test_stock_engine_browses_without_extension_entry(self):
        self.wait(lambda: self.js("surfaceA.webView.title") == "Local page")
        self.assertFalse(self.window.findChild(QObject, "orielExtensionsButton").property("visible"))
        self.assertFalse(self.window.findChild(QObject, "orielExtensionsMenu").property("visible"))
        self.assertFalse(self.window.findChild(QObject, "orielMindcapInstall").property("visible"))
        self.js("toolbar.focusAddress()")
        QTest.keyClick(self.window, Qt.Key_X)
        self.assertEqual(self.field.property("text"), "x")

    def test_hidden_navigation_keeps_tab_and_address_focus(self):
        self.js("selectedId = 'b'; toolbar.focusAddress()")
        self.assertTrue(self.field.property("activeFocus"))
        self.js("surfaceA.webView.url = fixtureOrigin + '/background'")
        self.wait(lambda: self.js("!surfaceA.webView.loading"))
        self.assertEqual(self.window.property("selectedId"), "b")
        self.assertTrue(self.field.property("activeFocus"))
        QTest.keyClick(self.window, Qt.Key_X)
        self.assertEqual(self.field.property("text"), "x")

    def test_window_reactivation_does_not_select_hidden_tab(self):
        self.js("surfaceA.webView.forceActiveFocus(); external.requestActivate()")
        self.wait(lambda: not self.window.isActive())
        self.js("selectedId = 'b'; surfaceA.webView.forceActiveFocus()")
        self.window.requestActivate()
        self.wait(lambda: self.window.isActive())
        self.assertEqual(self.window.property("selectedId"), "b")
        self.click(self.field)
        QTest.keyClick(self.window, Qt.Key_X)
        self.assertEqual(self.field.property("text"), "x")
        self.assertEqual(self.window.property("selectedId"), "b")

    def test_address_draft_survives_window_switch(self):
        self.js("toolbar.focusAddress()")
        QTest.keyClick(self.window, Qt.Key_X)
        self.assertEqual(self.field.property("text"), "x")
        self.js("external.requestActivate()")
        self.wait(lambda: not self.window.isActive())
        self.assertEqual(self.field.property("text"), "x")
        self.window.requestActivate()
        self.wait(lambda: self.window.isActive())
        QTest.keyClick(self.window, Qt.Key_Y)
        self.assertEqual(self.field.property("text"), "xy")

    def test_clicking_visible_pane_still_selects_it(self):
        self.js("panes = true; toolbar.focusAddress()")
        view = self.js("surfaceB.webView")
        self.click(view)
        self.wait(lambda: self.window.property("selectedId") == "b")
        self.assertTrue(self.js("surfaceB.webView.activeFocus"))
        self.js("toolbar.focusAddress()")
        pane = self.js("surfaceA")
        fields = pane.findChildren(QObject)
        address = next(item for item in fields if item.property("placeholderText") == "Wpisz adres")
        self.click(address)
        self.assertEqual(self.window.property("selectedId"), "a")
        self.js("surfaceA.webView.forceActiveFocus(); external.requestActivate()")
        self.wait(lambda: not self.window.isActive())
        self.js("selectedId = 'b'; surfaceA.webView.forceActiveFocus()")
        self.window.requestActivate()
        self.wait(lambda: self.window.isActive())
        self.assertEqual(self.window.property("selectedId"), "b")
        self.click(self.js("surfaceA.webView"), QPointF(40, 18))
        self.assertEqual(self.window.property("selectedId"), "a")
        self.js("surfaceA.webView.runJavaScript('document.activeElement.id', function(id) { harness.pageFocus = id })")
        self.wait(lambda: self.window.property("pageFocus") == "field")


if __name__ == "__main__":
    unittest.main()
