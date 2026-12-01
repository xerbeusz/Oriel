# Release readiness

Local builds and updates remain usable without release approval. A successfully
signed local .app is not evidence that it is secure, notarized or legally
redistributable. Do not upload existing `dist/` archives to a public repository.

1. Run `python3 scripts/release_audit.py --online` using Python 3.11+ and Cargo.
   If `cargo audit` is absent, install the official RustSec tool explicitly
   (`cargo install cargo-audit --locked`, or `brew install cargo-audit`), then rerun.
   No tool is silently installed and no dependency is updated automatically.
2. Review `.oriel-release-audit/report.json`, Rust license files and all blockers.
   Inspect every asset and the exact installed Qt SBOM, matching Qt/Chromium
   corresponding source, notices and codec configuration. Check trademark rights.
3. Run all native tests; verify invalid TLS, foreground-only permissions,
   same/cross-origin iframe fill using test accounts, profile/private separation,
   vault lock on inactivity, malicious redirects, and downloads. Review any
   known vulnerabilities and verify the Qt/Chromium security patch level.
4. Review the actual tracked source list and history for personal data. Do not
   `git add .` indiscriminately. Review generated/vendored files, never publish
   SDKs, user data or update backups. Treat the MIT license as covering only
   original code after rights-holder confirmation.
5. For binaries, provide compliant corresponding source, license/notice set,
   instructions for LGPL library replacement/relinking, and required MPL source.
   Verify exact signed release and notarization independently. Do not disable
   Gatekeeper or tell recipients to bypass it. See ORIEL-RELEASE-NOTICES.md.
6. Record evidence in a separate reviewed release sign-off for each exact commit,
   dependency set, asset set, Qt build and package digest. Automated checks
   cannot decide ownership, legal compatibility or prove absence of vulnerabilities.

`--require-ready` is a conservative **preflight**: it returns a nonzero status
while technical or manual blockers exist. This version deliberately requires a
separate final release review; it does not certify or publish a release.
