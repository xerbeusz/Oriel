# Completing the performance work and source handoff

Baseline: `1e6959578528e1d9fd2965538870ce48852e66a9` (draft PR 6).
User objective: finish the remaining planned work with clear, direct, efficient
code, then deliver complete source that the user can compile on their Mac.
This is a continuation of Oriel, with existing state and file formats retained.

## Global constraints

- Work in `/workspace/scratch/effcfeb2da68/Oriel-performance`, branch
  `perf/completion`. Keep the prior foundation series independently reviewable.
- Preserve full Core and desktop dispatch results, synchronous new-tab IDs,
  profile/container/private isolation, history, navigation and animations.
- Preserve exact durable-command boundaries, flush/error semantics, locking,
  recovery, external file-change detection, backups, fsync and private exclusion.
- Keep one owner of mutable state. Use standard ownership and small explicit
  interfaces; no generic event bus/cache framework, new dependency or setting.
- Preserve all current PDF/privacy and lifecycle protections. Native Chromium
  sandbox stays enabled. No global weakening of OS policy or security controls.
- Private supplied documents and derived content stay out of public Git/CI.
- Changes to tests must exercise production behavior, not source spelling.
  Distinguish native execution from adapter tests and measured work from estimates.
- No merge, binary release, or paid macOS workflow. Linux native verification and
  a draft branch/PR are within this continuation. Mac hardware measurements need
  the user's eventual local run; supply an executable procedure and label gaps.
- Commit each task after its focused tests and self-review; independent task
  review and final integration review precede final source export.

## Execution order

1. Item 9: cheap immutable durable-version capture and bounded writer backlog.
2. Item 8: localized metadata delivery integrated with the stable save boundary.
   Measurement-triggered Task 5 follows this step before native stress: share
   retained history and bookmark records without cloning their strings.
3. Items 10–12: native backend build, actual-app regression and sustained workload,
   including actual PDF/embed pixels and optional verified model inference.
4. Source-only inventory and local build handoff.
5. User-requested advanced regression gate in the ordinary Mac build (Task 6).
6. Final review, native CI, reproducible source archive and clean-extraction checks.

The first two changes share the command boundary and must be implemented
sequentially. The native task tests the resulting producer/consumer contracts.
The private original PDF can be examined independently with the existing Qt
runtime while production changes are implemented.

## Task 1 — Coalesce durable versions before preparing the persisted document

Implement audit item 9. Scope: core model/mutation sites, commands, writer and
focused tests; no desktop/QML changes. The read-only design is in
`/workspace/scratch/effcfeb2da68/verification/completion-persistence-design.md`.
The following decisions are binding, rather than unchosen alternatives.

Change Document.profiles to Vec<Arc<Profile>> and Profile.tabs/closed_tabs to
Vec<Arc<Tab>>. The existing serde rc feature preserves the same JSON format.
Use Arc::make_mut for the selected profile/tab only when mutation is needed.
Keep history/bookmarks shared as they are. At no-op metadata/selection paths,
perform immutable validation/comparison before detaching shared state. Do not
move a whole-document deep clone onto the next GUI mutation with Arc<Document>.
No wrapper collection or new mutation framework is required.

Capture a cheap immutable document version at each existing persist=true
boundary, after revision advancement, and at initial load save. Check the sticky
writer error before capturing. Do not read live Core later on a timer: private,
loading-only or route changes after that point must not change the durable cut.
The public full/change-aware dispatch APIs retain their existing semantics.

Use a single replaceable pending immutable version behind a short-held mutex,
with capacity-one wake/control communication. save is nonblocking with respect
to disk and replaces obsolete pending work; it does not hold a lock while dropping
old versions. try_send(Wake) may treat Full as already signalled; disconnected
worker remains an error. Flush and Stop remain ordered barriers from the single
producer and wait for an in-flight batch plus the surviving pending version.
Keep the existing 35ms quiet window. Track last save time with pending state so
an update racing a timeout gets its full remaining quiet window; Flush/Stop do
not wait for quiet. Never acknowledge flush solely because the slot is empty.
Bound the backlog to one pending version plus one in flight; this is a version
bound, not an assertion about fixed RAM.

Only the writer projects a surviving version for storage: remove private or
restore-disabled tabs/closed tabs, repair active space/tab/panes, then serialize.
Use the existing model policy in one mandatory persistence-bytes boundary. Raw
shared versions may temporarily contain private entries in this same process;
no raw version may reach a file, temporary file, log or backup. Explicit private
bookmarks retain existing deliberate-save semantics. The same projected bytes
reach both files, with the original lock, size bounds, stamp checks, atomic writes,
fsync and recovery behavior. Do not promise rollback after one atomic replacement
has succeeded. Do not retain obsolete shared versions beyond the bounded mailbox
and in-flight work. Avoid changing unrelated validation/serialization behavior.

Regression requirements: durable A/B then route/loading/private-only changes
before flush must preserve the correct earlier durable revision and content in
both files. A later durable command while a private tab is active must still
project private identifiers/URL/title/panes out. Cover inactive-profile updates,
history late corrections/clear/remove, restore-disabled sessions, explicit private
bookmarks, empty/private-only spaces, reopened tabs and matching backup bytes.
Preserve lock/conflict/recovery/no-op suites; add backup-only external edit coverage.
Use a deterministic test-only consumer gate for rapid slot replacement and saves
while another version is in flight, flush with/without pending, and Drop with
pending. No timing-flaky sleeps for the 35ms correctness contract. Verify bounded
pending count and latest durable state after restart without demanding one disk
commit under arbitrary scheduling.

Root will measure matching 50/160-tab public commands before/after, including
caller-thread drops, several profiles and populated history. Record known costs:
profile metadata/handle detachment, changed tab strings, history vector COW and
obsolete-version release; do not claim constant-cost commands. Run the core
suite and formatting, self-review and commit. Report tests and any limitations.

## Task 2 — Deliver accepted page metadata without rebuilding the whole UI state

Implement audit item 8 after Task 1. Scope: core commands/tabs/snapshot/tests,
desktop backend, Main/TabSurface/Sidebar QML and focused production-function/
real Qt presentation tests. Read-only design:
`/workspace/scratch/effcfeb2da68/verification/completion-local-updates-design.md`.

Keep full Core::dispatch/dispatch_if_changed and desktop dispatch semantics.
Only TabSurface.updatePage currently ignores the full command return; give it
a dedicated Main.updatePage/backend updatePage path. Share argument validation,
mutation and durable commit logic. A small stack PageEffect may carry already
found indices and whether tab/history changed; do not allocate JSON in the general
handler. Return unchanged, authoritative local metadata, or a full fallback.

Local data contains safe baseRevision/revision, activeProfile, and optionally
one accepted active-profile tab's id/title/url/loading. Do not echo raw input.
An inactive-profile event advances revision without revealing its source fields.
Use full fallback for a changed published notice or actual active-visible history
mutation; ordinary metadata and loading-only history-view updates stay local.
Use full fallback around unsafe JavaScript integer revisions, malformed/missing
scope/base, and consumer reentrancy. No second history renderer is required.
An unchanged event with unchanged notice performs no serialization or notification.

Preserve stateJson as a complete authoritative property through a custom read
accessor, one lazily initialized current QString and the last compact page update
QString (empty means a full publication). Verify syntax against pinned CXX-Qt
0.10 before changing the declaration. A GUI-thread OnceCell is appropriate:
mutable publication invalidates/seeds it; explicit full getter initializes once.
Materialize using the exact sampled published notice, not a later unsignalled
writer error. Expose latestPageUpdate for the synchronous notification handler.
The same stateJsonChanged signal remains usable by legacy consumers, who read
the full property on demand. A dedicated page callback returns empty success or
the existing error JSON; its signal is the sole successful update application.

Stage full/patch, notice, profile and publication identity before any signal;
no mutable Rust borrow spans callbacks. Preserve vault epoch/cancellation order.
Suppress stale outer notification if a nested full or local publication replaced
it, while returning the original full command result. Main.act keeps complete
synchronous responses. After a local update, a subsequent explicit full/no-op
request must read current state, never the older serialized snapshot.

Full and local QML application share the existing applying/pending mechanism.
A busy or mismatched local delivery requests one deferred full resync, which
reads current complete stateJson at execution time. It must not replay commands
or retain only the last delta as if that were complete state. Invalidate lastApplied
when accepting local work. Apply correct revisions, including revision-only events.
Keep root.state, state.tabs, structural visible/pinned arrays and closing rows
stable on ordinary metadata. Update the canonical JS record in place, assign a
new tabState object only to the owning surface for Qt notifications, and update
only changed title/url/loading ListModel roles for a matching nonclosing row ID.
Do not use the core tab index as a physical model index. Update active toolbar/
window title and pinned sidebar label from the owning surface's notified tabState.
No pane layout, profile cleanup, unrelated surface notification or structural
ListModel/delegate change is needed for an ordinary patch.

Test round-trip equivalence to a fresh Core snapshot on the same instance, empty/
Unicode/canonical URLs/loading/visits, inactive/private isolation, another space,
visible/hidden history and caps/late events, errors and asynchronous notices.
Test nested full/local publication from vault/state signals, several events during
application, gap/profile mismatch and a newer event before deferred execution.
In real QQmlEngine capture root state notifications, model structural signals,
unrelated surface changes, active/pinned labels and a closing row before the target.
At 50/160 tabs, ordinary changed metadata must perform zero full snapshot builds,
encodes/parses or structural model changes. Keep the prior zero-allocation no-op
fixture. Native CXX-Qt build is a required integration gate in Task 3. Commit/report.

## Task 3 — Native application verification and repeatable sustained workloads

Complete all feasible remaining validation for items 10–12 and supply a runnable
Mac profiling procedure. Read-only design:
`/workspace/scratch/effcfeb2da68/verification/completion-native-validation-design.md`.
Private PDF verification is independent; do not copy private inputs into Git/CI.

Add a current-commit Linux native CI job using Qt6.12.1, WebEngine6.140.0,
Rust1.100.1, pinned existing installers and the required libgl-dev link library.
Use the historical format-preview native job as a build precedent, not its pinned
old checkout. Install matching display/runtime dependencies. Compile/test the
actual desktop/CXX-Qt crate and release executable. Check runtime libraries.
Run the ordinary production package smoke and the existing actual-app auth test
with their correct respective binaries/fixtures. Sandbox stays enabled; choose a
supported runner/runtime rather than weakening host policy if launch is blocked.

Add a separate PerformanceSmoke.qml test driver selected only inside existing
fail-closed empty-profile package-smoke plumbing by --oriel-performance-check.
Normal launches must not load it. Reject malformed/lone subtype arguments before
Qt or user state is opened. Reuse the production app/controller/actions/surfaces,
not a test replacement backend. Give asynchronous phases explicit identity and
deadlines; release test-held references after closing objects. No shipped QtTest
runtime dependency, remote debugger or page-accessible privileged test API.

Add a stdlib-only scripts/performance_smoke.py accepting --binary or --app,
--seconds and a new/empty output directory. Set up isolated loopback fixtures,
strictly empty data/download roots and per-run smoke ID, monitor only its child
process group, require successful phase markers plus exit status, and always reap
its own children. No personal profile or settings changes. Capture bounded stage
records and process samples. Use standard Qt image encoding (PPM) for necessary
actual-view captures and validate captures with painted/empty controls.

Workloads: real loaded tabs across profile/container/private scopes, background
metadata, activate/close and no resurrection; actual download owner close with
profile retention, exact completion/cancel and cleanup; production freeze/discard/
restore with DOM token verification; direct raw PDF, cross-origin raw PDF iframe,
PDF.js top-level and cross-origin PDF.js iframe, both privacy settings and after
restoration. Pixel checks must discriminate body glyphs from headers/rules/bullets.
Keep synthetic fixtures in public CI; accept optional local private PDF only through
bounded loopback and private output. External PDF.js fixture stays hash-verified.
Use existing verified translation-model definitions; real inference/WASM fixtures
may be downloaded into isolated CI scratch, verified by size/SHA and never bundled.
Model absence is an explicit skip unless the run requested that phase. Preserve
production download consent outside the explicitly provisioned test environment.

Short CI control workload:180seconds; sustained CI workload:900seconds on the
same compiled binary after warm-up, including at least one uninterrupted natural
freeze/deep-sleep window. Support7200seconds for the user's Mac soak. Explicit
accelerated control and naturally observed transitions must be recorded separately.
Samples every5seconds(short) or15seconds(sustained), with parent and renderer counts,
RSS and CPU; Linux PSS if readable. RSS sums double-count shared pages. Do not call
CPU energy, count retention alone a leak, or a short run a multi-hour soak. Record
matched quiet-phase samples and failures rather than imposing arbitrary RSS limits.
A minimum native-gate pass cannot conceal a failed stress assertion.

Include Mac commands for the exact built app, machine/runtime/provenance metadata,
separate Instruments time/allocation passes and target-specific limitations.
Actual Mac frame/energy/long-session numbers remain pending until run on Mac.
CI timeout must allow SDK/build plus the specified workloads. Preserve actionable
failure logs and small fixture-only summaries; never upload profile/vault/key data.
Commit/report and run available local tests before native CI integration.

## Task 4 — Final evidence and a source archive that builds after extraction

Root coordinates final portable/core/Qt gates, the compiled native CI result,
private original-PDF matrix and whole-series review. Resolve source findings and
native failures; do not label missing hardware measurements complete. Repeat core
probes with identical before/after fixtures and attribute delivery vs persistence
cost. Include populated-history/profile cases and no-op regression. Write clear
results and remaining actual-Mac steps, with tested commit/tree identifiers.

Prepare full source from the final reviewed commit, with all lockfiles, crates,
QML, assets, scripts, licenses/notices and vendored translation WASM. Exclude Git
metadata/build products/downloadedSDKs/models/personal data and diagnostics. Do
not change formal release version merely to name the archive; identify source by
its exact commit. Preserve executable modes. Compare archive path set, bytes and
modes to Git blobs; CRC-test and SHA256 the ZIP; validate cargo metadata and build
entry point in a fresh extraction. Build helpers and promised profiling commands
must work without a Git index; if source-only quality enumeration needs Git,
provide a verified source manifest fallback rather than silently skipping files.

Provide a Polish getting-started guide with the normal setup/build commands, the
printed unique app output path, and the optional isolated native workload. Keep
instructions short, with pinned versions/minimummacOS and first-setup network
requirements. No installer signing or public binary release is included. Publish
a draft completion branch/PR, preserve verified source provenance, and deliver an
actual source download plus separate evidence. Git-backed source stays in Git;
standalone private evidence is saved separately.

Implementation scope for this task is the source-only handoff. Root owns the
final measurements, publication, archive creation and independent verification.
Use the bounded design in
`/workspace/scratch/effcfeb2da68/verification/completion-source-handoff-design.md`.
Add one small `scripts/source_inventory.py` shared by `check-source.py`,
`full_app_auth_qt_test.py` and the native runner's source provenance. Use Git only
when its actual top-level root is exactly this project (including worktrees);
preserve working-file behavior in that case and never silently fall back on a
Git error. Otherwise require and verify `SOURCE-MANIFEST.json`. An enclosing
unrelated Git repository must not supply this project's inventory.

The export manifest has exactly `schema_version`, `commit`, `tree`, `files`.
Version is integer 1. Commit and tree are full lowercase 40-hex IDs. Files are
sorted by path; each has exactly `path`, `mode`, `size`, `sha256`, with mode
string `100644` or `100755`, a nonnegative integer size and full lowercase
SHA-256. The manifest excludes itself. Verify unique safe normalized relative
paths, regular files, no symlink components, byte sizes/hashes and executable
classification. Malformed/missing/mismatched exports fail clearly; no silent
empty inventory or blanket filesystem walk. Return only recorded sources, so
unlisted private/download/build files cannot enter auth's copy. Preserve
`copy2` executable behavior and its explicit PackageSmoke replacement; verify
the original before copying, and do not copy the manifest into the derived
auth-driver tree. Normal builds may compile local edits; integrity-dependent
checks must say an edited export is no longer the unchanged archived source.
The native workload's provenance is observational: it may run locally edited
source while explicitly reporting an unverified manifest, the integrity reason
and IDs as declarations, or unknown identity if no manifest exists. Strict
checking/copying still fails; it never reads unsafe or unlisted file contents.

Propagate setup's selected Python through `ORIEL_PYTHON` into the build. Resolve
and validate `${ORIEL_PYTHON:-python3}` once in build-macos and use it for its
Python invocations. Enforce Python 3.11+ in both setup and build, rejecting an
explicit invalid override. Keep the linker's PATH `python3` prerequisite, with no new
shim/environment framework. Polish guide: Python 3.11+ as `python3`, native
Terminal without Rosetta, macOS 14.4+, Xcode 16/macOS 15 SDK+, rustup choosing
pinned Rust 1.100.1, Qt 6.12.1/WebEngine 6.140.0 installed by setup or a complete
existing Qt 6.12.x, and first-build network access. Commands are
`bash scripts/setup-macos.sh --build`, then `bash scripts/build-macos.sh`.
Explain the exact printed `PASS — standalone candidate:` path under
`~/Applications/Oriel Builds/`, unique `dist` ZIP/build record, and the implemented
isolated native runner commands. Label history replay/release provenance as
Git-only; preserve the existing formal version numbers. Task 6 will add the
newly requested mandatory advanced build gate after this source-only task.

Focused tests use real temporary trees for Git/no-Git inventory, parent-repo
confusion, malformed/duplicate/unsafe paths, missing/wrong bytes/modes, symlinks,
unlisted private exclusion and auth's copied executable. Root creates the ZIP
from the final immutable commit using git archive plus this one generated
manifest. No generic export framework is needed in the product repository.

## Task 5 — Share retained history and bookmark records

This bounded addition follows Tasks 1–2 and precedes Task 3's final native runs.
The paired public-Core probe at baseline 1e695957 and candidate 48f2427 found
ordinary 160-tab title publication down to 39 caller allocations, but a 3000-entry
history insertion or late-title correction still takes 9050/9045 allocations.
The retained history vector deep-clones every Visit's strings. Complete raw
results and scope are outside Git in verification/completion-probes. This task
finishes the measured persistence preparation cost from original audit item 9.

Keep the existing outer Arc on history and bookmarks, but store each Visit and
Bookmark behind its own Arc: Arc<Vec<Arc<Visit>>> and Arc<Vec<Arc<Bookmark>>>.
Preserve the existing file format through serde rc, field order/semantics,
validation, caps, ordering and public APIs. Detach the outer vector only for
accepted membership/record changes; detach only the record that is actually
edited. Compare immutable fields before detaching on a genuine no-op. Apply
the same straightforward ownership pattern already used for tabs, with no
wrapper collection, index/cache, event bus, persistent-container dependency or
new setting. Do not remove the outer Arc: ordinary profile metadata changes
must not copy the history/bookmark handle vectors.

Preserve every durable capture, writer privacy projection, bounded mailbox,
flush/error/conflict/recovery contract and localized publication from prior tasks.
Preserve visit insertion/cap eviction/late correction, history clear/remove and
no resurrection, explicit bookmark behavior and private-tab exclusion. Existing
accepted JSON must load identically and both saved copies must remain equal.
Raw shared versions stay inside this process; private source data is not allowed
in output files, logs, Git, CI or fixtures.

Use production behavior to test that retained versions keep their old record
contents while the live Core updates the right record, unchanged records remain
shared, removed records do not reappear, no-op identity is retained, and public
full/local outputs and restart contents agree. Reuse existing deterministic
writer gates and public fixtures rather than adding production instrumentation.
Run the focused tests while iterating and the complete core suite once, plus
scoped formatting and Clippy. Do not touch the paused Task 3 source files or
format the entire workspace. Commit only Task 5 core/test paths.

Record the tradeoff: one separately allocated shared owner for each newly loaded
or created Visit/Bookmark; reference-count metadata and indirection in exchange
for avoiding repeated full-string clones. The outer handle vector may still
copy and its atomic references may still be released on the caller thread.
No constant-time, zero-allocation mutation, total-RAM or renderer-time claim.
Root will rerun the same public-Core cases with the unchanged harness and the
same baseline-generated seeds, including no-op, active/inactive profiles and
full history. Stop after the concrete measured cost is addressed; do not broaden
this into a new data architecture. Self-review, commit and report.

## Task 6 — Gate ordinary builds on the reconstruction's regressions

The user explicitly requested an advanced test inside the source build script.
Implement it after Task 4, using the bounded design at
`/workspace/scratch/effcfeb2da68/verification/completion-rebuild-gate-design.md`.
This is an automatic build gate, not a browser setting or an optional claim.
The existing normal startup, privacy and lifecycle policy remain authoritative.

Add a standard-library `scripts/validate_rebuild.py` taking mutually exclusive
`--app` or `--binary`, required new/empty `--output`, and optional
`--fixture-cache`. The packager uses the exact signed, relocated `.app` already
verified by its existing clean-launch check. The binary form runs the same gate
on Linux. Do not add duration/skip/private-document/command overrides to this
build interface. Use the selected Python interpreter and ordinary Cargo.
Run `cargo test --locked -p oriel-core -p oriel-translation` once, then the strict native runner for
180 observation seconds with required verified PDF.js and real enpl fixtures.
Core tests cover persistence/flush/restart/privacy and structural sharing;
translation tests cover model/cache boundaries and complete WASM transport under backpressure;
native tests cover the actual app and its controls. Do not replace either with
spelling assertions, simulated outcomes, universal timing or memory thresholds.

Add one native `local-page-publication` phase after the loaded background title
and pin settle, before closing that tab. Through production `app.updatePage`,
change only its title and verify exactly one revision, the target record/surface
update, and stable root-state, tab-array and unrelated surface-state identity.
Require this phase in the existing runner; do not duplicate its pixel/lifecycle
oracle or marker parser in the coordinator. Pass both external fixture paths so
the four PDF modes and two real inference jobs cannot be silently skipped.

Record a small atomic `rebuild.json` with source identity, tested executable
SHA-256, finite phase states/elapsed times/actual child exit codes, concise
failure and relative diagnostic paths. Require child success plus fresh native
summary `result=passed`, `exitCode=0`, performance mode, 180 seconds, matching
binary and provenance, no skipped phases, and the runner's complete result.
Missing/malformed/stale summaries fail. A killed parent may leave running state,
which must not be accepted. Bound subprocess waits and output; preserve failure
diagnostics and reap only owned children. No personal profile is used.

Fixture acquisition is specific to these four public immutable objects. Use a
private cache outside source (`~/Library/Caches/OrielBuild` on Mac, XDG cache on
Linux), recheck size/SHA on every hit, fetch misses/corruption once to private
temporary files with finite network/total deadlines, and atomically replace only
verified complete bytes. A fully verified preseeded cache uses no network.
Pin official PDF.js tarball 5.4.624 at
`https://registry.npmjs.org/pdfjs-dist/-/pdfjs-dist-5.4.624.tgz`, 9,968,929 bytes,
SHA256 `5c387457cd03cc2e7b9c9b1ed642e8148d1ba44c3b8e5b5b771526feb24b61b9`.
Copy only regular package.json, the runner's two pinned build modules and its
single-level standard_fonts/cmaps/wasm resources into a fresh per-run directory,
using extractfile and bounded safe paths rather than whole-archive extraction.
Read the model/lex/vocab enpl URL/size/SHA from the production registry; preserve
its `<sha>.bin` naming. Verify all three before passing them to the existing
runner. No new npm, Node, PySide or model installation in real browser storage.

Invoke the gate inside macos_bundle.py's existing candidate-cleanup try, after
verify_clean_launch and before final codesign/hash recheck and publication.
Use sys.executable and the actual output_bundle path; no console/path scraping.
Only then may the packager atomically publish its unique ZIP/build.json and
print final PASS. Embed a compact advanced_rebuild summary and gate-report hash
in the build record without circular report dependencies. A failed gate or final
signature/hash check must preserve diagnostics, remove its failed candidate,
publish no new final artifacts, and retain prior successful outputs. Retain the
existing signature/security controls and manual visual-acceptance boundary.

Share verified acquisition with the Linux workflow; run this gate in place of
its prior 180-second step, then retain the separate 900-second sustained run.
Use only public synthetic data in CI and allowlist bounded diagnostics. Update
the Polish guide with default coverage, roughly five minutes for a warm native
run plus Core/translation tests, first-use 31,574,527-byte fixture download, offline-cache
instructions and report location. Longer Mac profiling remains a separate run.

Focused tests use real temp files/loopback and small child processes: good/offline
cache, truncated/oversize/mismatched/corrupt objects, unsafe/duplicate selected
tar entries, required phase failure/missing/wrong summary and target digest,
nonempty outputs, spaces in paths, and actual filesystem publication/cleanup.
Mac operations may be replaced only at the platform boundary for portable tests;
exercise the real publication control flow, not an independent mock packager.
Run the common coordinator on the real ordinary Linux binary and all verified
fixtures after its changed QML driver is rebuilt; root repeats it from the final
fresh source extraction. Mac packaging/hardware acceptance remains unmeasured
until the user runs the supplied build on a supported Mac. Self-review and commit.

Include one public-Core allocation regression integration test at
`crates/oriel-core/tests/page_update_allocations.rs`, as detailed in the read-only
design addendum. Use a small nonallocating TLS System-allocator counter only in
that test binary: alloc/alloc_zeroed/realloc requests and requested bytes on the
calling thread, prebuilt inputs, unwind-safe scope, black_box and publication
drop inside the count. Warmup, setup, assertions, snapshots, flush and worker IO
are outside it. A known allocating control must prove the counter works.
Test each event rather than an average: repeated identical title is zero
requests/bytes; changed short title or loading toggle at160tabs is at most128
requests/32KiB; insertion at3000history cap or late correction after eviction is
at most256requests/192KiB. Verify Local/Unchanged, target, cap, order and same
corrected visit through public APIs outside the measured scope. Record a full
snapshot calibration without requiring future snapshots to stay expensive.
These coarse structural bounds must be checked in Linux debug and release;
Mac acceptance remains explicit. Any adjustment needs evidence, preserving
sensitivity to hidden whole snapshots/deep string clones. Core's one build-gate
invocation may use `-- --nocapture` to retain observations; no benchmark framework
or production instrumentation, timing or whole-process-memory threshold.

Provision Python3.12 explicitly in the Ubuntu22.04 native job before creating
its installer venv, using the verified immutable setup-python v7.1.0 revision
`6d4fd22b20465ccc0f7354476588e8df7c9ca0e0`. Its upstream action.yml uses node24
and README requires hosted runner v2.327.1+. Preserve the sandbox-compatible
image and record the actual Python patch. The source is the official immutable
release at https://github.com/actions/setup-python/releases/tag/v7.1.0.
