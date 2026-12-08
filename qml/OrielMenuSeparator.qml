import QtQuick
import QtQuick.Controls

MenuSeparator {
    id: separator
    required property Theme motionTheme
    implicitHeight: 9
    topPadding: 4
    bottomPadding: 4
    leftPadding: 9
    rightPadding: 9
    contentItem: Rectangle {
        implicitHeight: 1
        color: separator.motionTheme.divider
    }
}
