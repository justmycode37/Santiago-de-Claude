#!/usr/bin/env bash
# Prepare a complete local release outside dist so a clean web build can reuse it.
set -euo pipefail
built=$(realpath "${1:-kante/data/built}")
cd "$(dirname "$0")/../engine"
target=${CARGO_TARGET_DIR:-target}
mkdir -p ../data
tmp=$(mktemp -d ../data/.client.XXXXXX)
trap 'rm -rf -- "$tmp"' EXIT
out=$tmp/client
cargo build --locked --release -p kante-client --lib --target wasm32-unknown-unknown
wasm-bindgen --target web --no-typescript --out-dir "$out" "$target/wasm32-unknown-unknown/release/kante_client.wasm"
cargo build --locked --release -p kante-client
"$target/release/kante-client" pack "$built" "$out/transit.bin"
for name in walk search near; do
  "$target/release/kante-client" "$name" "$built" "$out/$name"
done
if [[ -d ../data/client ]]; then mv ../data/client "$tmp/previous"; fi
mv "$out" ../data/client
