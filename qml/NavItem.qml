import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Effects

Button {
    id: control
    required property Theme motionTheme
    property string glyph: "globe"
    property bool selected: false
    readonly property bool colored: enabled && (selected || hovered || down)
    readonly property color glyphAccent: {
        switch (glyph) {
        case "home":
            return "#87B5E5"
        case "bookmark":
            return "#E5C478"
        case "history":
            return "#B5A0E1"
        case "download":
            return "#89C9A3"
        case "key":
            return "#DCA18B"
        case "plus":
            return "#83C9CF"
        case "folder":
            return "#D6B87D"
        case "star":
            return "#E5C478"
        case "settings":
            return "#A4B5CB"
        default:
            return motionTheme.sidebarText
        }
    }
    property var frameRegionStyle: null
    readonly property color frameBase: frameRegionStyle ? frameRegionStyle.base : motionTheme.shell
    readonly property color frameIdleInk: frameRegionStyle ? frameRegionStyle.ink :
                                                             motionTheme.sidebarText
    readonly property color backgroundAccent: motionTheme.readableOn(glyphAccent, frameBase)
    readonly property color accentBackground: motionTheme.mixColor(frameBase, backgroundAccent,
                                                                   0.38)
    readonly property color hoverAccentBackground: motionTheme.mixColor(frameBase, backgroundAccent,
                                                                        0.26)
    readonly property color pressedAccentBackground: motionTheme.mixColor(frameBase,
                                                                          backgroundAccent, 0.46)
    readonly property color displayedBackground: motionTheme.colorHex(!enabled ? frameBase : down
                                                                                 ? pressedAccentBackground :
                                                                                   selected
                                                                                   ? accentBackground :
                                                                                     hovered ? hoverAccentBackground :
                                                                                               frameBase)
    readonly property color displayedAccent: colored ? motionTheme.readableOn(glyphAccent,
                                                                              displayedBackground) :
                                                       glyphAccent
    property bool collapsed: false
    property real labelOpacity: collapsed ? 0 : 1
    implicitHeight: 34
    padding: 8
    leftPadding: Math.min(10, Math.max(0, (width - 16) / 2))
    rightPadding: leftPadding
    hoverEnabled: true
    Accessible.name: text
    ToolTip.visible: hovered && collapsed
    ToolTip.text: text
    ToolTip.delay: 600
    background: Rectangle {
        radius: 6
        color: control.frameRegionStyle && !control.colored && !control.frameRegionStyle.backing
               ? "transparent" : control.displayedBackground
        border.width: control.visualFocus ? 2 : 0
        border.color: control.frameRegionStyle && !control.colored ? control.frameIdleInk :
                                                                     control.motionTheme.customShellActive
                                                                     ? control.motionTheme.readableOn(
                                                                           control.motionTheme.accent,
                                                                           control.displayedBackground) :
                                                                       control.motionTheme.accent
        Behavior on color {
            enabled: control.motionTheme.motionEnabled &&
                     !control.motionTheme.orielGradientAnimating
            ColorAnimation {
                duration: control.motionTheme.selectionDuration
                easing.type: Easing.OutCubic
            }
        }
    }
    contentItem: Item {
        clip: false
        FilledNavIcon {
            id: navGlyphShadow
            name: control.glyph
            tint: "#000000"
            width: navGlyph.width
            height: navGlyph.height
            anchors.left: navGlyph.left
            anchors.verticalCenter: navGlyph.verticalCenter
            anchors.verticalCenterOffset: 1.5
            scale: navGlyph.scale
            transformOrigin: Item.Center
            opacity: navGlyph.orielHoverShadow
            visible: opacity > 0.001
            layer.enabled: visible
            layer.textureSize: Qt.size(Math.ceil(width * 4), Math.ceil(height * 4))
            layer.smooth: true
            layer.effect: MultiEffect {
                blurEnabled: true
                blurMax: 8
                blur: 0.45
                autoPaddingEnabled: true
            }
        }
        FilledNavIcon {
            id: navGlyph
            name: control.glyph
            // Animate the glyph, never the geometry of the navigation row.
            scale: control.enabled && control.hovered && control.motionTheme.motionEnabled ? 1.14 :
                                                                                             1.0

            transformOrigin: Item.Center
            Behavior on scale {
                enabled: control.enabled && control.motionTheme.motionEnabled
                NumberAnimation {
                    duration: control.motionTheme.selectionDuration
                    easing.type: Easing.OutCubic
                }
            }
            property real orielHoverShadow: control.enabled && control.hovered ? 0.32 : 0.0
            Behavior on orielHoverShadow {
                enabled: control.enabled && control.motionTheme.motionEnabled
                NumberAnimation {
                    duration: control.motionTheme.selectionDuration
                    easing.type: Easing.OutCubic
                }
            }
            tint: control.colored ? control.displayedAccent : control.frameRegionStyle
                                    ? control.frameIdleInk : control.motionTheme.sidebarMuted
            Behavior on tint {
                enabled: control.motionTheme.motionEnabled &&
                         !control.motionTheme.orielGradientAnimating
                ColorAnimation {
                    duration: control.motionTheme.selectionDuration
                    easing.type: Easing.OutCubic
                }
            }
            width: 16
            height: 16
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
        }
        Text {
            clip: true
            x: navGlyph.width + 10
            width: Math.max(0, parent.width - x)
            anchors.verticalCenter: parent.verticalCenter
            opacity: control.labelOpacity
            visible: opacity > 0 && width > 0
            text: control.text
            textFormat: Text.PlainText
            color: control.colored ? control.displayedAccent : control.frameIdleInk
            Behavior on color {
                enabled: control.motionTheme.motionEnabled &&
                         !control.motionTheme.orielGradientAnimating
                ColorAnimation {
                    duration: control.motionTheme.selectionDuration
                    easing.type: Easing.OutCubic
                }
            }
            font.pixelSize: 13
            font.weight: control.colored ? Font.Bold : Font.DemiBold
            elide: Text.ElideRight
        }
    }
}
