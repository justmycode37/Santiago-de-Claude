#!/usr/bin/env bash
# The engine's program for the browser, into engine/client/program/, from where the site's build takes it (README.md).
set -euo pipefail
cd "$(dirname "$0")/../rust"
want=$(sed -n '/^name = "wasm-bindgen"$/{n;s/^version = "\(.*\)"$/\1/p}' Cargo.lock)
[[ ${1:-} != --wants ]] || {
  echo "$want"; exit
}
have=$(wasm-bindgen --version 2>/dev/null || true)
if [[ $have != "wasm-bindgen $want" ]]; then
  echo "needs wasm-bindgen $want: cargo install wasm-bindgen-cli --locked --version $want" >&2
  exit 1
fi
# The browser engine requires WebAssembly SIMD.
RUSTFLAGS="-C target-feature=+simd128" cargo build --locked --release -p kante-client --lib --target wasm32-unknown-unknown
out=../client/program tmp=../client/.program.$$
trap 'rm -rf "$tmp"' EXIT
wasm-bindgen --target web --no-typescript --out-dir "$tmp" "${CARGO_TARGET_DIR:-target}/wasm32-unknown-unknown/release/kante_client.wasm"
# The browser and the Node evaluation tools load the same ES module.
printf '%s\n' '{"type":"module"}' >"$tmp/package.json"
rm -rf "$out" && mv "$tmp" "$out"
[[ -s ../client/program/kante_client_bg.wasm ]] || {
  echo "no engine/client/program/kante_client_bg.wasm was made" >&2; exit 1
}
# The website consumes both programs. Keep their generated bindings in lockstep.
../client/build-map.sh
