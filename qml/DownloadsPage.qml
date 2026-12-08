pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtWebEngine

ColumnLayout {
    id: page
    required property var app
    readonly property string profileId: app.state.active_profile || ""
    readonly property bool privateMode: !!app.activeTab.private
    readonly property var visibleDownloads: app.downloads.visibleEntries(profileId, privateMode)
    spacing: 14
    OrielPageHeading {
        motionTheme: page.app.theme
        title: qsTranslate("OrielUI", "Pobieranie")
        glyph: "download"
        subtitle: qsTranslate("OrielUI", "Pliki zapisują się w folderze pobierania Twojego profilu.")
    }
    RowLayout {
        Layout.fillWidth: true
        Layout.topMargin: 4
        Text {
            text: qsTranslate("OrielUI", "PLIKI W TEJ SESJI")
            color: page.app.theme.muted
            font.pixelSize: 10
            font.letterSpacing: 1.3
            font.weight: Font.DemiBold
        }
        Item {
            Layout.fillWidth: true
        }
        Text {
            text: String(page.visibleDownloads.length)
            color: page.app.theme.muted
            font.pixelSize: 12
        }
    }
    Rectangle {
        visible: page.visibleDownloads.length === 0
        Layout.fillWidth: true
        Layout.preferredHeight: 108
        color: page.app.theme.card
        radius: 12
        border.color: page.app.theme.border
        ColumnLayout {
            anchors.centerIn: parent
            width: Math.max(1, parent.width - 32)
            spacing: 10
            OrielIconTile {
                motionTheme: page.app.theme
                glyph: "download"
                Layout.alignment: Qt.AlignHCenter
            }
            Text {
                Layout.fillWidth: true
                text: qsTranslate("OrielUI", "Nie ma jeszcze pobieranych plików.")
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
        spacing: 9
        reuseItems: true
        boundsBehavior: Flickable.StopAtBounds
        model: page.visibleDownloads
        delegate: Rectangle {
            id: row
            required property var modelData
            readonly property var request: modelData.request
            readonly property bool completed: !!request && request.state === WebEngineDownloadRequest.DownloadCompleted
            readonly property bool active: !!request && !request.isFinished
            readonly property real progress: request && request.totalBytes > 0 ? Math.max(0, Math.min(1, request.receivedBytes / request.totalBytes)) : 0
            width: Math.max(0, list.width - 10)
            height: active ? 110 : 84
            color: page.app.theme.card
            radius: 10
            border.color: page.app.theme.border
            RowLayout {
                anchors.fill: parent
                anchors.margins: 13
                spacing: 12
                OrielIconTile {
                    motionTheme: page.app.theme
                    glyph: row.completed ? "check" : "download"
                    Layout.alignment: Qt.AlignTop
                }
                ColumnLayout {
                    Layout.fillWidth: true
                    Layout.minimumWidth: 0
                    spacing: 7
                    Text {
                        Layout.fillWidth: true
                        text: row.request ? row.request.downloadFileName : qsTranslate("OrielUI", "Pobrany plik")
                        textFormat: Text.PlainText
                        color: page.app.theme.ink
                        font.pixelSize: 14
                        font.weight: Font.DemiBold
                        elide: Text.ElideMiddle
                    }
                    Text {
                        Layout.fillWidth: true
                        text: row.request ? page.app.downloads.stateText(row.request) + " · " + page.app.downloads.bytes(row.request.receivedBytes) + (row.request.totalBytes > 0 ? " / " + page.app.downloads.bytes(row.request.totalBytes) : "") : qsTranslate("OrielUI", "Niedostępne")
                        textFormat: Text.PlainText
                        color: page.app.theme.muted
                        font.pixelSize: 12
                        elide: Text.ElideRight
                    }
                    ProgressBar {
                        id: bar
                        visible: row.active
                        Layout.fillWidth: true
                        Layout.preferredHeight: 6
                        value: row.progress
                        indeterminate: row.active && row.request.totalBytes <= 0 && !row.request.isPaused
                        background: Rectangle {
                            implicitHeight: 6
                            radius: 3
                            color: page.app.theme.listSelected
                        }
                        // Keep the standard indeterminate animation for unknown-length downloads.
                        palette.highlight: page.app.theme.accent
                    }
                }
                IconButton {
                    motionTheme: page.app.theme
                    visible: row.active
                    glyph: row.request && row.request.isPaused ? "play" : "pause"
                    label: row.request && row.request.isPaused ? qsTranslate("OrielUI", "Wznów pobieranie") : qsTranslate("OrielUI", "Wstrzymaj pobieranie")
                    onClicked: if (row.active) {
                        if (row.request.isPaused)
                            row.request.resume()
                        else
                            row.request.pause()
                    }
                }
                IconButton {
                    motionTheme: page.app.theme
                    visible: row.active
                    glyph: "close"
                    label: qsTranslate("OrielUI", "Anuluj pobieranie")
                    onClicked: if (row.active)
                        row.request.cancel()
                }
                OrielAction {
                    motionTheme: page.app.theme
                    visible: row.completed
                    text: qsTranslate("OrielUI", "Pokaż folder")
                    onClicked: if (row.completed)
                        Qt.openUrlExternally(page.app.localFileUrl(row.request.downloadDirectory))
                }
            }
        }
        ScrollBar.vertical: ScrollBar {
            policy: ScrollBar.AsNeeded
        }
    }
}
