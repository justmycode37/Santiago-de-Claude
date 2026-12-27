#!/bin/bash
# The stops with their platforms for the app, from the web app's platforms.js in the form the site publishes
# (src/platform-pack.ts, gzipped): Santiago/Resources/Data/Stops/platforms.bin.
set -euo pipefail
cd "$(dirname "$0")/../.."
mkdir -p ios/Santiago/Resources/Data/Stops
node scripts/build.mts --pack-platforms > ios/Santiago/Resources/Data/Stops/platforms.bin
ls -l ios/Santiago/Resources/Data/Stops/platforms.bin
