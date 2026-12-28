#!/bin/bash
# Release check: verifies `project.yml` matches `WorldShaderPack.minimumIOS`, every current 3D world shader library
# is present in the bundled `.metallib` packs for both `iphoneos` and `iphonesimulator`, and no stale or corrupt
# `.metallib` files remain. Needs no Metal toolchain.
# Usage: apps/ios/scripts/shaders/check.sh [shaders-dir]
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
ios="$(cd "$here/../.." && pwd)"
dest="${1:-$ios/Santiago/Resources/Shaders}"

exec "$here/extract.sh" --check "$dest" "$ios/project.yml"
