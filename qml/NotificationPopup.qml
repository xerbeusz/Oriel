pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Popup {
    id: panel
    required property var app
    property Item returnFocusItem: null
    readonly property real uiScale: app.uiScale
    readonly property var offerOwner: app.activeSurface ? app.activeSurface.passwordOffer : null
    readonly property bool hasOffer: !!offerOwner && offerOwner.notificationAvailable
    readonly property string offerToken: hasOffer ? offerOwner.notificationToken : ""
    readonly property string offerKind: hasOffer ? offerOwner.notificationKind : ""
    readonly property string offerTop: hasOffer && typeof offerOwner.notificationTop === "string" ? offerOwner.notificationTop : ""
    readonly property string offerMessage: hasOffer && typeof offerOwner.notificationMessage === "string" ? offerOwner.notificationMessage : ""
    readonly property bool offerBusy: !!offerOwner && offerOwner.notificationBusy
    readonly property bool canSave: hasOffer && (offerKind === "new" || offerKind === "update")
    readonly property var messages: app.notifications.entries
    readonly property int badgeCount: app.notifications.unreadCount + (hasOffer ? 1 : 0)
    readonly property string contextKey: JSON.stringify([app.notifications.contextKey, app.state.active_id || "", app.activeTab.container_id || "", app.state.route || ""])
    property bool restoreFocus: false

    onHasOfferChanged: if (visible && !hasOffer)
        closeButton.forceActiveFocus(Qt.PopupFocusReason)

    width: Math.max(1, Math.min(390 * uiScale, app.width - 24))
    height: Math.max(1, Math.min(body.implicitHeight * uiScale + 28 * uiScale, 540 * uiScale, app.height - 115 * uiScale))
    x: parent.width - width / uiScale
    y: parent.height + 5
    margins: 8
    padding: 0
    focus: true
    popupType: Popup.Item
    closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside
    onContextKeyChanged: {
        restoreFocus = false
        if (visible)
            close()
    }
    onOpened: {
        app.notifications.markAllRead()
        closeButton.forceActiveFocus(Qt.PopupFocusReason)
    }
    onClosed: {
        if (restoreFocus && returnFocusItem && returnFocusItem.visible)
            returnFocusItem.forceActiveFocus(Qt.PopupFocusReason)
        restoreFocus = false
    }

    // Capture on press, not release: an expiring or replaced offer must never
    // turn the same click into approval for a different account.
    function offerTicket() {
        return hasOffer && !offerBusy ? {
            owner: offerOwner,
            token: offerToken
        } : null
    }
    function invokeOffer(ticket, action) {
        if (!ticket || ticket.owner !== offerOwner || !hasOffer || offerBusy || ticket.token !== offerToken)
            return false
        if (action === "dismiss")
            return ticket.owner.dismissSaveNotification(ticket.token)
        if (action === "save" && canSave)
            return ticket.owner.saveFromNotification(ticket.token)
        if (action === "open") {
            // Close first, so the existing native password/identity prompt
            // receives focus. Its controller independently validates again.
            restoreFocus = false
            close()
            return ticket.owner.openSavePrompt(ticket.token)
        }
        return false
    }
    function closeAndRestoreFocus() {
        restoreFocus = true
        close()
    }
    Connections {
        target: panel.app.notifications
        function onEntriesChanged() {
            if (panel.visible && panel.app.notifications.unreadCount)
                panel.app.notifications.markAllRead()
        }
    }
    enter: PopupFade {
        motionTheme: panel.app.theme
    }
    exit: PopupFade {
        motionTheme: panel.app.theme
        entering: false
    }
    background: Rectangle {
        radius: 12 * panel.uiScale
        color: panel.app.theme.toolbar
        border.color: panel.app.theme.border
    }
    contentItem: Item {
        Item {
            width: parent.width / panel.uiScale
            height: parent.height / panel.uiScale
            scale: panel.uiScale
            transformOrigin: Item.TopLeft
            Keys.onEscapePressed: panel.closeAndRestoreFocus()
            ColumnLayout {
                id: body
                anchors.fill: parent
                anchors.margins: 14
                spacing: 12
                RowLayout {
                    Layout.fillWidth: true
                    spacing: 8
                    Icon {
                        name: "bell"
                        tint: panel.app.theme.ink
                        Layout.preferredWidth: 18
                        Layout.preferredHeight: 18
                    }
                    Text {
                        Layout.fillWidth: true
                        text: qsTranslate("OrielUI", "Powiadomienia")
                        color: panel.app.theme.ink
                        font.pixelSize: 16
                        font.weight: Font.DemiBold
                    }
                    IconButton {
                        id: closeButton
                        objectName: "orielCloseNotifications"
                        motionTheme: panel.app.theme
                        glyph: "close"
                        label: qsTranslate("OrielUI", "Zamknij powiadomienia")
                        implicitWidth: 28
                        implicitHeight: 28
                        padding: 6
                        onClicked: panel.closeAndRestoreFocus()
                    }
                }
                Rectangle {
                    Layout.fillWidth: true
                    Layout.preferredHeight: 1
                    color: panel.app.theme.divider
                }
                Flickable {
                    id: feed
                    objectName: "orielNotificationFeed"
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    Layout.preferredHeight: feedBody.implicitHeight
                    contentWidth: width
                    contentHeight: feedBody.implicitHeight
                    clip: true
                    boundsBehavior: Flickable.StopAtBounds
                    function showFocused(item) {
                        if (!item.activeFocus)
                            return
                        const position = item.mapToItem(contentItem, 0, 0)
                        if (position.y < contentY)
                            contentY = Math.max(0, position.y - 6)
                        else if (position.y + item.height > contentY + height)
                            contentY = Math.min(Math.max(0, contentHeight - height), position.y + item.height - height + 6)
                    }
                    ScrollBar.vertical: ScrollBar {
                        policy: ScrollBar.AsNeeded
                    }
                    ColumnLayout {
                        id: feedBody
                        width: feed.width - (feed.contentHeight > feed.height ? 10 : 0)
                        spacing: 12
                        Rectangle {
                            id: offerCard
                            objectName: "orielPasswordNotification"
                            visible: panel.hasOffer
                            Layout.fillWidth: true
                            implicitHeight: offerBody.implicitHeight + 24
                            radius: 9
                            color: panel.app.theme.card
                            border.color: panel.app.theme.border
                            ColumnLayout {
                                id: offerBody
                                anchors.fill: parent
                                anchors.margins: 12
                                spacing: 9
                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: 8
                                    Icon {
                                        name: "key"
                                        tint: panel.app.theme.accent
                                        Layout.preferredWidth: 19
                                        Layout.preferredHeight: 19
                                    }
                                    Text {
                                        Layout.fillWidth: true
                                        text: panel.offerKind === "update" ? qsTranslate("OrielUI", "Zaktualizować hasło?") : qsTranslate("OrielUI", "Zapisać dane logowania?")
                                        textFormat: Text.PlainText
                                        color: panel.app.theme.ink
                                        wrapMode: Text.WordWrap
                                        font.pixelSize: 14
                                        font.weight: Font.DemiBold
                                    }
                                    BusyIndicator {
                                        running: panel.hasOffer && panel.offerBusy
                                        visible: running
                                        Layout.preferredWidth: 18
                                        Layout.preferredHeight: 18
                                    }
                                }
                                Text {
                                    objectName: "orielNotificationOrigin"
                                    Layout.fillWidth: true
                                    text: panel.hasOffer ? panel.offerOwner.notificationOrigin : ""
                                    textFormat: Text.PlainText
                                    color: panel.app.theme.ink
                                    font.pixelSize: 12
                                    wrapMode: Text.WrapAnywhere
                                }
                                Text {
                                    Layout.fillWidth: true
                                    visible: panel.hasOffer && panel.offerTop !== "" && panel.offerTop !== panel.offerOwner.notificationOrigin
                                    text: qsTranslate("OrielUI", "Formularz osadzony na: ") + panel.offerTop
                                    textFormat: Text.PlainText
                                    color: panel.app.theme.muted
                                    font.pixelSize: 12
                                    wrapMode: Text.WrapAnywhere
                                }
                                Text {
                                    objectName: "orielNotificationAccount"
                                    Layout.fillWidth: true
                                    visible: text !== ""
                                    text: panel.hasOffer ? panel.offerOwner.notificationUsername : ""
                                    textFormat: Text.PlainText
                                    color: panel.app.theme.muted
                                    font.pixelSize: 12
                                    wrapMode: Text.WrapAnywhere
                                }
                                Text {
                                    Layout.fillWidth: true
                                    visible: panel.hasOffer && !panel.canSave
                                    text: panel.offerKind === "locked" ? qsTranslate("OrielUI", "Otwórz sejf, aby sprawdzić i zapisać dane.") : qsTranslate("OrielUI", "Potwierdź konto przed zapisaniem hasła.")
                                    textFormat: Text.PlainText
                                    color: panel.app.theme.muted
                                    font.pixelSize: 12
                                    wrapMode: Text.WordWrap
                                }
                                Text {
                                    Layout.fillWidth: true
                                    visible: panel.offerMessage !== ""
                                    text: panel.offerMessage
                                    textFormat: Text.PlainText
                                    color: panel.app.theme.danger
                                    font.pixelSize: 12
                                    wrapMode: Text.WordWrap
                                }
                                GridLayout {
                                    Layout.fillWidth: true
                                    columns: offerCard.width < 260 ? 1 : 2
                                    columnSpacing: 8
                                    rowSpacing: 6
                                    OrielAction {
                                        objectName: "orielDismissPasswordNotification"
                                        property var ticket: null
                                        Layout.fillWidth: true
                                        motionTheme: panel.app.theme
                                        text: qsTranslate("OrielUI", "Nie teraz")
                                        enabled: panel.hasOffer && !panel.offerBusy
                                        onActiveFocusChanged: feed.showFocused(this)
                                        onPressed: ticket = panel.offerTicket()
                                        onClicked: {
                                            panel.invokeOffer(ticket, "dismiss")
                                            ticket = null
                                        }
                                        onCanceled: ticket = null
                                    }
                                    OrielAction {
                                        objectName: "orielSavePasswordNotification"
                                        property var ticket: null
                                        Layout.fillWidth: true
                                        motionTheme: panel.app.theme
                                        primary: true
                                        text: !panel.canSave ? qsTranslate("OrielUI", "Sprawdź i zapisz") : panel.offerKind === "update" ? qsTranslate("OrielUI", "Aktualizuj") : qsTranslate("OrielUI", "Zapisz")
                                        enabled: panel.hasOffer && !panel.offerBusy
                                        onActiveFocusChanged: feed.showFocused(this)
                                        onPressed: ticket = panel.offerTicket()
                                        onClicked: {
                                            panel.invokeOffer(ticket, panel.canSave ? "save" : "open")
                                            ticket = null
                                        }
                                        onCanceled: ticket = null
                                    }
                                }
                            }
                        }
                        ColumnLayout {
                            objectName: "orielNotificationsEmpty"
                            visible: !panel.hasOffer && !panel.messages.length
                            Layout.fillWidth: true
                            Layout.topMargin: 18
                            Layout.bottomMargin: 22
                            spacing: 9
                            Icon {
                                Layout.alignment: Qt.AlignHCenter
                                Layout.preferredWidth: 28
                                Layout.preferredHeight: 28
                                name: "check"
                                tint: panel.app.theme.muted
                            }
                            Text {
                                Layout.fillWidth: true
                                text: qsTranslate("OrielUI", "Jesteś na bieżąco")
                                color: panel.app.theme.ink
                                font.pixelSize: 14
                                font.weight: Font.Medium
                                horizontalAlignment: Text.AlignHCenter
                                wrapMode: Text.WordWrap
                            }
                            Text {
                                Layout.fillWidth: true
                                text: qsTranslate("OrielUI", "Tutaj pojawią się komunikaty przeglądarki i prośby o zapisanie hasła.")
                                color: panel.app.theme.muted
                                font.pixelSize: 12
                                horizontalAlignment: Text.AlignHCenter
                                wrapMode: Text.WordWrap
                            }
                        }
                        Repeater {
                            model: panel.messages
                            delegate: Item {
                                id: messageRow
                                required property var modelData
                                Layout.fillWidth: true
                                implicitHeight: messageLayout.implicitHeight + 12
                                RowLayout {
                                    id: messageLayout
                                    anchors.left: parent.left
                                    anchors.right: parent.right
                                    anchors.top: parent.top
                                    anchors.topMargin: 4
                                    spacing: 9
                                    Icon {
                                        name: "info"
                                        tint: messageRow.modelData.kind === "error" ? panel.app.theme.danger : panel.app.theme.muted
                                        Layout.alignment: Qt.AlignTop
                                        Layout.topMargin: 3
                                        Layout.preferredWidth: 16
                                        Layout.preferredHeight: 16
                                    }
                                    ColumnLayout {
                                        Layout.fillWidth: true
                                        spacing: 5
                                        Text {
                                            Layout.fillWidth: true
                                            text: messageRow.modelData.text
                                            textFormat: Text.PlainText
                                            color: panel.app.theme.ink
                                            font.pixelSize: 12
                                            wrapMode: Text.WrapAnywhere
                                        }
                                        Text {
                                            text: Qt.formatTime(new Date(messageRow.modelData.created), Qt.DefaultLocaleShortDate)
                                            color: panel.app.theme.muted
                                            font.pixelSize: 11
                                        }
                                    }
                                    IconButton {
                                        objectName: "orielDismissNotification"
                                        motionTheme: panel.app.theme
                                        Layout.alignment: Qt.AlignTop
                                        glyph: "close"
                                        label: qsTranslate("OrielUI", "Usuń powiadomienie")
                                        implicitWidth: 26
                                        implicitHeight: 26
                                        padding: 6
                                        onActiveFocusChanged: feed.showFocused(this)
                                        onClicked: panel.app.notifications.dismiss(messageRow.modelData.id)
                                    }
                                }
                                Rectangle {
                                    anchors.left: parent.left
                                    anchors.right: parent.right
                                    anchors.bottom: parent.bottom
                                    height: 1
                                    color: panel.app.theme.divider
                                }
                            }
                        }
                    }
                }
                OrielAction {
                    objectName: "orielClearNotifications"
                    Layout.fillWidth: true
                    visible: panel.messages.length > 0
                    motionTheme: panel.app.theme
                    text: qsTranslate("OrielUI", "Wyczyść komunikaty")
                    onClicked: panel.app.notifications.clearMessages()
                }
            }
        }
    }
}
