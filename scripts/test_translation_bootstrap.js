// Run the production worker's initialize RPC against a serial transport. Native
// tests separately compile the real WASM with the real Qt WebEngine network stack.
'use strict';
const assert = require('node:assert/strict');
const { test } = require('node:test');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const source = fs.readFileSync(path.join(__dirname,
    '../assets/translation/vendor/bergamot/worker/translator-worker.js'), 'utf8');

function initialize(options = {}) {
    const trace = [];
    let activeResponse = null, reply, receive, context;
    const instance = { exports: {} };
    const response = {
        arrayBuffer() {
            assert.fail('bootstrap must keep streaming instead of copying the entire WASM body');
        }
    };
    const scope = {
        location: new URL('http://127.0.0.1:41234/token/vendor/bergamot/worker/translator-worker.js'),
        addEventListener(name, callback) {
            assert.equal(name, 'message');
            receive = callback;
        },
        postMessage(message) { reply = message; },
        fetch(url) {
            assert.equal(url.pathname, '/token/vendor/bergamot/worker/bergamot-translator-worker.wasm');
            assert.equal(activeResponse, null, 'the serial server is still sending the glue script');
            trace.push('wasm-request');
            if (options.fetchError) return Promise.reject(options.fetchError);
            activeResponse = 'wasm';
            return Promise.resolve(response);
        },
        importScripts(name) {
            assert.equal(name, 'bergamot-translator-worker.js');
            // A response cannot finish until its consumer reads it. Blocking on
            // this next request while WASM is unread reproduces the dependency cycle.
            if (activeResponse === 'wasm')
                throw new Error('serial transport blocked by unread WASM response');
            assert.equal(activeResponse, null);
            activeResponse = 'glue';
            trace.push('glue-request');
            if (options.glueError) throw options.glueError;
            activeResponse = null;
            trace.push('glue-received');
            context.Module.BlockingService = class {
                constructor(settings) {
                    assert.equal(settings.cacheSize, 0);
                    trace.push('service-ready');
                }
            };
            context.Module.instantiateWasm({ env: {} }, (loaded) => {
                assert.equal(loaded, instance);
                trace.push('instance-accepted');
                context.Module.onRuntimeInitialized();
            });
        }
    };
    context = vm.createContext({
        self: scope, URL, console,
        WebAssembly: {
            instantiate() { assert.fail('bootstrap must keep streaming compilation'); },
            async instantiateStreaming(input, imports) {
                assert.equal(await input, response);
                assert.equal(activeResponse, 'wasm');
                assert.equal(typeof imports.wasm_gemm.int8_prepare_a, 'function');
                trace.push('wasm-consumed');
                activeResponse = null;
                if (options.streamError) throw options.streamError;
                return { instance };
            }
        }
    });
    vm.runInContext(source, context);
    const done = receive({ data: {
        id: 17, name: 'initialize', args: [{ useNativeIntGemm: false, cacheSize: 0 }]
    } });
    return { trace, done, reply: () => reply };
}

test('worker initialization streams WASM after the synchronous glue response finishes', async () => {
    const run = initialize();
    await run.done;
    assert.equal(run.reply().id, 17);
    assert.equal(run.reply().error, undefined);
    assert.deepEqual(run.trace, [
        'glue-request', 'glue-received', 'wasm-request', 'wasm-consumed',
        'instance-accepted', 'service-ready'
    ]);
});

for (const stage of ['glue', 'fetch', 'stream']) {
    test(`${stage} failure reaches the initialization RPC without a false success`, async () => {
        const detail = stage === 'stream'
            ? 'WebAssembly compilation aborted: Network error: Response body loading was aborted'
            : `fixture ${stage} failure`;
        const run = initialize({ [stage + 'Error']: new TypeError(detail) });
        await run.done;
        assert.equal(run.reply().id, 17);
        assert.equal(run.reply().error.name, 'TypeError');
        assert.equal(run.reply().error.message, detail);
        assert.equal(run.trace.includes('instance-accepted'), false);
        assert.equal(run.trace.includes('service-ready'), false);
        if (stage === 'glue') assert.equal(run.trace.includes('wasm-request'), false);
    });
}
