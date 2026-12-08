import QtQuick
import QtQuick.Effects

Item {
    id: glyph
    required property Theme motionTheme
    property string name: "globe"
    property color tint: motionTheme.ink
    property bool hovered: false
    property bool pressed: false
    implicitWidth: 16
    implicitHeight: 16
    scale: !motionTheme.motionEnabled ? 1 : pressed ? 0.9 : hovered ? 1.14 : 1
    Behavior on scale {
        enabled: glyph.motionTheme.motionEnabled
        NumberAnimation {
            duration: glyph.motionTheme.interactionDuration
            easing.type: Easing.OutCubic
        }
    }
    Icon {
        name: glyph.name
        tint: "#000000"
        anchors.fill: parent
        anchors.topMargin: 1.5
        anchors.bottomMargin: -1.5
        opacity: glyph.hovered ? 0.30 : 0
        visible: opacity > 0.001
        layer.enabled: visible
        layer.effect: MultiEffect {
            blurEnabled: true
            blurMax: 8
            blur: 0.45
            autoPaddingEnabled: true
        }
        Behavior on opacity {
            enabled: glyph.motionTheme.motionEnabled
            NumberAnimation {
                duration: glyph.motionTheme.interactionDuration
                easing.type: Easing.OutCubic
            }
        }
    }
    Icon {
        name: glyph.name
        tint: glyph.tint
        anchors.fill: parent
    }
}
