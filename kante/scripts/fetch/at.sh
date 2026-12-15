#!/usr/bin/env bash
# The raw inputs of Austria (region "at"), fetched into $REGION_RAW (data/raw/at). Not run by itself: sourced by
# scripts/fetch-data.sh when KANTE_REGIONS names "at" (scripts/fetch/README.md says what a part has and must do).
# A section a kind of input; where a file goes is the engine's region table
# (kante/engine/crates/core/src/region/at.rs; `kante regions --regions at` prints it).

# ---- timetable feeds ($REGION_RAW/gtfs/) and the stop registry ($REGION_RAW/registry/)
source scripts/fetch/feeds.sh
# Austria's timetable is the national one and nothing beside it: Mobilitätsverbünde Österreich (own licence: use,
# passing on and changing allowed, "Data source: Mobilitätsverbünde Österreich OG – data.mobilitaetsverbuende.at"):
# the trains of ÖBB, WESTbahn, Raaberbahn and Montafonerbahn (data set 66) and the associations' buses, trams and local railways, a file each (Vienna, Lower Austria and Burgenland 52,
# Styria 53, Salzburg 54, Carinthia 55, Upper Austria 56, Tyrol 57, Vorarlberg 58, Linz 69: the plain GTFS, not the
# Flex one), 5–130 MB, new every few days; and the stop register they are made from (46, 13 MB). They need an
# account that has accepted the data licence, which is the host's (feeds.sh says where it is read from); without
# one the region has no timetable, and the part fails and says so. (ÖBB's own file and Wiener Linien's own are no
# longer fetched: their journeys are in sets 66 and 52.)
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
