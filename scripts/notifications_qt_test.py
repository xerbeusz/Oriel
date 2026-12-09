"""Native notification panel lifecycle, actions, and keyboard regressions.

Production QML is loaded unchanged. Only the app and validated credential
controller are fixtures; no real website, vault, password, or network is used.
Run with QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software.
"""

import unittest
from pathlib import Path

from PySide6.QtCore import QObject, Qt, QUrl
from PySide6.QtGui import QGuiApplication
from PySide6.QtQml import QQmlApplicationEngine
from PySide6.QtQuick import QQuickItem
from PySide6.QtTest import QTest

ROOT = Path(__file__).resolve().parents[1]
HARNESS = """
import QtQuick
import QtQuick.Controls
import "../qml" as Oriel

ApplicationWindow {
    id: harness
    width: 900
    height: 700
    visible: true
    function openNotifications() { opener.openNotifications() }
    function publishMessage() { store.publish("Fixture message", "info") }
    function switchContext(profile, privateMode, tab) {
        fixtureApp.state = {active_profile: profile, active_id: tab, route: "browser"}
        fixtureApp.activeTab = {private: privateMode, container_id: "default"}
    }
    Oriel.Theme { id: palette; motionEnabled: false }
    QtObject {
        id: owner
        objectName: "offerController"
        property bool notificationAvailable: true
        property string notificationToken: "ticket-1"
        property string notificationOrigin: "https://accounts.example.test"
        property string notificationUsername: "fixture@example.test"
        property string notificationKind: "new"
        property bool notificationBusy: false
        property int saves: 0
        property int dismissals: 0
        property int prompts: 0
        function saveFromNotification(token) {
            if (!notificationAvailable || notificationBusy || token !== notificationToken)
                return false
            saves++
            notificationAvailable = false
            return true
        }
        function dismissSaveNotification(token) {
            if (!notificationAvailable || notificationBusy || token !== notificationToken)
                return false
            dismissals++
            notificationAvailable = false
            return true
        }
        function openSavePrompt(token) {
            if (!notificationAvailable || notificationBusy || token !== notificationToken)
                return false
            prompts++
            return true
        }
    }
    QtObject {
        id: surface
        property var passwordOffer: owner
    }
    QtObject {
        id: fixtureApp
        objectName: "fixtureApp"
        property var theme: palette
        property var notifications: store
        property var activeSurface: surface
        property var state: ({active_profile: "profile", active_id: "tab", route: "browser"})
        property var activeTab: ({private: false, container_id: "default"})
        property real uiScale: 1
        property real width: harness.width
        property real height: harness.height
    }
    Oriel.NotificationStore {
        id: store
        objectName: "notificationStore"
        contextKey: JSON.stringify([fixtureApp.state.active_profile, !!fixtureApp.activeTab.private,
            fixtureApp.activeTab.private ? fixtureApp.state.active_id : ""])
    }
    Oriel.NotificationButton {
        id: opener
        app: fixtureApp
        x: harness.width - 55
        y: 30
    }
}
"""


def descendants(item):
    yield item
    for child in item.childItems():
        yield from descendants(child)


class NotificationTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.app = QGuiApplication.instance() or QGuiApplication([])

    def setUp(self):
        self.engine = QQmlApplicationEngine()
        self.warnings = []
        self.engine.warnings.connect(lambda warnings: self.warnings.extend(str(w) for w in warnings))
        self.engine.loadData(HARNESS.encode(), QUrl.fromLocalFile(str(ROOT / "scripts/notifications_qt_test.qml")))
        self.assertTrue(self.engine.rootObjects(), "Production notification QML failed to load")
        self.window = self.engine.rootObjects()[0]
        self.owner = self.find("offerController")
        self.store = self.find("notificationStore")
        self.button = self.find("orielNotificationsButton")
        self.popup = self.find("orielNotificationsPopup")
        self.app.processEvents()

    def tearDown(self):
        if hasattr(self, "window"):
            self.window.close()
        self.engine.deleteLater()
        self.app.processEvents()

    def find(self, name):
        result = self.window.findChild(QObject, name)
        self.assertIsNotNone(result, name)
        return result

    def open(self):
        self.window.openNotifications()
        self.app.processEvents()
        self.assertTrue(self.popup.property("visible"))

    def keyboard_click(self, button):
        button.forceActiveFocus()
        QTest.keyClick(self.window, Qt.Key_Space)
        self.app.processEvents()

    def test_keyboard_open_escape_focus_and_empty_state(self):
        self.owner.setProperty("notificationAvailable", False)
        self.keyboard_click(self.button)
        self.assertTrue(self.popup.property("visible"))
        self.assertTrue(self.find("orielNotificationsEmpty").property("visible"))
        self.assertTrue(self.find("orielCloseNotifications").property("activeFocus"))
        QTest.keyClick(self.window, Qt.Key_Escape)
        self.app.processEvents()
        self.assertFalse(self.popup.property("visible"))
        self.assertTrue(self.button.property("activeFocus"))
        self.assertEqual(self.warnings, [])

    def test_live_offer_uses_origin_and_account_without_history(self):
        self.open()
        self.assertEqual(self.find("orielNotificationOrigin").property("text"), "https://accounts.example.test")
        self.assertEqual(self.find("orielNotificationAccount").property("text"), "fixture@example.test")
        self.assertEqual(self.store.property("unreadCount"), 0)
        self.assertEqual(self.popup.property("badgeCount"), 1)
        self.keyboard_click(self.find("orielSavePasswordNotification"))
        self.assertEqual(self.owner.property("saves"), 1)
        self.assertFalse(self.find("orielPasswordNotification").property("visible"))
        self.assertEqual(self.popup.property("badgeCount"), 0)
        self.assertEqual(self.warnings, [])

    def test_replaced_offer_does_not_authorize_pending_key_release(self):
        self.open()
        self.find("orielSavePasswordNotification").forceActiveFocus()
        QTest.keyPress(self.window, Qt.Key_Space)
        self.owner.setProperty("notificationToken", "ticket-2")
        QTest.keyRelease(self.window, Qt.Key_Space)
        self.app.processEvents()
        self.assertEqual(self.owner.property("saves"), 0)
        self.assertTrue(self.owner.property("notificationAvailable"))

    def test_closing_center_keeps_offer_and_expiry_removes_it(self):
        self.open()
        self.keyboard_click(self.find("orielCloseNotifications"))
        self.assertTrue(self.owner.property("notificationAvailable"))
        self.assertEqual(self.owner.property("dismissals"), 0)
        self.open()
        self.owner.setProperty("notificationAvailable", False)
        self.app.processEvents()
        self.assertFalse(self.find("orielPasswordNotification").property("visible"))
        self.assertTrue(self.find("orielNotificationsEmpty").property("visible"))

    def test_locked_offer_opens_existing_native_prompt(self):
        self.owner.setProperty("notificationKind", "locked")
        self.open()
        self.keyboard_click(self.find("orielSavePasswordNotification"))
        self.assertEqual(self.owner.property("saves"), 0)
        self.assertEqual(self.owner.property("prompts"), 1)
        self.assertFalse(self.popup.property("visible"))

    def test_unread_read_dismiss_and_context_isolation(self):
        self.owner.setProperty("notificationAvailable", False)
        self.window.publishMessage()
        self.assertEqual(self.store.property("unreadCount"), 1)
        self.assertTrue(self.find("orielNotificationBadge").property("visible"))
        self.open()
        self.assertEqual(self.store.property("unreadCount"), 0)
        self.assertFalse(self.find("orielNotificationBadge").property("visible"))
        self.keyboard_click(self.find("orielClearNotifications"))
        self.assertTrue(self.find("orielNotificationsEmpty").property("visible"))
        self.window.publishMessage()
        self.window.switchContext("other-profile", False, "other-tab")
        self.app.processEvents()
        self.assertFalse(self.popup.property("visible"))
        self.assertEqual(self.store.property("unreadCount"), 0)
        self.open()
        self.assertTrue(self.find("orielNotificationsEmpty").property("visible"))
        self.window.switchContext("other-profile", True, "private-tab")
        self.window.publishMessage()
        self.assertEqual(self.store.property("unreadCount"), 1)
        self.window.switchContext("other-profile", False, "other-tab")
        self.assertEqual(self.store.property("unreadCount"), 0)
        self.assertEqual(self.warnings, [])

    def test_scaled_narrow_panel_scrolls_without_overflow(self):
        self.window.setProperty("width", 460)
        self.window.setProperty("height", 500)
        self.find("fixtureApp").setProperty("uiScale", 1.5)
        for index in range(10):
            self.store.publish("Message " + str(index) + " with long details " * 8, "info")
        self.open()
        self.assertLessEqual(self.popup.property("width"), 436)
        self.assertLessEqual(self.popup.property("height"), 500 - 115 * 1.5)
        feed = self.find("orielNotificationFeed")
        self.assertGreater(feed.property("contentHeight"), feed.property("height"))
        self.assertGreater(feed.property("height"), 0)
        content = self.popup.property("contentItem")
        self.assertIsInstance(content, QQuickItem)
        dismissers = [item for item in descendants(content) if item.objectName() == "orielDismissNotification"]
        self.assertEqual(len(dismissers), 10)
        dismissers[-1].forceActiveFocus()
        self.app.processEvents()
        self.assertGreater(feed.property("contentY"), 0)
        self.assertEqual(self.warnings, [])

    def test_chrome_hiding_closes_the_popup(self):
        self.open()
        self.button.setProperty("visible", False)
        self.app.processEvents()
        self.assertFalse(self.popup.property("visible"))

    def test_notice_bindings_do_not_replay_old_profile_text(self):
        key = self.store.property("contextKey")
        self.store.setProperty("noticeEvent", {"text": "Old profile notice", "contextKey": key})
        self.store.setProperty("errorEvent", {"text": "Old profile error", "contextKey": key})
        # Switch before queued source events flush, as with synchronous state
        # publication and a different QML binding evaluation order.
        self.window.switchContext("other-profile", False, "other-tab")
        other_key = self.store.property("contextKey")
        self.app.processEvents()
        self.assertEqual(self.store.property("unreadCount"), 0)
        self.store.setProperty("noticeEvent", {"text": "Old profile notice", "contextKey": other_key})
        self.store.setProperty("errorEvent", {"text": "Old profile error", "contextKey": other_key})
        self.app.processEvents()
        self.assertEqual(self.store.property("unreadCount"), 0)
        self.store.setProperty("noticeEvent", {"text": "New profile notice", "contextKey": other_key})
        self.app.processEvents()
        self.assertEqual(self.store.property("unreadCount"), 1)
        self.assertEqual(self.warnings, [])


if __name__ == "__main__":
    unittest.main()
