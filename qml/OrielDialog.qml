import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Dialog {
    id: control
    required property var app
    property string glyph: "oriel"
    padding: 20
    spacing: 14
    margins: 12
    popupType: Popup.Item
    palette.window: control.app.theme.card
    palette.windowText: control.app.theme.ink
    palette.base: control.app.theme.card
    palette.text: control.app.theme.ink
    palette.highlight: control.app.theme.selectionFill
    palette.highlightedText: control.app.theme.selectionText
    background: Rectangle {
        radius: 15
        color: control.app.theme.card
        border.width: 1
        border.color: control.app.theme.border
    }
    header: Item {
        implicitHeight: titleRow.implicitHeight + 32
        RowLayout {
            id: titleRow
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.topMargin: 18
            anchors.leftMargin: 20
            anchors.rightMargin: 20
            spacing: 12
            Rectangle {
                Layout.preferredWidth: 36
                Layout.preferredHeight: 36
                radius: 10
                color: control.app.theme.iconTile
                Icon {
                    anchors.centerIn: parent
                    name: control.glyph
                    tint: control.app.theme.accent
                    width: 23
                    height: 23
                }
            }
            ColumnLayout {
                Layout.fillWidth: true
                spacing: 3
                Text {
                    text: "ORIEL BROWSER"
                    color: control.app.theme.muted
                    font.pixelSize: 9
                    font.letterSpacing: 1.4
                    font.weight: Font.DemiBold
                }
                Text {
                    Layout.fillWidth: true
                    text: control.title
                    color: control.app.theme.ink
                    font.family: "Georgia"
                    font.bold: true
                    font.pixelSize: 20
                    wrapMode: Text.WrapAnywhere
                    textFormat: Text.PlainText
                }
            }
        }
        Rectangle {
            anchors.bottom: parent.bottom
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.leftMargin: 20
            anchors.rightMargin: 20
            height: 1
            color: control.app.theme.divider
        }
    }
    footer: DialogButtonBox {
        padding: 18
        spacing: 8
        alignment: Qt.AlignRight
        delegate: OrielAction {
            motionTheme: control.app.theme
            primary: DialogButtonBox.buttonRole === DialogButtonBox.AcceptRole
            implicitHeight: 36
        }
        background: Rectangle {
            radius: 15
            color: "transparent"
        }
    }
    enter: PopupFade {
        motionTheme: control.app.theme
        zooming: true
    }
    exit: PopupFade {
        motionTheme: control.app.theme
        entering: false
        zooming: true
    }
}
