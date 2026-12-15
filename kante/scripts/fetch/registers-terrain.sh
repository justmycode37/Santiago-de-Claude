#!/usr/bin/env bash
# Helpers for the regions' parts (de.sh, at.sh): the checks that an address register is what the engine
# reads (kante_link::register_at, register_de), and the terrain tiles' URL (kante_elevation::step). Sourced by a part
# (uses its fetch(), $RAW, $UA, $refresh, $REGION, $REGION_RAW), and by fetch-data.sh --elevation for dem_tiles alone.

# BEV's tables with the columns register_at.rs reads, and over two million addresses in Gauss-Krueger
at_register_ok() {
  python3 -I -c '
import csv, io, sys, zipfile
z = zipfile.ZipFile(sys.argv[1])
names = {n.upper(): n for n in z.namelist()}
if not {"ADRESSE.CSV", "STRASSE.CSV", "GEMEINDE.CSV", "ORTSCHAFT.CSV"} <= set(names): sys.exit(1)
r = csv.reader(io.TextIOWrapper(z.open(names["ADRESSE.CSV"]), encoding="utf-8-sig", newline=""), delimiter=";")
head = next(r)
need = ["GKZ", "OKZ", "SKZ", "PLZ", "HNR_ADR_ZUSAMMEN", "GNRADRESSE", "RW", "HW", "EPSG"]
if not set(need) <= set(head): sys.exit(1)
nb, rw, hw, ep = (head.index(c) for c in ("HNR_ADR_ZUSAMMEN", "RW", "HW", "EPSG"))
ok = 0
for row in r:
    if len(row) != len(head) or not row[nb] or row[ep] not in ("31254", "31255", "31256"): continue
    try: float(row[rw]); float(row[hw])
    except ValueError: continue
    ok += 1
    if ok >= 2000000: sys.exit(0)
sys.exit(1)' "$1"
}

# a state's house coordinates as register_de.rs reads them, over 50 000 addresses in ETRS89 / UTM 32 or 33: the HK-DE
# text (';', or ',' with quotes), Hamburg's GML, INSPIRE addresses (GML, in one file or many), or Bremen's shapefile in
# a zip inside the zip
de_register_ok() {
  python3 -I -c '
import csv, io, re, struct, sys, zipfile
def text(z):
    names = [i for i in z.infolist() if i.filename.lower().endswith((".txt", ".csv"))]
    if not names: return False
    f = io.TextIOWrapper(z.open(max(names, key=lambda i: i.file_size)), encoding="utf-8", errors="replace", newline="")
    first = f.readline()
    sep = ";" if first.count(";") >= 10 else ","
    ok = 0
    for r in csv.reader(f, delimiter=sep):
        if len(r) < 20 or not r[3].strip().isdigit() or not 1 <= int(r[3]) <= 16 or not r[15].strip(): continue
        e = r[18].strip().replace(",", ".")
        zone = r[17].strip() or e[:2]
        if zone not in ("32", "33"): continue
        try: float(e); float(r[19].replace(",", "."))
        except ValueError: continue
        ok += 1
        if ok >= 50000: return True
    return False
ADDRESS = re.compile(rb"<(?:fme:adressen|(?:ad:)?Address)[\s>]")
def gml(z):
    n = 0
    for name in [m for m in z.namelist() if m.lower().endswith((".gml", ".xml"))]:
        head = z.open(name).read(1 << 16)
        if not ADDRESS.search(head): continue
        if not re.search(rb"EPSG(::|/0/|:)2583[23]", head, re.I): return False
        for line in z.open(name):
            n += len(ADDRESS.findall(line))
            if n >= 50000: return True
    return False
def shape(z):
    inner = [n for n in z.namelist() if n.lower().endswith(".zip")]
    if inner and not any(n.lower().endswith(".shp") for n in z.namelist()):
        z = zipfile.ZipFile(io.BytesIO(z.read(inner[0])))
    names = {n.lower().rsplit(".", 1)[-1]: n for n in z.namelist()}
    if not {"shp", "dbf", "prj"} <= set(names): return False
    if "UTM" not in z.read(names["prj"]).decode("latin-1") or not re.search(r"3[23]N", z.read(names["prj"]).decode("latin-1")): return False
    return struct.unpack("<I", z.open(names["dbf"]).read(8)[4:8])[0] >= 50000
z = zipfile.ZipFile(sys.argv[1])
sys.exit(0 if gml(z) or shape(z) or text(z) else 1)' "$1"
}

# A state whose file's address changes (a date in it): the newest, looked up first; <dest> kept when the lookup fails.
# Hamburg: the newest "ALKIS Adressen Hamburg" in the city's open-data catalogue (CKAN), its GML zip of the latest date
hh_register_url() {
  curl -fsSL --retry 3 --max-time 60 -A "$UA" 'https://suche.transparenz.hamburg.de/api/3/action/package_search?q=name:alkis-adressen-hamburg*&sort=metadata_modified%20desc&rows=5' |
    python3 -I -c '
import json, re, sys
urls = [r.get("url", "") for p in json.load(sys.stdin)["result"]["results"] for r in p.get("resources", [])]
urls = sorted(u for u in urls if re.fullmatch(r"https://(www\.)?daten-hamburg\.de/opendata/ALKIS_Adressen/ALKIS_Adressen_HH_\d{4}-\d\d-\d\d\.zip", u))
print(urls[-1]) if urls else sys.exit(1)'
}
# Hesse: the download centre's current file of "Hauskoordinaten ohne postalische Angaben (txt)"
he_register_url() {
  curl -fsSL --retry 3 --max-time 60 -A "$UA" 'https://gds.hessen.de/INTERSHOP/rest/WFS/HLBG-Geodaten-Site/-/downloadcenter?path=Liegenschaftskataster%2FHauskoordinaten+ohne+Postalische+Angaben+%28txt%29' |
    python3 -I -c '
import json, sys, urllib.parse
d = json.load(sys.stdin)
u = [x["downloadLink"]["uri"] for x in d["searchresult"]["downloads"] if x.get("downloadLink", {}).get("uri", "").endswith(".zip")]
if not u: sys.exit(1)
print("https://gds.hessen.de/" + urllib.parse.quote(u[0].lstrip("/"), safe="/-_.~"))'
}

# Schleswig-Holstein: the newest set of house coordinates in UTM 32 from the state's download service, which packs
# it on request (a job: start, ask until done, fetch); the zip it gives holds the published zip, which is kept
sh_register() {
  local dest=$1 base=https://geodaten.schleswig-holstein.de/gaialight-sh/_apps/dladownload
  if [[ -s $dest && $refresh -eq 0 ]]; then echo "have  $dest"; return 0; fi
  local set job i status tmp
  set=$(curl -fsSL --retry 3 --max-time 60 -A "$UA" "$base/_ajax/overview.php?type=hk_alkis&crs=EPSG:25832" | python3 -I -c '
import json, re, sys
d = json.load(sys.stdin)
rows = [f.get("properties") or {} for f in (d.get("result") or {}).get("features") or []]
best = max((r for r in rows if re.fullmatch(r"\d{6}_HK_\w+", str(r.get("bestand", "")))), key=lambda r: (str(r["bestand"]), int(r["ogc_fid"])), default=None)
print(best["bestand"], best["ogc_fid"]) if best else sys.exit(1)') || { register_kept "$dest"; return 0; }
  set -- "$dest" $set
  job=$(curl -fsSL --retry 3 --max-time 60 -A "$UA" --data-urlencode "file[]=$2.zip" --data-urlencode "id[]=$3" -d action=start \
    -d type=hk_alkis -d username= -d buttonClass= "$base/multi.php" |
    python3 -I -c 'import json, re, sys; j = str(json.load(sys.stdin).get("id", "")); print(j) if re.fullmatch(r"[\w-]+", j) else sys.exit(1)') || { register_kept "$dest"; return 0; }
  for i in $(seq 60); do
    sleep 10
    status=$(curl -fsSL --max-time 60 -A "$UA" "$base/multi.php?action=status&job=$job" | python3 -I -c 'import json, sys; print(json.load(sys.stdin).get("status", ""))') || continue
    [[ $status == done ]] && break
  done
  [[ $status == done ]] || { register_kept "$dest"; return 0; }
  tmp=$(mktemp -d)
  mkdir -p "$(dirname "$dest")"
  if curl -fSL --retry 3 --max-time 1200 -A "$UA" -o "$tmp/job.zip" "$base/multi.php?action=download&job=$job" &&
    python3 -I -c '
import sys, zipfile
z = zipfile.ZipFile(sys.argv[1])
n = [i for i in z.infolist() if i.filename.lower().endswith(".zip")]
if not n: sys.exit(1)
open(sys.argv[2], "wb").write(z.read(max(n, key=lambda i: i.file_size)))' "$tmp/job.zip" "$dest.part" && de_register_ok "$dest.part"; then
    mv "$dest.part" "$dest" && echo "wrote $dest"
  else
    rm -f "$dest.part"; register_kept "$dest"
  fi
  rm -rf "$tmp"
}

# service_register <script> <state> <dest> <seconds>: a state whose addresses are only a service, read piece by piece
# by scripts/fetch/<script> within <seconds>: Brandenburg and Saarland an OGC API Features service into the HK-DE text
# (ogc_hk.py), Lower Saxony an INSPIRE WFS into its GML (inspire_ad_wfs.py, which keeps what it has for the next run)
service_register() {
  local script=$1 state=$2 dest=$3 seconds=$4
  if [[ -s $dest && $refresh -eq 0 ]]; then echo "have  $dest"; return 0; fi
  mkdir -p "$(dirname "$dest")"
  echo "fetch $dest (piece by piece)"
  python3 -I "scripts/fetch/$script" "$state" "$dest" --user-agent "$UA" --max-seconds "$seconds" || register_kept "$dest"
}

register_kept() {
  if [[ -s $1 ]]; then echo "keep  $1 (could not fetch a new one)"
  else echo "warning: no $1: $REGION has OpenStreetMap's doors and addresses only there" >&2; fi
}

# register <url> <dest> <check>: a register, within 20 minutes; a failed download keeps the file there is
register_part() {
  fetch "$1" "$2" "$3" 1200 && return 0
  register_kept "$2"
  return 0
}

# Mapterhorn's terrain tiles (a PMTiles archive of Terrarium WebP tiles, zoom 12, 355 GB): only their URL is kept, in
# $REGION_RAW/dem/URL; kante build reads the tiles the walks need in ranges and keeps their heights beside it
# (terrain.bin). Written once; the archive must answer a range request with a PMTiles version 3 header.
DEM_TILES_URL=https://download.mapterhorn.com/planet.pmtiles
dem_tiles() {
  mkdir -p "$REGION_RAW/dem"
  if [[ -s $REGION_RAW/dem/URL ]]; then
    echo "have  $REGION_RAW/dem/URL"
    return 0
  fi
  local head
  head=$(curl -fsSL --retry 3 --max-time 60 -r 0-7 -A "$UA" "$DEM_TILES_URL" | od -An -c | tr -d ' \n') || true
  if [[ $head != 'PMTiles003' ]]; then
    echo "warning: $DEM_TILES_URL is not a PMTiles archive answering range requests: walks in $REGION are timed as if flat" >&2
    return 0
  fi
  echo "$DEM_TILES_URL" > "$REGION_RAW/dem/URL"
  echo "wrote $REGION_RAW/dem/URL"
}
