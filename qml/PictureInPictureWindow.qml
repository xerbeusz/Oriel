pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Window {
    id: player
    required property var app
    property alias videoHost: videoHostItem
    property real aspect: 16 / 9
    property bool requestOutstanding: false
    property int generation: 0
    property double lastRequest: 0
    width: 420
    height: 292
    minimumWidth: 260
    minimumHeight: 180
    visible: false
    title: qsTranslate("OrielUI", "Oriel — Picture in Picture")
    // Do not use Qt.Tool: macOS tool windows normally hide when the app deactivates.
    flags: Qt.Window | Qt.WindowStaysOnTopHint
    transientParent: null
    color: "#292c2b"

    function prepareWindow(ratio) {
        generation++
        requestOutstanding = false
        aspect = Math.max(0.55, Math.min(3.2, Number(ratio) || 16 / 9))
        width = aspect < 1 ? 290 : 420
        height = Math.round(Math.min(540, width / aspect) + 76)
        x = Math.round(app.x + app.width - width - 24)
        y = Math.round(Math.max(app.y + 24, app.y + app.height - height - 54))
    }
    function fitVideo() {
        var source = app.pipSurface
        if (!source || source.parent !== videoHostItem)
            return
        source.x = 0
        source.y = 0
        source.width = Math.max(1, videoHostItem.width)
        source.height = Math.max(1, videoHostItem.height)
    }
    function checkVideo(action) {
        if (!visible || !app.pipSurface)
            return
        if (requestOutstanding && action !== "toggle") {
            if (Date.now() - lastRequest > 5000)
                app.closePictureInPicture(false)
            return
        }
        if (requestOutstanding)
            return
        const owner = app.pipSurface
        const token = ++generation
        requestOutstanding = true
        lastRequest = Date.now()
        owner.pipControl(action, function (result) {
            if (token !== player.generation || !player.visible || player.app.pipSurface !== owner)
                return
            player.requestOutstanding = false
            if (!result || !result.ok) {
                player.app.closePictureInPicture(false)
                return
            }
            player.app.pipPaused = !!result.paused
        })
    }
    onVisibleChanged: {
        if (!visible) {
            generation++
            requestOutstanding = false
        } else
            Qt.callLater(function () {
                player.checkVideo("status")
            })
    }
    onClosing: function (event) {
        if (app.pipSurface) {
            event.accepted = false
            app.closePictureInPicture(false)
        }
    }
    Timer {
        interval: 1000
        running: player.visible && !!player.app.pipSurface
        repeat: true
        onTriggered: player.checkVideo("status")
    }
    ColumnLayout {
        anchors.fill: parent
        anchors.margins: 5
        spacing: 4
        RowLayout {
            Layout.fillWidth: true
            Layout.preferredHeight: 30
            Layout.leftMargin: 7
            Layout.rightMargin: 2
            spacing: 8
            Icon {
                name: "pip"
                tint: "#b8cbb7"
                Layout.preferredWidth: 15
                Layout.preferredHeight: 15
            }
            Text {
                text: qsTranslate("OrielUI", "Picture in Picture")
                color: "#e8ebe3"
                font.pixelSize: 12
                font.weight: Font.DemiBold
            }
            Item {
                Layout.fillWidth: true
            }
            IconButton {
                motionTheme: player.app.theme
                dark: true
                glyph: "window"
                label: qsTranslate("OrielUI", "Wróć do karty")
                onClicked: player.app.closePictureInPicture(true)
                implicitWidth: 28
                implicitHeight: 28
                padding: 6
            }
            IconButton {
                motionTheme: player.app.theme
                dark: true
                glyph: "close"
                label: qsTranslate("OrielUI", "Zamknij Picture in Picture")
                onClicked: player.app.closePictureInPicture(false)
                implicitWidth: 28
                implicitHeight: 28
                padding: 6
            }
        }
        Rectangle {
            id: videoHostItem
            Layout.fillWidth: true
            Layout.fillHeight: true
            color: "#111111"
            clip: true
            onWidthChanged: player.fitVideo()
            onHeightChanged: player.fitVideo()
        }
        RowLayout {
            Layout.fillWidth: true
            Layout.preferredHeight: 28
            Layout.leftMargin: 5
            Layout.rightMargin: 7
            IconButton {
                motionTheme: player.app.theme
                dark: true
                glyph: player.app.pipPaused ? "play" : "pause"
                label: player.app.pipPaused ? qsTranslate("OrielUI", "Odtwórz") : qsTranslate(
                                                  "OrielUI", "Wstrzymaj")
                onClicked: player.checkVideo("toggle")
                enabled: !player.requestOutstanding
                implicitWidth: 28
                implicitHeight: 28
                padding: 6
            }
            Text {
                Layout.fillWidth: true
                text: player.app.pipSurface ? player.app.originForUrl(
                                                  player.app.pipSurface.tabState.url) : ""
                color: "#c4cfc2"
                font.pixelSize: 11
                elide: Text.ElideRight
                textFormat: Text.PlainText
            }
            Text {
                visible: !!player.app.pipSurface && !!player.app.pipSurface.tabState.private
                text: qsTranslate("OrielUI", "Prywatna")
                color: "#b9c8b8"
                font.pixelSize: 10
            }
        }
    }
}
