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
