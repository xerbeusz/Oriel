import QtQuick
import QtQuick.Layouts

RowLayout {
    id: heading
    required property Theme motionTheme
    required property string title
    required property string glyph
    property string subtitle: ""
    property string eyebrow: "BIBLIOTEKA  /  ORIEL BROWSER"
    spacing: 12
    Layout.fillWidth: true
    Layout.bottomMargin: 4
    ColumnLayout {
        Layout.fillWidth: true
        spacing: 5
        Text {
            Layout.fillWidth: true
            text: heading.eyebrow
            color: heading.motionTheme.muted
            font.pixelSize: 10
            font.letterSpacing: 1.8
            font.weight: Font.DemiBold
            wrapMode: Text.WordWrap
        }
        Text {
            Layout.fillWidth: true
            text: heading.title
            color: heading.motionTheme.ink
            font.family: "Georgia"
            font.pixelSize: 34
            font.bold: true
            wrapMode: Text.WordWrap
        }
        Text {
            Layout.fillWidth: true
            visible: !!heading.subtitle
            text: heading.subtitle
            color: heading.motionTheme.muted
            font.pixelSize: 13
            textFormat: Text.PlainText
            wrapMode: Text.WordWrap
        }
    }
    OrielIconTile {
        motionTheme: heading.motionTheme
        glyph: heading.glyph
        Layout.preferredWidth: 44
        Layout.preferredHeight: 44
        Layout.alignment: Qt.AlignVCenter
    }
}
