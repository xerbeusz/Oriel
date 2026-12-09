# Oriel architecture

The desktop application is a Qt Quick / Qt WebEngine shell around a Rust state
machine. The existing public command names, JSON snapshots, persisted data
schema, native bridge signatures, and resource URLs are unchanged by this split.

## Ownership

| Location | Responsibility |
| --- | --- |
| `crates/oriel-core/src/lib.rs` | Owns the current document, active profile, snapshot and storage worker. |
| `crates/oriel-core/src/commands.rs` | Routes commands and owns the single revision/persistence boundary. |
| `crates/oriel-core/src/tabs.rs` | Tab lifecycle, navigation events, pane layout. |
| `crates/oriel-core/src/library.rs` | Bookmarks, history and local suggestions. |
| `crates/oriel-core/src/profiles.rs` | Profiles and workspaces. |
| `crates/oriel-core/src/navigation.rs` | Allowed URL policy and search normalization. |
| `crates/oriel-core/src/settings.rs`, `validation.rs`, `arguments.rs` | Settings, document invariants and JSON argument validation. |
| `crates/oriel-desktop/src/backend.rs` | CXX-Qt bridge, initialization, dispatch and shutdown. |
| `crates/oriel-desktop/src/backend/` | Vault request authorization/delivery, document identity and translation lifecycle. |
| `crates/oriel-desktop/src/services.rs` | Bounded vault worker, epoch invalidation and idle timeout. |
| `crates/oriel-desktop/src/services/` | Vault operations and isolated-world credential scripts. |
| `crates/oriel-desktop/cpp/platform.cpp` | Qt application setup and native lifecycle dispatch. |
| `crates/oriel-desktop/cpp/platform_keychain.cpp` | Existing macOS Keychain implementation and unsupported-platform fallback. |
| `crates/oriel-desktop/cpp/ui_sound.mm` | One lazily loaded AppKit sound, reused for explicit interface feedback. |
| `crates/oriel-desktop/cpp/extensions.cpp` | One native extension adapter per persistent Qt profile; verified store downloads and remembered enable choices. |
| `qml/BrowserProfile.qml` | Final profile construction and a scoped view of the existing tab registry for Chromium APIs. |
| `qml/ExtensionsPopup.qml` | Extension installation, permission review and one lazily loaded action popup. |
| `engine/patches/` | Pinned Qt/Chromium changes for native extension APIs, permissions and signed packages. |
| `qml/Main.qml` | Application window and live surface coordination. |
| `qml/BrowserPreferences.qml` | Existing persistent appearance/preferences schema. |
| `qml/SnapshotPolicy.js` | Pure comparisons that decide whether the tab strip or pane layout needs updating. |
| `crates/oriel-vault`, `crates/oriel-translation` | Independent encrypted-vault and offline-translation implementations. |

## Contracts to preserve

- A command changes the in-memory document first; the existing storage worker
  persists it and `flush` is the durability barrier. A failed operation must not
  be turned into a successful operation by the refactor.
- Private history, profile/container isolation and the vault epoch checks stay
  at the same boundaries. Moving the functions does not broaden permissions.
- The CXX-Qt bridge and existing QML resource aliases are stable. Do not move
  generated bridge declarations into the implementation modules.
- Appearance preferences retain the `BrowserAppearance` QSettings category and
  the same names/defaults. UI translations remain data, not code.
- Windows still needs a native build, packaging and platform credential backend.
  The existing non-macOS credential fallback remains disabled, not a substitute.

## Interface feedback and settings

`SettingsPage.qml` owns section selection. Its Personalization loader creates
one inline Studio only while that section is active; leaving it cancels preview
edits. Section links reuse `NavItem`, and groups are flat headings and rows.
`Main.qml` owns the current notification scope. `NotificationStore.qml` retains
at most 30 in-memory messages; the popup creates list delegates only while open.
Password offers stay in their validating controller, outside message history.

`BrowserPreferences.qml` persists `uiSoundsEnabled`. The single QML playback
entry returns before native audio when disabled. User action handlers opt in;
website actions and ordinary state updates do not play feedback. Gradient drags
commit once on release. macOS reuses one original 240 ms PCM sample through
AppKit, without a new dependency or playback queue. Other platforms remain
silent. See `assets/ui-feedback.md` and `docs/interface-refinement.md`.

## Extensions and the engine

Rust still owns tabs and selection. Each `TabSurface` gets a monotonic numeric
extension ID for its lifetime; UUIDs remain the core's tab IDs. `BrowserProfile`
reads those existing surfaces and dispatches existing core commands. It never
keeps a second tab model. Missing, foreign-profile and private records cannot be
returned through its delegate. New background tabs use the existing `new_tab`
command with `active:false`, so creation does not briefly steal selection.

Chromium owns workers, extension action state, permissions and storage. The
native bridge only forwards scoped requests and actual changes. There is no
page-world `chrome.*` emulation, extra polling or background QML web view.
`storage.sync` has its own persistent local namespace and standard quotas; no
Google account or cross-device synchronization is implemented.

Profile construction uses `WebEngineProfilePrototype.instance()` after component
completion. Storage names are unchanged, so existing cookies and sessions keep
their paths. Private profiles remain in memory and do not attach an extension
manager. Action popup views capture their profile and tab; switching either
releases the view instead of rebinding it to another profile.

The engine patches and native verification contract are described in
`engine/README.md`. A verified SDK is reused by content identity, not merely its
Qt version. The installed app is still replaced only after the existing signed
candidate build and runtime gates succeed.

## Authentication

`PasswordAgent.js` and the bundled `FathomLoginModel.js` form one isolated-world
detector for login capture, automatic filling, the native account chooser and
the vault's explicit **Fill** button. Fathom ranks field metadata locally;
explicit autocomplete attributes, form ownership, origin checks, OTP exclusions
and ambiguity checks constrain the result. The model does not receive passwords.
Readable account identity and writable username inputs are separate: a readonly
or scrolled-out username can identify a submitted login, but a different stored
account must never fill its password into that form.

OTP metadata uses one bounded classifier at target selection, capture, fill
revalidation and completion monitoring. Masking a security/one-time/recovery
code as `type=password` does not make it a reusable password. A separate
capture-only target supports explicit `autocomplete=new-password`: one new
field, or two equal, trusted-edited confirmation fields, with at most one
explicit current-password field. It captures the new value and never fills
stored credentials into new/confirmation fields. Hidden identity values are
not trusted. Capture may retain an unambiguous, trusted-edited password without
an account identity. After completion evidence, the native prompt requires the
user to enter and confirm the account before any vault inspection; saving still
requires a separate action. New-password forms never inherit a staged username.
Automatic and manual filling keep their existing ambiguity checks.

The renderer receives a short native activation lease. Capture starts after the
DOM is parsed, even if an auxiliary frame is still loading; stored credentials
are not requested or filled until loading has finished. Trusted submissions
reach `LoginSaveOffer.qml` through the main-frame WebChannel or a native frame
scan. A bounded, same-origin main-document handoff supports POST redirects and
identifier-first login. A save offer still requires the login form/error/OTP
checks to pass and the user to confirm in native UI. This is a conservative
heuristic, not a server-authentication oracle.

A same-origin child can synchronously relay its submission to the isolated top
agent and its existing channel, before child navigation or removal. Normal SOP
enforces access; page-world scripts cannot see this function. Native acceptance
requires the exact previously scanned document, scope and origin under a
3.5-second lease. At most 24 document records and one renderer-side submission
awaiting channel startup are retained, with a ten-second submission limit.
The existing scan and lease expiry perform cleanup; no extra polling is added.
Capture also works through a foreign-origin intermediate ancestor when the
submitting child and top document share an origin. Autofill's ancestor-chain
restriction is unchanged.

An already accepted main-document submission can continue through native HTTPS
redirects and form submissions across origins (including mixed OIDC/SAML broker
flows). Qt's `hasFormData` denotes form submission, including GET, rather than
proving an HTTP method; password capture still rejects GET and foreign-origin
password actions. The original credential origin, identity and 120-second
expiry remain fixed. A separate completion origin binds native inspection and
save to the current tab. Each hop retires document leases, scans, fill replies
and username hints. The destination must commit a verified native main frame,
finish loading and pass the existing stable form/error/OTP checks. Link, typed,
back, reload and unclassified navigation clear the offer. An absent candidate
cannot be reconstructed from a late source callback after crossing origins.

Native QML and Rust independently validate the active profile, tab, container
and HTTPS origin. Document nonce, form identity, scope token, vault epoch and
live-field checks reject stale operations. Explicit vault filling selects only
record metadata first, resolves the live form with the shared detector and then
requests that account's secret. Its intent expires after ten seconds. Private
tabs allow this explicit, same-origin fill only; automatic account discovery,
filling and capture remain disabled. The former independent DOM filling script
and its `fill`/`autofill` service actions have been removed.

Vault encryption and macOS Keychain unlocking remain separate from page-form
detection. Startup now requests vault status even when Keychain auto-unlock was
not selected. `--oriel-auth-debug` emits static `ORIEL_AUTH` event codes only,
without account names, passwords, URLs or page text.

WebAuthn remains owned by Chromium/Qt and the authenticator, independently of
password-vault entries. `WebAuthDialog.qml` handles discovery, account selection,
PIN setup/change/challenge, retries and cancellation. Qt's request metadata is
snapshotted on every state notification because its PIN/account/failure
properties are declared `CONSTANT`, including repeated PIN states. Navigation
or replacement of the requesting view cancels the bound request.

`ClientCertificateDialog.qml` handles Qt's native TLS client identity request.
It shows the exact requesting HTTPS host/port and offered certificate metadata;
selection requires an explicit user action in the bound tab/profile/container.
Cancellation or context loss continues without an identity. Private keys stay
with Qt's system/provider integration and never enter QML, the page or the vault.
The native fixture verifies an actual client-authenticated TLS connection with
an ephemeral in-memory certificate, cancellation and tab switching. Physical
smartcards, vendor middleware and macOS certificate providers require separate
device testing.

Script-close requests only close child tabs recorded by Main's accepted,
user-initiated new-window path. The exact surface/view and profile/container/
private tuple must still match. Ordinary and restored tabs cannot gain this
authority. Closing an active child restores its surviving opener in the same
workspace; no credential state is transferred between tabs.

`WebAuthCapabilities.js` runs at document creation in the page world, including
subframes. It corrects Chromium's inherited Chrome capability advertisements:
conditional mediation, and existing `conditionalGet`/`hybridTransport` flags,
resolve to false because this Qt adapter has no corresponding UI. The native
queries still run first and keep their security failures and pending behavior.
Credential creation/assertion and platform-authenticator detection remain native.
This compatibility guard does not implement the missing authentication paths.

### Known engine and verification boundaries

- Qt WebChannel transports messages from the primary main frame only. The
  isolated same-origin relay repairs child POST navigation and removal; its
  native regression now must pass. A foreign-origin child that disappears
  before a native scan still lacks this transport. Main-document navigation
  retires child relay authority, so an iframe targeting `_top` is not guaranteed
  to deliver a queued submission. Neither credential-bearing DOM/`postMessage`
  nor CSP-bypassing custom network routes are used to bridge these gaps.
- Stock Qt's WebAuthn integration is not a complete macOS passkey provider.
  Its native delegate does not configure Touch ID or expose the transport and
  account-preselection flow needed for all discoverable/phone-authentication
  paths. A virtual CTAP2 authenticator verifies registration and authentication
  with an explicit credential ID, including the assertion signature; it does
  not establish physical-key, Touch ID, iCloud or QR support.
  Discoverable authentication with an empty credential allowlist currently
  stalls in the native fixture without an account-selection event and is kept
  as an explicit expected failure.
- System passkeys for arbitrary websites require a native browser integration
  with Apple's managed
  [`com.apple.developer.web-browser.public-key-credential` entitlement](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.web-browser.public-key-credential).
  Adding a plist key alone does not grant that capability. The relevant engine
  code is Qt's
  [WebAuthn delegate](https://github.com/qt/qtwebengine/blob/6.140/src/core/authenticator_request_client_delegate_qt.cpp)
  and Chromium's
  [default platform delegate](https://github.com/qt/qtwebengine-chromium/blob/14793d9e645e40a96c789d5dd73784a019c2b761/chromium/content/public/browser/web_authentication_delegate.cc).
  Apple's current request process requires an organization Developer account
  and approval of the managed capability; a local ad hoc signature cannot grant it.
- Closed shadow roots and username handoff across origins remain outside this
  DOM capture path. Password-only/reset capture can instead request explicit
  account identity in native UI; blank-username vault records are not created.
  HTTP/proxy
  authentication uses Qt's separate native dialog and is not stored by the HTML
  password agent. A provider window that closes before the native save offer
  completes does not transfer its pending password to the opener.
- New authentication UI messages have Polish and English text. Other existing
  locale catalogs preserve their translations and use explicit English
  fallbacks for these newly introduced messages. The two native identity-entry
  messages are translated in all 59 catalogs.

## Verification

Run `python3 scripts/ui_localization.py`, `python3 -m unittest discover -s scripts -p 'test_*.py'`,
`node scripts/test_ui_text.js`, `node scripts/test_snapshot_policy.js`, and
`node --test scripts/test_password_agent.js scripts/test_login_offer.js scripts/test_identity_offer.js scripts/test_login_accounts.js scripts/test_manual_fill.js scripts/test_vault_startup.js scripts/test_webauth_dialog.js scripts/test_webauth_capabilities.js scripts/test_client_certificate.js scripts/test_window_requests.js`
(production agent/controller handler tests).
For the optional real Chromium fixture tests, run
`python3 scripts/password_agent_browser_test.py` with Playwright and Chromium
installed.

The optional native tests run with PySide6/Qt WebEngine 6.12.1 and OpenSSL:

```sh
python3 scripts/password_offer_qt_test.py
python3 scripts/password_identity_qt_test.py
python3 scripts/client_certificate_qt_test.py
python3 scripts/webauthn_qt_test.py
```

The WebAuthn test additionally requires `websockets` and `cryptography`. On a
headless host set `QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software`. Both
suites use ephemeral local HTTPS fixtures and synthetic accounts. The password
test loads the production agent, controller, WebChannel and popup, with an
in-memory vault stub; it does not exercise the complete Rust desktop backend or
the complete Main/TabSurface application. The WebAuthn test enables CDP only on
a temporary localhost port to control a virtual authenticator. It does not
enable remote debugging in the application.

To connect the native browser fixture to the actual encrypted Rust vault, build
the optional adapter and run its integration suite:

```sh
cargo build --locked --manifest-path scripts/auth_backend_probe/Cargo.toml
python3 scripts/password_vault_qt_test.py
python3 scripts/password_identity_qt_test.py RealVaultIdentityTests.test_native_identity_persists_encrypted_and_survives_restart
```

This verifies consent, real inspect/save/update operations, both encrypted disk
copies, process restart, wrong/correct master passwords and manual/automatic
insertion into real page fields. The adapter directly compiles the production
context guards, operations, fill-script generator and vault crate. Its JSON-lines
transport and app snapshot still replace the CXX-Qt worker and Main; Keychain is
explicitly unavailable in the adapter. See
[`scripts/auth_backend_probe/README.md`](scripts/auth_backend_probe/README.md).

With the complete supported Qt C++ SDK (including its QtTest QML module), Rust
and OpenSSL available, the complete application can be exercised as well:

```sh
python3 scripts/full_app_auth_qt_test.py --work-dir /absolute/new/test-directory
```

This copies tracked working sources, replaces only the package-smoke entry with
an in-process QtTest driver, and builds an isolated test executable. Actual Main,
TabSurface, CXX-Qt, worker and vault code are unchanged. The fixture uses trusted
native keyboard/mouse events and local HTTPS; an ephemeral CA is trusted only
by its test WebEngine profile through Qt's normal profile API. It does not
override certificate errors or weaken Chromium startup checks. The test checks
native Save consent, the actual vault page's Fill button, automatic filling,
locking, wrong/correct master passwords, capability injection, the POST count
and encrypted files. Existing development executables are preserved. A required
success marker makes a failed QtTest assertion fail the driver even if the
application engine itself returns exit code zero. This remains a synthetic
local-site test and does not establish macOS Keychain or physical passkey support.

On macOS, with the existing supported Qt SDK and Rust toolchain, run
`cargo test --locked -p oriel-core -p oriel-translation -p oriel-desktop`,
`cargo test --locked --release -p oriel-vault`,
`node --test crates/oriel-translation/tests/engine.test.mjs`, then
`bash scripts/build-macos.sh`. Run the latter with the SDK's `QMAKE` in the
same environment as the desktop tests. Review the real UI on macOS before
replacing the stable installation.
