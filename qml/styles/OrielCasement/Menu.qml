// Copyright (C) 2017 The Qt Company Ltd.
// SPDX-License-Identifier: LicenseRef-Qt-Commercial OR LGPL-3.0-only OR GPL-2.0-only OR GPL-3.0-only
// Qt-Security score:significant reason:default
// Modified for Oriel, 2026-12-01: custom appearance and popup behavior.

import QtQuick
import QtQuick.Controls.impl
import QtQuick.Templates as T

T.Menu {
    id: control

    implicitWidth: Math.max(implicitBackgroundWidth + leftInset + rightInset, implicitContentWidth
                            + leftPadding + rightPadding)
    implicitHeight: Math.max(implicitBackgroundHeight + topInset + bottomInset,
                             implicitContentHeight + topPadding + bottomPadding)

    popupType: T.Popup.Item
    margins: 8
    padding: 6
    spacing: 2
    overlap: 1
    readonly property bool motionAllowed: {
        const win = parent ? parent.Window.window : null
        return !!win && win.theme !== undefined && !!win.theme && win.theme.motionEnabled
    }
    enter: Transition {
        NumberAnimation {
            property: "opacity"
            from: 0
            to: 1
            duration: control.motionAllowed ? 145 : 0
            easing.type: Easing.OutCubic
        }
    }
    exit: Transition {
        NumberAnimation {
            property: "opacity"
            from: 1
            to: 0
            duration: control.motionAllowed ? 95 : 0
            easing.type: Easing.OutCubic
        }
    }

    delegate: MenuItem {}

    contentItem: ListView {
        implicitHeight: contentHeight
        model: control.contentModel
        interactive: Window.window ? contentHeight + control.topPadding + control.bottomPadding
                                     > control.height : false
        clip: true
        currentIndex: control.currentIndex

        T.ScrollIndicator.vertical: T.ScrollIndicator {
            id: scrollIndicator
            implicitWidth: 7
            implicitHeight: 7
            padding: 2
            minimumSize: 0.08
            contentItem: Rectangle {
                implicitWidth: 3
                implicitHeight: 3
                radius: 2
                color: control.palette.mid
                visible: scrollIndicator.size < 1
                opacity: scrollIndicator.active ? 0.9 : 0.45
            }
        }
    }

    background: Rectangle {
        implicitWidth: 230
        implicitHeight: 40
        radius: 12
        color: control.palette.window
        border.color: control.palette.dark
        Rectangle {
            anchors.fill: parent
            anchors.margins: -3
            radius: 15
            color: "#18000000"
            z: -1
        }
    }

    T.Overlay.modal: Rectangle {
        color: Color.transparent(control.palette.shadow, 0.5)
    }

    T.Overlay.modeless: Rectangle {
        color: Color.transparent(control.palette.shadow, 0.12)
    }
}
