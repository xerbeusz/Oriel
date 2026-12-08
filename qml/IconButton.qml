import QtQuick
import QtQuick.Controls

ToolButton {
    id: control
    required property Theme motionTheme
    property string glyph: "globe"
    property string label: ""
    property bool dark: false
    property bool selected: false
    property color orielIdleTint: motionTheme.ink
    property color orielHoverBase: motionTheme.toolbar
    property bool orielUseChromeColors: false
    readonly property bool chromeHighlight: (motionTheme.customShellActive || orielUseChromeColors) && !dark
    readonly property bool orielHighlightActive: enabled && (hovered || down || selected)
    readonly property color orielHighlightBackground: {
        if (chromeHighlight)
            return motionTheme.accentSurface(orielHoverBase, down || selected ? 0.30 : 0.18)
        if (down || selected) {
            if (dark)
                return motionTheme.darkMode ? "#484848" : "#505a51"
            return motionTheme.listPressed
        }
        return dark ? motionTheme.sidebarSelected : motionTheme.listHover
    }
    implicitWidth: 32
    implicitHeight: 32
    padding: 8
    hoverEnabled: true
    Accessible.name: label
    ToolTip.visible: hovered && !down && label.length > 0
    ToolTip.text: label
    ToolTip.delay: 600
    contentItem: HoverGlyph {
        motionTheme: control.motionTheme
        name: control.glyph
        hovered: control.enabled && control.hovered
        pressed: control.enabled && control.down
        tint: {
            if (!control.enabled) {
                if (control.orielUseChromeColors)
                    return control.motionTheme.mixColor(control.orielHoverBase, control.orielIdleTint, 0.62)
                return control.motionTheme.disabled
            }
            if (control.dark)
                return control.motionTheme.sidebarText
            if (control.chromeHighlight && control.orielHighlightActive)
                return control.motionTheme.readableOn(control.orielIdleTint, control.orielHighlightBackground)
            return control.orielIdleTint
        }
    }
    background: Item {
        Rectangle {
            anchors.fill: parent
            radius: 6
            color: control.orielHighlightBackground
            opacity: control.orielHighlightActive ? 1 : 0
            Behavior on opacity {
                enabled: control.motionTheme.motionEnabled
                NumberAnimation {
                    duration: control.motionTheme.interactionDuration
                    easing.type: Easing.OutCubic
                }
            }
        }
        Rectangle {
            anchors.fill: parent
            radius: 6
            color: "transparent"
            border.width: control.visualFocus ? 2 : 0
            border.color: control.dark ? control.motionTheme.sidebarText : control.motionTheme.accent
        }
    }
}
