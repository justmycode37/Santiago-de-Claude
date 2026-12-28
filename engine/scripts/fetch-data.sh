#!/usr/bin/env bash
# Download raw Kante inputs into data/raw (or $KANTE_RAW). Safe to re-run; pass --refresh to re-fetch.
# Modes: [--refresh | --register | --search | --elevation | --occupancy | --border | --wikidata]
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
die() { echo "error: $*" >&2 && exit 1; }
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
register_ok() { # self-contained: extracted by deploy/deploy.sh
  python3 -I -c 'import io, sys, zipfile
z = zipfile.ZipFile(sys.argv[1])
f = io.TextIOWrapper(z.open(next(n for n in z.namelist() if n.endswith(".csv"))), encoding="utf-8-sig")
head, need = f.readline().rstrip("\r\n").split(";"), ("ADR_STATUS", "ADR_NUMBER", "ADR_EASTING", "ADR_NORTHING", "STN_LABEL")
assert set(need) <= set(head)
st, nb, e, n = (head.index(c) for c in need[:4])
ok = 0
for r in (l.rstrip("\r\n").split(";") for l in f):
    if len(r) == len(head) and r[st] == "real" and r[nb]:
        try:
            if (ok := ok + (2480000 <= float(r[e]) <= 2840000 and 1070000 <= float(r[n]) <= 1300000)) >= 1000000:
                sys.exit(0)
        except ValueError:
            pass
sys.exit(1)' "$1"
}
register() {
  fetch "$GEO/ch.swisstopo.amtliches-gebaeudeadressverzeichnis/amtliches-gebaeudeadressverzeichnis_ch/amtliches-gebaeudeadressverzeichnis_ch_2056.csv.zip" \
    "$RAW"/register/adr.csv.zip register_ok 1200 ||
    keep_or_warn "$RAW"/register/adr.csv.zip "no building address register; the engine will have OpenStreetMap's doors only"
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
  keep_or_warn "$OCCUPANCY"/occupancy.zip "no occupancy forecast; the engine will have none"
  return 1
}
zip_csv_ok() { # zip_csv_ok <zip> <suffix> <cols_csv> <min_ok> <mode:plz|lv95>
  python3 -I -c 'import io, sys, zipfile
path, suf, cols, need, mode = sys.argv[1], sys.argv[2].lower(), sys.argv[3].split(","), int(sys.argv[4]), sys.argv[5]
z = zipfile.ZipFile(path)
f = io.TextIOWrapper(z.open(next(n for n in z.namelist() if n.lower().endswith(suf))), encoding="utf-8-sig")
head = f.readline().rstrip("\r\n").split(";")
assert set(cols) <= set(head)
rows = (r for l in f if len(r := l.rstrip("\r\n").split(";")) == len(head))
if mode == "plz":
    pc = head.index("PLZ4")
    sys.exit(0 if sum(len(r[pc]) == 4 and r[pc].isdigit() for r in rows) >= need else 1)
ok, e, n = 0, head.index("E"), head.index("N")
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
BORDER_REGIONS=(austria france/rhone-alpes germany/baden-wuerttemberg/freiburg-regbez france/alsace germany/baden-wuerttemberg/tuebingen-regbez
  italy/nord-ovest france/franche-comte germany/bayern/schwaben italy/nord-est france/lorraine germany/baden-wuerttemberg/karlsruhe-regbez
  luxembourg germany/baden-wuerttemberg/stuttgart-regbez france/champagne-ardenne france/bourgogne france/auvergne france/ile-de-france
  france/centre germany/saarland)
liechtenstein() {
  fetch "https://download.geofabrik.de/europe/liechtenstein/liechtenstein-latest.osm.pbf" "$RAW"/osm/liechtenstein-latest.osm.pbf "" 300 ||
    keep_or_warn "$RAW"/osm/liechtenstein-latest.osm.pbf "no map of Liechtenstein"
}
cannot_cut() { # self-contained: extracted by deploy/test_deploy.sh
  if [[ -n ${KANTE_REQUIRE_BORDER:-} ]]; then
    echo "error: $1: walks abroad would have no ways (KANTE_REQUIRE_BORDER)" >&2
    return 1
  fi
  echo "warning: $1: walks abroad have no ways" >&2
}
border() { # self-contained (with cannot_cut): extracted by deploy/test_deploy.sh
  local bin=${KANTE_BIN:-$(command -v kante || echo rust/target/release/kante)} tmp r name out lockfd deadline left why=
  [[ -x $bin ]] || why="no kante binary ($bin) to cut the countries around with"
  [[ -n $why || -s "$RAW"/gtfs/gtfs.zip ]] || why="no timetable ($RAW/gtfs/gtfs.zip) to cut the countries around by"
  if [[ -n $why ]]; then
    cannot_cut "$why"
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
  deadline=$((SECONDS + ${KANTE_BORDER_MAX_SECONDS:-2400}))
  for r in "${BORDER_REGIONS[@]}"; do
    name=${r##*/}
    out=$RAW/osm/border/$name.osm.pbf
    [[ -s $out && -n $(find "$out" -mtime -30 2>/dev/null) ]] && echo "have  $out" && continue
    left=$((deadline - SECONDS))
    ((left < 60)) && echo "later $out (out of time for the countries around this run)" && continue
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
  local bin=${KANTE_BIN:-rust/target/release/kante} pbf=$RAW/osm/switzerland-latest.osm.pbf lockfd list why=
  [[ -x $bin || ! -x $bin.exe ]] || bin=$bin.exe
  [[ -x $bin ]] || why="no engine at $bin to list the Wikidata items (cargo build --release, or KANTE_BIN): no pictures fetched"
  [[ -n $why || -s $pbf ]] || why="no $pbf: no Wikidata items to fetch"
  [[ -n $why ]] && warn "$why" && return 0
  mkdir -p "$RAW/wikidata"
  exec {lockfd}>"$RAW/wikidata/.lock"
  command -v flock >/dev/null && ! flock -w 3600 "$lockfd" && warn "another fetch of Wikidata's pictures is still running" && return 0
  list=$(mktemp)
  trap "rm -f '$list'" EXIT # the name now: list is local, gone when the trap runs
  "$bin" wikidata-wanted --data "$(dirname "$RAW")" >"$list" || { warn "$bin could not list the Wikidata items: no pictures fetched" && return 0; }
  echo "fetch $RAW/wikidata/pictures.tsv"
  python3 -I scripts/wikidata-pictures.py --cache "$RAW/wikidata/pictures.tsv" --qids "$list" \
    ${KANTE_WIKIDATA_MAX_SECONDS:+--max-seconds "$KANTE_WIKIDATA_MAX_SECONDS"} \
    ${KANTE_WIKIDATA_NEW_ONLY:+--new-only} || warn "some Wikidata pictures could not be fetched; trying again next time"
}
DEM_URL=$GEO/ch.swisstopo.swissaltiregio/swissaltiregio/swissaltiregio_2056_5728.tif
dem_ok() { [[ -s $1 ]] && [[ $(head -c 4 "$1" | od -An -tx1 | tr -d ' \n') == 49492b00 ]] && (($(stat -c %s "$1") > 5000000000)); }
fetch_elevation() {
  mkdir -p "$RAW/dem"
  if [[ -z ${KANTE_DEM_FILE:-} ]]; then
    [[ -s $RAW/dem/URL ]] && echo "have  $RAW/dem/URL" && return 0
    local code
    code=$(curl -fsSL --retry 3 -r 0-7 -A "$UA" -o /dev/null -w '%{http_code}' "$DEM_URL") || die "$DEM_URL does not answer"
    [[ $code == 206 ]] || die "$DEM_URL does not answer range requests (status $code)"
    echo "$DEM_URL" >"$RAW/dem/URL"
    echo "wrote $RAW/dem/URL"
    return 0
  fi
  local dest=$RAW/dem/swissaltiregio.tif head size etag have reserve=${KANTE_DEM_RESERVE:-20000000000} avail rc=0 code got
  dem_ok "$dest" && echo "have  $dest" && return 0
  head=$(curl -fsSIL --retry 3 -A "$UA" "$DEM_URL" | awk '/^HTTP\//{b=""} {b=b $0 "\n"} END{printf "%s", b}') || die "$DEM_URL does not answer"
  size=$(grep -i '^content-length:' <<<"$head" | tail -n 1 | tr -dc '0-9' || true)
  etag=$(grep -i '^etag:' <<<"$head" | tail -n 1 | cut -d: -f2- | tr -d ' \r' || true)
  [[ $etag == W/* ]] && etag=''
  [[ -n $size ]] && ((size > 0)) || die "$DEM_URL gives no size: not fetching 10 GB that cannot be checked"
  have=$(stat -c %s "$dest.part" 2>/dev/null || echo 0)
  [[ -e $dest.part ]] && { [[ -z $etag || $(cat "$dest.part.etag" 2>/dev/null) != "$etag" ]] || ((have > size)); } && rm -f "$dest.part" && have=0
  echo "$etag" >"$dest.part.etag"
  if ((have < size)); then
    avail=$(df --output=avail -B1 "$RAW/dem" 2>/dev/null | tail -n 1 | tr -dc '0-9' || true)
    if [[ -z $avail ]] || ((avail < size - have + reserve)); then
      [[ -e $dest.part ]] || rm -f "$dest.part.etag"
      [[ -z $avail ]] && die "cannot tell how much room there is in $RAW/dem: not fetching 10 GB"
      die "$(((size - have) / 1000000000)) GB more for the terrain model and $((reserve / 1000000000)) GB beside it" \
        "do not fit in the $((avail / 1000000000)) GB free: not fetching it"
    fi
    echo "fetch $dest (10 GB)"
    code=$(curl -fSL ${etag:+-C -} --max-filesize "$((size - have))" ${KANTE_DEM_MAX_TIME:+--max-time "$KANTE_DEM_MAX_TIME"} \
      -A "$UA" ${etag:+-H "If-Match: $etag"} -w '%{http_code}' -o "$dest.part" "$DEM_URL") || rc=$?
    if ((rc)); then
      { [[ -z $etag || $code == 412 || $code == 416 ]] || ((rc == 33 || rc == 23 || rc == 63)); } && rm -f "$dest.part" "$dest.part.etag"
      exit 1
    fi
  fi
  got=$(stat -c %s "$dest.part" 2>/dev/null || echo 0)
  if [[ $got != "$size" ]] || ! dem_ok "$dest.part"; then
    rm -f "$dest.part" "$dest.part.etag"
    die "$DEM_URL gave $got bytes of $size, not the terrain model the engine reads"
  fi
  mv "$dest.part" "$dest"
  rm -f "$dest.part.etag"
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
  --border)
    liechtenstein
    border; exit
    ;;
  --wikidata)
    fetch_wikidata; exit
    ;;
  --elevation)
    fetch_elevation; exit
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
border
register
occupancy || true
search_inputs
printf '\nRaw data ready in %s.\n' "$RAW"
