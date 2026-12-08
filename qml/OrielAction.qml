import QtQuick
import QtQuick.Controls

Button {
    id: control
    required property Theme motionTheme
    property bool primary: false
    implicitHeight: 34
    leftPadding: 13
    rightPadding: 13
    hoverEnabled: true
    contentItem: Text {
        text: control.text
        textFormat: Text.PlainText
        color: !control.enabled ? control.motionTheme.disabled : control.primary ? control.motionTheme.selectionText : control.motionTheme.ink
        font.pixelSize: 12
        font.weight: Font.Medium
        horizontalAlignment: Text.AlignHCenter
        verticalAlignment: Text.AlignVCenter
        scale: control.motionTheme.motionEnabled && control.down ? 0.96 : 1
        Behavior on scale {
            enabled: control.motionTheme.motionEnabled
            NumberAnimation {
                duration: control.motionTheme.interactionDuration
                easing.type: Easing.OutCubic
            }
        }
    }
    background: Rectangle {
        radius: 7
        color: {
            if (!control.enabled)
                return control.motionTheme.subtle
            if (control.primary) {
                if (control.down)
                    return control.motionTheme.primaryPressed
                if (control.hovered)
                    return control.motionTheme.primaryHover
                return control.motionTheme.primary
            }
            if (control.down)
                return control.motionTheme.listPressed
            if (control.hovered)
                return control.motionTheme.listHover
            return control.motionTheme.subtle
        }
        border.width: control.visualFocus ? 2 : 1
        border.color: control.primary || control.visualFocus ? control.motionTheme.accent : control.motionTheme.border
        Behavior on color {
            enabled: control.motionTheme.motionEnabled
            ColorAnimation {
                duration: control.motionTheme.interactionDuration
                easing.type: Easing.OutCubic
            }
        }
    }
}
