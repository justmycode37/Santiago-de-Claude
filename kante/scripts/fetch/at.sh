#!/usr/bin/env bash
# Raw inputs of Austria (region "at"), sourced by scripts/fetch-data.sh into $REGION_RAW (data/raw/at).
source scripts/fetch/lib.sh

# ---- MVO national GTFS feeds & stop register (data.mobilitaetsverbuende.at; requires host account)
for set_file in 66=gtfs/mvo-rail.zip 52=gtfs/mvo-vor.zip 53=gtfs/mvo-stmk.zip 54=gtfs/mvo-sbg.zip 55=gtfs/mvo-ktn.zip 56=gtfs/mvo-ooe.zip 57=gtfs/mvo-tirol.zip 58=gtfs/mvo-vbg.zip 69=gtfs/mvo-linz.zip 46=registry/mvo-stops.csv.zip; do
  mvo=0; check=mvo_feed_ok
  [[ ${set_file#*=} == registry/* ]] && check=mvo_stops_ok
  mvo_part "${set_file%%=*}" "$REGION_RAW/${set_file#*=}" "$check" || mvo=$?
  if (( mvo == 4 )); then
    echo "note: no account for data.mobilitaetsverbuende.at (KANTE_MVO_TOKEN, KANTE_MVO_USER and KANTE_MVO_PASSWORD, or secrets/mvo.json): Austria's timetable cannot be fetched"; break
  elif (( mvo == 5 )); then
    echo "note: Austria's timetable cannot be fetched until the account has accepted the data licence"; break
  fi
  sleep 2
done
compgen -G "$REGION_RAW/gtfs/*.zip" > /dev/null || missing_inputs="timetable (no feed under gtfs/)"
ibnr_part Q40 "$REGION_RAW/registry/ibnr.tsv"

# ---- line colours (Wiener Linien GTFS, CC BY 4.0)
wienerlinien_ok() {
  python3 -I -c '
import csv, io, sys, zipfile
z = zipfile.ZipFile(sys.argv[1])
if not {"agency.txt", "routes.txt"} <= set(z.namelist()): sys.exit(1)
rows = list(csv.DictReader(io.TextIOWrapper(z.open("routes.txt"), encoding="utf-8-sig", newline="")))
if not rows or "route_short_name" not in rows[0] or "route_color" not in rows[0]: sys.exit(1)
if sum(1 for r in rows if r["route_color"].strip()) < 100: sys.exit(1)
' "$1"
}
fetch https://www.wienerlinien.at/ogd_realtime/doku/ogd/gtfs/gtfs.zip "$REGION_RAW/colours/wienerlinien.zip" wienerlinien_ok 600 || \
  keep_or_warn "$REGION_RAW/colours/wienerlinien.zip" "no colours of Vienna's lines beside the national set's"

# ---- map, BEV address register, terrain, holidays
map=$REGION_RAW/osm/austria-latest.osm.pbf
fetch https://download.geofabrik.de/europe/austria-latest.osm.pbf "$map" "" 7200 || keep_or_warn "$map" "no map of Austria"
register_part https://data.bev.gv.at/download/Adressregister/Adresse_Relationale_Tabellen_Stichtagsdaten.zip "$REGION_RAW/register/Adresse_Relationale_Tabellen_Stichtagsdaten.zip" at_register_ok
dem_tiles
calendar "$REGION_RAW/calendar/openholidays" at

if [[ -n ${missing_inputs:-} ]]; then echo "error: region $REGION has no $missing_inputs" >&2; false; fi
