#!/bin/bash
# Builds the team's engine (engine/rust/crates/client) as a library for the app: apps/android/engine/<abi>/libkante_client.a,
# which app/src/main/cpp links. Without it the app goes without an engine of its own (docs/engine.md). Needs Rust (rustup.rs).
#   apps/android/tools/build-engine.sh [arm64-v8a] [x86_64]     (both, when none is named)
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)" rust="$(cd "$(dirname "$0")/../../../engine/rust" && pwd)"
command -v cargo >/dev/null || . "$HOME/.cargo/env"
[ $# -gt 0 ] || set -- arm64-v8a x86_64
for abi in "$@"; do
  case "$abi" in
    arm64-v8a) target=aarch64-linux-android ;;
    x86_64) target=x86_64-linux-android ;;
    *)
      echo "no engine for $abi (phones of 32 bits ask the server)" >&2; exit 1
      ;;
  esac
  rustup target add "$target" 2>/dev/null
  (cd "$rust" && cargo rustc --release --locked -p kante-client --lib --crate-type staticlib --target "$target" --config 'profile.release.debug=0' --config 'profile.release.strip="debuginfo"')
  mkdir -p "$here/engine/$abi"
  cp "${CARGO_TARGET_DIR:-$rust/target}/$target/release/libkante_client.a" "$here/engine/$abi/new.a"
  mv "$here/engine/$abi/new.a" "$here/engine/$abi/libkante_client.a"
  du -h "$here/engine/$abi/libkante_client.a"
done
