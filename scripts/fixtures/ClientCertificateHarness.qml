import QtQuick
import QtQuick.Controls
import QtWebEngine
import "../../qml" as Oriel

ApplicationWindow {
    id: harness
    width: 900
    height: 700
    visible: true
    property bool pageLoading: page.loading
    property int loads: 0
    property int requests: 0
    property string requestHost: ""
    property int eligibleCertificates: 0
    function navigate(path) {
        page.url = fixtureOrigin + path
    }
    function deactivateTab() {
        surface.selected = false
    }
    function choicePositions() {
        var queue = [certificate], points = [], seen = []
        while (queue.length && seen.length < 2000) {
            var item = queue.pop()
            if (!item || seen.indexOf(item) >= 0)
                continue
            seen.push(item)
            if (item.visible && typeof item.down === "boolean" && item.text === "Użyj tego certyfikatu") {
                var point = item.mapToItem(harness.contentItem, item.width / 2, item.height / 2)
                points.push([point.x, point.y])
            }
            if (item.children)
                for (var child of item.children)
                    queue.push(child)
            if (item.data)
                for (var child of item.data)
                    queue.push(child)
            if (item.contentItem)
                queue.push(item.contentItem)
        }
        return JSON.stringify(points)
    }
    Oriel.Theme {
        id: palette
        motionEnabled: false
    }
    QtObject {
        id: fixtureApp
        property bool active: true
        property bool pageFullscreen: false
        property real width: harness.width
        property var theme: palette
        property var state: ({
                route: "browser",
                active_id: "tab",
                active_profile: "profile"
            })
        function originForUrl(url) {
            return fixtureDriver.originForUrl(String(url))
        }
    }
    Item {
        id: surface
        anchors.fill: parent
        property alias webView: page
        property string tabId: "tab"
        property var tabState: ({
                profile_id: "profile",
                container_id: "container",
                private: false
            })
        property bool selected: true
        property bool homeShown: false
        property bool readerActive: false
        property bool inPictureInPicture: false
        property string loadError: ""
        property string certificateIssue: ""
        Oriel.ClientCertificateDialog {
            id: certificate
            objectName: "certificateController"
            app: fixtureApp
            pageSurface: surface
        }
        WebEngineView {
            id: page
            anchors.fill: parent
            profile: fixtureProfile
            onNavigationRequested: function (request) {
                if (request.isMainFrame)
                    certificate.cancel()
            }
            onSelectClientCertificate: function (selection) {
                ++harness.requests
                harness.requestHost = selection.host.toString()
                harness.eligibleCertificates = selection.certificates.length
                certificate.begin(selection)
            }
            onCertificateError: function (error) {
                // This per-run self-signed HTTPS fixture is the only test trust
                // exception. Production TabSurface always rejects server errors.
                if (fixtureApp.originForUrl(error.url.toString()) === fixtureOrigin)
                    error.acceptCertificate()
                else
                    error.rejectCertificate()
            }
            onLoadingChanged: function (info) {
                if (info.status === WebEngineView.LoadSucceededStatus)
                    ++harness.loads
                else if (info.status === WebEngineView.LoadFailedStatus || info.status === WebEngineView.LoadStoppedStatus)
                    certificate.cancel()
            }
        }
    }
}
