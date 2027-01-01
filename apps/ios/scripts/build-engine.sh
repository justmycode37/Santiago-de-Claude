#!/bin/bash
# Builds the team's engine (engine/rust/crates/client) as a library for the iPhone and its simulator: apps/ios/KanteEngine/KanteEngine.xcframework.
# Required for release builds (docs/engine.md). Needs Rust (rustup.rs).
#   apps/ios/scripts/build-engine.sh [target …]     (aarch64-apple-ios-sim: only for the simulator; aarch64-apple-ios-macabi: for macOS, where the tests run)
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)" engine="$(cd "$(dirname "$0")/../../../engine/rust" && pwd)" out="$here/KanteEngine" name=KanteEngine.xcframework
node "$here/scripts/generate-proto.mjs"
command -v cargo >/dev/null || . "$HOME/.cargo/env"
export IPHONEOS_DEPLOYMENT_TARGET=26.0
built="${CARGO_TARGET_DIR:-$engine/target}"
targets="${*:-aarch64-apple-ios aarch64-apple-ios-sim}"
rustup target add $targets 2>/dev/null
# (the one for the tests is to be there soon, not to be small)
[ "$targets" != aarch64-apple-ios-macabi ] || export CARGO_PROFILE_RELEASE_LTO=off CARGO_PROFILE_RELEASE_CODEGEN_UNITS=16 CARGO_PROFILE_RELEASE_INCREMENTAL=true
libs=()
for t in $targets; do
  (cd "$engine" && cargo rustc --release --locked -p kante-client --lib --crate-type staticlib --target "$t" --config 'profile.release.debug=0' --config 'profile.release.strip="debuginfo"')
  libs+=(-library "$built/$t/release/libkante_client.a" -headers "$out/include")
done
new="$(mktemp -d)"
trap 'rm -rf "$new"' EXIT
xcodebuild -create-xcframework "${libs[@]}" -output "$new/$name" >/dev/null
rm -rf "${out:?}/$name"
mv "$new/$name" "$out/$name"
du -sh "$out/$name"
