// Production native-QML functions with synthetic frame/vault callbacks.
// Real isolated-world DOM and Qt delivery are covered by separate fixtures.
'use strict';
const assert = require('node:assert/strict');
const { test } = require('node:test');
const fs = require('node:fs');
const path = require('node:path');
const source = fs.readFileSync(path.join(__dirname, '../qml/LoginSaveOffer.qml'), 'utf8');
function production(name) {
    const start = source.indexOf('    function ' + name + '('),
        end = source.indexOf('\n    }', start);
    assert.ok(start >= 0 && end > start, 'missing production function ' + name);
    return new Function(
        'env',
        'args',
        'with(env){return (' + source.slice(start, end + 6).trim() + ')(...args)}'
    );
}
const origin = 'https://fixture.test';
const record = { id: 'selected-account', origin, container_id: 'c' };
function fixture(privateTab = false) {
    const env = {
        initialized: true,
        pageContextAllowed: true,
        contextAllowed: true,
        vaultUnlocked: true,
        captureEnabled: !privateTab,
        fillEnabled: false,
        manualFillRequest: null,
        serial: 1,
        fillSerial: 0,
        scopeToken: 'scope',
        topOrigin: origin,
        fillBusy: false,
        candidate: null,
        configuredView: null,
        pageSurface: {
            tabId: 'tab',
            tabState: { profile_id: 'p', container_id: 'c', private: privateTab }
        },
        view: { url: origin + '/login', loading: false },
        chooser: { visible: false },
        choice: null,
        manualTimeout: { restart() {}, stop() {} },
        fillTimeout: { restart() {}, stop() {} },
        app: {
            state: { route: 'browser', active_profile: 'p', active_id: 'tab' },
            vaultStatus: { busy: false }
        },
        requests: [],
        executed: [],
        toasts: [],
        WebEngineScript: { UserWorld: 1 },
        qsTranslate: (context, value) => value
    };
    env.offer = env;
    env.app.toast = (message) => env.toasts.push(message);
    env.currentOrigin = () => new URL(env.view.url).origin;
    env.clear = () => {
        ++env.serial;
        env.manualFillRequest = null;
        env.fillBusy = false;
        ++env.fillSerial;
    };
    env.configure = () => {};
    env.arm = () => {};
    env.stillCurrent = (item) =>
        env.contextAllowed &&
        !env.view.loading &&
        item.token === env.scopeToken &&
        item.origin === env.currentOrigin() &&
        item.top === env.topOrigin;
    env.app.vaultCall = (action, payload, callback) =>
        env.requests.push({ action, payload, callback });
    for (const name of [
        'requestManualFill',
        'manualFillMatches',
        'finishManualFill',
        'performManualFill',
        'fillAccount',
        'fillArgs'
    ])
        env[name] = (...args) => production(name)(env, args);
    env.item = {
        main: true,
        origin,
        top: origin,
        token: 'scope',
        autoAllowed: true,
        documentId: 'verified-document',
        login: { key: 'p1:2', focused: false },
        frame: {
            runJavaScript(script, world, callback) {
                env.executed.push({ script, world });
                callback({ ok: true });
            }
        }
    };
    return env;
}
test('explicit manual fill works with autofill disabled and fetches only after form verification', () => {
    const env = fixture();
    assert.equal(env.requestManualFill(record), true);
    assert.equal(env.fillEnabled, false);
    assert.deepEqual(env.requests, []);
    env.performManualFill([]);
    assert.deepEqual(env.requests, []);
    env.performManualFill([env.item]);
    assert.equal(env.requests.length, 1);
    const request = env.requests[0];
    assert.equal(request.action, 'frame_fill');
    assert.equal(request.payload.manual, true);
    assert.equal(request.payload.id, record.id);
    assert.equal(request.payload.document_id, 'verified-document');
    assert.equal(request.payload.form_key, 'p1:2');
    assert.deepEqual(env.executed, []);
    request.callback({ ok: true, script: 'synthetic-fill' });
    assert.deepEqual(env.executed, [{ script: 'synthetic-fill', world: 1 }]);
    assert.equal(env.manualFillRequest, null);
});
test('private explicit fill uses only the selected account and never requests automatic accounts', () => {
    const env = fixture(true);
    assert.equal(env.captureEnabled, false);
    assert.equal(env.requestManualFill(record), true);
    env.performManualFill([env.item]);
    assert.deepEqual(
        env.requests.map((r) => r.action),
        ['frame_fill']
    );
    assert.equal(env.requests[0].payload.manual, true);
    assert.equal(env.fillEnabled, false);
    assert.equal(env.captureEnabled, false);
});
test('manual request rejects wrong record origin/container, locked vault and inactive page', () => {
    for (const [changes, selected] of [
        [{}, { ...record, origin: 'https://foreign.test' }],
        [{}, { ...record, container_id: 'different' }],
        [{ vaultUnlocked: false }, record],
        [{ pageContextAllowed: false }, record]
    ]) {
        const env = Object.assign(fixture(), changes);
        assert.equal(env.requestManualFill(selected), false);
        assert.equal(env.manualFillRequest, null);
        assert.deepEqual(env.requests, []);
    }
});
test('manual fill cannot choose between ambiguous forms or cross an origin chain', () => {
    const env = fixture();
    env.requestManualFill(record);
    env.performManualFill([env.item, { ...env.item, documentId: 'another' }]);
    assert.deepEqual(env.requests, []);
    assert.equal(env.manualFillRequest, null);
    const foreign = fixture();
    foreign.requestManualFill(record);
    foreign.performManualFill([{ ...foreign.item, autoAllowed: false }]);
    assert.deepEqual(foreign.requests, []);
});
test('focused safe form resolves a manual target without changing the selected account', () => {
    const env = fixture();
    env.requestManualFill(record);
    env.performManualFill([
        env.item,
        { ...env.item, documentId: 'focused', login: { key: 'p3:4', focused: true } }
    ]);
    assert.equal(env.requests[0].payload.document_id, 'focused');
    assert.equal(env.requests[0].payload.id, record.id);
});
test('changed page, tab, profile, container or expired manual request rejects a delayed vault reply', () => {
    for (const change of [
        (env) => (env.view.url = origin + '/different'),
        (env) => (env.pageSurface.tabId = 'other'),
        (env) => (env.app.state.active_profile = 'other'),
        (env) => (env.pageSurface.tabState.container_id = 'other'),
        (env) => (env.manualFillRequest.expires = Date.now() - 1),
        (env) => (env.vaultUnlocked = false)
    ]) {
        const env = fixture();
        env.requestManualFill(record);
        env.performManualFill([env.item]);
        change(env);
        env.requests[0].callback({ ok: true, script: 'must-not-execute' });
        assert.deepEqual(env.executed, []);
    }
});
test('cancelling a manual request invalidates pending credential delivery', () => {
    const env = fixture();
    env.requestManualFill(record);
    env.performManualFill([env.item]);
    env.finishManualFill(false, false);
    env.requests[0].callback({ ok: true, script: 'must-not-execute' });
    assert.deepEqual(env.executed, []);
    assert.equal(env.manualFillRequest, null);
    assert.equal(env.fillBusy, false);
});
