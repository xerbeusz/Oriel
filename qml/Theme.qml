import QtQuick

QtObject {
    id: paletteTheme
    property bool motionEnabled: true
    readonly property int interactionDuration: motionEnabled ? 120 : 0
    readonly property int selectionDuration: motionEnabled ? 165 : 0
    readonly property int popupEnterDuration: motionEnabled ? 165 : 0
    readonly property int popupExitDuration: motionEnabled ? 115 : 0
    property bool darkMode: false
    property string customShellColor: ""
    property string orielPresetKey: ""
    property string orielStudioColors: ""
    readonly property var orielStudioDefaults: ["#173F36", "#398D89", "#9276BD", "#E7B994"]
    function orielReadStudioColors(raw) {
        try {
            const parsed = JSON.parse(raw)
            if (Array.isArray(parsed) && parsed.length === 4 && parsed.every(function (c) {
                return typeof c === "string" && /^#[0-9a-fA-F]{6}$/.test(c)
            }))
                return parsed.map(function (c) {
                    return c.toUpperCase()
                })
        } catch (_) {}
        return orielStudioDefaults.slice()
    }
    readonly property var orielStudioPalette: orielReadStudioColors(orielStudioColors)
    // Keep the shared five-sample gradient renderer; four editable colors
    // occupy the outer and inner stops, with a derived central stop.
    readonly property var orielStudioSamples: [orielStudioPalette[0], orielStudioPalette[1],
        colorHex(mixColor(Qt.color(orielStudioPalette[1]), Qt.color(orielStudioPalette[2]), 0.5)),
        orielStudioPalette[2], orielStudioPalette[3]]
    property string orielGradientLocation: "frame"
    property real orielGradientStrength: 0.70
    property string orielGradientAreas: ""
    property string orielTabsOverride: ""
    property string orielActiveTabOverride: ""
    property string orielToolbarOverride: ""
    property string orielAddressOverride: ""
    property string orielHomeOverride: ""
    property string orielAccentOverride: ""
    property string orielTabTextOverride: ""
    property string orielShadeOverride: ""
    property bool orielShadeEnabled: true
    property real orielShadeOpacity: 180 / 255
    readonly property var orielColorPresets: [
        {
            "key": "electric-dream",
            "label": "Electric Dream",
            "frame": "#4361EE",
            "accent": "#F15BB5",
            "colors": ["#00F5D4", "#00BBF9", "#4361EE", "#9B5DE5", "#F15BB5"],
            "mode": "dark"
        },
        {
            "key": "midnight-bloom",
            "label": "Midnight Bloom",
            "frame": "#2A1650",
            "accent": "#E05297",
            "colors": ["#0A0A1F", "#2A1650", "#7B2CBF", "#E05297", "#FFC2E0"],
            "mode": "dark"
        },
        {
            "key": "aurora-night",
            "label": "Aurora Night",
            "frame": "#0B1033",
            "accent": "#4FF0B4",
            "colors": ["#0B1033", "#3B1E8A", "#2E8BC0", "#4FF0B4", "#D6FFE9"],
            "mode": "dark"
        }
    ]
    function orielPresetFor(key) {
        if (key === "casement-studio")
            return {
                key: key,
                label: "Casement Studio",
                frame: orielStudioPalette[0],
                accent: orielStudioPalette[3],
                colors: orielStudioSamples,
                mode: "custom"
            }
        return orielColorPresets.find(function (p) {
            return p.key === key
        }) || null
    }
    readonly property bool orielCustomAccentActive: /^#[0-9a-fA-F]{6}$/.test(orielAccentOverride)
    readonly property bool orielCustomTabText: /^#[0-9a-fA-F]{6}$/.test(orielTabTextOverride)
    readonly property bool orielCustomShade: /^#[0-9a-fA-F]{6}$/.test(orielShadeOverride)
    readonly property color orielAccentSeed: orielCustomAccentActive ? Qt.color(
                                                                           orielAccentOverride) :
                                                                       defaultShell
    readonly property color orielTabTextSeed: orielCustomTabText ? Qt.color(orielTabTextOverride) : (
                                                                       darkMode ? Qt.color(
                                                                                      "#E8E8E8") :
                                                                                  Qt.color("#263b30"))
    function orielLegacyColors(frame, presetKey) {
        if (!/^#[0-9a-fA-F]{6}$/.test(frame))
            return {
                accent: "",
                tabText: "",
                shade: "",
                opacity: 180 / 255
            }
        const p = orielPresetFor(presetKey)
        const accent = p && (p.key === "casement-studio" || frame.toUpperCase() === p.frame)
              ? p.accent : frame
        return {
            accent: accent.toUpperCase(),
            tabText: frame.toUpperCase(),
            shade: colorHex(mixColor(Qt.color(frame), Qt.rgba(0, 0, 0, 1), 0.72)),
            opacity: 0.80
        }
    }
    readonly property bool customShellActive: /^#[0-9a-fA-F]{6}$/.test(customShellColor)
    readonly property color defaultShell: darkMode ? "#202020" : "#292c2b"
    readonly property color shell: customShellActive ? customShellColor : defaultShell

    function colorHex(value) {
        function channel(n) {
            return Math.round(Math.max(0, Math.min(1, n)) * 255).toString(16).padStart(2, "0")
        }
        return ("#" + channel(value.r) + channel(value.g) + channel(value.b)).toUpperCase()
    }
    function mixColor(a, b, amount) {
        return Qt.rgba(a.r + (b.r - a.r) * amount, a.g + (b.g - a.g) * amount, a.b + (b.b - a.b)
                       * amount, 1)
    }
    function luminance(c) {
        function linear(n) {
            return n <= 0.04045 ? n / 12.92 : Math.pow((n + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(c.r) + 0.7152 * linear(c.g) + 0.0722 * linear(c.b)
    }
    function contrastRatio(a, b) {
        const x = luminance(a), y = luminance(b)
        return (Math.max(x, y) + 0.05) / (Math.min(x, y) + 0.05)
    }
    function readableOn(foreground, background) {
        if (contrastRatio(foreground, background) >= 4.55)
            return foreground
        const black = Qt.rgba(0, 0, 0, 1), white = Qt.rgba(1, 1, 1, 1)
        const target = contrastRatio(black, background) >= contrastRatio(white, background) ? black :
                                                                                              white
        let low = 0, high = 1
        for (let i = 0; i < 12; ++i) {
            const mid = (low + high) / 2
            if (contrastRatio(mixColor(foreground, target, mid), background) >= 4.55)
                high = mid
            else
                low = mid
        }
        return mixColor(foreground, target, high)
    }
    readonly property color customSidebarInk: readableOn(Qt.rgba(0.91, 0.91, 0.91, 1), shell)
    function sidebarState(amount) {
        return mixColor(shell, customSidebarInk, amount)
    }
    readonly property color sidebarSelected: customShellActive ? sidebarState(0.14) : (darkMode
                                                                                       ? "#363636" :
                                                                                         "#404641")
    readonly property color sidebarText: customShellActive ? customSidebarInk : (darkMode
                                                                                 ? "#E8E8E8" :
                                                                                   "#dce0d7")
    readonly property color sidebarMuted: customShellActive ? readableOn(sidebarState(0.66), shell) :
                                                              (darkMode ? "#AAAAAA" : "#a9afa8")
    readonly property color sidebarHover: customShellActive ? sidebarState(0.08) : (darkMode
                                                                                    ? "#2D2D2D" :
                                                                                      "#353b37")
    readonly property color sidebarPressed: customShellActive ? sidebarState(0.18) : (darkMode
                                                                                      ? "#404040" :
                                                                                        "#4b554c")
    readonly property color paper: darkMode ? "#181818" : "#f6f0e2"
    readonly property color card: darkMode ? "#303030" : "#fffaf0"
    readonly property color toolbar: darkMode ? "#292929" : "#faf5e9"
    readonly property color tabs: darkMode ? "#242424" : "#eae4d5"
    readonly property color address: darkMode ? "#363636" : "#f0e9d9"
    readonly property color field: darkMode ? "#242424" : "#fffdf5"
    readonly property color border: darkMode ? "#555555" : "#d1cbb9"
    readonly property color divider: darkMode ? "#424242" : "#cfc7b6"
    // Accent, tab labels and wallpaper overlay are independent of frame paint.
    readonly property color neutralInk: darkMode ? "#E8E8E8" : "#30302E"
    readonly property color frameAccent: readableOn(orielAccentSeed, darkMode ? tabs : toolbar)
    readonly property color framePrimary: readableOn(orielAccentSeed, Qt.rgba(1, 1, 1, 1))
    // White labels remain readable even when the frame is very light.
    function solidAccent(amount) {
        return readableOn(mixColor(framePrimary, Qt.rgba(0, 0, 0, 1), amount), Qt.rgba(1, 1, 0.973,
                                                                                       1))
    }
    function accentSurface(background, amount) {
        return mixColor(background, readableOn(orielAccentSeed, background), amount)
    }
    readonly property color wallpaperShade: orielCustomShade ? Qt.color(orielShadeOverride) :
                                                               Qt.color("#142B25")
    readonly property color wallpaperShadeFar: orielCustomShade ? wallpaperShade : Qt.color(
                                                                      "#20332C")
    readonly property real wallpaperShadeAlpha: orielNormalizeStrength(orielShadeOpacity, 180 / 255)
    readonly property real wallpaperShadeFarAlpha: wallpaperShadeAlpha * (orielCustomShade ? 0.22
                                                                                             / 0.80 : 56
                                                                                             / 180)
    readonly property color wallpaperShadeStart: Qt.rgba(wallpaperShade.r, wallpaperShade.g,
                                                         wallpaperShade.b, wallpaperShadeAlpha)
    readonly property color wallpaperShadeEnd: Qt.rgba(wallpaperShadeFar.r, wallpaperShadeFar.g,
                                                       wallpaperShadeFar.b, wallpaperShadeFarAlpha)
    readonly property color ink: customShellActive ? (neutralInk) : (darkMode ? "#E8E8E8" :
                                                                                "#263b30")
    readonly property color muted: customShellActive ? (readableOn(mixColor(neutralInk, shell, 0.30),
                                                                   paper)) : (darkMode ? "#B8B8B8" :
                                                                                         "#5e7060")
    readonly property color accent: orielCustomAccentActive ? (frameAccent) : (darkMode ? "#94BDF2" :
                                                                                          "#365b43")
    readonly property color primary: orielCustomAccentActive ? (solidAccent(0)) : (darkMode
                                                                                   ? "#29496F" :
                                                                                     "#365b43")
    readonly property color primaryHover: orielCustomAccentActive ? (solidAccent(0.10)) : (darkMode
                                                                                           ? "#365B88" :
                                                                                             "#476d51")
    readonly property color primaryPressed: orielCustomAccentActive ? (solidAccent(0.22)) : (
                                                                          darkMode ? "#203854" :
                                                                                     "#294a36")
    readonly property color selectionFill: orielCustomAccentActive ? (solidAccent(0)) : (darkMode
                                                                                         ? "#34557E" :
                                                                                           "#365b43")
    readonly property color selectionText: darkMode ? "#fffef8" : "#fffef8"
    readonly property color listHover: orielCustomAccentActive ? (accentSurface(paper, 0.12)) : (
                                                                     darkMode ? "#383838" :
                                                                                "#e9e7d9")
    readonly property color listSelected: orielCustomAccentActive ? (accentSurface(paper, 0.22)) : (
                                                                        darkMode ? "#424242" :
                                                                                   "#dce7d5")
    readonly property color listPressed: orielCustomAccentActive ? (accentSurface(paper, 0.30)) : (
                                                                       darkMode ? "#4C4C4C" :
                                                                                  "#d1dfc9")
    readonly property color listMuted: customShellActive ? (readableOn(mixColor(neutralInk, shell,
                                                                                0.25), paper)) : (
                                                               darkMode ? "#C2C2C2" : "#485b49")
    readonly property color subtle: orielCustomAccentActive ? (accentSurface(paper, 0.07)) : (
                                                                  darkMode ? "#353535" : "#f0ebdf")
    readonly property color iconTile: orielCustomAccentActive ? (accentSurface(card, 0.16)) : (
                                                                    darkMode ? "#303E51" :
                                                                               "#e1e8d7")
    readonly property color danger: darkMode ? "#f0a495" : "#9b4131"
    readonly property color disabled: customShellActive ? (darkMode ? "#888888" : "#898681") : (
                                                              darkMode ? "#888888" : "#7d8275")
    readonly property color switchOff: customShellActive ? (mixColor(field, neutralInk, 0.23)) : (
                                                               darkMode ? "#484848" : "#d5d9ca")
    readonly property color knob: darkMode ? "#fffef8" : "#fffef8"
    readonly property color paneFill: orielCustomAccentActive ? (accentSurface(toolbar, 0.45)) : (
                                                                    darkMode ? "#7697C3" :
                                                                               "#91a48c")
    readonly property color paneSelected: orielCustomAccentActive ? (readableOn(orielAccentSeed,
                                                                                toolbar)) : (
                                                                        darkMode ? "#A4C8F6" :
                                                                                   "#68836b")
    readonly property color notice: darkMode ? "#503d30" : "#f0e2cf"
    readonly property color noticeInk: darkMode ? "#f6d4ad" : "#6c442b"
    readonly property color tabTitleIdle: orielCustomTabText ? readableOn(orielTabTextSeed, tabs) :
                                                               orielTabTextSeed
    readonly property color tabTitleActive: orielCustomTabText ? readableOn(orielTabTextSeed,
                                                                            toolbar) :
                                                                 orielTabTextSeed
    readonly property color tabTitleHover: orielCustomTabText ? readableOn(orielTabTextSeed,
                                                                           subtle) : orielTabTextSeed
    readonly property color tabTitleDrag: orielCustomTabText ? readableOn(orielTabTextSeed,
                                                                          listSelected) :
                                                               orielTabTextSeed
    // Chrome-only colors: keep content, settings, vault and sidebar tokens independent.
    function orielSurface(overrideColor, fallback) {
        return /^#[0-9a-fA-F]{6}$/.test(overrideColor) ? Qt.color(overrideColor) : fallback
    }
    readonly property color orielTabsColor: orielSurface(orielTabsOverride, tabs)
    // A custom active-tab color is the shared chrome seed. Explicit overrides
    // for the toolbar or URL field still win; clearing them restores the link.
    readonly property bool orielHasActiveTabOverride: /^#[0-9a-fA-F]{6}$/.test(
                                                          orielActiveTabOverride)
    readonly property color orielToolbarColor: orielSurface(orielToolbarOverride, orielSurface(
                                                                orielActiveTabOverride, toolbar))
    readonly property color orielActiveTabColor: orielSurface(orielActiveTabOverride,
                                                              orielToolbarColor)
    readonly property color orielAddressColor: orielSurface(orielAddressOverride,
                                                            orielHasActiveTabOverride ? mixColor(
                                                                                            orielActiveTabColor,
                                                                                            address, 0.22) :
                                                                                        address)
    readonly property color orielHomeColor: orielSurface(orielHomeOverride, paper)
    readonly property var orielGradientPalette: orielPresetFor(orielPresetKey)
    readonly property var orielGradientLocations: ["frame", "tabs", "toolbar", "home"]
    function orielNormalizeStrength(value, fallback) {
        return typeof value === "number" && Number.isFinite(value) ? Math.max(0, Math.min(1, value)) :
                                                                     fallback
    }
    function orielReadGradientAreas(raw, legacyLocation, legacyStrength) {
        let saved = null
        try {
            saved = JSON.parse(raw)
        } catch (_) {}
        const fallback = orielNormalizeStrength(legacyStrength, 0.70)
        const result = {}
        for (const key of orielGradientLocations) {
            const item = saved && Object.prototype.hasOwnProperty.call(saved, key) ? saved[key] :
                                                                                     null

            result[key] = {
                enabled: item && typeof item.enabled === "boolean" ? item.enabled : key
                                                                     === legacyLocation,
                strength: item ? orielNormalizeStrength(item.strength, fallback) : fallback
            }
        }
        return result
    }
    readonly property var orielGradientConfig: orielReadGradientAreas(orielGradientAreas,
                                                                      orielGradientLocation,
                                                                      orielGradientStrength)
    function orielGradientSelected(location) {
        return orielGradientLocations.indexOf(location) !== -1
                && orielGradientConfig[location].enabled
    }
    function orielAreaStrength(location) {
        return orielGradientLocations.indexOf(location) !== -1
                ? orielGradientConfig[location].strength : 0
    }
    function orielGradientEnabled(location) {
        return !!orielGradientPalette && orielGradientSelected(location) && orielAreaStrength(
                    location) > 0
    }
    function orielLightSurface(base) {
        return luminance(base) >= 0.18
    }
    function orielGradientStop(index, base, location) {
        if (!orielGradientEnabled(location))
            return base
        const strength = orielAreaStrength(location)
        const source = Qt.color(orielGradientPalette.colors[index])
        const c = mixColor(base, source, location === "home" ? strength * 0.16 : strength)
        if (location === "frame" || location === "home")
            return c
        // Guarantee a common foreground across all stops and interpolation.
        if (orielLightSurface(base)) {
            const minChannel = Math.min(c.r, c.g, c.b)
            return minChannel < 0.58 ? mixColor(c, Qt.rgba(1, 1, 1, 1), (0.58 - minChannel) / (1
                                                                                               - minChannel)) :
                                       c
        }
        const maxChannel = Math.max(c.r, c.g, c.b)
        return maxChannel > 0.42 ? Qt.rgba(c.r * 0.42 / maxChannel, c.g * 0.42 / maxChannel, c.b
                                           * 0.42 / maxChannel, 1) : c
    }
    // One finite clock drives the whole gradient. The target model remains
    // immediate (including persistence and settings); these are paint values only.
    readonly property int orielGradientDuration: 520
    property bool orielGradientInteractive: false
    property bool orielGradientReady: false
    property var orielGradientPrevious: null
    property var orielGradientTransition: null
    property real orielGradientProgress: 1
    readonly property bool orielGradientAnimating: orielFrameAnimating || (!
                                                                           !orielGradientTransition
                                                                           && orielGradientProgress
                                                                           < 1)
    // Only the frame follows the perimeter; the other areas keep their original clock.
    readonly property int orielFrameDuration: 950
    property var orielFrameSettled: null
    property var orielFrameTransition: null
    property real orielFrameProgress: 1
    readonly property bool orielFrameAnimating: !!orielFrameTransition
    property NumberAnimation orielFrameClock: NumberAnimation {
        target: paletteTheme
        property: "orielFrameProgress"
        from: 0
        to: 1
        duration: paletteTheme.orielFrameDuration
        easing.type: Easing.OutCubic
        onFinished: paletteTheme.orielFinishFrame()
    }
    function orielRetargetFrame() {
        if (!orielGradientReady)
            return
        const next = orielGradientTargets.frame
        if (!motionEnabled || orielGradientInteractive || !orielFrameSettled) {
            orielCancelFrame()
            return
        }
        // Latest choice wins. Finish a sweep already visible instead of jumping
        // to a spatially uniform palette midway through its path.
        if (orielFrameTransition)
            return
        const old = orielFrameSettled
        if ((!old.enabled && !next.enabled) || orielSameStops(old.stops, next.stops)) {
            orielFrameSettled = next
            return
        }
        orielFrameProgress = 0
        orielFrameTransition = {
            from: old,
            to: next
        }
        orielFrameClock.start()
    }
    function orielFinishFrame() {
        if (!orielFrameTransition)
            return
        orielFrameSettled = orielFrameTransition.to
        orielFrameTransition = null
        orielFrameProgress = 1
        orielRetargetFrame()
    }
    function orielCancelFrame() {
        orielFrameClock.stop()
        orielFrameSettled = orielGradientTargets.frame
        orielFrameTransition = null
        orielFrameProgress = 1
    }
    property NumberAnimation orielGradientClock: NumberAnimation {
        target: paletteTheme
        property: "orielGradientProgress"
        from: 0
        to: 1
        duration: paletteTheme.orielGradientDuration
        // The per-stop phase below applies OutCubic after its spatial delay.
        easing.type: Easing.Linear
        onFinished: paletteTheme.orielGradientTransition = null
    }
    function orielGradientTarget(base, location) {
        return {
            base: base,
            enabled: orielGradientEnabled(location),
            stops: [0, 1, 2, 3, 4].map(function (i) {
                return orielGradientStop(i, base, location)
            })
        }
    }
    readonly property var orielGradientTargets: ({
                                                     frame: orielGradientTarget(shell, "frame"),
                                                     tabs: orielGradientTarget(orielTabsColor,
                                                                               "tabs"),
                                                     toolbar: orielGradientTarget(orielToolbarColor,
                                                                                  "toolbar"),
                                                     home: orielGradientTarget(orielHomeColor,
                                                                               "home")
                                                 })
    function orielSameStops(a, b) {
        return a.every(function (c, i) {
            return c.r === b[i].r && c.g === b[i].g && c.b === b[i].b
        })
    }
    function orielFlowAmount(progress, index) {
        // Left-to-right wave: at most 18% of the duration separates starts.
        // Each stop moves quickly, then decelerates smoothly to zero.
        const delay = index * 0.045
        const t = Math.max(0, Math.min(1, (progress - delay) / (1 - delay)))
        return 1 - Math.pow(1 - t, 3)
    }
    function orielFlowStops(from, to, progress) {
        if (progress <= 0)
            return from
        if (progress >= 1)
            return to
        return from.map(function (c, i) {
            return mixColor(c, to[i], orielFlowAmount(progress, i))
        })
    }
    function orielVisualStops(location, target, transition, progress) {
        const entry = transition && transition[location]
        return entry ? orielFlowStops(entry.from, entry.to, progress) : target[location].stops
    }
    function orielCancelGradientMotion() {
        orielGradientClock.stop()
        orielCancelFrame()
        orielGradientTransition = null
        orielGradientProgress = 1
        orielGradientPrevious = orielGradientTargets
    }
    function orielRetargetGradient() {
        if (!orielGradientReady)
            return
        const next = orielGradientTargets, old = orielGradientPrevious
        if (!old || !motionEnabled || orielGradientInteractive) {
            orielCancelGradientMotion()
            return
        }
        // The preset action updates multiple properties synchronously. Coalesce
        // them into one final frame target, not a detour through a solid color.
        Qt.callLater(orielRetargetFrame)
        const areas = orielGradientLocations.filter(function (k) {
            return k !== "frame"
        })
        const changed = areas.some(function (k) {
            return old[k].enabled !== next[k].enabled || !orielSameStops(old[k].stops,
                                                                         next[k].stops)

        })
        if (!changed) {
            orielGradientPrevious = next
            return
        }
        const transition = {}
        for (const k of areas) {
            const previousEntry = orielGradientTransition && orielGradientTransition[k]
            // Retarget from the actually displayed colors, even mid-flight.
            const from = orielVisualStops(k, old, orielGradientTransition, orielGradientProgress)
            if (!(old[k].enabled || next[k].enabled || previousEntry) || orielSameStops(from,
                                                                                        next[k].stops))
                continue
            // When the underlying chrome changes from light to dark (or vice
            // versa), snap that area rather than transiently lose text contrast.
            // Manual base-color changes on these surfaces remain immediate.
            if (!orielSameStops([old[k].base], [next[k].base]))
                continue
            transition[k] = {
                from: from,
                to: next[k].stops
            }
        }
        orielGradientClock.stop()
        orielGradientPrevious = next
        orielGradientTransition = Object.keys(transition).length ? transition : null
        orielGradientProgress = orielGradientTransition ? 0 : 1
        if (orielGradientTransition)
            orielGradientClock.start()
    }
    onOrielGradientTargetsChanged: orielRetargetGradient()
    onMotionEnabledChanged: if (orielGradientReady && !motionEnabled)
                                orielCancelGradientMotion()
    onOrielGradientInteractiveChanged: if (orielGradientReady && orielGradientInteractive)
                                           orielCancelGradientMotion()
    Component.onCompleted: {
        orielGradientPrevious = orielGradientTargets
        orielFrameSettled = orielGradientTargets.frame
        orielGradientReady = true
    }
    function orielGradientVisible(location) {
        if (location === "frame")
            return orielGradientEnabled(location) || orielFrameAnimating || !!(orielFrameSettled
                                                                               && orielFrameSettled.enabled)
        return orielGradientEnabled(location) || !!(orielGradientTransition
                                                    && orielGradientProgress < 1
                                                    && orielGradientTransition[location])
    }
    readonly property var orielFrameStops: orielFrameSettled ? orielFrameSettled.stops :
                                                               orielGradientTargets.frame.stops
    // Perimeter distances are measured along the inner rectangular opening,
    // with constant coordinates across the rounded-corner patches.
    function orielPerimeterGeometry(w, h, l, t, r, b, radius, lowerRadius) {
        w = Math.max(0, w)
        h = Math.max(0, h)
        l = Math.max(0, Math.min(w, l))
        r = Math.max(l, Math.min(w, r))
        t = Math.max(0, Math.min(h, t))
        b = Math.max(t, Math.min(h, b))
        const cap = Math.min((r - l) / 2, (b - t) / 2)
        const q = Math.max(0, Math.min(radius, cap))
        const qb = Math.max(0, Math.min(lowerRadius === undefined ? radius : lowerRadius, cap))
        const u = r - l - 2 * q, ub = r - l - 2 * qb, v = b - t - q - qb
        return {
            width: w,
            height: h,
            left: l,
            top: t,
            right: r,
            bottom: b,
            radius: q,
            bottomRadius: qb,
            horizontal: u,
            bottomHorizontal: ub,
            vertical: v,
            length: 2 * v + u + ub
        }
    }
    function orielPerimeterClamp(x, max) {
        return Math.max(0, Math.min(max, x))
    }
    function orielPerimeterDistance(side, x, y, g) {
        const u = g.horizontal, v = g.vertical, q = g.radius
        switch (side) {
        case 0:
            return orielPerimeterClamp(g.bottom - g.bottomRadius - y, v)
            // left: up
        case 1:
            return v + orielPerimeterClamp(x - g.left - q, u)
            // top: right
        case 2:
            return v + u + orielPerimeterClamp(y - g.top - q, v)
            // right: down
        default:
            return 2 * v + u + orielPerimeterClamp(g.right - g.bottomRadius - x, g.bottomHorizontal)
            // bottom: left
        }
    }
    function orielPerimeterSmooth(x) {
        const t = Math.max(0, Math.min(1, x))
        return t * t * (3 - 2 * t)
    }
    function orielPerimeterAmount(distance, length, progress) {
        if (progress <= 0)
            return 0
        if (progress >= 1 || length <= 0)
            return 1
        const feather = Math.min(160, length * 0.12)
        const front = progress * (length + feather)
        const wave = orielPerimeterSmooth((front - distance) / feather)
        // A short soft tail at the origin joins the two sides of the seam.
        // The rest of the bottom edge is still painted last.
        const tail = orielPerimeterSmooth(front / feather) * orielPerimeterSmooth((distance
                                                                                   - length
                                                                                   + feather)
                                                                                  / feather)
        return wave + tail - wave * tail
    }
    function orielPerimeterBand(side, g) {
        switch (side) {
        case 0:
            return Qt.rect(0, 0, g.left, g.height)
        case 1:
            return Qt.rect(g.left, 0, g.right - g.left, g.top)
        case 2:
            return Qt.rect(g.right, 0, g.width - g.right, g.height)
        default:
            return Qt.rect(g.left, g.bottom, g.right - g.left, g.height - g.bottom)
        }
    }
    function orielPerimeterMaskStops(side, g, progress) {
        const band = orielPerimeterBand(side, g), vertical = side === 0 || side === 2
        const size = vertical ? band.height : band.width
        if (size <= 0)
            return []
        const origin = vertical ? band.y : band.x
        const horizontalRadius = side === 3 ? g.bottomRadius : g.radius
        const start = vertical ? g.top + g.radius : g.left + horizontalRadius
        const end = vertical ? g.bottom - g.bottomRadius : g.right - horizontalRadius
        // Explicit tangent and front breakpoints make the corner plateaus
        // exact. The finite samples approximate only the soft leading edge.
        const points = [0, 1, (start - origin) / size, (end - origin) / size]
        for (let i = 1; i < 64; ++i)
            points.push(i / 64)
        const feather = Math.min(160, g.length * 0.12), front = progress * (g.length + feather)
        const edgeStart = side === 0 ? 0 : side === 1 ? g.vertical : side === 2 ? g.vertical + g.horizontal :
                                                                                  2 * g.vertical
                                                                                  + g.horizontal
        const boundaries = []
        for (let i = 0; i <= 12; ++i) {
            boundaries.push(front - feather + feather * i / 12)
            boundaries.push(g.length - feather + feather * i / 12)
        }
        for (const distance of boundaries) {
            const along = distance - edgeStart
            const coordinate = side === 0 || side === 3 ? end - along : start + along
            points.push((coordinate - origin) / size)
        }
        const sorted = points.filter(function (p) {
            return p >= 0 && p <= 1
        }).sort(function (a, b) {
            return a - b
        })
        return sorted.filter(function (p, i) {
            return i === 0 || p !== sorted[i - 1]
        }).map(function (p) {
            const x = vertical ? band.x : band.x + p * size
            const y = vertical ? band.y + p * size : band.y
            return {
                position: p,
                alpha: orielPerimeterAmount(orielPerimeterDistance(side, x, y, g), g.length,
                                            progress)
            }
        })
    }
    function orielFrameCornerStops(rotation, g) {
        const entry = orielFrameTransition
        if (!entry)
            return orielFrameStops
        const v = g.vertical, u = g.horizontal
        const s = rotation === 90 ? v + u : rotation === 180 ? 2 * v + u : rotation === 270 ? 0 : v
        const amount = orielPerimeterAmount(s, g.length, orielFrameProgress)
        return entry.from.stops.map(function (c, i) {
            return mixColor(c, entry.to.stops[i], amount)
        })
    }
    readonly property var orielTabsStops: orielVisualStops("tabs", orielGradientTargets,
                                                           orielGradientTransition,
                                                           orielGradientProgress)
    readonly property var orielToolbarStops: orielVisualStops("toolbar", orielGradientTargets,
                                                              orielGradientTransition,
                                                              orielGradientProgress)
    readonly property var orielHomeStops: orielVisualStops("home", orielGradientTargets,
                                                           orielGradientTransition,
                                                           orielGradientProgress)
    function orielFramePaletteAt(stops, position) {
        const p = Math.max(0, Math.min(1, position)) * 4
        const i = Math.min(3, Math.floor(p))
        return mixColor(stops[i], stops[i + 1], p - i)
    }
    function orielFrameColorAt(position) {
        return orielFramePaletteAt(orielFrameStops, position)
    }
    function orielFrameCornerAxis(rotation, left, size, span) {
        switch (rotation) {
        case 90:
            return {
                x1: 0,
                y1: left + size,
                x2: 0,
                y2: left + size - span
            }
        case 180:
            return {
                x1: left + size,
                y1: 0,
                x2: left + size - span,
                y2: 0
            }
        case 270:
            return {
                x1: 0,
                y1: -left,
                x2: 0,
                y2: span - left
            }
        default:
            return {
                x1: -left,
                y1: 0,
                x2: span - left,
                y2: 0
            }
        }
    }
    // Bound the contrast over the entire interval, not just its midpoint.
    // RGB channel extrema on a linear segment bound its relative luminance.
    function orielFrameRegionStyle(start, end) {
        const lo = Math.max(0, Math.min(1, Math.min(start, end)))
        const hi = Math.max(0, Math.min(1, Math.max(start, end)))
        const middle = (lo + hi) / 2
        const incoming = orielFrameTransition ? orielFrameTransition.to.stops : orielFrameStops
        const base = mixColor(orielFrameColorAt(middle), orielFramePaletteAt(incoming, middle),
                              orielFrameTransition ? orielFrameProgress : 0)
        const points = [lo]
        for (let i = 1; i < 4; ++i)
            if (i / 4 > lo && i / 4 < hi)
                points.push(i / 4)
        points.push(hi)
        let low = 1, high = 0
        for (let i = 1; i < points.length; ++i) {
            // Every pixel is a convex RGB blend of the old and new gradients.
            // Bound both endpoints of both palettes within each small interval.
            const a = orielFrameColorAt(points[i - 1]), b = orielFrameColorAt(points[i])
            const c = orielFramePaletteAt(incoming, points[i - 1]), d = orielFramePaletteAt(incoming,
                                                                                            points[i])
            for (let j = 0; j < 8; ++j) {
                const u = mixColor(a, b, j / 8), v = mixColor(a, b, (j + 1) / 8)
                const m = mixColor(c, d, j / 8), n = mixColor(c, d, (j + 1) / 8)
                low = Math.min(low, luminance(Qt.rgba(Math.min(u.r, v.r, m.r, n.r), Math.min(u.g,
                                                                                             v.g, m.g, n.g),
                                                      Math.min(u.b, v.b, m.b, n.b), 1)))
                high = Math.max(high, luminance(Qt.rgba(Math.max(u.r, v.r, m.r, n.r), Math.max(u.g,
                                                                                               v.g, m.g, n.g),
                                                        Math.max(u.b, v.b, m.b, n.b), 1)))
            }
        }
        const black = Qt.rgba(0, 0, 0, 1), white = Qt.rgba(1, 1, 1, 1)
        const blackScore = (low + 0.05) / 0.05, whiteScore = 1.05 / (high + 0.05)
        if (Math.max(blackScore, whiteScore) >= 4.55)
            return {
                base: base,
                ink: blackScore >= whiteScore ? black : white,
                backing: false
            }
        // Rare mixed-luminance range: use a local backing for text/buttons,
        // never repaint the entire rail or header with a solid rectangle.
        return {
            base: base,
            ink: readableOn(luminance(base) >= 0.18 ? black : white, base),
            backing: true
        }
    }
    function orielChromeInk(base, location, preferred) {
        if (orielGradientVisible(location))
            return orielLightSurface(base) ? Qt.rgba(0, 0, 0, 1) : Qt.rgba(1, 1, 1, 1)
        return readableOn(preferred, base)
    }
    readonly property color orielTabsInk: orielChromeInk(orielTabsColor, "tabs", ink)
    readonly property color orielToolbarInk: orielChromeInk(orielToolbarColor, "toolbar", ink)
    readonly property color orielAddressInk: readableOn(ink, orielAddressColor)
    readonly property color orielIdleTabTitle: orielChromeInk(orielTabsColor, "tabs",
                                                              orielTabTextSeed)
    readonly property color orielActiveTabTitle: readableOn(orielTabTextSeed, orielActiveTabColor)
    readonly property int sidebarWidth: 196
    readonly property int tabHeight: 40
    readonly property int toolbarHeight: 48
}
