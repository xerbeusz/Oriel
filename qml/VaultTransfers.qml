import QtQuick
import "UiText.js" as UiText
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Dialogs as NativeDialogs
import QtCore

Item {
    id: transfer
    required property var app
    property string operation: "import"
    property string selectedPath: ""
    property bool busy: false
    signal transferFinished(string operation, var result)
    signal transferFailed(string message)
    function importLegacy() {
        operation = "import"
        openFile.title = qsTranslate("OrielUI", "Importuj stary sejf GLASS")
        openFile.open()
    }
    function importCodes() {
        operation = "codes_import"
        openFile.title = qsTranslate("OrielUI", "Importuj zaszyfrowaną kopię kodów 2FA")
        openFile.open()
    }
    function exportCodes() {
        operation = "codes_export"
        saveFile.open()
    }
    function clearSensitive() {
        transferPassword.text = ""
        passwordAgain.text = ""
        selectedPath = ""
        passwordDialog.close()
        openFile.close()
        saveFile.close()
    }
    Component.onDestruction: {
        transferPassword.text = ""
        passwordAgain.text = ""
    }
    function requestPassword(path) {
        selectedPath = path
        transferPassword.text = ""
        passwordAgain.text = ""
        passwordDialog.open()
    }
    NativeDialogs.FileDialog {
        id: openFile
        fileMode: NativeDialogs.FileDialog.OpenFile
        nameFilters: [qsTranslate("OrielUI", "Pliki sejfu (*.json)"), qsTranslate("OrielUI", "Wszystkie pliki (*)")]
        currentFolder: StandardPaths.standardLocations(StandardPaths.DocumentsLocation)[0]
        onAccepted: transfer.requestPassword(transfer.app.localPath(selectedFile))
    }
    NativeDialogs.FileDialog {
        id: saveFile
        title: qsTranslate("OrielUI", "Zapisz zaszyfrowaną kopię kodów 2FA")
        fileMode: NativeDialogs.FileDialog.SaveFile
        nameFilters: [qsTranslate("OrielUI", "Zaszyfrowana kopia (*.json)")]
        defaultSuffix: "json"
        currentFolder: StandardPaths.standardLocations(StandardPaths.DocumentsLocation)[0]
        onAccepted: transfer.requestPassword(transfer.app.localPath(selectedFile))
    }
    OrielDialog {
        id: passwordDialog
        app: transfer.app
        parent: Overlay.overlay
        anchors.centerIn: parent
        width: Math.min(500, transfer.app.width - 40)
        title: transfer.operation === "codes_export" ? qsTranslate("OrielUI", "Hasło kopii zapasowej") : transfer.operation === "import" ? qsTranslate("OrielUI", "Hasło starego sejfu") : qsTranslate("OrielUI", "Odszyfruj kopię kodów")
        modal: true
        standardButtons: Dialog.Ok | Dialog.Cancel
        function updateButton() {
            if (!visible)
                return
            standardButton(Dialog.Ok).enabled = transfer.operation === "codes_export" ? transferPassword.text.length >= 16 && transferPassword.text === passwordAgain.text : transferPassword.text.length > 0
        }
        onOpened: {
            transferPassword.forceActiveFocus()
            updateButton()
        }
        onAccepted: {
            var kind = transfer.operation
            transfer.busy = true
            transfer.app.vaultCall(kind, {
                path: transfer.selectedPath,
                password: transferPassword.text
            }, function (result) {
                transfer.busy = false
                if (result.ok)
                    transfer.transferFinished(kind, result)
                else
                    transfer.transferFailed(UiText.error(result.error) || qsTranslate("OrielUI", "Nie udało się przenieść danych sejfu."))
            })
            transferPassword.text = ""
            passwordAgain.text = ""
        }
        onClosed: {
            transferPassword.text = ""
            passwordAgain.text = ""
        }
        contentItem: ColumnLayout {
            spacing: 12
            Label {
                Layout.fillWidth: true
                text: transfer.selectedPath
                textFormat: Text.PlainText
                wrapMode: Text.WrapAnywhere
                color: transfer.app.theme.muted
                font.pixelSize: 12
            }
            Label {
                Layout.fillWidth: true
                text: transfer.operation === "codes_export" ? qsTranslate("OrielUI", "Wybierz osobne hasło do zaszyfrowanej kopii — co najmniej 16 znaków. Będzie potrzebne przy imporcie.") : transfer.operation === "import" ? qsTranslate("OrielUI", "Wpisy zostaną odszyfrowane hasłem starego sejfu i zapisane w otwartym profilu Oriel.") : qsTranslate("OrielUI", "Wpisz hasło użyte przy tworzeniu tej kopii.")
                wrapMode: Text.WordWrap
            }
            OrielField {
                id: transferPassword
                motionTheme: transfer.app.theme
                Layout.fillWidth: true
                placeholderText: qsTranslate("OrielUI", "Hasło")
                echoMode: TextInput.Password
                inputMethodHints: Qt.ImhSensitiveData | Qt.ImhNoPredictiveText | Qt.ImhNoAutoUppercase
                Accessible.name: qsTranslate("OrielUI", "Hasło kopii lub sejfu")
                onTextChanged: passwordDialog.updateButton()
            }
            OrielField {
                id: passwordAgain
                motionTheme: transfer.app.theme
                visible: transfer.operation === "codes_export"
                Layout.fillWidth: true
                placeholderText: qsTranslate("OrielUI", "Powtórz hasło")
                echoMode: TextInput.Password
                inputMethodHints: Qt.ImhSensitiveData | Qt.ImhNoPredictiveText | Qt.ImhNoAutoUppercase
                Accessible.name: qsTranslate("OrielUI", "Powtórz hasło kopii")
                onTextChanged: passwordDialog.updateButton()
            }
        }
    }
}
