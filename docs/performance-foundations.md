# Performance foundations — dependency map and implementation plan

Baseline: `0846b3851e001aa9add8b4badb2069a75457f46d`.

## User objective and scope

Begin implementing the measured opportunities with readable, logical, short
execution paths. Use the dependencies between the twelve audit items to order
changes. Preserve browser functionality, privacy, security and durability.
The audit itself is not evidence that all application rendering is slow.

This foundation series implements the concrete bounded changes in items 1–7
and verifies relevant lifecycle/PDF behavior. Items 8–9 require the resulting
baseline and a separate state-delivery/persistence design; do not smuggle a
delta protocol or storage rewrite into a small optimization. Full macOS
profiling needs a native build and target hardware. Record partial or blocked
verification honestly instead of claiming all twelve items complete.

## Numbering and dependency graph

1. Tab limit and restart correctness.
2. Avoid duplicate JSON materialization.
3. Early guard for disabled deep sleep.
4. Scope lifecycle wakeups to the owning operation.
5. Short-circuit genuine no-op commands.
6. Release or transfer translation model source buffers.
7. Read each vault copy once for checking and parsing.
8. Localized UI metadata delivery.
9. Persistence snapshot preparation cost.
10. Full native macOS performance measurements.
11. Long-session memory and lifecycle verification.
12. Direct and embedded PDF verification.

Solid edges mean a shared implementation contract; dotted edges mean a looser
resource/lifecycle relationship or shared validation. They are not all strict
prerequisites. Item 7 has no direct implementation dependency on the state or
tab-lifecycle groups.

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

The strongest shared data path is 2–5–8–9: a command mutates state, decides
whether to persist, constructs its UI representation and delivers it to QML.
Item 1 guards valid states entering that path. The strongest lifecycle pair is
3–4 because `maySleep` is an input to `mayDeepSleep`. Translation buffer
ownership (6) and vault bytes (7) can be changed without a new UI protocol.

## Global constraints

- Use one clear owner per mutable state or buffer. Prefer direct control flow,
  early returns and ownership transfer; do not add a generic cache framework,
  generic event bus, new dependency or user setting for these fixes.
- Preserve JSON schema, synchronous command responses, profile/container/private
  isolation, history semantics, error reporting and private-data exclusion.
- Preserve SHA-256 checks, worker cancellation, vault fingerprint checks,
  current encrypted backup copies, fsync and Chromium security/lifecycle guards.
- Preserve the PDF/privacy fix already present in the baseline.
- Never treat document revision alone as proof that the visible notice is
  unchanged: the persistence worker can report an asynchronous error.
- Keep production edits limited to the assigned task. No unrelated formatting
  or changes to vendored upstream sources. Use existing file organization.
- Write meaningful regression tests for changed correctness contracts. Do not
  test source spelling or duplicate implementation logic just to assert it.
- Keep measurement scope explicit: core timings are not frame times; mocked
  QML lifecycle counts are not measurements of actual Chromium processes;
  allocator request bytes are not retained RSS.
- Work only in `/workspace/scratch/effcfeb2da68/Oriel-performance` on
  `perf/foundations`. Commit each reviewed task separately. Do not merge,
  release, change the existing draft PR branches or start paid macOS jobs.

## Execution and environment

Use the existing pinned toolchain through:

```sh
env PATH=/workspace/scratch/effcfeb2da68/toolchains/cargo/bin:$PATH \
  RUSTUP_HOME=/workspace/scratch/effcfeb2da68/toolchains/rustup \
  CARGO_HOME=/workspace/scratch/effcfeb2da68/toolchains/cargo \
  CARGO_TARGET_DIR=/workspace/scratch/effcfeb2da68/toolchains/cargo-target \
  CARGO_BUILD_JOBS=4 CARGO_PROFILE_DEV_DEBUG=0 cargo COMMAND
```

Qt tests use
`/workspace/scratch/effcfeb2da68/toolchains/qt-installer/bin/python`, with
`QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software`. Keep Chromium's sandbox
enabled. The local Qt wheel is a runtime, not an installed native C++ SDK.
QML formatting follows existing settings; do not reformat unrelated code.

The assessment probes are outside the repository in
`/workspace/scratch/effcfeb2da68/verification/core_hotpath_probe` and
`/workspace/scratch/effcfeb2da68/verification/architecture-audit`.
Their default paths reference the baseline checkout: create separate after-run
copies pointing at the new worktree. Preserve original results.

## Task 1 — Preserve the tab-count invariant before changing spaces

Implements audit item 1. Primary files: `crates/oriel-core/src/profiles.rs` and
`crates/oriel-core/src/tests.rs`; inspect `model.rs` and validation for context.

Reject selection of an empty space before mutating active space, panes, mode,
route or revision when adding its required normal tab would exceed MAX_TABS.
Selection of an existing populated space at capacity must remain possible.
Preserve the normal user-facing capacity-error vocabulary and avoid allocating
a new container or abstraction for this guard.

Regression: use public commands to create a private-only second space, return
to the first, flush/reload so the second is legitimately empty, fill the first
to 160 tabs, attempt selection, verify failure leaves the prior snapshot
unchanged, then flush/reload successfully. Also cover successful selection with
one slot left and selection of an already populated space at capacity. The
reproduction before the fix is already documented; tests should exercise the
real writer/restart path without private data reaching disk.

Run the focused new regression and the core suite once; format only touched
Rust files. Do not include no-op API changes in this task. Commit and report.

## Task 2 — Build each snapshot subtree once

Implements audit item 2 after Task 1. Primary file:
`crates/oriel-core/src/lib.rs`; add a focused snapshot-contract test only if
existing behavior coverage does not protect the fields being reorganized.

Stop interpolating preconstructed `Vec<Value>` or `Value` into an outer
`json!` for tabs, profile summaries and history. Move owned Value arrays into
the final object directly, keeping the schema and all projection fields
unchanged. Prefer a small explicit rearrangement using standard serde_json
types over a new serialization framework or duplicate structs.

Confirm active-profile filtering, conditional history and runtime-only tab
projection remain unchanged. Preserve `notice` behavior. Run core tests and
inspect the resulting diff. Root will repeat the same release allocation and
timing probes after all core changes; do not benchmark in parallel with another
CPU-heavy task. Commit and report.

## Task 3 — Carry genuine no-op information to the Qt boundary

Implements audit item 5 and prepares item 8, after Task 2. Primary files:
`crates/oriel-core/src/commands.rs`, `lib.rs`, `profiles.rs`, tests, and
`crates/oriel-desktop/src/backend.rs`.

Preserve the public `Core::dispatch` full-snapshot contract. Add one simple
change-aware path for the desktop bridge that avoids constructing/encoding a
full snapshot when neither state nor the displayed notice changed. Reuse the
existing Qt state string in that case. No cache invalidated only by revision,
no duplicate command router and no new settings. Use a small explicit output
contract or narrow API, with a documented owner for previously published notice
if necessary. Prefer a reusable notification cursor over placing presentation
history into the authoritative document; explain any chosen API in the report.

Chosen design: one private core mutation/router method; preserve `dispatch` and
add `dispatch_if_changed(action, payload, published_notice: &str)` returning
`Result<Option<Value>, String>`. The bridge owns `published_notice: String`,
seeded from the exact startup snapshot and updated from every published result
before synchronous Qt setters. On None return its existing QString clone.
On Some construct the new QString once, compare Qt strings directly, publish a
clone and return the original command's QString even if a signal reenters.
Release mutable Rust borrows before emitting Qt signals. Share the existing
notice-precedence calculation, preserving asynchronous writer errors.

Inspect each command's change flag before relying on it. In particular,
selecting the already active profile/space from settings or history really
changes route to browser, although the baseline reports changed=false. Preserve
the separate persist decision and make actual UI changes observable. Errors
from an asynchronous writer must appear on the next otherwise-no-op dispatch.
New-tab synchronous active_id and ordinary signal/return-value QML deduplication
must keep working. Avoid an unnecessary conversion of the current QString to a
Rust string solely to return an unchanged snapshot.

Also correct the conservative no-op flags in `tabs.rs` for `activate`,
`set_mode` and `reorder_tabs`, after normal validation. A repeated pane mode
can genuinely reorder panes, so compare the computed pane list rather than
only the mode enum. Identical navigation remains a real command and must not
be suppressed. Inspect `verification/noop-design.md` outside the repository
for source-backed details; the task brief remains the requirements.

Tests: unchanged page metadata takes no-snapshot path; real metadata and route
changes produce updates; same-profile and same-space selection from another
route produce updates; invalid commands preserve state; async writer failure
is surfaced by an otherwise no-op call; public dispatch still returns a full
snapshot. Run core tests and relevant bridge validation available locally.
Cover repeated activation/mode/order and a repeated mode that really reorders
split panes if their flags are changed.
If the native bridge cannot compile because the C++ SDK is unavailable, state
that precisely and keep the diff reviewable. Do not invent a mock build claim.
No localized delta protocol or persistence rewrite yet. Commit and report.

## Task 4 — Keep lifecycle work local to its owning tab

Implements audit items 3–4, with focused validation for 11–12. Primary files:
`qml/TabSurface.qml`, `qml/DownloadsModel.qml`, `qml/TranslationController.qml`
and focused tests under `scripts/`.

Place the existing deepSleep enabled guard before constructing eligibility
facts. Narrow translation protection using the existing job's tab/profile/view
ownership. Inspect the Qt download API and retain a download's originating view
when available; distinguish active download ownership from profile retention.
Keep `hasActiveForProfileKey` for retaining private/profile resources. Never
destroy a profile needed by an ongoing download.

Separate the reason to defer new freezing from an explicit reason to wake a
frozen view. An unrelated translation/download must not wake all retained
surfaces. Active/visible UI, media, reader, PiP, authentication and engine
recommended-state protections remain effective. Define conservative behavior
for a download with no originating view without waking unrelated frozen tabs.
Do not grow a generic policy framework or add timers/settings.

Verify actual production expressions in Qt QML. Tests must cover the owning
view, unrelated views including another profile, task completion, cancellation,
unknown download owner and disabled/enabled deep sleep. Preserve the existing
memory-policy tests. Root will run PDF rendering regression after integration.
Use synthetic lifecycle objects where necessary but label their scope; add a
real WebEngine lifecycle test only where it resolves a concrete remaining risk.
Commit and report.

Source review is available at
`/workspace/scratch/effcfeb2da68/verification/lifecycle-design.md`. Qt6.12's QML
request property is `download.view`, not `page`. Capture its identity during
acceptance; a captured JS QObject wrapper can stay truthy after destruction.
Unknown at acceptance and known but later closed are different cases. The
positive wake predicate needs its own notification even while a defer-only
reason already holds maySleep=false. Include a small sandboxed loopback native
download check of request.view identity/accept/completion; this resolves the
remaining real Qt ownership integration risk. Wire the focused lifecycle tests
into the existing Qt runtime CI job without adding a separate runtime install.

## Task 5 — Check and parse the same vault bytes

Implements audit item 7 independently of Task 4. Primary files:
`crates/oriel-vault/src/files.rs` and existing tests.

Read each existing vault copy once for a check-and-parse operation, compute its
SHA-256 fingerprint and parse those same bytes. Avoid rereading between the
fingerprint comparison and parsing. Keep file size/type/symlink restrictions,
expected fingerprint semantics, lock ownership, error vocabulary and all write
durability behavior. Where a small shared helper makes open/read reuse safe and
clear, use it; do not introduce a cache retaining decrypted secrets or raw
encrypted copies indefinitely.

Cover changed-on-disk data, a corrupt main with valid backup, missing copies,
malformed/oversized/symlink files and successful unlock/recovery using existing
tests plus focused additions only where the new read path lacks coverage.
Run the vault suite in release (scrypt makes debug unnecessarily expensive).
Do not weaken crypto parameters or remove checks to make the suite faster.
Commit and report.

## Task 6 — Transfer model data into the single translation worker

Implements audit item 6. Primary files: first-party
`assets/translation/engine.mjs` and translation engine tests. Do not modify the
vendored Bergamot sources.

Use the existing single-worker architecture to avoid retaining and cloning
source ArrayBuffers after verified models have been handed off. Prefer native
transfer of unique model/shortlist/vocabulary/quality buffers on the cold
loadTranslationModel call. A vocabulary buffer can be shared by multiple roles,
so transfer identities must be unique. Release the corresponding backing-cache
entry only at a safe handoff boundary, so subsequent batches use the worker's
loaded model and failed/cancelled loads remain retryable after engine reset.
Keep the ready worker available for later same-pair translations.

Preserve SHA-256/size/path validation, cancellation during initialization and
load, failure propagation, pivot pairs and all worker shutdown behavior. Do not
add allocations/collections to ordinary translate RPC calls just to handle rare
model loading. No generic cache layer or idle-engine timer.

Add meaningful no-network tests around real first-party engine flow and a
worker adapter with actual structured-clone transfer semantics: deduped buffer
handoff, successful subsequent translation without new model reads, failure,
cancellation and distinct pivot buffers. Use real WASM/model fixtures if already
available; if absent, state that limitation without claiming renderer/RSS
numbers. Run relevant JS/translation tests. Commit and report.

## Task 7 — Remove the two measured remaining no-op allocations

This is a measured follow-up to audit item 5, after Task 3 and the initial
release after-run. At 160 tabs the new no-op path requested 85 bytes through two
allocations and two reallocations. Source inspection accounts for them:
temporary title collection (8 + 16 + 32 bytes) and parsing a 29-byte stored URL for
a history operation that cannot happen in the fixture. The analysis is at
`/workspace/scratch/effcfeb2da68/verification/noop-allocation-followup.md`.

In `crates/oriel-core/src/tabs.rs`, keep the optional title borrowed, truncate
it at a Unicode character boundary with identical 240-character semantics,
compare first and use existing String capacity only when the title changes.
Do not trim or normalize differently. Skip history URL parsing/search only
when neither a visit is requested nor a previous visit ID exists. Preserve all
validation order, loading/URL changes, inactive-profile behavior, late closed
events and previous-visit title correction. Do not short-circuit the whole
handler just because the title matches. No new cache, parser or abstraction.

Add focused coverage for empty/Unicode/overlong title equivalence, a changed
title using the same semantic truncation, and unchanged-title events that still
must validate or update loading/history. Run the core suite and self-review.
Root repeats the exact no-op allocation and uninstrumented timing scenarios
only after this code is reviewed. Zero allocations is a hypothesis until then.
Commit and report separately from the already reviewed Task 3.

## Task 8 — Integrated evidence, measured follow-up and finish

Root coordinates this task after all production tasks and reviews. Re-run the
same release core probes against the new worktree with timing and allocation
instrumentation separated. Include the new desktop-relevant no-op API as its
own clearly named scenario while preserving old full-dispatch comparability.
Use moderate valid tab counts. Do not make timing runs compete with other
compiles or tests.

Run focused native Qt lifecycle and existing direct/cross-origin PDF regression
with the prepared PDF.js fixture. Keep privacy settings and sandbox enabled.
Run the relevant production quality gates once and review the whole branch.

Publish an honest completion table for all twelve items: implemented, partial,
measurement pending, or blocked on native macOS/original user document. For
items 8–9 record the concrete remaining design constraints (inactive-profile
metadata, history changes, reentrant snapshot coalescing, copy-before-save).
Do not infer full-browser speedup, battery improvement or RAM savings from
core-only or fake-lifecycle results. The final report must show the graph,
changes, measured evidence, limits and a reviewable diff/branch.
