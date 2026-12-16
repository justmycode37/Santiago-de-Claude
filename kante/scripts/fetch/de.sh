#!/usr/bin/env bash
# Raw inputs of Germany (region "de"), fetched into $REGION_RAW (data/raw/de). Sourced by scripts/fetch-data.sh when
# KANTE_REGIONS names "de" (see scripts/fetch/README.md and `kante regions --regions de`).
source scripts/fetch/lib.sh

# ---- timetable feeds ($REGION_RAW/gtfs/) and stop registries ($REGION_RAW/registry/) ----
# DELFI GTFS & zHV via opendata-oepnv.de sharing links (CC BY 4.0, no account); DB InfraGO OpenStation NeTEx (CC0)
# and Wikidata IBNR (CC0) for station EVA numbers. Without the timetable Germany has no service and the part fails.
OEPNV='https://www.opendata-oepnv.de/ht/de/datensaetze/sharing?tx_vrrkit_view%5Bsharing%5D='
delfi_ok() { gtfs_ok "$1" 300000 de:; }
feed_part "timetable of Germany (DELFI)" "${OEPNV}eyJkYXRhc2V0IjoiZGV1dHNjaGxhbmR3ZWl0ZS1zb2xsZmFocnBsYW5kYXRlbi1ndGZzIn0" "$REGION_RAW/gtfs/delfi.zip" 3600 delfi_ok || missing_inputs="timetable (gtfs/delfi.zip)"
sleep 2
feed_part "registry of stops and platforms (zHV)" "${OEPNV}eyJkYXRhc2V0IjoiZGV1dHNjaGxhbmR3ZWl0ZS1oYWx0ZXN0ZWxsZW5kYXRlbiJ9" "$REGION_RAW/registry/zhv.zip" 600 zhv_ok || true
sleep 2
feed_part "stations' railway numbers (DB InfraGO OpenStation)" https://bahnhof.de/daten/netex "$REGION_RAW/registry/openstation.xml.gz" 600 openstation_ok || true
ibnr_part Q183 "$REGION_RAW/registry/ibnr.tsv"

# ---- line colours ($REGION_RAW/colours/): Träwelling (CC0) for lines DELFI leaves uncoloured ----
fetch_or_keep https://raw.githubusercontent.com/Traewelling/line-colors/main/line-colors.csv \
  "$REGION_RAW/colours/line-colors.csv" traewelling_ok 300 "no list of line colours: Germany's lines have DELFI's colours alone"

# ---- map: Geofabrik extract of Germany, whole (daily) ----
fetch_or_keep https://download.geofabrik.de/europe/germany-latest.osm.pbf \
  "$REGION_RAW/osm/germany-latest.osm.pbf" "" 7200 "no map of Germany"

# ---- address registers ($REGION_RAW/register/, 15 of 16 states; Bavaria publishes none) and terrain ----
R=$REGION_RAW/register
for state_url in \
  nw=https://www.opengeodata.nrw.de/produkte/geobasis/lk/akt/gebref_txt/gebref_EPSG25832_ASCII.zip \
  be=https://gdi.berlin.de/data/adressen_berlin/atom/HKO_EPSG25833.zip \
  bw=https://opengeodata.lgl-bw.de/data/hk/hk_bw.zip \
  rp=https://geobasis-rlp.de/data/hk/current/zip/HAUSKOORDINATEN_RP.zip \
  sn=https://geocloud.landesvermessung.sachsen.de/public.php/dav/files/B3HnXbDDgAkw69a/hk_sn_ascii.zip \
  st=https://www.lvermgeo.sachsen-anhalt.de/datei/anzeigen/id/258997,501/gebaeudereferenzen.zip \
  hb=https://gdi2.geo.bremen.de/inspire/download/ALKIS_Gebaeudeadressen/data/GEBAEUDEADRESSEN_SHP_FHB.zip \
  mv='https://www.geodaten-mv.de/dienste/alkis_hklight_download?index=0&dataset=b0828575-fe32-49bb-a703-d74e415a979c&file=HKlight.zip' \
  th=https://www.geoproxy.geoportal-th.de/download-service/inspire/annex1/ad/ad_25832.zip; do
  register_part "${state_url#*=}" "$R/${state_url%%=*}.zip" de_register_ok
  sleep 2
done
# Dynamic URLs (Hamburg CKAN, Hesse download centre) looked up when missing or --refresh
for pair in \
  "hh|https://suche.transparenz.hamburg.de/api/3/action/package_search?q=name:alkis-adressen-hamburg*&sort=metadata_modified%20desc&rows=5" \
  "he|https://gds.hessen.de/INTERSHOP/rest/WFS/HLBG-Geodaten-Site/-/downloadcenter?path=Liegenschaftskataster%2FHauskoordinaten+ohne+Postalische+Angaben+%28txt%29"; do
  state=${pair%%|*}
  if [[ -s $R/$state.zip && $refresh -eq 0 ]]; then echo "have  $R/$state.zip"; continue; fi
  if url=$(curl -fsSL --retry 3 --max-time 60 -A "$UA" "${pair#*|}" | check_py url "$state"); then
    register_part "$url" "$R/$state.zip" de_register_ok
  else
    register_kept "$R/$state.zip"
  fi
  sleep 2
done
sh_register "$R/sh.zip"
service_register ogc_hk.py bb "$R/bb.zip" 3600
service_register ogc_hk.py sl "$R/sl.zip" 3600
service_register inspire_ad_wfs.py ni "$R/ni.zip" 10800
dem_tiles

# ---- public and school holidays, MVV fare zones (s26) and regional bus occupancy (2025) ----
calendar "$REGION_RAW/calendar/openholidays" de
mvv_csv "$REGION_RAW/fares/mvv" https://www.mvv-muenchen.de/fileadmin/mediapool/developer/opendata/Haltestellen_Tarifzonen_s26.csv \
  utf-8-sig 5000 "Germany will have no fares" "Globale ID" "Tarifzone TSR" "Gemeindegebiet"
mvv_csv "$REGION_RAW/occupancy/mvv-regionalbus" https://api.opendata-oepnv.de/dataset/c3b9f55f-e82a-434b-a6b1-a22aada57d49/resource/9cbd727b-0363-4e98-b82f-83c48b07887e/download/mvv-regionalbus-verkehr_2025_auslastung.csv \
  latin-1 100000 "Germany will have no occupancy" Tagtyp Linie "AbZeit Soll" "Global ID" "Nach_Global ID" Auslastung

if [[ -n ${missing_inputs:-} ]]; then echo "error: region $REGION has no $missing_inputs" >&2; false; fi
