'use strict';
const assert = require('node:assert/strict');
const { test } = require('node:test');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const policy = vm.createContext({});
vm.runInContext(fs.readFileSync(path.join(__dirname, '../qml/NotificationPolicy.js'), 'utf8')
    .replace(/^\.pragma library\s*/m, ''), policy);
const plain = value => JSON.parse(JSON.stringify(value));

test('message history is bounded, immutable, and accepts only plain browser text', () => {
    const empty = [];
    assert.equal(policy.append(empty, { password: 'fixture-secret' }, 'info', 1, 0), empty);
    assert.equal(policy.append(empty, '  ', 'info', 1, 0), empty);
    const first = policy.append(empty, ' Saved ', 'info', 1, 1000);
    assert.equal(empty.length, 0);
    assert.deepEqual(plain(first), [{ id: 1, text: 'Saved', kind: 'info', created: 1000, read: false }]);
    let entries = first;
    for (let id = 2; id <= 50; id++)
        entries = policy.append(entries, 'Message ' + id, 'unknown', id, id * 4000);
    assert.equal(entries.length, 30);
    assert.equal(entries[0].id, 50);
    assert.equal(entries.at(-1).id, 21);
    assert.equal(policy.append([], 'x'.repeat(5000), 'error', 1, 0)[0].text.length, 1200);
    assert.equal(entries.every(entry => entry.kind === 'info'), true);
});

test('duplicate events do not inflate unread count; later recurrence is a new message', () => {
    const entries = policy.append([], 'Failed', 'error', 1, 1000);
    assert.equal(policy.append(entries, 'Failed', 'error', 2, 2000), entries);
    assert.equal(policy.unread(entries), 1);
    assert.equal(policy.append(entries, 'Failed', 'error', 3, 5000).length, 2);
    assert.equal(policy.append(entries, 'Failed', 'info', 4, 2000).length, 2);
});

test('reading and dismissing leave unrelated messages intact', () => {
    let entries = policy.append([], 'One', 'info', 1, 1000);
    entries = policy.append(entries, 'Two', 'info', 2, 2000);
    const read = policy.readAll(entries);
    assert.equal(policy.unread(entries), 2);
    assert.equal(policy.unread(read), 0);
    assert.equal(policy.readAll(read), read);
    const dismissed = policy.dismiss(read, 1);
    assert.deepEqual(plain(dismissed.map(entry => entry.id)), [2]);
    assert.equal(read.length, 2);
    assert.equal(policy.dismiss(read, -1), read);
});

test('reading a new arrival reuses every already-read record', () => {
    const read = policy.readAll(policy.append([], 'Read', 'info', 1, 1000));
    const mixed = policy.append(read, 'Unread', 'info', 2, 2000);
    const updated = policy.readAll(mixed);
    assert.equal(updated[1], read[0]);
    assert.notEqual(updated[0], mixed[0]);
    assert.equal(policy.readAll(updated), updated);
    const whileOpen = policy.append(updated, 'Already visible', 'info', 3, 3000, true);
    assert.equal(policy.unread(whileOpen), 0);
    assert.equal(whileOpen[1], updated[0]);
    assert.equal(whileOpen[2], updated[1]);
});

// Invoke the production action dispatcher with a fake controller. Capturing a
// press before context replacement or expiry must not authorize its release.
const popup = fs.readFileSync(path.join(__dirname, '../qml/NotificationPopup.qml'), 'utf8');
function productionFrom(source, name) {
    const match = new RegExp('^([ \\t]*)function ' + name + '\\(', 'm').exec(source);
    assert.ok(match, name);
    const start = match.index;
    const closing = '\n' + match[1] + '}';
    const end = source.indexOf(closing, start);
    assert.ok(end > start);
    return new Function('env', 'args', 'with(env){return (' + source.slice(start, end + closing.length).trim() + ')(...args)}');
}
function fixture() {
    const actions = [];
    const owner = {
        dismissSaveNotification(token) { actions.push(['dismiss', token]); return true; },
        saveFromNotification(token) { actions.push(['save', token]); return true; },
        openSavePrompt(token) { actions.push(['open', token]); return true; }
    };
    const env = {
        offerOwner: owner, hasOffer: true, offerBusy: false, offerToken: 'first', canSave: true,
        restoreFocus: true, close() { actions.push(['close']); }
    };
    for (const name of ['offerTicket', 'invokeOffer'])
        env[name] = (...args) => productionFrom(popup, name)(env, args);
    return { env, actions };
}

test('save/dismiss pass the captured ticket to the validating live controller', () => {
    const { env, actions } = fixture();
    const ticket = env.offerTicket();
    assert.equal(env.invokeOffer(ticket, 'save'), true);
    assert.equal(env.invokeOffer(ticket, 'dismiss'), true);
    assert.deepEqual(actions, [['save', 'first'], ['dismiss', 'first']]);
});

test('expired, replaced, busy, and foreign-controller offers reject a pending click', () => {
    for (const mutate of [
        env => { env.hasOffer = false; },
        env => { env.offerToken = 'second'; },
        env => { env.offerBusy = true; },
        env => { env.offerOwner = {}; }
    ]) {
        const { env, actions } = fixture();
        const ticket = env.offerTicket();
        mutate(env);
        assert.equal(env.invokeOffer(ticket, 'save'), false);
        assert.equal(env.invokeOffer(ticket, 'dismiss'), false);
        assert.equal(env.invokeOffer(ticket, 'open'), false);
        assert.deepEqual(actions, []);
    }
});

test('locked/identity offer opens existing native consent; it cannot save directly', () => {
    const { env, actions } = fixture();
    env.canSave = false;
    const ticket = env.offerTicket();
    assert.equal(env.invokeOffer(ticket, 'save'), false);
    assert.equal(env.invokeOffer(ticket, 'open'), true);
    assert.equal(env.restoreFocus, false);
    assert.deepEqual(actions, [['close'], ['open', 'first']]);
});

const context = { profile: 'profile', tab: 'tab', container: 'default', privateMode: false };
test('tagged private/background messages cannot enter another tab or profile history', () => {
    assert.equal(policy.sameContext(context, undefined), true);
    assert.equal(policy.sameContext(context, null), false);
    assert.equal(policy.sameContext(context, context), true);
    for (const source of [
        { ...context, profile: 'other' },
        { ...context, tab: 'background' },
        { ...context, container: 'other' },
        { ...context, privateMode: true },
        { ...context, tab: '' }
    ])
        assert.equal(policy.sameContext(context, source), false);
    assert.equal(policy.mayShowToast(context, { ...context, tab: 'background' }), true);
    assert.equal(policy.mayShowToast(context, { ...context, privateMode: true }), false);
    assert.equal(policy.mayShowToast(context, { ...context, profile: 'other' }), false);
    const privateContext = { ...context, privateMode: true };
    assert.equal(policy.mayShowToast(privateContext, { ...privateContext, tab: 'background' }), false);
    assert.equal(policy.mayShowToast(privateContext, privateContext), true);
});

test('state context uses the atomic active tab snapshot and rejects a different-profile record', () => {
    const state = { active_profile: 'profile', active_id: 'tab', tabs: [
        { id: 'tab', profile_id: 'profile', container_id: 'default', private: true }
    ] };
    assert.deepEqual(plain(policy.contextForState(state)), { ...context, privateMode: true });
    assert.equal(policy.contextForState({ ...state, active_profile: 'other' }).tab, '');
    assert.notEqual(policy.historyContext(context), policy.historyContext({ ...context, privateMode: true }));
    assert.notEqual(policy.historyContext({ ...context, privateMode: true }),
        policy.historyContext({ ...context, privateMode: true, tab: 'other' }));
    const first = policy.contextForState(state);
    assert.equal(policy.contextForState({ ...state, notice: 'New notice', tabs: state.tabs.map(tab => ({ ...tab, title: 'Updated' })) }, first), first);
    assert.notEqual(policy.contextForState({ ...state, tabs: state.tabs.map(tab => ({ ...tab, container_id: 'changed' })) }, first), first);
});

test('Main owns a stable scope and only serializes actual history-boundary changes', () => {
    const source = fs.readFileSync(path.join(__dirname, '../qml/Main.qml'), 'utf8');
    const notices = [];
    let lookups = 0, historyKeys = 0;
    const env = {
        NotificationPolicy: {
            contextForState(state, previous) { lookups++; return policy.contextForState(state, previous); },
            historyContext(scope) { historyKeys++; return policy.historyContext(scope); }
        },
        UiText: { error: text => text },
        notificationScope: { profile: '', tab: '', container: '', privateMode: false },
        notificationHistoryKey: '',
        notificationStore: { observeSource: (...args) => notices.push(args) },
        state: { active_profile: 'profile', active_id: 'tab', tabs: [
            { id: 'tab', profile_id: 'profile', container_id: 'default', private: false },
            { id: 'other', profile_id: 'profile', container_id: 'default', private: false }
        ] }
    };
    const sync = () => productionFrom(source, 'syncNotificationContext')(env, []);
    sync();
    const first = env.notificationScope, firstKey = env.notificationHistoryKey;
    env.state = { ...env.state, notice: 'Async notice', tabs: env.state.tabs.map(tab => ({ ...tab, title: 'New title' })) };
    sync();
    assert.equal(env.notificationScope, first);
    assert.equal(historyKeys, 1);
    assert.deepEqual(notices.at(-1), ['Async notice', 'info', firstKey]);
    assert.equal(productionFrom(source, 'notificationContext')(env, []), first);
    assert.equal(lookups, 2, 'reading the current context does not scan tabs again');
    env.state = { ...env.state, active_id: 'other' };
    sync();
    assert.notEqual(env.notificationScope, first);
    assert.equal(historyKeys, 1, 'a normal tab change does not recreate the history key');
    env.state = { ...env.state, tabs: env.state.tabs.map(tab => ({ ...tab, private: true })) };
    sync();
    assert.equal(historyKeys, 2);
    assert.notEqual(env.notificationHistoryKey, firstKey);
    assert.equal(notices.at(-1)[2], env.notificationHistoryKey);
});

test('production toast keeps normal background status transient and suppresses private/profile mismatch', () => {
    const source = fs.readFileSync(path.join(__dirname, '../qml/Main.qml'), 'utf8');
    const messages = [];
    const env = {
        NotificationPolicy: policy,
        notificationContext: () => context,
        notificationStore: { publish: text => messages.push(text) },
        toastText: '', toastTimer: { restart() {} }
    };
    const toast = (...args) => productionFrom(source, 'toast')(env, args);
    toast('Private file.pdf', { ...context, privateMode: true });
    toast('Other profile.pdf', { ...context, profile: 'other' });
    assert.equal(env.toastText, '');
    assert.deepEqual(messages, []);
    toast('Background file.pdf', { ...context, tab: 'background' });
    assert.equal(env.toastText, 'Background file.pdf');
    assert.deepEqual(messages, []);
    toast('Current file.pdf', context);
    assert.deepEqual(messages, ['Current file.pdf']);
});

test('download captures its source before acceptance can switch the active context', () => {
    const source = fs.readFileSync(path.join(__dirname, '../qml/DownloadsModel.qml'), 'utf8');
    const privateContext = { ...context, privateMode: true };
    let active = privateContext;
    const notices = [];
    const view = {};
    const env = {
        entries: [],
        qsTranslate: (_, text) => text,
        app: {
            notificationContextForView: input => { assert.equal(input, view); return { ...active }; },
            toast: (text, scope) => notices.push({ text, scope })
        }
    };
    const request = { view, downloadFileName: 'Private fixture.pdf', accept() { active = context; } };
    productionFrom(source, 'accept')(env, [request, 'profile', 'private-key', true]);
    assert.deepEqual(notices[0].scope, privateContext);
    assert.equal(policy.mayShowToast(context, notices[0].scope), false);
});

test('PDF completion consumes the context captured before asynchronous printing', () => {
    const source = fs.readFileSync(path.join(__dirname, '../qml/TabSurface.qml'), 'utf8');
    const privateContext = { ...context, privateMode: true };
    let active = privateContext;
    const env = {
        page: {}, pdfNotificationRequests: [],
        app: { notificationContextForView: () => ({ ...active }) },
        printToPdf() { active = context; }
    };
    productionFrom(source, 'orielPrintToPdf')(env, ['/tmp/fixture.pdf']);
    const saved = productionFrom(source, 'takePdfNotificationContext')(env, ['/tmp/fixture.pdf']);
    assert.deepEqual(saved, privateContext);
    assert.equal(policy.sameContext(context, saved), false);
    assert.equal(env.pdfNotificationRequests.length, 0);
    assert.equal(productionFrom(source, 'takePdfNotificationContext')(env, ['/tmp/fixture.pdf']), null);
});
