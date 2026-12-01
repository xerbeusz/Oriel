pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls

Rectangle {
    id: pages
    required property var app
    color: app.theme.paper
    Loader {
        active: pages.visible
        anchors.fill: parent
        anchors.margins: Math.min(40, pages.width * 0.05)
        sourceComponent: pages.app.state.route === "bookmarks" ? bookmarksPage : pages.app.state.route === "history" ? historyPage : pages.app.state.route === "downloads" ? downloadsPage : pages.app.state.route === "vault" ? vaultPage : settingsPage
    }
    Component { id: bookmarksPage; LibraryPage { app: pages.app } }
    Component { id: historyPage; LibraryPage { app: pages.app; history: true } }
    Component { id: downloadsPage; DownloadsPage { app: pages.app } }
    Component { id: settingsPage; SettingsPage { app: pages.app } }
    Component { id: vaultPage; VaultPage { app: pages.app } }
}
