pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtWebEngine
import QtTest
import Oriel.Privacy 1.0

// Test-only replacement for PackageSmoke.qml in a temporary source copy.
// Main, TabSurface, BrowserBackend, the worker and encrypted vault stay real.
Item {
    id: smoke
    required property var app
    readonly property var testArguments: Qt.application.arguments
    readonly property int argumentIndex: smoke.testArguments.indexOf("--oriel-package-smoke-test")
    readonly property string baseUrl: smoke.testArguments[smoke.argumentIndex + 1] || ""
    readonly property string certificateFile: smoke.testArguments[smoke.argumentIndex + 2] || ""
    readonly property string fixtureUser: "fixtureuser"
    readonly property string fixturePassword: "fixturepassword"
    readonly property string fixtureMaster: "Oriel full flow master password 2026"
    property bool ready: false
    property bool passed: false
    property int completedLoads: 0
    property int certificateErrors: 0
    property int rendererFailures: 0
    property int nativeCloseRequests: 0
    property var trustedPrototype: null
    property var trustedProfile: null

    Component.onCompleted: Qt.callLater(function () {
        smoke.ready = true
    })

    Component {
        id: trustedProfileComponent
        WebEngineProfilePrototype {
            persistentCookiesPolicy: WebEngineProfile.AllowPersistentCookies
        }
    }

    Component {
        id: trustedOwnerComponent
        QtObject {
            required property var profile
            required property string orielProfileKey
            readonly property bool orielPrivate: false
            readonly property bool extensionEvents: false
            readonly property var extensions: null
            property string downloadPath: ""
            onDownloadPathChanged: if (profile)
                profile.downloadPath = downloadPath
        }
    }

    Connections {
        target: smoke.app.activeWebView
        function onLoadingChanged(info) {
            if (info.status === WebEngineView.LoadSucceededStatus)
                ++smoke.completedLoads
        }
        function onCertificateError(error) {
            ++smoke.certificateErrors
        }
        function onRenderProcessTerminated(status, code) {
            ++smoke.rendererFailures
        }
        function onWindowCloseRequested() {
            ++smoke.nativeCloseRequests
        }
    }

    Timer {
        id: watchdog
        interval: 165000
        running: true
        repeat: false
        onTriggered: {
            console.error("ORIEL_FULL_AUTH_TIMEOUT_v1")
            Qt.exit(1)
        }
    }

    // Include visual and QObject-owned popup content. No production object
    // names or methods are changed to make the test pass.
    function findItems(start, predicate) {
        var queue = [start], seen = [], matches = []
        while (queue.length && seen.length < 12000) {
            var item = queue.shift()
            if (!item || seen.indexOf(item) >= 0)
                continue
            seen.push(item)
            if (predicate(item))
                matches.push(item)
            var lists = [item.children, item.data]
            for (var list of lists) {
                if (!list || typeof list.length !== "number")
                    continue
                for (var i = 0; i < list.length; ++i)
                    if (list[i] && typeof list[i] === "object")
                        queue.push(list[i])
            }
            if (item.contentItem)
                queue.push(item.contentItem)
            if (item.item)
                queue.push(item.item)
        }
        return matches
    }

    function loginController() {
        var found = findItems(app.activeSurface, function (item) {
            return typeof item.scopeToken === "string" && typeof item.requestManualFill === "function" && typeof item.fillAccount === "function"
        })
        return found.length === 1 ? found[0] : null
    }

    function buttons(text) {
        return findItems(app.contentItem, function (item) {
            return item.visible === true && item.enabled === true && item.width > 0 && item.height > 0 && item.text === text && typeof item.down === "boolean" && typeof item.clicked === "function"
        })
    }

    TestCase {
        id: testCase
        name: "OrielFullApplicationAuthentication"
        when: smoke.ready

        function callVault(action, payload) {
            var finished = false, response = null
            smoke.app.vaultCall(action, payload || {}, function (result) {
                response = result
                finished = true
            })
            tryVerify(function () {
                return finished
            }, 45000, "vault-callback-timeout")
            verify(!!response && typeof response.ok === "boolean", "vault-response-shape")
            return response
        }

        function evaluate(expression, world) {
            var view = smoke.app.activeWebView
            verify(!!view, "missing-active-webview")
            var finished = false, result = null
            var source = "(()=>{try{return JSON.stringify({value:(" + expression + ")})}catch(_){return '{\"failed\":true}'}})()"
            view.runJavaScript(source, world === undefined ? WebEngineScript.MainWorld : world, function (encoded) {
                try {
                    result = JSON.parse(encoded || "null")
                } catch (_) {
                    result = null
                }
                finished = true
            })
            tryVerify(function () {
                return finished
            }, 5000, "renderer-callback-timeout")
            verify(!!result && result.failed !== true, "renderer-probe-failed")
            return result.value
        }

        function loadLogin() {
            var previousLoads = smoke.completedLoads
            var target = smoke.baseUrl + "login"
            if (smoke.app.activeWebView && smoke.app.activeWebView.url.toString() === target)
                smoke.app.activeWebView.reload()
            else
                verify(!!smoke.app.act("navigate", {
                    input: target
                }), "navigation-command-rejected")
            tryVerify(function () {
                return smoke.completedLoads > previousLoads && !!smoke.app.activeWebView && !smoke.app.activeWebView.loading && smoke.app.activeWebView.url.toString() === target
            }, 20000, "login-document-did-not-load")
            verify(!smoke.app.activeSurface.loadError && !smoke.app.activeSurface.certificateIssue, "native-page-security-state")
            smoke.app.activeWebView.forceActiveFocus()
            tryVerify(function () {
                var controller = smoke.loginController()
                return !!controller && controller.scopeToken.length > 0 && Object.values(controller.documents).some(function (item) {
                    return item.main
                })
            }, 10000, "production-agent-not-armed")
            verify(evaluate("isSecureContext && location.protocol === 'https:' && !!document.querySelector('#p')") === true, "trusted-https-form-unavailable")
            verify(evaluate("typeof globalThis.__orielPasswordAgent === 'undefined' && typeof qt === 'undefined'") === true, "isolated-agent-visible-to-website")
        }

        function clickDom(selector) {
            var point = evaluate("(()=>{const e=document.querySelector(" + JSON.stringify(selector) + ");if(!e)return null;const r=e.getBoundingClientRect();return {x:r.x+r.width/2,y:r.y+r.height/2,w:r.width,h:r.height}})()")
            verify(!!point && point.w > 0 && point.h > 0, "missing-fixture-control")
            var view = smoke.app.activeWebView
            mouseClick(view, point.x * view.zoomFactor, point.y * view.zoomFactor, Qt.LeftButton)
            wait(30)
        }

        function typeDom(selector, value) {
            clickDom(selector)
            for (var i = 0; i < value.length; ++i)
                keyClick(value.charAt(i).toUpperCase().charCodeAt(0))
            wait(50)
        }

        function clickNative(text) {
            var matches = []
            tryVerify(function () {
                matches = smoke.buttons(text)
                return matches.length === 1
            }, 10000, "native-action-unavailable")
            wait(100)
            var button = matches[0]
            verify(button.visible && button.enabled && button.width > 0 && button.height > 0, "native-action-not-interactive")
            mouseClick(button, button.width / 2, button.height / 2, Qt.LeftButton)
        }

        function nativeItem(name) {
            var matches = smoke.findItems(smoke.app.contentItem, function (item) {
                return item.objectName === name && item.visible === true
            })
            verify(matches.length === 1, "named-native-control-unavailable: " + name)
            return matches[0]
        }

        function clickNamed(name) {
            var button = nativeItem(name)
            verify(button.enabled && button.width > 0 && button.height > 0, "named-native-control-not-interactive")
            mouseClick(button, button.width / 2, button.height / 2, Qt.LeftButton)
        }

        function fieldsMatch() {
            return evaluate("document.querySelector('#u')?.value === " + JSON.stringify(smoke.fixtureUser) + " && document.querySelector('#p')?.value === " + JSON.stringify(smoke.fixturePassword)) === true
        }

        function fieldsEmpty() {
            return evaluate("document.querySelector('#u')?.value === '' && document.querySelector('#p')?.value === ''") === true
        }

        function checkPopupLifecycle() {
            const app = smoke.app
            const originalId = app.state.active_id
            const originalCount = app.state.tabs.length
            const openerLoads = smoke.completedLoads
            const opened = app.act("new_tab", {
                url: smoke.baseUrl + "popup-opener"
            })
            verify(!!opened && opened.active_id !== originalId, "ordinary-popup-fixture-tab")
            const openerId = opened.active_id
            tryVerify(function () {
                return smoke.completedLoads > openerLoads && !!app.activeWebView && !app.activeWebView.loading && app.activeWebView.url.toString() === smoke.baseUrl + "popup-opener"
            }, 20000, "popup-opener-document-did-not-load")
            verify(evaluate("history.length === 1 && !!document.querySelector('#open-popup')") === true, "fresh-ordinary-tab-required")
            const opener = app.activeTab
            const childLoads = smoke.completedLoads
            clickDom("#open-popup")
            tryVerify(function () {
                return smoke.completedLoads > childLoads && app.state.tabs.length === originalCount + 2 && app.state.active_id !== openerId && !!app.activeWebView && !app.activeWebView.loading && app.activeWebView.url.toString() === smoke.baseUrl + "popup-child"
            }, 20000, "trusted-popup-did-not-open")
            const childId = app.state.active_id
            compare(app.activeTab.profile_id, opener.profile_id)
            compare(app.activeTab.container_id, opener.container_id)
            compare(app.activeTab.private, opener.private)
            verify(app.activeWebView.profile === smoke.trustedProfile, "popup-profile-was-not-inherited")
            verify(evaluate("window.opener !== null && !!document.querySelector('#finish-popup')") === true, "native-popup-opener-unavailable")
            clickDom("#finish-popup")
            tryVerify(function () {
                return !app.state.tabs.some(tab => tab.id === childId) && app.state.active_id === openerId && app.state.tabs.length === originalCount + 1
            }, 10000, "native-popup-close-did-not-return-to-opener")
            tryVerify(function () {
                return evaluate("window.__popupTrusted === true && document.querySelector('#popup-result')?.textContent === 'finished'") === true
            }, 5000, "popup-result-or-trusted-click-missing")

            // Chromium permits script-close of a non-DOM-opened window with
            // history length one. Main must still protect this ordinary tab.
            const closeRequests = smoke.nativeCloseRequests
            clickDom("#close-ordinary")
            tryVerify(function () {
                return smoke.nativeCloseRequests > closeRequests
            }, 5000, "ordinary-tab-close-did-not-reach-native-guard")
            compare(app.state.active_id, openerId)
            verify(app.state.tabs.some(tab => tab.id === openerId), "ordinary-tab-was-closed-by-page")
            verify(evaluate("window.__ordinaryCloseTrusted === true") === true, "ordinary-close-click-was-not-trusted")
            verify(!!app.act("close", {
                id: openerId
            }), "popup-fixture-cleanup")
            verify(!!app.act("activate", {
                id: originalId
            }), "original-tab-restoration")
            compare(app.state.tabs.length, originalCount)
            console.log("ORIEL_FULL_AUTH_POPUP_OK_v1")
        }

        function checkPagePublications() {
            const app = smoke.app
            const backend = app.translation.backend
            const initial = JSON.parse(backend.stateJson)
            let armed = true, signals = [], childId = ""
            function onNewTab() {
                const patch = backend.latestPageUpdate()
                signals.push(patch ? "local" : "full")
                if (armed) {
                    armed = false
                    childId = JSON.parse(backend.stateJson).active_id
                    app.updatePage({
                        id: childId,
                        title: "Nested title"
                    })
                }
            }
            backend.stateJsonChanged.connect(onNewTab)
            let result
            try {
                result = app.act("new_tab", {})
            } finally {
                backend.stateJsonChanged.disconnect(onNewTab)
            }
            compare(signals.join(","), "full,local")
            compare(result.active_id, childId)
            verify(result.tabs.find(t => t.id === childId).title !== "Nested title")
            compare(app.activeTab.title, "Nested title")
            compare(JSON.stringify(app.state), JSON.stringify(JSON.parse(backend.stateJson)))
            const reload = smoke.findItems(app.contentItem, item => item.glyph === "reload" && item.label === qsTranslate("OrielUI", "Odśwież (⌘R)"))
            compare(reload.length, 1)
            app.updatePage({
                id: childId,
                loading: true
            })
            compare(reload[0].glyph, "close")
            compare(reload[0].label, qsTranslate("OrielUI", "Zatrzymaj ładowanie"))
            app.updatePage({
                id: childId,
                loading: false
            })
            compare(reload[0].glyph, "reload")
            const stable = backend.stateJson
            compare(backend.updatePage(JSON.stringify({
                id: childId,
                title: "Nested title"
            })), "")
            compare(backend.dispatch("route", '{"route":"browser"}'), stable)
            compare(JSON.parse(backend.updatePage("[]")).ok, false)
            compare(JSON.parse(backend.updatePage("x".repeat(2 * 1024 * 1024 + 1))).ok, false)
            compare(backend.stateJson, stable)

            // A full command from a local state notification also takes effect synchronously.
            armed = true
            let nestedId = ""
            function onMetadata() {
                if (armed) {
                    armed = false
                    nestedId = app.act("new_tab", {}).active_id
                }
            }
            backend.stateJsonChanged.connect(onMetadata)
            try {
                app.updatePage({
                    id: childId,
                    title: "Before nested new tab"
                })
            } finally {
                backend.stateJsonChanged.disconnect(onMetadata)
            }
            verify(nestedId && nestedId !== childId)
            compare(app.state.active_id, nestedId)
            compare(backend.latestPageUpdate(), "")
            app.act("close", {
                id: nestedId
            })
            app.act("close", {
                id: childId
            })

            // Vault invalidation precedes the state signal. The nested patch supersedes
            // that full notification, and Main must resync from the new profile's state.
            let expectedId = "", published = [], stagedNotice = ""
            function onVault() {
                if (expectedId)
                    return
                const staged = JSON.parse(backend.stateJson)
                expectedId = staged.active_id
                stagedNotice = staged.notice
                app.updatePage({
                    id: expectedId,
                    title: "New profile title"
                })
            }
            function onState() {
                published.push(backend.latestPageUpdate())
            }
            backend.vaultStatusJsonChanged.connect(onVault)
            backend.stateJsonChanged.connect(onState)
            try {
                result = app.act("profile_create", {
                    name: "Publication test"
                })
            } finally {
                backend.vaultStatusJsonChanged.disconnect(onVault)
                backend.stateJsonChanged.disconnect(onState)
            }
            compare(result.active_id, expectedId)
            compare(result.notice, stagedNotice)
            verify(result.tabs[0].title !== "New profile title")
            compare(published.length, 1)
            compare(JSON.parse(published[0]).activeProfile, result.active_profile)
            tryVerify(() => app.state.active_profile === result.active_profile && app.activeTab.title === "New profile title", 2000)
            compare(JSON.stringify(app.state), JSON.stringify(JSON.parse(backend.stateJson)))
            app.act("profile_select", {
                id: initial.active_profile
            })
            compare(app.state.active_id, initial.active_id)
            console.log("ORIEL_NATIVE_PAGE_PUBLICATION_OK_v1")
        }

        function test_real_application_authentication() {
            verify(smoke.argumentIndex >= 0 && /^https:\/\/localhost:[0-9]+\/$/.test(smoke.baseUrl), "invalid-isolated-https-url")
            verify(smoke.certificateFile.startsWith("/"), "missing-test-ca-file")
            tryVerify(function () {
                return !!smoke.app.state.active_id && !!smoke.app.state.active_profile && !!smoke.app.activeSurface
            }, 10000, "real-application-not-ready")
            checkPagePublications()
            smoke.app.raise()
            smoke.app.requestActivate()
            tryVerify(function () {
                return smoke.app.active
            }, 10000, "application-window-not-active")
            verify(!smoke.app.activeWebView, "test-profile-must-precede-first-webview")

            // createObject returns after the prototype's component completion.
            // Calling instance() earlier can omit additional trusted roots.
            var parentDirectory = smoke.certificateFile.substring(0, smoke.certificateFile.lastIndexOf("/"))
            smoke.trustedPrototype = trustedProfileComponent.createObject(smoke.app, {
                storageName: "oriel-full-auth-" + smoke.app.state.active_profile,
                persistentStoragePath: parentDirectory + "/full-auth-webengine",
                cachePath: parentDirectory + "/full-auth-cache",
                additionalTrustedCertificateFiles: [smoke.certificateFile]
            })
            verify(!!smoke.trustedPrototype, "trusted-profile-prototype-unavailable")
            smoke.trustedProfile = smoke.trustedPrototype.instance()
            verify(!!smoke.trustedProfile, "trusted-profile-unavailable")
            PrivacyShield.attach(smoke.trustedProfile)
            var key = smoke.app.profileKey(smoke.app.activeTab)
            var owner = trustedOwnerComponent.createObject(smoke.app, {
                profile: smoke.trustedProfile,
                orielProfileKey: key,
                downloadPath: smoke.app.state.settings.download_directory || ""
            })
            verify(!!owner, "trusted-profile-owner-unavailable")
            var profiles = Object.assign({}, smoke.app.profiles)
            profiles[key] = owner
            smoke.app.profiles = profiles
            smoke.app.extensionProfile = owner
            verify(smoke.app.profileFor(smoke.app.activeTab) === smoke.trustedProfile, "trusted-profile-owner-binding")
            smoke.app.offerPasswordsEnabled = true
            smoke.app.autoFillEnabled = false
            verify(!!smoke.app.act("settings", {
                patch: {
                    reduce_motion: true
                }
            }), "test-motion-setting")

            var status = callVault("status", {})
            verify(status.ok && !status.status.exists, "isolated-vault-was-not-empty")
            var unlocked = callVault("unlock", {
                password: smoke.fixtureMaster,
                remember_keychain: false
            })
            verify(unlocked.ok && smoke.app.vaultStatus.unlocked && smoke.app.vaultStatus.profile_id === smoke.app.state.active_profile, "real-vault-setup")
            console.log("ORIEL_FULL_AUTH_BACKEND_READY_v1")

            loadLogin()
            verify(smoke.certificateErrors === 0 && smoke.rendererFailures === 0, "https-validation-failed")
            verify(smoke.app.activeWebView.profile === smoke.trustedProfile, "unexpected-page-profile")
            verify(evaluate("(()=>{globalThis.__orielFullAuthConditional='pending';PublicKeyCredential.isConditionalMediationAvailable().then(value=>{globalThis.__orielFullAuthConditional=value},()=>{globalThis.__orielFullAuthConditional='rejected'});return true})()") === true, "conditional-capability-query-start")
            tryVerify(function () {
                return evaluate("globalThis.__orielFullAuthConditional === false") === true
            }, 10000, "production-webauthn-capability-guard-missing")
            verify(evaluate("(()=>{window.__fullAuthTrusted={u:false,p:false};for(const id of ['u','p'])document.getElementById(id).addEventListener('input',e=>{window.__fullAuthTrusted[id]=e.isTrusted});return true})()") === true, "trusted-input-observer")
            typeDom("#u", smoke.fixtureUser)
            typeDom("#p", smoke.fixturePassword)
            verify(fieldsMatch() && evaluate("window.__fullAuthTrusted.u && window.__fullAuthTrusted.p") === true, "fixture-input-was-not-trusted")
            clickDom("#go")
            tryVerify(function () {
                return !!smoke.app.activeWebView && !smoke.app.activeWebView.loading && smoke.app.activeWebView.url.toString() === smoke.baseUrl + "done"
            }, 20000, "trusted-post-did-not-complete")
            tryVerify(function () {
                var offer = smoke.loginController()
                return !!offer && !!offer.candidate && offer.notificationAvailable && offer.classification === "new" && !offer.busy
            }, 15000, "real-save-offer-did-not-appear")
            var beforeSave = callVault("list", {})
            verify(beforeSave.ok && beforeSave.records.length === 0, "secret-persisted-before-consent")
            clickNamed("orielNotificationsButton")
            tryVerify(function () {
                return smoke.buttons(qsTranslate("OrielUI", "Zapisz")).length === 1
            }, 5000, "notification-save-action-unavailable")
            verify(nativeItem("orielNotificationOrigin").text === smoke.app.originForUrl(smoke.baseUrl), "notification-origin-mismatch")
            verify(nativeItem("orielNotificationAccount").text === smoke.fixtureUser, "notification-account-mismatch")
            verify(smoke.app.notifications.entries.every(function (entry) {
                return entry.text.indexOf(smoke.fixtureUser) < 0 && entry.text.indexOf(smoke.fixturePassword) < 0
            }), "credential-copied-into-notification-history")
            console.log("ORIEL_FULL_AUTH_NATIVE_OFFER_v1")

            clickNative(qsTranslate("OrielUI", "Zapisz"))
            tryVerify(function () {
                var offer = smoke.loginController()
                return !!offer && !offer.candidate && !offer.saving
            }, 15000, "native-save-did-not-complete")
            var listed = callVault("list", {})
            verify(listed.ok && listed.records.length === 1 && !Object.prototype.hasOwnProperty.call(listed.records[0], "password"), "real-saved-record-metadata")
            var record = listed.records[0]
            verify(record.username === smoke.fixtureUser && record.origin === smoke.app.originForUrl(smoke.baseUrl) && record.container_id === smoke.app.activeTab.container_id, "saved-record-scope")
            var revealed = callVault("reveal", {
                id: record.id
            })
            verify(revealed.ok && revealed.record.password === smoke.fixturePassword, "stored-secret-roundtrip")
            revealed.record.password = ""
            console.log("ORIEL_FULL_AUTH_NATIVE_SAVE_v1")
            clickNamed("orielCloseNotifications")

            verify(callVault("lock", {}).ok && !smoke.app.vaultStatus.unlocked, "real-vault-lock")
            verify(!callVault("list", {}).ok, "locked-vault-returned-records")
            var rejected = callVault("unlock", {
                password: "wrong full auth fixture master",
                remember_keychain: false
            })
            verify(!rejected.ok && !smoke.app.vaultStatus.unlocked, "wrong-master-was-accepted")
            var reopened = callVault("unlock", {
                password: smoke.fixtureMaster,
                remember_keychain: false
            })
            verify(reopened.ok && smoke.app.vaultStatus.unlocked, "real-vault-reunlock")
            console.log("ORIEL_FULL_AUTH_LOCK_ROUNDTRIP_v1")

            loadLogin()
            wait(900)
            verify(fieldsEmpty(), "disabled-autofill-modified-form")
            verify(!!smoke.app.act("route", {
                route: "vault"
            }), "real-vault-page-navigation")
            clickNative(qsTranslate("OrielUI", "Wypełnij"))
            tryVerify(function () {
                return smoke.app.state.route === "browser"
            }, 10000, "manual-fill-did-not-return-to-page")
            tryVerify(fieldsMatch, 15000, "real-manual-fill-failed")
            verify(smoke.app.activeWebView.url.toString() === smoke.baseUrl + "login", "manual-fill-submitted-form")
            console.log("ORIEL_FULL_AUTH_MANUAL_FILL_v1")

            smoke.app.autoFillEnabled = true
            loadLogin()
            tryVerify(fieldsMatch, 15000, "real-automatic-fill-failed")
            verify(!smoke.loginController().manualFillRequest && smoke.app.activeWebView.url.toString() === smoke.baseUrl + "login", "automatic-fill-submitted-form")
            console.log("ORIEL_FULL_AUTH_AUTOMATIC_FILL_v1")

            verify(callVault("lock", {}).ok && !smoke.app.vaultStatus.unlocked, "final-vault-lock")
            loadLogin()
            wait(1000)
            verify(fieldsEmpty(), "locked-vault-filled-a-new-document")
            checkPopupLifecycle()
            verify(smoke.certificateErrors === 0 && smoke.rendererFailures === 0, "final-native-security-state")
            smoke.passed = true
            console.log("ORIEL_FULL_AUTH_OK_v1")
        }

        function cleanupTestCase() {
            watchdog.stop()
            if (!smoke.passed)
                console.error("ORIEL_FULL_AUTH_FAILED_v1")
            Qt.exit(smoke.passed ? 0 : 1)
        }
    }
}
