import QtQuick

Rectangle {
    id: tile
    required property Theme motionTheme
    required property string glyph
    implicitWidth: 38
    implicitHeight: 38
    radius: 9
    color: tile.motionTheme.iconTile
    Icon {
        anchors.centerIn: parent
        width: 19
        height: 19
        name: tile.glyph
        tint: tile.motionTheme.accent
    }
}
