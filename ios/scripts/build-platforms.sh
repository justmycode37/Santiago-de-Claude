#!/bin/bash
# The stops with their platforms for the app, from the web app's platforms.js in packed PLF3 form
# (binary core header + lazy separately-compressed detail): Santiago/Resources/Data/Stops/platforms.bin.
set -euo pipefail
cd "$(dirname "$0")/../.."
mkdir -p ios/Santiago/Resources/Data/Stops
tmp="$(mktemp)"
trap 'rm -f "$tmp"' EXIT
node scripts/build.mts --pack-platforms > "$tmp"
node ios/scripts/pack-platforms.mjs "$tmp" ios/Santiago/Resources/Data/Stops/platforms.bin
ls -l ios/Santiago/Resources/Data/Stops/platforms.bin
