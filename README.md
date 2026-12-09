# Oriel

**My first app. A browser for macOS.**

Hey! I've been working on my own little web browser, and this is Oriel.

I wanted to make a browser that feels like something I'd actually enjoy using every day — with a bit more personality, a customizable interface and room to make it my own. Along the way, it turned into a much bigger project than I originally expected.

It's built with Rust, Qt Quick and Qt WebEngine (Chromium). I call the interface **Casement**.

This is my first app, so there will probably be rough edges, bugs and things I haven't thought of yet. I'm still learning, and I'd love to hear what you think.

## What it can do

- **Casement:** asymmetric tabs, customizable colors, themes and wallpapers.
- Tabs, profiles, workspaces, bookmarks, history and downloads.
- Pane View, Reading Mode and Focus Mode.
- Private browsing with separate, off-the-record browser profiles.
- Intelligent Tab Sleeping, optional Deep Sleep and adaptive memory management.
- A local encrypted password and TOTP vault, with optional macOS Keychain integration.
- Offline page translation using separately downloaded Bergamot models.
- Interface localization across 59 language and regional identifiers (some translations are machine-generated).
- Built-in PDF viewing.

## Trying Oriel

**v0.1.1 — Public Preview candidate**

I'm starting with Apple Silicon Macs. The first Apple Silicon build on GitHub Actions has passed, but I'm still reviewing the package before making a public download available. The project targets macOS 14.4 and newer; the minimum supported version and Intel Macs still need testing. Windows builds aren't available yet.

### Build it yourself

You'll need the Apple command-line developer tools, Rust (via rustup), Python 3.11+ and Node.js 18+ for the mandatory authentication regression tests.

From the root of the checkout or extracted source archive:

```sh
bash scripts/setup-macos.sh --build
```

For subsequent builds, run:

```sh
bash scripts/build-macos.sh
```

The setup script uses prebuilt Qt 6.12.1 and Qt WebEngine 6.140.0, or a compatible installed SDK. It compiles the Oriel application without rebuilding Chromium. The custom extension-engine experiment has been stopped; Chrome Web Store extensions are not available in this update.

The build prints the path to the verified local app and writes its ZIP and build record to `dist/`. It doesn't replace an installed copy of Oriel.

See the [Polish macOS build guide](packaging/README-macOS.md) for the full instructions.

### A note about Gatekeeper

I don't have an Apple Developer ID certificate yet, so the preview isn't notarized by Apple. The local signature isn't a substitute for notarization.

If a reviewed binary is made available, download it from the official [Releases page](https://github.com/xerbeusz/Oriel/releases) and compare its SHA-256 checksum with the one published there. A matching checksum doesn't authenticate the publisher.

If macOS says it can't verify the developer, and you've independently decided to trust that exact download:

1. Extract the archive and move Oriel to Applications.
2. Try opening the app and dismiss the warning.
3. Go to System Settings > Privacy & Security, select **Open Anyway** if available, and review the confirmation.

Please don't disable Gatekeeper globally, remove quarantine attributes, override malware or damaged-app warnings, or bypass managed-device policies. If the per-app exception isn't available, build from reviewed source instead.

[Apple's instructions](https://support.apple.com/en-us/102445)

## A few things to keep in mind

This is an early preview, not a security-certified browser. I'd recommend using test accounts for sensitive workflows while it gets more testing and independent review. Private browsing isn't anonymity, and not all local browser data is encrypted. Translation runs locally after the necessary models are downloaded.

If you find a bug or have an idea, feel free to [open an issue](https://github.com/xerbeusz/Oriel/issues). Please keep passwords, browsing history, private URLs and vault files out of bug reports.

For more technical details:

- [Architecture](ARCHITECTURE.md)
- [Privacy](PRIVACY.md) and [security](SECURITY.md)
- [Release checks and testing](RELEASE-READINESS.md)
- [Third-party notices](ORIEL-RELEASE-NOTICES.md)

## License

I'm sharing my original code, documentation and the four original Oriel graphics identified in the [third-party notices](ORIEL-RELEASE-NOTICES.md) under the [MIT license](LICENSE). Qt, Chromium, Bergamot and other third-party components retain their own licenses. See the [third-party notices](ORIEL-RELEASE-NOTICES.md) for details. Public redistribution remains subject to the applicable rights and corresponding-source requirements.

---

Thanks for checking out my first project. I hope you have as much fun using Oriel as I've had making it. :)
