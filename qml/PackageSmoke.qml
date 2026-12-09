pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import "UiText.js" as UiText
import Oriel.Appearance 1.0
import QtWebEngine

Item {
    id: smoke
    required property var app
    readonly property var args: Qt.application.arguments
    readonly property string testUrl: args[args.indexOf("--oriel-package-smoke-test") + 1] || ""
    readonly property string testDownloadDirectory: args[args.indexOf("--oriel-package-smoke-test") + 2] || ""
    property int phase: 0
    property int ticks: 0

    function findVisualItem(parent, name) {
        if (!parent)
            return null
        if (parent.objectName === name)
            return parent
        const children = parent.children || []
        for (let i = 0; i < children.length; ++i) {
            const item = findVisualItem(children[i], name)
            if (item)
                return item
        }
        return null
    }
    Menu {
        id: casementMenuProbe
    }
    ToolTip {
        id: casementTipProbe
    }
    function checkFrameGeometry() {
        if (!casementMenuProbe.background || casementMenuProbe.background.radius !== 12 || !casementTipProbe.background || casementTipProbe.background.radius !== 9) {
            fail("Casement menu and tooltip style unavailable")
            return false
        }
        const header = app.header
        const profile = findVisualItem(header, "orielFrameProfile")
        const content = findVisualItem(app.contentItem, "orielRoundedContent")
        if (!header || !profile || !content) {
            fail("missing frame header or rounded content")
            return false
        }
        if (content.width <= 0 || content.height <= 0 || profile.width <= 0 || profile.height <= 0)
            return false
        const pos = profile.mapToItem(null, 0, 0)
        const body = content.mapToItem(null, 0, 0)
        if (!profile.visible || !profile.enabled || pos.x < 0 || pos.x + profile.width > app.width + 1 || pos.y < -1 || pos.y + profile.height > body.y + 1) {
            fail("profile is not inside the top frame")
            return false
        }
        const corners = content.children.filter(function (item) {
            return item.objectName === "orielFrameCorner"
        })
        if (corners.length !== 4 || corners.some(function (item) {
            const expected = item.rotation === 180 || item.rotation === 270 ? content.lowerCornerRadius : content.radius
            return !item.visible || Math.abs(item.width - expected) > 1 || Math.abs(item.height - expected) > 1
        })) {
            fail("four rounded corners unavailable")
            return false
        }
        const rotations = corners.map(function (item) {
            return item.rotation
        }).sort(function (a, b) {
            return a - b
        })
        if (rotations.join(",") !== "0,90,180,270") {
            fail("corner orientation mismatch")
            return false
        }
        if (Qt.platform.os === "osx" && Math.abs(content.lowerCornerRadius - Math.min(content.radius, 7)) > 0.01) {
            fail("lower corner inset does not match the nominal frame rim")
            return false
        }
        const box = findVisualItem(content, "orielAddressBox")
        const bookmark = findVisualItem(content, "orielAddressBookmark")
        const field = findVisualItem(content, "orielAddressInput")
        if (!box || !bookmark || !field || bookmark.parent !== box || bookmark.selected || bookmark.x < 2 || bookmark.y < 2 || bookmark.x + bookmark.width > box.width - 2 || bookmark.y + bookmark.height > box.height - 2) {
            fail("bookmark highlight exceeds the address surface")
            return false
        }
        console.log("ORIEL_FRAME_GEOMETRY_SMOKE_OK_v1")
        return true
    }

    function testLoginChannel(view) {
        phase = 7
        view.runJavaScript("typeof qt === 'undefined' || !qt.webChannelTransport", WebEngineScript.MainWorld, function (isolated) {
            if (isolated !== true) {
                smoke.fail("password channel visible in website world")
                return
            }
            view.runJavaScript("(()=>{if(typeof QWebChannel!=='function'||typeof qt==='undefined'||!qt.webChannelTransport)return false;new QWebChannel(qt.webChannelTransport,c=>{const names=Object.keys(c.objects);globalThis.__orielLoginChannelSmoke=names.length===1&&names[0]==='orielLoginCandidate'&&typeof c.objects.orielLoginCandidate.submitFrameCandidate==='function'});return true})()", WebEngineScript.UserWorld, function (ready) {
                if (ready !== true) {
                    smoke.fail("isolated password channel unavailable")
                    return
                }
                smoke.phase = 8
            })
        })
    }
    Timer {
        interval: 200
        repeat: true
        running: smoke.phase === 8
        onTriggered: {
            const view = smoke.app.activeWebView
            if (!view) {
                smoke.fail("test view disappeared")
                return
            }
            smoke.phase = 9
            view.runJavaScript("globalThis.__orielLoginChannelSmoke", WebEngineScript.UserWorld, function (result) {
                if (result === undefined || result === null) {
                    smoke.phase = 8
                    return
                }
                if (result !== true) {
                    smoke.fail("unexpected published password channel objects")
                    return
                }
                smoke.testFrameApi(view)
            })
        }
    }

    property bool frameProbeStarted: false
    property bool frameProbeBusy: false
    function testFrameApi(view) {
        frameProbeStarted = true
        // The existing isolated local HTTP fixture needs no certificate or
        // security exception. Verify the actual frame API and reject HTTP.
        view.runJavaScript("(()=>{const f=document.createElement('iframe');f.name='oriel-password-frame-probe';f.src='/watch?full=1';f.style.cssText='width:200px;height:80px';document.body.appendChild(f);return true})()", WebEngineScript.MainWorld, function (ok) {
            if (ok !== true)
                smoke.fail("cannot create native frame probe")
        })
    }
    Timer {
        interval: 200
        repeat: true
        running: smoke.phase === 9 && smoke.frameProbeStarted
        onTriggered: {
            if (smoke.frameProbeBusy)
                return
            const view = smoke.app.activeWebView
            if (!view || view.loading)
                return
            const main = view.mainFrame
            if (!main || !main.isValid || !main.isMainFrame) {
                smoke.fail("main frame API unavailable")
                return
            }
            const children = main.children
            if (!children || !children.length)
                return
            var frame = null
            for (var i = 0; i < children.length; ++i) {
                const child = children[i]
                if (child.isValid && !child.isMainFrame && child.url.toString() === smoke.testUrl + "watch?full=1") {
                    frame = child
                    break
                }
            }
            if (!frame)
                return
            smoke.frameProbeBusy = true
            frame.runJavaScript("(()=>{globalThis.__orielFrameProbe='isolated';return document.getElementById('oriel-probe')?.textContent==='Oriel-renderer-ready'&&typeof globalThis.__orielPasswordAgent==='undefined'})()", WebEngineScript.UserWorld, function (ok) {
                if (ok !== true) {
                    smoke.fail("native frame JS or HTTP exclusion failed")
                    return
                }
                frame.runJavaScript("typeof globalThis.__orielFrameProbe==='undefined'", WebEngineScript.MainWorld, function (isolated) {
                    if (isolated !== true) {
                        smoke.fail("frame user world not isolated")
                        return
                    }
                    view.runJavaScript("document.querySelector('iframe[name=oriel-password-frame-probe]')?.remove()", WebEngineScript.MainWorld, function (_) {
                        console.log("ORIEL_PASSWORD_FRAME_SMOKE_OK_v1")
                        smoke.testPersonalization()
                    })
                })
            })
        }
    }

    property int personalizationTicks: 0
    property string originalPreview: ""
    Loader {
        id: personalizationProbe
        active: smoke.phase >= 10
        width: 1024
        height: 600
        opacity: 0
        sourceComponent: Component {
            SettingsPage {
                app: smoke.app
            }
        }
    }
    property string replicaEdited: ""
    Loader {
        id: replicaProbe
        active: smoke.phase >= 10 && smoke.phase <= 14
        width: 760
        height: 440
        visible: false
        sourceComponent: Component {
            CasementReplica {
                theme: smoke.app.theme
                labelFor: function (key) {
                    return key
                }
                selectedTarget: smoke.replicaEdited
                onEditRequested: function (key) {
                    smoke.replicaEdited = key
                }
            }
        }
    }
    function checkReplica() {
        const item = replicaProbe.item
        if (!item || replicaProbe.status !== Loader.Ready)
            return false
        const keys = ["frame", "tabs", "active", "toolbar", "address", "shade", "wallpaper", "home"]
        const parts = keys.map(function (key) {
            return findVisualItem(item, "orielStudioRegion_" + key)
        })
        if (parts.some(function (part) {
            return !part || part.width <= 0 || part.height <= 0
        })) {
            fail("missing clickable replica region")
            return false
        }
        const tabs = parts[1], active = parts[2], toolbar = parts[3], address = parts[4]
        const shade = parts[5], wallpaper = parts[6], home = parts[7]
        const theme = smoke.app.theme
        const colors = [theme.shell, theme.orielTabsColor, theme.orielActiveTabColor, theme.orielToolbarColor, theme.orielAddressColor, theme.wallpaperShade, theme.orielHomeColor, theme.orielHomeColor]
        if (Math.abs(active.x - item.contentX) > 0.1 || Math.abs(active.y - tabs.y) > 0.1 || Math.abs(active.height - tabs.height) > 0.1 || Math.abs(active.y + active.height - toolbar.y) > 0.1 || Math.abs(tabs.x - (active.x + active.width - item.activeBend)) > 0.1 || address.x <= toolbar.x || address.x + address.width >= toolbar.x + toolbar.width || address.y <= toolbar.y || address.y + address.height >= toolbar.y + toolbar.height || shade.x < wallpaper.x || shade.y < wallpaper.y || shade.x + shade.width > wallpaper.x + wallpaper.width || shade.y + shade.height > wallpaper.y + wallpaper.height || Math.abs(toolbar.y + toolbar.height - wallpaper.y) > 0.1 || Math.abs(wallpaper.y + wallpaper.height - home.y) > 0.1 || parts.some(function (part, index) {
            return !part.containmentMask || theme.colorHex(part.surfaceColor) !== theme.colorHex(colors[index])
        })) {
            fail("colored replica alignment, live palette or direct editing geometry")
            return false
        }
        for (let i = 0; i < keys.length; ++i) {
            replicaEdited = ""
            parts[i].clicked()
            if (replicaEdited !== keys[i] || !parts[i].selected) {
                fail("replica editor routing or selected surface: " + keys[i])
                return false
            }
        }
        console.log("ORIEL_STUDIO_REPLICA_SMOKE_OK_v1")
        return true
    }
    Theme {
        id: nightProbe
        darkMode: true
        customShellColor: "#C5CBD4"
        orielAccentOverride: "#C5CBD4"
    }
    Theme {
        id: defaultNightProbe
        darkMode: true
    }
    Theme {
        id: clayProbe
        customShellColor: "#AD573B"
        orielAccentOverride: "#AD573B"
        orielTabTextOverride: "#AD573B"
        orielShadeOverride: "#301811"
        orielShadeOpacity: 0.80
    }
    Theme {
        id: gradientMotionProbe
        orielPresetKey: "electric-dream"
        customShellColor: "#4361EE"
        orielGradientAreas: '{"frame":{"enabled":true,"strength":0.8},"tabs":{"enabled":true,"strength":0.6},"toolbar":{"enabled":true,"strength":0.5},"home":{"enabled":true,"strength":0.4}}'
    }
    property bool gradientMotionPassed: false
    property var perimeterSaved: null
    function startPerimeterPaintProbe() {
        const t = app.theme
        perimeterSaved = {
            preset: app.orielColorPreset,
            frame: app.frameColorOverride,
            areas: app.orielGradientAreas
        }
        t.orielCancelFrame()
        const preset = t.orielPresetFor(app.orielColorPreset === "electric-dream" ? "midnight-bloom" : "electric-dream")
        app.background.perimeterPaintMask = 0
        app.frameColorOverride = preset.frame
        app.orielColorPreset = preset.key
        app.orielSetGradientArea("frame", true, 0.8)
        t.orielRetargetFrame()
        return t.orielFrameAnimating
    }
    function restorePerimeterPaintProbe() {
        if (!perimeterSaved)
            return
        app.frameColorOverride = perimeterSaved.frame
        app.orielColorPreset = perimeterSaved.preset
        app.orielGradientAreas = perimeterSaved.areas
        app.theme.orielCancelFrame()
        perimeterSaved = null
    }
    Timer {
        interval: 80
        repeat: true
        running: smoke.phase >= 15 && !smoke.gradientMotionPassed
        onTriggered: {
            if (gradientMotionProbe.orielGradientAnimating || smoke.app.theme.orielFrameAnimating)
                return
            if (smoke.perimeterSaved) {
                const mask = smoke.app.background.perimeterPaintMask
                smoke.restorePerimeterPaintProbe()
                if (mask !== 15) {
                    smoke.fail("perimeter Canvas paint missing an edge: " + mask)
                    return
                }
            }
            const target = gradientMotionProbe.orielGradientTargets
            if (!gradientMotionProbe.orielSameStops(gradientMotionProbe.orielFrameStops, target.frame.stops) || !gradientMotionProbe.orielSameStops(gradientMotionProbe.orielTabsStops, target.tabs.stops) || !gradientMotionProbe.orielSameStops(gradientMotionProbe.orielToolbarStops, target.toolbar.stops) || !gradientMotionProbe.orielSameStops(gradientMotionProbe.orielHomeStops, target.home.stops)) {
                smoke.fail("gradient motion did not settle at target")
                return
            }
            smoke.gradientMotionPassed = true
            console.log("ORIEL_GRADIENT_MOTION_SMOKE_OK_v1")
            console.log("ORIEL_PERIMETER_FLOW_SMOKE_OK_v1")
        }
    }
    function checkIndependentColors() {
        const t = app.theme
        const old = t.orielLegacyColors("#AD573B", "")
        const presetOld = t.orielLegacyColors("#4361EE", "electric-dream")
        const stock = t.orielLegacyColors("", "")
        if (old.accent !== "#AD573B" || old.tabText !== "#AD573B" || old.shade !== "#301811" || old.opacity !== 0.80 || presetOld.accent !== "#F15BB5" || stock.accent !== "" || stock.shade !== "" || Math.abs(stock.opacity - 180 / 255) > 0.001) {
            fail("independent colors migration")
            return false
        }
        const saved = [app.frameColorOverride, app.orielAccentOverride, app.orielTabTextOverride, app.orielShadeOverride, app.orielShadeEnabled, app.orielShadeOpacity]
        let ok = true
        try {
            app.orielSetChromeOverride("accent", "#527A60")
            app.orielSetChromeOverride("tabText", "#62468F")
            app.orielSetChromeOverride("shade", "#123456")
            app.orielShadeEnabled = true
            app.orielShadeOpacity = 0.61
            app.frameColorOverride = "#BB4488"
            ok = t.colorHex(t.orielAccentSeed) === "#527A60" && t.colorHex(t.orielTabTextSeed) === "#62468F" && t.colorHex(t.wallpaperShade) === "#123456" && Math.abs(t.wallpaperShadeStart.a - 0.61) < 0.01 && t.orielShadeEnabled
            const shadeColor = t.colorHex(t.wallpaperShade)
            app.orielShadeEnabled = false
            app.orielSetChromeOverride("tabText", "#335577")
            app.orielSetChromeOverride("accent", "#995533")
            ok = ok && !t.orielShadeEnabled && t.colorHex(t.wallpaperShade) === shadeColor && Math.abs(app.orielShadeOpacity - 0.61) < 0.001
            app.orielShadeEnabled = true
            ok = ok && t.orielShadeEnabled && t.colorHex(t.wallpaperShade) === shadeColor && Math.abs(t.wallpaperShadeStart.a - 0.61) < 0.01
            app.orielPreviewTarget = "shade"
            app.orielPreviewColor = "#987654"
            ok = ok && t.colorHex(t.wallpaperShade) === "#987654" && app.orielShadeOverride === "#123456"
            app.orielClearChromePreview()
            ok = ok && t.colorHex(t.wallpaperShade) === "#123456"
        } finally {
            app.orielClearChromePreview()
            app.frameColorOverride = saved[0]
            app.orielAccentOverride = saved[1]
            app.orielTabTextOverride = saved[2]
            app.orielShadeOverride = saved[3]
            app.orielShadeEnabled = saved[4]
            app.orielShadeOpacity = saved[5]
        }
        if (!ok) {
            fail("independent frame/accent/tab text/shade and toggle retention")
            return false
        }
        console.log("ORIEL_INDEPENDENT_APPEARANCE_SMOKE_OK_v1")
        return true
    }
    function testPersonalization() {
        originalPreview = app.frameColorPreview
        phase = 10
    }
    Timer {
        interval: 200
        repeat: true
        running: smoke.phase >= 10 && smoke.phase <= 14
        onTriggered: {
            ++smoke.personalizationTicks
            const page = personalizationProbe.item
            if (smoke.personalizationTicks > 45) {
                const card = page && page.sectionCards ? page.sectionCards[page.currentSection] : null
                const diagnostic = JSON.stringify({
                    phase: smoke.phase,
                    loader: personalizationProbe.status,
                    section: page ? page.currentSection : -1,
                    pageWidth: page ? page.width : 0,
                    cardWidth: card ? card.width : 0,
                    cardY: card ? card.y : -1
                })
                smoke.app.frameColorPreview = smoke.originalPreview
                smoke.fail("settings personalization/navigation timeout: " + diagnostic)
                return
            }
            if (personalizationProbe.status === Loader.Error) {
                smoke.fail("settings page failed to load")
                return
            }
            if (!page || personalizationProbe.status !== Loader.Ready)
                return
            if (smoke.phase === 10) {
                if (!page.sectionCards || page.sectionCards.length !== 8 || !page.wideContents)
                    return
                // Categories share the available workspace. The old endless
                // stack and its increasing card y-coordinates are intentional removals.
                if (!page.sectionCards.every(function (card) {
                    return !!card
                }) || page.currentSection !== 0 || page.sectionCards[0].y !== 0 || page.sectionCards[0].width < page.width - 290)
                    return
                if (replicaProbe.status === Loader.Error) {
                    smoke.fail("replica failed to load")
                    return
                }
                if (!smoke.checkReplica())
                    return
                // Migrated accents retain their former color without following the frame.
                // The stock dark palette and sidebar contrast are still protected.
                if (defaultNightProbe.colorHex(defaultNightProbe.accent) !== "#94BDF2" || nightProbe.colorHex(nightProbe.accent) !== "#C5CBD4" || nightProbe.colorHex(nightProbe.shell) !== "#C5CBD4" || nightProbe.contrastRatio(nightProbe.accent, nightProbe.tabs) < 4.5 || nightProbe.contrastRatio(nightProbe.sidebarText, nightProbe.shell) < 4.5 || clayProbe.colorHex(clayProbe.accent) !== "#AD573B" || clayProbe.colorHex(clayProbe.wallpaperShade) !== "#301811" || clayProbe.contrastRatio(clayProbe.accent, clayProbe.toolbar) < 4.5 || clayProbe.contrastRatio(clayProbe.selectionFill, clayProbe.selectionText) < 4.5) {
                    smoke.fail("independent accent, default palette, wallpaper shade or contrast mismatch")
                    return
                }
                if (!smoke.checkIndependentColors())
                    return
                smoke.app.frameColorPreview = "#192D49"
                smoke.phase = 11
            } else if (smoke.phase === 11) {
                if (smoke.app.theme.colorHex(smoke.app.theme.shell) !== "#192D49")
                    return
                page.jumpTo(6)
                smoke.phase = 12
            } else if (smoke.phase === 12) {
                if (page.currentSection !== 6 || page.sectionCards[6].y !== 0 || page.sectionCards[6].width < page.width - 290)
                    return
                personalizationProbe.width = 590
                smoke.phase = 13
            } else if (smoke.phase === 13) {
                if (page.wideContents)
                    return
                page.jumpTo(7)
                smoke.phase = 14
            } else if (smoke.phase === 14) {
                if (page.currentSection === 7) {
                    if (page.sectionCards[7].y !== 0 || page.sectionCards[7].width < page.width - 30)
                        return
                    page.jumpTo(1)
                    return
                }
                // The inline editor is created only for Personalization.
                if (page.currentSection !== 1 || !page.framePalette)
                    return
                const oldOverride = smoke.app.frameColorOverride
                const oldPreset = smoke.app.orielColorPreset
                const oldWallpaper = smoke.app.homeWallpaper
                const oldTheme = smoke.app.colorTheme
                // Exercise the real settings action. Selecting a frame preset must not
                // overwrite the independently selected accent or wallpaper shading.
                const independentAccent = smoke.app.theme.colorHex(smoke.app.theme.orielAccentSeed)
                const independentShade = smoke.app.theme.colorHex(smoke.app.theme.wallpaperShade)
                for (const preset of smoke.app.theme.orielColorPresets) {
                    if (!page.applyColorPreset(preset.key) || smoke.app.orielColorPreset !== preset.key || smoke.app.homeWallpaper !== oldWallpaper || smoke.app.colorTheme !== oldTheme || smoke.app.theme.colorHex(smoke.app.theme.shell) !== preset.frame || smoke.app.theme.colorHex(smoke.app.theme.orielAccentSeed) !== independentAccent || smoke.app.theme.colorHex(smoke.app.theme.wallpaperShade) !== independentShade || smoke.app.theme.contrastRatio(smoke.app.theme.accent, smoke.app.theme.darkMode ? smoke.app.theme.tabs : smoke.app.theme.toolbar) < 4.5 || smoke.app.theme.contrastRatio(smoke.app.theme.selectionFill, smoke.app.theme.selectionText) < 4.5) {
                        smoke.fail("gradient preset activation or contrast")
                        return
                    }
                }
                page.applyFrameColor("#123456")
                if (smoke.app.orielColorPreset !== "aurora-night" || smoke.app.theme.colorHex(smoke.app.theme.orielAccentSeed) !== independentAccent || smoke.app.theme.colorHex(smoke.app.theme.wallpaperShade) !== independentShade) {
                    smoke.fail("manual frame color changed independent accents or shade")
                    return
                }
                smoke.app.frameColorOverride = oldOverride
                smoke.app.orielColorPreset = oldPreset
                smoke.app.homeWallpaper = oldWallpaper
                smoke.app.colorTheme = oldTheme
                const oldLocation = smoke.app.orielGradientLocation
                const oldStrength = smoke.app.orielGradientStrength
                const oldAreas = smoke.app.orielGradientAreas
                const locations = ["frame", "tabs", "toolbar", "home"]
                smoke.app.orielColorPreset = "electric-dream"
                // Migration must preserve the old single-location settings, including none.
                smoke.app.orielGradientAreas = ""
                smoke.app.orielGradientStrength = 0.65
                for (const location of ["none"].concat(locations)) {
                    smoke.app.orielGradientLocation = location
                    const count = locations.filter(function (k) {
                        return smoke.app.theme.orielGradientEnabled(k)
                    }).length
                    if (count !== (location === "none" ? 0 : 1)) {
                        smoke.fail("legacy gradient migration")
                        return
                    }
                    if (smoke.app.theme.orielAreaStrength("frame") !== 0.65) {
                        smoke.fail("legacy gradient strength")
                        return
                    }
                }
                // The frame gradient belongs to the window background and the
                // sidebar must reveal that same surface, not repaint the shell.
                smoke.app.orielSetGradientArea("frame", true, 0.8)
                const canvas = smoke.app.background
                const rail = smoke.findVisualItem(smoke.app.contentItem, "orielFrameSidebar")
                const profile = smoke.findVisualItem(smoke.app.header, "orielFrameProfile")
                if (!canvas || canvas.objectName !== "orielFrameCanvas" || !canvas.gradient || !rail || rail.color.a !== 0 || !rail.frameRegionStyle || !profile || !profile.frameRegionStyle) {
                    smoke.fail("continuous window frame gradient unavailable")
                    return
                }
                const ft = smoke.app.theme
                if (ft.colorHex(ft.orielFrameColorAt(0)) !== ft.colorHex(ft.orielFrameStops[0]) || ft.colorHex(ft.orielFrameColorAt(1)) !== ft.colorHex(ft.orielFrameStops[4])) {
                    smoke.fail("frame gradient endpoints mismatch")
                    return
                }
                const frameContent = smoke.findVisualItem(smoke.app.contentItem, "orielRoundedContent")
                const frameCorners = frameContent ? frameContent.children.filter(function (c) {
                    return c.objectName === "orielFrameCorner"
                }) : []
                if (frameCorners.length !== 4 || frameCorners.some(function (c) {
                    return !c.frameAxis || c.frameSpan <= 0
                })) {
                    smoke.fail("frame gradient corner mapping missing")
                    return
                }
                console.log("ORIEL_CONTINUOUS_FRAME_SMOKE_OK_v1")
                // Every subset is independently selectable via the settings actions.
                for (let mask = 0; mask < 16; ++mask) {
                    smoke.app.orielDisableGradients()
                    for (let i = 0; i < locations.length; ++i)
                        smoke.app.orielSetGradientArea(locations[i], !!(mask & (1 << i)), (i + 1) / 4)
                    for (let i = 0; i < locations.length; ++i) {
                        const key = locations[i]
                        if (smoke.app.theme.orielGradientEnabled(key) !== !!(mask & (1 << i)) || smoke.app.theme.orielAreaStrength(key) !== (i + 1) / 4) {
                            smoke.fail("independent gradient areas")
                            return
                        }
                    }
                }
                smoke.app.orielSetGradientArea("tabs", false, undefined)
                if (smoke.app.theme.orielGradientEnabled("tabs") || !smoke.app.theme.orielGradientEnabled("frame") || !smoke.app.theme.orielGradientEnabled("toolbar") || !smoke.app.theme.orielGradientEnabled("home") || smoke.app.theme.orielAreaStrength("tabs") !== 0.5) {
                    smoke.fail("gradient toggle isolation")
                    return
                }
                smoke.app.orielSetGradientArea("tabs", true, 0)
                if (!smoke.app.theme.orielGradientSelected("tabs") || smoke.app.theme.orielGradientEnabled("tabs")) {
                    smoke.fail("zero gradient intensity")
                    return
                }
                smoke.app.orielSetGradientArea("tabs", undefined, 0.5)
                if (!smoke.app.theme.orielGradientEnabled("tabs")) {
                    smoke.fail("gradient intensity recovery")
                    return
                }
                if (smoke.app.homeWallpaper !== oldWallpaper) {
                    smoke.fail("gradient modified wallpaper")
                    return
                }
                for (const entry of [
                    {
                        key: "tabs",
                        value: "#FFCC22"
                    },
                    {
                        key: "active",
                        value: "#112233"
                    },
                    {
                        key: "toolbar",
                        value: "#F0EEDD"
                    },
                    {
                        key: "address",
                        value: "#003355"
                    },
                    {
                        key: "home",
                        value: "#7E315B"
                    }
                ]) {
                    const old = smoke.app.orielChromeOverride(entry.key)
                    smoke.app.orielSetChromeOverride(entry.key, entry.value)
                    if (smoke.app.orielChromeOverride(entry.key) !== entry.value) {
                        smoke.fail("chrome color persistence")
                        return
                    }
                    smoke.app.orielSetChromeOverride(entry.key, old)
                }
                const savedHome = smoke.app.orielChromeOverride("home")
                const savedHomeWallpaper = smoke.app.homeWallpaper
                smoke.app.orielSetChromeOverride("home", "#234567")
                if (smoke.app.theme.colorHex(smoke.app.theme.orielHomeColor) !== "#234567" || smoke.app.homeWallpaper !== savedHomeWallpaper) {
                    smoke.fail("home color isolation")
                    return
                }
                smoke.app.orielPreviewTarget = "home"
                smoke.app.orielPreviewColor = "#ABCDEF"
                if (smoke.app.theme.colorHex(smoke.app.theme.orielHomeColor) !== "#ABCDEF" || smoke.app.orielChromeOverride("home") !== "#234567") {
                    smoke.fail("home color preview")
                    return
                }
                smoke.app.orielClearChromePreview()
                smoke.app.orielSetChromeOverride("home", savedHome)
                // The active-tab seed drives both address surfaces unless an independent
                // override is explicitly set. Preview must not mutate persisted colors.
                const chromeSaved = ["active", "toolbar", "address"].map(function (key) {
                    return {
                        key: key,
                        value: smoke.app.orielChromeOverride(key)
                    }
                })
                for (const entry of chromeSaved)
                    smoke.app.orielSetChromeOverride(entry.key, "")
                const ct = smoke.app.theme
                for (const seed of ["#112233", "#FFDD88"]) {
                    smoke.app.orielSetChromeOverride("active", seed)
                    const expectedField = ct.mixColor(Qt.color(seed), ct.address, 0.22)
                    if (ct.colorHex(ct.orielActiveTabColor) !== seed || ct.colorHex(ct.orielToolbarColor) !== seed || ct.colorHex(ct.orielAddressColor) !== ct.colorHex(expectedField) || ct.contrastRatio(ct.orielAddressInk, ct.orielAddressColor) < 4.5 || ct.contrastRatio(ct.orielActiveTabTitle, ct.orielActiveTabColor) < 4.5) {
                        smoke.fail("active tab / address color link")
                        return
                    }
                }
                smoke.app.orielSetChromeOverride("toolbar", "#225577")
                smoke.app.orielSetChromeOverride("address", "#FFEECC")
                if (ct.colorHex(ct.orielToolbarColor) !== "#225577" || ct.colorHex(ct.orielAddressColor) !== "#FFEECC" || ct.colorHex(ct.orielActiveTabColor) !== "#FFDD88") {
                    smoke.fail("explicit chrome override precedence")
                    return
                }
                smoke.app.orielSetChromeOverride("toolbar", "")
                smoke.app.orielSetChromeOverride("address", "")
                smoke.app.orielPreviewTarget = "active"
                smoke.app.orielPreviewColor = "#446688"
                if (ct.colorHex(ct.orielToolbarColor) !== "#446688" || smoke.app.orielChromeOverride("active") !== "#FFDD88") {
                    smoke.fail("linked color preview persistence")
                    return
                }
                smoke.app.orielClearChromePreview()
                if (ct.colorHex(ct.orielToolbarColor) !== "#FFDD88") {
                    smoke.fail("linked preview reset")
                    return
                }
                for (const entry of chromeSaved)
                    smoke.app.orielSetChromeOverride(entry.key, entry.value)
                console.log("ORIEL_ACTIVE_CHROME_COLOR_SMOKE_OK_v1")
                smoke.app.orielGradientLocation = oldLocation
                smoke.app.orielGradientStrength = oldStrength
                smoke.app.orielGradientAreas = oldAreas
                smoke.app.orielColorPreset = oldPreset
                console.log("ORIEL_GRADIENT_PRESETS_SMOKE_OK_v1")
                const savedStudio = smoke.app.orielStudioColors
                const savedStudioFrame = smoke.app.frameColorOverride
                smoke.app.orielStudioColors = JSON.stringify(["#112233", "#224466", "#6688AA", "#AABBCC"])
                if (!page.applyColorPreset("casement-studio") || smoke.app.theme.orielGradientPalette.colors.length !== 5 || smoke.app.theme.orielStudioPalette[0] !== "#112233" || smoke.app.theme.orielStudioPalette[3] !== "#AABBCC") {
                    smoke.fail("Casement Studio palette unavailable")
                    return
                }
                smoke.app.orielSetStudioColor(1, "#123456", true)
                if (smoke.app.theme.orielStudioPalette[1] !== "#123456" || JSON.parse(smoke.app.orielStudioColors)[1] !== "#224466") {
                    smoke.fail("Casement Studio preview persisted prematurely")
                    return
                }
                smoke.app.orielSetStudioColor(1, "#123456", false)
                if (JSON.parse(smoke.app.orielStudioColors)[1] !== "#123456" || smoke.app.orielStudioPreview !== "") {
                    smoke.fail("Casement Studio color commit failed")
                    return
                }
                smoke.app.orielSetStudioColor(0, "invalid", false)
                if (JSON.parse(smoke.app.orielStudioColors)[0] !== "#112233") {
                    smoke.fail("Casement Studio accepted invalid color")
                    return
                }
                smoke.app.orielStudioColors = savedStudio
                smoke.app.frameColorOverride = savedStudioFrame
                smoke.app.orielColorPreset = oldPreset
                page.orielColorTarget = "frame"
                console.log("ORIEL_CASEMENT_STUDIO_SMOKE_OK_v1")
                const picker = page.framePalette
                if (!picker) {
                    smoke.fail("visual color palette missing")
                    return
                }
                picker.beginChoice("test")
                picker.hue = 0.5
                picker.saturation = 1
                picker.brightness = 1
                picker.flushPreview()
                if (smoke.app.frameColorPreview !== "#00FFFF" || smoke.app.frameColorOverride !== oldOverride) {
                    smoke.fail("color palette preview or premature persistence")
                    return
                }
                picker.finishChoice()
                if (smoke.app.frameColorOverride !== "#00FFFF" || smoke.app.frameColorPreview !== "") {
                    smoke.fail("color palette commit")
                    return
                }
                smoke.app.frameColorOverride = oldOverride
                smoke.app.orielColorPreset = oldPreset
                smoke.app.frameColorPreview = smoke.originalPreview
                console.log("ORIEL_PERSONALIZATION_SMOKE_OK_v1")
                const motion = gradientMotionProbe
                const initial = motion.orielFrameStops
                motion.customShellColor = "#2A1650"
                motion.orielPresetKey = "midnight-bloom"
                motion.orielRetargetFrame()
                // flush the coalesced target in this synchronous probe
                if (!motion.orielGradientAnimating || !motion.orielFrameAnimating || !motion.orielSameStops(initial, motion.orielFrameStops) || !motion.orielGradientTransition || Object.keys(motion.orielGradientTransition).length !== 3) {
                    smoke.fail("gradient motion did not start from the displayed palette")
                    return
                }
                motion.motionEnabled = false
                if (motion.orielGradientAnimating || !motion.orielSameStops(motion.orielFrameStops, motion.orielGradientTargets.frame.stops)) {
                    smoke.fail("reduced motion did not settle immediately")
                    return
                }
                motion.motionEnabled = true
                motion.customShellColor = "#0B1033"
                motion.orielPresetKey = "aurora-night"
                motion.orielRetargetFrame()
                if (!motion.orielGradientAnimating || !motion.orielFrameAnimating) {
                    smoke.fail("gradient motion did not restart")
                    return
                }
                const g = motion.orielPerimeterGeometry(1000, 700, 160, 40, 994, 694, 13)
                const a = motion.orielPerimeterDistance(0, 0, g.bottom - g.radius, g)
                const b = motion.orielPerimeterDistance(0, 0, 0, g)
                const c = motion.orielPerimeterDistance(1, g.right, 0, g)
                const d = motion.orielPerimeterDistance(2, g.width, g.bottom, g)
                const e = motion.orielPerimeterDistance(3, g.left, g.height, g)
                if (!(a === 0 && a < b && b < c && c < d && d < e && e === g.length) || motion.orielPerimeterAmount(0, g.length, 0.2) <= motion.orielPerimeterAmount(c, g.length, 0.2) || motion.orielPerimeterAmount(0, g.length, 0.2) !== motion.orielPerimeterAmount(g.length, g.length, 0.2)) {
                    smoke.fail("perimeter sweep direction or seam")
                    return
                }
                const inset = motion.orielPerimeterGeometry(1000, 700, 160, 40, 994, 694, 13, 7)
                const distances = [motion.orielPerimeterDistance(0, 0, 687, inset), motion.orielPerimeterDistance(0, 0, 53, inset), motion.orielPerimeterDistance(1, 981, 0, inset), motion.orielPerimeterDistance(2, 1000, 687, inset), motion.orielPerimeterDistance(3, 167, 700, inset)]
                if (inset.bottomRadius !== 7 || inset.bottomHorizontal !== 820 || inset.vertical !== 634 || distances.join(",") !== "0,634,1442,2076,2896" || distances[4] !== inset.length) {
                    smoke.fail("inset perimeter tangent continuity")
                    return
                }
                if (!smoke.startPerimeterPaintProbe()) {
                    smoke.restorePerimeterPaintProbe()
                    smoke.fail("window perimeter animation did not start")
                    return
                }
                smoke.phase = 15
            }
        }
    }

    property int tabFeatureTicks: 0
    property string originalFaviconScope: ""
    property string originalFaviconSource: ""
    property string originalTestTab: ""
    TabFavicon {
        id: tabIconProbe
        visible: false
        width: 16
        height: 16
        presentation: smoke.phase >= 15 && smoke.app.activeSurface ? smoke.app.activeSurface.tabFavicon : null
    }
    Timer {
        interval: 150
        repeat: true
        running: smoke.phase >= 15 && smoke.phase <= 20
        onTriggered: {
            if (++smoke.tabFeatureTicks > 150) {
                smoke.fail("favicon/audio test timeout at phase " + smoke.phase)
                return
            }
            const surface = smoke.app.activeSurface, view = smoke.app.activeWebView
            if (smoke.phase === 20) {
                if (!smoke.gradientMotionPassed || !surface || !surface.homeShown || surface.tabFavicon.source || tabIconProbe.ready)
                    return
                if (!AppearanceImages.selfTest()) {
                    smoke.fail("native image cropping or profile isolation")
                    return
                }
                const profile = smoke.app.state.active_profile
                const tab = smoke.app.state.active_id
                const oldName = smoke.app.profileName()
                if (!smoke.app.act("profile_rename", {
                    id: profile,
                    name: "Oriel Package Test Profile"
                }) || smoke.app.state.active_profile !== profile || smoke.app.state.active_id !== tab || smoke.app.profileName() !== "Oriel Package Test Profile") {
                    smoke.fail("rename changed profile identity or failed")
                    return
                }
                if (!smoke.app.act("profile_rename", {
                    id: profile,
                    name: oldName
                }) || smoke.app.profileName() !== oldName) {
                    smoke.fail("profile rename restoration")
                    return
                }
                console.log("ORIEL_APPEARANCE_SMOKE_OK_v1")
                console.log("ORIEL_TAB_FEATURES_SMOKE_OK_v1")
                smoke.beginPdfProbe()
                return
            }
            if (!surface || !view || view.loading)
                return
            if (smoke.phase === 15) {
                if (!surface.tabFavicon.source || !tabIconProbe.ready)
                    return
                smoke.originalTestTab = surface.tabId
                smoke.originalFaviconScope = surface.tabFavicon.key
                smoke.originalFaviconSource = surface.tabFavicon.source
                smoke.phase = 16
                view.runJavaScript("history.pushState({}, '', '/watch');", function (_) {})
            } else if (smoke.phase === 16) {
                if (view.url.toString() !== smoke.testUrl + "watch")
                    return
                if (surface.tabFavicon.key !== smoke.originalFaviconScope || !tabIconProbe.ready || !surface.tabFavicon.source) {
                    smoke.fail("favicon lost during same-origin SPA navigation")
                    return
                }
                smoke.phase = 17
                smoke.app.act("navigate", {
                    input: smoke.testUrl + "watch?full=1"
                })
            } else if (smoke.phase === 17) {
                if (view.url.toString() !== smoke.testUrl + "watch?full=1" || view.title !== "Oriel Package Watch")
                    return
                if (surface.tabFavicon.key !== smoke.originalFaviconScope || !surface.tabFavicon.source || !tabIconProbe.ready) {
                    smoke.fail("favicon lost during same-origin full navigation without icon")
                    return
                }
                if (!smoke.app.act("mute", {
                    id: smoke.originalTestTab
                })) {
                    smoke.fail("mute command failed")
                    return
                }
                smoke.phase = 18
            } else if (smoke.phase === 18) {
                if (!surface.tabMuted || !view.audioMuted)
                    return
                if (surface.tabId !== smoke.originalTestTab || !smoke.app.act("mute", {
                    id: smoke.originalTestTab
                })) {
                    smoke.fail("unmute command failed")
                    return
                }
                smoke.phase = 19
            } else if (smoke.phase === 19) {
                if (surface.tabMuted || view.audioMuted)
                    return
                smoke.phase = 20
                smoke.app.act("navigate", {
                    input: "oriel://newtab"
                })
            }
        }
    }

    property int pdfProbeTicks: 0
    property int pdfDownloadBaseline: 0
    property bool pdfProbeBusy: false
    function beginPdfProbe() {
        if (!testDownloadDirectory.startsWith("/") || !app.act("settings", {
            patch: {
                download_directory: testDownloadDirectory
            }
        })) {
            fail("missing isolated PDF download directory")
            return
        }
        pdfDownloadBaseline = app.downloads.entries.length
        phase = 21
        if (!app.act("navigate", {
            input: testUrl + "oriel-test.pdf"
        }))
            fail("PDF navigation rejected")
    }
    Timer {
        interval: 200
        repeat: true
        running: smoke.phase === 21
        onTriggered: {
            if (++smoke.pdfProbeTicks > 100) {
                smoke.fail("inline PDF viewer timeout")
                return
            }
            if (smoke.app.downloads.entries.length !== smoke.pdfDownloadBaseline) {
                smoke.app.downloads.cancelAll()
                smoke.fail("inline PDF was downloaded rather than displayed")
                return
            }
            const surface = smoke.app.activeSurface, view = smoke.app.activeWebView
            if (!surface || !view || view.loading || smoke.pdfProbeBusy)
                return
            if (surface.loadError) {
                smoke.fail("PDF navigation failed: " + surface.loadError)
                return
            }
            if (view.url.toString() !== smoke.testUrl + "oriel-test.pdf")
                return
            if (!view.settings.pluginsEnabled || !view.settings.pdfViewerEnabled || view.settings.localContentCanAccessFileUrls || view.settings.localContentCanAccessRemoteUrls) {
                smoke.fail("PDF settings or local-content isolation")
                return
            }
            // Verify the actual committed inline document, not only the requested URL.
            smoke.pdfProbeBusy = true
            view.runJavaScript("document.contentType === 'application/pdf' || !!document.querySelector('embed[type=\"application/pdf\"]')", function (ok) {
                smoke.pdfProbeBusy = false
                if (smoke.phase !== 21 || ok !== true)
                    return
                if (smoke.app.downloads.entries.length !== smoke.pdfDownloadBaseline) {
                    smoke.app.downloads.cancelAll()
                    smoke.fail("PDF generated a download")
                    return
                }
                console.log("ORIEL_PDF_INLINE_SMOKE_OK_v1")
                poll.stop()
                smoke.beginMemoryProbe()
            })
        }
    }

    property string memoryProbeTab: ""
    property int memoryProbeTicks: 0
    property bool memoryProbeBusy: false
    function beginMemoryProbe() {
        app.smartSleep = true
        app.deepSleep = true
        app.siteMediaSaver = true
        if (app.activeSurface.discardForMemory()) {
            fail("visible PDF discarded")
            return
        }
        phase = 23
        if (!app.act("new_tab", {
            url: testUrl + "watch?full=1"
        }))
            fail("memory test tab creation")
    }
    Timer {
        interval: 200
        repeat: true
        running: smoke.phase >= 23 && smoke.phase <= 27
        onTriggered: {
            if (++smoke.memoryProbeTicks > 100) {
                smoke.fail("memory lifecycle timeout at phase " + smoke.phase)
                return
            }
            const app = smoke.app
            if (smoke.phase === 23) {
                const surface = app.activeSurface, view = app.activeWebView
                if (!surface || !view || view.loading || view.url.toString() !== smoke.testUrl + "watch?full=1" || view.title !== "Oriel Package Watch")
                    return
                if (!view.settings.playbackRequiresUserGesture) {
                    smoke.fail("site media saver setting not applied")
                    return
                }
                if (surface.discardForMemory()) {
                    smoke.fail("active tab discarded")
                    return
                }
                smoke.memoryProbeTab = surface.tabId
                smoke.phase = 24
                if (!app.act("new_tab", {
                    url: "oriel://newtab"
                }))
                    smoke.fail("memory test background transition")
                return
            }
            const surface = app.tabViews[smoke.memoryProbeTab]
            const view = surface && surface.webView
            if (!surface || !view) {
                smoke.fail("memory test lost tab or view")
                return
            }
            if (smoke.phase === 24) {
                if (surface.visible || surface.selected || !surface.maySleep)
                    return
                // Shorten the wait only in the isolated package smoke test.
                view.lifecycleState = WebEngineView.LifecycleState.Frozen
                smoke.phase = 25
            } else if (smoke.phase === 25) {
                if (!surface.mayDeepSleep)
                    return
                if (!surface.discardForMemory()) {
                    smoke.fail("engine refused safe discard")
                    return
                }
                smoke.phase = 26
            } else if (smoke.phase === 26) {
                if (view.lifecycleState !== WebEngineView.LifecycleState.Discarded)
                    return
                smoke.phase = 27
                if (!app.act("activate", {
                    id: smoke.memoryProbeTab
                }))
                    smoke.fail("cannot wake discarded tab")
            } else if (smoke.phase === 27) {
                if (app.activeSurface !== surface || !surface.visible || view.loading || view.lifecycleState !== WebEngineView.LifecycleState.Active || smoke.memoryProbeBusy)
                    return
                smoke.memoryProbeBusy = true
                view.runJavaScript("document.getElementById('oriel-probe')?.textContent", function (value) {
                    smoke.memoryProbeBusy = false
                    if (smoke.phase !== 27 || value !== "Oriel-renderer-ready")
                        return
                    if (surface.discardForMemory()) {
                        smoke.fail("restored visible tab discarded")
                        return
                    }
                    smoke.phase = 28
                    console.log("ORIEL_MEMORY_SMOKE_OK_v1")
                    console.log("ORIEL_PACKAGE_SMOKE_WEBENGINE_OK_v1")
                    Qt.quit()
                })
            }
        }
    }

    function fail(message) {
        poll.stop()
        console.error("ORIEL_PACKAGE_SMOKE_FAILED: " + message)
        Qt.quit()
    }

    Timer {
        id: poll
        interval: 200
        repeat: true
        running: true
        onTriggered: {
            smoke.ticks += 1
            if (smoke.ticks > 500) {
                smoke.fail("browser/profile/renderer timeout")
                return
            }
            if (smoke.phase === 0) {
                if (!/^http:\/\/127\.0\.0\.1:[0-9]+\/$/.test(smoke.testUrl)) {
                    smoke.fail("invalid isolated URL")
                    return
                }
                if (!smoke.app.state.active_id || !smoke.app.activeSurface)
                    return
                if (!smoke.checkFrameGeometry())
                    return
                console.log("ORIEL_UI_LOCALE_SMOKE=" + JSON.stringify({
                    settings: qsTranslate("OrielUI", "Ustawienia"),
                    error: UiText.error("Nie znaleziono karty."),
                    tab: UiText.tabTitle({
                        url: "oriel://newtab",
                        title: "Nowa karta"
                    }),
                    websiteTitle: UiText.tabTitle({
                        url: "https://example.test/",
                        title: "Nowa karta"
                    })
                }))
                smoke.phase = 1
                smoke.app.act("navigate", {
                    input: smoke.testUrl
                })
            } else if (smoke.phase === 1) {
                const view = smoke.app.activeWebView
                if (!view || view.loading || view.url.toString() !== smoke.testUrl || view.title !== "Oriel Package Smoke")
                    return
                smoke.phase = 2
                view.runJavaScript("document.getElementById('oriel-probe').textContent", function (value) {
                    if (value !== "Oriel-renderer-ready") {
                        smoke.fail("unexpected JavaScript result")
                        return
                    }
                    if (!smoke.app.setPageZoomPercent(75, smoke.app.state.active_id)) {
                        smoke.fail("cannot set test page zoom")
                        return
                    }
                    smoke.phase = 3
                })
            } else if (smoke.phase >= 3 && smoke.phase <= 6) {
                const view = smoke.app.activeWebView
                const target = [75, 80, 150, 100][smoke.phase - 3]
                if (!view || smoke.app.pageZoomPercent !== target || Math.abs(view.zoomFactor - target / 100) > 0.001)
                    return
                if (smoke.phase === 6) {
                    smoke.testLoginChannel(view)
                    return
                }
                let ok = false
                if (smoke.phase === 3)
                    ok = smoke.app.stepPageZoom(1)
                else if (smoke.phase === 4)
                    ok = smoke.app.setPageZoomPercent(150)
                else if (smoke.phase === 5)
                    ok = smoke.app.setPageZoomPercent(100)
                if (!ok) {
                    smoke.fail("cannot change test page zoom")
                    return
                }
                smoke.phase += 1
            }
        }
    }
}
