pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Rectangle {
    id: home
    required property var app
    required property string tabId
    property bool privateMode: false
    color: privateMode ? app.theme.paper : app.theme.orielHomeColor
    readonly property bool customHome: !privateMode && (/^#[0-9a-fA-F]{6}$/.test(app.theme.orielHomeOverride) || app.theme.orielGradientVisible("home"))
    readonly property color homeInk: customHome ? app.theme.readableOn(app.theme.ink, app.theme.orielHomeColor) : app.theme.ink
    readonly property color homeMuted: customHome ? app.theme.readableOn(app.theme.muted, app.theme.orielHomeColor) : app.theme.muted
    readonly property color homeDivider: customHome ? app.theme.mixColor(app.theme.orielHomeColor, homeInk, 0.30) : app.theme.divider
    gradient: !home.privateMode && home.app.theme.orielGradientVisible("home") ? orielHomeGradient : null
    Gradient {
        id: orielHomeGradient
        orientation: Gradient.Horizontal
        GradientStop {
            position: 0
            color: home.app.theme.orielHomeStops[0]
        }
        GradientStop {
            position: 0.25
            color: home.app.theme.orielHomeStops[1]
        }
        GradientStop {
            position: 0.5
            color: home.app.theme.orielHomeStops[2]
        }
        GradientStop {
            position: 0.75
            color: home.app.theme.orielHomeStops[3]
        }
        GradientStop {
            position: 1
            color: home.app.theme.orielHomeStops[4]
        }
    }
    function go(value) {
        app.act("navigate", {
            id: tabId,
            input: value
        })
        app.focusPage()
    }
    ScrollView {
        id: homeScroll
        anchors.fill: parent
        contentWidth: availableWidth
        contentHeight: homeColumn.implicitHeight
        clip: true
        ScrollBar.horizontal.policy: ScrollBar.AlwaysOff
        Item {
            id: homeContent
            width: homeScroll.availableWidth
            height: homeColumn.implicitHeight
            readonly property real contentInset: Math.min(56, Math.max(16, width * 0.04))
            Rectangle {
                id: hero
                width: parent.width
                height: Math.max(0, searchRow.y + searchRow.height * 0.45)
                visible: !home.privateMode
                color: home.app.theme.orielCustomShade ? home.app.theme.wallpaperShade : "#29493c"
                clip: true
                Image {
                    id: valley
                    property real aspect: sourceSize.height > 0 ? sourceSize.width / sourceSize.height : 16 / 9
                    source: !home.privateMode && home.app.homeWallpaper === "custom" && String(home.app.appearanceAsset(home.app.state.active_profile, "wallpaper")) ? home.app.appearanceAsset(home.app.state.active_profile, "wallpaper") : (home.privateMode ? "" : home.app.nightWallpaper ? "../assets/casement-valley-night.png" : "../assets/casement-valley-home.png")

                    asynchronous: true
                    cache: true
                    width: Math.max(hero.width, hero.height * aspect)
                    height: width / aspect
                    x: (hero.width - width) / 2
                    y: (hero.height - height) * (home.app.nightWallpaper ? 0.47 : 0.72)
                    fillMode: Image.PreserveAspectFit
                    smooth: true
                }
                Rectangle {
                    objectName: "orielWallpaperShade"
                    anchors.fill: parent
                    visible: home.app.theme.orielShadeEnabled && home.app.theme.wallpaperShadeAlpha > 0
                    // The independent overlay does not change the image or text colors.
                    gradient: Gradient {
                        orientation: Gradient.Horizontal
                        GradientStop {
                            position: 0
                            color: home.app.theme.wallpaperShadeStart
                        }
                        GradientStop {
                            position: Math.min(1, (homeColumn.x + homeColumn.width) / Math.max(1, hero.width))
                            color: home.app.theme.wallpaperShadeStart
                        }
                        GradientStop {
                            position: 1
                            color: home.app.theme.wallpaperShadeEnd
                        }
                    }
                }
            }
            ColumnLayout {
                id: homeColumn
                width: Math.min(820, Math.max(1, homeContent.width - 2 * homeContent.contentInset))
                x: homeContent.contentInset
                spacing: 22
                Item {
                    Layout.preferredHeight: Math.max(28, home.height * 0.11)
                }
                RowLayout {
                    spacing: 10
                    Icon {
                        name: "oriel"
                        tint: home.privateMode ? home.app.theme.accent : "#fff4dc"
                        Layout.preferredWidth: 28
                        Layout.preferredHeight: 28
                    }
                    Text {
                        text: "Oriel"
                        color: home.privateMode ? home.app.theme.ink : "#fffaf0"
                        font.pixelSize: 23
                        font.weight: Font.DemiBold
                    }
                    Item {
                        Layout.fillWidth: true
                    }
                    Text {
                        text: home.privateMode ? qsTranslate("OrielUI", "PRYWATNIE") : home.app.profileName()
                        textFormat: Text.PlainText
                        color: home.privateMode ? home.app.theme.muted : "#fff4dc"
                        font.pixelSize: 11
                        font.letterSpacing: 1
                    }
                }
                Rectangle {
                    Layout.fillWidth: true
                    implicitHeight: 1
                    color: home.privateMode ? home.app.theme.divider : "#9efff4dc"
                }
                Text {
                    Layout.fillWidth: true
                    Layout.topMargin: 14
                    text: home.privateMode ? qsTranslate("OrielUI", "Chwila tylko dla Ciebie.") : qsTranslate("OrielUI", "Dokąd dzisiaj?")
                    color: home.privateMode ? home.app.theme.ink : "#fffaf0"
                    font.family: "Georgia"
                    font.weight: home.privateMode ? Font.Normal : Font.DemiBold
                    font.pixelSize: home.width > 550 ? 46 : 32
                    wrapMode: Text.WordWrap
                }
                Text {
                    Layout.fillWidth: true
                    text: home.privateMode ? qsTranslate("OrielUI", "Historia tej karty nie zostanie zapisana. Dane stron pozostają w pamięci do końca sesji prywatnej.") : qsTranslate("OrielUI", "Otwórz znajome miejsce albo znajdź coś nowego.")
                    color: home.privateMode ? home.app.theme.muted : "#fff4dc"
                    font.pixelSize: 14
                    wrapMode: Text.WordWrap
                }
                RowLayout {
                    id: searchRow
                    Layout.fillWidth: true
                    Layout.topMargin: 6
                    spacing: 10
                    TextField {
                        id: homeSearch
                        Layout.fillWidth: true
                        implicitHeight: 46
                        placeholderText: qsTranslate("OrielUI", "Wyszukaj lub wpisz adres")
                        placeholderTextColor: home.app.theme.muted
                        selectionColor: home.app.theme.selectionFill
                        selectedTextColor: home.app.theme.selectionText
                        font.pixelSize: 14
                        selectByMouse: true
                        Accessible.name: qsTranslate("OrielUI", "Wyszukaj w nowej karcie")
                        background: Rectangle {
                            color: home.app.theme.field
                            radius: 8
                            border.color: homeSearch.activeFocus ? home.app.theme.accent : home.app.theme.border
                            border.width: homeSearch.activeFocus ? 2 : 1
                        }
                        onAccepted: home.go(text)
                    }
                    OrielAction {
                        motionTheme: home.app.theme
                        primary: true
                        text: qsTranslate("OrielUI", "Przejdź")
                        implicitHeight: 46
                        enabled: homeSearch.text.trim().length > 0
                        onClicked: home.go(homeSearch.text)
                    }
                }
                Rectangle {
                    Layout.topMargin: 32
                    Layout.fillWidth: true
                    implicitHeight: bookmarkHeading.implicitHeight + 10
                    radius: 5
                    color: home.customHome && home.app.theme.orielGradientVisible("home") ? home.app.theme.orielHomeColor : "transparent"
                    Text {
                        id: bookmarkHeading
                        width: Math.max(0, parent.width - 12)
                        x: 6
                        anchors.verticalCenter: parent.verticalCenter
                        wrapMode: Text.WordWrap
                        text: qsTranslate("OrielUI", "TWOJE ZAKŁADKI")
                        font.pixelSize: 11
                        font.letterSpacing: 1.5
                        font.weight: Font.DemiBold
                        color: home.homeMuted
                    }
                }
                Rectangle {
                    Layout.fillWidth: true
                    implicitHeight: 1
                    color: home.homeDivider
                }
                Repeater {
                    model: (home.app.state.bookmarks || []).slice(0, 8)
                    OrielListItem {
                        id: bookmarkEntry
                        motionTheme: home.app.theme
                        required property var modelData
                        Layout.fillWidth: true
                        implicitHeight: 48
                        onClicked: home.go(modelData.url)
                        readonly property color localInk: home.customHome ? home.app.theme.readableOn(home.homeInk, bookmarkBackdrop.color) : home.homeInk
                        background: Rectangle {
                            id: bookmarkBackdrop
                            radius: 6
                            color: !home.customHome ? (!bookmarkEntry.enabled ? "transparent" : bookmarkEntry.down ? home.app.theme.listPressed : bookmarkEntry.highlighted ? home.app.theme.listSelected : bookmarkEntry.hovered ? home.app.theme.listHover : "transparent") : bookmarkEntry.down ? home.app.theme.mixColor(home.app.theme.orielHomeColor, home.homeInk, 0.12) : bookmarkEntry.hovered ? home.app.theme.mixColor(home.app.theme.orielHomeColor, home.homeInk, 0.06) : home.app.theme.orielHomeColor
                            border.width: bookmarkEntry.visualFocus ? 2 : 0
                            border.color: home.customHome ? bookmarkEntry.localInk : home.app.theme.accent
                        }
                        contentItem: RowLayout {
                            spacing: 12
                            Icon {
                                name: "bookmark"
                                tint: home.customHome ? bookmarkEntry.localInk : home.app.theme.accent
                            }
                            Text {
                                Layout.fillWidth: true
                                text: modelData.title || modelData.url
                                textFormat: Text.PlainText
                                color: bookmarkEntry.localInk
                                font.pixelSize: 14
                                elide: Text.ElideRight
                            }
                            Icon {
                                name: "forward"
                                tint: home.customHome ? bookmarkEntry.localInk : home.homeMuted
                            }
                        }
                    }
                }
                Rectangle {
                    visible: !(home.app.state.bookmarks || []).length
                    Layout.fillWidth: true
                    implicitHeight: emptyBookmarkHint.implicitHeight + 12
                    radius: 6
                    color: home.customHome && home.app.theme.orielGradientVisible("home") ? home.app.theme.orielHomeColor : "transparent"
                    Text {
                        id: emptyBookmarkHint
                        width: Math.max(0, parent.width - 12)
                        x: 6
                        y: 6
                        text: qsTranslate("OrielUI", "Zapisuj odwiedzane strony ikoną zakładki przy pasku adresu. Znajdziesz je tutaj.")
                        color: home.homeMuted
                        font.pixelSize: 13
                        wrapMode: Text.WordWrap
                    }
                }
                Item {
                    Layout.preferredHeight: 40
                }
            }
        }
    }
}
