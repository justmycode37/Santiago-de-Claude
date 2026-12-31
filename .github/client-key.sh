#!/usr/bin/env bash
# Include the exact Rust toolchain, the data embedded in the client, and the platform's build inputs.
# Git tree IDs cover tracked files only, including in a sparse checkout.
set -euo pipefail
{
  rustc -Vv
  git ls-tree HEAD -- .github/client-key.sh engine/rust engine/proto shared/search-*.json data/stations3d \
    shared/{map-glyphs.json,rail-tunnels.txt,open-tracks.txt} data/vehicles3d/{fleet,vehicles}.json \
    apps/ios/Santiago/Resources/Data/Map/ground-{light,dark,satellite}.json apps/ios/Santiago/Resources/Data/Stops/platforms.bin "$@"
} | git hash-object --stdin
