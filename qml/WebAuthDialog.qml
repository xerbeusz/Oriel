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
    readonly property int requestState: request ? request.state : -1
    readonly property bool contextAllowed: !!pageSurface.webView && pageSurface.visible && pageSurface.selected &&
        app.state.route === "browser" && app.state.active_id === pageSurface.tabId &&
        app.state.active_profile === pageSurface.tabState.profile_id && !pageSurface.homeShown &&
        !pageSurface.readerActive && !pageSurface.inPictureInPicture && !app.pageFullscreen &&
        !pageSurface.loadError && !pageSurface.certificateIssue

    function current() {
        return !!request && contextAllowed && pageSurface.webView === boundView &&
            pageSurface.webView.url.toString() === boundAddress &&
            pageSurface.tabState.profile_id === boundProfile &&
            pageSurface.tabState.container_id === boundContainer &&
            !!pageSurface.tabState.private === boundPrivate
    }
    function terminal(value) {
        return value === WebEngineWebAuthUxRequest.WebAuthUxState.Completed ||
            value === WebEngineWebAuthUxRequest.WebAuthUxState.Cancelled
    }
    function begin(value) {
        if (!value) return
        if (value === request) return
        if (request || !contextAllowed || !app.active ||
            !app.originForUrl(pageSurface.webView.url.toString()).startsWith("https://")) {
            value.cancel()
            return
        }
        if (terminal(value.state)) return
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
        pin.text = ""
        if (dialog.visible) dialog.close()
    }
    function cancel() {
        if (!request && !boundView) return
        const previous = request
        finish()
        if (previous && !terminal(previous.state)) previous.cancel()
    }
    function refresh() {
        if (!request || terminal(request.state)) { finish(); return }
        if (!current()) { cancel(); return }
        responding = false
        pin.text = ""
        if (!dialog.visible) dialog.open()
        if (requestState === WebEngineWebAuthUxRequest.WebAuthUxState.CollectPin)
            Qt.callLater(function() { if (controller.current() && pin.visible) pin.forceActiveFocus() })
    }
    function choose(name) {
        if (!current() || !app.active || responding ||
            requestState !== WebEngineWebAuthUxRequest.WebAuthUxState.SelectAccount ||
            Array.prototype.indexOf.call(request.userNames, name) < 0) return
        responding = true
        request.setSelectedAccount(name)
    }
    function sendPin() {
        if (!current() || !app.active || responding ||
            requestState !== WebEngineWebAuthUxRequest.WebAuthUxState.CollectPin ||
            pin.text.length < Math.max(1, request.pinRequest.minPinLength)) return
        const value = pin.text
        pin.text = ""
        responding = true
        request.setPin(value)
    }
    function retry() {
        if (!current() || !app.active || responding ||
            requestState !== WebEngineWebAuthUxRequest.WebAuthUxState.RequestFailed) return
        responding = true
        request.retry()
    }
    readonly property string contextKey: String(pageSurface.tabState.profile_id) + ":" +
        String(pageSurface.tabState.container_id) + ":" + String(!!pageSurface.tabState.private)
    onContextAllowedChanged: if (!contextAllowed && request) cancel()
    onContextKeyChanged: if (request && !current()) cancel()
    onRequestChanged: if (!request && boundView) finish()
    Connections {
        target: controller.request
        function onStateChanged(state) { controller.refresh() }
    }
    Component.onDestruction: {
        const previous = request
        boundView = null
        request = null
        if (previous && !terminal(previous.state)) previous.cancel()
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
        onClosed: if (controller.request) controller.cancel()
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
                model: visible && controller.request ? controller.request.userNames : []
                spacing: 4
                delegate: OrielAction {
                    required property string modelData
                    motionTheme: controller.app.theme
                    width: accounts.width
                    text: modelData
                    enabled: !controller.responding
                    onClicked: controller.choose(modelData)
                }
                ScrollBar.vertical: ScrollBar {}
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
                enabled: !controller.responding
                onAccepted: controller.sendPin()
            }
            OrielAction {
                motionTheme: controller.app.theme
                primary: true
                visible: pin.visible
                text: "OK"
                enabled: visible && !!controller.request && !controller.responding &&
                    pin.text.length >= Math.max(1, controller.request.pinRequest.minPinLength)
                onClicked: controller.sendPin()
            }
            Label {
                Layout.fillWidth: true
                visible: controller.requestState === WebEngineWebAuthUxRequest.WebAuthUxState.FinishTokenCollection
                text: "Touch or activate your security key."
                wrapMode: Text.WordWrap
            }
            Label {
                Layout.fillWidth: true
                visible: controller.requestState === WebEngineWebAuthUxRequest.WebAuthUxState.RequestFailed
                text: "Authentication failed."
                wrapMode: Text.WordWrap
            }
            OrielAction {
                motionTheme: controller.app.theme
                visible: controller.requestState === WebEngineWebAuthUxRequest.WebAuthUxState.RequestFailed
                text: qsTranslate("OrielUI", "Spróbuj ponownie")
                enabled: !controller.responding
                onClicked: controller.retry()
            }
            BusyIndicator {
                Layout.alignment: Qt.AlignHCenter
                running: controller.responding ||
                    controller.requestState === WebEngineWebAuthUxRequest.WebAuthUxState.NotStarted ||
                    controller.requestState === WebEngineWebAuthUxRequest.WebAuthUxState.FinishTokenCollection
                visible: running
            }
        }
    }
}
