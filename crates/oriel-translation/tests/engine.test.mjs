import test from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { createHash } from 'node:crypto';
import { setTimeout as pause } from 'node:timers/promises';
import { fileURLToPath } from 'node:url';
import path from 'node:path';
import { LocalBacking, start, status, forget } from '../../../assets/translation/engine.mjs';

const assetRoot = new URL('../../../assets/translation/', import.meta.url);
const registry = JSON.parse(await readFile(new URL('translation-models.json', assetRoot), 'utf8'));
const local = structuredClone(registry);
const known = new Map();
for (const roles of Object.values(local)) {
    const int8 = roles.model.name.endsWith('intgemm8.bin');
    for (const file of Object.values(roles)) {
        if (!file.expectedSha256Hash) continue;
        known.set(file.expectedSha256Hash, file);
        file.name = `models/${file.expectedSha256Hash}.bin`;
    }
    if (int8) roles.config = { 'gemm-precision': 'int8shiftAll' };
}
let modelReads = 0;
globalThis.fetch = async (input) => {
    const url = new URL(input);
    assert.equal(url.protocol, 'file:', 'Tests must not contact any network endpoint');
    if (url.pathname.endsWith('/registry.json'))
        return new Response(JSON.stringify(local), { status: 200 });
    const match = url.pathname.match(/\/models\/([0-9a-f]{64})\.bin$/);
    assert.ok(match && known.has(match[1]), 'Only embedded-registry model files may be read');
    if (!process.env.ORIEL_MODEL_FIXTURES) return new Response('', { status: 409 });
    const file = known.get(match[1]);
    const bytes = await readFile(path.join(process.env.ORIEL_MODEL_FIXTURES, `${match[1]}.bin`));
    assert.equal(bytes.length, file.size);
    assert.equal(createHash('sha256').update(bytes).digest('hex'), match[1]);
    modelReads++;
    return new Response(bytes, {
        status: 200,
        headers: { 'Content-Length': String(bytes.length) }
    });
};

async function finished(id, timeout = 180000) {
    const end = Date.now() + timeout;
    while (Date.now() < end) {
        const result = status(id);
        if (result.status !== 'running') return result;
        await pause(25);
    }
    throw new Error('Test translation timed out');
}

test('same-language jobs preserve exact text and can be forgotten', async () => {
    const texts = ['  Zażółć gęślą jaźń.\n', '', '\t  '];
    assert.equal(start({ id: 'identity', from: 'pl-PL', to: 'pl', texts }).accepted, true);
    const result = await finished('identity');
    assert.equal(result.status, 'done');
    assert.deepEqual(result.texts, texts);
    assert.equal(forget('identity'), true);
    assert.equal(status('identity').error, 'unknown_translation_job');
});

test('limits reject oversized, unsupported and malformed requests before engine work', () => {
    for (const request of [
        { id: 'unsupported', from: 'ja', to: 'pl', texts: ['hello'] },
        { id: 'segment', from: 'en', to: 'pl', texts: ['a'.repeat(6001)] },
        { id: 'count', from: 'en', to: 'pl', texts: Array(1001).fill('a') },
        { id: 'total', from: 'en', to: 'pl', texts: Array(100).fill('ą'.repeat(2000)) },
        { id: '../bad', from: 'en', to: 'pl', texts: ['hello'] }
    ])
        assert.equal(start(request).accepted, false);
});

test('cancellation removes a running job and frees the engine for another job', async () => {
    assert.equal(start({ id: 'cancelled', from: 'en', to: 'pl', texts: ['Hello'] }).accepted, true);
    assert.equal(
        start({ id: 'blocked', from: 'en', to: 'pl', texts: ['Hello'] }).error,
        'translation_busy'
    );
    assert.equal(forget('cancelled'), true);
    assert.equal(status('cancelled').error, 'unknown_translation_job');
    assert.equal(
        start({ id: 'after-cancel', from: 'en', to: 'en', texts: ['Hello'] }).accepted,
        true
    );
    assert.equal((await finished('after-cancel')).status, 'done');
    forget('after-cancel');
});

test(
    'original Bergamot WASM translates English to Polish using verified files with networking disabled',
    {
        skip: !process.env.ORIEL_MODEL_FIXTURES
    },
    async () => {
        const texts = ['  Hello world. This is a small test.  ', 'The cat is sleeping.'];
        assert.equal(start({ id: 'real-wasm', from: 'en', to: 'pl', texts }).accepted, true);
        const result = await finished('real-wasm');
        assert.equal(result.status, 'done', result.error);
        assert.equal(result.texts.length, 2);
        assert.ok(result.texts[0].startsWith('  ') && result.texts[0].endsWith('  '));
        assert.notEqual(result.texts[0].trim(), texts[0].trim());
        assert.match(result.texts[1].toLowerCase(), /kot/);
        assert.ok(modelReads >= 3, 'Actual model, shortlist and vocabulary were loaded');
        console.log(
            JSON.stringify({
                engine: 'Bergamot WASM 0.4.9',
                input: texts,
                output: result.texts,
                network: 'disabled by test fetch adapter'
            })
        );
        forget('real-wasm');
        // A cancelled different-pair job also drops the reusable WASM worker, allowing
        // Node to exit normally without forcing the test process to terminate.
        start({ id: 'release-worker', from: 'pl', to: 'en', texts: ['Cześć'] });
        forget('release-worker');
    }
);

// These tiny, checksum-valid files exercise the real backing and batcher. The
// adapter emulates worker RPCs and uses the platform's actual transfer semantics.
function syntheticEngine(t, beforeReply) {
    const registry = {};
    const files = new Map();
    const reads = [];
    const workers = [];
    for (const [pair, roles] of [
        ['deen', ['model', 'lex', 'vocab']],
        ['enpl', ['model', 'lex', 'vocab', 'qualityModel']]
    ]) {
        registry[pair] = {};
        for (const role of roles) {
            const bytes = Buffer.from(`${pair}-${role}`);
            const hash = createHash('sha256').update(bytes).digest('hex');
            const name = `models/${hash}.bin`;
            files.set(new URL(name, assetRoot).href, bytes);
            registry[pair][role] = { name, expectedSha256Hash: hash };
        }
    }
    t.mock.method(globalThis, 'fetch', async (url) => {
        if (url.href === new URL('registry.json', assetRoot).href)
            return new Response(JSON.stringify(registry));
        const bytes = files.get(url.href);
        assert.ok(bytes, 'Only local fixture URLs can be fetched');
        reads.push(bytes.toString());
        return new Response(bytes, { headers: { 'Content-Length': String(bytes.length) } });
    });

    class TransferWorker extends EventTarget {
        loaded = new Map();
        terminated = false;

        constructor() {
            super();
            workers.push(this);
        }

        postMessage(message, transfer) {
            const { id, name, args } = structuredClone(message, { transfer });
            const reply = (data) => this.dispatchEvent(new MessageEvent('message', { data }));
            const receive = async () => {
                await beforeReply?.(name);
                switch (name) {
                    case 'initialize':
                        return;
                    case 'hasTranslationModel':
                        return this.loaded.has(args[0].from + args[0].to);
                    case 'loadTranslationModel':
                        this.loaded.set(args[0].from + args[0].to, args[1]);
                        return;
                    case 'translate': {
                        const { models, texts } = args[0];
                        for (const { from, to } of models)
                            assert.ok(this.loaded.has(from + to), 'Both pivot legs must be ready');
                        return texts.map(({ text }) => ({ target: { text: text.toUpperCase() } }));
                    }
                    default:
                        throw new Error(`Unexpected worker method ${name}`);
                }
            };
            receive().then(
                (result) => reply({ id, result }),
                (error) => reply({ id, error: { message: error.message } })
            );
        }

        terminate() {
            this.terminated = true;
        }
    }
    const savedWorker = globalThis.Worker;
    globalThis.Worker = TransferWorker;

    const jobIds = [];
    t.after(() => {
        globalThis.Worker = savedWorker;
        for (const id of jobIds) forget(id);
        if (jobIds.length) {
            // Cancelling a running job also releases a worker kept warm by the last job.
            start({ id: 'release-fixture', from: 'en', to: 'en', texts: ['end'] });
            forget('release-fixture');
        }
    });
    function submit(id, from = 'en', texts = ['hello']) {
        assert.equal(start({ id, from, to: 'pl', texts }).accepted, true);
        jobIds.push(id);
    }
    return { workers, reads, submit };
}

test('verified model buffers transfer once per identity and leave the backing cache', async (t) => {
    const { workers, reads } = syntheticEngine(t);
    const backing = new LocalBacking();
    t.after(() => backing.dispose());
    const { exports: worker } = await backing.loadWorker();
    const pair = { from: 'en', to: 'pl' };
    const buffers = await backing.getTranslationModel(pair);
    buffers.vocabs.push(buffers.vocabs[0]);
    // A synchronous clone failure leaves ownership with the sender.
    buffers.config.bad = () => {};
    await assert.rejects(worker.loadTranslationModel(pair, buffers), { name: 'DataCloneError' });
    assert.equal(await backing.getTranslationModel(pair), buffers);
    delete buffers.config.bad;

    await worker.loadTranslationModel(pair, buffers);
    const received = workers[0].loaded.get('enpl');
    assert.equal(received.vocabs[0], received.vocabs[1]);
    for (const [sent, owned, expected] of [
        [buffers.model, received.model, 'enpl-model'],
        [buffers.shortlist, received.shortlist, 'enpl-lex'],
        [buffers.vocabs[0], received.vocabs[0], 'enpl-vocab'],
        [buffers.qualityModel, received.qualityModel, 'enpl-qualityModel']
    ]) {
        assert.equal(sent.byteLength, 0);
        assert.equal(Buffer.from(owned).toString(), expected);
    }
    assert.equal(backing.buffers.size, 0);
    assert.equal(reads.length, 4);
});

test('one warm worker serves multiple pivot batches and jobs without new reads', async (t) => {
    const { workers, reads, submit } = syntheticEngine(t);
    const texts = Array.from({ length: 10 }, (_, i) => `  line ${i}  `);
    submit('pivot', 'de', texts);
    const first = await finished('pivot', 5000);
    assert.equal(first.status, 'done', first.error);
    assert.deepEqual(
        first.texts,
        texts.map((text) => text.toUpperCase())
    );
    assert.deepEqual([...reads].sort(), [
        'deen-lex',
        'deen-model',
        'deen-vocab',
        'enpl-lex',
        'enpl-model',
        'enpl-qualityModel',
        'enpl-vocab'
    ]);
    const worker = workers[0];
    for (const pair of ['deen', 'enpl'])
        assert.equal(Buffer.from(worker.loaded.get(pair).model).toString(), `${pair}-model`);

    forget('pivot');
    submit('warm', 'de');
    assert.deepEqual((await finished('warm', 5000)).texts, ['HELLO']);
    assert.equal(reads.length, 7);
    assert.equal(workers.length, 1);
    assert.equal(worker.terminated, false);
});

test('a worker model-load error reaches the job and a retry fetches fresh bytes', async (t) => {
    let fail = true;
    const { workers, reads, submit } = syntheticEngine(t, (name) => {
        if (name === 'loadTranslationModel' && fail) {
            fail = false;
            throw new Error('fixture model rejected');
        }
    });
    submit('rejected');
    const result = await finished('rejected', 5000);
    assert.equal(result.status, 'error');
    assert.equal(result.error, 'fixture model rejected');
    assert.equal(workers[0].terminated, true);
    assert.equal(reads.length, 4);

    submit('retried');
    assert.deepEqual((await finished('retried', 5000)).texts, ['HELLO']);
    assert.equal(workers.length, 2);
    assert.equal(reads.length, 8);
});

for (const detail of ['', 'fixture WASM initialization failed', 'x'.repeat(1000)]) {
    test(
        `worker error events preserve bounded diagnostics (${detail.length} characters)`,
        { timeout: 5000 },
        async (t) => {
            let signalReached, resume;
            const reached = new Promise((resolve) => {
                signalReached = resolve;
            });
            const gate = new Promise((resolve) => {
                resume = resolve;
            });
            let block = true;
            const { workers, submit } = syntheticEngine(t, (name) => {
                if (name === 'initialize' && block) {
                    signalReached();
                    return gate;
                }
            });
            t.after(() => resume());
            submit('worker-event-failure');
            await reached;
            const event = new Event('error');
            Object.defineProperty(event, 'message', { value: detail });
            workers[0].dispatchEvent(event);
            const result = await finished('worker-event-failure', 1000);
            assert.equal(result.status, 'error');
            assert.equal(
                result.error,
                (detail ? `translation_worker_failed: ${detail}` : 'translation_worker_failed').slice(
                    0,
                    400
                )
            );
            assert.equal(workers[0].terminated, true);

            block = false;
            resume();
            submit('worker-event-retry');
            assert.deepEqual((await finished('worker-event-retry', 1000)).texts, ['HELLO']);
            assert.equal(workers.length, 2);
        }
    );
}

for (const stage of ['initialize', 'loadTranslationModel']) {
    test(
        `cancelling during ${stage} releases the worker and permits a retry`,
        {
            timeout: 5000
        },
        async (t) => {
            let signalReached;
            const reached = new Promise((resolve) => {
                signalReached = resolve;
            });
            let resume;
            const gate = new Promise((resolve) => {
                resume = resolve;
            });
            const { workers, reads, submit } = syntheticEngine(t, (name) => {
                if (name === stage) {
                    signalReached();
                    return gate;
                }
            });
            submit('interrupted');
            await reached;
            assert.equal(forget('interrupted'), true);
            assert.equal(workers[0].terminated, true);
            assert.equal(status('interrupted').error, 'unknown_translation_job');
            const readsBeforeRetry = stage === 'initialize' ? 0 : 4;
            assert.equal(reads.length, readsBeforeRetry);
            resume();
            submit('after-interruption');
            assert.deepEqual((await finished('after-interruption', 5000)).texts, ['HELLO']);
            assert.equal(reads.length, readsBeforeRetry + 4);
            assert.equal(workers.length, 2);
        }
    );
}
