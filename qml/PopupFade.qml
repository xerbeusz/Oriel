import QtQuick

Transition {
    id: motion
    required property Theme motionTheme
    property bool entering: true
    property bool zooming: false
    NumberAnimation {
        property: "opacity"
        from: motion.entering ? 0 : 1
        to: motion.entering ? 1 : 0
        duration: motion.entering ? motion.motionTheme.popupEnterDuration : motion.motionTheme.popupExitDuration
        easing.type: Easing.OutCubic
    }
    NumberAnimation {
        property: "scale"
        from: motion.zooming && motion.motionTheme.motionEnabled && motion.entering ? 0.965 : 1
        to: motion.zooming && motion.motionTheme.motionEnabled && !motion.entering ? 0.98 : 1
        duration: motion.entering ? motion.motionTheme.popupEnterDuration : motion.motionTheme.popupExitDuration
        easing.type: Easing.OutCubic
    }
}
