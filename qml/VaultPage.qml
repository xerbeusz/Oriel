pragma ComponentBehavior: Bound
import QtQuick
import "UiText.js" as UiText
import QtQuick.Controls
import QtQuick.Layouts
import QtWebEngine

Item {
    id: vault
    required property var app
    property var records: []
    property bool busy: false
    property bool checkingStatus: true
    property bool statusKnown: false
    property bool initialized: false
    property string message: ""
    property string editId: ""
    property string editContainer: ""
    property int section: 0
    readonly property bool unlocked: !!app.vaultStatus.unlocked && app.vaultStatus.profile_id
                                     === app.state.active_profile

    function refresh() {
        if (busy)
            return
        if (!unlocked) {
            records = []
            return
        }
        busy = true
        app.vaultCall("list", {}, function (result) {
            vault.busy = false
            if (result.ok)
                vault.records = result.records || []
            else
                vault.message = UiText.error(result.error) || qsTranslate("OrielUI",
                                                                          "Nie udało się odczytać sejfu.")
        })
    }
    function loadStatus() {
        busy = true
        checkingStatus = true
        app.vaultCall("status", {}, function (result) {
            vault.busy = false
            vault.checkingStatus = false
            vault.statusKnown = !!result.ok
            if (result.ok)
                vault.refresh()
            else
                vault.message = UiText.error(result.error) || qsTranslate("OrielUI",
                                                                          "Nie udało się sprawdzić sejfu.")
        })
    }
    function unlock() {
        if (!masterPassword.text || busy)
            return
        busy = true
        message = ""
        var remember = rememberKeychain.checked && Qt.platform.os === "osx"
        var profileId = app.state.active_profile
        app.vaultCall("unlock", {
                          password: masterPassword.text,
                          remember_keychain: remember
                      }, function (result) {
                          vault.busy = false
                          if (result.ok) {
                              if (result.keychain_saved)
                                  vault.app.setRememberedProfile(profileId, true)
                              else if (remember)
                                  vault.message = qsTranslate("OrielUI",
                                                              "Sejf odblokowano, ale zapis w pęku kluczy nie powiódł się.")
                              vault.refresh()
                          } else
                              vault.message = UiText.error(result.error) || qsTranslate("OrielUI",
                                                                                        "Nie udało się odblokować sejfu.")
                      })
        masterPassword.text = ""
    }
    function unlockFromKeychain() {
        if (busy)
            return
        busy = true
        message = ""
        app.vaultCall("unlock_keychain", {}, function (result) {
            vault.busy = false
            if (result.ok) {
                vault.app.setRememberedProfile(vault.app.state.active_profile, true)
                vault.refresh()
            } else
                vault.message = UiText.error(result.error) || qsTranslate("OrielUI",
                                                                          "Nie udało się odblokować z pęku kluczy.")
        })
    }
    function forgetKeychain() {
        if (busy)
            return
        var profileId = app.state.active_profile
        busy = true
        app.vaultCall("forget_keychain", {}, function (result) {
            vault.busy = false
            if (result.ok)
                vault.app.setRememberedProfile(profileId, false)
            else
                vault.message = UiText.error(result.error) || qsTranslate("OrielUI",
                                                                          "Nie udało się usunąć wpisu.")
        })
    }
    function newRecord() {
        editId = ""
        editContainer = app.activeTab.container_id || ""
        recordLabel.text = ""
        recordOrigin.text = app.originForUrl(app.activeTab.url || "")
        recordUsername.text = ""
        recordPassword.text = ""
        recordDialog.title = qsTranslate("OrielUI", "Dodaj hasło")
        recordDialog.open()
    }
    function editRecord(record) {
        busy = true
        app.vaultCall("reveal", {
                          id: record.id
                      }, function (result) {
                          vault.busy = false
                          if (!result.ok || !result.record) {
                              vault.message = UiText.error(result.error) || qsTranslate("OrielUI",
                                                                                        "Nie udało się odczytać wpisu.")
                              return
                          }
                          var value = result.record
                          vault.editId = value.id
                          vault.editContainer = value.container_id
                          recordLabel.text = value.label || ""
                          recordOrigin.text = value.origin
                          recordUsername.text = value.username || ""
                          recordPassword.text = value.password || ""
                          recordDialog.title = qsTranslate("OrielUI", "Edytuj hasło")
                          recordDialog.open()
                      })
    }
    function reveal(record) {
        busy = true
        app.vaultCall("reveal", {
                          id: record.id
                      }, function (result) {
                          vault.busy = false
                          if (!result.ok || !result.record) {
                              vault.message = UiText.error(result.error) || qsTranslate("OrielUI",
                                                                                        "Nie udało się odczytać wpisu.")
                              return
                          }
                          revealDialog.title = result.record.origin
                          revealedPassword.text = result.record.password || ""
                          revealDialog.open()
                          revealTimer.restart()
                      })
    }
    function fill(record) {
        var application = app
        var tab = app.activeTab
        var view = app.activeWebView
        var surface = app.activeSurface
        if (!view) {
            message = qsTranslate("OrielUI", "Najpierw otwórz stronę logowania w aktywnej karcie.")
            return
        }
        var pageUrl = view.url.toString()
        var origin = app.originForUrl(pageUrl)
        if (!origin.startsWith("https://")) {
            message = qsTranslate("OrielUI", "Wypełnianie haseł wymaga strony HTTPS.")
            return
        }
        if (!surface || record.origin !== origin || record.container_id !== tab.container_id) {
            message = qsTranslate("OrielUI",
                                  "Wpis nie pasuje do witryny lub kontenera aktywnej karty.")
            return
        }
        var selected = {
            id: record.id,
            origin: record.origin,
            container_id: record.container_id
        }
        if (!app.act("route", {
                         route: "browser"
                     }))
            return
        view.forceActiveFocus()
        Qt.callLater(function () {
            if (application.state.active_id !== tab.id || application.activeSurface !== surface || !view
                    || view.url.toString() !== pageUrl || !surface.requestManualFill(selected))
                application.toast(qsTranslate("OrielUI",
                                              "Strona zmieniła się w trakcie operacji. Spróbuj ponownie."))
        })
    }
    onUnlockedChanged: {
        if (!initialized)
            return
        if (unlocked)
            refresh()
        else {
            records = []
            revealDialog.close()
            recordDialog.close()
            deleteDialog.close()
            masterPassword.text = ""
            vaultTransfers.clearSensitive()
            const panel = codesLoader.item as TotpPanel
            if (panel)
                panel.clearSensitive()
        }
    }
    Component.onCompleted: {
        initialized = true
        loadStatus()
    }
    Component.onDestruction: {
        masterPassword.text = ""
        recordPassword.text = ""
        revealedPassword.text = ""
    }

    component VaultTab: TabButton {
        id: button
        implicitHeight: 36
        hoverEnabled: true
        contentItem: Text {
            text: button.text
            font.pixelSize: 13
            font.weight: button.checked ? Font.DemiBold : Font.Normal
            color: button.checked ? vault.app.theme.selectionText : vault.app.theme.ink
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter
        }
        background: Rectangle {
            radius: 8
            color: button.checked ? (vault.app.theme.orielCustomAccentActive
                                     ? vault.app.theme.selectionFill : vault.app.theme.accent) :
                                    button.down ? vault.app.theme.listPressed : button.hovered
                                                  ? vault.app.theme.listHover : "transparent"
            border.width: button.visualFocus ? 2 : 0
            border.color: vault.app.theme.paneFill
        }
    }
    ColumnLayout {
        anchors.fill: parent
        spacing: 14
        OrielPageHeading {
            motionTheme: vault.app.theme
            title: qsTranslate("OrielUI", "Sejf haseł")
            glyph: "key"
            eyebrow: qsTranslate("OrielUI", "PRYWATNOŚĆ  /  ORIEL BROWSER")
            subtitle: qsTranslate("OrielUI",
                                  "Hasła profilu „%1”. Wypełnianie jest przypisane do konkretnej witryny i kontenera.").arg(
                          vault.app.profileName())
        }
        Text {
            Layout.fillWidth: true
            text: "Form detection · based on Mozilla Fathom"
            textFormat: Text.PlainText
            color: vault.app.theme.muted
            font.pixelSize: 10
            opacity: 0.85
            wrapMode: Text.WordWrap
        }
        RowLayout {
            Layout.fillWidth: true
            Text {
                Layout.fillWidth: true
                text: vault.unlocked ? qsTranslate("OrielUI", "Sejf odblokowany") : qsTranslate(
                                           "OrielUI", "Sejf zablokowany")
                color: vault.app.theme.muted
                font.pixelSize: 12
                font.weight: Font.Medium
                elide: Text.ElideRight
            }
            BusyIndicator {
                running: vault.busy || vault.app.vaultStatus.busy
                visible: running
                Layout.preferredWidth: 28
                Layout.preferredHeight: 28
            }
            OrielAction {
                motionTheme: vault.app.theme
                text: qsTranslate("OrielUI", "Nie zapamiętuj w pęku kluczy")
                visible: Qt.platform.os === "osx" && vault.app.remembersProfile(
                             vault.app.state.active_profile)
                enabled: !vault.busy
                onClicked: vault.forgetKeychain()
            }
            OrielAction {
                motionTheme: vault.app.theme
                text: qsTranslate("OrielUI", "Zablokuj")
                visible: vault.unlocked
                enabled: !vault.busy
                onClicked: vault.app.vaultCall("lock", {}, function (result) {
                    vault.records = []
                })
            }
        }
        Label {
            visible: !!vault.message
            Layout.fillWidth: true
            text: vault.message
            textFormat: Text.PlainText
            color: vault.app.theme.danger
            wrapMode: Text.WordWrap
        }
        TabBar {
            visible: vault.unlocked
            Layout.fillWidth: true
            currentIndex: vault.section
            onCurrentIndexChanged: vault.section = currentIndex
            spacing: 6
            background: Rectangle {
                color: vault.app.theme.address
                radius: 9
            }
            VaultTab {
                text: qsTranslate("OrielUI", "Hasła")
            }
            VaultTab {
                text: qsTranslate("OrielUI", "Kody 2FA")
            }
        }
        ScrollView {
            id: lockedScroll
            visible: !vault.unlocked
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            contentWidth: availableWidth
            contentHeight: lockCard.implicitHeight
            ScrollBar.horizontal.policy: ScrollBar.AlwaysOff
            Rectangle {
                id: lockCard
                width: lockedScroll.availableWidth
                height: implicitHeight
                implicitHeight: lockContent.implicitHeight + 32
                radius: 12
                color: vault.app.theme.card
                border.color: vault.app.theme.border
                ColumnLayout {
                    id: lockContent
                    anchors.fill: parent
                    anchors.margins: 16
                    spacing: 14
                    OrielIconTile {
                        motionTheme: vault.app.theme
                        glyph: "key"
                    }
                    Text {
                        Layout.fillWidth: true
                        text: vault.checkingStatus ? qsTranslate("OrielUI", "Otwieranie sejfu…") :
                                                     !vault.statusKnown ? qsTranslate("OrielUI",
                                                                                      "Sejf jest niedostępny.") :
                                                                          vault.app.vaultStatus.exists
                                                                          ? qsTranslate("OrielUI",
                                                                                        "Odblokuj sejf hasłem głównym.") :
                                                                            qsTranslate("OrielUI",
                                                                                        "Utwórz sejf, wybierając hasło główne.")
                        color: vault.app.theme.ink
                        font.pixelSize: 17
                        wrapMode: Text.WordWrap
                    }
                    OrielField {
                        id: masterPassword
                        motionTheme: vault.app.theme
                        visible: vault.statusKnown
                        Layout.preferredWidth: Math.min(420, lockContent.width)
                        placeholderText: qsTranslate("OrielUI", "Hasło główne")
                        echoMode: TextInput.Password
                        inputMethodHints: Qt.ImhSensitiveData | Qt.ImhNoPredictiveText
                                          | Qt.ImhNoAutoUppercase
                        Accessible.name: qsTranslate("OrielUI", "Hasło główne sejfu")
                        enabled: !vault.busy
                        onAccepted: vault.unlock()
                    }
                    CheckBox {
                        id: rememberKeychain
                        Layout.fillWidth: true
                        visible: Qt.platform.os === "osx" && vault.statusKnown
                        text: qsTranslate("OrielUI", "Zapamiętaj hasło sejfu w pęku kluczy macOS")
                        checked: false
                        enabled: !vault.busy
                        contentItem: Text {
                            text: rememberKeychain.text
                            font: rememberKeychain.font
                            color: rememberKeychain.enabled ? vault.app.theme.ink :
                                                              vault.app.theme.disabled

                            leftPadding: rememberKeychain.indicator.width + rememberKeychain.spacing
                            wrapMode: Text.WordWrap
                            verticalAlignment: Text.AlignVCenter
                        }
                    }
                    OrielAction {
                        motionTheme: vault.app.theme
                        visible: Qt.platform.os === "osx" && vault.statusKnown
                                 && vault.app.vaultStatus.exists
                        text: qsTranslate("OrielUI", "Odblokuj z pęku kluczy")
                        enabled: !vault.busy
                        onClicked: vault.unlockFromKeychain()
                    }
                    OrielAction {
                        motionTheme: vault.app.theme
                        primary: true
                        visible: vault.statusKnown
                        text: vault.app.vaultStatus.exists ? qsTranslate("OrielUI", "Odblokuj") :
                                                             qsTranslate("OrielUI", "Utwórz sejf")
                        enabled: !vault.busy && masterPassword.text.length > 0
                        onClicked: vault.unlock()
                    }
                    OrielAction {
                        motionTheme: vault.app.theme
                        visible: !vault.statusKnown && !vault.checkingStatus
                        text: qsTranslate("OrielUI", "Spróbuj ponownie")
                        onClicked: vault.loadStatus()
                    }
                    Text {
                        Layout.fillWidth: true
                        text: qsTranslate("OrielUI",
                                          "Zapamiętaj hasło główne — jest potrzebne do odszyfrowania zapisanych danych.")
                        color: vault.app.theme.muted
                        font.pixelSize: 12
                        wrapMode: Text.WordWrap
                    }
                }
            }
        }
        RowLayout {
            visible: vault.unlocked && vault.section === 0
            Layout.fillWidth: true
            OrielField {
                id: filter
                motionTheme: vault.app.theme
                Layout.fillWidth: true
                placeholderText: qsTranslate("OrielUI", "Szukaj witryny lub konta")
                selectByMouse: true
                Accessible.name: placeholderText
            }
            OrielAction {
                motionTheme: vault.app.theme
                primary: true
                text: qsTranslate("OrielUI", "Dodaj hasło…")
                enabled: !vault.busy
                onClicked: vault.newRecord()
            }
            OrielAction {
                motionTheme: vault.app.theme
                text: qsTranslate("OrielUI", "Importuj…")
                enabled: !vault.busy && !vaultTransfers.busy
                onClicked: vaultTransfers.importLegacy()
            }
        }
        Text {
            visible: vault.unlocked && vault.section === 0 && vault.records.length === 0
            text: qsTranslate("OrielUI", "Nie zapisano jeszcze żadnych haseł.")
            color: vault.app.theme.muted
            font.pixelSize: 14
        }
        ListView {
            visible: vault.unlocked && vault.section === 0
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            spacing: 8
            reuseItems: true
            boundsBehavior: Flickable.StopAtBounds
            model: vault.records.filter(function (r) {
                return (r.origin + " " + r.username + " " + r.label).toLocaleLowerCase().indexOf(
                            filter.text.toLocaleLowerCase()) >= 0
            })
            delegate: Rectangle {
                id: passwordRow
                required property var modelData
                width: Math.max(0, ListView.view.width - 10)
                height: 114
                color: vault.app.theme.card
                radius: 10
                border.color: vault.app.theme.border
                ColumnLayout {
                    anchors.fill: parent
                    anchors.margins: 12
                    spacing: 8
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 10
                        OrielIconTile {
                            motionTheme: vault.app.theme
                            glyph: "key"
                        }
                        ColumnLayout {
                            Layout.fillWidth: true
                            Layout.minimumWidth: 0
                            spacing: 4
                            Text {
                                Layout.fillWidth: true
                                text: passwordRow.modelData.label || passwordRow.modelData.origin
                                textFormat: Text.PlainText
                                color: vault.app.theme.ink
                                font.pixelSize: 14
                                font.weight: Font.DemiBold
                                elide: Text.ElideRight
                            }
                            Text {
                                Layout.fillWidth: true
                                text: passwordRow.modelData.origin + " · "
                                      + passwordRow.modelData.username
                                textFormat: Text.PlainText
                                color: vault.app.theme.muted
                                font.pixelSize: 12
                                elide: Text.ElideRight
                            }
                        }
                    }
                    RowLayout {
                        OrielAction {
                            motionTheme: vault.app.theme
                            text: qsTranslate("OrielUI", "Wypełnij")
                            enabled: !vault.busy
                            onClicked: vault.fill(passwordRow.modelData)
                        }
                        OrielAction {
                            motionTheme: vault.app.theme
                            text: qsTranslate("OrielUI", "Pokaż")
                            enabled: !vault.busy
                            onClicked: vault.reveal(passwordRow.modelData)
                        }
                        OrielAction {
                            motionTheme: vault.app.theme
                            text: qsTranslate("OrielUI", "Edytuj")
                            enabled: !vault.busy
                            onClicked: vault.editRecord(passwordRow.modelData)
                        }
                        Item {
                            Layout.fillWidth: true
                        }
                        IconButton {
                            motionTheme: vault.app.theme
                            glyph: "trash"
                            label: qsTranslate("OrielUI", "Usuń hasło")
                            enabled: !vault.busy
                            onClicked: {
                                deleteDialog.recordId = passwordRow.modelData.id
                                deleteDialog.open()
                            }
                        }
                    }
                }
            }
            ScrollBar.vertical: ScrollBar {}
        }
        Loader {
            id: codesLoader
            active: vault.unlocked && vault.section === 1
            visible: active
            Layout.fillWidth: true
            Layout.fillHeight: true
            sourceComponent: TotpPanel {
                app: vault.app
                transfers: vaultTransfers
            }
        }
    }
    VaultTransfers {
        id: vaultTransfers
        app: vault.app
        onTransferFinished: function (operation, result) {
            const details = result["import"] || result
            vault.app.toast(operation === "codes_export" ? qsTranslate("OrielUI",
                                                                       "Zapisano zaszyfrowaną kopię kodów 2FA.") :
                                                           operation === "import" ? qsTranslate(
                                                                                        "OrielUI",
                                                                                        "Import zakończony: ")
                                                                                    + (details.added
                                                                                       || 0) + qsTranslate(
                                                                                        "OrielUI",
                                                                                        " haseł i ")
                                                                                    + (details.codes_added
                                                                                       || 0) + qsTranslate(
                                                                                        "OrielUI",
                                                                                        " kodów 2FA.") :
                                                                                    qsTranslate(
                                                                                        "OrielUI",
                                                                                        "Zaimportowano kody 2FA: ")
                                                                                    + (details.added
                                                                                       || 0))
            if (operation === "import")
                vault.refresh()
            else {
                const panel = codesLoader.item as TotpPanel
                if (panel)
                    panel.refresh()
            }
        }
        onTransferFailed: function (message) {
            vault.message = message
        }
    }
    OrielDialog {
        id: recordDialog
        app: vault.app
        parent: Overlay.overlay
        anchors.centerIn: parent
        width: Math.min(520, vault.app.width - 40)
        modal: true
        standardButtons: Dialog.Save | Dialog.Cancel
        onAccepted: {
            var record = {
                origin: recordOrigin.text,
                container_id: vault.editContainer,
                username: recordUsername.text,
                password: recordPassword.text,
                label: recordLabel.text
            }
            if (vault.editId)
                record.id = vault.editId
            vault.busy = true
            vault.app.vaultCall("save", {
                                    record: record
                                }, function (result) {
                                    vault.busy = false
                                    if (result.ok)
                                        vault.refresh()
                                    else
                                        vault.message = UiText.error(result.error) || qsTranslate(
                                                    "OrielUI", "Nie udało się zapisać hasła.")
                                })
            recordPassword.text = ""
        }
        onClosed: recordPassword.text = ""
        contentItem: ColumnLayout {
            spacing: 12
            OrielField {
                id: recordLabel
                motionTheme: vault.app.theme
                Layout.fillWidth: true
                placeholderText: qsTranslate("OrielUI", "Nazwa wpisu")
                Accessible.name: placeholderText
            }
            OrielField {
                id: recordOrigin
                motionTheme: vault.app.theme
                Layout.fillWidth: true
                placeholderText: qsTranslate("OrielUI", "Witryna, np. https://example.com")
                Accessible.name: placeholderText
            }
            Label {
                Layout.fillWidth: true
                text: vault.editContainer === vault.app.activeTab.container_id ? qsTranslate(
                                                                                     "OrielUI",
                                                                                     "Kontener aktywnej karty") :
                                                                                 qsTranslate(
                                                                                     "OrielUI",
                                                                                     "Inny kontener: ")
                                                                                 + vault.editContainer
                textFormat: Text.PlainText
                color: vault.app.theme.muted
                wrapMode: Text.WrapAnywhere
            }
            OrielAction {
                motionTheme: vault.app.theme
                visible: vault.editContainer !== vault.app.activeTab.container_id
                text: qsTranslate("OrielUI", "Przypisz do aktywnej karty")
                onClicked: vault.editContainer = vault.app.activeTab.container_id
            }
            OrielField {
                id: recordUsername
                motionTheme: vault.app.theme
                Layout.fillWidth: true
                placeholderText: qsTranslate("OrielUI", "Login lub e-mail")
                Accessible.name: placeholderText
                inputMethodHints: Qt.ImhNoPredictiveText | Qt.ImhNoAutoUppercase
            }
            OrielField {
                id: recordPassword
                motionTheme: vault.app.theme
                Layout.fillWidth: true
                placeholderText: qsTranslate("OrielUI", "Hasło")
                Accessible.name: placeholderText
                echoMode: TextInput.Password
                inputMethodHints: Qt.ImhSensitiveData | Qt.ImhNoPredictiveText
                                  | Qt.ImhNoAutoUppercase
            }
        }
    }
    OrielDialog {
        id: revealDialog
        app: vault.app
        parent: Overlay.overlay
        anchors.centerIn: parent
        width: Math.min(500, vault.app.width - 40)
        modal: true
        standardButtons: Dialog.Close
        onClosed: {
            revealedPassword.text = ""
            revealTimer.stop()
        }
        contentItem: OrielField {
            id: revealedPassword
            motionTheme: vault.app.theme
            readOnly: true
            selectByMouse: true
            Accessible.name: qsTranslate("OrielUI", "Ujawnione hasło")
            inputMethodHints: Qt.ImhSensitiveData | Qt.ImhNoPredictiveText
        }
    }
    Timer {
        id: revealTimer
        interval: 30000
        onTriggered: revealDialog.close()
    }
    OrielDialog {
        id: deleteDialog
        app: vault.app
        property string recordId: ""
        parent: Overlay.overlay
        anchors.centerIn: parent
        width: Math.min(440, vault.app.width - 40)
        title: qsTranslate("OrielUI", "Usunąć hasło z sejfu?")
        modal: true
        standardButtons: Dialog.Yes | Dialog.No
        onAccepted: {
            vault.busy = true
            vault.app.vaultCall("remove", {
                                    id: recordId
                                }, function (result) {
                                    vault.busy = false
                                    if (result.ok)
                                        vault.refresh()
                                    else
                                        vault.message = UiText.error(result.error) || qsTranslate(
                                                    "OrielUI", "Nie udało się usunąć wpisu.")
                                })
        }
        contentItem: Label {
            text: qsTranslate("OrielUI", "Ten zapisany wpis zostanie usunięty z sejfu.")
            wrapMode: Text.WordWrap
        }
    }
}
