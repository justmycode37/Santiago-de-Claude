#!/usr/bin/env bash
# Stream F's helpers for the regions' parts (de.sh, at.sh): the checks that an address register is what the engine
# reads (kante_link::register_at, register_de), and the terrain tiles' URL (kante_elevation::step). Sourced by a part;
# uses its fetch(), $RAW, $UA, $refresh, $REGION, $REGION_RAW.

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

# a state's house coordinates as register_de.rs reads them: a text file of over 50 000 rows in ETRS89 / UTM
de_register_ok() {
  python3 -I -c '
import sys, zipfile
z = zipfile.ZipFile(sys.argv[1])
texts = [i for i in z.infolist() if i.filename.lower().endswith((".txt", ".csv"))]
if not texts: sys.exit(1)
f = z.open(max(texts, key=lambda i: i.file_size))
ok = 0
for line in f:
    r = line.decode("utf-8", "replace").rstrip("\r\n").split(";")
    if len(r) < 20 or not r[3].strip().isdigit() or not (1 <= int(r[3]) <= 16) or r[17].strip() not in ("32", "33") or not r[15].strip(): continue
    try: float(r[18].replace(",", ".")); float(r[19].replace(",", "."))
    except ValueError: continue
    ok += 1
    if ok >= 50000: sys.exit(0)
sys.exit(1)' "$1"
}

# register <url> <dest> <check>: a register, within 20 minutes; a failed download keeps the file there is
register_part() {
  fetch "$1" "$2" "$3" 1200 && return 0
  if [[ -s $2 ]]; then echo "keep  $2 (could not fetch a new one)"
  else echo "warning: no $2: $REGION has OpenStreetMap's doors and addresses only there" >&2; fi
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
