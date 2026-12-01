# Oriel Vault

Rust password and TOTP storage for a single Oriel profile. The desktop creates
one `Vault` on its serial background worker using that profile's own vault
directory. Crypto and file commits are blocking operations on that worker;
they must not run on the Qt GUI thread.

## API

- `Vault::open(PathBuf) -> Result<Vault, String>` takes an absolute directory,
  acquires a lifetime OS advisory lock and checks existing encrypted files.
- `unlock(&mut self, &str) -> Result<(), String>` creates a vault only when no
  existing vault is present; new master passwords require at least 12 nonblank
  characters. Existing vaults require authenticated decryption.
- `lock()` drops and wipes owned key and credential buffers. The caller must
  separately clear its own master-password input and any revealed values.
- `status() -> Value` contains `exists`, `configured`, `unlocked` and `notice`.
- `list() -> Value` returns metadata only: `id`, `origin`, `container_id`,
  `username`, `label`. It is empty while locked.
- `upsert(Value) -> Result<Value, String>` accepts optional `id`, plus `origin`,
  `container_id`, `username`, `password`, optional `label`; returns metadata.
- `remove(&str) -> Result<(), String>` durably removes a password from both
  the main and recoverable copies before acknowledging success.
- `reveal(&str) -> Result<String, String>` explicitly returns a chosen password.
- `fill(id, origin, container) -> Result<Value, String>` returns
  `{username,password}` only for that exact HTTPS origin and container.
- `import_legacy(&Path, &str) -> Result<Value, String>` explicitly reads a
  selected GLASS V1/V2 file and merges it. The source file is unchanged; existing
  destination accounts win on duplicates. Container IDs remain unchanged.

The engine adapter must check the **actual current focused frame**, HTTPS
origin and engine container immediately before injecting a requested fill.
Web content must never have direct access to these APIs. Pending replies must
be rejected if the user changes profile, locks the vault or navigates away.
Never publish revealed values in the general application snapshot or logs.

## TOTP

`list_codes`, `add_code`, `remove_code`, `code`, `export_codes` and
`import_codes` implement local 2FA. `add_code` accepts `setup` (Base32 or an
`otpauth://totp/` URI), `origin` (HTTPS or null), `container_id`, optional
`username` and `label`. Supported algorithms are SHA-1, SHA-256 and SHA-512,
with six or eight digits and periods between 15 and 120 seconds. `code` returns
`code`, `expires_at` and the compatibility alias `expiresAt`, in epoch
milliseconds. Metadata never contains the TOTP secret.

Exports return an **encrypted JSON string**, intended for a user-selected file.
Their separate backup password requires at least 16 nonblank characters.
Imports preserve origin and container scope; they do not silently merge
different containers into a default container. QR-image decoding is a UI
feature, not provided by this crate; pasting an otpauth URI is supported.

## Format and durability

The vault uses the existing `glass-security-vault` V2 envelope, AES-256-GCM,
16-byte salt, 12-byte nonce, 16-byte tag and AAD `glass-security-vault:2`.
The key is derived with scrypt `N=131072`, `r=8`, `p=1`, 32-byte output.
Explicit legacy imports support V1 with `N=65536` and no AAD. TOTP exports
use the separate `glass-security-totp:2` AAD domain.

New revisions are stored **inside authenticated ciphertext**. Recovery
authenticates both copies and uses the newest valid revision. Atomic file
replacement, file fsync, directory fsync and `0600` file permissions are used
on macOS/Linux; newly created vault directories use `0700`. An outside file
change blocks writes rather than overwriting it. A structurally damaged main
file can be preserved for manual recovery before an authenticated backup is
restored. If neither copy authenticates, nothing is replaced.

No plaintext fallback, automatic import, telemetry or network requests exist
in this crate. Owned key, password and TOTP buffers use `zeroize`; this is not
a claim that every temporary copy inside Qt, JavaScript or the OS is erased.

## Validation

Run `cargo test --release -p oriel-vault`. Tests exercise production KDF costs,
wrong passwords, authenticated corruption detection, recovery, scope checks,
single-writer exclusion, external-change protection, deletion from both
copies, original Node-generated GLASS V1/V2 fixtures, RFC 6238 TOTP vectors,
and encrypted TOTP export/import. Fixtures contain synthetic public test data.
