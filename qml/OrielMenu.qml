import QtQuick
import QtQuick.Controls

Menu {
    id: surface
    required property var app
    readonly property real uiScale: app.uiScale
    popupType: Popup.Item
    width: Math.min(326 * uiScale, Math.max(180, app.width - 24))
    height: Math.min(implicitHeight, Math.max(160, app.height - 24))
    padding: 7 * uiScale
    margins: 8
    spacing: 2 * uiScale
    background: Rectangle {
        radius: 12 * surface.uiScale
        color: surface.app.theme.card
        border.color: surface.app.theme.border
        border.width: 1
        Rectangle {
            anchors.fill: parent
            anchors.margins: -3
            radius: parent.radius + 3
            color: "#10000000"
            z: -1
        }
    }
    enter: PopupFade {
        motionTheme: surface.app.theme
        zooming: true
    }
    exit: PopupFade {
        motionTheme: surface.app.theme
        entering: false
        zooming: true
    }
}
