#!/bin/bash
# A new practice run from scratch: layout/again.sh <checkout> [ref]
set -e; cd "$(dirname "$0")/.."; ref="${2:-origin/next}"
git -C "$1" reset -q --hard "$ref"; git -C "$1" clean -fdq -e node_modules -e /apps/web/dist; node layout/move.mjs "$1" --practice --report "${REPORT:-/dev/null}"
