#!/bin/bash
# The engine for the iPhone's tests, made on a computer that is no Mac. Soon there, and not as small and quick as the release's, which takes most of its time for that.
#   rust-for-mac.sh aarch64-apple-darwin <file>         the rules for the logic tests, a .dylib
#   rust-for-mac.sh aarch64-apple-ios[-macabi] <file>   the whole library for the app, a .a (-macabi: the app on a Mac)
set -euo pipefail
target=$1 to="$(realpath -m "$2")"
cd "$(dirname "$0")/../../../engine/rust"
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$PWD/target}" IPHONEOS_DEPLOYMENT_TARGET=26.0
export CARGO_PROFILE_RELEASE_DEBUG=0 CARGO_PROFILE_RELEASE_LTO=off CARGO_PROFILE_RELEASE_CODEGEN_UNITS=16
rustup target list --installed | grep -qx "$target" || rustup target add "$target"
if [ "$target" = aarch64-apple-darwin ]; then
  # What it calls of the system is looked for as it is loaded, so that no SDK is needed here: these stubs only name the libraries.
  sdk="$CARGO_TARGET_DIR/mac-sdk"
  mkdir -p "$sdk/usr/lib"
  for l in System c m iconv; do
    name=/usr/lib/libSystem.B.dylib
    [ $l != iconv ] || name=/usr/lib/libiconv.2.dylib
    printf -- "--- !tapi-tbd\ntbd-version: 4\ntargets: [ arm64-macos ]\ninstall-name: '%s'\n...\n" $name >"$sdk/usr/lib/lib$l.tbd"
  done
  host="$(rustc -vV | sed -n 's/^host: //p')"
  SDKROOT="$sdk" CARGO_TARGET_AARCH64_APPLE_DARWIN_LINKER="$(rustc --print sysroot)/lib/rustlib/$host/bin/rust-lld" \
    CARGO_TARGET_AARCH64_APPLE_DARWIN_RUSTFLAGS="-Clinker-flavor=ld64.lld -Clink-arg=-syslibroot -Clink-arg=$sdk -Clink-arg=-platform_version -Clink-arg=macos -Clink-arg=15.0 -Clink-arg=15.0 -Clink-arg=-undefined -Clink-arg=dynamic_lookup" \
    cargo build --release --locked --target "$target" -p kante-rules --example library
  cp "$CARGO_TARGET_DIR/$target/release/examples/liblibrary.dylib" "$to"
else
  cargo rustc --release --locked --target "$target" -p kante-client --lib --crate-type staticlib
  cp "$CARGO_TARGET_DIR/$target/release/libkante_client.a" "$to"
fi
