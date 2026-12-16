#!/usr/bin/env bash
# Raw inputs of Austria (region "at"), fetched into $REGION_RAW (data/raw/at). Sourced by scripts/fetch-data.sh when
# KANTE_REGIONS names "at" (see scripts/fetch/README.md and `kante regions --regions at`).
source scripts/fetch/lib.sh

# ---- timetable feeds ($REGION_RAW/gtfs/) and stop registries ($REGION_RAW/registry/) ----
# Mobilitätsverbünde Österreich (data.mobilitaetsverbuende.at): 9 GTFS sets (66 rail + 8 associations) and stop
# register (46); needs host credentials that have accepted the data licence (see fetch/README.md).
for set_file in 66=gtfs/mvo-rail.zip 52=gtfs/mvo-vor.zip 53=gtfs/mvo-stmk.zip 54=gtfs/mvo-sbg.zip 55=gtfs/mvo-ktn.zip 56=gtfs/mvo-ooe.zip 57=gtfs/mvo-tirol.zip 58=gtfs/mvo-vbg.zip 69=gtfs/mvo-linz.zip 46=registry/mvo-stops.csv.zip; do
  mvo=0 check=mvo_feed_ok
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
ibnr_part Q40 "$REGION_RAW/registry/ibnr.tsv"

# ÖBB-Infrastruktur NeTEx (EU 2024/490, CC BY 3.0 AT): tracks and min change times; newest year's URL unless OEBB_INFRA_URL set
OEBB_INFRA_PAGE=https://data.oebb.at/de/datensaetze~datenbereitstellung_delegierte_verordnung_eu_2024-490~
oebb_infra_url() { [[ -n ${OEBB_INFRA_URL:-} ]] && echo "$OEBB_INFRA_URL" || curl -fsSL --retry 3 --max-time 60 -A "$UA" "$OEBB_INFRA_PAGE" | check_py url oebb_infra; }
if ! { url=$(oebb_infra_url) && fetch "$url" "$REGION_RAW/registry/oebb-infra.zip" oebb_infra_ok 300; }; then
  if [[ -s $REGION_RAW/registry/oebb-infra.zip ]]; then echo "keep  $REGION_RAW/registry/oebb-infra.zip (could not fetch a new one)"
  else echo "warning: no ÖBB-Infrastruktur tracks and change times; the feeds' own stay" >&2; fi
fi

# ---- line colours (Wiener Linien GTFS routes.txt, CC BY 4.0) and map (Geofabrik) ----
fetch_or_keep https://www.wienerlinien.at/ogd_realtime/doku/ogd/gtfs/gtfs.zip \
  "$REGION_RAW/colours/wienerlinien.zip" wienerlinien_ok 600 "no colours of Vienna's lines beside the national set's"
fetch_or_keep https://download.geofabrik.de/europe/austria-latest.osm.pbf \
  "$REGION_RAW/osm/austria-latest.osm.pbf" "" 7200 "no map of Austria"

# ---- BEV address register (CC BY 4.0), terrain tiles URL, and OpenHolidays ----
register_part https://data.bev.gv.at/download/Adressregister/Adresse_Relationale_Tabellen_Stichtagsdaten.zip \
  "$REGION_RAW/register/Adresse_Relationale_Tabellen_Stichtagsdaten.zip" at_register_ok
dem_tiles
calendar "$REGION_RAW/calendar/openholidays" at

if [[ -n ${missing_inputs:-} ]]; then echo "error: region $REGION has no $missing_inputs" >&2; false; fi
