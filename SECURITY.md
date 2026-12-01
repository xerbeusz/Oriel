# Security policy — Oriel Browser

Oriel is a pre-release browser using Qt WebEngine/Chromium. It is not independently
security-certified. Security patches for the embedded browser engine are essential;
see https://doc.qt.io/qt-6.12/security.html and
https://wiki.qt.io/QtWebEngine/ChromiumVersions.

## Reporting a vulnerability

Once the public repository is established, maintainers should enable GitHub
private vulnerability reporting and publish supported versions/contact details.
Until then, do not submit passwords, vault files, browsing history, profile data,
private URLs, tokens or exploitation details to a public issue. Provide a minimal
reproduction using synthetic data, the application/Qt version and the observed
impact via an agreed private channel. Never test against someone else's account.

## Release requirements

Use `python3 scripts/release_audit.py --online` and review the generated local
report. Resolve dependency advisories, inspect the exact Qt/Chromium build and
entitlements, verify the signature and disclose notarization status, and exercise
native permission, TLS, profile-isolation and password-manager regression tests.
The local deployment smoke test is required but does not replace these checks.
For v0.1.1 only, the maintainer accepts an experimental preview without Apple
notarization or a completed independent security audit; the other checks and
third-party obligations remain in effect.
