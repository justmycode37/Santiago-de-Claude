#!/bin/sh
# Slang to WGSL, which the crate has in it (src/*.wgsl are checked in, so that a build of the app needs no slangc).
#
#   shaders/build.sh          writes src/*.wgsl
#   shaders/build.sh --check  fails if they are not what the shaders say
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
wgsl() {
  name="$1"
  shift
  "$SLANGC" "$name.slang" -target wgsl -matrix-layout-column-major -warnings-as-errors all -o "$out/$name.wgsl" "$@"
}
wgsl map \
  -entry groundVertex -stage vertex -entry groundFragment -stage fragment \
  -entry photoVertex -stage vertex -entry photoFragment -stage fragment \
  -entry shadeVertex -stage vertex -entry shadeFragment -stage fragment \
  -entry signVertex -stage vertex -entry signFragment -stage fragment \
  -entry holeVertex -stage vertex -entry holeFragment -stage fragment
wgsl land -entry landVertex -stage vertex -entry landFragment -stage fragment -entry landDistance -stage fragment
wgsl houses -entry houseVertex -stage vertex -entry houseFragment -stage fragment -entry houseDistance -stage fragment
wgsl landmarks -entry landmarkVertex -stage vertex -entry landmarkFragment -stage fragment -entry landmarkDistance -stage fragment
wgsl trees \
  -entry treeVertex -stage vertex -entry treeFarVertex -stage vertex \
  -entry treeFragment -stage fragment -entry treeDistance -stage fragment \
  -entry treeShadeVertex -stage vertex -entry treeShadeFragment -stage fragment
wgsl cableways \
  -entry boxVertex -stage vertex -entry tubeVertex -stage vertex \
  -entry beamFragment -stage fragment -entry beamDistance -stage fragment \
  -entry fadingFragment -stage fragment -entry fadingDistance -stage fragment \
  -entry ropeVertex -stage vertex -entry ropeFragment -stage fragment
wgsl stations \
  -entry stationVertex -stage vertex -entry stationFragment -stage fragment -entry stationDistance -stage fragment \
  -entry photoStationFragment -stage fragment -entry paneFragment -stage fragment -entry tailFragment -stage fragment -entry glassFragment -stage fragment \
  -entry wellVertex -stage vertex -entry wellFragment -stage fragment -entry wellDistance -stage fragment \
  -entry shadowVertex -stage vertex -entry shadowFragment -stage fragment \
  -entry wireVertex -stage vertex -entry wireFragment -stage fragment \
  -entry wordVertex -stage vertex -entry wordFragment -stage fragment
wgsl levels \
  -entry levelVertex -stage vertex -entry levelFragment -stage fragment -entry levelDistance -stage fragment \
  -entry rimVertex -stage vertex -entry rimFragment -stage fragment -entry rimDistance -stage fragment \
  -entry frontVertex -stage vertex -entry frontFragment -stage fragment -entry paneFragment -stage fragment \
  -entry planeVertex -stage vertex -entry planeFragment -stage fragment -entry planeDistance -stage fragment
wgsl vehicles \
  -entry modelVertex -stage vertex -entry modelFragment -stage fragment -entry modelDistance -stage fragment \
  -entry boxVertex -stage vertex -entry boxFragment -stage fragment -entry boxDistance -stage fragment \
  -entry shadeVertex -stage vertex -entry shadeFragment -stage fragment \
  -entry markVertex -stage vertex -entry markFragment -stage fragment
wgsl dug \
  -entry dugVertex -stage vertex -entry dugFragment -stage fragment -entry dugDistance -stage fragment \
  -entry laidFragment -stage fragment -entry laidDistance -stage fragment
wgsl bridges \
  -entry bridgeVertex -stage vertex -entry bridgeFragment -stage fragment -entry bridgeDistance -stage fragment \
  -entry photoFragment -stage fragment -entry photoDistance -stage fragment \
  -entry laidFragment -stage fragment -entry veilFragment -stage fragment
wgsl viewer \
  -entry viewerVertex -stage vertex -entry viewerFragment -stage fragment -entry viewerDistance -stage fragment \
  -entry paneFragment -stage fragment -entry trainFragment -stage fragment \
  -entry lineVertex -stage vertex -entry lineFragment -stage fragment
for file in "$out"/*.wgsl; do
  name="$(basename "$file")"
  if [ "${1:-}" != --check ]; then
    cp "$file" "../src/$name"
  elif ! cmp "$file" "../src/$name"; then
    echo "src/$name is out of date: run shaders/build.sh" >&2
    exit 1
  fi
done
