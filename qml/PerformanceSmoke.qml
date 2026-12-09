pragma ComponentBehavior: Bound
import QtQuick
import QtWebEngine

// Loaded only after native isolated package-smoke validation and backend readiness.
Item {
    id: driver
    required property var app
    readonly property var args: Qt.application.arguments
    readonly property string origin: args[2]
    readonly property string downloadDirectory: args[3]
    readonly property int seconds: Number(args[5])
    property var config: null
    property var steps: []
    property string phase: "startup"
    property int generation: 0
    property var check: null
    property var documentObservation: null
    property double deadline: Date.now() + 30000
    property double soakStart: 0
    property bool finished: false
    property var ids: ({})
    property string firstProfile: ""
    property string secondProfile: ""
    property string privateKey: ""
    property int terminal: -1
    property int received: -1
    property int previousState: -1
    property bool naturalFrozen: false
    property bool naturalDiscarded: false
    readonly property var active: app.activeWebView

    function record(name, fields) {
        console.log("ORIEL_PERF_EVENT " + JSON.stringify(Object.assign({
            run: config ? config.run : "",
            event: name,
            phase: phase
        }, fields || {})))
    }
    function fail(reason) {
        if (!finished) {
            finished = true
            check = null
            steps = []
            record("failed", {
                reason: String(reason).slice(0, 500),
                translation: {
                    phase: app.translation.phase,
                    message: app.translation.message.slice(0, 500),
                    outcome: app.translation.outcome
                },
                document: documentObservation
            })
            Qt.quit()
        }
    }
    function assertThat(ok, detail) {
        if (!ok)
            throw new Error(detail)
    }
    function command(action, payload) {
        const result = app.act(action, payload)
        assertThat(result, "command rejected: " + action)
        return result
    }
    function step(name, start, predicate, timeout) {
        steps.push({
            name: name,
            start: start,
            predicate: predicate,
            timeout: timeout || 25000
        })
    }
    function advance() {
        check = null;
        documentObservation = null;
        ++generation
        const next = steps.shift()
        if (!next) {
            finished = true
            record("done")
            Qt.quit()
            return
        }
        phase = next.name
        deadline = Date.now() + next.timeout
        record("begin")
        check = next.predicate || (() => true)
        if (next.start)
            next.start()
    }
    function http(path, callback) {
        const ticket = generation
        const xhr = new XMLHttpRequest()
        xhr.open("GET", origin + path)
        xhr.onreadystatechange = function () {
            if (xhr.readyState !== XMLHttpRequest.DONE || ticket !== generation || finished)
                return
            try {
                assertThat(xhr.status === 200, "fixture HTTP " + xhr.status)
                callback(JSON.parse(xhr.responseText))
            } catch (error) {
                fail(error)
            }
        }
        xhr.send()
    }
    function ready(url) {
        return active && !active.loading && active.url.toString() === url && !app.activeSurface.loadError
    }
    function documentCheck(name, script, expected) {
        let pending = false, verified = false
        step(name, null, function () {
            if (active && !active.loading && !pending && !verified) {
                const ticket = generation, view = active
                const url = view.url.toString()
                pending = true
                view.runJavaScript(script, function (result) {
                    if (ticket === generation && view === active) {
                        pending = false
                        // Only the isolated runner's own text fixtures are diagnostic
                        // content. Never retain text from a redirected or private PDF page.
                        documentObservation = url.startsWith(origin + "page/") && view.url.toString() === url ? {
                            url: url.slice(0, 300),
                            text: String(result).slice(0, 300)
                        } : null
                        verified = expected(result)
                    }
                })
            }
            return verified
        })
    }
    function page(key) {
        return origin + "page/" + key
    }
    function loaded(key) {
        documentCheck("dom-" + key, "document.body?.dataset.token", value => value === key)
    }
    function openTab(key, extra) {
        step("open-" + key, function () {
            const result = command("new_tab", Object.assign({
                url: page(key)
            }, extra || {}))
            ids[key] = result.active_id
        }, () => ready(page(key)) && app.state.active_id === ids[key])
        loaded(key)
    }
    function activate(key) {
        command("activate", {
            id: ids[key]
        })
    }
    function closeTab(key) {
        const id = ids[key]
        command("close", {
            id: id
        })
        assertThat(!app.tabViews[id] && !app.state.tabs.some(tab => tab.id === id), "closed tab present: " + key)
        delete ids[key]
    }
    function surface(key) {
        return app.tabViews[ids[key]]
    }
    function accelerated(key, other, label, allowProtectedPdf) {
        let frozenAt = 0
        step(label + "-background", () => activate(other), () => surface(key).maySleep)
        step(label + "-freeze", () => {
            frozenAt = Date.now()
            surface(key).webView.lifecycleState = WebEngineView.LifecycleState.Frozen
        }, () => surface(key).mayDeepSleep || (allowProtectedPdf && Date.now() - frozenAt >= 1200 && surface(key).webView.lifecycleState === WebEngineView.LifecycleState.Frozen))
        step(label + "-discard", () => {
            const item = surface(key), view = item.webView
            const eligible = item.mayDeepSleep, recommended = view.recommendedState
            const discarded = item.discardForMemory()
            record("accelerated-lifecycle", {
                label: label,
                eligible: eligible,
                discarded: discarded,
                recommended: recommended,
                state: view.lifecycleState,
                maySleep: item.maySleep,
                acceptsPageEvents: item.acceptingPageEvents,
                visible: item.visible,
                frozenSince: item.frozenSince
            })
            if (allowProtectedPdf && !eligible && recommended === WebEngineView.LifecycleState.Frozen) {
                assertThat(!discarded && view.lifecycleState === WebEngineView.LifecycleState.Frozen, "protected PDF discard")
            } else {
                assertThat(eligible && discarded && view.lifecycleState === WebEngineView.LifecycleState.Discarded, "eligible document failed to discard: " + label)
            }
        })
        step(label + "-restore", () => activate(key), () => active && !active.loading && active.lifecycleState === WebEngineView.LifecycleState.Active && app.activeSurface === surface(key))
    }
    function downloadCase(kind) {
        const key = "owner-" + kind
        openTab(key, {
            private: true
        })
        step("download-" + kind + "-start", function () {
            terminal = -1
            received = -1
            privateKey = app.profileKey(app.activeTab)
            active.runJavaScript("location.assign(" + JSON.stringify(origin + "attachment/" + kind) + ")")
        }, () => app.downloads.hasActiveForView(privateKey, active))
        step("download-" + kind + "-owner-close", function () {
            const entry = app.downloads.activeEntries.find(e => e.profileKey === privateKey)
            const req = entry.request
            assertThat(entry.originView === active && req.view === active && entry.privateMode, "private download owner")
            function observe() {
                if (req.isFinished || req.state === WebEngineDownloadRequest.DownloadCancelled || req.state === WebEngineDownloadRequest.DownloadCompleted) {
                    terminal = req.state
                    received = req.receivedBytes
                    req.stateChanged.disconnect(observe)
                }
            }
            req.stateChanged.connect(observe)
            activate("primary")
            assertThat(!surface(key).maySleep && surface("unrelated").webView.lifecycleState === WebEngineView.LifecycleState.Frozen, "pending download sleep protection")
            closeTab(key)
            assertThat(app.profiles[privateKey] && app.downloads.hasActiveForProfileKey(privateKey), "private profile released early")
            if (kind === "cancel")
                req.cancel()
            record("release-attachment", {
                kind: kind
            })
        }, () => !app.profiles[privateKey] && !app.downloads.entries.some(e => e.profileKey === privateKey))
        step("download-" + kind + "-terminal", function () {
            const completed = kind === "complete"
            assertThat(terminal === (completed ? WebEngineDownloadRequest.DownloadCompleted : WebEngineDownloadRequest.DownloadCancelled), "download terminal state " + terminal)
            assertThat(!completed || received === config.attachmentSize, "completed byte count " + received)
        })
    }
    function translationCases() {
        step("translation-request", () => app.translation.start(), () => app.translation.phase === "consent")
        step("translation-navigation-cancel", () => {
            command("navigate", {
                input: page("english")
            })
        }, () => ready(page("english")) && !app.translation.busy && !app.translation.consent && !app.translation.job && app.translation.outcome && app.translation.outcome.status === "cancelled")
        loaded("english")
        if (!config.models) {
            step("translation-inference-skipped", () => record("skip", {
                    reason: "no verified model fixture requested"
                }))
            return
        }
        let installed = false, asking = false
        step("provision-models", () => record("provision-models"), function () {
            if (!installed && !asking) {
                asking = true
                http("status", value => {
                    installed = value.models
                    asking = false
                })
            }
            return installed
        })
        for (let n = 1; n <= 2; ++n) {
            step("translation-inference-" + n, function () {
                app.translation.start()
                assertThat(app.translation.busy, "translation did not begin")
            }, function () {
                if (app.translation.busy || app.translation.job)
                    return false
                const result = app.translation.outcome
                record("translation-result", {
                    result: result
                })
                assertThat(result && result.status === "succeeded", "translation did not succeed: " + (result ? result.phase + "; " + result.status + "; " + result.message : "missing terminal outcome"))
                assertThat(Number.isInteger(result.changed) && result.changed > 0, "translation applied no fixture text")
                return true
            }, 90000)
            documentCheck("translated-dom-" + n, "document.getElementById('sample')?.innerText", value => typeof value === "string" && /[Pp]ies/.test(value) && value !== config.english)
            step("restore-original-" + n, () => app.translation.restore())
            documentCheck("original-dom-" + n, "document.getElementById('sample')?.innerText", value => value === config.english)
        }
        step("translation-cancel", function () {
            app.translation.start()
            assertThat(app.translation.busy && app.translation.job.view === active, "translation owner")
            app.translation.cancel()
            assertThat(!app.translation.busy && !app.translation.job && app.translation.phase === "idle" && app.translation.outcome && app.translation.outcome.status === "cancelled", "translation cancel")
        })
    }
    function capture(name, expectedUrl) {
        let settled = 0, pending = false, captured = false
        step(name, () => {
            settled = Date.now() + 1200
        }, function () {
            if (Date.now() >= settled && !pending && ready(expectedUrl)) {
                const ticket = generation, view = active
                pending = true
                assertThat(view.grabToImage(function (result) {
                    if (ticket !== generation || finished)
                        return
                    if (view !== active || !ready(expectedUrl)) {
                        fail("capture document changed: " + name)
                        return
                    }
                    if (!result.saveToFile(downloadDirectory + "/" + name + ".ppm")) {
                        fail("capture save failed")
                        return
                    }
                    record("capture", {
                        name: name
                    })
                    captured = true
                }), "compositor grab rejected")
            }
            return captured
        })
    }
    function inspectPdf(name, kind, token, expectedUrl, rejectUrl) {
        const embedded = kind.endsWith("-frame")
        const viewing = kind.indexOf("viewer") !== -1
        const baseKind = kind.replace(/-frame$/, "")
        const inner = config.otherOrigin + "/case/" + baseKind + "?token=" + token + (baseKind === "private-raw" ? "#page=" + config.privatePage + "&view=Fit" : "")
        let pending = false, verified = false
        step(name, null, function () {
            if (verified)
                return ready(expectedUrl) === !rejectUrl && (!rejectUrl || ready(rejectUrl))
            if (pending || !active || active.loading)
                return false
            const view = active, ticket = generation
            const frame = embedded && view.mainFrame ? view.mainFrame.children.find(f => f.isValid && f.url.toString() === inner) : null
            if (embedded && !frame)
                return false
            const script = viewing ? "window.pdfProbe?.token === " + JSON.stringify(token) + " && window.pdfProbe?.render === 'completed'" : "document.contentType === 'application/pdf' || !!document.querySelector('embed[type=\"application/pdf\"]')"
            pending = true
            const callback = function (result) {
                if (ticket === generation && view === active) {
                    pending = false
                    verified = result === true && (ready(expectedUrl) === !rejectUrl) && (!rejectUrl || ready(rejectUrl))
                }
            }
            if (frame)
                frame.runJavaScript(script, WebEngineScript.MainWorld, callback)
            else
                view.runJavaScript(script, callback)
            return false
        })
    }
    function pdfCases() {
        const kinds = ["control-empty", "raw", "raw-frame"]
        if (config.pdfjs)
            kinds.push("viewer", "viewer-frame")
        else
            step("pdfjs-skipped", () => record("skip", {
                    reason: "no verified PDF.js fixture requested"
                }))
        if (config.privatePdf) {
            kinds.push("private-raw", "private-raw-frame")
            if (config.pdfjs)
                kinds.push("private-viewer", "private-viewer-frame")
        }
        for (const limit of [false, true]) {
            for (const kind of kinds) {
                const tag = kind + "-" + Number(limit)
                const fragment = kind === "private-raw" ? "#page=" + config.privatePage + "&view=Fit" : (kind === "raw" ? "#page=1" : "")
                const url = origin + "case/" + kind + "?token=" + tag + fragment
                step("pdf-open-" + tag, function () {
                    app.limitFingerprint = limit
                    command("navigate", {
                        input: url
                    })
                }, () => ready(url) && active.settings.webRTCPublicInterfacesOnly === limit && active.settings.readingFromCanvasEnabled)
                inspectPdf("pdf-document-" + tag, kind, tag, url)
                capture("initial-" + tag, url)
                if (kind !== "control-empty") {
                    accelerated("primary", "focus", tag, kind.indexOf("raw") !== -1)
                    inspectPdf("pdf-restored-document-" + tag, kind, tag, url)
                    if (kind === "raw" && !limit) {
                        // Same live, positively identified PDF and pixels; vary only the
                        // expected query or fragment independently after restoration.
                        inspectPdf("restored-reject-other-query", kind, tag, url.replace("?token=" + tag, "?token=other"), url)
                        inspectPdf("restored-reject-other-fragment", kind, tag, url.replace("#page=1", "#page=2"), url)
                    }
                    capture("restored-" + tag, url)
                }
            }
        }
    }
    function observeNatural() {
        const view = surface("natural").webView, state = view.lifecycleState
        if (state !== previousState) {
            previousState = state
            naturalFrozen = naturalFrozen || state === WebEngineView.LifecycleState.Frozen
            naturalDiscarded = naturalDiscarded || state === WebEngineView.LifecycleState.Discarded
            record("natural-transition", {
                elapsedMs: Date.now() - soakStart,
                state: state,
                recommended: view.recommendedState
            })
        }
    }
    function observeUntil(name, endSeconds) {
        step(name, () => {
            poll.interval = endSeconds >= 900 ? 1500 : 500
        }, function () {
            observeNatural()
            if (Date.now() - soakStart < endSeconds * 1000)
                return false
            poll.interval = 150
            return true
        }, endSeconds * 1000 + 10000)
    }
    function quiet(name, duration) {
        let until = 0
        step(name, () => {
            until = Date.now() + duration
        }, () => Date.now() >= until, duration + 10000)
    }
    function build() {
        step("warmup", function () {
            firstProfile = app.state.active_profile
            ids.primary = app.state.active_id
            app.smartSleep = true
            app.deepSleep = true
            command("settings", {
                patch: {
                    download_directory: downloadDirectory
                }
            })
            command("navigate", {
                input: page("primary")
            })
        }, () => ready(page("primary")))
        loaded("primary")
        quiet("quiet-warm", 5000)
        step("other-profile", () => {
            command("profile_create", {
                name: "Performance fixture"
            })
            secondProfile = app.state.active_profile
            assertThat(firstProfile !== secondProfile, "separate profile missing")
            ids.secondary = app.state.active_id
            command("navigate", {
                input: page("secondary")
            })
        }, () => ready(page("secondary")))
        loaded("secondary")
        step("return-profile", () => command("profile_select", {
                id: firstProfile
            }), () => ready(page("primary")))
        const container = "cafeface-1234-4567-8123-000000000001"
        for (const key of ["natural", "unrelated", "pinned", "container", "churn", "focus"])
            openTab(key, key === "container" ? {
                container_id: container
            } : {})
        openTab("private-sentinel", {
            private: true,
            container_id: container
        })
        step("scopes", () => {
            assertThat(surface("container").tabState.container_id === container && surface("container").webView.profile !== surface("primary").webView.profile && surface("secondary").webView.profile !== surface("primary").webView.profile && surface("private-sentinel").webView.profile.offTheRecord && surface("private-sentinel").webView.profile !== surface("container").webView.profile, "profile/container isolation")
            command("pin", {
                id: ids.pinned
            })
            surface("churn").webView.runJavaScript("document.title='background metadata'")
        }, () => surface("churn").tabState.title === "background metadata" && surface("pinned").tabState.pinned)
        step("local-page-publication", () => {
            const rootState = app.state, tabs = rootState.tabs, revision = rootState.revision
            const other = surface("unrelated").tabState
            const title = "single local publication"
            app.updatePage({ id: ids.churn, title: title })
            assertThat(app.state.revision === revision + 1 && tabs.find(t => t.id === ids.churn).title === title
                       && surface("churn").tabState.title === title, "target publication or revision mismatch")
            assertThat(app.state === rootState && app.state.tabs === tabs && surface("unrelated").tabState === other,
                       "local publication replaced unrelated state")
        })
        step("close-metadata", () => {
            const id = ids.churn
            closeTab("churn")
            app.updatePage({
                id: id,
                title: "stale after close",
                url: page("churn")
            })
            assertThat(!app.tabViews[id] && !app.state.tabs.some(t => t.id === id), "metadata resurrected closed owner")
        })
        accelerated("natural", "focus", "accelerated-control")
        loaded("natural")
        step("freeze-unrelated", () => activate("primary"), () => surface("unrelated").maySleep)
        step("freeze-unrelated-confirm", () => {
            surface("unrelated").webView.lifecycleState = WebEngineView.LifecycleState.Frozen
        }, () => surface("unrelated").webView.lifecycleState === WebEngineView.LifecycleState.Frozen)
        downloadCase("complete")
        downloadCase("cancel")
        translationCases()
        pdfCases()
        step("reset-primary", () => command("navigate", {
                input: page("primary")
            }), () => ready(page("primary")))
        // Restart the sentinel from a verified document. No navigation, script, manual
        // lifecycle change, or other interaction with it during the observation window.
        step("reset-sentinel", () => activate("natural"), () => ready(page("natural")))
        loaded("natural")
        step("soak-start", () => {
            activate("primary")
            soakStart = Date.now()
            observeNatural()
        })
        const window = seconds >= 900 ? 720 : Math.min(seconds, 30)
        observeUntil("soak-undisturbed", window)
        // Each cycle returns to the same set of loaded tabs before measuring quiet RSS.
        const rounds = Math.floor((seconds - window) / 65)
        for (let round = 0; round < rounds; ++round) {
            for (let i = 0; i < 3; ++i)
                openTab("round-" + round + "-" + i, i === 1 ? {
                    container_id: container
                } : (i === 2 ? {
                        private: true
                    } : {}))
            step("round-close-" + round, () => {
                activate("primary")
                for (let i = 0; i < 3; ++i)
                    closeTab("round-" + round + "-" + i)
            }, () => Object.keys(app.profiles).filter(k => k.endsWith(":private")).length === 1 && !!app.profiles[app.profileKey(surface("private-sentinel").tabState)])
            observeUntil("quiet-round-" + round, window + (round + 1) * 65)
        }
        observeUntil("soak-observe", seconds)
        step("natural-result", () => {
            poll.interval = 150
            if (seconds >= 900)
                assertThat(naturalFrozen && naturalDiscarded, "sustained sentinel did not naturally freeze and discard")
            assertThat(surface("pinned").webView.lifecycleState !== WebEngineView.LifecycleState.Discarded && surface("private-sentinel").webView.lifecycleState !== WebEngineView.LifecycleState.Discarded && active.lifecycleState === WebEngineView.LifecycleState.Active, "protected sentinels during natural window")
            record("natural-result", {
                frozen: naturalFrozen,
                discarded: naturalDiscarded
            })
            activate("natural")
        }, () => ready(page("natural")))
        loaded("natural")
        step("cleanup", function () {
            activate("primary")
            for (const key of ["natural", "unrelated", "pinned", "container", "focus", "private-sentinel"])
                closeTab(key)
            command("profile_select", {
                id: secondProfile
            })
            command("navigate", {
                input: "oriel://newtab"
            })
            command("profile_select", {
                id: firstProfile
            })
            assertThat(app.state.tabs.length === 1 && app.state.active_id === ids.primary && !app.downloads.activeCount() && !app.translation.busy, "cleanup baseline")
        }, () => !Object.keys(app.profiles).some(k => k.endsWith(":private")))
        quiet("quiet-final", 30000)
        advance()
    }
    Component.onCompleted: {
        http("config", function (value) {
            config = value
            // A fixed logical viewport leaves room for the full US-Letter PDF.js page.
            app.showNormal()
            app.width = 1340
            app.height = 1040
            build()
        })
    }
    Timer {
        running: !!driver.config && !driver.finished
        interval: driver.seconds >= 900 ? 15000 : 5000
        repeat: true
        onTriggered: {
            // Qt can identify sandboxed tab renderers whose OS argv still describes
            // their zygote. Reading the PID does not navigate, script or wake the page.
            const pids = new Set()
            for (const item of Object.values(driver.app.tabViews)) {
                const pid = item && item.webView ? Number(item.webView.renderProcessPid) : 0
                if (pid > 0)
                    pids.add(pid)
            }
            driver.record("tab-renderers", {
                pids: Array.from(pids)
            })
        }
    }
    Timer {
        id: poll
        running: !driver.finished
        repeat: true
        interval: 150
        onTriggered: {
            try {
                if (Date.now() > driver.deadline)
                    driver.fail("timeout: " + driver.phase + "; controller=" + driver.app.translation.phase)
                else if (driver.check && driver.check()) {
                    driver.record("pass")
                    driver.advance()
                }
            } catch (error) {
                driver.fail(error)
            }
        }
    }
}
