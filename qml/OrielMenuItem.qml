import QtQuick
import QtQuick.Controls

MenuItem {
    id: entry
    readonly property var motionTheme: menu ? menu.app.theme : null
    readonly property real uiScale: menu && menu.uiScale !== undefined ? menu.uiScale : 1
    property string glyph: ""
    property string layoutMode: ""
    property real layoutViewportWidth: 1000
    property real layoutRatio: 0.5
    implicitWidth: 260 * uiScale
    implicitHeight: (layoutMode ? 43 : 36) * uiScale
    width: menu ? menu.availableWidth : implicitWidth
    height: implicitHeight
    leftPadding: 13 * uiScale
    rightPadding: 12 * uiScale
    hoverEnabled: true
    indicator: Item {}
    arrow: Item {}
    contentItem: Item {
        implicitWidth: 230 * entry.uiScale
        implicitHeight: 20 * entry.uiScale
        Text {
            id: checkmark
            width: 16 * entry.uiScale
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            text: entry.checked ? "✓" : ""
            color: (entry.motionTheme ? entry.motionTheme.accent : "#47604d")
            font.pixelSize: 13 * entry.uiScale
        }
        Icon {
            visible: !entry.checked && entry.glyph !== ""
            name: entry.glyph
            width: 15 * entry.uiScale
            height: width
            anchors.centerIn: checkmark
            tint: entry.enabled ? (entry.motionTheme ? entry.motionTheme.ink : "#293b31") : (entry.motionTheme ? entry.motionTheme.disabled : "#939b90")
        }
        Text {
            anchors.left: checkmark.right
            anchors.leftMargin: 9 * entry.uiScale
            anchors.right: layoutPreview.visible ? layoutPreview.left : parent.right
            anchors.rightMargin: layoutPreview.visible ? 12 * entry.uiScale : 0
            anchors.verticalCenter: parent.verticalCenter
            text: entry.text
            textFormat: Text.PlainText
            color: entry.enabled ? (entry.motionTheme ? entry.motionTheme.ink : "#293b31") : (entry.motionTheme ? entry.motionTheme.disabled : "#939b90")
            font.pixelSize: 13 * entry.uiScale
            elide: Text.ElideRight
        }
        PanePreview {
            id: layoutPreview
            motionTheme: entry.motionTheme
            visible: entry.layoutMode !== ""
            mode: entry.layoutMode
            viewportWidth: entry.layoutViewportWidth
            ratio: entry.layoutRatio
            selected: entry.checked
            width: 48 * entry.uiScale
            height: 28 * entry.uiScale
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
        }
    }
    background: Rectangle {
        radius: 6 * entry.uiScale
        color: entry.down ? (entry.motionTheme ? entry.motionTheme.listPressed : "#bdceb8") : (entry.motionTheme ? entry.motionTheme.listHover : "#e2e9de")
        opacity: entry.enabled && (entry.down || entry.highlighted || entry.hovered) ? 1 : 0
        Behavior on opacity {
            enabled: !!entry.motionTheme && entry.motionTheme.motionEnabled
            NumberAnimation {
                duration: entry.motionTheme ? entry.motionTheme.interactionDuration : 0
            }
        }
    }
}
