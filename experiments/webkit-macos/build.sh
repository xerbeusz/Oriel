#!/bin/bash
set -euo pipefail
[[ "$(uname -s)" == Darwin ]] || { echo "macOS is required." >&2; exit 2; }
source_dir="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$source_dir/../.." && pwd)"
installed="${1:-$repo}"
if [[ -z "${QMAKE:-}" ]]; then
    QMAKE="$(python3 "$installed/scripts/find-qt-macos.py" --project-root "$installed")"
fi
[[ "$("$QMAKE" -query QT_VERSION)" == 6.12.* ]] || { echo "Qt 6.12.x is required." >&2; exit 2; }
xcrun --find clang >/dev/null
build="$(mktemp -d "$HOME/Library/Caches/OrielWebKitProbe.XXXXXX")"
echo "Local build: $build"
cd "$build"
"$QMAKE" "$source_dir/probe.pro"
make -j2
app="$build/OrielWebKitProbe.app"
binary="$app/Contents/MacOS/OrielWebKitProbe"
otool -L "$binary" | tee "$build/dependencies.txt"
grep -q 'WebKit.framework' "$build/dependencies.txt"
if grep -q 'QtWebEngine' "$build/dependencies.txt"; then
    echo "Unexpected Chromium dependency." >&2
    exit 1
fi
"$binary" --self-test
echo "Launching the separate WebKit prototype; production Oriel is unchanged."
"$binary" "$source_dir/Probe.qml" "$repo/assets/typing-thump.wav"
