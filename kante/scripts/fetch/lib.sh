#!/usr/bin/env bash
# Shared helpers for region parts (de.sh, at.sh) and fetch-data.sh: timetable feeds, stop registries,
# address registers, Mapterhorn terrain tiles, and OpenHolidays calendars.

keep_or_warn() {
  if [[ -s $1 ]]; then
    echo "keep  $1 (${3:-could not fetch a new one})"
  else
    echo "warning: $2" >&2
  fi
}

# Atomically replace directory $2 with $1; fails immediately on any step so $1 is never moved inside $2/.
swap_dir() {
  rm -rf "$2.old" || return 1
  mkdir -p "$(dirname "$2")" || return 1
  if [[ -d $2 ]]; then
    mv "$2" "$2.old" || return 1
  fi
  mv "$1" "$2" || return 1
  rm -rf "$2.old"
}

check_py() { python3 -I scripts/fetch/check.py "$@"; }
gtfs_ok() { check_py gtfs "$1" "${2:-1}" "${3:-}" "${4:-0}"; }
gtfs_days_left() { check_py gtfs "$1" 0 "" "$2" 2>/dev/null; }
zhv_ok() { check_py zhv "$1"; }
openstation_ok() { check_py openstation "$1" 2>/dev/null; }
mvo_feed_ok() { gtfs_ok "$1" 100; }
mvo_stops_ok() { check_py mvo-stops "$1" 2>/dev/null; }
at_register_ok() { check_py at-reg "$1"; }
de_register_ok() { check_py de-reg "$1"; }

# Wikidata railway station numbers (IBNR, P954; CC0): fetched weekly or on --refresh; failure keeps existing file.
ibnr_part() {
  local country=$1 dest=$2
  if [[ $refresh -eq 0 ]] && young "$dest" 7; then
    echo "have  $dest"
    return 0
  fi
  echo "fetch $dest"
  python3 -I scripts/wikidata.py ibnr --country "$country" --out "$dest" || \
    echo "warning: no new station numbers from Wikidata; keeping what is at $dest" >&2
}

# HEAD probe returning "<effective_url> <content-length> <last-modified>" for change detection without downloading.
stamp() {
  local head
  head=$(curl -fsSIL --retry 2 --max-time 60 -A "$UA" -w 'url: %{url_effective}\n' "$1" 2>/dev/null) || return 0
  awk '{ sub(/\r$/, ""); l = tolower($0) }
       l ~ /^http\// { len = ""; mod = "" }
       l ~ /^content-length:/ { len = $2 }
       l ~ /^last-modified:/ { mod = $0; sub(/^[^:]*: */, "", mod) }
       l ~ /^url: / { url = $2 }
       END { if (url != "" && (len != "" || mod != "")) print url, len, mod }' <<<"$head"
}

# feed_part <what> <url> <dest> <max seconds> <check>: fetches if missing, on --refresh if upstream changed,
# or once a day if a GTFS feed runs out within 14 days.
feed_part() {
  local what=$1 url=$2 dest=$3 max=$4 check=$5 now='' to='' feed=0 refresh=$refresh
  [[ $dest != */gtfs/* ]] || feed=1
  if [[ -s $dest && $refresh -eq 0 ]] && (( feed )) && ! young "$dest.tried" 1 && ! gtfs_days_left "$dest" 14; then
    echo "old   $dest (runs out within two weeks)"
    refresh=1
  fi
  if [[ -s $dest && $refresh -eq 0 ]]; then
    echo "have  $dest"
    return 0
  fi
  now=$(stamp "$url")
  to=${now%% *}
  if [[ -s $dest && -n $now && $(cat "$dest.url" 2>/dev/null) == "$now" ]]; then
    echo "have  $dest (the file its source has now: ${to##*/})"
    return 0
  fi
  mkdir -p "$(dirname "$dest")"
  date +%F > "$dest.tried"
  if fetch "${to:-$url}" "$dest" "$check" "$max"; then
    echo "${now:-$url}" > "$dest.url"
    return 0
  fi
  if [[ -s $dest ]]; then
    echo "keep  $dest (could not fetch a new $what)"
    if (( feed )) && ! gtfs_days_left "$dest" 0; then
      echo "warning: $dest has run out: $what has no service on the days to come" >&2
    fi
    return 0
  fi
  echo "warning: no $what" >&2
  return 1
}

# mvo_part <data set id> <dest> [check]: Austria's MVO datasets via scripts/fetch/mvo.py (host credentials).
mvo_part() {
  local id=$1 dest=$2 ok=${3:-mvo_feed_ok} rc=0
  mkdir -p "$(dirname "$dest")"
  python3 -I scripts/fetch/mvo.py --id "$id" --dest "$dest" --year "$(timetable_year)" \
    --secrets "${KANTE_SECRETS:-$(dirname "$RAW")/secrets}" --agent "$UA" --refresh "$refresh" || rc=$?
  case $rc in
    0) ;;
    3) echo "have  $dest"; return 0 ;;
    4|5) return "$rc" ;;
    *)
      rm -f "$dest.part"
      keep_or_warn "$dest" "could not fetch $dest"
      return 0
      ;;
  esac
  if ! python3 -I -c 'import sys, zipfile; sys.exit(0 if zipfile.ZipFile(sys.argv[1]).testzip() is None else 1)' "$dest.part" 2>/dev/null || ! "$ok" "$dest.part"; then
    echo "error: data set $id is not what the engine reads; keeping the file there is" >&2
    rm -f "$dest.part" "$dest.part.url"
    return 0
  fi
  mv "$dest.part" "$dest"
  mv "$dest.part.url" "$dest.url"
  echo "fetched $dest ($(cat "$dest.url"))"
}

register_kept() {
  keep_or_warn "$1" "no $1: $REGION has OpenStreetMap's doors and addresses only there"
}

register_part() {
  fetch "$1" "$2" "$3" 1200 || register_kept "$2"
  return 0
}

# service_register <script> <state> <dest> <seconds>: service-backed address registers (OGC / INSPIRE WFS).
service_register() {
  local script=$1 state=$2 dest=$3 seconds=$4
  if [[ -s $dest && $refresh -eq 0 ]]; then
    echo "have  $dest"
    return 0
  fi
  mkdir -p "$(dirname "$dest")"
  echo "fetch $dest (piece by piece)"
  python3 -I "scripts/fetch/$script" "$state" "$dest" --user-agent "$UA" --max-seconds "$seconds" || register_kept "$dest"
}

# Mapterhorn's terrain tiles (PMTiles v3 archive of Terrarium WebP tiles, zoom 12, 355 GB): URL only.
DEM_TILES_URL=https://download.mapterhorn.com/planet.pmtiles
dem_tiles() {
  mkdir -p "$REGION_RAW/dem"
  if [[ -s $REGION_RAW/dem/URL ]]; then
    echo "have  $REGION_RAW/dem/URL"
    return 0
  fi
  local head
  head=$(curl -fsSL --retry 3 --max-time 60 -r 0-7 -A "$UA" "$DEM_TILES_URL" | od -An -c | tr -d ' \n') || true
  if [[ $head != 'PMTiles003' ]]; then
    echo "warning: $DEM_TILES_URL is not a PMTiles archive answering range requests: walks in $REGION are timed as if flat" >&2
    return 0
  fi
  echo "$DEM_TILES_URL" > "$REGION_RAW/dem/URL"
  echo "wrote $REGION_RAW/dem/URL"
}

# OpenHolidays public and school holidays (github.com/openpotato/openholidaysapi.data, ODbL, ~0.5 MB).
OPENHOLIDAYS=https://codeload.github.com/openpotato/openholidaysapi.data/tar.gz/refs/heads/main
calendar() {
  local dest=$1 tmp
  shift
  if [[ -s $dest/SOURCE && $refresh -eq 0 ]]; then
    echo "have  $dest"
    return 0
  fi
  tmp=$(mktemp -d)
  echo "fetch $dest"
  if curl -fsSL --retry 3 --max-time 120 --retry-max-time 120 -A "$UA" -o "$tmp/cal.tar.gz" "$OPENHOLIDAYS" &&
    check_py calendar "$tmp/cal.tar.gz" "$tmp/out" "$@"; then
    swap_dir "$tmp/out" "$dest"
    echo "wrote $dest ($(cat "$dest/SOURCE"))"
  elif [[ -s $dest/SOURCE ]]; then
    echo "keep  $dest (could not fetch a new one)"
  else
    echo "warning: no calendar at $dest: the engine will have no holidays there" >&2
  fi
  rm -rf "$tmp"
  return 0
}
