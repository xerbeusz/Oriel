# Oriel Core

Platform-neutral Rust state used by the native Qt desktop adapter.

`Core::load(PathBuf)` opens a separate absolute application-data directory.
`Core` is `Send`, so startup can load it on a worker before transferring it to
the GUI owner. It has one mutable owner after startup; it is not a shared
concurrent state object.

`dispatch(action, payload)` validates and changes in-memory browser state, then
returns the complete public snapshot. Input-validation errors leave the state
unchanged. Disk failure is reported through `notice`; `flush()` is the explicit
durability barrier and returns an error if persistence failed. Closing the UI
must respect this error instead of claiming that changes were saved.

## Snapshot and action details

- `tabs` includes the active profile's tabs in all its spaces. Filter by
  `active_space` when rendering the strip. `panes` are the visible tab IDs.
- `profiles` contains safe `{id,name}` metadata. `spaces`, `bookmarks`, settings
  and history always belong to the active profile.
- IDs, including initial container IDs, are UUID strings.
- `zoom` is a multiplier: `1.0` means 100%, accepted range 0.25–5.0.
- History `at` values are Unix milliseconds. History is emitted in the public
  snapshot only when `route == "history"`; use `suggestions(query)` for local
  address suggestions instead of copying the full history to every UI frame.
- Supported routes: browser, bookmarks, history, downloads, settings, vault.
- Pane modes: single, two, three, four, grid. The UI owns geometry and gives
  frame and web content the same native layout container; the core never runs
  a second competing animation clock.
- `new_tab` accepts optional `url`, `private`, `source_id`, `container_id`.
  A popup with `source_id` inherits the source's private flag and container;
  it cannot fall back into another profile. Dispatch returns the new active ID
  directly for synchronous native new-window creation.
- `page_update` changes page metadata without triggering a new navigation.
  `visited:true` records completed, allowed HTTP/HTTPS navigation once per load.
  Later title updates modify the same visit. Events for closed tabs are ignored.
- Private tabs are excluded from automatic history, session and closed-tab
  persistence. Explicitly bookmarking a private page remains a deliberate save.
- `suggestions` returns at most six unique local `{title,url}` results, with a
  query limit of 1000 characters. Private tabs use bookmarks/private tabs and
  exclude normal history and normal tabs.

Settings: `search_engine` (duckduckgo/google/brave/startpage), `restore_session`,
`sidebar_collapsed`, `record_history`, `reduce_motion`, `theme`
(light/dark/system), `home_page`, and `download_directory` (empty or absolute).
The engine adapter must actually apply the corresponding appearance/behavior.

## Persistence

Encoding, atomic replacement and fsync run on a dedicated storage worker.
Snapshots are coalesced; history/bookmark collections use copy-on-write sharing
so a split-ratio update does not clone every history record. A lifetime OS lock
prevents two writers. Fingerprints additionally detect outside modifications.

Both `state-v1.json` and `state-v1.json.bak` receive a new revision before flush
acknowledges it. Recovery uses the highest valid revision, so an interrupted
two-copy deletion does not resurrect the older history. Unrecoverable malformed
files are preserved and load fails. New files use 0600 and new data directories
0700 on macOS/Linux.

This public browser/session state is JSON, **not encrypted**. Passwords and
TOTP keys belong to the separate `oriel-vault` crate and must never enter this
state. Electron safeStorage envelopes are not imported or downgraded.

The engine adapter implements actual page rendering, cookie/storage profile
isolation, private nonpersistent profiles, navigation cancellation, permissions,
downloads, keyboard shortcuts and media controls. This crate does not claim to
port the legacy terminal, ad blocking, Chromium cookie migration, profile layers,
or the old per-space parked pane stacks. Layout mode is currently per profile;
changing space returns to a single visible pane.

Run `cargo test -p oriel-core` for state, private-mode, profile isolation, exact
tab ordering, navigation validation, recovery, deletion, writer-lock and local
suggestion checks.
