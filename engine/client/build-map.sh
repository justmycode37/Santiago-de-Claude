#!/usr/bin/env bash
# The map's engine for the browser (docs/map-engine.md), into engine/client/map-program/.
# Needs the wasm-bindgen that `engine/client/build.sh --wants` names. (wasm-opt makes the packed file no smaller.)
set -euo pipefail
cd "$(dirname "$0")/../rust"
want=$(../client/build.sh --wants)
have=$(wasm-bindgen --version 2>/dev/null || true)
if [[ $have != "wasm-bindgen $want" ]]; then
  echo "needs wasm-bindgen $want: cargo install wasm-bindgen-cli --locked --version $want" >&2
  exit 1
fi
cargo rustc --locked -p kante-map --lib --crate-type cdylib --profile map --target wasm32-unknown-unknown
out=../client/map-program tmp=../client/.map-program.$$
trap 'rm -rf "$tmp"' EXIT
wasm-bindgen --target web --no-typescript --out-dir "$tmp" "${CARGO_TARGET_DIR:-target}/wasm32-unknown-unknown/map/kante_map.wasm"
printf '%s\n' '{"type":"module"}' >"$tmp/package.json"
rm -rf "$out" && mv "$tmp" "$out"
gzip -9c "$out/kante_map_bg.wasm" | wc -c | xargs printf 'the map for the browser: %s bytes packed\n'
