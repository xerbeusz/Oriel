#!/usr/bin/env python3
"""Find a complete macOS Qt 6.12.x SDK; print only its qmake path on success."""

from __future__ import annotations

import argparse
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
from dataclasses import dataclass


PREFERRED_VERSION = (6, 12, 1)
SUPPORTED_MINOR = (6, 12)
SYSTEM_ROOTS = (
    Path("/Users/Shared/Qt"),
    Path("/Applications/Qt"),
    Path("/opt/Qt"),
    Path("/opt/qt"),
    Path("/usr/local/Qt"),
)


class DiscoveryError(RuntimeError):
    def __init__(self, message, *, exit_code=2):
        super().__init__(message)
        self.exit_code = exit_code


@dataclass(frozen=True)
class QtSdk:
    qmake: Path
    version: tuple
    prefix: Path
    libraries: Path


def expand_path(value, home):
    if value == "~":
        return home
    if value.startswith("~/"):
        return home / value[2:]
    return Path(value)


def executable(path):
    return path.is_file() and os.access(path, os.X_OK)


def validate_qmake(candidate):
    """Query the executable itself; directory names are never version evidence."""
    candidate = candidate.absolute()
    if not executable(candidate):
        raise DiscoveryError(f"Brak wykonywalnego pliku qmake: {candidate}")
    try:
        result = subprocess.run(
            [str(candidate), "-query"],
            capture_output=True,
            text=True,
            errors="replace",
            timeout=10,
            check=False,
        )
    except (OSError, subprocess.TimeoutExpired) as error:
        raise DiscoveryError(f"Nie można uruchomić qmake: {candidate} ({error})") from error
    if result.returncode != 0:
        raise DiscoveryError(f"qmake zakończył się błędem {result.returncode}: {candidate}")
    properties = {}
    for line in result.stdout.splitlines():
        key, separator, value = line.partition(":")
        if separator:
            properties[key.strip()] = value.strip()
    raw_version = properties.get("QT_VERSION", "")
    match = re.fullmatch(r"(\d+)\.(\d+)\.(\d+)", raw_version)
    if not match:
        raise DiscoveryError(f"qmake nie podał poprawnego QT_VERSION: {candidate}")
    version = tuple(int(part) for part in match.groups())
    if version[:2] != SUPPORTED_MINOR:
        raise DiscoveryError(
            f"Znaleziono Qt {raw_version}; ta wersja Oriel wymaga Qt 6.12.x "
            f"(zalecane 6.12.1): {candidate}"
        )
    if not properties.get("QT_INSTALL_PREFIX") or not properties.get("QT_INSTALL_LIBS"):
        raise DiscoveryError(
            f"qmake nie podał ścieżek QT_INSTALL_PREFIX/QT_INSTALL_LIBS: {candidate}"
        )
    prefix = Path(properties["QT_INSTALL_PREFIX"])
    libraries = Path(properties["QT_INSTALL_LIBS"])
    if not prefix.is_absolute() or not libraries.is_absolute():
        raise DiscoveryError(f"qmake zwrócił niepoprawne, względne ścieżki SDK: {candidate}")
    requirements = (
        (
            libraries / "QtWebEngineCore.framework/QtWebEngineCore",
            "binary",
            "biblioteki Qt WebEngine Core",
        ),
        (
            libraries / "QtWebEngineQuick.framework/QtWebEngineQuick",
            "binary",
            "biblioteki Qt WebEngine Quick",
        ),
        (
            libraries / "cmake/Qt6WebEngineQuick/Qt6WebEngineQuickConfig.cmake",
            "file",
            "konfiguracji CMake Qt WebEngine Quick",
        ),
        (prefix / "bin/macdeployqt", "exe", "macdeployqt"),
        (libraries / "QtSerialPort.framework/QtSerialPort", "binary", "Qt SerialPort"),
        (prefix / "plugins/platforms/libqcocoa.dylib", "binary", "Cocoa Qt platform plugin"),
        (
            prefix / "qml/QtQuick/Controls/libqtquickcontrols2plugin.dylib",
            "binary",
            "Qt Quick Controls plugin",
        ),
        (prefix / "qml/QtWebEngine/qmldir", "file", "Qt WebEngine QML module"),
    )
    missing = []
    for path, kind, label in requirements:
        try:
            if kind == "binary":
                present = path.is_file() and path.stat().st_size > 0
            elif kind == "exe":
                present = executable(path)
            else:
                present = path.is_file()
        except OSError:
            present = False
        if not present:
            missing.append(label)
    if missing:
        raise DiscoveryError(
            f"Niekompletny Qt {raw_version} w {prefix}: brakuje {', '.join(missing)}."
        )
    # Keep the tested executable's name. Some qmake launchers are symlinks to a
    # dispatcher whose behavior depends on argv[0]; resolving that final symlink
    # would turn a validated qmake invocation into a different command.
    return QtSdk(candidate, version, prefix.resolve(), libraries.resolve())


def qmake_candidates(root):
    """Known installer layouts only; never recursively scan a user's disk."""
    if not root.is_dir():
        return []
    candidates = []
    for name in ("qmake", "qmake6"):
        candidates.extend(
            (root / "bin" / name, root / "macos/bin" / name, root / "clang_64/bin" / name)
        )
        for pattern in (f"*/macos/bin/{name}", f"*/clang_64/bin/{name}"):
            candidates.extend(sorted(root.glob(pattern), key=str))
    return [path for path in candidates if executable(path)]


def choose_sdk(candidates, failures, seen):
    usable = []
    for candidate in candidates:
        # Distinct launcher names can select different modes of one dispatcher.
        # Canonicalize the parent only, preserving argv[0]'s final component.
        key = str(candidate.absolute().parent.resolve() / candidate.name)
        if key in seen:
            continue
        seen.add(key)
        try:
            usable.append(validate_qmake(candidate))
        except DiscoveryError as error:
            failures.append(str(error))
    if not usable:
        return None
    # Preserve root/PATH priority when the version is equal. Across automatic
    # locations, prefer the tested pin, then the newest compatible patch.
    usable.sort(
        key=lambda sdk: (
            sdk.version != PREFERRED_VERSION,
            tuple(-part for part in sdk.version),
        )
    )
    return usable[0]


def discover_sdk(project_root, *, environ=None, home=None, system_roots=None):
    environment = os.environ if environ is None else environ
    home = Path.home() if home is None else Path(home)
    system_roots = SYSTEM_ROOTS if system_roots is None else system_roots
    path_value = environment.get("PATH", "")
    explicit = environment.get("QMAKE", "")
    if explicit:
        candidate = expand_path(explicit, home)
        if "/" not in explicit:
            command = shutil.which(explicit, path=path_value)
            if command:
                candidate = Path(command)
        try:
            return validate_qmake(candidate)
        except DiscoveryError as error:
            raise DiscoveryError(
                "Zmienna QMAKE wskazuje nieprawidłowy lub niekompletny zestaw Qt.\n"
                f"{error}\n"
                "Popraw QMAKE albo wykonaj:\n  unset QMAKE\n  bash scripts/setup-macos.sh",
                exit_code=3,
            ) from error

    failures = []
    seen = set()
    for variable in ("QT_ROOT", "QT_ROOT_DIR"):
        value = environment.get(variable, "")
        if not value:
            continue
        root = expand_path(value, home)
        candidates = qmake_candidates(root)
        if not candidates:
            failures.append(f"{variable} nie zawiera wykonywalnego qmake: {root}")
        found = choose_sdk(candidates, failures, seen)
        if found:
            return found

    roots = [Path(project_root) / ".build-tools/Qt", home / "Qt", *map(Path, system_roots)]
    candidates = []
    for root in roots:
        candidates.extend(qmake_candidates(root))
    for command in ("qmake6", "qmake"):
        located = shutil.which(command, path=path_value)
        if located:
            candidates.append(Path(located))
    found = choose_sdk(candidates, failures, seen)
    if found:
        return found

    details = "\n".join(f"- {failure}" for failure in failures[:8])
    message = "Nie znaleziono kompletnego Qt 6.12.x dla macOS z Qt WebEngine i macdeployqt."
    if details:
        message += "\nWykryte problemy:\n" + details
    message += "\nZainstaluj wymagane narzędzia z katalogu projektu:\n  bash scripts/setup-macos.sh"
    raise DiscoveryError(message)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--project-root", type=Path, default=Path(__file__).resolve().parent.parent)
    parser.add_argument(
        "--quiet",
        action="store_true",
        help="Nie wypisuj diagnostyki przy sprawdzaniu dostępności SDK.",
    )
    arguments = parser.parse_args()
    try:
        sdk = discover_sdk(arguments.project_root.resolve())
    except DiscoveryError as error:
        if not arguments.quiet:
            print(error, file=sys.stderr)
        return error.exit_code
    print(sdk.qmake)
    return 0


if __name__ == "__main__":
    sys.exit(main())
