import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Dialogs as NativeDialogs
import QtCore
import QtWebEngine

Item {
    id: dialogs
    required property var app
    property var permissionQueue: []
    property var currentPermission: null
    property string nameAction: "profile_create"
    property var pdfView: null
    function createProfile() {
        nameAction = "profile_create"
        nameDialog.title = qsTranslate("OrielUI", "Nowy profil")
        nameInput.text = ""
        nameDialog.open()
    }
    function createSpace() {
        nameAction = "space_create"
        nameDialog.title = qsTranslate("OrielUI", "Nowa przestrzeń")
        nameInput.text = ""
        nameDialog.open()
    }
    function clearHistory() {
        historyDialog.open()
    }
    function confirmQuit() {
        quitDialog.open()
    }
    function showSiteInfo(title, detail) {
        infoDialog.title = title
        infoText.text = detail
        infoDialog.open()
    }
    function savePdf(view) {
        if (!view)
            return
        pdfView = view
        pdfDialog.open()
    }
    function chooseDownloadFolder() {
        downloadFolder.open()
    }
    function permissionCurrent(entry) {
        if (!entry || !entry.permission || !entry.permission.isValid || !entry.surface ||
                !entry.view)
            return false
        const surface = entry.surface
        return surface.permissionContextAllowed && app.tabViews[entry.tabId] === surface
                && surface.webView === entry.view && surface.permissionEpoch === entry.epoch
                && surface.tabState.profile_id === entry.profile && surface.tabState.container_id
                === entry.container && !!surface.tabState.private === entry.privateMode
                && entry.view.url.toString() === entry.address && app.originForUrl(entry.address)
                === entry.topOrigin && app.originForUrl(entry.permission.origin.toString())
                === entry.origin && entry.permission.permissionType === entry.type
    }
    function refusePermission(permission) {
        if (permission && permission.isValid)
            permission.deny()
    }
    function askPermission(permission, surface) {
        if (!permission || !permission.isValid || !surface || !surface.webView || !surface.permissionContextAllowed
                || permissionQueue.length >= 8) {
            refusePermission(permission)
            return
        }
        const address = surface.webView.url.toString()
        const topOrigin = app.originForUrl(address)
        const origin = app.originForUrl(permission.origin.toString())
        // Unlike the password manager, permissions can be requested by embedded
        // origins. Show both explicitly; reject insecure/opaque origins.
        if (!topOrigin || !origin) {
            refusePermission(permission)
            return
        }
        const entry = {
            permission: permission,
            surface: surface,
            view: surface.webView,
            tabId: surface.tabId,
            epoch: surface.permissionEpoch,
            address: address,
            profile: surface.tabState.profile_id,
            container: surface.tabState.container_id,
            privateMode: !!surface.tabState.private,
            topOrigin: topOrigin,
            origin: origin,
            type: permission.permissionType
        }
        if (!permissionCurrent(entry)) {
            refusePermission(permission)
            return
        }
        permissionQueue = permissionQueue.concat([entry])
        nextPermission()
    }
    function nextPermission() {
        if (currentPermission || permissionDialog.visible)
            return
        while (permissionQueue.length) {
            const entry = permissionQueue[0]
            permissionQueue = permissionQueue.slice(1)
            if (permissionCurrent(entry)) {
                currentPermission = entry
                permissionDialog.open()
                return
            }
            refusePermission(entry.permission)
        }
    }
    function finishPermission(grant) {
        const entry = currentPermission
        currentPermission = null
        if (entry && entry.permission && entry.permission.isValid) {
            if (grant && permissionCurrent(entry))
                entry.permission.grant()
            else
                refusePermission(entry.permission)
        }
        Qt.callLater(nextPermission)
    }
    function permissionName(value) {
        if (value === WebEnginePermission.PermissionType.MediaAudioCapture)
            return qsTranslate("OrielUI", "mikrofonu")
        if (value === WebEnginePermission.PermissionType.MediaVideoCapture)
            return qsTranslate("OrielUI", "kamery")
        if (value === WebEnginePermission.PermissionType.MediaAudioVideoCapture)
            return qsTranslate("OrielUI", "kamery i mikrofonu")
        if (value === WebEnginePermission.PermissionType.Geolocation)
            return qsTranslate("OrielUI", "lokalizacji")
        if (value === WebEnginePermission.PermissionType.Notifications)
            return qsTranslate("OrielUI", "powiadomień")
        if (value === WebEnginePermission.PermissionType.ClipboardReadWrite)
            return qsTranslate("OrielUI", "schowka")
        return qsTranslate("OrielUI", "uprawnienia witryny (typ %1)").arg(value)
    }
    OrielDialog {
        id: nameDialog
        app: dialogs.app
        parent: Overlay.overlay
        anchors.centerIn: parent
        width: Math.min(430, dialogs.app.width - 40)
        modal: true
        standardButtons: Dialog.Ok | Dialog.Cancel
        onOpened: {
            nameInput.forceActiveFocus()
            standardButton(Dialog.Ok).enabled = false
        }
        onAccepted: dialogs.app.act(dialogs.nameAction, {
                                        name: nameInput.text.trim()
                                    })
        contentItem: OrielField {
            id: nameInput
            motionTheme: dialogs.app.theme
            placeholderText: qsTranslate("OrielUI", "Nazwa")
            maximumLength: 80
            selectByMouse: true
            Accessible.name: qsTranslate("OrielUI", "Nazwa")
            onTextChanged: if (nameDialog.visible)
                               nameDialog.standardButton(Dialog.Ok).enabled = text.trim().length > 0
            onAccepted: if (text.trim())
                            nameDialog.accept()
        }
    }
    OrielDialog {
        id: historyDialog
        app: dialogs.app
        parent: Overlay.overlay
        anchors.centerIn: parent
        width: Math.min(460, dialogs.app.width - 40)
        title: qsTranslate("OrielUI", "Wyczyścić historię?")
        modal: true
        standardButtons: Dialog.Yes | Dialog.No
        onAccepted: dialogs.app.act("history_clear", {})
        contentItem: Label {
            text: qsTranslate("OrielUI",
                              "Wszystkie wpisy historii tego profilu zostaną usunięte. Zakładki pozostaną zapisane.")
            wrapMode: Text.WordWrap
        }
    }
    OrielDialog {
        id: quitDialog
        app: dialogs.app
        parent: Overlay.overlay
        anchors.centerIn: parent
        width: Math.min(460, dialogs.app.width - 40)
        title: qsTranslate("OrielUI", "Zakończyć pobieranie i zamknąć Oriel?")
        modal: true
        standardButtons: Dialog.Yes | Dialog.No
        onAccepted: {
            dialogs.app.downloads.cancelAll()
            dialogs.app.quitConfirmed = true
            dialogs.app.close()
        }
        contentItem: Label {
            text: qsTranslate("OrielUI",
                              "Trwa pobieranie plików. Zamknięcie przeglądarki anuluje niezakończone pobierania.")
            wrapMode: Text.WordWrap
        }
    }
    OrielDialog {
        id: infoDialog
        app: dialogs.app
        parent: Overlay.overlay
        anchors.centerIn: parent
        width: Math.min(500, dialogs.app.width - 40)
        modal: true
        standardButtons: Dialog.Close
        contentItem: Label {
            id: infoText
            textFormat: Text.PlainText
            wrapMode: Text.WrapAnywhere
        }
    }
    OrielDialog {
        id: permissionDialog
        app: dialogs.app
        parent: Overlay.overlay
        anchors.centerIn: parent
        width: Math.min(500, dialogs.app.width - 40)
        title: qsTranslate("OrielUI", "Uprawnienie witryny")
        modal: true
        standardButtons: Dialog.Yes | Dialog.No
        closePolicy: Popup.CloseOnEscape
        onAccepted: dialogs.finishPermission(true)
        onRejected: dialogs.finishPermission(false)
        onClosed: {
            if (dialogs.currentPermission)
                dialogs.finishPermission(false)
            else
                Qt.callLater(dialogs.nextPermission)
        }
        contentItem: ColumnLayout {
            spacing: 14
            Label {
                Layout.fillWidth: true
                text: dialogs.currentPermission ? dialogs.currentPermission.origin : ""
                textFormat: Text.PlainText
                font.bold: true
                wrapMode: Text.WrapAnywhere
            }
            Label {
                Layout.fillWidth: true
                visible: !!dialogs.currentPermission && dialogs.currentPermission.origin
                         !== dialogs.currentPermission.topOrigin
                text: dialogs.currentPermission ? qsTranslate("OrielUI", "Osadzone w: ")
                                                  + dialogs.currentPermission.topOrigin : ""
                textFormat: Text.PlainText
                wrapMode: Text.WrapAnywhere
            }
            Label {
                Layout.fillWidth: true
                text: dialogs.currentPermission ? qsTranslate("OrielUI",
                                                              "Czy zezwolić tej witrynie na dostęp do %1?").arg(
                                                      dialogs.permissionName(
                                                          dialogs.currentPermission.permission.permissionType)) :
                                                  ""
                wrapMode: Text.WordWrap
            }
        }
    }
    NativeDialogs.FileDialog {
        id: pdfDialog
        title: qsTranslate("OrielUI", "Zapisz stronę jako PDF")
        fileMode: NativeDialogs.FileDialog.SaveFile
        nameFilters: [qsTranslate("OrielUI", "Dokument PDF (*.pdf)")]
        defaultSuffix: "pdf"
        currentFolder: StandardPaths.standardLocations(StandardPaths.DocumentsLocation)[0]
        onAccepted: {
            var path = dialogs.app.localPath(selectedFile)
            if (dialogs.pdfView && path)
                dialogs.pdfView.printToPdf(path)
            dialogs.pdfView = null
        }
        onRejected: dialogs.pdfView = null
    }
    NativeDialogs.FolderDialog {
        id: downloadFolder
        title: qsTranslate("OrielUI", "Folder pobierania")
        currentFolder: StandardPaths.standardLocations(StandardPaths.DownloadLocation)[0]
        onAccepted: {
            var path = dialogs.app.localPath(selectedFolder)
            if (path)
                dialogs.app.act("settings", {
                                    patch: {
                                        download_directory: path
                                    }
                                })
        }
    }
}
