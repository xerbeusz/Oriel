#!/usr/bin/env python3
"""Install Qt's versioned WebEngine extension into an existing aqt Qt SDK.

Qt 6.12 uses extensions/qtwebengine/6121/61400/<arch>; aqtinstall 3.3
looks for the old 6121/<arch> layout. This helper uses official metadata,
checks SHA-256 for metadata and each archive, and then uses aqt's updater.
It never disables hash checks or modifies aqt's installed source code.
"""

import argparse
import hashlib
import json
import os
import platform
import re
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request
import xml.etree.ElementTree as ET
from pathlib import Path, PurePosixPath

BASE = "https://download.qt.io/online/qtsdkrepository"


def fetch(url, limit=4 * 1024 * 1024):
    last = None
    for attempt in range(3):
        try:
            with urllib.request.urlopen(url, timeout=45) as response:
                body = response.read(limit + 1)
            if len(body) > limit:
                raise RuntimeError(f"Metadata exceeds size limit: {url}")
            return body
        except (urllib.error.URLError, TimeoutError, OSError) as error:
            last = error
            if attempt < 2:
                time.sleep(attempt + 1)
    raise RuntimeError(f"Cannot fetch official Qt metadata: {url}: {last}")


def checksum(url):
    value = fetch(url + ".sha256", 4096).decode("ascii").split()[0].lower()
    if not re.fullmatch(r"[0-9a-f]{64}", value):
        raise RuntimeError(f"Invalid SHA-256 metadata: {url}")
    return value


def digest_file(path):
    digest = hashlib.sha256()
    with path.open("rb") as source:
        for chunk in iter(lambda: source.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def metadata(qt_version, webengine_version, host):
    qt_digits = qt_version.replace(".", "")
    engine_digits = webengine_version.replace(".", "")
    os_directory, extension_arch, package_arch = {
        "linux": ("linux_x64", "x86_64", "linux_gcc_64"),
        "mac": ("mac_x64", "clang_64", "clang_64"),
    }[host]
    folder = (
        f"{BASE}/{os_directory}/extensions/qtwebengine/{qt_digits}/{engine_digits}/{extension_arch}"
    )
    xml_url = folder + "/Updates.xml"
    expected = checksum(xml_url)
    content = fetch(xml_url)
    if hashlib.sha256(content).hexdigest() != expected:
        raise RuntimeError("The Qt WebEngine metadata failed its SHA-256 check")
    document = ET.fromstring(content)
    name = f"extensions.qtwebengine.{qt_digits}.{engine_digits}.{package_arch}"
    matches = [
        entry for entry in document.findall("PackageUpdate") if entry.findtext("Name") == name
    ]
    if len(matches) != 1:
        raise RuntimeError(f"Expected one exact WebEngine runtime package: {name}")
    package = matches[0]
    version = package.findtext("Version", "")
    if not re.fullmatch(r"[0-9A-Za-z.+_-]+", version):
        raise RuntimeError("Unexpected package version in official metadata")
    archives = [
        entry.strip()
        for entry in package.findtext("DownloadableArchives", "").split(",")
        if entry.strip()
    ]
    if not archives:
        raise RuntimeError("The selected WebEngine runtime package has no archives")
    extract_names = set()
    destinations = set()
    for operation in package.findall("Operations/Operation"):
        if operation.get("name") != "Extract":
            continue
        values = [entry.text or "" for entry in operation.findall("Argument")]
        if len(values) != 2:
            raise RuntimeError("Unexpected extraction operation in Qt metadata")
        destinations.add(values[0])
        extract_names.add(values[1])
    if set(archives) != extract_names or len(destinations) != 1:
        raise RuntimeError("Qt metadata has inconsistent archive destinations")
    destination = next(iter(destinations))
    expected_prefix = f"@TargetDir@/{qt_version}/"
    if not destination.startswith(expected_prefix):
        raise RuntimeError("Qt WebEngine metadata targets a different SDK version")
    install_arch = destination[len(expected_prefix) :]
    if not install_arch or "/" in install_arch or install_arch in {".", ".."}:
        raise RuntimeError("Unexpected platform directory in Qt metadata")
    result = []
    for archive in archives:
        if not re.fullmatch(r"[0-9A-Za-z._+-]+\.7z", archive):
            raise RuntimeError("Unexpected archive name in Qt metadata")
        url = f"{folder}/{name}/{version}{archive}"
        result.append({"name": archive, "url": url, "sha256": checksum(url)})
    return {
        "qt_version": qt_version,
        "webengine_version": webengine_version,
        "host": host,
        "package_arch": package_arch,
        "install_arch": install_arch,
        "metadata_url": xml_url,
        "metadata_sha256": expected,
        "package": name,
        "archives": result,
    }


def download(archive, cache):
    path = cache / (archive["sha256"] + ".7z")
    if path.is_file() and digest_file(path) == archive["sha256"]:
        return path
    temporary = path.with_suffix(".part")
    print(f"Downloading verified Qt archive: {archive['name']}", flush=True)
    digest = hashlib.sha256()
    try:
        with (
            urllib.request.urlopen(archive["url"], timeout=90) as response,
            temporary.open("wb") as output,
        ):
            for chunk in iter(lambda: response.read(1024 * 1024), b""):
                output.write(chunk)
                digest.update(chunk)
        if digest.hexdigest() != archive["sha256"]:
            raise RuntimeError(f"SHA-256 mismatch: {archive['name']}")
        os.replace(temporary, path)
    finally:
        temporary.unlink(missing_ok=True)
    return path


def install(manifest, qt_root, cache):
    import py7zr
    from aqt.archives import TargetConfig
    from aqt.helper import Settings
    from aqt.updater import Updater

    if qt_root.name != manifest["install_arch"] or qt_root.parent.name != manifest["qt_version"]:
        raise RuntimeError(
            "Use an aqt SDK path ending with <Qt version>/<platform>; refusing to alter another Qt installation"
        )
    qmake = qt_root / "bin/qmake"
    if not qmake.is_file():
        raise RuntimeError(f"Install the base Qt SDK first; missing {qmake}")
    actual = subprocess.check_output([str(qmake), "-query", "QT_VERSION"], text=True).strip()
    if actual != manifest["qt_version"]:
        raise RuntimeError(f"Selected qmake is Qt {actual}; expected {manifest['qt_version']}")
    cache.mkdir(parents=True, exist_ok=True)
    for archive in manifest["archives"]:
        path = download(archive, cache)
        print(f"Extracting into {qt_root}: {archive['name']}", flush=True)
        with py7zr.SevenZipFile(path, mode="r") as source:
            for name in source.getnames():
                normalized = name.replace("\\", "/")
                member = PurePosixPath(normalized)
                if (
                    member.is_absolute()
                    or ".." in member.parts
                    or re.match(r"^[A-Za-z]:", normalized)
                ):
                    raise RuntimeError("Unsafe path in Qt archive")
            source.extractall(path=qt_root)
    Settings.load_settings()
    target = TargetConfig(
        manifest["qt_version"], "desktop", manifest["package_arch"], manifest["host"]
    )
    Updater.update(target, qt_root.parent.parent, None)
    required = qt_root / "lib/cmake/Qt6WebEngineQuick/Qt6WebEngineQuickConfig.cmake"
    if not required.is_file():
        raise RuntimeError("WebEngine archives extracted, but the WebEngineQuick SDK is missing")
    (qt_root / "oriel-webengine-install.json").write_text(
        json.dumps(manifest, indent=2) + "\n", encoding="utf-8"
    )
    print(
        f"Installed Qt WebEngine {manifest['webengine_version']} for Qt {manifest['qt_version']}",
        flush=True,
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--qt-root", type=Path)
    parser.add_argument("--qt-version", default="6.12.1")
    parser.add_argument("--webengine-version", default="6.140.0")
    parser.add_argument("--host", choices=("mac", "linux"))
    parser.add_argument("--cache-dir", type=Path)
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="Verify official metadata and print archive URLs; do not install",
    )
    arguments = parser.parse_args()
    for value in (arguments.qt_version, arguments.webengine_version):
        if not re.fullmatch(r"\d+\.\d+\.\d+", value):
            parser.error("Versions must have three numeric components")
    native_host = {"Darwin": "mac", "Linux": "linux"}.get(platform.system())
    host = arguments.host or native_host
    if host not in {"mac", "linux"}:
        parser.error("Only macOS and Linux x86_64 SDKs are supported")
    if not arguments.dry_run:
        if host != native_host:
            parser.error(
                "Install the SDK on its native host; cross-host metadata can be inspected with --dry-run"
            )
        if host == "linux" and platform.machine() not in {"x86_64", "AMD64"}:
            parser.error("The Linux SDK route currently supports x86_64 only")
        if arguments.qt_root is None:
            parser.error("--qt-root is required for installation")
    manifest = metadata(arguments.qt_version, arguments.webengine_version, host)
    if arguments.dry_run:
        print(json.dumps(manifest, indent=2))
        return
    if arguments.cache_dir:
        install(manifest, arguments.qt_root.resolve(), arguments.cache_dir.resolve())
    else:
        with tempfile.TemporaryDirectory(prefix="oriel-webengine-") as temporary:
            install(manifest, arguments.qt_root.resolve(), Path(temporary))


if __name__ == "__main__":
    try:
        main()
    except (
        RuntimeError,
        OSError,
        ET.ParseError,
        subprocess.CalledProcessError,
        ImportError,
    ) as error:
        print(f"Qt WebEngine installation failed: {error}", file=sys.stderr)
        sys.exit(1)
