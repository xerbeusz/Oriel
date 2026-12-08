// Execute production WebAuthn dialog handlers against native-request fixtures.
// These tests never generate credentials or replace Chromium's WebAuthn checks.
'use strict';
const assert = require('node:assert/strict');
const { test } = require('node:test');
const fs = require('node:fs');
const path = require('node:path');
const source = fs.readFileSync(path.join(__dirname, '../qml/WebAuthDialog.qml'), 'utf8');
function production(name) {
    const start = source.indexOf('    function ' + name + '(');
    const end = source.indexOf('\n    }', start);
    assert.ok(start >= 0 && end > start, 'missing production function ' + name);
    return new Function(
        'env',
        'args',
        'with(env){return (' + source.slice(start, end + 6).trim() + ')(...args)}'
    );
}
const State = {
    NotStarted: 0,
    SelectAccount: 1,
    CollectPin: 2,
    FinishTokenCollection: 3,
    RequestFailed: 4,
    Cancelled: 5,
    Completed: 6,
    Discovery: 7
};
const Reason = { Set: 0, Change: 1, Challenge: 2 };
const PinError = {
    NoError: 0,
    InternalUvLocked: 1,
    WrongPin: 2,
    TooShort: 3,
    InvalidCharacters: 4,
    SameAsCurrentPin: 5
};
const Failure = Object.fromEntries(
    [
        'Timeout',
        'KeyNotRegistered',
        'KeyAlreadyRegistered',
        'SoftPinBlock',
        'HardPinBlock',
        'AuthenticatorRemovedDuringPinEntry',
        'AuthenticatorMissingResidentKeys',
        'AuthenticatorMissingUserVerification',
        'AuthenticatorMissingLargeBlob',
        'NoCommonAlgorithms',
        'StorageFull',
        'UserConsentDenied',
        'WinUserCancelled'
    ].map((name, index) => [name, index])
);
// Qt's translated strings support positional arguments.
if (!String.prototype.arg)
    Object.defineProperty(String.prototype, 'arg', {
        value(value) {
            return this.replace(/%\d/, String(value));
        }
    });
function nativeRequest(state = State.CollectPin, reason = Reason.Challenge) {
    return {
        state,
        pinRequest: { reason, error: PinError.NoError, minPinLength: 4, remainingAttempts: -1 },
        relyingPartyId: 'fixture.test',
        userNames: ['first@example.invalid', 'second@example.invalid'],
        requestFailureReason: Failure.Timeout,
        calls: [],
        cancel() {
            this.calls.push(['cancel']);
            this.state = State.Cancelled;
        },
        retry() {
            this.calls.push(['retry']);
        },
        setPin(value) {
            this.calls.push(['pin', value]);
        },
        setSelectedAccount(value) {
            this.calls.push(['account', value]);
        }
    };
}
function fixture(value = nativeRequest()) {
    const view = { url: 'https://fixture.test/login' };
    const env = {
        request: null,
        boundView: null,
        boundAddress: '',
        boundProfile: '',
        boundContainer: '',
        boundPrivate: false,
        responding: false,
        contextAllowed: true,
        pinDetails: null,
        accountNames: [],
        failureReason: -1,
        app: { active: true, originForUrl: (url) => new URL(url).origin },
        pageSurface: {
            webView: view,
            tabState: { profile_id: 'profile', container_id: 'default', private: false }
        },
        pin: { text: '', visible: true, forceActiveFocus() {} },
        pinConfirmation: { text: '', forceActiveFocus() {} },
        dialog: {
            visible: false,
            open() {
                this.visible = true;
            },
            close() {
                this.visible = false;
            }
        },
        Qt: { callLater() {} },
        qsTranslate: (_, text) => text,
        WebEngineWebAuthUxRequest: {
            WebAuthUxState: State,
            PinEntryReason: Reason,
            PinEntryError: PinError,
            RequestFailureReason: Failure
        }
    };
    env.controller = env;
    Object.defineProperty(env, 'requestState', {
        get: () => (env.request ? env.request.state : -1)
    });
    for (const match of source.matchAll(/^    function (\w+)\(/gm)) {
        const name = match[1];
        env[name] = (...args) => production(name)(env, args);
    }
    env.begin(value);
    env.native = value;
    return env;
}

test('setting or changing a security-key PIN requires matching confirmation before sending', () => {
    for (const reason of [Reason.Set, Reason.Change]) {
        const env = fixture(nativeRequest(State.CollectPin, reason));
        env.pin.text = '123456';
        env.sendPin();
        assert.deepEqual(env.native.calls, [], 'a new authenticator PIN must be confirmed');
        env.pinConfirmation.text = '654321';
        env.sendPin();
        assert.deepEqual(env.native.calls, [], 'different PINs must not be sent');
        env.pinConfirmation.text = '123456';
        env.sendPin();
        env.sendPin();
        assert.deepEqual(env.native.calls, [['pin', '123456']]);
        assert.equal(env.pin.text, '');
        assert.equal(env.pinConfirmation.text, '');
        assert.equal(env.responding, true);
    }
});

test('an existing PIN challenge sends once without asking for confirmation', () => {
    const env = fixture();
    env.pin.text = '1234';
    env.sendPin();
    env.sendPin();
    assert.deepEqual(env.native.calls, [['pin', '1234']]);
    assert.equal(env.pin.text, '');
});

test('PIN validation follows Chromium UTF-8 limits instead of UTF-16 string length', () => {
    for (const value of ['🦊🐱', '🦊'.repeat(16), '123\ud800', '1234\0']) {
        const env = fixture();
        env.pin.text = value;
        env.sendPin();
        assert.deepEqual(env.native.calls, [], 'invalid PIN must stay out of the authenticator');
    }
    const env = fixture();
    env.native.pinRequest.minPinLength = 8;
    env.refresh();
    env.pin.text = 'éééé';
    env.sendPin();
    assert.deepEqual(
        env.native.calls,
        [['pin', 'éééé']],
        'four code points and eight UTF-8 bytes satisfy the native rule'
    );
});

test('a repeated PIN state clears submitted secrets and displays native error and attempts', () => {
    const env = fixture();
    env.pin.text = '1234';
    env.sendPin();
    env.pinConfirmation.text = 'old secret';
    env.native.pinRequest.error = PinError.WrongPin;
    env.native.pinRequest.remainingAttempts = 2;
    env.refresh();
    assert.equal(env.responding, false);
    assert.equal(env.pin.text, '');
    assert.equal(env.pinConfirmation.text, '');
    assert.match(env.pinErrorMessage(), /PIN/);
    assert.match(env.pinAttemptsMessage(), /2/);
    env.pin.text = '4321';
    env.sendPin();
    assert.deepEqual(env.native.calls, [
        ['pin', '1234'],
        ['pin', '4321']
    ]);
});

test('PIN setup and change have distinct prompts and ignore inapplicable retry counts', () => {
    const prompts = [];
    for (const reason of [Reason.Set, Reason.Change, Reason.Challenge]) {
        const env = fixture(nativeRequest(State.CollectPin, reason));
        env.native.pinRequest.remainingAttempts = 3;
        env.refresh();
        prompts.push(env.pinPrompt());
        assert.equal(!!env.pinAttemptsMessage(), reason === Reason.Challenge);
    }
    assert.equal(new Set(prompts).size, 3);
});

test('discovery and token verification provide distinct visible instructions', () => {
    const env = fixture(nativeRequest(State.Discovery));
    const discovery = env.statusMessage();
    assert.ok(discovery.length > 10);
    assert.equal(env.waitingForAuthenticator(), true);
    env.native.state = State.FinishTokenCollection;
    env.refresh();
    assert.notEqual(env.statusMessage(), discovery);
    assert.equal(env.waitingForAuthenticator(), true);
    env.native.state = State.SelectAccount;
    env.refresh();
    assert.equal(env.waitingForAuthenticator(), false);
});

test('failure messages preserve the actionable native reason; retry is explicit and single-shot', () => {
    const env = fixture(nativeRequest(State.RequestFailed));
    const messages = [];
    for (const reason of [
        Failure.Timeout,
        Failure.SoftPinBlock,
        Failure.HardPinBlock,
        Failure.AuthenticatorMissingResidentKeys,
        Failure.StorageFull
    ]) {
        env.native.requestFailureReason = reason;
        env.refresh();
        messages.push(env.failureMessage());
    }
    assert.equal(new Set(messages).size, messages.length);
    assert.ok(messages.every((message) => message.length > 10));
    assert.deepEqual(env.native.calls, []);
    env.retry();
    env.retry();
    assert.deepEqual(env.native.calls, [['retry']]);
});

test('each native state signal snapshots metadata declared CONSTANT by Qt, including same-state retries', () => {
    const env = fixture(nativeRequest(State.Discovery));
    assert.equal(env.pinDetails, null);
    assert.deepEqual(env.accountNames, []);
    env.native.state = State.CollectPin;
    env.refresh();
    const first = env.pinDetails;
    assert.equal(first.error, PinError.NoError);
    env.native.pinRequest.error = PinError.WrongPin;
    env.native.pinRequest.remainingAttempts = 2;
    env.refresh();
    assert.notEqual(env.pinDetails, first, 'a repeated CollectPin must notify QML bindings');
    assert.equal(first.error, PinError.NoError, 'the previous UI snapshot must not mutate');
    assert.equal(env.pinDetails.error, PinError.WrongPin);
    env.native.state = State.SelectAccount;
    env.refresh();
    assert.deepEqual(env.accountNames, env.native.userNames);
    env.native.userNames.push('third@example.invalid');
    env.refresh();
    assert.equal(env.accountNames.length, 3);
    env.native.state = State.RequestFailed;
    env.native.requestFailureReason = Failure.StorageFull;
    env.refresh();
    assert.equal(env.failureReason, Failure.StorageFull);
    env.cancel();
    assert.equal(env.pinDetails, null);
    assert.deepEqual(env.accountNames, []);
    assert.equal(env.failureReason, -1);
});

test('account choice is limited to the engine-provided list and sent only once', () => {
    const env = fixture(nativeRequest(State.SelectAccount));
    env.choose('foreign@example.invalid');
    assert.deepEqual(env.native.calls, []);
    env.choose(env.native.userNames[1]);
    env.choose(env.native.userNames[0]);
    assert.deepEqual(env.native.calls, [['account', 'second@example.invalid']]);
});

test('new navigation, profile, container or private context cancels and clears the pending PIN', () => {
    for (const change of [
        (env) => {
            env.pageSurface.webView.url += '/next';
        },
        (env) => {
            env.pageSurface.tabState.profile_id = 'other';
        },
        (env) => {
            env.pageSurface.tabState.container_id = 'other';
        },
        (env) => {
            env.pageSurface.tabState.private = true;
        },
        (env) => {
            env.contextAllowed = false;
        }
    ]) {
        const env = fixture();
        env.pin.text = '1234';
        env.pinConfirmation.text = '1234';
        change(env);
        env.sendPin();
        env.refresh();
        assert.deepEqual(env.native.calls, [['cancel']]);
        assert.equal(env.request, null);
        assert.equal(env.dialog.visible, false);
        assert.equal(env.pin.text, '');
        assert.equal(env.pinConfirmation.text, '');
    }
});

test('replacing the native view cancels immediately through its production property handler', () => {
    const env = fixture();
    env.pageSurface.webView = { url: env.boundAddress };
    const handler = source.match(/^    onContextViewChanged:[ \t]*([^\r\n]*(?:\r?\n[ \t]{8,}[^\r\n]*)*)/m);
    assert.ok(
        handler,
        'view replacement must be observed even if the URL and profile stay the same'
    );
    new Function('env', 'with(env){' + handler[1] + '}')(env);
    assert.deepEqual(env.native.calls, [['cancel']]);
    assert.equal(env.request, null);
});

test('completed and cancelled requests close and wipe UI without sending another cancel', () => {
    for (const state of [State.Completed, State.Cancelled]) {
        const env = fixture();
        env.pin.text = '1234';
        env.pinConfirmation.text = '1234';
        env.native.state = state;
        env.refresh();
        env.cancel();
        assert.equal(env.request, null);
        assert.equal(env.dialog.visible, false);
        assert.equal(env.pin.text, '');
        assert.equal(env.pinConfirmation.text, '');
        assert.deepEqual(env.native.calls, []);
    }
});

test('a second request cannot replace an outstanding request', () => {
    const env = fixture();
    const second = nativeRequest(State.SelectAccount);
    env.begin(second);
    assert.equal(env.request, env.native);
    assert.deepEqual(env.native.calls, []);
    assert.deepEqual(second.calls, [['cancel']]);
});

test('inactive UI cannot submit a PIN, account choice or retry but preserves an OS prompt session', () => {
    for (const [state, act] of [
        [
            State.CollectPin,
            (env) => {
                env.pin.text = '1234';
                env.sendPin();
            }
        ],
        [State.SelectAccount, (env) => env.choose(env.native.userNames[0])],
        [State.RequestFailed, (env) => env.retry()]
    ]) {
        const env = fixture(nativeRequest(state));
        env.app.active = false;
        act(env);
        assert.deepEqual(env.native.calls, []);
        assert.equal(env.request, env.native);
    }
});

test('an insecure or unavailable page rejects a new native request', () => {
    for (const change of [
        (env) => {
            env.pageSurface.webView.url = 'http://fixture.test/login';
        },
        (env) => {
            env.contextAllowed = false;
        },
        (env) => {
            env.app.active = false;
        }
    ]) {
        const env = fixture();
        env.cancel();
        change(env);
        const value = nativeRequest();
        env.begin(value);
        assert.equal(env.request, null);
        assert.deepEqual(value.calls, [['cancel']]);
    }
});
