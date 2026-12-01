"""Stage the tested v0.1.1 candidate only in the existing private draft.

This script cannot publish a release or change repository visibility.
"""
import hashlib
import json
import os
from pathlib import Path
import subprocess
import tempfile
import zipfile

REPO = "xerbeusz/Oriel"
RELEASE_ID = 465450541
TARGET = "8c6857d64590930800a0ee73478e09b5f3179307"
BUILD = "be671e56f8a2fb81f5bba381fa75b46e170492ff"
ARTIFACT = "Oriel-Browser-macOS-arm64"
RUN_ID = "46738581539"
APP = "Oriel-Browser-macOS-arm64-vthtio21.zip"
APP_SHA = "fcced9ccedb622fa00b7665afb54258f827de86d66b93f9ca0fd4de395bd7774"

def gh(*args):
    return subprocess.check_output(["gh", *args], text=True)

def sha(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()

def draft():
    repo = json.loads(gh("api", "repos/" + REPO))
    release = json.loads(gh("api", f"repos/{REPO}/releases/{RELEASE_ID}"))
    if not repo["private"] or release["draft"] is not True or release["prerelease"] is not True or release["tag_name"] != "v0.1.1" or release["target_commitish"] != TARGET:
        raise SystemExit("Private draft or target changed; refusing to stage anything.")
    return release

def upload(path):
    existing = [a for a in draft()["assets"] if a["name"] == path.name]
    if existing:
        if len(existing) == 1 and existing[0].get("digest") == "sha256:" + sha(path):
            print("Already staged:", path.name, flush=True)
            return
        raise SystemExit("Existing asset differs; refusing to overwrite: " + path.name)
    subprocess.run(["gh", "release", "upload", "v0.1.1", str(path), "--repo", REPO], check=True)
    found = [a for a in draft()["assets"] if a["name"] == path.name]
    if len(found) != 1 or found[0].get("digest") != "sha256:" + sha(path):
        raise SystemExit("Uploaded asset not verified: " + path.name)
    print("Verified private draft asset:", path.name, flush=True)

def stage():
    draft()
    run = json.loads(gh("api", f"repos/{REPO}/actions/runs/{RUN_ID}"))
    if run["head_sha"] != BUILD or run["conclusion"] != "success":
        raise SystemExit("Unexpected build run.")
    with tempfile.TemporaryDirectory(prefix="oriel-release-") as work:
        root = Path(work)
        subprocess.run(["gh", "run", "download", RUN_ID, "--repo", REPO, "--name", ARTIFACT, "--dir", work], check=True)
        app = root / APP
        report = json.loads(app.with_suffix(".build.json").read_text())
        if sha(app) != APP_SHA or report["sha256"] != APP_SHA or report["architecture"] != "arm64" or report["isolated_relocated_launch_and_chromium_js"] is not True:
            raise SystemExit("Candidate differs from the tested build.")
        # Do not publish runner-local paths or claim approval from a build report.
        checksums = root / "SHA256SUMS.txt"
        checksums.write_text(f"{APP_SHA}  {APP}\n")
        upload(app)
        upload(checksums)
        print("Candidate staged in private draft. Public redistribution remains unapproved.", flush=True)

if __name__ == "__main__":
    stage()
