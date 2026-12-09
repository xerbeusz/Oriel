pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Column {
    id: surfaces
    required property var theme
    required property var labelFor
    required property var colorFor
    property string selectedTarget: "frame"
    signal targetSelected(string key)
    objectName: "orielStudioSurfaceList"
    spacing: 4
    Repeater {
        model: ["frame", "tabs", "active", "toolbar", "address", "home", "wallpaper", "accent", "tabText", "shade"]
        delegate: Column {
            id: row
            required property int index
            required property string modelData
            width: Math.max(0, surfaces.width - 8)
            spacing: 8
            Text {
                visible: row.index === 0 || row.index === 7
                width: parent.width
                topPadding: row.index === 7 ? 8 : 0
                bottomPadding: 4
                text: row.index === 0 ? qsTranslate("OrielUI", "Powierzchnie") : qsTranslate("OrielUI", "Akcenty i czytelność")
                color: surfaces.theme.muted
                font.pixelSize: 12
                font.weight: Font.DemiBold
                wrapMode: Text.WordWrap
            }
            Button {
                id: surface
                objectName: "orielStudioSurface_" + row.modelData
                width: parent.width
                implicitHeight: Math.max(36, surfaceLabel.implicitHeight + 14)
                text: surfaces.labelFor(row.modelData)
                checkable: true
                autoExclusive: true
                checked: surfaces.selectedTarget === row.modelData
                hoverEnabled: true
                padding: 8
                Accessible.name: text
                onClicked: surfaces.targetSelected(row.modelData)
                contentItem: RowLayout {
                    spacing: 10
                    Rectangle {
                        Layout.preferredWidth: 24
                        Layout.preferredHeight: 24
                        radius: 6
                        color: surfaces.colorFor(row.modelData)
                        border.color: surfaces.theme.border
                        Icon {
                            anchors.centerIn: parent
                            width: 14
                            height: 14
                            name: row.modelData === "wallpaper" ? "home" : "check"
                            visible: surface.checked || row.modelData === "wallpaper"
                            tint: surfaces.theme.readableOn(surfaces.theme.ink, parent.color)
                        }
                    }
                    Text {
                        id: surfaceLabel
                        Layout.fillWidth: true
                        text: surface.text
                        color: surfaces.theme.ink
                        font.pixelSize: 13
                        font.weight: surface.checked ? Font.DemiBold : Font.Normal
                        wrapMode: Text.WordWrap
                    }
                }
                background: Rectangle {
                    radius: 8
                    color: surface.checked ? surfaces.theme.listSelected : surface.hovered ? surfaces.theme.listHover : "transparent"
                    border.width: surface.visualFocus ? 2 : 0
                    border.color: surfaces.theme.accent
                }
            }
        }
    }
}
