pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Dialogs as NativeDialogs
import QtWebEngine

Popup {
    id: panel
    required property var app
    readonly property var owner: app.extensionProfile || null
    readonly property var manager: owner ? owner.extensions : null
    readonly property bool supported: !!manager && manager.available
    property var approval: null
    property var popupOwner: null
    property int popupTabId: -1
    property string popupUrl: ""
    readonly property int currentTabId: app.activeSurface ? app.activeSurface.extensionTabId : -1
    onCurrentTabIdChanged: actionPopup.close()
    readonly property real uiScale: app.uiScale
    width: Math.min(440 * uiScale, app.width - 24)
    height: Math.min(620 * uiScale, app.height - 110 * uiScale)
    x: parent.width - width / uiScale
    y: parent.height + 5
    padding: 14 * uiScale
    focus: true
    popupType: Popup.Item
    closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside
    onOwnerChanged: {
        approval = null
        close()
        actionPopup.close()
        packageDialog.owner = null
        packageDialog.close()
    }
    onAboutToHide: approval = null
    onAboutToShow: actionPopup.close()
    function review(id) {
        if (!supported || manager.busy)
            return
        const details = manager.details(id)
        if (details.id === id)
            approval = details
    }
    function popup() {
        open()
    }
    function choosePackage() {
        if (!supported || manager.busy)
            return
        packageDialog.owner = owner
        packageDialog.open()
    }
    function closeAll() {
        close()
        actionPopup.close()
    }
    enter: PopupFade {
        motionTheme: panel.app.theme
    }
    exit: PopupFade {
        motionTheme: panel.app.theme
        entering: false
    }
    background: Rectangle {
        radius: 12 * panel.uiScale
        color: panel.app.theme.toolbar
        border.color: panel.app.theme.border
    }
    contentItem: ColumnLayout {
        spacing: 10 * panel.uiScale
        RowLayout {
            Layout.fillWidth: true
            Text {
                Layout.fillWidth: true
                text: qsTranslate("OrielUI", "Rozszerzenia")
                color: panel.app.theme.ink
                font.pixelSize: 17 * panel.uiScale
                font.weight: Font.DemiBold
            }
            IconButton {
                motionTheme: panel.app.theme
                glyph: "close"
                label: qsTranslate("OrielUI", "Zamknij")
                onClicked: panel.close()
            }
        }
        Text {
            Layout.fillWidth: true
            visible: !panel.supported
            text: panel.owner && panel.owner.orielPrivate ? qsTranslate("OrielUI", "Rozszerzenia są dostępne w zwykłych kartach tego profilu.") : qsTranslate("OrielUI", "Ta wersja silnika nie ma obsługi rozszerzeń Oriela.")
            wrapMode: Text.WordWrap
            color: panel.app.theme.muted
            font.pixelSize: 13 * panel.uiScale
        }
        Text {
            Layout.fillWidth: true
            visible: panel.supported && !panel.approval
            text: qsTranslate("OrielUI", "Rozszerzenia należą do bieżącego profilu i kontenera.")
            wrapMode: Text.WordWrap
            color: panel.app.theme.muted
            font.pixelSize: 12 * panel.uiScale
        }
        ListView {
            id: extensionsList
            Layout.fillWidth: true
            Layout.fillHeight: true
            visible: panel.supported && !panel.approval
            clip: true
            model: panel.visible && panel.supported ? panel.manager.entries : []
            spacing: 3 * panel.uiScale
            ScrollBar.vertical: ScrollBar {}
            delegate: RowLayout {
                id: entry
                required property var modelData
                width: extensionsList.width
                property var actionState: panel.manager.action(modelData.id, panel.app.activeSurface ? panel.app.activeSurface.extensionTabId : -1)
                Connections {
                    target: panel.manager
                    function onActionChanged(id, tabId) {
                        if (id === entry.modelData.id && (tabId < 0 || (panel.app.activeSurface && tabId === panel.app.activeSurface.extensionTabId)))
                            entry.actionState = panel.manager.action(id, panel.app.activeSurface ? panel.app.activeSurface.extensionTabId : -1)
                    }
                }
                OrielListItem {
                    Layout.fillWidth: true
                    implicitHeight: 48 * panel.uiScale
                    motionTheme: panel.app.theme
                    enabled: entry.modelData.enabled && entry.actionState.enabled !== false
                    Accessible.name: entry.modelData.name
                    onClicked: panel.manager.trigger(entry.modelData.id, panel.app.activeSurface ? panel.app.activeSurface.extensionTabId : -1)
                    contentItem: RowLayout {
                        spacing: 10 * panel.uiScale
                        Item {
                            Layout.preferredWidth: 24 * panel.uiScale
                            Layout.preferredHeight: 24 * panel.uiScale
                            Image {
                                anchors.fill: parent
                                source: entry.actionState.iconUrl || ""
                                fillMode: Image.PreserveAspectFit
                                sourceSize: Qt.size(32, 32)
                            }
                            HoverGlyph {
                                anchors.centerIn: parent
                                visible: !entry.actionState.iconUrl
                                name: "puzzle"
                                motionTheme: panel.app.theme
                                tint: panel.app.theme.ink
                            }
                        }
                        Text {
                            Layout.fillWidth: true
                            text: entry.modelData.name
                            textFormat: Text.PlainText
                            elide: Text.ElideRight
                            color: panel.app.theme.ink
                            font.pixelSize: 13 * panel.uiScale
                        }
                        Text {
                            visible: !!entry.actionState.badgeText
                            text: entry.actionState.badgeText || ""
                            textFormat: Text.PlainText
                            color: panel.app.theme.accent
                            font.pixelSize: 11 * panel.uiScale
                            elide: Text.ElideRight
                            Layout.maximumWidth: 50 * panel.uiScale
                        }
                    }
                }
                Switch {
                    checked: entry.modelData.enabled
                    enabled: !panel.manager.busy
                    Accessible.name: qsTranslate("OrielUI", "Włącz rozszerzenie: %1").arg(entry.modelData.name)
                    onToggled: {
                        if (entry.modelData.enabled)
                            panel.manager.setEnabled(entry.modelData.id, false)
                        else
                            panel.review(entry.modelData.id)
                        checked = entry.modelData.enabled
                    }
                }
                IconButton {
                    motionTheme: panel.app.theme
                    glyph: "trash"
                    label: qsTranslate("OrielUI", "Usuń rozszerzenie: %1").arg(entry.modelData.name)
                    enabled: !panel.manager.busy
                    onClicked: panel.manager.uninstall(entry.modelData.id)
                }
            }
            Text {
                anchors.fill: parent
                anchors.topMargin: 20 * panel.uiScale
                visible: extensionsList.count === 0
                text: qsTranslate("OrielUI", "Nie zainstalowano jeszcze rozszerzeń.")
                wrapMode: Text.WordWrap
                horizontalAlignment: Text.AlignHCenter
                color: panel.app.theme.muted
                font.pixelSize: 13 * panel.uiScale
            }
        }
        ColumnLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            visible: !!panel.approval
            Text {
                Layout.fillWidth: true
                text: panel.approval ? qsTranslate("OrielUI", "Włączyć %1?").arg(panel.approval.name) : ""
                textFormat: Text.PlainText
                wrapMode: Text.WordWrap
                color: panel.app.theme.ink
                font.pixelSize: 15 * panel.uiScale
                font.weight: Font.DemiBold
            }
            Text {
                Layout.fillWidth: true
                text: qsTranslate("OrielUI", "Rozszerzenie żąda następujących uprawnień i dostępu do witryn:")
                wrapMode: Text.WordWrap
                color: panel.app.theme.muted
                font.pixelSize: 12 * panel.uiScale
            }
            ScrollView {
                Layout.fillWidth: true
                Layout.fillHeight: true
                contentWidth: availableWidth
                Text {
                    width: parent.width
                    text: panel.approval ? panel.approval.permissions.concat(panel.approval.hosts).join("\n") : ""
                    textFormat: Text.PlainText
                    wrapMode: Text.WrapAnywhere
                    color: panel.app.theme.ink
                    font.pixelSize: 13 * panel.uiScale
                }
            }
            RowLayout {
                Button {
                    text: qsTranslate("OrielUI", "Anuluj")
                    onClicked: panel.approval = null
                }
                Button {
                    objectName: "orielEnableExtension"
                    property var pressedApproval: null
                    text: qsTranslate("OrielUI", "Włącz")
                    highlighted: true
                    enabled: panel.supported && !panel.manager.busy
                    onPressed: pressedApproval = panel.approval ? {
                        owner: panel.owner,
                        details: panel.approval
                    } : null
                    onCanceled: pressedApproval = null
                    onClicked: {
                        const ticket = pressedApproval
                        pressedApproval = null
                        if (!ticket || ticket.owner !== panel.owner || ticket.details !== panel.approval || !panel.supported || panel.manager.busy)
                            return
                        panel.approval = null
                        ticket.owner.extensions.setEnabled(ticket.details.id, true)
                    }
                }
            }
        }
        ColumnLayout {
            Layout.fillWidth: true
            visible: panel.supported && !panel.approval
            enabled: panel.supported && !panel.manager.busy
            RowLayout {
                Layout.fillWidth: true
                TextField {
                    id: storeAddress
                    Layout.fillWidth: true
                    placeholderText: qsTranslate("OrielUI", "Link z Chrome Web Store")
                    Accessible.name: placeholderText
                    selectByMouse: true
                    onAccepted: panel.manager.installFromStore(text)
                }
                Button {
                    text: qsTranslate("OrielUI", "Zainstaluj")
                    enabled: storeAddress.text.trim().length > 0
                    onClicked: panel.manager.installFromStore(storeAddress.text)
                }
            }
            RowLayout {
                Button {
                    objectName: "orielMindcapInstall"
                    text: qsTranslate("OrielUI", "Dodaj MindCap")
                    onClicked: panel.manager.installFromStore("ifgkmglgfhghfahmcdnjfoocemjibkjg")
                }
                Button {
                    text: qsTranslate("OrielUI", "Z pliku…")
                    onClicked: panel.choosePackage()
                }
                Button {
                    text: "Chrome Web Store"
                    flat: true
                    onClicked: {
                        panel.owner.extensionCreateTab({
                            url: "https://chromewebstore.google.com/"
                        })
                        panel.close()
                    }
                }
            }
        }
        Text {
            Layout.fillWidth: true
            visible: panel.supported && (panel.manager.busy || !!panel.manager.status)
            text: panel.supported ? panel.manager.busy ? qsTranslate("OrielUI", "Trwa instalowanie rozszerzenia…") : panel.manager.status : ""
            textFormat: Text.PlainText
            wrapMode: Text.WordWrap
            color: panel.app.theme.muted
            font.pixelSize: 12 * panel.uiScale
        }
    }
    NativeDialogs.FileDialog {
        id: packageDialog
        objectName: "orielExtensionPackageDialog"
        property var owner: null
        fileMode: NativeDialogs.FileDialog.OpenFile
        title: qsTranslate("OrielUI", "Wybierz rozszerzenie")
        nameFilters: ["Chrome extensions (*.crx *.zip)"]
        onAccepted: {
            const target = owner
            owner = null
            if (target && target === panel.owner && target.extensions && target.extensions.available && !target.extensions.busy)
                target.extensions.installFile(selectedFile)
        }
        onRejected: owner = null
    }
    Connections {
        target: panel.app
        function onActiveChanged() {
            if (!panel.app.active)
                actionPopup.close()
        }
    }
    Connections {
        target: panel.manager
        ignoreUnknownSignals: true
        function onInstalled(id) {
            panel.review(id)
        }
        function onPopupRequested(id, tabId, url) {
            if (!panel.owner || !panel.owner.foreground || !panel.app.activeSurface || tabId !== panel.app.activeSurface.extensionTabId || !url.toString().startsWith("chrome-extension://" + id + "/"))
                return
            panel.close()
            panel.popupOwner = panel.owner
            panel.popupTabId = tabId
            panel.popupUrl = url.toString()
            actionPopup.open()
        }
    }
    Popup {
        id: actionPopup
        objectName: "orielExtensionActionPopup"
        parent: panel.parent
        width: Math.min(430 * panel.uiScale, panel.app.width - 24)
        height: Math.min(610 * panel.uiScale, panel.app.height - 110 * panel.uiScale)
        x: parent.width - width / panel.uiScale
        y: parent.height + 5
        padding: 1
        focus: true
        popupType: Popup.Item
        closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside
        onAboutToHide: panel.popupUrl = ""
        onClosed: {
            panel.popupOwner = null
            panel.popupTabId = -1
        }
        background: Rectangle {
            color: panel.app.theme.toolbar
            border.color: panel.app.theme.border
            radius: 8
        }
        contentItem: Loader {
            objectName: "orielExtensionActionLoader"
            active: actionPopup.visible && !!panel.popupUrl && !!panel.popupOwner && panel.popupOwner === panel.owner && panel.popupOwner.foreground && panel.popupTabId === panel.currentTabId
            sourceComponent: WebEngineView {
                objectName: "orielExtensionActionView"
                profile: panel.popupOwner.profile
                url: panel.popupUrl
                backgroundColor: panel.app.theme.toolbar
                settings.localContentCanAccessFileUrls: false
                settings.localContentCanAccessRemoteUrls: false
                onNavigationRequested: function (request) {
                    if (!panel.popupOwner || panel.popupOwner !== panel.owner || !panel.popupOwner.foreground) {
                        request.action = WebEngineNavigationRequest.IgnoreRequest
                        return
                    }
                    if (!request.isMainFrame || request.url.toString().startsWith(panel.popupUrl.split("/").slice(0, 3).join("/") + "/"))
                        return
                    request.action = WebEngineNavigationRequest.IgnoreRequest
                    if (request.navigationType === WebEngineNavigationRequest.LinkClickedNavigation && /^https?:\/\//i.test(request.url.toString()))
                        panel.popupOwner.extensionCreateTab({
                            url: request.url.toString()
                        })
                }
                onNewWindowRequested: function (request) {
                    if (panel.popupOwner && panel.popupOwner === panel.owner && panel.popupOwner.foreground && request.userInitiated && /^https?:\/\//i.test(request.requestedUrl.toString()))
                        panel.popupOwner.extensionCreateTab({
                            url: request.requestedUrl.toString()
                        })
                }
                onCertificateError: function (error) {
                    error.rejectCertificate()
                }
                onPermissionRequested: function (permission) {
                    permission.deny()
                }
            }
        }
    }
}
