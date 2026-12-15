#!/usr/bin/env bash
# The raw inputs of Germany (region "de"), fetched into $REGION_RAW (data/raw/de). Not run by itself: sourced by
# scripts/fetch-data.sh when KANTE_REGIONS names "de" (scripts/fetch/README.md says what a part has and must do).
# A section a kind of input; where a file goes is the engine's region table
# (kante/engine/crates/core/src/region/de.rs; `kante regions --regions de` prints it).

# ---- timetable feeds ($REGION_RAW/gtfs/) and the stop registry ($REGION_RAW/registry/)
source scripts/fetch/feeds.sh
# DELFI's national timetable and its registry of stops and platforms (zHV), both CC BY 4.0 and without an account
# by opendata-oepnv.de's sharing links (their last part is base64 of {"dataset":"<name>"}), which redirect to a file
# named by its day (docs/regions.md, "Germany"). The timetable: 670 MB, a new one about weekly, each good for
# some four months; within an hour. The registry: 24 MB, daily; within ten minutes. Without the timetable Germany has
# no service and the part fails; without the registry the stops keep the feed's places.
OEPNV='https://www.opendata-oepnv.de/ht/de/datensaetze/sharing?tx_vrrkit_view%5Bsharing%5D='
delfi_ok() { gtfs_ok "$1" 300000 de:; }
feed_part "timetable of Germany (DELFI)" "${OEPNV}eyJkYXRhc2V0IjoiZGV1dHNjaGxhbmR3ZWl0ZS1zb2xsZmFocnBsYW5kYXRlbi1ndGZzIn0" "$REGION_RAW/gtfs/delfi.zip" 3600 delfi_ok || missing_inputs="timetable (gtfs/delfi.zip)"
sleep 2
feed_part "registry of stops and platforms (zHV)" "${OEPNV}eyJkYXRhc2V0IjoiZGV1dHNjaGxhbmR3ZWl0ZS1oYWx0ZXN0ZWxsZW5kYXRlbiJ9" "$REGION_RAW/registry/zhv.zip" 600 zhv_ok || true

# ---- line colours ($REGION_RAW/colours/): Träwelling's list of the colours German lines are known by (CC0,
# github.com/Traewelling/line-colors), keyed by DELFI's agency ids, for the lines DELFI does not colour
# (docs/regions.md, "Germany"); 0.6 MB, within five minutes. A failed download keeps the list there is; without one
# the lines have DELFI's colours alone.
traewelling_ok() { # the columns kante_gtfs (colours.rs) reads, and over a thousand lines with an agency id and a colour
  python3 -I -c '
import csv, sys
rows = list(csv.DictReader(open(sys.argv[1], encoding="utf-8-sig", newline="")))
need = ["delfiAgencyID", "lineName", "backgroundColor", "textColor"]
if not rows or any(c not in rows[0] for c in need): print("  not the list of line colours: no columns " + ", ".join(need), file=sys.stderr); sys.exit(1)
n = sum(1 for r in rows if r["delfiAgencyID"] and r["backgroundColor"].startswith("#"))
if n < 1000: print("  only %d lines with an agency id and a colour" % n, file=sys.stderr); sys.exit(1)
' "$1"
}
if ! fetch https://raw.githubusercontent.com/Traewelling/line-colors/main/line-colors.csv "$REGION_RAW/colours/line-colors.csv" traewelling_ok 300; then
  if [[ -s $REGION_RAW/colours/line-colors.csv ]]; then echo "keep  $REGION_RAW/colours/line-colors.csv (could not fetch a new one)"; else echo "warning: no list of line colours: Germany's lines have DELFI's colours alone" >&2; fi
fi

# ---- the map: Geofabrik's extract of Germany, whole (4.5 GB, new daily), the file the region table names; within
# two hours. A download that fails keeps the map there is; without one the region has no walks, doors or places
# from the map.
map=$REGION_RAW/osm/germany-latest.osm.pbf
if ! fetch https://download.geofabrik.de/europe/germany-latest.osm.pbf "$map" "" 7200; then
  if [[ -s $map ]]; then echo "keep  $map (could not fetch a new one)"; else echo "warning: no map of Germany" >&2; fi
fi

# ---- address registers ($REGION_RAW/register/) and the terrain tiles' URL ($REGION_RAW/dem/)
source scripts/fetch/registers-terrain.sh
# The states' house coordinates where they are open (docs/regions.md, "Germany"): $REGION_RAW/register/<state>.zip,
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

# ---- the part fails when an input the build cannot do without is missing (README.md): a section names it
if [[ -n ${missing_inputs:-} ]]; then echo "error: region $REGION has no $missing_inputs" >&2; false; fi
