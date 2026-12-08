import QtQuick
import QtQuick.Controls
import QtWebEngine
import "../../qml" as Oriel

// Test-only adapter: use the actual controller, agent, channel, and popup with
// the production Rust operations/context/vault subprocess. The app snapshot
// and request transport replace Main/BrowserBackend; vault results are real.
ApplicationWindow {
    id: harness
    width: 900
    height: 700
    visible: true
    property var page: pageLoader.item
    property string pageUrl: page ? page.url.toString() : ""
    property bool pageLoading: page ? page.loading : false
    property string jsResult: ""
    property string selectedRecordId: ""
    property bool manualButtonVisible: false
    property var pendingReplies: ({})
    property var vaultState: fixtureApp.vaultStatus
    Component.onCompleted: pageLoader.active = true

    function evaluate(expression, world) {
        jsResult = ""
        page.runJavaScript(expression, world, function (result) {
            harness.jsResult = JSON.stringify({
                value: result
            })
        })
    }
    function navigate(path) {
        page.url = fixtureOrigin + path
    }
    function focusPage() {
        page.forceActiveFocus()
    }
    function setAutofillEnabled(enabled) {
        fixtureApp.autoFillEnabled = enabled
    }
    function setPrivate(enabled) {
        surface.tabState = {
            profile_id: fixtureProfile,
            container_id: fixtureContainer,
            private: enabled
        }
    }
    function applyVaultStatus(encoded) {
        fixtureApp.vaultStatus = JSON.parse(encoded)
    }
    function snapshotJson() {
        return JSON.stringify(fixtureApp.state)
    }
    function mainHasScan() {
        return Object.values(offer.documents).some(function (item) {
            return item.main
        })
    }

    Oriel.Theme {
        id: palette
        motionEnabled: false
    }
    WebEngineProfilePrototype {
        id: trustedProfile
        storageName: "oriel-real-vault-fixture"
        persistentStoragePath: fixtureWebProfilePath
        cachePath: fixtureWebCachePath
        additionalTrustedCertificateFiles: [fixtureCertificate]
    }
    QtObject {
        id: fixtureApp
        property bool offerPasswordsEnabled: true
        property bool autoFillEnabled: false
        property bool active: true
        property bool pageFullscreen: false
        property real uiScale: 1
        property var theme: palette
        property var state: ({
                route: "browser",
                active_id: fixtureTab,
                active_profile: fixtureProfile,
                tabs: [
                    {
                        id: fixtureTab,
                        profile_id: fixtureProfile,
                        container_id: fixtureContainer,
                        private: surface.tabState.private,
                        url: page ? page.url.toString() : ""
                    }
                ]
            })
        property var vaultStatus: JSON.parse(fixtureInitialVaultStatus)
        function originForUrl(url) {
            return fixtureDriver.originForUrl(String(url))
        }
        function vaultCall(operation, args, callback) {
            // This preserves Main's asynchronous result ordering: publish the
            // real native status before delivering a result to the controller.
            var id = fixtureDriver.dispatch(operation, JSON.stringify(args), JSON.stringify(state))
            harness.pendingReplies[id] = callback
        }
        function toast(message) {
            fixtureDriver.event("toast")
        }
        function act(operation, args) {
            fixtureDriver.event("act:" + operation)
        }
    }
    Connections {
        target: fixtureDriver
        function onVaultResult(requestId, encoded) {
            var reply = JSON.parse(encoded)
            fixtureApp.vaultStatus = reply.status
            var callback = harness.pendingReplies[requestId]
            delete harness.pendingReplies[requestId]
            if (callback)
                callback(reply.result)
        }
    }
    Item {
        id: surface
        anchors.fill: parent
        property var webView: harness.page
        property string tabId: fixtureTab
        property var tabState: ({
                profile_id: fixtureProfile,
                container_id: fixtureContainer,
                private: false
            })
        property bool selected: true
        property bool homeShown: false
        property bool readerActive: false
        property bool inPictureInPicture: false
        property bool inPane: false
        property string certificateIssue: ""
        property string loadError: ""
        Loader {
            id: pageLoader
            anchors.fill: parent
            active: false
            // instance() must run after the profile prototype completes, so its
            // explicit temporary CA is installed before the first navigation.
            sourceComponent: Component {
                WebEngineView {
                    anchors.fill: parent
                    focus: true
                    profile: trustedProfile.instance()
                    onUrlChanged: offer.urlChanged()
                    onNavigationRequested: function (request) {
                        offer.beforeNavigation(request)
                    }
                    onLoadingChanged: function (info) {
                        if (info.status === WebEngineView.LoadStartedStatus)
                            offer.loadingStarted()
                        else if (info.status === WebEngineView.LoadSucceededStatus)
                            offer.loadingSucceeded(info)
                        else if (info.status === WebEngineView.LoadFailedStatus || info.status === WebEngineView.LoadStoppedStatus) {
                            offer.clear()
                            fixtureDriver.event("load-failed")
                        }
                    }
                    onCertificateError: function (error) {
                        fixtureDriver.event("certificate-error")
                        error.rejectCertificate()
                    }
                }
            }
        }
        Oriel.LoginSaveOffer {
            id: offer
            objectName: "loginOffer"
            anchors.fill: parent
            app: fixtureApp
            pageSurface: surface
        }
        Button {
            objectName: "manualFillButton"
            visible: harness.manualButtonVisible
            x: 620
            y: 640
            width: 240
            height: 40
            z: 10
            text: "Fill stored fixture account"
            onClicked: {
                page.forceActiveFocus()
                Qt.callLater(function () {
                    offer.requestManualFill({
                        id: harness.selectedRecordId,
                        origin: fixtureOrigin,
                        container_id: surface.tabState.container_id
                    })
                })
            }
        }
    }
}
