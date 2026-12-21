#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="SysUtilities"
BUILD_DIR="$ROOT_DIR/build"
APP_BUNDLE="$BUILD_DIR/$APP_NAME.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

DRIVER_BUNDLE="$ROOT_DIR/Vendor/VirtualAudioDriver/build/SysUtilitiesAudio.driver"

if [[ ! -d "$DRIVER_BUNDLE" ]]; then
  echo "SysUtilitiesAudio.driver missing; building via scripts/build-audio-driver.sh..."
  "$ROOT_DIR/scripts/build-audio-driver.sh"
fi

echo "Building $APP_NAME (release)..."
swift build -c release --package-path "$ROOT_DIR"

BIN_PATH="$ROOT_DIR/.build/release/$APP_NAME"
if [[ ! -f "$BIN_PATH" ]]; then
  echo "Error: compiled binary not found at $BIN_PATH" >&2
  exit 1
fi

rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp "$BIN_PATH" "$MACOS_DIR/$APP_NAME"
cp "$ROOT_DIR/Resources/Info.plist" "$CONTENTS_DIR/Info.plist"
cp -R "$DRIVER_BUNDLE" "$RESOURCES_DIR/SysUtilitiesAudio.driver"

codesign --force --deep --sign - "$RESOURCES_DIR/SysUtilitiesAudio.driver"

# Ad-hoc sign with a stable identifier so macOS TCC (Accessibility, Mic, etc.) tracks the bundle reliably.
codesign --force --deep --sign - --identifier "com.suhas.SysUtilities" "$APP_BUNDLE"

echo "Built $APP_BUNDLE"
echo "Run with: open \"$APP_BUNDLE\""
