pragma ComponentBehavior: Bound
import QtQuick
import "UiText.js" as UiText
import "SnapshotPolicy.js" as SnapshotPolicy
import "MemoryPolicy.js" as MemoryPolicy
import "NotificationPolicy.js" as NotificationPolicy
import Oriel.Appearance 1.0
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Shapes
import QtWebEngine
import Oriel.Browser 1.0
import Oriel.Privacy 1.0

ApplicationWindow {
    id: root
    // Let Qt extend the native title bar into the browser's shell. The
    // ApplicationWindow reserves its native safe area for the titlebar.
    // The compact profile picker lives in the right-hand header, away from
    // the native macOS traffic lights. The content keeps automatic padding.
    flags: Qt.platform.os === "osx" ? (Qt.Window | Qt.ExpandedClientAreaHint | Qt.NoTitleBarBackgroundHint) : Qt.Window
    // AppKit enables this only after installing the real background material.
    property bool nativeFrameGlassAvailable: false
    readonly property bool frameGlassActive: nativeFrameGlassAvailable && !immersiveFullscreenActive && visibility !== Window.FullScreen
    background: Rectangle {
        id: frameCanvas
        objectName: "orielFrameCanvas"
        opacity: root.frameGlassActive ? 0.68 : 1
        color: themeTokens.shell
        gradient: themeTokens.orielGradientVisible("frame") ? orielWindowGradient : null
        Gradient {
            id: orielWindowGradient
            orientation: Gradient.Horizontal
            GradientStop {
                position: 0
                color: themeTokens.orielFrameStops[0]
            }
            GradientStop {
                position: 0.25
                color: themeTokens.orielFrameStops[1]
            }
            GradientStop {
                position: 0.5
                color: themeTokens.orielFrameStops[2]
            }
            GradientStop {
                position: 0.75
                color: themeTokens.orielFrameStops[3]
            }
            GradientStop {
                position: 1
                color: themeTokens.orielFrameStops[4]
            }
        }
        readonly property var perimeterGeometry: {
            if (!content || !content.parent || !root.contentItem)
                return themeTokens.orielPerimeterGeometry(width, height, 0, 0, width, height, 0)
            // mapToItem alone does not establish a dependency on ancestor geometry.
            const contentX = content.x, contentY = content.y
            const parentX = content.parent.x, parentY = content.parent.y
            const windowContentX = root.contentItem.x, windowContentY = root.contentItem.y
            const headerHeight = frameHeader.height
            const origin = content.mapToItem(frameCanvas, 0, 0)
            return themeTokens.orielPerimeterGeometry(width, height, origin.x, origin.y, origin.x + content.width, origin.y + content.height, content.radius, content.lowerCornerRadius)
        }
        property int perimeterPaintMask: 0
        Loader {
            objectName: "orielPerimeterFlow"
            anchors.fill: parent
            active: themeTokens.orielFrameAnimating && !root.immersiveFullscreenActive
            sourceComponent: Component {
                Item {
                    Repeater {
                        model: 4
                        delegate: Canvas {
                            id: edgePaint
                            required property int index
                            readonly property var perimeterData: frameCanvas.perimeterGeometry
                            readonly property rect band: themeTokens.orielPerimeterBand(index, perimeterData)
                            readonly property real progress: themeTokens.orielFrameProgress
                            readonly property var perimeterTransition: themeTokens.orielFrameTransition
                            x: band.x
                            y: band.y
                            width: band.width
                            height: band.height
                            visible: width > 0 && height > 0
                            renderTarget: Canvas.Image
                            onProgressChanged: if (available && visible)
                                requestPaint()
                            onPerimeterDataChanged: if (available && visible)
                                requestPaint()
                            onPerimeterTransitionChanged: if (available && visible)
                                requestPaint()
                            onAvailableChanged: if (available && visible)
                                requestPaint()
                            onVisibleChanged: if (available && visible)
                                requestPaint()
                            onPainted: if (orielPackageSmokeLoader.active)
                                frameCanvas.perimeterPaintMask |= (1 << index)
                            onPaint: {
                                if (!perimeterTransition || width <= 0 || height <= 0)
                                    return
                                const ctx = getContext("2d")
                                if (!ctx)
                                    return
                                ctx.globalCompositeOperation = "source-over"
                                ctx.clearRect(0, 0, width, height)
                                // Paint the target in the same window-space coordinate system
                                // as the underlying native gradient, then mask only its alpha.
                                const paint = ctx.createLinearGradient(-x, 0, Math.max(1, perimeterData.width) - x, 0)
                                for (let i = 0; i < 5; ++i)
                                    paint.addColorStop(i / 4, themeTokens.colorHex(perimeterTransition.to.stops[i]))
                                ctx.fillStyle = paint
                                ctx.fillRect(0, 0, width, height)
                                const vertical = index === 0 || index === 2
                                const mask = ctx.createLinearGradient(0, 0, vertical ? 0 : width, vertical ? height : 0)
                                for (const stop of themeTokens.orielPerimeterMaskStops(index, perimeterData, progress))
                                    mask.addColorStop(stop.position, "rgba(0,0,0," + stop.alpha + ")")
                                ctx.globalCompositeOperation = "destination-in"
                                ctx.fillStyle = mask
                                ctx.fillRect(0, 0, width, height)
                                ctx.globalCompositeOperation = "source-over"
                            }
                        }
                    }
                }
            }
        }
    }
    Loader {
        id: orielPackageSmokeLoader
        active: Qt.application.arguments.indexOf("--oriel-package-smoke-test") >= 0 && browserBackend.ready
        // Keep test layouts participating in Qt's polish cycle. An invisible
        // ancestor defers section geometry after the smoke driver navigates.
        opacity: 0
        enabled: false
        property bool selected: false
        function selectDriver() {
            if (!active || selected)
                return
            selected = true
            const performance = Qt.application.arguments.indexOf("--oriel-performance-check") >= 0
            setSource(Qt.resolvedUrl(performance ? "PerformanceSmoke.qml" : "PackageSmoke.qml"), {
                app: root
            })
        }
        onActiveChanged: selectDriver()
        Component.onCompleted: selectDriver()
    }
    header: Item {
        id: frameHeader
        readonly property bool showProfile: !root.immersiveFullscreenActive && !root.focusActive
        // Qt 6.9+ includes the larger of the header and the native safe area
        // in automatic content padding. Do not manually add the inset twice.
        height: showProfile ? Math.max(root.SafeArea.margins.top, Math.round(25 * root.uiScale + 4)) : 0
        visible: showProfile

        // The expanded client area is regular Qt Quick content. Hand a drag
        // in its empty titlebar region back to the native window manager.
        // Keep the traffic lights, profile button, and native resize edges free.
        Item {
            id: frameDragArea
            objectName: "orielFrameDragArea"
            anchors.left: parent.left
            anchors.leftMargin: Math.max(100, root.SafeArea.margins.left + 8)
            anchors.right: frameProfileButton.left
            anchors.rightMargin: 4
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            enabled: Qt.platform.os === "osx" && frameHeader.showProfile && (root.visibility === Window.Windowed || root.visibility === Window.Maximized)
            DragHandler {
                id: frameWindowDrag
                target: null
                acceptedButtons: Qt.LeftButton
                onActiveChanged: {
                    if (frameWindowDrag.active && frameDragArea.enabled)
                        root.startSystemMove()
                }
            }
        }
        Button {
            id: frameProfileButton
            objectName: "orielFrameProfile"
            anchors.right: parent.right
            anchors.rightMargin: Math.max(12, root.SafeArea.margins.right + 8)
            anchors.verticalCenter: parent.verticalCenter
            anchors.verticalCenterOffset: Math.min(5, content.anchors.topMargin / 2)
            height: Math.min(parent.height - 2, Math.round(23 * root.uiScale))
            width: Math.min(Math.max(72, implicitWidth), Math.max(72, parent.width - 140))
            leftPadding: 7 * root.uiScale
            rightPadding: 7 * root.uiScale
            topPadding: 2
            bottomPadding: 2
            flat: true
            hoverEnabled: true
            enabled: browserBackend.ready
            Accessible.name: qsTranslate("OrielUI", "Profil: ") + root.profileName()
            ToolTip.visible: hovered && !down && !profileMenu.visible
            ToolTip.text: root.profileName()
            ToolTip.delay: 650
            readonly property var frameRegionStyle: {
                if (!themeTokens.orielGradientVisible("frame"))
                    return null
                const canvasWidth = Math.max(1, frameCanvas.width)
                const left = frameHeader.parent.mapToItem(frameCanvas, frameHeader.x + x, 0).x
                const right = frameHeader.parent.mapToItem(frameCanvas, frameHeader.x + x + width, 0).x
                return themeTokens.orielFrameRegionStyle(left / canvasWidth, right / canvasWidth)
            }
            readonly property bool frameInteracting: down || profileMenu.visible || hovered || visualFocus
            readonly property color surfaceColor: {
                const pressed = down || profileMenu.visible
                if (frameRegionStyle) {
                    if (!frameInteracting)
                        return frameRegionStyle.base
                    return themeTokens.mixColor(frameRegionStyle.base, frameRegionStyle.ink, pressed ? 0.18 : 0.10)
                }
                if (pressed)
                    return themeTokens.sidebarPressed
                return hovered ? themeTokens.sidebarHover : themeTokens.shell
            }
            readonly property color labelColor: frameRegionStyle && !frameInteracting ? frameRegionStyle.ink : themeTokens.readableOn(frameRegionStyle ? frameRegionStyle.ink : themeTokens.sidebarText, surfaceColor)
            onClicked: profileMenu.popup(frameProfileButton, frameProfileButton.width - profileMenu.width, frameProfileButton.height + 4)
            onVisibleChanged: if (!visible && profileMenu.visible)
                profileMenu.close()
            background: Item {
                Rectangle {
                    anchors.fill: parent
                    radius: height / 2
                    color: frameProfileButton.frameRegionStyle ? frameProfileButton.frameRegionStyle.base : themeTokens.shell
                    visible: !!frameProfileButton.frameRegionStyle && frameProfileButton.frameRegionStyle.backing
                }
                Rectangle {
                    anchors.fill: parent
                    radius: height / 2
                    color: frameProfileButton.frameRegionStyle ? themeTokens.mixColor(frameProfileButton.frameRegionStyle.base, frameProfileButton.frameRegionStyle.ink, frameProfileButton.down || profileMenu.visible ? 0.18 : 0.10) : frameProfileButton.down || profileMenu.visible ? themeTokens.sidebarPressed : themeTokens.sidebarHover
                    opacity: frameProfileButton.frameInteracting ? 1 : 0
                    Behavior on opacity {
                        enabled: themeTokens.motionEnabled
                        NumberAnimation {
                            duration: themeTokens.interactionDuration
                            easing.type: Easing.OutCubic
                        }
                    }
                }
                Rectangle {
                    anchors.fill: parent
                    radius: height / 2
                    color: "transparent"
                    border.width: frameProfileButton.visualFocus ? 2 : 0
                    border.color: frameProfileButton.labelColor
                }
            }
            contentItem: RowLayout {
                spacing: 5 * root.uiScale
                ProfileAvatar {
                    app: root
                    profileId: root.state.active_profile || ""
                    profileName: root.profileName()
                    Layout.preferredWidth: Math.round(17 * root.uiScale)
                    Layout.preferredHeight: Layout.preferredWidth
                    Layout.alignment: Qt.AlignVCenter
                }
                Text {
                    text: root.profileName()
                    color: frameProfileButton.labelColor
                    font.pixelSize: Math.round(11 * root.uiScale)
                    font.weight: Font.DemiBold
                    textFormat: Text.PlainText
                    Layout.fillWidth: true
                    Layout.minimumWidth: 0
                    Layout.maximumWidth: 118 * root.uiScale
                    elide: Text.ElideRight
                    Layout.alignment: Qt.AlignVCenter
                }
                Icon {
                    name: "down"
                    tint: frameProfileButton.labelColor
                    Layout.preferredWidth: 10 * root.uiScale
                    Layout.preferredHeight: Layout.preferredWidth
                    Layout.alignment: Qt.AlignVCenter
                    rotation: profileMenu.visible ? 180 : 0
                    Behavior on rotation {
                        enabled: themeTokens.motionEnabled
                        NumberAnimation {
                            duration: themeTokens.interactionDuration
                            easing.type: Easing.OutCubic
                        }
                    }
                }
            }
            OrielMenu {
                id: profileMenu
                app: root
                parent: frameProfileButton
                Instantiator {
                    model: root.state.profiles || []
                    delegate: OrielMenuItem {
                        required property var modelData
                        text: modelData.name
                        checkable: true
                        checked: modelData.id === root.state.active_profile
                        onTriggered: root.act("profile_select", {
                            id: modelData.id
                        })
                    }
                    onObjectAdded: function (index, object) {
                        profileMenu.insertItem(index, object)
                    }
                    onObjectRemoved: function (index, object) {
                        profileMenu.removeItem(object)
                    }
                }
                OrielMenuSeparator {
                    motionTheme: root.theme
                }
                OrielMenuItem {
                    text: qsTranslate("OrielUI", "Nowy profil…")
                    onTriggered: root.dialogs.createProfile()
                }
                OrielMenuItem {
                    text: qsTranslate("OrielUI", "Nowa karta prywatna")
                    onTriggered: {
                        root.actWithSound("new_tab", {
                            private: true
                        })
                        root.focusAddress()
                    }
                }
            }
        }
    }
    visibility: Window.Maximized
    width: 1384
    height: 798
    minimumWidth: 760
    minimumHeight: 540
    color: frameGlassActive ? "transparent" : themeTokens.shell
    title: activeTab.title && !isHome(activeTab.url) ? UiText.tabTitle(activeTab) + " — Oriel Browser" : "Oriel Browser"
    font.pixelSize: 13
    palette.window: themeTokens.card
    palette.windowText: themeTokens.ink
    palette.base: themeTokens.toolbar
    palette.text: themeTokens.ink
    palette.button: themeTokens.address
    palette.buttonText: themeTokens.ink
    // Keep all style roles coherent even when macOS is in dark appearance.
    palette.highlight: themeTokens.selectionFill
    palette.highlightedText: themeTokens.selectionText
    palette.accent: themeTokens.accent
    palette.light: themeTokens.toolbar
    palette.midlight: themeTokens.listHover
    palette.mid: themeTokens.listPressed
    palette.dark: themeTokens.muted
    palette.shadow: themeTokens.darkMode ? "#666666" : "#869385"
    palette.alternateBase: themeTokens.paper
    palette.placeholderText: themeTokens.muted
    palette.toolTipBase: themeTokens.card
    palette.toolTipText: themeTokens.ink
    palette.brightText: themeTokens.selectionText
    palette.disabled.buttonText: themeTokens.disabled
    palette.disabled.text: themeTokens.disabled
    palette.disabled.windowText: themeTokens.disabled

    BrowserPreferences {
        id: preferences
    }
    readonly property real uiScale: Math.max(0.8, Math.min(1.5, preferences.interfaceScale))
    property alias autoFillEnabled: preferences.autoFillEnabled
    property alias offerPasswordsEnabled: preferences.offerPasswordsEnabled
    property alias uiSoundsEnabled: preferences.uiSoundsEnabled
    property alias immersiveWebFullscreen: preferences.immersiveWebFullscreen
    property alias colorTheme: preferences.colorTheme
    property alias homeWallpaper: preferences.homeWallpaper
    property alias blockAds: preferences.blockAds
    property alias blockTrackers: preferences.blockTrackers
    property alias limitFingerprint: preferences.limitFingerprint
    property alias smartSleep: preferences.smartSleep
    property alias deepSleep: preferences.deepSleep
    property alias adaptiveMemory: preferences.adaptiveMemory
    property alias siteMediaSaver: preferences.siteMediaSaver
    // Updated by the native memory-pressure observer. No polling of OS memory.
    property int memoryPressureLevel: 0
    readonly property int effectiveMemoryPressure: adaptiveMemory ? memoryPressureLevel : 0
    readonly property var deepSleepCandidates: Object.values(tabViews).filter(function (surface) {
        return surface && surface.mayDeepSleep
    })
    Timer {
        interval: root.effectiveMemoryPressure === 2 ? 1500 : root.effectiveMemoryPressure === 1 ? 5000 : 30000
        repeat: true
        running: root.deepSleep && root.smartSleep && !root.shutdownComplete && root.deepSleepCandidates.length > 0
        onTriggered: {
            // Release at most one renderer per tick; avoid a burst of teardown work.
            const surface = MemoryPolicy.choose(root.deepSleepCandidates, Date.now(), root.effectiveMemoryPressure)
            if (surface)
                surface.discardForMemory()
        }
    }
    property alias frameColorOverride: preferences.frameColorOverride
    property alias orielColorPreset: preferences.orielColorPreset
    property alias orielGradientLocation: preferences.orielGradientLocation
    property alias orielGradientStrength: preferences.orielGradientStrength
    property alias orielGradientAreas: preferences.orielGradientAreas
    property alias orielStudioColors: preferences.orielStudioColors
    property string orielStudioPreview: ""
    function orielStudioIndex(target) {
        return /^studio[0-3]$/.test(target) ? Number(target.slice(-1)) : -1
    }
    function orielSetStudioColor(index, value, preview) {
        if (index < 0 || index > 3 || !/^#[0-9a-fA-F]{6}$/.test(value))
            return
        const colors = themeTokens.orielReadStudioColors(orielStudioColors)
        const previous = colors[0]
        colors[index] = value.toUpperCase()
        const serialized = JSON.stringify(colors)
        if (preview) {
            orielStudioPreview = serialized
            return
        }
        orielStudioColors = serialized
        orielStudioPreview = ""
        if (index === 0 && orielColorPreset === "casement-studio" && frameColorOverride.toUpperCase() === previous)
            frameColorOverride = colors[0]
    }
    function orielSetGradientArea(location, enabled, strength) {
        if (themeTokens.orielGradientLocations.indexOf(location) === -1)
            return
        const areas = themeTokens.orielReadGradientAreas(orielGradientAreas, orielGradientLocation, orielGradientStrength)
        const entry = areas[location]
        if (typeof enabled === "boolean")
            entry.enabled = enabled
        if (typeof strength === "number")
            entry.strength = themeTokens.orielNormalizeStrength(strength, entry.strength)
        const serialized = JSON.stringify(areas)
        if (serialized !== orielGradientAreas)
            orielGradientAreas = serialized
    }
    function orielDisableGradients() {
        const areas = themeTokens.orielReadGradientAreas(orielGradientAreas, orielGradientLocation, orielGradientStrength)
        for (const key of themeTokens.orielGradientLocations)
            areas[key].enabled = false
        orielGradientAreas = JSON.stringify(areas)
    }
    property alias orielTabsOverride: preferences.orielTabsOverride
    property alias orielActiveTabOverride: preferences.orielActiveTabOverride
    property alias orielToolbarOverride: preferences.orielToolbarOverride
    property alias orielAddressOverride: preferences.orielAddressOverride
    property alias orielHomeOverride: preferences.orielHomeOverride
    property alias orielAccentOverride: preferences.orielAccentOverride
    property alias orielTabTextOverride: preferences.orielTabTextOverride
    property alias orielShadeOverride: preferences.orielShadeOverride
    property alias orielShadeEnabled: preferences.orielShadeEnabled
    property alias orielShadeOpacity: preferences.orielShadeOpacity
    function orielMigrateIndependentColors() {
        if (preferences.orielIndependentColorsMigrated)
            return
        const old = themeTokens.orielLegacyColors(frameColorOverride, orielColorPreset)
        orielAccentOverride = old.accent
        orielTabTextOverride = old.tabText
        orielShadeOverride = old.shade
        orielShadeOpacity = old.opacity
        preferences.orielIndependentColorsMigrated = true
    }
    property string orielPreviewTarget: ""
    property string orielPreviewColor: ""
    function orielClearChromePreview() {
        orielPreviewTarget = ""
        orielPreviewColor = ""
    }
    function orielChromeOverride(target) {
        const index = orielStudioIndex(target)
        if (index >= 0)
            return themeTokens.orielReadStudioColors(orielStudioColors)[index]
        switch (target) {
        case "tabs":
            return orielTabsOverride
        case "active":
            return orielActiveTabOverride
        case "toolbar":
            return orielToolbarOverride
        case "address":
            return orielAddressOverride
        case "home":
            return orielHomeOverride
        case "accent":
            return orielAccentOverride
        case "tabText":
            return orielTabTextOverride
        case "shade":
            return orielShadeOverride
        default:
            return frameColorOverride
        }
    }
    function orielSetChromeOverride(target, value) {
        if (value !== "" && !/^#[0-9a-fA-F]{6}$/.test(value))
            return
        orielClearChromePreview()
        const studioIndex = orielStudioIndex(target)
        if (studioIndex >= 0) {
            orielSetStudioColor(studioIndex, value || themeTokens.orielStudioDefaults[studioIndex], false)
            return
        }
        switch (target) {
        case "tabs":
            orielTabsOverride = value
            break
        case "active":
            orielActiveTabOverride = value
            break
        case "toolbar":
            orielToolbarOverride = value
            break
        case "address":
            orielAddressOverride = value
            break
        case "home":
            orielHomeOverride = value
            break
        case "accent":
            orielAccentOverride = value
            break
        case "tabText":
            orielTabTextOverride = value
            break
        case "shade":
            orielShadeOverride = value
            break
        default:
            frameColorPreview = ""
            frameColorOverride = value
            break
        }
    }
    function orielEffectiveOverride(target) {
        return orielPreviewTarget === target && orielPreviewColor ? orielPreviewColor : orielChromeOverride(target)
    }
    // Recover a real wallpaper for users who installed the first gradient collection.
    function orielMigrateWallpaper() {
        if (themeTokens.orielPresetFor(homeWallpaper))
            homeWallpaper = String(appearanceAsset(state.active_profile, "wallpaper")) ? "custom" : "follow"
    }
    property string frameColorPreview: ""
    readonly property string appearanceRoot: browserBackend.storageRoot
    function appearanceAsset(profile, kind) {
        return AppearanceImages.asset(appearanceRoot, profile || "", kind, AppearanceImages.revision)
    }
    readonly property bool nightWallpaper: homeWallpaper === "night" || (homeWallpaper === "follow" && themeTokens.darkMode)
    property bool focusMode: false
    readonly property bool focusActive: focusMode && state.route === "browser" && !pageFullscreen
    function updateShield() {
        PrivacyShield.configure(blockAds, blockTrackers)
    }
    onBlockAdsChanged: updateShield()
    onBlockTrackersChanged: updateShield()
    function toggleReaderMode() {
        if (activeSurface && state.route === "browser" && !pageFullscreen)
            activeSurface.toggleReader()
    }
    function toggleFocusMode() {
        if (pageFullscreen || state.route !== "browser")
            return
        focusMode = !focusMode
        if (focusMode) {
            findVisible = false
            focusPage()
        }
    }
    onStateChanged: {
        if (state.route !== "browser")
            focusMode = false
        syncNotificationContext()
    }
    property bool startupKeychainAttempted: false
    function setUiScale(value) {
        preferences.interfaceScale = Math.max(0.8, Math.min(1.5, value))
    }
    function rememberedProfileIds() {
        try {
            var ids = JSON.parse(preferences.keychainProfiles)
            return Array.isArray(ids) ? ids : []
        } catch (_) {
            return []
        }
    }
    function remembersProfile(id) {
        return rememberedProfileIds().indexOf(id) >= 0
    }
    function setRememberedProfile(id, enabled) {
        var ids = rememberedProfileIds().filter(function (value) {
            return value !== id
        })
        if (enabled)
            ids.push(id)
        preferences.keychainProfiles = JSON.stringify(ids)
    }
    function tryStartupKeychain() {
        if (startupKeychainAttempted || !state.active_profile)
            return
        startupKeychainAttempted = true
        if (Qt.platform.os === "osx" && remembersProfile(state.active_profile))
            vaultCall("unlock_keychain", {}, function (result) {
                if (!result.ok)
                    toast(qsTranslate("OrielUI", "Pęk kluczy nie odblokował sejfu. Możesz użyć hasła głównego."))
            })
        else
            // Existing locked vaults still need an initial native status. An
            // unlock_keychain request publishes that same status on its own.
            vaultCall("status", {}, function (result) {
                if (!result.ok)
                    toast(qsTranslate("OrielUI", "Nie udało się sprawdzić sejfu."))
            })
    }
    onVaultStatusChanged: {
        if (vaultStatus.unlocked && activeSurface)
            Qt.callLater(function () {
                if (root.activeSurface)
                    root.activeSurface.tryAutoFill()
            })
    }
    onAutoFillEnabledChanged: if (autoFillEnabled && activeSurface)
        activeSurface.tryAutoFill()
    property alias theme: themeTokens
    property alias tabModel: tabList
    property alias dialogs: browserDialogs
    property alias downloads: downloadManager
    property alias notifications: notificationStore
    readonly property bool passwordNotificationsEnabled: true
    property alias translation: translator
    property var state: ({
            tabs: [],
            panes: [],
            profiles: [],
            spaces: [],
            bookmarks: [],
            history: [],
            settings: {},
            route: "browser",
            mode: "single",
            split_ratio: 0.5
        })
    property var tabViews: ({})
    property int extensionTabSequence: 0
    property var extensionProfile: null
    // Browser-owned opener bindings. Restored or ordinary tabs never inherit
    // script-close authority, even when Chromium permits window.close().
    property var scriptWindows: ({})
    // At most four page surfaces are presented; resize only those surfaces.
    property var presentedPaneIds: []
    property int tabBarActiveIndex: -1
    // Page fullscreen is separate from the native window's fullscreen state.
    // The owner is a tab, not the current active view (which can change).
    property string fullscreenTabId: ""
    readonly property bool pageFullscreen: fullscreenTabId !== ""
    property bool fullscreenHidesChrome: false
    readonly property bool immersiveFullscreenActive: pageFullscreen && fullscreenHidesChrome
    property string pipTabId: ""
    property var pipSurface: null
    property rect pipCell: Qt.rect(0, 0, 0, 0)
    property int pipRequest: 0
    property bool pipPending: false
    property string pipPendingTabId: ""
    property bool pipPaused: true
    property int beforePageFullscreen: Window.Windowed
    property bool fullscreenWindowReached: false
    property string fullscreenHint: ""
    property var profiles: ({})
    property string lastApplied: ""
    property bool applying: false
    property bool snapshotPending: false
    property bool quitConfirmed: false
    property bool shutdownComplete: false
    property bool findVisible: false
    property real dragRatio: -1
    property string toastText: ""
    property var notificationScope: ({
            profile: "",
            tab: "",
            container: "",
            privateMode: false
        })
    property string notificationHistoryKey: ""
    readonly property string notificationErrorText: UiText.error(browserBackend.errorMessage || "")
    onNotificationErrorTextChanged: if (notificationStore)
        notificationStore.observeSource(notificationErrorText, "error", notificationHistoryKey)
    onNotificationHistoryKeyChanged: {
        toastText = ""
        if (toastTimer)
            toastTimer.stop()
    }
    property int vaultSequence: 0
    property var vaultRequests: ({})
    readonly property var vaultStatus: {
        try {
            return JSON.parse(browserBackend.vaultStatusJson || "{}")
        } catch (_) {
            return ({
                    unlocked: false,
                    exists: false,
                    busy: false
                })
        }
    }
    readonly property bool sidebarCollapsedByChoice: !!state.settings.sidebar_collapsed
    readonly property var activeTab: activeSurface ? activeSurface.tabState : ({})
    readonly property var activeSurface: tabViews[state.active_id] || null
    readonly property var activeWebView: activeSurface && !activeSurface.homeShown && !activeSurface.inPictureInPicture && !activeSurface.readerActive ? activeSurface.webView : null

    Theme {
        id: themeTokens
        darkMode: root.colorTheme === "dark" || (root.colorTheme === "system" && Qt.styleHints.colorScheme === Qt.Dark)
        motionEnabled: !root.state.settings.reduce_motion
        customShellColor: root.frameColorPreview || root.frameColorOverride
        orielPresetKey: root.orielColorPreset
        orielStudioColors: root.orielStudioPreview || root.orielStudioColors
        orielGradientInteractive: !!root.frameColorPreview || !!root.orielPreviewColor || !!root.orielStudioPreview
        orielGradientLocation: root.orielGradientLocation
        orielGradientStrength: root.orielGradientStrength
        orielGradientAreas: root.orielGradientAreas
        orielTabsOverride: root.orielEffectiveOverride("tabs")
        orielActiveTabOverride: root.orielEffectiveOverride("active")
        orielToolbarOverride: root.orielEffectiveOverride("toolbar")
        orielAddressOverride: root.orielEffectiveOverride("address")
        orielHomeOverride: root.orielEffectiveOverride("home")
        orielAccentOverride: root.orielEffectiveOverride("accent")
        orielTabTextOverride: root.orielEffectiveOverride("tabText")
        orielShadeOverride: root.orielEffectiveOverride("shade")
        orielShadeEnabled: root.orielShadeEnabled
        orielShadeOpacity: root.orielShadeOpacity
    }
    ListModel {
        id: tabList
    }
    BrowserBackend {
        id: browserBackend
        onStateJsonChanged: root.applyPublication()
        onReadyChanged: if (ready) {
            root.applySnapshot(stateJson)
            root.orielMigrateWallpaper()
            root.layoutPanes()
            root.tryStartupKeychain()
        }
        onVaultResult: function (requestId, result) {
            root.vaultResponse(requestId, result)
        }
    }
    Component.onCompleted: {
        syncNotificationContext()
        notificationStore.observeSource(notificationErrorText, "error", notificationHistoryKey)
        root.orielMigrateIndependentColors()
        root.updateShield()
        browserBackend.initialize()
    }

    // Native macOS sleep/session-lock notifications also call this function.
    // Inactive windows do not imply a lock: native file dialogs can deactivate them.
    function lockSensitiveState() {
        if (!browserBackend.ready)
            return
        browserBackend.lockSensitiveData()
        if (pipSurface || pipPending)
            closePictureInPicture(false)
        if (translator.busy)
            translator.cancel()
    }
    Connections {
        target: Application
        function onStateChanged() {
            if (Application.state === Qt.ApplicationSuspended)
                root.lockSensitiveState()
        }
    }

    function playUiSound() {
        if (uiSoundsEnabled && !orielPackageSmokeLoader.active)
            browserBackend.playUiSound()
    }
    function actWithSound(action, payload) {
        const revision = state.revision
        const result = act(action, payload)
        if (result && state.revision !== revision)
            playUiSound()
        return result
    }
    function act(action, payload) {
        if (!browserBackend.ready)
            return null
        try {
            var raw = browserBackend.dispatch(action, JSON.stringify(payload || {}))
            // The synchronous Qt property signal may already have applied this snapshot.
            if (!applying && raw === lastApplied)
                return state
            var result = JSON.parse(raw)
            if (result.ok === false || result.error) {
                toast(UiText.error(result.error) || qsTranslate("OrielUI", "Nie udało się wykonać polecenia."))
                return null
            }
            // A signal handler can dispatch another command before this one returns.
            if (raw === browserBackend.stateJson)
                applySnapshot(raw, result)
            return result
        } catch (error) {
            toast(qsTranslate("OrielUI", "Nie udało się wykonać polecenia: ") + error)
            return null
        }
    }
    function updatePage(payload) {
        if (!browserBackend.ready)
            return
        try {
            var failure = browserBackend.updatePage(JSON.stringify(payload))
            if (failure)
                toast(UiText.error(JSON.parse(failure).error) || qsTranslate("OrielUI", "Nie udało się wykonać polecenia."))
        } catch (error) {
            toast(qsTranslate("OrielUI", "Nie udało się wykonać polecenia: ") + error)
        }
    }
    function applyPublication() {
        if (applying || snapshotPending) {
            requestSnapshot()
            return
        }
        var patch = browserBackend.latestPageUpdate()
        if (patch)
            applyPageUpdate(patch)
        else
            applySnapshot(browserBackend.stateJson)
    }
    function requestSnapshot() {
        if (snapshotPending)
            return
        snapshotPending = true
        if (!applying)
            Qt.callLater(root.resyncSnapshot)
    }
    function resyncSnapshot() {
        if (applying || !snapshotPending)
            return
        snapshotPending = false
        applySnapshot(browserBackend.stateJson, null, true)
    }
    function finishApplying() {
        applying = false
        if (snapshotPending)
            Qt.callLater(root.resyncSnapshot)
    }
    function applyPageUpdate(raw) {
        if (applying || snapshotPending) {
            requestSnapshot()
            return
        }
        applying = true
        try {
            var patch = JSON.parse(raw)
            if (!patch || !Number.isSafeInteger(patch.baseRevision) || patch.baseRevision < 0 || !Number.isSafeInteger(patch.revision) || patch.baseRevision !== state.revision || patch.revision !== patch.baseRevision + 1 || !patch.activeProfile || patch.activeProfile !== state.active_profile) {
                requestSnapshot()
                return
            }
            lastApplied = ""
            if ("tab" in patch && !applyTabMetadata(patch.tab)) {
                requestSnapshot()
                return
            }
            state.revision = patch.revision
        } catch (_) {
            requestSnapshot()
        } finally {
            finishApplying()
        }
    }
    function applyTabMetadata(update) {
        if (!update || typeof update.id !== "string" || !update.id || typeof update.title !== "string" || typeof update.url !== "string" || typeof update.loading !== "boolean")
            return false
        var record = state.tabs.find(function (tab) {
            return tab.id === update.id
        })
        var surface = tabViews[update.id]
        if (!record || record.profile_id !== state.active_profile || !surface)
            return false
        var rowIndex = -1
        if (record.space_id === state.active_space) {
            for (var i = 0; i < tabList.count; ++i) {
                var row = tabList.get(i)
                if (row.tabId === update.id && !row.closingTab) {
                    rowIndex = i
                    break
                }
            }
            if (rowIndex < 0)
                return false
        }
        const extensionHost = profiles[surface.profileScope]
        const extensionChanges = extensionHost && extensionHost.extensionEvents ? extensionHost.changedFields(record, update) : null
        record.title = update.title
        record.url = update.url
        record.loading = update.loading
        surface.tabState = Object.assign({}, record)
        if (extensionChanges)
            extensionHost.extensions.tabUpdated(surface.extensionTabId, extensionChanges)
        if (rowIndex >= 0) {
            var current = tabList.get(rowIndex)
            var title = UiText.tabTitle(record)
            if (current.tabTitle !== title)
                tabList.setProperty(rowIndex, "tabTitle", title)
            if (current.tabUrl !== record.url)
                tabList.setProperty(rowIndex, "tabUrl", record.url)
            if (current.loadingTab !== record.loading)
                tabList.setProperty(rowIndex, "loadingTab", record.loading)
        }
        return true
    }
    function applySnapshot(raw, parsed, force) {
        if (!raw || (!force && raw === lastApplied))
            return
        if (applying) {
            requestSnapshot()
            return
        }
        applying = true
        try {
            var next = parsed || JSON.parse(raw)
            if (!next.tabs || !next.settings)
                return
            lastApplied = raw
            var previous = state
            if (pageFullscreen && ((immersiveFullscreenActive && (next.route !== "browser" || next.active_id !== fullscreenTabId)) || next.active_profile !== previous.active_profile || next.active_space !== previous.active_space || !next.tabs.some(function (tab) {
                    return tab.id === fullscreenTabId
                })))
                cancelPageFullscreen(true)
            if (pipSurface && (next.active_profile !== previous.active_profile || next.active_space !== previous.active_space || !next.tabs.some(function (tab) {
                    return tab.id === pipTabId && tab.navigation_seq === pipSurface.tabState.navigation_seq
                })))
                closePictureInPicture(false)
            if (pipPending && (next.active_profile !== previous.active_profile || next.active_space !== previous.active_space || next.active_id !== pipPendingTabId || next.route !== "browser"))
                invalidatePipRequest()
            var registry = tabViews
            var registryChanged = false
            var ids = Object.create(null)
            next.tabs.forEach(function (tab) {
                ids[tab.id] = true
            })
            Object.keys(registry).forEach(function (id) {
                var surface = registry[id]
                if (surface.tabState.profile_id === next.active_profile && !ids[id]) {
                    const host = profiles[surface.profileScope]
                    if (host && host.extensionEvents)
                        host.extensions.tabRemoved(surface.extensionTabId)
                    delete scriptWindows[id]
                    surface.destroy()
                    delete registry[id]
                    registryChanged = true
                }
            })
            // Reuse unchanged menu models rather than recreate their delegates on page events.
            if (SnapshotPolicy.sameFlatList(previous.profiles, next.profiles))
                next.profiles = previous.profiles
            if (SnapshotPolicy.sameFlatList(previous.spaces, next.spaces))
                next.spaces = previous.spaces
            state = next
            next.tabs.forEach(function (tab) {
                if (scriptWindows[tab.id] && !windowContextMatches(tab, scriptWindows[tab.id]))
                    delete scriptWindows[tab.id]
                var surface = registry[tab.id]
                if (surface) {
                    if (!SnapshotPolicy.sameFlatRecord(surface.tabState, tab)) {
                        const host = profiles[surface.profileScope]
                        const changes = host && host.extensionEvents ? host.changedFields(surface.tabState, tab) : null
                        surface.tabState = tab
                        if (changes)
                            host.extensions.tabUpdated(surface.extensionTabId, changes)
                    }
                } else {
                    registry[tab.id] = surfaceComponent.createObject(paneHost, {
                        app: root,
                        tabId: tab.id,
                        tabState: tab,
                        extensionTabId: ++extensionTabSequence,
                        profileScope: profileKey(tab)
                    })
                    registryChanged = true
                    const host = profiles[registry[tab.id].profileScope]
                    if (host && host.extensionEvents)
                        host.extensions.tabCreated(registry[tab.id].extensionTabId)
                }
            })
            if (registryChanged)
                tabViews = Object.assign({}, registry)
            if (force || registryChanged || SnapshotPolicy.tabStripPresentationChanged(previous, next))
                syncTabList(previous)
            if (previous.active_profile !== next.active_profile || previous.settings.download_directory !== next.settings.download_directory) {
                Object.keys(profiles).forEach(function (key) {
                    var p = profiles[key]
                    if (p && key.indexOf(next.active_profile + ":") === 0)
                        p.downloadPath = next.settings.download_directory || ""
                })
            }
            if (registryChanged || SnapshotPolicy.paneLayoutChanged(previous, next))
                layoutPanes()
            if (activeTab.id && (previous.active_id !== next.active_id || previous.active_profile !== next.active_profile || !extensionProfile)) {
                const key = profileKey(activeTab)
                if (!extensionProfile || extensionProfile.orielProfileKey !== key)
                    extensionProfile = profileHandleFor(activeTab)
                if (previous.active_id !== next.active_id && extensionProfile.extensionEvents)
                    extensionProfile.extensions.tabActivated(activeSurface.extensionTabId)
            }
            if (registryChanged)
                Qt.callLater(cleanPrivateProfiles)
        } catch (error) {
            toast(qsTranslate("OrielUI", "Błąd aktualizacji interfejsu: ") + error)
        } finally {
            finishApplying()
        }
    }
    // The closing row is presentation-only: Rust and the page surface are
    // already updated. Keep it just long enough for the strip's exit animation.
    function syncTabList(previous) {
        var tabs = visibleTabs()
        var wanted = Object.create(null)
        var existingIds = Object.create(null)
        tabs.forEach(function (t) {
            wanted[t.id] = true
        })
        var allTabs = state.tabs || []
        allTabs.forEach(function (t) {
            existingIds[t.id] = true
        })
        var animate = !!previous && previous.active_profile === state.active_profile && previous.active_space === state.active_space && themeTokens.motionEnabled
        for (var i = tabList.count - 1; i >= 0; --i) {
            var row = tabList.get(i)
            if (wanted[row.tabId]) {
                if (row.closingTab)
                    tabList.remove(i)
                continue
            }
            if (animate && !existingIds[row.tabId]) {
                if (!row.closingTab)
                    tabList.setProperty(i, "closingTab", true)
            } else
                tabList.remove(i)
        }
        var target = 0, activeIndex = -1
        for (var k = 0; k < tabs.length; ++k) {
            var candidate = target < tabList.count ? tabList.get(target) : null
            while (candidate && candidate.closingTab) {
                ++target
                candidate = target < tabList.count ? tabList.get(target) : null
            }
            var t = tabs[k]
            var found = -1
            if (candidate && candidate.tabId === t.id)
                found = target
            else
                for (var j = target + 1; j < tabList.count; ++j)
                    if (tabList.get(j).tabId === t.id) {
                        found = j
                        break
                    }
            var nextRow = {
                tabId: t.id,
                tabTitle: UiText.tabTitle(t),
                tabUrl: t.url || "",
                pinnedTab: !!t.pinned,
                privateTab: !!t.private,
                loadingTab: !!t.loading,
                closingTab: false
            }
            if (found < 0)
                tabList.insert(target, nextRow)
            else {
                if (found !== target) {
                    tabList.move(found, target, 1)
                    candidate = tabList.get(target)
                }
                var current = candidate
                Object.keys(nextRow).forEach(function (key) {
                    if (current[key] !== nextRow[key])
                        tabList.setProperty(target, key, nextRow[key])
                })
            }
            if (t.id === state.active_id)
                activeIndex = target;
            ++target
        }
        tabBarActiveIndex = activeIndex
    }
    function finishClosingTab(id) {
        for (var i = tabList.count - 1; i >= 0; --i) {
            var row = tabList.get(i)
            if (row.tabId === id && row.closingTab) {
                tabList.remove(i)
                if (tabBarActiveIndex > i)
                    --tabBarActiveIndex
                return
            }
        }
    }
    readonly property var visibleTabSnapshot: (state.tabs || []).filter(function (t) {
        return t.profile_id === state.active_profile && t.space_id === state.active_space
    })
    function visibleTabs() {
        return visibleTabSnapshot
    }
    function tabIndex(id) {
        return visibleTabs().findIndex(function (t) {
            return t.id === id
        })
    }
    function moveTab(id, direction) {
        var visible = visibleTabs().map(function (t) {
            return t.id
        })
        var index = visible.indexOf(id), target = index + direction
        if (index < 0 || target < 0 || target >= visible.length)
            return
        var swap = visible[target]
        visible[target] = id
        visible[index] = swap
        act("reorder_tabs", {
            ids: visible
        })
    }
    function profileKey(tab) {
        return tab.profile_id + ":" + tab.container_id + ":" + (tab.private ? "private" : "normal")
    }
    function profileFor(tab) {
        return profileHandleFor(tab).profile
    }
    function profileHandleFor(tab) {
        var key = profileKey(tab)
        if (!profiles[key]) {
            var p = profileComponent.createObject(root, {
                app: root,
                storageName: tab.private ? "" : "oriel-" + tab.profile_id + "-" + tab.container_id,
                orielProfileId: tab.profile_id,
                orielProfileKey: key,
                containerId: tab.container_id,
                orielPrivate: !!tab.private,
                downloadPath: state.settings.download_directory || ""
            })
            profiles[key] = p
        }
        return profiles[key]
    }
    function cleanPrivateProfiles() {
        Object.keys(profiles).forEach(function (key) {
            if (!key.endsWith(":private"))
                return
            var used = Object.keys(root.tabViews).some(function (id) {
                return root.profileKey(root.tabViews[id].tabState) === key
            })
            if (!used && !downloadManager.hasActiveForProfileKey(key)) {
                downloadManager.forgetProfile(key)
                var p = root.profiles[key]
                delete root.profiles[key]
                if (p)
                    p.destroy()
            }
        })
    }
    function layoutPanes() {
        var ids = []
        if (browserBackend.ready && state.route === "browser") {
            if (immersiveFullscreenActive)
                ids = [fullscreenTabId]
            else if (state.mode === "single")
                ids = [state.active_id]
            else
                ids = state.panes || []
        }
        var paneWidth = paneHost.width
        var paneHeight = paneHost.height
        var gap = ids.length > 1 ? 4 : 0
        var cells = []
        var count = ids.length
        if (count === 1)
            cells.push({
                x: 0,
                y: 0,
                width: paneWidth,
                height: paneHeight
            })
        else if (count === 2) {
            var ratio = dragRatio >= 0 ? dragRatio : (state.split_ratio || 0.5)
            var firstWidth = Math.round((paneWidth - gap) * ratio)
            cells.push({
                x: 0,
                y: 0,
                width: firstWidth,
                height: paneHeight
            }, {
                x: firstWidth + gap,
                y: 0,
                width: paneWidth - firstWidth - gap,
                height: paneHeight
            })
        } else if (count > 2) {
            var columns = state.mode === "grid" || (count === 4 && paneWidth < 900) ? 2 : count
            var rows = Math.ceil(count / columns)
            var cellWidth = (paneWidth - gap * (columns - 1)) / columns
            var cellHeight = (paneHeight - gap * (rows - 1)) / rows
            for (var i = 0; i < count; i++)
                cells.push({
                    x: (i % columns) * (cellWidth + gap),
                    y: Math.floor(i / columns) * (cellHeight + gap),
                    width: cellWidth,
                    height: cellHeight
                })
        }
        var nextPipCell = Qt.rect(0, 0, 0, 0)
        presentedPaneIds.forEach(function (id) {
            if (ids.indexOf(id) >= 0 || id === pipTabId)
                return
            var surface = root.tabViews[id]
            if (surface) {
                surface.selected = false
                surface.visible = false
            }
        })
        ids.forEach(function (id, index) {
            var surface = root.tabViews[id]
            if (!surface)
                return
            var cell = cells[index]
            if (id === pipTabId) {
                nextPipCell = Qt.rect(cell.x, cell.y, cell.width, cell.height)
                return
            }
            surface.x = cell.x
            surface.y = cell.y
            surface.width = Math.max(1, cell.width)
            surface.height = Math.max(1, cell.height)
            surface.inPane = count > 1
            surface.selected = id === root.state.active_id
            if (!surface.visible) {
                surface.visible = true
                surface.ensureLoaded(false)
            }
        })
        pipCell = nextPipCell
        if (presentedPaneIds.length !== ids.length || presentedPaneIds.some(function (id, i) {
            return ids[i] !== id
        }))
            presentedPaneIds = ids.slice()
    }
    function windowContextMatches(tab, binding) {
        return !!tab && tab.profile_id === binding.profile && tab.container_id === binding.container && tab.private === binding.privateTab
    }
    function openWindowRequest(source, request) {
        if (!request.userInitiated) {
            toast(qsTranslate("OrielUI", "Zablokowano automatyczne wyskakujące okno."))
            return
        }
        if (!source || tabViews[source.tabId] !== source)
            return
        var opener = state.tabs.find(function (tab) {
            return tab.id === source.tabId
        })
        if (!opener || opener.profile_id !== state.active_profile)
            return
        var binding = {
            openerId: opener.id,
            profile: opener.profile_id,
            container: opener.container_id,
            privateTab: opener.private
        }
        if (!windowContextMatches(source.tabState, binding))
            return
        var previous = state.active_id
        var previousTabs = state.tabs
        var next = act("new_tab", {
            source_id: source.tabId,
            url: "about:blank"
        })
        if (!next || next.active_profile !== binding.profile || previousTabs.some(function (tab) {
            return tab.id === next.active_id
        }))
            return
        var destination = tabViews[next.active_id]
        var child = next.tabs.find(function (tab) {
            return tab.id === next.active_id
        })
        if (!destination || !windowContextMatches(child, binding) || !windowContextMatches(destination.tabState, binding))
            return
        destination.ensureLoaded(true)
        var view = destination.webView
        if (!view)
            return
        destination.nativeBlank = true
        destination.acceptingPageEvents = true
        binding.surface = destination
        binding.view = view
        scriptWindows[child.id] = binding
        try {
            view.acceptAsNewWindow(request)
        } catch (_) {
            delete scriptWindows[child.id]
            return
        }
        if (request.destination === WebEngineNewWindowRequest.InNewBackgroundTab && state.active_profile === binding.profile && state.tabs.some(function (tab) {
            return tab.id === previous
        }))
            act("activate", {
                id: previous
            })
    }
    function closeWindowRequest(surface, view) {
        if (!surface)
            return false
        var binding = scriptWindows[surface.tabId]
        var tab = state.tabs.find(function (item) {
            return item.id === surface.tabId
        })
        if (!binding || binding.surface !== surface || tabViews[surface.tabId] !== surface || !view || binding.view !== view || surface.webView !== view || state.active_profile !== binding.profile || !windowContextMatches(tab, binding) || !windowContextMatches(surface.tabState, binding))
            return false
        var restoreOpener = state.active_id === surface.tabId
        // Consume before dispatch: close destroys the surface and can emit
        // further Qt callbacks. No credentials or save candidates are moved.
        delete scriptWindows[surface.tabId]
        var next = act("close", {
            id: surface.tabId
        })
        if (!next)
            return false
        if (restoreOpener && next.active_profile === binding.profile) {
            var opener = next.tabs.find(function (item) {
                return item.id === binding.openerId
            })
            if (windowContextMatches(opener, binding) && opener.space_id === next.active_space)
                act("activate", {
                    id: opener.id
                })
        }
        return true
    }
    function isHome(url) {
        return !url || url === "oriel://newtab" || url === "oriel://home" || url === "glass://newtab" || url === "about:blank"
    }
    function profileName() {
        var profile = (state.profiles || []).find(function (p) {
            return p.id === root.state.active_profile
        })
        return profile ? profile.name : qsTranslate("OrielUI", "Osobisty")
    }
    function spaceName() {
        var space = (state.spaces || []).find(function (s) {
            return s.id === root.state.active_space
        })
        return space ? space.name : qsTranslate("OrielUI", "Przestrzeń osobista")
    }
    function addressText() {
        if (state.route !== "browser")
            return "oriel://" + state.route
        if (activeSurface && activeSurface.nativeBlank && isHome(activeTab.url))
            return "about:blank"
        return isHome(activeTab.url) ? "" : activeTab.url || ""
    }
    function isBookmarked(url) {
        return !!url && (state.bookmarks || []).some(function (b) {
            return b.url === url
        })
    }
    function connectionDescription() {
        if (activeSurface && activeSurface.nativeBlank && isHome(activeTab.url))
            return qsTranslate("OrielUI", "Okno utworzone przez witrynę (about:blank).")
        if (isHome(activeTab.url) || state.route !== "browser")
            return qsTranslate("OrielUI", "Wewnętrzna strona Oriel")
        if (activeSurface && activeSurface.certificateIssue)
            return qsTranslate("OrielUI", "Błąd certyfikatu: ") + activeSurface.certificateIssue
        if (/^https:\/\//i.test(activeTab.url || ""))
            return qsTranslate("OrielUI", "Adres HTTPS. Oriel weryfikuje certyfikat podczas ładowania strony.")
        return qsTranslate("OrielUI", "Adres HTTP — połączenie nie jest szyfrowane.")
    }
    function localSuggestions(query) {
        try {
            return JSON.parse(browserBackend.localSuggestions(query))
        } catch (_) {
            return []
        }
    }
    function originForUrl(url) {
        return browserBackend.canonicalOrigin(url || "")
    }
    function vaultCall(action, payload, callback) {
        var id = "vault-" + (++vaultSequence)
        var args = Object.assign({}, payload || {}, {
            request_id: id,
            profile_id: state.active_profile
        })
        vaultRequests[id] = {
            profile: state.active_profile,
            callback: callback
        }
        browserBackend.vaultCommand(action, JSON.stringify(args))
    }
    function vaultResponse(id, raw) {
        var request = vaultRequests[id]
        delete vaultRequests[id]
        if (!request || request.profile !== state.active_profile)
            return
        try {
            request.callback(JSON.parse(raw))
        } catch (_) {
            toast(qsTranslate("OrielUI", "Nie udało się ukończyć operacji sejfu."))
        }
    }
    function focusAddress() {
        if (focusMode) {
            focusMode = false
            Qt.callLater(function () {
                browserToolbar.focusAddress()
            })
        } else
            browserToolbar.focusAddress()
    }
    function focusPage() {
        if (activeSurface && activeSurface.readerActive)
            return
        if (activeWebView)
            activeWebView.forceActiveFocus()
        else
            paneHost.forceActiveFocus()
    }
    function cycleTabs(direction) {
        var tabs = visibleTabs()
        if (!tabs.length)
            return
        var current = tabs.findIndex(function (t) {
            return t.id === root.state.active_id
        })
        act("activate", {
            id: tabs[(current + direction + tabs.length) % tabs.length].id
        })
    }
    readonly property bool pageZoomAvailable: !!activeWebView && !!state.active_id && state.route === "browser"
    readonly property int pageZoomPercent: Math.round((activeTab.zoom || 1) * 100)
    readonly property var pageZoomLevels: [25, 33, 50, 67, 75, 80, 90, 100, 110, 125, 150, 175, 200, 250, 300, 400, 500]
    function setPageZoomPercent(percent, expectedTabId) {
        if (!pageZoomAvailable || (expectedTabId && state.active_id !== expectedTabId))
            return false
        if (typeof percent !== "number" || !Number.isFinite(percent) || Math.floor(percent) !== percent || percent < 25 || percent > 500)
            return false
        if (Math.abs((activeTab.zoom || 1) - percent / 100) < 0.000001)
            return true
        return !!act("zoom", {
            id: state.active_id,
            value: percent / 100
        })
    }
    function stepPageZoom(direction) {
        if (!pageZoomAvailable || (direction !== 1 && direction !== -1))
            return false
        var current = pageZoomPercent
        var levels = pageZoomLevels
        if (direction > 0) {
            for (var i = 0; i < levels.length; ++i)
                if (levels[i] > current)
                    return setPageZoomPercent(levels[i])
        } else {
            for (var j = levels.length - 1; j >= 0; --j)
                if (levels[j] < current)
                    return setPageZoomPercent(levels[j])
        }
        return false
    }
    function showFind() {
        if (!activeWebView)
            return
        findVisible = true
        findField.forceActiveFocus()
        findField.selectAll()
    }
    function searchPage(backward) {
        if (activeWebView)
            activeWebView.findText(findField.text, backward ? WebEngineView.FindBackward : 0)
    }
    function notificationContext() {
        return notificationScope
    }
    function syncNotificationContext() {
        if (!notificationStore)
            return
        const previous = notificationScope
        const next = NotificationPolicy.contextForState(state, previous)
        if (next !== previous) {
            notificationScope = next
            if (next.profile !== previous.profile || next.privateMode !== previous.privateMode || (next.privateMode && next.tab !== previous.tab))
                notificationHistoryKey = NotificationPolicy.historyContext(next)
        }
        notificationStore.observeSource(UiText.error(state.notice || ""), "info", notificationHistoryKey)
    }
    function notificationContextForView(view) {
        if (!view)
            return null
        const id = Object.keys(tabViews).find(function (tabId) {
            return tabViews[tabId].webView === view
        })
        const surface = id ? tabViews[id] : null
        if (!surface || !surface.tabState)
            return null
        return {
            profile: surface.tabState.profile_id || "",
            tab: surface.tabId,
            container: surface.tabState.container_id || "",
            privateMode: !!surface.tabState.private
        }
    }
    function toast(text, sourceContext) {
        const currentContext = notificationContext()
        if (!NotificationPolicy.mayShowToast(currentContext, sourceContext))
            return
        toastText = text
        if (NotificationPolicy.sameContext(currentContext, sourceContext))
            notificationStore.publish(text, "info")
        toastTimer.restart()
    }
    function localFileUrl(path) {
        return "file://" + path.split("/").map(encodeURIComponent).join("/")
    }
    function localPath(url) {
        var value = url.toString()
        return value.startsWith("file:///") ? decodeURIComponent(value.slice(7)) : ""
    }
    function handlePageFullscreen(source, request) {
        if (!request.toggleOn) {
            request.accept()
            if (fullscreenTabId === source.tabId)
                finishPageFullscreen(true)
            return
        }
        // Never let a background page take over the window or another tab's fullscreen.
        if (!browserBackend.ready || state.route !== "browser" || !source.visible || source.inPictureInPicture || source.tabId !== state.active_id || !source.webView || source.homeShown || source.readerActive || presentedPaneIds.indexOf(source.tabId) < 0 || (pageFullscreen && fullscreenTabId !== source.tabId)) {
            request.reject()
            return
        }
        if (pageFullscreen) {
            request.accept()
            return
        }
        if (pipSurface)
            closePictureInPicture(false)
        if (pipPending)
            invalidatePipRequest()
        focusMode = false
        beforePageFullscreen = visibility
        fullscreenHidesChrome = immersiveWebFullscreen
        fullscreenWindowReached = visibility === Window.FullScreen
        fullscreenTabId = source.tabId
        fullscreenHint = request.origin.toString() + qsTranslate("OrielUI", " — Esc: wyjdź z pełnego ekranu")
        fullscreenHintTimer.restart()
        layoutPanes()
        request.accept()
        if (visibility !== Window.FullScreen)
            showFullScreen()
        // Keep site keyboard shortcuts (including YouTube F) with the live web view.
        source.webView.forceActiveFocus()
    }
    function finishPageFullscreen(restoreWindow) {
        if (!pageFullscreen)
            return
        var previousVisibility = beforePageFullscreen
        fullscreenTabId = ""
        fullscreenHidesChrome = false
        fullscreenWindowReached = false
        fullscreenHintTimer.stop()
        fullscreenHint = ""
        if (restoreWindow) {
            if (previousVisibility === Window.Maximized)
                showMaximized()
            else if (previousVisibility === Window.FullScreen)
                showFullScreen()
            else
                showNormal()
        }
        layoutPanes()
    }
    function cancelPageFullscreen(restoreWindow) {
        if (!pageFullscreen)
            return
        var owner = tabViews[fullscreenTabId]
        var view = owner ? owner.webView : null
        finishPageFullscreen(restoreWindow)
        if (view && view.isFullScreen)
            view.fullScreenCancelled()
    }
    // macOS may complete the native transition asynchronously. Do not interpret
    // the pre-transition windowed state as a cancellation of a fresh request.
    function pageFullscreenVisibilityChanged() {
        if (!pageFullscreen)
            return
        if (visibility === Window.FullScreen)
            fullscreenWindowReached = true
        else if (fullscreenWindowReached && (visibility === Window.Windowed || visibility === Window.Maximized || visibility === Window.Minimized))
            cancelPageFullscreen(false)
    }
    onVisibilityChanged: pageFullscreenVisibilityChanged()
    Timer {
        id: fullscreenHintTimer
        interval: 2500
        onTriggered: root.fullscreenHint = ""
    }

    function invalidatePipRequest(keepPrepared) {
        if (pipPending && !keepPrepared) {
            const pending = tabViews[pipPendingTabId]
            if (pending)
                pending.restorePip(pipRequest)
        }
        ++pipRequest
        pipPending = false
        pipPendingTabId = ""
        pipRequestTimeout.stop()
    }
    function togglePictureInPicture() {
        if (pipSurface) {
            closePictureInPicture(true)
            return
        }
        var source = activeSurface
        if (!source || !activeWebView || source.homeShown || source.readerActive || !source.visible || pageFullscreen || pipPending || state.route !== "browser" || source.loadError || source.certificateIssue || !/^https?:\/\//i.test(source.tabState.url || ""))
            return
        var view = source.webView
        var url = view.url.toString()
        var ticket = ++pipRequest
        var sourceId = source.tabId
        pipPending = true
        pipPendingTabId = source.tabId
        pipRequestTimeout.restart()
        source.preparePip(ticket, function (result) {
            if (ticket !== root.pipRequest || !root.pipPending || root.activeSurface !== source || root.activeWebView !== view || !view || view.url.toString() !== url || root.pageFullscreen || root.state.route !== "browser") {
                if (root.tabViews[sourceId] === source && source && source.webView === view)
                    source.restorePip(ticket)
                if (ticket === root.pipRequest)
                    root.invalidatePipRequest()
                return
            }
            root.invalidatePipRequest(!!(result && result.ok))
            if (!result || !result.ok) {
                root.toast(qsTranslate("OrielUI", "Nie znaleziono obsługiwanego filmu w tej karcie."))
                return
            }
            root.pipSurface = source
            root.pipTabId = source.tabId
            root.pipPaused = !!result.paused
            source.inPictureInPicture = true
            source.selected = false
            source.inPane = false
            pipWindow.prepareWindow(result.aspect)
            source.parent = pipWindow.videoHost
            pipWindow.fitVideo()
            source.visible = true
            root.layoutPanes()
            pipWindow.show()
        })
    }
    function closePictureInPicture(selectTab) {
        if (pipPending)
            invalidatePipRequest()
        if (!pipSurface)
            return
        var source = pipSurface
        var id = pipTabId
        pipSurface = null
        pipTabId = ""
        pipWindow.hide()
        source.visible = false
        source.parent = paneHost
        source.inPictureInPicture = false
        source.restorePip(source.pipDocumentTicket)
        layoutPanes()
        if (selectTab && visibleTabs().some(function (tab) {
            return tab.id === id
        })) {
            act("activate", {
                id: id
            })
            if (visibility === Window.Minimized)
                showMaximized()
            raise()
            requestActivate()
            focusPage()
        }
    }
    Timer {
        id: pipRequestTimeout
        interval: 5000
        onTriggered: {
            root.invalidatePipRequest()
            root.toast(qsTranslate("OrielUI", "Nie udało się otworzyć okna filmu."))
        }
    }
    PictureInPictureWindow {
        id: pipWindow
        app: root
    }

    Component {
        id: surfaceComponent
        TabSurface {}
    }
    Component {
        id: profileComponent
        BrowserProfile {}
    }
    BrowserDialogs {
        id: browserDialogs
        app: root
    }
    DownloadsModel {
        id: downloadManager
        app: root
    }
    NotificationStore {
        id: notificationStore
        contextKey: root.notificationHistoryKey
    }
    TranslationController {
        id: translator
        app: root
        backend: browserBackend
    }
    onDragRatioChanged: layoutPanes()
    onClosing: function (event) {
        if (shutdownComplete)
            return
        if (!quitConfirmed && downloadManager.activeCount() > 0) {
            event.accepted = false
            browserDialogs.confirmQuit()
            return
        }
        if (browserBackend.ready && !browserBackend.shutdown()) {
            event.accepted = false
            browserDialogs.showSiteInfo(qsTranslate("OrielUI", "Nie udało się zapisać sesji"), UiText.error(browserBackend.errorMessage))
            return
        }
        if (pipSurface || pipPending)
            closePictureInPicture(false)
        shutdownComplete = true
    }

    Rectangle {
        anchors.fill: parent
        color: "transparent"
        Item {
            id: sidebarHost
            anchors.left: parent.left
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            readonly property bool compact: root.sidebarCollapsedByChoice || root.width / root.uiScale < 900
            readonly property real compactWidth: 56
            readonly property real targetWidth: compact ? compactWidth : themeTokens.sidebarWidth
            property real logicalWidth: targetWidth
            property bool initialized: false
            readonly property real expansion: Math.max(0, Math.min(1, (logicalWidth - compactWidth) / Math.max(1, themeTokens.sidebarWidth - compactWidth)))
            width: root.immersiveFullscreenActive || root.focusActive ? 0 : logicalWidth * root.uiScale
            visible: !root.immersiveFullscreenActive && !root.focusActive
            clip: true
            // Only the logical sidebar width is animated. Content and every
            // presented web view follow its actual geometry on each frame.
            function retarget() {
                sidebarMotion.stop()
                if (!browserBackend.ready || !themeTokens.motionEnabled || Math.abs(logicalWidth - targetWidth) < 0.5) {
                    logicalWidth = targetWidth
                    return
                }
                sidebarMotion.from = logicalWidth
                sidebarMotion.to = targetWidth
                sidebarMotion.start()
            }
            onTargetWidthChanged: if (initialized)
                retarget()
            Component.onCompleted: {
                logicalWidth = targetWidth
                initialized = true
            }
            NumberAnimation {
                id: sidebarMotion
                target: sidebarHost
                property: "logicalWidth"
                duration: 220
                easing.type: Easing.OutCubic
            }
            Connections {
                target: themeTokens
                function onMotionEnabledChanged() {
                    if (sidebarHost.initialized && !themeTokens.motionEnabled)
                        sidebarHost.retarget()
                }
            }
            Sidebar {
                id: sidebar
                app: root
                collapsed: sidebarHost.compact
                expansion: sidebarHost.expansion
                objectName: "orielFrameSidebar"
                frameRegionStyle: themeTokens.orielGradientVisible("frame") ? themeTokens.orielFrameRegionStyle(sidebarHost.parent.mapToItem(frameCanvas, sidebarHost.x, 0).x / Math.max(1, frameCanvas.width), sidebarHost.parent.mapToItem(frameCanvas, sidebarHost.x + sidebarHost.width, 0).x / Math.max(1, frameCanvas.width)) : null
                color: (root.frameGlassActive || frameRegionStyle) ? "transparent" : themeTokens.shell
                width: sidebarHost.logicalWidth
                height: sidebarHost.height / root.uiScale
                scale: root.uiScale
                transformOrigin: Item.TopLeft
                enabled: browserBackend.ready
            }
        }
        Rectangle {
            id: content
            objectName: "orielRoundedContent"
            anchors.left: sidebarHost.right
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            anchors.topMargin: root.immersiveFullscreenActive ? 0 : 10
            anchors.rightMargin: root.immersiveFullscreenActive ? 0 : 6
            anchors.bottomMargin: root.immersiveFullscreenActive ? 0 : 6
            radius: root.immersiveFullscreenActive ? 0 : 13 * root.uiScale
            // The native macOS window owns the outer rounding. Keep the inner
            // lower curves inset by the rim, instead of using its outer radius.
            // 13 logical px is our existing nominal outer-radius design value.
            readonly property real lowerCornerRadius: Qt.platform.os === "osx" ? Math.max(0, Math.min(radius, 13 - Math.max(anchors.rightMargin, anchors.bottomMargin))) : radius
            // The four vector masks below are the sole visible corner boundary.
            topLeftRadius: 0
            topRightRadius: 0
            bottomLeftRadius: 0
            bottomRightRadius: 0
            color: root.immersiveFullscreenActive ? "#000000" : themeTokens.toolbar
            clip: true
            FrameCorner {
                anchors.left: parent.left
                anchors.top: parent.top
            }
            FrameCorner {
                anchors.right: parent.right
                anchors.top: parent.top
                rotation: 90
            }
            FrameCorner {
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                rotation: 180
            }
            FrameCorner {
                anchors.left: parent.left
                anchors.bottom: parent.bottom
                rotation: 270
            }
            // A short inner fade separates chrome from content without a layer or blur.
            Item {
                id: innerFrameVignette
                objectName: "orielInnerFrameVignette"
                anchors.fill: parent
                visible: !root.immersiveFullscreenActive
                enabled: false
                z: 105
                readonly property real depth: 5 * root.uiScale
                readonly property color shade: Qt.rgba(0, 0, 0, themeTokens.darkMode ? 0.18 : 0.10)
                Rectangle {
                    anchors.left: parent.left
                    anchors.top: parent.top
                    anchors.bottom: parent.bottom
                    width: innerFrameVignette.depth
                    visible: sidebarHost.visible
                    gradient: Gradient {
                        orientation: Gradient.Horizontal
                        GradientStop {
                            position: 0
                            color: innerFrameVignette.shade
                        }
                        GradientStop {
                            position: 1
                            color: "transparent"
                        }
                    }
                }
                Rectangle {
                    anchors.right: parent.right
                    anchors.top: parent.top
                    anchors.bottom: parent.bottom
                    width: innerFrameVignette.depth
                    gradient: Gradient {
                        orientation: Gradient.Horizontal
                        GradientStop {
                            position: 0
                            color: "transparent"
                        }
                        GradientStop {
                            position: 1
                            color: innerFrameVignette.shade
                        }
                    }
                }
                Rectangle {
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.top: parent.top
                    height: innerFrameVignette.depth
                    gradient: Gradient {
                        GradientStop {
                            position: 0
                            color: innerFrameVignette.shade
                        }
                        GradientStop {
                            position: 1
                            color: "transparent"
                        }
                    }
                }
                Rectangle {
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.bottom: parent.bottom
                    height: innerFrameVignette.depth
                    gradient: Gradient {
                        GradientStop {
                            position: 0
                            color: "transparent"
                        }
                        GradientStop {
                            position: 1
                            color: innerFrameVignette.shade
                        }
                    }
                }
            }
            ColumnLayout {
                anchors.fill: parent
                spacing: 0
                Item {
                    visible: !root.immersiveFullscreenActive && !root.focusActive
                    Layout.fillWidth: true
                    Layout.preferredHeight: visible ? themeTokens.tabHeight * root.uiScale : 0
                    TabStrip {
                        app: root
                        width: parent.width / root.uiScale
                        height: parent.height / root.uiScale
                        scale: root.uiScale
                        transformOrigin: Item.TopLeft
                        enabled: browserBackend.ready
                    }
                }
                Item {
                    visible: !root.immersiveFullscreenActive && !root.focusActive
                    Layout.fillWidth: true
                    Layout.preferredHeight: visible ? themeTokens.toolbarHeight * root.uiScale : 0
                    BrowserToolbar {
                        id: browserToolbar
                        app: root
                        width: parent.width / root.uiScale
                        height: parent.height / root.uiScale
                        scale: root.uiScale
                        transformOrigin: Item.TopLeft
                        enabled: browserBackend.ready
                    }
                }
                Rectangle {
                    visible: !root.immersiveFullscreenActive && root.findVisible && root.state.route === "browser"
                    Layout.fillWidth: true
                    Layout.preferredHeight: visible ? 40 : 0
                    color: themeTokens.tabs
                    RowLayout {
                        anchors.fill: parent
                        anchors.margins: 4
                        spacing: 4
                        Item {
                            Layout.fillWidth: true
                        }
                        TextField {
                            id: findField
                            Layout.preferredWidth: Math.min(280, content.width * 0.5)
                            placeholderText: qsTranslate("OrielUI", "Znajdź na stronie")
                            selectByMouse: true
                            Accessible.name: qsTranslate("OrielUI", "Znajdź na stronie")
                            onTextEdited: root.searchPage(false)
                            onAccepted: root.searchPage(false)
                            Keys.onEscapePressed: {
                                root.findVisible = false
                                if (root.activeWebView)
                                    root.activeWebView.findText("")
                                root.focusPage()
                            }
                        }
                        Text {
                            text: root.activeSurface ? root.activeSurface.findPosition + " / " + root.activeSurface.findMatches : "0 / 0"
                            color: themeTokens.muted
                            font.pixelSize: 12
                        }
                        IconButton {
                            motionTheme: themeTokens
                            glyph: "up"
                            label: qsTranslate("OrielUI", "Poprzedni wynik")
                            onClicked: root.searchPage(true)
                        }
                        IconButton {
                            motionTheme: themeTokens
                            glyph: "down"
                            label: qsTranslate("OrielUI", "Następny wynik")
                            onClicked: root.searchPage(false)
                        }
                        IconButton {
                            motionTheme: themeTokens
                            glyph: "close"
                            label: qsTranslate("OrielUI", "Zamknij wyszukiwanie")
                            onClicked: {
                                root.findVisible = false
                                if (root.activeWebView)
                                    root.activeWebView.findText("")
                                root.focusPage()
                            }
                        }
                    }
                }
                Rectangle {
                    visible: !root.immersiveFullscreenActive && (!!browserBackend.errorMessage || !!root.state.notice)
                    Layout.fillWidth: true
                    Layout.preferredHeight: visible ? Math.max(38, noticeText.implicitHeight + 16) : 0
                    color: themeTokens.notice
                    Text {
                        id: noticeText
                        anchors.left: parent.left
                        anchors.right: dismissError.left
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.margins: 12
                        text: UiText.error(browserBackend.errorMessage || root.state.notice || "")
                        textFormat: Text.PlainText
                        color: themeTokens.noticeInk
                        wrapMode: Text.WordWrap
                        font.pixelSize: 12
                    }
                    IconButton {
                        id: dismissError
                        motionTheme: themeTokens
                        visible: !!browserBackend.errorMessage
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        glyph: "close"
                        label: qsTranslate("OrielUI", "Zamknij komunikat")
                        onClicked: browserBackend.dismissError()
                    }
                }
                Rectangle {
                    visible: root.focusActive
                    Layout.fillWidth: true
                    Layout.preferredHeight: visible ? 30 * root.uiScale : 0
                    color: themeTokens.toolbar
                    RowLayout {
                        anchors.fill: parent
                        anchors.leftMargin: 12
                        anchors.rightMargin: 8
                        Text {
                            Layout.fillWidth: true
                            text: root.activeTab.title ? UiText.tabTitle(root.activeTab) : qsTranslate("OrielUI", "Tryb skupienia")
                            textFormat: Text.PlainText
                            elide: Text.ElideRight
                            color: themeTokens.muted
                            font.pixelSize: 12
                        }
                        OrielAction {
                            motionTheme: themeTokens
                            text: qsTranslate("OrielUI", "Zakończ skupienie")
                            implicitHeight: 26
                            onClicked: root.toggleFocusMode()
                        }
                    }
                }
                Item {
                    id: paneHost
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    clip: true
                    onWidthChanged: root.layoutPanes()
                    onHeightChanged: root.layoutPanes()
                    BrowserPages {
                        width: parent.width / root.uiScale
                        height: parent.height / root.uiScale
                        scale: root.uiScale
                        transformOrigin: Item.TopLeft
                        app: root
                        visible: browserBackend.ready && root.state.route !== "browser"
                        z: 50
                    }
                    Rectangle {
                        visible: root.pipCell.width > 0 && root.pipCell.height > 0 && root.state.route === "browser"
                        x: root.pipCell.x
                        y: root.pipCell.y
                        width: root.pipCell.width
                        height: root.pipCell.height
                        color: themeTokens.paper
                        z: 30
                        ColumnLayout {
                            anchors.centerIn: parent
                            width: Math.max(1, Math.min(360, parent.width - 28))
                            spacing: 13
                            Icon {
                                name: "pip"
                                tint: themeTokens.accent
                                Layout.alignment: Qt.AlignHCenter
                                Layout.preferredWidth: 36
                                Layout.preferredHeight: 36
                            }
                            Text {
                                Layout.fillWidth: true
                                text: qsTranslate("OrielUI", "Film w osobnym oknie")
                                color: themeTokens.ink
                                font.pixelSize: 18
                                font.weight: Font.DemiBold
                                horizontalAlignment: Text.AlignHCenter
                                wrapMode: Text.WordWrap
                            }
                            Button {
                                Layout.alignment: Qt.AlignHCenter
                                text: qsTranslate("OrielUI", "Wróć do odtwarzacza")
                                onClicked: root.closePictureInPicture(true)
                            }
                        }
                    }
                    Rectangle {
                        id: divider
                        visible: !root.immersiveFullscreenActive && browserBackend.ready && root.state.route === "browser" && (root.state.panes || []).length === 2
                        width: 8
                        height: parent.height
                        x: Math.round((parent.width - 4) * (root.dragRatio >= 0 ? root.dragRatio : (root.state.split_ratio || 0.5))) - 2
                        color: dividerMouse.containsMouse || dividerMouse.pressed ? themeTokens.paneFill : "transparent"
                        z: 60
                        activeFocusOnTab: true
                        Accessible.name: qsTranslate("OrielUI", "Podział paneli. Użyj strzałek, aby zmienić szerokość.")
                        Keys.onLeftPressed: root.act("split_ratio", {
                            value: Math.max(0.15, root.state.split_ratio - 0.02)
                        })
                        Keys.onRightPressed: root.act("split_ratio", {
                            value: Math.min(0.85, root.state.split_ratio + 0.02)
                        })
                        MouseArea {
                            id: dividerMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.SplitHCursor
                            onPressed: {
                                root.dragRatio = root.state.split_ratio || 0.5
                                divider.forceActiveFocus()
                            }
                            onPositionChanged: function (mouse) {
                                if (pressed)
                                    root.dragRatio = Math.max(0.15, Math.min(0.85, mapToItem(paneHost, mouse.x, mouse.y).x / Math.max(1, paneHost.width - 4)))
                            }
                            onReleased: {
                                var ratio = root.dragRatio
                                root.act("split_ratio", {
                                    value: ratio
                                })
                                root.dragRatio = -1
                            }
                            onCanceled: root.dragRatio = -1
                        }
                    }
                    Rectangle {
                        anchors.fill: parent
                        color: themeTokens.paper
                        visible: !browserBackend.ready
                        z: 100
                        ColumnLayout {
                            anchors.centerIn: parent
                            width: Math.min(460, parent.width - 48)
                            spacing: 16
                            BusyIndicator {
                                Layout.alignment: Qt.AlignHCenter
                                running: !browserBackend.errorMessage
                            }
                            Text {
                                Layout.fillWidth: true
                                text: browserBackend.errorMessage ? qsTranslate("OrielUI", "Nie udało się otworzyć profilu") : qsTranslate("OrielUI", "Otwieranie Oriel Browser…")
                                color: themeTokens.ink
                                font.pixelSize: 19
                                wrapMode: Text.WordWrap
                                horizontalAlignment: Text.AlignHCenter
                            }
                            Text {
                                visible: !!browserBackend.errorMessage
                                Layout.fillWidth: true
                                text: UiText.error(browserBackend.errorMessage)
                                textFormat: Text.PlainText
                                color: themeTokens.muted
                                wrapMode: Text.WordWrap
                            }
                            Button {
                                visible: !!browserBackend.errorMessage
                                Layout.alignment: Qt.AlignHCenter
                                text: qsTranslate("OrielUI", "Spróbuj ponownie")
                                onClicked: browserBackend.initialize()
                            }
                        }
                    }
                }
            }
        }
        // Trusted, non-interactive browser notice; disappears without taking focus.
        Rectangle {
            visible: root.immersiveFullscreenActive && !!root.fullscreenHint
            anchors.top: parent.top
            anchors.topMargin: 20
            anchors.horizontalCenter: parent.horizontalCenter
            width: Math.min(parent.width - 32, fullscreenLabel.implicitWidth + 32)
            height: fullscreenLabel.implicitHeight + 20
            radius: 8
            color: themeTokens.darkMode ? "#292929" : "#28342f"
            z: 210
            Text {
                id: fullscreenLabel
                anchors.centerIn: parent
                width: parent.width - 32
                text: root.fullscreenHint
                textFormat: Text.PlainText
                color: "#f5f6f0"
                font.pixelSize: 14
                wrapMode: Text.WrapAnywhere
                horizontalAlignment: Text.AlignHCenter
            }
        }
        Rectangle {
            visible: !root.immersiveFullscreenActive && !!root.toastText
            anchors.horizontalCenter: content.horizontalCenter
            anchors.bottom: parent.bottom
            anchors.bottomMargin: 20
            width: Math.min(content.width - 32, toastLabel.implicitWidth + 32)
            height: toastLabel.implicitHeight + 20
            radius: 8
            color: themeTokens.darkMode ? "#363636" : "#354239"
            z: 200
            Text {
                id: toastLabel
                width: parent.width - 32
                anchors.centerIn: parent
                text: root.toastText
                textFormat: Text.PlainText
                wrapMode: Text.WordWrap
                color: "#f5f6f0"
                font.pixelSize: 13
            }
        }
    }
    // The scene graph's clip is rectangular even on a rounded Rectangle.
    // Four small vector paths hide only the outside corner pixels; no
    // layer, render-to-texture, or effect on the live WebEngine surface.
    component FrameCorner: Shape {
        id: corner
        objectName: "orielFrameCorner"
        readonly property real cornerRadius: rotation === 180 || rotation === 270 ? content.lowerCornerRadius : content.radius
        width: Math.min(cornerRadius, content.width / 2, content.height / 2)
        height: width
        visible: width > 0
        z: 110
        antialiasing: true
        preferredRendererType: Shape.CurveRenderer
        // Rotation changes the local axis, not the global gradient.
        readonly property real frameSpan: Math.max(1, frameCanvas.width)
        readonly property real frameLeft: content.parent.mapToItem(frameCanvas, content.x + x, 0).x
        readonly property var frameAxis: themeTokens.orielFrameCornerAxis(rotation, frameLeft, width, frameSpan)
        readonly property var perimeterStops: themeTokens.orielFrameCornerStops(rotation, frameCanvas.perimeterGeometry)
        ShapePath {
            fillColor: themeTokens.shell
            fillGradient: themeTokens.orielGradientVisible("frame") ? cornerPaint : null
            property LinearGradient cornerPaint: LinearGradient {
                x1: corner.frameAxis.x1
                y1: corner.frameAxis.y1
                x2: corner.frameAxis.x2
                y2: corner.frameAxis.y2
                GradientStop {
                    position: 0
                    color: corner.perimeterStops[0]
                }
                GradientStop {
                    position: 0.25
                    color: corner.perimeterStops[1]
                }
                GradientStop {
                    position: 0.5
                    color: corner.perimeterStops[2]
                }
                GradientStop {
                    position: 0.75
                    color: corner.perimeterStops[3]
                }
                GradientStop {
                    position: 1
                    color: corner.perimeterStops[4]
                }
            }
            strokeWidth: -1
            strokeColor: "transparent"
            startX: 0
            startY: 0
            PathLine {
                x: corner.width
                y: 0
            }
            PathArc {
                x: 0
                y: corner.height
                radiusX: corner.width
                radiusY: corner.height
                direction: PathArc.Counterclockwise
            }
            PathLine {
                x: 0
                y: 0
            }
        }
    }
    Timer {
        id: toastTimer
        interval: 4500
        onTriggered: root.toastText = ""
    }
    Shortcut {
        sequence: "Ctrl+L"
        enabled: browserBackend.ready && !root.immersiveFullscreenActive
        onActivated: root.focusAddress()
    }
    Shortcut {
        sequence: "Ctrl+T"
        enabled: browserBackend.ready
        onActivated: {
            root.actWithSound("new_tab", {})
            root.focusAddress()
        }
    }
    Shortcut {
        sequence: "Ctrl+Shift+N"
        enabled: browserBackend.ready
        onActivated: {
            root.actWithSound("new_tab", {
                private: true
            })
            root.focusAddress()
        }
    }
    Shortcut {
        sequence: "Ctrl+W"
        enabled: browserBackend.ready
        onActivated: root.actWithSound("close", {
            id: root.state.active_id
        })
    }
    Shortcut {
        sequence: "Ctrl+Shift+T"
        enabled: browserBackend.ready
        onActivated: root.actWithSound("reopen", {})
    }
    Shortcut {
        sequence: "Ctrl+R"
        enabled: !!root.activeWebView
        onActivated: root.activeWebView.reload()
    }
    Shortcut {
        sequence: "Ctrl+Shift+R"
        enabled: !!root.activeWebView
        onActivated: root.activeWebView.reloadAndBypassCache()
    }
    Shortcut {
        sequence: "Ctrl+F"
        enabled: !!root.activeWebView && !root.immersiveFullscreenActive
        onActivated: root.showFind()
    }
    Shortcut {
        sequence: "Ctrl+D"
        enabled: /^https?:\/\//i.test(root.activeTab.url || "")
        onActivated: root.actWithSound("bookmark", {})
    }
    Shortcut {
        sequence: "Ctrl+Tab"
        enabled: browserBackend.ready
        onActivated: root.cycleTabs(1)
    }
    Shortcut {
        sequence: "Ctrl+Shift+Tab"
        enabled: browserBackend.ready
        onActivated: root.cycleTabs(-1)
    }
    Shortcut {
        sequences: ["Ctrl++", "Ctrl+="]
        enabled: root.pageZoomAvailable && !browserToolbar.zoomEntryEditing
        onActivated: root.stepPageZoom(1)
    }
    Shortcut {
        sequence: "Ctrl+-"
        enabled: root.pageZoomAvailable && !browserToolbar.zoomEntryEditing
        onActivated: root.stepPageZoom(-1)
    }
    Shortcut {
        sequence: "Ctrl+0"
        enabled: root.pageZoomAvailable && !browserToolbar.zoomEntryEditing
        onActivated: root.setPageZoomPercent(100)
    }
    Shortcut {
        sequence: "Ctrl+,"
        enabled: browserBackend.ready
        onActivated: root.act("route", {
            route: "settings"
        })
    }
    Shortcut {
        sequence: "Ctrl+["
        enabled: !!root.activeWebView && root.activeWebView.canGoBack
        onActivated: root.activeWebView.goBack()
    }
    Shortcut {
        sequence: "Ctrl+]"
        enabled: !!root.activeWebView && root.activeWebView.canGoForward
        onActivated: root.activeWebView.goForward()
    }
    Shortcut {
        sequence: "Ctrl+P"
        enabled: !!root.activeWebView
        onActivated: root.dialogs.savePdf(root.activeWebView)
    }
    Shortcut {
        sequence: "Ctrl+Q"
        onActivated: root.close()
    }
    Shortcut {
        sequence: "Ctrl+Alt+R"
        enabled: !!root.activeSurface && (!!root.activeWebView || root.activeSurface.readerActive) && root.state.route === "browser" && !root.pageFullscreen
        onActivated: root.toggleReaderMode()
    }
    Shortcut {
        sequence: "Ctrl+Shift+F"
        enabled: browserBackend.ready && !root.pageFullscreen && root.state.route === "browser"
        onActivated: root.toggleFocusMode()
    }
    Shortcut {
        sequence: "Escape"
        enabled: root.focusActive && !root.pageFullscreen
        onActivated: root.toggleFocusMode()
    }
    Shortcut {
        sequence: "Escape"
        enabled: root.pageFullscreen
        onActivated: root.cancelPageFullscreen(true)
    }
}
