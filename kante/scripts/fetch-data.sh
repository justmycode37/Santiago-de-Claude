#!/usr/bin/env bash
# Download the raw inputs into data/raw (or into $KANTE_RAW). Safe to re-run:
# existing files are kept unless you pass --refresh.
#
#   scripts/fetch-data.sh [--refresh]
#   scripts/fetch-data.sh --register   only the building address register, if it is not there yet
#   scripts/fetch-data.sh --search     only the search's place directories, if they are missing or old
#   scripts/fetch-data.sh --elevation  only the terrain model: its URL (raw/dem/URL; KANTE_DEM_FILE=1: the 10 GB file),
#                                      if it is not there yet; with KANTE_REGIONS, also each further region's terrain
#                                      tiles' URL (raw/<region>/dem/URL)
#   scripts/fetch-data.sh --occupancy  only the occupancy forecast, always (it is published daily)
#   scripts/fetch-data.sh --border     only Liechtenstein's map and the countries around, where missing or a month old
#                                      (KANTE_REQUIRE_BORDER=1, the engine's host: no binary or timetable to cut them
#                                      with is an error, not a warning; also with --refresh and no option)
#   scripts/fetch-data.sh --colours    only Switzerland's line colours: this repository's list put where the build reads it
#   scripts/fetch-data.sh --wikidata   only Wikidata's photos and logos for the search index, for each region
#                                      KANTE_REGIONS names: those not fetched yet or a month old (needs the engine
#                                      built: KANTE_BIN, else engine/target/release/kante; KANTE_WIKIDATA_NEW_ONLY=1:
#                                      only those not fetched yet)
#
#   KANTE_REGIONS=ch,de,at scripts/fetch-data.sh [--refresh]   also the inputs of the regions named beside
#                                      Switzerland, each by its part scripts/fetch/<region>.sh (scripts/fetch/README.md)
#
# Sources (all open, no key needed):
#   - National GTFS timetable   opentransportdata.swiss (updated Mon + Thu; the
#                               timetable year in force today, see timetable_year)
#   - atlas boarding points      opentransportdata.swiss (daily)
#   - OpenStreetMap Switzerland  download.geofabrik.de   (daily)
#   - OpenStreetMap Liechtenstein and the countries around (Geofabrik; optional: walks at the stops abroad
#                                and across the border). Each region of the countries around is fetched about
#                                once a month and cut by `kante clip` to discs round the timetable's stops; only
#                                the cut is kept, in raw/osm/border/ (kante/docs/CROSS-BORDER.md). With Germany or
#                                Austria in KANTE_REGIONS, the countries around those (border_regions)
#   - Building address register  data.geo.admin.ch (swisstopo, weekly; optional: the doors of
#                                buildings OpenStreetMap maps without one)
#   - Localities and postcodes   data.geo.admin.ch (swisstopo Ortschaftenverzeichnis; optional: "3011",
#                                "3011 Bern" and the villages OpenStreetMap has no place for, in the search)
#   - swissNAMES3D               data.geo.admin.ch (swisstopo, yearly; optional: hamlets, hills, passes,
#                                lakes and the like, ranked below stops and addresses, in the search)
#   - Terrain model              data.geo.admin.ch (swisstopo swissALTIRegio, 10 m, yearly; optional,
#                                --elevation only: the hills walks climb. Without it walks are timed as
#                                if flat. Not downloaded whole: kante build reads the tiles the walks need
#                                at its URL, in ranges, and keeps their heights in raw/dem/terrain.bin
#                                (some 400 MB). Never fetched again once there, not even with --refresh)
#   - Occupancy forecast         opentransportdata.swiss (daily; optional: how full trains are expected to be). Not an
#                                input of `kante build`: the engine reads <data>/occupancy/occupancy.zip while it runs
#                                (kante/engine/crates/server/src/occupancy.rs), so it goes to $KANTE_OCCUPANCY, else
#                                to the folder beside $KANTE_RAW (data/occupancy)
#   - Public and school holidays OpenHolidays (github.com/openpotato/openholidaysapi.data, ODbL; optional: a place's
#                                opening hours on a holiday), of Switzerland and Liechtenstein in raw/calendar/openholidays
#                                (scripts/fetch/calendar.sh; each further region's part fetches its own)
#   - Wikidata pictures          www.wikidata.org (optional, --wikidata only: the photos and brand logos the
#                                search index shows; raw/wikidata/pictures.tsv, see scripts/wikidata.py)
#   - Line colours               not fetched: this repository's tools/line-colors.tsv, put to raw/colours/ch-lines.tsv
set -euo pipefail
cd "$(dirname "$0")/.."

refresh=0
[[ "${1:-}" == "--refresh" ]] && refresh=1
only_register=0
[[ "${1:-}" == "--register" ]] && only_register=1
only_search=0
[[ "${1:-}" == "--search" ]] && only_search=1
only_elevation=0
[[ "${1:-}" == "--elevation" ]] && only_elevation=1
only_occupancy=0
[[ "${1:-}" == "--occupancy" ]] && only_occupancy=1
only_border=0
[[ "${1:-}" == "--border" ]] && only_border=1
only_wikidata=0
[[ "${1:-}" == "--wikidata" ]] && only_wikidata=1
only_colours=0
[[ "${1:-}" == "--colours" ]] && only_colours=1

OTD=https://data.opentransportdata.swiss
RAW=${KANTE_RAW:-data/raw}
UA="kante-prototype/0.1"

fetch() { # fetch <url> <dest> [check [max seconds]]: check is a command run on the downloaded file before it replaces <dest>
  local url=$1 dest=$2 check=${3:-} max=${4:-}
  if [[ -s "$dest" && $refresh -eq 0 ]]; then
    echo "have  $dest"
    return
  fi
  mkdir -p "$(dirname "$dest")"
  echo "fetch $dest"
  # -L: the timetable permalink redirects to a signed storage URL.
  # Explicit returns: this runs inside `if`, where `set -e` does not stop a failed command.
  # max seconds (the register only, which is not worth holding up a build or the timetable for): each try, and the retries together.
  # A .gz is kept compressed: asked for as gzip (and written as sent, not unpacked), compressed here if not sent so.
  local gz=()
  [[ $dest != *.gz ]] || gz=(-H 'Accept-Encoding: gzip')
  if ! curl -fSL --retry 3 ${max:+--max-time "$max" --retry-max-time "$max"} "${gz[@]}" -A "$UA" -o "$dest.part" "$url"; then
    rm -f "$dest.part"
    return 1
  fi
  if [[ $dest == *.gz ]] && ! gzip -t "$dest.part" 2>/dev/null; then
    gzip -n -c "$dest.part" > "$dest.part.gz" && mv "$dest.part.gz" "$dest.part"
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

# Switzerland's line colours (docs/line-colours.md): the list tools/build-line-colors.mts makes, kept in this
# repository (tools/line-colors.tsv), put where the timetable step reads it (`kante regions`). Copied only when it
# differs from the one there: the build makes the timetable again after a new list, as after any changed input.
line_colours() {
  local list=../tools/line-colors.tsv dest=$RAW/colours/ch-lines.tsv
  if [[ ! -s $list ]]; then
    echo "warning: no $list: Switzerland's lines keep the colours there are at $dest" >&2
    return 0
  fi
  if cmp -s "$list" "$dest"; then echo "have  $dest"; return 0; fi
  mkdir -p "$(dirname "$dest")"
  cp "$list" "$dest.part" && mv "$dest.part" "$dest" && echo "put   $dest"
}
if (( only_colours )); then
  line_colours
  exit 0
fi

# The official building address register (~140 MB): an entrance point per building address. Optional: without it
# the engine knows OpenStreetMap's doors only; a failed download keeps the file there is.
REGISTER_URL=https://data.geo.admin.ch/ch.swisstopo.amtliches-gebaeudeadressverzeichnis/amtliches-gebaeudeadressverzeichnis_ch/amtliches-gebaeudeadressverzeichnis_ch_2056.csv.zip
# The register's CSV must have the columns kante-link/src/register.rs reads, or the build would quietly fall back
# to OpenStreetMap's doors.
register_ok() { # the right columns, and over a million real addresses with coordinates in Switzerland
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
  return 0
}
if (( only_register )); then
  register
  exit 0
fi

# The occupancy forecast (~140 MB): a ZIP of YYYY-MM-DD/operator-NN.json, one file per operating day and operator
# (SBB, BLS, Thurbo, SOB, zb), about three months ahead. Replaced only by a download that is one (fetch's .part, then
# mv), so a failed one keeps the forecast there is.
OCCUPANCY=${KANTE_OCCUPANCY:-$(dirname "$RAW")/occupancy}
occupancy_ok() { # a day's file of the profile's shape: an operator, a day and trains with sections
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
if (( only_occupancy )); then
  refresh=1
  occupancy
  exit
fi

# The search's place directories (kante-search's official.rs reads both; each is optional, and a failed download keeps
# the file there is). Fetched when missing or old, whatever --refresh says: the directory of localities and postcodes
# when older than a week; swissNAMES3D (a new edition a year, its URL named by the year) when older than a month, and
# then only when swisstopo's catalogue names another edition.
LOCALITIES_URL=https://data.geo.admin.ch/ch.swisstopo-vd.ortschaftenverzeichnis_plz/ortschaftenverzeichnis_plz/ortschaftenverzeichnis_plz_4326.csv.zip
NAMES_STAC=https://data.geo.admin.ch/api/stac/v0.9/collections/ch.swisstopo.swissnames3d/items
localities_ok() { # the columns official.rs reads, and over 3000 localities with a postcode
  python3 -I -c '
import io, sys, zipfile
z = zipfile.ZipFile(sys.argv[1])
names = [n for n in z.namelist() if n.lower().endswith(".csv")]
if not names: sys.exit(1)
f = io.TextIOWrapper(z.open(names[0]), encoding="utf-8-sig")
head = f.readline().rstrip("\r\n").split(";")
need = ["Ortschaftsname", "PLZ4", "Gemeindename", "E", "N"]
if not set(need) <= set(head): sys.exit(1)
pc = head.index("PLZ4")
ok = 0
for line in f:
    r = line.rstrip("\r\n").split(";")
    if len(r) == len(head) and len(r[pc]) == 4 and r[pc].isdigit(): ok += 1
sys.exit(0 if ok >= 3000 else 1)' "$1"
}
names_ok() { # a point file with the columns official.rs reads, and over 100000 names in Switzerland
  python3 -I -c '
import io, sys, zipfile
z = zipfile.ZipFile(sys.argv[1])
names = [n for n in z.namelist() if n.upper().endswith("_PKT.CSV")]
if not names: sys.exit(1)
f = io.TextIOWrapper(z.open(names[0]), encoding="utf-8-sig")
head = f.readline().rstrip("\r\n").split(";")
need = ["UUID", "NAME", "OBJEKTART", "E", "N"]
if not set(need) <= set(head): sys.exit(1)
e, n = head.index("E"), head.index("N")
ok = 0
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
young() { # young <file> <days>: there, and changed within that many days
  [[ -s $1 && -n $(find "$1" -mtime "-$2" 2>/dev/null) ]]
}
search_inputs() {
  local dest url refresh=1   # (fetch reads refresh: here the age decides)
  dest=$RAW/localities/plz.csv.zip
  if young "$dest" 7; then echo "have  $dest"
  elif ! fetch "$LOCALITIES_URL" "$dest" localities_ok 300; then
    if [[ -s $dest ]]; then echo "keep  $dest (could not fetch a new one)"
    else echo "warning: no directory of localities and postcodes; the search knows OpenStreetMap's places only" >&2; fi
  fi
  dest=$RAW/names/swissnames3d.csv.zip
  if young "$dest" 30; then echo "have  $dest"; return 0; fi
  # the newest edition swisstopo's catalogue names (an item a year)
  url=$(curl -fsSL --retry 3 --max-time 60 -A "$UA" "$NAMES_STAC" | grep -oE 'https://[^"]*/swissnames3d_[0-9]{4}_2056\.csv\.zip' | sort -u | tail -n 1) || true
  if [[ -n $url && -s $dest && $(cat "$dest.url" 2>/dev/null) == "$url" ]]; then
    touch "$dest"   # still the newest: looked at again in a month
    echo "have  $dest (the newest edition)"
  elif [[ -n $url ]] && fetch "$url" "$dest" names_ok 900; then
    echo "$url" > "$dest.url"
  elif [[ -s $dest ]]; then echo "keep  $dest (could not fetch a new one)"
  else echo "warning: no swissNAMES3D; the search knows OpenStreetMap's places only" >&2; fi
  return 0
}
if (( only_search )); then
  search_inputs
  exit 0
fi

# Liechtenstein's map, whole (3 MB, fetched with Switzerland's: its stops, walks, doors and places), and the
# countries around: the Geofabrik regions that hold the timetable's stops abroad at which a journey can walk (in the
# app's map, where a walk can start at a dropped pin or where you are, or with a change to another stop), as measured
# in December 2026 (kante/docs/CROSS-BORDER.md). Each is downloaded (50–800 MB) and cut by `kante clip` to discs
# round the timetable's stops; only the cut (a few MB to tens of MB) is kept. A cut younger than a month is kept, also
# with --refresh; one that cannot be made keeps the cut there is. Optional: without them, walks there have no ways.
# The cut needs the engine: $KANTE_BIN, else `kante` on the PATH, else engine/target/release/kante.
BORDER_REGIONS=(
  austria                                     # Vorarlberg: Feldkirch, Bregenz, Bludenz
  france/rhone-alpes                          # Geneva's French side: Annemasse, Saint-Julien, Évian, Thonon
  germany/baden-wuerttemberg/freiburg-regbez  # Basel's and Schaffhausen's German side: Lörrach, Weil, Konstanz
  france/alsace                               # Basel's French side: Saint-Louis, Mulhouse
  germany/baden-wuerttemberg/tuebingen-regbez # Lake Constance: Friedrichshafen, Ulm
  italy/nord-ovest                            # Ticino's Italian side: Como, Varese, Domodossola; Milano, Tirano
  france/franche-comte                        # the Jura's French side: Pontarlier, Morteau, Belfort
  germany/bayern/schwaben                     # Lindau
  italy/nord-est                              # Val Müstair's Italian side: Mals, Meran
  france/lorraine                             # the rest: changes at stations farther away (Metz, Karlsruhe,
  germany/baden-wuerttemberg/karlsruhe-regbez # Luxembourg, Stuttgart, Troyes, Massy, …)
  luxembourg
  germany/baden-wuerttemberg/stuttgart-regbez
  france/champagne-ardenne
  france/bourgogne
  france/auvergne
  france/ile-de-france
  france/centre
  germany/saarland
)
# With Germany or Austria a region of its own (KANTE_REGIONS: its map is whole, raw/de/osm/germany-latest.osm.pbf or raw/at/osm/austria-latest.osm.pbf), its
# parts leave the list above and the countries round it join it: those whose stops its timetable calls at
# (kante/docs/BUILD.md, "Fetching"). Whole countries where Geofabrik has no parts of them (0.3–1.3 GB each to download).
BORDER_REGIONS_DE=(
  france/nord-pas-de-calais                   # Lille, and the trains to Brussels and Paris
  belgium                                     # Aachen's side: Liège, Brussels
  netherlands                                 # Venlo, Enschede, Arnhem, Groningen; Amsterdam
  denmark                                     # Flensburg's side: Padborg; Copenhagen
  poland/zachodniopomorskie                   # Szczecin, Świnoujście
  poland/lubuskie                             # Słubice, Kostrzyn
  poland/dolnoslaskie                         # Zgorzelec, Wrocław
  czech-republic                              # Děčín, Cheb; Praha
)
BORDER_REGIONS_AT=(
  czech-republic                              # Břeclav, České Budějovice
  slovakia                                    # Bratislava
  hungary                                     # Hegyeshalom, Sopron; Budapest
  slovenia                                    # Maribor, Jesenice; Ljubljana
)
border_regions() { # the list for KANTE_REGIONS: Switzerland alone, the one above as it is
  local regions=",${KANTE_REGIONS:-ch}," r
  {
    for r in "${BORDER_REGIONS[@]}"; do
      [[ $regions == *,at,* && $r == austria ]] && continue
      [[ $regions == *,de,* && $r == germany/* ]] && continue
      echo "$r"
    done
    if [[ $regions == *,de,* ]]; then printf '%s\n' "${BORDER_REGIONS_DE[@]}"; fi
    if [[ $regions == *,at,* ]]; then printf '%s\n' "${BORDER_REGIONS_AT[@]}"; fi
  } | awk '!seen[$0]++'
}
liechtenstein() {
  if ! fetch "https://download.geofabrik.de/europe/liechtenstein/liechtenstein-latest.osm.pbf" "$RAW"/osm/liechtenstein-latest.osm.pbf "" 300; then
    if [[ -s "$RAW"/osm/liechtenstein-latest.osm.pbf ]]; then echo "keep  $RAW/osm/liechtenstein-latest.osm.pbf (could not fetch a new one)"
    else echo "warning: no map of Liechtenstein" >&2; fi
  fi
  return 0
}
# Without a kante binary or a timetable the countries around cannot be cut: a development machine goes on without them
# (a warning), the engine's host must not (KANTE_REQUIRE_BORDER=1, set by deploy/deploy.sh and deploy/refresh-data.sh:
# an error and exit status 1), as an engine built without them does not list "walks-abroad" and the app asks OSRM.
cannot_cut() {
  if [[ -n ${KANTE_REQUIRE_BORDER:-} ]]; then
    echo "error: $1: walks abroad would have no ways (KANTE_REQUIRE_BORDER)" >&2
    return 1
  fi
  echo "warning: $1: walks abroad have no ways" >&2
  return 0
}
border_cut() { # border_cut <kante> <regions> <in> <out> <timetable>…: Switzerland alone, as it always was cut
  local bin=$1 regions=$2 in=$3 out=$4
  shift 4
  if [[ $regions == ch ]]; then "$bin" clip --gtfs "$1" --in "$in" --out "$out"
  else "$bin" clip --regions "$regions" --gtfs "$(IFS=,; echo "$*")" --in "$in" --out "$out"; fi
}
border() {
  local bin=${KANTE_BIN:-} tmp r name out lockfd f
  local regions=${KANTE_REGIONS:-ch} list=() by=("$RAW"/gtfs/gtfs.zip)
  mapfile -t list < <(border_regions)
  # With further regions the cuts are made round their timetables' stops too (`kante clip --regions`), and a cut
  # made for other regions than today's is made again (raw/osm/.border-for/<name> says for which; none: Switzerland
  # alone), also when it is young. A cut that is no longer in the list is removed: its land is a region's now.
  if [[ $regions != ch ]]; then
    for r in $(tr ',' ' ' <<<"$regions"); do
      for f in "$RAW/$r"/gtfs/*.zip; do [[ ! -s $f ]] || by+=("$f"); done
    done
  fi
  for f in "$RAW"/osm/border/*.osm.pbf; do
    [[ -e $f ]] || continue
    name=$(basename "$f" .osm.pbf)
    if ! printf '%s\n' "${list[@]##*/}" | grep -qxF "$name"; then
      echo "drop  $f (not a country around $regions)"
      rm -f "$f" "$RAW/osm/.border-for/$name"
    fi
  done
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
  # one fetch of them at a time (deploy.sh and refresh-data.sh may both ask): the other waits, then finds them fetched
  # (where there is flock: the engine's host; a development machine without it fetches alone anyway)
  mkdir -p "$RAW"/osm
  exec {lockfd}>"$RAW"/osm/.border.lock
  if command -v flock >/dev/null && ! flock -w 3600 "$lockfd"; then
    exec {lockfd}>&-
    echo "warning: another fetch of the countries around is still running; keeping what there is" >&2
    return 0
  fi
  # downloads and cuts are made beside the folder the build reads, and moved in once whole
  tmp=$RAW/osm/.border-tmp
  rm -rf "$tmp"
  mkdir -p "$tmp" "$RAW"/osm/border
  # Optional, and fetched before the build of a new timetable (--refresh): all of it within KANTE_BORDER_MAX_SECONDS
  # (40 minutes unless said), each download within what is left of it and stopped when it stalls; what is not
  # fetched in time keeps the cut there is and is tried again next time.
  local deadline=$(( SECONDS + ${KANTE_BORDER_MAX_SECONDS:-2400} )) left
  for r in "${list[@]}"; do
    name=${r##*/}
    out=$RAW/osm/border/$name.osm.pbf
    if [[ -s $out && -n $(find "$out" -mtime -30 2>/dev/null) && $(cat "$RAW/osm/.border-for/$name" 2>/dev/null || echo ch) == "$regions" ]]; then
      echo "have  $out"
      continue
    fi
    left=$(( deadline - SECONDS ))
    if (( left < 60 )); then
      echo "later $out (out of time for the countries around this run)"
      continue
    fi
    echo "fetch $out (europe/$r)"
    if curl -fSL --retry 3 --max-time "$left" --retry-max-time "$left" --speed-limit 20000 --speed-time 120 -A "$UA"       -o "$tmp/$name.osm.pbf" "https://download.geofabrik.de/europe/$r/$name-latest.osm.pbf" &&
      border_cut "$bin" "$regions" "$tmp/$name.osm.pbf" "$tmp/$name.cut.osm.pbf" "${by[@]}" && [[ -s $tmp/$name.cut.osm.pbf ]]; then
      mv "$tmp/$name.cut.osm.pbf" "$out"
      mkdir -p "$RAW"/osm/.border-for
      echo "$regions" > "$RAW/osm/.border-for/$name"
    elif [[ -s $out ]]; then
      echo "keep  $out (could not fetch or cut a new one)"
    else
      echo "warning: could not fetch or cut europe/$r: walks there have no ways" >&2
    fi
    rm -f "$tmp/$name.osm.pbf" "$tmp/$name.cut.osm.pbf"
  done
  rm -rf "$tmp"
  # the lock goes with the fetch, not with the rest of --refresh (the register, the forecast, the directories): the
  # deploy waiting for it goes on
  exec {lockfd}>&-
  return 0
}
if (( only_border )); then
  liechtenstein
  border
  exit 0
fi

# Wikidata's photos (P18) and brand logos (P154) for the places of the search index, fetched here and read by
# `kante build`, never by the running engine. For each region KANTE_REGIONS names (Switzerland alone when it is not
# set), the engine lists the items its maps' places name (`kante wikidata-wanted --regions`) and the file the region
# table keeps them in (`kante regions`: its search input "pictures"); `scripts/wikidata.py pictures` asks Wikidata for
# those not cached or a month old, politely, and may stop after KANTE_WIKIDATA_MAX_SECONDS (what it fetched is kept;
# the rest next time). Optional: without it the places have the photos OpenStreetMap gives them, and a failure keeps
# the file there is.
if (( only_wikidata )); then
  bin=${KANTE_BIN:-engine/target/release/kante}
  [[ -x $bin || ! -x $bin.exe ]] || bin=$bin.exe
  if [[ ! -x $bin ]]; then
    echo "warning: no engine at $bin to list the Wikidata items (cargo build --release, or KANTE_BIN): no pictures fetched" >&2
    exit 0
  fi
  data=$(dirname "$RAW")
  list=$(mktemp)
  trap 'rm -f "$list"' EXIT
  for region in $(tr ',' ' ' <<<"${KANTE_REGIONS:-ch}"); do
    cache=$("$bin" regions --regions "$region" | awk -F'\t' '$2 == "search" && $3 == "pictures" { print $4 }')
    if [[ -z $cache ]]; then continue; fi
    cache=$data/$cache
    # one fetch of a file at a time (deploy.sh and refresh-data.sh may both ask; they share it and its .part)
    mkdir -p "$(dirname "$cache")"
    exec {lockfd}>"$(dirname "$cache")/.lock"
    if command -v flock >/dev/null && ! flock -w 3600 "$lockfd"; then
      echo "warning: another fetch of $cache is still running" >&2
      exec {lockfd}>&-
      continue
    fi
    if ! "$bin" wikidata-wanted --data "$data" --regions "$region" > "$list"; then
      echo "warning: $bin could not list the Wikidata items of $region (no map?): no pictures fetched for it" >&2
    else
      echo "fetch $cache"
      python3 -I scripts/wikidata.py pictures --cache "$cache" --qids "$list" ${KANTE_WIKIDATA_MAX_SECONDS:+--max-seconds "$KANTE_WIKIDATA_MAX_SECONDS"} ${KANTE_WIKIDATA_NEW_ONLY:+--new-only} || echo "warning: some Wikidata pictures of $region could not be fetched; trying again next time" >&2
    fi
    exec {lockfd}>&-
  done
  exit 0
fi

# swisstopo's terrain model, swissALTIRegio (10 m, a cloud-optimised GeoTIFF of 10 GB): what kante build's
# `elevation` step reads. Downloaded once; a download cut short is resumed, but only from the same edition (its
# ETag), and the file is used only when it has the size the server gives.
DEM_URL=https://data.geo.admin.ch/ch.swisstopo.swissaltiregio/swissaltiregio/swissaltiregio_2056_5728.tif
dem_ok() { # a little-endian BigTIFF of at least 5 GB
  [[ -s $1 ]] && [[ $(head -c 4 "$1" | od -An -tx1 | tr -d ' \n') == 49492b00 ]] && (( $(stat -c %s "$1") > 5000000000 ))
}
# --elevation is every region's terrain: with KANTE_REGIONS naming more, first theirs (the URL of the terrain tiles,
# $RAW/<region>/dem/URL, as each region's part writes it with its other inputs: scripts/fetch/registers-terrain.sh),
# then Switzerland's below
if (( only_elevation )); then
  for region in $(tr ',' ' ' <<<"${KANTE_REGIONS:-ch}"); do
    [[ $region == ch ]] && continue
    (set -euo pipefail; REGION=$region; REGION_RAW=$RAW/$region; source scripts/fetch/registers-terrain.sh; dem_tiles)
  done
fi
if (( only_elevation )) && [[ -z ${KANTE_DEM_FILE:-} ]]; then
  # the model's URL, for kante build: it reads the tiles the walks need there (a third of them, some 3 GB, the first
  # time; a new map, the few more it needs) and keeps the heights they read (raw/dem/terrain.bin)
  mkdir -p "$RAW/dem"
  if [[ -s $RAW/dem/URL ]]; then
    echo "have  $RAW/dem/URL"
    exit 0
  fi
  code=$(curl -fsSL --retry 3 -r 0-7 -A "$UA" -o /dev/null -w '%{http_code}' "$DEM_URL") || { echo "error: $DEM_URL does not answer" >&2; exit 1; }
  if [[ $code != 206 ]]; then
    echo "error: $DEM_URL does not answer range requests (status $code)" >&2
    exit 1
  fi
  echo "$DEM_URL" > "$RAW/dem/URL"
  echo "wrote $RAW/dem/URL"
  exit 0
fi
if (( only_elevation )); then
  dest=$RAW/dem/swissaltiregio.tif
  if dem_ok "$dest"; then
    echo "have  $dest"
    exit 0
  fi
  mkdir -p "$RAW/dem"
  head=$(curl -fsSIL --retry 3 -A "$UA" "$DEM_URL") || { echo "error: $DEM_URL does not answer" >&2; exit 1; }
  # the headers of the last answer only (a redirect's come first)
  head=$(awk '/^HTTP\//{b=""} {b=b $0 "\n"} END{printf "%s", b}' <<<"$head")
  size=$(grep -i '^content-length:' <<<"$head" | tail -n 1 | tr -dc '0-9' || true)
  etag=$(grep -i '^etag:' <<<"$head" | tail -n 1 | cut -d: -f2- | tr -d ' \r' || true)
  [[ $etag == W/* ]] && etag=''   # a weak one cannot vouch for the bytes of a range: no resuming
  if [[ -z $size ]] || (( size <= 0 )); then
    echo "error: $DEM_URL gives no size: not fetching 10 GB that cannot be checked" >&2
    exit 1
  fi
  # a part of another edition (or of one without an ETag), or longer than the file, is not resumed; one that is all
  # there needs no more (resuming it would be refused, 416, every time)
  have=$(stat -c %s "$dest.part" 2>/dev/null || echo 0)
  if [[ -e $dest.part ]] && { [[ -z $etag ]] || [[ "$(cat "$dest.part.etag" 2>/dev/null)" != "$etag" ]] || (( have > size )); }; then
    rm -f "$dest.part"
    have=0
  fi
  echo "$etag" > "$dest.part.etag"
  # room for the rest of it, and beside it for what the timetable, the map and a release need (KANTE_DEM_RESERVE
  # bytes, 20 GB unless said): an optional input never fills the disk the engine needs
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
    # resumed only from an edition its ETag vouches for: the server refuses the range (412) when the file is another
    # one. One answer, never more than what is missing (curl 8.4 and later stop at it, 63), so what it writes stays
    # within the room checked above and the reserve; no retries inside curl (each would be allowed as much again):
    # the next night goes on. Within KANTE_DEM_MAX_TIME seconds (curl 28), so that a deadline still cleans up.
    rc=0
    code=$(curl -fSL ${etag:+-C -} --max-filesize "$(( size - have ))" ${KANTE_DEM_MAX_TIME:+--max-time "$KANTE_DEM_MAX_TIME"} -A "$UA" ${etag:+-H "If-Match: $etag"} -w '%{http_code}' -o "$dest.part" "$DEM_URL") || rc=$?
    if (( rc )); then
      # another edition (412), a range that cannot be resumed (416), a server that ignores ranges (curl 33), more than
      # the file (63), or no ETag to resume by: start again next time; the disk full (curl 23): the part removed, so
      # that it does not keep the space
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
  exit 0
fi

# The timetable year in force on a date: a new one starts on the second Sunday of
# December (13 Dec 2026, 12 Dec 2027). KANTE_GTFS_DATASET overrides the dataset.
timetable_year() { # timetable_year [YYYY-MM-DD]
  local d=${1:-$(date +%F)} y dow first
  y=${d:0:4}
  dow=$(date -d "$y-12-01" +%u)     # 1 = Monday … 7 = Sunday
  first=$(( (7 - dow) % 7 + 1 ))    # day of December's first Sunday
  if [[ ! $d < $(printf '%s-12-%02d' "$y" $((first + 7))) ]]; then echo $((y + 1)); else echo "$y"; fi
}
dataset=${KANTE_GTFS_DATASET:-timetable-$(timetable_year)-gtfs2020}
# In the last KANTE_GTFS_AHEAD_DAYS (30) days of a timetable year, the next year's timetable is joined to this one
# (scripts/merge-gtfs.py), so that trips after the change can be planned before it. Without it, a trip after
# the change finds no connection until the change itself.
ahead=$(timetable_year "$(date -d "+${KANTE_GTFS_AHEAD_DAYS:-30} days" +%F)")
next=
[[ -z ${KANTE_GTFS_DATASET:-} && $ahead != "$(timetable_year)" ]] && next=timetable-$ahead-gtfs2020
for f in "$RAW"/gtfs/timetable-*-gtfs2020.zip; do [[ $f == "$RAW/gtfs/$next.zip" ]] || rm -f "$f"; done
join_next() { # join_next <zip>: the next year joined to <zip> when it is due; on any failure <zip> stays this year's alone
  [[ -n $next ]] || return 0
  # (a download that fails joins the one fetched before, if there is one)
  if { fetch "$OTD/en/dataset/$next/permalink" "$RAW/gtfs/$next.zip" || [[ -s $RAW/gtfs/$next.zip ]]; } &&
    python3 -I scripts/merge-gtfs.py "$1" "$RAW/gtfs/$next.zip" "$1.joined"; then
    mv "$1.joined" "$1"
    echo "joined $next to $dataset"
  else
    rm -f "$1.joined"
    echo "warning: could not join $next (not published yet?); $dataset alone" >&2
  fi
}
# The timetable is downloaded next to the one in use and only replaces it once it is complete, so a
# build that runs meanwhile never finds it missing. A new timetable year is fetched even without --refresh.
have=$(cat "$RAW"/gtfs/DATASET 2>/dev/null || true)
if [[ $have != "$dataset" || $refresh -eq 1 || ! -s "$RAW"/gtfs/gtfs.zip ]]; then
  [[ $have != "$dataset" ]] && echo "timetable: ${have:-none} -> $dataset"
  rm -f "$RAW"/gtfs/gtfs.next.zip
  if fetch "$OTD/en/dataset/$dataset/permalink" "$RAW"/gtfs/gtfs.next.zip; then
    join_next "$RAW"/gtfs/gtfs.next.zip
    mv "$RAW"/gtfs/gtfs.next.zip "$RAW"/gtfs/gtfs.zip
    echo "$dataset" > "$RAW"/gtfs/DATASET
  elif [[ -s "$RAW"/gtfs/gtfs.zip ]]; then
    # Not published yet, or a hiccup: keep the timetable there is (DATASET still names it).
    echo "warning: could not fetch $dataset; keeping ${have:-the timetable there is}" >&2
  else
    exit 1
  fi
else
  echo "have  $RAW/gtfs/gtfs.zip ($dataset)"
fi

# atlas registry: boarding points, sectors, boarding accessibility ("actual date" variants).
# The portal gives each upload a new resource id, so the current link is read from the dataset page.
atlas_url() { # atlas_url <dataset id> <file name>
  local page
  page=$(curl -fsSL --retry 3 -A "$UA" "$OTD/dataset/$1") || return 1
  grep -oE "https://[^\"']*/dataset/$1/resource/[^\"']*/download/$2" <<<"$page" | head -n 1
}
atlas() { # atlas <dataset id> <file name> <dest>
  local url
  url=$(atlas_url "$1" "$2") || true
  if [[ -z "$url" ]] || ! fetch "$url" "$3"; then
    if [[ -s "$3" ]]; then echo "keep  $3 (could not fetch $2)"; return 0; fi
    echo "error: could not fetch $2 from $OTD/dataset/$1" >&2
    return 1
  fi
}
atlas b06d90be-91c6-440e-ab97-09f579d2fad0 actual-date-world-traffic-point.csv "$RAW"/atlas/traffic-point.csv
atlas 52c157d0-e6bc-406b-8e7d-63713aa28585 actual-date-sectors-and-sector-groups.csv "$RAW"/atlas/sectors.csv
atlas 8e5931a6-b4aa-456a-9be4-498f28168861 actual-date-platform.csv "$RAW"/atlas/prm-platform.csv

# A map download that fails keeps the map there is: a Geofabrik hiccup must not hold up a new timetable.
if ! fetch "https://download.geofabrik.de/europe/switzerland-latest.osm.pbf" "$RAW"/osm/switzerland-latest.osm.pbf; then
  [[ -s "$RAW"/osm/switzerland-latest.osm.pbf ]] || exit 1
  echo "keep  $RAW/osm/switzerland-latest.osm.pbf (could not fetch a new one)"
fi
liechtenstein
# (with further regions the countries around are cut round their stops too: once their timetables are there, below)
if [[ ${KANTE_REGIONS:-ch} == ch ]]; then border; fi

register
occupancy || true
search_inputs
# public and school holidays of Switzerland and Liechtenstein (scripts/fetch/calendar.sh)
source scripts/fetch/calendar.sh
calendar "$RAW"/calendar/openholidays ch li

line_colours

# Further regions: those KANTE_REGIONS names, as `kante build` reads it ("ch,de,at"; Switzerland alone when it is not
# set: nothing more is fetched then). Each region's inputs are fetched by its own part, scripts/fetch/<region>.sh
# (scripts/fetch/README.md), run here in a shell of its own with fetch(), young(), $RAW, $UA and $refresh: it writes
# under $RAW/<region>/, where the engine's region table expects each file (`kante regions`). A part that fails is a
# warning, and the script's failure only with KANTE_REQUIRE_REGIONS=1: Switzerland's data does not wait for another
# country's server.
regions_failed=0
for region in $(tr ',' ' ' <<<"${KANTE_REGIONS:-ch}"); do
  [[ $region == ch ]] && continue
  part=scripts/fetch/$region.sh
  if [[ ! -f $part ]]; then
    echo "warning: no $part: nothing fetched for region $region" >&2
    regions_failed=1
  elif ! (set -euo pipefail; REGION=$region; REGION_RAW=$RAW/$region; source "$part"); then
    echo "warning: $part failed: region $region keeps the inputs there are" >&2
    regions_failed=1
  fi
done
if [[ ${KANTE_REGIONS:-ch} != ch ]]; then border; fi
if (( regions_failed )) && [[ ${KANTE_REQUIRE_REGIONS:-0} == 1 ]]; then
  echo "error: a region's inputs could not be fetched (KANTE_REQUIRE_REGIONS=1)" >&2
  exit 1
fi

echo
echo "Raw data ready in $RAW."
