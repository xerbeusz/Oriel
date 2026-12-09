const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const source = fs
    .readFileSync(path.join(__dirname, '../qml/SnapshotPolicy.js'), 'utf8')
    .replace(/^\.pragma library\s*/m, '');
const policy = vm.createContext({});
vm.runInContext(source, policy);
const tab = {
    id: 't',
    profile_id: 'p',
    space_id: 's',
    title: 'A',
    url: 'https://example.test/',
    pinned: false,
    private: false,
    loading: false
};
const original = {
    active_id: 't',
    active_profile: 'p',
    active_space: 's',
    route: 'browser',
    mode: 'single',
    split_ratio: 0.5,
    panes: ['t'],
    tabs: [tab],
    settings: { reduce_motion: false }
};
const clone = (value) => JSON.parse(JSON.stringify(value));
assert.equal(policy.sameFlatRecord(tab, clone(tab)), true);
assert.equal(policy.sameFlatRecord(tab, { ...tab, title: 'B' }), false);
assert.equal(policy.sameFlatRecord(tab, { ...tab, added: 1 }), false);
assert.equal(policy.sameFlatList([tab], [clone(tab)]), true);
assert.equal(policy.sameFlatList([tab], []), false);
assert.equal(policy.paneLayoutChanged(original, clone(original)), false);
assert.equal(policy.paneLayoutChanged(original, { ...original, panes: ['other'] }), true);
assert.equal(policy.paneLayoutChanged(original, { ...original, split_ratio: 0.6 }), true);
assert.equal(policy.paneLayoutChanged(original, { ...original, route: 'vault' }), true);
assert.equal(policy.tabStripPresentationChanged(original, clone(original)), false);
assert.equal(
    policy.tabStripPresentationChanged(original, {
        ...original,
        settings: { reduce_motion: true }
    }),
    true
);
assert.equal(
    policy.tabStripPresentationChanged(original, {
        ...original,
        tabs: [{ ...tab, private: true }]
    }),
    true
);
assert.equal(
    policy.tabStripPresentationChanged(original, {
        ...original,
        tabs: [{ ...tab, loading: true }]
    }),
    true
);
assert.equal(
    policy.tabStripPresentationChanged(original, { ...original, tabs: [{ ...tab, title: 'B' }] }),
    true
);
assert.equal(
    policy.tabStripPresentationChanged(original, { ...original, tabs: [{ ...tab, zoom: 2 }] }),
    false
);
assert.equal(
    policy.tabStripPresentationChanged(original, { ...original, active_profile: 'other' }),
    true
);
console.log('16 snapshot-policy assertions passed');

// Run the production QML handlers with synchronous property notifications and
// a controllable Qt.callLater queue. Existing surfaces keep the fixture local.
const main = fs.readFileSync(path.join(__dirname, '../qml/Main.qml'), 'utf8');
const handlers = main.slice(main.indexOf('    function act('), main.indexOf('    function syncTabList('));
const deferred = [];
const start = { ...original, profiles: [], spaces: [], revision: 1 };
const shell = vm.createContext({
    state: start,
    lastApplied: JSON.stringify(start),
    applying: false,
    snapshotPending: false,
    pageFullscreen: false,
    pipSurface: null,
    pipPending: false,
    tabViews: { t: { tabState: tab } },
    activeTab: {},
    profiles: {},
    scriptWindows: {},
    SnapshotPolicy: policy,
    Qt: { callLater: (run) => { if (!deferred.includes(run)) deferred.push(run); } },
    browserBackend: { ready: true, stateJson: JSON.stringify(start) },
    qsTranslate: (_, message) => message,
    toast: (message) => { throw new Error(message); },
    layoutPanes() {},
    syncTabList() {}
});
shell.root = shell;
vm.runInContext(handlers, shell);
const publish = (next) => {
    shell.browserBackend.stateJson = JSON.stringify(next);
    shell.applySnapshot(shell.browserBackend.stateJson);
    return JSON.stringify(next);
};
const outer = { ...start, route: 'history', revision: 2 };
const inner = { ...start, route: 'settings', revision: 3 };
shell.browserBackend.dispatch = (action) => {
    if (action === 'inner')
        return publish(inner);
    const reply = publish(outer);
    assert.equal(shell.act('inner').revision, inner.revision);
    return reply;
};
assert.equal(shell.act('outer').revision, outer.revision);
assert.equal(shell.state.revision, inner.revision);
shell.browserBackend.dispatch = () => shell.browserBackend.stateJson;
assert.equal(shell.act('noop'), shell.state);

// A newer signal can arrive between queuing a nested snapshot and the next Qt turn.
const middle = { ...start, route: 'history', revision: 4 };
const pending = { ...start, route: 'downloads', revision: 5 };
const latest = { ...start, route: 'vault', revision: 6 };
shell.layoutPanes = () => {
    shell.layoutPanes = () => {};
    publish(pending);
};
publish(middle);
assert.equal(deferred.length, 1);
publish(latest);
deferred.shift()();
assert.equal(shell.state.revision, latest.revision);
console.log('Reentrant command result, displayed state, no-op and deferred snapshot checks passed');

// Deliver bursts through Main's real notification handler. The adapter exposes
// a full getter that counts reads and can advance again before the deferred turn.
const twoTabs = { ...start, revision: 20, tabs: [clone(tab), { ...tab, id: 'u' }] };
let actual = clone(twoTabs);
let latestPatch = '';
let fullReads = 0;
const backend = {
    ready: true,
    latestPageUpdate: () => latestPatch,
    get stateJson() {
        ++fullReads;
        return JSON.stringify(actual);
    }
};
shell.browserBackend = backend;
shell.UiText = { tabTitle: (record) => record.title };
const physical = twoTabs.tabs.map((record) => ({
    tabId: record.id, tabTitle: record.title, tabUrl: record.url, loadingTab: false
}));
shell.tabList = {
    count: physical.length,
    get: (i) => physical[i],
    setProperty: (i, key, value) => { physical[i][key] = value; }
};
shell.tabViews.u = { tabState: twoTabs.tabs[1] };
shell.applyPublication();
function emitPatch(id, title) {
    const baseRevision = actual.revision++;
    const record = actual.tabs.find((item) => item.id === id);
    record.title = title;
    latestPatch = JSON.stringify({
        baseRevision, revision: actual.revision, activeProfile: actual.active_profile,
        tab: { id, title, url: record.url, loading: record.loading }
    });
    shell.applyPublication();
}
function runDeferred() {
    assert.equal(deferred.length, 1);
    deferred.shift()();
    assert.deepEqual(clone(shell.state), actual);
    assert.equal(deferred.length, 0);
}

let beforeReads = fullReads;
emitPatch('t', 'first local title');
assert.deepEqual(clone(shell.state), actual);
assert.equal(fullReads, beforeReads);
assert.equal(shell.lastApplied, '');

// A full layout can synchronously produce multiple, non-interchangeable patches.
shell.layoutPanes = () => {
    shell.layoutPanes = () => {};
    emitPatch('t', 'during full');
    emitPatch('u', 'different tab');
    emitPatch('t', 'same tab again');
};
actual = { ...actual, route: 'history', revision: actual.revision + 1 };
latestPatch = '';
shell.applyPublication();
assert.equal(deferred.length, 1);
beforeReads = fullReads;
emitPatch('u', 'arrived before deferred execution');
assert.equal(fullReads, beforeReads);
runDeferred();
assert.equal(fullReads, beforeReads + 1);

// A surface observer may deliver a full state while a local patch is being applied.
let surfaceRecord = shell.tabViews.t.tabState;
shell.tabViews.t = {
    get tabState() { return surfaceRecord; },
    set tabState(next) {
        surfaceRecord = next;
        actual = { ...actual, revision: actual.revision + 1, route: 'settings' };
        latestPatch = '';
        shell.applyPublication();
    }
};
emitPatch('t', 'nested full follows');
assert.equal(deferred.length, 1);
shell.tabViews.t = { tabState: surfaceRecord };
runDeferred();

for (const malformed of [
    {}, { baseRevision: -1 }, { baseRevision: Number.MAX_SAFE_INTEGER },
    { activeProfile: 'old-profile' }, { tab: null }, { tab: { id: 'missing' } }
]) {
    const claimed = {
        baseRevision: actual.revision, revision: actual.revision + 1, activeProfile: 'p',
        ...malformed
    };
    if (!Object.keys(malformed).length) delete claimed.baseRevision;
    latestPatch = JSON.stringify(claimed);
    beforeReads = fullReads;
    shell.applyPublication();
    assert.equal(fullReads, beforeReads);
    assert.equal(deferred.length, 1);
    actual = { ...actual, revision: actual.revision + 2 };
    runDeferred();
    assert.equal(fullReads, beforeReads + 1);
}
console.log('Local delivery, nested burst, gap/scope recovery and deferred full getter checks passed');
