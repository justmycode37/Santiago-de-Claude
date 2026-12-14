#!/usr/bin/env bash
# The raw inputs of Germany (region "de"), fetched into $REGION_RAW (data/raw/de). Not run by itself: sourced by
# scripts/fetch-data.sh when KANTE_REGIONS names "de" (scripts/fetch/README.md says what a part has and must do).
# Each stream adds its downloads in its own section; where a file goes is the engine's region table
# (kante/engine/crates/core/src/region/de.rs; `kante regions --regions de` prints it).

# ---- stream A: timetable feeds ($REGION_RAW/gtfs/) and the stop registry ($REGION_RAW/registry/)

# ---- stream D: map extracts ($REGION_RAW/osm/)

# ---- stream F: address registers ($REGION_RAW/register/), terrain ($REGION_RAW/dem/), search inputs ($REGION_RAW/search/)
source scripts/fetch/f-registers-terrain.sh
# The states whose house coordinates are open at a stable URL in the AdV's HK-DE text (docs/dach/data-sources.md, 5):
# $REGION_RAW/register/<state code>.zip, the zip as published. Others (Baden-Wuerttemberg, Rhineland-Palatinate,
# Saxony, Saxony-Anhalt, Hamburg, Bremen) go here once their files are checked to read the same way.
register_part https://www.opengeodata.nrw.de/produkte/geobasis/lk/akt/gebref_txt/gebref_EPSG25832_ASCII.zip "$REGION_RAW/register/nw.zip" de_register_ok
sleep 2
register_part https://gdi.berlin.de/data/adressen_berlin/atom/HKO_EPSG25833.zip "$REGION_RAW/register/be.zip" de_register_ok
dem_tiles
