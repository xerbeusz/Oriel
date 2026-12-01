import QtQuick
import QtQuick.Controls

ItemDelegate {
    id: entry
    required property Theme motionTheme
    hoverEnabled: true
    palette.text: motionTheme.ink
    palette.highlight: motionTheme.listSelected
    palette.highlightedText: motionTheme.ink
    background: Rectangle {
        implicitWidth: 100
        implicitHeight: 36
        radius: 6
        color: !entry.enabled ? "transparent"
            : entry.down ? entry.motionTheme.listPressed
            : entry.highlighted ? entry.motionTheme.listSelected
            : entry.hovered ? entry.motionTheme.listHover : "transparent"
        border.width: entry.visualFocus ? 2 : 0
        border.color: entry.motionTheme.accent
    }
}
