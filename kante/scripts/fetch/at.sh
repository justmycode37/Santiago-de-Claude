#!/usr/bin/env bash
# The raw inputs of Austria (region "at"), fetched into $REGION_RAW (data/raw/at). Not run by itself: sourced by
# scripts/fetch-data.sh when KANTE_REGIONS names "at" (scripts/fetch/README.md says what a part has and must do).
# Each stream adds its downloads in its own section; where a file goes is the engine's region table
# (kante/engine/crates/core/src/region/at.rs; `kante regions --regions at` prints it).

# ---- stream A: timetable feeds ($REGION_RAW/gtfs/) and the stop registry ($REGION_RAW/registry/)
source scripts/fetch/a-feeds.sh
# ÖBB's timetable (CC BY 4.0, no account): one file a timetable year, named by the year, 170 MB; within half an hour.
# It is not there on the day the year begins: on 14 December 2026 there was none for 2027 and 2026's had run out the
# day before. Until there is one, Austria's trains come from the account's feeds below, or the build says that the
# feed has run out. Wiener Linien's (CC BY 4.0, no account, 36 MB, daily): Vienna's underground, trams and buses.
oebb_ok() { gtfs_ok "$1" 3000 at:; }
wl_ok() { gtfs_ok "$1" 2000 at:; }
feed_part "timetable of ÖBB" "https://static.web.oebb.at/open-data/soll-fahrplan-gtfs/GTFS_Fahrplan_$(timetable_year).zip" "$REGION_RAW/gtfs/oebb.zip" 1800 oebb_ok || true
sleep 2
feed_part "timetable of Wiener Linien" https://www.wienerlinien.at/ogd_realtime/doku/ogd/gtfs/gtfs.zip "$REGION_RAW/gtfs/wienerlinien.zip" 600 wl_ok || true
# Mobilitätsverbünde Österreich (own licence: use, passing on and changing allowed, "Data source: Mobilitätsverbünde
# Österreich OG – data.mobilitaetsverbuende.at"): the trains of ÖBB, WESTbahn, Raaberbahn and Montafonerbahn (data set
# 66) and the associations' buses, trams and local railways, a file each (Vienna, Lower Austria and Burgenland 52,
# Styria 53, Salzburg 54, Carinthia 55, Upper Austria 56, Tyrol 57, Vorarlberg 58, Linz 69: the plain GTFS, not the
# Flex one), 5–130 MB, new every few days; and the stop register they are made from (46, 13 MB). They need an
# account that has accepted the data licence, which is the host's (a-feeds.sh says where it is read from); without
# one they are left out, and the build takes ÖBB's and Wiener Linien's files above. With them it leaves those two
# out (the region table's `unless`).
for set_file in 66=gtfs/mvo-rail.zip 52=gtfs/mvo-vor.zip 53=gtfs/mvo-stmk.zip 54=gtfs/mvo-sbg.zip 55=gtfs/mvo-ktn.zip 56=gtfs/mvo-ooe.zip 57=gtfs/mvo-tirol.zip 58=gtfs/mvo-vbg.zip 69=gtfs/mvo-linz.zip 46=registry/mvo-stops.csv.zip; do
  mvo=0
  check=mvo_feed_ok
  [[ ${set_file#*=} == registry/* ]] && check=mvo_stops_ok
  mvo_part "${set_file%%=*}" "$REGION_RAW/${set_file#*=}" "$check" || mvo=$?
  if (( mvo == 4 )); then
    echo "note: no account for data.mobilitaetsverbuende.at (KANTE_MVO_TOKEN, KANTE_MVO_USER and KANTE_MVO_PASSWORD, or secrets/mvo.json): Austria's national feeds are left out"
    break
  fi
  if (( mvo == 5 )); then
    echo "note: Austria's national feeds are left out until the account has accepted the data licence"
    break
  fi
  sleep 2
done
compgen -G "$REGION_RAW/gtfs/*.zip" > /dev/null || missing_inputs="timetable (no feed under gtfs/)"

# ---- stream D: map extracts ($REGION_RAW/osm/)

# ---- stream F: address registers ($REGION_RAW/register/), terrain ($REGION_RAW/dem/), search inputs ($REGION_RAW/search/)
source scripts/fetch/f-registers-terrain.sh
# BEV's address register (CC BY 4.0, April and October), the zip as published
register_part https://data.bev.gv.at/download/Adressregister/Adresse_Relationale_Tabellen_Stichtagsdaten.zip "$REGION_RAW/register/Adresse_Relationale_Tabellen_Stichtagsdaten.zip" at_register_ok
dem_tiles

# ---- the part fails when an input the build cannot do without is missing (README.md): a section names it
if [[ -n ${missing_inputs:-} ]]; then echo "error: region $REGION has no $missing_inputs" >&2; false; fi
