pragma ComponentBehavior: Bound
import QtQuick

Item {
    id: avatar
    required property var app
    required property string profileId
    required property string profileName
    implicitWidth: 24
    implicitHeight: 24
    Rectangle {
        anchors.fill: parent
        radius: width / 2
        color: avatar.app.theme.primary
    }
    Image {
        id: picture
        anchors.fill: parent
        source: avatar.app.appearanceAsset(avatar.profileId, "avatar")
        sourceSize: Qt.size(128, 128)
        fillMode: Image.PreserveAspectFit
        asynchronous: true
        smooth: true
        visible: status === Image.Ready
    }
    Text {
        anchors.centerIn: parent
        visible: picture.status !== Image.Ready
        text: avatar.profileName.slice(0, 1).toUpperCase()
        textFormat: Text.PlainText
        font.pixelSize: Math.max(10, Math.round(avatar.height * 0.46))
        font.weight: Font.DemiBold
        color: avatar.app.theme.selectionText
    }
}
