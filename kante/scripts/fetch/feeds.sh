#!/usr/bin/env bash
# Helpers for the regions' parts (de.sh, at.sh): the timetable feeds and the registry of stops and
# platforms, each checked to be what the importer reads (kante_gtfs) before it replaces the file there is. Sourced by
# a part; uses its fetch(), young(), timetable_year(), $RAW, $UA, $refresh, $REGION and $REGION_RAW.
#
# A feed is fetched when it is not there; with --refresh, unless its source still has the file that is there
# (<file>.url says which was fetched: the file a link leads to, its size and date); and, once a day at most, when the
# one there runs out within two weeks. A download that fails, is cut short, or is not a feed with days still to come
# keeps the file there is.

# gtfs_ok <zip> [least stops [id prefix]]: the tables and columns kante_gtfs::import reads (in the archive's top
# folder or one below), at least so many stops, half of them with ids that begin so (`de:`: the registry
# ids the stations are grouped and joined by), and service days still to come. Says why not.
gtfs_ok() {
  python3 -I -c '
import csv, datetime, io, sys, zipfile
path, least, prefix = sys.argv[1], int(sys.argv[2]), sys.argv[3]
def no(why):
    print("  not a feed the engine reads: " + why, file=sys.stderr)
    sys.exit(1)
z = zipfile.ZipFile(path)
names = {n.rsplit("/", 1)[-1]: n for n in z.namelist() if n.count("/") <= 1}
def table(name):
    return csv.reader(io.TextIOWrapper(z.open(names[name]), encoding="utf-8-sig", newline=""))
need = {
    "agency.txt": ["agency_name"],
    "routes.txt": ["route_id", "route_type"],
    "trips.txt": ["route_id", "service_id", "trip_id"],
    "stops.txt": ["stop_id", "stop_name", "stop_lat", "stop_lon"],
    "stop_times.txt": ["trip_id", "arrival_time", "departure_time", "stop_id", "stop_sequence"],
}
for name, cols in need.items():
    if name not in names: no("no " + name)
    head = [c.strip() for c in next(table(name), [])]
    missing = [c for c in cols if c not in head]
    if missing: no(name + " has no column " + ", ".join(missing))
if "calendar.txt" not in names and "calendar_dates.txt" not in names: no("neither calendar.txt nor calendar_dates.txt")
r = table("stops.txt")
i = [c.strip() for c in next(r)].index("stop_id")
stops = ours = 0
for row in r:
    if len(row) > i and row[i]:
        stops += 1
        ours += row[i].startswith(prefix)
if stops < least: no("%d stops, at least %d expected" % (stops, least))
if 2 * ours < stops: no("%d of %d stop ids begin with %s" % (ours, stops, prefix))
def column(name, col):
    if name not in names: return []
    r = table(name)
    head = [c.strip() for c in next(r, [])]
    if col not in head: return []
    i = head.index(col)
    return [row[i].strip() for row in r if len(row) > i]
def day(s):
    return s if len(s) == 8 and s.isdigit() else ""
end = max([day(s) for s in column("feed_info.txt", "feed_end_date")] or [""])
if not end:
    end = max([day(s) for s in column("calendar.txt", "end_date")] + [day(s) for s in column("calendar_dates.txt", "date")] or [""])
if not end: no("no service days")
if end < datetime.date.today().strftime("%Y%m%d"): no("its last service day was " + end)
' "$1" "${2:-1}" "${3:-}"
}

# gtfs_days_left <zip> <days>: the feed has service days for at least that many days from today (false when it
# cannot be read)
gtfs_days_left() {
  python3 -I -c '
import csv, datetime, io, sys, zipfile
z = zipfile.ZipFile(sys.argv[1])
names = {n.rsplit("/", 1)[-1]: n for n in z.namelist() if n.count("/") <= 1}
def column(name, col):
    if name not in names: return []
    r = csv.reader(io.TextIOWrapper(z.open(names[name]), encoding="utf-8-sig", newline=""))
    head = [c.strip() for c in next(r, [])]
    if col not in head: return []
    i = head.index(col)
    return [row[i].strip() for row in r if len(row) > i and len(row[i].strip()) == 8 and row[i].strip().isdigit()]
end = max(column("feed_info.txt", "feed_end_date") or [""])
if not end: end = max(column("calendar.txt", "end_date") + column("calendar_dates.txt", "date") or [""])
until = (datetime.date.today() + datetime.timedelta(days=int(sys.argv[2]))).strftime("%Y%m%d")
sys.exit(0 if end >= until else 1)' "$1" "$2" 2>/dev/null
}

# zhv_ok <zip>: the registry as kante_gtfs::registry reads it: one .csv with the columns it reads, and over 300 000
# quays with a place of their own
zhv_ok() {
  python3 -I -c '
import csv, io, sys, zipfile
z = zipfile.ZipFile(sys.argv[1])
names = [n for n in z.namelist() if n.lower().endswith(".csv")]
if len(names) != 1: sys.exit(1)
r = csv.reader(io.TextIOWrapper(z.open(names[0]), encoding="utf-8-sig", newline=""), delimiter=";")
head = next(r)
need = ["Type", "DHID", "Parent", "Name", "Latitude", "Longitude"]
if not set(need) <= set(head): sys.exit(1)
t, d, la, lo = (head.index(c) for c in ("Type", "DHID", "Latitude", "Longitude"))
quays = 0
for row in r:
    if len(row) != len(head) or row[t] != "Q" or not row[d].startswith("de:"): continue
    try: lat, lon = float(row[la].replace(",", ".")), float(row[lo].replace(",", "."))
    except ValueError: continue
    if 47 <= lat <= 56 and 5 <= lon <= 16:
        quays += 1
        if quays >= 300000: sys.exit(0)
sys.exit(1)' "$1"
}

# openstation_ok <xml.gz>: DB InfraGO's OpenStation NeTEx as kante_gtfs's openstation reads it: gzip, a NeTEx
# document, and over 3,000 stations with a railway number (an EVA key)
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

# ibnr_part <country item> <dest>: Wikidata's railway numbers (IBNR, P954) of a country's stations, by
# `scripts/wikidata.py ibnr` (one query to Wikidata's query service; Q183 Germany, Q40 Austria): when the file there
# is a week old (or not there, or --refresh). A failure keeps the file there is; without one the stations have the
# numbers of the region's other registries only.
ibnr_part() {
  local country=$1 dest=$2
  if [[ $refresh -eq 0 ]] && young "$dest" 7; then echo "have  $dest"; return 0; fi
  echo "fetch $dest"
  python3 -I scripts/wikidata.py ibnr --country "$country" --out "$dest" || echo "warning: no new station numbers from Wikidata; keeping what is at $dest" >&2
}

# stamp <url>: what a link answers with today, asked without fetching it: the file it leads to (opendata-oepnv.de's
# sharing links redirect to a file named by its day), its size and its date. Nothing when it cannot be asked or
# says neither.
stamp() {
  local head
  head=$(curl -fsSIL --retry 2 --max-time 60 -A "$UA" -w 'url: %{url_effective}\n' "$1" 2>/dev/null) || return 0
  # (the last answer's headers: a redirect's come first)
  awk '{ sub(/\r$/, ""); l = tolower($0) }
       l ~ /^http\//           { len = ""; mod = "" }
       l ~ /^content-length:/  { len = $2 }
       l ~ /^last-modified:/   { mod = $0; sub(/^[^:]*: */, "", mod) }
       l ~ /^url: /            { url = $2 }
       END { if (url != "" && (len != "" || mod != "")) print url, len, mod }' <<<"$head"
}

# feed_part <what> <url> <dest> <max seconds> <check>: see the head of this file. <what> names it in the messages;
# <check> is run on the download (a function of one argument); a file under gtfs/ is a feed. False when there is no
# file in the end.
feed_part() {
  local what=$1 url=$2 dest=$3 max=$4 check=$5 now='' to='' feed=0 refresh=$refresh
  [[ $dest != */gtfs/* ]] || feed=1
  if [[ -s $dest && $refresh -eq 0 ]] && (( feed )) && ! young "$dest.tried" 1 && ! gtfs_days_left "$dest" 14; then
    echo "old   $dest (runs out within two weeks)"
    refresh=1
  fi
  if [[ -s $dest && $refresh -eq 0 ]]; then
    echo "have  $dest"
    return 0
  fi
  now=$(stamp "$url")
  to=${now%% *}
  if [[ -s $dest && -n $now && $(cat "$dest.url" 2>/dev/null) == "$now" ]]; then
    echo "have  $dest (the file its source has now: ${to##*/})"
    return 0
  fi
  mkdir -p "$(dirname "$dest")"
  date +%F > "$dest.tried"   # (young() wants a file that is not empty)
  if fetch "${to:-$url}" "$dest" "$check" "$max"; then
    echo "${now:-$url}" > "$dest.url"
    return 0
  fi
  if [[ -s $dest ]]; then
    echo "keep  $dest (could not fetch a new $what)"
    if (( feed )) && ! gtfs_days_left "$dest" 0; then echo "warning: $dest has run out: $what has no service on the days to come" >&2; fi
    return 0
  fi
  echo "warning: no $what" >&2
  return 1
}

# Mobilitätsverbünde Österreich's data sets (data.mobilitaetsverbuende.at) need an account, which is the host's:
# KANTE_MVO_TOKEN (a bearer token), or KANTE_MVO_USER and KANTE_MVO_PASSWORD, or the same as "token" or "user" and
# "password" in <data>/secrets/mvo.json (KANTE_SECRETS: the folder). Never in this repository. Without one the part
# says so and leaves these feeds out. mvo_part <data set id> <dest>: scripts/fetch/mvo.py asks the public catalogue
# which file is the data set's now, and fetches it when it is another than the one there.
mvo_feed_ok() { gtfs_ok "$1" 100; }
# Austria's stop register: the two tables the importer reads, with their columns (kante_gtfs's registry)
mvo_stops_ok() {
  python3 -I -c '
import csv, io, sys, zipfile
z = zipfile.ZipFile(sys.argv[1])
for member, columns in (("haltestellen.csv", "hst_globid hst_name hst_x hst_y hst_gem_name"), ("steige.csv", "stg_globid stg_name stg_x stg_y")):
    with z.open(member) as f:
        head = next(csv.reader(io.TextIOWrapper(f, "utf-8-sig", newline="")))
    if not set(columns.split()) <= set(head):
        sys.exit(1)
' "$1" 2>/dev/null
}
# mvo_part <data set> <file> [check of the download]
mvo_part() {
  local id=$1 dest=$2 ok=${3:-mvo_feed_ok} rc=0
  mkdir -p "$(dirname "$dest")"
  python3 -I scripts/fetch/mvo.py --id "$id" --dest "$dest" --year "$(timetable_year)" --secrets "${KANTE_SECRETS:-$(dirname "$RAW")/secrets}" --agent "$UA" --refresh "$refresh" || rc=$?
  case $rc in
    0) ;;                      # fetched to $dest.part
    3) echo "have  $dest"; return 0 ;;
    4) return 4 ;;             # no account: said once by the part
    5) return 5 ;;             # the licence is not accepted: said by mvo.py, and no other set will come
    *) rm -f "$dest.part"
       if [[ -s $dest ]]; then echo "keep  $dest (could not fetch a new one)"; else echo "warning: could not fetch $dest" >&2; fi
       return 0 ;;
  esac
  if ! python3 -I -c 'import sys, zipfile; sys.exit(0 if zipfile.ZipFile(sys.argv[1]).testzip() is None else 1)' "$dest.part" 2>/dev/null || ! "$ok" "$dest.part"; then
    echo "error: data set $id is not what the engine reads; keeping the file there is" >&2
    rm -f "$dest.part" "$dest.part.url"
    return 0
  fi
  mv "$dest.part" "$dest"
  mv "$dest.part.url" "$dest.url"
  echo "fetched $dest ($(cat "$dest.url"))"
}
