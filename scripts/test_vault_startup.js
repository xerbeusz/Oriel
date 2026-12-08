// Execute production startup dispatch in a synthetic QML state. Native storage
// and Keychain are not touched; replies follow BrowserBackend's signal ordering.
'use strict';
const assert = require('node:assert/strict');
const { test } = require('node:test');
const fs = require('node:fs');
const path = require('node:path');
const source = fs.readFileSync(path.join(__dirname, '../qml/Main.qml'), 'utf8');
const start = source.indexOf('    function tryStartupKeychain(');
const end = source.indexOf('\n    }', start);
assert.ok(start >= 0 && end > start, 'missing production startup function');
const run = new Function(
    'env',
    'with(env){return (' + source.slice(start, end + 6).trim() + ')()}'
);

function fixture({ os = 'osx', remembered = false, profile = 'profile-1' } = {}) {
    const env = {
        startupKeychainAttempted: false,
        state: { active_profile: profile },
        Qt: { platform: { os } },
        remembersProfile: (id) => remembered && id === profile,
        vaultStatus: { exists: false, unlocked: false, busy: false, profile_id: '' },
        requests: [],
        messages: [],
        qsTranslate: (context, text) => text
    };
    env.vaultCall = (action, payload, callback) => env.requests.push({ action, payload, callback });
    env.toast = (text) => env.messages.push(text);
    return env;
}
function reply(env, status, result) {
    assert.equal(env.requests.length, 1);
    // The native status signal precedes the request's result callback.
    env.vaultStatus = { ...status, profile_id: env.state.active_profile, busy: false };
    env.requests[0].callback(result);
}

test('existing locked vault is discovered without remembered Keychain access', () => {
    const env = fixture();
    run(env);
    assert.deepEqual(
        env.requests.map((request) => request.action),
        ['status']
    );
    reply(env, { exists: true, unlocked: false }, { ok: true });
    assert.equal(env.vaultStatus.exists, true);
    assert.equal(env.vaultStatus.profile_id, 'profile-1');
    assert.equal(env.vaultStatus.unlocked, false);
    assert.deepEqual(env.messages, []);
});

test('remembered Mac profile uses one Keychain unlock without a duplicate status request', () => {
    const env = fixture({ remembered: true });
    run(env);
    run(env);
    assert.deepEqual(
        env.requests.map((request) => request.action),
        ['unlock_keychain']
    );
    reply(env, { exists: true, unlocked: true }, { ok: true });
    run(env);
    assert.equal(env.requests.length, 1);
    assert.equal(env.vaultStatus.unlocked, true);
});

test('failed Keychain unlock keeps native existence status and does not prompt twice', () => {
    const env = fixture({ remembered: true });
    run(env);
    reply(env, { exists: true, unlocked: false }, { ok: false });
    run(env);
    assert.deepEqual(
        env.requests.map((request) => request.action),
        ['unlock_keychain']
    );
    assert.equal(env.vaultStatus.exists, true);
    assert.equal(env.messages.length, 1);
});

test('non-Mac startup checks status even when a remembered preference exists', () => {
    const env = fixture({ os: 'linux', remembered: true });
    run(env);
    assert.deepEqual(
        env.requests.map((request) => request.action),
        ['status']
    );
});

test('startup waits for a profile and initializes only once', () => {
    const env = fixture({ profile: '' });
    run(env);
    assert.equal(env.startupKeychainAttempted, false);
    assert.equal(env.requests.length, 0);
    env.state.active_profile = 'profile-1';
    run(env);
    run(env);
    env.state.active_profile = 'profile-2';
    run(env); // Subsequent profile status changes are managed by the backend.
    assert.deepEqual(
        env.requests.map((request) => request.action),
        ['status']
    );
});

test('status failure is reported without an automatic unlock attempt', () => {
    const env = fixture();
    run(env);
    assert.deepEqual(
        env.requests.map((request) => request.action),
        ['status']
    );
    reply(env, { exists: false, unlocked: false }, { ok: false });
    assert.equal(env.messages.length, 1);
    assert.match(env.messages[0], /sprawdzić sejfu/);
});
