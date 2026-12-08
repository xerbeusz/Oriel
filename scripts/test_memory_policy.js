const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const policy = vm.createContext({});
vm.runInContext(
    fs
        .readFileSync(path.join(__dirname, '../qml/MemoryPolicy.js'), 'utf8')
        .replace(/^\.pragma library\s*/m, ''),
    policy
);
const safe = {
    enabled: true,
    canFreeze: true,
    frozen: true,
    recommendedDiscard: true,
    visible: false,
    activeTab: false,
    privateTab: false,
    pinned: false,
    error: false,
    sensitiveOperation: false,
    webPage: true,
    frozenSince: 1000
};
assert.equal(policy.eligible(safe), true);
for (const [field, value] of Object.entries({
    enabled: false,
    canFreeze: false,
    frozen: false,
    recommendedDiscard: false,
    visible: true,
    activeTab: true,
    privateTab: true,
    pinned: true,
    error: true,
    sensitiveOperation: true,
    webPage: false,
    frozenSince: 0
})) {
    assert.equal(policy.eligible({ ...safe, [field]: value }), false, field);
}
const old = { mayDeepSleep: true, frozenSince: 1000 };
const young = { mayDeepSleep: true, frozenSince: 30000 };
const protectedTab = { mayDeepSleep: false, frozenSince: 1 };
assert.equal(
    policy.choose([young, old, protectedTab], 480999, 0),
    null,
    'normal delay is eight minutes after freezing'
);
assert.equal(policy.choose([young, old, protectedTab], 481000, 0), old);
assert.equal(policy.choose([young, old], 30999, 1), null, 'warning delay is thirty seconds');
assert.equal(policy.choose([young, old], 31000, 1), old);
assert.equal(
    policy.choose([young, old, protectedTab], 30000, 2),
    old,
    'critical pressure chooses oldest safe frozen tab'
);
assert.equal(policy.choose([protectedTab], 999999, 2), null);
assert.equal(policy.choose([old], 999, 2), null, 'clock reversal does not trigger a discard');
assert.equal(policy.choose([], 999999, 2), null);
console.log('21 memory policy assertions passed');
