#!/usr/bin/env bash
# The raw inputs of Austria (region "at"), fetched into $REGION_RAW (data/raw/at). Sourced by
# scripts/fetch-data.sh when KANTE_REGIONS names "at" (scripts/fetch/README.md).
source scripts/fetch/lib.sh

# ---- timetable feeds ($REGION_RAW/gtfs/) and stop registry ($REGION_RAW/registry/)
# Mobilitätsverbünde Österreich (own licence, "Data source: Mobilitätsverbünde Österreich OG – data.mobilitaetsverbuende.at";
# host account with accepted data licence required): rail (66: ÖBB, WESTbahn, Raaberbahn, Montafonerbahn), eight regional
# associations (52 VOR, 53 Styria, 54 Salzburg, 55 Carinthia, 56 Upper Austria, 57 Tyrol, 58 Vorarlberg, 69 Linz; 5–130 MB,
# plain GTFS, not Flex), and the stop register (46, ~13 MB). ÖBB's own file is not fetched (in 66).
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
# Railway station numbers (EVA) the register leaves: Wikidata IBNR (CC0, no account)
ibnr_part Q40 "$REGION_RAW/registry/ibnr.tsv"

# ---- line colours ($REGION_RAW/colours/): Wiener Linien GTFS (CC BY 4.0, ~36 MB, 10 min; routes.txt colours only)
wienerlinien_ok() { check_py wienerlinien "$1"; }
if ! fetch https://www.wienerlinien.at/ogd_realtime/doku/ogd/gtfs/gtfs.zip "$REGION_RAW/colours/wienerlinien.zip" wienerlinien_ok 600; then
  keep_or_warn "$REGION_RAW/colours/wienerlinien.zip" "no colours of Vienna's lines beside the national set's"
fi

# ---- map: Geofabrik's extract of Austria, whole (~0.8 GB, daily, 2 h limit)
map=$REGION_RAW/osm/austria-latest.osm.pbf
if ! fetch https://download.geofabrik.de/europe/austria-latest.osm.pbf "$map" "" 7200; then
  keep_or_warn "$map" "no map of Austria"
fi

# ---- address register ($REGION_RAW/register/) and terrain tiles URL ($REGION_RAW/dem/)
# BEV address register (CC BY 4.0, April & October), kept as published
register_part https://data.bev.gv.at/download/Adressregister/Adresse_Relationale_Tabellen_Stichtagsdaten.zip "$REGION_RAW/register/Adresse_Relationale_Tabellen_Stichtagsdaten.zip" at_register_ok
dem_tiles

# ---- public and school holidays ($REGION_RAW/calendar/openholidays/: OpenHolidays ODbL)
calendar "$REGION_RAW/calendar/openholidays" at

if [[ -n ${missing_inputs:-} ]]; then
  echo "error: region $REGION has no $missing_inputs" >&2
  false
fi
