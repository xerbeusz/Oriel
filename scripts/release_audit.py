#!/usr/bin/env python3
"""Local, read-only release preflight. Never uploads, changes dependencies or certifies a release."""

from __future__ import annotations

import argparse
import datetime as dt
import hashlib
import json
import os
import plistlib
import re
import tarfile
import urllib.request
import subprocess
import sys
import tempfile
from pathlib import Path, PurePosixPath

try:
    import tomllib
except ImportError:
    tomllib = None

ROOT = Path(__file__).resolve().parent.parent
AUDIT_DIR = ".oriel-release-audit"
REVIEW_ITEMS = (
    "copyright_and_artwork",
    "rust_licenses_and_notices",
    "bergamot_corresponding_source_and_models",
    "qt_chromium_licenses_and_corresponding_source",
    "qt_security_patch_level_and_codecs",
    "native_security_regression_and_independent_review",
    "private_data_and_git_history",
    "privacy_and_trademark_review",
)
BINARY_ITEMS = (
    "exact_bundle_licenses_and_relinking",
    "signed_notarized_distribution",
)


def sha(path):
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def regular(path):
    return path.is_file() and not path.is_symlink()


def run(args, cwd, timeout=180):
    try:
        p = subprocess.run(
            [str(x) for x in args],
            cwd=cwd,
            capture_output=True,
            text=True,
            timeout=timeout,
            check=False,
        )
        return p.returncode, p.stdout
    except (OSError, subprocess.TimeoutExpired):
        return -1, ""


def inventory(root, directory, blockers):
    top = root / directory
    if not top.is_dir() or top.is_symlink():
        blockers.append("Missing or linked directory: " + directory)
        return []
    records = []
    for here, dirs, names in os.walk(top, followlinks=False):
        folder = Path(here)
        for name in sorted(dirs):
            child = folder / name
            if child.is_symlink():
                blockers.append("Symlink requires review: " + child.relative_to(root).as_posix())
        dirs[:] = sorted(
            n
            for n in dirs
            if not n.startswith(".")
            and n not in ("target", "build", "dist", "node_modules", "__pycache__")
            and not (folder / n).is_symlink()
        )
        for name in sorted(names):
            p = folder / name
            if not regular(p):
                blockers.append("Non-regular release input: " + p.relative_to(root).as_posix())
                continue
            if name == ".DS_Store" or name.endswith((".pyc", ".log")):
                continue
            records.append(
                {
                    "path": p.relative_to(root).as_posix(),
                    "bytes": p.stat().st_size,
                    "sha256": sha(p),
                }
            )
    return records


def locked_packages(root, blockers):
    lock = root / "Cargo.lock"
    if not regular(lock) or tomllib is None:
        blockers.append("Need Python 3.11+ and the existing regular Cargo.lock.")
        return []
    try:
        packages = tomllib.loads(lock.read_text(encoding="utf-8"))["package"]
        if not packages:
            raise ValueError("empty lock")
        return [
            {
                "name": p["name"],
                "version": p["version"],
                "source": p.get("source"),
                "checksum": p.get("checksum"),
            }
            for p in packages
        ]
    except (KeyError, ValueError, OSError):
        blockers.append("Cannot parse Cargo.lock.")
        return []


CRATES_IO = "registry+https://github.com/rust-lang/crates.io-index"
NOTICE_PREFIXES = ("LICENSE", "LICENCE", "COPYING", "COPYRIGHT", "NOTICE", "UNLICENSE")
MAX_CRATE = 128 * 1024 * 1024
MAX_TEXT = 4 * 1024 * 1024


def crate_archive(package, temp, online):
    name, version = package["name"], package["version"]
    checksum = package.get("checksum") or ""
    if (
        package["source"] != CRATES_IO
        or not re.fullmatch(r"[A-Za-z0-9_-]+", name)
        or not re.fullmatch(r"[0-9][A-Za-z0-9.+-]*", version)
        or not re.fullmatch(r"[0-9a-f]{64}", checksum)
    ):
        raise ValueError("unsupported registry, crate identifier or checksum")
    filename = f"{name}-{version}.crate"
    home = Path(os.environ.get("CARGO_HOME") or Path.home() / ".cargo").expanduser()
    for path in sorted((home / "registry/cache").glob("*/" + filename)):
        if regular(path) and path.stat().st_size <= MAX_CRATE and sha(path) == checksum:
            return path
    if not online:
        raise ValueError("verified archive not cached; use --online")
    url = f"https://static.crates.io/crates/{name}/{filename}"
    dest = temp / filename
    # Do not unpack or execute downloaded code. Only accept the lockfile digest.
    with urllib.request.urlopen(url, timeout=30) as response, dest.open("wb") as out:
        if response.geturl() != url:
            raise ValueError("unexpected crate download redirect")
        total = 0
        while chunk := response.read(1024 * 1024):
            total += len(chunk)
            if total > MAX_CRATE:
                raise ValueError("crate archive exceeds size limit")
            out.write(chunk)
    if sha(dest) != checksum:
        raise ValueError("downloaded crate checksum differs from Cargo.lock")
    return dest


def read_crate_member(tar, member):
    if not member.isfile() or not 0 < member.size <= MAX_TEXT:
        raise ValueError("invalid crate manifest or license file")
    with tar.extractfile(member) as stream:
        data = stream.read(MAX_TEXT + 1)
    if len(data) != member.size:
        raise ValueError("truncated archive member")
    return data


def archive_files(path, package):
    prefix = f"{package['name']}-{package['version']}"
    with tarfile.open(path, "r:gz") as tar:
        files = {}
        size = 0
        for index, member in enumerate(tar):
            size += member.size
            if index >= 50000 or size > 1024 * 1024 * 1024:
                raise ValueError("expanded archive exceeds review limit")
            parts = PurePosixPath(member.name).parts
            if not parts or parts[0] != prefix or ".." in parts or "\\" in member.name:
                raise ValueError("unexpected path in crate archive")
            if member.isfile():
                rel = "/".join(parts[1:])
                if not rel or rel in files:
                    raise ValueError("duplicate or empty archive member")
                files[rel] = member
        manifest = tomllib.loads(read_crate_member(tar, files["Cargo.toml"]).decode())["package"]
        if (manifest.get("name"), manifest.get("version")) != (package["name"], package["version"]):
            raise ValueError("crate manifest identity differs from Cargo.lock")
        declared = manifest.get("license-file")
        if declared:
            declared = PurePosixPath(declared).as_posix()
        selected = {}
        other = []
        for rel, member in sorted(files.items()):
            parts = PurePosixPath(rel).parts
            named = parts[-1].upper().startswith(NOTICE_PREFIXES)
            in_license_dir = len(parts) == 2 and parts[0].upper() == "LICENSES"
            if (len(parts) == 1 and named) or in_license_dir or rel == declared:
                if member.size == 0 or member.size > MAX_TEXT:
                    other.append(rel)
                else:
                    selected[rel] = read_crate_member(tar, member)
            elif named:
                other.append(rel)
        vcs = None
        if ".cargo_vcs_info.json" in files:
            vcs = json.loads(read_crate_member(tar, files[".cargo_vcs_info.json"]))
        return manifest, selected, other, vcs


def save_notices(report_dir, label, selected):
    found = []
    base = report_dir / "rust-license-texts" / label
    for rel, data in selected.items():
        dest = base.joinpath(*PurePosixPath(rel).parts)
        for parent in [dest.parent, *dest.parent.parents]:
            if parent == report_dir:
                break
            if parent.is_symlink():
                raise ValueError("linked license output directory")
        dest.parent.mkdir(parents=True, exist_ok=True)
        if dest.is_symlink() or (dest.exists() and not dest.is_file()):
            raise ValueError("non-regular license output")
        # Atomic replacement avoids modifying any hardlinked output file.
        fd, tmp = tempfile.mkstemp(prefix=".notice-", dir=dest.parent)
        try:
            with os.fdopen(fd, "wb") as out:
                out.write(data)
            os.replace(tmp, dest)
        finally:
            Path(tmp).unlink(missing_ok=True)
        found.append(
            {
                "file": dest.relative_to(report_dir).as_posix(),
                "sha256": sha(dest),
                "crate_path": rel,
            }
        )
    return found


UPSTREAM_CATALOG_SHA256 = "2ccc10587b25090c5901dbf4093fdf2db827c5dea007d0c7e5e48f7f3b97b96d"


def upstream_read(root, relative):
    """Read only a regular, bounded file below the reviewed evidence directory."""
    rel = PurePosixPath(relative)
    if rel.is_absolute() or ".." in rel.parts or "\\" in relative or not rel.parts:
        raise ValueError("unsafe upstream evidence path")
    path = root / "legal" / "rust-upstream"
    for parent in (root / "legal", path):
        if parent.is_symlink():
            raise ValueError("linked upstream evidence directory")
    for part in rel.parts:
        path = path / part
        if path.is_symlink():
            raise ValueError("linked upstream evidence file")
    if not regular(path) or not 0 < path.stat().st_size <= MAX_TEXT:
        raise ValueError("missing or oversized upstream evidence: " + relative)
    return path.read_bytes()


def load_upstream_catalog(root, blockers):
    base = root / "legal" / "rust-upstream"
    if not base.exists() and not base.is_symlink():
        return {}
    try:
        data = upstream_read(root, "manifest.json")
        if hashlib.sha256(data).hexdigest() != UPSTREAM_CATALOG_SHA256:
            raise ValueError("catalog digest mismatch")
        catalog = json.loads(data)
        if catalog.get("schema") != 1:
            raise ValueError("unsupported catalog version")
        return catalog
    except (ValueError, KeyError, TypeError, OSError) as exc:
        blockers.append("Upstream license evidence unavailable: " + str(exc))
        return {}


def collect_upstream_notices(root, report_dir, entry, catalog):
    """Collect pinned upstream texts, not a legal approval or a crate-local notice."""
    label = f"{entry['name']}-{entry['version']}"
    spec = catalog.get("packages", {}).get(label)
    if not spec:
        return []
    for key in (
        "name",
        "version",
        "source",
        "checksum",
        "license",
        "license_file",
        "repository",
        "crate_vcs_info_unverified",
    ):
        if spec[key] != entry[key]:
            raise ValueError("upstream evidence does not match verified crate: " + key)
    selected, provenance = {}, {}
    for key in spec["files"]:
        info = catalog["files"][key]
        data = upstream_read(root, key)
        git_blob = hashlib.sha1(f"blob {len(data)}\0".encode() + data).hexdigest()
        if git_blob != info["git_blob_sha1"]:
            raise ValueError("upstream Git blob mismatch: " + key)
        if info.get("sha256") and hashlib.sha256(data).hexdigest() != info["sha256"]:
            raise ValueError("upstream SHA-256 mismatch: " + key)
        relative = "upstream/" + key
        selected[relative] = data
        provenance[relative] = info
    manifest = spec.get("upstream_manifest")
    if manifest:
        published = tomllib.loads(selected["upstream/" + manifest].decode())["package"]
        for key in ("name", "version", "license", "repository"):
            if published.get(key) != entry[key]:
                raise ValueError("upstream package manifest mismatch: " + key)
    else:
        commit = (entry.get("crate_vcs_info_unverified") or {}).get("git", {}).get("sha1")
        if not commit or any(info["commit"] != commit for info in provenance.values()):
            raise ValueError("upstream commit does not match crate VCS metadata")
    if not selected:
        raise ValueError("no upstream evidence files")
    notices = save_notices(report_dir, label, selected)
    for notice in notices:
        info = provenance[notice["crate_path"]]
        notice.update(
            crate_path=None,
            origin="upstream",
            upstream_path=info["path"],
            upstream_commit=info["commit"],
            upstream_repository=info["repository"],
            upstream_url=info["url"],
            upstream_git_blob_sha1=info["git_blob_sha1"],
        )
    entry["upstream_license_evidence"] = {
        "provenance": spec["provenance"],
        "candidate_license_choice": spec.get("candidate_license_choice"),
        "manual_review_required": True,
    }
    return notices


def dependency_metadata(root, report_dir, locked, online, blockers):
    if not locked:
        return []
    args = ["cargo", "metadata", "--locked", "--format-version", "1", "--all-features"]
    if not online:
        args.append("--offline")
    rc, raw = run(args, root, timeout=300)
    resolved = set()
    try:
        if rc:
            raise ValueError("cargo metadata failed")
        resolved = {
            (p["name"], p["version"], p["source"])
            for p in json.loads(raw)["packages"]
            if p.get("source")
        }
    except (ValueError, KeyError, TypeError):
        blockers.append("Cargo metadata incomplete/unavailable; use --online with Cargo installed.")
    result = []
    catalog = load_upstream_catalog(root, blockers)
    with tempfile.TemporaryDirectory(prefix="oriel-locked-crates-") as tmp:
        for p in locked:
            if not p["source"]:
                continue
            label = f"{p['name']}-{p['version']}"
            try:
                path = crate_archive(p, Path(tmp), online)
                manifest, selected, other, vcs = archive_files(path, p)
                notices = save_notices(report_dir, label, selected)
            except (ValueError, KeyError, TypeError, OSError, tarfile.TarError) as exc:
                blockers.append(
                    f"Locked dependency not inventoried: {label} ({type(exc).__name__}: {exc})"
                )
                continue
            entry = {
                **p,
                "license": manifest.get("license"),
                "license_file": manifest.get("license-file"),
                "repository": manifest.get("repository"),
                "notices": notices,
                "archive_verified": True,
                "in_cargo_metadata": (p["name"], p["version"], p["source"]) in resolved,
                "other_license_paths": other,
                "crate_vcs_info_unverified": vcs,
            }
            if not entry["license"] and not entry["license_file"]:
                blockers.append("Missing license metadata: " + label)
            declared = (
                PurePosixPath(entry["license_file"]).as_posix() if entry["license_file"] else None
            )
            if declared and declared not in selected:
                blockers.append("Declared license file not collected: " + label)
            if not any(
                (
                    rel == declared
                    or PurePosixPath(rel)
                    .name.upper()
                    .startswith(("LICENSE", "LICENCE", "COPYING", "UNLICENSE"))
                    or PurePosixPath(rel).parts[0].upper() == "LICENSES"
                )
                for rel in selected
            ):
                upstream = []
                try:
                    upstream = collect_upstream_notices(root, report_dir, entry, catalog)
                except (ValueError, KeyError, TypeError, OSError) as exc:
                    blockers.append(f"Upstream evidence invalid: {label} ({exc})")
                if upstream:
                    entry["notices"].extend(upstream)
                else:
                    blockers.append(
                        "No local license text collected: " + label + " (upstream review required)"
                    )
            result.append(entry)
    return result


def rustsec(root, online, blockers):
    if not online:
        blockers.append("Current RustSec audit not run (use --online).")
        return {"status": "not_run"}
    if not regular(root / "Cargo.lock"):
        blockers.append("RustSec requires an existing Cargo.lock.")
        return {"status": "not_run"}
    # Run outside the repository to avoid repository-local advisory ignore rules.
    with tempfile.TemporaryDirectory(prefix="oriel-rustsec-") as tmp:
        rc, raw = run(
            ["cargo", "audit", "--json", "--file", root / "Cargo.lock"], Path(tmp), timeout=300
        )
    try:
        data = json.loads(raw)
        vulnerabilities = data["vulnerabilities"]
        if (
            rc != 0
            or vulnerabilities.get("found") is not False
            or vulnerabilities.get("count") != 0
            or vulnerabilities.get("list")
            or any(data.get("warnings", {}).values())
        ):
            blockers.append(
                "RustSec returned a vulnerability, warning or non-success; review the advisory results."
            )
        # Do not silently accept configured advisory suppressions.
        settings = data.get("settings") or {}
        if settings.get("ignore") or settings.get("ignored"):
            blockers.append("RustSec advisory exclusions present; independent review required.")
        return {"status": "scanned", "exit_code": rc, "results": data}
    except (ValueError, KeyError, TypeError, AttributeError):
        blockers.append(
            "RustSec unavailable or unsuccessful; install cargo-audit and retry --online."
        )
        return {"status": "not_verified", "exit_code": rc}


def qt_inventory(root, blockers):
    rc, qmake = run(
        [sys.executable, root / "scripts/find-qt-macos.py", "--project-root", root],
        root,
        timeout=30,
    )
    if rc or not qmake.strip():
        blockers.append("Actual Qt SDK not identified.")
        return {}
    qmake = Path(qmake.strip())
    rc1, version = run([qmake, "-query", "QT_VERSION"], root, 30)
    rc2, prefix = run([qmake, "-query", "QT_INSTALL_PREFIX"], root, 30)
    if rc1 or rc2 or not version.strip() or not prefix.strip():
        blockers.append("Could not read exact Qt SDK version.")
        return {}
    sbom = Path(prefix.strip()) / "sbom"
    files = [{"name": p.name, "sha256": sha(p)} for p in sorted(sbom.glob("*")) if regular(p)]
    if not files:
        blockers.append("Qt SDK SBOM unavailable; collect exact module and third-party data.")
    return {"version": version.strip(), "sbom_files": files}


def sensitive_path(name):
    p = Path(name)
    parts = {s.lower() for s in p.parts}
    if parts.intersection(
        {
            "target",
            "dist",
            "build",
            ".build-tools",
            ".tools",
            ".oriel-update-backups",
            AUDIT_DIR,
            "profiles",
            "cache",
            "cookies",
            "user data",
            "node_modules",
            ".git",
        }
    ):
        return True
    low = p.name.lower()
    return (
        low
        in (
            "state-v1.json",
            "state-v1.json.bak",
            "login data",
            "web data",
            "history",
            "cookies",
            "vault.lock",
            "state.lock",
        )
        or low.startswith(("password-vault", "vault-damaged", "state-damaged", ".env"))
        or low.endswith(
            (
                ".pem",
                ".key",
                ".p12",
                ".pfx",
                ".sqlite",
                ".sqlite3",
                ".db",
                ".log",
                ".dmg",
                ".app",
                ".zip",
            )
        )
    )


def git_inventory(root, blockers):
    rc, data = run(["git", "rev-parse", "--show-toplevel"], root, 20)
    if rc or Path(data.strip()).resolve() != root:
        blockers.append(
            "No dedicated Git repository rooted at this project; inspect the future tracked list."
        )
        return {}
    rc, tracked = run(["git", "ls-files", "-z", "--cached"], root, 20)
    if rc or not tracked:
        blockers.append("No tracked source inventory.")
        return {}
    paths = tracked.rstrip("\0").split("\0")
    bad = [p for p in paths if sensitive_path(p) or any(x.endswith(".app") for x in Path(p).parts)]
    if bad:
        blockers.append(
            "Potential private/build files in Git index; remove from index and review history."
        )
    rc, commit = run(["git", "rev-parse", "HEAD"], root, 20)
    if rc:
        blockers.append("No Git commit to review.")
    rc, status = run(["git", "status", "--porcelain", "--untracked-files=normal"], root, 20)
    if rc or status.strip():
        blockers.append("Git working tree not clean; review the exact release commit.")
    return {"tracked_count": len(paths), "suspect_paths": bad, "commit": commit.strip()}


def review_evidence(report_dir, report, binary, blockers):
    # Evidence is deliberately separate from code. This verifies completeness
    # and binding, never the truth of a legal or security attestation.
    path = report_dir / "review.json"
    if not regular(path):
        blockers.append(
            "No maintainer review.json for this exact source/SDK/package. See review-template.json."
        )
        return
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
        if (
            data.get("fingerprint") != report["fingerprint"]
            or not str(data.get("reviewer", "")).strip()
        ):
            raise ValueError("wrong review scope")
        for key in REVIEW_ITEMS + (BINARY_ITEMS if binary else ()):
            entry = data.get("evidence", {}).get(key)
            if not isinstance(entry, dict) or not str(entry.get("summary", "")).strip():
                blockers.append("Unreviewed: " + key)
                continue
            rel = entry.get("file", "")
            f = report_dir / "evidence" / rel
            # Only a single file name below evidence, no path traversal.
            if (
                not rel
                or Path(rel).name != rel
                or not regular(f)
                or f.stat().st_size == 0
                or entry.get("sha256") != sha(f)
            ):
                blockers.append("Missing or mismatched review evidence: " + key)
    except (ValueError, TypeError, OSError, AttributeError):
        blockers.append("Review file invalid or stale for the current release fingerprint.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--online",
        action="store_true",
        help="allow Cargo metadata downloads and refresh RustSec database",
    )
    parser.add_argument(
        "--require-ready", action="store_true", help="exit 2 for any blocker (not a certification)"
    )
    parser.add_argument(
        "--archive", type=Path, help="optional exact final binary ZIP to bind evidence to"
    )
    args = parser.parse_args()
    root = ROOT
    report_dir = root / AUDIT_DIR
    if report_dir.is_symlink():
        raise SystemExit("Refusing linked audit directory")
    report_dir.mkdir(mode=0o700, exist_ok=True)
    # Files contain dependency and source inventory, not user browser data.
    report_dir.chmod(0o700)
    if (report_dir / "rust-license-texts").is_symlink() or (report_dir / "evidence").is_symlink():
        raise SystemExit("Refusing linked report subdirectory")
    blockers = []
    report = {
        "created_utc": dt.datetime.now(dt.timezone.utc).isoformat(),
        "mode": "binary" if args.archive else "source",
        "blockers": blockers,
    }
    locked = locked_packages(root, blockers)
    report["locked_packages"] = locked
    report["rust_license_inventory"] = dependency_metadata(
        root, report_dir, locked, args.online, blockers
    )
    report["rustsec"] = rustsec(root, args.online, blockers)
    report["qt"] = qt_inventory(root, blockers)
    report["git"] = git_inventory(root, blockers)
    report["assets"] = inventory(root, "assets", blockers)
    sources = report["assets"][:]
    for name in ("crates", "qml", "scripts", "packaging", "legal"):
        sources.extend(inventory(root, name, blockers))
    for name in (
        "Cargo.toml",
        "Cargo.lock",
        "rust-toolchain.toml",
        "LICENSE",
        "ORIEL-RELEASE-NOTICES.md",
        "SECURITY.md",
        "SECURITY-AUDIT.md",
        "PRIVACY.md",
        "RELEASE-READINESS.md",
        ".gitignore",
        "README.md",
        "THIRD-PARTY-NOTICES.md",
    ):
        p = root / name
        if regular(p):
            sources.append({"path": name, "sha256": sha(p)})
    for name in (
        "LICENSE",
        "ORIEL-RELEASE-NOTICES.md",
        "assets/translation/vendor/bergamot/LICENSE",
        "assets/translation/vendor/bergamot/GLASS-NOTICE.txt",
        "assets/translation/ORIEL-NOTICE.md",
        "assets/casement-valley-home.png",
        "assets/casement-valley-night.png",
    ):
        if not regular(root / name):
            blockers.append("Missing expected release file: " + name)
    ent = root / "packaging/Oriel.entitlements"
    try:
        if not regular(ent):
            raise ValueError("missing entitlements")
        data = plistlib.loads(ent.read_bytes())
        report["main_entitlements"] = data
        for key in (
            "com.apple.security.get-task-allow",
            "com.apple.security.cs.disable-library-validation",
            "com.apple.security.cs.allow-dyld-environment-variables",
            "com.apple.security.cs.disable-executable-page-protection",
            "com.apple.security.cs.allow-unsigned-executable-memory",
        ):
            if data.get(key):
                blockers.append("Dangerous main entitlement: " + key)
    except (ValueError, OSError, plistlib.InvalidFileException, AttributeError):
        blockers.append("Main entitlements not verified.")
    archive_digest = None
    if args.archive:
        if not regular(args.archive):
            blockers.append("Binary archive missing or not a regular file.")
        else:
            archive_digest = sha(args.archive)
    report["archive_sha256"] = archive_digest
    # Exact fingerprints invalidate stale reviews after code, asset, lock or SDK changes.
    scope = {
        "sources": sorted(sources, key=lambda x: x["path"]),
        "qt": report["qt"],
        "commit": report["git"].get("commit"),
        "archive": archive_digest,
    }
    report["fingerprint"] = hashlib.sha256(json.dumps(scope, sort_keys=True).encode()).hexdigest()
    report["source_file_count"] = len(sources)
    review_evidence(report_dir, report, bool(args.archive), blockers)
    report["preflight_passed"] = not blockers
    report["certified_or_published"] = False
    template = {
        "fingerprint": report["fingerprint"],
        "reviewer": "",
        "evidence": {
            key: {"summary": "", "file": "", "sha256": ""}
            for key in REVIEW_ITEMS + (BINARY_ITEMS if args.archive else ())
        },
    }
    for name, content in [("report.json", report), ("review-template.json", template)]:
        p = report_dir / name
        if p.is_symlink():
            raise SystemExit("Refusing linked report file")
        fd, tmp = tempfile.mkstemp(prefix=".report-", dir=report_dir)
        try:
            with os.fdopen(fd, "w", encoding="utf-8") as f:
                json.dump(content, f, indent=2, ensure_ascii=False)
                f.write("\n")
            os.replace(tmp, p)
        finally:
            Path(tmp).unlink(missing_ok=True)
    print(
        "Oriel release preflight:",
        "review evidence present; no automatic certification" if not blockers else "BLOCKED",
    )
    print(f"Locked packages: {len(locked)}; external: {sum(bool(p['source']) for p in locked)}")
    print(
        f"License inventory: {len(report['rust_license_inventory'])}; assets: {len(report['assets'])}"
    )
    for reason in blockers:
        print("BLOCKER:", reason)
    print("Local report:", report_dir / "report.json")
    return 2 if args.require_ready and blockers else 0


if __name__ == "__main__":
    sys.exit(main())
