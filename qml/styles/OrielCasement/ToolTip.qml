// Copyright (C) 2017 The Qt Company Ltd.
// SPDX-License-Identifier: LicenseRef-Qt-Commercial OR LGPL-3.0-only OR GPL-2.0-only OR GPL-3.0-only
// Qt-Security score:significant reason:default
// Modified for Oriel, 2026-12-01: custom appearance and popup behavior.

import QtQuick
import QtQuick.Controls.impl
import QtQuick.Templates as T

T.ToolTip {
    id: control

    x: parent ? (parent.width - implicitWidth) / 2 : 0
    y: parent ? parent.height + 5 : 0
    popupType: T.Popup.Item
    readonly property bool motionAllowed: {
        const win = parent ? parent.Window.window : null
        return !!win && win.theme !== undefined && !!win.theme && win.theme.motionEnabled
    }
    enter: Transition {
        NumberAnimation {
            property: "opacity"
            from: 0
            to: 1
            duration: control.motionAllowed ? 125 : 0
            easing.type: Easing.OutCubic
        }
    }
    exit: Transition {
        NumberAnimation {
            property: "opacity"
            from: 1
            to: 0
            duration: control.motionAllowed ? 85 : 0
            easing.type: Easing.OutCubic
        }
    }

    implicitWidth: Math.min(320, Math.max(implicitBackgroundWidth + leftInset + rightInset, implicitContentWidth + leftPadding + rightPadding))
    implicitHeight: Math.max(implicitBackgroundHeight + topInset + bottomInset, implicitContentHeight + topPadding + bottomPadding)

    margins: 8
    padding: 8
    leftPadding: 11
    rightPadding: 11

    closePolicy: T.Popup.CloseOnEscape | T.Popup.CloseOnPressOutsideParent | T.Popup.CloseOnReleaseOutsideParent

    contentItem: Text {
        text: control.text
        textFormat: Text.PlainText
        font: control.font
        wrapMode: Text.Wrap
        color: control.palette.toolTipText
    }

    background: Rectangle {
        radius: 9
        border.color: control.palette.dark
        color: control.palette.toolTipBase
        Rectangle {
            anchors.fill: parent
            anchors.margins: -3
            radius: 12
            color: "#16000000"
            z: -1
        }
    }
}
