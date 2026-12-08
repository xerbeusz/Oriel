import QtQuick
import QtQuick.Controls
import QtWebEngine
import "../../qml" as Oriel
import "../../qml/WebAuthCapabilities.js" as WebAuthCapabilities

ApplicationWindow {
    id: harness
    width: 900
    height: 700
    visible: true
    property string pageUrl: page.url.toString()
    property bool pageLoading: page.loading
    property string jsResult: ""
    property int webAuthState: webAuth.requestState
    onWebAuthStateChanged: fixtureDriver.event("webauth-state:" + webAuthState)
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
    Component.onCompleted: {
        if (fixtureWebAuthGuardEnabled) {
            var script = WebEngine.script()
            script.name = "oriel-webauth-capabilities-v1"
            script.worldId = WebEngineScript.MainWorld
            script.injectionPoint = WebEngineScript.DocumentCreation
            script.runsOnSubFrames = true
            script.sourceCode = WebAuthCapabilities.source
            page.userScripts.insert(script)
        }
    }

    Oriel.Theme {
        id: palette
        motionEnabled: false
    }
    QtObject {
        id: fixtureApp
        property bool active: true
        property bool pageFullscreen: false
        property int width: harness.width
        property var theme: palette
        property var state: ({
                                 route: "browser",
                                 active_id: "fixture-tab",
                                 active_profile: "fixture-profile"
                             })
        function originForUrl(url) {
            return fixtureDriver.originForUrl(String(url))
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
        property string certificateIssue: ""
        property string loadError: ""
        WebEngineView {
            id: page
            anchors.fill: parent
            focus: true
            profile: WebEngineProfile {
                offTheRecord: true
            }
            onUrlChanged: webAuth.cancel()
            onNavigationRequested: function (request) {
                if (request.isMainFrame)
                    webAuth.cancel()
            }
            onLoadingChanged: function (info) {
                if (info.status === WebEngineView.LoadStartedStatus)
                    webAuth.cancel()
                else if (info.status === WebEngineView.LoadFailedStatus)
                    fixtureDriver.event("load-failed")
            }
            onWebAuthUxRequested: function (request) {
                fixtureDriver.event("webauth-request")
                webAuth.begin(request)
            }
            onCertificateError: function (error) {
                if (fixtureApp.originForUrl(error.url.toString()) === fixtureOrigin)
                    error.acceptCertificate()
                else
                    error.rejectCertificate()
            }
        }
        Oriel.WebAuthDialog {
            id: webAuth
            objectName: "webAuthDialog"
            app: fixtureApp
            pageSurface: surface
        }
    }
}
