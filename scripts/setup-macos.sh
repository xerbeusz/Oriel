#!/usr/bin/env bash
# Install the project's Qt SDK locally and optionally build the macOS app.
set -euo pipefail

oriel_build_after_setup=0
case "${1:-}" in
    --build) oriel_build_after_setup=1 ;;
    --help | -h)
        cat <<'HELP'
Przygotowanie Qt dla Oriel Browser na Macu

  bash scripts/setup-macos.sh          przygotuj lub znajdź Qt
  bash scripts/setup-macos.sh --build  przygotuj Qt i zbuduj aplikację

Skrypt używa zweryfikowanego silnika rozszerzeń z lokalnego cache.
Gdy go brakuje, pobiera bazowe Qt 6.12.1 i buduje Qt WebEngine 6.140.0
z poprawkami Oriela w osobnej kopii SDK. Nie zastępuje systemowego Qt.
Wymaga macOS 14.4+, Python 3.11+, Xcode 16+ i Node.js 20+. Nie wymaga sudo.
Pierwsza kompilacja silnika może trwać wiele godzin. Start wymaga 40 GiB
wolnego miejsca; 8 GiB pozostaje rezerwą. To nie jest gwarancja zmieszczenia buildu.
ORIEL_ENGINE_WORK_DIR może wskazać katalog roboczy na większym dysku.
Do kompilacji aplikacji potrzebny jest również Rust, zgodnie z README projektu.
HELP
        exit 0
        ;;
    "") ;;
    *)
        echo "Nieznana opcja: $1. Użyj --help." >&2; exit 2
        ;;
esac
if [[ "$#" -gt 1 ]]; then
    echo "Podaj wyłącznie --build lub --help." >&2
    exit 2
fi
if [[ "$(uname -s)" != Darwin ]]; then
    echo "Ten skrypt przygotowuje aplikację macOS. Uruchom go na Macu." >&2
    exit 2
fi

oriel_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$oriel_root"
if [[ "$oriel_build_after_setup" == 1 ]]; then
    bash "$oriel_root/scripts/check-node.sh"
fi
oriel_stage="sprawdzanie narzędzi"
trap 'oriel_exit=$?; echo "Przerwano: $oriel_stage. Przyczyna jest podana powyżej." >&2; exit "$oriel_exit"' ERR

oriel_python=""
oriel_candidates=()
if [[ -n "${ORIEL_PYTHON:-}" ]]; then
    oriel_candidates+=("$ORIEL_PYTHON")
else
    oriel_candidates+=(python3 /opt/homebrew/bin/python3 /usr/local/bin/python3 python3.14 python3.13 python3.12 python3.11)
fi
for oriel_candidate in "${oriel_candidates[@]}"; do
    if ! oriel_python_path="$(command -v "$oriel_candidate" 2>/dev/null)"; then
        continue
    fi
    if oriel_python_supported="$("$oriel_python_path" -c 'import sys; print(sys.version_info >= (3, 11))' 2>/dev/null)" &&
        [[ "$oriel_python_supported" == True ]]; then
        oriel_python="$oriel_python_path"
        break
    fi
done
if [[ -z "$oriel_python" ]]; then
    if [[ -n "${ORIEL_PYTHON:-}" ]]; then
        echo "ORIEL_PYTHON=$ORIEL_PYTHON: nie można uruchomić interpretera Python 3.11 lub nowszego." >&2
        exit 2
    fi
    echo "Potrzebny jest Python 3.11 lub nowszy." >&2
    echo "Zainstaluj Python 3 z https://www.python.org/downloads/macos/ i uruchom to polecenie ponownie." >&2
    echo "Możesz też wskazać już zainstalowany interpreter: ORIEL_PYTHON=/pełna/ścieżka/python3 bash scripts/setup-macos.sh --build" >&2
    exit 2
fi
"$oriel_python" - <<'PY'
import platform
version = tuple(int(part) for part in platform.mac_ver()[0].split('.')[:2])
if version < (14, 4):
    raise SystemExit('Ten zestaw Qt wymaga macOS 14.4 lub nowszego.')
PY
if ! command -v xcrun >/dev/null 2>&1 || ! xcrun --find clang >/dev/null 2>&1; then
    echo "Brakuje narzędzi Apple. Uruchom xcode-select --install, dokończ instalację i wróć do tego polecenia." >&2
    exit 2
fi
if [[ "$(sysctl -in sysctl.proc_translated 2>/dev/null || true)" == 1 ]]; then
    echo "Uruchom Terminal natywnie na Apple Silicon, bez Rosetty." >&2
    exit 2
fi
if [[ "$oriel_build_after_setup" == 1 ]]; then
    for oriel_tool in cargo rustc python3 codesign ditto; do
        if ! command -v "$oriel_tool" >/dev/null 2>&1; then
            echo "Do budowania brakuje narzędzia: $oriel_tool. Zobacz packaging/README-macOS.md." >&2
            exit 2
        fi
    done
fi

oriel_tools="$oriel_root/.build-tools"
oriel_engine_work="${ORIEL_ENGINE_WORK_DIR:-$oriel_tools/extension-engine}"
oriel_engine_sdk=""
oriel_qmake=""
if oriel_engine_sdk="$("$oriel_python" scripts/build-webengine.py --work-dir "$oriel_engine_work" --select-only 2>/dev/null)"; then
    oriel_qmake="$(QMAKE="$oriel_engine_sdk/bin/qmake" "$oriel_python" scripts/find-qt-macos.py --project-root "$oriel_root")"
    echo "Znaleziono zweryfikowany silnik rozszerzeń: $oriel_engine_sdk"
elif oriel_qmake="$("$oriel_python" scripts/find-qt-macos.py --project-root "$oriel_root" --quiet)"; then
    echo "Znaleziono kompletne Qt: $oriel_qmake"
else
    oriel_find_status=$?
    if [[ "$oriel_find_status" != 2 ]]; then
        "$oriel_python" scripts/find-qt-macos.py --project-root "$oriel_root" || true
        exit "$oriel_find_status"
    fi

    oriel_installer="$oriel_tools/qt-installer"
    oriel_sdk="$oriel_tools/Qt/6.12.1/macos"
    if [[ -x "$oriel_installer/bin/python" ]] && ! "$oriel_installer/bin/python" -c 'import sys; raise SystemExit(0 if sys.version_info >= (3, 11) else 1)' >/dev/null 2>&1; then
        oriel_python_tag="$("$oriel_python" -c 'import sys; print(str(sys.version_info.major)+str(sys.version_info.minor))')"
        oriel_installer="$oriel_tools/qt-installer-py$oriel_python_tag"
    fi
    oriel_stage="przygotowanie instalatora Qt"
    if [[ ! -x "$oriel_installer/bin/python" ]]; then
        "$oriel_python" -m venv "$oriel_installer"
    fi
    oriel_installer_python="$oriel_installer/bin/python"
    if ! "$oriel_installer_python" - <<'PY' >/dev/null 2>&1
from importlib.metadata import version
assert version('aqtinstall') == '3.3.0'
assert version('py7zr') == '1.1.4'
PY
    then
        "$oriel_installer_python" -m pip install 'aqtinstall==3.3.0' 'py7zr==1.1.4'
    fi

    oriel_stage="instalacja bazowego Qt 6.12.1"
    if ! "$oriel_python" - "$oriel_sdk" <<'PY'
from pathlib import Path
import subprocess,sys
root = Path(sys.argv[1])
configs = ('Core','Qml','Quick','QuickControls2','WebChannel','Positioning','ShaderTools')
if not (root/'bin/qmake').is_file() or not (root/'bin/macdeployqt').is_file():
    raise SystemExit(1)
if not all((root/f'lib/cmake/Qt6{module}/Qt6{module}Config.cmake').is_file() for module in configs):
    raise SystemExit(1)
try:
    found = subprocess.check_output([str(root/'bin/qmake'),'-query','QT_VERSION'],text=True,stderr=subprocess.DEVNULL,timeout=10).strip()
except (OSError,subprocess.SubprocessError):
    raise SystemExit(1)
raise SystemExit(0 if found == '6.12.1' else 1)
PY
    then
        echo "Pobieranie Qt 6.12.1 do .build-tools/Qt — przy pierwszej instalacji potrzebny jest internet."
        "$oriel_installer_python" -m aqt install-qt mac desktop 6.12.1 clang_64 \
            -O "$oriel_tools/Qt" -m qtwebchannel qtpositioning qtshadertools qtserialport
    else
        echo "Bazowe Qt 6.12.1 jest już zainstalowane."
    fi

    # Existing SDKs may only lack SerialPort (Qt Positioning NMEA dependency).
    # Install that module alone, not the whole Qt distribution.
    if [[ ! -f "$oriel_sdk/lib/QtSerialPort.framework/QtSerialPort" ]]; then
        oriel_stage="doinstalowanie Qt SerialPort 6.12.1"
        "$oriel_installer_python" -m aqt install-qt mac desktop 6.12.1 clang_64 \
            -O "$oriel_tools/Qt" --noarchives -m qtserialport
    fi

    oriel_qmake="$oriel_sdk/bin/qmake"
fi

if [[ -z "$oriel_engine_sdk" ]]; then
    oriel_stage="przygotowanie narzędzi kompilacji silnika"
    oriel_engine_tools="$oriel_tools/engine-tools"
    if [[ ! -x "$oriel_engine_tools/bin/python" ]]; then
        "$oriel_python" -m venv "$oriel_engine_tools"
    fi
    if ! "$oriel_engine_tools/bin/python" - <<'PY' >/dev/null 2>&1
from importlib.metadata import version
assert version('html5lib') == '1.1'
assert version('cmake') == '3.31.6'
assert version('ninja') == '1.13.0'
PY
    then
        "$oriel_engine_tools/bin/python" -m pip install 'html5lib==1.1' 'cmake==3.31.6' 'ninja==1.13.0'
    fi
    export PATH="$oriel_engine_tools/bin:$PATH"
    oriel_stage="kompilacja i natywne testy silnika rozszerzeń"
    "$oriel_engine_tools/bin/python" scripts/build-webengine.py \
        --qt-root "$("$oriel_qmake" -query QT_INSTALL_PREFIX)" --work-dir "$oriel_engine_work" --jobs 2
    oriel_engine_sdk="$("$oriel_python" scripts/build-webengine.py --work-dir "$oriel_engine_work" --select-only)"
    oriel_qmake="$(QMAKE="$oriel_engine_sdk/bin/qmake" "$oriel_python" scripts/find-qt-macos.py --project-root "$oriel_root")"
fi

echo "Qt jest gotowe. Ścieżka qmake: $oriel_qmake"
if [[ "$oriel_build_after_setup" == 1 ]]; then
    oriel_stage="kompilacja i pakowanie aplikacji"
    QMAKE="$oriel_qmake" ORIEL_PYTHON="$oriel_python" bash scripts/build-macos.sh
else
    echo "Następny krok, w tym samym katalogu: bash scripts/build-macos.sh"
fi
