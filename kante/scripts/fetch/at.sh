#!/usr/bin/env bash
# The raw inputs of Austria (region "at"), fetched into $REGION_RAW (data/raw/at). Not run by itself: sourced by
# scripts/fetch-data.sh when KANTE_REGIONS names "at" (scripts/fetch/README.md says what a part has and must do).
# Each stream adds its downloads in its own section; where a file goes is the engine's region table
# (kante/engine/crates/core/src/region/at.rs; `kante regions --regions at` prints it).

# ---- stream A: timetable feeds ($REGION_RAW/gtfs/) and the stop registry ($REGION_RAW/registry/)

# ---- stream D: map extracts ($REGION_RAW/osm/)

# ---- stream F: address registers ($REGION_RAW/register/), terrain ($REGION_RAW/dem/), search inputs ($REGION_RAW/search/)
source scripts/fetch/f-registers-terrain.sh
# BEV's address register (CC BY 4.0, April and October), the zip as published
register_part https://data.bev.gv.at/download/Adressregister/Adresse_Relationale_Tabellen_Stichtagsdaten.zip "$REGION_RAW/register/Adresse_Relationale_Tabellen_Stichtagsdaten.zip" at_register_ok
dem_tiles
