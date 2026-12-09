import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "../../qml" as Casement

ApplicationWindow {
    id: root
    width: 1100
    height: 720
    minimumWidth: 700
    minimumHeight: 450
    visible: true
    title: "Oriel — WebKit prototype"
    color: themeTokens.shell
    property alias theme: themeTokens
    readonly property real uiScale: 1
    property int activeIndex: 0
    property bool split: false
    property bool typingSounds: false
    readonly property var page: activeIndex === 0 ? firstPage : secondPage

    Casement.Theme {
        id: themeTokens
        darkMode: Qt.styleHints.colorScheme === Qt.Dark
    }
    function selectTab(index) {
        if (activeIndex === index)
            return
        activeIndex = index
        address.text = page.address
    }
    header: ColumnLayout {
        spacing: 0
        RowLayout {
            Layout.fillWidth: true
            Layout.leftMargin: 10
            Layout.rightMargin: 10
            Layout.topMargin: 8
            spacing: 5
            Repeater {
                model: 2
                delegate: Button {
                    id: tabButton
                    required property int index
                    readonly property var view: index === 0 ? firstPage : secondPage
                    Layout.preferredWidth: 220
                    Layout.minimumWidth: 110
                    Layout.fillWidth: true
                    implicitHeight: 35
                    text: view.title
                    Accessible.name: "Select isolated tab " + (index + 1)
                    onClicked: root.selectTab(index)
                    contentItem: Text {
                        text: tabButton.text
                        color: themeTokens.ink
                        font.pixelSize: 13
                        elide: Text.ElideRight
                        verticalAlignment: Text.AlignVCenter
                        leftPadding: 8
                    }
                    background: Rectangle {
                        radius: 8
                        color: root.activeIndex === tabButton.index ? themeTokens.orielActiveTabColor :
                               tabButton.hovered ? themeTokens.listHover : themeTokens.shell
                        Behavior on color {
                            ColorAnimation { duration: themeTokens.selectionDuration }
                        }
                    }
                }
            }
            Item { Layout.fillWidth: true }
            Casement.IconButton {
                motionTheme: themeTokens
                glyph: "panes"
                label: "Pane View"
                selected: root.split
                onClicked: root.split = !root.split
            }
        }
        RowLayout {
            Layout.fillWidth: true
            Layout.margins: 8
            spacing: 4
            Casement.IconButton {
                motionTheme: themeTokens
                glyph: "back"
                label: "Back"
                enabled: root.page.canGoBack
                onClicked: root.page.back()
            }
            Casement.IconButton {
                motionTheme: themeTokens
                glyph: "forward"
                label: "Forward"
                enabled: root.page.canGoForward
                onClicked: root.page.forward()
            }
            Casement.IconButton {
                motionTheme: themeTokens
                glyph: root.page.loading ? "close" : "reload"
                label: root.page.loading ? "Stop" : "Reload"
                onClicked: root.page.reloadOrStop()
            }
            TextField {
                id: address
                Layout.fillWidth: true
                placeholderText: "Enter an HTTP or HTTPS address"
                color: themeTokens.orielAddressInk
                selectByMouse: true
                background: Rectangle {
                    radius: 8
                    color: themeTokens.orielAddressColor
                    border.color: address.activeFocus ? themeTokens.accent : themeTokens.border
                    Behavior on border.color {
                        ColorAnimation { duration: themeTokens.interactionDuration }
                    }
                }
                Binding {
                    target: address
                    property: "text"
                    value: root.page.address
                    when: !address.focus
                    restoreMode: Binding.RestoreNone
                }
                onAccepted: root.page.navigate(text)
                Keys.onPressed: function(event) {
                    if (root.typingSounds && event.text.length && !event.isAutoRepeat &&
                        !(event.modifiers & (Qt.ControlModifier | Qt.MetaModifier | Qt.AltModifier)) &&
                        event.text.charCodeAt(0) >= 32 && event.text.charCodeAt(0) !== 127)
                        typingFeedback.play()
                    event.accepted = false
                }
            }
            Casement.IconButton {
                id: menuButton
                motionTheme: themeTokens
                glyph: "menu"
                label: "Menu"
                onClicked: menu.popup(menuButton, menuButton.width - menu.width, menuButton.height)
                Casement.OrielMenu {
                    id: menu
                    app: root
                    // Native child windows are above ordinary Qt Quick overlays.
                    popupType: Popup.Window
                    Casement.OrielMenuItem {
                        text: "Typing sounds (address bar)"
                        checkable: true
                        checked: root.typingSounds
                        onTriggered: root.typingSounds = checked
                    }
                    Casement.OrielMenuItem {
                        text: "Reduce motion"
                        checkable: true
                        checked: !themeTokens.motionEnabled
                        onTriggered: themeTokens.motionEnabled = !checked
                    }
                    Casement.OrielMenuItem {
                        text: "Local test page"
                        onTriggered: root.page.home()
                    }
                }
            }
        }
        Rectangle {
            Layout.fillWidth: true
            Layout.preferredHeight: 2
            color: themeTokens.divider
            Rectangle {
                height: parent.height
                width: root.page.loading ? parent.width : 0
                color: themeTokens.accent
                Behavior on width {
                    NumberAnimation { duration: themeTokens.interactionDuration }
                }
            }
        }
        Label {
            Layout.fillWidth: true
            Layout.leftMargin: 12
            Layout.rightMargin: 12
            visible: root.page.error.length > 0
            text: root.page.error
            color: themeTokens.ink
            elide: Text.ElideRight
        }
    }
    RowLayout {
        anchors.fill: parent
        anchors.margins: 8
        spacing: 8
        WindowContainer {
            Layout.fillWidth: true
            Layout.fillHeight: true
            visible: root.split || root.activeIndex === 0
            window: firstPage.nativeWindow
        }
        WindowContainer {
            Layout.fillWidth: true
            Layout.fillHeight: true
            visible: root.split || root.activeIndex === 1
            window: secondPage.nativeWindow
        }
    }
    Shortcut {
        sequence: "Ctrl+L"
        onActivated: {
            address.forceActiveFocus()
            address.selectAll()
        }
    }
}
