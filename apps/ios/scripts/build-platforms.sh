#!/bin/bash
# The stops with their platforms for the app, from the web app's data/stops/platforms.js in the form the site publishes
# (apps/web/src/platform-pack.ts, gzipped): Santiago/Resources/Data/Stops/platforms.bin.
set -euo pipefail
cd "$(dirname "$0")/../../.."
mkdir -p apps/ios/Santiago/Resources/Data/Stops
node apps/web/scripts/build.mts --pack-platforms > apps/ios/Santiago/Resources/Data/Stops/platforms.bin
ls -l apps/ios/Santiago/Resources/Data/Stops/platforms.bin
