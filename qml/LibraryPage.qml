pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

ColumnLayout {
    id: page
    required property var app
    property bool history: false
    readonly property var allRows: history ? (app.state.history || []) : (app.state.bookmarks || [])
    readonly property var rows: {
        var source = allRows
        var needle = search.text.trim().toLocaleLowerCase()
        return needle ? source.filter(function (r) {
            return (r.title + " " + r.url).toLocaleLowerCase().indexOf(needle) >= 0
        }) : source
    }
    spacing: 14
    OrielPageHeading {
        motionTheme: page.app.theme
        title: page.history ? qsTranslate("OrielUI", "Historia") : qsTranslate("OrielUI",
                                                                               "Zakładki")
        glyph: page.history ? "history" : "bookmark"
        subtitle: page.history ? qsTranslate("OrielUI", "Wróć do odwiedzonych miejsc.") :
                                 qsTranslate("OrielUI", "Twoje ulubione miejsca, zawsze pod ręką.")
    }
    RowLayout {
        Layout.fillWidth: true
        spacing: 10
        OrielField {
            id: search
            motionTheme: page.app.theme
            Layout.fillWidth: true
            placeholderText: page.history ? qsTranslate("OrielUI", "Szukaj w historii") :
                                            qsTranslate("OrielUI", "Szukaj w zakładkach")
            selectByMouse: true
            Accessible.name: placeholderText
        }
        OrielAction {
            motionTheme: page.app.theme
            visible: page.history
            text: qsTranslate("OrielUI", "Wyczyść historię…")
            enabled: page.allRows.length > 0
            onClicked: page.app.dialogs.clearHistory()
        }
    }
    RowLayout {
        Layout.fillWidth: true
        Layout.topMargin: 4
        Text {
            text: page.history ? qsTranslate("OrielUI", "ODWIEDZONE STRONY") : qsTranslate("OrielUI",
                                                                                           "ZAPISANE STRONY")
            color: page.app.theme.muted
            font.pixelSize: 10
            font.letterSpacing: 1.3
            font.weight: Font.DemiBold
        }
        Item {
            Layout.fillWidth: true
        }
        Text {
            text: page.rows.length + " / " + page.allRows.length
            color: page.app.theme.muted
            font.pixelSize: 12
        }
    }
    Rectangle {
        visible: page.rows.length === 0
        Layout.fillWidth: true
        Layout.preferredHeight: emptyContent.implicitHeight + 40
        color: page.app.theme.card
        radius: 12
        border.color: page.app.theme.border
        ColumnLayout {
            id: emptyContent
            anchors.centerIn: parent
            width: Math.max(1, parent.width - 40)
            spacing: 10
            OrielIconTile {
                motionTheme: page.app.theme
                glyph: page.history ? "history" : "bookmark"
                Layout.alignment: Qt.AlignHCenter
            }
            Text {
                Layout.fillWidth: true
                text: search.text ? qsTranslate("OrielUI", "Brak pasujących stron.") : page.history
                                    ? qsTranslate("OrielUI",
                                                  "Odwiedzone strony pojawią się tutaj.") :
                                      qsTranslate("OrielUI",
                                                  "Dodaj pierwszą stronę ikoną zakładki przy pasku adresu.")
                color: page.app.theme.muted
                font.pixelSize: 14
                wrapMode: Text.WordWrap
                horizontalAlignment: Text.AlignHCenter
            }
        }
    }
    ListView {
        id: list
        Layout.fillWidth: true
        Layout.fillHeight: true
        clip: true
        spacing: 7
        model: page.rows
        reuseItems: true
        boundsBehavior: Flickable.StopAtBounds
        delegate: Rectangle {
            id: row
            required property var modelData
            width: Math.max(0, list.width - 10)
            height: 72
            color: page.app.theme.card
            radius: 10
            border.color: page.app.theme.border
            RowLayout {
                anchors.fill: parent
                anchors.margins: 9
                spacing: 8
                OrielIconTile {
                    motionTheme: page.app.theme
                    glyph: page.history ? "history" : "globe"
                }
                OrielListItem {
                    motionTheme: page.app.theme
                    Layout.fillWidth: true
                    Layout.minimumWidth: 0
                    Layout.fillHeight: true
                    onClicked: page.app.act("navigate", {
                                                input: row.modelData.url
                                            })
                    contentItem: Column {
                        spacing: 5
                        Text {
                            width: parent.width
                            text: row.modelData.title || row.modelData.url
                            textFormat: Text.PlainText
                            color: page.app.theme.ink
                            font.pixelSize: 14
                            font.weight: Font.DemiBold
                            elide: Text.ElideRight
                        }
                        Text {
                            width: parent.width
                            text: row.modelData.url
                            textFormat: Text.PlainText
                            color: page.app.theme.listMuted
                            font.pixelSize: 12
                            elide: Text.ElideRight
                        }
                    }
                }
                Text {
                    visible: page.history && page.width > 640
                    text: row.modelData.at ? new Date(row.modelData.at).toLocaleString(Qt.locale(),
                                                                                       Locale.ShortFormat) :
                                             ""
                    color: page.app.theme.muted
                    font.pixelSize: 11
                }
                IconButton {
                    motionTheme: page.app.theme
                    glyph: "plus"
                    label: qsTranslate("OrielUI", "Otwórz w nowej karcie")
                    onClicked: page.app.act("new_tab", {
                                                url: row.modelData.url
                                            })
                }
                IconButton {
                    motionTheme: page.app.theme
                    glyph: "trash"
                    label: page.history ? qsTranslate("OrielUI", "Usuń wpis historii") : qsTranslate(
                                              "OrielUI", "Usuń zakładkę")
                    onClicked: page.app.act(page.history ? "history_remove" : "bookmark_remove", {
                                                id: row.modelData.id
                                            })
                }
            }
        }
        ScrollBar.vertical: ScrollBar {
            policy: ScrollBar.AsNeeded
        }
    }
}
