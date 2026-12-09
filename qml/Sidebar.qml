pragma ComponentBehavior: Bound
import QtQuick
import "UiText.js" as UiText
import QtQuick.Controls
import QtQuick.Layouts

Rectangle {
    id: sidebar
    required property var app
    property bool collapsed: false
    property real expansion: collapsed ? 0 : 1
    readonly property real labelOpacity: Math.max(0, Math.min(1, (expansion - 0.16) / 0.64))
    readonly property var visibleSpaces: (app.state.spaces || []).filter(function (s) {
        return s.profile_id === sidebar.app.state.active_profile
    })
    clip: true
    property var frameRegionStyle: null
    readonly property color frameText: frameRegionStyle ? frameRegionStyle.ink : app.theme.sidebarText
    readonly property color frameMuted: frameRegionStyle ? frameRegionStyle.ink : app.theme.sidebarMuted
    color: frameRegionStyle ? "transparent" : app.theme.shell
    component FrameLabelBacking: Rectangle {
        anchors.fill: parent
        z: -1
        radius: 3
        visible: !!sidebar.frameRegionStyle && sidebar.frameRegionStyle.backing
        color: sidebar.frameRegionStyle ? sidebar.frameRegionStyle.base : "transparent"
    }
    ColumnLayout {
        anchors.fill: parent
        anchors.margins: 12
        spacing: 4
        // Keep one layout cell for the entire header. If the space label is
        // a separate cell, Qt removes its 4px spacing at expansion == 0.
        Item {
            Layout.fillWidth: true
            Layout.fillHeight: false
            Layout.minimumWidth: 0
            Layout.preferredHeight: 38 + (spaceLabel.implicitHeight + 20) * sidebar.expansion
            clip: true
            Item {
                id: brandRow
                width: parent.width
                height: 38
                clip: true
                Image {
                    id: brandIcon
                    source: "../assets/oriel-icon.png"
                    fillMode: Image.PreserveAspectFit
                    sourceSize.width: 96
                    sourceSize.height: 96
                    smooth: true
                    x: 2
                    width: 28
                    height: 28
                    anchors.verticalCenter: parent.verticalCenter
                    scale: 1 + 0.14 * sidebar.expansion
                    transformOrigin: Item.Center
                }
                Text {
                    x: brandIcon.x + brandIcon.width + 9
                    width: Math.max(0, parent.width - x)
                    anchors.verticalCenter: parent.verticalCenter
                    opacity: sidebar.labelOpacity
                    visible: opacity > 0 && width > 0
                    text: "Oriel Browser"
                    color: sidebar.frameText
                    font.pixelSize: 15
                    font.weight: Font.Bold
                    FrameLabelBacking {}
                    elide: Text.ElideRight
                }
            }
            Item {
                y: brandRow.height + 4 * sidebar.expansion
                width: parent.width
                height: (spaceLabel.implicitHeight + 16) * sidebar.expansion
                visible: sidebar.expansion > 0
                clip: true
                Text {
                    id: spaceLabel
                    y: 10 * sidebar.expansion
                    width: parent.width
                    opacity: sidebar.labelOpacity
                    text: sidebar.app.spaceName()
                    FrameLabelBacking {}
                    color: sidebar.frameMuted
                    font.pixelSize: 11
                    font.weight: Font.DemiBold
                    textFormat: Text.PlainText
                    elide: Text.ElideRight
                }
            }
        }
        NavItem {
            motionTheme: sidebar.app.theme
            frameRegionStyle: sidebar.frameRegionStyle
            Layout.fillWidth: true
            collapsed: sidebar.collapsed
            labelOpacity: sidebar.labelOpacity
            glyph: "home"
            text: qsTranslate("OrielUI", "Strona domowa")
            selected: sidebar.app.state.route === "browser" && !!sidebar.app.activeSurface && sidebar.app.activeSurface.homeShown
            onClicked: sidebar.app.act("navigate", {
                input: sidebar.app.state.settings.home_page || "oriel://newtab"
            })
        }
        NavItem {
            motionTheme: sidebar.app.theme
            frameRegionStyle: sidebar.frameRegionStyle
            Layout.fillWidth: true
            collapsed: sidebar.collapsed
            labelOpacity: sidebar.labelOpacity
            glyph: "bookmark"
            text: qsTranslate("OrielUI", "Zakładki")
            selected: sidebar.app.state.route === "bookmarks"
            onClicked: sidebar.app.act("route", {
                route: "bookmarks"
            })
        }
        NavItem {
            motionTheme: sidebar.app.theme
            frameRegionStyle: sidebar.frameRegionStyle
            Layout.fillWidth: true
            collapsed: sidebar.collapsed
            labelOpacity: sidebar.labelOpacity
            glyph: "history"
            text: qsTranslate("OrielUI", "Historia")
            selected: sidebar.app.state.route === "history"
            onClicked: sidebar.app.act("route", {
                route: "history"
            })
        }
        NavItem {
            motionTheme: sidebar.app.theme
            frameRegionStyle: sidebar.frameRegionStyle
            Layout.fillWidth: true
            collapsed: sidebar.collapsed
            labelOpacity: sidebar.labelOpacity
            glyph: "download"
            text: qsTranslate("OrielUI", "Pobieranie")
            selected: sidebar.app.state.route === "downloads"
            onClicked: sidebar.app.act("route", {
                route: "downloads"
            })
        }
        NavItem {
            motionTheme: sidebar.app.theme
            frameRegionStyle: sidebar.frameRegionStyle
            Layout.fillWidth: true
            collapsed: sidebar.collapsed
            labelOpacity: sidebar.labelOpacity
            glyph: "key"
            text: qsTranslate("OrielUI", "Sejf haseł")
            selected: sidebar.app.state.route === "vault"
            onClicked: sidebar.app.act("route", {
                route: "vault"
            })
        }
        ScrollView {
            Layout.fillHeight: true
            Layout.fillWidth: true
            clip: true
            ScrollBar.horizontal.policy: ScrollBar.AlwaysOff
            Column {
                width: sidebar.width - 24
                spacing: 4
                // A stable cell keeps the gaps of the disappearing headings
                // continuous even when their height reaches zero.
                Item {
                    width: parent.width
                    height: pinnedHeading.y + pinnedHeading.height + (emptyPinHint.visible ? 4 * sidebar.expansion + emptyPinHint.height : 0)
                    Item {
                        id: spacesBlock
                        width: parent.width
                        height: (44 + sidebar.visibleSpaces.length * 38) * sidebar.expansion
                        visible: sidebar.expansion > 0
                        enabled: !sidebar.collapsed && sidebar.expansion > 0.95
                        clip: true
                        opacity: sidebar.labelOpacity
                        Column {
                            width: parent.width
                            spacing: 4
                            Text {
                                width: parent.width
                                height: 44
                                verticalAlignment: Text.AlignBottom
                                bottomPadding: 9
                                text: qsTranslate("OrielUI", "Przestrzenie")
                                color: sidebar.frameMuted
                                font.pixelSize: 11
                                font.weight: Font.DemiBold
                                elide: Text.ElideRight
                                FrameLabelBacking {}
                            }
                            Repeater {
                                model: sidebar.visibleSpaces
                                NavItem {
                                    motionTheme: sidebar.app.theme
                                    frameRegionStyle: sidebar.frameRegionStyle
                                    required property var modelData
                                    width: parent.width
                                    height: 34
                                    glyph: "folder"
                                    text: modelData.name
                                    selected: modelData.id === sidebar.app.state.active_space
                                    onClicked: sidebar.app.act("space_select", {
                                        id: modelData.id
                                    })
                                }
                            }
                        }
                    }
                    NavItem {
                        id: addSpace
                        y: spacesBlock.height + 4 * sidebar.expansion
                        motionTheme: sidebar.app.theme
                        frameRegionStyle: sidebar.frameRegionStyle
                        width: parent.width
                        collapsed: sidebar.collapsed
                        labelOpacity: sidebar.labelOpacity
                        glyph: "plus"
                        text: qsTranslate("OrielUI", "Nowa przestrzeń")
                        onClicked: sidebar.app.dialogs.createSpace()
                    }
                    Item {
                        id: pinnedHeading
                        y: addSpace.y + addSpace.height + 4 * sidebar.expansion
                        width: parent.width
                        height: 44 * sidebar.expansion
                        visible: height > 0
                        clip: true
                        Text {
                            anchors.bottom: parent.bottom
                            width: parent.width
                            bottomPadding: 9
                            opacity: sidebar.labelOpacity
                            text: qsTranslate("OrielUI", "Przypięte")
                            color: sidebar.frameMuted
                            FrameLabelBacking {}
                            font.pixelSize: 11
                            font.weight: Font.DemiBold
                            elide: Text.ElideRight
                        }
                    }
                    Item {
                        id: emptyPinHint
                        y: pinnedHeading.y + pinnedHeading.height + 4 * sidebar.expansion
                        visible: sidebar.expansion > 0 && !sidebar.app.visibleTabs().some(function (t) {
                            return t.pinned
                        })
                        width: parent.width
                        height: visible ? pinHint.implicitHeight * sidebar.expansion : 0
                        clip: true
                        Text {
                            id: pinHint
                            width: Math.max(1, sidebar.app.theme.sidebarWidth - 24)
                            padding: 10
                            opacity: sidebar.labelOpacity
                            text: qsTranslate("OrielUI", "Przypnij kartę z jej menu.")
                            wrapMode: Text.WordWrap
                            FrameLabelBacking {}
                            color: sidebar.frameMuted
                            font.pixelSize: 12
                        }
                    }
                }
                Repeater {
                    model: sidebar.app.visibleTabs().filter(function (t) {
                        return t.pinned
                    })
                    NavItem {
                        motionTheme: sidebar.app.theme
                        frameRegionStyle: sidebar.frameRegionStyle
                        required property var modelData
                        width: parent.width
                        collapsed: sidebar.collapsed
                        labelOpacity: sidebar.labelOpacity
                        glyph: "star"
                        readonly property var surface: sidebar.app.tabViews[modelData.id]
                        text: UiText.tabTitle(surface ? surface.tabState : modelData)
                        selected: app.state.route === "browser" && modelData.id === app.state.active_id
                        onClicked: app.act("activate", {
                            id: modelData.id
                        })
                    }
                }
            }
        }
        NavItem {
            motionTheme: sidebar.app.theme
            frameRegionStyle: sidebar.frameRegionStyle
            Layout.fillWidth: true
            collapsed: sidebar.collapsed
            labelOpacity: sidebar.labelOpacity
            glyph: "settings"
            text: qsTranslate("OrielUI", "Ustawienia")
            selected: sidebar.app.state.route === "settings"
            onClicked: sidebar.app.act("route", {
                route: "settings"
            })
        }
    }
}
