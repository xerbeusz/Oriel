#!/usr/bin/env bash
set -euo pipefail

if [[ "$(uname -s)" != Darwin ]]; then
    echo "To polecenie tworzy aplikację macOS i musi zostać uruchomione na Macu." >&2
    exit 2
fi

oriel_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$oriel_root"
bash "$oriel_root/scripts/check-node.sh"
oriel_python_request="${ORIEL_PYTHON:-python3}"
if ! oriel_python="$(command -v "$oriel_python_request" 2>/dev/null)" ||
    ! oriel_python_supported="$("$oriel_python" -c 'import sys; print(sys.version_info >= (3, 11))' 2>/dev/null)" ||
    [[ "$oriel_python_supported" != True ]]; then
    echo "ORIEL_PYTHON=$oriel_python_request: nie można uruchomić interpretera Python 3.11 lub nowszego." >&2
    exit 2
fi
# Cargo executes macos_linker.py directly. Its env shebang needs python3 on PATH.
for oriel_tool in cargo rustc python3 xcrun codesign ditto; do
    if ! command -v "$oriel_tool" >/dev/null 2>&1; then
        echo "Brakuje narzędzia: $oriel_tool. Zobacz sekcję Wymagania w packaging/README-macOS.md." >&2
        exit 2
    fi
done
if ! oriel_clang="$(xcrun --find clang 2>/dev/null)"; then
    echo "Nie znaleziono kompilatora Apple. Uruchom: bash scripts/setup-macos.sh" >&2
    exit 2
fi
oriel_engine_work="${ORIEL_ENGINE_WORK_DIR:-$oriel_root/.build-tools/extension-engine}"
if ! oriel_engine_sdk="$("$oriel_python" scripts/build-webengine.py --work-dir "$oriel_engine_work" --select-only 2>/dev/null)"; then
    ORIEL_PYTHON="$oriel_python" bash scripts/setup-macos.sh
    oriel_engine_sdk="$("$oriel_python" scripts/build-webengine.py --work-dir "$oriel_engine_work" --select-only)"
fi
oriel_qmake="$(QMAKE="$oriel_engine_sdk/bin/qmake" "$oriel_python" "$oriel_root/scripts/find-qt-macos.py" --project-root "$oriel_root")"
export QMAKE="$oriel_qmake"
oriel_qt_version="$("$QMAKE" -query QT_VERSION)"
if [[ "$oriel_qt_version" != 6.12.1 ]]; then
    echo "Silnik rozszerzeń wymaga Qt 6.12.1; wykryto $oriel_qt_version. Uruchom: bash scripts/setup-macos.sh" >&2
    exit 2
fi
oriel_qt_root="$("$QMAKE" -query QT_INSTALL_PREFIX)"

case "$(uname -m)" in
    arm64)
        oriel_arch=arm64
        oriel_target=aarch64-apple-darwin
        ;;
    x86_64)
        oriel_arch=x86_64
        oriel_target=x86_64-apple-darwin
        ;;
    *)
        echo "Nieobsługiwana architektura macOS: $(uname -m)" >&2; exit 2
        ;;
esac
if [[ "$(sysctl -in sysctl.proc_translated 2>/dev/null || true)" == 1 ]]; then
    echo "Uruchom budowanie w natywnym terminalu Apple Silicon, bez Rosetty." >&2
    exit 2
fi
oriel_target_dir="${CARGO_TARGET_DIR:-$oriel_root/target}"
if [[ "$oriel_target_dir" != /* ]]; then
    oriel_target_dir="$oriel_root/$oriel_target_dir"
fi
export MACOSX_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-14.4}"
"$oriel_python" - <<'PY'
import os, platform
def version(value):
    return tuple(int(part) for part in value.split('.')[:2])
minimum = (14, 4)
if version(platform.mac_ver()[0]) < minimum:
    raise SystemExit('Qt 6.12 wymaga macOS 14.4 lub nowszego na komputerze budującym.')
if version(os.environ['MACOSX_DEPLOYMENT_TARGET']) < minimum:
    raise SystemExit('MACOSX_DEPLOYMENT_TARGET musi wynosić co najmniej 14.4 dla Qt 6.12.')
PY
export QT_VERSION_MAJOR=6

# A missing SDK component must stop before Cargo work, not during deployment.
for required in "$oriel_qt_root/plugins/platforms/libqcocoa.dylib" \
    "$oriel_qt_root/qml/QtQuick/Controls/libqtquickcontrols2plugin.dylib" \
    "$oriel_qt_root/lib/QtSerialPort.framework/QtSerialPort"; do
    if [[ ! -f "$required" ]]; then
        echo "Incomplete Qt SDK: $required" >&2
        exit 2
    fi
done
if [[ ! -x "$oriel_qt_root/libexec/qmlimportscanner" && ! -x "$oriel_qt_root/bin/qmlimportscanner" ]]; then
    echo "Qt SDK lacks qmlimportscanner." >&2
    exit 2
fi

"$oriel_python" "$oriel_root/scripts/ui_localization.py"
echo "Znaleziono Qt $oriel_qt_version: $oriel_qt_root"
echo "Budowanie Oriel Browser dla $oriel_arch."
# CXX-Qt/Qt may supply the same SDK rpath more than once. Normalize only
# that path at the final clang invocation, without suppressing linker warnings
# or changing the flags used to compile dependencies.
oriel_qt_lib="$("$QMAKE" -query QT_INSTALL_LIBS)"
ORIEL_REAL_CLANG="$oriel_clang" ORIEL_QT_RPATH="$oriel_qt_lib" \
    cargo rustc --locked --release --target "$oriel_target" -p oriel-desktop --bin oriel-browser -- \
    -C "linker=$oriel_root/scripts/macos_linker.py"
"$oriel_python" "$oriel_root/scripts/macos_bundle.py" \
    --binary "$oriel_target_dir/$oriel_target/release/oriel-browser" \
    --qt-root "$oriel_qt_root" \
    --arch "$oriel_arch" \
    --minimum-macos "$MACOSX_DEPLOYMENT_TARGET"
