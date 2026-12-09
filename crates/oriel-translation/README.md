# Oriel offline translation

This crate embeds the supplied Bergamot 0.4.9 engine and model registry, prepares
verified language packs, and serves a trusted engine page on IPv4 loopback. It
never accepts page text in Rust or sends text to any remote translation service.
Inference runs in the original WebAssembly engine in a dedicated WebEngine view.

## Rust interface

```rust,ignore
use oriel_translation::TranslationService;
use std::sync::{Arc, atomic::AtomicBool};

let service = Arc::new(TranslationService::start(cache_directory)?);
let engine_url = service.endpoint();
let cancel = Arc::new(AtomicBool::new(false));
// Run this on a worker, not the Qt GUI thread:
let result = service.prepare_cancellable("en", "pl", false, &cancel)?;
```

`prepare(from, to, allow_download)` is the equivalent uncancellable convenience
method. `prepare_cancellable` checks cancellation while waiting for another
preparation, reading checksums, waiting for HTTP headers/body chunks, writing
files and before atomic commit. A cancelled call returns
`Err("translation_cancelled")`; incomplete files are removed. Previously verified
files remain usable. Network waits check the flag approximately every 100 ms.

When packs are missing and `allow_download` is false, both methods return:

```json
{
  "status": "permission_required",
  "from": "en",
  "to": "pl",
  "route": [{"from": "en", "to": "pl"}],
  "cached": false,
  "total_bytes": 21605598,
  "download_bytes": 21605598,
  "file_count": 3,
  "missing_file_count": 3
}
```

Use the returned values for the consent UI; do not hardcode this example's sizes.
Only repeat with `allow_download: true` after the user agrees to that language
pack. Successful preparation returns `status: "ready"`, `cached: true`, a
`downloaded` boolean and the same size/route fields. From/to values such as `pl-PL`
are normalized to supported two-letter languages.

`languages()` is available as a public function and a service method, returning
`[{"code":"pl","name":"Polski"}, ...]`. Supported languages are German, English,
Spanish, French, Italian, Dutch, Polish, Portuguese and Ukrainian. The registry
supports English-centered direct pairs; other supported pairs pivot through
English. A language cannot be inferred by this API: callers supply `from`.

## Isolated engine view

Load `service.endpoint()` into a separate off-the-record WebEngine profile that
has no application bridge, navigation to external pages, storage permissions or
JavaScript dialogs. Keep it alive while a job runs. The URL includes a fresh
unguessable token and must not be exposed to visited webpages.

Once `window.orielTranslation?.ready === true`:

```js
window.orielTranslation.start({
  id: "translation-1", from: "en", to: "pl",
  texts: ["The cat is sleeping."]
}); // { accepted: true, id: "translation-1", status: "running" }

window.orielTranslation.status("translation-1");
// { status: "running", completed: 0, total: 1, ... }
// { status: "done", texts: ["Kot śpi."], completed: 1, total: 1, ... }
// { status: "error", error: "...", ... }

window.orielTranslation.forget("translation-1");
// Cancels a running job and clears its stored text/results.
```

`start` returns immediately. It rejects concurrent jobs, duplicate IDs, unsupported
languages and oversized requests. Limits: one worker, eight segments per batch,
1,000 segments, 6,000 UTF-16 units per segment, 256 KiB of UTF-8 text per job and
180 seconds total runtime. Completed results expire after 60 seconds. The worker
is reused for the same language pair and replaced on a pair change, error or
cancellation. Call `forget` after applying results or navigating away.

## Boundaries

The HTTP service binds only `127.0.0.1` at an OS-assigned port. It enforces an exact
Host, a random token prefix, GET/HEAD, bounded headers and timeouts, exact asset
and known-model allowlists, no CORS, a restrictive CSP, COOP/COEP and same-origin
resource policies. It has no write endpoint and cannot trigger model downloads.
Missing models produce HTTP 409; unknown files and tokens produce 404.

Model downloads are limited to the embedded registry's HTTPS Google Storage
prefix, reject redirects, require the declared size and SHA-256, and are capped
at 100 MiB per file. Files are committed atomically with mode 0600 into a private
0700 cache directory. Cache files are reverified before preparation and serving;
symlinks cannot substitute a cached model. No model binaries ship with sources.

## Verification

```sh
cargo test -p oriel-translation
node --test scripts/test_translation_bootstrap.js crates/oriel-translation/tests/engine.test.mjs
```

The Node suite skips its real-model test unless `ORIEL_MODEL_FIXTURES` points to a
directory containing verified `<sha256>.bin` files for the supplied English to
Polish registry entry. The test fetch adapter only reads local files and rejects
every network URL. With fixtures, it runs the bundled worker and unchanged WASM
engine and checks a real translation, whitespace preservation, request bounds
and cancellation.

Transport regressions force an accepted socket into Darwin's inherited
nonblocking mode and verify a complete WASM response under backpressure. The
bootstrap regression requires the glue script to load before requesting WASM,
so the serial server can stream and compile the module without buffering a
second full copy. See `assets/translation/ORIEL-NOTICE.md` for the local patch.
The ordinary build gate runs the Rust transport regressions together with Core
tests before the native workload; CI also runs the JavaScript bootstrap test.

These tests do not establish macOS WebEngine integration, visual behavior,
translation quality or a performance benchmark. The original small translation
models can produce awkward results, especially with English pivoting.
