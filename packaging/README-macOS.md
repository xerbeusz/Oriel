# Building Oriel on macOS

The first target is Apple Silicon. The configuration targets macOS 14.4+;
the minimum version and Intel builds still require testing.

## Requirements

- Apple developer command-line tools (Xcode 16 / macOS 15 SDK or newer).
- Rust via rustup, with the toolchain pinned in `rust-toolchain.toml`.
- Python 3.10+ for SDK setup; Python 3.11+ for the release audit.
- Qt 6.12.x, with Qt Quick, QML, Quick Controls, WebChannel, Positioning,
  Shader Tools, SerialPort and a compatible Qt WebEngine installation.
- Node.js for JavaScript regression tests.

Use the same SDK for `qmake` and `macdeployqt`. The setup script first looks
for an existing compatible SDK; otherwise it obtains Qt 6.12.1 and
Qt WebEngine 6.140.0 in `.build-tools/Qt`. The first setup needs a network
connection. Do not commit the downloaded SDK.

## Build

```sh
bash scripts/setup-macos.sh --build
```

With the SDK already available:

```sh
bash scripts/build-macos.sh
```

Use `QMAKE` to select an installed SDK explicitly if required:

```sh
QMAKE="$PWD/.build-tools/Qt/6.12.1/macos/bin/qmake" bash scripts/build-macos.sh
```

The builder validates the SDK and catalogs, compiles the native Rust program,
deploys the required Qt frameworks, QML modules and Chromium resources, signs
the bundle, archives it and verifies a relocated copy without using the
external SDK. A runtime smoke check is included; it does not replace a
manual security or visual review.

The exact output application path is printed by the packager. For a normal
local build the verified copy is placed under `~/Applications/Oriel Builds/`;
in CI it is placed under the Oriel build cache. Open the path printed by the
builder. Existing applications are not overwritten by this build command.

The build artifacts are uniquely named:

- `dist/Oriel-Browser-macOS-<arch>-<build-id>.zip`
- `dist/Oriel-Browser-macOS-<arch>-<build-id>.build.json`

The build record includes the SHA-256, architecture and scope of verification.
It also includes local paths, so review/redact it before public sharing.

## Signing and release

By default the builder uses an ad-hoc signature for local testing.
A developer who already has a Developer ID signing identity can select it
using `ORIEL_SIGN_IDENTITY`. Apple notarization is a separate step.
The initial Oriel preview has neither Developer ID nor notarization; no
notarized binary is claimed. See the root README for Apple's per-app opening
instructions. Do not disable system security protections.

A successful local package is not approval to redistribute Qt, Chromium,
Bergamot, artwork or other third-party assets. Consult `RELEASE-READINESS.md`
and `ORIEL-RELEASE-NOTICES.md` before publishing a binary.

## Native tests

Use the SDK's `qmake` for the desktop tests:

```sh
export QMAKE="$(python3 scripts/find-qt-macos.py --project-root "$PWD")"
cargo test --locked -p oriel-core -p oriel-translation -p oriel-desktop
cargo test --locked --release -p oriel-vault
```

The portable tests are listed in the root README.

## GitHub Actions

`.github/workflows/macos.yml` is a manually dispatched build workflow.
It produces build artifacts, not automatic GitHub Releases. Its arm64
and x86_64 jobs need to be verified on GitHub before advertising CI support.

## References

- https://doc.qt.io/qt-6/macos-deployment.html
- https://doc.qt.io/qt-6/qtwebengine-deploying.html
- https://kdab.github.io/cxx-qt/book/
