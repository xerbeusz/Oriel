pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Shapes

Rectangle {
    id: strip
    required property var app
    readonly property var liveTabs: app.visibleTabs()
    readonly property int pinnedCount: liveTabs.reduce(function (n, tab) {
        return n + (tab.pinned ? 1 : 0);
    }, 0)
    readonly property string currentOrderSignature: JSON.stringify(liveTabs.map(function (tab) {
        return tab.id;
    }))
    readonly property string currentScopeSignature: JSON.stringify([app.state.active_profile, app.state.active_space])
    readonly property int normalCount: Math.max(0, liveTabs.length - pinnedCount)
    property real normalWidth: 214
    property string dragTabId: ""
    property string dragSignature: ""
    property string dragScope: ""
    property int dragFrom: -1
    property int dragTo: -1
    property real dragWidth: 0
    property real dragGrabOffset: 0
    property real dragCursor: 0
    property real dragDelta: 0
    property var dragItems: []
    property var dragIndexes: ({})
    function beginDrag(id, grabOffset, cursor) {
        if (dragTabId || !enabled)
            return false;
        const entries = [];
        for (var i = 0; i < tabRepeater.count; ++i) {
            const item = tabRepeater.itemAt(i);
            if (item && !item.closingTab)
                entries.push(item);
        }
        const from = entries.findIndex(function (item) {
            return item.tabId === id;
        });
        if (from < 0 || entries.length < 2 || entries.length !== liveTabs.length)
            return false;
        // Keep geometry stable while dragging; only the visual offsets move.
        widthMotion.stop();
        tabFlick.cancelFlick();
        dragItems = entries;
        const indices = Object.create(null);
        entries.forEach(function (item, index) {
            indices[item.tabId] = index;
        });
        dragIndexes = indices;
        dragFrom = from;
        dragTo = from;
        dragWidth = entries[from].width;
        dragGrabOffset = Math.max(0, Math.min(dragWidth, grabOffset));
        dragSignature = currentOrderSignature;
        dragScope = currentScopeSignature;
        dragTabId = id;
        moveDrag(cursor);
        return true;
    }
    function moveDrag(cursor) {
        if (!dragTabId)
            return;
        if (dragSignature !== currentOrderSignature || dragScope !== currentScopeSignature) {
            finishDrag(false);
            return;
        }
        const moving = dragItems[dragFrom];
        if (!moving || moving.closingTab) {
            finishDrag(false);
            return;
        }
        dragCursor = cursor;
        const left = Math.max(0, Math.min(Math.max(0, tabRow.width - dragWidth), cursor + tabFlick.contentX - dragGrabOffset));
        dragDelta = left - moving.x;
        // Crossing the neighboring tab's midpoint with the moving edge
        // also works for mixed pinned/normal widths at both ends of the strip.
        var target = dragFrom;
        for (var i = 0; i < dragItems.length; ++i) {
            const other = dragItems[i];
            if (!other || other.closingTab) {
                finishDrag(false);
                return;
            }
            const midpoint = other.x + other.width / 2;
            if (left > moving.x && i > dragFrom && left + dragWidth >= midpoint)
                target = i;
            if (left < moving.x && i < dragFrom && left <= midpoint)
                target = Math.min(target, i);
        }
        dragTo = target;
    }
    function offsetFor(id) {
        if (!dragTabId)
            return 0;
        if (id === dragTabId)
            return dragDelta;
        const index = Object.prototype.hasOwnProperty.call(dragIndexes, id) ? dragIndexes[id] : -1;
        const offset = dragWidth + tabRow.spacing;
        if (dragFrom < dragTo && index > dragFrom && index <= dragTo)
            return -offset;
        if (dragFrom > dragTo && index >= dragTo && index < dragFrom)
            return offset;
        return 0;
    }
    function finishDrag(commit) {
        if (!dragTabId)
            return;
        const valid = dragSignature === currentOrderSignature && dragScope === currentScopeSignature;
        const ids = liveTabs.map(function (tab) {
            return tab.id;
        });
        const from = ids.indexOf(dragTabId), to = dragTo;
        dragTabId = "";
        dragItems = [];
        dragIndexes = ({});
        dragFrom = -1;
        dragTo = -1;
        dragDelta = 0;
        if (commit && valid && from >= 0 && to >= 0 && to < ids.length && from !== to) {
            const moved = ids.splice(from, 1)[0];
            ids.splice(to, 0, moved);
            app.act("reorder_tabs", {
                ids: ids
            });
        }
        resizeTabs();
    }
    onCurrentOrderSignatureChanged: if (dragTabId && dragSignature !== currentOrderSignature)
        finishDrag(false)
    onCurrentScopeSignatureChanged: if (dragTabId && dragScope !== currentScopeSignature)
        finishDrag(false)
    onEnabledChanged: if (!enabled)
        finishDrag(false)
    Timer {
        interval: 16
        repeat: true
        running: !!strip.dragTabId
        onTriggered: {
            const edge = 30;
            const maxX = Math.max(0, tabFlick.contentWidth - tabFlick.width);
            const speed = strip.dragCursor < edge ? -Math.min(12, (edge - strip.dragCursor) * 0.4) : strip.dragCursor > tabFlick.width - edge ? Math.min(12, (strip.dragCursor - tabFlick.width + edge) * 0.4) : 0;
            const next = Math.max(0, Math.min(maxX, tabFlick.contentX + speed));
            if (next !== tabFlick.contentX) {
                tabFlick.contentX = next;
                strip.moveDrag(strip.dragCursor);
            }
        }
    }
    color: app.theme.orielTabsColor
    gradient: strip.app.theme.orielGradientVisible("tabs") ? orielTabsGradient : null
    Gradient {
        id: orielTabsGradient
        orientation: Gradient.Horizontal
        GradientStop {
            position: 0
            color: strip.app.theme.orielTabsStops[0]
        }
        GradientStop {
            position: 0.25
            color: strip.app.theme.orielTabsStops[1]
        }
        GradientStop {
            position: 0.5
            color: strip.app.theme.orielTabsStops[2]
        }
        GradientStop {
            position: 0.75
            color: strip.app.theme.orielTabsStops[3]
        }
        GradientStop {
            position: 1
            color: strip.app.theme.orielTabsStops[4]
        }
    }
    topLeftRadius: 13
    topRightRadius: 9
    bottomLeftRadius: 0
    bottomRightRadius: 0
    implicitHeight: 40

    // The viewport width does not depend on the row's content width.
    // Keep pinned tabs compact and let normal tabs shrink before overflowing.
    function tabWidth(viewportWidth, normalTabs, pinnedTabs) {
        if (normalTabs <= 0)
            return 214;
        const available = viewportWidth - pinnedTabs * 52 - Math.max(0, normalTabs + pinnedTabs - 1) * 2;
        return Math.max(100, Math.min(214, Math.floor(available / normalTabs)));
    }
    function ensureActiveVisible() {
        if (dragTabId || tabFlick.dragging || tabFlick.flicking)
            return;
        const index = strip.app.tabBarActiveIndex;
        if (index < 0 || index >= tabRepeater.count)
            return;
        const tab = tabRepeater.itemAt(index);
        if (!tab || tab.tabId !== strip.app.state.active_id)
            return;
        const right = tab.x + tab.width;
        const maximum = Math.max(0, tabFlick.contentWidth - tabFlick.width);
        if (tab.x < tabFlick.contentX)
            tabFlick.contentX = Math.max(0, tab.x);
        else if (right > tabFlick.contentX + tabFlick.width)
            tabFlick.contentX = Math.min(maximum, Math.max(0, right - tabFlick.width));
        else if (tabFlick.contentX > maximum)
            tabFlick.contentX = maximum;
    }
    // A single width animation drives every normal tab. A live window resize
    // snaps to its actual capacity instead of lagging behind the pointer.
    function setTabWidths(animate) {
        if (dragTabId)
            return;
        const target = tabWidth(tabArea.viewportCapacity, normalCount, pinnedCount);
        if (animate && widthMotion.running && widthMotion.to === target)
            return;
        widthMotion.stop();
        if (animate && enabled && app.theme.motionEnabled && Math.abs(normalWidth - target) >= 1) {
            widthMotion.from = normalWidth;
            widthMotion.to = target;
            widthMotion.start();
        } else
            normalWidth = target;
        Qt.callLater(ensureActiveVisible);
    }
    function animateTabWidths() {
        setTabWidths(true);
    }
    function resizeTabs() {
        setTabWidths(false);
    }
    onNormalCountChanged: Qt.callLater(animateTabWidths)
    onPinnedCountChanged: Qt.callLater(animateTabWidths)
    Component.onCompleted: resizeTabs()
    NumberAnimation {
        id: widthMotion
        target: strip
        property: "normalWidth"
        duration: strip.app.theme.selectionDuration
        easing.type: Easing.OutCubic
    }
    Connections {
        target: strip.app.theme
        function onMotionEnabledChanged() {
            if (!strip.app.theme.motionEnabled) {
                strip.resizeTabs();
                plusSpin.stop();
                for (var i = 0; i < tabRepeater.count; ++i) {
                    const item = tabRepeater.itemAt(i);
                    if (item && item.closingTab)
                        item.finishExitWithoutMotion();
                }
            }
        }
    }
    RowLayout {
        anchors.fill: parent
        anchors.leftMargin: 0
        anchors.rightMargin: 10
        spacing: 4
        Item {
            id: tabArea
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.minimumWidth: newTabButton.implicitWidth + 4
            readonly property real viewportCapacity: Math.max(0, width - newTabButton.width - 4)
            onViewportCapacityChanged: Qt.callLater(strip.resizeTabs)
            Flickable {
                id: tabFlick
                anchors.left: parent.left
                anchors.top: parent.top
                anchors.bottom: parent.bottom
                width: Math.min(tabArea.viewportCapacity, tabRow.width)
                contentWidth: tabRow.width
                contentHeight: height
                boundsBehavior: Flickable.StopAtBounds
                flickableDirection: Flickable.HorizontalFlick
                clip: true
                onWidthChanged: Qt.callLater(strip.ensureActiveVisible)
                onContentWidthChanged: Qt.callLater(strip.ensureActiveVisible)
                ScrollBar.horizontal: ScrollBar {
                    policy: ScrollBar.AsNeeded
                    height: 3
                }
                Row {
                    id: tabRow
                    width: implicitWidth
                    height: tabFlick.height
                    spacing: 2
                    Repeater {
                        id: tabRepeater
                        model: strip.app.tabModel
                        onItemAdded: Qt.callLater(strip.ensureActiveVisible)
                        onItemRemoved: Qt.callLater(strip.ensureActiveVisible)
                        Button {
                            id: tabButton
                            required property int index
                            required property string tabId
                            required property string tabTitle
                            required property string tabUrl
                            required property bool pinnedTab
                            required property bool privateTab
                            required property bool loadingTab
                            required property bool closingTab
                            readonly property var liveSurface: strip.app.tabViews[tabId] || null
                            readonly property var faviconPresentation: !closingTab && liveSurface ? liveSurface.tabFavicon : null
                            readonly property bool mutedTab: !!liveSurface && liveSurface.tabMuted
                            readonly property bool showAudio: !closingTab && !!liveSurface && (liveSurface.tabAudible || mutedTab)
                            property bool current: !closingTab && tabId === strip.app.state.active_id
                            property bool beingDragged: strip.dragTabId === tabId
                            readonly property var previousTab: index > 0 && index < tabRepeater.count ? tabRepeater.itemAt(index - 1) : null
                            // The seam follows the layout, not the entrance animation.
                            // Dragging and closing still use the original clipping.
                            readonly property bool joinsPrevious: !!previousTab && !closingTab && !previousTab.closingTab && !strip.dragTabId
                            z: beingDragged ? 20 : 0
                            transform: Translate {
                                x: strip.offsetFor(tabButton.tabId)
                                Behavior on x {
                                    enabled: !!strip.dragTabId && !tabButton.beingDragged && strip.app.theme.motionEnabled
                                    NumberAnimation {
                                        duration: 125
                                        easing.type: Easing.OutCubic
                                    }
                                }
                            }
                            function finishExitWithoutMotion() {
                                // The model has already closed the page. Stop only the presentation.
                                disappear.stop();
                                const id = tabId, owner = strip.app;
                                Qt.callLater(function () {
                                    owner.finishClosingTab(id);
                                });
                            }
                            property real closingWidth: pinnedTab ? 52 : strip.normalWidth
                            width: closingTab ? Math.max(0, closingWidth) : (pinnedTab ? 52 : strip.normalWidth)
                            enabled: !closingTab
                            onClosingTabChanged: if (closingTab) {
                                if (strip.dragTabId)
                                    strip.finishDrag(false);
                                appear.stop();
                                closingWidth = width;
                                tabMenu.close();
                                disappear.start();
                            }
                            ParallelAnimation {
                                id: disappear
                                NumberAnimation {
                                    target: tabCloseButton.contentItem
                                    property: "rotation"
                                    from: 0
                                    to: 180
                                    duration: strip.app.theme.motionEnabled && !tabButton.pinnedTab ? 145 : 0
                                    easing.type: Easing.OutCubic
                                }
                                SequentialAnimation {
                                    // Keep the glyph visible for the first part of the spin.
                                    PauseAnimation {
                                        duration: strip.app.theme.motionEnabled && !tabButton.pinnedTab ? 65 : 0
                                    }
                                    ParallelAnimation {
                                        NumberAnimation {
                                            target: tabButton
                                            property: "closingWidth"
                                            to: 0
                                            duration: strip.app.theme.selectionDuration
                                            easing.type: Easing.InOutCubic
                                        }
                                        NumberAnimation {
                                            target: tabButton
                                            property: "opacity"
                                            to: 0
                                            duration: strip.app.theme.interactionDuration
                                            easing.type: Easing.InCubic
                                        }
                                        NumberAnimation {
                                            target: tabButton
                                            property: "y"
                                            to: 4
                                            duration: strip.app.theme.interactionDuration
                                            easing.type: Easing.OutCubic
                                        }
                                    }
                                }
                                onFinished: {
                                    const id = tabButton.tabId;
                                    const owner = strip.app;
                                    Qt.callLater(function () {
                                        owner.finishClosingTab(id);
                                    });
                                }
                            }
                            height: tabRow.height
                            clip: !joinsPrevious
                            y: 0
                            // Keep the first tab's entrance unchanged; joined tabs animate
                            // their contents without moving or fading the shared outline.
                            property bool animateContentOnly: false
                            Component.onCompleted: if (strip.enabled && current && strip.app.theme.motionEnabled) {
                                animateContentOnly = index > 0;
                                appear.start();
                            }
                            ParallelAnimation {
                                id: appear
                                NumberAnimation {
                                    target: tabButton.animateContentOnly ? tabContent : tabButton
                                    property: "opacity"
                                    from: 0.35
                                    to: 1
                                    duration: 135
                                    easing.type: Easing.OutCubic
                                }
                                NumberAnimation {
                                    target: tabButton.animateContentOnly ? entranceOffset : tabButton
                                    property: "y"
                                    from: 5
                                    to: 0
                                    duration: 175
                                    easing.type: Easing.OutBack
                                }
                            }
                            leftPadding: pinnedTab ? 8 : 10
                            rightPadding: pinnedTab ? 8 : 18
                            topPadding: 6
                            bottomPadding: 6
                            hoverEnabled: true
                            Accessible.name: (privateTab ? qsTranslate("OrielUI", "Karta prywatna: ") : "") + tabTitle
                            ToolTip.visible: hovered && !down && !strip.dragTabId && !tabMenu.visible
                            ToolTip.text: tabTitle + (privateTab ? qsTranslate("OrielUI", " · Prywatna") : "")
                            ToolTip.delay: 700
                            onClicked: app.act("activate", {
                                id: tabId
                            })
                            onCurrentChanged: if (current)
                                Qt.callLater(strip.ensureActiveVisible)
                            onWidthChanged: if (current)
                                Qt.callLater(strip.ensureActiveVisible)
                            onXChanged: if (current)
                                Qt.callLater(strip.ensureActiveVisible)
                            readonly property color orielTabSurface: {
                                if (beingDragged)
                                    return strip.app.theme.listSelected
                                if (current)
                                    return strip.app.theme.orielActiveTabColor
                                if (closingTab || hovered)
                                    return strip.app.theme.subtle
                                return strip.app.theme.orielTabsColor
                            }
                            readonly property color orielTabInk: beingDragged || current || closingTab || hovered ? strip.app.theme.readableOn(strip.app.theme.ink, orielTabSurface) : strip.app.theme.orielTabsInk
                            background: Item {
                                id: tabBackground
                                CasementTabShape {
                                    anchors.fill: parent
                                    joinPrevious: tabButton.joinsPrevious
                                    previousWidth: tabButton.previousTab ? tabButton.previousTab.width : 0
                                    leadingSpacing: tabRow.spacing
                                    surfaceColor: tabButton.beingDragged ? strip.app.theme.listSelected : tabButton.current ? strip.app.theme.orielActiveTabColor : strip.app.theme.subtle
                                    opacity: tabButton.current || tabButton.beingDragged || tabButton.closingTab || tabButton.hovered ? 1 : 0
                                    // Joined surfaces must fill the seam on the first frame.
                                    Behavior on opacity {
                                        enabled: strip.app.theme.motionEnabled && !tabButton.closingTab && tabButton.index === 0
                                        NumberAnimation {
                                            duration: strip.app.theme.interactionDuration
                                            easing.type: Easing.OutCubic
                                        }
                                    }
                                }
                                Rectangle {
                                    anchors.fill: parent
                                    radius: 6
                                    color: "transparent"
                                    border.width: tabButton.visualFocus ? 2 : 0
                                    border.color: strip.app.theme.accent
                                }
                            }
                            contentItem: RowLayout {
                                id: tabContent
                                transform: Translate {
                                    id: entranceOffset
                                }
                                spacing: tabButton.pinnedTab ? 2 : 5
                                Item {
                                    Layout.preferredWidth: tabButton.pinnedTab ? 14 : 16
                                    Layout.preferredHeight: Layout.preferredWidth
                                    Layout.alignment: Qt.AlignVCenter
                                    TabFavicon {
                                        id: websiteIcon
                                        anchors.fill: parent
                                        presentation: tabButton.faviconPresentation
                                    }
                                    BusyIndicator {
                                        id: tabSpinner
                                        anchors.fill: parent
                                        visible: tabButton.loadingTab && !websiteIcon.ready && strip.app.theme.motionEnabled
                                        running: visible && !tabButton.closingTab && tabButton.x + tabButton.width > tabFlick.contentX && tabButton.x < tabFlick.contentX + tabFlick.width
                                    }
                                    Icon {
                                        anchors.fill: parent
                                        tint: tabButton.orielTabInk
                                        visible: !websiteIcon.ready && !tabSpinner.visible
                                        name: tabButton.loadingTab ? "reload" : "oriel"
                                    }
                                    Rectangle {
                                        visible: !tabSpinner.visible && tabButton.privateTab
                                        width: 8
                                        height: 8
                                        radius: 4
                                        anchors.right: parent.right
                                        anchors.bottom: parent.bottom
                                        color: strip.app.theme.card
                                        Icon {
                                            anchors.centerIn: parent
                                            width: 6
                                            height: 6
                                            tint: strip.app.theme.ink
                                            name: "shield"
                                        }
                                    }
                                }
                                Text {
                                    visible: !tabButton.pinnedTab
                                    Layout.fillWidth: true
                                    Layout.minimumWidth: 0
                                    Layout.alignment: Qt.AlignVCenter
                                    text: tabButton.tabTitle || qsTranslate("OrielUI", "Nowa karta")
                                    color: {
                                        if (tabButton.beingDragged)
                                            return strip.app.theme.tabTitleDrag
                                        if (tabButton.current)
                                            return strip.app.theme.orielActiveTabTitle
                                        if (tabButton.hovered || tabButton.closingTab)
                                            return strip.app.theme.tabTitleHover
                                        return strip.app.theme.orielIdleTabTitle
                                    }
                                    font.pixelSize: 12
                                    elide: Text.ElideRight
                                    textFormat: Text.PlainText
                                }
                                IconButton {
                                    id: tabAudioButton
                                    motionTheme: strip.app.theme
                                    orielUseChromeColors: true
                                    orielIdleTint: tabButton.orielTabInk
                                    orielHoverBase: tabButton.orielTabSurface
                                    visible: tabButton.showAudio
                                    enabled: !tabButton.closingTab && !!tabButton.liveSurface
                                    glyph: tabButton.mutedTab ? "mute" : "volume"
                                    label: tabButton.mutedTab ? qsTranslate("OrielUI", "Włącz dźwięk karty") : qsTranslate("OrielUI", "Wycisz kartę")
                                    Layout.alignment: Qt.AlignVCenter
                                    implicitWidth: 18
                                    implicitHeight: 24
                                    padding: 3
                                    topPadding: 6
                                    bottomPadding: 6
                                    onClicked: strip.app.act("mute", {
                                        id: tabButton.tabId
                                    })
                                }
                                IconButton {
                                    id: tabCloseButton
                                    motionTheme: strip.app.theme
                                    orielUseChromeColors: true
                                    orielIdleTint: tabButton.orielTabInk
                                    orielHoverBase: tabButton.orielTabSurface
                                    visible: !tabButton.pinnedTab
                                    glyph: "close"
                                    label: qsTranslate("OrielUI", "Zamknij kartę")
                                    Layout.alignment: Qt.AlignVCenter
                                    implicitWidth: 22
                                    implicitHeight: 24
                                    padding: 6
                                    topPadding: 7
                                    bottomPadding: 7
                                    onClicked: app.act("close", {
                                        id: tabButton.tabId
                                    })
                                }
                            }
                            // The close button remains outside the drag hit area. Mouse clicks
                            // activate tabs; keyboard activation still uses Button.onClicked.
                            MouseArea {
                                id: dragHit
                                anchors.left: parent.left
                                anchors.top: parent.top
                                anchors.bottom: parent.bottom
                                anchors.right: parent.right
                                // Exclude the audio and close hit targets from tab activation/drag.
                                anchors.rightMargin: tabButton.showAudio ? Math.max(0, tabButton.width - tabContent.x - tabAudioButton.x) : tabButton.pinnedTab ? 0 : Math.max(0, tabButton.width - tabContent.x - tabCloseButton.x)
                                acceptedButtons: Qt.LeftButton
                                preventStealing: true
                                scrollGestureEnabled: false
                                hoverEnabled: false
                                cursorShape: tabButton.beingDragged ? Qt.ClosedHandCursor : Qt.ArrowCursor
                                property real pressCursor: 0
                                property real grabOffset: 0
                                property bool attemptedDrag: false
                                onPressed: function (mouse) {
                                    pressCursor = mapToItem(tabFlick, mouse.x, mouse.y).x;
                                    grabOffset = mapToItem(tabButton, mouse.x, mouse.y).x;
                                    attemptedDrag = false;
                                }
                                onPositionChanged: function (mouse) {
                                    if (!pressed)
                                        return;
                                    const cursor = mapToItem(tabFlick, mouse.x, mouse.y).x;
                                    if (!attemptedDrag && Math.abs(cursor - pressCursor) >= 6) {
                                        attemptedDrag = true;
                                        strip.beginDrag(tabButton.tabId, grabOffset, cursor);
                                    }
                                    if (tabButton.beingDragged)
                                        strip.moveDrag(cursor);
                                }
                                onReleased: function (mouse) {
                                    if (tabButton.beingDragged) {
                                        const dropY = mapToItem(strip, mouse.x, mouse.y).y;
                                        strip.finishDrag(dropY >= -32 && dropY <= strip.height + 32);
                                    } else if (!attemptedDrag && mouse.x >= 0 && mouse.x < width && mouse.y >= 0 && mouse.y < height)
                                        strip.app.act("activate", {
                                            id: tabButton.tabId
                                        });
                                    attemptedDrag = false;
                                }
                                onCanceled: {
                                    if (tabButton.beingDragged)
                                        strip.finishDrag(false);
                                    attemptedDrag = false;
                                }
                            }
                            TapHandler {
                                acceptedButtons: Qt.MiddleButton
                                onTapped: app.act("close", {
                                    id: tabButton.tabId
                                })
                            }
                            TapHandler {
                                acceptedButtons: Qt.RightButton
                                onTapped: tabMenu.popup()
                            }
                            OrielMenu {
                                id: tabMenu
                                app: strip.app
                                OrielMenuItem {
                                    text: tabButton.pinnedTab ? qsTranslate("OrielUI", "Odepnij kartę") : qsTranslate("OrielUI", "Przypnij kartę")
                                    onTriggered: app.act("pin", {
                                        id: tabButton.tabId
                                    })
                                }
                                OrielMenuItem {
                                    text: qsTranslate("OrielUI", "Wycisz / włącz dźwięk")
                                    onTriggered: app.act("mute", {
                                        id: tabButton.tabId
                                    })
                                }
                                OrielMenuSeparator {
                                    motionTheme: strip.app.theme
                                }
                                OrielMenuItem {
                                    text: qsTranslate("OrielUI", "Przenieś w lewo")
                                    enabled: app.tabIndex(tabButton.tabId) > 0
                                    onTriggered: app.moveTab(tabButton.tabId, -1)
                                }
                                OrielMenuItem {
                                    text: qsTranslate("OrielUI", "Przenieś w prawo")
                                    enabled: app.tabIndex(tabButton.tabId) < strip.liveTabs.length - 1
                                    onTriggered: app.moveTab(tabButton.tabId, 1)
                                }
                                OrielMenuSeparator {
                                    motionTheme: strip.app.theme
                                }
                                OrielMenuItem {
                                    text: qsTranslate("OrielUI", "Zamknij kartę")
                                    onTriggered: app.act("close", {
                                        id: tabButton.tabId
                                    })
                                }
                            }
                        }
                    }
                }
            }
            // Keep the plus immediately after the last tab when there is room,
            // and outside the scrolling viewport when the strip overflows.
            IconButton {
                id: newTabButton
                motionTheme: strip.app.theme
                orielUseChromeColors: true
                orielIdleTint: strip.app.theme.orielTabsInk
                orielHoverBase: strip.app.theme.orielTabsColor
                anchors.left: tabFlick.right
                anchors.leftMargin: 4
                anchors.verticalCenter: tabFlick.verticalCenter
                width: implicitWidth
                height: implicitHeight
                glyph: "plus"
                label: qsTranslate("OrielUI", "Nowa karta (⌘T)")
                onClicked: {
                    if (strip.app.act("new_tab", {})) {
                        strip.app.focusAddress();
                        if (strip.app.theme.motionEnabled)
                            plusSpin.restart();
                    }
                }
                NumberAnimation {
                    id: plusSpin
                    target: newTabButton.contentItem
                    property: "rotation"
                    from: 0
                    to: 90
                    duration: 185
                    easing.type: Easing.OutBack
                    onStopped: newTabButton.contentItem.rotation = 0
                }
            }
        }
    }
}
