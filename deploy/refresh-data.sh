#!/usr/bin/env bash
# Daily data refresh for Kante (kante-data.timer). Usage: deploy/refresh-data.sh [--now]
set -euo pipefail

# shellcheck source=deploy/deploy.sh
. "$(dirname "${BASH_SOURCE[0]}")/deploy.sh"
log() { echo "refresh-data: $*"; }

now=0
[[ "${1:-}" == "--now" ]] && now=1
dow=$(date +%u)
repo=$ROOT/repo
# shellcheck disable=SC1091
if [[ -f $ROOT/config.env ]]; then set -a; . "$ROOT/config.env"; set +a; fi
PORT=${KANTE_PORT:-8080}
failed=0
started=$(date +%s)

release() {
  local rc=0
  KANTE_DEPLOY_WAIT=1 "$repo/deploy/deploy.sh" --force || rc=$?
  if (( rc == 3 )); then
    log "warning: the release is live, but a service cannot run (the deploy's error says why)"
    rc=0
  fi
  return "$rc"
}

if (( now )) || [[ $dow == 1 ]]; then
  if grep -q -- '--wikidata' "$repo/kante/scripts/fetch-data.sh" 2>/dev/null && [[ -x $ROOT/current/kante ]]; then
    log "fetching Wikidata's pictures"
    KANTE_RAW=$ROOT/raw KANTE_BIN=$ROOT/current/kante KANTE_WIKIDATA_UA=${KANTE_WIKIDATA_UA:-} KANTE_WIKIDATA_MAX_SECONDS=1800 \
      timeout 2400 "$repo/kante/scripts/fetch-data.sh" --wikidata || log "Wikidata's pictures could not be fetched; keeping the ones there are"
  fi
fi

running=$(cat "$ROOT/current/DATASET" 2>/dev/null || true)
want=${KANTE_GTFS_DATASET:-$(source <(sed -n '/^timetable_year()/,/^}/p' "$repo/kante/scripts/fetch-data.sh"); echo "timetable-$(timetable_year)-gtfs2020")}
ends=$(engine_meta | meta_field valid_to || true)
ahead=$(date -d "+${KANTE_GTFS_AHEAD_DAYS:-30} days" +%F)
short=0
[[ -n $ends && $ends < $ahead ]] && short=1

raw_ends() {
  python3 -I -c '
import csv, io, sys, zipfile
r = next(csv.DictReader(io.TextIOWrapper(zipfile.ZipFile(sys.argv[1]).open("feed_info.txt"), encoding="utf-8-sig")))
d = r["feed_end_date"]; print(f"{d[:4]}-{d[4:6]}-{d[6:]}")' "$ROOT/raw/gtfs/gtfs.zip" 2>/dev/null || true
}

if (( now )) || [[ $dow == 1 || $dow == 4 || $running != "$want" ]] || (( short )); then
  log "fetching the timetable ($want, running: ${running:-unknown}, until ${ends:-unknown}) and the map"
  if KANTE_RAW=$ROOT/raw KANTE_OCCUPANCY=$ROOT/occupancy KANTE_BIN=$ROOT/current/kante KANTE_REQUIRE_BORDER=1 "$repo/kante/scripts/fetch-data.sh" --refresh; then
    got=$(raw_ends)
    if (( ! now )) && [[ $dow != 1 && $dow != 4 && $running == "$want" && ! ${got:-0} > $ends ]]; then
      log "the timetable still ends ${got:-on a day that cannot be read} (the next year not joined); trying again tomorrow"
    else
      log "building a release with the new data (timetable until ${got:-unknown})"
      release || { failed=1; log "the release with the new data failed; the running engine is untouched"; }
    fi
  else
    log "download failed; keeping the data there is"
  fi
fi

dem=$ROOT/raw/dem/swissaltiregio.tif
url=$ROOT/raw/dem/URL
sloped() { engine_meta | meta_field sloped_edges | grep . || echo unknown; }
if grep -q -- 'dem/URL' "$repo/kante/scripts/fetch-data.sh" 2>/dev/null; then
  if [[ ! -s $url ]] && ! [[ -n $(find "$url.rejected" -mtime -7 2>/dev/null) ]]; then
    rm -f "$url.rejected"
    log "naming the terrain model's URL"
    KANTE_RAW=$ROOT/raw timeout 300 "$repo/kante/scripts/fetch-data.sh" --elevation || log "the terrain model does not answer; trying again tomorrow"
  fi
  if [[ -s $url || -s $dem ]] && [[ $(sloped) == 0 ]] && (( ! failed )); then
    log "the running engine has no slopes: building a release with the terrain model"
    if release; then
      if [[ $(sloped) == 0 ]]; then
        log "the engine built with the terrain model has no slopes: dropping it, naming it again in a week"
        rm -f "$url" "$dem" && touch "$url.rejected" || true
      fi
    else
      log "the release with the terrain model failed; the running engine is untouched"
    fi
  fi
  if [[ -e $dem && -s $ROOT/raw/dem/terrain.bin && -s $url ]] && [[ $(sloped) =~ ^[1-9] ]]; then
    log "the heights the walks read are kept (raw/dem/terrain.bin): removing $dem (10 GB)"
    rm -f "$dem" "$dem.part" "$dem.part.etag" "$dem.rejected"
  fi
fi

if (( now )) || [[ $dow == 1 ]] || [[ ! -s $ROOT/profiles/hop.csv.gz ]]; then
  log "rebuilding the travel-time profiles"
  mkdir -p "$ROOT/profiles" "$ROOT/ist-daten"
  out=$ROOT/ist-daten/out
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
