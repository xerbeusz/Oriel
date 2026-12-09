pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Rectangle {
    id: toolbar
    required property var app
    property alias addressField: addressInput
    readonly property bool zoomEntryEditing: browserMenu.visible && zoomPercent.activeFocus
    property var suggestions: []
    property string completionPrefix: ""
    property string completionValue: ""
    property string completionUrl: ""
    property string acceptedValue: ""
    property string acceptedUrl: ""
    function prefixCompletion(query, matches) {
        if (!query || /\s/.test(query))
            return null
        for (var i = 0; i < matches.length; ++i) {
            var candidate = String(matches[i].url || "")
            if (!/^https?:\/\//i.test(candidate))
                continue
            var display = /^https?:\/\//i.test(query) ? candidate : candidate.replace(/^https?:\/\//i, "")
            var alternatives = [display]
            if (!/^www\./i.test(query) && /^www\./i.test(display))
                alternatives.push(display.slice(4))
            for (var j = 0; j < alternatives.length; ++j) {
                var choice = alternatives[j]
                if (choice.toLowerCase().startsWith(query.toLowerCase()) && choice.length > query.length)
                    return {
                        value: query + choice.slice(query.length),
                        url: candidate
                    }
            }
        }
        return null
    }
    function clearCompletion() {
        completionPrefix = ""
        completionValue = ""
        completionUrl = ""
        acceptedValue = ""
        acceptedUrl = ""
    }
    function acceptCompletion() {
        if (!completionValue || addressInput.text !== completionValue || addressInput.selectionStart !== completionPrefix.length || addressInput.selectionEnd !== completionValue.length)
            return false

        const value = completionValue
        const url = completionUrl
        addressInput.deselect()
        addressInput.cursorPosition = addressInput.length
        clearCompletion()
        acceptedValue = value
        acceptedUrl = url
        suggestionPopup.close()
        return true
    }
    color: app.theme.orielToolbarColor
    gradient: toolbar.app.theme.orielGradientVisible("toolbar") ? orielToolbarGradient : null
    Gradient {
        id: orielToolbarGradient
        orientation: Gradient.Horizontal
        GradientStop {
            position: 0
            color: toolbar.app.theme.orielToolbarStops[0]
        }
        GradientStop {
            position: 0.25
            color: toolbar.app.theme.orielToolbarStops[1]
        }
        GradientStop {
            position: 0.5
            color: toolbar.app.theme.orielToolbarStops[2]
        }
        GradientStop {
            position: 0.75
            color: toolbar.app.theme.orielToolbarStops[3]
        }
        GradientStop {
            position: 1
            color: toolbar.app.theme.orielToolbarStops[4]
        }
    }
    implicitHeight: 48
    function focusAddress() {
        clearCompletion()
        addressInput.forceActiveFocus()
        addressInput.selectAll()
    }
    function submit(value) {
        let target = value
        if (value === completionValue && completionUrl)
            target = completionUrl
        else if (value === acceptedValue && acceptedUrl)
            target = acceptedUrl

        clearCompletion()
        suggestionPopup.close()
        app.act("navigate", {
            input: target
        })
        app.focusPage()
    }
    RowLayout {
        anchors.fill: parent
        anchors.leftMargin: 10
        anchors.rightMargin: 10
        spacing: 4
        IconButton {
            motionTheme: toolbar.app.theme
            orielUseChromeColors: true
            orielIdleTint: toolbar.app.theme.orielToolbarInk
            orielHoverBase: toolbar.app.theme.orielToolbarColor
            glyph: "sidebar"
            label: qsTranslate("OrielUI", "Pokaż / ukryj pasek boczny")
            onClicked: toolbar.app.actWithSound("settings", {
                patch: {
                    sidebar_collapsed: !toolbar.app.sidebarCollapsedByChoice
                }
            })
        }
        IconButton {
            motionTheme: toolbar.app.theme
            orielUseChromeColors: true
            orielIdleTint: toolbar.app.theme.orielToolbarInk
            orielHoverBase: toolbar.app.theme.orielToolbarColor
            glyph: "back"
            label: qsTranslate("OrielUI", "Wstecz")
            enabled: !!toolbar.app.activeWebView && toolbar.app.activeWebView.canGoBack
            onClicked: toolbar.app.activeWebView.goBack()
        }
        IconButton {
            motionTheme: toolbar.app.theme
            orielUseChromeColors: true
            orielIdleTint: toolbar.app.theme.orielToolbarInk
            orielHoverBase: toolbar.app.theme.orielToolbarColor
            glyph: "forward"
            label: qsTranslate("OrielUI", "Dalej")
            enabled: !!toolbar.app.activeWebView && toolbar.app.activeWebView.canGoForward
            onClicked: toolbar.app.activeWebView.goForward()
        }
        IconButton {
            motionTheme: toolbar.app.theme
            orielUseChromeColors: true
            orielIdleTint: toolbar.app.theme.orielToolbarInk
            orielHoverBase: toolbar.app.theme.orielToolbarColor
            glyph: toolbar.app.activeTab.loading ? "close" : "reload"
            label: toolbar.app.activeTab.loading ? qsTranslate("OrielUI", "Zatrzymaj ładowanie") : qsTranslate("OrielUI", "Odśwież (⌘R)")
            enabled: !!toolbar.app.activeWebView
            onClicked: toolbar.app.activeTab.loading ? toolbar.app.activeWebView.stop() : toolbar.app.activeWebView.reload()
        }
        Rectangle {
            id: addressBox
            objectName: "orielAddressBox"
            Layout.fillWidth: true
            Layout.preferredHeight: 32
            Layout.leftMargin: 5
            Layout.rightMargin: 6
            radius: 8
            color: toolbar.app.theme.orielAddressColor
            border.width: addressInput.activeFocus ? 2 : 1
            border.color: addressInput.activeFocus ? toolbar.app.theme.accent : toolbar.app.theme.border
            IconButton {
                id: siteInfo
                motionTheme: toolbar.app.theme
                orielUseChromeColors: true
                orielIdleTint: toolbar.app.theme.orielAddressInk
                orielHoverBase: toolbar.app.theme.orielAddressColor
                anchors.left: parent.left
                anchors.leftMargin: 3
                anchors.verticalCenter: parent.verticalCenter
                width: 28
                height: parent.height - 6
                padding: 5
                glyph: "info"
                label: toolbar.app.connectionDescription()
                implicitWidth: 30
                implicitHeight: 32
                onClicked: toolbar.app.dialogs.showSiteInfo(toolbar.app.activeTab.url || "oriel://home", toolbar.app.connectionDescription())
            }
            TextField {
                id: addressInput
                objectName: "orielAddressInput"
                anchors.left: siteInfo.right
                anchors.right: bookmarkButton.left
                anchors.top: parent.top
                anchors.bottom: parent.bottom
                padding: 0
                selectByMouse: true
                // Mouse focus can arrive before or after the passive handler's press.
                property bool mouseFocusEntry: false
                // A passive tap observes the first click without taking the text editor's drag grab.
                TapHandler {
                    id: addressEntryTap
                    acceptedButtons: Qt.LeftButton
                    acceptedModifiers: Qt.NoModifier
                    gesturePolicy: TapHandler.DragThreshold
                    property bool entering: false
                    onPressedChanged: {
                        if (pressed)
                            entering = !addressInput.activeFocus || addressInput.mouseFocusEntry
                        else
                            Qt.callLater(function () {
                                if (!addressEntryTap.pressed) {
                                    addressEntryTap.entering = false
                                    addressInput.mouseFocusEntry = false
                                }
                            })
                    }
                    onCanceled: {
                        entering = false
                        addressInput.mouseFocusEntry = false
                    }
                    onLongPressed: {
                        entering = false
                        addressInput.mouseFocusEntry = false
                    }
                    onTapped: {
                        if (!entering && !addressInput.mouseFocusEntry)
                            return
                        entering = false
                        addressInput.forceActiveFocus(Qt.MouseFocusReason)
                        addressInput.mouseFocusEntry = false
                        const value = addressInput.text
                        // Run after the editor's own click handling, not during a drag.
                        Qt.callLater(function () {
                            if (addressInput.activeFocus && addressInput.text === value) {
                                toolbar.clearCompletion()
                                addressInput.selectAll()
                            }
                        })
                    }
                }
                font.pixelSize: 13
                color: toolbar.app.theme.orielAddressInk
                selectionColor: toolbar.app.theme.selectionFill
                selectedTextColor: toolbar.app.theme.selectionText
                placeholderText: qsTranslate("OrielUI", "Wyszukaj lub wpisz adres")
                placeholderTextColor: toolbar.app.theme.readableOn(toolbar.app.theme.muted, toolbar.app.theme.orielAddressColor)
                background: Item {}
                Accessible.name: qsTranslate("OrielUI", "Adres strony lub wyszukiwanie")
                ContextMenu.menu: CasementTextMenu {
                    editor: addressInput
                }
                onAccepted: toolbar.submit(text)
                onTextEdited: {
                    var typed = text
                    var deleting = typed.length < toolbar.completionPrefix.length || (toolbar.completionValue && typed === toolbar.completionPrefix)
                    toolbar.clearCompletion()
                    toolbar.suggestions = toolbar.app.localSuggestions(typed)
                    var completed = deleting || cursorPosition !== typed.length ? null : toolbar.prefixCompletion(typed, toolbar.suggestions)
                    if (completed) {
                        toolbar.completionPrefix = typed
                        toolbar.completionValue = completed.value
                        toolbar.completionUrl = completed.url
                        text = completed.value
                        select(typed.length, completed.value.length)
                    }
                    if (toolbar.suggestions.length)
                        suggestionPopup.open()
                    else
                        suggestionPopup.close()
                }
                Keys.priority: Keys.BeforeItem
                Keys.onTabPressed: function (event) {
                    event.accepted = toolbar.acceptCompletion()
                }
                Keys.onEscapePressed: {
                    if (toolbar.completionValue && text === toolbar.completionValue)
                        text = toolbar.completionPrefix
                    toolbar.clearCompletion()
                    suggestionPopup.close()
                    toolbar.app.focusPage()
                }
                onActiveFocusChanged: {
                    mouseFocusEntry = activeFocus && focusReason === Qt.MouseFocusReason
                    if (!activeFocus && !suggestionList.activeFocus) {
                        toolbar.clearCompletion()
                        suggestionPopup.close()
                    }
                }
                Keys.onDownPressed: if (suggestionList.count) {
                    suggestionList.currentIndex = 0
                    suggestionList.forceActiveFocus()
                }
                Binding {
                    target: addressInput
                    property: "text"
                    value: toolbar.app.addressText()
                    when: !addressInput.activeFocus
                    restoreMode: Binding.RestoreNone
                }
            }
            IconButton {
                id: bookmarkButton
                motionTheme: toolbar.app.theme
                orielUseChromeColors: true
                orielHoverBase: toolbar.app.theme.orielAddressColor
                objectName: "orielAddressBookmark"
                readonly property bool bookmarked: toolbar.app.isBookmarked(toolbar.app.activeTab.url)
                orielIdleTint: bookmarked ? toolbar.app.theme.readableOn(toolbar.app.theme.orielAccentSeed, toolbar.app.theme.orielAddressColor) : toolbar.app.theme.orielAddressInk
                anchors.right: parent.right
                anchors.rightMargin: 3
                anchors.verticalCenter: parent.verticalCenter
                width: 28
                height: parent.height - 6
                padding: 5
                glyph: bookmarked ? "bookmarkFilled" : "bookmark"
                label: bookmarked ? qsTranslate("OrielUI", "Strona jest w zakładkach") : qsTranslate("OrielUI", "Dodaj do zakładek (⌘D)")
                selected: false
                enabled: /^https?:\/\//i.test(toolbar.app.activeTab.url || "")
                implicitWidth: 30
                implicitHeight: 32
                onClicked: toolbar.app.actWithSound("bookmark", {})
            }
            Popup {
                id: suggestionPopup
                x: 0
                y: addressBox.height + 6
                width: addressBox.width
                height: Math.min(310, suggestionList.contentHeight + 12)
                padding: 6
                closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside
                onAboutToShow: extensionsMenu.close()
                enter: PopupFade {
                    motionTheme: toolbar.app.theme
                }
                exit: PopupFade {
                    motionTheme: toolbar.app.theme
                    entering: false
                }
                background: Rectangle {
                    radius: 8
                    color: toolbar.app.theme.toolbar
                    border.color: toolbar.app.theme.divider
                }
                contentItem: ListView {
                    id: suggestionList
                    clip: true
                    model: toolbar.suggestions
                    currentIndex: -1
                    delegate: OrielListItem {
                        motionTheme: toolbar.app.theme
                        required property var modelData
                        required property int index
                        width: suggestionList.width
                        height: 50
                        highlighted: ListView.isCurrentItem
                        onClicked: toolbar.submit(modelData.url)
                        contentItem: Column {
                            spacing: 2
                            Text {
                                width: parent.width
                                text: modelData.title || modelData.url
                                textFormat: Text.PlainText
                                color: toolbar.app.theme.ink
                                font.pixelSize: 13
                                elide: Text.ElideRight
                            }
                            Text {
                                width: parent.width
                                text: modelData.url
                                textFormat: Text.PlainText
                                color: toolbar.app.theme.listMuted
                                font.pixelSize: 11
                                elide: Text.ElideRight
                            }
                        }
                    }
                    Keys.onReturnPressed: if (currentIndex >= 0)
                        toolbar.submit(toolbar.suggestions[currentIndex].url)
                    Keys.onEscapePressed: {
                        suggestionPopup.close()
                        addressInput.forceActiveFocus()
                    }
                }
            }
        }
        Button {
            id: paneButton
            readonly property color orielPaneSurface: toolbar.app.theme.accentSurface(toolbar.app.theme.orielToolbarColor, down ? 0.30 : 0.18)
            readonly property color orielPaneInk: hovered || down ? toolbar.app.theme.readableOn(toolbar.app.theme.orielAccentSeed, orielPaneSurface) : toolbar.app.theme.orielToolbarInk
            implicitHeight: 32
            leftPadding: 8
            rightPadding: 8
            flat: true
            hoverEnabled: true
            Accessible.name: qsTranslate("OrielUI", "Układ Pane View")
            ToolTip.visible: hovered && !down && !paneMenu.visible
            ToolTip.text: qsTranslate("OrielUI", "Układ Pane View")
            ToolTip.delay: 600
            onClicked: paneMenu.popup()
            background: Item {
                Rectangle {
                    anchors.fill: parent
                    radius: 6
                    color: paneButton.orielPaneSurface
                    opacity: paneButton.down || paneButton.hovered || paneMenu.visible ? 1 : 0
                    Behavior on opacity {
                        enabled: toolbar.app.theme.motionEnabled
                        NumberAnimation {
                            duration: toolbar.app.theme.interactionDuration
                            easing.type: Easing.OutCubic
                        }
                    }
                }
                Rectangle {
                    anchors.fill: parent
                    radius: 6
                    color: "transparent"
                    border.width: paneButton.visualFocus ? 2 : 0
                    border.color: toolbar.app.theme.accent
                }
            }
            contentItem: RowLayout {
                spacing: 7
                HoverGlyph {
                    motionTheme: toolbar.app.theme
                    tint: paneButton.orielPaneInk
                    name: "panes"
                    hovered: paneButton.hovered && paneButton.enabled
                    pressed: paneButton.down
                }
                Text {
                    visible: toolbar.width > 640
                    text: "Pane View"
                    color: paneButton.orielPaneInk
                    font.pixelSize: 12
                }
            }
            OrielMenu {
                id: paneMenu
                app: toolbar.app
                onAboutToShow: extensionsMenu.close()
                OrielMenuItem {
                    text: qsTranslate("OrielUI", "Jedna strona")
                    checkable: true
                    checked: toolbar.app.state.mode === "single"
                    layoutMode: "single"
                    layoutViewportWidth: toolbar.width * toolbar.app.uiScale
                    layoutRatio: toolbar.app.state.split_ratio || 0.5
                    onTriggered: toolbar.app.act("set_mode", {
                        mode: "single"
                    })
                }
                OrielMenuItem {
                    text: qsTranslate("OrielUI", "Dwie strony")
                    checkable: true
                    checked: toolbar.app.state.mode === "two"
                    layoutMode: "two"
                    layoutViewportWidth: toolbar.width * toolbar.app.uiScale
                    layoutRatio: toolbar.app.state.split_ratio || 0.5
                    onTriggered: toolbar.app.act("set_mode", {
                        mode: "two"
                    })
                }
                OrielMenuItem {
                    text: qsTranslate("OrielUI", "Trzy strony")
                    checkable: true
                    checked: toolbar.app.state.mode === "three"
                    layoutMode: "three"
                    layoutViewportWidth: toolbar.width * toolbar.app.uiScale
                    layoutRatio: toolbar.app.state.split_ratio || 0.5
                    onTriggered: toolbar.app.act("set_mode", {
                        mode: "three"
                    })
                }
                OrielMenuItem {
                    text: qsTranslate("OrielUI", "Cztery strony")
                    checkable: true
                    checked: toolbar.app.state.mode === "four"
                    layoutMode: "four"
                    layoutViewportWidth: toolbar.width * toolbar.app.uiScale
                    layoutRatio: toolbar.app.state.split_ratio || 0.5
                    onTriggered: toolbar.app.act("set_mode", {
                        mode: "four"
                    })
                }
                OrielMenuItem {
                    text: qsTranslate("OrielUI", "Siatka 2 × 2")
                    checkable: true
                    checked: toolbar.app.state.mode === "grid"
                    layoutMode: "grid"
                    layoutViewportWidth: toolbar.width * toolbar.app.uiScale
                    layoutRatio: toolbar.app.state.split_ratio || 0.5
                    onTriggered: toolbar.app.act("set_mode", {
                        mode: "grid"
                    })
                }
            }
        }
        IconButton {
            motionTheme: toolbar.app.theme
            orielUseChromeColors: true
            orielIdleTint: toolbar.app.theme.orielToolbarInk
            orielHoverBase: toolbar.app.theme.orielToolbarColor
            glyph: "translate"
            label: qsTranslate("OrielUI", "Przetłumacz stronę offline")
            visible: toolbar.width > 740
            enabled: !!toolbar.app.activeWebView && /^https?:\/\//i.test(toolbar.app.activeTab.url || "")
            onClicked: toolbar.app.translation.open()
        }
        IconButton {
            motionTheme: toolbar.app.theme
            orielUseChromeColors: true
            orielIdleTint: toolbar.app.theme.orielToolbarInk
            orielHoverBase: toolbar.app.theme.orielToolbarColor
            glyph: "pip"
            label: toolbar.app.pipTabId ? qsTranslate("OrielUI", "Przywróć film do karty") : qsTranslate("OrielUI", "Picture in Picture")
            selected: !!toolbar.app.pipTabId
            enabled: !!toolbar.app.pipTabId || (!!toolbar.app.activeWebView && !toolbar.app.pageFullscreen && !toolbar.app.pipPending)
            onClicked: toolbar.app.togglePictureInPicture()
        }
        IconButton {
            id: downloadsButton
            motionTheme: toolbar.app.theme
            orielUseChromeColors: true
            orielIdleTint: toolbar.app.theme.orielToolbarInk
            orielHoverBase: toolbar.app.theme.orielToolbarColor
            glyph: "download"
            label: qsTranslate("OrielUI", "Pobrane pliki")
            selected: downloadsPopup.visible
            onClicked: downloadsPopup.visible ? downloadsPopup.close() : downloadsPopup.open()
            Rectangle {
                visible: downloadsPopup.activeDownloads
                width: 8
                height: 8
                radius: 4
                anchors.right: parent.right
                anchors.top: parent.top
                anchors.rightMargin: 3
                anchors.topMargin: 3
                color: toolbar.app.theme.accent
                border.color: toolbar.app.theme.toolbar
            }
            DownloadsPopup {
                id: downloadsPopup
                app: toolbar.app
                parent: downloadsButton
                onAboutToShow: extensionsMenu.close()
            }
        }
        IconButton {
            id: extensionsButton
            objectName: "orielExtensionsButton"
            motionTheme: toolbar.app.theme
            orielUseChromeColors: true
            orielIdleTint: toolbar.app.theme.orielToolbarInk
            orielHoverBase: toolbar.app.theme.orielToolbarColor
            glyph: "puzzle"
            label: qsTranslate("OrielUI", "Rozszerzenia")
            selected: extensionsMenu.visible
            onVisibleChanged: if (!visible)
                extensionsMenu.close()
            onClicked: extensionsMenu.visible ? extensionsMenu.close() : extensionsMenu.popup(extensionsButton, extensionsButton.width - extensionsMenu.width / toolbar.app.uiScale, extensionsButton.height + 5)
            Keys.onDownPressed: extensionsMenu.popup(extensionsButton, extensionsButton.width - extensionsMenu.width / toolbar.app.uiScale, extensionsButton.height + 5)
            OrielMenu {
                id: extensionsMenu
                objectName: "orielExtensionsMenu"
                app: toolbar.app
                parent: extensionsButton
                onAboutToShow: {
                    downloadsPopup.close()
                    browserMenu.close()
                    paneMenu.close()
                    suggestionPopup.close()
                    notificationButton.closeNotifications()
                }
                Text {
                    width: extensionsMenu.availableWidth
                    topPadding: 8 * extensionsMenu.uiScale
                    bottomPadding: 8 * extensionsMenu.uiScale
                    leftPadding: 13 * extensionsMenu.uiScale
                    text: qsTranslate("OrielUI", "Rozszerzenia")
                    color: toolbar.app.theme.ink
                    font.pixelSize: 14 * extensionsMenu.uiScale
                    font.weight: Font.DemiBold
                }
                OrielMenuItem {
                    objectName: "orielMindcapStoreLink"
                    glyph: "globe"
                    text: qsTranslate("OrielUI", "MindCap w Chrome Web Store")
                    onTriggered: toolbar.app.act("new_tab", {
                        url: "https://chromewebstore.google.com/detail/mindcap-ai-focus-site-blo/ifgkmglgfhghfahmcdnjfoocemjibkjg",
                        source_id: toolbar.app.state.active_id
                    })
                }
            }
        }
        NotificationButton {
            id: notificationButton
            app: toolbar.app
            onAboutToOpen: {
                downloadsPopup.close()
                browserMenu.close()
                extensionsMenu.close()
            }
        }
        IconButton {
            id: menuButton
            motionTheme: toolbar.app.theme
            orielUseChromeColors: true
            orielIdleTint: toolbar.app.theme.orielToolbarInk
            orielHoverBase: toolbar.app.theme.orielToolbarColor
            glyph: "menu"
            label: qsTranslate("OrielUI", "Menu przeglądarki")
            onClicked: browserMenu.popup(menuButton, menuButton.width - browserMenu.width / toolbar.app.uiScale, menuButton.height + 5)
        }
        OrielMenu {
            id: browserMenu
            app: toolbar.app
            parent: menuButton
            onAboutToShow: {
                extensionsMenu.close()
                pageZoomRow.syncEntry()
            }
            onAboutToHide: pageZoomRow.syncEntry()
            OrielMenuItem {
                glyph: "tabAdd"
                text: qsTranslate("OrielUI", "Nowa karta")
                onTriggered: {
                    toolbar.app.actWithSound("new_tab", {})
                    toolbar.app.focusAddress()
                }
            }
            OrielMenuItem {
                glyph: "shield"
                text: qsTranslate("OrielUI", "Nowa karta prywatna")
                onTriggered: {
                    toolbar.app.actWithSound("new_tab", {
                        private: true
                    })
                    toolbar.app.focusAddress()
                }
            }
            OrielMenuItem {
                glyph: "reopen"
                text: qsTranslate("OrielUI", "Otwórz ponownie zamkniętą kartę")
                onTriggered: toolbar.app.actWithSound("reopen", {})
            }
            OrielMenuSeparator {
                motionTheme: toolbar.app.theme
            }
            OrielMenuItem {
                glyph: "pip"
                text: toolbar.app.pipTabId ? qsTranslate("OrielUI", "Przywróć film do karty") : qsTranslate("OrielUI", "Picture in Picture")
                enabled: !!toolbar.app.pipTabId || (!!toolbar.app.activeWebView && !toolbar.app.pageFullscreen && !toolbar.app.pipPending)
                onTriggered: toolbar.app.togglePictureInPicture()
            }
            OrielMenuItem {
                glyph: "book"
                text: toolbar.app.activeSurface && toolbar.app.activeSurface.readerActive ? qsTranslate("OrielUI", "Oryginalna strona") : qsTranslate("OrielUI", "Tryb czytania")
                enabled: !!toolbar.app.activeSurface && (!!toolbar.app.activeWebView || toolbar.app.activeSurface.readerActive) && !toolbar.app.pageFullscreen && toolbar.app.state.route === "browser"
                onTriggered: toolbar.app.toggleReaderMode()
            }
            OrielMenuItem {
                glyph: "focus"
                text: qsTranslate("OrielUI", "Tryb skupienia")
                enabled: !toolbar.app.pageFullscreen && toolbar.app.state.route === "browser"
                onTriggered: toolbar.app.toggleFocusMode()
            }
            OrielMenuItem {
                glyph: "search"
                text: qsTranslate("OrielUI", "Znajdź na stronie…")
                enabled: !!toolbar.app.activeWebView
                onTriggered: toolbar.app.showFind()
            }
            OrielMenuItem {
                glyph: "translate"
                text: qsTranslate("OrielUI", "Przetłumacz stronę…")
                enabled: !!toolbar.app.activeWebView && /^https?:\/\//i.test(toolbar.app.activeTab.url || "")
                onTriggered: toolbar.app.translation.open()
            }
            OrielMenuItem {
                glyph: "pdf"
                text: qsTranslate("OrielUI", "Zapisz stronę jako PDF…")
                enabled: !!toolbar.app.activeWebView && !toolbar.app.isHome(toolbar.app.activeTab.url)
                onTriggered: toolbar.app.dialogs.savePdf(toolbar.app.activeWebView)
            }
            Item {
                id: pageZoomRow
                width: browserMenu.availableWidth
                implicitHeight: 44 * browserMenu.uiScale
                height: implicitHeight
                enabled: toolbar.app.pageZoomAvailable
                readonly property real scaleUnit: browserMenu.uiScale
                readonly property string contextTab: toolbar.app.state.active_id || ""
                readonly property int percent: toolbar.app.pageZoomPercent
                property bool dirty: false
                property string editTab: ""
                function syncEntry() {
                    dirty = false
                    editTab = ""
                    if (zoomPercent)
                        zoomPercent.text = String(percent)
                }
                function commitEntry() {
                    if (!dirty)
                        return
                    var targetTab = editTab
                    var input = zoomPercent.text.trim()
                    dirty = false
                    editTab = ""
                    if (enabled && browserMenu.visible && targetTab === contextTab && /^[0-9]{1,3}$/.test(input))
                        toolbar.app.setPageZoomPercent(Number(input), targetTab)
                    syncEntry()
                }
                function step(direction) {
                    commitEntry()
                    toolbar.app.stepPageZoom(direction)
                    syncEntry()
                }
                function reset() {
                    dirty = false
                    toolbar.app.setPageZoomPercent(100)
                    syncEntry()
                }
                onPercentChanged: if (!dirty)
                    syncEntry()
                onContextTabChanged: {
                    syncEntry()
                    if (browserMenu.visible)
                        browserMenu.close()
                }
                onEnabledChanged: if (!enabled)
                    syncEntry()
                Component.onCompleted: syncEntry()
                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 13 * pageZoomRow.scaleUnit
                    anchors.rightMargin: 12 * pageZoomRow.scaleUnit
                    spacing: 4 * pageZoomRow.scaleUnit
                    Text {
                        Layout.fillWidth: true
                        Layout.minimumWidth: 0
                        text: qsTranslate("OrielUI", "Powiększenie")
                        elide: Text.ElideRight
                        color: pageZoomRow.enabled ? toolbar.app.theme.ink : toolbar.app.theme.disabled
                        font.pixelSize: 13 * pageZoomRow.scaleUnit
                    }
                    IconButton {
                        motionTheme: toolbar.app.theme
                        glyph: "zoomOut"
                        label: qsTranslate("OrielUI", "Pomniejsz (⌘−)")
                        Layout.preferredWidth: 30 * pageZoomRow.scaleUnit
                        Layout.preferredHeight: 30 * pageZoomRow.scaleUnit
                        padding: 6 * pageZoomRow.scaleUnit
                        enabled: pageZoomRow.enabled && pageZoomRow.percent > 25
                        onClicked: pageZoomRow.step(-1)
                    }
                    TextField {
                        id: zoomPercent
                        Layout.preferredWidth: 64 * pageZoomRow.scaleUnit
                        Layout.minimumWidth: 46 * pageZoomRow.scaleUnit
                        Layout.preferredHeight: 30 * pageZoomRow.scaleUnit
                        font.pixelSize: 13 * pageZoomRow.scaleUnit
                        leftPadding: 5 * pageZoomRow.scaleUnit
                        rightPadding: 17 * pageZoomRow.scaleUnit
                        topPadding: 2 * pageZoomRow.scaleUnit
                        bottomPadding: 2 * pageZoomRow.scaleUnit
                        horizontalAlignment: Text.AlignHCenter
                        verticalAlignment: Text.AlignVCenter
                        color: enabled ? toolbar.app.theme.ink : toolbar.app.theme.disabled
                        selectionColor: toolbar.app.theme.selectionFill
                        selectedTextColor: toolbar.app.theme.selectionText
                        selectByMouse: true
                        inputMethodHints: Qt.ImhDigitsOnly
                        validator: IntValidator {
                            bottom: 25
                            top: 500
                        }
                        Accessible.name: qsTranslate("OrielUI", "Powiększenie witryny w procentach")
                        ToolTip.visible: hovered && enabled
                        ToolTip.delay: 650
                        ToolTip.text: qsTranslate("OrielUI", "Wpisz 25–500 i zatwierdź Enterem")
                        onTextEdited: {
                            if (!pageZoomRow.dirty)
                                pageZoomRow.editTab = pageZoomRow.contextTab
                            pageZoomRow.dirty = true
                        }
                        onActiveFocusChanged: if (activeFocus)
                            selectAll()
                        onAccepted: {
                            pageZoomRow.commitEntry()
                            selectAll()
                        }
                        onEditingFinished: pageZoomRow.commitEntry()
                        Keys.onUpPressed: {
                            pageZoomRow.step(1)
                            selectAll()
                        }
                        Keys.onDownPressed: {
                            pageZoomRow.step(-1)
                            selectAll()
                        }
                        Keys.onEscapePressed: function (event) {
                            pageZoomRow.syncEntry()
                            browserMenu.close()
                            event.accepted = true
                        }
                        background: Rectangle {
                            radius: 5 * pageZoomRow.scaleUnit
                            color: toolbar.app.theme.field
                            border.color: zoomPercent.activeFocus ? toolbar.app.theme.accent : toolbar.app.theme.border
                            border.width: zoomPercent.activeFocus ? 2 : 1
                        }
                        Text {
                            anchors.right: parent.right
                            anchors.rightMargin: 5 * pageZoomRow.scaleUnit
                            anchors.verticalCenter: parent.verticalCenter
                            text: "%"
                            color: zoomPercent.enabled ? toolbar.app.theme.muted : toolbar.app.theme.disabled
                            font.pixelSize: 11 * pageZoomRow.scaleUnit
                        }
                    }
                    IconButton {
                        motionTheme: toolbar.app.theme
                        glyph: "zoomIn"
                        label: qsTranslate("OrielUI", "Powiększ (⌘+)")
                        Layout.preferredWidth: 30 * pageZoomRow.scaleUnit
                        Layout.preferredHeight: 30 * pageZoomRow.scaleUnit
                        padding: 6 * pageZoomRow.scaleUnit
                        enabled: pageZoomRow.enabled && pageZoomRow.percent < 500
                        onClicked: pageZoomRow.step(1)
                    }
                    IconButton {
                        motionTheme: toolbar.app.theme
                        glyph: "actualSize"
                        label: qsTranslate("OrielUI", "Przywróć 100% (⌘0)")
                        Layout.preferredWidth: 30 * pageZoomRow.scaleUnit
                        Layout.preferredHeight: 30 * pageZoomRow.scaleUnit
                        padding: 6 * pageZoomRow.scaleUnit
                        onClicked: pageZoomRow.reset()
                    }
                }
            }
            OrielMenuSeparator {
                motionTheme: toolbar.app.theme
            }
            OrielMenuItem {
                glyph: "history"
                text: qsTranslate("OrielUI", "Historia")
                onTriggered: toolbar.app.act("route", {
                    route: "history"
                })
            }
            OrielMenuItem {
                glyph: "download"
                text: qsTranslate("OrielUI", "Pobieranie")
                onTriggered: toolbar.app.act("route", {
                    route: "downloads"
                })
            }
            OrielMenuItem {
                glyph: "key"
                text: qsTranslate("OrielUI", "Sejf haseł")
                onTriggered: toolbar.app.act("route", {
                    route: "vault"
                })
            }
            OrielMenuItem {
                glyph: "settings"
                text: qsTranslate("OrielUI", "Ustawienia")
                onTriggered: toolbar.app.act("route", {
                    route: "settings"
                })
            }
            OrielMenuSeparator {
                motionTheme: toolbar.app.theme
            }
            OrielMenuItem {
                glyph: "exit"
                text: qsTranslate("OrielUI", "Zakończ Oriel Browser")
                onTriggered: toolbar.app.close()
            }
        }
    }
    Rectangle {
        anchors.bottom: parent.bottom
        width: parent.width
        height: 1
        color: toolbar.app.theme.divider
    }
}
