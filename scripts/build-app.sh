#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="RaycastLike"
BUILD_DIR="$ROOT_DIR/build"
APP_BUNDLE="$BUILD_DIR/$APP_NAME.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
FRAMEWORKS_DIR="$CONTENTS_DIR/Frameworks"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

DENOISER_DYLIB="$ROOT_DIR/Vendor/SottoDenoiser/target/release/libsotto_denoiser.dylib"
DRIVER_BUNDLE="$ROOT_DIR/Vendor/SottoDriver/build/SottoAudio.driver"

if [[ ! -f "$DENOISER_DYLIB" || ! -d "$DRIVER_BUNDLE" ]]; then
  echo "Sotto native artifacts missing; building via scripts/build-sotto.sh..."
  "$ROOT_DIR/scripts/build-sotto.sh"
fi

echo "Building $APP_NAME (release)..."
swift build -c release --package-path "$ROOT_DIR"

BIN_PATH="$ROOT_DIR/.build/release/$APP_NAME"
if [[ ! -f "$BIN_PATH" ]]; then
  echo "Error: compiled binary not found at $BIN_PATH" >&2
  exit 1
fi

rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$FRAMEWORKS_DIR" "$RESOURCES_DIR"

cp "$BIN_PATH" "$MACOS_DIR/$APP_NAME"
cp "$ROOT_DIR/Resources/Info.plist" "$CONTENTS_DIR/Info.plist"
cp "$DENOISER_DYLIB" "$FRAMEWORKS_DIR/libsotto_denoiser.dylib"
cp -R "$DRIVER_BUNDLE" "$RESOURCES_DIR/SottoAudio.driver"

codesign --force --sign - "$FRAMEWORKS_DIR/libsotto_denoiser.dylib"
codesign --force --deep --sign - "$RESOURCES_DIR/SottoAudio.driver"

# Ad-hoc sign with a stable identifier so macOS TCC (Accessibility, Mic, etc.) tracks the bundle reliably.
codesign --force --deep --sign - --identifier "com.suhas.RaycastLike" "$APP_BUNDLE"

echo "Built $APP_BUNDLE"
echo "Run with: open \"$APP_BUNDLE\""
