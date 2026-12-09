'use strict';
const assert = require('node:assert/strict');
const { test } = require('node:test');
const fs = require('node:fs');
const path = require('node:path');
const source = fs.readFileSync(path.join(__dirname, '../qml/BrowserProfile.qml'), 'utf8');

function host() {
    const env = {
        orielProfileId: 'profile-a', containerId: 'container-a', orielPrivate: false,
        foreground: true,
        WebEngineView: { LifecycleState: { Discarded: 2, Frozen: 1 } },
        Window: { FullScreen: 5, Maximized: 4, Minimized: 3 },
        app: { active: true, x: 0, y: 0, width: 1200, height: 800, visibility: 2,
            state: {active_profile: 'profile-a', active_id: 'a', tabs: []}, tabViews: {},
            act() { assert.fail('Unexpected mutation'); }
        }
    };
    for (const match of source.matchAll(/^    function (\w+)\(/gm)) {
        const end = source.indexOf('\n    }', match.index);
        const invoke = new Function('env', 'args',
            'with(env){return (' + source.slice(match.index, end + 6).trim() + ')(...args)}');
        env[match[1]] = (...args) => invoke(env, args);
    }
    return env;
}
function surface(env, id, number, overrides = {}) {
    const tab = Object.assign({id, profile_id: 'profile-a', container_id: 'container-a',
        private: false, pinned: false, muted: false, loading: false,
        title: id, url: 'https://' + id + '.example/'}, overrides);
    const item = {tabId: id, tabState: tab, extensionTabId: number, webView: null};
    env.app.state.tabs.push(tab);
    env.app.tabViews[id] = item;
    return item;
}

test('queries contain only the owning persistent profile and container, including lazy tabs', () => {
    const env = host();
    const a = surface(env, 'a', 1);
    surface(env, 'b', 2, {container_id: 'container-b'});
    surface(env, 'c', 3, {profile_id: 'profile-b'});
    surface(env, 'd', 4, {private: true});
    const lazy = surface(env, 'e', 5);
    assert.deepEqual(env.extensionTabs().map(t => t.id), [1, 5]);
    assert.equal(env.extensionTab(1).active, true);
    assert.equal(env.extensionTab(5).discarded, true);
    assert.deepEqual(env.extensionTab(2), {});
    assert.equal(env.surfaceFor(4), null);
    assert.equal(env.surfaceFor('1'), null);
    assert.equal(env.surfaceFor(0), null);
    assert.equal(env.surfaceFor(5), lazy);
    a.webView = {lifecycleState: 0, recentlyAudible: true};
    assert.equal(env.extensionTabForView(a.webView), 1);
    assert.equal(env.extensionTabForView({}), -1);
    assert.equal(env.extensionTabForView(null), -1);
    env.app.state.active_profile = 'profile-b';
    assert.deepEqual(env.extensionTabs().map(t => t.id), [1, 5]);
    assert.equal(env.extensionTab(1).active, false);
});

test('tab ordering follows the authoritative core model and IDs survive view replacement', () => {
    const env = host();
    const a = surface(env, 'a', 10);
    const b = surface(env, 'b', 11);
    env.app.state.tabs.reverse();
    assert.deepEqual(env.extensionTabs().map(t => [t.id, t.index]), [[11, 0], [10, 1]]);
    a.webView = {};
    assert.equal(env.extensionTabForView(a.webView), 10);
    a.webView = null;
    assert.equal(env.extensionTab(10).id, 10);
    delete env.app.tabViews.b;
    env.app.state.tabs.pop();
    assert.equal(env.surfaceFor(b.extensionTabId), null);
});

test('foreign/private IDs and inactive profile mutations stop before dispatch', () => {
    const env = host();
    surface(env, 'a', 1);
    surface(env, 'b', 2, {container_id: 'container-b'});
    surface(env, 'c', 3, {private: true});
    for (const id of [2, 3, 99]) {
        assert.ok(env.extensionUpdateTab(id, {url: 'https://changed.example/'}).error);
        assert.ok(env.extensionRemoveTab(id).error);
    }
    env.app.state.active_profile = 'profile-b';
    assert.ok(env.extensionCreateTab({}).error);
    assert.ok(env.extensionUpdateTab(1, {active: true}).error);
    assert.ok(env.extensionRemoveTab(1).error);
    env.app.state.active_profile = 'profile-a';
    env.orielPrivate = true;
    assert.ok(env.extensionCreateTab({}).error);
});

test('unsupported properties cannot partially mutate a tab', () => {
    const env = host();
    surface(env, 'a', 1);
    assert.ok(env.extensionUpdateTab(1, {url: 'https://changed.example/', openerTabId: 99}).error);
    assert.ok(env.extensionCreateTab({windowId: 9}).error);
    assert.ok(env.extensionCreateTab({index: 0}).error);
    assert.deepEqual(env.extensionUpdateTab(1, {active: false, pinned: false, muted: false}), {ok: true});
});

test('background creation uses the owning container and returns the newly appended tab', () => {
    const env = host();
    surface(env, 'a', 1);
    env.app.act = (command, args) => {
        assert.equal(command, 'new_tab');
        assert.deepEqual(args, {url: 'https://new.example/', container_id: 'container-a', active: false, pinned: true});
        env.app.state.tabs = env.app.state.tabs.slice();
        surface(env, 'new', 20, {url: args.url, pinned: args.pinned});
        return env.app.state;
    };
    const result = env.extensionCreateTab({url: 'https://new.example/', active: false, pinned: true});
    assert.equal(result.tab.id, 20);
    assert.equal(result.tab.active, false);
    assert.equal(result.tab.pinned, true);
    assert.equal(env.app.state.active_id, 'a');
});

test('updates reuse existing commands, propagate failures and suppress unchanged flags', () => {
    const env = host();
    surface(env, 'a', 1);
    const calls = [];
    env.app.act = (command, args) => { calls.push([command, args]); return env.app.state; };
    assert.deepEqual(env.extensionUpdateTab(1, {pinned: false, muted: false}), {ok: true});
    assert.equal(calls.length, 0);
    assert.deepEqual(env.extensionUpdateTab(1, {url: 'https://new.example/', pinned: true, muted: true, active: true}), {ok: true});
    assert.deepEqual(calls.map(c => c[0]), ['navigate', 'pin', 'mute', 'activate']);
    assert.ok(calls.every(c => c[1].id === 'a'));
    env.app.act = () => null;
    assert.ok(env.extensionUpdateTab(1, {url: 'file:///denied'}).error);
    assert.ok(env.extensionRemoveTab(1).error);
});

test('change records report only changed browser metadata', () => {
    const env = host();
    const before = {url: 'https://one.example/', title: 'One', loading: false, pinned: false, muted: false};
    assert.equal(env.changedFields(before, {...before}), null);
    assert.deepEqual(env.changedFields(before, {...before, title: 'Two', loading: true}), {title: 'Two', status: 'loading'});
    assert.deepEqual(env.changedFields(before, {...before, muted: true}), {mutedInfo: {muted: true}});
    const minimal = {url: before.url, title: before.title, loading: before.loading};
    assert.equal(env.changedFields(before, minimal), null);
});
