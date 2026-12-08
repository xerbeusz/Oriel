"""Real production vault roundtrip over the probe's private JSON-lines pipe.

Build the probe first. Reports contain no request bodies or credential values.
The Qt integration fixture separately exercises DOM capture and insertion.
"""

import copy
import json
import os
from pathlib import Path
import secrets
import subprocess
import tempfile
import unittest
import uuid


class ProductionVaultRoundtrip(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory(prefix="oriel-vault-probe-")
        self.binary = Path(
            os.environ.get(
                "ORIEL_AUTH_BACKEND_PROBE",
                str(Path(__file__).parent / "target/debug/oriel-auth-backend-probe"),
            )
        )
        self.profile, self.container, self.tab = (str(uuid.uuid4()) for _ in range(3))
        self.origin = "https://fixture.example"
        self.snapshot = {
            "route": "browser",
            "active_profile": self.profile,
            "active_id": self.tab,
            "tabs": [
                {
                    "id": self.tab,
                    "profile_id": self.profile,
                    "container_id": self.container,
                    "private": False,
                    "url": self.origin + "/login",
                }
            ],
        }
        self.sequence = 0
        self.process = None
        self.start()

    def start(self):
        self.process = subprocess.Popen(
            [str(self.binary), "--root", self.directory.name],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )

    def stop(self):
        if self.process is None:
            return
        self.process.stdin.close()
        try:
            self.process.wait(timeout=10)
        except subprocess.TimeoutExpired:
            self.process.kill()
            self.process.wait()
        self.process.stdout.close()
        self.process.stderr.close()
        self.process = None

    def tearDown(self):
        self.stop()
        self.directory.cleanup()

    def request(self, action, payload=None, snapshot=None):
        self.sequence += 1
        command = {
            "request_id": self.sequence,
            "action": action,
            "payload": payload or {},
            "snapshot": snapshot or self.snapshot,
            "profile": self.profile,
        }
        self.process.stdin.write(json.dumps(command) + "\n")
        self.process.stdin.flush()
        line = self.process.stdout.readline()
        self.assertTrue(bool(line), "The backend probe returned no response")
        reply = json.loads(line)
        self.assertEqual(reply["request_id"], self.sequence)
        self.assertFalse(
            reply["keychain_available"], "This fixture must not claim Keychain support"
        )
        return reply

    def test_inspect_save_encrypted_restart_and_bound_fill(self):
        master = secrets.token_urlsafe(24)
        password = secrets.token_urlsafe(32)
        username = "fixture-account@example.invalid"
        self.assertFalse(self.request("status")["status"]["exists"])
        unlocked = self.request("unlock", {"password": master})
        self.assertTrue(
            unlocked["result"]["ok"] and unlocked["status"]["unlocked"], "New vault unlock failed"
        )

        record = {
            "origin": self.origin,
            "container_id": self.container,
            "username": username,
            "password": password,
        }
        candidate = {"tab_id": self.tab, "top_origin": self.origin, "record": record}
        comparison = self.request("frame_login_inspect", candidate)["result"]
        self.assertTrue(
            comparison["ok"] and comparison["kind"] == "new",
            "Real inspection did not classify a new login",
        )
        saved = self.request(
            "frame_login_save",
            {**candidate, "kind": comparison["kind"], "revision": comparison["revision"]},
        )["result"]
        self.assertTrue(saved["ok"], "Real login-save operation failed")
        identifier = saved["record"]["id"]
        self.assertFalse(
            "password" in saved["record"], "Save response leaked plaintext into record metadata"
        )

        vault_directory = Path(self.directory.name) / "profiles" / self.profile / "vault"
        for name in ("password-vault.json", "password-vault.json.bak"):
            stored = (vault_directory / name).read_bytes()
            self.assertTrue(
                all(value.encode() not in stored for value in (master, password, username)),
                "Plaintext appeared in an encrypted vault file",
            )
            self.assertIsInstance(json.loads(stored), dict)

        self.stop()
        self.start()
        reopened = self.request("status")
        self.assertTrue(
            reopened["status"]["exists"] and not reopened["status"]["unlocked"],
            "Reopened vault must exist and start locked",
        )
        self.assertFalse(
            self.request("unlock", {"password": secrets.token_urlsafe(24)})["result"]["ok"],
            "Wrong master password was accepted",
        )
        self.assertTrue(
            self.request("unlock", {"password": master})["result"]["ok"],
            "Encrypted vault did not reopen",
        )
        records = self.request("list")["result"]["records"]
        self.assertTrue(
            len(records) == 1 and records[0]["id"] == identifier, "Saved record did not persist"
        )
        self.assertFalse("password" in records[0], "List metadata contains a password")
        same = self.request("frame_login_inspect", candidate)["result"]
        self.assertTrue(
            same["ok"] and same["kind"] == "same", "Reopened secret does not match the saved login"
        )

        target = {
            "tab_id": self.tab,
            "top_origin": self.origin,
            "origin": self.origin,
            "container_id": self.container,
            "token": "native-fixture-scope",
            "document_id": str(uuid.uuid4()),
            "form_key": "p1:2",
            "id": identifier,
        }
        accounts = self.request("frame_accounts", target)["result"]
        self.assertTrue(
            accounts["ok"] and len(accounts["records"]) == 1,
            "Account lookup did not recover the record",
        )
        filled = self.request("frame_autofill", target)["result"]
        script = filled.get("script", "")
        self.assertTrue(
            filled["ok"] and script.startswith("globalThis.__orielPasswordAgent?.fill("),
            "Production fill script was not generated",
        )
        self.assertTrue(
            password in script and target["document_id"] in script and target["token"] in script,
            "Fill script did not preserve the saved secret and document scope",
        )

        foreign_snapshot = copy.deepcopy(self.snapshot)
        foreign_snapshot["active_id"] = str(uuid.uuid4())
        denied = self.request("frame_fill", target, foreign_snapshot)["result"]
        self.assertTrue(not denied["ok"] and "script" not in denied, "Inactive-tab guard failed")

        other_container = str(uuid.uuid4())
        container_snapshot = copy.deepcopy(self.snapshot)
        container_snapshot["tabs"][0]["container_id"] = other_container
        denied = self.request(
            "frame_fill", {**target, "container_id": other_container}, container_snapshot
        )["result"]
        self.assertTrue(
            not denied["ok"] and "script" not in denied,
            "Stored credential crossed a container boundary",
        )

        self.assertTrue(self.request("lock")["result"]["ok"])
        denied = self.request("frame_fill", target)["result"]
        self.assertTrue(
            not denied["ok"] and "script" not in denied, "Locked vault released a fill script"
        )


if __name__ == "__main__":
    unittest.main()
