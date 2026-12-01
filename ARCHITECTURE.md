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

## Verification

Run `python3 scripts/ui_localization.py`, `python3 -m unittest discover -s scripts -p 'test_*.py'`,
`node scripts/test_ui_text.js`, `node scripts/test_snapshot_policy.js`, and
`node --test scripts/test_password_agent.js` (isolated-agent unit tests).
For the optional real Chromium fixture tests, run
`python3 scripts/password_agent_browser_test.py` with Playwright and Chromium
installed; native Qt and authenticator checks still require macOS.
On macOS, with the existing supported Qt SDK and Rust toolchain, run
`cargo test --locked -p oriel-core -p oriel-translation -p oriel-desktop`,
`cargo test --locked --release -p oriel-vault`,
`node --test crates/oriel-translation/tests/engine.test.mjs`, then
`bash scripts/build-macos.sh`. Run the latter with the SDK's `QMAKE` in the
same environment as the desktop tests. Review the real UI on macOS before
replacing the stable installation.
