// Unit tests for the actual isolated agent with a minimal DOM/event fixture.
// This does not substitute for Qt/Chromium integration or trusted-event testing.
'use strict';
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { randomUUID } = require('node:crypto');
const { test } = require('node:test');
const root = path.join(__dirname, '..', 'qml');
const load = (name) => readFileSync(path.join(root, name), 'utf8');
const source = load('PasswordAgent.js').replace(
    '/* ORIEL_LOGIN_MODEL */',
    load('FathomLoginModel.js')
);
const origin = 'https://fixture.test',
    username = 'fixture@example.invalid',
    password = 'fixture-only-password';

function fixture(
    formAttrs = { method: 'post' },
    userAttrs = { id: 'u', autocomplete: 'username' },
    extra = [],
    withBridge = false
) {
    const listeners = new Map(),
        timers = new Map();
    let now = Date.now(),
        timerId = 0,
        domQueries = 0;
    let connectBridge = null;
    const bridgeCalls = [],
        usernameBridgeCalls = [],
        navigationBridgeCalls = [];
    let document;
    class Element {
        constructor(tag, attrs = {}, parent = null) {
            this.tagName = tag.toUpperCase();
            this.attributes = attrs;
            this.parentElement = parent;
            this.children = [];
            this.textContent = '';
            this.isConnected = true;
            if (parent) parent.children.push(this);
        }
        getAttribute(k) {
            return Object.hasOwn(this.attributes, k) ? this.attributes[k] : null;
        }
        hasAttribute(k) {
            return Object.hasOwn(this.attributes, k);
        }
        get id() {
            return this.getAttribute('id') || '';
        }
        get name() {
            return this.getAttribute('name') || '';
        }
        get title() {
            return this.getAttribute('title') || '';
        }
        get form() {
            return this.parentElement?.closest('form') || null;
        }
        getRootNode() {
            return document;
        }
        getBoundingClientRect() {
            return { left: 20, right: 180, top: 20, bottom: 40, width: 160, height: 20 };
        }
        getClientRects() {
            return this.isConnected && !this.hasAttribute('hidden')
                ? [this.getBoundingClientRect()]
                : [];
        }
        matches(selectors) {
            return selectors.split(',').some((selector) => {
                const tag = selector.match(/^[a-z][a-z0-9]*/i)?.[0];
                if (tag && this.tagName !== tag.toUpperCase()) return false;
                for (const m of selector.matchAll(/\[([\w-]+)(?:(~=|=)"?([^"\]]+)"?)?\]/g)) {
                    const value = this.getAttribute(m[1]);
                    if (
                        value === null ||
                        (m[2] === '=' && value !== m[3]) ||
                        (m[2] === '~=' && !value.split(/\s+/).includes(m[3]))
                    )
                        return false;
                }
                return true;
            });
        }
        closest(selector) {
            for (let e = this; e; e = e.parentElement) if (e.matches(selector)) return e;
            return null;
        }
        contains(other) {
            for (let e = other; e; e = e.parentElement) if (e === this) return true;
            return false;
        }
        querySelectorAll(selector) {
            ++domQueries;
            const out = [];
            const walk = (e) => {
                for (const child of e.children)
                    if (child.isConnected) {
                        if (child.matches(selector)) out.push(child);
                        walk(child);
                    }
            };
            walk(this);
            return out;
        }
        remove() {
            this.isConnected = false;
            for (const child of this.children) child.remove();
        }
    }
    class HTMLInputElement extends Element {
        constructor(attrs, parent) {
            super('input', attrs, parent);
            this._value = '';
            this.labels = [];
            this.disabled = false;
            this.readOnly = false;
        }
        get type() {
            return this.getAttribute('type') || 'text';
        }
        get autocomplete() {
            return this.getAttribute('autocomplete') || '';
        }
        get value() {
            return this._value;
        }
        set value(v) {
            this._value = v;
        }
        dispatchEvent() {} // Programmatic autofill events are not trusted inputs.
    }
    class HTMLButtonElement extends Element {
        constructor(attrs, parent) {
            super('button', attrs, parent);
            this.textContent = 'Sign in';
        }
        get type() {
            return this.getAttribute('type') || 'submit';
        }
        get value() {
            return this.getAttribute('value') || '';
        }
        get formAction() {
            return new URL(this.getAttribute('formaction') || origin, origin).href;
        }
        get formMethod() {
            return this.getAttribute('formmethod') || 'get';
        }
        get formTarget() {
            return this.getAttribute('formtarget') || '';
        }
    }
    class HTMLFormElement extends Element {
        constructor(attrs, parent) {
            super('form', attrs, parent);
        }
        get action() {
            return new URL(this.getAttribute('action') || origin, origin).href;
        }
        get method() {
            return this.getAttribute('method') || 'get';
        }
        get target() {
            return this.getAttribute('target') || '';
        }
        get elements() {
            return this.querySelectorAll('input,button');
        }
    }
    const body = new Element('body');
    const form = new HTMLFormElement(formAttrs, body);
    const u = new HTMLInputElement(userAttrs, form);
    const p = new HTMLInputElement(
        { id: 'p', type: 'password', autocomplete: 'current-password' },
        form
    );
    const button = new HTMLButtonElement({ id: 'go' }, form);
    const others = extra.map((attrs) => new HTMLInputElement(attrs, form));
    document = {
        body,
        activeElement: body,
        visibilityState: 'visible',
        hasFocus: () => true,
        querySelectorAll: (s) => body.querySelectorAll(s),
        addEventListener: (type, fn) => listeners.set(type, fn)
    };
    const window = {};
    window.top = window;
    const world = {
        document,
        window,
        Date: class extends Date {
            static now() {
                return now;
            }
        },
        location: { protocol: 'https:', origin, href: origin + '/login' },
        navigator: { userActivation: { isActive: true } },
        crypto: { randomUUID },
        URL,
        TextEncoder,
        Element,
        HTMLInputElement,
        HTMLFormElement,
        HTMLButtonElement,
        Event: class {},
        getComputedStyle: () => ({ visibility: 'visible', display: 'block', opacity: '1' }),
        innerWidth: 1000,
        innerHeight: 1000,
        setTimeout: (fn, delay) => {
            const id = ++timerId;
            timers.set(id, { fn, at: now + delay });
            return id;
        },
        clearTimeout: (id) => timers.delete(id)
    };
    if (withBridge) {
        world.qt = { webChannelTransport: {} };
        world.QWebChannel = class {
            constructor(transport, ready) {
                connectBridge = () =>
                    ready({
                        objects: {
                            orielLoginCandidate: {
                                submitFrameCandidate: (...args) => bridgeCalls.push(args),
                                cancelFrameCandidate: (...args) => navigationBridgeCalls.push(args),
                                submitFrameUsername: (...args) => usernameBridgeCalls.push(args)
                            }
                        }
                    });
            }
        };
    }
    vm.runInNewContext(source, world);
    const agent = world.__orielPasswordAgent;
    const plain = (x) => JSON.parse(JSON.stringify(x));
    const scan = (
        capture = true,
        fill = true,
        monitor = false,
        expectedOrigin = origin,
        token = 'test-token',
        usernameHint = null,
        manual = false,
        transportOnly = false
    ) => plain(agent.scan(token, expectedOrigin, capture, fill, monitor, usernameHint, manual, transportOnly));
    const emit = (type, target, opts = {}) => {
        const event = {
            target,
            isTrusted: true,
            defaultPrevented: false,
            composedPath: () => [target],
            ...opts
        };
        listeners.get(type)?.(event);
        return event;
    };
    const type = (e, value) => {
        e.value = value;
        document.activeElement = e;
        emit('input', e);
    };
    const enter = () => {
        type(u, username);
        type(p, password);
    };
    const flush = () => {
        for (;;) {
            const next = Array.from(timers)
                .filter(([, timer]) => timer.at <= now)
                .sort((a, b) => a[1].at - b[1].at)[0];
            if (!next) return;
            timers.delete(next[0]);
            next[1].fn();
        }
    };
    const fill = (result, overrides = {}) =>
        plain(
            agent.fill({
                token: 'test-token',
                document_id: result.documentId,
                origin,
                form_key: result.login.key,
                username,
                password,
                automatic: true,
                ...overrides
            })
        );
    const advance = (ms, runTimers = true) => {
        now += ms;
        if (runTimers) flush();
    };
    return {
        agent,
        document,
        window,
        body,
        form,
        u,
        p,
        button,
        others,
        Element,
        scan,
        emit,
        type,
        enter,
        flush,
        fill,
        advance,
        bridgeCalls,
        usernameBridgeCalls,
        navigationBridgeCalls,
        domQueries: () => domQueries,
        location: world.location,
        connectBridge: () => connectBridge?.(),
        now: () => now
    };
}
function assertCandidate(result) {
    assert.equal(result.candidate?.username, username);
    assert.equal(result.candidate?.password, password);
    assert.equal(result.candidate?.origin, origin);
}
function assertUnresolvedCandidate(result, expectedPassword = password) {
    assert.equal(result.candidate?.username, '');
    assert.equal(result.candidate?.password, expectedPassword);
    assert.equal(result.candidate?.origin, origin);
}
function newPasswordFixture(confirmation = true, current = false, formAttrs = { method: 'post' }) {
    const extra = [];
    if (confirmation)
        extra.push({ id: 'confirm', type: 'password', autocomplete: 'new-password' });
    if (current)
        extra.push({ id: 'current', type: 'password', autocomplete: 'current-password' });
    const f = fixture(formAttrs, { autocomplete: 'username' }, extra);
    f.p.attributes.autocomplete = 'new-password';
    f.button.textContent = current ? 'Change password' : 'Create account';
    f.confirmation = confirmation ? f.others[0] : null;
    f.currentPassword = current ? f.others[f.others.length - 1] : null;
    f.typeNewPassword = () => {
        f.type(f.u, username);
        if (f.currentPassword) f.type(f.currentPassword, 'old-fixture-password');
        f.type(f.p, password);
        if (f.confirmation) f.type(f.confirmation, password);
    };
    return f;
}
test('safe POST: capture once and detect removed login form', () => {
    const f = fixture();
    assert.equal(f.scan().login.kind, 'password');
    f.enter();
    f.emit('click', f.button);
    f.form.remove();
    const result = f.scan();
    assertCandidate(result);
    assert.equal(result.state, 'gone');
    assert.equal(f.scan().candidate, null);
});
test('default GET SPA: capture only after cancellation, never autofill', () => {
    const f = fixture({});
    assert.equal(f.scan().login, null);
    f.enter();
    f.emit('click', f.button);
    f.emit('submit', f.form, { submitter: f.button, defaultPrevented: true });
    f.flush();
    assertCandidate(f.scan());
});
test('uncancelled default GET: no candidate', () => {
    const f = fixture({});
    f.scan();
    f.enter();
    f.emit('click', f.button);
    f.emit('submit', f.form, { submitter: f.button });
    f.flush();
    assert.equal(f.scan().candidate, null);
});
test('explicit GET and foreign POST: rejected even when cancelled', () => {
    for (const attrs of [{ method: 'get' }, { method: 'post', action: 'https://foreign.test/' }]) {
        const f = fixture(attrs);
        assert.equal(f.scan().login, null);
        f.enter();
        f.emit('click', f.button, { defaultPrevented: true });
        f.emit('submit', f.form, { submitter: f.button, defaultPrevented: true });
        f.flush();
        assert.equal(f.scan().candidate, null);
    }
});
test('a same-origin POST targeting _top captures a username-first login in the top document', () => {
    const f = fixture({ method: 'post', target: '_top' });
    f.p.remove();
    f.scan(true, false);
    f.type(f.u, username);
    f.emit('click', f.button);
    assert.equal(f.scan(true, false).usernameStep?.username, username);
    f.u.remove();
    f.p.isConnected = true;
    f.type(f.p, password);
    f.emit('click', f.button);
    assertCandidate(f.scan(true, false));
});
test('the submitter target override determines whether a POST stays in the current document', () => {
    for (const [formTarget, buttonTarget, main, allowed] of [
        ['_blank', '_top', true, true],
        ['_self', '_blank', true, false],
        ['_self', 'other-frame', true, false],
        ['_top', '_self', false, true],
        ['_self', '_top', false, false]
    ]) {
        const f = fixture({ method: 'post', target: formTarget });
        f.button.attributes.formtarget = buttonTarget;
        if (!main) f.window.top = {};
        f.scan();
        f.enter();
        f.emit('click', f.button);
        const result = f.scan();
        if (allowed) assertCandidate(result);
        else assert.equal(result.candidate, null);
    }
});
test('top-document target support keeps unsafe destinations, methods and frame escapes rejected', () => {
    for (const [attrs, main] of [
        [{ method: 'post', target: '_top', action: 'https://foreign.test/' }, true],
        [{ method: 'get', target: '_top' }, true],
        [{ method: 'post', target: '_top' }, false],
        [{ method: 'post', target: '_blank' }, true],
        [{ method: 'post', target: 'other-frame' }, true]
    ]) {
        const f = fixture(attrs);
        if (!main) f.window.top = {};
        f.scan();
        f.enter();
        f.emit('click', f.button);
        f.emit('submit', f.form, { submitter: f.button, defaultPrevented: true });
        f.flush();
        assert.equal(f.scan().candidate, null);
    }
});
test('foreign submitter action override rejected', () => {
    const f = fixture();
    f.button.attributes.formaction = 'https://foreign.test/';
    assert.equal(f.scan().login, null);
    f.enter();
    f.emit('click', f.button);
    f.flush();
    assert.equal(f.scan().candidate, null);
});
test('model disambiguates username metadata without filling secondary field', () => {
    const f = fixture({ method: 'post' }, { id: 'login', name: 'username' }, [
        { id: 'email', name: 'email' }
    ]);
    const r = f.scan();
    assert.ok(r.login);
    assert.equal(f.fill(r).ok, true);
    assert.equal(f.u.value, username);
    assert.equal(f.others[0].value, '');
    assert.equal(f.p.value, password);
});
test('duplicate explicit username fields fail closed', () => {
    const f = fixture({ method: 'post' }, { id: 'a', autocomplete: 'username' }, [
        { id: 'b', autocomplete: 'username' }
    ]);
    assert.equal(f.scan().login, null);
});
test('new-password field is never an automatic or explicit fill target', () => {
    const f = fixture();
    const earlier = f.scan();
    f.p.attributes.autocomplete = 'new-password';
    assert.equal(f.fill(earlier).ok, false);
    assert.equal(f.fill(earlier, { automatic: false }).ok, false);
    assert.equal(f.p.value, '');
    assert.equal(f.scan().login, null);
});
test('explicit new-password registration and reset capture one field or matching confirmation', () => {
    for (const confirmation of [false, true]) {
        for (const action of ['Create account', 'Sign up', 'Register', 'Reset password', 'Save']) {
            const f = newPasswordFixture(confirmation);
            f.button.textContent = action;
            assert.equal(f.scan().login, null);
            f.typeNewPassword();
            f.emit('click', f.button);
            assertCandidate(f.scan());
        }
    }
});
test('a trusted password-only form defers account identity to the native save prompt', () => {
    const f = fixture();
    f.u.remove();
    f.scan(true, false);
    f.type(f.p, password);
    f.emit('click', f.button);
    assertUnresolvedCandidate(f.scan(true, false));
});
test('ambiguous account fields can be captured without authorizing ambiguous autofill', () => {
    const f = fixture({ method: 'post' }, { autocomplete: 'username' }, [
        { autocomplete: 'username' }
    ]);
    f.u.value = username;
    f.others[0].value = 'another@example.invalid';
    assert.equal(f.scan().login, null);
    f.type(f.p, password);
    f.emit('click', f.button);
    assertUnresolvedCandidate(f.scan());
});
test('a username-less new-password form never inherits a staged login identity', () => {
    const f = newPasswordFixture();
    f.u.remove();
    const documentId = f.scan(true, false).documentId;
    f.scan(true, false, false, origin, 'test-token', stageHint(
        { documentId: 'earlier-login', username, submitted: Date.now() - 100 }, documentId
    ));
    f.type(f.p, password);
    f.type(f.confirmation, password);
    f.emit('click', f.button);
    assertUnresolvedCandidate(f.scan(true, false));
});
test('explicit new-password change captures the new value and never the current password', () => {
    const f = newPasswordFixture(true, true);
    f.u.readOnly = true;
    f.u.value = username;
    assert.equal(f.scan().login, null);
    f.type(f.currentPassword, 'old-fixture-password');
    f.type(f.p, password);
    f.type(f.confirmation, password);
    f.emit('click', f.button);
    assertCandidate(f.scan());
});
test('new-password capture rejects unequal, empty or untrusted new and confirmation values', () => {
    for (const invalid of ['mismatch', 'empty', 'new-scripted', 'confirmation-scripted', 'click-scripted']) {
        const f = newPasswordFixture();
        f.scan();
        f.type(f.u, username);
        if (invalid === 'new-scripted') f.p.value = password;
        else f.type(f.p, password);
        if (invalid === 'confirmation-scripted') f.confirmation.value = password;
        else f.type(f.confirmation, invalid === 'mismatch' ? 'different' : invalid === 'empty' ? '' : password);
        f.emit('click', f.button, { isTrusted: invalid !== 'click-scripted' });
        assert.equal(f.scan().candidate, null, invalid);
    }
});
test('new-password confirmation checks include rendered fields outside the viewport', () => {
    const f = newPasswordFixture();
    f.scan();
    f.typeNewPassword();
    f.type(f.confirmation, 'different');
    f.confirmation.getBoundingClientRect = () => ({
        left: 20, right: 180, top: 1200, bottom: 1220, width: 160, height: 20
    });
    f.emit('click', f.button);
    assert.equal(f.scan().candidate, null);
});
test('new-password capture retains rendered offscreen fields and rejects offscreen ambiguity', () => {
    for (const ambiguous of [false, true]) {
        const f = newPasswordFixture(true, true);
        f.scan();
        f.typeNewPassword();
        const offscreen = ambiguous
            ? new f.p.constructor({ type: 'password', autocomplete: 'current-password' }, f.form)
            : f.p;
        offscreen.getBoundingClientRect = () => ({
            left: 20, right: 180, top: 1200, bottom: 1220, width: 160, height: 20
        });
        f.emit('click', f.button);
        const result = f.scan();
        if (ambiguous) assert.equal(result.candidate, null);
        else assertCandidate(result);
    }
});
test('new-password capture supports explicitly marked revealed password fields', () => {
    const f = newPasswordFixture(true, true);
    for (const field of [f.currentPassword, f.p, f.confirmation]) field.attributes.type = 'text';
    assert.equal(f.scan().login, null);
    f.typeNewPassword();
    f.emit('click', f.button);
    assertCandidate(f.scan());
});
test('a submitted revealed password form stays pending until it is removed', () => {
    const f = newPasswordFixture(true, true);
    f.scan();
    f.typeNewPassword();
    for (const field of [f.currentPassword, f.p, f.confirmation]) field.attributes.type = 'text';
    f.emit('click', f.button);
    assertCandidate(f.scan());
    assert.equal(f.scan(true, true, true).state, 'login');
    f.form.remove();
    assert.equal(f.scan(true, true, true).state, 'gone');
});
test('new-password capture rejects a mismatched revealed confirmation', () => {
    const f = newPasswordFixture();
    f.confirmation.attributes.type = 'text';
    f.scan();
    f.typeNewPassword();
    f.type(f.confirmation, 'different');
    f.emit('click', f.button);
    assert.equal(f.scan().candidate, null);
});
test('new-password capture never treats a revealed current password as account identity', () => {
    const f = newPasswordFixture(true, true);
    f.u.remove();
    f.currentPassword.attributes.type = 'text';
    f.currentPassword.attributes.name = 'account_password';
    f.scan();
    f.type(f.currentPassword, 'old-fixture-password');
    f.type(f.p, password);
    f.type(f.confirmation, password);
    f.emit('click', f.button);
    assertUnresolvedCandidate(f.scan());
});
test('password metadata cannot turn an unmarked revealed current password into an account identity', () => {
    const f = newPasswordFixture(true, true);
    f.u.remove();
    Object.assign(f.currentPassword.attributes, {
        type: 'text', autocomplete: '', name: 'current_account_password'
    });
    f.scan();
    f.type(f.currentPassword, 'old-fixture-password');
    f.type(f.p, password);
    f.type(f.confirmation, password);
    f.emit('click', f.button);
    assert.equal(f.scan().candidate, null);
});
test('an explicitly marked revealed current password supports ordinary capture and fill', () => {
    for (const operation of ['capture', 'fill']) {
        const f = fixture();
        f.p.attributes.type = 'text';
        const target = f.scan();
        assert.equal(target.login?.kind, 'password');
        if (operation === 'fill') {
            assert.equal(f.fill(target).ok, true);
            assert.equal(f.p.value, password);
        } else {
            f.enter();
            f.emit('click', f.button);
            assertCandidate(f.scan());
        }
        assert.equal(f.scan(true, true, true).state, 'login');
    }
});
test('password-like text metadata alone never authorizes password capture or fill', () => {
    const f = fixture();
    Object.assign(f.p.attributes, { type: 'text', autocomplete: '', name: 'account_password' });
    const target = f.scan();
    assert.notEqual(target.login?.kind, 'password');
    f.enter();
    f.emit('click', f.button);
    assert.equal(f.scan().candidate, null);
    if (target.login) {
        f.p.value = '';
        f.fill(target);
        assert.equal(f.p.value, '');
    }
});
test('new-password capture rejects an extra revealed current-password field', () => {
    const f = newPasswordFixture(true, true);
    new f.p.constructor({ type: 'text', autocomplete: 'current-password' }, f.form);
    f.scan();
    f.typeNewPassword();
    f.emit('click', f.button);
    assert.equal(f.scan().candidate, null);
});
test('new-password capture defers absent or ambiguous identity to native confirmation', () => {
    for (const invalid of ['missing', 'empty', 'hidden', 'ambiguous', 'weak']) {
        const f = newPasswordFixture();
        if (invalid === 'missing') f.u.remove();
        if (invalid === 'hidden') f.u.attributes.type = 'hidden';
        if (invalid === 'ambiguous')
            new f.u.constructor({ autocomplete: 'username' }, f.form).value = 'another@example.invalid';
        if (invalid === 'weak') f.u.attributes = { name: 'full_name' };
        f.scan();
        if (invalid !== 'missing' && invalid !== 'empty') f.type(f.u, username);
        f.type(f.p, password);
        f.type(f.confirmation, password);
        f.emit('click', f.button);
        assertUnresolvedCandidate(f.scan());
    }
});
test('new-password capture rejects extra password fields and OTP challenges', () => {
    for (const metadata of [
        { type: 'password', autocomplete: 'new-password' },
        { type: 'password' },
        { type: 'password', autocomplete: 'current-password' },
        { type: 'password', autocomplete: 'current-password new-password' },
        { type: 'text', autocomplete: 'one-time-code' },
        { type: 'password', 'aria-label': 'Recovery code' }
    ]) {
        const f = newPasswordFixture(true, true);
        new f.p.constructor(metadata, f.form);
        f.scan();
        f.typeNewPassword();
        f.emit('click', f.button);
        assert.equal(f.scan().candidate, null, JSON.stringify(metadata));
    }
});
test('new-password capture preserves safe actions, submitter overrides and frame boundaries', () => {
    for (const [attrs, override, main] of [
        [{ method: 'get' }, {}, true],
        [{ method: 'post', action: 'https://foreign.test/' }, {}, true],
        [{ method: 'post', target: '_blank' }, {}, true],
        [{ method: 'post', target: '_top' }, {}, false],
        [{ method: 'post' }, { formaction: 'https://foreign.test/' }, true],
        [{ method: 'post' }, { formmethod: 'get' }, true],
        [{ method: 'post' }, { formtarget: '_blank' }, true]
    ]) {
        const f = newPasswordFixture(true, false, attrs);
        Object.assign(f.button.attributes, override);
        if (!main) f.window.top = {};
        f.scan();
        f.typeNewPassword();
        f.emit('click', f.button, { defaultPrevented: true });
        f.emit('submit', f.form, { submitter: f.button, defaultPrevented: true });
        f.flush();
        assert.equal(f.scan().candidate, null);
    }
});
test('new-password capture does not borrow identity or fields from another form', () => {
    const f = newPasswordFixture();
    const other = new f.form.constructor({ method: 'post' }, f.body);
    f.form.children = f.form.children.filter((field) => field !== f.u);
    f.u.parentElement = other;
    other.children.push(f.u);
    f.scan();
    f.typeNewPassword();
    f.emit('click', f.button);
    assertUnresolvedCandidate(f.scan());
});
test('new-password capture supports explicit semantic JS forms but rejects unscoped fields', () => {
    for (const scoped of [true, false]) {
        const f = newPasswordFixture();
        const group = scoped ? new f.Element('div', { role: 'form' }, f.body) : f.body;
        for (const field of f.form.children) {
            field.parentElement = group;
            group.children.push(field);
        }
        f.form.children = [];
        f.form.remove();
        f.button.attributes.type = 'button';
        f.scan();
        f.typeNewPassword();
        f.emit('click', f.button);
        const result = f.scan();
        if (scoped) assertCandidate(result);
        else assert.equal(result.candidate, null);
    }
});
test('new-password capture requires cancellation for an implicit default GET form', () => {
    for (const cancelled of [true, false]) {
        const f = newPasswordFixture(true, false, {});
        f.scan();
        f.typeNewPassword();
        f.emit('click', f.button, { defaultPrevented: cancelled });
        assert.equal(f.scan().candidate, null);
        f.flush();
        const result = f.scan();
        if (cancelled) assertCandidate(result);
        else assert.equal(result.candidate, null);
    }
});
test('new-password capture rejects cancellation controls and allows trusted Enter', () => {
    for (const [text, type] of [
        ['Cancel', 'submit'],
        ['Back', 'button'],
        ['Forgot password', 'submit'],
        ['Reset', 'reset']
    ]) {
        const f = newPasswordFixture();
        f.button.textContent = text;
        f.button.attributes.type = type;
        f.scan();
        f.typeNewPassword();
        f.emit('click', f.button);
        assert.equal(f.scan().candidate, null, text);
    }
    const f = newPasswordFixture();
    f.scan();
    f.typeNewPassword();
    f.emit('keydown', f.confirmation, { key: 'Enter' });
    assertCandidate(f.scan());
});
test('masked authentication codes never become credential targets or saved passwords', () => {
    for (const metadata of [
        { name: 'app_totp' },
        { id: 'login_otp' },
        { name: 'challenge_2fa' },
        { 'aria-label': 'Security code' },
        { 'aria-label': 'One-time code' },
        { 'aria-label': 'One-time password' },
        { 'aria-label': 'One-time passcode' },
        { placeholder: 'Verification code' },
        { 'aria-label': 'Authentication code' },
        { 'aria-label': 'Recovery code' },
        { 'aria-label': 'Backup code' },
        { autocomplete: 'current-password one-time-code' }
    ]) {
        const f = fixture();
        Object.assign(f.p.attributes, { autocomplete: '' }, metadata);
        const message = JSON.stringify(metadata);
        assert.equal(f.scan().login, null, message);
        f.enter();
        f.emit('click', f.button);
        const result = f.scan();
        assert.equal(result.candidate, null, message);
        assert.equal(result.usernameStep, null, message);
    }
});
test('a code challenge in the login scope blocks password capture and fill', () => {
    for (const label of ['Security code', 'One-time code', 'Recovery code']) {
        const f = fixture({ method: 'post' }, { autocomplete: 'username' }, [
            { type: 'text', 'aria-label': label }
        ]);
        assert.equal(f.scan().login, null, label);
        f.enter();
        f.emit('click', f.button);
        assert.equal(f.scan().candidate, null, label);
    }
});
test('a field reclassified as an authentication code rejects an earlier fill request', () => {
    for (const automatic of [true, false]) {
        const f = fixture();
        const before = f.scan();
        assert.ok(before.login);
        f.p.attributes.autocomplete = '';
        f.p.attributes['aria-label'] = 'Security code';
        assert.equal(f.fill(before, { automatic }).ok, false);
        assert.equal(f.p.value, '');
    }
});
test('username events cannot change a password into a masked code before filling', () => {
    for (const automatic of [true, false]) {
        const f = fixture();
        f.p.attributes.autocomplete = '';
        const before = f.scan();
        assert.ok(before.login);
        f.u.dispatchEvent = () => {
            f.p.attributes['aria-label'] = 'Recovery code';
        };
        assert.equal(f.fill(before, { automatic }).ok, false);
        assert.equal(f.p.value, '');
    }
});
test('authentication-code monitoring uses the same metadata and ignores hidden challenges', () => {
    for (const metadata of [
        { type: 'text', 'aria-label': 'One-time code' },
        { type: 'tel', 'aria-label': 'Recovery code' },
        { type: 'number', placeholder: 'Backup code' },
        { type: 'text', name: 'app_totp' },
        { type: 'text', autocomplete: 'section-auth one-time-code' }
    ]) {
        const f = fixture({ method: 'post' }, { autocomplete: 'username' }, [metadata]);
        f.u.remove();
        f.p.remove();
        assert.equal(f.scan(false, false, true).state, 'login', JSON.stringify(metadata));
        f.others[0].attributes.hidden = '';
        assert.equal(f.scan(false, false, true).state, 'gone', JSON.stringify(metadata));
    }
});
test('ordinary passwords and unrelated code metadata remain eligible', () => {
    for (const metadata of [
        { autocomplete: '', name: 'passcode', 'aria-label': 'Password' },
        { autocomplete: '', name: 'password_code', 'aria-label': 'Password' },
        { autocomplete: 'current-password', 'aria-label': 'Password' },
        {
            autocomplete: 'section-login current-password',
            'aria-label': 'Password (two-factor authentication enabled)'
        }
    ]) {
        const f = fixture();
        Object.assign(f.p.attributes, metadata);
        const target = f.scan();
        assert.ok(target.login, JSON.stringify(metadata));
        assert.equal(f.fill(target).ok, true, JSON.stringify(metadata));
        assert.equal(f.p.value, password);
        f.enter();
        f.emit('click', f.button);
        assertCandidate(f.scan());
    }
});
test('non-authentication code inputs do not hold login completion', () => {
    for (const metadata of [
        { type: 'text', name: 'discount_code', 'aria-label': 'Discount code' },
        { type: 'text', name: 'postal_code', 'aria-label': 'Postal code' },
        { type: 'text', name: 'code', 'aria-label': 'Code' },
        { type: 'text', name: 'account_code', 'aria-label': 'Account code' }
    ]) {
        const f = fixture({ method: 'post' }, { autocomplete: 'username' }, [metadata]);
        f.u.remove();
        f.p.remove();
        assert.equal(f.scan(false, false, true).state, 'gone', JSON.stringify(metadata));
    }
});
test('synthetic input and click cannot produce candidate', () => {
    const f = fixture();
    f.scan();
    f.u.value = username;
    f.p.value = password;
    f.emit('input', f.p, { isTrusted: false });
    f.emit('click', f.button, { isTrusted: false });
    assert.equal(f.scan().candidate, null);
});
test('wrong origin, stale token and existing password fail closed', () => {
    const f = fixture();
    const r = f.scan();
    assert.equal(f.scan(true, true, false, 'https://foreign.test'), null);
    assert.equal(f.fill(r, { token: 'old' }).ok, false);
    assert.equal(f.fill(r, { origin: 'https://foreign.test' }).ok, false);
    f.p.value = 'typed';
    assert.equal(f.fill(r).ok, false);
    assert.equal(f.p.value, 'typed');
});
test('cookie notice outside submitted form is ignored, unknown alert is not', () => {
    const f = fixture();
    f.scan();
    f.enter();
    f.emit('click', f.button);
    f.form.remove();
    const alert = new f.Element('div', { role: 'alert' }, f.body);
    alert.textContent = 'We use cookies';
    assert.equal(f.scan().state, 'gone');
    alert.textContent = 'Unexpected error';
    assert.equal(f.scan(true, true, true).state, 'error');
});
test('capture-disabled context retains no candidate', () => {
    const f = fixture();
    f.scan(false);
    f.enter();
    f.emit('click', f.button);
    assert.equal(f.scan(false).candidate, null);
});
test('capture waits for DOM readiness, not for all page resources to finish', () => {
    const f = fixture();
    f.document.readyState = 'loading';
    assert.equal(f.scan(), null);
    f.document.readyState = 'interactive';
    assert.ok(f.scan());
    f.enter();
    f.emit('click', f.button);
    assertCandidate(f.scan());
});
test('capture reads a rendered readonly username from the submitted form', () => {
    const f = fixture();
    f.u.readOnly = true;
    f.u.value = username;
    f.scan(true, false);
    f.type(f.p, password);
    f.emit('click', f.button);
    assertCandidate(f.scan(true, false));
});
test('capture retains a rendered username when it scrolls out of the viewport', () => {
    const f = fixture();
    f.scan(true, false);
    f.enter();
    f.u.getBoundingClientRect = () => ({
        left: 20,
        right: 180,
        top: -40,
        bottom: -20,
        width: 160,
        height: 20
    });
    f.emit('click', f.button);
    assertCandidate(f.scan(true, false));
});
test('readonly and offscreen username-only inputs remain ineligible for autofill', () => {
    for (const readonly of [true, false]) {
        const f = fixture();
        f.p.remove();
        f.scan();
        f.type(f.u, username);
        if (readonly) f.u.readOnly = true;
        else
            f.u.getBoundingClientRect = () => ({
                left: 20,
                right: 180,
                top: -40,
                bottom: -20,
                width: 160,
                height: 20
            });
        assert.equal(f.scan().login, null);
    }
});
test('capture ignores hidden and disabled usernames', () => {
    for (const hide of [
        (f) => {
            f.u.attributes.type = 'hidden';
        },
        (f) => {
            f.u.attributes.hidden = '';
        },
        (f) => {
            f.u.attributes['aria-hidden'] = 'true';
        },
        (f) => {
            f.u.disabled = true;
        }
    ]) {
        const f = fixture();
        hide(f);
        f.u.value = username;
        f.scan(true, false);
        f.type(f.p, password);
        f.emit('click', f.button);
        assertUnresolvedCandidate(f.scan(true, false));
    }
});
test('capture requires native identity confirmation for ambiguous readonly usernames', () => {
    const f = fixture({ method: 'post' }, { id: 'u', autocomplete: 'username' }, [
        { id: 'other', autocomplete: 'username' }
    ]);
    f.u.readOnly = true;
    f.u.value = username;
    f.others[0].value = 'another@example.invalid';
    f.scan(true, false);
    f.type(f.p, password);
    f.emit('click', f.button);
    assertUnresolvedCandidate(f.scan(true, false));
});
test('capture does not borrow a readonly username from an unscoped document', () => {
    const f = fixture();
    f.form.children = [];
    f.body.children = [f.u, f.p, f.button];
    for (const e of f.body.children) e.parentElement = f.body;
    f.u.readOnly = true;
    f.u.value = username;
    f.scan(true, false);
    f.type(f.p, password);
    f.emit('click', f.button);
    assert.equal(f.scan(true, false).candidate, null);
});
test('capture-disabled context cannot save a rendered readonly username', () => {
    const f = fixture();
    f.u.readOnly = true;
    f.u.value = username;
    f.scan(false);
    f.type(f.p, password);
    f.emit('click', f.button);
    assert.equal(f.scan(false).candidate, null);
});
test('lease timer suspends capture until the same native scope rearms it', () => {
    const f = fixture();
    f.scan();
    f.enter();
    f.advance(3600);
    f.emit('click', f.button);
    assert.equal(f.scan().candidate, null);
    f.emit('click', f.button);
    assertCandidate(f.scan());
});
test('scan resumes prior typing after lease expiry before its timer runs', () => {
    const f = fixture();
    f.scan();
    f.enter();
    f.advance(3510);
    f.scan();
    f.emit('click', f.button);
    assertCandidate(f.scan());
});
test('expired lease rejects an earlier autofill request without reauthorization', () => {
    const f = fixture();
    const result = f.scan();
    f.advance(3600);
    assert.equal(f.fill(result).ok, false);
    assert.equal(f.u.value, '');
    assert.equal(f.p.value, '');
});
test('input received while the lease is expired cannot become trusted after rearming', () => {
    const f = fixture();
    f.scan();
    f.advance(3600);
    f.enter();
    f.scan();
    f.emit('click', f.button);
    assert.equal(f.scan().candidate, null);
});
test('new scope token and explicit disarm discard earlier trusted typing', () => {
    for (const disarm of [false, true]) {
        const f = fixture();
        f.scan();
        f.enter();
        f.advance(3600);
        if (disarm) f.agent.disarm();
        const token = disarm ? 'test-token' : 'another-native-scope';
        f.scan(true, true, false, origin, token);
        f.emit('click', f.button);
        assert.equal(f.scan(true, true, false, origin, token).candidate, null);
        f.type(f.p, password);
        f.emit('click', f.button);
        assertCandidate(f.scan(true, true, false, origin, token));
    }
});
test('lease expiry wipes a deferred SPA snapshot before the same scope resumes', () => {
    const f = fixture({});
    f.scan();
    f.enter();
    f.emit('click', f.button);
    f.emit('submit', f.form, { submitter: f.button, defaultPrevented: true });
    f.advance(3600, false);
    f.scan();
    f.flush();
    assert.equal(f.scan().candidate, null);
});
test('lease expiry wipes a pending credential but retains monitoring metadata', () => {
    const f = fixture();
    f.scan();
    f.enter();
    f.emit('click', f.button);
    f.advance(3600);
    const result = f.scan();
    assert.equal(result.candidate, null);
    assert.equal(result.state, 'login');
});
test('lease expiry wipes a copied username step', () => {
    for (const expired of [false, true]) {
        const f = fixture();
        f.p.remove();
        f.scan();
        f.type(f.u, username);
        f.emit('click', f.button);
        if (expired) {
            f.advance(3600);
            f.scan();
        }
        f.u.remove();
        f.p.isConnected = true;
        f.type(f.p, password);
        f.emit('click', f.button);
        const result = f.scan();
        if (expired) assertUnresolvedCandidate(result);
        else assertCandidate(result);
    }
});

function submittedUsername() {
    const f = fixture();
    f.p.remove();
    f.scan(true, false);
    f.type(f.u, username);
    f.emit('click', f.button);
    const result = f.scan(true, false);
    assert.equal(result.candidate, null);
    assert.equal(result.usernameStep?.username, username);
    assert.equal(result.usernameStep?.documentId, result.documentId);
    assert.equal(result.usernameStep?.origin, origin);
    assert.equal(f.scan(true, false).usernameStep, null, 'export is consumed once');
    return result.usernameStep;
}
function stageHint(stage, documentId) {
    return {
        token: 'test-token',
        origin,
        documentId,
        sourceDocumentId: stage.documentId,
        username: stage.username,
        submitted: stage.submitted,
        expires: stage.submitted + 120000
    };
}
test('trusted username submission exports identity without a password candidate', () => {
    submittedUsername();
});
test('a verified new main document captures a password using the native username handoff', () => {
    const stage = submittedUsername(),
        f = fixture();
    f.u.remove();
    const documentId = f.scan(true, false).documentId;
    f.scan(true, false, false, origin, 'test-token', stageHint(stage, documentId));
    f.type(f.p, password);
    f.emit('click', f.button);
    assertCandidate(f.scan(true, false));
});
test('username handoff rejects wrong scope, origin, document, expiry and disabled capture', () => {
    const stage = { documentId: 'previous-document', username, submitted: Date.now() - 100 };
    for (const change of [
        (h) => {
            h.token = 'foreign';
        },
        (h) => {
            h.origin = 'https://foreign.test';
        },
        (h) => {
            h.documentId = 'unverified';
        },
        (h) => {
            h.sourceDocumentId = h.documentId;
        },
        (h, f) => {
            h.expires = f.now() - 1;
        },
        (h, f) => {
            h.expires = f.now();
        },
        (h) => {
            h.expires = h.submitted + 120001;
        },
        (h, f) => {
            h.submitted = f.now() + 10000;
        }
    ]) {
        const f = fixture();
        f.u.remove();
        const documentId = f.scan(true, false).documentId;
        const hint = stageHint(stage, documentId);
        change(hint, f);
        f.scan(true, false, false, origin, 'test-token', hint);
        f.type(f.p, password);
        f.emit('click', f.button);
        assertUnresolvedCandidate(f.scan(true, false));
    }
    const f = fixture();
    f.u.remove();
    const documentId = f.scan(false).documentId;
    f.scan(false, true, false, origin, 'test-token', stageHint(stage, documentId));
    f.scan(true, false);
    f.type(f.p, password);
    f.emit('click', f.button);
    assertUnresolvedCandidate(f.scan(true, false));
});
test('username handoff is neither exported from nor imported into a subframe', () => {
    const source = fixture();
    source.window.top = {};
    source.p.remove();
    source.scan(true, false);
    source.type(source.u, username);
    source.emit('click', source.button);
    assert.equal(source.scan(true, false).usernameStep, null);
    const f = fixture();
    f.window.top = {};
    f.u.remove();
    const documentId = f.scan(true, false).documentId;
    const hint = stageHint(
        { documentId: 'main-document', username, submitted: Date.now() - 100 },
        documentId
    );
    f.scan(true, false, false, origin, 'test-token', hint);
    f.type(f.p, password);
    f.emit('click', f.button);
    assertUnresolvedCandidate(f.scan(true, false));
});
test('scripted username input cannot create a native handoff', () => {
    const f = fixture();
    f.p.remove();
    f.scan(true, false);
    f.u.value = username;
    f.emit('input', f.u, { isTrusted: false });
    f.emit('click', f.button);
    assert.equal(f.scan(true, false).usernameStep, null);
});
test('an imported username never overrides ambiguous live username fields', () => {
    const f = fixture({ method: 'post' }, { id: 'u', autocomplete: 'username' }, [
        { id: 'other', autocomplete: 'username' }
    ]);
    const documentId = f.scan(true, false).documentId;
    f.scan(
        true,
        false,
        false,
        origin,
        'test-token',
        stageHint({ documentId: 'previous', username, submitted: Date.now() - 100 }, documentId)
    );
    f.type(f.p, password);
    f.emit('click', f.button);
    assertUnresolvedCandidate(f.scan(true, false));
});
test('an imported username expires with the lease and needs fresh native authorization', () => {
    const f = fixture();
    f.u.remove();
    const documentId = f.scan(true, false).documentId;
    const hint = stageHint(
        { documentId: 'previous', username, submitted: Date.now() - 100 },
        documentId
    );
    f.scan(true, false, false, origin, 'test-token', hint);
    f.advance(3600);
    f.scan(true, false);
    f.type(f.p, password);
    f.emit('click', f.button);
    assertUnresolvedCandidate(f.scan(true, false));
    f.advance(501);
    f.scan(true, false, false, origin, 'test-token', hint);
    f.emit('click', f.button);
    assertCandidate(f.scan(true, false));
});
test('model-only username evidence supports the same username-first capture and fill target', () => {
    const f = fixture({ method: 'post' }, { id: 'field', type: 'text', class: 'login username' });
    f.p.remove();
    f.scan();
    f.type(f.u, username);
    assert.equal(f.scan().login?.kind, 'username');
    f.emit('click', f.button);
    assert.equal(f.scan().usernameStep?.username, username);
});
test('the model resolves weak field metadata for capture and fill through the same target', () => {
    const make = () =>
        fixture({ method: 'post' }, { id: 'field', type: 'text', class: 'login username' }, [
            { id: 'other', type: 'text' }
        ]);
    const filling = make(),
        target = filling.scan();
    assert.ok(target.login);
    assert.equal(filling.fill(target).ok, true);
    assert.equal(filling.u.value, username);
    assert.equal(filling.others[0].value, '');
    const capturing = make();
    capturing.scan();
    capturing.enter();
    capturing.emit('click', capturing.button);
    assertCandidate(capturing.scan());
});
test('confident model evidence precedes weaker semantic heuristics', () => {
    const f = fixture({ method: 'post' }, { id: 'field', type: 'text', class: 'login username' }, [
        { id: 'email', type: 'text' }
    ]);
    const target = f.scan();
    assert.ok(target.login);
    assert.equal(f.fill(target).ok, true);
    assert.equal(f.u.value, username);
    assert.equal(f.others[0].value, '');
});
test('explicit autocomplete username remains authoritative over model scores', () => {
    const f = fixture({ method: 'post' }, { id: 'u', autocomplete: 'username' }, [
        { id: 'other', class: 'login username signin signon' }
    ]);
    const target = f.scan();
    assert.ok(target.login);
    assert.equal(f.fill(target).ok, true);
    assert.equal(f.u.value, username);
    assert.equal(f.others[0].value, '');
});
test('a readonly remembered identity must match before any password is filled', () => {
    for (const remembered of [username, 'different@example.invalid']) {
        const f = fixture();
        f.u.readOnly = true;
        f.u.value = remembered;
        const target = f.scan();
        assert.ok(target.login);
        const result = f.fill(target);
        assert.equal(result.ok, remembered === username);
        assert.equal(f.u.value, remembered);
        assert.equal(f.p.value, remembered === username ? password : '');
    }
});
test('an offscreen remembered identity must match before any password is filled', () => {
    const f = fixture();
    f.u.value = 'different@example.invalid';
    f.u.getBoundingClientRect = () => ({
        left: 20,
        right: 180,
        top: -40,
        bottom: -20,
        width: 160,
        height: 20
    });
    const target = f.scan();
    assert.ok(target.login);
    assert.equal(f.fill(target).ok, false);
    assert.equal(f.p.value, '');
});
test('explicit native account choice may fill a username-only target without prior DOM interaction', () => {
    const f = fixture();
    f.p.remove();
    assert.equal(f.scan(false, true).login, null);
    const target = f.scan(false, true, false, origin, 'test-token', null, true);
    assert.equal(target.login?.kind, 'username');
    assert.equal(f.fill(target, { automatic: false }).ok, true);
    assert.equal(f.u.value, username);
    assert.equal(f.scan(false, true).candidate, null);
});
test('a manual fill lease cannot authorize an automatic username fill', () => {
    const f = fixture();
    f.p.remove();
    const target = f.scan(false, true, false, origin, 'test-token', null, true);
    assert.ok(target.login);
    assert.equal(f.fill(target, { automatic: true }).ok, false);
    assert.equal(f.u.value, '');
});
test('username events cannot move or replace a password into another semantic form', () => {
    for (const replace of [false, true]) {
        const f = fixture();
        const first = new f.Element('div', { role: 'form', id: 'first' }, f.body);
        const second = new f.Element('div', { role: 'form', id: 'second' }, f.body);
        f.form.children = [];
        for (const field of [f.u, f.p, f.button]) {
            field.parentElement = first;
            first.children.push(field);
        }
        f.document.activeElement = f.u;
        const target = f.scan();
        assert.ok(target.login);
        let destination = f.p,
            changed = false;
        f.u.dispatchEvent = () => {
            if (changed) return;
            changed = true;
            first.children = first.children.filter((field) => field !== f.p);
            if (replace) {
                f.p.remove();
                destination = new f.p.constructor({ ...f.p.attributes }, second);
            } else {
                f.p.parentElement = second;
                second.children.push(f.p);
            }
        };
        assert.equal(f.fill(target, { automatic: false }).ok, false);
        assert.equal(destination.value, '');
    }
});
test('a disconnected semantic form rejects a replacement password elsewhere', () => {
    const f = fixture();
    const group = new f.Element('div', { role: 'form' }, f.body);
    f.form.children = [];
    for (const field of [f.u, f.p, f.button]) {
        field.parentElement = group;
        group.children.push(field);
    }
    f.document.activeElement = f.u;
    const target = f.scan();
    assert.ok(target.login);
    let destination = null;
    f.u.dispatchEvent = () => {
        if (destination) return;
        group.children = group.children.filter((field) => field !== f.u);
        f.u.parentElement = f.body;
        f.body.children.push(f.u);
        group.remove();
        destination = new f.p.constructor({ ...f.p.attributes }, f.body);
    };
    assert.equal(f.fill(target, { automatic: false }).ok, false);
    assert.equal(destination.value, '');
});
test('a password replacement in the same live semantic form still fills', () => {
    const f = fixture();
    const group = new f.Element('div', { role: 'form' }, f.body);
    f.form.children = [];
    for (const field of [f.u, f.p, f.button]) {
        field.parentElement = group;
        group.children.push(field);
    }
    f.document.activeElement = f.u;
    const target = f.scan();
    assert.ok(target.login);
    let destination = null;
    f.u.dispatchEvent = () => {
        if (destination) return;
        f.p.remove();
        destination = new f.p.constructor({ ...f.p.attributes }, group);
    };
    assert.equal(f.fill(target, { automatic: false }).ok, true);
    assert.equal(destination.value, password);
});

test('unrelated notification on a new document is not a login failure', () => {
    const f = fixture();
    f.form.remove();
    const alert = new f.Element('div', { role: 'alert' }, f.body);
    alert.textContent = 'Your dashboard is ready';
    assert.equal(f.scan(true, true, true).state, 'gone');
    alert.textContent = 'Incorrect username or password';
    assert.equal(f.scan(true, true, true).state, 'error');
});
test('OTP challenge without autocomplete keeps login pending', () => {
    const f = fixture({ method: 'post' }, { id: 'u', autocomplete: 'username' }, [
        { id: 'app_totp', type: 'text' }
    ]);
    f.p.remove();
    f.u.remove();
    assert.equal(f.scan(true, true, true).state, 'login');
});
test('hidden password or OTP does not block a completed document', () => {
    const f = fixture({ method: 'post' }, { id: 'u', autocomplete: 'username' }, [
        { id: 'app_totp', type: 'text' }
    ]);
    f.p.attributes['aria-hidden'] = 'true';
    f.others[0].attributes.hidden = '';
    assert.equal(f.scan(true, true, true).state, 'gone');
});
test('trusted link pointer, click and Enter cancel a pending login using metadata only', () => {
    for (const [event, options] of [['pointerdown', {}], ['click', {}], ['keydown', { key: 'Enter' }]]) {
        const f = fixture({ method: 'post' }, undefined, [], true);
        const initial = f.scan();
        f.connectBridge();
        f.enter();
        f.emit('click', f.button);
        assert.equal(f.bridgeCalls.length, 1);
        const link = new f.Element('a', { href: 'https://leave.fixture.test/' }, f.body);
        const child = new f.Element('span', {}, link);
        f.emit(event, child, options);
        assert.deepEqual(f.navigationBridgeCalls, [[
            'test-token', initial.documentId, origin, f.now()
        ]]);
        const result = f.scan();
        assert.equal(result.candidate, null);
        assert.equal(result.usernameStep, null);
        assert.deepEqual(result.navigationIntent, {
            documentId: initial.documentId, origin, submitted: f.now()
        });
        const metadata = JSON.stringify(f.navigationBridgeCalls);
        assert.ok(!metadata.includes(username) && !metadata.includes(password));
    }
});
test('ordinary pointer gestures before submission do not enumerate form fields', () => {
    const f = fixture();
    f.scan();
    f.enter();
    const control = new f.Element('button', { type: 'button' }, f.body);
    control.textContent = 'Show options';
    const before = f.domQueries();
    f.emit('pointerdown', control);
    assert.equal(f.domQueries() - before, 0);
});
test('a trusted login click recognizes its form once within that event', () => {
    const f = fixture();
    f.scan();
    f.enter();
    let enumerations = 0;
    const elements = Object.getOwnPropertyDescriptor(Object.getPrototypeOf(f.form), 'elements').get;
    Object.defineProperty(f.form, 'elements', { get() {
        ++enumerations;
        return elements.call(this);
    } });
    f.emit('click', f.button);
    assert.equal(enumerations, 2, 'One recognition validates the scope and password owner');
    assertCandidate(f.scan());
});
test('transport-only polling renews the existing capture lease without DOM queries', () => {
    const f = fixture();
    const first = f.scan();
    f.enter();
    for (let tick = 0; tick < 6; ++tick) {
        f.advance(800);
        const before = f.domQueries();
        const result = f.scan(true, true, true, origin, 'test-token', null, false, true);
        assert.equal(result.documentId, first.documentId);
        assert.equal(result.login, null);
        assert.equal(f.domQueries() - before, 0);
        assert.equal(result.state, 'unknown');
    }
    f.emit('click', f.button);
    assertCandidate(f.scan(true, true, true, origin, 'test-token', null, false, true));
    assert.equal(f.scan(true, true, true, origin, 'test-token', null, false, true).candidate, null);
    f.form.remove();
    assert.equal(f.scan(true, false, true).state, 'gone', 'Full completion evidence resumes when requested');
});
test('transport-only polling preserves bridge capture and trusted cancellation without granting stale fill', () => {
    const f = fixture({ method: 'post' }, undefined, [], true);
    const fillTarget = f.scan();
    f.connectBridge();
    f.scan(true, true, true, origin, 'test-token', null, false, true);
    assert.equal(f.fill(fillTarget).ok, false, 'A previous fill target is retired while the offer waits');
    f.enter();
    f.emit('click', f.button);
    assert.equal(f.bridgeCalls.length, 1);
    assertCandidate(f.scan(true, true, true, origin, 'test-token', null, false, true));
    const link = new f.Element('a', { href: 'https://leave.fixture.test/' }, f.body);
    const before = f.domQueries();
    f.emit('pointerdown', link);
    assert.equal(f.domQueries() - before, 0, 'An explicit outgoing link needs no form recognition');
    assert.equal(f.navigationBridgeCalls.length, 1);
    assert.ok(f.scan(true, true, true, origin, 'test-token', null, false, true).navigationIntent);
});
test('transport-only requests cannot renew hidden or wrong-origin capture', () => {
    for (const hidden of [false, true]) {
        const f = fixture();
        f.scan();
        f.enter();
        if (hidden) f.document.visibilityState = 'hidden';
        const result = f.scan(true, true, true, hidden ? origin : 'https://other.test', 'test-token', null, false, true);
        assert.equal(result, null);
        f.advance(4000);
        f.emit('click', f.button);
        f.document.visibilityState = 'visible';
        assert.equal(f.scan(true, true, true, origin, 'test-token', null, false, true).candidate, null);
    }
});
test('synthetic links, inactive scopes and a different frame cannot cancel a login through native IPC', () => {
    for (const mode of ['untrusted', 'other-key', 'composing', 'repeated', 'inactive', 'child', 'capture-disabled']) {
        const f = fixture({ method: 'post' }, undefined, [], true);
        f.scan();
        f.connectBridge();
        f.enter();
        f.emit('click', f.button);
        const link = new f.Element('a', { href: 'https://leave.fixture.test/' }, f.body);
        if (mode === 'inactive') f.agent.disarm();
        if (mode === 'child') f.window.top = {};
        if (mode === 'capture-disabled') f.scan(false);
        const options = { key: mode === 'other-key' ? 'Escape' : 'Enter' };
        if (mode === 'untrusted') options.isTrusted = false;
        if (mode === 'composing') options.isComposing = true;
        if (mode === 'repeated') options.repeat = true;
        f.emit('keydown', link, options);
        assert.deepEqual(f.navigationBridgeCalls, [], mode);
    }
});
test('a later trusted Cancel button or semantic link revokes the submitted attempt', () => {
    for (const [tag, attrs] of [['button', { type: 'button' }], ['span', { role: 'link' }], ['span', { role: 'button' }]]) {
        const f = fixture({ method: 'post' }, undefined, [], true);
        f.scan();
        f.connectBridge();
        f.enter();
        f.emit('click', f.button);
        const control = new f.Element(tag, attrs, f.body);
        control.textContent = 'Cancel';
        f.emit('pointerdown', control);
        assert.equal(f.navigationBridgeCalls.length, 1);
        assert.equal(f.scan().candidate, null);
    }
});
test('semantic Next buttons and same-document anchor buttons remain valid trusted login actions', () => {
    for (const [tag, attrs] of [['button', { type: 'button' }], ['a', { role: 'button', href: '#' }]]) {
        const f = fixture({ method: 'post' }, undefined, [], true);
        f.scan();
        f.connectBridge();
        f.enter();
        const control = new f.Element(tag, attrs, f.form);
        control.textContent = 'Next';
        f.emit('pointerdown', control);
        f.emit('click', control);
        assert.deepEqual(f.navigationBridgeCalls, []);
        assertCandidate(f.scan());
        f.advance(600);
        f.emit('click', control);
        assert.deepEqual(f.navigationBridgeCalls, [], 'Retrying a real login does not cancel it');
        assertCandidate(f.scan());
    }
});
test('Continue as guest cannot masquerade as login continuation inside or outside the form', () => {
    for (const inside of [true, false]) {
        const f = fixture({ method: 'post' }, undefined, [], true);
        f.scan();
        f.connectBridge();
        f.enter();
        f.emit('click', f.button);
        const control = new f.Element('button', { type: 'button' }, inside ? f.form : f.body);
        control.textContent = 'Continue as guest';
        f.emit('click', control);
        assert.equal(f.navigationBridgeCalls.length, 1);
        assert.equal(f.scan().candidate, null);
    }
});
test('a scoped OTP Next button preserves the prior password without capturing the code', () => {
    const f = fixture({ method: 'post' }, undefined, [{ autocomplete: 'one-time-code', hidden: '' }], true);
    f.scan();
    f.connectBridge();
    f.enter();
    f.emit('click', f.button);
    assertCandidate(f.scan());
    f.u.remove();
    f.p.remove();
    delete f.others[0].attributes.hidden;
    f.type(f.others[0], '123456');
    f.button.textContent = 'Next';
    f.emit('click', f.button);
    assert.deepEqual(f.navigationBridgeCalls, []);
    assert.equal(f.bridgeCalls.length, 1, 'The code never becomes another password');
    const result = f.scan(true, true, true);
    assert.equal(result.candidate, null);
    assert.equal(result.state, 'login', 'The challenge still blocks save eligibility');
});
test('late channel initialization sends the cancellation rather than an abandoned candidate', () => {
    const f = fixture({ method: 'post' }, undefined, [], true);
    const initial = f.scan();
    f.enter();
    f.emit('click', f.button);
    const link = new f.Element('a', { href: 'https://leave.fixture.test/' }, f.body);
    f.emit('click', link);
    f.connectBridge();
    assert.deepEqual(f.bridgeCalls, []);
    assert.deepEqual(f.navigationBridgeCalls, [[
        'test-token', initial.documentId, origin, f.now()
    ]]);
    f.advance(1);
    f.enter();
    f.emit('click', f.button);
    const result = f.scan();
    assertCandidate(result);
    assert.equal(result.navigationIntent, null, 'A later trusted login starts a new submission');
});
test('late WebChannel initialization delivers an already submitted candidate with original timestamp', () => {
    const f = fixture({ method: 'post' }, { id: 'u', autocomplete: 'username' }, [], true);
    f.scan();
    f.enter();
    f.emit('click', f.button);
    assert.equal(f.bridgeCalls.length, 0);
    f.connectBridge();
    assert.equal(f.bridgeCalls.length, 1);
    const result = f.scan();
    assertCandidate(result);
    assert.equal(f.bridgeCalls[0][0], 'test-token');
    assert.equal(f.bridgeCalls[0][1], result.documentId);
    assert.equal(f.bridgeCalls[0][2], origin);
    assert.equal(f.bridgeCalls[0][3], username);
    assert.equal(f.bridgeCalls[0][4], password);
    assert.equal(f.bridgeCalls[0][5], result.candidate.submitted);
});
test('late WebChannel initialization cannot deliver after disarm', () => {
    const f = fixture({ method: 'post' }, { id: 'u', autocomplete: 'username' }, [], true);
    f.scan();
    f.enter();
    f.emit('click', f.button);
    f.agent.disarm();
    f.connectBridge();
    assert.equal(f.bridgeCalls.length, 0);
});
test('late WebChannel initialization delivers a trusted username step with its original scope and timestamp', () => {
    const f = fixture({ method: 'post' }, { id: 'u', autocomplete: 'username' }, [], true);
    f.p.remove();
    const first = f.scan(true, false);
    f.type(f.u, username);
    f.emit('click', f.button);
    assert.equal(f.usernameBridgeCalls.length, 0);
    f.connectBridge();
    assert.equal(f.usernameBridgeCalls.length, 1);
    const result = f.scan(true, false);
    assert.deepEqual(f.usernameBridgeCalls[0], [
        'test-token',
        first.documentId,
        origin,
        username,
        result.usernameStep.submitted
    ]);
    assert.equal(result.usernameStep.username, username);
    assert.equal(result.candidate, null);
    assert.equal(f.bridgeCalls.length, 0);
});
test('late username delivery rejects disarm, changed scope/origin, disabled capture, expired lease and future timestamp', () => {
    for (const change of [
        (f) => f.agent.disarm(),
        (f) => f.scan(true, false, false, origin, 'new-token'),
        (f) => {
            f.location.origin = 'https://foreign.test';
        },
        (f) => f.scan(false, true),
        (f) => f.advance(3600, false),
        (f) => f.advance(-500, false)
    ]) {
        const f = fixture({ method: 'post' }, { id: 'u', autocomplete: 'username' }, [], true);
        f.p.remove();
        f.scan(true, false);
        f.type(f.u, username);
        f.emit('click', f.button);
        change(f);
        f.connectBridge();
        assert.equal(f.usernameBridgeCalls.length, 0);
        assert.equal(f.bridgeCalls.length, 0);
    }
});

function relayParent() {
    const f = fixture({ method: 'post' }, { autocomplete: 'username' }, [], true);
    f.scan(true, false);
    // The synthetic VM separates window from its global object. Actual Qt
    // world isolation and SOP are covered by the native fixture, not this shim.
    f.window.__orielPasswordAgent = f.agent;
    return f;
}
function relayArgs(f, overrides = {}) {
    const v = {
        token: 'test-token', documentId: 'native-verified-child', origin,
        username, password, submitted: f.now(), ...overrides
    };
    return [v.token, v.documentId, v.origin, v.username, v.password, v.submitted];
}
test('a submitted child synchronously forwards its own identity through the top relay', () => {
    const parent = relayParent(), child = fixture();
    child.advance(parent.now() - child.now(), false);
    child.window.top = parent.window;
    const documentId = child.scan(true, false).documentId;
    parent.connectBridge();
    child.enter();
    child.emit('click', child.button);
    child.emit('submit', child.form, { submitter: child.button });
    assert.deepEqual(parent.bridgeCalls, [[
        'test-token', documentId, origin, username, password, child.now()
    ]]);
    // Native polling may independently consume the same candidate; the
    // controller deduplicates it by document identity and submission time.
    assertCandidate(child.scan(true, false));
});
test('SOP-denied parent access preserves the child candidate for native polling', () => {
    const child = fixture();
    child.window.top = Object.defineProperty({}, '__orielPasswordAgent', {
        get() { throw new Error('synthetic SecurityError'); }
    });
    child.scan(true, false);
    child.enter();
    assert.doesNotThrow(() => {
        child.emit('click', child.button);
        child.emit('submit', child.form, { submitter: child.button });
    });
    assertCandidate(child.scan(true, false));
});
test('late channel setup forwards only the newest queued child candidate', () => {
    const f = relayParent(), first = relayArgs(f);
    assert.equal(f.agent.relayCandidate(...first), true);
    assert.equal(f.agent.relayCandidate(...first), false, 'duplicate must not replace the queue');
    f.advance(1);
    const latest = relayArgs(f, { documentId: 'second-native-child', password: 'later-fixture' });
    assert.equal(f.agent.relayCandidate(...latest), true);
    assert.equal(f.agent.relayCandidate(...first), false, 'older candidate must not replace the queue');
    assert.equal(f.bridgeCalls.length, 0);
    f.connectBridge();
    assert.deepEqual(f.bridgeCalls, [latest]);
    assert.equal(f.scan(true, false).candidate, null, 'relay must not become a main-document candidate');
});
test('relay rejects wrong scope, origin, document identity and malformed or stale values', () => {
    const f = relayParent();
    const ownId = f.scan(true, false).documentId;
    f.connectBridge();
    for (const invalid of [
        { token: 'other-scope' }, { origin: 'https://foreign.test' },
        { documentId: ownId }, { documentId: '' }, { documentId: 'x'.repeat(129) },
        { username: null }, { username: 'x'.repeat(513) },
        { password: '' }, { password: 'x'.repeat(8193) },
        { submitted: f.now() - 10001 }, { submitted: f.now() + 1 },
        { submitted: NaN }, { submitted: Infinity }
    ])
        assert.equal(f.agent.relayCandidate(...relayArgs(f, invalid)), false);
    assert.deepEqual(f.bridgeCalls, []);
    assert.equal(f.agent.relayCandidate(...relayArgs(f, { username: '' })), true,
        'an unresolved identity must still reach the native confirmation flow');
    assert.equal(f.bridgeCalls.length, 1);
});
test('only an armed visible top agent with capture permission can relay', () => {
    for (const change of [
        (f) => f.scan(false, true),
        (f) => f.agent.disarm(),
        (f) => f.advance(3501, false),
        (f) => { f.document.visibilityState = 'hidden'; },
        (f) => { f.window.top = {}; }
    ]) {
        const f = relayParent();
        f.connectBridge();
        change(f);
        assert.equal(f.agent.relayCandidate(...relayArgs(f)), false);
        assert.deepEqual(f.bridgeCalls, []);
    }
});
test('queued child secrets cannot survive disarm, changed scope, disabled capture or lease expiry', () => {
    for (const change of [
        (f) => { f.agent.disarm(); f.scan(true, false); },
        (f) => f.scan(true, false, false, origin, 'replacement-scope'),
        (f) => { f.scan(false, true); f.scan(true, false); },
        (f) => { f.advance(3600); f.scan(true, false); }
    ]) {
        const f = relayParent();
        assert.equal(f.agent.relayCandidate(...relayArgs(f)), true);
        change(f);
        f.connectBridge();
        assert.deepEqual(f.bridgeCalls, []);
    }
});
test('continued scans expire a stuck relay queue and a clock correction cannot revive it', () => {
    const f = relayParent();
    assert.equal(f.agent.relayCandidate(...relayArgs(f)), true);
    for (let i = 0; i < 12; ++i) {
        f.advance(900);
        f.scan(true, false);
    }
    // Renewed capture leases must not retain an old secret indefinitely.
    // Move wall time back into its original delivery window: age checking at
    // channel setup alone would revive a queue that was never actually wiped.
    f.advance(-10000, false);
    f.connectBridge();
    assert.deepEqual(f.bridgeCalls, []);
});
