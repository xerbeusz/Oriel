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
# qmake is used only for SDK discovery; build this small probe directly.
qt_root="$("$QMAKE" -query QT_INSTALL_PREFIX)"
qt_lib="$("$QMAKE" -query QT_INSTALL_LIBS)"
qt_headers="$("$QMAKE" -query QT_INSTALL_HEADERS)"
# Use the validated SDK layout, not a second potentially relocated qmake path.
qt_plugins="$qt_root/plugins"
qt_qml="$qt_root/qml"
cocoa="$qt_plugins/platforms/libqcocoa.dylib"
for required in "$cocoa" "$qt_qml/QtQuick/qmldir" "$qt_qml/QtQuick/Controls/qmldir" "$qt_qml/QtQuick/Layouts/qmldir"; do
    [[ -s "$required" ]] || { echo "Missing Qt runtime file: $required" >&2; exit 2; }
done
/usr/bin/lipo -verify_arch "$(uname -m)" "$cocoa"
moc="$qt_root/libexec/moc"
[[ -x "$moc" ]] || moc="$qt_root/bin/moc"
[[ -x "$moc" ]] || { echo "Qt moc not found in $qt_root" >&2; exit 2; }
xcrun --find clang++ >/dev/null
build="$(mktemp -d "$HOME/Library/Caches/OrielWebKitProbe.XXXXXX")"
echo "Local build: $build"
app="$build/OrielWebKitProbe.app"
binary="$app/Contents/MacOS/OrielWebKitProbe"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>OrielWebKitProbe</string>
  <key>CFBundleIdentifier</key><string>io.oriel.experiments.webkitprobe</string>
  <key>CFBundleName</key><string>Oriel WebKit Probe</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.4</string>
  <key>NSHighResolutionCapable</key><true/>
</dict>
PLIST
cat > "$app/Contents/Resources/qt.conf" <<QTCONF
[Paths]
Prefix = "$qt_root"
Libraries = "$qt_lib"
Plugins = "$qt_plugins"
QmlImports = "$qt_qml"
QTCONF
includes=(-F"$qt_lib" -I"$qt_headers" -I"$source_dir")
frameworks=()
for module in Core Gui Qml Quick QuickControls2; do
    framework="Qt${module}"
    [[ -d "$qt_lib/$framework.framework/Headers" ]] || {
        echo "Missing Qt framework: $framework" >&2
        exit 2
    }
    includes+=(-I"$qt_lib/$framework.framework/Headers")
    frameworks+=(-framework "$framework")
done
"$moc" "${includes[@]}" "$source_dir/probe.h" -o "$build/moc_probe.cpp"
xcrun --sdk macosx clang++ -std=c++17 -O2 -fPIC -fno-objc-arc \
    -mmacosx-version-min=14.4 "${includes[@]}" \
    "$source_dir/main.mm" "$build/moc_probe.cpp" \
    "${frameworks[@]}" -framework AppKit -framework Foundation -framework WebKit \
    -Wl,-rpath,"$qt_lib" -o "$binary"
codesign --force --sign - "$app"
# Keep paths local to this prototype. Do not mix plugins from another SDK.
export QT_PLUGIN_PATH="$qt_plugins"
export QT_QPA_PLATFORM_PLUGIN_PATH="$qt_plugins/platforms"
export QT_QPA_PLATFORM=cocoa
export QML_IMPORT_PATH="$qt_qml"
unset QML2_IMPORT_PATH
echo "Qt platform plugin: $cocoa"
otool -L "$binary" | tee "$build/dependencies.txt"
grep -q 'WebKit.framework' "$build/dependencies.txt"
if grep -q 'QtWebEngine' "$build/dependencies.txt"; then
    echo "Unexpected Chromium dependency." >&2
    exit 1
fi
if QT_DEBUG_PLUGINS=1 "$binary" --self-test > "$build/self-test.log" 2>&1; then
    grep -F 'PASS — isolated WebKit cookie stores' "$build/self-test.log"
else
    status=$?
    echo "WebKit startup/self-test failed; diagnostics: $build/self-test.log" >&2
    tail -n 100 "$build/self-test.log" >&2
    exit "$status"
fi
echo "Launching the separate WebKit prototype; production Oriel is unchanged."
"$binary" "$source_dir/Probe.qml" "$repo/assets/typing-thump.wav"
