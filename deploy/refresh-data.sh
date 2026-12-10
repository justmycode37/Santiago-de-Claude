#!/usr/bin/env bash
# Keep the engine's data fresh. Run daily by kante-data.timer (early morning).
#
#   deploy/refresh-data.sh            what the timer runs
#   deploy/refresh-data.sh --now      refresh the timetable and rebuild now, whatever the day
#
# - Timetable, stop registry and map: fetched again on Mondays and Thursdays (when the national timetable
#   is updated; the countries around the map, cut to the parts round the stops, once a month) and whenever a new timetable year starts (second Sunday of December), then a new release
#   is built from them with deploy.sh --force. Without this the engine would keep the timetable it was
#   installed with, and stop knowing any trips when that timetable year ends. In the 30 days before the change,
#   while the running engine does not have the next year joined, fetched every night until it does.
# - The search's place directories go with that run (fetch-data.sh decides by their age): the directory of localities
#   and postcodes when over a week old, swissNAMES3D when over a month old and swisstopo names a new edition (yearly).
# - The terrain model (swisstopo swissALTIRegio, 10 GB: the hills walks climb): fetched once when it is missing (a
#   download cut short goes on the next day), and a release is built with it whenever the running engine has no
#   slopes while the model is there (the first night after it was added, or after a deploy that could not read it).
# - Wikidata's photos and logos for the search index (an optional input): on Mondays, before the timetable, the items
#   not fetched yet and those a month old, so that Monday's release is built with them.
# - Learned travel and dwell times (kante/engine/crates/server/src/profiles.rs): rebuilt on Mondays from
#   the last 15 days of the open "Ist-Daten" archive (about 0.7 GB a day; days already reduced are kept in
#   ~/kante-host/ist-daten, so a weekly run downloads about 7 of them). The engine picks the new files up
#   by itself within ten minutes; no restart.
# - The occupancy forecast (kante/engine/crates/server/src/occupancy.rs): fetched every day into ~/kante-host/occupancy
#   (a failed download keeps the one there is; once a day: the timetable's fetch brings it too). The engine picks it up
#   by itself within ten minutes; no restart.
set -euo pipefail

ROOT=$HOME/kante-host
log() { echo "refresh-data: $*"; }

now=0
[[ "${1:-}" == "--now" ]] && now=1
dow=$(date +%u)   # 1 = Monday … 7 = Sunday
repo=$ROOT/repo

# (exported: fetch-data.sh reads some of them too, e.g. KANTE_GTFS_AHEAD_DAYS, KANTE_DEM_RESERVE)
# shellcheck disable=SC1091
if [[ -f $ROOT/config.env ]]; then set -a; . "$ROOT/config.env"; set +a; fi
PORT=${KANTE_PORT:-8080}
failed=0  # a release failed this run
started=$(date +%s)

# A release with the data there is now (deploy.sh --force). Its exit status 3 is a release that is live, with an error
# in its log about a service that cannot run (a missing Python module): not a failed release.
release() {
  local rc=0
  KANTE_DEPLOY_WAIT=1 "$repo/deploy/deploy.sh" --force || rc=$?
  if (( rc == 3 )); then
    log "warning: the release is live, but a service cannot run (the deploy's error says why)"
    rc=0
  fi
  return "$rc"
}

# --- Wikidata's photos and logos (the running release's engine lists the items; one from before it lists none, and
# nothing is fetched)
if (( now )) || [[ $dow == 1 ]]; then
  if grep -q -- '--wikidata' "$repo/kante/scripts/fetch-data.sh" 2>/dev/null && [[ -x $ROOT/current/kante ]]; then
    log "fetching Wikidata's pictures"
    KANTE_RAW=$ROOT/raw KANTE_BIN=$ROOT/current/kante KANTE_WIKIDATA_UA=${KANTE_WIKIDATA_UA:-} KANTE_WIKIDATA_MAX_SECONDS=1800 \
      timeout 2400 "$repo/kante/scripts/fetch-data.sh" --wikidata || log "Wikidata's pictures could not be fetched; keeping the ones there are"
  fi
fi

# (the running engine's GetMeta: engine.sh, by the release's own `kante probe` or the JSON API of one from before it)
# shellcheck source=deploy/engine.sh
. "$(dirname "${BASH_SOURCE[0]}")/engine.sh"

# --- timetable, stop registry, map
# Compared with the timetable of the release that is running, not with the last download, so a
# failed download or build is tried again the next day (and the year change is not missed).
running=$(cat "$ROOT/current/DATASET" 2>/dev/null || true)
want=${KANTE_GTFS_DATASET:-$(source <(sed -n '/^timetable_year()/,/^}/p' "$repo/kante/scripts/fetch-data.sh"); echo "timetable-$(timetable_year)-gtfs2020")}
# The running engine's timetable ends within the days fetch-data.sh joins the next year ahead (the next year is not
# joined yet: not published, or a download or build that failed): tried again every night, not only on Mondays and
# Thursdays, so one failure in the last days before the timetable change does not leave trips after it unplannable.
ends=$(engine_meta | meta_field valid_to || true)
ahead=$(date -d "+${KANTE_GTFS_AHEAD_DAYS:-30} days" +%F)
short=0
[[ -n $ends && $ends < $ahead ]] && short=1
# The last day of the timetable in raw/gtfs (feed_info.txt), as YYYY-MM-DD; nothing when it cannot be read.
raw_ends() {
  python3 -I -c '
import csv, io, sys, zipfile
r = next(csv.DictReader(io.TextIOWrapper(zipfile.ZipFile(sys.argv[1]).open("feed_info.txt"), encoding="utf-8-sig")))
d = r["feed_end_date"]; print(f"{d[:4]}-{d[4:6]}-{d[6:]}")' "$ROOT/raw/gtfs/gtfs.zip" 2>/dev/null || true
}
if (( now )) || [[ $dow == 1 || $dow == 4 || $running != "$want" ]] || (( short )); then
  log "fetching the timetable ($want, running: ${running:-unknown}, until ${ends:-unknown}) and the map"
  # (the running release's binary cuts the countries around, about once a month: fetch-data.sh border())
  # (KANTE_REQUIRE_BORDER: here they must be cut, fetch-data.sh border(); a warning on a development machine)
  # (its occupancy forecast into $ROOT/occupancy, where the engine reads it: then not fetched again below)
  if KANTE_RAW=$ROOT/raw KANTE_OCCUPANCY=$ROOT/occupancy KANTE_BIN=$ROOT/current/kante KANTE_REQUIRE_BORDER=1 "$repo/kante/scripts/fetch-data.sh" --refresh; then
    got=$(raw_ends)
    if (( ! now )) && [[ $dow != 1 && $dow != 4 && $running == "$want" && ! ${got:-0} > $ends ]]; then
      # only here for the next year, which could not be joined again: no release (and no restart) for nothing new
      log "the timetable still ends ${got:-on a day that cannot be read} (the next year not joined); trying again tomorrow"
    else
      log "building a release with the new data (timetable until ${got:-unknown})"
      release || { failed=1; log "the release with the new data failed; the running engine is untouched"; }
    fi
  else
    log "download failed; keeping the data there is"
  fi
fi

# --- terrain model (an optional input, so never a reason to stop, and after the timetable, which is not: without it
# walks are timed as if flat)
dem=$ROOT/raw/dem/swissaltiregio.tif
sloped() { engine_meta | meta_field sloped_edges | grep . || echo unknown; }
if grep -q -- '--elevation' "$repo/kante/scripts/fetch-data.sh" 2>/dev/null; then
  # one the build could not read was removed: fetched again after a week (the marker's time), not every night
  if [[ ! -s $dem ]] && ! [[ -n $(find "$dem.rejected" -mtime -7 2>/dev/null) ]]; then
    rm -f "$dem.rejected"
    log "fetching the terrain model (10 GB)"
    # curl's own deadline (the script cleans up after it); `timeout` only as a backstop
    KANTE_RAW=$ROOT/raw KANTE_DEM_MAX_TIME=5400 timeout 5700 "$repo/kante/scripts/fetch-data.sh" --elevation || log "terrain model download failed; trying again tomorrow"
  fi
  # the model is there and the running engine has no slopes: a release with it, unless a release failed tonight (a
  # release that failed is not tried again right after)
  if [[ -s $dem && $(sloped) == 0 ]] && (( ! failed )); then
    log "the running engine has no slopes: building a release with the terrain model"
    if release; then
      # running, and still no slopes: the build could not read it (`kante build` says why in the deploy log).
      # Removed (10 GB), so that it is not built with again every night, and a marker left so that it is fetched
      # again in a week, not tomorrow
      if [[ -s $dem && $(sloped) == 0 ]]; then
        log "the engine built with the terrain model has no slopes: removing $dem, fetching it again in a week"
        rm -f "$dem" && touch "$dem.rejected" || true
      fi
    else
      log "the release with the terrain model failed; the running engine is untouched"
    fi
  fi
fi

# --- learned travel and dwell times
if (( now )) || [[ $dow == 1 ]] || [[ ! -s $ROOT/profiles/hop.csv.gz ]]; then
  log "rebuilding the travel-time profiles"
  mkdir -p "$ROOT/profiles" "$ROOT/ist-daten"
  out=$ROOT/ist-daten/out
  # days older than the window are no longer needed (about 50 MB each, reduced)
  find "$ROOT/ist-daten" -maxdepth 1 -type f -name '20*' -mtime +30 -delete 2>/dev/null || true
  rm -rf "$ROOT/ist-daten/raw"
  if python3 -I "$repo/livemap/measure/ist_daten_hops.py" --days 15 --cache "$ROOT/ist-daten" --out "$out" --write-profile; then
    for k in hop dwell; do
      cp "$out/profile_${k}.csv.gz" "$ROOT/profiles/$k.csv.gz.part"
      mv "$ROOT/profiles/$k.csv.gz.part" "$ROOT/profiles/$k.csv.gz"
    done
    log "profiles updated"
  else
    log "profile build failed; keeping the ones there are"
  fi
fi

# --- occupancy forecast (published daily; optional: the app asks transport.opendata.ch while the engine has none). Not
# fetched again (140 MB) when this run already did, with the timetable (fetch-data.sh --refresh) or a release.
occ=$ROOT/occupancy/occupancy.zip
if [[ -s $occ ]] && (( $(stat -c %Y "$occ" 2>/dev/null || echo 0) >= started )); then
  log "occupancy forecast fetched this run already"
elif grep -q -- '--occupancy' "$repo/kante/scripts/fetch-data.sh" 2>/dev/null; then
  mkdir -p "$ROOT/occupancy"
  if KANTE_OCCUPANCY=$ROOT/occupancy timeout 1200 "$repo/kante/scripts/fetch-data.sh" --occupancy; then
    log "occupancy forecast updated"
  else
    log "occupancy forecast download failed; keeping the one there is"
  fi
fi
