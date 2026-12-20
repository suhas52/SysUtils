#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
DENOISER_DIR="$ROOT_DIR/Vendor/SottoDenoiser"
DRIVER_DIR="$ROOT_DIR/Vendor/SottoDriver"

CARGO_BIN="$(command -v cargo || true)"
if [[ -z "$CARGO_BIN" ]]; then
  CARGO_BIN="$(ls -d "$HOME"/.rustup/toolchains/stable-*/bin/cargo 2>/dev/null | head -1 || true)"
fi
if [[ -z "$CARGO_BIN" ]]; then
  echo "Error: cargo not found. Install Rust via https://rustup.rs" >&2
  exit 1
fi

CMAKE_BIN="$(command -v cmake || true)"
if [[ -z "$CMAKE_BIN" ]]; then
  echo "Error: cmake not found." >&2
  exit 1
fi

echo "Building Sotto DeepFilterNet3 denoiser dylib..."
(cd "$DENOISER_DIR" && "$CARGO_BIN" build --release)
DYLIB_PATH="$DENOISER_DIR/target/release/libsotto_denoiser.dylib"
if [[ ! -f "$DYLIB_PATH" ]]; then
  echo "Error: expected $DYLIB_PATH was not produced" >&2
  exit 1
fi
install_name_tool -id "@rpath/libsotto_denoiser.dylib" "$DYLIB_PATH"

echo "Building SottoAudio.driver (authorized for com.suhas.RaycastLike)..."
"$CMAKE_BIN" -S "$DRIVER_DIR" -B "$DRIVER_DIR/build" -DCMAKE_BUILD_TYPE=Release -DSOTTO_BUNDLE_ID="com.suhas.RaycastLike"
"$CMAKE_BIN" --build "$DRIVER_DIR/build"

DRIVER_BUNDLE="$DRIVER_DIR/build/SottoAudio.driver"
if [[ ! -d "$DRIVER_BUNDLE" ]]; then
  echo "Error: expected $DRIVER_BUNDLE was not produced" >&2
  exit 1
fi
codesign --force --deep --sign - "$DRIVER_BUNDLE"

echo "Built denoiser: $DYLIB_PATH"
echo "Built driver:   $DRIVER_BUNDLE"
