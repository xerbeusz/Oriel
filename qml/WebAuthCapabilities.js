.pragma library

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
var source = "(() => {\n  'use strict';\n  const credential = globalThis.PublicKeyCredential;\n  if (typeof credential !== 'function') return;\n  const apply = Reflect.apply, then = Promise.prototype.then;\n  const descriptor = Object.getOwnPropertyDescriptor, define = Object.defineProperty;\n  const hasOwn = Object.prototype.hasOwnProperty;\n\n  function wrap(name, transform) {\n    const property = descriptor(credential, name);\n    if (!property || typeof property.value !== 'function') return;\n    const native = property.value;\n    const value = { [name](...args) {\n      // Invoke the engine first: receiver checks, policy errors, rejections and\n      // pending queries retain their native behavior. Only success is masked.\n      return apply(then, apply(native, this, args), [transform]);\n    } }[name];\n    try { define(credential, name, { ...property, value }); }\n    catch (_) { /* A nonreplaceable native property must not break the page. */ }\n  }\n\n  wrap('isConditionalMediationAvailable', () => false);\n  wrap('getClientCapabilities', capabilities => {\n    if (!capabilities || typeof capabilities !== 'object') return capabilities;\n    const result = { ...capabilities };\n    // Do not invent capabilities omitted by this engine or modify other flags.\n    for (const key of ['conditionalGet', 'hybridTransport']) {\n      if (apply(hasOwn, capabilities, [key])) result[key] = false;\n    }\n    return result;\n  });\n})();"
