#!/bin/bash
# Builds PathScout.app with the Swift compiler from Xcode or the Command Line Tools.
#   ./build.sh            release build into build/PathScout.app
#   ./build.sh --install  also copies the app to ~/Applications
set -euo pipefail
cd "$(dirname "$0")"

# The macOS 27 SDK needs the SwiftUI macro plugin that only ships with Xcode,
# so prefer the newest SDK before it when building with the Command Line Tools.
SDK=""
CLT=/Library/Developer/CommandLineTools/SDKs
if [[ "$(xcode-select -p)" == *CommandLineTools* ]]; then
  for v in 26 15 14; do
    if [ -d "$CLT/MacOSX$v.sdk" ]; then SDK="$CLT/MacOSX$v.sdk"; break; fi
  done
fi
SDK=${SDK:-$(xcrun --show-sdk-path)}
ARCH=$(uname -m)

APP=build/PathScout.app
mkdir -p build
echo "→ Compiling (SDK: $(basename "$SDK"), $ARCH)…"
swiftc -sdk "$SDK" -parse-as-library -swift-version 5 \
  -target "$ARCH-apple-macosx14.0" -O -whole-module-optimization \
  $(find Sources -name '*.swift') -o build/PathScout

if [ ! -f build/AppIcon.icns ]; then
  echo "→ Drawing icon…"
  # Compiled rather than run with `swift`, whose script mode can exit without
  # running anything (seen with the Command Line Tools on an Intel Mac).
  swiftc -sdk "$SDK" Scripts/make_icon.swift -o build/make_icon
  build/make_icon build/icon-1024.png
  ICONSET=build/AppIcon.iconset
  rm -rf "$ICONSET" && mkdir -p "$ICONSET"
  for s in 16 32 128 256 512; do
    sips -z $s $s build/icon-1024.png --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
    sips -z $((s*2)) $((s*2)) build/icon-1024.png --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
  done
  iconutil -c icns "$ICONSET" -o build/AppIcon.icns
fi

echo "→ Bundling…"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp build/PathScout "$APP/Contents/MacOS/PathScout"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp build/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
codesign --force --sign - "$APP" >/dev/null 2>&1 || true

if [[ "${1:-}" == "--install" ]]; then
  mkdir -p ~/Applications
  rm -rf ~/Applications/PathScout.app
  cp -R "$APP" ~/Applications/
  echo "✓ Installed ~/Applications/PathScout.app"
fi
echo "✓ Built $APP"
