// Exercise the production browser-owned popup lifecycle. Native Qt signal
// delivery and Chromium script-closeability remain separate integration tests.
'use strict';
const assert = require('node:assert/strict');
const { test } = require('node:test');
const fs = require('node:fs');
const path = require('node:path');
const src = fs.readFileSync(path.join(__dirname, '../qml/Main.qml'), 'utf8');

function call(name, env, ...args) {
    const start = src.indexOf('    function ' + name + '(');
    const end = src.indexOf('\n    }', start);
    assert.ok(start >= 0 && end > start, 'missing production function ' + name);
    return new Function('env', 'args',
        'with(env){return (' + src.slice(start, end + 6).trim() + ')(...args)}')(env, args);
}

function setup(privateTab = false) {
    const opener = { id: 'opener', profile_id: 'p', container_id: 'c', private: privateTab, space_id: 's' };
    const e = {
        state: { tabs: [opener], active_id: opener.id, active_profile: 'p', active_space: 's' },
        tabViews: {},
        scriptWindows: {},
        actions: [],
        adoptions: 0,
        qsTranslate: (_, text) => text,
        toast() {},
        WebEngineNewWindowRequest: { InNewBackgroundTab: 4 }
    };
    e.surface = (record) => ({
        tabId: record.id,
        tabState: record,
        webView: {
            acceptAsNewWindow() {
                ++e.adoptions;
                assert.equal(e.scriptWindows[record.id]?.openerId, 'opener');
                if (e.onAdopt) e.onAdopt();
            }
        },
        ensureLoaded() {}
    });
    e.tabViews.opener = e.surface(opener);
    e.act = (action, payload) => {
        e.actions.push({ action, payload });
        if (action === 'new_tab') {
            const child = { ...opener, id: 'child' };
            e.state = { ...e.state, tabs: [...e.state.tabs, child], active_id: child.id };
            e.tabViews.child = e.surface(child);
        } else if (action === 'close') {
            assert.equal(e.scriptWindows[payload.id], undefined, 'consume close authority before dispatch');
            if (e.failClose) return null;
            e.state = { ...e.state, tabs: e.state.tabs.filter(t => t.id !== payload.id) };
            if (e.state.active_id === payload.id)
                e.state.active_id = e.state.tabs.at(-1)?.id || '';
            delete e.tabViews[payload.id];
        } else if (action === 'activate') {
            assert.ok(e.state.tabs.some(t => t.id === payload.id));
            e.state = { ...e.state, active_id: payload.id };
        }
        return e.state;
    };
    e.windowContextMatches = (...args) => call('windowContextMatches', e, ...args);
    e.openWindowRequest = (...args) => call('openWindowRequest', e, ...args);
    e.closeWindowRequest = (...args) => call('closeWindowRequest', e, ...args);
    e.open = () => e.openWindowRequest(e.tabViews.opener, { userInitiated: true, destination: 1 });
    return e;
}

test('accepted native new-window request binds its new view and opener before adoption', () => {
    for (const privateTab of [false, true]) {
        const e = setup(privateTab);
        e.open();
        const child = e.tabViews.child, binding = e.scriptWindows.child;
        assert.equal(e.adoptions, 1);
        assert.equal(binding.surface, child);
        assert.equal(binding.view, child.webView);
        assert.equal(binding.profile, 'p');
        assert.equal(binding.container, 'c');
        assert.equal(binding.privateTab, privateTab);
        assert.equal(binding.openerId, 'opener');
    }
});

test('automatic or stale-source new-window requests create no close authority', () => {
    const automatic = setup();
    automatic.openWindowRequest(automatic.tabViews.opener, { userInitiated: false });
    assert.deepEqual(automatic.actions, []);
    for (const change of [
        e => ({ ...e.tabViews.opener }),
        e => { e.state.active_profile = 'other'; return e.tabViews.opener; }
    ]) {
        const e = setup();
        e.openWindowRequest(change(e), { userInitiated: true });
        assert.deepEqual(e.actions, []);
        assert.deepEqual(e.scriptWindows, {});
    }
});

test('native close consumes only its popup and restores the surviving same-context opener', () => {
    const e = setup();
    e.open();
    const child = e.tabViews.child;
    assert.equal(e.closeWindowRequest(child, child.webView), true);
    assert.deepEqual(e.actions.map(x => x.action), ['new_tab', 'close', 'activate']);
    assert.equal(e.state.active_id, 'opener');
    assert.deepEqual(e.scriptWindows, {});
    assert.equal(e.closeWindowRequest(child, child.webView), false);
});

test('ordinary tabs and stale or replaced popup surfaces cannot request native close', () => {
    const e = setup();
    assert.equal(e.closeWindowRequest(e.tabViews.opener, e.tabViews.opener.webView), false);
    e.open();
    const child = e.tabViews.child;
    assert.equal(e.closeWindowRequest({ ...child }, child.webView), false);
    assert.equal(e.closeWindowRequest(child, {}), false);
    child.webView = {};
    assert.equal(e.closeWindowRequest(child, child.webView), false);
    assert.deepEqual(e.actions.map(x => x.action), ['new_tab']);
});

test('popup close cannot cross profile, container or private-context boundaries', () => {
    for (const change of [
        e => { e.state.active_profile = 'other'; },
        e => { e.tabViews.child.tabState.profile_id = 'other'; },
        e => { e.tabViews.child.tabState.container_id = 'other'; },
        e => { e.tabViews.child.tabState.private = true; },
        e => { e.state.tabs = e.state.tabs.filter(t => t.id !== 'child'); }
    ]) {
        const e = setup();
        e.open();
        change(e);
        const child = e.tabViews.child;
        assert.equal(e.closeWindowRequest(child, child.webView), false);
        assert.deepEqual(e.actions.map(x => x.action), ['new_tab']);
    }
});

test('background close preserves user focus and an orphan popup may close itself', () => {
    for (const orphan of [false, true]) {
        const e = setup();
        e.open();
        const child = e.tabViews.child;
        if (orphan) {
            e.state.tabs = e.state.tabs.filter(t => t.id !== 'opener');
            delete e.tabViews.opener;
        } else {
            e.state.active_id = 'opener';
        }
        assert.equal(e.closeWindowRequest(child, child.webView), true);
        assert.deepEqual(e.actions.map(x => x.action), ['new_tab', 'close']);
    }
});

test('opener context changes prevent focus restoration without blocking its child close', () => {
    for (const [field, value] of [['profile_id', 'other'], ['container_id', 'other'],
        ['private', true], ['space_id', 'other']]) {
        const e = setup();
        e.open();
        e.tabViews.opener.tabState[field] = value;
        const child = e.tabViews.child;
        assert.equal(e.closeWindowRequest(child, child.webView), true);
        assert.deepEqual(e.actions.map(x => x.action), ['new_tab', 'close']);
    }
});

test('failed adoption or close cannot leave reusable native close authority', () => {
    const adoption = setup();
    adoption.onAdopt = () => { throw new Error('test adoption failure'); };
    adoption.open();
    assert.deepEqual(adoption.scriptWindows, {});
    const e = setup();
    e.open();
    e.failClose = true;
    const child = e.tabViews.child;
    assert.equal(e.closeWindowRequest(child, child.webView), false);
    assert.deepEqual(e.scriptWindows, {});
    assert.equal(e.closeWindowRequest(child, child.webView), false);
});

test('a returned existing tab cannot be mistaken for a newly created popup', () => {
    const e = setup();
    e.act = () => e.state;
    e.open();
    assert.equal(e.adoptions, 0);
    assert.deepEqual(e.scriptWindows, {});
});
