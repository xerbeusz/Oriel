// Qt's current WebAuthn adapter has no conditional-account-selection or hybrid
// transport UI. Chromium's capability defaults describe Chrome's UI instead.
// This document-start MainWorld guard changes only those advertisements; native
// credential ceremonies, platform availability and security errors stay native.
// Remove the respective guard when the Qt adapter actually supports that path.
// Sources (Qt WebEngine 6.140, used with this project's Qt 6.12.1 build):
// https://github.com/qt/qtwebengine/blob/6.140/src/core/authenticator_request_client_delegate_qt.cpp
// https://github.com/qt/qtwebengine/blob/6.140/src/core/authenticator_request_dialog_controller.cpp
// https://github.com/qt/qtwebengine-chromium/blob/14793d9e645e40a96c789d5dd73784a019c2b761/chromium/content/browser/webauth/authenticator_common_impl.cc
// https://doc.qt.io/qtwebengine/qml-qtwebengine-webenginewebauthuxrequest.html

(() => {
    'use strict';
    const credential = globalThis.PublicKeyCredential;
    if (typeof credential !== 'function') return;
    const apply = Reflect.apply,
        then = Promise.prototype.then;
    const descriptor = Object.getOwnPropertyDescriptor,
        define = Object.defineProperty;
    const hasOwn = Object.prototype.hasOwnProperty;

    function wrap(name, transform) {
        const property = descriptor(credential, name);
        if (!property || typeof property.value !== 'function') return;
        const native = property.value;
        const value = {
            [name](...args) {
                // Invoke the engine first: receiver checks, policy errors, rejections and
                // pending queries retain their native behavior. Only success is masked.
                return apply(then, apply(native, this, args), [transform]);
            }
        }[name];
        try {
            define(credential, name, { ...property, value });
        } catch (_) {
            /* A nonreplaceable native property must not break the page. */
        }
    }

    wrap('isConditionalMediationAvailable', () => false);
    wrap('getClientCapabilities', (capabilities) => {
        if (!capabilities || typeof capabilities !== 'object') return capabilities;
        const result = { ...capabilities };
        // Do not invent capabilities omitted by this engine or modify other flags.
        for (const key of ['conditionalGet', 'hybridTransport']) {
            if (apply(hasOwn, capabilities, [key])) result[key] = false;
        }
        return result;
    });
})();
