#!/usr/bin/env bash
# The deploy's guards without a host or a network: bash deploy/test_deploy.sh
#
# - features_kept (deploy.sh): a release that would lose a feature the running engine lists is not switched to
# - border() (kante/scripts/fetch-data.sh): no binary or timetable to cut the countries around with is an error on the
#   engine's host (KANTE_REQUIRE_BORDER), a warning elsewhere
set -euo pipefail
cd "$(dirname "$0")/.."
fails=0
check() { # check <description> <command…>
  local what=$1
  shift
  if "$@"; then echo "ok    $what"; else echo "FAIL  $what"; fails=$((fails + 1)); fi
}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# --- the functions under test, taken from the scripts as they are
# shellcheck disable=SC1090
source <(sed -n '/^lost_features()/,/^}/p; /^features_kept()/,/^}/p' deploy/deploy.sh)
# shellcheck disable=SC1090
source <(sed -n '/^cannot_cut()/,/^}/p; /^border()/,/^}/p' kante/scripts/fetch-data.sh)
declare -F lost_features features_kept cannot_cut border >/dev/null

# --- lost_features
check "nothing lost" [ -z "$(lost_features "match,due,walks-abroad" "walks-abroad,match,due,search-tags")" ]
check "one lost" [ "$(lost_features "match,walks-abroad,search-pictures" "match,search-pictures")" == walks-abroad ]
check "two lost, one a line" [ "$(lost_features "a,b,c" "b" | tr '\n' ' ')" == "a c " ]
check "a feature allowed to go is not lost" [ "$(lost_features "a,b,c" "b" "c")" == a ]
check "allowed, comma- or space-separated" [ -z "$(lost_features "a,b,c" "b" "a, c")" ]
check "no prefix matches (search-tags is not search)" [ "$(lost_features "search-tags" "search-tagsx" "search")" == search-tags ]

# --- features_kept, with the running engine and the new release stubbed
ROOT=$tmp/host
mkdir -p "$ROOT/state" "$tmp/rel/data"
log() { echo "deploy: $*" >>"$tmp/log"; }
meta_field() { sed -n "s/^$1=//p"; }
running_features=""
running_valid_to=2099-12-31
engine_meta() { # the running engine (asked with the new release's probe, $1)
  [[ $1 == "$tmp/rel/kante" ]] || return 1
  [[ -n $running_features ]] || return 1
  printf 'valid_to=%s\ntrips=5\nfeatures=%s\n' "$running_valid_to" "$running_features"
}
new_features() { # the new release's `kante features`
  printf '#!/usr/bin/env bash\n[[ $1 == features && $2 == --data && $3 == %q ]] || exit 9\necho "loading…" >&2\n%s\n' "$tmp/rel/data" "$1" >"$tmp/rel/kante"
  chmod +x "$tmp/rel/kante"
}
kept() { : >"$tmp/log"; features_kept "$tmp/rel" 0123456789abcdef; }

running_features=match,due,walks-abroad,search-pictures
new_features 'echo features=match,due,walks-abroad,search-pictures,search-tags'
check "a release with every feature (and one more) is switched to" kept
check "  and says so" grep -q "0123456 lists every feature" "$tmp/log"
echo old >"$ROOT/state/lost-features"
kept
check "  and clears the state of a refusal before" [ ! -e "$ROOT/state/lost-features" ]

new_features 'echo features=match,due,search-tags'
check "a release without walks-abroad and search-pictures is not switched to" eval '! kept'
check "  an error in the log naming both" grep -q "ERROR: 0123456 lacks features the running engine lists: search-pictures walks-abroad. Not switching" "$tmp/log"
check "  and in the state file (status.sh)" grep -q "0123456 not switched to: it lacks search-pictures walks-abroad" "$ROOT/state/lost-features"

KANTE_ALLOW_LOST_FEATURES="walks-abroad search-pictures"
check "unless KANTE_ALLOW_LOST_FEATURES names them" kept
unset KANTE_ALLOW_LOST_FEATURES

running_valid_to=$(date +%F)
check "a running engine whose timetable ends today: switched to all the same" kept
check "  with an error" grep -q "ERROR: 0123456 lacks .*Switching to it all the same: the running engine's timetable ends" "$tmp/log"
check "  kept in the state file" grep -q "switched to without search-pictures walks-abroad" "$ROOT/state/lost-features"
running_valid_to=2099-12-31

running_features=""
check "a running engine that does not answer: nothing to lose" kept

running_features=match
new_features 'exit 1'
check "a release whose data does not load is not switched to" eval '! kept'
check "  and the log says why" grep -q "data does not load" "$tmp/log"
new_features 'echo nothing'
check "  nor one that prints no features" eval '! kept'

# --- border(): the countries around cannot be cut
RAW=$tmp/raw
UA=test
BORDER_REGIONS=()
mkdir -p "$RAW/gtfs"
border_rc() { (border) >/dev/null 2>"$tmp/err" && echo 0 || echo $?; }
export KANTE_BIN=$tmp/no-such-kante
check "no binary, on a development machine: a warning" [ "$(border_rc)" == 0 ]
check "  that says so" grep -q "warning: no kante binary" "$tmp/err"
check "no binary, on the host (KANTE_REQUIRE_BORDER): an error" [ "$(KANTE_REQUIRE_BORDER=1 border_rc)" == 1 ]
check "  that says so" grep -q "error: no kante binary" "$tmp/err"
printf '#!/bin/sh\n' >"$tmp/kante" && chmod +x "$tmp/kante"
export KANTE_BIN=$tmp/kante
check "no timetable, on a development machine: a warning" [ "$(border_rc)" == 0 ]
check "no timetable, on the host: an error" [ "$(KANTE_REQUIRE_BORDER=1 border_rc)" == 1 ]
check "  that says so" grep -q "error: no timetable" "$tmp/err"
echo zip >"$RAW/gtfs/gtfs.zip"
check "a binary and a timetable (no regions to fetch): fine on the host" [ "$(KANTE_REQUIRE_BORDER=1 border_rc)" == 0 ]

if ((fails)); then
  echo "$fails failed"
  exit 1
fi
echo "all passed"
