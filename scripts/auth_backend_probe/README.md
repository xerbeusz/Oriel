# Authentication backend probe

This optional test adapter connects the Qt browser fixtures to the **production**
vault implementation without building the Qt desktop backend. Use only a temporary
data directory and synthetic credentials.

It compiles these production files directly, without copying their behavior:

- `crates/oriel-desktop/src/backend/context.rs`: native frame and login guards.
- `crates/oriel-desktop/src/services/operations.rs`: inspect, save, unlock and fill operations.
- `crates/oriel-desktop/src/services/fill.rs`: isolated-world fill-script generation.
- The `oriel-vault` crate: encryption, persistence, revision checks and record scoping.

The build script includes the production `erase_secrets` function from
`services.rs`; it fails if that function can no longer be located.

## Build and run

```sh
cargo build --locked --manifest-path scripts/auth_backend_probe/Cargo.toml
scripts/auth_backend_probe/target/debug/oriel-auth-backend-probe --root /absolute/temporary/directory
```

The crate has its own workspace and lockfile, so it does not pull in the desktop
Qt build. `cargo test` with the same manifest also runs the included production
context-guard tests.

After building, run `python3 scripts/auth_backend_probe/test_probe.py` for an
IPC roundtrip through inspect, encrypted save, process restart, wrong/correct
unlock, account lookup and scoped fill. It also checks lock/tab/container denials
and verifies that neither encrypted copy contains the synthetic plaintext.
Debug builds spend several seconds in each real scrypt derivation.

## JSON-lines protocol

Each input line is an object containing `request_id`, `action`, `payload`,
`snapshot`, and `profile`. The snapshot uses the desktop state shape:

```json
{
  "route": "browser",
  "active_profile": "fixture-profile",
  "active_id": "fixture-tab",
  "tabs": [{
    "id": "fixture-tab",
    "private": false,
    "profile_id": "fixture-profile",
    "container_id": "fixture-container",
    "url": "https://fixture.example/login"
  }]
}
```

The response echoes `request_id` and contains `result` (the production operation
result), `status` (the real vault status, with `profile_id` and `busy: false`), and
`keychain_available: false`. A Qt adapter should apply the status before invoking
its operation callback, matching the desktop delivery order. The protocol is a
private pipe; fill responses contain the generated script and its synthetic
credential. Do not copy raw requests or responses into test logs.

`unlock` creates a vault when none exists; production master-password rules apply.
The adapter exposes status, unlock, lock, list, save/remove, login inspect/save,
and the five `frame_*` operations. The frame operations call the actual production
context guards before any secret lookup. Files are stored under
`<root>/profiles/<profile>/vault`.

Two adapter commands support assertions:

- `__probe_reopen`: drops the current `Vault` and opens its encrypted files again,
  leaving it locked. Restarting the process with the same temporary root proves
  persistence across a process boundary as well.
- `__probe_canonical_origin`: returns the real `oriel_vault::canonical_origin`
  result for `payload.url` without a credential operation.

## Coverage limits

This adapter is a serial, synchronous test host. It does **not** exercise the
desktop CXX-Qt bridge, worker-thread queue/epoch scheduling, idle timeout, native
window lifecycle, or the user's existing profile data. Qt fixtures separately
exercise the production renderer agent and QML controller.

The three `platform::ffi` Keychain functions are explicitly unavailable stubs:
remember/forget return false and read returns an empty string. They never access
the macOS Keychain, and their result must never be reported as a Keychain test.
All encryption, durable storage, record matching, and fill script generation use
the real production implementations.
