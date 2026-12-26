#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
case "${1:-build}" in
  test)
    args=(--disable-xctest -Xswiftc -warnings-as-errors)
    # Standalone Command Line Tools place Swift Testing outside SwiftPM's search paths.
    developer="$(xcode-select -p)/Library/Developer"
    if [[ -d "$developer/Frameworks/Testing.framework" ]]; then
      args+=(-Xswiftc -F -Xswiftc "$developer/Frameworks"
             -Xlinker -F -Xlinker "$developer/Frameworks"
             -Xlinker -rpath -Xlinker "$developer/Frameworks"
             -Xlinker -rpath -Xlinker "$developer/usr/lib")
    fi
    exec swift test "${args[@]}"
    ;;
  build) ;;
  *) echo "Usage: $0 [build|test]" >&2; exit 2 ;;
esac

swift build -c release -Xswiftc -warnings-as-errors
bin="$(swift build -c release --show-bin-path)"
iconset="$bin/AppIcon.iconset"
mkdir -p "$iconset"
xcrun swift -warnings-as-errors scripts/GenerateIcon.swift "$iconset"
iconutil -c icns "$iconset" -o "$bin/AppIcon.icns"

app="dist/Better Activity Monitor.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
install -m 755 "$bin/BetterActivityMonitor" "$app/Contents/MacOS/BetterActivityMonitor"
install -m 644 "$bin/AppIcon.icns" LICENSE "$app/Contents/Resources/"
install -m 644 Resources/Info.plist "$app/Contents/Info.plist"
plutil -lint "$app/Contents/Info.plist"
codesign --force --timestamp=none --sign - "$app"
codesign --verify --strict "$app"
echo "Built $app (local ad-hoc signature; not notarized)"
