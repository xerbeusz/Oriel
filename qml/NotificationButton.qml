pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls

IconButton {
    id: control
    required property var app
    signal aboutToOpen
    objectName: "orielNotificationsButton"
    motionTheme: app.theme
    orielUseChromeColors: true
    orielIdleTint: app.theme.orielToolbarInk
    orielHoverBase: app.theme.orielToolbarColor
    glyph: "bell"
    label: qsTranslate("OrielUI", "Powiadomienia")
    Accessible.description: notificationsPopup.badgeCount > 0 ? qsTranslate("OrielUI", "Nieprzeczytane lub oczekujące: %1").arg(notificationsPopup.badgeCount) : qsTranslate("OrielUI", "Brak nowych powiadomień")
    selected: notificationsPopup.visible
    onVisibleChanged: if (!visible)
        notificationsPopup.close()
    function openNotifications() {
        aboutToOpen()
        notificationsPopup.open()
    }
    function closeNotifications() {
        notificationsPopup.close()
    }
    onClicked: notificationsPopup.visible ? notificationsPopup.closeAndRestoreFocus() : openNotifications()
    Keys.onDownPressed: openNotifications()
    Rectangle {
        objectName: "orielNotificationBadge"
        visible: notificationsPopup.badgeCount > 0
        width: badgeLabel.implicitWidth + 7
        height: 15
        radius: 7.5
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.rightMargin: -1
        anchors.topMargin: -2
        color: control.app.theme.accent
        border.color: control.app.theme.toolbar
        Text {
            id: badgeLabel
            anchors.centerIn: parent
            text: notificationsPopup.badgeCount > 9 ? "9+" : String(notificationsPopup.badgeCount)
            color: control.app.theme.readableOn(control.app.theme.ink, control.app.theme.accent)
            font.pixelSize: 9
            font.weight: Font.DemiBold
        }
    }
    NotificationPopup {
        id: notificationsPopup
        objectName: "orielNotificationsPopup"
        app: control.app
        parent: control
        returnFocusItem: control
    }
}
