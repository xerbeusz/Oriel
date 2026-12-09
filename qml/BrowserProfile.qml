pragma ComponentBehavior: Bound
import QtQuick
import QtWebEngine
import Oriel.Privacy 1.0
import Oriel.Extensions 1.0

QtObject {
    id: handle
    required property var app
    required property string storageName
    required property string orielProfileId
    required property string orielProfileKey
    required property string containerId
    required property bool orielPrivate
    property string downloadPath: ""
    property var profile: null
    readonly property var extensions: orielPrivate ? null : bridge
    readonly property bool extensionEvents: !!extensions && extensions.available && extensions.entries.some(function (entry) {
        return entry.enabled
    })
    readonly property bool foreground: app.active && app.state.active_profile === orielProfileId && app.activeTab.container_id === containerId && !app.activeTab.private
    readonly property WebEngineProfilePrototype prototype: WebEngineProfilePrototype {
        storageName: handle.storageName
        persistentCookiesPolicy: WebEngineProfile.AllowPersistentCookies
    }
    readonly property ExtensionBrowser bridge: ExtensionBrowser {}
    readonly property Connections downloadEvents: Connections {
        target: handle.profile
        function onDownloadRequested(download) {
            handle.app.downloads.accept(download, handle.orielProfileId, handle.orielProfileKey, handle.orielPrivate)
        }
        function onDownloadFinished() {
            Qt.callLater(handle.app.cleanPrivateProfiles)
        }
    }
    onDownloadPathChanged: if (profile)
        profile.downloadPath = downloadPath
    onForegroundChanged: if (extensionEvents)
        extensions.windowFocusChanged(foreground ? 1 : -1)
    Component.onCompleted: {
        // Construct with final storage/cookie settings before Chromium creates
        // extension services. Mutating a default profile afterwards is unsafe.
        profile = prototype.instance()
        profile.downloadPath = downloadPath
        PrivacyShield.attach(profile)
        if (extensions)
            extensions.attach(profile, handle)
    }

    function owns(surface) {
        return !!surface && !surface.tabState.private && surface.tabState.profile_id === orielProfileId && surface.tabState.container_id === containerId
    }
    function surfaceFor(id) {
        if (!Number.isInteger(id) || id < 1)
            return null
        for (const key in app.tabViews) {
            const surface = app.tabViews[key]
            if (surface.extensionTabId === id && owns(surface))
                return surface
        }
        return null
    }
    function tabRecord(surface, index) {
        const tab = surface.tabState, view = surface.webView
        return {
            id: surface.extensionTabId,
            windowId: 1,
            index: index,
            url: tab.url === "oriel://newtab" ? "about:blank" : tab.url,
            title: tab.title,
            active: app.state.active_profile === orielProfileId && app.state.active_id === tab.id,
            pinned: !!tab.pinned,
            incognito: false,
            status: tab.loading ? "loading" : "complete",
            discarded: !view || view.lifecycleState === WebEngineView.LifecycleState.Discarded,
            frozen: !!view && view.lifecycleState === WebEngineView.LifecycleState.Frozen,
            audible: !!view && view.recentlyAudible,
            mutedInfo: {
                muted: !!tab.muted
            }
        }
    }
    function extensionTabs() {
        const result = []
        if (app.state.active_profile === orielProfileId) {
            for (const tab of app.state.tabs) {
                const surface = app.tabViews[tab.id]
                if (owns(surface))
                    result.push(tabRecord(surface, result.length))
            }
        } else {
            for (const key in app.tabViews) {
                const surface = app.tabViews[key]
                if (owns(surface))
                    result.push(tabRecord(surface, result.length))
            }
        }
        return result
    }
    function extensionTab(id) {
        const surface = surfaceFor(id)
        if (!surface)
            return {}
        let index = 0
        if (app.state.active_profile === orielProfileId) {
            for (const tab of app.state.tabs) {
                const candidate = app.tabViews[tab.id]
                if (!owns(candidate))
                    continue
                if (candidate === surface)
                    return tabRecord(surface, index)
                index++
            }
        } else {
            for (const key in app.tabViews) {
                const candidate = app.tabViews[key]
                if (!owns(candidate))
                    continue
                if (candidate === surface)
                    return tabRecord(surface, index)
                index++
            }
        }
        return {}
    }
    function extensionWindows() {
        return [
            {
                id: 1,
                focused: foreground,
                incognito: false,
                type: "normal",
                state: app.visibility === Window.FullScreen ? "fullscreen" : app.visibility === Window.Maximized ? "maximized" : app.visibility === Window.Minimized ? "minimized" : "normal",
                left: app.x,
                top: app.y,
                width: app.width,
                height: app.height
            }
        ]
    }
    function extensionTabForView(view) {
        if (!view)
            return -1
        for (const key in app.tabViews) {
            const surface = app.tabViews[key]
            if (owns(surface) && surface.webView === view)
                return surface.extensionTabId
        }
        return -1
    }
    function extensionCreateTab(properties) {
        if (orielPrivate || app.state.active_profile !== orielProfileId)
            return {
                error: "This browser profile is not active."
            }
        for (const key in properties)
            if (["url", "active", "pinned", "windowId"].indexOf(key) < 0)
                return {
                    error: "Unsupported tab creation option: " + key
                }
        if (properties.windowId !== undefined && properties.windowId !== 1)
            return {
                error: "No window with this ID in the extension profile."
            }
        const before = app.state.tabs
        const result = app.act("new_tab", {
            url: properties.url || "about:blank",
            container_id: containerId,
            active: properties.active !== false,
            pinned: !!properties.pinned
        })
        if (!result)
            return {
                error: "The browser could not create the tab."
            }
        // The core appends the new tab, including background tabs. Its UUID
        // remains the authoritative ID; only the extension-facing ID is numeric.
        if (app.state.tabs.length !== before.length + 1)
            return {
                error: "The tab changed while the request was being handled."
            }
        const surface = app.tabViews[app.state.tabs[app.state.tabs.length - 1].id]
        return owns(surface) ? {
            tab: extensionTab(surface.extensionTabId)
        } : {
            error: "The tab context changed."
        }
    }
    function extensionUpdateTab(id, properties) {
        const surface = surfaceFor(id)
        if (!surface || app.state.active_profile !== orielProfileId)
            return {
                error: "No tab with this ID in the active extension profile."
            }
        for (const key in properties)
            if (["url", "active", "pinned", "muted"].indexOf(key) < 0)
                return {
                    error: "Unsupported tab update option: " + key
                }
        const tabId = surface.tabId
        if (properties.url !== undefined && !app.act("navigate", {
            id: tabId,
            input: properties.url
        }))
            return {
                error: "The browser rejected the navigation."
            }
        if (properties.pinned !== undefined && properties.pinned !== surface.tabState.pinned && !app.act("pin", {
            id: tabId
        }))
            return {
                error: "The tab could not be pinned."
            }
        if (properties.muted !== undefined && properties.muted !== surface.tabState.muted && !app.act("mute", {
            id: tabId
        }))
            return {
                error: "The tab could not be muted."
            }
        if (properties.active && !app.act("activate", {
            id: tabId
        }))
            return {
                error: "The tab could not be activated."
            }
        return {
            ok: true
        }
    }
    function extensionRemoveTab(id) {
        const surface = surfaceFor(id)
        if (!surface || app.state.active_profile !== orielProfileId)
            return {
                error: "No tab with this ID in the active extension profile."
            }
        return app.act("close", {
            id: surface.tabId
        }) ? {
            ok: true
        } : {
            error: "The tab could not be closed."
        }
    }
    function changedFields(before, after) {
        const pinnedChanged = after.pinned !== undefined && before.pinned !== after.pinned
        const mutedChanged = after.muted !== undefined && before.muted !== after.muted
        if (before.url === after.url && before.title === after.title && before.loading === after.loading && !pinnedChanged && !mutedChanged)
            return null
        const changes = {}
        if (before.url !== after.url)
            changes.url = after.url
        if (before.title !== after.title)
            changes.title = after.title
        if (before.loading !== after.loading)
            changes.status = after.loading ? "loading" : "complete"
        if (pinnedChanged)
            changes.pinned = !!after.pinned
        if (mutedChanged)
            changes.mutedInfo = {
                muted: !!after.muted
            }
        return changes
    }
}
