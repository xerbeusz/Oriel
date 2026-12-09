// Execute the production QML controller functions in a synthetic state context.
// These tests exercise lifecycle transitions, not native Qt IPC or web events.
'use strict';
const assert = require('node:assert/strict');
const { test } = require('node:test');
const fs = require('node:fs');
const path = require('node:path');
const src = fs.readFileSync(path.join(__dirname, '../qml/LoginSaveOffer.qml'), 'utf8');
function fn(name) {
    const start = src.indexOf('    function ' + name + '(');
    const end = src.indexOf('\n    }', start);
    assert.ok(start >= 0 && end > start, 'missing production function ' + name);
    return new Function(
        'env',
        'args',
        'with(env){return (' + src.slice(start, end + 6).trim() + ')(...args)}'
    );
}
const origin = 'https://fixture.test';
const now = Date.now();
function setup() {
    const e = {
        candidate: {
            documentId: 'old',
            origin,
            top: origin,
            completionTop: origin,
            main: true,
            submitted: now - 5000,
            username: 'fixture',
            password: 'old-fixture'
        },
        busy: false,
        saving: false,
        prompt: { visible: false },
        view: { loading: false },
        formNavigation: true,
        successfulLoad: true,
        fullLoadStarted: true,
        positiveSince: now - 2000,
        positiveProbes: 2,
        captureEnabled: true,
        contextAllowed: true,
        scopeToken: 'token',
        topOrigin: origin,
        pendingRedirectOrigin: '',
        currentOrigin: () => origin,
        pageSurface: { tabState: { profile_id: 'p', container_id: 'c' }, tabId: 'tab' },
        app: { state: { active_profile: 'p' } },
        usernameStage: null,
        usernameExpiry: { restart() {}, stop() {} },
        manualFillRequest: null,
        manualTimeout: { stop() {} },
        manualFillMatches: () => false,
        handoffMain: null,
        relayDocuments: new Map(),
        navigationIntent: null,
        handoffUntil: 0,
        classification: '',
        revision: '',
        message: '',
        lastEvidenceTrace: '',
        mainScanFailed: false,
        expiry: { restart() {} },
        chooser: { visible: false },
        choice: null,
        Qt: { callLater() {} },
        arm() {},
        trace() {},
        matches: () => true,
        classified: false,
        cleared: false
    };
    e.clear = () => {
        e.cleared = true;
        e.candidate = null;
    };
    e.classify = () => (e.classified = true);
    e.receive = (...args) => call('receive', e, ...args);
    e.wipeCandidate = () => {
        if (e.candidate) {
            e.candidate.username = '';
            e.candidate.password = '';
        }
        e.candidate = null;
    };
    e.forgetUsername = () => call('forgetUsername', e);
    e.candidateContextMatches = () => call('candidateContextMatches', e);
    return e;
}
const call = (name, e, ...args) => fn(name)(e, args);
const item = { token: 'token', top: origin, origin, documentId: 'old', main: true };
const value = {
    origin,
    documentId: 'old',
    username: 'fixture',
    password: 'new-fixture',
    submitted: now
};
const freshMain = { documentId: 'new', origin, main: true, state: 'gone' };
test('main POST navigation is not blocked by unrelated incomplete frame scans', () => {
    const e = setup();
    call('checkSuccess', e, [freshMain], false);
    assert.equal(e.classified, true);
});
test('no verified new main document means no save offer', () => {
    const e = setup();
    call('checkSuccess', e, [], true);
    assert.equal(e.classified, false);
});
test('visible login in current main document blocks save offer', () => {
    const e = setup();
    call('checkSuccess', e, [{ ...freshMain, state: 'login' }], true);
    assert.equal(e.classified, false);
});
test('error in same-origin frame blocks save offer', () => {
    const e = setup();
    call(
        'checkSuccess',
        e,
        [freshMain, { origin, documentId: 'child', main: false, state: 'error' }],
        true
    );
    assert.equal(e.classified, false);
});
test('removed subframe still requires complete frame scan', () => {
    const e = setup();
    e.candidate.main = false;
    call('checkSuccess', e, [freshMain], false);
    assert.equal(e.classified, false);
});
test('load completion before candidate preserves recognized same-origin submission', () => {
    const e = setup();
    e.candidate = null;
    e.successfulLoad = false;
    call('loadingSucceeded', e, { isErrorPage: false, errorCode: 0 });
    assert.equal(e.cleared, false);
    assert.equal(e.successfulLoad, true);
});
test('load error clears credential state', () => {
    const e = setup();
    call('loadingSucceeded', e, { isErrorPage: true, errorCode: 0 });
    assert.equal(e.cleared, true);
});
test('a later retry replaces previous candidate', () => {
    const e = setup();
    const old = e.candidate;
    call('receive', e, item, value);
    assert.equal(e.candidate.password, 'new-fixture');
    assert.equal(old.password, '');
    assert.equal(e.positiveProbes, 0);
});
test('duplicate or older delivery does not replace newer candidate', () => {
    const e = setup();
    call('receive', e, item, value);
    const accepted = e.candidate;
    call('receive', e, item, { ...value, password: 'stale-fixture', submitted: now - 1 });
    assert.equal(e.candidate, accepted);
    call('receive', e, item, value);
    assert.equal(e.candidate, accepted);
});
test('foreign origin, wrong token, expired delivery and disabled capture rejected', () => {
    for (const [deltaI, deltaV, deltaE] of [
        [{ origin: 'https://foreign.test' }, {}, {}],
        [{ token: 'wrong' }, {}, {}],
        [{}, { submitted: now - 11000 }, {}],
        [{}, {}, { captureEnabled: false }]
    ]) {
        const e = Object.assign(setup(), deltaE);
        const old = e.candidate;
        call('receive', e, { ...item, ...deltaI }, { ...value, ...deltaV });
        assert.equal(e.candidate, old);
    }
});
test('late candidate from bounded same-origin handoff marks navigation as submitted', () => {
    const e = setup();
    e.candidate = null;
    e.formNavigation = false;
    e.handoffMain = item;
    e.handoffUntil = now + 10000;
    call('receive', e, item, value);
    assert.equal(e.formNavigation, true);
    assert.equal(e.candidate.password, 'new-fixture');
});
test('other navigation without a candidate is not classified as successful login', () => {
    const e = setup();
    e.formNavigation = false;
    e.candidate = null;
    e.handoffMain = item;
    e.handoffUntil = now + 10000;
    e.successfulLoad = false;
    call('loadingSucceeded', e, { isErrorPage: false, errorCode: 0 });
    assert.equal(e.successfulLoad, true);
    assert.equal(e.formNavigation, false);
    assert.equal(e.candidate, null);
});

function controller() {
    const e = Object.assign(setup(), {
        documents: {},
        accounts: {},
        scanSerial: 7,
        scanning: true,
        outstanding: 0,
        round: [],
        roundComplete: true,
        scanTimeout: { stop() {} },
        handoffTimer: { restart() {}, stop() {} },
        fillEnabled: false,
        vaultUnlocked: false,
        authDebug: false,
        WebEngineScript: { UserWorld: 1 },
        scheduled: [],
        app: {
            originForUrl: (url) => new URL(url).origin,
            vaultStatus: { busy: false },
            state: { active_profile: 'p' }
        },
        WebEngineNavigationRequest: {
            LinkClickedNavigation: 0,
            TypedNavigation: 1,
            FormSubmittedNavigation: 2,
            BackForwardNavigation: 3,
            ReloadNavigation: 4,
            OtherNavigation: 5,
            RedirectNavigation: 6
        }
    });
    e.offer = e;
    e.Qt.callLater = (callback) => e.scheduled.push(callback);
    for (const name of [
        'cancelScan',
        'retireDocuments',
        'finishScan',
        'scanTimedOut',
        'checkSuccess',
        'rememberHandoff',
        'rememberRelayDocument',
        'forgetHandoff',
        'beforeNavigation',
        'scriptedCompletionAllowed',
        'receiveNavigationIntent',
        'receiveUsername',
        'usernameStageMatches',
        'usernameHint'
    ])
        e[name] = (...args) => call(name, e, ...args);
    e.stillCurrent = () => true; // Synthetic delivery; this suite does not exercise native frame APIs.
    return e;
}
function fireScanTimeout(e) {
    // Execute the actual timer binding, so a timer that discards results fails too.
    const handler = src.match(/Timer\s*\{\s*id:\s*scanTimeout\b[^{}]*?onTriggered:[ \t]*([^\r\n;}]+)\s*;?\s*\}/);
    assert.ok(handler, 'missing production scan timeout');
    new Function('env', 'with(env){' + handler[1] + '}')(e);
}
function navigation(e, type) {
    return {
        isMainFrame: true,
        url: origin + '/session',
        navigationType: e.WebEngineNavigationRequest[type]
    };
}
test('a stalled child does not discard verified main success on scan timeout', () => {
    const e = controller();
    let delayed;
    const main = {
        ...freshMain,
        top: origin,
        frame: {
            runJavaScript(script, world, callback) {
                callback(JSON.stringify({ documentId: 'new', origin, state: 'gone' }));
            }
        }
    };
    const child = {
        origin: 'https://unrelated.test',
        top: origin,
        main: false,
        frame: {
            runJavaScript(script, world, callback) {
                delayed = callback;
            }
        }
    };
    e.outstanding = 2;
    call('dispatchScan', e, main, e.scanSerial, e.scopeToken);
    call('dispatchScan', e, child, e.scanSerial, e.scopeToken);
    assert.equal(e.outstanding, 1);
    const batch = e.scanSerial;
    fireScanTimeout(e);
    assert.equal(e.classified, true);
    assert.equal(e.documents.new, main);
    assert.equal(e.roundComplete, false);
    assert.ok(e.scanSerial > batch, 'late callbacks must be invalidated');
    assert.ok(
        e.scheduled.includes(e.arm),
        'renew the lease without waiting another scanner interval'
    );
    // A response from the timed-out round must not enter the next scan.
    e.scanning = true;
    e.outstanding = 1;
    e.round = [];
    delayed(JSON.stringify({ documentId: 'late-child', origin: child.origin, state: 'gone' }));
    assert.equal(e.outstanding, 1);
    assert.deepEqual(e.round, []);
});
test('scan timeout preserves returned login and error vetoes', () => {
    for (const found of [
        [{ ...freshMain, state: 'login' }],
        [freshMain, { documentId: 'child', origin, main: false, state: 'error' }],
        []
    ]) {
        const e = controller();
        e.round = found;
        e.outstanding = 1;
        fireScanTimeout(e);
        assert.equal(e.classified, false);
    }
});
test('scan timeout cannot treat a removed subframe as a complete scan', () => {
    const e = controller();
    e.candidate.main = false;
    e.round = [freshMain];
    e.outstanding = 1;
    fireScanTimeout(e);
    assert.equal(e.classified, false);
});
test('new form submission refreshes the previous document handoff', () => {
    const e = controller(),
        current = { ...item, documentId: 'retry' };
    e.handoffMain = item;
    e.handoffUntil = now + 10000;
    // During a scan, the map can contain both the old and newly verified document.
    e.documents = { old: item, retry: current };
    e.beforeNavigation(navigation(e, 'FormSubmittedNavigation'));
    assert.equal(e.handoffMain, current);
    assert.equal(e.formNavigation, true);
    assert.equal(e.successfulLoad, false);
});
test('new other navigation refreshes handoff without inventing a submission', () => {
    const e = controller(),
        current = { ...item, documentId: 'retry' };
    e.candidate = null;
    e.formNavigation = false;
    e.handoffMain = item;
    e.handoffUntil = now + 10000;
    e.documents = { retry: current };
    e.beforeNavigation(navigation(e, 'OtherNavigation'));
    assert.equal(e.handoffMain, current);
    assert.equal(e.formNavigation, false);
});
test('redirect preserves the original submitting document across new scans', () => {
    const e = controller();
    e.handoffMain = item;
    e.handoffUntil = now + 10000;
    e.documents = { next: { ...item, documentId: 'next' } };
    e.beforeNavigation(navigation(e, 'RedirectNavigation'));
    assert.equal(e.handoffMain, item);
});
test('foreign, typed, link, back and reload navigation still clear the offer', () => {
    for (const type of [
        'TypedNavigation',
        'LinkClickedNavigation',
        'BackForwardNavigation',
        'ReloadNavigation'
    ]) {
        const e = controller();
        e.beforeNavigation(navigation(e, type));
        assert.equal(e.cleared, true);
    }
    const e = controller();
    e.beforeNavigation({
        ...navigation(e, 'FormSubmittedNavigation'),
        url: 'https://foreign.test/'
    });
    assert.equal(e.cleared, true);
});

function vaultStatusChanged(e) {
    const start = src.indexOf('    onVaultUnlockedChanged:');
    const end = src.indexOf('\n    Component.onCompleted:', start);
    assert.ok(start >= 0 && end > start, 'missing production vault status handler');
    const handler = src.slice(start, end).replace(/^\s*onVaultUnlockedChanged:\s*/, '');
    new Function('env', 'with(env){' + handler + '}')(e);
}
function inspectionController() {
    const e = controller();
    e.initialized = true;
    e.serial = 3;
    e.vaultUnlocked = true;
    Object.assign(e.candidate, {
        profile: 'p',
        container: 'c',
        tab: 'tab',
        top: origin,
        expires: Date.now() + 120000
    });
    e.app.state = { active_profile: 'p' };
    e.matches = () => call('matches', e);
    e.record = () => call('record', e);
    e.prompt.open = () => (e.prompt.visible = true);
    e.clear = () => {
        ++e.serial;
        e.cleared = true;
        e.wipeCandidate();
    };
    e.app.vaultCall = (action, payload, callback) => {
        assert.equal(action, 'frame_login_inspect');
        e.inspectReply = callback;
    };
    return e;
}
test('idle lock status before inspect reply still opens the native unlock offer', () => {
    const e = inspectionController();
    call('classify', e);
    assert.equal(e.classification, 'checking');
    // Rust publishes vaultStatusJson before emitting the corresponding vaultResult.
    e.vaultUnlocked = false;
    vaultStatusChanged(e);
    e.inspectReply({ ok: false, error: 'Sejf jest zablokowany.', profile_id: 'p' });
    assert.equal(e.cleared, false);
    assert.equal(e.classification, 'locked');
    assert.equal(e.prompt.visible, true);
    assert.equal(e.busy, false);
});
test('inspection does not retain a candidate after tab, profile or activation changes', () => {
    for (const change of [
        (e) => (e.contextAllowed = false),
        (e) => (e.app.state.active_profile = 'other'),
        (e) => (e.pageSurface.tabId = 'other'),
        (e) => (e.pageSurface.tabState.container_id = 'other')
    ]) {
        const e = inspectionController();
        call('classify', e);
        change(e);
        e.vaultUnlocked = false;
        vaultStatusChanged(e);
        e.inspectReply({ ok: false });
        assert.equal(e.cleared, true);
        assert.equal(e.candidate, null);
        assert.equal(e.prompt.visible, false);
    }
});
test('ordinary lock still clears an offer outside a pending inspection', () => {
    for (const classification of ['', 'new', 'update']) {
        const e = inspectionController();
        e.classification = classification;
        e.vaultUnlocked = false;
        vaultStatusChanged(e);
        assert.equal(e.cleared, true);
        assert.equal(e.candidate, null);
    }
});

const usernameValue = { documentId: 'old', origin, username: 'fixture', submitted: now - 100 };
function stagedController() {
    const e = controller();
    e.candidate = null;
    e.expiry.stop = () => {};
    e.receiveUsername(item, usernameValue);
    assert.equal(e.usernameStage?.username, 'fixture');
    return e;
}
test('username stage alone cannot produce a save offer or vault inspection', () => {
    const e = stagedController();
    e.round = [freshMain];
    e.finishScan();
    assert.equal(e.candidate, null);
    assert.equal(e.classified, false);
    assert.equal(e.prompt.visible, false);
});
test('username handoff is bound to a verified new main document after navigation', () => {
    const e = stagedController(),
        next = { ...item, documentId: 'next' };
    assert.deepEqual(e.usernameHint(next), {
        token: 'token',
        origin,
        documentId: 'next',
        sourceDocumentId: 'old',
        username: 'fixture',
        submitted: usernameValue.submitted,
        expires: usernameValue.submitted + 120000
    });
    for (const invalid of [
        item,
        { ...next, main: false },
        { ...next, origin: 'https://foreign.test' },
        { ...next, token: 'other' },
        { ...next, documentId: '' }
    ])
        assert.equal(e.usernameHint(invalid), null);
    // The verified password document can be parsed before auxiliary resources
    // finish loading. Only capture receives this identity; saving still waits.
    e.successfulLoad = false;
    assert.equal(e.usernameHint(next).documentId, 'next');
    e.formNavigation = false;
    assert.equal(e.usernameHint(next), null);
});
test('username stage delivery rejects foreign or untrusted native context', () => {
    for (const [deltaI, deltaV, deltaE] of [
        [{ main: false }, {}, {}],
        [{ token: 'wrong' }, {}, {}],
        [{ origin: 'https://foreign.test' }, { origin: 'https://foreign.test' }, {}],
        [{}, { documentId: 'unknown' }, {}],
        [{}, { submitted: now - 11000 }, {}],
        [{}, { submitted: now + 10000 }, {}],
        [{}, { username: '' }, {}],
        [{}, {}, { contextAllowed: false }],
        [{}, {}, { captureEnabled: false }]
    ]) {
        const e = controller();
        e.candidate = null;
        Object.assign(e, deltaE);
        e.receiveUsername({ ...item, ...deltaI }, { ...usernameValue, ...deltaV });
        assert.equal(e.usernameStage, null);
    }
});
test('username stage cannot cross a profile, container, tab, token or expiry boundary', () => {
    for (const change of [
        (e) => (e.app.state.active_profile = 'other'),
        (e) => (e.pageSurface.tabState.profile_id = 'other'),
        (e) => (e.pageSurface.tabState.container_id = 'other'),
        (e) => (e.pageSurface.tabId = 'other'),
        (e) => (e.scopeToken = 'other'),
        (e) => (e.currentOrigin = () => 'https://foreign.test'),
        (e) => (e.usernameStage.expires = Date.now() - 1),
        (e) => (e.captureEnabled = false),
        (e) => (e.contextAllowed = false)
    ]) {
        const e = stagedController();
        change(e);
        assert.equal(e.usernameHint({ ...item, documentId: 'next' }), null);
    }
});
test('only a newer username stage replaces the last trusted identity', () => {
    const e = stagedController(),
        old = e.usernameStage;
    e.receiveUsername(item, { ...usernameValue, username: 'stale', submitted: now - 101 });
    assert.equal(e.usernameStage, old);
    e.receiveUsername(item, usernameValue);
    assert.equal(e.usernameStage, old);
    e.receiveUsername(item, { ...usernameValue, username: 'new-user', submitted: now - 99 });
    assert.equal(e.usernameStage.username, 'new-user');
    assert.equal(old.username, '');
});
test('accepting a password candidate clears its staged username and rejects delayed older identity', () => {
    const e = stagedController(),
        old = e.usernameStage;
    call('receive', e, item, value);
    assert.equal(e.usernameStage, null);
    assert.equal(old.username, '');
    e.receiveUsername(item, usernameValue);
    assert.equal(e.usernameStage, null);
});
test('common context clear wipes the username handoff', () => {
    const e = stagedController(),
        old = e.usernameStage;
    Object.assign(e, {
        initialized: true,
        clearing: false,
        serial: 1,
        fillSerial: 0,
        fillTimeout: { stop() {} },
        master: { text: '' }
    });
    call('clear', e);
    assert.equal(e.usernameStage, null);
    assert.equal(old.username, '');
    assert.equal(e.scopeToken, '');
});
test('scan verifies a new main document before delivering its capture-only username', () => {
    for (const [main, frameOrigin, documentId, expectedCalls] of [
        [true, origin, 'new', 2],
        [false, origin, 'child', 1],
        [true, 'https://foreign.test', 'foreign', 1],
        [true, origin, 'old', 1]
    ]) {
        const e = stagedController(),
            calls = [];
        e.outstanding = 1;
        e.documents = {};
        const frame = {
            runJavaScript(script, world, callback) {
                const result = new Function('globalThis', 'return ' + script)({
                    __orielPasswordAgent: {
                        scan(...args) {
                            calls.push(args);
                            return { documentId, origin: frameOrigin, state: 'login' };
                        }
                    }
                });
                callback(result);
            }
        };
        call(
            'dispatchScan',
            e,
            { main, origin: frameOrigin, top: origin, frame },
            e.scanSerial,
            e.scopeToken
        );
        assert.equal(calls.length, expectedCalls);
        assert.equal(calls[0][5], null);
        if (expectedCalls === 2) {
            assert.equal(calls[1][5].documentId, 'new');
            assert.equal(calls[1][5].sourceDocumentId, 'old');
            assert.equal(calls[1][5].username, 'fixture');
        }
        assert.equal(e.candidate, null);
        assert.equal(e.classified, false);
    }
});

test('capture can arm while loading and while a native fill request is pending', () => {
    const e = controller();
    e.initialized = true;
    e.view.loading = true;
    e.configuredView = e.view;
    e.scanning = false;
    e.fillBusy = true;
    let scans = 0;
    e.scan = () => ++scans;
    call('arm', e);
    assert.equal(scans, 1);
});
test('early native scan enables capture but never autofill before load completes', () => {
    const e = controller();
    e.candidate = null;
    e.fillEnabled = true;
    e.vaultUnlocked = true;
    e.view.loading = true;
    e.outstanding = 1;
    e.documents = {};
    const calls = [];
    const frame = {
        isValid: true,
        url: origin + '/login',
        runJavaScript(script, world, callback) {
            const result = new Function('globalThis', 'return ' + script)({
                __orielPasswordAgent: {
                    scan(...args) {
                        calls.push(args);
                        return {
                            documentId: 'ready',
                            origin,
                            state: 'login',
                            login: { key: 'p1:2', kind: 'password' }
                        };
                    }
                }
            });
            callback(result);
        }
    };
    e.frameOrigin = (f) => call('frameOrigin', e, f);
    e.stillCurrent = (...args) => call('stillCurrent', e, ...args);
    e.considerFill = () => assert.fail('an incomplete page must not request stored credentials');
    const live = { main: true, origin, top: origin, frame };
    call('dispatchScan', e, live, e.scanSerial, e.scopeToken);
    assert.equal(calls.length, 1);
    assert.equal(calls[0][2], true);
    assert.equal(calls[0][3], false);
    assert.equal(e.documents.ready, live);
    assert.equal(e.stillCurrent(live), false);
    assert.equal(e.stillCurrent(live, true), true);
    frame.url = 'https://foreign.test/';
    assert.equal(e.stillCurrent(live, true), false);
});
test('ordinary load completion preserves an already verified ready document', () => {
    const e = controller();
    e.candidate = null;
    e.formNavigation = false;
    e.successfulLoad = false;
    e.documents = { ready: { ...item, documentId: 'ready' } };
    call('loadingSucceeded', e, { isErrorPage: false, errorCode: 0 });
    assert.equal(e.cleared, false);
    assert.equal(e.scopeToken, 'token');
    assert.equal(e.successfulLoad, false);
    const unverified = controller();
    unverified.candidate = null;
    unverified.formNavigation = false;
    call('loadingSucceeded', unverified, { isErrorPage: false, errorCode: 0 });
    assert.equal(unverified.cleared, true);
});

test('bridge delivery from retired main document is accepted within handoff window', () => {
    const e = controller();
    e.candidate = null;
    e.documents = { new: { ...item, documentId: 'new' } };
    e.handoffMain = item;
    e.handoffUntil = now + 10000;
    call('receiveBridge', e, 'token', 'old', origin, 'fixture', 'new-fixture', now);
    assert.equal(e.candidate?.documentId, 'old');
    assert.equal(e.candidate?.password, 'new-fixture');
});
test('bridge rejects expired handoff, wrong scope, foreign origin and subframes', () => {
    for (const mode of ['expired', 'wrong-token', 'foreign', 'subframe']) {
        const e = controller();
        e.candidate = null;
        e.documents = {};
        e.handoffMain = { ...item };
        e.handoffUntil = now + 10000;
        if (mode === 'expired') e.handoffUntil = now - 1;
        if (mode === 'subframe') e.handoffMain.main = false;
        call(
            'receiveBridge',
            e,
            mode === 'wrong-token' ? 'wrong' : 'token',
            'old',
            mode === 'foreign' ? 'https://foreign.test' : origin,
            'fixture',
            'new-fixture',
            now
        );
        assert.equal(e.candidate, null);
    }
});
test('new navigation replaces old handoff; redirects do not prolong its deadline', () => {
    const e = controller();
    e.fullLoadStarted = false;
    e.documents = { new: { ...item, documentId: 'new' } };
    e.handoffMain = item;
    e.handoffUntil = now + 10000;
    call('rememberHandoff', e);
    assert.equal(e.handoffMain.documentId, 'new');
    const deadline = e.handoffUntil;
    e.fullLoadStarted = true;
    e.documents = {};
    call('rememberHandoff', e, true);
    assert.equal(e.handoffMain.documentId, 'new');
    assert.equal(e.handoffUntil, deadline);
});
test('explicit cross-origin navigation clears candidate rather than changing its origin', () => {
    const e = controller();
    call('beforeNavigation', e, {
        isMainFrame: true,
        url: 'https://foreign.test',
        navigationType: 1
    });
    assert.equal(e.cleared, true);
    assert.equal(e.candidate, null);
});

test('an expired handoff cannot be renewed by another redirect', () => {
    const e = controller();
    e.handoffMain = item;
    e.handoffUntil = now - 1;
    e.documents = { next: { ...item, documentId: 'next' } };
    call('rememberHandoff', e, true);
    assert.equal(e.handoffMain, null);
    assert.equal(e.handoffUntil, 0);
});

const destination = 'https://portal.test';
function redirectController() {
    const e = inspectionController();
    Object.assign(e, {
        clearing: false,
        fillSerial: 2,
        fillTimeout: { stop() {} },
        master: { text: '' },
        scans: 0,
        disarmed: 0,
        events: []
    });
    e.view.url = origin + '/session';
    e.view.mainFrame = {
        isValid: true,
        url: e.view.url,
        runJavaScript(script) {
            assert.equal(script, 'globalThis.__orielPasswordAgent?.disarm()');
            ++e.disarmed;
        }
    };
    e.configuredView = e.view;
    e.documents = { old: { ...item, frame: e.view.mainFrame } };
    e.accounts = { old: { accounts: ['synthetic'] } };
    e.expiry.stop = () => {};
    e.prompt.close = () => (e.prompt.visible = false);
    e.currentOrigin = () => call('currentOrigin', e);
    e.frameOrigin = (frame) => call('frameOrigin', e, frame);
    e.trace = (code) => e.events.push(code);
    e.scan = () => ++e.scans;
    e.clear = () => {
        e.cleared = true;
        call('clear', e);
    };
    for (const name of ['arm', 'commitRedirect', 'urlChanged', 'loadingSucceeded'])
        e[name] = (...args) => call(name, e, ...args);
    return e;
}
function redirect(e, url = destination) {
    e.beforeNavigation({ ...navigation(e, 'RedirectNavigation'), url });
}
function notificationController() {
    const e = redirectController();
    e.app.passwordNotificationsEnabled = true;
    for (const name of ['notificationAvailable', 'notificationToken', 'notificationOrigin',
        'notificationTop', 'notificationUsername', 'notificationKind', 'notificationMessage', 'notificationBusy']) {
        const expression = src.match(new RegExp('readonly property \\w+ ' + name + ': ([^\\n]+)'));
        assert.ok(expression, 'missing notification property ' + name);
        Object.defineProperty(e, name, { get: () => new Function('env', 'with(env){return ' + expression[1] + '}')(e) });
    }
    for (const name of ['notificationActionAllowed', 'openSavePrompt', 'dismissSaveNotification', 'saveFromNotification', 'save'])
        e[name] = (...args) => call(name, e, ...args);
    e.writes = [];
    e.app.vaultCall = (action, payload, callback) => {
        if (action === 'frame_login_inspect') callback({ ok: true, kind: 'new', revision: 'revision' });
        else e.writes.push({ action, payload, callback });
    };
    return e;
}
test('notification hosting exposes a scoped live offer and saves only after explicit action', () => {
    const e = notificationController();
    call('classify', e);
    assert.equal(e.prompt.visible, false);
    assert.equal(e.notificationAvailable, true);
    assert.equal(e.notificationOrigin, origin);
    assert.equal(e.notificationUsername, 'fixture');
    assert.equal(e.writes.length, 0);
    const token = e.notificationToken;
    assert.equal(e.saveFromNotification(token), true);
    assert.equal(e.writes.length, 1);
    assert.equal(e.writes[0].action, 'frame_login_save');
    assert.equal(e.writes[0].payload.record.origin, origin);
    assert.equal(e.writes[0].payload.record.password, 'old-fixture');
    assert.equal(e.notificationBusy, true);
    assert.equal(e.saveFromNotification(token), false, 'A repeated click cannot start a second write');
});
test('notification actions reject replaced tokens and changed context or expiry', () => {
    for (const change of [
        e => { ++e.serial; },
        e => { ++e.candidate.submitted; },
        e => { e.candidate.expires = Date.now() - 1; },
        e => { e.contextAllowed = false; },
        e => { e.captureEnabled = false; },
        e => { e.pageSurface.tabId = 'other'; },
        e => { e.pageSurface.tabState.profile_id = 'other'; },
        e => { e.pageSurface.tabState.container_id = 'other'; },
        e => { e.view.url = destination; },
        e => { e.busy = true; }
    ]) {
        const e = notificationController();
        call('classify', e);
        const token = e.notificationToken;
        change(e);
        assert.equal(e.openSavePrompt(token), false);
        assert.equal(e.dismissSaveNotification(token), false);
        assert.equal(e.saveFromNotification(token), false);
        assert.equal(e.prompt.visible, false);
        assert.equal(e.writes.length, 0);
    }
});
test('locked and unidentified notifications require native confirmation while dismiss wipes the candidate', () => {
    for (const classification of ['locked', 'identity']) {
        const e = notificationController();
        if (classification === 'locked') e.vaultUnlocked = false;
        else e.candidate.username = '';
        call('classify', e);
        assert.equal(e.notificationKind, classification);
        const token = e.notificationToken, accepted = e.candidate;
        assert.equal(e.saveFromNotification(token), false);
        assert.equal(e.openSavePrompt(token), true);
        assert.equal(e.prompt.visible, true);
        assert.equal(e.dismissSaveNotification(token), true);
        assert.equal(e.notificationAvailable, false);
        assert.equal(accepted.password, '');
        assert.equal(e.writes.length, 0);
    }
});
test('a hosted ready offer is retired on navigation and never inspected repeatedly while waiting', () => {
    const e = notificationController();
    call('classify', e);
    assert.equal(e.notificationAvailable, true);
    e.app.vaultCall = () => assert.fail('A ready card must not repeatedly inspect the vault');
    e.checkSuccess([freshMain], true);
    e.beforeNavigation(navigation(e, 'LinkClickedNavigation'));
    assert.equal(e.notificationAvailable, false);
    assert.equal(e.candidate, null);
});
function formCompletion(e, url = destination, type = 'FormSubmittedNavigation') {
    e.beforeNavigation({ ...navigation(e, type), url, hasFormData: true });
}
function commit(e, url = destination) {
    e.view.url = url + '/done';
    e.view.mainFrame = { isValid: true, url: e.view.url };
    e.urlChanged();
    e.loadingSucceeded({ isErrorPage: false, errorCode: 0 });
}
function scriptedController() {
    const e = redirectController();
    e.candidate.submitted = Date.now() - 50;
    e.candidate.sourceToken = e.scopeToken;
    e.candidate.bridgeBound = true;
    e.formNavigation = false; // fetch() submits without a native form navigation.
    return e;
}
test('a recent trusted AJAX login survives a scripted HTTPS federation handoff', () => {
    for (const type of ['OtherNavigation', 'LinkClickedNavigation']) {
        const e = scriptedController(), accepted = e.candidate;
        const expires = accepted.expires;
        e.beforeNavigation({ ...navigation(e, type), url: destination, userInitiated: true });
        assert.equal(e.candidate, accepted);
        assert.equal(e.pendingRedirectOrigin, destination);
        assert.equal(e.formNavigation, true);
        assert.equal(e.matches(), false);
        assert.equal(e.prompt.visible, false);
        assert.equal(e.inspectReply, undefined, 'Navigation alone does not inspect or save a password');
        commit(e);
        assert.equal(e.candidate.origin, origin);
        assert.equal(e.candidate.completionTop, destination);
        assert.equal(e.candidate.expires, expires);
        assert.equal(e.positiveProbes, 0, 'The destination still needs stable completion evidence');
    }
});
test('scripted navigation requires a fresh native channel submission in the exact source context', () => {
    for (const change of [
        e => { e.candidate = null; },
        e => { e.candidate.bridgeBound = false; },
        e => { e.candidate.submitted = Date.now() - 11000; },
        e => { e.candidate.submitted = Date.now() + 1000; },
        e => { e.candidate.sourceToken = 'stale'; },
        e => { e.candidate.main = false; },
        e => { e.candidate.origin = 'https://other.test'; },
        e => { e.documents = {}; },
        e => { e.documents.old.token = 'stale'; },
        e => { e.documents.old.state = 'error'; },
        e => { e.contextAllowed = false; },
        e => { e.captureEnabled = false; },
        e => { e.pageSurface.tabState.profile_id = 'other'; },
        e => { e.pageSurface.tabState.container_id = 'other'; },
        e => { e.pageSurface.tabId = 'other'; }
    ]) {
        const e = scriptedController();
        change(e);
        const accepted = e.candidate;
        e.beforeNavigation({ ...navigation(e, 'LinkClickedNavigation'), url: destination });
        assert.equal(e.candidate, null);
        if (accepted) assert.equal(accepted.password, '');
        assert.equal(e.inspectReply, undefined);
    }
});
test('a channel delivery upgrades the identical polled submission without replacing its credentials', () => {
    const e = redirectController();
    e.candidate = null;
    e.receive(item, value);
    const accepted = e.candidate;
    const expires = accepted.expires;
    assert.equal(accepted.bridgeBound, false);
    call('receiveBridge', e, item.token, item.documentId, origin, value.username, value.password, value.submitted);
    assert.equal(e.candidate, accepted);
    assert.equal(accepted.bridgeBound, true);
    assert.equal(accepted.expires, expires);
});
test('trusted link cancellation revokes the exact source before, during and after a handoff', () => {
    for (const stage of ['before', 'pending', 'committed']) {
        const e = scriptedController(), accepted = e.candidate;
        const ticket = e.scopeToken;
        if (stage !== 'before')
            e.beforeNavigation({ ...navigation(e, 'LinkClickedNavigation'), url: destination });
        if (stage === 'committed') commit(e);
        e.receiveNavigationIntent(ticket, accepted.documentId, origin, Date.now());
        assert.equal(e.candidate, null, stage);
        assert.equal(accepted.password, '', stage);
        assert.equal(e.inspectReply, undefined, stage);
    }
});
test('navigation cancellation cannot cross origin, document, token, time or active context boundaries', () => {
    for (const [ticket, doc, source, timestamp, change] of [
        ['other', 'old', origin, Date.now()],
        ['token', 'other', origin, Date.now()],
        ['token', 'old', destination, Date.now()],
        ['token', 'old', origin, Date.now() - 11000],
        ['token', 'old', origin, Date.now() + 1000],
        ['token', 'old', origin, NaN],
        ['token', 'old', origin, Date.now() - 1000],
        ['token', 'old', origin, Date.now(), e => { e.contextAllowed = false; }],
        ['token', 'old', origin, Date.now(), e => { e.captureEnabled = false; }]
    ]) {
        const e = scriptedController(), accepted = e.candidate;
        if (change) change(e);
        e.receiveNavigationIntent(ticket, doc, source, timestamp);
        assert.equal(e.candidate, accepted);
        assert.equal(e.navigationIntent, null);
    }
});
test('a trusted navigation observed before delivery prevents a queued old submission from reviving', () => {
    const e = redirectController();
    e.candidate = null;
    e.receiveNavigationIntent(item.token, item.documentId, origin, Date.now());
    assert.ok(e.navigationIntent);
    e.receive(item, value);
    assert.equal(e.candidate, null);
});
test('HTTPS redirect preserves the submitted origin and fixed lifetime while retiring document authority', () => {
    const e = redirectController();
    const accepted = e.candidate;
    accepted.submitted = Date.now() - 30000; // Slow MFA may outlast transport delivery's ten seconds.
    const expires = accepted.expires;
    const oldScan = e.scanSerial, oldFill = e.fillSerial;
    const staged = { username: 'staged' };
    e.usernameStage = staged;
    redirect(e);
    assert.equal(e.candidate, accepted);
    assert.equal(e.pendingRedirectOrigin, destination);
    assert.equal(e.matches(), false);
    assert.equal(e.topOrigin, origin);
    assert.equal(e.candidate.origin, origin);
    assert.equal(e.candidate.top, origin);
    assert.equal(e.candidate.expires, expires);
    assert.equal(e.usernameStage, null);
    assert.equal(staged.username, '');
    assert.deepEqual(e.accounts, {});
    assert.deepEqual(e.documents, {});
    assert.ok(e.scanSerial > oldScan && e.fillSerial > oldFill);
    assert.equal(e.disarmed, 1);
    e.arm(); // Native navigation has not committed; do not re-arm the old document.
    assert.equal(e.scans, 0);
    commit(e);
    assert.equal(e.candidate.completionTop, destination);
    assert.equal(e.candidate.origin, origin);
    assert.equal(e.candidate.top, origin);
    assert.equal(e.candidate.expires, expires);
    assert.equal(e.matches(), true);
    assert.notEqual(e.scopeToken, 'token');
});
test('native form completion retains only the original accepted HTTPS credential', () => {
    for (const type of ['FormSubmittedNavigation', 'OtherNavigation']) {
        const e = redirectController(), accepted = e.candidate;
        const expires = accepted.expires;
        formCompletion(e, destination, type);
        assert.equal(e.candidate, accepted, type);
        assert.equal(e.pendingRedirectOrigin, destination);
        assert.equal(e.topOrigin, origin);
        assert.equal(e.matches(), false);
        assert.deepEqual(e.documents, {});
        assert.deepEqual(e.accounts, {});
        assert.equal(e.disarmed, 1);
        commit(e);
        assert.equal(e.matches(), true);
        assert.equal(e.candidate.completionTop, destination);
        assert.equal(e.candidate.origin, origin);
        assert.equal(e.candidate.top, origin);
        assert.equal(e.candidate.password, 'old-fixture');
        assert.equal(e.candidate.expires, expires);
        assert.equal(e.positiveProbes, 0);
    }
});
test('mixed form and redirect completion chains preserve one fixed credential lifetime', () => {
    const e = redirectController(), accepted = e.candidate;
    const expires = accepted.expires;
    formCompletion(e);
    redirect(e, 'https://broker.test');
    commit(e, 'https://broker.test');
    formCompletion(e, destination);
    assert.equal(e.pendingRedirectOrigin, destination);
    assert.equal(e.matches(), false);
    commit(e);
    assert.equal(e.matches(), true);
    assert.equal(e.candidate, accepted);
    assert.equal(e.candidate.completionTop, destination);
    assert.equal(e.candidate.origin, origin);
    assert.equal(e.candidate.expires, expires);
});
test('redirect inspection and confirmed save use destination context but original credential identity', () => {
    const e = redirectController(), calls = [], accepted = e.candidate;
    redirect(e);
    commit(e);
    e.app.toast = () => {};
    e.qsTranslate = (_, text) => text;
    e.app.vaultCall = (action, payload, callback) => {
        calls.push({ action, payload });
        callback({ ok: true, kind: 'new', revision: 'current' });
    };
    call('classify', e);
    assert.equal(e.prompt.visible, true);
    call('save', e);
    assert.deepEqual(calls.map((c) => c.action), ['frame_login_inspect', 'frame_login_save']);
    for (const { payload } of calls) {
        assert.equal(payload.top_origin, destination);
        assert.equal(payload.record.origin, origin);
        assert.equal(payload.record.container_id, 'c');
        assert.equal(payload.tab_id, 'tab');
    }
    assert.equal(e.candidate, null);
    assert.equal(accepted.password, '');
});
test('redirect chains before commit and redirects back to the source retain one unchanged submission', () => {
    for (const final of ['https://third.test', origin]) {
        const e = redirectController(), accepted = e.candidate;
        redirect(e);
        redirect(e, final);
        assert.equal(e.cleared, false);
        assert.equal(e.pendingRedirectOrigin, final);
        assert.equal(e.disarmed, 1);
        commit(e, final);
        assert.equal(e.pendingRedirectOrigin, '');
        assert.equal(e.matches(), true);
        assert.equal(e.candidate, accepted);
        assert.equal(e.candidate.completionTop, final);
        assert.equal(e.candidate.origin, origin);
    }
});
test('a provisional destination URL cannot re-arm a main frame still at the source', () => {
    const e = redirectController();
    redirect(e);
    e.view.url = destination + '/done';
    e.urlChanged();
    e.arm();
    assert.equal(e.scans, 0);
    assert.equal(e.matches(), false);
    assert.equal(e.topOrigin, origin);
    e.view.mainFrame.url = e.view.url;
    e.arm();
    assert.equal(e.scans, 1);
    assert.equal(e.pendingRedirectOrigin, '');
    assert.equal(e.topOrigin, destination);
});
test('redirect and form completion require an accepted main submission in the original active context', () => {
    const changes = [
        (e) => (e.candidate = null),
        (e) => (e.candidate.main = false),
        (e) => (e.candidate.top = 'https://embedded.test'),
        (e) => (e.candidate.expires = Date.now() - 1),
        (e) => (e.formNavigation = false),
        (e) => (e.captureEnabled = false),
        (e) => (e.contextAllowed = false),
        (e) => (e.pageSurface.tabId = 'other'),
        (e) => (e.pageSurface.tabState.profile_id = 'other'),
        (e) => (e.pageSurface.tabState.container_id = 'other'),
        (e) => (e.busy = true),
        (e) => (e.prompt.visible = true)
    ];
    for (const navigate of [redirect, formCompletion]) {
        for (const change of changes) {
            const e = redirectController();
            change(e);
            navigate(e);
            assert.equal(e.cleared, true);
            assert.equal(e.candidate, null);
        }
    }
});
test('HTTP and cross-origin navigation without native completion evidence clear credentials', () => {
    for (const type of ['FormSubmittedNavigation', 'OtherNavigation', 'TypedNavigation',
        'LinkClickedNavigation', 'BackForwardNavigation', 'ReloadNavigation']) {
        const e = redirectController(), accepted = e.candidate;
        e.beforeNavigation({ ...navigation(e, type), url: destination });
        assert.equal(e.candidate, null, type);
        assert.equal(accepted.password, '', type);
    }
    const e = redirectController();
    redirect(e, 'http://portal.test');
    assert.equal(e.candidate, null);
    const posted = redirectController();
    formCompletion(posted, 'http://portal.test');
    assert.equal(posted.candidate, null);
});
test('form data cannot turn link, typed, back or reload navigation into login completion', () => {
    for (const type of ['TypedNavigation', 'LinkClickedNavigation', 'BackForwardNavigation',
        'ReloadNavigation']) {
        const e = redirectController(), accepted = e.candidate;
        formCompletion(e, destination, type);
        assert.equal(e.candidate, null, type);
        assert.equal(accepted.password, '', type);
    }
});
test('pending navigation cannot be rebound to a newer username or password submission', () => {
    const e = redirectController(), accepted = e.candidate;
    redirect(e);
    call('receive', e, item, value);
    e.receiveUsername(item, { ...usernameValue, submitted: now });
    assert.equal(e.candidate, accepted);
    assert.equal(e.usernameStage, null);
    assert.equal(e.pendingRedirectOrigin, destination);
    commit(e);
    call('receiveBridge', e, 'token', 'old', origin, 'late-user', 'late-fixture', now);
    assert.equal(e.candidate, accepted);
    assert.equal(e.candidate.username, 'fixture');
});
test('late source delivery cannot resurrect a submission absent at the cross-origin redirect', () => {
    const e = redirectController();
    e.candidate = null;
    e.handoffMain = item;
    e.handoffUntil = Date.now() + 10000;
    redirect(e);
    call('receiveBridge', e, 'token', 'old', origin, 'fixture', 'late-fixture', now);
    assert.equal(e.candidate, null);
    assert.equal(e.handoffMain, null);
});
test('destination evidence is required and source or destination login/error remains a veto', () => {
    const main = { ...freshMain, origin: destination };
    for (const found of [[], [freshMain], [{ ...main, state: 'unknown' }],
        [{ ...main, state: 'login' }], [{ ...main, state: 'error' }],
        [main, { documentId: 'child', origin, state: 'error', main: false }],
        [main, { documentId: 'child', origin: destination, state: 'login', main: false }]]) {
        const e = redirectController();
        redirect(e);
        commit(e);
        e.positiveSince = Date.now() - 2000;
        e.positiveProbes = 2;
        e.checkSuccess(found, true);
        assert.equal(e.classified, false);
    }
    const e = redirectController();
    redirect(e);
    commit(e);
    e.checkSuccess([main], true);
    assert.equal(e.classified, false);
    e.positiveSince = Date.now() - 2000;
    e.checkSuccess([main], true);
    assert.equal(e.classified, false);
    e.checkSuccess([main], true);
    assert.equal(e.classified, true);
});
test('a pending redirect invalidates old scan callbacks before a new scope is armed', () => {
    const e = redirectController();
    let reply;
    const old = { ...item, frame: {
        runJavaScript(script, world, callback) { if (callback) reply = callback; }
    } };
    e.outstanding = 1;
    call('dispatchScan', e, old, e.scanSerial, e.scopeToken);
    redirect(e);
    reply(JSON.stringify({ documentId: 'stale', origin, state: 'gone' }));
    assert.deepEqual(e.documents, {});
    assert.deepEqual(e.round, []);
    assert.equal(e.scanning, false);
    assert.equal(e.classified, false);
});

function relayController() {
    const e = controller();
    e.candidate = null;
    e.clock = now;
    e.Date = { now: () => e.clock };
    e.frameOrigin = (frame) => frame?.isValid ? origin : '';
    return e;
}
function relayDocument(documentId = 'verified-child', overrides = {}) {
    return {
        ...item, documentId, main: false, autoAllowed: false,
        frame: { isValid: true }, ...overrides
    };
}
function deliverRelay(e, documentId = 'verified-child', overrides = {}) {
    const v = { ticket: 'token', documentId, origin, username: 'fixture',
        password: 'relayed-fixture', submitted: e.clock, ...overrides };
    call('receiveBridge', e, v.ticket, v.documentId, v.origin, v.username, v.password, v.submitted);
}
test('a remembered same-origin child may finish delivery after its live frame disappears', () => {
    const e = relayController(), child = relayDocument();
    e.rememberRelayDocument(child);
    child.frame.isValid = false;
    // Ordinary scan delivery cannot bypass a missing native frame.
    call('receive', e, child, { ...value, documentId: child.documentId });
    assert.equal(e.candidate, null);
    deliverRelay(e);
    assert.equal(e.candidate.documentId, child.documentId);
    assert.equal(e.candidate.main, false);
    assert.equal(e.candidate.origin, origin);
    assert.equal(e.candidate.top, origin);
    assert.equal(e.candidate.password, 'relayed-fixture');
    assert.equal(child.autoAllowed, false, 'capture must not grant ancestor-chain autofill permission');
});
test('an unremembered child cannot obtain teardown authority from the live documents map', () => {
    const e = relayController(), child = relayDocument();
    e.documents[child.documentId] = child;
    deliverRelay(e);
    assert.equal(e.candidate, null);
    deliverRelay(e, 'unknown-child');
    assert.equal(e.candidate, null);
});
test('child relay rejects wrong scopes, origins, expiry and changed native context', () => {
    for (const mutate of [
        (e, child) => { child.token = 'wrong'; },
        (e, child) => { child.origin = 'https://foreign.test'; },
        (e, child) => { child.top = 'https://foreign.test'; },
        (e, child) => { child.relayUntil = e.clock - 1; },
        (e, child) => { child.relayUntil = undefined; },
        (e, child) => { child.relayUntil = NaN; },
        (e, child) => { child.relayUntil = Infinity; },
        (e) => { e.scopeToken = 'new-scope'; },
        (e) => { e.currentOrigin = () => 'https://foreign.test'; },
        (e) => { e.captureEnabled = false; },
        (e) => { e.contextAllowed = false; },
        (e) => { e.pendingRedirectOrigin = 'https://foreign.test'; }
    ]) {
        const e = relayController(), child = relayDocument();
        e.rememberRelayDocument(child);
        mutate(e, child);
        deliverRelay(e);
        assert.equal(e.candidate, null);
    }
    for (const invalid of [
        { ticket: 'wrong' }, { origin: 'https://foreign.test' },
        { submitted: now - 10001 }, { submitted: now + 1 },
        { password: '' }
    ]) {
        const e = relayController();
        e.rememberRelayDocument(relayDocument());
        deliverRelay(e, 'verified-child', invalid);
        assert.equal(e.candidate, null);
    }
});
test('relay authority is recorded only for capture-enabled children of the current top origin', () => {
    for (const overrides of [
        { main: true }, { origin: 'https://foreign.test' }, { top: 'https://foreign.test' }
    ]) {
        const e = relayController();
        e.rememberRelayDocument(relayDocument('rejected', overrides));
        assert.equal(e.relayDocuments.size, 0);
    }
    const e = relayController();
    e.captureEnabled = false;
    e.rememberRelayDocument(relayDocument());
    assert.equal(e.relayDocuments.size, 0);
});
test('native scan verification precedes every remembered child lease', () => {
    for (const mode of ['valid', 'wrong-origin', 'changed-native-frame', 'stale-callback']) {
        const e = relayController(), child = relayDocument();
        let reply;
        child.frame.runJavaScript = (_script, _world, callback) => { reply = callback; };
        e.outstanding = 1;
        call('dispatchScan', e, child, e.scanSerial, e.scopeToken);
        assert.equal(e.relayDocuments.size, 0);
        if (mode === 'changed-native-frame') e.stillCurrent = () => false;
        if (mode === 'stale-callback') ++e.scanSerial;
        reply(JSON.stringify({ documentId: child.documentId,
            origin: mode === 'wrong-origin' ? 'https://foreign.test' : origin, state: 'gone' }));
        assert.equal(e.relayDocuments.size, mode === 'valid' ? 1 : 0, mode);
    }
});
test('relay metadata remains bounded, refreshes the latest lease and expires on scanning', () => {
    const e = relayController();
    for (let i = 0; i < 30; ++i) e.rememberRelayDocument(relayDocument('child-' + i));
    assert.equal(e.relayDocuments.size, 24);
    assert.equal(e.relayDocuments.has('child-5'), false);
    assert.equal(e.relayDocuments.has('child-6'), true);
    ++e.clock;
    e.rememberRelayDocument(relayDocument('child-6'));
    e.rememberRelayDocument(relayDocument('child-30'));
    assert.equal(e.relayDocuments.size, 24);
    assert.equal(e.relayDocuments.has('child-6'), true);
    assert.equal(e.relayDocuments.has('child-7'), false);
    assert.equal(e.relayDocuments.get('child-6').relayUntil, e.clock + 3500);
    e.clock += 3501;
    e.finishScan();
    assert.equal(e.relayDocuments.size, 0);
});
test('main navigation retires child relay authority but child navigation keeps its brief handoff', () => {
    const e = relayController();
    e.rememberRelayDocument(relayDocument());
    e.beforeNavigation({ ...navigation(e, 'FormSubmittedNavigation'), isMainFrame: false });
    assert.equal(e.relayDocuments.size, 1);
    e.beforeNavigation(navigation(e, 'FormSubmittedNavigation'));
    assert.equal(e.relayDocuments.size, 0);
    deliverRelay(e);
    assert.equal(e.candidate, null);
});
test('context clear wipes all child relay leases and rejects queued delivery', () => {
    const e = relayController();
    e.rememberRelayDocument(relayDocument());
    Object.assign(e, { initialized: true, clearing: false, serial: 1,
        fillSerial: 0, fillTimeout: { stop() {} }, master: { text: '' } });
    e.expiry.stop = () => {};
    call('clear', e);
    assert.equal(e.relayDocuments.size, 0);
    assert.equal(e.scopeToken, '');
    deliverRelay(e);
    assert.equal(e.candidate, null);
});
