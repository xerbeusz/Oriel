"""Load production Settings/Studio in Qt; verify navigation and edit boundaries.

QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software python3 scripts/settings_studio_qt_test.py
Set ORIEL_UI_SCREENSHOT_DIR to capture the responsive layouts for visual review.
Only the app persistence and the unused native image API are fixtures.
"""

import os
import unittest
from pathlib import Path

from PySide6.QtCore import QObject, QPointF, Qt, QUrl, Slot
from PySide6.QtGui import QColor, QGuiApplication
from PySide6.QtQml import QQmlApplicationEngine, qmlRegisterSingletonType
from PySide6.QtQuick import QQuickItem
from PySide6.QtTest import QTest

ROOT = Path(__file__).resolve().parents[1]
HARNESS = r'''
import QtQuick
import QtQuick.Controls
import "../qml" as Oriel
ApplicationWindow {
    id: harness
    width: 1440; height: 900; visible: true
    color: theTheme.paper
    function selectSection(index) { settings.jumpTo(index) }
    function selectSurface(key) { settings.openColorEditor(key) }
    function switchProfile() { fixture.state = Object.assign({}, fixture.state, {active_profile: "profile-2"}) }
    Oriel.Theme {
        id: theTheme
        objectName: "settingsTheme"
        motionEnabled: false
        customShellColor: fixture.frameColorPreview || fixture.frameColorOverride
        orielPresetKey: fixture.orielColorPreset
        orielStudioColors: fixture.orielStudioPreview || fixture.orielStudioColors
        orielGradientAreas: fixture.orielGradientAreas
        orielTabsOverride: fixture.previewFor("tabs")
        orielActiveTabOverride: fixture.previewFor("active")
        orielToolbarOverride: fixture.previewFor("toolbar")
        orielAddressOverride: fixture.previewFor("address")
        orielHomeOverride: fixture.previewFor("home")
        orielAccentOverride: fixture.previewFor("accent")
        orielTabTextOverride: fixture.previewFor("tabText")
        orielShadeOverride: fixture.previewFor("shade")
        orielShadeEnabled: fixture.orielShadeEnabled
        orielShadeOpacity: fixture.orielShadeOpacity
    }
    QtObject {
        id: fixture
        objectName: "settingsApp"
        property var theme: theTheme
        property var state: ({active_profile: "profile-1", settings: {
            sidebar_collapsed: false, reduce_motion: false,
            search_engine: "duckduckgo", restore_session: true,
            home_page: "oriel://newtab", record_history: true, download_directory: ""
        }})
        property var dialogs: ({showSiteInfo: function(){}, clearHistory: function(){},
            chooseDownloadFolder: function(){}, createProfile: function(){}, createSpace: function(){}})
        property real width: harness.width
        property real height: harness.height
        property real uiScale: 1
        property string colorTheme: "light"
        property bool immersiveWebFullscreen: false
        property bool uiSoundsEnabled: true
        property int soundCount: 0
        property bool offerPasswordsEnabled: true
        property bool autoFillEnabled: true
        property bool blockAds: true
        property bool blockTrackers: true
        property bool limitFingerprint: true
        property bool smartSleep: true
        property bool adaptiveMemory: true
        property bool deepSleep: false
        property bool siteMediaSaver: false
        property string homeWallpaper: "follow"
        property bool nightWallpaper: false
        property string appearanceRoot: ""
        property string frameColorOverride: "#274C43"
        property string frameColorPreview: ""
        property string orielColorPreset: ""
        property string orielStudioColors: '["#173F36","#398D89","#9276BD","#E7B994"]'
        property string orielStudioPreview: ""
        property string orielGradientAreas: ""
        property string orielPreviewTarget: ""
        property string orielPreviewColor: ""
        property var overrides: ({tabs: "#C6DCD3", active: "#F9F4E7", toolbar: "#F9F4E7", address: "#E6EADD"})
        property bool orielShadeEnabled: true
        property real orielShadeOpacity: 0.60
        property int writes: 0
        function profileName() { return "Alex" }
        function spaceName() { return "Osobista" }
        function appearanceAsset(profile, kind) { return "" }
        function toast(message) {}
        function playUiSound() { if (uiSoundsEnabled) soundCount++ }
        function actWithSound(action, data) {
            const before = JSON.stringify(state)
            const result = act(action, data)
            if (JSON.stringify(state) !== before) playUiSound()
            return result
        }
        function setUiScale(scale) { uiScale = scale; writes++ }
        function act(action, data) {
            writes++
            if (action === "settings") {
                const next = Object.assign({}, state)
                next.settings = Object.assign({}, state.settings, data.patch)
                state = next
            }
            return true
        }
        function orielStudioIndex(key) { return /^studio[0-3]$/.test(key) ? Number(key.slice(6)) : -1 }
        function previewFor(key) { return orielPreviewTarget === key ? orielPreviewColor : overrides[key] || "" }
        function orielChromeOverride(key) {
            const index = orielStudioIndex(key)
            if (index >= 0) return JSON.parse(orielStudioColors)[index]
            return key === "frame" ? frameColorOverride : overrides[key] || ""
        }
        function orielSetChromeOverride(key, value) {
            writes++
            const index = orielStudioIndex(key)
            if (index >= 0) { orielSetStudioColor(index, value, false); return }
            if (key === "frame") frameColorOverride = value
            else overrides = Object.assign({}, overrides, {[key]: value})
            orielClearChromePreview()
        }
        function orielClearChromePreview() { orielPreviewTarget = ""; orielPreviewColor = "" }
        function orielSetStudioColor(index, value, preview) {
            const values = JSON.parse(orielStudioColors)
            values[index] = value
            if (preview) orielStudioPreview = JSON.stringify(values)
            else { orielStudioColors = JSON.stringify(values); orielStudioPreview = ""; writes++ }
        }
        function orielSetGradientArea(key, enabled, strength) {
            const areas = JSON.parse(JSON.stringify(theTheme.orielGradientConfig))
            if (enabled !== undefined) areas[key].enabled = enabled
            if (strength !== undefined) areas[key].strength = strength
            orielGradientAreas = JSON.stringify(areas); writes++
        }
        function orielDisableGradients() {
            const areas = JSON.parse(JSON.stringify(theTheme.orielGradientConfig))
            for (const key of theTheme.orielGradientLocations) areas[key].enabled = false
            orielGradientAreas = JSON.stringify(areas); writes++
        }
        function snapshot() {
            return JSON.stringify({state: state, overrides: overrides, frame: frameColorOverride,
                studio: orielStudioColors, preset: orielColorPreset, gradients: orielGradientAreas,
                shade: orielShadeEnabled, opacity: orielShadeOpacity, writes: writes})
        }
    }
    Oriel.SettingsPage {
        id: settings
        objectName: "settings"
        app: fixture
        anchors.fill: parent
        anchors.margins: harness.width >= 760 ? 28 : 12
    }
}
'''


class AppearanceFixture(QObject):
    @Slot(str)
    def cancel(self, token):
        pass

    @Slot(str, str, str, result=bool)
    def reset(self, root, profile, kind):
        return False


def visual_descendants(item):
    yield item
    for child in item.childItems():
        yield from visual_descendants(child)


class SettingsTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.app = QGuiApplication.instance() or QGuiApplication([])
        qmlRegisterSingletonType(
            AppearanceFixture, "Oriel.Appearance", 1, 0, "AppearanceImages", lambda engine: AppearanceFixture(engine)
        )

    def setUp(self):
        self.engine = QQmlApplicationEngine()
        self.errors = []
        self.engine.warnings.connect(lambda warnings: self.errors.extend(str(w) for w in warnings))
        self.engine.loadData(HARNESS.encode(), QUrl.fromLocalFile(str(ROOT / "scripts/settings_studio_harness.qml")))
        self.assertTrue(self.engine.rootObjects(), "Production Settings QML failed to load")
        self.window = self.engine.rootObjects()[0]
        self.page = self.window.findChild(QQuickItem, "settings")
        self.fixture = self.window.findChild(QObject, "settingsApp")
        QTest.qWait(80)

    def tearDown(self):
        self.window.close()
        self.engine.deleteLater()
        self.app.processEvents()

    def snapshot(self):
        return self.fixture.snapshot()

    def capture(self, name):
        output = os.environ.get("ORIEL_UI_SCREENSHOT_DIR")
        if output:
            Path(output).mkdir(parents=True, exist_ok=True)
            QTest.qWait(150)
            self.assertTrue(self.window.grabWindow().save(str(Path(output) / (name + ".png"))))

    def test_category_navigation_preserves_settings_and_uses_width(self):
        before = self.snapshot()
        rail = self.page.findChild(QQuickItem, "orielSettingsSections")
        workspace = self.page.findChild(QQuickItem, "orielSettingsWorkspace")
        self.assertLess(rail.x(), workspace.x())
        self.assertGreater(workspace.x(), rail.x() + rail.width())
        legal_links = self.page.findChildren(QQuickItem, "orielSettingsLegalLink")
        desktop_legal = next(link for link in legal_links if link.isVisible())
        self.assertGreater(desktop_legal.mapToItem(self.page, QPointF()).y(), self.page.height() - 70)
        navigation = next(item for item in visual_descendants(self.page) if item.objectName() == "orielSettingsNav_1")
        navigation.forceActiveFocus()
        QTest.keyClick(self.window, Qt.Key_Space)
        self.assertEqual(self.page.property("currentSection"), 1)
        self.assertTrue(navigation.property("selected"))
        for index in range(8):
            self.window.selectSection(index)
            QTest.qWait(25)
            self.assertEqual(self.page.property("currentSection"), index)
            for other in range(8):
                section = self.page.findChild(QQuickItem, "orielSettingsSection_" + str(other))
                self.assertEqual(section.isVisible(), index == other)
                if other == index:
                    self.assertGreater(section.width(), self.page.width() - 300)
            self.assertEqual(self.snapshot(), before)
        self.window.selectSection(0)
        self.capture("settings-wide")
        self.window.setWidth(1024)
        self.window.setHeight(700)
        QTest.qWait(40)
        visible_section = self.page.findChild(QQuickItem, "orielSettingsSection_0")
        groups = visible_section.findChildren(QQuickItem, "orielSettingsGroup")
        self.assertEqual(len(groups), 2)
        self.assertGreater(groups[1].x(), groups[0].x())
        self.assertGreaterEqual(min(group.width() for group in groups), 300)
        self.capture("settings-laptop")
        self.window.setWidth(700)
        self.window.setHeight(820)
        self.app.processEvents()
        self.assertTrue(any(link.isVisible() for link in legal_links))
        self.capture("settings-compact")
        self.assertFalse(self.errors, "\n".join(self.errors))

    def test_surface_selection_and_cancel_do_not_write(self):
        before = self.snapshot()
        for key in ["frame", "tabs", "active", "toolbar", "address", "home", "wallpaper", "accent", "tabText", "shade"]:
            self.window.selectSurface(key)
            self.app.processEvents()
            self.assertEqual(self.page.property("orielColorTarget"), key)
            self.assertEqual(self.snapshot(), before)
        self.window.selectSurface("frame")
        picker = self.page.property("framePalette")
        picker.beginChoice("fixture")
        picker.setProperty("hue", 0.5)
        picker.setProperty("saturation", 1)
        picker.setProperty("brightness", 1)
        picker.flushPreview()
        self.assertEqual(self.fixture.property("frameColorPreview"), "#00FFFF")
        self.assertEqual(self.snapshot(), before)
        plane = self.page.findChild(QQuickItem, "orielStudioColorPlane")
        plane.forceActiveFocus()
        QTest.keyClick(self.window, Qt.Key_Escape)
        self.assertEqual(self.fixture.property("frameColorPreview"), "")
        self.assertEqual(self.snapshot(), before)
        self.assertFalse(self.errors, "\n".join(self.errors))

    def test_studio_is_lazy_single_and_cancels_when_leaving_or_switching_profile(self):
        loader = self.page.findChild(QQuickItem, "orielSettingsStudioLoader")
        self.assertIsNone(loader.property("item"))
        before = self.snapshot()
        self.window.selectSection(1)
        QTest.qWait(30)
        self.assertIsNotNone(loader.property("item"))
        self.assertEqual(len(self.page.findChildren(QQuickItem, "orielStudioReplica")), 1)
        picker = self.page.property("framePalette")
        picker.beginChoice("fixture")
        picker.setProperty("hue", 0.5)
        picker.setProperty("saturation", 1)
        picker.setProperty("brightness", 1)
        picker.flushPreview()
        self.window.selectSection(0)
        QTest.qWait(30)
        self.assertIsNone(loader.property("item"))
        self.assertIsNone(self.page.property("framePalette"))
        self.assertEqual(len(self.page.findChildren(QQuickItem, "orielStudioReplica")), 0)
        self.assertEqual(self.fixture.property("frameColorPreview"), "")
        self.assertEqual(self.snapshot(), before)
        self.window.selectSection(1)
        QTest.qWait(30)
        picker = self.page.property("framePalette")
        picker.beginChoice("fixture")
        picker.setProperty("hue", 0.5)
        picker.setProperty("saturation", 1)
        picker.setProperty("brightness", 1)
        picker.flushPreview()
        self.window.switchProfile()
        self.assertEqual(picker.property("editing"), "")
        self.assertEqual(self.fixture.property("frameColorPreview"), "")
        self.assertEqual(self.fixture.property("frameColorOverride"), "#274C43")
        self.assertEqual(self.fixture.property("writes"), 0)
        self.assertEqual(self.fixture.property("soundCount"), 0)
        self.assertFalse(self.errors, "\n".join(self.errors))

    def test_gradient_feedback_only_on_changed_commits(self):
        self.window.selectSection(1)
        self.page.applyColorPreset("casement-studio")
        self.assertEqual(self.fixture.property("soundCount"), 1)
        before = self.snapshot()
        self.page.applyColorPreset("casement-studio")
        self.assertEqual(self.fixture.property("soundCount"), 1)
        self.assertEqual(self.snapshot(), before)
        self.window.selectSurface("studio1")
        picker = self.page.property("framePalette")
        picker.beginChoice("fixture")
        picker.setProperty("hue", 0.5)
        picker.setProperty("saturation", 1)
        picker.setProperty("brightness", 1)
        picker.flushPreview()
        self.assertEqual(self.snapshot(), before)
        self.assertEqual(self.fixture.property("soundCount"), 1)
        picker.finishChoice()
        self.assertEqual(self.fixture.property("soundCount"), 2)
        before = self.snapshot()
        self.page.orielApplyTargetColor("#00ffff")
        self.assertEqual(self.snapshot(), before)
        self.assertEqual(self.fixture.property("soundCount"), 2)
        self.page.orielApplyTargetColor("")
        self.assertEqual(self.fixture.property("soundCount"), 3)
        before = self.snapshot()
        self.page.orielApplyTargetColor("")
        self.assertEqual(self.snapshot(), before)
        self.assertEqual(self.fixture.property("soundCount"), 3)

        self.window.selectSurface("frame")
        QTest.qWait(30)
        slider = self.page.findChild(QQuickItem, "orielStudioGradientStrength")
        start = slider.mapToScene(QPointF(slider.width() * 0.3, slider.height() / 2)).toPoint()
        end = slider.mapToScene(QPointF(slider.width() * 0.45, slider.height() / 2)).toPoint()
        before = self.snapshot()
        QTest.mousePress(self.window, Qt.LeftButton, Qt.NoModifier, start)
        QTest.mouseMove(self.window, end)
        self.assertTrue(slider.property("pressed"))
        self.assertEqual(self.snapshot(), before)
        self.assertEqual(self.fixture.property("soundCount"), 3)
        QTest.mouseRelease(self.window, Qt.LeftButton, Qt.NoModifier, end)
        self.assertEqual(self.fixture.property("soundCount"), 4)
        before = self.snapshot()
        slider.commit()
        self.assertEqual(self.snapshot(), before)
        self.assertEqual(self.fixture.property("soundCount"), 4)

        self.fixture.setProperty("uiSoundsEnabled", False)
        self.page.applyColorPreset("aurora-night")
        self.assertEqual(self.fixture.property("soundCount"), 4)
        self.window.selectSection(0)
        sounds = self.page.findChild(QQuickItem, "orielUiSounds")
        sounds.forceActiveFocus()
        QTest.keyClick(self.window, Qt.Key_Space)
        self.assertTrue(self.fixture.property("uiSoundsEnabled"))
        self.assertEqual(self.fixture.property("soundCount"), 5)
        QTest.keyClick(self.window, Qt.Key_Space)
        self.assertFalse(self.fixture.property("uiSoundsEnabled"))
        self.assertEqual(self.fixture.property("soundCount"), 5)
        self.assertFalse(self.errors, "\n".join(self.errors))

    def test_inline_editor_commit_and_live_preview(self):
        self.window.selectSurface("frame")
        picker = self.page.property("framePalette")
        picker.beginChoice("fixture")
        picker.setProperty("hue", 0.5)
        picker.setProperty("saturation", 1)
        picker.setProperty("brightness", 1)
        picker.finishChoice()
        self.app.processEvents()
        self.assertEqual(self.fixture.property("frameColorOverride"), "#00FFFF")
        self.assertEqual(self.fixture.property("frameColorPreview"), "")
        replica = self.page.findChild(QQuickItem, "orielStudioReplica")
        self.assertIsNotNone(replica)
        regions = {item.objectName(): item for item in visual_descendants(replica)}
        self.assertEqual(regions["orielStudioRegion_frame"].property("surfaceColor"), QColor("#00FFFF"))
        self.assertNotEqual(regions["orielStudioRegion_tabs"].property("surfaceColor"), QColor("#00FFFF"))
        self.fixture.setProperty("frameColorOverride", "#274C43")
        self.fixture.setProperty("orielColorPreset", "casement-studio")
        self.capture("studio-wide")
        self.window.setWidth(1280)
        self.window.setHeight(720)
        QTest.qWait(40)
        self.capture("studio-laptop")
        self.window.setWidth(700)
        self.window.setHeight(900)
        self.app.processEvents()
        self.capture("studio-compact")
        self.assertFalse(self.errors, "\n".join(self.errors))


if __name__ == "__main__":
    unittest.main()
