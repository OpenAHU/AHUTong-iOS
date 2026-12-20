#!/bin/bash

set -euo pipefail

case "${PLATFORM_NAME:-}" in
  iphoneos)
    rust_target="aarch64-apple-ios"
    ;;
  iphonesimulator)
    if [[ "${CURRENT_ARCH:-arm64}" == "x86_64" ]]; then
      rust_target="x86_64-apple-ios"
    else
      rust_target="aarch64-apple-ios-sim"
    fi
    ;;
  *)
    echo "Unsupported Apple platform: ${PLATFORM_NAME:-unknown}" >&2
    exit 1
    ;;
esac

export CARGO_TARGET_DIR="${DERIVED_FILE_DIR}/rust-target"
rustup target add "$rust_target"
cargo build \
  --manifest-path "$SRCROOT/Vendor/sdk/Cargo.toml" \
  --target "$rust_target" \
  --release --lib --features server

release="$CARGO_TARGET_DIR/$rust_target/release"
bridge="$SRCROOT/scripts/ios-campus-sdk.rs"
library="$release/libahutong_ios.a"
if [[ ! -f "$library" || "$bridge" -nt "$library" || "$release/libahutong_rs.rlib" -nt "$library" || "$0" -nt "$library" ]]; then
  rustc --edition 2024 --target "$rust_target" --crate-type staticlib \
    --extern "ahutong_rs=$release/libahutong_rs.rlib" -L "dependency=$release/deps" -L "dependency=$CARGO_TARGET_DIR/release/deps" \
    -C opt-level=z -C lto=fat -C codegen-units=1 -C panic=abort -C strip=symbols \
    "$bridge" -o "$library"
fi
cp "$library" "$BUILT_PRODUCTS_DIR/libahutong_rs.a"
