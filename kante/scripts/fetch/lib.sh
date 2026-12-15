#!/usr/bin/env bash
# Shared fetch helpers for region parts (de.sh, at.sh) and fetch-data.sh: feeds, registries,
# address registers, terrain tiles, calendars, and MVV CSVs.

keep_or_warn() { # keep_or_warn <path> <warn-msg> [keep-msg]
  if [[ -s $1 ]]; then echo "keep  $1 (${3:-could not fetch a new one})"
  else echo "warning: $2" >&2; fi
}

swap_dir() { # swap_dir <src-dir> <dest-dir>
  rm -rf "$2.old"
  mkdir -p "$(dirname "$2")"
  [[ -d $2 ]] && mv "$2" "$2.old"
  mv "$1" "$2" && rm -rf "$2.old"
}

# gtfs_ok <zip> [least stops [id prefix [min days]]]: validates tables, stop count/prefix (if least>0), and service horizon
gtfs_ok() {
  python3 -I -c '
import csv, datetime, io, sys, zipfile
path, least, prefix, days = sys.argv[1], int(sys.argv[2]), sys.argv[3], int(sys.argv[4])
def no(why): print("  not a feed the engine reads: " + why, file=sys.stderr); sys.exit(1)
z = zipfile.ZipFile(path)
names = {n.rsplit("/", 1)[-1]: n for n in z.namelist() if n.count("/") <= 1}
def tbl(n): return csv.reader(io.TextIOWrapper(z.open(names[n]), encoding="utf-8-sig", newline=""))
def col(n, c):
    if n not in names: return []
    r = tbl(n); h = [x.strip() for x in next(r, [])]
    if c not in h: return []
    i = h.index(c)
    return [row[i].strip() for row in r if len(row) > i and len(row[i].strip()) == 8 and row[i].strip().isdigit()]
if least > 0:
    need = {"agency.txt": ["agency_name"], "routes.txt": ["route_id", "route_type"], "trips.txt": ["route_id", "service_id", "trip_id"],
            "stops.txt": ["stop_id", "stop_name", "stop_lat", "stop_lon"], "stop_times.txt": ["trip_id", "arrival_time", "departure_time", "stop_id", "stop_sequence"]}
    for n, cols in need.items():
        if n not in names: no("no " + n)
        h = [c.strip() for c in next(tbl(n), [])]
        miss = [c for c in cols if c not in h]
        if miss: no(n + " has no column " + ", ".join(miss))
    if "calendar.txt" not in names and "calendar_dates.txt" not in names: no("neither calendar.txt nor calendar_dates.txt")
    r = tbl("stops.txt"); i = [c.strip() for c in next(r)].index("stop_id"); stops = ours = 0
    for row in r:
        if len(row) > i and row[i]: stops += 1; ours += row[i].startswith(prefix)
    if stops < least: no("%d stops, at least %d expected" % (stops, least))
    if 2 * ours < stops: no("%d of %d stop ids begin with %s" % (ours, stops, prefix))
end = max(col("feed_info.txt", "feed_end_date") or [""]) or max(col("calendar.txt", "end_date") + col("calendar_dates.txt", "date") or [""])
if not end: no("no service days")
until = (datetime.date.today() + datetime.timedelta(days=days)).strftime("%Y%m%d")
if end < until: no("its last service day was " + end)
' "$1" "${2:-1}" "${3:-}" "${4:-0}"
}
gtfs_days_left() { gtfs_ok "$1" 0 "" "$2" 2>/dev/null; }

zhv_ok() {
  python3 -I -c '
import csv, io, sys, zipfile
z = zipfile.ZipFile(sys.argv[1]); names = [n for n in z.namelist() if n.lower().endswith(".csv")]
if len(names) != 1: sys.exit(1)
r = csv.reader(io.TextIOWrapper(z.open(names[0]), encoding="utf-8-sig", newline=""), delimiter=";"); h = next(r)
if not {"Type", "DHID", "Parent", "Name", "Latitude", "Longitude"} <= set(h): sys.exit(1)
t, d, la, lo = (h.index(c) for c in ("Type", "DHID", "Latitude", "Longitude")); q = 0
for row in r:
    if len(row) != len(h) or row[t] != "Q" or not row[d].startswith("de:"): continue
    try: lat, lon = float(row[la].replace(",", ".")), float(row[lo].replace(",", "."))
    except ValueError: continue
    if 47 <= lat <= 56 and 5 <= lon <= 16:
        q += 1
        if q >= 300000: sys.exit(0)
sys.exit(1)' "$1"
}

openstation_ok() {
  python3 -I -c '
import gzip, sys
n, head = 0, b""
with gzip.open(sys.argv[1]) as f:
    for line in f:
        if len(head) < 2048: head += line
        n += line.count(b"<Key>EVA</Key>")
        if n > 3000 and b"netex" in head: sys.exit(0)
sys.exit(1)' "$1" 2>/dev/null
}

ibnr_part() {
  if [[ $refresh -eq 0 ]] && young "$2" 7; then echo "have  $2"; return 0; fi
  echo "fetch $2"
  python3 -I scripts/wikidata.py ibnr --country "$1" --out "$2" || echo "warning: no new station numbers from Wikidata; keeping what is at $2" >&2
}

stamp() {
  local head
  head=$(curl -fsSIL --retry 2 --max-time 60 -A "$UA" -w 'url: %{url_effective}\n' "$1" 2>/dev/null) || return 0
  awk '{ sub(/\r$/, ""); l = tolower($0) }
       l ~ /^http\// { len = ""; mod = "" }
       l ~ /^content-length:/ { len = $2 }
       l ~ /^last-modified:/ { mod = $0; sub(/^[^:]*: */, "", mod) }
       l ~ /^url: / { url = $2 }
       END { if (url != "" && (len != "" || mod != "")) print url, len, mod }' <<<"$head"
}

feed_part() { # feed_part <what> <url> <dest> <max-s> <check>
  local what=$1 url=$2 dest=$3 max=$4 check=$5 now='' to='' feed=0 refresh=$refresh
  [[ $dest != */gtfs/* ]] || feed=1
  if [[ -s $dest && $refresh -eq 0 ]] && (( feed )) && ! young "$dest.tried" 1 && ! gtfs_days_left "$dest" 14; then
    echo "old   $dest (runs out within two weeks)"; refresh=1
  fi
  if [[ -s $dest && $refresh -eq 0 ]]; then echo "have  $dest"; return 0; fi
  now=$(stamp "$url"); to=${now%% *}
  if [[ -s $dest && -n $now && $(cat "$dest.url" 2>/dev/null) == "$now" ]]; then
    echo "have  $dest (the file its source has now: ${to##*/})"; return 0
  fi
  mkdir -p "$(dirname "$dest")"; date +%F > "$dest.tried"
  if fetch "${to:-$url}" "$dest" "$check" "$max"; then echo "${now:-$url}" > "$dest.url"; return 0; fi
  if [[ -s $dest ]]; then
    echo "keep  $dest (could not fetch a new $what)"
    if (( feed )) && ! gtfs_days_left "$dest" 0; then echo "warning: $dest has run out: $what has no service on the days to come" >&2; fi
    return 0
  fi
  echo "warning: no $what" >&2; return 1
}

mvo_feed_ok() { gtfs_ok "$1" 100; }
mvo_stops_ok() {
  python3 -I -c '
import csv, io, sys, zipfile
z = zipfile.ZipFile(sys.argv[1])
for m, cols in (("haltestellen.csv", "hst_globid hst_name hst_x hst_y hst_gem_name"), ("steige.csv", "stg_globid stg_name stg_x stg_y")):
    if not set(cols.split()) <= set(next(csv.reader(io.TextIOWrapper(z.open(m), "utf-8-sig", newline="")))): sys.exit(1)
' "$1" 2>/dev/null
}

mvo_part() { # mvo_part <id> <dest> [check]
  local id=$1 dest=$2 ok=${3:-mvo_feed_ok} rc=0
  mkdir -p "$(dirname "$dest")"
  python3 -I scripts/fetch/mvo.py --id "$id" --dest "$dest" --year "$(timetable_year)" --secrets "${KANTE_SECRETS:-$(dirname "$RAW")/secrets}" --agent "$UA" --refresh "$refresh" || rc=$?
  case $rc in
    0) ;; 3) echo "have  $dest"; return 0 ;; 4|5) return "$rc" ;;
    *) rm -f "$dest.part"; keep_or_warn "$dest" "could not fetch $dest"; return 0 ;;
  esac
  if ! python3 -I -c 'import sys, zipfile; sys.exit(0 if zipfile.ZipFile(sys.argv[1]).testzip() is None else 1)' "$dest.part" 2>/dev/null || ! "$ok" "$dest.part"; then
    echo "error: data set $id is not what the engine reads; keeping the file there is" >&2
    rm -f "$dest.part" "$dest.part.url"; return 0
  fi
  mv "$dest.part" "$dest"; mv "$dest.part.url" "$dest.url"
  echo "fetched $dest ($(cat "$dest.url"))"
}

at_register_ok() {
  python3 -I -c '
import csv, io, sys, zipfile
z = zipfile.ZipFile(sys.argv[1]); names = {n.upper(): n for n in z.namelist()}
if not {"ADRESSE.CSV", "STRASSE.CSV", "GEMEINDE.CSV", "ORTSCHAFT.CSV"} <= set(names): sys.exit(1)
r = csv.reader(io.TextIOWrapper(z.open(names["ADRESSE.CSV"]), encoding="utf-8-sig", newline=""), delimiter=";"); h = next(r)
if not {"GKZ", "OKZ", "SKZ", "PLZ", "HNR_ADR_ZUSAMMEN", "GNRADRESSE", "RW", "HW", "EPSG"} <= set(h): sys.exit(1)
nb, rw, hw, ep = (h.index(c) for c in ("HNR_ADR_ZUSAMMEN", "RW", "HW", "EPSG")); ok = 0
for row in r:
    if len(row) != len(h) or not row[nb] or row[ep] not in ("31254", "31255", "31256"): continue
    try: float(row[rw]); float(row[hw])
    except ValueError: continue
    ok += 1
    if ok >= 2000000: sys.exit(0)
sys.exit(1)' "$1"
}

de_register_ok() {
  python3 -I -c '
import csv, io, re, struct, sys, zipfile
def text(z):
    ns = [i for i in z.infolist() if i.filename.lower().endswith((".txt", ".csv"))]
    if not ns: return False
    f = io.TextIOWrapper(z.open(max(ns, key=lambda i: i.file_size)), encoding="utf-8", errors="replace", newline="")
    sep = ";" if f.readline().count(";") >= 10 else ","; ok = 0
    for r in csv.reader(f, delimiter=sep):
        if len(r) < 20 or not r[3].strip().isdigit() or not 1 <= int(r[3]) <= 16 or not r[15].strip(): continue
        e = r[18].strip().replace(",", ".")
        if (r[17].strip() or e[:2]) not in ("32", "33"): continue
        try: float(e); float(r[19].replace(",", "."))
        except ValueError: continue
        ok += 1
        if ok >= 50000: return True
    return False
ADDR = re.compile(rb"<(?:fme:adressen|(?:ad:)?Address)[\s>]")
def gml(z):
    n = 0
    for name in [m for m in z.namelist() if m.lower().endswith((".gml", ".xml"))]:
        head = z.open(name).read(1 << 16)
        if not ADDR.search(head): continue
        if not re.search(rb"EPSG(::|/0/|:)2583[23]", head, re.I): return False
        for line in z.open(name):
            n += len(ADDR.findall(line))
            if n >= 50000: return True
    return False
def shape(z):
    inner = [n for n in z.namelist() if n.lower().endswith(".zip")]
    if inner and not any(n.lower().endswith(".shp") for n in z.namelist()): z = zipfile.ZipFile(io.BytesIO(z.read(inner[0])))
    ns = {n.lower().rsplit(".", 1)[-1]: n for n in z.namelist()}
    if not {"shp", "dbf", "prj"} <= set(ns): return False
    prj = z.read(ns["prj"]).decode("latin-1")
    return "UTM" in prj and bool(re.search(r"3[23]N", prj)) and struct.unpack("<I", z.open(ns["dbf"]).read(8)[4:8])[0] >= 50000
z = zipfile.ZipFile(sys.argv[1])
sys.exit(0 if gml(z) or shape(z) or text(z) else 1)' "$1"
}

register_kept() { keep_or_warn "$1" "no $1: $REGION has OpenStreetMap's doors and addresses only there"; }
register_part() { fetch "$1" "$2" "$3" 1200 || register_kept "$2"; return 0; }
service_register() { # service_register <script> <state> <dest> <seconds>
  if [[ -s $3 && $refresh -eq 0 ]]; then echo "have  $3"; return 0; fi
  mkdir -p "$(dirname "$3")"; echo "fetch $3 (piece by piece)"
  python3 -I "scripts/fetch/$1" "$2" "$3" --user-agent "$UA" --max-seconds "$4" || register_kept "$3"
}

DEM_TILES_URL=https://download.mapterhorn.com/planet.pmtiles
dem_tiles() {
  mkdir -p "$REGION_RAW/dem"
  if [[ -s $REGION_RAW/dem/URL ]]; then echo "have  $REGION_RAW/dem/URL"; return 0; fi
  local head
  head=$(curl -fsSL --retry 3 --max-time 60 -r 0-7 -A "$UA" "$DEM_TILES_URL" | od -An -c | tr -d ' \n') || true
  if [[ $head != 'PMTiles003' ]]; then
    echo "warning: $DEM_TILES_URL is not a PMTiles archive answering range requests: walks in $REGION are timed as if flat" >&2; return 0
  fi
  echo "$DEM_TILES_URL" > "$REGION_RAW/dem/URL"; echo "wrote $REGION_RAW/dem/URL"
}

OPENHOLIDAYS=https://codeload.github.com/openpotato/openholidaysapi.data/tar.gz/refs/heads/main
calendar() { # calendar <dest> <cc>...
  local dest=$1 tmp; shift
  if [[ -s $dest/SOURCE && $refresh -eq 0 ]]; then echo "have  $dest"; return 0; fi
  tmp=$(mktemp -d); echo "fetch $dest"
  if curl -fsSL --retry 3 --max-time 120 --retry-max-time 120 -A "$UA" -o "$tmp/cal.tar.gz" "$OPENHOLIDAYS" &&
    python3 -I -c '
import csv, os, sys, tarfile
arch, out, ccs = sys.argv[1], sys.argv[2], sys.argv[3:]
with tarfile.open(arch) as t:
    commit = t.pax_headers.get("comment", "")
    for m in t.getmembers():
        p = m.name.split("/")
        if not m.isfile() or len(p) < 4 or p[1] != "src" or p[2] not in ccs: continue
        rel = p[2:]
        if any(x in ("", ".", "..") for x in rel) or not rel[-1].endswith(".csv"): continue
        fp = os.path.join(out, *rel); os.makedirs(os.path.dirname(fp), exist_ok=True)
        open(fp, "wb").write(t.extractfile(m).read())
for cc in ccs:
    p = os.path.join(out, cc, "holidays", "holidays.public.csv")
    if not os.path.exists(p): sys.exit(f"no public holidays of {cc}")
    rows = list(csv.reader(open(p, encoding="utf-8-sig", newline=""), delimiter=";"))
    if not rows or not {"StartDate", "Type", "Name"} <= set(rows[0]) or len(rows) < 50: sys.exit(f"{p}: bad columns")
open(os.path.join(out, "SOURCE"), "w").write(f"openpotato/openholidaysapi.data@{commit}\n" if commit else "openpotato/openholidaysapi.data\n")
' "$tmp/cal.tar.gz" "$tmp/out" "$@"; then
    swap_dir "$tmp/out" "$dest" && echo "wrote $dest ($(cat "$dest/SOURCE"))"
  else
    keep_or_warn "$dest/SOURCE" "no calendar at $dest: the engine will have no holidays there"
  fi
  rm -rf "$tmp"; return 0
}
