#!/bin/bash
# Builds Clapsync.app from source with the Xcode Command Line Tools and installs it.
# Usage: ./build.sh [install-folder]   (default: this folder)
set -euo pipefail
cd "$(dirname "$0")"
exec > >(tee build.log) 2>&1
DEST="${1:-$(pwd)}"
if ! xcrun --find swiftc >/dev/null 2>&1; then
  echo "Swift compiler not found. Installing Xcode Command Line Tools (a macOS window will open)..."
  xcode-select --install || true
  echo "Run this script again when that install finishes."
  exit 1
fi
ARCH="$(uname -m)"
APP="build/Clapsync.app"
rm -rf build && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
# UNIVERSAL=1 makes one app for both Apple Silicon and Intel Macs (used for the GitHub download)
ARCHS="$ARCH"
[ -n "${UNIVERSAL:-}" ] && ARCHS="arm64 x86_64"
BINS=()
for A in $ARCHS; do
  echo "Compiling for $A..."
  xcrun swiftc -O -parse-as-library -target "$A-apple-macos13.0" \
    -framework SwiftUI -framework AppKit -framework AVFoundation -framework CoreMedia -framework Accelerate \
    Sources/*.swift -o "build/Clapsync-$A"
  BINS+=("build/Clapsync-$A")
done
xcrun lipo -create "${BINS[@]}" -output "$APP/Contents/MacOS/Clapsync"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
printf 'APPL????' > "$APP/Contents/PkgInfo"
codesign --force --deep --sign - "$APP" >/dev/null 2>&1 || true
mkdir -p "$DEST"
rm -rf "$DEST/Clapsync.app"
cp -R "$APP" "$DEST/Clapsync.app"
echo "Installed: $DEST/Clapsync.app"
[ -n "${CI:-}" ] || open "$DEST/Clapsync.app"
echo "BUILD OK"
