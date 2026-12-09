#!/usr/bin/env python3
"""Generate small, offline CRX3 test packages using a disposable developer key.

No account, network, Google publisher key, or real extension is involved. The
private key exists only inside TemporaryDirectory and is never retained.
"""

import base64
import hashlib
import io
import json
from pathlib import Path
import struct
import subprocess
import tempfile
import zipfile


def varint(number):
    result = bytearray()
    while number > 127:
        result.append((number & 127) | 128)
        number >>= 7
    result.append(number)
    return bytes(result)


def field(number, data):
    return varint(number * 8 + 2) + varint(len(data)) + data


def extension_id(binary):
    return "".join(chr(ord("a") + int(n, 16)) for n in binary.hex())


def openssl(*arguments, data=None, check=True):
    return subprocess.run(["openssl", *map(str, arguments)], input=data,
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=check)


def zip_package(manifest, page):
    archive = io.BytesIO()
    with zipfile.ZipFile(archive, "w") as package:
        for name, content in {
            "manifest.json": json.dumps(manifest, separators=(",", ":")),
            "page.html": page,
        }.items():
            entry = zipfile.ZipInfo(name, (2020, 1, 1, 0, 0, 0))
            entry.external_attr = 0o100644 << 16
            package.writestr(entry, content)
    return archive.getvalue()


def main():
    destination = Path(__file__).resolve().parent
    manifest = {
        "manifest_version": 3,
        "name": "Oriel offline signed fixture",
        "version": "0.0.1",
        "permissions": ["storage"],
        "action": {"default_popup": "page.html"},
    }
    archive = zip_package(manifest, "<!doctype html><title>Offline fixture</title><p>synthetic fixture only</p>")

    with tempfile.TemporaryDirectory(prefix="oriel-crx-key-") as temporary:
        temporary = Path(temporary)
        private_key = temporary / "developer.pem"
        public_key = temporary / "developer-public.pem"
        signature = temporary / "signature.bin"
        openssl("genpkey", "-algorithm", "RSA", "-pkeyopt", "rsa_keygen_bits:2048",
                "-out", private_key)
        public_der = openssl("pkey", "-in", private_key, "-pubout", "-outform", "DER").stdout
        public_key.write_bytes(openssl("pkey", "-in", private_key, "-pubout").stdout)
        binary_id = hashlib.sha256(public_der).digest()[:16]

        def signed_package(declared_id):
            signed_header = field(1, declared_id)
            signed_bytes = b"CRX3 SignedData\0" + struct.pack("<I", len(signed_header)) + signed_header + archive
            # The pinned Chromium verifier uses RSA_PKCS1_SHA256 (not RSA-PSS).
            proof_signature = openssl("dgst", "-sha256", "-sign", private_key,
                                      data=signed_bytes).stdout
            signature.write_bytes(proof_signature)
            openssl("dgst", "-sha256", "-verify", public_key, "-signature", signature,
                    data=signed_bytes)
            proof = field(1, public_der) + field(2, proof_signature)
            header = field(2, proof) + field(10000, signed_header)
            return b"Cr24" + struct.pack("<II", 3, len(header)) + header + archive, signed_bytes

        valid, signed_bytes = signed_package(binary_id)
        tampered = bytearray(valid)
        offset = valid.index(b"synthetic fixture only")
        tampered[offset] ^= 1
        tampered_input = bytearray(signed_bytes)
        tampered_input[signed_bytes.index(b"synthetic fixture only")] ^= 1
        assert openssl("dgst", "-sha256", "-verify", public_key, "-signature", signature,
                       data=tampered_input, check=False).returncode != 0
        wrong_binary_id = bytes(byte ^ 255 for byte in binary_id)
        wrong_id, _ = signed_package(wrong_binary_id)

    claimed = zip_package(dict(manifest, key=base64.b64encode(public_der).decode(), version="9.9.9"),
                          "<!doctype html><p>duplicate must not replace original</p>")
    packages = {"valid.crx": valid, "tampered.crx": bytes(tampered),
                "wrong-id.crx": wrong_id, "plain.zip": archive, "claimed-key.zip": claimed}
    for name, content in packages.items():
        (destination / name).write_bytes(content)
    with zipfile.ZipFile(destination / "valid.crx") as prefixed:
        assert json.loads(prefixed.read("manifest.json")) == manifest
        assert prefixed.read("page.html").endswith(b"synthetic fixture only</p>")
    metadata = {
        "expectedId": extension_id(binary_id),
        "wrongExpectedId": extension_id(wrong_binary_id),
        "publicKeyDerBase64": base64.b64encode(public_der).decode(),
        "hasGooglePublisherProof": False,
        "verifierExpectations": {
            "valid.crx": "CRX3: OK_FULL; CRX3_WITH_PUBLISHER_PROOF: ERROR_REQUIRED_PROOF_MISSING",
            "tampered.crx": "CRX3: ERROR_SIGNATURE_VERIFICATION_FAILED",
            "wrong-id.crx": "CRX3: ERROR_REQUIRED_PROOF_MISSING",
        },
        "sha256": {name: hashlib.sha256(data).hexdigest() for name, data in packages.items()},
        "bytes": {name: len(data) for name, data in packages.items()},
    }
    (destination / "metadata.json").write_text(json.dumps(metadata, indent=2) + "\n")
    print(json.dumps({"expectedId": metadata["expectedId"], "bytes": metadata["bytes"],
                      "checks": ["OpenSSL valid signature", "OpenSSL tamper rejected",
                                 "prefixed ZIP readable"]}, indent=2))


if __name__ == "__main__":
    main()
