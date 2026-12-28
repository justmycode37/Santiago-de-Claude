#!/usr/bin/env bash
# Deploy & fetch-data guards without a host or network: bash deploy/test_deploy.sh
set -euo pipefail
cd "$(dirname "$0")/.."
export MSYS=winsymlinks:nativestrict
fails=0
check() {
  local what=$1
  shift
  if "$@"; then
    echo "ok    $what"
  else
    echo "FAIL  $what"
    fails=$((fails + 1))
  fi
}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# shellcheck disable=SC1090
source <(sed -n \
  '/^lost_features()/,/^}/p; /^features_kept()/,/^}/p; /^attempt_write()/,/^}/p; /^end_attempt()/p;
   /^recover_attempt()/,/^}/p; /^healthy()/,/^}/p; /^meta_field()/p; /^roll_back()/,/^}/p; /^link_shares()/,/^}/p; /^pack_release()/,/^}/p; /^unpack_release()/,/^}/p' \
  deploy/deploy.sh)
# shellcheck disable=SC1090
source <(sed -n '/^cannot_cut()/,/^}/p; /^border()/,/^}/p' engine/scripts/fetch-data.sh)
declare -F lost_features features_kept attempt_write end_attempt recover_attempt \
  roll_back link_shares pack_release unpack_release cannot_cut border >/dev/null

# --- has_fetch, which decides what is fetched before a build, looks at the repository's own script
source <(sed -n '/^has_fetch()/p' deploy/deploy.sh)
check "deploy.sh finds engine/scripts/fetch-data.sh" has_fetch '^border()'

# --- lost_features
while IFS='|' read -r desc a b allow want; do
  check "$desc" [ "$(lost_features "$a" "$b" "$allow" | tr '\n' ' ')" == "$want" ]
done <<'EOF'
nothing lost|match,due,walks-abroad|walks-abroad,match,due,search-tags||
one lost|match,walks-abroad,search-pictures|match,search-pictures||walks-abroad 
two lost, one a line|a,b,c|b||a c 
a feature allowed to go is not lost|a,b,c|b|c|a 
allowed, comma- or space-separated|a,b,c|b|a, c|
no prefix matches (search-tags is not search)|search-tags|search-tagsx|search|search-tags 
EOF

# --- features_kept
ROOT=$tmp/host
mkdir -p "$ROOT/state" "$tmp/rel/data"
# The server routes on the indexed graphs. The meshes are for drawing only.
source <(sed -n '/^station_graphs()/,/^}/p' deploy/deploy.sh)
station_graphs "$tmp/rel/data"
check "a release includes the station index" cmp data/stations3d/index.js "$tmp/rel/data/stations3d/index.js"
check "a release includes the routing graph" cmp data/stations3d/zurich.js "$tmp/rel/data/stations3d/zurich.js"
check "a release omits meshes and fixtures" test ! -e "$tmp/rel/data/stations3d/zurich.solid.js" -a ! -e "$tmp/rel/data/stations3d/_fixture.js"

log() { echo "deploy: $*" >>"$tmp/log"; }
meta_field() { sed -n "s/^$1=//p"; }
running_features=""
running_valid_to=2099-12-31
engine_meta() {
  [[ $1 == "$tmp/rel/kante" && -n $running_features ]] || return 1
  printf 'valid_to=%s\ntrips=5\nfeatures=%s\n' "$running_valid_to" "$running_features"
}
new_features() {
  printf '#!/usr/bin/env bash\n[[ $1 == features && $2 == --data && $3 == %q ]] || exit 9\necho "loading…" >&2\n%s\n' \
    "$tmp/rel/data" "$1" >"$tmp/rel/kante"
  chmod +x "$tmp/rel/kante"
}
kept() {
  : >"$tmp/log"
  features_kept "$tmp/rel" 0123456789abcdef
}
chk_log() { check "$1" grep -q "$2" "$tmp/log"; }
chk_lost() { check "$1" grep -q "$2" "$ROOT/state/lost-features"; }
fk_case() {
  running_features=$1
  [[ $2 == today ]] && running_valid_to=$(date +%F) || running_valid_to=2099-12-31
  [[ -n $3 ]] && KANTE_ALLOW_LOST_FEATURES=$3 || unset KANTE_ALLOW_LOST_FEATURES
  [[ -n $4 ]] && new_features "$4"
  [[ $5 == 0 ]] && check "$6" kept || check "$6" eval '! kept'
  [[ -n ${7:-} ]] && chk_log "  log matches" "$7"
  [[ -n ${8:-} ]] && chk_lost "  state matches" "$8"
  return 0
}
F_ALL=match,due,walks-abroad,search-pictures
fk_case "$F_ALL" "" "" "echo features=$F_ALL,search-tags" 0 \
  "a release with every feature (and one more) is switched to" "0123456 lists every feature"
fk_case "$F_ALL" "" "" "echo features=match,due,search-tags" 1 \
  "a release without walks-abroad and search-pictures is not switched to" \
  "ERROR: 0123456 lacks features the running engine lists: search-pictures walks-abroad. Not switching" \
  "0123456 not switched to: it lacks search-pictures walks-abroad"
fk_case "$F_ALL" "" "" "echo features=match,due,walks-abroad,search-tags" 0 \
  "a release without search-pictures alone (Wikidata down) is switched to" \
  "warning: 0123456 lacks search-pictures, which the running engine lists. Switching to it all the same" \
  "0123456 switched to without search-pictures (a warning"
fk_case "$F_ALL" "" "" "echo features=match,walks-abroad,search-tags" 1 \
  "a release without search-pictures and due is not switched to" \
  "ERROR: 0123456 lacks features the running engine lists: due search-pictures. Not switching"
fk_case "$F_ALL" "" "walks-abroad search-pictures" "echo features=match,due,search-tags" 0 \
  "unless KANTE_ALLOW_LOST_FEATURES names them"
fk_case "$F_ALL" today "" "echo features=match,due,search-tags" 0 \
  "a running engine whose timetable ends today: switched to all the same" \
  "ERROR: 0123456 lacks .*Switching to it all the same: the running engine's timetable ends" \
  "switched to without search-pictures walks-abroad"
fk_case "" "" "" "" 0 "a running engine that does not answer: nothing to lose"
fk_case match "" "" "exit 1" 1 "a release whose data does not load is not switched to" "data does not load"
fk_case match "" "" "echo nothing" 1 "  nor one that prints no features"
unset KANTE_ALLOW_LOST_FEATURES
running_features=$F_ALL
running_valid_to=2099-12-31
new_features 'echo features=match,due,walks-abroad,search-tags'
kept
check "  search-pictures warning has no ERROR" eval '! grep -q ERROR "$tmp/log"'
new_features "echo features=$F_ALL,search-tags"
echo old >"$ROOT/state/lost-features"
kept
check "  clears prior refusal state" [ ! -e "$ROOT/state/lost-features" ]

# --- healthy
mkdir -p "$ROOT/releases/now"
ln -sfn "$ROOT/releases/now" "$ROOT/current" 2>/dev/null || true
if [[ -L $ROOT/current ]]; then
  PORT=1
  echo abc >"$ROOT/current/COMMIT"
  # shellcheck disable=SC2329
  {
    sleep() { :; }
    systemctl() { echo 3; }
    meta() { printf '%s\n' trips=5 "valid_from=$from" valid_to=2099-12-31 "commit=$runs"; }
    engine_search() { echo results=1; }
    curl() { [[ $* == *release.json ]] && echo "$manifest" || [[ $* == */client/0a1b/base.bin ]]; }
  }
  is_healthy() {
    from=${1:-2020-01-01} runs=${2:-abc} manifest=${3-'{"format":2,"release":"0a1b","trips":"ff"}'}
    healthy
  }
  check "healthy: the new release, its timetable and files" is_healthy
  check "not healthy: another release answers" eval '! is_healthy "" def'
  check "not healthy: its timetable has not begun" eval '! is_healthy 2099-01-01'
  check "not healthy: no list of files" eval '! is_healthy "" "" ""'
  check "not healthy: the list names files that are not there" eval '! is_healthy "" "" "{\"release\":\"0a1c\"}"'
  unset -f sleep systemctl meta engine_search curl
  rm -rf "$ROOT/current" "$ROOT/releases/now"
else
  echo "skip  healthy: no symlinks here"
fi

# --- recover_attempt / roll_back / link_shares
if ln -s "$tmp" "$tmp/symlink" 2>/dev/null && [[ -L $tmp/symlink ]]; then
  healthy_now=1
  # shellcheck disable=SC2329
  healthy() { ((healthy_now)); }
  # shellcheck disable=SC2329
  systemctl() { echo "systemctl $*" >>"$tmp/log"; }
  new_rel=$ROOT/releases/new
  old_rel=$ROOT/releases/old
  mkdir -p "$old_rel" "$new_rel"
  attempt() {
    mkdir -p "$old_rel"
    [[ -n $2 ]] && mkdir -p "$2"
    ln -sfn "${5:-$old_rel}" "$ROOT/current"
    rm -f "$ROOT/state/tree"
    attempt_write "$1" "$2" "$old_rel" "tree-of-$1" "$3" "$4"
  }
  recover() {
    : >"$tmp/log"
    retry=x
    recover_attempt "$@"
  }
  run_rec() {
    attempt "$1" "$new_rel" "$2" "$3" "${4:-}"
    recover "${5:-$1}"
  }
  cur_rel() { readlink "$ROOT/current"; }

  recover aaaaaaa
  check "no marker: nothing to recover, no retry" [ "$retry" == 0 ]

  run_rec aaaaaaa1 1 build
  check "killed while building: retried, partial removed, running kept, try=2" \
    [ "$retry" == 1 -a ! -e "$new_rel" -a "$(cur_rel)" == "$old_rel" ]
  check "  try=2 recorded" grep -qx "try=2" "$ROOT/state/attempt"

  run_rec aaaaaaa1 2 build
  check "killed building twice: not retried, folder & marker gone" \
    [ "$retry" == 0 -a ! -e "$new_rel" -a ! -e "$ROOT/state/attempt" ]
  chk_log "  with an error" "error: the deploy of aaaaaaa was cut short twice"

  run_rec aaaaaaa1 1 build "" bbbbbbb2
  check "killed building, origin moved on: not retried, folder & marker gone" \
    [ "$retry" == 0 -a ! -e "$new_rel" -a ! -e "$ROOT/state/attempt" ]

  run_rec aaaaaaa1 1 switch
  check "killed in switch before current changed: retried, release removed" \
    [ "$retry" == 1 -a ! -e "$new_rel" ]

  healthy_now=1
  run_rec aaaaaaa1 1 switch "$new_rel"
  check "killed after switch, healthy: stays, tree recorded, marker gone" \
    [ "$(cur_rel)" == "$new_rel" -a -d "$new_rel" -a "$(cat "$ROOT/state/tree")" == tree-of-aaaaaaa1 \
    -a "$retry" == 0 -a ! -e "$ROOT/state/attempt" ]
  chk_log "  restarted engine" "systemctl --user restart kante-engine.service"

  healthy_now=0
  run_rec aaaaaaa1 1 switch "$new_rel"
  check "killed after switch, unhealthy: rolled back, new removed, marker gone" \
    [ "$(cur_rel)" == "$old_rel" -a ! -e "$new_rel" -a "$retry" == 0 -a ! -e "$ROOT/state/attempt" ]
  chk_log "  log says went back" "went back to old"

  run_rec aaaaaaa1 1 rollback "$new_rel"
  check "killed while going back: rolls back, no retry" \
    [ "$(cur_rel)" == "$old_rel" -a ! -e "$new_rel" -a "$retry" == 0 ]

  healthy_now=0
  mkdir -p "$new_rel"
  ln -sfn "$new_rel" "$ROOT/current"
  rm -f "$ROOT/state/attempt"
  echo aaaaaaa1 >"$new_rel/COMMIT"
  echo tree-before >"$ROOT/state/tree"
  attempt_write aaaaaaa1 "$new_rel" "" tree-of-aaaaaaa1 1 switch
  recover aaaaaaa1
  check "killed after switch of first release, unhealthy: stays, COMMIT & tree dropped" \
    [ "$(cur_rel)" == "$new_rel" -a -d "$new_rel" -a ! -e "$ROOT/state/attempt" \
    -a ! -e "$new_rel/COMMIT" -a ! -e "$ROOT/state/tree" ]

  # --- roll_back
  : >"$tmp/log"
  mkdir -p "$old_rel" "$new_rel"
  ln -sfn "$new_rel" "$ROOT/current"
  roll_back "$new_rel" "$old_rel"
  check "roll_back: back to old, new removed" [ "$(cur_rel)" == "$old_rel" -a ! -e "$new_rel" ]
  mkdir -p "$new_rel"
  ln -sfn "$new_rel" "$ROOT/current"
  echo aaaaaaa1 >"$new_rel/COMMIT"
  echo tree-before >"$ROOT/state/tree"
  roll_back "$new_rel" ""
  check "roll_back first release: kept, COMMIT & tree dropped" \
    [ "$(cur_rel)" == "$new_rel" -a -d "$new_rel" -a ! -e "$new_rel/COMMIT" -a ! -e "$ROOT/state/tree" ]
  chk_log "  with an error" "error: no release to go back to"
  ln -sfn "$new_rel" "$ROOT/current"
  roll_back "$new_rel" "$ROOT/releases/gone"
  check "roll_back prev gone: kept" [ "$(cur_rel)" == "$new_rel" -a -d "$new_rel" ]
  healthy_now=1

  # --- link_shares
  rm -rf "$ROOT/shares" "$new_rel"
  mkdir -p "$new_rel/data/shares/ab"
  echo old >"$new_rel/data/shares/ab/old.json"
  ln -sfn "$new_rel" "$ROOT/current"
  # shellcheck disable=SC2329
  cp() {
    command cp "$@" && if [[ ! -e $tmp/wrote ]]; then
      : >"$tmp/wrote"
      echo late >"$new_rel/data/shares/ab/late.json"
    fi
  }
  link_shares
  unset -f cp
  check "link_shares: moved, linked, old+late kept, no temp dirs" \
    [ -L "$new_rel/data/shares" -a "$(readlink "$new_rel/data/shares")" == "$ROOT/shares" \
    -a "$(cat "$ROOT/shares/ab/old.json")" == old -a "$(cat "$ROOT/shares/ab/late.json" 2>/dev/null)" == late \
    -a -z "$(find "$new_rel/data" -mindepth 1 -maxdepth 1 -name '.shares.*')" ]
  mkdir -p "$new_rel/data/.shares.cut/shares/cd"
  echo stranded >"$new_rel/data/.shares.cut/shares/cd/stranded.json"
  link_shares
  check "link_shares stranded move: merged and cleaned" \
    [ "$(cat "$ROOT/shares/cd/stranded.json" 2>/dev/null)" == stranded -a ! -e "$new_rel/data/.shares.cut" ]
  unset -f systemctl healthy
else
  echo "skip  recover_attempt: no symlinks here"
fi

# --- pack_release / unpack_release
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
  check "running release is not packed" \
    [ -f "$ROOT/releases/running/data/built/c.bin" -a ! -e "$ROOT/releases/running/data/built/c.bin.xz" ]
  pack_release "$prel"
  check "prior release packed, smaller, keeps mtime" \
    [ -f "$built/a.bin.xz" -a -f "$built/b.bin.xz" -a ! -e "$built/a.bin" -a ! -e "$built/b.bin" \
    -a "$(stat -c %s "$built/b.bin.xz")" -lt 5000 -a "$(stamp "$built/a.bin.xz")" == "$stamp_a" ]
  cp "$built/b.bin.xz" "$tmp/b.xz"
  unpack_release "$prel"
  check "unpacked identically with ns mtime and clean dir" eval \
    'cmp -s "$built/a.bin" "$tmp/a.orig" && cmp -s "$built/b.bin" "$tmp/b.orig" &&
     [ "$(stamp "$built/a.bin")" == "$stamp_a" -a "$(ls "$built" | tr "\n" " ")" == "a.bin b.bin " ]'
  cp "$tmp/b.xz" "$built/b.bin.xz"
  echo half >"$built/a.bin.xz.part"
  unpack_release "$prel"
  check "cut short while packing: original kept, rest removed" eval \
    '[ "$(ls "$built" | tr "\n" " ")" == "a.bin b.bin " ] && cmp -s "$built/b.bin" "$tmp/b.orig"'
  rm -f "$built/b.bin" && cp "$tmp/b.xz" "$built/b.bin.xz" && echo half >"$built/b.bin.part"
  unpack_release "$prel"
  check "cut short while unpacking: unpacked again" cmp -s "$built/b.bin" "$tmp/b.orig"
  echo broken >"$built/d.bin.xz"
  check "broken xz fails, logs error, leaves no part file" eval \
    '! unpack_release "$prel" && grep -q "error: could not unpack .*d.bin.xz" "$tmp/log" && [ ! -e "$built/d.bin.part" ]'
  rm -f "$built/d.bin.xz"
  pack_release "$prel"
  healthy() { true; }
  systemctl() { :; }
  attempt_write aaaaaaa1 "$ROOT/releases/running" "$prel" tree 1 rollback
  recover_attempt aaaaaaa1
  check "killed going back: prior release unpacked" \
    [ "$(ls "$built" | tr '\n' ' ')" == "a.bin b.bin " -a "$(readlink "$ROOT/current")" == "$prel" ]
  unset -f systemctl healthy
else
  echo "skip  pack_release: no xz or no symlinks here"
fi

# --- config.env & dataset
mkdir -p "$tmp/cfg"
echo KANTE_GTFS_AHEAD_DAYS=7 >"$tmp/cfg/config.env"
line=$(awk '/-f \$ROOT\/config.env/ { on = 1 } on { print } on && /(^|[ ;])fi$/ { exit }' deploy/deploy.sh)
check "deploy/deploy.sh exports what config.env sets" \
  [ "$(ROOT=$tmp/cfg bash -c "$line"'; bash -c "echo \${KANTE_GTFS_AHEAD_DAYS:-}"')" == 7 ]
echo KANTE_GTFS_DATASET=timetable-2030-gtfs2020 >"$tmp/cfg/config.env"
line=$(awk '/^ *want=.*KANTE_GTFS_DATASET/ { on = 1 } on { print } on && /}$/ { exit }' deploy/deploy.sh)
check "deploy.sh --refresh-data wants the dataset config.env names" \
  [ "$(KANTE_GTFS_DATASET=timetable-2030-gtfs2020 bash -c "repo=.; $line"'; echo "$want"')" == timetable-2030-gtfs2020 ]

# --- border()
RAW=$tmp/raw
UA=test
BORDER_REGIONS=()
mkdir -p "$RAW/gtfs"
border_rc() { (border) >/dev/null 2>"$tmp/err" && echo 0 || echo $?; }
chk_border() {
  check "$1" [ "$(KANTE_REQUIRE_BORDER=$2 border_rc)" == "$3" ]
  if [[ -n ${4:-} ]]; then
    check "  that says so" grep -q "$4" "$tmp/err"
  fi
}
export KANTE_BIN=$tmp/no-such-kante
chk_border "no binary, on a development machine: a warning" "" 0 "warning: no kante binary"
chk_border "no binary, on the host (KANTE_REQUIRE_BORDER): an error" 1 1 "error: no kante binary"
printf '#!/bin/sh\n' >"$tmp/kante" && chmod +x "$tmp/kante"
export KANTE_BIN=$tmp/kante
chk_border "no timetable, on a development machine: a warning" "" 0 "warning: no timetable"
chk_border "no timetable, on the host: an error" 1 1 "error: no timetable"
echo zip >"$RAW/gtfs/gtfs.zip"
chk_border "a binary and a timetable (no regions to fetch): fine on the host" 1 0

if ((fails)); then
  echo "$fails failed"
  exit 1
fi
echo "all passed"
