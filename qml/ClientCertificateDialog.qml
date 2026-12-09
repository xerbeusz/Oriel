pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtWebEngine

Item {
    id: controller
    required property var app
    required property var pageSurface
    property WebEngineClientCertificateSelection request: null
    property var boundView: null
    property string boundContext: ""
    property string requestingOrigin: ""
    property var certificates: []
    readonly property var contextView: pageSurface.webView
    readonly property string contextKey: String(pageSurface.tabId) + ":" + String(pageSurface.tabState.profile_id) + ":" + String(pageSurface.tabState.container_id) + ":" + String(!!pageSurface.tabState.private)
    readonly property bool contextAllowed: !!contextView && pageSurface.visible && pageSurface.selected && app.state.route === "browser" && app.state.active_id === pageSurface.tabId && app.state.active_profile === pageSurface.tabState.profile_id && !pageSurface.homeShown && !pageSurface.readerActive && !pageSurface.inPictureInPicture && !app.pageFullscreen && !pageSurface.loadError && !pageSurface.certificateIssue

    function current() {
        return !!request && contextAllowed && contextView === boundView && contextKey === boundContext
    }
    function begin(value) {
        if (!value || value === request)
            return
        // Qt supplies a scheme-relative host (//host:port) for TLS requests.
        const host = value.host.toString()
        const origin = app.originForUrl(host.startsWith("//") ? "https:" + host : host)
        // Qt supplies the requesting TLS host and eligible system identities.
        // Selecting an identity is always an explicit native user decision.
        if (request || !contextAllowed || !app.active || !origin.startsWith("https://") || !value.certificates.length) {
            value.selectNone()
            return
        }
        boundView = contextView
        boundContext = contextKey
        requestingOrigin = origin
        request = value
        certificates = Array.prototype.slice.call(value.certificates)
        dialog.open()
    }
    function finish() {
        request = null
        boundView = null
        boundContext = ""
        requestingOrigin = ""
        certificates = []
        if (dialog.visible)
            dialog.close()
    }
    function cancel() {
        const previous = request
        finish()
        if (previous)
            previous.selectNone()
    }
    function choose(index) {
        if (!current() || !app.active || !Number.isInteger(index) || index < 0 || index >= certificates.length || request.certificates[index] !== certificates[index])
            return
        const previous = request
        finish()
        // The key stays with the system/engine provider. QML receives only
        // certificate metadata and selects from this exact native request.
        previous.select(index)
    }
    onContextAllowedChanged: if (request && !contextAllowed)
        cancel()
    onContextKeyChanged: if (request && !current())
        cancel()
    onContextViewChanged: if (request && !current())
        cancel()
    Component.onDestruction: {
        const previous = request
        request = null
        certificates = []
        if (previous)
            previous.selectNone()
    }

    OrielDialog {
        id: dialog
        app: controller.app
        glyph: "key"
        title: qsTranslate("OrielUI", "Wybierz certyfikat do logowania")
        parent: Overlay.overlay
        anchors.centerIn: parent
        width: Math.min(540, Math.max(280, controller.app.width - 32))
        modal: true
        standardButtons: Dialog.Cancel
        onRejected: controller.cancel()
        onClosed: if (controller.request)
            controller.cancel()
        contentItem: ColumnLayout {
            spacing: 12
            Text {
                Layout.fillWidth: true
                text: controller.requestingOrigin
                textFormat: Text.PlainText
                wrapMode: Text.WrapAnywhere
                font.bold: true
                color: controller.app.theme.ink
            }
            Text {
                Layout.fillWidth: true
                text: qsTranslate("OrielUI", "Ta witryna prosi o potwierdzenie Twojej tożsamości certyfikatem.")
                textFormat: Text.PlainText
                wrapMode: Text.WordWrap
                color: controller.app.theme.muted
            }
            ScrollView {
                Layout.fillWidth: true
                Layout.preferredHeight: Math.min(340, identities.implicitHeight)
                contentWidth: availableWidth
                ColumnLayout {
                    id: identities
                    width: parent.width
                    spacing: 10
                    Repeater {
                        model: controller.certificates
                        delegate: ColumnLayout {
                            id: identity
                            required property int index
                            required property var modelData
                            Layout.fillWidth: true
                            spacing: 4
                            Text {
                                Layout.fillWidth: true
                                text: identity.modelData.subject
                                textFormat: Text.PlainText
                                wrapMode: Text.WrapAnywhere
                                color: controller.app.theme.ink
                            }
                            Text {
                                Layout.fillWidth: true
                                text: qsTranslate("OrielUI", "Wystawca: ") + identity.modelData.issuer
                                textFormat: Text.PlainText
                                wrapMode: Text.WrapAnywhere
                                color: controller.app.theme.muted
                            }
                            Text {
                                Layout.fillWidth: true
                                text: qsTranslate("OrielUI", "Ważny do: ") + Qt.formatDateTime(identity.modelData.expiryDate, Qt.DefaultLocaleShortDate)
                                textFormat: Text.PlainText
                                color: controller.app.theme.muted
                            }
                            OrielAction {
                                Layout.alignment: Qt.AlignRight
                                text: qsTranslate("OrielUI", "Użyj tego certyfikatu")
                                motionTheme: controller.app.theme
                                primary: true
                                enabled: controller.current() && controller.app.active
                                onClicked: controller.choose(identity.index)
                            }
                        }
                    }
                }
            }
        }
    }
}
