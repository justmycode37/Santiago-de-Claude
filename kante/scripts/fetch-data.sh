#!/usr/bin/env bash
# Download raw Kante inputs into data/raw (or $KANTE_RAW). Safe to re-run; pass --refresh to re-fetch.
# Modes: [--refresh | --register | --search | --elevation | --occupancy | --border | --wikidata]
set -euo pipefail
cd "$(dirname "$0")/.."

MODE=${1:-}
refresh=0
[[ $MODE == --refresh ]] && refresh=1
OTD=https://data.opentransportdata.swiss
RAW=${KANTE_RAW:-data/raw}
UA="kante-prototype/0.1"
OCCUPANCY=${KANTE_OCCUPANCY:-$(dirname "$RAW")/occupancy}

fetch() { # fetch <url> <dest> [check [max_s]]
  local url=$1 dest=$2 check=${3:-} max=${4:-}
  if [[ -s "$dest" && $refresh -eq 0 ]]; then
    echo "have  $dest"
    return
  fi
  mkdir -p "$(dirname "$dest")"
  echo "fetch $dest"
  if ! curl -fSL --retry 3 ${max:+--max-time "$max" --retry-max-time "$max"} -A "$UA" -o "$dest.part" "$url"; then
    rm -f "$dest.part"
    return 1
  fi
  if [[ $dest == *.zip ]] && ! python3 -I -c 'import sys, zipfile; sys.exit(0 if zipfile.ZipFile(sys.argv[1]).testzip() is None else 1)' "$dest.part" 2>/dev/null; then
    echo "error: $url gave a broken zip" >&2
    rm -f "$dest.part"
    return 1
  fi
  if [[ -n $check ]] && ! $check "$dest.part"; then
    echo "error: $url is not what the engine reads; keeping the file there is" >&2
    rm -f "$dest.part"
    return 1
  fi
  mv "$dest.part" "$dest"
}

young() { [[ -s $1 && -n $(find "$1" -mtime "-$2" 2>/dev/null) ]]; }

REGISTER_URL=https://data.geo.admin.ch/ch.swisstopo.amtliches-gebaeudeadressverzeichnis/amtliches-gebaeudeadressverzeichnis_ch/amtliches-gebaeudeadressverzeichnis_ch_2056.csv.zip
register_ok() { # self-contained: extracted by deploy/deploy.sh
  python3 -I -c '
import io, sys, zipfile
z = zipfile.ZipFile(sys.argv[1])
names = [n for n in z.namelist() if n.endswith(".csv")]
if not names: sys.exit(1)
f = io.TextIOWrapper(z.open(names[0]), encoding="utf-8-sig")
head = f.readline().rstrip("\r\n").split(";")
need = ["ADR_STATUS", "ADR_NUMBER", "ADR_EASTING", "ADR_NORTHING", "STN_LABEL"]
if not set(need) <= set(head): sys.exit(1)
st, nb, e, n = (head.index(c) for c in need[:4])
ok = 0
for line in f:
    r = line.rstrip("\r\n").split(";")
    if len(r) != len(head) or r[st] != "real" or not r[nb]: continue
    try: x, y = float(r[e]), float(r[n])
    except ValueError: continue
    if 2480000 <= x <= 2840000 and 1070000 <= y <= 1300000:
        ok += 1
        if ok >= 1000000: sys.exit(0)
sys.exit(1)' "$1"
}

register() {
  if ! fetch "$REGISTER_URL" "$RAW"/register/adr.csv.zip register_ok 1200; then
    if [[ -s "$RAW"/register/adr.csv.zip ]]; then echo "keep  $RAW/register/adr.csv.zip (could not fetch a new one)"
    else echo "warning: no building address register; the engine will have OpenStreetMap's doors only" >&2; fi
  fi
}

occupancy_ok() {
  python3 -I -c '
import json, re, sys, zipfile
z = zipfile.ZipFile(sys.argv[1])
names = sorted(n for n in z.namelist() if re.fullmatch(r"\d{4}-\d{2}-\d{2}/operator-\d+\.json", n))
if not names: sys.exit(1)
d = json.loads(z.read(min(names, key=lambda n: z.getinfo(n).file_size)))
t = d.get("trains") or []
sys.exit(0 if d.get("operatorRef") and d.get("opDate") and t and "sections" in t[0] else 1)' "$1"
}

occupancy() {
  if ! fetch "$OTD/en/dataset/occupancy-forecast-json-dataset/permalink" "$OCCUPANCY"/occupancy.zip occupancy_ok 900; then
    if [[ -s "$OCCUPANCY"/occupancy.zip ]]; then echo "keep  $OCCUPANCY/occupancy.zip (could not fetch a new one)"
    else echo "warning: no occupancy forecast; the engine will have none" >&2; fi
    return 1
  fi
}

LOCALITIES_URL=https://data.geo.admin.ch/ch.swisstopo-vd.ortschaftenverzeichnis_plz/ortschaftenverzeichnis_plz/ortschaftenverzeichnis_plz_4326.csv.zip
NAMES_STAC=https://data.geo.admin.ch/api/stac/v0.9/collections/ch.swisstopo.swissnames3d/items

localities_ok() {
  python3 -I -c '
import io, sys, zipfile
z = zipfile.ZipFile(sys.argv[1])
names = [n for n in z.namelist() if n.lower().endswith(".csv")]
if not names: sys.exit(1)
f = io.TextIOWrapper(z.open(names[0]), encoding="utf-8-sig")
head = f.readline().rstrip("\r\n").split(";")
if not {"Ortschaftsname", "PLZ4", "Gemeindename", "E", "N"} <= set(head): sys.exit(1)
pc = head.index("PLZ4")
ok = sum(1 for l in f if (r := l.rstrip("\r\n").split(";")) and len(r) == len(head) and len(r[pc]) == 4 and r[pc].isdigit())
sys.exit(0 if ok >= 3000 else 1)' "$1"
}

names_ok() {
  python3 -I -c '
import io, sys, zipfile
z = zipfile.ZipFile(sys.argv[1])
names = [n for n in z.namelist() if n.upper().endswith("_PKT.CSV")]
if not names: sys.exit(1)
f = io.TextIOWrapper(z.open(names[0]), encoding="utf-8-sig")
head = f.readline().rstrip("\r\n").split(";")
if not {"UUID", "NAME", "OBJEKTART", "E", "N"} <= set(head): sys.exit(1)
e, n, ok = head.index("E"), head.index("N"), 0
for line in f:
    r = line.rstrip("\r\n").split(";")
    if len(r) != len(head): continue
    try: x, y = float(r[e]), float(r[n])
    except ValueError: continue
    if 2480000 <= x <= 2840000 and 1070000 <= y <= 1300000:
        ok += 1
        if ok >= 100000: sys.exit(0)
sys.exit(1)' "$1"
}

search_inputs() {
  local dest url refresh=1
  dest=$RAW/localities/plz.csv.zip
  if young "$dest" 7; then echo "have  $dest"
  elif ! fetch "$LOCALITIES_URL" "$dest" localities_ok 300; then
    if [[ -s $dest ]]; then echo "keep  $dest (could not fetch a new one)"
    else echo "warning: no directory of localities and postcodes; the search knows OpenStreetMap's places only" >&2; fi
  fi
  dest=$RAW/names/swissnames3d.csv.zip
  if young "$dest" 30; then echo "have  $dest"; return 0; fi
  url=$(curl -fsSL --retry 3 --max-time 60 -A "$UA" "$NAMES_STAC" | grep -oE 'https://[^"]*/swissnames3d_[0-9]{4}_2056\.csv\.zip' | sort -u | tail -n 1) || true
  if [[ -n $url && -s $dest && $(cat "$dest.url" 2>/dev/null) == "$url" ]]; then
    touch "$dest"
    echo "have  $dest (the newest edition)"
  elif [[ -n $url ]] && fetch "$url" "$dest" names_ok 900; then
    echo "$url" > "$dest.url"
  elif [[ -s $dest ]]; then echo "keep  $dest (could not fetch a new one)"
  else echo "warning: no swissNAMES3D; the search knows OpenStreetMap's places only" >&2; fi
}

BORDER_REGIONS=(
  austria france/rhone-alpes germany/baden-wuerttemberg/freiburg-regbez france/alsace
  germany/baden-wuerttemberg/tuebingen-regbez italy/nord-ovest france/franche-comte
  germany/bayern/schwaben italy/nord-est france/lorraine germany/baden-wuerttemberg/karlsruhe-regbez
  luxembourg germany/baden-wuerttemberg/stuttgart-regbez france/champagne-ardenne
  france/bourgogne france/auvergne france/ile-de-france france/centre germany/saarland
)

liechtenstein() {
  if ! fetch "https://download.geofabrik.de/europe/liechtenstein/liechtenstein-latest.osm.pbf" "$RAW"/osm/liechtenstein-latest.osm.pbf "" 300; then
    if [[ -s "$RAW"/osm/liechtenstein-latest.osm.pbf ]]; then echo "keep  $RAW/osm/liechtenstein-latest.osm.pbf (could not fetch a new one)"
    else echo "warning: no map of Liechtenstein" >&2; fi
  fi
}

cannot_cut() {
  if [[ -n ${KANTE_REQUIRE_BORDER:-} ]]; then
    echo "error: $1: walks abroad would have no ways (KANTE_REQUIRE_BORDER)" >&2
    return 1
  fi
  echo "warning: $1: walks abroad have no ways" >&2
  return 0
}

border() {
  local bin=${KANTE_BIN:-} tmp r name out lockfd
  [[ -n $bin ]] || bin=$(command -v kante || true)
  [[ -n $bin ]] || bin=engine/target/release/kante
  if [[ ! -x $bin ]]; then
    cannot_cut "no kante binary ($bin) to cut the countries around with"
    return
  fi
  if [[ ! -s "$RAW"/gtfs/gtfs.zip ]]; then
    cannot_cut "no timetable ($RAW/gtfs/gtfs.zip) to cut the countries around by"
    return
  fi
  mkdir -p "$RAW"/osm
  exec {lockfd}>"$RAW"/osm/.border.lock
  if command -v flock >/dev/null && ! flock -w 3600 "$lockfd"; then
    exec {lockfd}>&-
    echo "warning: another fetch of the countries around is still running; keeping what there is" >&2
    return 0
  fi
  tmp=$RAW/osm/.border-tmp
  rm -rf "$tmp"
  mkdir -p "$tmp" "$RAW"/osm/border
  local deadline=$(( SECONDS + ${KANTE_BORDER_MAX_SECONDS:-2400} )) left
  for r in "${BORDER_REGIONS[@]}"; do
    name=${r##*/}
    out=$RAW/osm/border/$name.osm.pbf
    if [[ -s $out && -n $(find "$out" -mtime -30 2>/dev/null) ]]; then
      echo "have  $out"
      continue
    fi
    left=$(( deadline - SECONDS ))
    if (( left < 60 )); then
      echo "later $out (out of time for the countries around this run)"
      continue
    fi
    echo "fetch $out (europe/$r)"
    if curl -fSL --retry 3 --max-time "$left" --retry-max-time "$left" --speed-limit 20000 --speed-time 120 -A "$UA" \
        -o "$tmp/$name.osm.pbf" "https://download.geofabrik.de/europe/$r/$name-latest.osm.pbf" &&
      "$bin" clip --gtfs "$RAW"/gtfs/gtfs.zip --in "$tmp/$name.osm.pbf" --out "$tmp/$name.cut.osm.pbf" && [[ -s $tmp/$name.cut.osm.pbf ]]; then
      mv "$tmp/$name.cut.osm.pbf" "$out"
    elif [[ -s $out ]]; then
      echo "keep  $out (could not fetch or cut a new one)"
    else
      echo "warning: could not fetch or cut europe/$r: walks there have no ways" >&2
    fi
    rm -f "$tmp/$name.osm.pbf" "$tmp/$name.cut.osm.pbf"
  done
  rm -rf "$tmp"
  exec {lockfd}>&-
}

fetch_wikidata() {
  local bin=${KANTE_BIN:-engine/target/release/kante} pbf=$RAW/osm/switzerland-latest.osm.pbf lockfd list
  [[ -x $bin || ! -x $bin.exe ]] || bin=$bin.exe
  if [[ ! -x $bin ]]; then
    echo "warning: no engine at $bin to list the Wikidata items (cargo build --release, or KANTE_BIN): no pictures fetched" >&2
    return 0
  fi
  if [[ ! -s $pbf ]]; then
    echo "warning: no $pbf: no Wikidata items to fetch" >&2
    return 0
  fi
  mkdir -p "$RAW/wikidata"
  exec {lockfd}>"$RAW/wikidata/.lock"
  if command -v flock >/dev/null && ! flock -w 3600 "$lockfd"; then
    echo "warning: another fetch of Wikidata's pictures is still running" >&2
    return 0
  fi
  list=$(mktemp)
  trap 'rm -f "$list"' EXIT
  if ! "$bin" wikidata-wanted --data "$(dirname "$RAW")" > "$list"; then
    echo "warning: $bin could not list the Wikidata items: no pictures fetched" >&2
    return 0
  fi
  echo "fetch $RAW/wikidata/pictures.tsv"
  python3 -I scripts/wikidata-pictures.py --cache "$RAW/wikidata/pictures.tsv" --qids "$list" \
    ${KANTE_WIKIDATA_MAX_SECONDS:+--max-seconds "$KANTE_WIKIDATA_MAX_SECONDS"} \
    ${KANTE_WIKIDATA_NEW_ONLY:+--new-only} || echo "warning: some Wikidata pictures could not be fetched; trying again next time" >&2
}

DEM_URL=https://data.geo.admin.ch/ch.swisstopo.swissaltiregio/swissaltiregio/swissaltiregio_2056_5728.tif
dem_ok() {
  [[ -s $1 ]] && [[ $(head -c 4 "$1" | od -An -tx1 | tr -d ' \n') == 49492b00 ]] && (( $(stat -c %s "$1") > 5000000000 ))
}

fetch_elevation() {
  mkdir -p "$RAW/dem"
  if [[ -z ${KANTE_DEM_FILE:-} ]]; then
    if [[ -s $RAW/dem/URL ]]; then echo "have  $RAW/dem/URL"; return 0; fi
    local code
    code=$(curl -fsSL --retry 3 -r 0-7 -A "$UA" -o /dev/null -w '%{http_code}' "$DEM_URL") || { echo "error: $DEM_URL does not answer" >&2; exit 1; }
    [[ $code == 206 ]] || { echo "error: $DEM_URL does not answer range requests (status $code)" >&2; exit 1; }
    echo "$DEM_URL" > "$RAW/dem/URL"
    echo "wrote $RAW/dem/URL"
    return 0
  fi
  local dest=$RAW/dem/swissaltiregio.tif head size etag have reserve avail rc=0 code got
  if dem_ok "$dest"; then echo "have  $dest"; return 0; fi
  head=$(curl -fsSIL --retry 3 -A "$UA" "$DEM_URL") || { echo "error: $DEM_URL does not answer" >&2; exit 1; }
  head=$(awk '/^HTTP\//{b=""} {b=b $0 "\n"} END{printf "%s", b}' <<<"$head")
  size=$(grep -i '^content-length:' <<<"$head" | tail -n 1 | tr -dc '0-9' || true)
  etag=$(grep -i '^etag:' <<<"$head" | tail -n 1 | cut -d: -f2- | tr -d ' \r' || true)
  [[ $etag == W/* ]] && etag=''
  if [[ -z $size ]] || (( size <= 0 )); then echo "error: $DEM_URL gives no size: not fetching 10 GB that cannot be checked" >&2; exit 1; fi
  have=$(stat -c %s "$dest.part" 2>/dev/null || echo 0)
  if [[ -e $dest.part ]] && { [[ -z $etag ]] || [[ "$(cat "$dest.part.etag" 2>/dev/null)" != "$etag" ]] || (( have > size )); }; then
    rm -f "$dest.part"
    have=0
  fi
  echo "$etag" > "$dest.part.etag"
  reserve=${KANTE_DEM_RESERVE:-20000000000}
  avail=$(df --output=avail -B1 "$RAW/dem" 2>/dev/null | tail -n 1 | tr -dc '0-9' || true)
  if (( have < size )) && [[ -z $avail ]]; then
    echo "error: cannot tell how much room there is in $RAW/dem: not fetching 10 GB" >&2
    [[ -e $dest.part ]] || rm -f "$dest.part.etag"
    exit 1
  fi
  if (( have < size )) && (( avail < size - have + reserve )); then
    echo "error: $(( (size - have) / 1000000000 )) GB more for the terrain model and $(( reserve / 1000000000 )) GB beside it do not fit in the $(( avail / 1000000000 )) GB free: not fetching it" >&2
    [[ -e $dest.part ]] || rm -f "$dest.part.etag"
    exit 1
  fi
  if (( have < size )); then
    echo "fetch $dest (10 GB)"
    code=$(curl -fSL ${etag:+-C -} --max-filesize "$(( size - have ))" ${KANTE_DEM_MAX_TIME:+--max-time "$KANTE_DEM_MAX_TIME"} -A "$UA" ${etag:+-H "If-Match: $etag"} -w '%{http_code}' -o "$dest.part" "$DEM_URL") || rc=$?
    if (( rc )); then
      if [[ -z $etag || $code == 412 || $code == 416 ]] || (( rc == 33 || rc == 23 || rc == 63 )); then rm -f "$dest.part" "$dest.part.etag"; fi
      exit 1
    fi
  fi
  got=$(stat -c %s "$dest.part" 2>/dev/null || echo 0)
  if [[ $got != "$size" ]] || ! dem_ok "$dest.part"; then
    echo "error: $DEM_URL gave $got bytes of $size, not the terrain model the engine reads" >&2
    rm -f "$dest.part" "$dest.part.etag"
    exit 1
  fi
  mv "$dest.part" "$dest"
  rm -f "$dest.part.etag"
}

case "$MODE" in
  --register) register; exit 0 ;;
  --occupancy) refresh=1; occupancy; exit ;;
  --search) search_inputs; exit 0 ;;
  --border) liechtenstein; border; exit 0 ;;
  --wikidata) fetch_wikidata; exit 0 ;;
  --elevation) fetch_elevation; exit 0 ;;
esac

timetable_year() { # timetable_year [YYYY-MM-DD]: switches on 2nd Sunday of December
  local d=${1:-$(date +%F)} y dow first
  y=${d:0:4}
  dow=$(date -d "$y-12-01" +%u)
  first=$(( (7 - dow) % 7 + 1 ))
  if [[ ! $d < $(printf '%s-12-%02d' "$y" $((first + 7))) ]]; then echo $((y + 1)); else echo "$y"; fi
}

dataset=${KANTE_GTFS_DATASET:-timetable-$(timetable_year)-gtfs2020}
ahead=$(timetable_year "$(date -d "+${KANTE_GTFS_AHEAD_DAYS:-30} days" +%F)")
next=
[[ -z ${KANTE_GTFS_DATASET:-} && $ahead != "$(timetable_year)" ]] && next=timetable-$ahead-gtfs2020
for f in "$RAW"/gtfs/timetable-*-gtfs2020.zip; do [[ $f == "$RAW/gtfs/$next.zip" ]] || rm -f "$f"; done

join_next() {
  [[ -n $next ]] || return 0
  if { fetch "$OTD/en/dataset/$next/permalink" "$RAW/gtfs/$next.zip" || [[ -s $RAW/gtfs/$next.zip ]]; } &&
    python3 -I scripts/merge-gtfs.py "$1" "$RAW/gtfs/$next.zip" "$1.joined"; then
    mv "$1.joined" "$1"
    echo "joined $next to $dataset"
  else
    rm -f "$1.joined"
    echo "warning: could not join $next (not published yet?); $dataset alone" >&2
  fi
}

have=$(cat "$RAW"/gtfs/DATASET 2>/dev/null || true)
if [[ $have != "$dataset" || $refresh -eq 1 || ! -s "$RAW"/gtfs/gtfs.zip ]]; then
  [[ $have != "$dataset" ]] && echo "timetable: ${have:-none} -> $dataset"
  rm -f "$RAW"/gtfs/gtfs.next.zip
  if fetch "$OTD/en/dataset/$dataset/permalink" "$RAW"/gtfs/gtfs.next.zip; then
    join_next "$RAW"/gtfs/gtfs.next.zip
    mv "$RAW"/gtfs/gtfs.next.zip "$RAW"/gtfs/gtfs.zip
    echo "$dataset" > "$RAW"/gtfs/DATASET
  elif [[ -s "$RAW"/gtfs/gtfs.zip ]]; then
    echo "warning: could not fetch $dataset; keeping ${have:-the timetable there is}" >&2
  else
    exit 1
  fi
else
  echo "have  $RAW/gtfs/gtfs.zip ($dataset)"
fi

atlas() { # atlas <dataset id> <file name> <dest>
  local page url
  page=$(curl -fsSL --retry 3 -A "$UA" "$OTD/dataset/$1") || true
  url=$(grep -oE "https://[^\"']*/dataset/$1/resource/[^\"']*/download/$2" <<<"$page" | head -n 1) || true
  if [[ -z "$url" ]] || ! fetch "$url" "$3"; then
    if [[ -s "$3" ]]; then echo "keep  $3 (could not fetch $2)"; return 0; fi
    echo "error: could not fetch $2 from $OTD/dataset/$1" >&2
    return 1
  fi
}
atlas b06d90be-91c6-440e-ab97-09f579d2fad0 actual-date-world-traffic-point.csv "$RAW"/atlas/traffic-point.csv
atlas 52c157d0-e6bc-406b-8e7d-63713aa28585 actual-date-sectors-and-sector-groups.csv "$RAW"/atlas/sectors.csv
atlas 8e5931a6-b4aa-456a-9be4-498f28168861 actual-date-platform.csv "$RAW"/atlas/prm-platform.csv

if ! fetch "https://download.geofabrik.de/europe/switzerland-latest.osm.pbf" "$RAW"/osm/switzerland-latest.osm.pbf; then
  [[ -s "$RAW"/osm/switzerland-latest.osm.pbf ]] || exit 1
  echo "keep  $RAW/osm/switzerland-latest.osm.pbf (could not fetch a new one)"
fi
liechtenstein
border
register
occupancy || true
search_inputs

echo
echo "Raw data ready in $RAW."
