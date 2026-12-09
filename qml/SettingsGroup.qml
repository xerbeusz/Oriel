pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts

Rectangle {
    id: group
    objectName: "orielSettingsGroup"
    required property var theme
    required property string heading
    default property alias entries: body.data
    Layout.fillWidth: true
    Layout.preferredWidth: 1
    Layout.alignment: Qt.AlignTop
    implicitHeight: content.implicitHeight + 32
    radius: 12
    color: theme.card
    border.color: theme.border
    border.width: 1
    ColumnLayout {
        id: content
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.margins: 16
        spacing: 12
        Text {
            Layout.fillWidth: true
            text: group.heading
            color: group.theme.ink
            font.pixelSize: 16
            font.weight: Font.DemiBold
            wrapMode: Text.WordWrap
            Accessible.role: Accessible.Heading
        }
        ColumnLayout {
            id: body
            Layout.fillWidth: true
            spacing: 12
        }
    }
}
