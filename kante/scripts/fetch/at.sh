#!/usr/bin/env bash
# Raw inputs of Austria (region "at"), sourced by scripts/fetch-data.sh into $REGION_RAW (data/raw/at).
source scripts/fetch/lib.sh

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

wienerlinien_ok() { check_py wienerlinien "$1"; }
fetch https://www.wienerlinien.at/ogd_realtime/doku/ogd/gtfs/gtfs.zip "$REGION_RAW/colours/wienerlinien.zip" wienerlinien_ok 600 || \
  keep_or_warn "$REGION_RAW/colours/wienerlinien.zip" "no colours of Vienna's lines beside the national set's"

map=$REGION_RAW/osm/austria-latest.osm.pbf
fetch https://download.geofabrik.de/europe/austria-latest.osm.pbf "$map" "" 7200 || keep_or_warn "$map" "no map of Austria"
register_part https://data.bev.gv.at/download/Adressregister/Adresse_Relationale_Tabellen_Stichtagsdaten.zip "$REGION_RAW/register/Adresse_Relationale_Tabellen_Stichtagsdaten.zip" at_register_ok
dem_tiles
calendar "$REGION_RAW/calendar/openholidays" at
[[ -z ${missing_inputs:-} ]] || { echo "error: region $REGION has no $missing_inputs" >&2; false; }
