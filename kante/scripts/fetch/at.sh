#!/usr/bin/env bash
# The raw inputs of Austria (region "at"), fetched into $REGION_RAW (data/raw/at). Not run by itself: sourced by
# scripts/fetch-data.sh when KANTE_REGIONS names "at" (scripts/fetch/README.md says what a part has and must do).
# A section a kind of input; where a file goes is the engine's region table
# (kante/engine/crates/core/src/region.rs; `kante regions --regions at` prints it).

# ---- timetable feeds ($REGION_RAW/gtfs/) and the stop registry ($REGION_RAW/registry/)
source scripts/fetch/feeds.sh
# Austria's timetable is the national one and nothing beside it: Mobilitätsverbünde Österreich (own licence: use,
# passing on and changing allowed, "Data source: Mobilitätsverbünde Österreich OG – data.mobilitaetsverbuende.at"):
# the trains of ÖBB, WESTbahn, Raaberbahn and Montafonerbahn (data set 66) and the associations' buses, trams and local railways, a file each (Vienna, Lower Austria and Burgenland 52,
# Styria 53, Salzburg 54, Carinthia 55, Upper Austria 56, Tyrol 57, Vorarlberg 58, Linz 69: the plain GTFS, not the
# Flex one), 5–130 MB, new every few days; and the stop register they are made from (46, 13 MB). They need an
# account that has accepted the data licence, which is the host's (feeds.sh says where it is read from); without
# one the region has no timetable, and the part fails and says so. (ÖBB's own file is not fetched: its journeys are
# in set 66; Wiener Linien's own is, below, for its lines' colours alone: its journeys are in set 52.)
for set_file in 66=gtfs/mvo-rail.zip 52=gtfs/mvo-vor.zip 53=gtfs/mvo-stmk.zip 54=gtfs/mvo-sbg.zip 55=gtfs/mvo-ktn.zip 56=gtfs/mvo-ooe.zip 57=gtfs/mvo-tirol.zip 58=gtfs/mvo-vbg.zip 69=gtfs/mvo-linz.zip 46=registry/mvo-stops.csv.zip; do
  mvo=0
  check=mvo_feed_ok
  [[ ${set_file#*=} == registry/* ]] && check=mvo_stops_ok
  mvo_part "${set_file%%=*}" "$REGION_RAW/${set_file#*=}" "$check" || mvo=$?
  if (( mvo == 4 )); then
    echo "note: no account for data.mobilitaetsverbuende.at (KANTE_MVO_TOKEN, KANTE_MVO_USER and KANTE_MVO_PASSWORD, or secrets/mvo.json): Austria's timetable cannot be fetched"
    break
  fi
  if (( mvo == 5 )); then
    echo "note: Austria's timetable cannot be fetched until the account has accepted the data licence"
    break
  fi
  sleep 2
done
compgen -G "$REGION_RAW/gtfs/*.zip" > /dev/null || missing_inputs="timetable (no feed under gtfs/)"
# The stations' railway numbers (EVA) the register leaves: Wikidata's IBNR (CC0; no account)
ibnr_part Q40 "$REGION_RAW/registry/ibnr.tsv"
# ÖBB-Infrastruktur's tracks and least change times at its stations (data.oebb.at, the data set of EU regulation
# 2024/490, "Infrastrukturdaten (NeTEx)"; CC BY 3.0 AT, "Datenquelle: ÖBB-Infrastruktur AG"; the portal's terms
# allow automated downloads that do not burden it). A file a timetable year, 0.5 MB, under an address of its own: the
# newest the data set's page links (NETEX_<year>_<year>.zip; the next year's appears in early December), looked up
# first; OEBB_INFRA_URL names one instead. A failed lookup or download keeps the file there is; without one the
# feeds' own tracks and change times stay.
OEBB_INFRA_PAGE=https://data.oebb.at/de/datensaetze~datenbereitstellung_delegierte_verordnung_eu_2024-490~
oebb_infra_url() {
  [[ -n ${OEBB_INFRA_URL:-} ]] && { echo "$OEBB_INFRA_URL"; return; }
  curl -fsSL --retry 3 --max-time 60 -A "$UA" "$OEBB_INFRA_PAGE" | python3 -I -c '
import re, sys
found = sorted((m[1], m[0]) for m in re.finditer(r"/dam/jcr:[0-9a-f-]+/NETEX_(\d{4})_\d{4}\.zip", sys.stdin.read()))
print("https://data.oebb.at" + found[-1][1]) if found else sys.exit(1)'
}
oebb_infra_ok() { # a zip with the service frame, its platform edges and connections
  python3 -I -c '
import sys, zipfile
z = zipfile.ZipFile(sys.argv[1])
names = [n for n in z.namelist() if "SERVICEFRAME" in n.rsplit("/", 1)[-1] and n.lower().endswith(".xml")]
if len(names) != 1: print("  no service frame (…SERVICEFRAME….xml)", file=sys.stderr); sys.exit(1)
doc = z.read(names[0])
if doc.count(b"<ScheduledStopPoint ") < 1000 or doc.count(b"<SiteConnection ") < 1000: print("  fewer than 1000 platform edges or connections", file=sys.stderr); sys.exit(1)
' "$1"
}
if ! { url=$(oebb_infra_url) && fetch "$url" "$REGION_RAW/registry/oebb-infra.zip" oebb_infra_ok 300; }; then
  if [[ -s $REGION_RAW/registry/oebb-infra.zip ]]; then echo "keep  $REGION_RAW/registry/oebb-infra.zip (could not fetch a new one)"; else echo "warning: no ÖBB-Infrastruktur tracks and change times; the feeds' own stay" >&2; fi
fi

# ---- line colours ($REGION_RAW/colours/): Wiener Linien's own timetable (CC BY 4.0, without an account), for the
# colours of Vienna's lines, which the Eastern Region's set mostly lacks: its routes.txt is read, by operator and
# line (docs/regions.md, "Austria"); 36 MB, within ten minutes. A failed download keeps the file there is; without
# one Vienna's lines have the national set's colours alone.
wienerlinien_ok() { # agency.txt and routes.txt with the columns kante_gtfs (colours.rs) reads, and over 100 coloured lines
  python3 -I -c '
import csv, io, sys, zipfile
z = zipfile.ZipFile(sys.argv[1])
names = set(z.namelist())
if not {"agency.txt", "routes.txt"} <= names: print("  no agency.txt and routes.txt", file=sys.stderr); sys.exit(1)
rows = list(csv.DictReader(io.TextIOWrapper(z.open("routes.txt"), encoding="utf-8-sig", newline="")))
if not rows or "route_short_name" not in rows[0] or "route_color" not in rows[0]: print("  routes.txt has no route_short_name or route_color", file=sys.stderr); sys.exit(1)
n = sum(1 for r in rows if r["route_color"].strip())
if n < 100: print("  only %d coloured lines" % n, file=sys.stderr); sys.exit(1)
' "$1"
}
if ! fetch https://www.wienerlinien.at/ogd_realtime/doku/ogd/gtfs/gtfs.zip "$REGION_RAW/colours/wienerlinien.zip" wienerlinien_ok 600; then
  if [[ -s $REGION_RAW/colours/wienerlinien.zip ]]; then echo "keep  $REGION_RAW/colours/wienerlinien.zip (could not fetch a new one)"; else echo "warning: no colours of Vienna's lines beside the national set's" >&2; fi
fi

# ---- the map: Geofabrik's extract of Austria, whole (0.8 GB, new daily), the file the region table names; within
# two hours. A download that fails keeps the map there is; without one the region has no walks, doors or places
# from the map.
map=$REGION_RAW/osm/austria-latest.osm.pbf
if ! fetch https://download.geofabrik.de/europe/austria-latest.osm.pbf "$map" "" 7200; then
  if [[ -s $map ]]; then echo "keep  $map (could not fetch a new one)"; else echo "warning: no map of Austria" >&2; fi
fi

# ---- address registers ($REGION_RAW/register/) and the terrain tiles' URL ($REGION_RAW/dem/)
source scripts/fetch/registers-terrain.sh
# BEV's address register (CC BY 4.0, April and October), the zip as published
register_part https://data.bev.gv.at/download/Adressregister/Adresse_Relationale_Tabellen_Stichtagsdaten.zip "$REGION_RAW/register/Adresse_Relationale_Tabellen_Stichtagsdaten.zip" at_register_ok
dem_tiles

# ---- public and school holidays ($REGION_RAW/calendar/openholidays/: OpenHolidays' at/, scripts/fetch/calendar.sh)
source scripts/fetch/calendar.sh
calendar "$REGION_RAW/calendar/openholidays" at

# ---- the part fails when an input the build cannot do without is missing (README.md): a section names it
if [[ -n ${missing_inputs:-} ]]; then echo "error: region $REGION has no $missing_inputs" >&2; false; fi
