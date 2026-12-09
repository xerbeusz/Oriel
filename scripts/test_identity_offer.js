// Exercise the production native controller's unresolved-identity path.
// Qt tests separately drive its real input field and native confirmation button.
'use strict';
const assert = require('node:assert/strict');
const { test } = require('node:test');
const fs = require('node:fs');
const path = require('node:path');
const source = fs.readFileSync(path.join(__dirname, '../qml/LoginSaveOffer.qml'), 'utf8');
function call(name, env, ...args) {
    const start = source.indexOf('    function ' + name + '(');
    const end = source.indexOf('\n    }', start);
    assert.ok(start >= 0 && end > start, 'missing production function ' + name);
    return new Function('env', 'args',
        'with(env){return (' + source.slice(start, end + 6).trim() + ')(...args)}')(env, args);
}
const origin = 'https://identity.fixture.test';
function setup() {
    const env = {
        candidate: {
            origin, top: origin, completionTop: origin, documentId: 'document',
            main: true, username: '', password: 'fixture-password',
            profile: 'profile', container: 'container', tab: 'tab',
            submitted: Date.now() - 3000, expires: Date.now() + 120000
        },
        serial: 1, captureEnabled: true, contextAllowed: true,
        scopeToken: 'scope', topOrigin: origin, pendingRedirectOrigin: '',
        busy: false, saving: false, vaultUnlocked: true, vaultExists: true,
        classification: '', revision: '', message: '',
        identityInput: { text: '' },
        prompt: { visible: false, open() { this.visible = true; } },
        pageSurface: { tabId: 'tab', tabState: { profile_id: 'profile', container_id: 'container' } },
        app: { state: { active_profile: 'profile' }, toast() {} },
        currentOrigin: () => origin, frameOrigin: () => origin,
        handoffMain: null, handoffUntil: 0,
        navigationIntent: null,
        expiry: { restart() {} }, chooser: { visible: false }, choice: null,
        forgetUsername() {}, trace() {}, qsTranslate: (_, text) => text,
        calls: [], cleared: false
    };
    env.offer = env;
    env.app.vaultCall = (operation, args, callback) => env.calls.push({ operation, args, callback });
    env.wipeCandidate = () => {
        if (env.candidate) env.candidate.username = env.candidate.password = '';
        env.candidate = null;
    };
    env.clear = () => {
        env.wipeCandidate();
        env.identityInput.text = '';
        env.classification = '';
        env.prompt.visible = false;
        env.cleared = true;
    };
    for (const name of ['candidateContextMatches', 'matches', 'record', 'classify', 'resolveIdentity', 'save'])
        env[name] = (...args) => call(name, env, ...args);
    return env;
}

test('a submitted password with unresolved identity is retained without guessing an account', () => {
    const env = setup();
    env.candidate = null;
    const item = { token: 'scope', top: origin, origin, documentId: 'document', main: true };
    const value = { origin, documentId: 'document', username: '', password: 'fixture-password', submitted: Date.now() };
    call('receive', env, item, value);
    assert.equal(env.candidate.username, '');
    assert.equal(env.candidate.password, value.password);
    env.classify();
    assert.equal(env.classification, 'identity');
    assert.equal(env.prompt.visible, true);
    assert.deepEqual(env.calls, []);
    env.save();
    assert.deepEqual(env.calls, [], 'identity prompt cannot write the vault');
});

test('native identity entry uses the original credential origin and exact account spelling', () => {
    const env = setup();
    env.candidate.completionTop = env.topOrigin = 'https://portal.fixture.test';
    env.currentOrigin = () => env.topOrigin;
    env.classify();
    env.identityInput.text = 'Person@Fixture.TEST';
    env.resolveIdentity();
    assert.equal(env.identityInput.text, '');
    assert.equal(env.classification, 'checking');
    assert.equal(env.calls.length, 1);
    const inspect = env.calls[0];
    assert.equal(inspect.operation, 'frame_login_inspect');
    assert.deepEqual(inspect.args, {
        tab_id: 'tab', top_origin: 'https://portal.fixture.test',
        record: { origin, container_id: 'container', username: 'Person@Fixture.TEST', password: 'fixture-password' }
    });
    inspect.callback({ ok: true, kind: 'update', revision: 'current-revision' });
    assert.equal(env.classification, 'update');
    assert.equal(env.calls.length, 1, 'account confirmation alone never overwrites a password');
    env.save();
    assert.equal(env.calls.length, 2);
    assert.equal(env.calls[1].operation, 'frame_login_save');
    assert.equal(env.calls[1].args.kind, 'update');
    assert.equal(env.calls[1].args.revision, 'current-revision');
    assert.deepEqual(env.calls[1].args.record, inspect.args.record);
});

test('blank or oversized native identity remains unresolved without vault inspection', () => {
    for (const text of ['', ' \t ', 'a'.repeat(513)]) {
        const env = setup();
        env.classify();
        env.identityInput.text = text;
        env.resolveIdentity();
        assert.equal(env.classification, 'identity');
        assert.equal(env.candidate.username, '');
        assert.deepEqual(env.calls, []);
    }
});

test('vault unlock precedes native account confirmation', () => {
    const env = setup();
    env.vaultUnlocked = false;
    env.classify();
    assert.equal(env.classification, 'locked');
    assert.deepEqual(env.calls, []);
    env.identityInput.text = 'must-not-be-used';
    env.resolveIdentity();
    assert.equal(env.candidate.username, '');
    env.vaultUnlocked = true;
    env.classify();
    assert.equal(env.classification, 'identity');
    assert.deepEqual(env.calls, []);
});

test('expiry and context changes invalidate native identity entry', () => {
    for (const change of [
        e => { e.candidate.expires = Date.now() - 1; },
        e => { e.currentOrigin = () => 'https://elsewhere.fixture.test'; },
        e => { e.app.state.active_profile = 'another-profile'; },
        e => { e.pageSurface.tabState.profile_id = 'another-profile'; },
        e => { e.pageSurface.tabState.container_id = 'another-container'; },
        e => { e.pageSurface.tabId = 'another-tab'; },
        e => { e.captureEnabled = false; },
        e => { e.contextAllowed = false; },
        e => { e.pendingRedirectOrigin = 'https://pending.fixture.test'; }
    ]) {
        const env = setup();
        env.classify();
        env.identityInput.text = 'typed-account';
        const old = env.candidate;
        change(env);
        env.resolveIdentity();
        assert.equal(env.cleared, true);
        assert.equal(old.password, '');
        assert.equal(env.identityInput.text, '');
        assert.deepEqual(env.calls, []);
    }
});

test('an existing unchanged credential closes after explicit identity without a write', () => {
    const env = setup();
    env.classify();
    env.identityInput.text = 'existing-account';
    env.resolveIdentity();
    env.calls[0].callback({ ok: true, kind: 'same' });
    assert.equal(env.cleared, true);
    assert.equal(env.calls.length, 1);
});

test('missing identity does not relax child frame origin authorization', () => {
    for (const authorized of [undefined, false, 1, 'true', true]) {
        const env = setup();
        env.candidate = null;
        env.frameOrigin = () => '';
        const item = { token: 'scope', top: origin, origin, documentId: 'document', main: false };
        const value = { origin, documentId: 'document', username: '', password: 'fixture-password', submitted: Date.now() };
        call('receive', env, item, value, authorized);
        assert.equal(!!env.candidate, authorized === true);
    }
});
