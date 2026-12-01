# Oriel

**A customizable desktop browser from Oriel OS.**

Oriel brings together a Rust application core, a Qt Quick interface and the
Chromium engine provided by Qt WebEngine. Casement is Oriel's visual design:
a unified window frame, asymmetric tabs and a customizable four-color palette.

**v0.1.1 — Public Preview candidate.** Apple Silicon macOS is the first target.
This repository is prepared for review; a downloadable binary is not yet
approved for redistribution. Oriel has been used on an M1 Mac, but the exact
clean source candidate still requires native build and release verification.

## Features

- Casement themes and visual appearance customization, including separate
  frame, accent, tab and wallpaper controls.
- Tabs, profiles, workspaces, bookmarks, local history and downloads.
- Pane View, Reading Mode and Focus Mode.
- Private browsing with off-the-record WebEngine profiles.
- Intelligent Tab Sleeping, optional Deep Sleep and adaptive memory management.
- A local encrypted password and TOTP vault, with optional macOS Keychain
  integration.
- Offline page translation using separately downloaded Bergamot models.
- System-language UI localization: 59 locale identifiers including regional
  variants. Some translations are machine-generated; native Qt coverage varies.
- Built-in PDF viewing via Qt WebEngine.

## Build from source

The current build configuration targets macOS 14.4 or newer. The minimum
version and Intel support still need native testing. Windows builds are not
available yet.

Requirements: Apple command-line developer tools, Rust via rustup (pinned by
`rust-toolchain.toml`), Python 3.11+ for the release checks, and Node.js for the
JavaScript tests. The Qt setup script can acquire Qt 6.12.1 and Qt WebEngine
6.140.0, or use a compatible installed SDK. See the
[macOS build guide](packaging/README-macOS.md) for details.

From the repository root:

```sh
bash scripts/setup-macos.sh --build
```

For subsequent builds with the SDK installed:

```sh
bash scripts/build-macos.sh
```

The packager prints the path of a verified local application. The ZIP and its
build record are written to `dist/`; they are local test artifacts until the
separate release review is complete. Building does not replace an installed
copy of Oriel.

## macOS distribution and Gatekeeper

The initial preview has no Developer ID certificate or Apple notarization.
An ad-hoc signature is not an Apple-verified distribution. If a reviewed
binary is made available, download it only from the project's official
release page and compare its SHA-256 digest with the published checksum.

If macOS reports that it cannot verify the developer, and you have independently
decided to trust the exact download, Apple's per-app opening procedure is:

1. Extract the archive and move the application into Applications.
2. Attempt to open the app and dismiss the warning.
3. Go to System Settings > Privacy & Security, select **Open Anyway** if
   available, and review the confirmation.

Do not globally disable Gatekeeper, remove quarantine attributes, override a
malware or damaged-app warning, or change managed-device policies. If the
per-app exception is unavailable, build from reviewed source instead.
A SHA-256 checksum does not authenticate the publisher.

[Apple's guidance](https://support.apple.com/en-us/102445).

## Development

| Component | Responsibility |
| --- | --- |
| `crates/oriel-core` | Browser state, tabs, navigation, profiles and storage |
| `crates/oriel-desktop` | Rust–Qt bridge, platform integration and desktop services |
| `crates/oriel-vault` | Encrypted vault and TOTP |
| `crates/oriel-translation` | Offline translation service and model cache |
| `qml/` | Interface, Casement components and UI catalogs |
| `scripts/` | SDK setup, packaging, validation and release checks |

See [Architecture](ARCHITECTURE.md) for module ownership and invariants.

Portable checks:

```sh
python3 scripts/ui_localization.py
python3 -m unittest discover -s scripts -p 'test_*.py'
node scripts/test_ui_text.js
node scripts/test_snapshot_policy.js
node scripts/test_memory_policy.js
node --test crates/oriel-translation/tests/engine.test.mjs
```

The final Node test requires optional verified model fixtures for real WASM
inference. See the [translation module guide](crates/oriel-translation/README.md).
Native Rust, Qt, security and packaging checks are described in the
[release checklist](RELEASE-READINESS.md).

## Privacy and security

Browser state and ordinary site storage are local, but not all encrypted by
Oriel. The separate vault uses authenticated encryption. Private browsing is
not anonymity. Websites and the selected search provider receive network
requests; translation models may be downloaded with user approval, and
translation inference is local.

This is a preview, not a security-certified browser. Use test accounts for
sensitive workflows until broader independent review is complete.
See [privacy notes](PRIVACY.md) and [security policy](SECURITY.md).
Do not include credentials, private URLs, browsing history or vault files
in public bug reports.

## License

Original Oriel code and documentation are intended to be released under the
[MIT license](LICENSE), subject to rights-holder confirmation. Qt, Chromium,
adapted Qt style files, Bergamot and other third-party components have their
own terms. Artwork is not automatically MIT-licensed. Preserve all upstream
notices and see [third-party and release notices](ORIEL-RELEASE-NOTICES.md).

Source and binary redistribution require the applicable rights and corresponding
source review. No completed legal or independent security review is claimed.
