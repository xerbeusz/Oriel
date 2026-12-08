#!/usr/bin/env python3
"""Assemble and verify a native macOS Qt WebEngine bundle; never fake an .app."""

import argparse
import hashlib
import json
import os
import platform
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

import oriel_runtime_deploy as runtime
import ui_localization
import validate_rebuild

MACHO_MAGIC = {
    bytes.fromhex(value)
    for value in (
        "feedface",
        "cefaedfe",
        "feedfacf",
        "cffaedfe",
        "cafebabe",
        "bebafeca",
        "cafebabf",
        "bfbafeca",
    )
}
SYSTEM_PREFIXES = ("/System/Library/", "/usr/lib/")


def run(arguments, *, capture=False, env=None):
    return subprocess.run(
        [str(argument) for argument in arguments],
        check=True,
        text=True,
        stdout=subprocess.PIPE if capture else None,
        stderr=subprocess.PIPE if capture else None,
        env=env,
    ).stdout


def is_macho(path):
    try:
        with path.open("rb") as source:
            return source.read(4) in MACHO_MAGIC
    except (OSError, IsADirectoryError):
        return False


def sha256_file(path):
    digest = hashlib.sha256()
    with path.open("rb") as source:
        for chunk in iter(lambda: source.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def macho_files(bundle):
    seen = set()
    result = []
    for path in bundle.rglob("*"):
        if path.is_symlink() or not path.is_file() or not is_macho(path):
            continue
        canonical = path.resolve()
        if canonical not in seen:
            seen.add(canonical)
            result.append(path)
    return sorted(result, key=lambda path: len(path.parts), reverse=True)


def check_architecture(path, expected):
    if not is_macho(path):
        raise RuntimeError(f"Expected a native Mach-O executable, got: {path}")
    architectures = run(["lipo", "-archs", path], capture=True).strip().split()
    if expected not in architectures:
        raise RuntimeError(f"{path.name} is {architectures}, but {expected} is required")
    return architectures


def version_tuple(value):
    parts = tuple(int(part) for part in value.split("."))
    return parts + (0,) * max(0, 3 - len(parts))


def check_minimum_macos(binary, declared):
    lines = run(["otool", "-l", binary], capture=True).splitlines()
    versions = []
    for index, line in enumerate(lines):
        if line.strip() in {"cmd LC_BUILD_VERSION", "cmd LC_VERSION_MIN_MACOSX"}:
            for following in lines[index + 1 : index + 7]:
                match = re.match(r"\s*(?:minos|version) ([\d.]+)$", following)
                if match:
                    versions.append(match.group(1))
                    break
    for value in versions:
        if version_tuple(value) > version_tuple(declared):
            raise RuntimeError(
                f"{binary.name} requires macOS {value}, above the advertised {declared}"
            )


def nearest_app(path, outer_bundle):
    for parent in path.parents:
        if parent.suffix == ".app":
            return parent
        if parent == outer_bundle:
            break
    return outer_bundle


def rpaths(path):
    lines = run(["otool", "-l", path], capture=True).splitlines()
    result = []
    for index, line in enumerate(lines):
        if line.strip() == "cmd LC_RPATH":
            for value in lines[index + 1 : index + 5]:
                match = re.match(r"\s*path (.+) \(offset \d+\)", value)
                if match:
                    result.append(match.group(1))
                    break
    return result


def expand_path(value, loader, executable):
    value = value.replace("@loader_path", str(loader)).replace("@executable_path", str(executable))
    return Path(value)


def check_dependencies(bundle, binaries):
    main = bundle / "Contents/MacOS/oriel-browser"
    main_rpaths = rpaths(main)
    unresolved = []
    for binary in binaries:
        application = nearest_app(binary, bundle)
        executable_dir = application / "Contents/MacOS"
        paths = [(value, binary.parent, executable_dir) for value in rpaths(binary)]
        paths += [(value, main.parent, main.parent) for value in main_rpaths]
        if application != bundle:
            executables = application / "Contents/MacOS"
            for helper in executables.iterdir() if executables.is_dir() else []:
                if helper.is_file() and is_macho(helper):
                    paths += [(value, helper.parent, helper.parent) for value in rpaths(helper)]
        for line in run(["otool", "-L", binary], capture=True).splitlines()[1:]:
            reference = line.strip().split(" (compatibility version", 1)[0]
            # Fat files have architecture headings in addition to dependency lines.
            if not reference or reference.endswith(":"):
                continue
            if reference.startswith(SYSTEM_PREFIXES):
                continue
            if reference.startswith("@rpath/"):
                tail = reference[len("@rpath/") :]
                candidates = [
                    expand_path(value, loader, executable) / tail
                    for value, loader, executable in paths
                ]
            else:
                candidates = [expand_path(reference, binary.parent, executable_dir)]
            valid = False
            for candidate in candidates:
                try:
                    resolved = candidate.resolve()
                    resolved.relative_to(bundle.resolve())
                    if resolved.exists():
                        valid = True
                        break
                except (ValueError, OSError):
                    pass
            if not valid:
                unresolved.append(f"{binary.relative_to(bundle)} -> {reference}")
    if unresolved:
        raise RuntimeError(
            "Dependencies still refer outside the application or cannot be resolved:\n"
            + "\n".join(unresolved[:30])
        )


def webengine_sdk_resources(qt_root, architecture):
    """Derive resource requirements from this SDK, including optional ICU data.

    Qt's macOS builds use architecture-specific V8 snapshots. Inspecting the
    selected SDK avoids requiring Linux names or files omitted by a custom Qt
    configuration, while still rejecting a snapshot for the wrong architecture.
    """
    roots = [
        qt_root / "lib/QtWebEngineCore.framework",
        qt_root / "resources",
        qt_root / "translations/qtwebengine_locales",
    ]
    resources = {}
    snapshots = {}
    for directory in roots:
        if not directory.is_dir():
            continue
        for source in directory.rglob("*"):
            if not source.is_file():
                continue
            name = source.name
            if (
                name.startswith("v8_context_snapshot")
                and name.endswith(".bin")
                and ".debug." not in name
            ):
                snapshots[name] = source
                continue
            is_pack = name.startswith("qtwebengine_") and name.endswith(".pak")
            is_locale = re.fullmatch(r"[a-z]{2,3}(?:-[A-Za-z0-9]{2,8})?\.pak", name) is not None
            if is_pack or is_locale or name == "icudtl.dat":
                previous = resources.get(name)
                if previous is not None and previous.resolve() != source.resolve():
                    if sha256_file(previous) != sha256_file(source):
                        raise RuntimeError(f"Ambiguous WebEngine SDK resource: {name}")
                resources[name] = source
    if not any(name.startswith("qtwebengine_resources") for name in resources):
        raise RuntimeError("Could not locate this Qt SDK's WebEngine resource packs")
    if snapshots:
        target_name = f"v8_context_snapshot.{architecture}.bin"
        if target_name in snapshots:
            resources[target_name] = snapshots[target_name]
        elif "v8_context_snapshot.bin" in snapshots:
            resources["v8_context_snapshot.bin"] = snapshots["v8_context_snapshot.bin"]
        else:
            raise RuntimeError(f"The selected Qt SDK has no release V8 snapshot for {architecture}")
    return resources


def verify_webengine_resources(bundle, qt_root, architecture):
    expected = webengine_sdk_resources(qt_root, architecture)
    deployed = {}
    for candidate in bundle.rglob("*"):
        if candidate.name not in expected or not candidate.is_file():
            continue
        # Qt deploys into application or framework Resources directories, not
        # arbitrary copies elsewhere in the bundle.
        if "Resources" not in candidate.relative_to(bundle).parts[:-1]:
            continue
        try:
            candidate.resolve().relative_to(bundle.resolve())
        except ValueError:
            continue
        deployed.setdefault(candidate.name, []).append(candidate)
    missing = []
    for name, source in expected.items():
        original_size = source.stat().st_size
        candidates = [
            path for path in deployed.get(name, []) if path.stat().st_size == original_size
        ]
        if not candidates or not any(
            sha256_file(path) == sha256_file(source) for path in candidates
        ):
            missing.append(name)
    if missing:
        raise RuntimeError(
            "Missing or altered WebEngine resources from the selected SDK: "
            + ", ".join(sorted(missing))
        )
    return len(expected)


def verify_bundle(bundle, architecture, *, verify_signature=True, qt_root=None):
    binaries = macho_files(bundle)
    main = bundle / "Contents/MacOS/oriel-browser"
    check_architecture(main, architecture)
    if not any(path.name == "QtWebEngineProcess" for path in binaries):
        raise RuntimeError("The deployed application is missing QtWebEngineProcess")
    if not any(path.name == "libqcocoa.dylib" for path in binaries):
        raise RuntimeError("The deployed application is missing the Cocoa Qt platform plugin")
    if not any("QtWebEngineCore.framework" in str(path) for path in binaries):
        raise RuntimeError("The deployed application is missing Qt WebEngine Core")
    if not any(
        path.name in {"qtwebengine_resources.pak", "qtwebengine_resources_100p.pak"}
        for path in bundle.rglob("*.pak")
    ):
        raise RuntimeError("The deployed application is missing Chromium resource packs")
    if qt_root is not None:
        verify_webengine_resources(bundle, qt_root, architecture)
    with (bundle / "Contents/Info.plist").open("rb") as source:
        minimum = plistlib.load(source)["LSMinimumSystemVersion"]
    for binary in binaries:
        check_architecture(binary, architecture)
        check_minimum_macos(binary, minimum)
    check_dependencies(bundle, binaries)
    if verify_signature:
        run(["codesign", "--verify", "--deep", "--strict", "--verbose=2", bundle])
    return binaries


def icon(root, resources, temporary):
    source = root / "assets/oriel-macos-icon.png"
    if not source.is_file():
        source = root / "assets/oriel-icon.png"
    if not source.is_file():
        raise RuntimeError("Missing assets/oriel-icon.png")
    iconset = temporary / "Oriel.iconset"
    iconset.mkdir()
    for size in (16, 32, 128, 256, 512):
        for scale in (1, 2):
            pixels = size * scale
            suffix = "@2x" if scale == 2 else ""
            output = iconset / f"icon_{size}x{size}{suffix}.png"
            run(["sips", "-z", pixels, pixels, source, "--out", output], capture=True)
    run(["iconutil", "-c", "icns", iconset, "-o", resources / "Oriel.icns"])


def sign(bundle, root, identity):
    binaries = macho_files(bundle)
    entitlements = {}
    # Qt ships the entitlements matching its WebEngine helper. Preserve that exact
    # set instead of applying the main application's smaller set to Chromium.
    for helper in (path for path in binaries if path.name == "QtWebEngineProcess"):
        helper_app = nearest_app(helper, bundle)
        candidates = list((helper_app / "Contents/Resources").glob("*.entitlements"))
        if len(candidates) != 1:
            raise RuntimeError(
                f"Expected one Qt-supplied WebEngine entitlement file in {helper_app}"
            )
        with candidates[0].open("rb") as source:
            if not isinstance(plistlib.load(source), dict):
                raise RuntimeError("Invalid Qt WebEngine entitlements")
        entitlements[helper] = candidates[0]
        entitlements[helper_app] = candidates[0]
    main_entitlements = root / "packaging/Oriel.entitlements"
    entitlements[bundle / "Contents/MacOS/oriel-browser"] = main_entitlements
    entitlements[bundle] = main_entitlements

    def sign_one(path):
        arguments = ["codesign", "--force", "--sign", identity]
        if identity != "-":
            arguments += ["--options", "runtime", "--timestamp"]
        else:
            arguments += ["--timestamp=none"]
        if path in entitlements:
            arguments += ["--entitlements", entitlements[path]]
        runtime.clean_metadata(path)
        run(arguments + [path])

    for binary in binaries:
        sign_one(binary)
    containers = [
        path
        for path in bundle.rglob("*")
        if path.is_dir()
        and not path.is_symlink()
        and path.suffix in {".framework", ".app", ".xpc", ".bundle"}
    ]
    for container in sorted(containers, key=lambda path: len(path.parts), reverse=True):
        sign_one(container)
    sign_one(bundle)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--binary", type=Path, required=True)
    parser.add_argument("--qt-root", type=Path, required=True)
    parser.add_argument("--arch", choices=("arm64", "x86_64"), required=True)
    parser.add_argument("--minimum-macos", default="14.4")
    arguments = parser.parse_args()
    if platform.system() != "Darwin":
        parser.error("A genuine .app must be built and packaged on macOS; this host is not macOS.")
    if version_tuple(arguments.minimum_macos) < (14, 4, 0):
        parser.error("Qt 6.12 requires a minimum macOS version of at least 14.4.")
    root = Path(__file__).resolve().parent.parent
    languages = ui_localization.validate(root)
    binary = arguments.binary.resolve()
    qt_root = arguments.qt_root.resolve()
    check_architecture(binary, arguments.arch)
    identity = os.environ.get("ORIEL_SIGN_IDENTITY", "-").strip()
    if not identity:
        raise RuntimeError(
            "ORIEL_SIGN_IDENTITY must be a signing identity or '-' for local ad-hoc signing"
        )
    deployment_tool = qt_root / "bin/macdeployqt"
    if not deployment_tool.is_file():
        raise RuntimeError(f"Missing deployment tool: {deployment_tool}")
    dist = root / "dist"
    dist.mkdir(exist_ok=True)
    cache = Path.home() / "Library/Caches/OrielBuild"
    cache.mkdir(parents=True, exist_ok=True)
    logs = Path(tempfile.mkdtemp(prefix="build-log-", dir=cache))
    print(f"Build diagnostics: {logs}", flush=True)
    with tempfile.TemporaryDirectory(prefix="oriel-macos-", dir=cache) as staging_name:
        staging = Path(staging_name)
        bundle = staging / "Oriel Browser.app"
        contents = bundle / "Contents"
        resources = contents / "Resources"
        (contents / "MacOS").mkdir(parents=True)
        resources.mkdir()
        runtime.copy_plain(binary, contents / "MacOS/oriel-browser")
        with (root / "packaging/Info.plist").open("rb") as source:
            info = plistlib.load(source)
        info["LSMinimumSystemVersion"] = arguments.minimum_macos
        info.pop("LSEnvironment", None)
        ui_localization.configure_info(info, languages)
        with (contents / "Info.plist").open("wb") as output:
            plistlib.dump(info, output)
        (contents / "PkgInfo").write_bytes(b"APPL????")
        icon(root, resources, staging)
        # Include available project notices in the bundle as well as Qt's own
        # framework resources. License obligations remain visible to distributors.
        for filename in (
            "LICENSE",
            "THIRD-PARTY-NOTICES.md",
            "ORIEL-RELEASE-NOTICES.md",
            "FEATURES.md",
            "PRIVACY.md",
        ):
            source = root / filename
            if source.is_file():
                shutil.copy2(source, resources / filename)
        legal = root / "legal"
        if legal.is_dir():
            # Only our explicitly installed license texts; never embed an audit
            # report, local paths, private files or unreviewed evidence.
            license_dest = resources / "Licenses"
            license_dest.mkdir(exist_ok=True)
            for filename in (
                "GPL-3.0.txt",
                "LGPL-3.0.txt",
                "LGPL-2.1.txt",
                "MPL-2.0.txt",
                "Apache-2.0.txt",
            ):
                shutil.copy2(legal / filename, license_dest / filename)
        bergamot = root / "assets/translation/vendor/bergamot"
        if bergamot.is_dir():
            notices = resources / "ThirdParty/Bergamot"
            notices.mkdir(parents=True)
            for filename in ("LICENSE", "GLASS-NOTICE.txt"):
                shutil.copy2(bergamot / filename, notices / filename)
            shutil.copy2(root / "assets/translation/ORIEL-NOTICE.md", notices / "ORIEL-NOTICE.md")
        modules, qml_files = runtime.deploy(
            bundle, qt_root, root, logs, is_macho, arguments.arch, check_architecture
        )
        ui_localization.stage_qt_catalogs(qt_root, resources, languages)
        with (contents / "Info.plist").open("rb") as source:
            if plistlib.load(source).get("CFBundleLocalizations") != languages:
                raise RuntimeError("Bundle localization declarations changed during deployment")
        runtime.verify_links(bundle)
        runtime.normalize_rpaths(bundle, macho_files(bundle), rpaths)
        verify_bundle(bundle, arguments.arch, verify_signature=False, qt_root=qt_root)
        runtime.clean_metadata(bundle)
        sign(bundle, root, identity)
        binaries = verify_bundle(bundle, arguments.arch, qt_root=qt_root)
        runtime.verify_modules(bundle, qml_files, modules, is_macho)

        # First archive in local staging, then extract into a different path.
        # Test that exact relocated copy, without QML_IMPORT_PATH or any Qt SDK.
        build_id = staging.name.removeprefix("oriel-macos-")
        archive = dist / f"Oriel-Browser-macOS-{arguments.arch}-{build_id}.zip"
        staged_archive = staging / archive.name
        run(["ditto", "-c", "-k", "--norsrc", "--keepParent", bundle, staged_archive])
        if os.environ.get("CI") == "true":
            output_parent = cache / "verified-builds"
        else:
            output_parent = Path.home() / "Applications/Oriel Builds"
        output_parent.mkdir(parents=True, exist_ok=True)
        build_metadata = {
            "application": "Oriel Browser",
            "architecture": arguments.arch,
            "ui_languages": languages,
            "qt_version": run(
                [qt_root / "bin/qmake", "-query", "QT_VERSION"], capture=True
            ).strip(),
            "minimum_macos": arguments.minimum_macos,
            "native_macho_files_verified": len(binaries),
            "qml_modules_verified": len(modules),
            "qml_files_verified": len(qml_files),
            "webengine_resources_verified": len(webengine_sdk_resources(qt_root, arguments.arch)),
            "signature": "ad-hoc (local use)" if identity == "-" else "identity-signed",
            "notarized": False,
            "public_release_approved": False,
            "distribution_status": "local candidate; separate security and license review required",
            "isolated_relocated_launch_and_chromium_js": True,
            "launched_for_visual_testing": False,
        }
        output_folder = Path(tempfile.mkdtemp(prefix="Oriel-", dir=output_parent))
        output_bundle = output_folder / "Oriel Browser.app"
        verify_and_publish(root, logs, qt_root, languages, arguments.arch, qml_files, modules,
                           output_bundle, staged_archive, archive, build_metadata)


def verify_and_publish(root, logs, qt_root, languages, arch, qml_files, modules,
                       output_bundle, staged_archive, archive, build_metadata):
    output_folder = output_bundle.parent
    staging = staged_archive.parent
    try:
        run(["ditto", "-x", "-k", "--norsrc", staged_archive, output_folder])
        runtime.clean_metadata(output_bundle)
        runtime.verify_links(output_bundle)
        runtime.verify_modules(output_bundle, qml_files, modules, is_macho)
        verify_bundle(output_bundle, arch, qt_root=qt_root)
        runtime.verify_clean_launch(
            output_bundle,
            logs,
            qt_root,
            {
                lang: ui_localization.load_catalog(root / "qml/i18n" / (lang + ".json"))
                for lang in languages
            },
        )
        gate_dir = logs / "rebuild"
        with validate_rebuild.stop_signals() as check:
            validate_rebuild.run_child(
                [sys.executable, root / "scripts/validate_rebuild.py", "--app", output_bundle,
                 "--output", gate_dir], logs / "advanced.log", 2800, check, os.environ,
                {"name": "advanced rebuild"},
            )
            check()
        gate_path = gate_dir / "rebuild.json"
        gate_bytes = gate_path.read_bytes()
        gate = json.loads(gate_bytes)
        phases = {p["name"]: p["status"] for p in gate["phases"]}
        if (gate["schemaVersion"] != 1 or gate["result"] != "passed" or gate["observationSeconds"] != 180
                or phases != dict.fromkeys(("identity", "core", "fixtures", "native"), "passed")
                or gate["identity"]["binary"] != str((output_bundle / "Contents/MacOS/oriel-browser").resolve())
                or gate["identity"].get("app") != str(output_bundle.resolve())):
            raise RuntimeError("Advanced rebuild did not verify this candidate")
        # Recheck the exact copy after its real startup, before publication.
        runtime.clean_metadata(output_bundle)
        run(["codesign", "--verify", "--deep", "--strict", output_bundle])
        executable_hash = sha256_file(output_bundle / "Contents/MacOS/oriel-browser")
        if executable_hash != gate["identity"]["binarySha256"]:
            raise RuntimeError("Verified executable changed after the advanced workload")
    except BaseException as build_error:
        # Report the primary failure before best-effort cleanup. A delayed
        # Chromium helper or filesystem writer must not mask that failure.
        print(
            f"Candidate verification failed: {build_error}; diagnostics: {logs}",
            file=sys.stderr,
            flush=True,
        )
        try:
            shutil.rmtree(output_folder)
        except OSError as cleanup_error:
            print(
                f"NOTE: failed candidate cleanup: {cleanup_error}; unpublished candidate: {output_folder}",
                file=sys.stderr,
                flush=True,
            )
        raise
    report = {
        **build_metadata,
        "advanced_rebuild": {
            "schemaVersion": gate["schemaVersion"],
            "result": gate["result"],
            "phases": phases,
            "observationSeconds": gate["observationSeconds"],
            "binarySha256": executable_hash,
            "source": {k: v for k, v in gate["identity"].items() if k.startswith("source")
                       and k != "sourceManifestIntegrityReason"},
            "reportSha256": hashlib.sha256(gate_bytes).hexdigest(),
        },
        "archive": archive.name,
        "sha256": sha256_file(staged_archive),
    }
    if os.environ.get("CI") != "true":
        report["application_path"] = str(output_bundle)
        report["diagnostics"] = str(logs)
    # Use unique versioned local output; never overwrite installed .app.
    # A previous archive/report pair is never overwritten.
    report_path = archive.with_suffix(".build.json")
    staged_report = staging / report_path.name
    staged_report.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    if archive.exists() or report_path.exists():
        raise RuntimeError("Refusing to overwrite an existing build artifact")
    try:
        runtime.atomic_copy(staged_archive, archive)
        runtime.atomic_copy(staged_report, report_path)
    except BaseException:
        archive.unlink(missing_ok=True)
        report_path.unlink(missing_ok=True)
        raise
    print(f"PASS — standalone candidate: {output_bundle}", flush=True)
    print(f"ZIP: {archive}\nDiagnostics: {logs}", flush=True)
    print(
        "Existing installed application has not been replaced. Visual/manual acceptance remains required.",
        flush=True,
    )


if __name__ == "__main__":
    try:
        main()
    except (RuntimeError, subprocess.CalledProcessError, OSError) as error:
        print(f"Packaging failed: {error}", file=sys.stderr)
        sys.exit(1)
