# Interoperability fixtures

These are synthetic test credentials, not user data. The test password is
`oriel-test-fixture-password`. The entries contain `only-a-test-fixture` and
the public RFC 6238 SHA-1 test secret.

The V2 file was generated using the supplied GLASS Browser 2.0.7
`vault-encryption.js` implementation (`deriveKey` and `seal`). The V1 file uses
that implementation's legacy scrypt parameters and Node AES-256-GCM without
AAD, matching the documented legacy envelope. Production Rust imports are
checked against both and do not modify the source files.
