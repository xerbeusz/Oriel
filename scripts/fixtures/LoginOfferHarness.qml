import QtQuick
import QtQuick.Controls
import QtWebEngine
import "../../qml" as Oriel

ApplicationWindow {
    id: harness
    width: 900
    height: 700
    visible: true
    property alias webView: page
    property string pageUrl: page.url.toString()
    property bool pageLoading: page.loading
    property string jsResult: ""
    property int childDepth: 1
    property bool lockOnInspect: false
    property bool notificationHost: false
    property string inspectKind: "new"
    property bool manualButtonVisible: false
    property string fillUsername: "fixtureuser"
    property string fillPassword: "fixturepassword"
    function evaluate(expression, world) {
        jsResult = ""
        page.runJavaScript(expression, world, function (result) {
            harness.jsResult = JSON.stringify({
                value: result
            })
        })
    }
    function evaluateChild(expression, world) {
        jsResult = ""
        var frame = page.mainFrame
        for (var depth = 0; depth < childDepth; ++depth) {
            var frames = frame.children
            if (!frames.length) {
                jsResult = JSON.stringify({
                    error: "missing child frame"
                })
                return
            }
            frame = frames[0]
        }
        frame.runJavaScript(expression, world, function (result) {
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
            profile_id: "fixture-profile",
            container_id: "fixture-container",
            private: enabled
        }
    }
    function mainHasScan() {
        return Object.values(offer.documents).some(function (item) {
            return item.main
        })
    }
    function setVaultLocked(locked) {
        fixtureApp.vaultStatus = {
            unlocked: !locked,
            exists: true,
            busy: false,
            profile_id: "fixture-profile"
        }
    }

    Oriel.Theme {
        id: palette
        motionEnabled: false
    }
    QtObject {
        id: fixtureApp
        property bool offerPasswordsEnabled: true
        property bool passwordNotificationsEnabled: harness.notificationHost
        property bool autoFillEnabled: false
        property bool active: true
        property bool pageFullscreen: false
        property real uiScale: 1
        property var theme: palette
        property var state: ({
                route: "browser",
                active_id: "fixture-tab",
                active_profile: "fixture-profile"
            })
        property var vaultStatus: ({
                unlocked: true,
                exists: true,
                busy: false,
                profile_id: "fixture-profile"
            })
        function originForUrl(url) {
            return fixtureDriver.originForUrl(String(url))
        }
        function vaultCall(operation, args, callback) {
            fixtureDriver.vaultCall(operation, JSON.stringify(args))
            Qt.callLater(function () {
                if (operation === "frame_login_inspect" && harness.lockOnInspect) {
                    harness.setVaultLocked(true)
                    callback({
                        ok: false
                    })
                } else if (operation === "frame_login_inspect")
                    callback({
                        ok: true,
                        kind: harness.inspectKind,
                        revision: "fixture-revision"
                    })
                else if (operation === "frame_login_save")
                    callback({
                        ok: true
                    })
                else if (operation === "frame_fill") {
                    var data = {
                        origin: args.origin,
                        token: args.token,
                        document_id: args.document_id,
                        form_key: args.form_key,
                        username: harness.fillUsername,
                        password: harness.fillPassword,
                        automatic: false
                    }
                    callback({
                        ok: true,
                        script: "globalThis.__orielPasswordAgent?.fill(" + JSON.stringify(data) + ") || ({ok:false})"
                    })
                } else
                    callback({
                        ok: false
                    })
            })
        }
        function toast(message) {
            fixtureDriver.event("toast")
        }
        function act(operation, args) {
            fixtureDriver.event("act:" + operation)
        }
    }
    Item {
        id: surface
        anchors.fill: parent
        property alias webView: page
        property string tabId: "fixture-tab"
        property var tabState: ({
                profile_id: "fixture-profile",
                container_id: "fixture-container",
                private: false
            })
        property bool selected: true
        property bool homeShown: false
        property bool readerActive: false
        property bool inPictureInPicture: false
        property bool inPane: false
        property string certificateIssue: ""
        property string loadError: ""
        WebEngineView {
            id: page
            anchors.fill: parent
            focus: true
            profile: WebEngineProfile {
                offTheRecord: true
            }
            onUrlChanged: offer.urlChanged()
            onNavigationRequested: function (request) {
                fixtureDriver.navigation(request.navigationType, request.isMainFrame, request.hasFormData, request.userInitiated)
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
                // This ephemeral test server alone uses a self-signed certificate.
                // The application certificate policy is not loaded or changed.
                const origin = fixtureApp.originForUrl(error.url.toString())
                if (origin === fixtureOrigin || origin === fixtureOtherOrigin)
                    error.acceptCertificate()
                else
                    error.rejectCertificate()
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
            text: "Fill fixture account"
            onClicked: {
                // Match VaultPage's native action: restore page focus before
                // requesting the isolated-world scan on the next event turn.
                page.forceActiveFocus()
                Qt.callLater(function () {
                    offer.requestManualFill({
                        id: "11111111-1111-4111-8111-111111111111",
                        origin: fixtureOrigin,
                        container_id: surface.tabState.container_id
                    })
                })
            }
        }
    }
}
