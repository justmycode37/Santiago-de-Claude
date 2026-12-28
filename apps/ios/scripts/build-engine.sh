#!/bin/bash
# Builds the team's engine (engine/rust/crates/client) as a library for the iPhone and its simulator: apps/ios/KanteEngine/KanteEngine.xcframework.
# Required for release builds (docs/engine.md). Needs Rust (rustup.rs).
#   apps/ios/scripts/build-engine.sh [target …]     (aarch64-apple-ios-sim: only for the simulator)
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)" engine="$(cd "$(dirname "$0")/../../../engine/rust" && pwd)" out="$here/KanteEngine" name=KanteEngine.xcframework
command -v cargo >/dev/null || . "$HOME/.cargo/env"
export IPHONEOS_DEPLOYMENT_TARGET=26.0
built="${CARGO_TARGET_DIR:-$engine/target}"
targets="${*:-aarch64-apple-ios aarch64-apple-ios-sim}"
rustup target add $targets 2>/dev/null
libs=()
for t in $targets; do
  # Simulator tests and an explicitly requested phone benchmark only.
  features=
  if [ "$t" = aarch64-apple-ios-sim ] || [ "${SANTIAGO_BERN_BENCH:-}" = 1 ]; then features=--features=bern-bench; fi
  (cd "$engine" && cargo rustc --release --locked -p kante-client $features --lib --crate-type staticlib --target "$t" --config 'profile.release.debug=0' --config 'profile.release.strip="debuginfo"')
  libs+=(-library "$built/$t/release/libkante_client.a" -headers "$out/include")
done
new="$(mktemp -d)"
trap 'rm -rf "$new"' EXIT
xcodebuild -create-xcframework "${libs[@]}" -output "$new/$name" >/dev/null
rm -rf "${out:?}/$name"
mv "$new/$name" "$out/$name"
du -sh "$out/$name"
