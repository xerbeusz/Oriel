# Oriel extension engine

**Archived experiment — stopped at the project owner's request on 2026-12-09.**
Normal setup, build and update commands use prebuilt Qt WebEngine and do not
run these build scripts. The patches remain as development history; they have
not passed a complete native engine build and are not an available feature.

These are downstream patches to the exact Qt WebEngine and Chromium commits in
`source.json`. They keep Oriel's existing Qt Quick/Rust architecture and connect
Chromium's extension runtime to the browser's real tabs and profiles.

## Scope

| Area | Implementation |
| --- | --- |
| Packages | Manifest V3; Chrome Web Store CRX3, local CRX3 or ZIP |
| Store verification | Chromium's CRX3 verifier, Google publisher proof and the requested extension ID, before extraction |
| Browser tabs | Scoped query/get/getCurrent/create/update/remove and created/updated/activated/removed events |
| Browser windows | Scoped get/getCurrent/getLastFocused/getAll and focus changes |
| Action UI | Standard action title, icon, popup, badge, enabled state and click handling |
| Content-script messages | `sender.tab` comes from the actual native view and owning profile |
| `activeTab` | Native user-action grant, renderer/network permission update and revocation on origin change, tab destruction or unload |
| Storage | Existing `storage.local`; separate persistent, quota-limited `storage.sync` on this device |
| Profiles | Exact profile/container boundary; extensions are unavailable in private profiles |

This is not a claim that every Chrome Web Store extension is compatible. APIs
outside the implemented and upstream Qt surface remain unavailable. In
particular, Google `identity.getAuthToken`, Chrome account synchronization,
arbitrary window creation and a full Chrome tabs API are not implemented.
Unsupported mutation options return errors instead of claiming success.

The toolbar panel accepts a store link or ID and offers a direct MindCap entry:
`ifgkmglgfhghfahmcdnjfoocemjibkjg`. New installs remain disabled until their
permissions are reviewed. Store packages are fetched from Google's update
service; MindCap's code is not vendored, modified or redistributed in this repo.
Automatic extension updates and replacing an installed extension in place are
not part of this change. Duplicate IDs are rejected for every package format.

## Ownership and work avoided

`QWebEngineExtensionBrowserDelegate` reads the existing `TabSurface` registry,
including unloaded tabs. A query does not create renderers. Only the requested
record is built for a single-tab lookup. Profile callbacks use existing core
commands; no second mutable tab store is introduced in production.

The toolbar uses a visible-only list and creates one WebEngine action popup
only while open. Its captured profile cannot be changed by a late callback.
With no enabled extension, page metadata updates do not allocate extension
change records or enter native event dispatch. With extensions, unchanged
metadata returns before constructing a change record. Chromium's existing
event router and permission stores remain the owners of those states.

Signed packages are first copied into a private staging directory. Chromium
verifies that immutable copy before its existing extractor runs. The verified
public key is written into the installed manifest so the extension ID does not
depend on a temporary filesystem path. A second duplicate check after loading
also covers unsigned ZIPs that claim an existing manifest key.

## Archived build and verification

The experimental build command was:

```bash
python3 scripts/build-webengine.py \
  --qt-root /absolute/path/to/Qt/6.12.1/macos \
  --work-dir /absolute/path/to/oriel-engine \
  --jobs 2
```

The base SDK is copied before installation. It is never overwritten. The full
WebEngine Core, Quick library, helper, QML plugin, resources and locales are
built together. The build preserves PDF support inside WebEngine and disables
the separate QtPdf, WebEngineWidgets and WebEngineDriver products that Oriel
does not use. macOS builds target one native architecture and macOS 14.4.

The initial 40 GiB free-space threshold and 8 GiB reserve are conservative build
policies, **not measured requirements or a promise that a 50 GB disk reserve
will suffice**. Parallelism is limited inside Chromium's Ninja as well as the
outer CMake build. Interrupted work is preserved and can be resumed. The first
build can take hours; subsequent app updates can reuse the verified engine.
The normal Mac scripts no longer use `ORIEL_ENGINE_WORK_DIR`.

`scripts/test_extension_engine.py` builds and runs the C++ fixture against the
selected SDK. It requires all five native cases and four success markers;
zero tests, skips and missing markers are failures. The tests cover real MV3
workers, content-script messaging, profile and permission boundaries, lazy
tabs, action/storage operations, grant revocation and signed package handling.
They use isolated data directories without disabling Chromium's sandbox or TLS.

Synthetic CRX fixtures include a valid developer signature and invalid cases.
They test CRX-prefix extraction and signed identity preservation. They do not
contain a Google publisher proof, so their store tests demonstrate rejection,
not a successful live Chrome Web Store installation. A successful MindCap
session, its external AI providers and optional account login require separate
integration verification; a loaded package alone is not evidence they work.

`ready.json` is written only after native verification and file hashing. Its
recipe pins the two source commits, both patch hashes, host architecture and
build options. Cache selection validates this identity, the native test proof
and installed file hashes. `unverified.json` cannot select an engine for an app
build. The public Linux workflow in `.github/workflows/extension-engine.yml`
now records the cancellation without compiling an engine.

## Upstream references

- [Qt extension manager](https://doc.qt.io/qt-6/qwebengineextensionmanager.html)
- [Chromium CRX3 verifier at the pinned revision](https://github.com/qt/qtwebengine-chromium/blob/e2b413ea3e2dc3c533335e12297abfda95b26cfa/chromium/components/crx_file/crx_verifier.cc)
- [Chrome storage semantics](https://developer.chrome.com/docs/extensions/reference/api/storage)
- [MindCap store listing](https://chromewebstore.google.com/detail/mindcap-ai-focus-site-blo/ifgkmglgfhghfahmcdnjfoocemjibkjg)

Qt and Chromium portions retain the licenses indicated in the patches and
upstream sources. The patches are supplied alongside the build recipe.
