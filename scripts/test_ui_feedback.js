'use strict';
const assert = require('node:assert/strict');
const { test } = require('node:test');
const fs = require('node:fs');
const path = require('node:path');
const source = fs.readFileSync(path.join(__dirname, '../qml/Main.qml'), 'utf8');

function production(name) {
    const start = source.indexOf('    function ' + name + '(');
    const end = source.indexOf('\n    }', start);
    assert.ok(start >= 0 && end > start);
    return new Function('env', 'args',
        'with(env){return (' + source.slice(start, end + 6).trim() + ')(...args)}');
}
const play = production('playUiSound');
const act = production('actWithSound');

test('disabled feedback and package checks never enter native audio', () => {
    const env = {
        uiSoundsEnabled: false,
        orielPackageSmokeLoader: { active: false },
        browserBackend: { playUiSound() { assert.fail('native audio was reached'); } }
    };
    play(env, []);
    env.uiSoundsEnabled = true;
    env.orielPackageSmokeLoader.active = true;
    play(env, []);
});

test('only an accepted state change gives one audible response', () => {
    let sounds = 0;
    const env = {
        state: { revision: 1 },
        playUiSound() { sounds++; },
        act(action, payload) {
            assert.equal(payload, input);
            if (action === 'failed') return null;
            if (action === 'changed') env.state.revision++;
            return env.state;
        }
    };
    const input = { fixture: true };
    assert.equal(act(env, ['failed', input]), null);
    assert.equal(act(env, ['unchanged', input]), env.state);
    assert.equal(sounds, 0);
    assert.equal(act(env, ['changed', input]), env.state);
    assert.equal(sounds, 1);
});

test('enabled feedback reuses the native playback entry point', () => {
    let calls = 0;
    const env = {
        uiSoundsEnabled: true,
        orielPackageSmokeLoader: { active: false },
        browserBackend: { playUiSound() { calls++; } }
    };
    play(env, []);
    assert.equal(calls, 1);
    env.uiSoundsEnabled = false;
    play(env, []);
    assert.equal(calls, 1);
});
