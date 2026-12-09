// Native identity consent lifecycle; the TLS provider itself is tested separately.
'use strict';
const assert = require('node:assert/strict');
const { test } = require('node:test');
const fs = require('node:fs');
const path = require('node:path');
const source = fs.readFileSync(path.join(__dirname, '../qml/ClientCertificateDialog.qml'), 'utf8');
function nativeRequest(host = 'https://identity.test') {
    return {
        host, certificates: [{ subject: 'first' }, { subject: 'second' }], calls: [],
        select(index) { this.calls.push(index); },
        selectNone() { this.calls.push(null); }
    };
}
function fixture() {
    const e = {
        request: null, boundView: null, boundContext: '', requestingOrigin: '', certificates: [],
        contextView: {}, contextKey: 'tab:profile:container:false', contextAllowed: true,
        app: { active: true, originForUrl: (url) => new URL(url).origin },
        dialog: { visible: false, open() { this.visible = true; }, close() { this.visible = false; } }
    };
    for (const match of source.matchAll(/^    function (\w+)\(/gm)) {
        const start = match.index, end = source.indexOf('\n    }', start);
        const invoke = new Function('env', 'args',
            'with(env){return (' + source.slice(start, end + 6).trim() + ')(...args)}');
        e[match[1]] = (...args) => invoke(e, args);
    }
    return e;
}
test('certificate is never selected until the native user chooses the exact offered identity', () => {
    const e = fixture(), request = nativeRequest();
    e.begin(request);
    assert.equal(e.dialog.visible, true);
    assert.equal(e.requestingOrigin, 'https://identity.test');
    assert.deepEqual(request.calls, []);
    e.choose(1);
    assert.deepEqual(request.calls, [1]);
    assert.equal(e.dialog.visible, false);
    assert.equal(e.request, null);
    assert.deepEqual(e.certificates, []);
    e.choose(0);
    assert.deepEqual(request.calls, [1]);
});
test('cancel continues without sending a client identity and is idempotent', () => {
    const e = fixture(), request = nativeRequest();
    e.begin(request);
    e.cancel();
    e.cancel();
    assert.deepEqual(request.calls, [null]);
    assert.equal(e.boundView, null);
});
test('native scheme-relative TLS hosts retain the exact host and port', () => {
    const e = fixture(), request = nativeRequest('//identity.test:8443');
    e.begin(request);
    assert.equal(e.requestingOrigin, 'https://identity.test:8443');
    assert.equal(e.request, request);
    assert.deepEqual(request.calls, []);
});
test('ineligible requests are declined and cannot replace a visible consent request', () => {
    for (const change of [
        (e, r) => (e.app.active = false),
        (e, r) => (e.contextAllowed = false),
        (e, r) => (r.host = 'http://identity.test'),
        (e, r) => (r.certificates = [])
    ]) {
        const e = fixture(), request = nativeRequest();
        change(e, request);
        e.begin(request);
        assert.deepEqual(request.calls, [null]);
        assert.equal(e.request, null);
    }
    const e = fixture(), first = nativeRequest(), second = nativeRequest();
    e.begin(first);
    e.begin(second);
    assert.equal(e.request, first);
    assert.deepEqual(first.calls, []);
    assert.deepEqual(second.calls, [null]);
});
test('stale tab/profile/container/view or inactive context cannot select an identity', () => {
    for (const change of [
        (e) => (e.contextKey = 'other:profile:container:false'),
        (e) => (e.contextKey = 'tab:other:container:false'),
        (e) => (e.contextKey = 'tab:profile:other:false'),
        (e) => (e.contextKey = 'tab:profile:container:true'),
        (e) => (e.contextView = {}),
        (e) => (e.contextAllowed = false),
        (e) => (e.app.active = false)
    ]) {
        const e = fixture(), request = nativeRequest();
        e.begin(request);
        change(e);
        e.choose(0);
        assert.deepEqual(request.calls, []);
        e.cancel();
        assert.deepEqual(request.calls, [null]);
    }
});
test('invalid indices and replaced native certificate objects are rejected', () => {
    const e = fixture(), request = nativeRequest();
    e.begin(request);
    for (const index of [-1, 2, NaN, 0.5, '0', null]) e.choose(index);
    request.certificates[0] = { subject: 'replacement' };
    e.choose(0);
    assert.deepEqual(request.calls, []);
    e.choose(1);
    assert.deepEqual(request.calls, [1]);
});
