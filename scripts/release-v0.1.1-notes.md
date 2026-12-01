Hey! This is the first preview of Oriel, my own little web browser for macOS. It's my first app, and I'm really excited to share what I've been working on.

### Download
- **Oriel-Browser-macOS-arm64-vthtio21.zip** — Apple Silicon.
- Extract the ZIP and open Oriel Browser.app. Check the SHA-256 against SHA256SUMS.txt.
- The package is ad-hoc signed, not notarized by Apple. I don't have a Developer ID certificate yet. See the [README](https://github.com/xerbeusz/Oriel#readme) for Apple's per-app opening instructions. Never disable Gatekeeper globally or override malware warnings.

### What's inside
Casement themes and wallpapers, tabs and workspaces, profiles and private browsing, a local encrypted vault, reading and focus modes, offline translation, tab sleeping, PDF viewing and localization across 59 language and regional identifiers.

### Early preview
This build passed the [ARM64 CI run](https://github.com/xerbeusz/Oriel/actions/runs/46738581539) and the maintainer's first-launch and basic function checks on a separate macOS account on an M1 Mac. The build targets macOS 14.4+, but the minimum version and Intel Macs are not tested. No independent security certification or legal clearance is claimed. Use test accounts for sensitive workflows until further review.

### Third-party software and source
The source tag contains the original Oriel application, build scripts and modified third-party files. Original Oriel code is under MIT; third-party files retain their own licenses. Artwork is not automatically MIT-licensed.

The accompanying source and notice archives contain Qt 6.12.1, Qt WebEngine 6.140.0, Rust dependency notices and the identified Bergamot 0.4.9 source with pinned build-dependency submodules. Qt includes Chromium and other third-party software. Applicable library licenses, including LGPL and MPL, are not restricted by Oriel's license. Recipients retain their rights to modify, replace and relink the libraries and reverse-engineer the application as needed to debug such modifications.

To rebuild with a compatible modified Qt 6.12.x SDK (including WebEngine), check out the release source, install the tools in the [macOS build guide](https://github.com/xerbeusz/Oriel/blob/main/packaging/README-macOS.md), and run:

```sh
QMAKE=/absolute/path/to/modified/qt/bin/qmake bash scripts/build-macos.sh
```

The build produces a locally signed application; it does not overwrite your existing installation. The Qt and WebEngine archives include their source, build files and upstream licenses. The separate Qt notices archive collects upstream attribution and license documents for the relevant modules. The Bergamot archive includes the exact identified upstream commit and Oriel's modified adapter/worker source; it has not been used to reproduce the WASM byte-for-byte.

See [third-party notices](https://github.com/xerbeusz/Oriel/blob/main/ORIEL-RELEASE-NOTICES.md), [privacy](https://github.com/xerbeusz/Oriel/blob/main/PRIVACY.md) and [security](https://github.com/xerbeusz/Oriel/blob/main/SECURITY.md). Please keep private browsing data, credentials and vault files out of bug reports.

Thanks for checking out my first project. I hope you enjoy it! :)
