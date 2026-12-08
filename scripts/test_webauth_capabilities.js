// Run the exact document-start capability guard against native-method fixtures.
// Actual Qt injection and signed WebAuthn ceremonies are tested separately.
'use strict';
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { test } = require('node:test');
const source = JSON.parse(
    readFileSync(path.join(__dirname, '../qml/WebAuthCapabilities.js'), 'utf8').match(
        /^var source = (.+)$/m
    )[1]
);

function fixture(methods = {}) {
    class PublicKeyCredential {}
    const native = {
        isConditionalMediationAvailable() {
            return Promise.resolve(true);
        },
        getClientCapabilities() {
            return Promise.resolve({
                conditionalGet: true,
                hybridTransport: true,
                userVerifyingPlatformAuthenticator: true,
                conditionalCreate: false,
                relatedOrigins: true
            });
        },
        isUserVerifyingPlatformAuthenticatorAvailable() {
            return Promise.resolve(true);
        },
        ...methods
    };
    for (const [name, value] of Object.entries(native))
        Object.defineProperty(PublicKeyCredential, name, {
            value,
            writable: true,
            configurable: true,
            enumerable: false
        });
    const credentials = {
        create(options) {
            return Promise.resolve({ operation: 'create', options });
        },
        get(options) {
            return Promise.resolve({ operation: 'get', options });
        }
    };
    const world = vm.createContext({ PublicKeyCredential, navigator: { credentials } });
    return {
        PublicKeyCredential,
        native,
        credentials,
        world,
        install() {
            vm.runInContext(source, world);
        }
    };
}

test('conditional mediation is advertised as unavailable after the native result resolves', async () => {
    for (const nativeValue of [true, false]) {
        const f = fixture({ isConditionalMediationAvailable: () => Promise.resolve(nativeValue) });
        f.install();
        assert.equal(await f.PublicKeyCredential.isConditionalMediationAvailable(), false);
    }
});

test('client capabilities change only the two unsupported existing advertisements', async () => {
    const capabilityResult = Object.freeze({
        conditionalGet: true,
        hybridTransport: true,
        userVerifyingPlatformAuthenticator: true,
        conditionalCreate: true,
        relatedOrigins: true,
        immediateGet: false,
        passkeyPlatformAuthenticator: true,
        futureCapability: false
    });
    const f = fixture({ getClientCapabilities: () => Promise.resolve(capabilityResult) });
    f.install();
    assert.deepEqual(
        { ...(await f.PublicKeyCredential.getClientCapabilities()) },
        { ...capabilityResult, conditionalGet: false, hybridTransport: false }
    );
    assert.equal(capabilityResult.conditionalGet, true, 'do not mutate a native result object');
    assert.equal(capabilityResult.hybridTransport, true);
});

test('capability keys absent from the native engine are not invented', async () => {
    for (const capabilityResult of [
        { conditionalGet: true },
        { hybridTransport: true },
        { userVerifyingPlatformAuthenticator: false },
        {}
    ]) {
        const f = fixture({ getClientCapabilities: () => Promise.resolve(capabilityResult) });
        f.install();
        const result = await f.PublicKeyCredential.getClientCapabilities();
        assert.deepEqual(Object.keys(result), Object.keys(capabilityResult));
        for (const key of Object.keys(capabilityResult))
            assert.equal(
                result[key],
                ['conditionalGet', 'hybridTransport'].includes(key) ? false : capabilityResult[key]
            );
    }
});

test('all native security failures propagate unchanged, including synchronous exceptions', async () => {
    for (const name of ['isConditionalMediationAvailable', 'getClientCapabilities']) {
        const denied = new DOMException('Native policy rejection', 'SecurityError');
        let f = fixture({ [name]: () => Promise.reject(denied) });
        f.install();
        await assert.rejects(f.PublicKeyCredential[name](), (error) => error === denied);
        f = fixture({
            [name]: () => {
                throw denied;
            }
        });
        f.install();
        assert.throws(
            () => f.PublicKeyCredential[name](),
            (error) => error === denied
        );
    }
});

test('native method receivers and arguments are preserved', async () => {
    for (const name of ['isConditionalMediationAvailable', 'getClientCapabilities']) {
        let observed;
        const receiver = {},
            args = [{ opaque: true }, 'extra'];
        const f = fixture({
            [name]: function (...received) {
                observed = { receiver: this, args: received };
                return Promise.resolve(name === 'getClientCapabilities' ? {} : true);
            }
        });
        f.install();
        await Reflect.apply(f.PublicKeyCredential[name], receiver, args);
        assert.equal(observed.receiver, receiver);
        assert.deepEqual(observed.args, args);
    }
});

test('pending native queries are neither fabricated nor converted into successful answers', async () => {
    for (const name of ['isConditionalMediationAvailable', 'getClientCapabilities']) {
        let resolve,
            settled = false;
        const pending = new Promise((done) => {
            resolve = done;
        });
        const f = fixture({ [name]: () => pending });
        f.install();
        const result = f.PublicKeyCredential[name]();
        result.then(() => {
            settled = true;
        });
        await Promise.resolve();
        assert.equal(settled, false);
        resolve(name === 'getClientCapabilities' ? { conditionalGet: true } : true);
        const value = await result;
        assert.equal(name === 'getClientCapabilities' ? value.conditionalGet : value, false);
    }
});

test('credential creation, assertions, constructor and platform availability remain native', async () => {
    const f = fixture();
    const constructor = f.PublicKeyCredential;
    const create = f.credentials.create,
        get = f.credentials.get;
    const platform = f.PublicKeyCredential.isUserVerifyingPlatformAuthenticatorAvailable;
    f.install();
    assert.equal(f.world.PublicKeyCredential, constructor);
    assert.equal(f.credentials.create, create);
    assert.equal(f.credentials.get, get);
    assert.equal(f.PublicKeyCredential.isUserVerifyingPlatformAuthenticatorAvailable, platform);
    assert.equal(await platform(), true);
    const createOptions = { publicKey: { challenge: 'fixture' } },
        getOptions = { mediation: 'conditional' };
    assert.equal((await f.credentials.create(createOptions)).options, createOptions);
    assert.equal(
        (await f.credentials.get(getOptions)).options,
        getOptions,
        'do not convert conditional requests into modal ones'
    );
});

test('missing native methods and insecure contexts acquire no WebAuthn API', () => {
    const world = vm.createContext({ navigator: { credentials: {} } });
    vm.runInContext(source, world);
    assert.equal(Object.hasOwn(world, 'PublicKeyCredential'), false);
    const f = fixture();
    delete f.PublicKeyCredential.isConditionalMediationAvailable;
    delete f.PublicKeyCredential.getClientCapabilities;
    f.install();
    assert.equal(Object.hasOwn(f.PublicKeyCredential, 'isConditionalMediationAvailable'), false);
    assert.equal(Object.hasOwn(f.PublicKeyCredential, 'getClientCapabilities'), false);
});

test('installation preserves native property attributes and tolerates a locked property', async () => {
    const f = fixture();
    const before = Object.getOwnPropertyDescriptor(f.PublicKeyCredential, 'getClientCapabilities');
    Object.defineProperty(f.PublicKeyCredential, 'isConditionalMediationAvailable', {
        writable: false,
        configurable: false
    });
    f.install();
    const after = Object.getOwnPropertyDescriptor(f.PublicKeyCredential, 'getClientCapabilities');
    for (const key of ['writable', 'enumerable', 'configurable'])
        assert.equal(after[key], before[key]);
    assert.equal(
        f.PublicKeyCredential.isConditionalMediationAvailable,
        f.native.isConditionalMediationAvailable
    );
    assert.equal(
        (await f.PublicKeyCredential.getClientCapabilities()).conditionalGet,
        false,
        'one nonreplaceable property must not prevent the independent correction'
    );
});
