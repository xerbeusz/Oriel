pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtWebEngine
import "MemoryPolicy.js" as MemoryPolicy

Rectangle {
    id: surface
    required property var app
    required property string tabId
    required property var tabState
    property int extensionTabId: -1
    property string profileScope: ""
    readonly property alias passwordOffer: loginOffer
    property bool inPane: false
    property bool inPictureInPicture: false
    property int pipDocumentTicket: -1
    function preparePip(ticket, callback) {
        if (!webView) {
            callback(null)
            return
        }
        pipDocumentTicket = ticket
        var js = "(" + pipPrepareSource + ")(" + ticket + ")"
        webView.runJavaScript(js, WebEngineScript.ApplicationWorld, callback)
    }
    function restorePip(ticket) {
        if (webView && ticket >= 0)
            webView.runJavaScript("(()=>{const p=window.__orielPip;if(p&&p.ticket===" + ticket + "){p.restore();delete window.__orielPip}})()", WebEngineScript.ApplicationWorld)
        if (pipDocumentTicket === ticket)
            pipDocumentTicket = -1
    }
    function pipControl(action, callback) {
        if (!inPictureInPicture || !webView || pipDocumentTicket < 0) {
            callback(null)
            return
        }
        const ticket = pipDocumentTicket
        const js = "(()=>{const p=window.__orielPip;if(!p||p.ticket!==" + ticket + "||!p.video.isConnected)return {ok:false};const v=p.video;if(" + JSON.stringify(action) + "==='toggle'){if(v.paused)v.play().catch(()=>{});else v.pause()}return {ok:true,paused:v.paused}})()"
        webView.runJavaScript(js, WebEngineScript.ApplicationWorld, callback)
    }
    readonly property string pipPrepareSource: "(ticket)=>{\n  if (window.top !== window || document.fullscreenElement) return {ok:false};\n  if (window.__orielPip) { window.__orielPip.restore(); delete window.__orielPip; }\n  const candidates=Array.from(document.querySelectorAll('video')).filter(v=>{\n    if(v.disablePictureInPicture || v.mediaKeys || v.readyState<2 || !v.videoWidth || !v.videoHeight) return false;\n    const r=v.getBoundingClientRect(), c=getComputedStyle(v);\n    return r.width>=80 && r.height>=45 && c.visibility==='visible' && c.display!=='none' && r.right>0 && r.bottom>0 && r.left<innerWidth && r.top<innerHeight;\n  });\n  candidates.sort((a,b)=>Number(a.paused)-Number(b.paused) || b.clientWidth*b.clientHeight-a.clientWidth*a.clientHeight);\n  const video=candidates[0]; if(!video || !document.head) return {ok:false};\n  const attr='data-oriel-pip-video', ancestor='data-oriel-pip-ancestor';\n  const value=String(ticket); const marks=[];\n  const mark=(e,k)=>{ marks.push([e,k,e.getAttribute(k)]);e.setAttribute(k,value); };\n  const style=document.createElement('style');\n  const selector='video['+attr+'=\"'+value+'\"]';\n  const chain='['+ancestor+'=\"'+value+'\"]';\n  style.textContent=`html,body{background:#111!important;overflow:hidden!important;margin:0!important;padding:0!important;width:100%!important;height:100%!important} body *{visibility:hidden!important} ${chain}{transform:none!important;translate:none!important;scale:none!important;rotate:none!important;filter:none!important;backdrop-filter:none!important;perspective:none!important;contain:none!important;content-visibility:visible!important;will-change:auto!important;clip-path:none!important;mask:none!important;overflow:visible!important;opacity:1!important;isolation:auto!important;z-index:auto!important} html${chain},body${chain}{overflow:hidden!important} ${selector}{display:block!important;visibility:visible!important;position:fixed!important;inset:0!important;margin:0!important;padding:0!important;box-sizing:border-box!important;width:100vw!important;height:100vh!important;min-width:0!important;min-height:0!important;max-width:none!important;max-height:none!important;object-fit:contain!important;object-position:center!important;transition:none!important;animation:none!important;transform:none!important;translate:none!important;scale:none!important;rotate:none!important;opacity:1!important;filter:none!important;clip-path:none!important;mask:none!important;border:0!important;border-radius:0!important;z-index:2147483647!important;background:#111!important;pointer-events:none!important}`;\n  const restore=()=>{style.remove();for(const [e,k,old] of marks){if(e.getAttribute(k)!==value)continue;if(old===null)e.removeAttribute(k);else e.setAttribute(k,old);}};\n  try {mark(video,attr);for(let p=video.parentElement;p;p=p.parentElement)mark(p,ancestor);document.head.appendChild(style);const r=video.getBoundingClientRect();if(Math.abs(r.x)>3||Math.abs(r.y)>3||Math.abs(r.width-innerWidth)>3||Math.abs(r.height-innerHeight)>3||getComputedStyle(video).visibility!=='visible'){restore();return {ok:false};}window.__orielPip={ticket,video,restore};return {ok:true,paused:video.paused,aspect:video.videoWidth/video.videoHeight};}\n  catch(e){restore();return {ok:false};}\n}"
    property bool selected: false
    function selectFromFocus(item) {
        // Window reactivation restores activeFocus without a new focus choice.
        if (!item.focus || selected || !item.visible || !visible || !app.active || inPictureInPicture
                || app.state.route !== "browser" || app.state.active_profile !== tabState.profile_id
                || app.presentedPaneIds.indexOf(tabId) < 0)
            return
        app.act("activate", {id: tabId})
    }
    property var readerArticle: null
    property bool readerPending: false
    property int readerTicket: 0
    readonly property bool readerActive: readerArticle !== null
    function closeReader() {
        ++readerTicket
        readerPending = false
        readerArticle = null
    }
    function toggleReader() {
        if (readerActive || readerPending) {
            closeReader()
            app.focusPage()
            return
        }
        if (!webView || homeShown || !visible || !selected || inPictureInPicture || app.pageFullscreen || loadError || certificateIssue || webView.loading || app.translation.busy || !/^https?:\/\//i.test(webView.url.toString()))
            return
        const view = webView, address = view.url.toString(), ticket = ++readerTicket
        readerPending = true
        view.runJavaScript("(" + readerCapture + ")()", WebEngineScript.ApplicationWorld, function (article) {
            if (ticket !== surface.readerTicket)
                return
            surface.readerPending = false
            if (surface.webView !== view || !surface.selected || !surface.visible || surface.inPictureInPicture || surface.app.pageFullscreen || view.url.toString() !== address || surface.app.state.route !== "browser")
                return
            if (!article || !article.blocks || !article.blocks.length) {
                surface.app.toast(qsTranslate("OrielUI", "Nie znaleziono artykułu do trybu czytania."))
                return
            }
            surface.readerArticle = article
            Qt.callLater(function () {
                if (readerLoader.item)
                    readerLoader.item.forceActiveFocus()
            })
        })
    }
    readonly property string readerCapture: "() => {\n  if (window.top !== window || !document.body) return null;\n  const excluded = 'nav,header,footer,aside,form,dialog,[role=navigation],[role=dialog],[aria-hidden=true],button,template,script,style';\n  const clean = s => (s || '').replace(/\\s+/g, ' ').trim();\n  function capture(container) {\n    const result = []; let length = 0, inspected = 0;\n    for (const node of container.querySelectorAll('h1,h2,h3,h4,p,blockquote,pre,li')) {\n      if (++inspected > 2400 || result.length >= 180 || length >= 100000) break;\n      if (node.closest(excluded) || !node.getClientRects().length || getComputedStyle(node).visibility !== 'visible') continue;\n      if (node.tagName === 'LI' && node.querySelector('p,li')) continue;\n      if (node.tagName === 'BLOCKQUOTE' && node.querySelector('p')) continue;\n      const isHeading = /^H[1-4]$/.test(node.tagName);\n      const value = clean(node.innerText).slice(0, Math.min(6000, 100000-length));\n      if (value.length < (isHeading ? 2 : 20)) continue;\n      const kind = isHeading ? 'heading' : node.tagName === 'LI' ? 'list' : node.tagName === 'PRE' ? 'code' : 'paragraph';\n      if (result.length && result[result.length-1].text === value) continue;\n      result.push({kind, text:value}); length += value.length;\n    }\n    const paragraphs = result.filter(x=>x.kind === 'paragraph' || x.kind === 'list');\n    return {blocks:result, score:paragraphs.reduce((sum,x)=>sum+x.text.length,0), paragraphs:paragraphs.length};\n  }\n  const candidates = [...document.querySelectorAll('article,main,[role=main]')].slice(0,12).filter(x=>x.getClientRects().length);\n  if (!candidates.length) candidates.push(document.body);\n  let best = null;\n  for (const candidate of candidates) { const value = capture(candidate); if (!best || value.score > best.score) best = value; }\n  if (!best || best.score < 350 || best.paragraphs < 2) return null;\n  const title = clean(document.title || '').slice(0,240);\n  if (best.blocks.length && best.blocks[0].kind === 'heading' && best.blocks[0].text === title) best.blocks.shift();\n  return {title, site:location.hostname.slice(0,253), blocks:best.blocks};\n}"
    onInPictureInPictureChanged: if (inPictureInPicture)
        closeReader()
    readonly property bool requiresActive: !!webView && (!app.smartSleep || visible || selected || inPictureInPicture || app.pipPendingTabId === tabId || homeShown || readerActive || readerPending || webView.loading || webView.recentlyAudible || webView.recommendedState === WebEngineView.LifecycleState.Active || app.translation.hasJobForView(tabState.profile_id, tabId, webView) || app.downloads.hasActiveForView(app.profileKey(tabState), webView))
    // An unknown origin defers new freezing throughout its profile.
    readonly property bool maySleep: !!webView && !requiresActive && !app.downloads.hasActiveForView(app.profileKey(tabState), null)
    property double frozenSince: 0
    readonly property bool mayDeepSleep: app.deepSleep && !!webView && MemoryPolicy.eligible({
        enabled: app.deepSleep,
        canFreeze: maySleep,
        frozen: webView.lifecycleState === WebEngineView.LifecycleState.Frozen,
        recommendedDiscard: webView.recommendedState === WebEngineView.LifecycleState.Discarded,
        visible: visible || webView.visible || webView.isFullScreen,
        activeTab: app.state.active_id === tabId || app.fullscreenTabId === tabId || app.presentedPaneIds.indexOf(tabId) >= 0,
        privateTab: !!tabState.private,
        pinned: !!tabState.pinned,
        error: !!loadError || !!certificateIssue,
        sensitiveOperation: !!loginOffer.candidate || loginOffer.fillBusy || loginOffer.saving || loginOffer.busy || !!webAuth.request,
        webPage: acceptingPageEvents && /^https?:\/\//i.test(webView.url.toString()),
        frozenSince: frozenSince
    })
    function discardForMemory() {
        if (!mayDeepSleep)
            return false
        const view = webView
        // The discarded document must not retain an armed credential channel.
        loginOffer.clear()
        loginOffer.detach()
        if (view !== webView || !mayDeepSleep) {
            if (view === webView)
                loginOffer.configure(view)
            return false
        }
        ++permissionEpoch
        view.lifecycleState = WebEngineView.LifecycleState.Discarded
        if (view.lifecycleState !== WebEngineView.LifecycleState.Discarded) {
            loginOffer.configure(view)
            return false
        }
        return true
    }
    function reconsiderSleep() {
        if (!initialized)
            return
        if (requiresActive && webView && webView.lifecycleState === WebEngineView.LifecycleState.Frozen)
            webView.lifecycleState = WebEngineView.LifecycleState.Active
        if (!maySleep)
            sleepDelay.stop()
        else if (webView.lifecycleState === WebEngineView.LifecycleState.Active && !sleepDelay.running)
            sleepDelay.start()
    }
    onMaySleepChanged: reconsiderSleep()
    onRequiresActiveChanged: reconsiderSleep()
    Timer {
        id: sleepDelay
        interval: 120000
        repeat: false
        onTriggered: if (surface.maySleep && surface.webView.lifecycleState === WebEngineView.LifecycleState.Active)
            surface.webView.lifecycleState = WebEngineView.LifecycleState.Frozen
    }
    function wake() {
        if (!initialized)
            return
        sleepDelay.stop()
        if (webView && webView.lifecycleState !== WebEngineView.LifecycleState.Active)
            webView.lifecycleState = WebEngineView.LifecycleState.Active
    }
    property bool initialized: false
    property bool acceptingPageEvents: false
    // A permission belongs to this foreground document, not merely its profile.
    property double permissionEpoch: 0
    readonly property bool permissionContextAllowed: !!webView && visible && selected && app.active && app.state.route === "browser" && app.state.active_id === tabId && app.state.active_profile === tabState.profile_id && !homeShown && !readerActive && !inPictureInPicture && !app.pageFullscreen && !loadError && !certificateIssue
    onPermissionContextAllowedChanged: ++permissionEpoch
    property bool nativeBlank: false
    property double lastNavigation: -1
    property string loadError: ""
    property string certificateIssue: ""
    function tryAutoFill() {
        loginOffer.arm()
    }
    function requestManualFill(record) {
        return loginOffer.requestManualFill(record)
    }
    function configureWebAuthCapabilities(target) {
        // Sites must see truthful capabilities before their first script runs.
        // This only adjusts advertisements; credential ceremonies stay native.
        var script = WebEngine.script()
        script.name = "oriel-webauth-capabilities-v1"
        script.sourceUrl = Qt.resolvedUrl("WebAuthCapabilities.js")
        script.worldId = WebEngineScript.MainWorld
        script.injectionPoint = WebEngineScript.DocumentCreation
        script.runsOnSubFrames = true
        target.userScripts.insert(script)
    }
    onSelectedChanged: if (selected) {
        wake()
        Qt.callLater(tryAutoFill)
    }
    onVisibleChanged: if (visible) {
        wake()
        Qt.callLater(tryAutoFill)
    } else if (readerPending)
        closeReader()
    property int findMatches: 0
    property int findPosition: 0
    readonly property var webView: webLoader.item
    function faviconOrigin(address) {
        const match = /^(https?):\/\/(\[[0-9a-f:.%]+\]|[^\/?#:@\s]+)(?::([0-9]{1,5}))?(?=[\/?#]|$)/i.exec(String(address || ""))
        if (!match)
            return ""
        const scheme = match[1].toLowerCase(), host = match[2].toLowerCase()
        const port = match[3] ? Number(match[3]) : (scheme === "https" ? 443 : 80)
        if (port < 1 || port > 65535)
            return ""
        return scheme + "://" + host + ":" + port
    }
    function faviconKey(address) {
        const origin = faviconOrigin(address)
        return origin ? JSON.stringify([tabState.profile_id, tabState.container_id, !!tabState.private, origin]) : ""
    }
    readonly property string faviconScope: faviconKey(tabState.url)
    property string rememberedFaviconScope: ""
    property string rememberedFavicon: ""
    property string precedingFaviconScope: ""
    property string precedingFavicon: ""
    readonly property var tabFavicon: ({
            key: faviconScope,
            source: !!webView && !!faviconScope && rememberedFaviconScope === faviconScope ? rememberedFavicon : ""
        })
    readonly property bool tabAudible: !homeShown && !!webView && webView.recentlyAudible
    readonly property bool tabMuted: !!tabState.muted
    function reconcileFaviconScope() {
        if (rememberedFaviconScope === faviconScope)
            return
        if (rememberedFavicon) {
            precedingFaviconScope = rememberedFaviconScope
            precedingFavicon = rememberedFavicon
        }
        rememberedFavicon = ""
        rememberedFaviconScope = faviconScope
    }
    function rememberFavicon(view) {
        if (!view || view !== webView || !acceptingPageEvents || homeShown || !faviconScope || faviconKey(view.url.toString()) !== faviconScope)
            return
        reconcileFaviconScope()
        const source = view.icon.toString()
        // Never fetch an arbitrary URL or replace a usable icon with an empty signal.
        if (!source.startsWith("image://favicon/"))
            return
        // The engine can still report the preceding page's icon across navigation.
        if (source === precedingFavicon && faviconScope !== precedingFaviconScope)
            return
        if (rememberedFavicon !== source)
            rememberedFavicon = source
    }
    onFaviconScopeChanged: reconcileFaviconScope()
    readonly property bool homeShown: app.isHome(tabState.url) && !nativeBlank
    color: surface.app.theme.toolbar
    border.color: inPane && selected ? surface.app.theme.accent : surface.app.theme.border
    border.width: inPane ? 1 : 0
    visible: false
    clip: true

    function ensureLoaded(force) {
        wake()
        if (!app.isHome(tabState.url) || force) {
            if (!webLoader.active)
                webLoader.active = true
            applyNavigation()
        }
    }
    function applyNavigation() {
        if (!initialized || lastNavigation === tabState.navigation_seq)
            return
        loginOffer.clear()
        closeReader()
        wake()
        if (app.isHome(tabState.url)) {
            nativeBlank = false
            acceptingPageEvents = false
            lastNavigation = tabState.navigation_seq
            loadError = ""
            certificateIssue = ""
            if (webView) {
                webView.stop()
                // Release the previous document, including scripts and audio,
                // while the local home page is visible.
                webView.url = "about:blank"
            }
        } else if (webView) {
            lastNavigation = tabState.navigation_seq
            acceptingPageEvents = true
            loadError = ""
            certificateIssue = ""
            webView.url = tabState.url
        }
    }
    function updatePage(data) {
        if (!acceptingPageEvents)
            return
        data.id = tabId
        app.updatePage(data)
    }
    onTabStateChanged: {
        if (visible)
            ensureLoaded(false)
        applyNavigation()
    }
    Component.onCompleted: {
        initialized = true
        applyNavigation()
        reconsiderSleep()
    }

    LoginSaveOffer {
        id: loginOffer
        app: surface.app
        pageSurface: surface
    }
    WebAuthDialog {
        id: webAuth
        app: surface.app
        pageSurface: surface
    }
    ClientCertificateDialog {
        id: clientCertificate
        app: surface.app
        pageSurface: surface
    }

    Rectangle {
        id: paneBar
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.margins: surface.inPane ? 1 : 0
        height: surface.inPane ? 36 * surface.app.uiScale : 0
        visible: surface.inPane
        color: surface.selected ? surface.app.theme.listSelected : surface.app.theme.subtle
        RowLayout {
            x: 5 * surface.app.uiScale
            width: Math.max(0, parent.width / surface.app.uiScale - 10)
            height: parent.height / surface.app.uiScale
            scale: surface.app.uiScale
            transformOrigin: Item.TopLeft
            spacing: 4
            IconButton {
                motionTheme: surface.app.theme
                glyph: "back"
                label: qsTranslate("OrielUI", "Wstecz w panelu")
                implicitWidth: 26
                implicitHeight: 28
                padding: 6
                enabled: !!surface.webView && surface.webView.canGoBack
                onClicked: surface.webView.goBack()
            }
            TextField {
                id: paneAddress
                Layout.fillWidth: true
                Layout.preferredHeight: 28
                selectByMouse: true
                font.pixelSize: 11
                placeholderText: qsTranslate("OrielUI", "Wpisz adres")
                placeholderTextColor: surface.app.theme.muted
                Accessible.name: qsTranslate("OrielUI", "Adres panelu")
                onFocusChanged: surface.selectFromFocus(paneAddress)
                PointHandler {
                    acceptedButtons: Qt.LeftButton | Qt.RightButton
                    onActiveChanged: if (active)
                        surface.selectFromFocus(paneAddress)
                }
                onAccepted: {
                    surface.app.act("navigate", {
                        id: surface.tabId,
                        input: text
                    })
                    if (surface.webView)
                        surface.webView.forceActiveFocus()
                }
                background: Rectangle {
                    radius: 5
                    color: paneAddress.activeFocus ? surface.app.theme.field : "transparent"
                    border.width: paneAddress.activeFocus ? 1 : 0
                    border.color: surface.app.theme.accent
                }
                Binding {
                    target: paneAddress
                    property: "text"
                    value: surface.app.isHome(surface.tabState.url) ? "" : surface.tabState.url
                    when: !paneAddress.focus
                    restoreMode: Binding.RestoreNone
                }
            }
            IconButton {
                motionTheme: surface.app.theme
                glyph: "close"
                label: qsTranslate("OrielUI", "Zamknij kartę panelu")
                implicitWidth: 26
                implicitHeight: 28
                padding: 6
                onClicked: surface.app.act("close", {
                    id: surface.tabId
                })
            }
        }
    }
    Item {
        id: viewport
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: paneBar.bottom
        anchors.bottom: parent.bottom
        anchors.leftMargin: surface.inPane ? 1 : 0
        anchors.rightMargin: surface.inPane ? 1 : 0
        anchors.bottomMargin: surface.inPane ? 1 : 0
        clip: true
        Loader {
            id: webLoader
            anchors.fill: parent
            active: false
            asynchronous: false
            visible: !surface.homeShown && !surface.loadError && !surface.readerActive
            sourceComponent: WebEngineView {
                id: page
                profile: app.profileFor(surface.tabState)
                backgroundColor: surface.app.theme.toolbar
                enabled: visible && !surface.inPictureInPicture
                audioMuted: !!surface.tabState.muted
                zoomFactor: surface.tabState.zoom || 1
                settings.errorPageEnabled: false
                settings.localContentCanAccessRemoteUrls: false
                settings.localContentCanAccessFileUrls: false
                settings.fullScreenSupportEnabled: true
                // Qt's embedded Chromium PDF viewer requires plugin loading.
                // No external plugin loader, file:// access, or sandbox override is added.
                settings.pluginsEnabled: true
                settings.pdfViewerEnabled: true
                // PDF, font and image renderers use the standard canvas readback API.
                settings.readingFromCanvasEnabled: true
                settings.webRTCPublicInterfacesOnly: surface.app.limitFingerprint
                settings.hyperlinkAuditingEnabled: !surface.app.blockTrackers
                // Optional site-level policy: keep the normal Chromium default
                // until the user explicitly requests stricter autoplay rules.
                Binding {
                    target: page.settings
                    property: "playbackRequiresUserGesture"
                    value: true
                    when: surface.app.siteMediaSaver
                }
                onLifecycleStateChanged: {
                    surface.frozenSince = lifecycleState === WebEngineView.LifecycleState.Frozen ? Date.now() : 0
                }
                onFocusChanged: surface.selectFromFocus(page)
                // Observe a press before Chromium's child item consumes it,
                // including a pane whose keyboard focus was already restored.
                Item {
                    anchors.fill: parent
                    z: 1
                    visible: surface.inPane && !surface.selected
                    PointHandler {
                        acceptedButtons: Qt.LeftButton | Qt.RightButton
                        onActiveChanged: if (active)
                            surface.selectFromFocus(page)
                    }
                }
                onUrlChanged: {
                    webAuth.cancel();
                    ++surface.permissionEpoch
                    loginOffer.urlChanged()
                    surface.closeReader()
                    if (surface.inPictureInPicture || surface.app.pipPendingTabId === surface.tabId)
                        surface.app.closePictureInPicture(false)
                    var address = url.toString()
                    if (address && address !== "about:blank")
                        surface.updatePage({
                            url: address
                        })
                }
                onIconChanged: surface.rememberFavicon(page)
                onTitleChanged: if (title)
                    surface.updatePage({
                        title: title
                    })
                onLoadingChanged: function (info) {
                    if (!surface.acceptingPageEvents)
                        return
                    if (info.status === WebEngineView.LoadStartedStatus) {
                        webAuth.cancel();
                        ++surface.permissionEpoch
                        loginOffer.loadingStarted()
                        surface.closeReader()
                        if (surface.inPictureInPicture || surface.app.pipPendingTabId === surface.tabId)
                            surface.app.closePictureInPicture(false)
                        if (surface.app.fullscreenTabId === surface.tabId)
                            surface.app.cancelPageFullscreen(true)
                        surface.loadError = ""
                        surface.updatePage({
                            loading: true
                        })
                    } else if (info.status === WebEngineView.LoadSucceededStatus) {
                        surface.loadError = ""
                        surface.updatePage({
                            url: url.toString(),
                            title: title,
                            loading: false,
                            visited: true
                        })
                        surface.rememberFavicon(page)
                        Qt.callLater(surface.tryAutoFill)
                        loginOffer.loadingSucceeded(info)
                    } else if (info.status === WebEngineView.LoadFailedStatus) {
                        clientCertificate.cancel()
                        loginOffer.clear()
                        surface.loadError = surface.certificateIssue || info.errorString || qsTranslate("OrielUI", "Nie udało się otworzyć strony.")
                        surface.updatePage({
                            loading: false
                        })
                    } else if (info.status === WebEngineView.LoadStoppedStatus) {
                        clientCertificate.cancel()
                        loginOffer.clear()
                        surface.updatePage({
                            loading: false
                        })
                    }
                }
                onNavigationRequested: function (request) {
                    if (request.isMainFrame) {
                        clientCertificate.cancel()
                        webAuth.cancel();
                        ++surface.permissionEpoch
                    }
                    loginOffer.beforeNavigation(request)
                    var address = request.url.toString()
                    var unsupportedMainBlob = request.isMainFrame && /^blob:/i.test(address)
                    if (unsupportedMainBlob || !/^(https?:\/\/|about:blank(?:$|[?#])|blob:https?:\/\/)/i.test(address)) {
                        request.action = WebEngineNavigationRequest.IgnoreRequest
                        if (request.isMainFrame)
                            app.toast(qsTranslate("OrielUI", "Ten rodzaj adresu nie jest obsługiwany: ") + address.split(":")[0])
                    }
                }
                onCertificateError: function (error) {
                    clientCertificate.cancel()
                    webAuth.cancel()
                    loginOffer.clear()
                    surface.certificateIssue = error.description
                    error.rejectCertificate()
                }
                onWebAuthUxRequested: function (request) {
                    webAuth.begin(request)
                }
                onSelectClientCertificate: function (selection) {
                    clientCertificate.begin(selection)
                }
                onPermissionRequested: function (permission) {
                    if (surface.inPictureInPicture) {
                        permission.deny()
                        return
                    }
                    app.dialogs.askPermission(permission, surface)
                }
                onNewWindowRequested: function (request) {
                    if (surface.inPictureInPicture)
                        app.closePictureInPicture(false)
                    app.openWindowRequest(surface, request)
                }
                onWindowCloseRequested: app.closeWindowRequest(surface, page)
                onFullScreenRequested: function (request) {
                    surface.app.handlePageFullscreen(surface, request)
                }
                onIsFullScreenChanged: {
                    if (!isFullScreen && surface.app.fullscreenTabId === surface.tabId)
                        surface.app.finishPageFullscreen(true)
                }
                onPrintRequested: if (!surface.inPictureInPicture)
                    app.dialogs.savePdf(page)
                property var pdfNotificationRequests: []
                function orielPrintToPdf(path) {
                    // Capture before the asynchronous print begins. The tab,
                    // profile, or privacy context may change before completion.
                    const context = app.notificationContextForView(page)
                    pdfNotificationRequests = pdfNotificationRequests.slice(-15).concat([
                        {
                            path: String(path),
                            context: context
                        }
                    ])
                    printToPdf(path)
                }
                function takePdfNotificationContext(path) {
                    const index = pdfNotificationRequests.findIndex(function (entry) {
                        return entry.path === String(path)
                    })
                    if (index < 0)
                        return null
                    const context = pdfNotificationRequests[index].context
                    pdfNotificationRequests = pdfNotificationRequests.filter(function (_, itemIndex) {
                        return itemIndex !== index
                    })
                    return context
                }
                onPdfPrintingFinished: function (path, success) {
                    const context = takePdfNotificationContext(path)
                    app.toast(success ? qsTranslate("OrielUI", "Zapisano PDF: ") + path : qsTranslate("OrielUI", "Nie udało się zapisać PDF."), context)
                }
                onFindTextFinished: function (result) {
                    surface.findMatches = result.numberOfMatches
                    surface.findPosition = result.activeMatch
                }
                onRenderProcessTerminated: function (status, exitCode) {
                    clientCertificate.cancel()
                    webAuth.cancel()
                    loginOffer.clear()
                    surface.closeReader()
                    if (surface.inPictureInPicture || surface.app.pipPendingTabId === surface.tabId)
                        surface.app.closePictureInPicture(false)
                    if (surface.app.fullscreenTabId === surface.tabId)
                        surface.app.cancelPageFullscreen(true)
                    surface.loadError = qsTranslate("OrielUI", "Proces strony zakończył działanie. Możesz ją ponownie otworzyć.")
                    surface.updatePage({
                        loading: false
                    })
                }
            }
            onLoaded: {
                surface.configureWebAuthCapabilities(item)
                loginOffer.configure(item)
                surface.applyNavigation()
                surface.reconsiderSleep()
            }
        }
        Loader {
            width: parent.width / surface.app.uiScale
            height: parent.height / surface.app.uiScale
            scale: surface.app.uiScale
            transformOrigin: Item.TopLeft
            active: surface.visible && surface.homeShown
            visible: active
            sourceComponent: HomePage {
                app: surface.app
                tabId: surface.tabId
                privateMode: !!surface.tabState.private
            }
        }
        Loader {
            id: readerLoader
            width: parent.width / surface.app.uiScale
            height: parent.height / surface.app.uiScale
            scale: surface.app.uiScale
            transformOrigin: Item.TopLeft
            active: surface.visible && surface.readerActive
            visible: active
            sourceComponent: ReaderPage {
                app: surface.app
                article: surface.readerArticle
                onCloseRequested: {
                    surface.closeReader()
                    surface.app.focusPage()
                }
            }
        }
        Rectangle {
            anchors.fill: parent
            color: surface.app.theme.paper
            visible: !!surface.loadError && !surface.homeShown
            ColumnLayout {
                anchors.centerIn: parent
                width: Math.min(500, parent.width - 44)
                spacing: 18
                Icon {
                    name: "info"
                    tint: surface.app.theme.danger
                    Layout.preferredWidth: 30
                    Layout.preferredHeight: 30
                }
                Text {
                    Layout.fillWidth: true
                    text: surface.certificateIssue ? qsTranslate("OrielUI", "Nie można zweryfikować tej strony") : qsTranslate("OrielUI", "Nie udało się otworzyć strony")
                    font.pixelSize: 24
                    font.weight: Font.DemiBold
                    color: surface.app.theme.ink
                    wrapMode: Text.WordWrap
                }
                Text {
                    Layout.fillWidth: true
                    text: surface.tabState.url
                    textFormat: Text.PlainText
                    font.pixelSize: 13
                    color: surface.app.theme.muted
                    wrapMode: Text.WrapAnywhere
                }
                Text {
                    Layout.fillWidth: true
                    text: surface.loadError
                    textFormat: Text.PlainText
                    font.pixelSize: 13
                    color: surface.app.theme.muted
                    wrapMode: Text.WordWrap
                }
                RowLayout {
                    Button {
                        text: qsTranslate("OrielUI", "Spróbuj ponownie")
                        onClicked: {
                            surface.loadError = ""
                            surface.certificateIssue = ""
                            if (surface.webView)
                                surface.webView.reload()
                        }
                    }
                    Button {
                        text: qsTranslate("OrielUI", "Nowa karta")
                        onClicked: surface.app.act("navigate", {
                            id: surface.tabId,
                            input: "oriel://newtab"
                        })
                    }
                }
            }
        }
    }
}
