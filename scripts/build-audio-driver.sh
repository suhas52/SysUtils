#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
DRIVER_DIR="$ROOT_DIR/Vendor/VirtualAudioDriver"

CMAKE_BIN="$(command -v cmake || true)"
if [[ -z "$CMAKE_BIN" ]]; then
  echo "Error: cmake not found." >&2
  exit 1
fi

echo "Building SysUtilitiesAudio.driver (authorized for com.suhas.SysUtilities)..."
"$CMAKE_BIN" -S "$DRIVER_DIR" -B "$DRIVER_DIR/build" -DCMAKE_BUILD_TYPE=Release -DVIRTUAL_AUDIO_BUNDLE_ID="com.suhas.SysUtilities"
"$CMAKE_BIN" --build "$DRIVER_DIR/build"

DRIVER_BUNDLE="$DRIVER_DIR/build/SysUtilitiesAudio.driver"
if [[ ! -d "$DRIVER_BUNDLE" ]]; then
  echo "Error: expected $DRIVER_BUNDLE was not produced" >&2
  exit 1
fi
codesign --force --deep --sign - "$DRIVER_BUNDLE"

echo "Built driver: $DRIVER_BUNDLE"
