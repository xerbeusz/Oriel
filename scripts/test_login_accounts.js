// Production QML lookup/presentation functions with a fake clock and native
// replies. This verifies retry behavior without a real vault or credentials.
'use strict';
const assert = require('node:assert/strict');
const { test } = require('node:test');
const fs = require('node:fs');
const path = require('node:path');
const source = fs.readFileSync(path.join(__dirname, '../qml/LoginSaveOffer.qml'), 'utf8');
function production(name) {
    const start = source.indexOf('    function ' + name + '(');
    const end = source.indexOf('\n    }', start);
    assert.ok(start >= 0 && end > start, 'missing production function ' + name);
    return new Function(
        'env',
        'args',
        'with(env){return (' + source.slice(start, end + 6).trim() + ')(...args)}'
    );
}
const origin = 'https://fixture.test';
const record = (id) => ({ id, username: id + '@example.invalid', label: 'Fixture' });
function fixture() {
    let clock = 10000;
    const env = {
        serial: 1,
        scopeToken: 'scope',
        topOrigin: origin,
        pendingRedirectOrigin: '',
        accounts: {},
        documents: {},
        contextAllowed: true,
        vaultUnlocked: true,
        fillEnabled: true,
        fillBusy: false,
        candidate: null,
        choice: null,
        view: { loading: false },
        pageSurface: { tabId: 'tab', tabState: { container_id: 'default' } },
        Date: { now: () => clock },
        currentOrigin: () => origin,
        chooser: { visible: false },
        requests: [],
        shown: [],
        app: { originForUrl: (url) => new URL(url).origin }
    };
    env.offer = env;
    env.advance = (milliseconds) => {
        clock += milliseconds;
    };
    env.app.vaultCall = (action, payload, callback) => {
        assert.equal(action, 'frame_accounts');
        env.requests.push({ payload, callback });
    };
    env.chooser.open = () => {
        env.chooser.visible = true;
        env.shown.push(env.choice.records.map((account) => account.id));
    };
    env.fillAccount = () => assert.fail('multi-account fixture must require native selection');
    for (const name of [
        'fillArgs',
        'considerFill',
        'presentAccounts',
        'stillCurrent',
        'frameOrigin'
    ])
        env[name] = (...args) => production(name)(env, args);
    env.item = {
        documentId: 'doc-1',
        origin,
        top: origin,
        token: 'scope',
        main: true,
        autoAllowed: true,
        frame: { isValid: true, url: origin + '/login' },
        login: { key: 'p1:2', focused: true, interaction: 1 }
    };
    env.documents[env.item.documentId] = env.item;
    return env;
}
const accounts = [record('first'), record('second')];

test('transient lookup failure retries after two seconds and presents recovered accounts', () => {
    const env = fixture();
    env.considerFill(env.item);
    env.requests[0].callback({ ok: false, error: 'Worker is busy' });
    for (const elapsed of [0, 800, 800, 399]) {
        env.advance(elapsed);
        env.considerFill(env.item);
        assert.equal(env.requests.length, 1, 'failure must not cause an immediate polling loop');
        assert.deepEqual(env.shown, []);
    }
    env.advance(1);
    env.considerFill(env.item);
    assert.equal(
        env.requests.length,
        2,
        'transient failure must not become a permanent empty cache'
    );
    env.requests[1].callback({ ok: true, records: accounts });
    assert.deepEqual(env.shown, [['first', 'second']]);
});

test('successful empty lookup stays cached instead of polling the vault', () => {
    const env = fixture();
    env.considerFill(env.item);
    env.requests[0].callback({ ok: true, records: [] });
    for (let i = 0; i < 5; ++i) {
        env.advance(3000);
        env.considerFill(env.item);
    }
    assert.equal(env.requests.length, 1);
    assert.deepEqual(env.shown, []);
});

test('a replaced form key or document rejects the old account response', () => {
    for (const replaceDocument of [false, true]) {
        const env = fixture();
        env.considerFill(env.item);
        const next = {
            ...env.item,
            documentId: replaceDocument ? 'doc-2' : 'doc-1',
            login: { ...env.item.login, key: 'p3:4' }
        };
        if (replaceDocument) env.accounts = {}; // Native scan removes the old document.
        env.documents = { [next.documentId]: next };
        env.considerFill(next);
        assert.equal(env.requests.length, 2);
        env.requests[0].callback({ ok: true, records: [record('stale'), record('stale-two')] });
        assert.deepEqual(env.shown, []);
        env.requests[1].callback({ ok: true, records: accounts });
        assert.deepEqual(env.shown, [['first', 'second']]);
    }
});

test('locked, inactive or invalidated context cannot display returned accounts', () => {
    for (const change of [
        (env) => {
            env.vaultUnlocked = false;
        },
        (env) => {
            env.contextAllowed = false;
        },
        (env) => {
            ++env.serial;
        }
    ]) {
        const env = fixture();
        env.considerFill(env.item);
        change(env);
        env.requests[0].callback({ ok: true, records: accounts });
        assert.equal(env.requests.length, 1);
        assert.deepEqual(env.shown, []);
        assert.equal(env.chooser.visible, false);
    }
});

test('presentation rechecks live frame and fill preference after a successful lookup', () => {
    for (const change of [
        (env) => {
            env.fillEnabled = false;
        },
        (env) => {
            env.item.frame.url = 'https://foreign.test/';
        }
    ]) {
        const env = fixture();
        env.considerFill(env.item);
        change(env);
        env.requests[0].callback({ ok: true, records: accounts });
        assert.deepEqual(env.shown, []);
    }
});
