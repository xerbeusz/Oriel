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
        color: !control.enabled ? control.motionTheme.subtle : control.primary ? (control.down ? control.motionTheme.primaryPressed : control.hovered ? control.motionTheme.primaryHover : control.motionTheme.primary) : control.down ? control.motionTheme.listPressed : control.hovered ? control.motionTheme.listHover : control.motionTheme.subtle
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
