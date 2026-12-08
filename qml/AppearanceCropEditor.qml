pragma ComponentBehavior: Bound
import QtQuick
import "UiText.js" as UiText
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Shapes
import QtQuick.Dialogs as Dialogs
import Oriel.Appearance 1.0

Item {
    id: editor
    required property var app
    width: 0
    height: 0
    property string profileId: ""
    property string kind: ""
    property var prepared: null
    property string message: ""
    property real centerX: 0.5
    property real centerY: 0.5
    property real zoom: 1
    readonly property bool avatar: kind === "avatar"
    readonly property bool validContext: !!profileId && profileId === app.state.active_profile
    function choose(assetKind) {
        if (cropDialog.visible || !app.state.active_profile || !app.appearanceRoot)
            return
        profileId = app.state.active_profile
        kind = assetKind
        filePicker.open()
    }
    function forgetPreview() {
        if (prepared && prepared.token)
            AppearanceImages.cancel(prepared.token)
        prepared = null
        message = ""
        profileId = ""
        kind = ""
    }
    function resetAsset(assetKind) {
        const profile = app.state.active_profile
        if (!profile || !String(app.appearanceAsset(profile, assetKind)))
            return
        if (!AppearanceImages.reset(app.appearanceRoot, profile, assetKind)) {
            app.toast(qsTranslate("OrielUI", "Nie udało się przywrócić domyślnego obrazu."))
            return
        }
        if (assetKind === "wallpaper" && app.homeWallpaper === "custom")
            app.homeWallpaper = "follow"
    }
    function saveCrop() {
        if (!validContext || !prepared || cropImage.status !== Image.Ready)
            return
        const result = AppearanceImages.commit(app.appearanceRoot, profileId, kind, prepared.token, viewport.actualCenterX, viewport.actualCenterY, zoom)
        if (!result.ok) {
            message = UiText.error(result.error) || qsTranslate("OrielUI", "Nie udało się zapisać obrazu.")
            return
        }
        if (kind === "wallpaper")
            app.homeWallpaper = "custom"
        const wasAvatar = avatar
        cropDialog.close()
        app.toast(wasAvatar ? qsTranslate("OrielUI", "Zapisano zdjęcie profilu.") : qsTranslate("OrielUI", "Zapisano tapetę strony startowej."))
    }
    Connections {
        target: editor.app
        function onStateChanged() {
            if (editor.profileId && !editor.validContext) {
                if (cropDialog.visible)
                    cropDialog.close()
                if (filePicker.visible)
                    filePicker.close()
                editor.forgetPreview()
            }
        }
    }
    Component.onDestruction: if (prepared && prepared.token)
        AppearanceImages.cancel(prepared.token)
    Dialogs.FileDialog {
        id: filePicker
        title: editor.avatar ? qsTranslate("OrielUI", "Wybierz zdjęcie profilu") : qsTranslate("OrielUI", "Wybierz własną tapetę")
        fileMode: Dialogs.FileDialog.OpenFile
        nameFilters: [qsTranslate("OrielUI", "Obrazy (*.png *.jpg *.jpeg *.webp)")]
        onAccepted: {
            if (!editor.validContext) {
                editor.forgetPreview()
                return
            }
            const result = AppearanceImages.prepare(selectedFile, editor.profileId, editor.kind)
            if (!result.ok) {
                editor.app.toast(UiText.error(result.error) || qsTranslate("OrielUI", "Nie udało się odczytać obrazu."))
                editor.forgetPreview()
                return
            }
            editor.prepared = result
            editor.centerX = 0.5
            editor.centerY = 0.5
            editor.zoom = 1
            editor.message = ""
            cropDialog.open()
        }
        onRejected: editor.forgetPreview()
    }
    OrielDialog {
        id: cropDialog
        app: editor.app
        glyph: editor.avatar ? "key" : "window"
        parent: Overlay.overlay
        anchors.centerIn: parent
        width: Math.max(1, Math.min(620 * editor.app.uiScale, parent ? parent.width - 32 : 620))
        modal: true
        focus: true
        closePolicy: Popup.NoAutoClose
        title: editor.avatar ? qsTranslate("OrielUI", "Kadruj zdjęcie profilu") : qsTranslate("OrielUI", "Kadruj tapetę")
        padding: 16
        spacing: 8
        onClosed: editor.forgetPreview()
        // Preview files are still discarded by the original onClosed handler.
        enter: PopupFade {
            motionTheme: editor.app.theme
            zooming: true
        }
        exit: PopupFade {
            motionTheme: editor.app.theme
            entering: false
            zooming: true
        }
        contentItem: ColumnLayout {
            spacing: 10
            RowLayout {
                Layout.fillWidth: true
                Text {
                    Layout.fillWidth: true
                    text: qsTranslate("OrielUI", "Przeciągnij obraz, aby wybrać kadr.")
                    color: editor.app.theme.muted
                    font.pixelSize: 12
                    wrapMode: Text.WordWrap
                }
                Rectangle {
                    Layout.preferredWidth: ratioLabel.implicitWidth + 18
                    Layout.preferredHeight: 24
                    radius: 7
                    color: editor.app.theme.subtle
                    border.color: editor.app.theme.border
                    Text {
                        id: ratioLabel
                        anchors.centerIn: parent
                        text: editor.avatar ? "1:1" : "16:9"
                        color: editor.app.theme.ink
                        font.pixelSize: 11
                        font.weight: Font.DemiBold
                    }
                }
            }
            Rectangle {
                id: viewport
                Layout.alignment: Qt.AlignHCenter
                Layout.preferredWidth: Math.max(100, Math.min(cropDialog.availableWidth, editor.avatar ? 270 : 580, editor.avatar ? editor.app.height * 0.38 : editor.app.height * 0.38 * 16 / 9))
                Layout.preferredHeight: width / (editor.avatar ? 1 : 16 / 9)
                color: "#151515"
                clip: true
                activeFocusOnTab: true
                Accessible.name: qsTranslate("OrielUI", "Obszar kadrowania obrazu")
                Accessible.description: qsTranslate("OrielUI", "Przeciągnij lub użyj strzałek, aby przesunąć obraz.")
                readonly property real originalWidth: editor.prepared ? editor.prepared.width : 1
                readonly property real originalHeight: editor.prepared ? editor.prepared.height : 1
                readonly property real displayScale: Math.max(width / originalWidth, height / originalHeight) * editor.zoom
                readonly property real halfX: Math.min(0.5, width / Math.max(1, 2 * originalWidth * displayScale))
                readonly property real halfY: Math.min(0.5, height / Math.max(1, 2 * originalHeight * displayScale))
                readonly property real actualCenterX: Math.max(halfX, Math.min(1 - halfX, editor.centerX))
                readonly property real actualCenterY: Math.max(halfY, Math.min(1 - halfY, editor.centerY))
                Image {
                    id: cropImage
                    source: editor.prepared ? editor.prepared.url : ""
                    asynchronous: true
                    cache: false
                    smooth: true
                    fillMode: Image.Stretch
                    width: viewport.originalWidth * viewport.displayScale
                    height: viewport.originalHeight * viewport.displayScale
                    x: viewport.width / 2 - viewport.actualCenterX * width
                    y: viewport.height / 2 - viewport.actualCenterY * height
                }
                // Draw the circular crop matte on top of the original preview,
                // not into the image; commit uses the unchanged crop geometry.
                Shape {
                    anchors.fill: parent
                    visible: editor.avatar && cropImage.status === Image.Ready
                    preferredRendererType: Shape.CurveRenderer
                    ShapePath {
                        fillColor: "#B0000000"
                        strokeColor: "transparent"
                        fillRule: ShapePath.OddEvenFill
                        PathSvg {
                            path: "M0 0 H" + viewport.width + " V" + viewport.height + " H0 Z M0 " + viewport.height / 2 + " A" + viewport.width / 2 + " " + viewport.height / 2 + " 0 1 0 " + viewport.width + " " + viewport.height / 2 + " A" + viewport.width / 2 + " " + viewport.height / 2 + " 0 1 0 0 " + viewport.height / 2 + " Z"
                        }
                    }
                }
                Item {
                    anchors.fill: parent
                    visible: !editor.avatar && cropImage.status === Image.Ready
                    opacity: 0.50
                    Repeater {
                        model: 2
                        Rectangle {
                            required property int index
                            x: viewport.width * (index + 1) / 3
                            width: 1
                            height: viewport.height
                            color: "white"
                        }
                    }
                    Repeater {
                        model: 2
                        Rectangle {
                            required property int index
                            y: viewport.height * (index + 1) / 3
                            height: 1
                            width: viewport.width
                            color: "white"
                        }
                    }
                }
                Rectangle {
                    anchors.fill: parent
                    radius: editor.avatar ? width / 2 : 0
                    color: "transparent"
                    border.width: viewport.activeFocus ? 3 : 2
                    border.color: "#FFFFFF"
                    visible: cropImage.status === Image.Ready
                }
                Repeater {
                    model: editor.avatar || cropImage.status !== Image.Ready ? 0 : 4
                    Item {
                        required property int index
                        width: 15
                        height: 15
                        x: index % 2 === 0 ? 1 : viewport.width - width - 1
                        y: index < 2 ? 1 : viewport.height - height - 1
                        Rectangle {
                            width: parent.width
                            height: 3
                            y: parent.index < 2 ? 0 : parent.height - height
                            color: "white"
                        }
                        Rectangle {
                            height: parent.height
                            width: 3
                            x: parent.index % 2 === 0 ? 0 : parent.width - width
                            color: "white"
                        }
                    }
                }
                BusyIndicator {
                    anchors.centerIn: parent
                    running: cropImage.status === Image.Loading
                    visible: running
                }
                MouseArea {
                    anchors.fill: parent
                    enabled: cropImage.status === Image.Ready
                    acceptedButtons: Qt.LeftButton
                    preventStealing: true
                    cursorShape: pressed ? Qt.ClosedHandCursor : Qt.OpenHandCursor
                    property real startX: 0
                    property real startY: 0
                    property real initialX: 0.5
                    property real initialY: 0.5
                    onPressed: function (mouse) {
                        viewport.forceActiveFocus()
                        startX = mouse.x
                        startY = mouse.y
                        initialX = viewport.actualCenterX
                        initialY = viewport.actualCenterY
                    }
                    onPositionChanged: function (mouse) {
                        if (!pressed)
                            return
                        editor.centerX = Math.max(viewport.halfX, Math.min(1 - viewport.halfX, initialX - (mouse.x - startX) / Math.max(1, cropImage.width)))
                        editor.centerY = Math.max(viewport.halfY, Math.min(1 - viewport.halfY, initialY - (mouse.y - startY) / Math.max(1, cropImage.height)))
                    }
                }
                Keys.onPressed: function (event) {
                    if (cropImage.status !== Image.Ready)
                        return
                    const step = event.modifiers & Qt.ShiftModifier ? 0.10 : 0.025
                    let x = actualCenterX, y = actualCenterY
                    if (event.key === Qt.Key_Left)
                        x -= step
                    else if (event.key === Qt.Key_Right)
                        x += step
                    else if (event.key === Qt.Key_Up)
                        y -= step
                    else if (event.key === Qt.Key_Down)
                        y += step
                    else
                        return
                    editor.centerX = Math.max(halfX, Math.min(1 - halfX, x))
                    editor.centerY = Math.max(halfY, Math.min(1 - halfY, y))
                    event.accepted = true
                }
            }
            Rectangle {
                Layout.fillWidth: true
                implicitHeight: zoomControls.implicitHeight + 16
                radius: 10
                color: editor.app.theme.field
                border.color: editor.app.theme.border
                ColumnLayout {
                    id: zoomControls
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.top: parent.top
                    anchors.margins: 8
                    spacing: 3
                    RowLayout {
                        Layout.fillWidth: true
                        Text {
                            text: qsTranslate("OrielUI", "Przybliżenie")
                            color: editor.app.theme.ink
                            font.pixelSize: 12
                            font.weight: Font.DemiBold
                        }
                        Item {
                            Layout.fillWidth: true
                        }
                        Text {
                            text: Math.round(editor.zoom * 100) + "%"
                            color: editor.app.theme.muted
                            font.pixelSize: 12
                            font.weight: Font.Medium
                        }
                    }
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 5
                        IconButton {
                            motionTheme: editor.app.theme
                            glyph: "zoomOut"
                            label: qsTranslate("OrielUI", "Zmniejsz przybliżenie")
                            enabled: cropImage.status === Image.Ready && editor.zoom > 1
                            onClicked: {
                                editor.centerX = viewport.actualCenterX
                                editor.centerY = viewport.actualCenterY
                                editor.zoom = Math.max(1, editor.zoom - 0.1)
                            }
                        }
                        Slider {
                            Layout.fillWidth: true
                            from: 1
                            to: 4
                            stepSize: 0.01
                            value: editor.zoom
                            Accessible.name: qsTranslate("OrielUI", "Przybliżenie obrazu")
                            enabled: cropImage.status === Image.Ready
                            onMoved: {
                                editor.centerX = viewport.actualCenterX
                                editor.centerY = viewport.actualCenterY
                                editor.zoom = value
                            }
                        }
                        IconButton {
                            motionTheme: editor.app.theme
                            glyph: "zoomIn"
                            label: qsTranslate("OrielUI", "Zwiększ przybliżenie")
                            enabled: cropImage.status === Image.Ready && editor.zoom < 4
                            onClicked: {
                                editor.centerX = viewport.actualCenterX
                                editor.centerY = viewport.actualCenterY
                                editor.zoom = Math.min(4, editor.zoom + 0.1)
                            }
                        }
                    }
                }
            }
            Text {
                Layout.fillWidth: true
                visible: !!editor.message || cropImage.status === Image.Error
                text: editor.message || qsTranslate("OrielUI", "Nie udało się wyświetlić podglądu.")
                textFormat: Text.PlainText
                color: editor.app.theme.danger
                wrapMode: Text.WordWrap
            }
        }
        footer: Item {
            implicitHeight: cropActions.implicitHeight + 24
            RowLayout {
                id: cropActions
                anchors.fill: parent
                anchors.margins: 12
                spacing: 8
                OrielAction {
                    motionTheme: editor.app.theme
                    text: qsTranslate("OrielUI", "Wyśrodkuj")
                    onClicked: {
                        editor.centerX = 0.5
                        editor.centerY = 0.5
                        editor.zoom = 1
                    }
                }
                Item {
                    Layout.fillWidth: true
                }
                OrielAction {
                    motionTheme: editor.app.theme
                    text: qsTranslate("OrielUI", "Anuluj")
                    onClicked: cropDialog.close()
                }
                OrielAction {
                    motionTheme: editor.app.theme
                    primary: true
                    text: qsTranslate("OrielUI", "Zastosuj")
                    enabled: editor.validContext && cropImage.status === Image.Ready
                    onClicked: editor.saveCrop()
                }
            }
        }
    }
}
