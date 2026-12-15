#!/usr/bin/env bash
# Raw inputs of Germany (region "de"), sourced by scripts/fetch-data.sh into $REGION_RAW (data/raw/de).
source scripts/fetch/lib.sh

# ---- timetable feeds & stop registries
OEPNV='https://www.opendata-oepnv.de/ht/de/datensaetze/sharing?tx_vrrkit_view%5Bsharing%5D='
delfi_ok() { gtfs_ok "$1" 300000 de:; }
feed_part "timetable of Germany (DELFI)" "${OEPNV}eyJkYXRhc2V0IjoiZGV1dHNjaGxhbmR3ZWl0ZS1zb2xsZmFocnBsYW5kYXRlbi1ndGZzIn0" "$REGION_RAW/gtfs/delfi.zip" 3600 delfi_ok || missing_inputs="timetable (gtfs/delfi.zip)"
sleep 2
feed_part "registry of stops and platforms (zHV)" "${OEPNV}eyJkYXRhc2V0IjoiZGV1dHNjaGxhbmR3ZWl0ZS1oYWx0ZXN0ZWxsZW5kYXRlbiJ9" "$REGION_RAW/registry/zhv.zip" 600 zhv_ok || true
sleep 2
feed_part "stations' railway numbers (DB InfraGO OpenStation)" https://bahnhof.de/daten/netex "$REGION_RAW/registry/openstation.xml.gz" 600 openstation_ok || true
ibnr_part Q183 "$REGION_RAW/registry/ibnr.tsv"

# ---- line colours (Träwelling, CC0)
traewelling_ok() {
  python3 -I -c '
import csv, sys
rows = list(csv.DictReader(open(sys.argv[1], encoding="utf-8-sig", newline="")))
if not rows or not {"delfiAgencyID", "lineName", "backgroundColor", "textColor"} <= set(rows[0]): sys.exit(1)
if sum(1 for r in rows if r["delfiAgencyID"] and r["backgroundColor"].startswith("#")) < 1000: sys.exit(1)
' "$1"
}
fetch https://raw.githubusercontent.com/Traewelling/line-colors/main/line-colors.csv "$REGION_RAW/colours/line-colors.csv" traewelling_ok 300 || \
  keep_or_warn "$REGION_RAW/colours/line-colors.csv" "no list of line colours: Germany's lines have DELFI's colours alone"

# ---- map (Geofabrik Germany)
map=$REGION_RAW/osm/germany-latest.osm.pbf
fetch https://download.geofabrik.de/europe/germany-latest.osm.pbf "$map" "" 7200 || keep_or_warn "$map" "no map of Germany"

# ---- address registers & terrain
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

hh_register_url() {
  curl -fsSL --retry 3 --max-time 60 -A "$UA" 'https://suche.transparenz.hamburg.de/api/3/action/package_search?q=name:alkis-adressen-hamburg*&sort=metadata_modified%20desc&rows=5' |
    python3 -I -c 'import json, re, sys; u = sorted(r.get("url", "") for p in json.load(sys.stdin)["result"]["results"] for r in p.get("resources", []) if re.fullmatch(r"https://(www\.)?daten-hamburg\.de/opendata/ALKIS_Adressen/ALKIS_Adressen_HH_\d{4}-\d\d-\d\d\.zip", r.get("url", ""))); print(u[-1]) if u else sys.exit(1)'
}
he_register_url() {
  curl -fsSL --retry 3 --max-time 60 -A "$UA" 'https://gds.hessen.de/INTERSHOP/rest/WFS/HLBG-Geodaten-Site/-/downloadcenter?path=Liegenschaftskataster%2FHauskoordinaten+ohne+Postalische+Angaben+%28txt%29' |
    python3 -I -c 'import json, sys, urllib.parse; u = [x["downloadLink"]["uri"] for x in json.load(sys.stdin)["searchresult"]["downloads"] if x.get("downloadLink", {}).get("uri", "").endswith(".zip")]; print("https://gds.hessen.de/" + urllib.parse.quote(u[0].lstrip("/"), safe="/-_.~")) if u else sys.exit(1)'
}
for state in hh he; do
  if [[ -s $R/$state.zip && $refresh -eq 0 ]]; then echo "have  $R/$state.zip"; continue; fi
  if url=$(${state}_register_url); then register_part "$url" "$R/$state.zip" de_register_ok; else register_kept "$R/$state.zip"; fi
  sleep 2
done

sh_register() {
  local dest=$1 base=https://geodaten.schleswig-holstein.de/gaialight-sh/_apps/dladownload set job i status='' tmp
  if [[ -s $dest && $refresh -eq 0 ]]; then echo "have  $dest"; return 0; fi
  set=$(curl -fsSL --retry 3 --max-time 60 -A "$UA" "$base/_ajax/overview.php?type=hk_alkis&crs=EPSG:25832" | python3 -I -c 'import json, re, sys; rows = [f.get("properties") or {} for f in (json.load(sys.stdin).get("result") or {}).get("features") or []]; b = max((r for r in rows if re.fullmatch(r"\d{6}_HK_\w+", str(r.get("bestand", "")))), key=lambda r: (str(r["bestand"]), int(r["ogc_fid"])), default=None); print(b["bestand"], b["ogc_fid"]) if b else sys.exit(1)') || { register_kept "$dest"; return 0; }
  set -- "$dest" $set
  job=$(curl -fsSL --retry 3 --max-time 60 -A "$UA" --data-urlencode "file[]=$2.zip" --data-urlencode "id[]=$3" -d action=start -d type=hk_alkis -d username= -d buttonClass= "$base/multi.php" | python3 -I -c 'import json, re, sys; j = str(json.load(sys.stdin).get("id", "")); print(j) if re.fullmatch(r"[\w-]+", j) else sys.exit(1)') || { register_kept "$dest"; return 0; }
  for i in $(seq 60); do
    sleep 10
    status=$(curl -fsSL --max-time 60 -A "$UA" "$base/multi.php?action=status&job=$job" | python3 -I -c 'import json, sys; print(json.load(sys.stdin).get("status", ""))') || continue
    [[ $status == done ]] && break
  done
  [[ $status == done ]] || { register_kept "$dest"; return 0; }
  tmp=$(mktemp -d); mkdir -p "$(dirname "$dest")"
  if curl -fSL --retry 3 --max-time 1200 -A "$UA" -o "$tmp/job.zip" "$base/multi.php?action=download&job=$job" &&
    python3 -I -c 'import sys, zipfile; z = zipfile.ZipFile(sys.argv[1]); n = [i for i in z.infolist() if i.filename.lower().endswith(".zip")]; open(sys.argv[2], "wb").write(z.read(max(n, key=lambda i: i.file_size))) if n else sys.exit(1)' "$tmp/job.zip" "$dest.part" && de_register_ok "$dest.part"; then
    mv "$dest.part" "$dest" && echo "wrote $dest"
  else
    rm -f "$dest.part"; register_kept "$dest"
  fi
  rm -rf "$tmp"
}
sh_register "$R/sh.zip"
service_register ogc_hk.py bb "$R/bb.zip" 3600
service_register ogc_hk.py sl "$R/sl.zip" 3600
service_register inspire_ad_wfs.py ni "$R/ni.zip" 10800
dem_tiles

# ---- public & school holidays, MVV fare zones & bus loads
calendar "$REGION_RAW/calendar/openholidays" de

mvv_csv() { # mvv_csv <dest> <url> <encoding> <least-rows> <lost-msg> <col>...
  local dest=$1 url=$2 enc=$3 least=$4 lost=$5 tmp stamp; shift 5
  if [[ -s $dest/SOURCE && $refresh -eq 0 ]]; then echo "have  $dest"; return 0; fi
  tmp=$(mktemp -d); echo "fetch $dest"
  if curl -fsSL --retry 3 --max-time 300 --retry-max-time 300 -A "$UA" -D "$tmp/headers" -o "$tmp/${url##*/}" "$url" &&
    python3 -I -c 'import csv, sys; rows = list(csv.reader(open(sys.argv[1], encoding=sys.argv[2], newline=""), delimiter=";")); sys.exit(0 if rows and set(sys.argv[4:]) <= set(rows[0]) and len(rows) >= int(sys.argv[3]) else 1)' "$tmp/${url##*/}" "$enc" "$least" "$@"; then
    stamp=$(sed -n 's/^[Ll]ast-[Mm]odified: *//p' "$tmp/headers" | tail -1 | tr -d '\r')
    stamp=$(date -u -d "$stamp" +%F 2>/dev/null || echo "unknown")
    echo "${url##*/}, as of $stamp, retrieved $(date -u +%F)" > "$tmp/SOURCE"; rm -f "$tmp/headers"
    swap_dir "$tmp" "$dest" && echo "wrote $dest ($(cat "$dest/SOURCE"))"; return 0
  fi
  keep_or_warn "$dest/SOURCE" "nothing at $dest: $lost"; rm -rf "$tmp"
}
mvv_csv "$REGION_RAW/fares/mvv" https://www.mvv-muenchen.de/fileadmin/mediapool/developer/opendata/Haltestellen_Tarifzonen_s26.csv \
  utf-8-sig 5000 "Germany will have no fares" "Globale ID" "Tarifzone TSR" "Gemeindegebiet"
mvv_csv "$REGION_RAW/occupancy/mvv-regionalbus" https://api.opendata-oepnv.de/dataset/c3b9f55f-e82a-434b-a6b1-a22aada57d49/resource/9cbd727b-0363-4e98-b82f-83c48b07887e/download/mvv-regionalbus-verkehr_2025_auslastung.csv \
  latin-1 100000 "Germany will have no occupancy" Tagtyp Linie "AbZeit Soll" "Global ID" "Nach_Global ID" Auslastung

if [[ -n ${missing_inputs:-} ]]; then echo "error: region $REGION has no $missing_inputs" >&2; false; fi
