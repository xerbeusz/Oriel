pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtWebEngine

Item {
    id: controller
    required property var app
    required property var pageSurface
    property WebEngineWebAuthUxRequest request: null
    property var boundView: null
    property string boundAddress: ""
    property string boundProfile: ""
    property string boundContainer: ""
    property bool boundPrivate: false
    property bool responding: false
    property var pinDetails: null
    property var accountNames: []
    property int failureReason: -1
    readonly property int requestState: request ? request.state : -1
    readonly property var contextView: pageSurface.webView
    readonly property string contextAddress: contextView ? contextView.url.toString() : ""
    readonly property bool contextAllowed: !!pageSurface.webView && pageSurface.visible && pageSurface.selected && app.state.route === "browser" && app.state.active_id === pageSurface.tabId && app.state.active_profile === pageSurface.tabState.profile_id && !pageSurface.homeShown && !pageSurface.readerActive && !pageSurface.inPictureInPicture && !app.pageFullscreen && !pageSurface.loadError && !pageSurface.certificateIssue

    function current() {
        return !!request && contextAllowed && pageSurface.webView === boundView && pageSurface.webView.url.toString() === boundAddress && pageSurface.tabState.profile_id === boundProfile && pageSurface.tabState.container_id === boundContainer && !!pageSurface.tabState.private === boundPrivate
    }
    function terminal(value) {
        return value === WebEngineWebAuthUxRequest.WebAuthUxState.Completed || value === WebEngineWebAuthUxRequest.WebAuthUxState.Cancelled
    }
    function begin(value) {
        if (!value)
            return
        if (value === request)
            return
        if (terminal(value.state))
            return
        if (request || !contextAllowed || !app.active || !app.originForUrl(pageSurface.webView.url.toString()).startsWith("https://")) {
            value.cancel()
            return
        }
        boundView = pageSurface.webView
        boundAddress = boundView.url.toString()
        boundProfile = pageSurface.tabState.profile_id
        boundContainer = pageSurface.tabState.container_id
        boundPrivate = !!pageSurface.tabState.private
        request = value
        refresh()
    }
    function finish() {
        boundView = null
        boundAddress = ""
        boundProfile = ""
        boundContainer = ""
        boundPrivate = false
        request = null
        responding = false
        pinDetails = null
        accountNames = []
        failureReason = -1
        pin.text = ""
        pinConfirmation.text = ""
        if (dialog.visible)
            dialog.close()
    }
    function cancel() {
        if (!request && !boundView)
            return
        const previous = request
        finish()
        if (previous && !terminal(previous.state))
            previous.cancel()
    }
    function refresh() {
        if (!request || terminal(request.state)) {
            finish()
            return
        }
        if (!current()) {
            cancel()
            return
        }
        // Qt declares these request properties CONSTANT. Snapshot them on every
        // state signal, even CollectPin -> CollectPin, so retries update the UI.
        if (requestState === WebEngineWebAuthUxRequest.WebAuthUxState.CollectPin) {
            const details = request.pinRequest
            pinDetails = {
                reason: details.reason,
                error: details.error,
                minPinLength: details.minPinLength,
                remainingAttempts: details.remainingAttempts
            }
        } else
            pinDetails = null
        accountNames = requestState === WebEngineWebAuthUxRequest.WebAuthUxState.SelectAccount ? Array.prototype.slice.call(request.userNames) : []
        failureReason = requestState === WebEngineWebAuthUxRequest.WebAuthUxState.RequestFailed ? request.requestFailureReason : -1
        responding = false
        pin.text = ""
        pinConfirmation.text = ""
        if (!dialog.visible)
            dialog.open()
        if (requestState === WebEngineWebAuthUxRequest.WebAuthUxState.CollectPin)
            Qt.callLater(function () {
                if (controller.current() && pin.visible)
                    pin.forceActiveFocus()
            })
    }
    function choose(name) {
        if (!current() || !app.active || responding || requestState !== WebEngineWebAuthUxRequest.WebAuthUxState.SelectAccount || Array.prototype.indexOf.call(request.userNames, name) < 0)
            return
        responding = true
        request.setSelectedAccount(name)
    }
    function sendPin() {
        if (!current() || !app.active || responding || requestState !== WebEngineWebAuthUxRequest.WebAuthUxState.CollectPin || !pinReady())
            return
        const value = pin.text
        pin.text = ""
        pinConfirmation.text = ""
        responding = true
        request.setPin(value)
    }
    function settingPin() {
        return !!pinDetails && (pinDetails.reason === WebEngineWebAuthUxRequest.PinEntryReason.Set || pinDetails.reason === WebEngineWebAuthUxRequest.PinEntryReason.Change)
    }
    function validPin(value) {
        if (!pinDetails || !value || value.charCodeAt(value.length - 1) === 0)
            return false
        // Match Chromium's device::pin::ValidatePIN: at least four Unicode
        // code points, minPinLength UTF-8 bytes and at most 63 UTF-8 bytes.
        // encodeURIComponent also rejects unpaired UTF-16 surrogates.
        try {
            const bytes = encodeURIComponent(value).replace(/%[0-9A-F]{2}/g, "x").length
            return Array.from(value).length >= 4 && bytes >= Math.max(1, pinDetails.minPinLength) && bytes <= 63
        } catch (_) {
            return false
        }
    }
    function pinReady() {
        return validPin(pin.text) && (!settingPin() || pin.text === pinConfirmation.text)
    }
    function pinPrompt() {
        if (!pinDetails)
            return ""
        if (pinDetails.reason === WebEngineWebAuthUxRequest.PinEntryReason.Set)
            return qsTranslate("OrielUI", "Ustaw PIN klucza bezpieczeństwa")
        if (pinDetails.reason === WebEngineWebAuthUxRequest.PinEntryReason.Change)
            return qsTranslate("OrielUI", "Ustaw nowy PIN klucza bezpieczeństwa")
        return qsTranslate("OrielUI", "Wpisz PIN klucza bezpieczeństwa")
    }
    function pinErrorMessage() {
        if (!pinDetails)
            return ""
        switch (pinDetails.error) {
        case WebEngineWebAuthUxRequest.PinEntryError.InternalUvLocked:
            return qsTranslate("OrielUI", "Weryfikacja biometryczna klucza jest zablokowana. Wpisz jego PIN.")
        case WebEngineWebAuthUxRequest.PinEntryError.WrongPin:
            return qsTranslate("OrielUI", "Nieprawidłowy PIN klucza bezpieczeństwa.")
        case WebEngineWebAuthUxRequest.PinEntryError.TooShort:
            return qsTranslate("OrielUI", "PIN jest za krótki.")
        case WebEngineWebAuthUxRequest.PinEntryError.InvalidCharacters:
            return qsTranslate("OrielUI", "PIN zawiera niedozwolone znaki lub jest za długi.")
        case WebEngineWebAuthUxRequest.PinEntryError.SameAsCurrentPin:
            return qsTranslate("OrielUI", "Nowy PIN musi się różnić od dotychczasowego.")
        default:
            return ""
        }
    }
    function pinAttemptsMessage() {
        if (!pinDetails || pinDetails.reason !== WebEngineWebAuthUxRequest.PinEntryReason.Challenge || pinDetails.remainingAttempts < 0)
            return ""
        return qsTranslate("OrielUI", "Pozostałe próby PIN: %1").arg(pinDetails.remainingAttempts)
    }
    function waitingForAuthenticator() {
        return requestState === WebEngineWebAuthUxRequest.WebAuthUxState.NotStarted || requestState === WebEngineWebAuthUxRequest.WebAuthUxState.Discovery || requestState === WebEngineWebAuthUxRequest.WebAuthUxState.FinishTokenCollection
    }
    function statusMessage() {
        if (requestState === WebEngineWebAuthUxRequest.WebAuthUxState.Discovery)
            return qsTranslate("OrielUI", "Podłącz klucz bezpieczeństwa, aby kontynuować.")
        if (requestState === WebEngineWebAuthUxRequest.WebAuthUxState.FinishTokenCollection)
            return qsTranslate("OrielUI", "Dotknij lub aktywuj klucz bezpieczeństwa, aby potwierdzić.")
        return qsTranslate("OrielUI", "Oczekiwanie na klucz bezpieczeństwa…")
    }
    function failureMessage() {
        if (!request)
            return ""
        switch (failureReason) {
        case WebEngineWebAuthUxRequest.RequestFailureReason.Timeout:
            return qsTranslate("OrielUI", "Upłynął czas oczekiwania na klucz bezpieczeństwa.")
        case WebEngineWebAuthUxRequest.RequestFailureReason.KeyNotRegistered:
            return qsTranslate("OrielUI", "Ten klucz nie zawiera konta dla tej witryny. Użyj innego klucza.")
        case WebEngineWebAuthUxRequest.RequestFailureReason.KeyAlreadyRegistered:
            return qsTranslate("OrielUI", "Ten klucz jest już zarejestrowany w tej witrynie.")
        case WebEngineWebAuthUxRequest.RequestFailureReason.SoftPinBlock:
            return qsTranslate("OrielUI", "PIN jest tymczasowo zablokowany. Odłącz i ponownie podłącz klucz.")
        case WebEngineWebAuthUxRequest.RequestFailureReason.HardPinBlock:
            return qsTranslate("OrielUI", "PIN klucza jest zablokowany. Użyj innego klucza lub sprawdź opcje producenta.")
        case WebEngineWebAuthUxRequest.RequestFailureReason.AuthenticatorRemovedDuringPinEntry:
            return qsTranslate("OrielUI", "Klucz został odłączony podczas wpisywania PIN-u. Podłącz go ponownie.")
        case WebEngineWebAuthUxRequest.RequestFailureReason.AuthenticatorMissingResidentKeys:
            return qsTranslate("OrielUI", "Ten klucz nie obsługuje zapisywania passkeys. Użyj innego klucza.")
        case WebEngineWebAuthUxRequest.RequestFailureReason.AuthenticatorMissingUserVerification:
            return qsTranslate("OrielUI", "Ten klucz nie obsługuje wymaganej weryfikacji użytkownika.")
        case WebEngineWebAuthUxRequest.RequestFailureReason.AuthenticatorMissingLargeBlob:
            return qsTranslate("OrielUI", "Ten klucz nie obsługuje danych wymaganych przez witrynę.")
        case WebEngineWebAuthUxRequest.RequestFailureReason.NoCommonAlgorithms:
            return qsTranslate("OrielUI", "Ten klucz nie obsługuje algorytmów wymaganych przez witrynę.")
        case WebEngineWebAuthUxRequest.RequestFailureReason.StorageFull:
            return qsTranslate("OrielUI", "W kluczu brakuje miejsca na kolejne passkey. Użyj innego klucza.")
        case WebEngineWebAuthUxRequest.RequestFailureReason.UserConsentDenied:
        case WebEngineWebAuthUxRequest.RequestFailureReason.WinUserCancelled:
            return qsTranslate("OrielUI", "Potwierdzenie kluczem bezpieczeństwa zostało anulowane.")
        default:
            return qsTranslate("OrielUI", "Nie udało się potwierdzić tożsamości kluczem bezpieczeństwa.")
        }
    }
    function retry() {
        if (!current() || !app.active || responding || requestState !== WebEngineWebAuthUxRequest.WebAuthUxState.RequestFailed)
            return
        responding = true
        request.retry()
    }
    readonly property string contextKey: String(pageSurface.tabState.profile_id) + ":" + String(pageSurface.tabState.container_id) + ":" + String(!!pageSurface.tabState.private)
    onContextAllowedChanged: if (!contextAllowed && request)
        cancel()
    onContextKeyChanged: if (request && !current())
        cancel()
    onContextViewChanged: if (request && !current())
        cancel()
    onContextAddressChanged: if (request && !current())
        cancel()
    onRequestChanged: if (!request && boundView)
        finish()
    Connections {
        target: controller.request
        function onStateChanged(state) {
            controller.refresh()
        }
    }
    Component.onDestruction: {
        const previous = request
        boundView = null
        request = null
        pin.text = ""
        pinConfirmation.text = ""
        if (previous && !terminal(previous.state))
            previous.cancel()
    }
    OrielDialog {
        id: dialog
        app: controller.app
        glyph: "key"
        title: "Passkeys · WebAuthn"
        parent: Overlay.overlay
        anchors.centerIn: parent
        width: Math.min(460, controller.app.width - 40)
        modal: true
        closePolicy: Popup.CloseOnEscape
        standardButtons: Dialog.Cancel
        onRejected: controller.cancel()
        onClosed: if (controller.request)
            controller.cancel()
        contentItem: ColumnLayout {
            spacing: 12
            Label {
                Layout.fillWidth: true
                text: controller.request ? controller.request.relyingPartyId : ""
                textFormat: Text.PlainText
                font.bold: true
                wrapMode: Text.WrapAnywhere
            }
            Label {
                Layout.fillWidth: true
                visible: controller.requestState === WebEngineWebAuthUxRequest.WebAuthUxState.SelectAccount
                text: qsTranslate("OrielUI", "Wybierz zapisane konto")
                wrapMode: Text.WordWrap
            }
            ListView {
                id: accounts
                Layout.fillWidth: true
                Layout.preferredHeight: Math.min(200, Math.max(36, count * 40))
                visible: controller.requestState === WebEngineWebAuthUxRequest.WebAuthUxState.SelectAccount
                clip: true
                model: visible ? controller.accountNames : []
                spacing: 4
                delegate: OrielAction {
                    required property string modelData
                    motionTheme: controller.app.theme
                    width: accounts.width
                    text: modelData || qsTranslate("OrielUI", "Konto bez nazwy")
                    enabled: controller.app.active && !controller.responding
                    onClicked: controller.choose(modelData)
                }
                ScrollBar.vertical: ScrollBar {}
            }
            Label {
                Layout.fillWidth: true
                visible: pin.visible
                text: controller.pinPrompt()
                textFormat: Text.PlainText
                wrapMode: Text.WordWrap
            }
            OrielField {
                id: pin
                motionTheme: controller.app.theme
                Layout.fillWidth: true
                visible: controller.requestState === WebEngineWebAuthUxRequest.WebAuthUxState.CollectPin
                placeholderText: "PIN"
                Accessible.name: "PIN"
                echoMode: TextInput.Password
                inputMethodHints: Qt.ImhSensitiveData | Qt.ImhNoPredictiveText | Qt.ImhNoAutoUppercase
                maximumLength: 63
                enabled: controller.app.active && !controller.responding
                onAccepted: {
                    if (controller.settingPin())
                        pinConfirmation.forceActiveFocus()
                    else
                        controller.sendPin()
                }
            }
            OrielField {
                id: pinConfirmation
                motionTheme: controller.app.theme
                Layout.fillWidth: true
                visible: pin.visible && controller.settingPin()
                placeholderText: qsTranslate("OrielUI", "Powtórz nowy PIN")
                Accessible.name: placeholderText
                echoMode: TextInput.Password
                inputMethodHints: Qt.ImhSensitiveData | Qt.ImhNoPredictiveText | Qt.ImhNoAutoUppercase
                maximumLength: 63
                enabled: controller.app.active && !controller.responding
                onAccepted: controller.sendPin()
            }
            Label {
                Layout.fillWidth: true
                visible: pin.visible && text.length > 0
                text: controller.pinErrorMessage()
                textFormat: Text.PlainText
                wrapMode: Text.WordWrap
            }
            Label {
                Layout.fillWidth: true
                visible: pin.visible && text.length > 0
                text: controller.pinAttemptsMessage()
                textFormat: Text.PlainText
                wrapMode: Text.WordWrap
            }
            OrielAction {
                motionTheme: controller.app.theme
                primary: true
                visible: pin.visible
                text: "OK"
                enabled: visible && controller.app.active && !controller.responding && controller.pinReady()
                onClicked: controller.sendPin()
            }
            Label {
                Layout.fillWidth: true
                visible: controller.waitingForAuthenticator()
                text: controller.statusMessage()
                textFormat: Text.PlainText
                wrapMode: Text.WordWrap
            }
            Label {
                Layout.fillWidth: true
                visible: controller.requestState === WebEngineWebAuthUxRequest.WebAuthUxState.RequestFailed
                text: controller.failureMessage()
                textFormat: Text.PlainText
                wrapMode: Text.WordWrap
            }
            OrielAction {
                motionTheme: controller.app.theme
                visible: controller.requestState === WebEngineWebAuthUxRequest.WebAuthUxState.RequestFailed
                text: qsTranslate("OrielUI", "Spróbuj ponownie")
                enabled: controller.app.active && !controller.responding
                onClicked: controller.retry()
            }
            BusyIndicator {
                Layout.alignment: Qt.AlignHCenter
                running: controller.responding || controller.waitingForAuthenticator()
                visible: running
            }
        }
    }
}
