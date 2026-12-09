// Execute production controller and smoke predicates with controlled asynchronous
// replies. Native WebEngine/WASM and real translated DOM remain the native gate's job.
'use strict';
const assert = require('node:assert/strict');
const { test } = require('node:test');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const qml = (name) => fs.readFileSync(path.join(__dirname, '../qml', name), 'utf8');
const controllerSource = qml('TranslationController.qml');
const smokeSource = qml('PerformanceSmoke.qml');
const english = 'The dog is in the garden.';
const polish = 'Pies jest w ogrodzie.';
const origin = 'http://127.0.0.1:41234/';

function install(context, source, names, indent = 4) {
    const pad = ' '.repeat(indent);
    for (const name of names) {
        const start = source.indexOf(`${pad}function ${name}(`);
        const end = source.indexOf(`\n${pad}}`, start);
        assert.ok(start >= 0 && end > start, `missing production function ${name}`);
        vm.runInContext(source.slice(start, end + pad.length + 2), context);
    }
}

function setup() {
    const engineReplies = [], pageReplies = [], cancellations = [], records = [];
    const view = {
        loading: false,
        url: origin + 'page/english',
        runJavaScript(_code, ...args) {
            const callback = args.at(-1);
            if (typeof callback === 'function') pageReplies.push(callback);
        }
    };
    const app = {
        state: { active_profile: 'profile', active_id: 'tab' },
        activeWebView: view,
        toast() {}
    };
    const controller = vm.createContext({
        app, busy: false, polling: false, message: '', requestId: '', jobId: '',
        phase: 'idle', job: null, outcome: null, consent: null, started: 0, sequence: 0,
        languages: [{ code: 'en' }, { code: 'pl' }],
        sourceLanguage: { currentIndex: 0 }, targetLanguage: { currentIndex: 1 },
        backend: {
            prepareTranslation() {},
            cancelTranslation: (id) => cancellations.push(id)
        },
        poll: { start() {}, stop() {} },
        engine: {
            url: 'http://127.0.0.1:41235/engine/',
            runJavaScript(_code, callback) {
                if (callback) engineReplies.push(callback);
            }
        },
        WebEngineScript: { ApplicationWorld: 1 },
        qsTranslate: (_context, text) => text,
        UiText: { error: (error) => error }
    });
    controller.controller = controller;
    install(controller, controllerSource, ['stillCurrent', 'start', 'fail', 'cancel', 'check']);
    install(controller, controllerSource, ['onTranslationResult'], 8);
    app.translation = controller;
    const smoke = vm.createContext({
        app, active: view, origin, config: { models: true, english },
        steps: [], phase: 'startup', generation: 1, check: null, documentObservation: null,
        deadline: 0, finished: false,
        record: (event, fields) => records.push({ event, ...fields }),
        loaded() {}, command() {}, ready: () => true,
        Qt: { quit() {} }
    });
    install(smoke, smokeSource, [
        'assertThat', 'step', 'advance', 'documentCheck', 'page', 'translationCases', 'fail'
    ]);
    smoke.translationCases();
    const phase = (name) => smoke.steps.find((step) => step.name === name);
    function running() {
        controller.job.document = { generation: 1, texts: [english], truncated: false };
        controller.jobId = 'fixture-job-' + controller.sequence;
        controller.phase = 'running';
        controller.started = Date.now();
        controller.check();
    }
    function apply(result) {
        running();
        engineReplies.shift()({ status: 'done', texts: [polish] });
        pageReplies.shift()(result);
    }
    return { controller, smoke, view, phase, running, apply, engineReplies, pageReplies,
        cancellations, records };
}

test('worker failure cannot pass the inference gate after busy and job clear', () => {
    const h = setup(), inference = h.phase('translation-inference-1');
    inference.start();
    h.running();
    h.engineReplies.shift()({ status: 'error', error: 'fixture_wasm_initialization_failed' });
    assert.equal(h.controller.busy, false);
    assert.equal(h.controller.job, null);
    assert.equal(h.controller.phase, 'idle');
    assert.equal(h.controller.outcome.status, 'failed');
    assert.equal(h.controller.outcome.phase, 'running');
    assert.equal(h.controller.outcome.segments, 1);
    assert.throws(inference.predicate, /running; failed; fixture_wasm_initialization_failed/);
    assert.equal(h.records.at(-1).result.message, 'fixture_wasm_initialization_failed');
});

test('success requires DOM application and a new request clears the previous result', () => {
    const h = setup(), first = h.phase('translation-inference-1');
    first.start();
    h.running();
    h.engineReplies.shift()({ status: 'done', texts: [polish] });
    assert.equal(h.controller.phase, 'applying');
    assert.equal(h.controller.outcome, null);
    assert.equal(first.predicate(), false);
    h.pageReplies.shift()({ ok: true, changed: 1 });
    assert.equal(first.predicate(), true);
    assert.equal(h.controller.outcome.status, 'succeeded');
    assert.equal(h.controller.outcome.phase, 'applying');
    assert.equal(h.controller.outcome.segments, 1);
    assert.equal(h.controller.outcome.changed, 1);
    const second = h.phase('translation-inference-2');
    second.start();
    assert.equal(h.controller.outcome, null);
    assert.equal(second.predicate(), false);
    h.controller.phase = 'capture';
    h.controller.fail('fixture_capture_failed');
    assert.throws(second.predicate, /capture; failed; fixture_capture_failed/);
});

test('cancelled requests preserve their phase and cannot be mistaken for success', () => {
    const h = setup(), inference = h.phase('translation-inference-1');
    inference.start();
    const request = h.controller.requestId;
    h.controller.phase = 'consent';
    h.controller.cancel();
    assert.equal(h.controller.outcome.status, 'cancelled');
    assert.equal(h.controller.outcome.phase, 'consent');
    assert.deepEqual(h.cancellations, [request]);
    assert.throws(inference.predicate, /consent; cancelled/);
    assert.equal(h.phase('translation-navigation-cancel').predicate(), true);
});

test('backend errors and backend cancellation remain distinct terminal outcomes', () => {
    for (const [error, status] of [
        ['fixture_model_read_failed', 'failed'], ['translation_cancelled', 'cancelled']
    ]) {
        const h = setup(), inference = h.phase('translation-inference-1');
        inference.start();
        h.controller.onTranslationResult(h.controller.requestId, JSON.stringify({ status: 'error', error }));
        assert.equal(h.controller.outcome.status, status);
        assert.equal(h.controller.outcome.phase, 'preparing');
        assert.throws(inference.predicate, new RegExp('preparing; ' + status));
    }
});

test('rejected or empty DOM application cannot pass the nonempty native fixture', () => {
    for (const [result, status, reason] of [
        [{ ok: false }, 'failed', /applying; failed/],
        [{ ok: true, changed: 0 }, 'succeeded', /applied no fixture text/]
    ]) {
        const h = setup(), inference = h.phase('translation-inference-1');
        inference.start();
        h.apply(result);
        assert.equal(h.controller.outcome.status, status);
        assert.equal(h.controller.outcome.changed, 0);
        assert.throws(inference.predicate, reason);
    }
});

test('a late apply callback from a cancelled request cannot finish its replacement', () => {
    const h = setup();
    h.controller.start();
    h.running();
    h.engineReplies.shift()({ status: 'done', texts: [polish] });
    h.controller.cancel();
    h.controller.start();
    const replacement = h.controller.job;
    h.pageReplies.shift()({ ok: true, changed: 1 });
    assert.equal(h.controller.busy, true);
    assert.equal(h.controller.job, replacement);
    assert.equal(h.controller.outcome, null);
});

test('the real DOM oracle still rejects original or unrelated text', () => {
    const h = setup(), document = h.phase('translated-dom-1');
    for (const value of [english, 'Kot jest w ogrodzie.']) {
        assert.equal(document.predicate(), false);
        h.pageReplies.shift()(value);
    }
    assert.equal(document.predicate(), false);
    h.pageReplies.shift()(polish);
    assert.equal(document.predicate(), true);
});

test('failure diagnostics retain bounded fixture observations and the terminal cause', () => {
    const h = setup(), document = h.phase('translated-dom-1');
    h.view.url += '?token=' + 'x'.repeat(400);
    document.predicate();
    h.pageReplies.shift()('x'.repeat(500));
    h.controller.phase = 'capture';
    h.controller.fail('fixture_document_read_failed');
    h.smoke.fail('timeout: translated-dom-1');
    const failure = h.records.at(-1);
    assert.equal(failure.event, 'failed');
    assert.equal(failure.document.url.length, 300);
    assert.equal(failure.document.text.length, 300);
    assert.equal(failure.translation.outcome.phase, 'capture');
    assert.equal(failure.translation.outcome.message, 'fixture_document_read_failed');
});

test('diagnostic messages are bounded without truncating the normal UI message', () => {
    const h = setup(), error = 'fixture_error_' + 'x'.repeat(800);
    h.controller.start();
    h.controller.fail(error);
    assert.equal(h.controller.message, error);
    assert.equal(h.controller.outcome.message, error.slice(0, 500));
    h.smoke.fail(error);
    const failure = h.records.at(-1);
    assert.equal(failure.reason.length, 500);
    assert.equal(failure.translation.message.length, 500);
    assert.equal(failure.translation.outcome.message.length, 500);
});

test('redirected document content is excluded and advancing clears old observations', () => {
    const h = setup(), document = h.phase('translated-dom-1');
    document.predicate();
    h.pageReplies.shift()(english);
    assert.equal(h.smoke.documentObservation.text, english);
    h.view.url = 'https://private.example/document';
    document.predicate();
    h.pageReplies.shift()('private document content');
    assert.equal(h.smoke.documentObservation, null);
    h.smoke.documentObservation = { text: english, url: origin + 'page/english' };
    h.smoke.steps = [];
    h.smoke.advance();
    assert.equal(h.smoke.documentObservation, null);
});
