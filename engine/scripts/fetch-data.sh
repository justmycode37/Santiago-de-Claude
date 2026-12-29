#!/usr/bin/env bash
# Download raw Kante inputs into data/raw (or $KANTE_RAW). Safe to re-run; pass --refresh to re-fetch.
# Modes: [--refresh | --register | --search | --occupancy]
set -euo pipefail
cd "$(dirname "$0")/.."
MODE=${1:-}
refresh=0
[[ $MODE == --refresh ]] && refresh=1
OTD=https://data.opentransportdata.swiss
GEO=https://data.geo.admin.ch
RAW=${KANTE_RAW:-data/raw}
UA="kante-prototype/0.1"
OCCUPANCY=${KANTE_OCCUPANCY:-$(dirname "$RAW")/occupancy}
warn() { echo "warning: $*" >&2; }
young() { [[ -s $1 && -n $(find "$1" -mtime "-$2" 2>/dev/null) ]]; }
keep_or_warn() { [[ -s $1 ]] && echo "keep  $1 (could not fetch a new one)" || warn "$2"; }
fetch() { # fetch <url> <dest> [check [max_s]]
  local url=$1 dest=$2 check=${3:-} max=${4:-} err=
  [[ -s "$dest" && $refresh -eq 0 ]] && echo "have  $dest" && return 0
  mkdir -p "$(dirname "$dest")"
  echo "fetch $dest"
  curl -fSL --retry 3 ${max:+--max-time "$max" --retry-max-time "$max"} -A "$UA" -o "$dest.part" "$url" || { rm -f "$dest.part" && return 1; }
  if [[ $dest == *.zip ]] && ! python3 -I -c 'import sys, zipfile
sys.exit(bool(zipfile.ZipFile(sys.argv[1]).testzip()))' "$dest.part" 2>/dev/null; then
    err="$url gave a broken zip"
  elif [[ -n $check ]] && ! $check "$dest.part"; then
    err="$url is not what the engine reads; keeping the file there is"
  fi
  [[ -n $err ]] && echo "error: $err" >&2 && rm -f "$dest.part" && return 1
  mv "$dest.part" "$dest"
}
register_ok() { zip_csv_ok "$1" .csv "ADR_STATUS,ADR_NUMBER,ADR_EASTING,ADR_NORTHING,STN_LABEL" 1000000 lv95 ADR_EASTING ADR_NORTHING; }
register() {
  fetch "$GEO/ch.swisstopo.amtliches-gebaeudeadressverzeichnis/amtliches-gebaeudeadressverzeichnis_ch/amtliches-gebaeudeadressverzeichnis_ch_2056.csv.zip" \
    "$RAW"/register/adr.csv.zip register_ok 1200 ||
    keep_or_warn "$RAW"/register/adr.csv.zip "no building address register; using OSM addresses only"
}
occupancy_ok() {
  python3 -I -c 'import json, re, sys, zipfile
z = zipfile.ZipFile(sys.argv[1])
d = json.loads(z.read(min((n for n in z.namelist() if re.fullmatch(r"\d{4}-\d{2}-\d{2}/operator-\d+\.json", n)), key=lambda n: z.getinfo(n).file_size)))
sys.exit(0 if d.get("operatorRef") and d.get("opDate") and (t := d.get("trains")) and "sections" in t[0] else 1)' "$1"
}
occupancy() {
  local refresh=${1:-$refresh}
  fetch "$OTD/en/dataset/occupancy-forecast-json-dataset/permalink" "$OCCUPANCY"/occupancy.zip occupancy_ok 900 && return 0
  keep_or_warn "$OCCUPANCY"/occupancy.zip "no occupancy forecast"
  return 1
}
zip_csv_ok() { # zip_csv_ok <zip> <suffix> <cols_csv> <min_ok> <mode:plz|lv95> [e_col n_col]
  python3 -I -c 'import io, sys, zipfile
path, suf, cols, need, mode = sys.argv[1], sys.argv[2].lower(), sys.argv[3].split(","), int(sys.argv[4]), sys.argv[5]
ec, nc = (sys.argv[6], sys.argv[7]) if len(sys.argv) > 7 else ("E", "N")
z = zipfile.ZipFile(path)
f = io.TextIOWrapper(z.open(next(n for n in z.namelist() if n.lower().endswith(suf))), encoding="utf-8-sig")
head = f.readline().rstrip("\r\n").split(";")
assert set(cols) <= set(head)
rows = (r for l in f if len(r := l.rstrip("\r\n").split(";")) == len(head))
if mode == "plz":
    pc = head.index("PLZ4")
    sys.exit(0 if sum(len(r[pc]) == 4 and r[pc].isdigit() for r in rows) >= need else 1)
ok, e, n = 0, head.index(ec), head.index(nc)
for r in rows:
    try:
        if (ok := ok + (2480000 <= float(r[e]) <= 2840000 and 1070000 <= float(r[n]) <= 1300000)) >= need:
            sys.exit(0)
    except ValueError:
        pass
sys.exit(1)' "$@"
}
localities_ok() { zip_csv_ok "$1" .csv "Ortschaftsname,PLZ4,Gemeindename,E,N" 3000 plz; }
names_ok() { zip_csv_ok "$1" _pkt.csv "UUID,NAME,OBJEKTART,E,N" 100000 lv95; }
search_inputs() {
  local dest=$RAW/localities/plz.csv.zip url refresh=1
  young "$dest" 7 && echo "have  $dest" ||
    fetch "$GEO/ch.swisstopo-vd.ortschaftenverzeichnis_plz/ortschaftenverzeichnis_plz/ortschaftenverzeichnis_plz_4326.csv.zip" "$dest" localities_ok 300 ||
    keep_or_warn "$dest" "no directory of localities and postcodes; the search knows OpenStreetMap's places only"
  dest=$RAW/names/swissnames3d.csv.zip
  young "$dest" 30 && echo "have  $dest" && return 0
  url=$(curl -fsSL --retry 3 --max-time 60 -A "$UA" "$GEO/api/stac/v0.9/collections/ch.swisstopo.swissnames3d/items" |
    grep -oE 'https://[^"]*/swissnames3d_[0-9]{4}_2056\.csv\.zip' | sort -u | tail -n 1) || true
  if [[ -n $url && -s $dest && $(cat "$dest.url" 2>/dev/null) == "$url" ]]; then
    touch "$dest"
    echo "have  $dest (the newest edition)"
  elif [[ -n $url ]] && fetch "$url" "$dest" names_ok 900; then
    echo "$url" >"$dest.url"
  else
    keep_or_warn "$dest" "no swissNAMES3D; the search knows OpenStreetMap's places only"
  fi
}
liechtenstein() {
  fetch "https://download.geofabrik.de/europe/liechtenstein/liechtenstein-latest.osm.pbf" "$RAW"/osm/liechtenstein-latest.osm.pbf "" 300 ||
    keep_or_warn "$RAW"/osm/liechtenstein-latest.osm.pbf "no map of Liechtenstein"
}
case "$MODE" in
  --register)
    register; exit
    ;;
  --occupancy)
    occupancy 1; exit
    ;;
  --search)
    search_inputs; exit
    ;;
esac
timetable_year() { # self-contained: extracted by deploy/deploy.sh; switches on 2nd Sunday of December
  local d=${1:-$(date +%F)} y first
  y=${d:0:4}
  first=$(((7 - $(date -d "$y-12-01" +%u)) % 7 + 1))
  [[ ! $d < $(printf '%s-12-%02d' "$y" $((first + 7))) ]] && echo $((y + 1)) || echo "$y"
}
dataset=${KANTE_GTFS_DATASET:-timetable-$(timetable_year)-gtfs2020}
ahead=$(timetable_year "$(date -d "+${KANTE_GTFS_AHEAD_DAYS:-30} days" +%F)")
next=
[[ -z ${KANTE_GTFS_DATASET:-} && $ahead != "$(timetable_year)" ]] && next=timetable-$ahead-gtfs2020
for f in "$RAW"/gtfs/timetable-*-gtfs2020.zip; do
  [[ $f == "$RAW/gtfs/$next.zip" ]] || rm -f "$f"
done
join_next() {
  [[ -n $next ]] || return 0
  { fetch "$OTD/en/dataset/$next/permalink" "$RAW/gtfs/$next.zip" || [[ -s $RAW/gtfs/$next.zip ]]; } &&
    python3 -I scripts/merge-gtfs.py "$1" "$RAW/gtfs/$next.zip" "$1.joined" &&
    mv "$1.joined" "$1" && echo "joined $next to $dataset" && return 0
  rm -f "$1.joined"
  warn "could not join $next (not published yet?); $dataset alone"
}
have=$(cat "$RAW"/gtfs/DATASET 2>/dev/null || true)
if [[ $have != "$dataset" || $refresh -eq 1 || ! -s "$RAW"/gtfs/gtfs.zip ]]; then
  [[ $have != "$dataset" ]] && echo "timetable: ${have:-none} -> $dataset"
  rm -f "$RAW"/gtfs/gtfs.next.zip
  if fetch "$OTD/en/dataset/$dataset/permalink" "$RAW"/gtfs/gtfs.next.zip; then
    join_next "$RAW"/gtfs/gtfs.next.zip
    mv "$RAW"/gtfs/gtfs.next.zip "$RAW"/gtfs/gtfs.zip
    echo "$dataset" >"$RAW"/gtfs/DATASET
  elif [[ -s "$RAW"/gtfs/gtfs.zip ]]; then
    warn "could not fetch $dataset; keeping ${have:-the timetable there is}"
  else
    exit 1
  fi
else
  echo "have  $RAW/gtfs/gtfs.zip ($dataset)"
fi
atlas() { # atlas <dataset id> <file name> <dest>
  local url
  url=$(curl -fsSL --retry 3 -A "$UA" "$OTD/dataset/$1" | grep -oE "https://[^\"']*/dataset/$1/resource/[^\"']*/download/$2" | head -n 1) || true
  [[ -n "$url" ]] && fetch "$url" "$3" && return 0
  [[ -s "$3" ]] && echo "keep  $3 (could not fetch $2)" && return 0
  echo "error: could not fetch $2 from $OTD/dataset/$1" >&2
  return 1
}
atlas b06d90be-91c6-440e-ab97-09f579d2fad0 actual-date-world-traffic-point.csv "$RAW"/atlas/traffic-point.csv
atlas 52c157d0-e6bc-406b-8e7d-63713aa28585 actual-date-sectors-and-sector-groups.csv "$RAW"/atlas/sectors.csv
atlas 8e5931a6-b4aa-456a-9be4-498f28168861 actual-date-platform.csv "$RAW"/atlas/prm-platform.csv
fetch "https://download.geofabrik.de/europe/switzerland-latest.osm.pbf" "$RAW"/osm/switzerland-latest.osm.pbf ||
  { [[ -s "$RAW"/osm/switzerland-latest.osm.pbf ]] && echo "keep  $RAW/osm/switzerland-latest.osm.pbf (could not fetch a new one)" || exit 1; }
liechtenstein
register
occupancy || true
search_inputs
printf '\nRaw data ready in %s.\n' "$RAW"
