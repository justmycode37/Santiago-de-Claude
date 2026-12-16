#!/usr/bin/env bash
# Shared helpers for kante/scripts/fetch-data.sh and region parts (de.sh, at.sh): validated downloads, feeds, stop
# registries, address registers, terrain URLs, OpenHolidays calendars, and MVV CSV folders. Sourced in kante/ with
# fetch(), young(), timetable_year(), $RAW, $UA, $refresh (and $REGION, $REGION_RAW in a region part).

check_py() { python3 -I scripts/fetch/check.py "$@"; }

gtfs_ok()        { check_py gtfs "$1" "${2:-1}" "${3:-}"; }
gtfs_days_left() { check_py gtfs_days "$1" "$2" 2>/dev/null; }
zhv_ok()         { check_py zhv "$1"; }
openstation_ok() { check_py openstation "$1" 2>/dev/null; }
mvo_feed_ok()    { check_py gtfs "$1" 100; }
mvo_stops_ok()   { check_py mvo_stops "$1" 2>/dev/null; }
traewelling_ok() { check_py traewelling "$1"; }
oebb_infra_ok()  { check_py oebb_infra "$1"; }
wienerlinien_ok(){ check_py wienerlinien "$1"; }
at_register_ok() { check_py at_register "$1"; }
de_register_ok() { check_py de_register "$1"; }

# fetch_or_keep <url> <dest> <check> <max> <warning_if_missing>: optional download; keeps <dest> on failure
fetch_or_keep() {
  local url=$1 dest=$2 check=$3 max=$4 warn=$5
  if ! fetch "$url" "$dest" "$check" "$max"; then
    if [[ -s $dest ]]; then echo "keep  $dest (could not fetch a new one)"
    else echo "warning: $warn" >&2; fi
  fi
}

# swap_dir <tmp_dir> <dest>: atomically replace <dest> with <tmp_dir> (set -e safe when <dest> does not exist yet)
swap_dir() {
  local src=$1 dest=$2
  rm -rf "$dest.old"
  mkdir -p "$(dirname "$dest")"
  if [[ -d $dest ]]; then mv "$dest" "$dest.old"; fi
  mv "$src" "$dest" && rm -rf "$dest.old"
}

# stamp <url>: effective URL, Content-Length and Last-Modified of the final redirect without downloading
stamp() {
  local head
  head=$(curl -fsSIL --retry 2 --max-time 60 -A "$UA" -w 'url: %{url_effective}\n' "$1" 2>/dev/null) || return 0
  awk '{ sub(/\r$/, ""); l = tolower($0) }
       l ~ /^http\//          { len = ""; mod = "" }
       l ~ /^content-length:/ { len = $2 }
       l ~ /^last-modified:/  { mod = $0; sub(/^[^:]*: */, "", mod) }
       l ~ /^url: /           { url = $2 }
       END { if (url != "" && (len != "" || mod != "")) print url, len, mod }' <<<"$head"
}

# feed_part <what> <url> <dest> <max_seconds> <check>: downloads when missing, on --refresh if stamp changed, or
# once daily when a gtfs/ feed runs out within 14 days. Keeps existing file on failure; returns 1 only if absent.
feed_part() {
  local what=$1 url=$2 dest=$3 max=$4 check=$5 now='' to='' feed=0 refresh=$refresh
  [[ $dest != */gtfs/* ]] || feed=1
  if [[ -s $dest && $refresh -eq 0 ]] && (( feed )) && ! young "$dest.tried" 1 && ! gtfs_days_left "$dest" 14; then
    echo "old   $dest (runs out within two weeks)"; refresh=1
  fi
  if [[ -s $dest && $refresh -eq 0 ]]; then echo "have  $dest"; return 0; fi
  now=$(stamp "$url"); to=${now%% *}
  if [[ -s $dest && -n $now && $(cat "$dest.url" 2>/dev/null) == "$now" ]]; then
    echo "have  $dest (the file its source has now: ${to##*/})"; return 0
  fi
  mkdir -p "$(dirname "$dest")"
  date +%F > "$dest.tried"
  if fetch "${to:-$url}" "$dest" "$check" "$max"; then echo "${now:-$url}" > "$dest.url"; return 0; fi
  if [[ -s $dest ]]; then
    echo "keep  $dest (could not fetch a new $what)"
    if (( feed )) && ! gtfs_days_left "$dest" 0; then echo "warning: $dest has run out: $what has no service on the days to come" >&2; fi
    return 0
  fi
  echo "warning: no $what" >&2
  return 1
}

# ibnr_part <country_qid> <dest>: Wikidata railway station numbers (P954), refreshed weekly or on --refresh
ibnr_part() {
  local country=$1 dest=$2
  if [[ $refresh -eq 0 ]] && young "$dest" 7; then echo "have  $dest"; return 0; fi
  echo "fetch $dest"
  python3 -I scripts/wikidata.py ibnr --country "$country" --out "$dest" || echo "warning: no new station numbers from Wikidata; keeping what is at $dest" >&2
}

# mvo_part <data_set_id> <dest> [check]: Austria's data.mobilitaetsverbuende.at sets via mvo.py
mvo_part() {
  local id=$1 dest=$2 ok=${3:-mvo_feed_ok} rc=0
  mkdir -p "$(dirname "$dest")"
  python3 -I scripts/fetch/mvo.py --id "$id" --dest "$dest" --year "$(timetable_year)" \
    --secrets "${KANTE_SECRETS:-$(dirname "$RAW")/secrets}" --agent "$UA" --refresh "$refresh" || rc=$?
  case $rc in
    0) ;;
    3) echo "have  $dest"; return 0 ;;
    4|5) return "$rc" ;;
    *) rm -f "$dest.part"
       if [[ -s $dest ]]; then echo "keep  $dest (could not fetch a new one)"; else echo "warning: could not fetch $dest" >&2; fi
       return 0 ;;
  esac
  if ! check_py zip_ok "$dest.part" || ! "$ok" "$dest.part"; then
    echo "error: data set $id is not what the engine reads; keeping the file there is" >&2
    rm -f "$dest.part" "$dest.part.url"
    return 0
  fi
  mv "$dest.part" "$dest"
  mv "$dest.part.url" "$dest.url"
  echo "fetched $dest ($(cat "$dest.url"))"
}

register_kept() {
  if [[ -s $1 ]]; then echo "keep  $1 (could not fetch a new one)"
  else echo "warning: no $1: $REGION has OpenStreetMap's doors and addresses only there" >&2; fi
}

register_part() { fetch "$1" "$2" "$3" 1200 && return 0; register_kept "$2"; return 0; }

# service_register <script> <state> <dest> <seconds>: piece-by-piece address service fetcher (ogc_hk.py, inspire_ad_wfs.py)
service_register() {
  local script=$1 state=$2 dest=$3 seconds=$4
  if [[ -s $dest && $refresh -eq 0 ]]; then echo "have  $dest"; return 0; fi
  mkdir -p "$(dirname "$dest")"
  echo "fetch $dest (piece by piece)"
  python3 -I "scripts/fetch/$script" "$state" "$dest" --user-agent "$UA" --max-seconds "$seconds" || register_kept "$dest"
}

# Schleswig-Holstein: on-demand export job for newest UTM-32 ALKIS house coordinates; extracts inner published zip
sh_register() {
  local dest=$1 base=https://geodaten.schleswig-holstein.de/gaialight-sh/_apps/dladownload
  if [[ -s $dest && $refresh -eq 0 ]]; then echo "have  $dest"; return 0; fi
  local set job i status='' tmp
  set=$(curl -fsSL --retry 3 --max-time 60 -A "$UA" "$base/_ajax/overview.php?type=hk_alkis&crs=EPSG:25832" | check_py url sh_set) || { register_kept "$dest"; return 0; }
  set -- "$dest" $set
  job=$(curl -fsSL --retry 3 --max-time 60 -A "$UA" --data-urlencode "file[]=$2.zip" --data-urlencode "id[]=$3" \
    -d action=start -d type=hk_alkis -d username= -d buttonClass= "$base/multi.php" | check_py url sh_job) || { register_kept "$dest"; return 0; }
  for i in $(seq 60); do
    sleep 10
    status=$(curl -fsSL --max-time 60 -A "$UA" "$base/multi.php?action=status&job=$job" | check_py url sh_status) || continue
    [[ $status == done ]] && break
  done
  [[ $status == done ]] || { register_kept "$dest"; return 0; }
  tmp=$(mktemp -d); mkdir -p "$(dirname "$dest")"
  if curl -fSL --retry 3 --max-time 1200 -A "$UA" -o "$tmp/job.zip" "$base/multi.php?action=download&job=$job" &&
    check_py inner_zip "$tmp/job.zip" "$dest.part" && de_register_ok "$dest.part"; then
    mv "$dest.part" "$dest" && echo "wrote $dest"
  else
    rm -f "$dest.part"; register_kept "$dest"
  fi
  rm -rf "$tmp"
}

# Mapterhorn PMTiles terrain URL ($REGION_RAW/dem/URL); verifies range requests return PMTiles v3 header
DEM_TILES_URL=https://download.mapterhorn.com/planet.pmtiles
dem_tiles() {
  mkdir -p "$REGION_RAW/dem"
  if [[ -s $REGION_RAW/dem/URL ]]; then echo "have  $REGION_RAW/dem/URL"; return 0; fi
  local head
  head=$(curl -fsSL --retry 3 --max-time 60 -r 0-7 -A "$UA" "$DEM_TILES_URL" | od -An -c | tr -d ' \n') || true
  if [[ $head != 'PMTiles003' ]]; then
    echo "warning: $DEM_TILES_URL is not a PMTiles archive answering range requests: walks in $REGION are timed as if flat" >&2
    return 0
  fi
  echo "$DEM_TILES_URL" > "$REGION_RAW/dem/URL"
  echo "wrote $REGION_RAW/dem/URL"
}

# calendar <dest> <cc>…: OpenHolidays public and school holidays (ODbL) + SOURCE commit stamp
OPENHOLIDAYS=https://codeload.github.com/openpotato/openholidaysapi.data/tar.gz/refs/heads/main
calendar() {
  local dest=$1 tmp; shift
  if [[ -s $dest/SOURCE && $refresh -eq 0 ]]; then echo "have  $dest"; return 0; fi
  tmp=$(mktemp -d); echo "fetch $dest"
  if curl -fsSL --retry 3 --max-time 120 --retry-max-time 120 -A "$UA" -o "$tmp/calendar.tar.gz" "$OPENHOLIDAYS" &&
    check_py calendar "$tmp/calendar.tar.gz" "$tmp/out" "$@"; then
    swap_dir "$tmp/out" "$dest" && echo "wrote $dest ($(cat "$dest/SOURCE"))"
  elif [[ -s $dest/SOURCE ]]; then echo "keep  $dest (could not fetch a new one)"
  else echo "warning: no calendar at $dest: the engine will have no holidays there" >&2; fi
  rm -rf "$tmp"; return 0
}

# mvv_csv <dest> <url> <encoding> <least_rows> <lost_msg> <column>…: MVV open CSV + SOURCE date stamp
mvv_csv() {
  local dest=$1 url=$2 encoding=$3 least=$4 lost=$5 tmp stamp; shift 5
  if [[ -s $dest/SOURCE && $refresh -eq 0 ]]; then echo "have  $dest"; return 0; fi
  tmp=$(mktemp -d); echo "fetch $dest"
  if curl -fsSL --retry 3 --max-time 300 --retry-max-time 300 -A "$UA" -D "$tmp/headers" -o "$tmp/${url##*/}" "$url" &&
    check_py csv_cols "$tmp/${url##*/}" "$encoding" "$least" "$@"; then
    stamp=$(sed -n 's/^[Ll]ast-[Mm]odified: *//p' "$tmp/headers" | tail -1 | tr -d '\r')
    stamp=$(date -u -d "$stamp" +%F 2>/dev/null || echo "unknown")
    echo "${url##*/}, as of $stamp, retrieved $(date -u +%F)" > "$tmp/SOURCE"
    rm -f "$tmp/headers"
    swap_dir "$tmp" "$dest" && echo "wrote $dest ($(cat "$dest/SOURCE"))"
    return 0
  fi
  if [[ -s $dest/SOURCE ]]; then echo "keep  $dest (could not fetch a new one)"
  else echo "warning: nothing at $dest: $lost" >&2; fi
  rm -rf "$tmp"
}
