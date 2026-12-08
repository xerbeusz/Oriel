pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Rectangle {
    id: reader
    required property var app
    required property var article
    signal closeRequested
    property int textSize: 19
    color: app.theme.paper
    ColumnLayout {
        anchors.fill: parent
        spacing: 0
        Rectangle {
            Layout.fillWidth: true
            implicitHeight: 48
            color: reader.app.theme.toolbar
            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: 14
                anchors.rightMargin: 14
                spacing: 9
                Icon {
                    name: "book"
                    tint: reader.app.theme.accent
                    Layout.preferredWidth: 19
                    Layout.preferredHeight: 19
                }
                Text {
                    Layout.fillWidth: true
                    text: qsTranslate("OrielUI", "Tryb czytania")
                    color: reader.app.theme.ink
                    font.weight: Font.DemiBold
                    elide: Text.ElideRight
                }
                OrielAction {
                    motionTheme: reader.app.theme
                    text: "A−"
                    enabled: reader.textSize > 15
                    onClicked: reader.textSize -= 1
                    Accessible.name: qsTranslate("OrielUI", "Zmniejsz tekst")
                }
                OrielAction {
                    motionTheme: reader.app.theme
                    text: "A+"
                    enabled: reader.textSize < 28
                    onClicked: reader.textSize += 1
                    Accessible.name: qsTranslate("OrielUI", "Powiększ tekst")
                }
                OrielAction {
                    motionTheme: reader.app.theme
                    text: qsTranslate("OrielUI", "Oryginalna strona")
                    onClicked: reader.closeRequested()
                }
            }
        }
        ScrollView {
            id: scroll
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            contentWidth: availableWidth
            contentHeight: body.implicitHeight + 80
            ScrollBar.horizontal.policy: ScrollBar.AlwaysOff
            Item {
                width: scroll.availableWidth
                height: body.implicitHeight + 80
                ColumnLayout {
                    id: body
                    x: (parent.width - width) / 2
                    y: 40
                    width: Math.max(1, Math.min(740, parent.width - 48))
                    spacing: 17
                    Text {
                        Layout.fillWidth: true
                        text: reader.article ? reader.article.site : ""
                        textFormat: Text.PlainText
                        color: reader.app.theme.muted
                        font.pixelSize: 12
                        font.letterSpacing: 1.4
                        wrapMode: Text.WrapAnywhere
                    }
                    Text {
                        Layout.fillWidth: true
                        text: reader.article ? (reader.article.title || qsTranslate("OrielUI",
                                                                                    "Artykuł")) : ""
                        textFormat: Text.PlainText
                        color: reader.app.theme.ink
                        font.family: "Georgia"
                        font.bold: true
                        font.pixelSize: reader.textSize + 14
                        wrapMode: Text.Wrap
                    }
                    Rectangle {
                        Layout.fillWidth: true
                        implicitHeight: 1
                        color: reader.app.theme.divider
                    }
                    Repeater {
                        model: reader.article ? reader.article.blocks : []
                        TextEdit {
                            required property var modelData
                            Layout.fillWidth: true
                            readOnly: true
                            selectByMouse: true
                            textFormat: TextEdit.PlainText
                            text: (modelData.kind === "list" ? "•  " : "") + modelData.text
                            color: reader.app.theme.ink
                            selectionColor: reader.app.theme.selectionFill
                            selectedTextColor: reader.app.theme.selectionText
                            font.family: modelData.kind === "code" ? "monospace" : "Georgia"
                            font.pixelSize: reader.textSize + (modelData.kind === "heading" ? 5 : 0)
                            font.bold: modelData.kind === "heading"
                            wrapMode: TextEdit.Wrap
                            Layout.topMargin: modelData.kind === "heading" ? 10 : 0
                        }
                    }
                    Item {
                        Layout.preferredHeight: 24
                    }
                }
            }
        }
    }
    Keys.onEscapePressed: closeRequested()
}
