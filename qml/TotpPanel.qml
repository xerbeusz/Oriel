pragma ComponentBehavior: Bound
import QtQuick
import "UiText.js" as UiText
import QtQuick.Controls
import QtQuick.Layouts

Item {
    id: totp
    required property var app
    required property var transfers
    property var records: []
    property bool busy: false
    property string message: ""
    property string shownId: ""
    property double expiresAt: 0
    property int secondsLeft: 0

    function refresh() {
        if (busy)
            return
        busy = true
        app.vaultCall("codes", {}, function (result) {
            totp.busy = false
            if (result.ok)
                totp.records = result.records || []
            else
                totp.message = UiText.error(result.error) || qsTranslate("OrielUI", "Nie udało się odczytać kodów.")
        })
    }
    function showCode(record) {
        shownId = record.id
        codeDialog.title = record.label || record.username || qsTranslate("OrielUI", "Kod 2FA")
        codeField.text = ""
        expiresAt = 0
        codeDialog.open()
        updateCode()
    }
    function updateCode() {
        if (busy || !shownId || !codeDialog.visible)
            return
        busy = true
        var id = shownId
        app.vaultCall("code", {
            id: id
        }, function (result) {
            totp.busy = false
            if (!codeDialog.visible || id !== totp.shownId)
                return
            if (!result.ok) {
                codeField.text = ""
                totp.message = UiText.error(result.error) || qsTranslate("OrielUI", "Nie udało się wygenerować kodu.")
                codeDialog.close()
                return
            }
            codeField.text = result.code || ""
            totp.expiresAt = result.expires_at || result.expiresAt || 0
            totp.secondsLeft = Math.max(0, Math.ceil((totp.expiresAt - Date.now()) / 1000))
        })
    }
    function addCode() {
        setupField.text = ""
        labelField.text = ""
        usernameField.text = ""
        var origin = app.originForUrl(app.activeTab.url || "")
        originField.text = origin.startsWith("https://") ? origin : ""
        addDialog.open()
    }
    function clearSensitive() {
        setupField.text = ""
        codeField.text = ""
        shownId = ""
        expiresAt = 0
        codeDialog.close()
        addDialog.close()
        removeDialog.close()
    }
    Component.onCompleted: refresh()
    Component.onDestruction: {
        setupField.text = ""
        codeField.text = ""
    }
    ColumnLayout {
        anchors.fill: parent
        spacing: 14
        RowLayout {
            Layout.fillWidth: true
            OrielAction {
                motionTheme: totp.app.theme
                primary: true
                text: qsTranslate("OrielUI", "Dodaj kod 2FA…")
                enabled: !totp.busy && !totp.transfers.busy
                onClicked: totp.addCode()
            }
            Item {
                Layout.fillWidth: true
            }
            OrielAction {
                motionTheme: totp.app.theme
                text: qsTranslate("OrielUI", "Importuj…")
                enabled: !totp.busy && !totp.transfers.busy
                onClicked: totp.transfers.importCodes()
            }
            OrielAction {
                motionTheme: totp.app.theme
                text: qsTranslate("OrielUI", "Eksportuj…")
                enabled: !totp.busy && !totp.transfers.busy && totp.records.length > 0
                onClicked: totp.transfers.exportCodes()
            }
        }
        Label {
            visible: !!totp.message
            Layout.fillWidth: true
            text: totp.message
            textFormat: Text.PlainText
            color: totp.app.theme.danger
            wrapMode: Text.WordWrap
        }
        Label {
            visible: !totp.records.length
            Layout.fillWidth: true
            text: qsTranslate("OrielUI", "Dodaj klucz podany przez witrynę podczas włączania uwierzytelniania dwuetapowego.")
            color: totp.app.theme.muted
            wrapMode: Text.WordWrap
        }
        ListView {
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            spacing: 8
            reuseItems: true
            boundsBehavior: Flickable.StopAtBounds
            model: totp.records
            delegate: Rectangle {
                id: codeRow
                required property var modelData
                width: Math.max(0, ListView.view.width - 10)
                height: 82
                radius: 10
                color: totp.app.theme.card
                border.color: totp.app.theme.border
                RowLayout {
                    anchors.fill: parent
                    anchors.margins: 12
                    spacing: 12
                    OrielIconTile {
                        motionTheme: totp.app.theme
                        glyph: "key"
                    }
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 4
                        Text {
                            Layout.fillWidth: true
                            text: codeRow.modelData.label || codeRow.modelData.username || qsTranslate("OrielUI", "Kod 2FA")
                            textFormat: Text.PlainText
                            color: totp.app.theme.ink
                            font.pixelSize: 14
                            elide: Text.ElideRight
                        }
                        Text {
                            Layout.fillWidth: true
                            text: [codeRow.modelData.origin, codeRow.modelData.username].filter(Boolean).join(" · ")
                            textFormat: Text.PlainText
                            color: totp.app.theme.muted
                            font.pixelSize: 12
                            elide: Text.ElideRight
                        }
                    }
                    OrielAction {
                        motionTheme: totp.app.theme
                        text: qsTranslate("OrielUI", "Pokaż kod")
                        enabled: !totp.busy
                        onClicked: totp.showCode(codeRow.modelData)
                    }
                    IconButton {
                        motionTheme: totp.app.theme
                        glyph: "trash"
                        label: qsTranslate("OrielUI", "Usuń kod 2FA")
                        enabled: !totp.busy
                        onClicked: {
                            removeDialog.recordId = codeRow.modelData.id
                            removeDialog.open()
                        }
                    }
                }
            }
            ScrollBar.vertical: ScrollBar {}
        }
    }
    OrielDialog {
        id: addDialog
        app: totp.app
        parent: Overlay.overlay
        anchors.centerIn: parent
        width: Math.min(540, totp.app.width - 40)
        title: qsTranslate("OrielUI", "Dodaj kod 2FA")
        modal: true
        standardButtons: Dialog.Save | Dialog.Cancel
        onAccepted: {
            totp.busy = true
            totp.app.vaultCall("code_add", {
                record: {
                    setup: setupField.text,
                    origin: originField.text,
                    container_id: totp.app.activeTab.container_id,
                    username: usernameField.text,
                    label: labelField.text
                }
            }, function (result) {
                totp.busy = false
                if (result.ok)
                    totp.refresh()
                else
                    totp.message = UiText.error(result.error) || qsTranslate("OrielUI", "Nie udało się dodać kodu.")
            })
            setupField.text = ""
        }
        onClosed: setupField.text = ""
        contentItem: ColumnLayout {
            spacing: 12
            Label {
                Layout.fillWidth: true
                text: qsTranslate("OrielUI", "Wklej klucz ręczny albo adres otpauth:// z konfiguracji uwierzytelniania.")
                wrapMode: Text.WordWrap
            }
            OrielField {
                id: setupField
                motionTheme: totp.app.theme
                Layout.fillWidth: true
                placeholderText: qsTranslate("OrielUI", "Klucz lub adres otpauth://")
                echoMode: TextInput.Password
                inputMethodHints: Qt.ImhSensitiveData | Qt.ImhNoPredictiveText | Qt.ImhNoAutoUppercase
                Accessible.name: qsTranslate("OrielUI", "Klucz kodu 2FA")
            }
            OrielField {
                id: labelField
                motionTheme: totp.app.theme
                Layout.fillWidth: true
                placeholderText: qsTranslate("OrielUI", "Nazwa wpisu (opcjonalnie)")
                Accessible.name: placeholderText
            }
            OrielField {
                id: usernameField
                motionTheme: totp.app.theme
                Layout.fillWidth: true
                placeholderText: qsTranslate("OrielUI", "Konto lub e-mail (opcjonalnie)")
                Accessible.name: placeholderText
            }
            OrielField {
                id: originField
                motionTheme: totp.app.theme
                Layout.fillWidth: true
                placeholderText: qsTranslate("OrielUI", "Witryna HTTPS (opcjonalnie)")
                Accessible.name: placeholderText
            }
        }
    }
    OrielDialog {
        id: codeDialog
        app: totp.app
        parent: Overlay.overlay
        anchors.centerIn: parent
        width: Math.min(400, totp.app.width - 40)
        modal: true
        standardButtons: Dialog.Close
        onClosed: {
            codeField.text = ""
            totp.shownId = ""
            totp.expiresAt = 0
        }
        contentItem: ColumnLayout {
            spacing: 14
            OrielField {
                id: codeField
                motionTheme: totp.app.theme
                implicitHeight: 56
                Layout.fillWidth: true
                readOnly: true
                selectByMouse: true
                horizontalAlignment: Text.AlignHCenter
                font.pixelSize: 32
                font.letterSpacing: 5
                Accessible.name: qsTranslate("OrielUI", "Jednorazowy kod 2FA")
                inputMethodHints: Qt.ImhSensitiveData | Qt.ImhNoPredictiveText
            }
            Label {
                Layout.alignment: Qt.AlignHCenter
                text: totp.busy ? qsTranslate("OrielUI", "Generowanie kodu…") : qsTranslate("OrielUI", "Nowy kod za ") + totp.secondsLeft + " s"
                color: totp.app.theme.muted
            }
            OrielAction {
                motionTheme: totp.app.theme
                Layout.alignment: Qt.AlignHCenter
                text: qsTranslate("OrielUI", "Kopiuj kod")
                enabled: !!codeField.text && totp.secondsLeft > 0
                onClicked: {
                    codeField.selectAll()
                    codeField.copy()
                    codeField.deselect()
                    totp.app.toast(qsTranslate("OrielUI", "Skopiowano kod 2FA."))
                }
            }
        }
    }
    Timer {
        interval: 1000
        repeat: true
        running: codeDialog.visible
        onTriggered: {
            totp.secondsLeft = Math.max(0, Math.ceil((totp.expiresAt - Date.now()) / 1000))
            if (totp.secondsLeft === 0 && !totp.busy) {
                codeField.text = ""
                totp.updateCode()
            }
        }
    }
    OrielDialog {
        id: removeDialog
        app: totp.app
        property string recordId: ""
        parent: Overlay.overlay
        anchors.centerIn: parent
        width: Math.min(460, totp.app.width - 40)
        title: qsTranslate("OrielUI", "Usunąć kod 2FA?")
        modal: true
        standardButtons: Dialog.Yes | Dialog.No
        onAccepted: {
            totp.busy = true
            totp.app.vaultCall("code_remove", {
                id: recordId
            }, function (result) {
                totp.busy = false
                if (result.ok)
                    totp.refresh()
                else
                    totp.message = UiText.error(result.error) || qsTranslate("OrielUI", "Nie udało się usunąć kodu.")
            })
        }
        contentItem: Label {
            text: qsTranslate("OrielUI", "Upewnij się, że masz inny sposób logowania lub kopię tego kodu. Usunięty klucz nie będzie generował kolejnych kodów.")
            wrapMode: Text.WordWrap
        }
    }
}
