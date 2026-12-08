import QtQuick
import QtQuick.Controls

TextField {
    id: field
    required property Theme motionTheme
    implicitHeight: 38
    leftPadding: 13
    rightPadding: 13
    color: field.motionTheme.ink
    placeholderTextColor: field.motionTheme.muted
    selectionColor: field.motionTheme.selectionFill
    selectedTextColor: field.motionTheme.selectionText
    font.pixelSize: 13
    background: Rectangle {
        radius: 8
        color: field.enabled ? field.motionTheme.card : field.motionTheme.subtle
        border.color: field.activeFocus ? field.motionTheme.accent : field.motionTheme.border
        border.width: field.activeFocus ? 2 : 1
    }
}
