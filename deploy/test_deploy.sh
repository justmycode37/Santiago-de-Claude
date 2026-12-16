#!/usr/bin/env bash
# The deploy's guards without a host or a network: bash deploy/test_deploy.sh
#
# - features_kept (deploy.sh): a release that would lose a feature the running engine lists is not switched to (but
#   for search-pictures, a warning)
# - recover_attempt (deploy.sh): a deploy that was killed is cleaned up after and tried again once
# - roll_back (deploy.sh): a release that does not come up goes back to the one before; with none, `current` never
#   points at a folder that is gone
# - link_shares (deploy.sh): moving the shared journeys out of a release loses none the engine writes meanwhile
# - config.env (deploy.sh, refresh-data.sh): what it sets reaches fetch-data.sh
# - pack_release, unpack_release (deploy.sh): the caches of the release before are packed while nothing runs from it,
#   and unpacked whole before one does, also after a run cut short
# - colour_lists (deploy.sh): Switzerland's line colours are put where the build reads it, copied only when they
#   differ; a checkout from before them does nothing; a list that cannot be put in place fails the build
# - regions (deploy.sh, refresh-data.sh, status.sh): KANTE_REGIONS=ch,de,at fetches missing DE/AT data, validates
#   all enabled regions in healthy(), scales wikidata timeout, refreshes DE/AT feeds/DEM/Wikidata, and shows regions=
# - border() (kante/scripts/fetch-data.sh): no binary or timetable to cut the countries around with is an error on the
#   engine's host (KANTE_REQUIRE_BORDER), a warning elsewhere
set -euo pipefail
cd "$(dirname "$0")/.."
export MSYS=winsymlinks:nativestrict # (Git Bash on Windows: real symlinks, as `current` is one, not copies)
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
source <(sed -n '/^region_data()/,/^}/p; /^wikidata()/,/^}/p; /^lost_features()/,/^}/p; /^features_kept()/,/^}/p; /^attempt_write()/,/^}/p; /^end_attempt()/p; /^recover_attempt()/,/^}/p; /^roll_back()/,/^}/p; /^link_shares()/,/^}/p; /^colour_lists()/,/^}/p; /^pack_release()/,/^}/p; /^unpack_release()/,/^}/p' deploy/deploy.sh)
# shellcheck disable=SC1090
source <(sed -n '/^cannot_cut()/,/^}/p; /^border()/,/^}/p' kante/scripts/fetch-data.sh)
declare -F region_data wikidata lost_features features_kept attempt_write end_attempt recover_attempt roll_back link_shares colour_lists pack_release unpack_release cannot_cut border >/dev/null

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

new_features 'echo features=match,due,walks-abroad,search-tags'
check "a release without search-pictures alone (Wikidata down) is switched to" kept
check "  with a warning in the log" grep -q "warning: 0123456 lacks search-pictures, which the running engine lists. Switching to it all the same" "$tmp/log"
# shellcheck disable=SC2016 # (expanded by eval)
check "  and no error" eval '! grep -q ERROR "$tmp/log"'
check "  and the warning in the state file (status.sh)" grep -q "0123456 switched to without search-pictures (a warning" "$ROOT/state/lost-features"
new_features 'echo features=match,walks-abroad,search-tags'
check "a release without search-pictures and due is not switched to" eval '! kept'
check "  an error naming both" grep -q "ERROR: 0123456 lacks features the running engine lists: due search-pictures. Not switching" "$tmp/log"
new_features 'echo features=match,due,search-tags'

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

# --- recover_attempt: a deploy killed while it built or switched (`current` is a symlink: skipped where none can be
# made, as on Windows without the right to)
if ln -s "$tmp" "$tmp/symlink" 2>/dev/null && [[ -L $tmp/symlink ]]; then
healthy_now=1
# shellcheck disable=SC2329 # (called by recover_attempt)
healthy() { ((healthy_now)); }
# shellcheck disable=SC2329
systemctl() { echo "systemctl $*" >>"$tmp/log"; }
mkdir -p "$ROOT/releases/old" "$ROOT/releases/new"
attempt() { # attempt <commit> <release> <try> <phase> [current]: a run killed with this marker; `current` points at [current]
  mkdir -p "$ROOT/releases/old"
  [[ -n $2 ]] && mkdir -p "$2"
  ln -sfn "${5:-$ROOT/releases/old}" "$ROOT/current"
  rm -f "$ROOT/state/tree"
  attempt_write "$1" "$2" "$ROOT/releases/old" "tree-of-$1" "$3" "$4"
}
recover() { : >"$tmp/log"; retry=x; recover_attempt "$@"; }
new_rel=$ROOT/releases/new

recover aaaaaaa
check "no marker: nothing to recover, no retry" [ "$retry" == 0 ]

attempt aaaaaaa1 "$new_rel" 1 build
recover aaaaaaa1
check "killed while building: tried again" [ "$retry" == 1 ]
check "  the partial release folder removed" [ ! -e "$new_rel" ]
check "  the running release kept" [ "$(readlink "$ROOT/current")" == "$ROOT/releases/old" ]
check "  the marker says this is the second try" grep -qx "try=2" "$ROOT/state/attempt"
attempt aaaaaaa1 "$new_rel" 2 build
recover aaaaaaa1
check "killed while building a second time: not tried again" [ "$retry" == 0 ]
check "  with an error" grep -q "error: the deploy of aaaaaaa was cut short twice" "$tmp/log"
check "  the folder removed and the marker gone" [ ! -e "$new_rel" -a ! -e "$ROOT/state/attempt" ]

attempt aaaaaaa1 "$new_rel" 1 build
recover bbbbbbb2
check "killed while building, origin moved on: not tried again (the new commit is built anyway)" [ "$retry" == 0 ]
check "  the folder removed and the marker gone" [ ! -e "$new_rel" -a ! -e "$ROOT/state/attempt" ]

attempt aaaaaaa1 "$new_rel" 1 switch
recover aaaaaaa1
check "killed in the switch, before current was changed: tried again" [ "$retry" == 1 ]
check "  the release folder removed" [ ! -e "$new_rel" ]

healthy_now=1
attempt aaaaaaa1 "$new_rel" 1 switch "$new_rel"
recover aaaaaaa1
check "killed after the switch, the engine healthy: the release stays" [ "$(readlink "$ROOT/current")" == "$new_rel" -a -d "$new_rel" ]
check "  restarted to be sure it runs the new release" grep -q "systemctl --user restart kante-engine.service" "$tmp/log"
check "  its tree recorded, no retry, the marker gone" [ "$(cat "$ROOT/state/tree")" == tree-of-aaaaaaa1 -a "$retry" == 0 -a ! -e "$ROOT/state/attempt" ]

healthy_now=0
attempt aaaaaaa1 "$new_rel" 1 switch "$new_rel"
recover aaaaaaa1
check "killed after the switch, the engine not healthy: back to the release before" [ "$(readlink "$ROOT/current")" == "$ROOT/releases/old" ]
check "  the new release removed, no retry, the marker gone" [ ! -e "$new_rel" -a "$retry" == 0 -a ! -e "$ROOT/state/attempt" ]
check "  and the log says so" grep -q "went back to old" "$tmp/log"

attempt aaaaaaa1 "$new_rel" 1 rollback "$new_rel"
recover aaaaaaa1
check "killed while going back: goes back, not tried again" [ "$(readlink "$ROOT/current")" == "$ROOT/releases/old" -a ! -e "$new_rel" -a "$retry" == 0 ]

healthy_now=0
mkdir -p "$new_rel"
ln -sfn "$new_rel" "$ROOT/current"
rm -f "$ROOT/state/attempt"
echo aaaaaaa1 >"$new_rel/COMMIT"
echo tree-before >"$ROOT/state/tree"
attempt_write aaaaaaa1 "$new_rel" "" tree-of-aaaaaaa1 1 switch
recover aaaaaaa1
check "killed after the switch of a first release, not healthy: it stays (nothing to go back to)" [ "$(readlink "$ROOT/current")" == "$new_rel" -a -d "$new_rel" -a ! -e "$ROOT/state/attempt" ]
check "  its COMMIT dropped, so the next commit builds again" [ ! -e "$new_rel/COMMIT" ]
check "  and the tree recorded before it, so one that puts the engine back as it was builds too" [ ! -e "$ROOT/state/tree" ]

# --- roll_back: the release just switched to does not come up
: >"$tmp/log"
mkdir -p "$ROOT/releases/old" "$new_rel"
ln -sfn "$new_rel" "$ROOT/current"
roll_back "$new_rel" "$ROOT/releases/old"
check "not healthy: back to the release before, the new one removed" [ "$(readlink "$ROOT/current")" == "$ROOT/releases/old" -a ! -e "$new_rel" ]
mkdir -p "$new_rel"
ln -sfn "$new_rel" "$ROOT/current"
echo aaaaaaa1 >"$new_rel/COMMIT"
echo tree-before >"$ROOT/state/tree"
roll_back "$new_rel" ""
check "not healthy, no release before (the first): kept, current not left pointing at nothing" [ "$(readlink "$ROOT/current")" == "$new_rel" -a -d "$new_rel" ]
check "  its COMMIT dropped, so a later commit that leaves the engine as it is still builds" [ ! -e "$new_rel/COMMIT" ]
check "  and the tree recorded before it, so one that puts the engine back to that tree builds too" [ ! -e "$ROOT/state/tree" ]
check "  with an error" grep -q "error: no release to go back to" "$tmp/log"
ln -sfn "$new_rel" "$ROOT/current"
roll_back "$new_rel" "$ROOT/releases/gone"
check "not healthy, the release before gone: kept" [ "$(readlink "$ROOT/current")" == "$new_rel" -a -d "$new_rel" ]
healthy_now=1

# --- link_shares: a release from before the shares lived outside it, the engine writing one while they are moved
rm -rf "$ROOT/shares" "$new_rel"
mkdir -p "$new_rel/data/shares/ab"
echo old >"$new_rel/data/shares/ab/old.json"
ln -sfn "$new_rel" "$ROOT/current"
# shellcheck disable=SC2329 # (called by link_shares)
cp() { command cp "$@" && if [[ ! -e $tmp/wrote ]]; then : >"$tmp/wrote"; echo late >"$new_rel/data/shares/ab/late.json"; fi; }
link_shares
unset -f cp
check "the shares moved out of the release, the link made" [ -L "$new_rel/data/shares" -a "$(readlink "$new_rel/data/shares")" == "$ROOT/shares" ]
check "  the one there was kept" [ "$(cat "$ROOT/shares/ab/old.json")" == old ]
check "  and the one written while they were moved" [ "$(cat "$ROOT/shares/ab/late.json" 2>/dev/null)" == late ]
check "  nothing left beside the link" [ -z "$(find "$new_rel/data" -mindepth 1 -maxdepth 1 -name '.shares.*')" ]
mkdir -p "$new_rel/data/.shares.cut/shares/cd"
echo stranded >"$new_rel/data/.shares.cut/shares/cd/stranded.json"
link_shares
check "a move cut short before (shares left beside the link): merged on the next run" [ "$(cat "$ROOT/shares/cd/stranded.json" 2>/dev/null)" == stranded -a ! -e "$new_rel/data/.shares.cut" ]
healthy_now=1
unset -f systemctl healthy
else
  echo "skip  recover_attempt: no symlinks here"
fi

# --- pack_release / unpack_release: the caches of the release before, packed while nothing runs from it
if command -v xz >/dev/null && ln -s "$tmp" "$tmp/symlink2" 2>/dev/null && [[ -L $tmp/symlink2 ]]; then
prel=$ROOT/releases/packed
built=$prel/data/built
mkdir -p "$built" "$ROOT/releases/running/data/built"
head -c 300000 /dev/urandom >"$built/a.bin"
printf 'x%.0s' {1..5000} >"$built/b.bin"
cp "$built/a.bin" "$tmp/a.orig"
cp "$built/b.bin" "$tmp/b.orig"
touch -d '2026-01-02 03:04:05.123456789' "$built/a.bin"
stamp() { stat -c %y "$1"; }
stamp_a=$(stamp "$built/a.bin")
echo keep >"$ROOT/releases/running/data/built/c.bin"
ln -sfn "$ROOT/releases/running" "$ROOT/current"
: >"$tmp/log"
pack_release "$ROOT/releases/running"
check "the running release is not packed" [ -f "$ROOT/releases/running/data/built/c.bin" -a ! -e "$ROOT/releases/running/data/built/c.bin.xz" ]
pack_release "$prel"
check "the release before: packed" [ -f "$built/a.bin.xz" -a -f "$built/b.bin.xz" -a ! -e "$built/a.bin" -a ! -e "$built/b.bin" ]
check "  smaller" [ "$(stat -c %s "$built/b.bin.xz")" -lt 5000 ]
check "  keeping the time" [ "$(stamp "$built/a.bin.xz")" == "$stamp_a" ]
cp "$built/b.bin.xz" "$tmp/b.xz"
unpack_release "$prel"
check "unpacked: the files as they were" cmp -s "$built/a.bin" "$tmp/a.orig"
check "  both" cmp -s "$built/b.bin" "$tmp/b.orig"
check "  to the nanosecond (the manifest compares it)" [ "$(stamp "$built/a.bin")" == "$stamp_a" ]
check "  nothing packed left" [ "$(ls "$built" | tr '\n' ' ')" == "a.bin b.bin " ]
# cut short: a packed copy beside the original, and a part file
cp "$tmp/b.xz" "$built/b.bin.xz"
echo half >"$built/a.bin.xz.part"
unpack_release "$prel"
check "cut short while packing: the original kept, the rest removed" [ "$(ls "$built" | tr '\n' ' ')" == "a.bin b.bin " ]
check "  unchanged" cmp -s "$built/b.bin" "$tmp/b.orig"
rm -f "$built/b.bin" && cp "$tmp/b.xz" "$built/b.bin.xz" && echo half >"$built/b.bin.part"
unpack_release "$prel"
check "cut short while unpacking: unpacked again" cmp -s "$built/b.bin" "$tmp/b.orig"
echo broken >"$built/d.bin.xz"
check "a file that does not unpack: an error" eval '! unpack_release "$prel"'
check "  that says so" grep -q "error: could not unpack .*d.bin.xz" "$tmp/log"
check "  and leaves no part file" [ ! -e "$built/d.bin.part" ]
rm -f "$built/d.bin.xz"
# going back after a deploy cut short unpacks the release gone back to
pack_release "$prel"
healthy() { true; }
systemctl() { :; }
attempt_write aaaaaaa1 "$ROOT/releases/running" "$prel" tree 1 rollback
recover_attempt aaaaaaa1
check "killed while going back: the release gone back to is unpacked" [ "$(ls "$built" | tr '\n' ' ')" == "a.bin b.bin " -a "$(readlink "$ROOT/current")" == "$prel" ]
unset -f systemctl healthy
else
  echo "skip  pack_release: no xz or no symlinks here"
fi

# --- config.env: what it sets is exported, so fetch-data.sh (a child) reads it too
mkdir -p "$tmp/cfg"
echo KANTE_GTFS_AHEAD_DAYS=7 >"$tmp/cfg/config.env"
for f in deploy/deploy.sh deploy/refresh-data.sh; do
  line=$(grep -m1 '\. "$ROOT/config.env"' "$f")
  check "$f exports what config.env sets" [ "$(ROOT=$tmp/cfg bash -c "$line"'; bash -c "echo \${KANTE_GTFS_AHEAD_DAYS:-}"')" == 7 ]
done

echo KANTE_GTFS_DATASET=timetable-2030-gtfs2020 >"$tmp/cfg/config.env"
line=$(grep -m1 '^want=' deploy/refresh-data.sh)
check "refresh-data.sh wants the dataset config.env names (else it rebuilds every night)" [ "$(KANTE_GTFS_DATASET=timetable-2030-gtfs2020 bash -c "repo=.; $line"'; echo "$want"')" == timetable-2030-gtfs2020 ]

# --- colour_lists: Switzerland's line colours, by fetch-data.sh --colours, in a checkout of its own (run from it)
co=$tmp/checkout
mkdir -p "$co/kante/scripts" "$co/tools"
cp kante/scripts/fetch-data.sh "$co/kante/scripts/"
printf 'sbb\tS3\t3971B8\n' >"$co/tools/line-colors.tsv"
ROOT=$tmp/host
mkdir -p "$ROOT/raw"
lists() { (cd "$co" && colour_lists) >"$tmp/log" 2>&1; }
check "the list put where the build reads it" lists
check "  as it is" cmp -s "$co/tools/line-colors.tsv" "$ROOT/raw/colours/ch-lines.tsv"
touch -d '2020-01-01' "$ROOT/raw/colours/ch-lines.tsv"
check "an unchanged list: left as it is (no new build)" lists
check "  its time kept" [ "$(date -r "$ROOT/raw/colours/ch-lines.tsv" +%Y)" == 2020 ]
printf 'sbb\tS3\t000000\n' >"$co/tools/line-colors.tsv"
check "a new list: put" lists
check "  as it is" cmp -s "$co/tools/line-colors.tsv" "$ROOT/raw/colours/ch-lines.tsv"
rm -rf "$ROOT/raw/colours"
mkdir -p "$ROOT/raw/colours/ch-lines.tsv"
check "a list that cannot be put in place: the build fails" eval '! lists'
check "  and the log says why" grep -q "error: Switzerland's line colours could not be put" "$tmp/log"
rm -rf "$ROOT/raw/colours"
grep -v -- '--colours' kante/scripts/fetch-data.sh >"$co/kante/scripts/fetch-data.sh"
check "a checkout from before the list: nothing to do" lists
check "  nothing put" [ ! -e "$ROOT/raw/colours" ]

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

# --- region_data & wikidata (deploy.sh): KANTE_REGIONS=ch,de,at
co=$tmp/co-regions
mkdir -p "$co/kante/scripts" "$tmp/rhost/raw" "$tmp/rhost/secrets"
cat >"$co/kante/scripts/fetch-data.sh" <<'EOF'
#!/usr/bin/env bash
# KANTE_REGIONS --wikidata
printf 'args=%s regions=%s secrets=%s req=%s mvo=%s bin=%s\n' \
  "$*" "${KANTE_REGIONS:-}" "${KANTE_SECRETS:-}" "${KANTE_REQUIRE_REGIONS:-}" "${KANTE_MVO_USER:-}" "${KANTE_BIN:-}" >>"$LOG_FILE"
exit "${FAIL_FETCH:-0}"
EOF
chmod +x "$co/kante/scripts/fetch-data.sh"
ROOT=$tmp/rhost
LOG_FILE=$tmp/fetch.log
export LOG_FILE
run_rd() { (cd "$co" && region_data /fake/kante); }
: >"$LOG_FILE"
check "region_data skips fetch for ch-only" eval 'KANTE_REGIONS=ch run_rd'
check "  no fetch called" [ ! -s "$LOG_FILE" ]
check "region_data fetches missing de/at data" eval 'KANTE_REGIONS=ch,de,at KANTE_MVO_USER=alice run_rd'
check "  passes regions, secrets, MVO env, require flag" grep -q "regions=ch,de,at secrets=$ROOT/secrets req=1 mvo=alice bin=/fake/kante" "$LOG_FILE"
check "region_data fails when fetch-data.sh fails" eval '! FAIL_FETCH=1 KANTE_REGIONS=ch,de,at run_rd'
mkdir -p "$ROOT/raw/de/gtfs" "$ROOT/raw/de/osm" "$ROOT/raw/at/gtfs" "$ROOT/raw/at/osm"
echo z >"$ROOT/raw/de/gtfs/delfi.zip"; echo p >"$ROOT/raw/de/osm/germany-latest.osm.pbf"
echo z >"$ROOT/raw/at/gtfs/mvo-rail.zip"; echo p >"$ROOT/raw/at/osm/austria-latest.osm.pbf"
: >"$LOG_FILE"
check "region_data skips fetch once de/at data exists" eval 'KANTE_REGIONS=ch,de,at run_rd'
check "  no fetch called when present" [ ! -s "$LOG_FILE" ]
: >"$LOG_FILE"
(cd "$co" && timeout() { echo "timeout=$1" >>"$LOG_FILE"; shift; "$@"; } && KANTE_REGIONS=ch,de,at wikidata /fake/rel)
check "wikidata passes KANTE_REGIONS=ch,de,at" grep -q "args=--wikidata regions=ch,de,at" "$LOG_FILE"
check "  and scales timeout for 3 regions (2100s)" grep -q "^timeout=2100$" "$LOG_FILE"

# --- healthy (deploy.sh): validates ch, ch,de,at, and rollback regions
# shellcheck disable=SC1090
source <(sed -n '/^healthy()/,/^}/p' deploy/deploy.sh)
sleep() { :; }
systemctl() { echo 3; } # fail fast on first unsuccessful probe
mock_meta=""
mock_search_zero=""
meta() { printf '%s\n' "$mock_meta"; }
engine_search() { echo "$1" >>"$tmp/searches"; [[ " $mock_search_zero " == *" $1 "* ]] && echo "results=0" || echo "results=2"; }
mock_meta=$'trips=10\nvalid_to=2099-12-31'
: >"$tmp/searches"
check "healthy (ch) passes with Bern" eval 'KANTE_REGIONS=ch healthy'
mock_meta=$'trips=10\nvalid_to=2099-12-31\nregions=ch,de,at'
: >"$tmp/searches"
check "healthy (ch,de,at) passes with all three regions" eval 'KANTE_REGIONS=ch,de,at healthy'
check "  searched Bern, Berlin, Wien" [ "$(tr '\n' ' ' <"$tmp/searches")" == "Bern Berlin Wien " ]
mock_meta=$'trips=10\nvalid_to=2099-12-31\nregions=ch,de'
check "healthy (ch,de,at) fails when GetMeta omits at" eval '! KANTE_REGIONS=ch,de,at healthy'
mock_meta=$'trips=10\nvalid_to=2099-12-31'
mock_search_zero="Wien"
check "healthy (ch,de,at) fails when Wien search returns 0" eval '! KANTE_REGIONS=ch,de,at healthy'
check "healthy ch (rollback to old release) passes while KANTE_REGIONS=ch,de,at" eval 'KANTE_REGIONS=ch,de,at healthy ch'
unset -f sleep systemctl meta engine_search

# --- refresh-data.sh & status.sh with KANTE_REGIONS=ch,de,at
rf_home=$tmp/rf-home
rf_root=$rf_home/kante-host
mkdir -p "$rf_root/repo/kante/scripts" "$rf_root/repo/deploy" "$rf_root/repo/livemap/measure" \
  "$rf_root/current" "$rf_root/raw/dem" "$rf_root/raw/gtfs" "$rf_root/secrets" "$rf_root/state" "$rf_root/profiles"
printf 'KANTE_REGIONS=ch,de,at\nKANTE_MVO_TOKEN=tok123\n' >"$rf_root/config.env"
echo "https://example.invalid/ch.tif" >"$rf_root/raw/dem/URL"
echo "hostname: kante.example.test" >"$rf_root/cloudflared.yml"
echo "timetable-2026-gtfs2020" >"$rf_root/current/DATASET"
cat >"$rf_root/current/kante" <<'EOF'
#!/usr/bin/env bash
if [[ ${1:-} != probe ]]; then echo "usage: kante probe"; exit 1; fi
printf 'valid_from=2026-01-01\nvalid_to=2099-12-31\ntrips=10\nsloped_edges=5000000\nfeatures=match,holidays\n'
[[ -n ${MOCK_NO_REGIONS:-} ]] || echo "regions=ch,de,at"
EOF
cat >"$rf_root/repo/kante/scripts/fetch-data.sh" <<'EOF'
#!/usr/bin/env bash
# --wikidata --occupancy dem/URL
timetable_year() { echo 2026; }
printf 'args=%s regions=%s secrets=%s mvo=%s\n' "$*" "${KANTE_REGIONS:-}" "${KANTE_SECRETS:-}" "${KANTE_MVO_TOKEN:-}" >>"$RF_LOG"
EOF
cat >"$rf_root/repo/deploy/deploy.sh" <<'EOF'
#!/usr/bin/env bash
printf 'deploy=%s regions=%s\n' "$*" "${KANTE_REGIONS:-}" >>"$RF_LOG"
EOF
chmod +x "$rf_root/current/kante" "$rf_root/repo/kante/scripts/fetch-data.sh" "$rf_root/repo/deploy/deploy.sh"
RF_LOG=$tmp/rf.log
export RF_LOG
: >"$RF_LOG"
check "refresh-data.sh --now succeeds for ch,de,at" eval 'HOME="$rf_home" bash deploy/refresh-data.sh --now >/dev/null 2>&1'
check "  --wikidata gets KANTE_REGIONS=ch,de,at" grep -q "^args=--wikidata regions=ch,de,at " "$RF_LOG"
check "  --refresh gets KANTE_REGIONS, KANTE_SECRETS, KANTE_MVO_TOKEN" grep -q "^args=--refresh regions=ch,de,at secrets=$rf_root/secrets mvo=tok123$" "$RF_LOG"
check "  --elevation runs when de/at dem/URL missing (even with ch URL)" grep -q "^args=--elevation regions=ch,de,at " "$RF_LOG"
check "  --occupancy gets KANTE_REGIONS=ch,de,at" grep -q "^args=--occupancy regions=ch,de,at " "$RF_LOG"
check "  deploy.sh --force called with KANTE_REGIONS=ch,de,at" grep -q "^deploy=--force regions=ch,de,at$" "$RF_LOG"
st_out=$(HOME="$rf_home" bash deploy/status.sh)
check "status.sh shows regions when reported in GetMeta" grep -q "^regions:  ch de at$" <<<"$st_out"
st_no=$(HOME="$rf_home" MOCK_NO_REGIONS=1 bash deploy/status.sh)
check "status.sh omits regions when absent from GetMeta" eval '! grep -q "^regions:" <<<"$st_no"'

if ((fails)); then
  echo "$fails failed"
  exit 1
fi
echo "all passed"
