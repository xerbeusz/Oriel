# Oriel Browser — licensing and third-party notices

The MIT license in LICENSE applies to the maintainer's original Oriel code,
documentation and four original graphics listed below. It does not relicense
third-party software, graphics, fonts, trademarks, model weights, adapted code
or dependencies. Existing upstream notices take precedence for their respective files.

## Qt and Chromium

Oriel uses Qt 6.12.x and Qt WebEngine (which incorporates Chromium). Qt is
licensed module by module; many runtime modules offer LGPL-3.0, some are GPL
only, and third-party parts have their own terms (including LGPL-2.1). Included
license texts in `legal/` are not a complete list of all copyright notices.
See https://doc.qt.io/qt-6.12/licensing.html and
https://doc.qt.io/qt-6.12/qtwebengine-licensing.html for upstream terms and
https://doc.qt.io/qt-6/licenses-used-in-qt.html for third-party information.

For **each actual binary release**, determine the exact Qt modules, build flags,
Chromium revision, third-party notices and corresponding source, including
patches and build/install information. Provide the required source and notices
through a distributor-controlled compliant means, with recipients able to
replace/relink the LGPL libraries and run the resulting application. Do not
restrict reverse engineering for debugging such changes. A link to Qt's site
alone is not sufficient. If GPL-only code is present, resolve compatibility or
remove it before distribution. The build currently uses `macdeployqt` plus
runtime deployment of selected QML modules; inspect the actual bundle, not just
Cargo.toml. See https://www.qt.io/development/open-source-lgpl-obligations.

Check FFmpeg/proprietary codec configuration, any DRM components and patent
rights independently. No authorization to redistribute proprietary codecs or DRM
is asserted. See https://doc.qt.io/qt-6/qtwebengine-features.html.

## Rust dependencies

Run `python3 scripts/release_audit.py --online` to inventory locked dependency
metadata and collect available license/notice files. Cargo metadata alone is not
a complete legal review. Review the license expressions (including OR choices,
exceptions, build vs runtime dependencies), all required attributions and any
non-Rust code bundled by crates. Preserve the final exact notices with the source
and executable release. `Cargo.lock` is the authoritative dependency version list.

## Offline translation

The original source package includes @browsermt/bergamot-translator 0.4.9,
JavaScript and WASM, with MPL-2.0 and an existing GLASS notice. Preserve
`assets/translation/vendor/bergamot/LICENSE`, `GLASS-NOTICE.txt` and
`assets/translation/ORIEL-NOTICE.md`. The upstream project is
https://github.com/browsermt/bergamot-translator. Verify the exact corresponding
preferred source form of the shipped WASM/JS, any modifications, embedded third
party licenses and source availability. Assess the adapter `engine.mjs` as well;
its earlier notice describes reused logic. MPL obligations are file-specific.
See https://www.mozilla.org/en-US/MPL/2.0/FAQ/.

Model registry provenance is the selected Firefox Translations/Bergamot snapshot
at https://storage.googleapis.com/bergamot-models-sandbox/0.3.4/registry.json.
Models are downloaded on demand. Verify terms of the registry, model weights,
training-data/attribution obligations and delivery conditions individually before
public release; do not bundle the model cache or assert one universal license.

## Login form classification

`qml/FathomLoginModel.js` adapts the trained login-form coefficients and feature
definitions from Mozilla Fathom's `docs/zoo/login.rst`, upstream commit
`2b2c84eace185b4cc6fa4f75d00d028728a30f8a` (MPL-2.0). The adapted source file
is provided under MPL-2.0; see `legal/MPL-2.0.txt` and
https://github.com/mozilla/fathom/tree/2b2c84eace185b4cc6fa4f75d00d028728a30f8a.
Oriel uses a bounded metadata-only adaptation, not the complete Fathom runtime
or Mozilla's original validated classifier. Its scores are advisory and do
not authorize credential access. No Mozilla endorsement is implied.

## Artwork and names

On 2026-12-01, the maintainer confirmed authorship of the following graphics
and grants the MIT license for them:

- `assets/casement-valley-home.png`
- `assets/casement-valley-night.png`
- `assets/oriel-icon.png`
- `assets/oriel-macos-icon.png`

Other assets, embedded fonts and icon paths still require provenance review. User wallpapers, avatars, bookmarks and profile data are never
release assets. Check the Oriel name and mark for conflicts in relevant markets.
No trademark license is granted by the MIT license. Replace unverified artwork
with rights-cleared original artwork before publishing.

## Status

These notices are a release-preparation inventory, not a legal clearance or a
complete third-party attribution set. Local build artifacts are not approved for
public redistribution. Review exact sources and actual built artifacts before
publishing any source or binary. Keep this notice and applicable licenses in the
bundle and release materials. Obtain legal advice if any terms remain unclear.
