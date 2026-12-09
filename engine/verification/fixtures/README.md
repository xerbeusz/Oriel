# Offline CRX3 fixtures

These are synthetic packages, containing only a manifest and a small local HTML
page. They do not contain Mindcap, credentials, account data, network requests or
a Google publisher signature. `generate.py` uses Python's standard library and
OpenSSL. Its temporary RSA developer private key is deleted after generation.
Regeneration creates a new key and updates `metadata.json`; tests read the ID
from that file rather than hard-coding it.

| File | Native verification expectation |
| --- | --- |
| `valid.crx` | General CRX3 verification and installation succeed; the installed ID equals `expectedId`, despite the manifest initially having no `key`. The ZIP archive follows the signed CRX header. |
| `tampered.crx` | One archive payload byte changed after signing; signature verification must fail before extraction. |
| `wrong-id.crx` | Signature is valid, but the ID declared in signed data does not match the developer public key; the required developer proof is missing. |
| `plain.zip` | The same archive without its CRX envelope; general ZIP installation is supported, store installation must reject it. |
| `claimed-key.zip` | Unsigned package claiming the valid CRX's public manifest key, with a different version and page. Installing it after `valid.crx` must reject the duplicate ID and preserve the original path, enabled state and content. Reinstalling `valid.crx` must also reject the duplicate. |

`valid.crx` **must fail** `CRX3_WITH_PUBLISHER_PROOF`, including through
`installFromStore()`. Its developer signature is not a Chrome Web Store proof.
Calling that method with `wrongExpectedId` also fails, but because verification
rejects the absent publisher proof first, that call does **not** independently
exercise the post-verification expected-store-ID comparison. A genuine
publisher-signed store package is needed to exercise that success path and ID
mismatch branch. The test must not weaken publisher verification to obtain it.

The generator checks its signatures with OpenSSL, rejects the mutated payload,
and reads the prefixed ZIP with Python. Those checks do not replace the real
Chromium verifier and Qt installation tests in the native engine gate.

The envelope follows pinned `components/crx_file/crx3.proto`; signing follows
`crx_verifier.cc` at Chromium `e2b413ea3e2dc3c533335e12297abfda95b26cfa`.
That verifier selects RSA PKCS#1 SHA-256, despite the old proto comment saying
PSS. Source:
<https://github.com/qt/qtwebengine-chromium/blob/e2b413ea3e2dc3c533335e12297abfda95b26cfa/chromium/components/crx_file/crx_verifier.cc>.

Regenerate with `python3 engine/verification/fixtures/generate.py`.
