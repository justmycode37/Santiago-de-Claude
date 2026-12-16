#!/usr/bin/env bash
# Build the engine from origin/main and switch to it, if it has changed.
#
#   deploy/deploy.sh           what the timer runs: does nothing unless main moved and kante/engine or the API schema changed
#   deploy/deploy.sh --force   build and switch even if nothing changed
#
# Exit status: 0 done (or nothing to do), 1 a build or the release failed, or the new release would lose a feature the
# running engine lists (features_kept; the engine that ran before still runs), 3 done, but an enabled service needs a
# Python module the host has not got (missing_python; the log says which).
#
# A run that is killed while it builds or switches (the unit's time limit, a reboot) is cleaned up after and tried
# again, once, by the next run (recover_attempt).
#
# Each release has its own folder with the binary and the data caches that binary built, so a bad
# release cannot damage the running one, and going back is one symlink.
set -euo pipefail

ROOT=$HOME/kante-host
log() { echo "deploy: $*"; }

build_release() { # build_release <commit> <release dir>
  local commit=$1 rel=$2 regions=${KANTE_REGIONS:-ch} region_args=()
  # the engine names the commit in its meta. It runs on the machine that builds it, so it may use all of this
  # CPU's instructions (target-cpu=native: wider SIMD in the hot loops), unless RUSTFLAGS says otherwise.
  (cd kante/engine && KANTE_COMMIT=$commit CARGO_TARGET_DIR="$ROOT/target" RUSTFLAGS="${RUSTFLAGS:--C target-cpu=native}" cargo build --release --locked -p kante-server)
  mkdir -p "$rel/data" "$ROOT/raw" "$ROOT/secrets"
  cp "$ROOT/target/release/kante" "$rel/kante"
  echo "$commit" > "$rel/COMMIT"
  echo "$regions" > "$rel/REGIONS"
  ln -s "$ROOT/raw" "$rel/data/raw"
  ln -s "$ROOT/secrets" "$rel/data/secrets"
  mkdir -p "$ROOT/profiles" "$ROOT/shares" "$ROOT/occupancy" "$ROOT/engine-state"
  ln -s "$ROOT/profiles" "$rel/data/profiles"
  ln -s "$ROOT/engine-state" "$rel/data/state" # what the engine keeps across restarts (formation.rs: the day's calls)
  ln -s "$ROOT/occupancy" "$rel/data/occupancy" # the occupancy forecast (occupancy.rs), refreshed daily outside releases
  ln -s "$ROOT/shares" "$rel/data/shares" # shared journeys (shares.rs): their short links outlive the release
  region_data "$rel/kante"
  # which timetable this release was built from (refresh-data.sh compares it with the one in force)
  cp "$ROOT/raw/gtfs/DATASET" "$rel/DATASET" 2>/dev/null || true
  register
  occupancy
  search_data
  colour_lists
  border_maps "$rel/kante"
  wikidata "$rel"
  [[ $regions == ch ]] || region_args=(--regions "$regions")
  "$rel/kante" build --data "$rel/data" "${region_args[@]}"
}

# Non-CH regions named in KANTE_REGIONS (e.g. de, at): fetched when a region's timetable or map is missing (such as
# after enabling KANTE_REGIONS=ch,de,at in config.env). Refreshing inputs already on disk is left to refresh-data.sh.
region_data() { # region_data <the release's kante>
  local regions=${KANTE_REGIONS:-ch} r f has_gtfs has_osm need=0
  [[ $regions == ch ]] && return 0
  grep -q 'KANTE_REGIONS' kante/scripts/fetch-data.sh 2>/dev/null || return 0
  for r in $(tr ',' ' ' <<<"$regions"); do
    [[ $r == ch ]] && continue
    has_gtfs=0 has_osm=0
    for f in "$ROOT/raw/$r"/gtfs/*.zip; do [[ -s $f ]] && has_gtfs=1 && break; done
    for f in "$ROOT/raw/$r"/osm/*.osm.pbf; do [[ -s $f ]] && has_osm=1 && break; done
    if (( ! has_gtfs || ! has_osm )); then need=1; break; fi
  done
  (( need )) || return 0
  log "fetching missing data for regions ($regions)"
  KANTE_RAW=$ROOT/raw KANTE_SECRETS=$ROOT/secrets KANTE_OCCUPANCY=$ROOT/occupancy KANTE_BIN=$1 \
    KANTE_REGIONS=$regions KANTE_REQUIRE_REGIONS=1 KANTE_REQUIRE_BORDER=1 \
    KANTE_BORDER_MAX_SECONDS=${KANTE_BORDER_MAX_SECONDS:-1200} kante/scripts/fetch-data.sh
}

# The occupancy forecast (how full trains are expected to be): an input added after the host was set up, read by the
# running engine (not the build). Fetched when it is missing; refresh-data.sh fetches it again every day. Without one
# the engine has no forecast, and the app asks transport.opendata.ch as before.
occupancy() {
  [[ ",${KANTE_REGIONS:-ch}," == *,ch,* ]] || return 0
  [[ -s $ROOT/occupancy/occupancy.zip ]] && return 0
  # a checkout whose fetch-data.sh cannot fetch it (one from before it): nothing to do
  grep -q -- '--occupancy' kante/scripts/fetch-data.sh 2>/dev/null || return 0
  KANTE_OCCUPANCY=$ROOT/occupancy timeout 1200 kante/scripts/fetch-data.sh --occupancy || log "warning: no occupancy forecast, and none could be fetched"
}

# The maps of Liechtenstein and the countries around (walks at the stops abroad and across the border): inputs added
# after the host was set up. Those missing or a month old are fetched, the countries around cut by this release's own
# binary (fetch-data.sh --border, which keeps what there is when a download fails). At most 20 minutes here (what is
# left comes with refresh-data.sh): an engine without them does not list "walks-abroad", and the app asks OSRM's foot
# profile for the walks it has no path for. A download that fails or runs out of time is not a reason to stop (the
# cuts there are stay); the cut being impossible (no binary, no timetable: KANTE_REQUIRE_BORDER) or any other failure
# of the script is: the build fails, and the running engine keeps its maps.
border_maps() { # border_maps <the release's kante>
  local rc=0 max=${KANTE_BORDER_MAX_SECONDS:-1200}
  # a checkout whose fetch-data.sh knows no such maps (one from before them): nothing to do
  grep -q '^border()' kante/scripts/fetch-data.sh 2>/dev/null || return 0
  KANTE_RAW=$ROOT/raw KANTE_BIN=$1 KANTE_REGIONS=${KANTE_REGIONS:-ch} KANTE_REQUIRE_BORDER=1 \
    KANTE_BORDER_MAX_SECONDS=$max timeout $(( max + 600 )) kante/scripts/fetch-data.sh --border || rc=$?
  if (( rc == 124 )); then
    log "warning: the maps of the countries around could not all be fetched in time; building with those there are"
  elif (( rc )); then
    log "error: the maps of the countries around could not be cut (fetch-data.sh --border: exit status $rc); not building without them"
    return 1
  fi
  return 0
}

# Wikidata's photos and logos for the search index (raw/wikidata/pictures.tsv): an optional input added after the host
# was set up. The items this release's engine lists that are not cached yet (all of them when there is no file; those
# of places new in the map after its refresh), for at most KANTE_WIKIDATA_MAX_SECONDS (10 minutes unless said): what
# is not fetched then comes with the weekly refresh (refresh-data.sh), which also fetches those a month old again.
# The engine lists "search-pictures" only when none is missing, so a new map's few new items are fetched here, before
# the build, or the release would lack it (features_kept lets it go with a warning: the app asks Wikidata meanwhile).
# KANTE_WIKIDATA_UA in config.env (a User-Agent with a contact) lets it ask faster (kante/scripts/wikidata.py).
# Never a reason to stop the build.
wikidata() { # wikidata <release dir>
  local regions=${KANTE_REGIONS:-ch} max=${KANTE_WIKIDATA_MAX_SECONDS:-600} n=0 r f had=0 have=0
  # a checkout whose fetch-data.sh knows no Wikidata (one from before it): nothing to do
  grep -q -- '--wikidata' kante/scripts/fetch-data.sh 2>/dev/null || return 0
  for r in $(tr ',' ' ' <<<"$regions"); do
    n=$((n + 1))
    f=$ROOT/raw/wikidata/pictures.tsv; [[ $r == ch ]] || f=$ROOT/raw/$r/search/pictures.tsv
    [[ -s $f ]] && had=1
  done
  KANTE_RAW=$ROOT/raw KANTE_BIN=$1/kante KANTE_REGIONS=$regions KANTE_WIKIDATA_UA=${KANTE_WIKIDATA_UA:-} \
    KANTE_WIKIDATA_NEW_ONLY=1 KANTE_WIKIDATA_MAX_SECONDS=$max timeout $(( n * max + 300 )) \
    kante/scripts/fetch-data.sh --wikidata || true
  for r in $(tr ',' ' ' <<<"$regions"); do
    f=$ROOT/raw/wikidata/pictures.tsv; [[ $r == ch ]] || f=$ROOT/raw/$r/search/pictures.tsv
    [[ -s $f ]] && have=1
  done
  if (( have )); then (( had )) || log "fetched Wikidata's pictures"
  else log "warning: no Wikidata pictures: the search index has OpenStreetMap's photos only"; fi
  return 0
}

# The building address register (the doors of most buildings): an input added after the host was set up. Without a
# valid one (fetch-data.sh's register_ok), it is fetched into a folder of its own and replaces the file there is
# only if valid. If none can be had, the build goes on, with a warning: whether an engine builds without it is the
# engine's to say.
register() {
  [[ ",${KANTE_REGIONS:-ch}," == *,ch,* ]] || return 0
  local reg=$ROOT/raw/register/adr.csv.zip tmp
  # a checkout whose fetch-data.sh knows no register (one from before it): nothing to do
  grep -q '^register_ok()' kante/scripts/fetch-data.sh 2>/dev/null || return 0
  # fetch-data.sh's own check; quiet, as a missing or broken file is the case this handles, not a traceback for the log
  reg_valid() {
    [[ -s $1 ]] && (unset -f register_ok; source <(sed -n '/^register_ok()/,/^}/p' kante/scripts/fetch-data.sh); declare -F register_ok >/dev/null && register_ok "$1") 2>/dev/null
  }
  reg_valid "$reg" && return 0
  rm -rf "$ROOT"/raw/.register.* 2>/dev/null || true   # left by a run that was killed while fetching (the lock is held)
  tmp=$(mktemp -d "$ROOT/raw/.register.XXXXXX") || { log "warning: no valid building address register, and no room to fetch one"; return 0; }
  KANTE_RAW=$tmp timeout 1200 kante/scripts/fetch-data.sh --register || true
  if reg_valid "$tmp/register/adr.csv.zip" && mkdir -p "$ROOT/raw/register" && mv -f "$tmp/register/adr.csv.zip" "$reg"; then
    log "fetched the building address register"
  else
    log "warning: no valid building address register in $ROOT/raw/register, and none could be fetched"
  fi
  rm -rf "$tmp" || true   # never a reason to stop the build
  return 0
}

# Switzerland's line colours (raw/colours/ch-lines.tsv): the repository's list (tools/line-colors.tsv), put where the
# build reads it (fetch-data.sh --colours, which copies it only when it differs, so an unchanged list builds nothing
# again). Every release, as a new commit may bring a new list. A list the checkout has but that cannot be put in place
# fails the build (the running engine stays): the release would show every Swiss line without its colour.
colour_lists() {
  # a checkout whose fetch-data.sh knows no such list (one from before it): nothing to do
  grep -q -- '--colours' kante/scripts/fetch-data.sh 2>/dev/null || return 0
  KANTE_RAW=$ROOT/raw timeout 120 kante/scripts/fetch-data.sh --colours || true
  if [[ -s tools/line-colors.tsv ]] && ! cmp -s tools/line-colors.tsv "$ROOT/raw/colours/ch-lines.tsv"; then
    log "error: Switzerland's line colours could not be put to $ROOT/raw/colours/ch-lines.tsv; not building without them"
    return 1
  fi
  return 0
}

# The search's place directories (localities and postcodes, swissNAMES3D): inputs added after the host was set up,
# fetched when missing (fetch-data.sh checks each before it replaces the file there is). Optional: the build goes on
# without them.
search_data() {
  [[ ",${KANTE_REGIONS:-ch}," == *,ch,* ]] || return 0
  # a checkout whose fetch-data.sh knows none (one from before them): nothing to do
  grep -q -- '--search' kante/scripts/fetch-data.sh 2>/dev/null || return 0
  [[ -s $ROOT/raw/localities/plz.csv.zip && -s $ROOT/raw/names/swissnames3d.csv.zip ]] && return 0
  KANTE_RAW=$ROOT/raw timeout 1200 kante/scripts/fetch-data.sh --search || log "warning: could not fetch the search's place directories"
  return 0
}

# What the running engine says about itself (GetMeta, kante/proto), as key=value lines (engine.sh: by the release's own
# `kante probe`, or by the JSON API of a release from before it). `meta_field KEY` picks one from them on stdin.
# shellcheck source=deploy/engine.sh
. "$(dirname "${BASH_SOURCE[0]}")/engine.sh"
meta() { engine_meta; }

# The features in list $1 (GetMeta's, comma- or space-separated) that list $2 lacks, one a line, but for those named
# in $3 (KANTE_ALLOW_LOST_FEATURES).
lost_features() {
  local f
  LC_ALL=C comm -23 <(tr ', ' '\n\n' <<<"$1" | sed '/^$/d' | LC_ALL=C sort -u) <(tr ', ' '\n\n' <<<"$2" | sed '/^$/d' | LC_ALL=C sort -u) |
    while read -r f; do
      [[ " $(tr ',' ' ' <<<"${3:-}") " == *" $f "* ]] || echo "$f"
    done
}

# A new release never silently loses a feature the running engine lists (GetMeta's `features`,
# kante/engine/crates/server/src/api.rs). The app falls back to outside services for a feature the engine does not
# list (OSRM for walks, Photon, Wikidata, swisstopo: docs/external-services.md), so a release built without one (the
# maps of the countries around, a directory, Wikidata's pictures that did not come with this build) would quietly
# bring them back. The new release's features are what `kante features` finds in its data, loaded as `kante serve`
# loads it (for a minute or two, the memory of a second engine, while the running one serves); the running engine's
# are asked with the new release's probe. One that would lose a feature is not switched to (status 1, an error in the
# log and in $ROOT/state/lost-features, which status.sh shows), unless
# - the feature is one whose loss is only a warning (`soft` below): switched to, with a warning in the log and the
#   state file. "search-pictures": the engine lists it only when every Wikidata item its map names is cached, so a
#   Wikidata outage, or a refusal (a 403 without KANTE_WIKIDATA_UA), while a new map's few new items are fetched
#   would otherwise hold up every timetable release; the app asks Wikidata for the pictures meanwhile, and a later
#   build that has them all lists it again;
# - the running engine's timetable ends tomorrow or before: a release that knows the trips matter more; switched to,
#   with the error all the same;
# - KANTE_ALLOW_LOST_FEATURES (config.env, or the command line) names it: a feature given up on purpose.
# A running engine that does not answer has nothing to lose. The state file goes once a release keeps them all.
features_kept() { # features_kept <release dir> <commit>
  local rel=$1 commit=${2:0:7} m have new lost hard valid_to err soft="search-pictures"
  m=$(engine_meta "$rel/kante" || true)
  have=$(meta_field features <<<"$m")
  if [[ -z $have ]]; then
    log "the running engine does not answer or lists no features: none to keep"
    return 0
  fi
  err=$(mktemp)
  if ! new=$("$rel/kante" features --data "$rel/data" 2>"$err" | meta_field features) || [[ -z $new ]]; then
    log "error: ${commit}'s data does not load (kante features):"
    tail -n 20 "$err" | sed 's/^/  /'
    rm -f "$err"
    return 1
  fi
  rm -f "$err"
  lost=$(lost_features "$have" "$new" "${KANTE_ALLOW_LOST_FEATURES:-}" | tr '\n' ' ')
  lost=${lost% }
  if [[ -z $lost ]]; then
    rm -f "$ROOT/state/lost-features"
    log "${commit} lists every feature the running engine does (${new//,/ })"
    return 0
  fi
  hard=$(lost_features "$lost" "" "$soft" | tr '\n' ' ')
  hard=${hard% }
  if [[ -z $hard ]]; then
    log "warning: ${commit} lacks ${lost}, which the running engine lists. Switching to it all the same: the app asks its outside service meanwhile (see deploy/README.md, \"Features\")"
    echo "$(date '+%F %T') ${commit} switched to without ${lost} (a warning: the app asks its outside service meanwhile)" > "$ROOT/state/lost-features"
    return 0
  fi
  valid_to=$(meta_field valid_to <<<"$m")
  if [[ -n $valid_to && ! $valid_to > $(date -d tomorrow +%F) ]]; then
    log "ERROR: ${commit} lacks features the running engine lists: ${lost}. Switching to it all the same: the running engine's timetable ends ${valid_to}"
    echo "$(date '+%F %T') ${commit} switched to without ${lost} (the timetable of the engine before ended ${valid_to})" > "$ROOT/state/lost-features"
    return 0
  fi
  log "ERROR: ${commit} lacks features the running engine lists: ${lost}. Not switching to it; the running engine stays (see deploy/README.md, \"Features\")"
  echo "$(date '+%F %T') ${commit} not switched to: it lacks ${lost}" > "$ROOT/state/lost-features"
  return 1
}

healthy() { # healthy [regions]: the engine answers, has a valid timetable, its expected regions, and a search index
  local want=${1:-${KANTE_REGIONS:-ch}} i m trips valid_to regions r q results ok
  for i in $(seq 1 90); do
    m=$(meta || true)
    trips=$(meta_field trips <<<"$m")
    valid_to=$(meta_field valid_to <<<"$m")
    if (( ${trips:-0} > 0 )) && [[ -n $valid_to && ! $valid_to < $(date +%F) ]]; then
      ok=1
      regions=$(meta_field regions <<<"$m")
      for r in $(tr ',' ' ' <<<"$want"); do
        if [[ -n $regions && ",$regions," != *",$r,"* ]]; then ok=0; break; fi
        case $r in
          ch) q=Bern ;;
          de) q=Berlin ;;
          at) q=Wien ;;
          *) continue ;;
        esac
        results=$(engine_search "$q" | meta_field results || true)
        if (( ${results:-0} <= 0 )); then ok=0; break; fi
      done
      (( ok )) && return 0
    fi
    # it keeps dying at start: no point in waiting
    if (( $(systemctl --user show kante-engine.service -p NRestarts --value) > 2 )); then return 1; fi
    sleep 2
  done
  return 1
}

# Shared journeys (shares.rs) live outside the releases, so their links outlive deploys. A release made before (or by
# the deploy.sh that ran when this came in, which builds as the script before it did) has no link to them: the
# journeys the engine kept in the release since are moved out, and the link made.
link_shares() {
  local d=$ROOT/current/data/shares o
  for o in "$ROOT"/current/data/.shares.*/shares; do # left by a run cut short while moving them (below)
    if [[ -d $o ]]; then mkdir -p "$ROOT/shares" && cp -a "$o/." "$ROOT/shares/" && rm -rf "${o%/shares}"; fi
  done
  [[ -d $ROOT/current/data && ! -L $d ]] || return 0
  mkdir -p "$ROOT/shares"
  if [[ -d $d ]]; then
    # The engine may write one while this runs: copied, then the folder moved aside and the link made at once, then
    # copied again from where it was moved (a copy then a removal would lose one written in between).
    local old
    cp -a "$d/." "$ROOT/shares/" || true # (a .part renamed meanwhile fails it: the copy after the move is the one that counts)
    old=$(mktemp -d "$ROOT/current/data/.shares.XXXXXX")
    mv "$d" "$old/"
    # (one written in the instant between makes the folder again: then the link is made on the next run)
    ln -sT "$ROOT/shares" "$d" || log "warning: the engine made $d again; linking it on the next run"
    cp -a "$old/shares/." "$ROOT/shares/" && rm -rf "$old"
    log "moved the shared journeys out of the release"
  else
    ln -sT "$ROOT/shares" "$d" || log "warning: the engine made $d meanwhile; moving its shared journeys on the next run"
  fi
}
sync_units() { # new or changed systemd units from the repository (e.g. a new timer) take effect without a reinstall
  local d=$HOME/.config/systemd/user f changed=0
  mkdir -p "$d"
  [[ -d deploy/units ]] || return 0
  for f in deploy/units/*; do
    cmp -s "$f" "$d/$(basename "$f")" || { cp "$f" "$d/"; changed=1; }
  done
  if (( changed )); then
    systemctl --user daemon-reload
    log "updated the systemd units"
  fi
  # also when an earlier attempt failed
  if ! systemctl --user is-active --quiet kante-data.timer 2>/dev/null; then
    systemctl --user enable --now kante-data.timer >/dev/null 2>&1 && log "started kante-data.timer"
  fi
  return 0
}

# A long-running service of the checkout (its unit names the paths of the repository it runs, X-Kante-Runs=) is
# restarted when they or its unit are not what it was last started with, else it goes on running the code from before
# (the due archive: its script and the API's client it imports). What it was started with is kept in
# $ROOT/state/runs/<unit>, not taken from the checkout before, so a checkout made by an older deploy.sh (one without
# this) is caught up with on the next run, the fast path's too.
restart_changed() {
  local f unit paths p want have
  mkdir -p "$ROOT/state/runs"
  for f in deploy/units/*.service; do
    [[ -e $f ]] || continue
    paths=$(sed -n 's/^X-Kante-Runs=//p' "$f")
    unit=$(basename "$f")
    [[ -n $paths ]] && systemctl --user is-enabled --quiet "$unit" 2>/dev/null || continue
    want=$(git hash-object "$f")
    for p in $paths; do want+=" $(git rev-parse -q --verify "HEAD:$p" || echo -)"; done
    have=$(cat "$ROOT/state/runs/$unit" 2>/dev/null || true)
    [[ $want == "$have" ]] && continue
    if systemctl --user restart "$unit"; then
      echo "$want" > "$ROOT/state/runs/$unit"
      log "restarted $unit: its code changed"
    fi
  done
  return 0
}

# The Python modules an enabled service needs (X-Kante-Python=) that the host's python3 has not got, as one line;
# nothing when all are there.
missing_python() {
  local f unit m
  for f in deploy/units/*.service; do
    [[ -e $f ]] || continue
    unit=$(basename "$f")
    systemctl --user is-enabled --quiet "$unit" 2>/dev/null || continue
    for m in $(sed -n 's/^X-Kante-Python=//p' "$f"); do
      python3 -I -c "import $m" 2>/dev/null || echo -n "$unit needs the Python module $m; "
    done
  done
}

# A service that cannot run fails every deploy, loudly, until the module is installed: an error in the log, and exit
# status 3 where the deploy would have ended with 0 (the engine is still built and switched to; a failure stays 1).
python_note() {
  local missing
  missing=$(missing_python)
  [[ -n $missing ]] || return 0
  log "error: ${missing}install it (Debian: sudo apt install python3-protobuf)"
  trap 'rc=$?; exit $(( rc ? rc : 3 ))' EXIT
}

slopes_note() { # walk edges with a slope from the terrain model (meta): over 3 million with it (refresh-data.sh
  # names the model by its URL, outside the deploy's time limit)
  local n
  n=$(meta | meta_field sloped_edges || true)
  if (( ${n:-0} < 1000000 )); then log "warning: ${n:-0} walk edges with a slope: walks timed as if flat"; else log "${n} walk edges with a slope"; fi
}

doors_note() { # buildings' doors: about 2.9 million, 2.7 million of them from the address register (meta)
  local m d r
  m=$(meta || true)
  d=$(meta_field doors <<<"$m")
  r=$(meta_field register_doors <<<"$m")
  if (( ${r:-0} < 1000000 )); then
    log "warning: ${d:-0} doors, only ${r:-0} from the building address register"
  else
    log "${d} doors, ${r} from the building address register"
  fi
}

live_note() { # not a reason to go back (the key may be missing or the feed down), but worth a line in the log
  local i
  [[ -s $ROOT/secrets/otd.json ]] || [[ $(meta | meta_field realtime_enabled || true) == 1 ]] || return 0
  for i in $(seq 1 18); do
    local trips
    trips=$(meta | meta_field realtime_trips || true)
    if (( ${trips:-0} > 0 )); then
      log "live data is coming in"
      return 0
    fi
    sleep 10
  done
  log "warning: no live data three minutes after the start (see the meta's realtime feeds: deploy/status.sh)"
}

# A deploy that is killed while it builds or switches (the unit's time limit, a reboot) never ends: its marker,
# $ROOT/state/attempt, written before the build and removed however a run ends (live, failed, refused, gone back), is
# still there when the next run takes the lock (so none is running). That run cleans up after it (recover_attempt):
# - killed while building (phase=build), or before the switch: the release folder it left is removed, and the commit
#   tried again, once, if it is still origin's (a build that failed ended normally and is not tried again; one killed
#   twice is given up on, with an error);
# - killed after the switch, before the engine was found healthy (phase=switch): the engine is restarted and checked;
#   healthy, the release stays; not, it goes back to the release before (what the killed run would have done);
# - killed while going back (phase=rollback): it goes back, and the release is not tried again.
# The release before the one that runs is kept to go back to. While no engine runs from it, its caches are packed
# (xz, a third of their size: some 2 GB less on disk), and unpacked before an engine starts from it again. Each file is
# written beside its original under a temporary name, then renamed, and only then the original removed: a run cut
# short leaves every file whole in one form or the other (or both, and then the unpacked one counts). The packed file
# keeps the original's time, which the engine's manifest compares (`xz -d` alone restores it, too).
pack_release() { # pack_release <release dir>
  local f
  command -v xz >/dev/null || return 0
  [[ $(readlink -f "$1") != "$(readlink -f "$ROOT/current")" ]] || return 0
  for f in "$1"/data/built/*.bin; do
    [[ -f $f ]] || continue
    if nice xz -T0 -1 -c -- "$f" >"$f.xz.part" && touch -r "$f" "$f.xz.part" && mv -f "$f.xz.part" "$f.xz"; then
      rm -f -- "$f"
    else
      rm -f -- "$f.xz.part"
      log "warning: could not pack $f"
      return 0
    fi
  done
}
unpack_release() { # unpack_release <release dir>: 1 when a file could not be unpacked
  local x f
  rm -f "$1"/data/built/*.part
  for x in "$1"/data/built/*.bin.xz; do
    [[ -f $x ]] || continue
    f=${x%.xz}
    if [[ -f $f ]]; then
      rm -f -- "$x"
    elif xz -d -T0 -c -- "$x" >"$f.part" && touch -r "$x" "$f.part" && mv -f "$f.part" "$f"; then
      rm -f -- "$x"
    else
      rm -f -- "$f.part"
      log "error: could not unpack $x"
      return 1
    fi
  done
}

attempt_write() { # attempt_write <commit> <release dir> <release before> <tree> <try> <phase>
  printf 'commit=%s\nrel=%s\nprev=%s\ntree=%s\ntry=%s\nphase=%s\n' "$@" > "$ROOT/state/attempt.part" && mv -f "$ROOT/state/attempt.part" "$ROOT/state/attempt"
}
end_attempt() { rm -f "$ROOT/state/attempt"; }
# Sets `retry` to 1 when the commit a run was killed building is to be tried again: the one origin has now ($1).
recover_attempt() { # recover_attempt <origin's commit>
  local f=$ROOT/state/attempt commit rel prev tree try phase cur
  retry=0
  [[ -e $f ]] || return 0
  commit=$(sed -n 's/^commit=//p' "$f"); rel=$(sed -n 's/^rel=//p' "$f"); prev=$(sed -n 's/^prev=//p' "$f")
  tree=$(sed -n 's/^tree=//p' "$f"); try=$(sed -n 's/^try=//p' "$f"); phase=$(sed -n 's/^phase=//p' "$f")
  cur=$(readlink "$ROOT/current" 2>/dev/null || true)
  if [[ $phase == switch && -n $rel && $rel == "$cur" ]]; then
    log "the deploy of ${commit:0:7} was cut short after switching to it: restarting the engine to check it"
    systemctl --user restart kante-engine.service || true
    if healthy "$(cat "$rel/REGIONS" 2>/dev/null || echo "${KANTE_REGIONS:-ch}")"; then
      echo "$tree" > "$ROOT/state/tree"
      log "${commit:0:7} is live"
      end_attempt
      [[ -n $prev && -d $prev ]] && pack_release "$prev"
      return 0
    fi
    log "${commit:0:7} did not come up healthy"
    phase=rollback
  fi
  if [[ $phase == rollback ]]; then
    if [[ -n $prev && -d $prev && $prev != "$rel" ]]; then
      unpack_release "$prev" || true
      [[ $cur == "$prev" ]] || ln -sfn "$prev" "$ROOT/current"
      systemctl --user restart kante-engine.service || true
      if healthy "$(cat "$prev/REGIONS" 2>/dev/null || echo ch)"; then log "went back to $(basename "$prev")"; else log "went back to $(basename "$prev"), but it does not answer either"; fi
      [[ -n $rel ]] && rm -rf "$rel"
    elif [[ -n $rel ]]; then
      rm -f "$rel/COMMIT" "$ROOT/state/tree" # kept, with none to go back to: the next commit builds (roll_back)
    fi
    end_attempt
    return 0
  fi
  # killed before the switch: a release folder no engine ran from
  if [[ -n $rel && -d $rel && $rel != "$cur" ]]; then
    rm -rf "$rel"
    log "removed $(basename "$rel"), left by a deploy that was cut short"
  fi
  if [[ $commit != "$1" ]]; then
    log "the deploy of ${commit:0:7} was cut short; origin is at ${1:0:7} now"
    end_attempt
  elif (( ${try:-1} < 2 )); then
    log "the deploy of ${commit:0:7} was cut short (killed, or the machine stopped): trying it again"
    retry=1
    # (a run killed before it begins the build does not make this a first try again)
    attempt_write "$commit" "" "$prev" "$tree" 2 build
  else
    log "error: the deploy of ${commit:0:7} was cut short twice; not trying it again (the next commit, or deploy.sh --force, will)"
    end_attempt
  fi
  return 0
}

# Back to the release before ($2) from the one that did not come up healthy ($1), which is removed. With none to go back
# to (the first release, or its folder gone), the new one stays where `current` points: the engine cannot start in a
# folder that is gone, and one that is slow to answer may yet come up.
roll_back() { # roll_back <release> <release before>
  local rel=$1 prev=$2
  if [[ -n $prev && -d $prev && $prev != "$rel" ]]; then
    unpack_release "$prev" || true
    ln -sfn "$prev" "$ROOT/current"
    systemctl --user restart kante-engine.service
    if healthy "$(cat "$prev/REGIONS" 2>/dev/null || echo ch)"; then
      log "went back to $(basename "$prev")"
    else
      log "went back to $(basename "$prev"), but it does not answer either"
    fi
    rm -rf "$rel"
  else
    log "error: no release to go back to; keeping $(basename "$rel"), which does not answer (yet)"
    # (main's "nothing to build" would take its COMMIT, or the tree recorded before, for one that came up: the next
    # commit builds)
    rm -f "$rel/COMMIT" "$ROOT/state/tree"
  fi
}

main() {
  local force=0
  [[ "${1:-}" == "--force" ]] && force=1
  # (exported: fetch-data.sh reads some of them too, e.g. KANTE_GTFS_AHEAD_DAYS)
  # shellcheck disable=SC1091
  if [[ -f $ROOT/config.env ]]; then set -a; . "$ROOT/config.env"; set +a; fi
  BRANCH=${KANTE_BRANCH:-main}
  PORT=${KANTE_PORT:-8080}
  REGIONS=${KANTE_REGIONS:-ch}
  export KANTE_REGIONS=$REGIONS
  export PATH="$HOME/.cargo/bin:$PATH"
  mkdir -p "$ROOT/state" "$ROOT/releases"
  exec 9>"$ROOT/state/lock"
  if [[ -n ${KANTE_DEPLOY_WAIT:-} ]]; then
    flock 9   # refresh-data.sh waits its turn instead of giving up
  else
    flock -n 9 || { log "another deploy is running"; exit 0; }
  fi

  cd "$ROOT/repo"
  # Also on the fast path: a host whose release came from an older deploy.sh catches up here.
  sync_units
  restart_changed
  [[ -d $ROOT/current/data && ! -e $ROOT/current/data/profiles ]] && mkdir -p "$ROOT/profiles" && ln -s "$ROOT/profiles" "$ROOT/current/data/profiles"
  [[ -d $ROOT/current/data && ! -e $ROOT/current/data/occupancy ]] && mkdir -p "$ROOT/occupancy" && ln -s "$ROOT/occupancy" "$ROOT/current/data/occupancy"
  [[ -d $ROOT/current/data && ! -e $ROOT/current/data/state ]] && mkdir -p "$ROOT/engine-state" && ln -s "$ROOT/engine-state" "$ROOT/current/data/state"
  link_shares
  # a release gone back to by hand (deploy/README.md) whose caches are still packed
  [[ -d $ROOT/current/data/built ]] && { unpack_release "$ROOT/current" || true; }
  git fetch --quiet origin "+refs/heads/$BRANCH:refs/remotes/origin/$BRANCH"
  local new seen tree cur built retry=0
  new=$(git rev-parse "origin/$BRANCH")
  seen=$(cat "$ROOT/state/seen" 2>/dev/null || true)
  recover_attempt "$new"
  if (( ! force && ! retry )) && [[ $new == "$seen" ]]; then python_note; exit 0; fi

  git checkout --quiet --force --detach "$new"
  sync_units
  restart_changed
  python_note
  # Nothing to build when the engine and the API schema it is built from (kante/proto/kante; not the README or the
  # code generation settings beside it) are those of the release that runs (its COMMIT), or of the last one built
  tree=$(git rev-parse "$new:kante/engine")-$(git rev-parse -q --verify "$new:kante/proto/kante" || true)
  [[ $REGIONS == ch ]] || tree+=-$REGIONS
  cur=$(cat "$ROOT/state/tree" 2>/dev/null || true)
  built=$(cat "$ROOT/current/COMMIT" 2>/dev/null || true)
  local cur_regions
  cur_regions=$(cat "$ROOT/current/REGIONS" 2>/dev/null || echo ch)
  if (( ! force && ! retry )) && [[ $REGIONS == "$cur_regions" ]] && { [[ $tree == "$cur" ]] || { [[ -n $built ]] && git cat-file -e "$built^{commit}" 2>/dev/null \
      && git diff --quiet "$built" "$new" -- kante/engine kante/proto/kante; }; }; then
    log "${new:0:7}: kante/engine and kante/proto/kante are unchanged, nothing to build"
    echo "$new" > "$ROOT/state/seen"
    exit 0
  fi

  # A commit is tried once. If it fails, the next commit (or --force) tries again; if the run is killed, the next run
  # tries it again, once (recover_attempt).
  echo "$new" > "$ROOT/state/seen"
  local rel rc prev
  rel=$ROOT/releases/$(date +%Y%m%d-%H%M%S)-${new:0:7}
  prev=$(readlink "$ROOT/current" 2>/dev/null || true)
  attempt_write "$new" "$rel" "$prev" "$tree" $(( retry ? 2 : 1 )) build
  log "building ${new:0:7} into $rel"
  set +e
  ( set -e; build_release "$new" "$rel" )
  rc=$?
  set -e
  if (( rc )); then
    log "build of ${new:0:7} failed; the running engine is untouched"
    rm -rf "$rel"
    end_attempt
    exit 1
  fi
  if ! features_kept "$rel" "$new"; then
    rm -rf "$rel"
    end_attempt
    exit 1
  fi

  attempt_write "$new" "$rel" "$prev" "$tree" $(( retry ? 2 : 1 )) switch
  ln -sfn "$rel" "$ROOT/current"
  systemctl --user restart kante-engine.service
  if healthy "$REGIONS"; then
    echo "$tree" > "$ROOT/state/tree"
    end_attempt
    log "${new:0:7} is live"
    doors_note
    slopes_note
    live_note
    # keep this release and the one before it
    find "$ROOT/releases" -mindepth 1 -maxdepth 1 -type d | sort | head -n -2 | xargs -r rm -rf
    [[ -n $prev && -d $prev ]] && pack_release "$prev"
  else
    log "${new:0:7} did not come up healthy"
    attempt_write "$new" "$rel" "$prev" "$tree" $(( retry ? 2 : 1 )) rollback
    roll_back "$rel" "$prev"
    end_attempt
    exit 1
  fi
}

# The checkout above can replace this file while it runs, so bash must have read all of it first.
main "$@"; exit
