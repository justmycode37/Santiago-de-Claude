#!/usr/bin/env bash
# The raw inputs of Germany (region "de"), fetched into $REGION_RAW (data/raw/de). Not run by itself: sourced by
# scripts/fetch-data.sh when KANTE_REGIONS names "de" (scripts/fetch/README.md says what a part has and must do).
# Each stream adds its downloads in its own section; where a file goes is the engine's region table
# (kante/engine/crates/core/src/region/de.rs; `kante regions --regions de` prints it).

# ---- stream A: timetable feeds ($REGION_RAW/gtfs/) and the stop registry ($REGION_RAW/registry/)

# ---- stream D: map extracts ($REGION_RAW/osm/)

# ---- stream F: address registers ($REGION_RAW/register/), terrain ($REGION_RAW/dem/), search inputs ($REGION_RAW/search/)
source scripts/fetch/f-registers-terrain.sh
# The states' house coordinates where they are open (docs/dach/data-sources.md, 5): $REGION_RAW/register/<state>.zip,
# the zip as published (Brandenburg's and Saarland's written from their services), each read by
# kante_link::register_de. Bavaria, Lower Saxony and Thuringia publish none: OpenStreetMap's doors and addresses there.
# Within 20 minutes each (an hour for a service read page by page); a failed one keeps the file there is.
R=$REGION_RAW/register
for state_url in \
  nw=https://www.opengeodata.nrw.de/produkte/geobasis/lk/akt/gebref_txt/gebref_EPSG25832_ASCII.zip \
  be=https://gdi.berlin.de/data/adressen_berlin/atom/HKO_EPSG25833.zip \
  bw=https://opengeodata.lgl-bw.de/data/hk/hk_bw.zip \
  rp=https://geobasis-rlp.de/data/hk/current/zip/HAUSKOORDINATEN_RP.zip \
  sn=https://geocloud.landesvermessung.sachsen.de/public.php/dav/files/B3HnXbDDgAkw69a/hk_sn_ascii.zip \
  st=https://www.lvermgeo.sachsen-anhalt.de/datei/anzeigen/id/258997,501/gebaeudereferenzen.zip \
  hb=https://gdi2.geo.bremen.de/inspire/download/ALKIS_Gebaeudeadressen/data/GEBAEUDEADRESSEN_SHP_FHB.zip \
  mv='https://www.geodaten-mv.de/dienste/alkis_hklight_download?index=0&dataset=b0828575-fe32-49bb-a703-d74e415a979c&file=HKlight.zip'; do
  register_part "${state_url#*=}" "$R/${state_url%%=*}.zip" de_register_ok
  sleep 2
done
# (their files' names change: looked up first, unless the file is there)
for state in hh he; do
  if [[ -s $R/$state.zip && $refresh -eq 0 ]]; then echo "have  $R/$state.zip"; continue; fi
  if url=$(${state}_register_url); then register_part "$url" "$R/$state.zip" de_register_ok; else register_kept "$R/$state.zip"; fi
  sleep 2
done
sh_register "$R/sh.zip"
ogc_register bb "$R/bb.zip"
ogc_register sl "$R/sl.zip"
dem_tiles
