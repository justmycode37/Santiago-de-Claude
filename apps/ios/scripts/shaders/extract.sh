#!/bin/bash
# Compiles the app's own Swift shader sources on macOS (without copying any text) and dumps each shader's exact MSL
# text (with string interpolation evaluated) plus its `WorldShaderPack` SHA-256 hash into `<out-dir>/index.json`.
# Usage:
#   apps/ios/scripts/shaders/extract.sh <out-dir>
#   apps/ios/scripts/shaders/extract.sh --check <shaders-dir> <project-yml>
set -euo pipefail
[ $# -ge 1 ] || {
  echo "usage: extract.sh <out-dir> | extract.sh --check <shaders-dir> <project-yml>" >&2; exit 2
}
here="$(cd "$(dirname "$0")" && pwd)"
ios="$(cd "$here/../.." && pwd)"
S="$ios/Santiago"

files=(
  "$here/dump.swift"
  "$S/Map/Model/SignGround.swift"
  "$S/Map/Model/MapBand.swift"
  "$S/Map/Model/MapDolly.swift"
  "$S/Map/Model/MapZoom.swift"
  "$S/Live/Model/LiveGeo.swift"
  "$S/World/Render/WorldShaders.swift"
  "$S/World/Render/WorldShaderPack.swift"
  "$S/World/Render/WorldGPU.swift"
  "$S/World/Render/WorldPart.swift"
  "$S/World/Render/WorldRenderer.swift"
  "$S/World/Render/WorldStages.swift"
  "$S/World/Render/WorldWatch.swift"
  "$S/World/Ground/FlatSight.swift"
  "$S/World/Ground/GroundShader.swift"
  "$S/World/Ground/LandShader.swift"
  "$S/World/Ground/GroundASTC.swift"
  "$S/World/Ground/GroundDrawing.swift"
  "$S/World/Ground/GroundMaker.swift"
  "$S/World/Ground/GroundPicture.swift"
  "$S/World/Ground/LandPart.swift"
  "$S/World/Ground/LandStore.swift"
  "$S/World/Buildings/BuildingShader.swift"
  "$S/World/Buildings/BuildingPart.swift"
  "$S/World/Buildings/BuildingStore.swift"
  "$S/World/Stations/StationShader.swift"
  "$S/World/Stations/StationPart.swift"
  "$S/World/Stations/StationLetters.swift"
  "$S/World/Bridges/BridgeShader.swift"
  "$S/World/Bridges/BridgePart.swift"
  "$S/World/Tunnels/TunnelShader.swift"
  "$S/World/Tunnels/TunnelPart.swift"
  "$S/World/Cableways/CablewayShader.swift"
  "$S/World/Cableways/CablewayPart.swift"
  "$S/World/Landmarks/LandmarkShader.swift"
  "$S/World/Landmarks/LandmarkPart.swift"
  "$S/World/Lines/LineShader.swift"
  "$S/World/Names/NameShader.swift"
  "$S/World/Names/NamePart.swift"
  "$S/World/Names/NameCost.swift"
  "$S/World/Levels/WorldCut.swift"
  "$S/World/Levels/LevelShader.swift"
  "$S/World/Model/Levels/LevelField.swift"
  "$S/World/Model/Levels/LevelTone.swift"
  "$S/World/Nature/TreeShader.swift"
  "$S/World/Nature/TreePart.swift"
  "$S/World/Traffic/TrafficShader.swift"
  "$S/World/Traffic/ModelShader.swift"
)
for f in "$S"/World/Model/*.swift "$S"/World/Model/Stations/*.swift; do
  case "$(basename "$f")" in
    TunnelHeights.swift | CablewayRide.swift | Traffic.swift | NearStreets.swift | LineRide.swift | WorldLines.swift) ;;
    *) files+=("$f") ;;
  esac
done

# Cache the compiled extractor by the hashes of its inputs so repeated check runs are instant.
cache="${TMPDIR:-/tmp}/santiago-shader-extract"
mkdir -p "$cache"
key="$(shasum -a 256 "${files[@]}" | shasum -a 256 | awk '{print $1}')"
bin="$cache/dump-$key"
if [ ! -x "$bin" ]; then
  tmp="$bin.$$"
  swiftc -swift-version 5 -default-isolation MainActor \
    -enable-upcoming-feature NonisolatedNonsendingByDefault \
    -enable-upcoming-feature InferIsolatedConformances \
    -parse-as-library -target arm64-apple-macosx15.0 \
    -sdk "$(xcrun --show-sdk-path --sdk macosx)" \
    -o "$tmp" "${files[@]}"
  mv -f "$tmp" "$bin"
fi

"$bin" "$@"
