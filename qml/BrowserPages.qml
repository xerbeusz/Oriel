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
        sourceComponent: {
            switch (pages.app.state.route) {
            case "bookmarks":
                return bookmarksPage
            case "history":
                return historyPage
            case "downloads":
                return downloadsPage
            case "vault":
                return vaultPage
            default:
                return settingsPage
            }
        }
    }
    Component {
        id: bookmarksPage
        LibraryPage {
            app: pages.app
        }
    }
    Component {
        id: historyPage
        LibraryPage {
            app: pages.app
            history: true
        }
    }
    Component {
        id: downloadsPage
        DownloadsPage {
            app: pages.app
        }
    }
    Component {
        id: settingsPage
        SettingsPage {
            app: pages.app
        }
    }
    Component {
        id: vaultPage
        VaultPage {
            app: pages.app
        }
    }
}
