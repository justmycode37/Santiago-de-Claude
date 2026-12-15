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

# ---- public and school holidays ($REGION_RAW/calendar/openholidays/: OpenHolidays' de/, scripts/fetch/calendar.sh)
source scripts/fetch/calendar.sh
calendar "$REGION_RAW/calendar/openholidays" de

# ---- fare zones ($REGION_RAW/fares/mvv/: MVV's stops with their zones, and SOURCE). CC BY, without an account from
# MVV's open data page (mvv-muenchen.de, "MVV-Content für Entwickler"); 0.7 MB, UTF-8, a new file about twice a year,
# its name the timetable period's (s26: summer 2026): change the address here when MVV lists another. Its terms ask
# the credit to name MVV, the data's date and the day it was taken: SOURCE says the file, its Last-Modified day and
# today. Within two minutes; a failed download, or a file without the columns the engine reads
# (kante_core::fares::read_zones), keeps the zones there are; without any Germany has no fare.
mvv_zones() { # mvv_zones <dest folder> <url>
  local dest=$1 url=$2 tmp stamp
  if [[ -s $dest/SOURCE && $refresh -eq 0 ]]; then echo "have  $dest"; return 0; fi
  tmp=$(mktemp -d)
  echo "fetch $dest"
  if curl -fsSL --retry 3 --max-time 120 --retry-max-time 120 -A "$UA" -D "$tmp/headers" -o "$tmp/${url##*/}" "$url" &&
    python3 -I -c '
import csv, sys
with open(sys.argv[1], encoding="utf-8-sig", newline="") as f:
    rows = list(csv.reader(f, delimiter=";"))
if not rows or not {"Globale ID", "Tarifzone TSR", "Gemeindegebiet"} <= set(rows[0]) or len(rows) < 5000:
    sys.exit(f"{sys.argv[1]}: not the columns the engine reads")
' "$tmp/${url##*/}"; then
    stamp=$(sed -n 's/^[Ll]ast-[Mm]odified: *//p' "$tmp/headers" | tail -1 | tr -d '\r')
    stamp=$(date -u -d "$stamp" +%F 2>/dev/null || echo "unknown")
    echo "${url##*/}, as of $stamp, retrieved $(date -u +%F)" > "$tmp/SOURCE"
    rm -f "$tmp/headers"
    rm -rf "$dest.old"
    mkdir -p "$(dirname "$dest")"
    [[ -d $dest ]] && mv "$dest" "$dest.old"
    mv "$tmp" "$dest" && rm -rf "$dest.old" && echo "wrote $dest ($(cat "$dest/SOURCE"))"
    return 0
  fi
  if [[ -s $dest/SOURCE ]]; then echo "keep  $dest (could not fetch a new one)"; else echo "warning: no fare zones at $dest: Germany will have no fares" >&2; fi
  rm -rf "$tmp"
}
mvv_zones "$REGION_RAW/fares/mvv" https://www.mvv-muenchen.de/fileadmin/mediapool/developer/opendata/Haltestellen_Tarifzonen_s26.csv

# ---- the part fails when an input the build cannot do without is missing (README.md): a section names it
if [[ -n ${missing_inputs:-} ]]; then echo "error: region $REGION has no $missing_inputs" >&2; false; fi
