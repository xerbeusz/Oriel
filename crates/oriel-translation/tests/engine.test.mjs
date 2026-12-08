import test from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { createHash } from 'node:crypto';
import { setTimeout as pause } from 'node:timers/promises';
import { fileURLToPath } from 'node:url';
import path from 'node:path';
import { start, status, forget } from '../../../assets/translation/engine.mjs';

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
