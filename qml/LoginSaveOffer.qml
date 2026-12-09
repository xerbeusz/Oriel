pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtWebEngine
import QtWebChannel

Item {
    id: offer
    required property var app
    required property var pageSurface
    readonly property var view: pageSurface.webView
    readonly property string agentSource: {
        const agent = readScriptSource("PasswordAgent.js")
        const model = readScriptSource("FathomLoginModel.js")
        return agent && model ? agent.replace("/* ORIEL_LOGIN_MODEL */", model) : ""
    }
    function readScriptSource(fileName) {
        const script = WebEngine.script()
        script.sourceUrl = Qt.resolvedUrl(fileName)
        return script.sourceCode
    }
    readonly property bool captureEnabled: !!app.offerPasswordsEnabled && !!pageSurface.tabState && !pageSurface.tabState.private
    readonly property bool fillEnabled: !!app.autoFillEnabled && !!pageSurface.tabState && !pageSurface.tabState.private
    readonly property bool pageContextAllowed: !!view && pageSurface.visible && pageSurface.selected && app.state.route === "browser" && app.state.active_id === pageSurface.tabId && app.state.active_profile === pageSurface.tabState.profile_id && app.active && !pageSurface.homeShown && !pageSurface.readerActive && !pageSurface.inPictureInPicture && !app.pageFullscreen && !pageSurface.certificateIssue && !pageSurface.loadError
    readonly property bool contextAllowed: (captureEnabled || fillEnabled || !!manualFillRequest) && pageContextAllowed
    readonly property string contextKey: String(pageSurface.tabState.profile_id || "") + ":" + String(pageSurface.tabState.container_id || "") + ":" + pageSurface.tabId
    readonly property bool vaultUnlocked: !!app.vaultStatus.unlocked && app.vaultStatus.profile_id === app.state.active_profile
    readonly property bool vaultExists: !!app.vaultStatus.exists && app.vaultStatus.profile_id === app.state.active_profile
    property bool initialized: false
    property var configuredView: null
    property string scopeToken: ""
    property string topOrigin: ""
    property string pendingRedirectOrigin: ""
    property int serial: 0
    property int scanSerial: 0
    property bool scanning: false
    property int outstanding: 0
    property var round: []
    property bool roundComplete: false
    property var documents: ({})
    property var relayDocuments: new Map()
    property var handoffMain: null
    property double handoffUntil: 0
    readonly property bool authDebug: Qt.application.arguments.indexOf("--oriel-auth-debug") >= 0
    property string lastAgentTrace: ""
    property string lastEvidenceTrace: ""
    property bool mainScanFailed: false
    property var accounts: ({})
    property var choice: null
    property bool fillBusy: false
    property int fillSerial: 0
    property var manualFillRequest: null
    property var candidate: null
    property var usernameStage: null
    property bool formNavigation: false
    property bool fullLoadStarted: false
    property bool successfulLoad: false
    property double positiveSince: 0
    property int positiveProbes: 0
    property string classification: ""
    property string revision: ""
    property bool busy: false
    property string message: ""
    property bool saving: false
    property bool clearing: false
    property var navigationIntent: null
    readonly property bool notificationAvailable: !!candidate && ["locked", "identity", "new", "update"].indexOf(classification) >= 0 && matches()
    readonly property string notificationToken: notificationAvailable ? serial + ":" + candidate.submitted : ""
    readonly property string notificationOrigin: notificationAvailable ? candidate.origin : ""
    readonly property string notificationTop: notificationAvailable ? candidate.top : ""
    readonly property string notificationUsername: notificationAvailable ? candidate.username : ""
    readonly property string notificationKind: notificationAvailable ? classification : ""
    readonly property string notificationMessage: notificationAvailable ? message : ""
    readonly property bool notificationBusy: busy || saving

    function notificationActionAllowed(expectedToken) {
        return typeof expectedToken === "string" && !!expectedToken && notificationAvailable && expectedToken === notificationToken && matches() && !busy && !saving
    }
    function openSavePrompt(expectedToken) {
        if (!notificationActionAllowed(expectedToken))
            return false
        prompt.open()
        return true
    }
    function dismissSaveNotification(expectedToken) {
        if (!notificationActionAllowed(expectedToken))
            return false
        clear()
        return true
    }
    function saveFromNotification(expectedToken) {
        if (!notificationActionAllowed(expectedToken) || !vaultUnlocked || (classification !== "new" && classification !== "update"))
            return false
        save()
        return true
    }

    // The main-frame channel preserves submissions across document teardown.
    // A same-origin child may reach it only through the isolated top agent.
    // No vault/backend object is exposed to page content. The native frame scan
    // is authoritative for document identity and capture permission.
    QtObject {
        id: receiver
        WebChannel.id: "orielLoginCandidate"
        function submitFrameCandidate(ticket: string, documentId: string, origin: string, username: string, password: string, submitted: double): void {
            offer.receiveBridge(ticket, documentId, origin, username, password, submitted)
        }
        function cancelFrameCandidate(ticket: string, documentId: string, origin: string, submitted: double): void {
            offer.receiveNavigationIntent(ticket, documentId, origin, submitted)
        }
        function submitFrameUsername(ticket: string, documentId: string, origin: string, username: string, submitted: double): void {
            var known = offer.documents[documentId]
            if ((!known || !known.main) && offer.handoffUntil >= Date.now() && offer.handoffMain && offer.handoffMain.documentId === documentId)
                known = offer.handoffMain
            if (!known || !known.main || ticket !== offer.scopeToken || known.origin !== origin || known.top !== origin) {
                offer.trace("username-bridge-rejected")
                return
            }
            offer.receiveUsername(known, {
                documentId: documentId,
                origin: origin,
                username: username,
                submitted: submitted
            })
        }
    }
    WebChannel {
        id: channel
        registeredObjects: [receiver]
    }

    // Opt-in diagnostic events contain no URLs, account names, passwords or DOM text.
    function trace(code) {
        if (authDebug)
            console.info("ORIEL_AUTH " + code)
    }
    function receiveBridge(ticket, documentId, origin, username, password, submitted) {
        var known = documents[documentId]
        if (!known || !known.main) {
            if (handoffUntil >= Date.now() && handoffMain && handoffMain.main && handoffMain.documentId === documentId)
                known = handoffMain
            else
                known = relayDocuments.get(documentId)
        }
        var child = known && !known.main
        if (!known || ticket !== scopeToken || known.token !== ticket || known.origin !== origin || known.top !== origin || (child && (!Number.isFinite(known.relayUntil) || known.relayUntil < Date.now()))) {
            trace("bridge-rejected")
            return
        }
        receive(known, {
            documentId: documentId,
            origin: origin,
            username: username,
            password: password,
            submitted: submitted
        }, child === true, child !== true)
    }
    function receiveNavigationIntent(ticket, documentId, origin, submitted) {
        var age = Date.now() - submitted
        if (!captureEnabled || !contextAllowed || !Number.isFinite(submitted) || age < 0 || age > 10000)
            return
        var known = documents[documentId]
        var live = known && known.main && ticket === scopeToken && known.token === ticket && known.origin === origin && known.top === origin
        // A trusted link gesture may reach native IPC after its navigation.
        // It can still revoke only the exact accepted source submission.
        var source = candidateContextMatches() && candidate.main && candidate.sourceToken === ticket && candidate.documentId === documentId && candidate.origin === origin && candidate.top === origin
        if (!live && !source) {
            trace("navigation-intent-rejected")
            return
        }
        if (candidate && submitted < candidate.submitted)
            return
        navigationIntent = {
            token: ticket,
            documentId: documentId,
            origin: origin,
            submitted: submitted
        }
        forgetUsername()
        if (candidate) {
            trace("trusted-navigation-cancelled")
            clear()
        }
    }
    function rememberRelayDocument(item) {
        if (!captureEnabled || item.main || item.origin !== topOrigin || item.top !== topOrigin)
            return
        // Retain only a small native-authorized lease, never form data. This
        // survives the child document disappearing before IPC is delivered.
        item.relayUntil = Date.now() + 3500
        relayDocuments.delete(item.documentId)
        relayDocuments.set(item.documentId, item)
        if (relayDocuments.size > 24)
            relayDocuments.delete(relayDocuments.keys().next().value)
    }
    function forgetHandoff() {
        handoffMain = null
        handoffUntil = 0
        handoffTimer.stop()
    }
    function rememberHandoff(redirect) {
        // Redirects preserve the original ten-second deadline. A new trusted
        // form submission may instead hand off its newly verified document.
        if (redirect) {
            if (handoffUntil < Date.now())
                forgetHandoff()
            return
        }
        handoffMain = Object.values(documents).reverse().find(function (d) {
            return d.main && d.origin === topOrigin && d.token === scopeToken
        }) || null
        if (handoffMain) {
            handoffUntil = Date.now() + 10000
            handoffTimer.restart()
        } else
            forgetHandoff()
    }
    function currentOrigin() {
        return view ? app.originForUrl(view.url.toString()) : ""
    }
    function frameOrigin(frame) {
        try {
            return frame && frame.isValid ? app.originForUrl(frame.url.toString()) : ""
        } catch (_) {
            return ""
        }
    }
    function configure(target) {
        if (!agentSource || !target || target !== view || (!captureEnabled && !fillEnabled && !manualFillRequest) || target === configuredView)
            return
        // Agent is injected into every document, but only a native frame scan
        // can arm it. A short lease prevents capture on inactive/closed tabs.
        var agent = WebEngine.script()
        agent.name = "oriel-password-agent-v2"
        agent.sourceCode = agentSource
        agent.worldId = WebEngineScript.UserWorld
        agent.injectionPoint = WebEngineScript.DocumentReady
        agent.runsOnSubFrames = true
        target.userScripts.insert(agent)
        // WebChannel transport availability must not block native-frame mode.
        target.webChannelWorld = WebEngineScript.UserWorld
        if (target.webChannelWorld === WebEngineScript.UserWorld) {
            var library = WebEngine.script()
            library.name = "oriel-password-channel-v2"
            library.sourceUrl = "qrc:/qtwebchannel/qwebchannel.js"
            library.worldId = WebEngineScript.UserWorld
            library.injectionPoint = WebEngineScript.DocumentCreation
            library.runsOnSubFrames = false
            target.userScripts.insert(library)
            target.webChannel = channel
        }
        configuredView = target
    }
    function detach() {
        var target = configuredView
        configuredView = null
        if (!target || target !== view)
            return
        target.webChannel = null
        for (var name of ["oriel-password-agent-v2", "oriel-password-channel-v2"]) {
            var scripts = target.userScripts.find(name)
            for (var script of scripts)
                target.userScripts.remove(script)
        }
    }
    function wipeCandidate() {
        if (candidate) {
            candidate.password = ""
            candidate.username = ""
        }
        candidate = null
    }
    function forgetUsername() {
        if (usernameStage)
            usernameStage.username = ""
        usernameStage = null
        usernameExpiry.stop()
    }
    function usernameStageMatches() {
        return !!usernameStage && captureEnabled && contextAllowed && !!scopeToken && usernameStage.token === scopeToken && usernameStage.expires > Date.now() && usernameStage.origin === topOrigin && currentOrigin() === topOrigin && usernameStage.profile === app.state.active_profile && usernameStage.profile === pageSurface.tabState.profile_id && usernameStage.container === pageSurface.tabState.container_id && usernameStage.tab === pageSurface.tabId
    }
    function usernameHint(item) {
        if (!usernameStageMatches() || !formNavigation || !item || !item.main || !item.documentId || item.documentId === usernameStage.documentId || item.token !== scopeToken || item.origin !== topOrigin || item.top !== topOrigin || !stillCurrent(item, true))
            return null
        return {
            token: scopeToken,
            origin: topOrigin,
            documentId: item.documentId,
            sourceDocumentId: usernameStage.documentId,
            username: usernameStage.username,
            submitted: usernameStage.submitted,
            expires: usernameStage.expires
        }
    }
    function receiveUsername(item, value) {
        var age = Date.now() - value.submitted
        if (pendingRedirectOrigin || !captureEnabled || !contextAllowed || !scopeToken || !item.main || item.token !== scopeToken || item.top !== topOrigin || item.origin !== topOrigin || currentOrigin() !== topOrigin || pageSurface.tabState.profile_id !== app.state.active_profile || value.origin !== item.origin || value.documentId !== item.documentId || typeof value.username !== "string" || !value.username.trim() || value.username.length > 512 || !Number.isFinite(value.submitted) || age < 0 || age > 10000 || busy || saving || prompt.visible || (usernameStage && value.submitted <= usernameStage.submitted) || (candidate && value.submitted <= candidate.submitted))
            return
        forgetUsername()
        usernameStage = {
            username: value.username,
            documentId: item.documentId,
            origin: item.origin,
            token: scopeToken,
            submitted: value.submitted,
            expires: value.submitted + 120000,
            profile: pageSurface.tabState.profile_id,
            container: pageSurface.tabState.container_id,
            tab: pageSurface.tabId
        }
        usernameExpiry.interval = Math.max(1, usernameStage.expires - Date.now())
        usernameExpiry.restart()
        // A newly submitted identifier supersedes a failed password attempt;
        // an identifier alone must never become a save offer.
        if (candidate) {
            wipeCandidate()
            expiry.stop()
        }
        positiveSince = 0
        positiveProbes = 0
        classification = ""
        revision = ""
        message = ""
        if (handoffMain && handoffUntil >= Date.now() && item.documentId === handoffMain.documentId)
            formNavigation = true
        trace("username-stage-accepted")
    }
    function cancelScan() {
        ++scanSerial
        scanning = false
        outstanding = 0
        round = []
        scanTimeout.stop()
    }
    function scanTimedOut() {
        if (!scanning)
            return
        // Keep verified responses while marking missing frames incomplete.
        // Invalidate callbacks before processing the partial round so they
        // cannot append to this round or a subsequent scan.
        ++scanSerial
        outstanding = 0
        roundComplete = false
        finishScan()
        // Renew the 3.5-second renderer lease promptly after a 3-second timeout.
        Qt.callLater(arm)
    }
    function retireDocuments() {
        cancelScan()
        relayDocuments.clear()
        forgetHandoff()
        forgetUsername()
        lastAgentTrace = ""
        lastEvidenceTrace = ""
        mainScanFailed = false
        // Best effort immediate disarm; the isolated agent also enforces a
        // short lease independently if the frame vanished or is suspended.
        for (var key of Object.keys(documents)) {
            var item = documents[key]
            try {
                if (frameOrigin(item.frame) === item.origin)
                    item.frame.runJavaScript("globalThis.__orielPasswordAgent?.disarm()", WebEngineScript.UserWorld)
            } catch (_) {}
        }
        documents = ({})
        accounts = ({})
        choice = null
        fillBusy = false;
        ++fillSerial
        fillTimeout.stop()
        manualFillRequest = null
        manualTimeout.stop()
        if (chooser.visible)
            chooser.close()
    }
    function clear() {
        if (!initialized || clearing)
            return
        clearing = true;
        ++serial
        scopeToken = ""
        topOrigin = ""
        pendingRedirectOrigin = ""
        navigationIntent = null
        retireDocuments()
        wipeCandidate()
        formNavigation = false
        fullLoadStarted = false
        successfulLoad = false
        positiveSince = 0
        positiveProbes = 0
        classification = ""
        revision = ""
        busy = false
        saving = false
        message = ""
        expiry.stop()
        master.text = ""
        if (prompt.visible)
            prompt.close()
        clearing = false
    }
    function arm() {
        if (!initialized || !contextAllowed || !view)
            return
        if (configuredView !== view)
            configure(view)
        var origin = currentOrigin()
        if (!origin.startsWith("https://")) {
            if (scopeToken)
                clear()
            return
        }
        if (pendingRedirectOrigin) {
            if (origin !== pendingRedirectOrigin) {
                if (origin !== topOrigin)
                    clear()
                return
            }
            if (!commitRedirect(origin))
                return
        }
        if (scopeToken && topOrigin !== origin)
            clear()
        if (!scopeToken) {
            topOrigin = origin
            scopeToken = pageSurface.tabId + ":" + (++serial) + ":" + Date.now()
            trace("armed")
        }
        if (!scanning && !prompt.visible)
            scan()
    }
    function collectFrames() {
        var list = [], queue = [], complete = true, visited = 0
        try {
            queue.push({
                frame: view.mainFrame,
                depth: 0,
                sameChain: true
            })
        } catch (_) {
            return {
                frames: [],
                complete: false
            }
        }
        while (queue.length) {
            if (++visited > 24) {
                complete = false
                break
            }
            var node = queue.shift(), frame = node.frame
            if (!frame || !frame.isValid)
                continue
            var origin = frameOrigin(frame)
            // Require a genuine HTTPS top document and native frame URL. Empty
            // / opaque / about:blank / HTTP frames are never given credentials.
            if (origin && (frame.isMainFrame || (frame.size.width > 0 && frame.size.height > 0)))
                list.push({
                    frame: frame,
                    origin: origin,
                    top: topOrigin,
                    main: !!frame.isMainFrame,
                    autoAllowed: node.sameChain && origin === topOrigin
                })
            try {
                var children = frame.children
                if (children && node.depth < 5) {
                    for (var i = 0; i < children.length; ++i) {
                        if (queue.length + visited >= 24) {
                            complete = false
                            break
                        }
                        queue.push({
                            frame: children[i],
                            depth: node.depth + 1,
                            sameChain: node.sameChain && origin === topOrigin
                        })
                    }
                } else if (children && children.length)
                    complete = false
            } catch (_) {
                complete = false
            }
        }
        return {
            frames: list,
            complete: complete
        }
    }
    function stillCurrent(item, captureOnly) {
        // A parsed form may be usable while an unrelated resource is loading.
        // Capture scans can renew then; stored credentials still require the
        // completed-page check at every native fill boundary.
        return !pendingRedirectOrigin && contextAllowed && !!scopeToken && !!view && (captureOnly || !view.loading) && currentOrigin() === topOrigin && item.top === topOrigin && item.origin === frameOrigin(item.frame) && item.token === scopeToken
    }
    function scan() {
        if (pendingRedirectOrigin || !contextAllowed || !scopeToken || scanning || !view || prompt.visible)
            return
        var collection = collectFrames()
        if (!collection.frames.length)
            return
        var batch = ++scanSerial
        var token = scopeToken
        scanning = true
        outstanding = collection.frames.length
        round = []
        roundComplete = collection.complete
        scanTimeout.restart()
        for (var entry of collection.frames) {
            // Bind each asynchronous result to a native frame, its actual URL,
            // and the tab activation token. Never trust a DOM-reported origin.
            dispatchScan(entry, batch, token)
        }
    }
    function dispatchScan(item, batch, token) {
        item.token = token
        var hintSent = false
        function expressionFor(hint) {
            var manual = offer.manualFillMatches() && item.origin === offer.manualFillRequest.origin && item.autoAllowed
            // A ready card needs a live capture lease and pending deliveries,
            // not another form/status walk. A new accepted capture clears the
            // classification, so the existing timer resumes full scans.
            var transportOnly = !manual && offer.app.passwordNotificationsEnabled === true && offer.notificationAvailable
            return "JSON.stringify(globalThis.__orielPasswordAgent ? globalThis.__orielPasswordAgent.scan(" + JSON.stringify(token) + "," + JSON.stringify(item.origin) + "," + JSON.stringify(offer.captureEnabled) + "," + JSON.stringify((offer.fillEnabled || manual) && offer.vaultUnlocked && !offer.view.loading) + "," + JSON.stringify(!!offer.candidate) + "," + JSON.stringify(hint) + "," + JSON.stringify(!!manual) + "," + JSON.stringify(!!transportOnly) + ") : null)"
        }
        var expression = expressionFor(null)
        // Normal polling sends a short call, not the entire script. Lazy
        // bootstrap is needed only for a document loaded before configuration.
        function complete(raw, retry) {
            if (batch !== offer.scanSerial || token !== offer.scopeToken || !offer.scanning)
                return
            var result = null
            try {
                result = JSON.parse(raw || "null")
            } catch (_) {}
            if (!result && retry && offer.stillCurrent(item, true)) {
                try {
                    item.frame.runJavaScript(offer.agentSource + ";" + expression, WebEngineScript.UserWorld, function (value) {
                        complete(value, false)
                    })
                    return
                } catch (_) {}
            }
            if (offer.stillCurrent(item, true) && result && result.origin === item.origin && typeof result.documentId === "string") {
                item.documentId = result.documentId
                item.login = result.login
                item.state = result.state
                offer.documents[item.documentId] = item
                offer.rememberRelayDocument(item)
                if (item.main && offer.mainScanFailed) {
                    offer.mainScanFailed = false
                    offer.trace("main-scan-recovered")
                }
                if (offer.authDebug && item.main && typeof result.trace === "string" && result.trace !== offer.lastAgentTrace) {
                    offer.lastAgentTrace = result.trace
                    offer.trace("agent-" + result.trace)
                }
                if (result.usernameStep && offer.captureEnabled)
                    offer.receiveUsername(item, result.usernameStep)
                if (result.usernameStep)
                    result.usernameStep.username = ""
                if (result.navigationIntent)
                    offer.receiveNavigationIntent(token, item.documentId, item.origin, result.navigationIntent.submitted)
                if (result.candidate && offer.captureEnabled)
                    offer.receive(item, result.candidate)
                if (result.candidate) {
                    result.candidate.password = ""
                    result.candidate.username = ""
                }
                // Verify the new document first, then deliver its bounded
                // capture-only identity without waiting for another poll.
                var hint = !hintSent ? offer.usernameHint(item) : null
                if (hint) {
                    hintSent = true
                    try {
                        item.frame.runJavaScript(expressionFor(hint), WebEngineScript.UserWorld, function (value) {
                            complete(value, false)
                        })
                        return
                    } catch (_) {}
                }
                offer.round.push(item)
            } else {
                offer.roundComplete = false
                if (item.main && !offer.mainScanFailed) {
                    offer.mainScanFailed = true
                    offer.trace("main-scan-unavailable")
                }
            }
            if (--offer.outstanding === 0)
                offer.finishScan()
        }
        try {
            item.frame.runJavaScript(expression, WebEngineScript.UserWorld, function (raw) {
                complete(raw, true)
            })
        } catch (_) {
            complete(null, false)
        }
    }
    function finishScan() {
        scanTimeout.stop()
        scanning = false
        var found = round.slice()
        round = []
        var now = Date.now()
        for (var entry of relayDocuments) {
            if (entry[1].relayUntil < now)
                relayDocuments.delete(entry[0])
        }
        // Retain only live documents, except the submitted identity itself
        // (its candidate holds the origin, not a dereferenced stale frame).
        var next = ({}), nextAccounts = ({})
        for (var item of found) {
            next[item.documentId] = item
            if (accounts[item.documentId])
                nextAccounts[item.documentId] = accounts[item.documentId]
        }
        documents = next
        accounts = nextAccounts
        if (manualFillRequest) {
            performManualFill(found)
            return
        }
        if (candidate) {
            if (chooser.visible)
                chooser.close()
            choice = null
            checkSuccess(found, roundComplete)
            return
        }
        if (!fillEnabled || !vaultUnlocked || app.vaultStatus.busy || fillBusy || !contextAllowed)
            return
        // Prefer a deliberately interacted-with input over a background form.
        found.sort(function (a, b) {
            return Number(!!(b.login && b.login.focused)) - Number(!!(a.login && a.login.focused)) || Number(b.main) - Number(a.main)
        })
        for (var item of found) {
            if (item.login && stillCurrent(item)) {
                considerFill(item)
                break
            }
        }
    }
    function receive(item, value, teardownAuthorized, bridgeBound) {
        var age = Date.now() - value.submitted
        if (pendingRedirectOrigin || !captureEnabled || !contextAllowed || !scopeToken || item.token !== scopeToken || item.top !== topOrigin || currentOrigin() !== topOrigin || value.origin !== item.origin || value.documentId !== item.documentId || (!item.main && teardownAuthorized !== true && frameOrigin(item.frame) !== item.origin) || typeof value.username !== "string" || value.username.length > 512 || typeof value.password !== "string" || !value.password || value.password.length > 8192 || !Number.isFinite(value.submitted) || age < 0 || age > 10000) {
            trace("candidate-rejected")
            return
        }
        if (navigationIntent && navigationIntent.token === item.token && navigationIntent.documentId === item.documentId && navigationIntent.origin === item.origin && value.submitted <= navigationIntent.submitted) {
            trace("candidate-after-navigation")
            return
        }
        // The channel and scan may report the same trusted action. Deduplicate
        // using the renderer timestamp; a later retry replaces a failed attempt.
        if (candidate && (busy || saving || prompt.visible || candidate.origin !== item.origin || value.submitted <= candidate.submitted)) {
            if (bridgeBound === true && item.main && candidate.documentId === item.documentId && candidate.sourceToken === item.token && candidate.origin === item.origin && candidate.submitted === value.submitted)
                candidate.bridgeBound = true
            trace("candidate-duplicate-or-busy")
            return
        }
        if (item.main && handoffMain && handoffUntil >= Date.now() && item.documentId === handoffMain.documentId)
            formNavigation = true
        forgetUsername()
        wipeCandidate()
        candidate = {
            origin: item.origin,
            top: topOrigin,
            completionTop: topOrigin,
            documentId: item.documentId,
            sourceToken: item.token,
            bridgeBound: bridgeBound === true && item.main,
            main: item.main,
            username: value.username,
            password: value.password,
            profile: pageSurface.tabState.profile_id,
            container: pageSurface.tabState.container_id,
            tab: pageSurface.tabId,
            submitted: value.submitted,
            expires: Date.now() + 120000
        }
        classification = ""
        revision = ""
        message = ""
        positiveSince = 0
        positiveProbes = 0
        expiry.restart()
        if (chooser.visible)
            chooser.close()
        choice = null
        trace("candidate-accepted")
    }
    function candidateContextMatches() {
        return !!candidate && captureEnabled && contextAllowed && candidate.expires > Date.now() && candidate.profile === app.state.active_profile && candidate.profile === pageSurface.tabState.profile_id && candidate.container === pageSurface.tabState.container_id && candidate.tab === pageSurface.tabId
    }
    function matches() {
        return candidateContextMatches() && !pendingRedirectOrigin && !!scopeToken && candidate.completionTop === topOrigin && topOrigin === currentOrigin()
    }
    function commitRedirect(origin) {
        if (!candidateContextMatches()) {
            clear()
            return false
        }
        // A provisional URL change may precede the new native main frame.
        // Neither old document authority nor its username hint crosses origins.
        if (!pendingRedirectOrigin || origin !== pendingRedirectOrigin || frameOrigin(view.mainFrame) !== origin)
            return false
        topOrigin = origin
        candidate.completionTop = origin
        scopeToken = pageSurface.tabId + ":" + (++serial) + ":" + Date.now()
        pendingRedirectOrigin = ""
        trace("redirect-committed")
        return true
    }
    function scriptedCompletionAllowed(request) {
        // Qt reports location.assign()/replace() as LinkClickedNavigation too,
        // including userInitiated=true after an async login. The isolated
        // channel independently cancels real trusted link/Enter gestures.
        var type = request.navigationType
        if ((type !== WebEngineNavigationRequest.LinkClickedNavigation && type !== WebEngineNavigationRequest.OtherNavigation) || pendingRedirectOrigin || !candidateContextMatches() || !candidate.main || !candidate.bridgeBound || candidate.sourceToken !== scopeToken || candidate.origin !== topOrigin)
            return false
        var age = Date.now() - candidate.submitted
        var source = documents[candidate.documentId]
        return age >= 0 && age <= 10000 && !!source && source.main && source.token === scopeToken && source.origin === candidate.origin && source.top === topOrigin && source.state !== "error" && !(navigationIntent && navigationIntent.token === scopeToken && navigationIntent.documentId === candidate.documentId && navigationIntent.submitted >= candidate.submitted)
    }
    function beforeNavigation(request) {
        if (!request.isMainFrame)
            return
        relayDocuments.clear()
        if (manualFillRequest)
            finishManualFill(false, false)
        var next = app.originForUrl(request.url.toString())
        if (!scopeToken || !contextAllowed || prompt.visible || (app.passwordNotificationsEnabled === true && notificationAvailable)) {
            clear()
            return
        }
        var type = request.navigationType
        var scriptedCompletion = scriptedCompletionAllowed(request)
        if (pendingRedirectOrigin || next !== topOrigin) {
            // Federation can complete through a redirect or a native form.
            // Qt's hasFormData means IsFormSubmission, including GET; it does
            // not expose the HTTP method. Only an already accepted main-frame
            // credential is retained with its original origin and expiry.
            // No protocol tokens are inspected or credentials sent onward.
            var formSubmission = request.hasFormData === true && (type === WebEngineNavigationRequest.FormSubmittedNavigation || type === WebEngineNavigationRequest.OtherNavigation)
            var completion = type === WebEngineNavigationRequest.RedirectNavigation || formSubmission || scriptedCompletion
            var current = currentOrigin()
            if (!completion || !next.startsWith("https://") || !candidateContextMatches() || !candidate.main || candidate.origin !== candidate.top || candidate.completionTop !== topOrigin || (!formNavigation && !scriptedCompletion) || busy || saving || (current !== topOrigin && current !== pendingRedirectOrigin && current !== next)) {
                clear()
                return
            }
            if (!pendingRedirectOrigin) {
                ++serial
                retireDocuments()
            }
            formNavigation = true
            pendingRedirectOrigin = next
            successfulLoad = false
            positiveSince = 0
            positiveProbes = 0
            trace("redirect-pending")
            return
        }
        // Retain a same-origin form submission during native navigation, but
        // never mistake ordinary link/back/reload/typed navigation for login.
        if (type === WebEngineNavigationRequest.FormSubmittedNavigation || request.hasFormData === true || scriptedCompletion || ((formNavigation || handoffMain) && type === WebEngineNavigationRequest.RedirectNavigation) || (((candidate && Date.now() - candidate.submitted < 10000) || (usernameStageMatches() && Date.now() - usernameStage.submitted < 10000)) && type === WebEngineNavigationRequest.OtherNavigation)) {
            rememberHandoff(type === WebEngineNavigationRequest.RedirectNavigation)
            // An unconfirmed OtherNavigation is promoted only by an accepted
            // trusted submission, never by a navigation event alone.
            if (type !== WebEngineNavigationRequest.RedirectNavigation || candidate || usernameStage || formNavigation)
                formNavigation = true
            successfulLoad = false
            positiveSince = 0
            positiveProbes = 0
            trace("form-navigation")
            return
        }
        if (!candidate && !usernameStage && type === WebEngineNavigationRequest.OtherNavigation) {
            rememberHandoff(false)
            return
        }
        clear()
    }
    function urlChanged() {
        if (manualFillRequest && !manualFillMatches())
            finishManualFill(false, false)
        var origin = currentOrigin()
        if (pendingRedirectOrigin && origin === pendingRedirectOrigin) {
            commitRedirect(origin)
            return
        }
        if (scopeToken && origin !== topOrigin)
            clear()
    }
    function loadingStarted() {
        if (manualFillRequest)
            finishManualFill(false, false)
        fullLoadStarted = true
        successfulLoad = false
        cancelScan()
        positiveSince = 0
        positiveProbes = 0
        if (chooser.visible)
            chooser.close()
        choice = null
        accounts = ({})
    }
    function loadingSucceeded(info) {
        if (info.isErrorPage || info.errorCode >= 400) {
            clear()
            return
        }
        // WebChannel delivery can arrive after the new document commits.
        // Keep only the bounded same-origin handoff until it is resolved.
        if (formNavigation || (handoffMain && handoffUntil >= Date.now()))
            successfulLoad = true
        else if (fullLoadStarted) {
            // Do not discard trusted typing collected after DOM readiness but
            // before a slow image/frame finished. Ordinary navigation already
            // clears the previous scope in beforeNavigation().
            var readyMain = Object.values(documents).some(function (d) {
                return d.main && !!d.documentId && stillCurrent(d, true)
            })
            if (!readyMain)
                clear()
        }
        trace("load-succeeded")
        fullLoadStarted = false
        Qt.callLater(arm)
    }
    function checkSuccess(found, complete) {
        if (pendingRedirectOrigin)
            return
        if (!matches()) {
            clear()
            return
        }
        if (busy || prompt.visible || (app.passwordNotificationsEnabled === true && notificationAvailable) || view.loading || Date.now() - candidate.submitted < 1000)
            return
        if (formNavigation && !successfulLoad)
            return
        var sameDocument = found.find(function (d) {
            return d.documentId === candidate.documentId
        })
        var matching = found.filter(function (d) {
            return d.origin === candidate.origin || (candidate.main && d.origin === candidate.completionTop)
        })
        // A live password/OTP/validation error blocks the offer. If an iframe
        // has detached, require a complete scan of the current native tree.
        // A vanished form is still only a heuristic, so consent UI is explicit.
        var positive = false
        if (sameDocument)
            positive = sameDocument.state === "gone"
        else if (candidate.main) {
            // A successful main-document transition must have a verified new
            // main-frame result, but unrelated frame failures cannot veto it.
            var main = matching.find(function (d) {
                return d.main && d.origin === candidate.completionTop
            })
            positive = successfulLoad && !!main && main.state === "gone" && matching.every(function (d) {
                return d.state === "gone"
            })
        } else
            positive = complete && matching.every(function (d) {
                return d.state === "gone"
            })
        if (!positive) {
            var evidence = sameDocument ? sameDocument.state : matching.some(function (d) {
                return d.state === "error"
            }) ? "error" : matching.some(function (d) {
                return d.state === "login"
            }) ? "login" : "unverified"
            if (lastEvidenceTrace !== evidence) {
                lastEvidenceTrace = evidence
                trace("waiting-" + evidence)
            }
            positiveSince = 0
            positiveProbes = 0
            return
        }
        lastEvidenceTrace = ""
        if (!positiveSince)
            positiveSince = Date.now()
        if (++positiveProbes >= 3 && Date.now() - positiveSince >= 1500) {
            trace("offer-eligible")
            classify()
        }
    }
    function record() {
        return {
            origin: candidate.origin,
            container_id: candidate.container,
            username: candidate.username,
            password: candidate.password
        }
    }
    function classify() {
        if (!matches()) {
            clear()
            return
        }
        if (!vaultUnlocked) {
            classification = "locked"
            trace("vault-locked")
            if (app.passwordNotificationsEnabled !== true && !prompt.visible)
                prompt.open()
            return
        }
        if (!candidate.username.trim()) {
            // The page supplied a password, not a reliable account identity.
            // Resolve it in native UI before inspecting or writing the vault.
            classification = "identity"
            trace("identity-required")
            if (app.passwordNotificationsEnabled !== true && !prompt.visible)
                prompt.open()
            return
        }
        busy = true
        classification = "checking"
        trace("vault-inspect")
        var ticket = serial
        app.vaultCall("frame_login_inspect", {
            tab_id: candidate.tab,
            top_origin: candidate.completionTop,
            record: record()
        }, function (result) {
            if (ticket !== offer.serial || !offer.matches())
                return
            offer.busy = false
            if (!result.ok) {
                offer.trace("vault-inspect-rejected")
                if (!offer.vaultUnlocked) {
                    offer.classification = "locked"
                    if (offer.app.passwordNotificationsEnabled !== true && !prompt.visible)
                        prompt.open()
                    return
                }
                offer.clear()
                offer.app.toast(qsTranslate("OrielUI", "Nie udało się sprawdzić wpisu w sejfie."))
                return
            }
            if (result.kind === "same") {
                offer.trace("already-saved")
                offer.clear()
                return
            }
            if ((result.kind !== "new" && result.kind !== "update") || typeof result.revision !== "string") {
                offer.trace("vault-reply-invalid")
                offer.clear()
                return
            }
            offer.classification = result.kind
            offer.revision = result.revision
            offer.trace("prompt-open")
            if (offer.app.passwordNotificationsEnabled !== true && !prompt.visible)
                prompt.open()
        })
    }
    function resolveIdentity() {
        if (!matches()) {
            clear()
            return
        }
        if (classification !== "identity" || busy || !vaultUnlocked || !identityInput.text.trim() || identityInput.text.length > 512)
            return
        candidate.username = identityInput.text
        identityInput.text = ""
        message = ""
        classify()
    }
    function unlock() {
        if (!matches() || busy || !vaultExists || !master.text)
            return
        var ticket = serial
        busy = true
        message = ""
        var entered = master.text
        master.text = ""
        app.vaultCall("unlock", {
            password: entered,
            remember_keychain: false
        }, function (result) {
            if (ticket !== offer.serial || !offer.matches())
                return
            offer.busy = false
            if (!result.ok) {
                offer.message = qsTranslate("OrielUI", "Nie udało się odblokować sejfu.")
                return
            }
            offer.classify()
        })
        entered = ""
    }
    function save() {
        if (!matches() || busy || !vaultUnlocked || (classification !== "new" && classification !== "update"))
            return
        var ticket = serial
        busy = true
        saving = true
        app.vaultCall("frame_login_save", {
            tab_id: candidate.tab,
            top_origin: candidate.completionTop,
            record: record(),
            kind: classification,
            revision: revision
        }, function (result) {
            if (ticket !== offer.serial)
                return
            offer.busy = false
            offer.saving = false
            if (result.ok) {
                offer.clear()
                offer.app.toast(qsTranslate("OrielUI", "Zapisano dane logowania w sejfie."))
                return
            }
            if (offer.matches()) {
                offer.message = qsTranslate("OrielUI", "Sejf lub strona uległy zmianie. Sprawdź dane ponownie.")
                offer.classify()
            } else
                offer.clear()
        })
    }
    function fillArgs(item) {
        return {
            tab_id: pageSurface.tabId,
            top_origin: topOrigin,
            origin: item.origin,
            container_id: pageSurface.tabState.container_id,
            token: scopeToken,
            document_id: item.documentId,
            form_key: item.login.key
        }
    }
    function requestManualFill(record) {
        if (!initialized || !pageContextAllowed || !vaultUnlocked || !view || !record || typeof record.id !== "string" || !record.id || record.id.length > 200 || record.origin !== currentOrigin() || !record.origin.startsWith("https://") || record.container_id !== pageSurface.tabState.container_id)
            return false
        clear()
        // The native button selects an account, not a document or password.
        // Resolve the live form first, then request only that account's secret.
        manualFillRequest = {
            id: record.id,
            origin: record.origin,
            profile: pageSurface.tabState.profile_id,
            container: pageSurface.tabState.container_id,
            tab: pageSurface.tabId,
            url: view.url.toString(),
            expires: Date.now() + 10000
        }
        manualTimeout.restart()
        configure(view)
        arm()
        return true
    }
    function manualFillMatches() {
        return !!manualFillRequest && pageContextAllowed && vaultUnlocked && !!view && manualFillRequest.expires > Date.now() && manualFillRequest.profile === app.state.active_profile && manualFillRequest.profile === pageSurface.tabState.profile_id && manualFillRequest.tab === pageSurface.tabId && manualFillRequest.tab === app.state.active_id && manualFillRequest.container === pageSurface.tabState.container_id && manualFillRequest.origin === currentOrigin() && manualFillRequest.url === view.url.toString()
    }
    function finishManualFill(success, notify) {
        var hadRequest = !!manualFillRequest
        manualFillRequest = null
        manualTimeout.stop();
        ++fillSerial
        fillBusy = false
        fillTimeout.stop()
        if (hadRequest && notify !== false)
            app.toast(success ? qsTranslate("OrielUI", "Wypełniono dane logowania. Formularz nie został wysłany.") : qsTranslate("OrielUI", "Nie znaleziono właściwego formularza logowania."))
    }
    function performManualFill(found) {
        if (!manualFillMatches()) {
            finishManualFill(false, false)
            return
        }
        if (fillBusy || view.loading || app.vaultStatus.busy)
            return
        var targets = found.filter(function (item) {
            return item.login && item.origin === manualFillRequest.origin && item.autoAllowed && stillCurrent(item)
        })
        var focused = targets.filter(function (item) {
            return item.login.focused
        })
        if (focused.length)
            targets = focused
        if (targets.length > 1) {
            finishManualFill(false)
            return
        }
        if (targets.length === 1)
            fillAccount(targets[0], manualFillRequest.id, false, true)
    }
    function considerFill(item) {
        var doc = item.documentId, key = item.login.key, cache = accounts[doc]
        if (cache && cache.key === key && cache.retryAfter) {
            if (Date.now() < cache.retryAfter)
                return
            cache = null
        }
        if (!cache || cache.key !== key) {
            cache = {
                key: key,
                loading: true,
                records: [],
                attempted: false,
                interaction: 0,
                retryAfter: 0
            }
            accounts[doc] = cache
            var ticket = serial
            app.vaultCall("frame_accounts", fillArgs(item), function (result) {
                if (ticket !== offer.serial || !offer.contextAllowed || !offer.vaultUnlocked || offer.accounts[doc] !== cache)
                    return
                cache.loading = false
                if (!result.ok || !Array.isArray(result.records)) {
                    cache.retryAfter = Date.now() + 2000
                    return
                }
                cache.records = result.records
                var live = offer.documents[doc]
                if (live && live.login && live.login.key === key && offer.stillCurrent(live) && !offer.candidate)
                    offer.presentAccounts(live, cache)
            })
            return
        }
        if (!cache.loading)
            presentAccounts(item, cache)
    }
    function presentAccounts(item, cache) {
        if (!cache.records.length || fillBusy || !fillEnabled || !vaultUnlocked || !stillCurrent(item))
            return
        if (!cache.attempted && cache.records.length === 1 && item.autoAllowed && !chooser.visible) {
            cache.attempted = true
            fillAccount(item, cache.records[0].id, true)
            return
        }
        // Cross-origin and multi-account fills always require deliberate native
        // selection. Never fill merely because a foreign iframe was embedded.
        if (!chooser.visible && item.login.focused && item.login.interaction > cache.interaction) {
            cache.interaction = item.login.interaction
            choice = {
                item: item,
                records: cache.records,
                top: topOrigin
            }
            chooser.open()
        }
    }
    function fillAccount(item, id, automatic, explicitManual) {
        var manual = explicitManual === true && !automatic && manualFillMatches() && id === manualFillRequest.id && item.origin === manualFillRequest.origin && item.autoAllowed
        if (fillBusy || (!fillEnabled && !manual) || !vaultUnlocked || !stillCurrent(item) || !item.login || candidate || (pageSurface.tabState.private && !manual) || (explicitManual === true && !manual) || (automatic && (!item.autoAllowed || item.origin !== topOrigin)))
            return
        var args = fillArgs(item)
        args.id = id
        args.manual = manual
        var ticket = serial
        var fillTicket = ++fillSerial
        fillBusy = true
        fillTimeout.restart()
        if (chooser.visible)
            chooser.close()
        choice = null
        app.vaultCall(automatic ? "frame_autofill" : "frame_fill", args, function (result) {
            if (ticket !== offer.serial || fillTicket !== offer.fillSerial) {
                if (result.script)
                    result.script = ""
                return
            }
            if (!result.ok || !result.script || (!offer.fillEnabled && !manual) || !offer.vaultUnlocked || !offer.stillCurrent(item) || offer.candidate || (manual && !offer.manualFillMatches())) {
                if (result.script)
                    result.script = ""
                if (manual)
                    offer.finishManualFill(false)
                else {
                    offer.fillBusy = false
                    fillTimeout.stop()
                }
                return
            }
            try {
                item.frame.runJavaScript(result.script, WebEngineScript.UserWorld, function (value) {
                    if (ticket !== offer.serial || fillTicket !== offer.fillSerial)
                        return
                    offer.fillBusy = false
                    fillTimeout.stop()
                    if (manual)
                        offer.finishManualFill(!!value && value.ok === true)
                    else if (!automatic && (!value || value.ok !== true))
                        offer.app.toast(qsTranslate("OrielUI", "Formularz zmienił się. Kliknij pole logowania ponownie."))
                })
            } catch (_) {
                if (manual)
                    offer.finishManualFill(false)
                else {
                    offer.fillBusy = false
                    fillTimeout.stop()
                }
            }
            result.script = ""
        })
    }
    onCaptureEnabledChanged: if (initialized) {
        clear()
        if (captureEnabled || fillEnabled)
            Qt.callLater(arm)
        else
            detach()
    }
    onFillEnabledChanged: if (initialized) {
        clear()
        if (captureEnabled || fillEnabled)
            Qt.callLater(arm)
        else
            detach()
    }
    onContextAllowedChanged: if (initialized) {
        if (!contextAllowed)
            clear()
        else
            Qt.callLater(arm)
    }
    onContextKeyChanged: if (initialized)
        clear()
    onViewChanged: if (initialized && configuredView !== view) {
        clear()
        configuredView = null
        if (view)
            configure(view)
    }
    onVaultUnlockedChanged: if (initialized) {
        accounts = ({})
        if (!vaultUnlocked) {
            if (manualFillRequest)
                finishManualFill(false)
            if (chooser.visible)
                chooser.close()
            choice = null
            // The worker can expire an idle session while inspecting a login.
            // Its status signal precedes the result, whose callback must still
            // be able to offer an unlock for this unchanged login context.
            var inspectingCurrent = classification === "checking" && matches()
            if (candidate && classification !== "locked" && !saving && !inspectingCurrent)
                clear()
        } else
            Qt.callLater(arm)
    }
    Component.onCompleted: {
        initialized = true
        if (view)
            configure(view)
        Qt.callLater(arm)
    }
    Component.onDestruction: {
        wipeCandidate()
        forgetUsername()
    }
    Timer {
        id: scanner
        interval: 800
        repeat: true
        running: offer.contextAllowed && !prompt.visible
        onTriggered: offer.arm()
    }
    Timer {
        id: scanTimeout
        interval: 3000
        repeat: false
        onTriggered: offer.scanTimedOut()
    }
    Timer {
        id: fillTimeout
        interval: 5000
        repeat: false
        onTriggered: {
            if (offer.manualFillRequest)
                offer.finishManualFill(false)
            else {
                ++offer.fillSerial
                offer.fillBusy = false
            }
        }
    }
    Timer {
        id: manualTimeout
        interval: 10000
        repeat: false
        onTriggered: offer.finishManualFill(false)
    }
    Timer {
        id: expiry
        interval: 120000
        repeat: false
        onTriggered: offer.clear()
    }
    Timer {
        id: handoffTimer
        interval: 10000
        repeat: false
        onTriggered: offer.forgetHandoff()
    }
    Timer {
        id: usernameExpiry
        interval: 120000
        repeat: false
        onTriggered: offer.forgetUsername()
    }

    Popup {
        id: chooser
        parent: offer.pageSurface
        width: Math.min(390 * offer.app.uiScale, Math.max(1, parent.width - 18))
        x: Math.max(0, parent.width - width - 9)
        y: offer.pageSurface.inPane ? 42 * offer.app.uiScale : 9
        padding: 16 * offer.app.uiScale
        focus: false
        modal: false
        popupType: Popup.Item
        closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside
        onClosed: offer.choice = null
        enter: PopupFade {
            motionTheme: offer.app.theme
            zooming: true
        }
        // Clear account data immediately on dismissal. Do not retain a closing
        // credential popup for the sake of an animation.
        exit: Transition {}
        background: Rectangle {
            radius: 15 * offer.app.uiScale
            color: offer.app.theme.card
            border.width: 1
            border.color: offer.app.theme.border
            Rectangle {
                anchors.fill: parent
                anchors.margins: -3
                radius: parent.radius + 3
                color: "#18000000"
                z: -1
            }
        }
        contentItem: ColumnLayout {
            spacing: 10 * offer.app.uiScale
            RowLayout {
                Layout.fillWidth: true
                spacing: 10 * offer.app.uiScale
                Rectangle {
                    Layout.preferredWidth: 36 * offer.app.uiScale
                    Layout.preferredHeight: Layout.preferredWidth
                    radius: 11 * offer.app.uiScale
                    color: offer.app.theme.iconTile
                    Icon {
                        anchors.centerIn: parent
                        width: 21 * offer.app.uiScale
                        height: width
                        name: "key"
                        tint: offer.app.theme.accent
                    }
                }
                ColumnLayout {
                    Layout.fillWidth: true
                    Layout.minimumWidth: 0
                    spacing: 3
                    Text {
                        text: qsTranslate("OrielUI", "SEJF HASEŁ")
                        color: offer.app.theme.muted
                        font.pixelSize: 9 * offer.app.uiScale
                        font.weight: Font.DemiBold
                        font.letterSpacing: 1.1
                    }
                    Text {
                        Layout.fillWidth: true
                        text: qsTranslate("OrielUI", "Wybierz zapisane konto")
                        color: offer.app.theme.ink
                        font.weight: Font.DemiBold
                        font.pixelSize: 16 * offer.app.uiScale
                        wrapMode: Text.WordWrap
                    }
                }
            }
            Rectangle {
                Layout.fillWidth: true
                implicitHeight: chooserOrigin.implicitHeight + 20 * offer.app.uiScale
                radius: 9 * offer.app.uiScale
                color: offer.app.theme.field
                border.color: offer.app.theme.border
                ColumnLayout {
                    id: chooserOrigin
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.top: parent.top
                    anchors.margins: 10 * offer.app.uiScale
                    spacing: 5 * offer.app.uiScale
                    Text {
                        Layout.fillWidth: true
                        text: qsTranslate("OrielUI", "Witryna logowania")
                        color: offer.app.theme.muted
                        font.pixelSize: 10 * offer.app.uiScale
                    }
                    Text {
                        Layout.fillWidth: true
                        text: offer.choice ? offer.choice.item.origin : ""
                        color: offer.app.theme.ink
                        font.weight: Font.Medium
                        font.pixelSize: 13 * offer.app.uiScale
                        textFormat: Text.PlainText
                        wrapMode: Text.WrapAnywhere
                    }
                    Text {
                        Layout.fillWidth: true
                        visible: !!offer.choice && offer.choice.top !== offer.choice.item.origin
                        text: offer.choice ? qsTranslate("OrielUI", "Formularz osadzony na: ") + offer.choice.top : ""
                        color: offer.app.theme.muted
                        font.pixelSize: 11 * offer.app.uiScale
                        textFormat: Text.PlainText
                        wrapMode: Text.WrapAnywhere
                    }
                }
            }
            ScrollView {
                id: accountList
                Layout.fillWidth: true
                Layout.preferredHeight: Math.min(224, Math.max(44, (offer.choice ? offer.choice.records.length : 0) * 50)) * offer.app.uiScale
                contentWidth: availableWidth
                clip: true
                ScrollBar.horizontal.policy: ScrollBar.AlwaysOff
                Column {
                    width: accountList.availableWidth
                    spacing: 5 * offer.app.uiScale
                    Repeater {
                        model: offer.choice ? offer.choice.records : []
                        Button {
                            id: accountButton
                            required property var modelData
                            width: accountList.availableWidth
                            height: 45 * offer.app.uiScale
                            text: String(modelData.username || qsTranslate("OrielUI", "Konto bez loginu")).slice(0, 100)
                            Accessible.name: qsTranslate("OrielUI", "Uzupełnij: ") + text
                            hoverEnabled: true
                            leftPadding: 9 * offer.app.uiScale
                            rightPadding: 10 * offer.app.uiScale
                            enabled: !!offer.choice && !offer.fillBusy
                            onClicked: if (offer.choice)
                                offer.fillAccount(offer.choice.item, modelData.id, false)
                            contentItem: RowLayout {
                                spacing: 9 * offer.app.uiScale
                                Rectangle {
                                    Layout.preferredWidth: 28 * offer.app.uiScale
                                    Layout.preferredHeight: Layout.preferredWidth
                                    radius: 8 * offer.app.uiScale
                                    color: offer.app.theme.iconTile
                                    Icon {
                                        anchors.centerIn: parent
                                        width: 16 * offer.app.uiScale
                                        height: width
                                        name: "key"
                                        tint: offer.app.theme.accent
                                    }
                                }
                                ColumnLayout {
                                    Layout.fillWidth: true
                                    Layout.minimumWidth: 0
                                    spacing: 1
                                    Text {
                                        Layout.fillWidth: true
                                        text: accountButton.text
                                        textFormat: Text.PlainText
                                        elide: Text.ElideRight
                                        color: offer.app.theme.ink
                                        font.pixelSize: 12 * offer.app.uiScale
                                        font.weight: Font.DemiBold
                                    }
                                    Text {
                                        Layout.fillWidth: true
                                        text: qsTranslate("OrielUI", "Uzupełnij dane logowania")
                                        color: offer.app.theme.muted
                                        font.pixelSize: 10 * offer.app.uiScale
                                        elide: Text.ElideRight
                                    }
                                }
                                Icon {
                                    name: "chevron"
                                    tint: offer.app.theme.muted
                                    Layout.preferredWidth: 13 * offer.app.uiScale
                                    Layout.preferredHeight: Layout.preferredWidth
                                }
                            }
                            background: Rectangle {
                                radius: 9 * offer.app.uiScale
                                color: accountButton.down ? offer.app.theme.listPressed : accountButton.hovered || accountButton.visualFocus ? offer.app.theme.listHover : offer.app.theme.subtle
                                border.width: accountButton.visualFocus ? 2 : 1
                                border.color: accountButton.visualFocus ? offer.app.theme.accent : offer.app.theme.border
                                Behavior on color {
                                    enabled: offer.app.theme.motionEnabled
                                    ColorAnimation {
                                        duration: offer.app.theme.interactionDuration
                                    }
                                }
                            }
                        }
                    }
                }
            }
            Rectangle {
                Layout.fillWidth: true
                Layout.preferredHeight: 1
                color: offer.app.theme.divider
            }
            RowLayout {
                Layout.fillWidth: true
                Icon {
                    name: "shield"
                    tint: offer.app.theme.muted
                    Layout.preferredWidth: 14 * offer.app.uiScale
                    Layout.preferredHeight: Layout.preferredWidth
                }
                Text {
                    Layout.fillWidth: true
                    text: qsTranslate("OrielUI", "Dane z lokalnego sejfu")
                    color: offer.app.theme.muted
                    font.pixelSize: 10 * offer.app.uiScale
                    wrapMode: Text.WordWrap
                }
                OrielAction {
                    motionTheme: offer.app.theme
                    text: qsTranslate("OrielUI", "Anuluj")
                    onClicked: chooser.close()
                }
            }
        }
    }

    Popup {
        id: prompt
        parent: offer.pageSurface
        width: Math.min(390 * offer.app.uiScale, Math.max(1, parent.width - 18))
        x: Math.max(0, parent.width - width - 9)
        y: offer.pageSurface.inPane ? 42 * offer.app.uiScale : 9
        padding: 16 * offer.app.uiScale
        focus: true
        modal: false
        popupType: Popup.Item
        closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside
        onOpened: offer.trace("prompt-visible")
        onClosed: if (offer.candidate)
            offer.clear()
        enter: PopupFade {
            motionTheme: offer.app.theme
            zooming: true
        }
        // Keep the original synchronous cleanup on close.
        exit: Transition {}
        background: Rectangle {
            radius: 15 * offer.app.uiScale
            color: offer.app.theme.card
            border.width: 1
            border.color: offer.app.theme.border
            Rectangle {
                anchors.fill: parent
                anchors.margins: -3
                radius: parent.radius + 3
                color: "#18000000"
                z: -1
            }
        }
        contentItem: ColumnLayout {
            spacing: 10 * offer.app.uiScale
            RowLayout {
                Layout.fillWidth: true
                spacing: 10 * offer.app.uiScale
                Rectangle {
                    Layout.preferredWidth: 36 * offer.app.uiScale
                    Layout.preferredHeight: Layout.preferredWidth
                    radius: 11 * offer.app.uiScale
                    color: offer.app.theme.iconTile
                    Icon {
                        anchors.centerIn: parent
                        width: 21 * offer.app.uiScale
                        height: width
                        name: "key"
                        tint: offer.app.theme.accent
                    }
                }
                ColumnLayout {
                    Layout.fillWidth: true
                    Layout.minimumWidth: 0
                    spacing: 3
                    Text {
                        text: qsTranslate("OrielUI", "SEJF HASEŁ")
                        color: offer.app.theme.muted
                        font.pixelSize: 9 * offer.app.uiScale
                        font.weight: Font.DemiBold
                        font.letterSpacing: 1.1
                    }
                    Text {
                        Layout.fillWidth: true
                        text: offer.classification === "update" ? qsTranslate("OrielUI", "Zaktualizować hasło?") : qsTranslate("OrielUI", "Zapisać dane logowania?")
                        color: offer.app.theme.ink
                        font.weight: Font.DemiBold
                        font.pixelSize: 16 * offer.app.uiScale
                        wrapMode: Text.WordWrap
                    }
                }
            }
            Rectangle {
                Layout.fillWidth: true
                implicitHeight: candidateDetails.implicitHeight + 20 * offer.app.uiScale
                radius: 9 * offer.app.uiScale
                color: offer.app.theme.field
                border.color: offer.app.theme.border
                ColumnLayout {
                    id: candidateDetails
                    anchors.top: parent.top
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.margins: 10 * offer.app.uiScale
                    spacing: 5 * offer.app.uiScale
                    Text {
                        Layout.fillWidth: true
                        text: qsTranslate("OrielUI", "Witryna logowania")
                        color: offer.app.theme.muted
                        font.pixelSize: 10 * offer.app.uiScale
                    }
                    Text {
                        Layout.fillWidth: true
                        text: offer.candidate ? offer.candidate.origin : ""
                        color: offer.app.theme.ink
                        font.weight: Font.Medium
                        font.pixelSize: 13 * offer.app.uiScale
                        textFormat: Text.PlainText
                        wrapMode: Text.WrapAnywhere
                    }
                    Text {
                        Layout.fillWidth: true
                        visible: !!offer.candidate && offer.candidate.origin !== offer.candidate.top
                        text: offer.candidate ? qsTranslate("OrielUI", "Formularz osadzony na: ") + offer.candidate.top : ""
                        color: offer.app.theme.muted
                        font.pixelSize: 11 * offer.app.uiScale
                        textFormat: Text.PlainText
                        wrapMode: Text.WrapAnywhere
                    }
                    Rectangle {
                        Layout.fillWidth: true
                        Layout.preferredHeight: 1
                        color: offer.app.theme.divider
                    }
                    Text {
                        Layout.fillWidth: true
                        text: qsTranslate("OrielUI", "Login")
                        color: offer.app.theme.muted
                        font.pixelSize: 10 * offer.app.uiScale
                    }
                    Text {
                        Layout.fillWidth: true
                        visible: offer.classification !== "identity"
                        text: offer.classification !== "identity" && offer.candidate ? offer.candidate.username : ""
                        color: offer.app.theme.ink
                        font.pixelSize: 13 * offer.app.uiScale
                        textFormat: Text.PlainText
                        wrapMode: Text.WrapAnywhere
                    }
                    OrielField {
                        id: identityInput
                        objectName: "orielLoginIdentityInput"
                        motionTheme: offer.app.theme
                        Layout.fillWidth: true
                        visible: offer.classification === "identity"
                        enabled: !offer.busy
                        maximumLength: 512
                        placeholderText: qsTranslate("OrielUI", "Login lub e-mail")
                        Accessible.name: placeholderText
                        onVisibleChanged: if (!visible)
                            text = ""
                        onAccepted: offer.resolveIdentity()
                    }
                }
            }
            Text {
                Layout.fillWidth: true
                visible: offer.classification === "identity"
                text: qsTranslate("OrielUI", "Podaj login konta, dla którego zapisać hasło.")
                color: offer.app.theme.muted
                font.pixelSize: 12 * offer.app.uiScale
                wrapMode: Text.WordWrap
            }
            RowLayout {
                Layout.fillWidth: true
                spacing: 7 * offer.app.uiScale
                Icon {
                    name: "shield"
                    tint: offer.app.theme.muted
                    Layout.preferredWidth: 15 * offer.app.uiScale
                    Layout.preferredHeight: Layout.preferredWidth
                }
                Text {
                    Layout.fillWidth: true
                    text: qsTranslate("OrielUI", "Zapisz tylko, jeśli logowanie się powiodło.")
                    color: offer.app.theme.muted
                    font.pixelSize: 11 * offer.app.uiScale
                    wrapMode: Text.WordWrap
                }
            }
            Text {
                Layout.fillWidth: true
                visible: offer.classification === "locked"
                text: offer.vaultExists ? qsTranslate("OrielUI", "Odblokuj sejf, aby sprawdzić, czy to nowe konto.") : qsTranslate("OrielUI", "Najpierw skonfiguruj sejf haseł. Potem zaloguj się ponownie.")
                color: offer.app.theme.muted
                font.pixelSize: 12 * offer.app.uiScale
                wrapMode: Text.WordWrap
            }
            OrielField {
                id: master
                motionTheme: offer.app.theme
                Layout.fillWidth: true
                visible: offer.classification === "locked" && offer.vaultExists
                enabled: !offer.busy
                echoMode: TextInput.Password
                placeholderText: qsTranslate("OrielUI", "Hasło główne")
                Accessible.name: placeholderText
                onAccepted: offer.unlock()
            }
            Text {
                Layout.fillWidth: true
                visible: offer.message !== ""
                text: offer.message
                textFormat: Text.PlainText
                color: offer.app.theme.danger
                wrapMode: Text.WordWrap
            }
            Rectangle {
                Layout.fillWidth: true
                Layout.preferredHeight: 1
                color: offer.app.theme.divider
            }
            GridLayout {
                Layout.fillWidth: true
                columns: prompt.availableWidth < 220 * offer.app.uiScale ? 1 : 2
                columnSpacing: 8 * offer.app.uiScale
                rowSpacing: 6 * offer.app.uiScale
                OrielAction {
                    motionTheme: offer.app.theme
                    Layout.fillWidth: true
                    text: qsTranslate("OrielUI", "Nie teraz")
                    enabled: !offer.saving
                    onClicked: offer.clear()
                }
                OrielAction {
                    motionTheme: offer.app.theme
                    Layout.fillWidth: true
                    primary: true
                    visible: offer.classification === "locked" && !offer.vaultExists
                    text: qsTranslate("OrielUI", "Sejf haseł")
                    onClicked: {
                        offer.clear()
                        offer.app.act("route", {
                            route: "vault"
                        })
                    }
                }
                OrielAction {
                    motionTheme: offer.app.theme
                    Layout.fillWidth: true
                    primary: true
                    visible: offer.classification === "locked" && offer.vaultExists
                    text: qsTranslate("OrielUI", "Odblokuj")
                    enabled: !offer.busy && !!master.text
                    onClicked: offer.unlock()
                }
                OrielAction {
                    motionTheme: offer.app.theme
                    Layout.fillWidth: true
                    primary: true
                    objectName: "orielConfirmLoginIdentity"
                    visible: offer.classification === "identity"
                    text: qsTranslate("OrielUI", "Potwierdź login")
                    enabled: !offer.busy && offer.vaultUnlocked && !!identityInput.text.trim()
                    onClicked: offer.resolveIdentity()
                }
                OrielAction {
                    motionTheme: offer.app.theme
                    Layout.fillWidth: true
                    primary: true
                    visible: offer.classification === "new" || offer.classification === "update"
                    text: offer.classification === "update" ? qsTranslate("OrielUI", "Aktualizuj") : qsTranslate("OrielUI", "Zapisz")
                    enabled: !offer.busy && offer.vaultUnlocked
                    onClicked: offer.save()
                }
            }
            BusyIndicator {
                running: offer.busy
                visible: running
                Layout.alignment: Qt.AlignHCenter
                Layout.preferredWidth: 22
                Layout.preferredHeight: 22
            }
        }
    }
}
