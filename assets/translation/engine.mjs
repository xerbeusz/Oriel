import { BatchTranslator, TranslatorBacking } from './vendor/bergamot/translator.js';

const SUPPORTED = new Set(['de', 'en', 'es', 'fr', 'it', 'nl', 'pl', 'pt', 'uk']);
const MAX_TEXTS = 1000;
const MAX_SEGMENT = 6000;
const MAX_TOTAL = 256 * 1024;
const MAX_MODEL = 100 * 1024 * 1024;
const TIMEOUT = 180000;
const jobs = new Map();
const base = new URL('./', import.meta.url);
let currentEngine;
let activeId;

function primaryLanguage(value) {
    if (typeof value !== 'string') return '';
    const result = value.trim().toLowerCase().split(/[-_]/)[0];
    return SUPPORTED.has(result) ? result : '';
}

function safeError(error) {
    const message = error instanceof Error ? error.message : String(error);
    return message.slice(0, 400);
}

export class LocalBacking extends TranslatorBacking {
    constructor() {
        super({
            pivotLanguage: 'en',
            cacheSize: 0,
            useNativeIntGemm: false,
            downloadTimeout: 30000
        });
        this.runningWorkers = new Set();
        this.abortController = new AbortController();
        this.cancelled = false;
    }

    async loadModelRegistery() {
        const response = await fetch(new URL('registry.json', base), {
            credentials: 'omit',
            cache: 'no-store',
            redirect: 'error',
            mode: 'same-origin'
        });
        if (!response.ok) throw new Error('local_model_registry_unavailable');
        const registry = await response.json();
        return Object.entries(registry).map(([key, files]) => ({
            from: key.slice(0, 2),
            to: key.slice(2),
            files
        }));
    }

    async fetch(path, checksum) {
        if (this.cancelled) throw new Error('translation_cancelled');
        if (!/^[0-9a-f]{64}$/.test(checksum) || path !== `models/${checksum}.bin`)
            throw new Error('invalid_local_model_path');
        const response = await fetch(new URL(path, base), {
            credentials: 'omit',
            cache: 'no-store',
            mode: 'same-origin',
            redirect: 'error',
            signal: AbortSignal.any([AbortSignal.timeout(30000), this.abortController.signal])
        });
        if (!response.ok)
            throw new Error(
                response.status === 409 ? 'language_pack_not_prepared' : 'local_model_unavailable'
            );
        const length = Number(response.headers.get('content-length'));
        if (!Number.isSafeInteger(length) || length < 1 || length > MAX_MODEL)
            throw new Error('invalid_model_size');
        const buffer = await response.arrayBuffer();
        if (buffer.byteLength !== length || buffer.byteLength > MAX_MODEL)
            throw new Error('model_size_mismatch');
        const digest = await crypto.subtle.digest('SHA-256', buffer);
        const actual = Array.from(new Uint8Array(digest), (byte) =>
            byte.toString(16).padStart(2, '0')
        ).join('');
        if (actual !== checksum) throw new Error('model_integrity_failed');
        if (this.cancelled) throw new Error('translation_cancelled');
        return buffer;
    }

    // Keep ownership from Worker creation, including the WASM initialization
    // phase. Upstream exposes its Worker only after initialization; this wrapper
    // can terminate it immediately on timeout, cancellation or a closed tab.
    async loadWorker() {
        if (this.cancelled) throw new Error('translation_cancelled');
        const worker = new Worker(new URL('vendor/bergamot/worker/translator-worker.js', base));
        const pending = new Map();
        let serial = 0;
        const handle = {
            worker,
            cancel: () => {
                worker.terminate();
                for (const { reject } of pending.values())
                    reject(new Error('translation_cancelled'));
                pending.clear();
                this.runningWorkers.delete(handle);
            }
        };
        this.runningWorkers.add(handle);
        const call = (name, ...args) =>
            new Promise((resolve, reject) => {
                if (this.cancelled) return reject(new Error('translation_cancelled'));
                const id = ++serial;
                pending.set(id, { resolve, reject });
                try {
                    const message = { id, name, args };
                    if (name === 'loadTranslationModel') {
                        const [{ from, to }, { model, shortlist, vocabs, qualityModel }] = args;
                        const transfer = new Set([model, shortlist, ...vocabs]);
                        if (qualityModel) transfer.add(qualityModel);
                        worker.postMessage(message, [...transfer]);
                        // A successful post hands the bytes to our only worker. Its loaded
                        // models serve later batches; a retry must fetch fresh source bytes.
                        this.buffers.delete(JSON.stringify({ from, to }));
                    } else {
                        worker.postMessage(message);
                    }
                } catch (error) {
                    pending.delete(id);
                    reject(error);
                }
            });
        worker.addEventListener('message', ({ data }) => {
            const request = pending.get(data?.id);
            if (!request) return;
            pending.delete(data.id);
            if (data.error !== undefined)
                request.reject(new Error(data.error.message || 'translation_worker_error'));
            else request.resolve(data.result);
        });
        worker.addEventListener('error', (event) => {
            handle.cancel();
            const detail = typeof event.message === 'string' ? event.message.trim() : '';
            const message = detail
                ? `translation_worker_failed: ${detail}`
                : 'translation_worker_failed';
            this.onerror(new Error(message.slice(0, 400)));
        });
        try {
            await call('initialize', this.options);
        } catch (error) {
            handle.cancel();
            throw error;
        }
        if (this.cancelled) {
            handle.cancel();
            throw new Error('translation_cancelled');
        }
        return {
            worker: { terminate: handle.cancel },
            exports: new Proxy(
                {},
                {
                    get: (_target, name) =>
                        name === 'then' ? undefined : (...args) => call(name, ...args)
                }
            )
        };
    }

    dispose() {
        this.cancelled = true;
        this.abortController.abort();
        for (const handle of [...this.runningWorkers]) handle.cancel();
        this.buffers.clear();
        this.models.clear();
    }
}

function resetEngine() {
    const old = currentEngine;
    currentEngine = undefined;
    if (!old) return;
    old.backing.dispose();
    old.translator.delete().catch(() => {});
}

function engineFor(from, to, onerror) {
    const key = `${from}:${to}`;
    if (currentEngine?.key !== key) resetEngine();
    if (!currentEngine) {
        const backing = new LocalBacking();
        const translator = new BatchTranslator({ workers: 1, batchSize: 8 }, backing);
        currentEngine = { key, backing, translator };
    }
    currentEngine.backing.onerror = onerror;
    currentEngine.translator.onerror = onerror;
    return currentEngine.translator;
}

function preserveWhitespace(source, translated) {
    if (!source.trim()) return source;
    return source.match(/^\s*/)[0] + translated.trim() + source.match(/\s*$/)[0];
}

function fail(job, error) {
    if (job.status !== 'running') return;
    job.status = 'error';
    job.error = safeError(error);
    clearTimeout(job.timer);
    if (activeId === job.id) activeId = undefined;
    resetEngine();
    job.expiry = setTimeout(() => forget(job.id), 60000);
}

async function run(job, input) {
    try {
        const translator =
            job.from === job.to ? null : engineFor(job.from, job.to, (error) => fail(job, error));
        // Eight concurrent segments let the upstream batcher fill one batch. The
        // outer loop bounds retained work and never queues a thousand worker calls.
        const output = [];
        for (let offset = 0; offset < input.length; offset += 8) {
            if (job.status !== 'running' || !jobs.has(job.id)) return;
            const translated = await Promise.all(
                input.slice(offset, offset + 8).map(async (text) => {
                    if (!translator || !text.trim()) return text;
                    const response = await translator.translate({
                        from: job.from,
                        to: job.to,
                        text,
                        html: false
                    });
                    return preserveWhitespace(text, response.target.text);
                })
            );
            output.push(...translated);
            job.completed = output.length;
        }
        if (job.status !== 'running' || !jobs.has(job.id)) return;
        job.texts = output;
        job.status = 'done';
        clearTimeout(job.timer);
        activeId = undefined;
        job.expiry = setTimeout(() => forget(job.id), 60000);
    } catch (error) {
        fail(job, error);
    } finally {
        input.length = 0;
    }
}

export function start(request) {
    if (!request || typeof request !== 'object')
        return { accepted: false, status: 'error', error: 'invalid_request' };
    const id =
        typeof request.id === 'string' || typeof request.id === 'number' ? String(request.id) : '';
    const from = primaryLanguage(request.from);
    const to = primaryLanguage(request.to);
    const texts = request.texts;
    const invalid =
        !/^[a-zA-Z0-9_-]{1,128}$/.test(id) ||
        !from ||
        !to ||
        !Array.isArray(texts) ||
        texts.length > MAX_TEXTS ||
        texts.some((text) => typeof text !== 'string' || text.length > MAX_SEGMENT);
    if (invalid) return { accepted: false, status: 'error', error: 'invalid_translation_request' };
    // Bound UTF-8 bytes as well as code-unit segment lengths.
    if (texts.reduce((size, text) => size + new TextEncoder().encode(text).length, 0) > MAX_TOTAL) {
        return { accepted: false, status: 'error', error: 'page_translation_text_limit' };
    }
    if (activeId !== undefined)
        return { accepted: false, status: 'error', error: 'translation_busy' };
    if (jobs.has(id))
        return { accepted: false, status: 'error', error: 'duplicate_translation_id' };
    while (jobs.size >= 4) forget(jobs.keys().next().value);
    const job = { id, from, to, status: 'running', total: texts.length, completed: 0 };
    jobs.set(id, job);
    activeId = id;
    job.timer = setTimeout(() => fail(job, new Error('local_translation_timed_out')), TIMEOUT);
    void run(job, texts.slice());
    return { accepted: true, id, status: 'running' };
}

export function status(id) {
    const job = jobs.get(String(id));
    if (!job) return { status: 'error', error: 'unknown_translation_job' };
    const result = { id: job.id, status: job.status, completed: job.completed, total: job.total };
    if (job.status === 'done') result.texts = job.texts.slice();
    if (job.status === 'error') result.error = job.error;
    return result;
}

export function forget(id) {
    const job = jobs.get(String(id));
    if (!job) return false;
    clearTimeout(job.timer);
    clearTimeout(job.expiry);
    if (job.status === 'running') {
        job.status = 'error';
        job.error = 'translation_cancelled';
        if (activeId === job.id) activeId = undefined;
        resetEngine();
    }
    if (job.texts) job.texts.length = 0;
    jobs.delete(job.id);
    return true;
}

if (typeof window !== 'undefined') {
    window.orielTranslation = Object.freeze({ ready: true, start, status, forget });
    window.addEventListener('pagehide', () => {
        for (const id of [...jobs.keys()]) forget(id);
        resetEngine();
    });
}
