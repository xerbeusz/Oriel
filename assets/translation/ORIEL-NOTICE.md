# Offline translation assets

The `vendor/bergamot` directory is copied without modification from the supplied
GLASS application. It contains `@browsermt/bergamot-translator` 0.4.9, its
WebAssembly engine, Mozilla Public License 2.0, upstream README and the original
GLASS notice. The registry snapshot is also retained without modification as
`translation-models.json`.

Oriel's `engine.mjs` is a separate adapter. It uses the original translator's
batching and inference logic, but loads model files only from the Rust service's
verified local cache, owns worker cancellation from initialization onward, limits
page jobs, and preserves the Ukrainian model's explicit int8 precision after
rewriting filenames. The public model hosts are never contacted by this page.

No language model binaries are included in this source package. The application
asks before downloading the required pack. Rust accepts only the fixed registry's
HTTPS URLs, refuses redirects, limits sizes, verifies SHA-256, and stores files
privately and atomically. Inference runs locally after packs are available.

Model snapshot origin:
https://storage.googleapis.com/bergamot-models-sandbox/0.3.4/registry.json

Engine source:
https://github.com/browsermt/bergamot-translator

Retain `vendor/bergamot/LICENSE` and `vendor/bergamot/GLASS-NOTICE.txt` when
redistributing these assets. The main application's third-party notices should
also identify this engine and the model snapshot.
