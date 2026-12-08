pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtWebEngine

Popup {
    id: panel
    required property var app
    readonly property real uiScale: app.uiScale
    readonly property string profileId: app.state.active_profile || ""
    readonly property bool privateMode: !!app.activeTab.private
    readonly property var visibleDownloads: app.downloads.visibleEntries(profileId, privateMode)
    readonly property bool activeDownloads: visibleDownloads.some(function (e) {
        return e.request && !e.request.isFinished
    })
    readonly property string contextKey: profileId + ":" + privateMode
    onContextKeyChanged: if (visible)
                             close()
    width: Math.max(1, Math.min(370 * uiScale, app.width - 24))
    height: Math.min((120 + Math.max(76, Math.min(4, visibleDownloads.length) * 76)) * uiScale, Math.max(
                         1, app.height - 115 * uiScale))
    x: parent.width - width / uiScale
    y: parent.height + 5
    margins: 8
    padding: 0
    focus: true
    closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside
    enter: PopupFade {
        motionTheme: panel.app.theme
    }
    exit: PopupFade {
        motionTheme: panel.app.theme
        entering: false
    }
    background: Rectangle {
        radius: 10 * panel.uiScale
        color: panel.app.theme.toolbar
        border.color: panel.app.theme.border
    }
    contentItem: Item {
        Item {
            width: parent.width / panel.uiScale
            height: parent.height / panel.uiScale
            scale: panel.uiScale
            transformOrigin: Item.TopLeft
            ColumnLayout {
                anchors.fill: parent
                anchors.margins: 12
                spacing: 8
                RowLayout {
                    Layout.fillWidth: true
                    Icon {
                        tint: panel.app.theme.ink
                        name: "download"
                        Layout.preferredWidth: 20
                        Layout.preferredHeight: 20
                    }
                    Text {
                        text: qsTranslate("OrielUI", "Pobrane pliki")
                        color: panel.app.theme.ink
                        font.pixelSize: 16
                        font.weight: Font.DemiBold
                        Layout.fillWidth: true
                    }
                    IconButton {
                        motionTheme: panel.app.theme
                        glyph: "close"
                        label: qsTranslate("OrielUI", "Zamknij panel pobierania")
                        implicitWidth: 26
                        implicitHeight: 26
                        padding: 6
                        onClicked: panel.close()
                    }
                }
                Rectangle {
                    Layout.fillWidth: true
                    Layout.preferredHeight: 1
                    color: panel.app.theme.divider
                }
                Text {
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    visible: panel.visibleDownloads.length === 0
                    text: qsTranslate("OrielUI", "Brak pobrań w tej sesji.")
                    color: panel.app.theme.muted
                    font.pixelSize: 13
                    horizontalAlignment: Text.AlignHCenter
                    verticalAlignment: Text.AlignVCenter
                    wrapMode: Text.WordWrap
                }
                ListView {
                    id: downloadList
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    visible: panel.visibleDownloads.length > 0
                    clip: true
                    spacing: 4
                    model: panel.visible ? panel.visibleDownloads : []
                    boundsBehavior: Flickable.StopAtBounds
                    ScrollBar.vertical: ScrollBar {
                        policy: ScrollBar.AsNeeded
                    }
                    delegate: Rectangle {
                        id: row
                        required property var modelData
                        readonly property var request: modelData.request
                        readonly property bool finished: !request || request.isFinished
                        readonly property bool completed: !!request && request.state
                                                          === WebEngineDownloadRequest.DownloadCompleted
                        width: Math.max(0, downloadList.width - 8)
                        height: 72
                        radius: 7
                        color: !row.completed ? panel.app.theme.address : tileHit.pressed
                                                ? panel.app.theme.listPressed :
                                                  tileHit.containsMouse || row.activeFocus
                                                  ? panel.app.theme.listHover :
                                                    panel.app.theme.address
                        border.width: row.completed && row.activeFocus ? 1 : 0
                        border.color: panel.app.theme.accent
                        activeFocusOnTab: row.completed
                        Accessible.role: row.completed ? Accessible.Button : Accessible.Pane
                        Accessible.name: row.completed ? qsTranslate("OrielUI", "Otwórz ")
                                                         + row.request.downloadFileName :
                                                         qsTranslate("OrielUI", "Pobieranie")
                        Accessible.onPressAction: if (row.completed)
                                                      row.openDownloadedFile()
                        function openDownloadedFile() {
                            if (!panel.visible || !completed || modelData.profileId
                                    !== panel.profileId || !!modelData.privateMode
                                    !== panel.privateMode)
                                return
                            var directory = request.downloadDirectory || ""
                            var name = request.downloadFileName || ""
                            if (!directory.startsWith("/") || !name || name === "." || name === ".."
                                    || name.indexOf("/") !== -1) {
                                panel.app.toast(qsTranslate("OrielUI",
                                                            "Nie można otworzyć pobranego pliku."))
                                return
                            }
                            var filePath = directory.replace(/\/+$/, "") + "/" + name
                            if (Qt.openUrlExternally(panel.app.localFileUrl(filePath)))
                                panel.close()
                            else
                                panel.app.toast(qsTranslate("OrielUI",
                                                            "Nie udało się otworzyć pobranego pliku."))
                        }
                        Keys.onReturnPressed: function (event) {
                            event.accepted = row.activeFocus && row.completed
                            if (event.accepted)
                                row.openDownloadedFile()
                        }
                        Keys.onEnterPressed: function (event) {
                            event.accepted = row.activeFocus && row.completed
                            if (event.accepted)
                                row.openDownloadedFile()
                        }
                        Keys.onSpacePressed: function (event) {
                            event.accepted = row.activeFocus && row.completed
                            if (event.accepted)
                                row.openDownloadedFile()
                        }
                        // Under the existing action buttons so they consume their own clicks.
                        // Flickable may steal a drag; dragging the list never opens a file.
                        MouseArea {
                            id: tileHit
                            anchors.fill: parent
                            enabled: row.completed
                            hoverEnabled: true
                            acceptedButtons: Qt.LeftButton
                            cursorShape: Qt.PointingHandCursor
                            onClicked: row.openDownloadedFile()
                        }
                        ColumnLayout {
                            anchors.fill: parent
                            anchors.margins: 8
                            spacing: 4
                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 5
                                Icon {
                                    tint: panel.app.theme.ink
                                    name: row.completed ? "check" : "download"
                                    Layout.preferredWidth: 15
                                    Layout.preferredHeight: 15
                                }
                                Text {
                                    id: fileName
                                    Layout.fillWidth: true
                                    Layout.minimumWidth: 0
                                    text: row.request ? row.request.downloadFileName : qsTranslate(
                                                            "OrielUI", "Pobrany plik")
                                    color: panel.app.theme.ink
                                    font.pixelSize: 12
                                    textFormat: Text.PlainText
                                    elide: Text.ElideMiddle
                                    ToolTip.visible: nameHover.hovered && truncated
                                    ToolTip.text: text
                                    ToolTip.delay: 500
                                    HoverHandler {
                                        id: nameHover
                                    }
                                }
                                IconButton {
                                    motionTheme: panel.app.theme
                                    visible: !row.finished
                                    enabled: !row.finished
                                    glyph: row.request && row.request.isPaused ? "play" : "pause"
                                    label: row.request && row.request.isPaused ? qsTranslate(
                                                                                     "OrielUI",
                                                                                     "Wznów") :
                                                                                 qsTranslate(
                                                                                     "OrielUI",
                                                                                     "Wstrzymaj")
                                    implicitWidth: 24
                                    implicitHeight: 24
                                    padding: 5
                                    onClicked: if (row.request && !row.finished) {
                                                   if (row.request.isPaused)
                                                       row.request.resume()
                                                   else
                                                       row.request.pause()
                                               }
                                }
                                IconButton {
                                    motionTheme: panel.app.theme
                                    visible: !row.finished
                                    enabled: !row.finished
                                    glyph: "close"
                                    label: qsTranslate("OrielUI", "Anuluj pobieranie")
                                    implicitWidth: 24
                                    implicitHeight: 24
                                    padding: 5
                                    onClicked: if (row.request && !row.finished)
                                                   row.request.cancel()
                                }
                                IconButton {
                                    motionTheme: panel.app.theme
                                    visible: row.completed
                                    enabled: row.completed
                                    glyph: "folder"
                                    label: qsTranslate("OrielUI", "Pokaż folder")
                                    implicitWidth: 24
                                    implicitHeight: 24
                                    padding: 5
                                    onClicked: if (row.completed && row.request.downloadDirectory)
                                                   Qt.openUrlExternally(panel.app.localFileUrl(
                                                                            row.request.downloadDirectory))
                                }
                            }
                            Rectangle {
                                Layout.fillWidth: true
                                Layout.preferredHeight: 4
                                radius: 2
                                color: panel.app.theme.border
                                visible: !row.finished
                                Rectangle {
                                    width: parent.width * (row.request && row.request.totalBytes > 0
                                                           ? Math.max(0, Math.min(1,
                                                                                  row.request.receivedBytes
                                                                                  / row.request.totalBytes)) :
                                                             0)
                                    height: parent.height
                                    radius: 2
                                    color: panel.app.theme.accent
                                }
                            }
                            Text {
                                Layout.fillWidth: true
                                text: row.request ? panel.app.downloads.stateText(row.request)
                                                    + " · " + panel.app.downloads.bytes(
                                                        row.request.receivedBytes) + (
                                                        row.request.totalBytes > 0 ? " / "
                                                                                     + panel.app.downloads.bytes(
                                                                                         row.request.totalBytes) :
                                                                                     "") : qsTranslate(
                                                        "OrielUI", "Niedostępne")
                                color: panel.app.theme.muted
                                font.pixelSize: 11
                                textFormat: Text.PlainText
                                elide: Text.ElideRight
                            }
                        }
                    }
                }
                Rectangle {
                    Layout.fillWidth: true
                    Layout.preferredHeight: 1
                    color: panel.app.theme.divider
                }
                OrielListItem {
                    motionTheme: panel.app.theme
                    Layout.fillWidth: true
                    Layout.preferredHeight: 32
                    text: qsTranslate("OrielUI", "Wszystkie pobrania")
                    onClicked: {
                        panel.close()
                        panel.app.act("route", {
                                          route: "downloads"
                                      })
                    }
                }
            }
        }
    }
}
