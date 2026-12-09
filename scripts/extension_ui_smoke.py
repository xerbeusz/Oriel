"""Native profile/popup/toolbar lifecycle tests on stock Qt 6.12.1.

BrowserProfile, ExtensionsPopup and BrowserToolbar are production QML. Only the
application host, permission interceptor and ExtensionBrowser bridge are mocks.
An ephemeral, unchanged MV3 page exercises a real WebEngineView/profile. This
suite does not claim that the patched native action/tabs/storage APIs passed.
"""

import json
import os
from pathlib import Path
import tempfile
import time
import unittest

from PySide6.QtCore import QCoreApplication, QEvent, QObject, Property, Qt, QUrl, Signal, Slot
from PySide6.QtGui import QGuiApplication
from PySide6.QtQml import QQmlApplicationEngine, qmlRegisterSingletonType, qmlRegisterType
from PySide6.QtQuick import QQuickItem
from PySide6.QtTest import QTest
from PySide6.QtWebEngineCore import QWebEngineExtensionInfo
from PySide6.QtWebEngineQuick import QQuickWebEngineProfile, QtWebEngineQuick
import shiboken6

ROOT = Path(__file__).resolve().parents[1]
FIXTURE_ID = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"


class ExtensionBridge(QObject):
    entriesChanged = Signal()
    busyChanged = Signal()
    statusChanged = Signal()
    actionChanged = Signal(str, int)
    installed = Signal(str)
    popupRequested = Signal(str, int, QUrl)

    def __init__(self, parent=None):
        super().__init__(parent)
        self.attached = []
        self.enabled_calls = []
        self.file_calls = []
        self.rows = [{"id": FIXTURE_ID, "name": "Synthetic extension", "enabled": False}]

    available = Property(bool, lambda self: True, constant=True)
    entries = Property("QVariantList", lambda self: self.rows, notify=entriesChanged)
    busy = Property(bool, lambda self: False, notify=busyChanged)
    status = Property(str, lambda self: "", notify=statusChanged)

    @Slot(QObject, QObject)
    def attach(self, profile, host):
        self.attached.append((profile, host))

    @Slot(str, result="QVariantMap")
    def details(self, identifier):
        return {"id": identifier, "name": "Synthetic extension", "permissions": ["storage"],
                "hosts": ["https://content.example.test/*"]}

    @Slot(str, bool)
    def setEnabled(self, identifier, enabled):
        self.enabled_calls.append((identifier, enabled))

    @Slot(QUrl)
    def installFile(self, url):
        self.file_calls.append(url.toString())

    @Slot(str)
    def installFromStore(self, _):
        pass

    @Slot(str)
    def uninstall(self, _):
        pass

    @Slot(str, int)
    def trigger(self, identifier, tab):
        self.popupRequested.emit(identifier, tab, QUrl(f"chrome-extension://{identifier}/page.html"))

    @Slot(str, int, result="QVariantMap")
    def action(self, identifier, tab):
        return {"title": "Fixture", "enabled": True, "badgeText": "", "iconUrl": ""}

    @Slot(int)
    def windowFocusChanged(self, _):
        pass


class PrivacyBridge(QObject):
    @Slot(QObject)
    def attach(self, _):
        pass


HARNESS = r'''
import QtQuick
import QtQuick.Controls
import QtWebEngine
import "../qml" as Oriel
ApplicationWindow {
    id: harness
    width: 1100; height: 720; visible: true
    Oriel.Theme { id: palette; motionEnabled: false }
    QtObject {
        id: fixture
        objectName: "extensionApp"
        property var theme: palette
        property var state: ({active_profile: "profile-1", active_id: "tab-1", route: "browser",
            mode: "single", split_ratio: 0.5, tabs: [activeTab]})
        property var activeTab: ({id: "tab-1", profile_id: "profile-1", container_id: "default",
            private: false, pinned: false, muted: false, loading: false, title: "Fixture", url: "about:blank"})
        property var activeSurface: surface
        property var activeWebView: null
        property var tabViews: ({"tab-1": surface})
        property var extensionProfile: normal
        property bool active: true
        property int visibility: Window.Windowed
        property real x: 0
        property real y: 0
        property real width: harness.width
        property real height: harness.height
        property real uiScale: 1
        property bool pageFullscreen: false
        property bool pageZoomAvailable: false
        property int pageZoomPercent: 100
        property bool pipPending: false
        property string pipTabId: ""
        property bool sidebarCollapsedByChoice: false
        property var notifications: notifications
        property var downloads: ({visibleEntries: function(){return []},accept:function(){}})
        property var dialogs: ({})
        property var translation: ({})
        function act(action, data) { return true }
        function actWithSound(action, data) { return true }
        function isBookmarked(url) { return false }
        function isHome(url) { return false }
        function addressText() { return "about:blank" }
        function connectionDescription() { return "Local fixture" }
        function localSuggestions(value) { return [] }
        function notificationContext() { return state.active_profile }
        function cleanPrivateProfiles() {}
        function focusPage() {}
        function focusAddress() {}
    }
    QtObject {
        id: surface
        property string tabId: "tab-1"
        property int extensionTabId: 11
        property var tabState: fixture.activeTab
        property var webView: null
        property var passwordOffer: null
        property bool readerActive: false
    }
    Oriel.NotificationStore { id: notifications; contextKey: fixture.state.active_profile }
    Oriel.BrowserProfile {
        id: normal; objectName: "profileNormal"; app: fixture
        storageName: "oriel-fixture-" + fixtureToken + "-default"
        orielProfileId: "profile-1"; orielProfileKey: "profile-1:default:normal"
        containerId: "default"; orielPrivate: false
    }
    Oriel.BrowserProfile {
        id: other; objectName: "profileOther"; app: fixture
        storageName: "oriel-fixture-" + fixtureToken + "-other"
        orielProfileId: "profile-2"; orielProfileKey: "profile-2:default:normal"
        containerId: "default"; orielPrivate: false
    }
    Component {
        id: privateFactory
        Oriel.BrowserProfile {
            objectName: "profilePrivate"; app: fixture; storageName: ""
            orielProfileId: "profile-1"; orielProfileKey: "profile-1:default:private"
            containerId: "default"; orielPrivate: true
        }
    }
    property var privateHandle: null
    Component.onCompleted: privateHandle = privateFactory.createObject(harness)
    function destroyPrivate() { privateHandle.destroy(); privateHandle = null }
    function switchOwner() {
        fixture.extensionProfile = other
        fixture.state = Object.assign({}, fixture.state, {active_profile: "profile-2"})
    }
    function switchTab() { surface.extensionTabId = 12 }
    Oriel.BrowserToolbar { id: toolbar; app: fixture; width: harness.width; height: 48 }
}
'''


def descendants(item):
    yield item
    for child in item.childItems():
        yield from descendants(child)


class ExtensionUiTests(unittest.TestCase):
    counter = 0

    @classmethod
    def setUpClass(cls):
        assert not os.environ.get("QTWEBENGINE_DISABLE_SANDBOX")
        flags = os.environ.get("QTWEBENGINE_CHROMIUM_FLAGS", "")
        assert not any(flag in flags for flag in ("no-sandbox", "ignore-certificate"))
        cls.temporary = tempfile.TemporaryDirectory(prefix="oriel-extension-ui-")
        os.environ["XDG_DATA_HOME"] = cls.temporary.name + "/data"
        os.environ["XDG_CACHE_HOME"] = cls.temporary.name + "/cache"
        QtWebEngineQuick.initialize()
        cls.app = QGuiApplication.instance() or QGuiApplication([])
        qmlRegisterType(ExtensionBridge, "Oriel.Extensions", 1, 0, "ExtensionBrowser")
        qmlRegisterSingletonType(PrivacyBridge, "Oriel.Privacy", 1, 0, "PrivacyShield",
                                 lambda engine: PrivacyBridge(engine))

    @classmethod
    def tearDownClass(cls):
        cls.temporary.cleanup()

    def setUp(self):
        type(self).counter += 1
        self.engine = QQmlApplicationEngine()
        self.warnings = []
        self.engine.warnings.connect(lambda warnings: self.warnings.extend(str(w) for w in warnings))
        self.engine.rootContext().setContextProperty("fixtureToken", str(self.counter))
        self.engine.loadData(HARNESS.encode(), QUrl.fromLocalFile(str(ROOT / "scripts/extension_ui_smoke.qml")))
        self.assertTrue(self.engine.rootObjects(), "Production extension/profile QML failed to load")
        self.window = self.engine.rootObjects()[0]
        self.panel = self.find("orielExtensionsMenu")
        self.normal = self.find("profileNormal")
        self.other = self.find("profileOther")
        self.bridge = self.normal.property("extensions")
        self.app.processEvents()

    def tearDown(self):
        if hasattr(self, "window"):
            self.panel.closeAll()
            self.window.close()
        self.engine.deleteLater()
        QCoreApplication.sendPostedEvents(None, QEvent.DeferredDelete)
        self.app.processEvents()
        self.assertFalse(self.warnings, "\n".join(self.warnings))

    def find(self, name):
        result = self.window.findChild(QObject, name)
        self.assertIsNotNone(result, name)
        return result

    def wait(self, predicate, seconds=5):
        deadline = time.monotonic() + seconds
        while not predicate() and time.monotonic() < deadline:
            QTest.qWait(20)
        self.assertTrue(predicate())

    def test_profile_identity_private_and_destruction(self):
        normal = self.normal.property("profile")
        other = self.other.property("profile")
        private_handle = self.window.property("privateHandle")
        private = private_handle.property("profile")
        self.assertEqual(normal.storageName(), f"oriel-fixture-{self.counter}-default")
        self.assertFalse(normal.isOffTheRecord())
        self.assertNotEqual(normal.persistentStoragePath(), other.persistentStoragePath())
        self.assertTrue(private.isOffTheRecord())
        self.assertEqual(private.storageName(), "")
        self.assertEqual(private.persistentCookiesPolicy(), QQuickWebEngineProfile.NoPersistentCookies)
        self.assertEqual(private.httpCacheType(), QQuickWebEngineProfile.MemoryHttpCache)
        self.assertIsNone(private_handle.property("extensions"))
        self.assertEqual(len(self.bridge.attached), 1)
        self.assertIs(self.bridge.attached[0][0], normal)
        self.find("extensionApp").setProperty("extensionProfile", private_handle)
        self.assertFalse(self.panel.property("supported"))
        self.assertIsNone(self.panel.property("manager"))
        self.window.destroyPrivate()
        QCoreApplication.sendPostedEvents(None, QEvent.DeferredDelete)
        self.app.processEvents()
        self.assertFalse(shiboken6.isValid(private))

    def test_toolbar_approval_and_file_profile_capture(self):
        button = self.find("orielExtensionsButton")
        button.clicked.emit()
        self.app.processEvents()
        self.assertTrue(self.panel.property("visible"))
        self.panel.review(FIXTURE_ID)
        self.app.processEvents()
        body = self.panel.property("contentItem")
        texts = [item.property("text") for item in descendants(body)]
        self.assertIn("storage\nhttps://content.example.test/*", texts)
        enable = next(item for item in descendants(body) if item.property("text") == "Włącz")
        enable.forceActiveFocus()
        QTest.keyClick(self.window, Qt.Key_Space)
        self.assertEqual(self.bridge.enabled_calls, [(FIXTURE_ID, True)])
        dialog = self.find("orielExtensionPackageDialog")
        dialog.setProperty("owner", self.normal)
        package_url = QUrl.fromLocalFile(str(ROOT / "engine/verification/fixtures/valid.crx"))
        dialog.setProperty("selectedFile", package_url)
        dialog.accepted.emit()
        self.assertEqual(self.bridge.file_calls, [package_url.toString()])
        self.bridge.file_calls.clear()
        self.panel.review(FIXTURE_ID)
        enable.pressed.emit()
        dialog.setProperty("owner", self.normal)
        self.window.switchOwner()
        dialog.accepted.emit()
        enable.clicked.emit()
        self.app.processEvents()
        self.assertFalse(self.bridge.file_calls)
        self.assertFalse(self.other.property("extensions").file_calls)
        self.assertEqual(len(self.bridge.enabled_calls), 1)
        self.assertFalse(self.other.property("extensions").enabled_calls)
        self.assertFalse(self.panel.property("visible"))

    def test_real_extension_popup_scoped_and_released(self):
        directory = Path(self.temporary.name) / f"extension-{self.counter}"
        directory.mkdir()
        (directory / "manifest.json").write_text(json.dumps({
            "manifest_version": 3, "name": "Ephemeral UI fixture", "version": "0.0.1",
            "action": {"default_popup": "page.html"}}))
        (directory / "page.html").write_text("<!doctype html><title>Native fixture popup</title><p>Local only</p>")
        profile = self.normal.property("profile")
        native_manager = profile.extensionManager()
        loaded = []
        native_manager.loadFinished.connect(lambda info: loaded.append(info))
        native_manager.loadExtension(str(directory))
        self.wait(lambda: bool(loaded))
        self.assertEqual(loaded[0].error(), "")
        native_manager.setExtensionEnabled(loaded[0], True)
        identifier = loaded[0].id()
        self.bridge.trigger(identifier, 11)
        popup = self.find("orielExtensionActionPopup")
        loader = self.find("orielExtensionActionLoader")
        self.wait(lambda: loader.property("item") is not None)
        view = loader.property("item")
        self.wait(lambda: view.property("title") == "Native fixture popup")
        self.assertTrue(popup.property("visible"))
        self.assertIs(view.property("profile"), profile)
        self.engine.globalObject().setProperty("fixturePopup", self.engine.newQObject(view))
        self.assertEqual(self.engine.evaluate("fixturePopup.userScripts.collection.length").toInt(), 0)
        self.engine.globalObject().deleteProperty("fixturePopup")
        self.window.switchTab()
        self.wait(lambda: loader.property("item") is None)
        QCoreApplication.sendPostedEvents(None, QEvent.DeferredDelete)
        self.assertFalse(shiboken6.isValid(view))
        self.bridge.popupRequested.emit(identifier, 11, QUrl(f"chrome-extension://{identifier}/page.html"))
        self.app.processEvents()
        self.assertIsNone(loader.property("item"))
        self.bridge.trigger(identifier, 12)
        self.wait(lambda: loader.property("item") is not None)
        second_view = loader.property("item")
        profile_changes = []
        second_view.profileChanged.connect(lambda: profile_changes.append(True))
        self.window.switchOwner()
        self.assertIsNone(loader.property("item"))
        self.assertFalse(profile_changes, "Old extension popup changed to a different profile")
        QCoreApplication.sendPostedEvents(None, QEvent.DeferredDelete)
        self.assertFalse(shiboken6.isValid(second_view))


if __name__ == "__main__":
    unittest.main(verbosity=2)
