# Performance foundations — implementation results

Date: 2026-12-08. Baseline source: `0846b3851e001aa9add8b4badb2069a75457f46d`.
Measured implementation source: `a32844310167ddbd44f70d343e5fb9279f78de81`.
These are local implementation commit identifiers; publication through the GitHub
connector can recreate commit metadata. The publication record verifies tree
identity for each logical commit. No application release or macOS build is implied.

## Dependency map and implementation boundary

The twelve numbers retain their original audit meaning. Solid edges mean a
shared implementation contract; dotted edges mean a looser resource relationship
or shared validation. An edge does not automatically mean a strict prerequisite.

```mermaid
flowchart TB
    subgraph S["State and UI"]
        P1["1 · Tab limit"] --- P5["5 · No-op commands"]
        P2["2 · JSON construction"] --- P5
        P5 --- P8["8 · Local metadata updates"]
        P5 --- P9["9 · Persistence copy"]
    end
    subgraph L["Tab lifetime and resources"]
        P3["3 · Early guard"] --- P4["4 · Scoped wakeups"]
        P4 -.- P6["6 · Translation buffers"]
        P7["7 · Vault reads"]
    end
    P8 -.- P3
    P4 -.- P11["11 · Long session"]
    P6 -.- P11
    P4 -.- P12["12 · PDF and embeds"]
    P8 -.- P10["10 · Native profiling"]
    P11 -.- P10
    P12 -.- P10
    P7 -.- P10
```

The tightly coupled state group is **2–5–8–9**: a command changes the document,
decides whether to persist, constructs its UI representation and delivers it to
QML. Item 1 guards the validity of states entering this path. Items **3–4** share
the tab lifecycle predicates. Item 6 touches the same operation ownership but
its model buffers can be improved independently. Item 7 has no direct state or
lifecycle implementation dependency. Items 10–12 supply different kinds of
validation rather than a new runtime layer.

The completed series implements the bounded production changes in items 1–7.
It deliberately keeps the full synchronous JSON API and existing storage format.
The wider delivery and persistence contracts in items 8–9 remain explicit next
work. Tests for lifecycle and PDF cover part of items 11–12; they do not complete
native profiling or long-session verification.

## What changed

### Valid state before optimization — item 1

Selecting an empty space now checks the global tab limit before changing the
active space, panes, mode, route or revision. Selecting a populated space at
capacity still works. The regression creates a private-only space, restarts so
that space is legitimately empty, fills the profile to 160 tabs and verifies
that a rejected selection preserves state and remains restartable. It also
checks the one-slot-left case and private-data exclusion from both disk copies.
See [profiles.rs](../crates/oriel-core/src/profiles.rs) and
[core tests](../crates/oriel-core/src/tests.rs).

### Build only the needed state — items 2 and 5

Snapshot construction moves the already-built tab, profile and history JSON
subtrees into their final object. It no longer serializes those owned values
into another copy. The schema, active-profile projection, history filtering,
runtime fields and notice precedence remain the same.

The new change-aware core entry point shares the existing command router. It
skips snapshot construction only after the handler has run and both visible
state and notice are unchanged. The original full-snapshot API remains intact.
Repeated commands still validate their input. Repeated navigation remains a
real navigation; selecting the current profile or space from a non-browser
route still changes the route. An asynchronous writer error can change the
notice without changing the document revision and is therefore checked separately.

The desktop bridge reuses its published QString for an unchanged command. For
a changed command, it stages the JSON and matching notice before synchronous
callbacks, preserves the vault security epoch/cancellation order, and avoids
republishing an outer response after a nested command has published newer state.
QML retains the command's original synchronous result while applying only the
current state. Deferred reconciliation reads the latest full snapshot.

The measured follow-up borrows incoming page titles, truncates at the same
240-Unicode-scalar boundary, compares before copying, and reuses String capacity
for actual changes. History URL parsing is skipped only when neither a visit
request nor a prior visit ID can require history work. Loading, URL, validation
and previous-visit corrections remain independent of title equality.
See [core dispatch](../crates/oriel-core/src/lib.rs),
[page metadata](../crates/oriel-core/src/tabs.rs),
[desktop bridge](../crates/oriel-desktop/src/backend.rs) and
[QML state application](../qml/Main.qml).

### Local operation ownership — items 3 and 4

Disabling deep sleep now bypasses construction of the eligibility facts.
A translation protects its exact profile, tab ID and view. A download captures
its originating view at acceptance and protects that view. Profile retention
still considers all unfinished requests, including paused downloads and requests
whose originating tab has closed.

An unknown-origin download defers new freezing/discard within its profile,
container and privacy key, without waking already-frozen peers. A separate
positive wake predicate still reacts to the view acquiring its own operation,
media, reader, PiP, visibility or engine recommendation while a deferral is
active. The existing discard and credential-channel checks remain in place.
No timer or user setting was added. See [TabSurface](../qml/TabSurface.qml),
[DownloadsModel](../qml/DownloadsModel.qml) and
[TranslationController](../qml/TranslationController.qml).

### Transfer verified model buffers — item 6

The cold model-load RPC transfers unique model, shortlist, vocabulary and optional
quality-model ArrayBuffers to the existing single worker. Aliased vocabulary
roles retain their references without a duplicate transfer-list entry. Ordinary
translation RPCs do not construct this transfer collection. The backing evicts
the matching pair's source promise after a successful synchronous post, when
native transfer has detached the sender's buffers. A synchronous cloning failure
retains them; later failure/cancellation follows the existing engine reset path.
A ready worker continues to handle warm translations and pivot pairs.

The existing path, size and SHA-256 checks remain unchanged. No vendored code was
modified. The upstream Node Worker shim ignores the transfer list and therefore
clones; the browser Worker API is the production transfer path. Tests use actual
structuredClone transfer with synthetic worker responses. Real model/WASM and
renderer RSS measurements are still pending. See
[engine.mjs](../assets/translation/engine.mjs) and
[engine tests](../crates/oriel-translation/tests/engine.test.mjs).

### Read and check the same vault bytes — item 7

Each existing copy is read once per check-and-parse operation. Its SHA-256 and
envelope parser consume the same bytes. Source tracing shows opening previously
read each copy three times and a checked read twice; both now read once. This is
a source-level whole-file-read count, not a syscall or latency measurement.

The exclusive lock, size/type/symlink restrictions, expected fingerprints,
authentication, recovery, write-side recheck and fsync behavior remain. The
operation may briefly hold both encrypted buffers, each bounded by the existing
six MiB limit; neither is retained in the persistent Files object. See
[vault files](../crates/oriel-vault/src/files.rs) and
[vault regressions](../crates/oriel-vault/src/tests.rs).

## Measurements

| Tabs | Operation | Before ms | After ms | Before alloc / realloc | After alloc / realloc | Before / after requested bytes |
| ---: | --- | ---: | ---: | ---: | ---: | ---: |
| 50 | Full snapshot | 0.09089545 | 0.04147300 | 2159 / 0 | 1103 / 0 | 235022 / 120268 |
| 50 | Unchanged title, full API | 0.08996467 | 0.04132938 | 2161 / 2 | 1103 / 0 | 235106 / 120268 |
| 50 | Unchanged title, change-aware API | — | 0.00041693 | — | 0 / 0 | — / 0 |
| 50 | Changed title, full API | 0.12482567 | 0.06533377 | 2482.04 / 2 | 1424.04 / 0 | 257740 / 142899 |
| 50 | Encode existing snapshot | 0.00856239 | 0.00975909 | 1 / 8 | 1 / 8 | 65408 / 65408 |
| 50 | Unchanged full dispatch + encoding | 0.09425126 | 0.05297499 | 2162 / 10 | 1104 / 8 | 300520 / 185679 |
| 160 | Full snapshot | 0.29212481 | 0.13596756 | 6779 / 0 | 3413 / 0 | 740822 / 373168 |
| 160 | Unchanged title, full API | 0.29652539 | 0.13268565 | 6781 / 2 | 3413 / 0 | 740907 / 373168 |
| 160 | Unchanged title, change-aware API | — | 0.00075342 | — | 0 / 0 | — / 0 |
| 160 | Changed title, full API | 0.37380219 | 0.19911585 | 7762.03 / 2 | 4394.03 / 0 | 811045 / 443304 |
| 160 | Encode existing snapshot | 0.02625114 | 0.03281245 | 1 / 9 | 1 / 9 | 130944 / 130944 |
| 160 | Unchanged full dispatch + encoding | 0.33132871 | 0.17006813 | 6782 / 11 | 3414 / 9 | 871855 / 504114 |


Times are milliseconds per operation, reported as the median of nine batch
means, not individual-operation tail latency. The new change-aware API has no
baseline row because it did not exist before this series. Compare the original
full API rows directly; the new row demonstrates the avoided work when the
caller already owns the published snapshot. Requested-byte values in the table
are rounded; the raw JSON records preserve fractional averages exactly.

At 160 tabs, full snapshot allocation calls fell from 6,779 to 3,413 and requested
bytes from 740,822 to 373,168. The change-aware unchanged-title fixture performed
**zero new allocation calls and zero reallocations** at both tab counts. It
still destroys the prebuilt input (five frees per operation) and performs
validation and lookup. This is not a claim that the entire UI event or renderer
allocates nothing.

Encoding an already-built snapshot was not optimized: its allocation counts
are unchanged and its measured time was higher in this run. The shared machine,
separate runs and normal background persistence make timing noisier than the
allocation counts. No whole-browser speedup, energy improvement or retained-RAM
reduction is inferred from this table.

### Method and limits

- Rust 1.100.1, release profile, thin LTO, one codegen unit; Linux x86_64 on a
  shared AMD EPYC 9V45 environment with nine visible logical CPUs.
- Two fixtures with 50 and 160 normal tabs in one profile, synthetic HTTPS URLs,
  short titles, browser route, no bookmarks or history records. Fixtures use
  public Core commands and are flushed before the relevant measurement.
- Timing uses an uninstrumented System-allocator build, 20 warmups and nine
  batches of 100 operations. Allocations use a separate instrumented build,
  20 warmups and 100 counted operations on the calling thread only.
- Input JSON construction, setup, logging and explicit flush are excluded.
  Input and returned-value destruction are included. The storage worker still
  runs normally and can affect scheduling. Requested bytes include realloc
  requests and are not live RAM, RSS or a leak measurement.
- Qt/CXX conversions, input JSON parsing, QML, DOM/layout, rasterization, GPU and
  the web renderer are excluded. Existing-history events can still require URL
  parsing and have a different allocation count. The user's Mac is unmeasured.

## Verification

| Area | Evidence | Scope |
| --- | --- | --- |
| Core | 26 passing tests | Restart/tab limit, private disk exclusion, full snapshot contract, notice/error changes, routing, no-op flags, Unicode and metadata updates |
| Vault | 14 passing release tests | Authentication/recovery, external byte changes, copy appearance/disappearance, malformed/oversize/type/symlink handling |
| Translation Rust | 13 passing tests | Existing platform-independent translation contracts |
| JavaScript | 144 passed; one optional real-model skip | Existing regressions plus actual structuredClone detachment, aliases, pivot/warm reuse, failure and cancellation retries |
| Python | 39 passing tests | Includes 23 production domain-filter cases |
| QML lifecycle | 8 passing tests | Seven deterministic production-QML tests plus one native sandboxed WebEngine download with owner identity, completion and exact payload |
| UI controls / memory policy | 5 Qt controls tests; 21 memory-policy assertions | Existing guards and controls retained |
| PDF | 4 passing combinations | Direct/cross-origin iframe, privacy on/off; 1,252 dark body pixels in every case; actual Qt PDF.js rendering with sandbox enabled |
| Bridge callbacks | Rust method-body probe and real QQmlEngine direct-signal probe | Synchronous nested calls and latest-state reconciliation; native CXX-Qt compilation is not established by these adapters |
| Static gates | Rust formatting and Clippy all targets with warnings denied passed | Core, translation and vault; source syntax checked 45 files; C++ formatting baseline 0/12 differ |

Each implementation task received an independent spec and code-quality review.
Whole-series review and remote CI are recorded in the accompanying publication
record/PR. The source checker retains an existing ShellCheck SC2154 advisory in
setup-macos.sh:39. Headless Qt runs emit expected platform/GPU/DBus diagnostics
and a profile-construction deprecation warning; logs preserve them.

The available Qt wheel provides a runtime without the native C++ SDK. An offline
desktop cargo check also stopped on a missing cached dependency. The packaged
Rust/CXX-Qt browser and native macOS build remain release gates. The synthetic
PDF fixture is not the user's original university document. No long-session
renderer-memory or battery claim is made.

## Completion against all twelve items

| Audit item | State | Remaining work |
| --- | --- | --- |
| 1 — Tab limit/restart | Implemented and tested | Native app smoke in the combined build |
| 2 — Duplicate JSON | Implemented, tested and measured | Real updates still build a full snapshot |
| 3 — Disabled deep-sleep guard | Implemented and tested | Whole-application profile |
| 4 — Scoped wakeups | Implemented; QML/native download tests passed | Long-session real-renderer observation |
| 5 — No-op path | Implemented, tested and measured | Native CXX-Qt build/integration; wider real-world event mix |
| 6 — Translation buffers | Implemented and transfer semantics tested | Real browser/WASM model and RSS measurements |
| 7 — Vault reads | Implemented and tested | Native disk profiling if it becomes a measured bottleneck |
| 8 — Local metadata delivery | Design pending | Inactive profiles/history, local animated closing rows and reconciliation contract |
| 9 — Persistence snapshot cost | Design pending | Copy-before-coalescing ownership and unchanged durability/error semantics |
| 10 — Native macOS profiling | Pending target build/hardware | Cold/warm startup, event/render costs, allocations, RSS and energy |
| 11 — Long-session memory/lifecycle | Partially verified | Multi-hour navigation, closing, downloads, translation and retained resources |
| 12 — Direct/embedded PDF | Synthetic native regression passed | Original university PDF and native app behavior |

## Next implementation contract

Items 8–9 should follow the new baseline together with the existing no-op and
snapshot contracts. A page update can originate from an inactive profile and
also change history. Local updates must neither leak inactive tab details nor
lose those history changes. The UI also owns animated closing rows and derived
sidebar arrays. Full snapshots may coalesce by keeping the latest one; deltas
cannot simply discard earlier events.

Persistence currently creates its durable Document copy before the writer can
coalesce queued saves. A later change must reduce that preparation while keeping
private data out, preserving the last durable state on failure, and maintaining
the existing fingerprint/backup/fsync guarantees. These concerns merit one
explicit design rather than a new cache API inserted into each call site.
