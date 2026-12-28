#!/bin/bash
# A new practice run from scratch, in a checkout that is only for that: layout/again.sh <checkout> [ref]
set -e; cd "$(dirname "$0")/.."; ref="${2:-origin/next}"
[ "$(git -C "$1" branch --show-current)" = t3/new-layout-practice ] || { echo "only in a checkout of the branch t3/new-layout-practice: everything git does not know there is deleted" >&2; exit 1; }
git -C "$1" reset -q --hard "$ref"; git -C "$1" clean -fdq -e node_modules -e /apps/web/dist; node layout/move.mjs "$1" --practice --report "${REPORT:-/dev/null}"
