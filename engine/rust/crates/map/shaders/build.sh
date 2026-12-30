#!/bin/sh
# Slang to WGSL, which the crate has in it (src/map.wgsl is checked in, so that a build of the app needs no slangc).
#
#   shaders/build.sh          writes src/map.wgsl
#   shaders/build.sh --check  fails if src/map.wgsl is not what the shaders say
#
# Needs slangc 2026.21 (SLANGC, or in the PATH, or by nix).
set -eu
cd "$(dirname "$0")"
if [ -z "${SLANGC:-}" ]; then
  if command -v slangc >/dev/null; then
    SLANGC=slangc
  else SLANGC="$(nix build --no-link --print-out-paths nixpkgs#shader-slang^out | head -1)/bin/slangc"; fi
fi
out="$(mktemp -d)"
trap 'rm -r "$out"' EXIT
"$SLANGC" map.slang -target wgsl -matrix-layout-column-major -warnings-as-errors all -o "$out/map.wgsl" \
  -entry groundVertex -stage vertex -entry groundFragment -stage fragment \
  -entry photoVertex -stage vertex -entry photoFragment -stage fragment \
  -entry landVertex -stage vertex -entry landFragment -stage fragment \
  -entry shadeVertex -stage vertex -entry shadeFragment -stage fragment \
  -entry signVertex -stage vertex -entry signFragment -stage fragment
if [ "${1:-}" = --check ]; then
  cmp "$out/map.wgsl" ../src/map.wgsl || {
    echo "src/map.wgsl is out of date: run shaders/build.sh" >&2; exit 1
  }
else
  cp "$out/map.wgsl" ../src/map.wgsl
fi
