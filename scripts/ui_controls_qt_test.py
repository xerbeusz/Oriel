"""Native Qt regressions for download bindings and shared button states.

Run with PySide6/Qt WebEngine 6.12.1. On a headless host use
QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software.
Production QML is loaded unchanged; only the download request and app are fixtures.
"""

import unittest
from pathlib import Path

from PySide6.QtCore import QLocale, QObject, QPoint, QUrl
from PySide6.QtGui import QColor, QGuiApplication
from PySide6.QtQml import QQmlApplicationEngine
from PySide6.QtQuick import QQuickItem
from PySide6.QtTest import QTest
from PySide6.QtWebEngineQuick import QtWebEngineQuick

ROOT = Path(__file__).resolve().parents[1]
HARNESS = """
import QtQuick
import QtQuick.Controls
import QtWebEngine
import "../qml" as Oriel

ApplicationWindow {
    id: harness
    width: 1000
    height: 700
    visible: true
    readonly property color expectedChromeHover: palette.accentSurface(iconControl.orielHoverBase, 0.18)
    readonly property color expectedChromePressed: palette.accentSurface(iconControl.orielHoverBase, 0.30)
    readonly property color expectedChromeDisabled: palette.mixColor(iconControl.orielHoverBase, iconControl.orielIdleTint, 0.62)
    readonly property color expectedChromePressedTint: palette.readableOn(iconControl.orielIdleTint, expectedChromePressed)
    function openPopup() { popupView.open() }
    function markComplete() {
        downloadRequest.state = WebEngineDownloadRequest.DownloadCompleted
        downloadRequest.isFinished = true
    }
    Oriel.Theme { id: palette; objectName: "theme"; motionEnabled: false }
    QtObject {
        id: downloadRequest
        objectName: "request"
        property string downloadFileName: "fixture.txt"
        property string downloadDirectory: "/tmp"
        property int receivedBytes: 512
        property int totalBytes: -1
        property int state: WebEngineDownloadRequest.DownloadInProgress
        property bool isFinished: false
        property bool isPaused: false
        property string interruptReasonString: ""
        property int pauseCount: 0
        property int resumeCount: 0
        function accept() {}
        function pause() { pauseCount++; isPaused = true }
        function resume() { resumeCount++; isPaused = false }
    }
    QtObject {
        id: fixtureApp
        property var theme: palette
        property var downloads: downloadManager
        property var state: ({active_profile: "profile"})
        property var activeTab: ({private: false})
        property real uiScale: 1
        property real width: harness.width
        property real height: harness.height
        function toast(message) {}
    }
    Oriel.DownloadsModel {
        id: downloadManager
        app: fixtureApp
        Component.onCompleted: accept(downloadRequest, "profile", "profile-key", false)
    }
    Oriel.DownloadsPage {
        id: pageView
        objectName: "downloadsPage"
        app: fixtureApp
        width: 550
        height: 600
    }
    Oriel.DownloadsPopup { id: popupView; objectName: "downloadsPopup"; app: fixtureApp; parent: harness.contentItem }
    Oriel.IconButton { id: iconControl; objectName: "icon"; motionTheme: palette; x: 800; y: 450 }
    Oriel.OrielAction { id: actionControl; objectName: "action"; motionTheme: palette; x: 800; y: 520; text: "Fixture" }
}
"""


def descendants(item):
    yield item
    for child in item.childItems():
        yield from descendants(child)


class ControlsTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        QLocale.setDefault(QLocale("en_US"))
        QtWebEngineQuick.initialize()
        cls.app = QGuiApplication.instance() or QGuiApplication([])

    def setUp(self):
        self.engine = QQmlApplicationEngine()
        self.engine.loadData(
            HARNESS.encode(), QUrl.fromLocalFile(str(ROOT / "scripts/ui_controls_qt_test.qml"))
        )
        self.assertTrue(self.engine.rootObjects(), "Production QML failed to load")
        self.window = self.engine.rootObjects()[0]
        self.request = self.window.findChild(QObject, "request")
        self.theme = self.window.findChild(QObject, "theme")
        self.window.openPopup()
        self.app.processEvents()

    def tearDown(self):
        self.window.close()
        self.engine.deleteLater()
        self.app.processEvents()

    def assert_summaries(self, expected):
        page = self.window.findChild(QObject, "downloadsPage")
        popup = self.window.findChild(QObject, "downloadsPopup").property("contentItem")
        self.app.processEvents()
        for item in (page, popup):
            summaries = [
                child.property("text")
                for child in descendants(item)
                if isinstance(child.property("text"), str) and " · " in child.property("text")
            ]
            self.assertEqual(summaries, [expected])

    def click_download_action(self, label, view="downloadsPopup"):
        item = self.window.findChild(QObject, view)
        if view == "downloadsPopup":
            item = item.property("contentItem")
        buttons = [child for child in descendants(item) if child.property("label") == label]
        self.assertEqual(len(buttons), 1)
        buttons[0].clicked.emit()
        self.app.processEvents()

    def test_download_progress_and_state_bindings(self):
        self.assert_summaries("Pobieranie · 512 B")
        self.request.setProperty("receivedBytes", 1024)
        self.request.setProperty("totalBytes", 2048)
        self.assert_summaries("Pobieranie · 1.0 KB / 2.0 KB")
        self.request.setProperty("isPaused", True)
        self.assert_summaries("Wstrzymano · 1.0 KB / 2.0 KB")
        self.request.setProperty("isPaused", False)
        self.request.setProperty("receivedBytes", 2048)
        self.window.markComplete()
        self.assert_summaries("Zakończono · 2.0 KB / 2.0 KB")

    def test_pause_resume_and_finished_requests(self):
        self.click_download_action("Wstrzymaj")
        self.assertEqual(self.request.property("pauseCount"), 1)
        self.assert_summaries("Wstrzymano · 512 B")
        self.click_download_action("Wznów")
        self.assertEqual(self.request.property("resumeCount"), 1)
        self.assert_summaries("Pobieranie · 512 B")
        self.click_download_action("Wstrzymaj pobieranie", "downloadsPage")
        self.assertEqual(self.request.property("pauseCount"), 2)
        self.assert_summaries("Wstrzymano · 512 B")
        self.click_download_action("Wznów pobieranie", "downloadsPage")
        self.assertEqual(self.request.property("resumeCount"), 2)
        self.window.markComplete()
        # A stale signal must not act on a request that has just finished.
        self.click_download_action("Wstrzymaj")
        self.click_download_action("Wstrzymaj pobieranie", "downloadsPage")
        self.assertEqual(self.request.property("pauseCount"), 2)

    def test_icon_state_precedence_and_theme_updates(self):
        icon = self.window.findChild(QObject, "icon")
        glyph = icon.property("contentItem")
        self.assertEqual(icon.property("orielHighlightBackground"), self.theme.property("listHover"))
        icon.setProperty("selected", True)
        self.assertEqual(icon.property("orielHighlightBackground"), self.theme.property("listPressed"))
        icon.setProperty("dark", True)
        self.assertEqual(icon.property("orielHighlightBackground"), QColor("#505a51"))
        self.assertEqual(glyph.property("tint"), self.theme.property("sidebarText"))
        self.theme.setProperty("darkMode", True)
        self.assertEqual(icon.property("orielHighlightBackground"), QColor("#484848"))
        icon.setProperty("enabled", False)
        self.assertEqual(glyph.property("tint"), self.theme.property("disabled"))

    def test_icon_chrome_state_precedence(self):
        icon = self.window.findChild(QObject, "icon")
        glyph = icon.property("contentItem")
        icon.setProperty("orielUseChromeColors", True)
        self.assertEqual(icon.property("orielHighlightBackground"), self.window.property("expectedChromeHover"))
        self.assertEqual(glyph.property("tint"), self.theme.property("ink"))
        icon.setProperty("selected", True)
        self.assertEqual(icon.property("orielHighlightBackground"), self.window.property("expectedChromePressed"))
        self.assertEqual(glyph.property("tint"), self.window.property("expectedChromePressedTint"))
        icon.setProperty("enabled", False)
        icon.setProperty("dark", True)
        self.assertEqual(glyph.property("tint"), self.window.property("expectedChromeDisabled"))
        icon.setProperty("orielIdleTint", QColor("#fcfbfa"))
        self.assertEqual(glyph.property("tint"), self.window.property("expectedChromeDisabled"))
        icon.setProperty("enabled", True)
        self.assertEqual(glyph.property("tint"), self.theme.property("sidebarText"))
        icon.setProperty("dark", False)
        icon.setProperty("orielUseChromeColors", False)
        self.theme.setProperty("customShellColor", "#223344")
        self.assertTrue(icon.property("chromeHighlight"))
        self.assertEqual(icon.property("orielHighlightBackground"), self.window.property("expectedChromePressed"))
        self.assertEqual(glyph.property("tint"), self.window.property("expectedChromePressedTint"))
        icon.setProperty("orielHoverBase", QColor("#445566"))
        self.assertEqual(icon.property("orielHighlightBackground"), self.window.property("expectedChromePressed"))
        self.assertEqual(glyph.property("tint"), self.window.property("expectedChromePressedTint"))

    def test_action_state_precedence(self):
        self.window.findChild(QObject, "downloadsPopup").close()
        self.app.processEvents()
        action = self.window.findChild(QObject, "action")
        background = action.property("background")
        self.assertEqual(background.property("color"), self.theme.property("subtle"))
        action.setProperty("down", True)
        self.assertEqual(background.property("color"), self.theme.property("listPressed"))
        action.setProperty("primary", True)
        self.assertEqual(background.property("color"), self.theme.property("primaryPressed"))
        action.setProperty("enabled", False)
        self.assertEqual(background.property("color"), self.theme.property("subtle"))
        action.setProperty("down", False)
        action.setProperty("enabled", True)
        self.assertEqual(background.property("color"), self.theme.property("primary"))
        QTest.mouseMove(self.window, QPoint(810, 530))
        self.app.processEvents()
        self.assertTrue(action.property("hovered"))
        self.assertEqual(background.property("color"), self.theme.property("primaryHover"))
        action.setProperty("primary", False)
        self.assertEqual(background.property("color"), self.theme.property("listHover"))
        action.setProperty("down", True)
        self.assertEqual(background.property("color"), self.theme.property("listPressed"))
        action.setProperty("primary", True)
        self.assertEqual(background.property("color"), self.theme.property("primaryPressed"))
        action.setProperty("enabled", False)
        self.theme.setProperty("darkMode", True)
        self.assertEqual(background.property("color"), self.theme.property("subtle"))


if __name__ == "__main__":
    unittest.main()
