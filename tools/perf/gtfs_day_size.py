# Usage: python3 -I tools/perf/gtfs_day_size.py kante/data/raw/gtfs/gtfs.zip 20261210
"""Size of one service day of a GTFS feed: trips, stop events, distinct stop patterns, and a rough
compact encoding (pattern hop profile + trip start times) compressed with xz (lzma)."""
import csv, io, sys, zipfile, datetime, lzma, struct, collections

path, day = sys.argv[1], sys.argv[2]  # day as YYYYMMDD
d = datetime.date(int(day[:4]), int(day[4:6]), int(day[6:]))
wd = ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"][d.weekday()]
z = zipfile.ZipFile(path)

def rows(name):
    with z.open(name) as f:
        yield from csv.DictReader(io.TextIOWrapper(f, "utf-8-sig"))

active = set()
names = set(z.namelist())
if "calendar.txt" in names:
    for r in rows("calendar.txt"):
        if r["start_date"] <= day <= r["end_date"] and r[wd] == "1":
            active.add(r["service_id"])
if "calendar_dates.txt" in names:
    for r in rows("calendar_dates.txt"):
        if r["date"] == day:
            (active.add if r["exception_type"] == "1" else active.discard)(r["service_id"])

trips = {r["trip_id"] for r in rows("trips.txt") if r["service_id"] in active}
total_trips = None

def secs(t):
    h, m, s = t.split(":")
    return int(h) * 3600 + int(m) * 60 + int(s)

seqs = collections.defaultdict(list)
n_rows = 0
with z.open("stop_times.txt") as f:
    rd = csv.reader(io.TextIOWrapper(f, "utf-8-sig"))
    hdr = next(rd)
    ti, si, ai, di, qi = (hdr.index(k) for k in ("trip_id", "stop_id", "arrival_time", "departure_time", "stop_sequence"))
    for r in rd:
        n_rows += 1
        if r[ti] in trips:
            seqs[r[ti]].append((int(r[qi]), r[si], secs(r[ai]), secs(r[di])))

events = sum(len(v) for v in seqs.values())
patterns = {}   # stop tuple -> id
profiles = {}   # (pattern, hop times) -> id
starts = collections.defaultdict(list)  # profile id -> start times
for t, v in seqs.items():
    v.sort()
    stops = tuple(s for _, s, _, _ in v)
    p = patterns.setdefault(stops, len(patterns))
    t0 = v[0][3]
    prof = (p, tuple((a - t0, dd - t0) for _, _, a, dd in v))
    starts[profiles.setdefault(prof, len(profiles))].append(t0)

buf = io.BytesIO()
stop_ids = {}
for stops, p in patterns.items():
    buf.write(struct.pack("<H", len(stops)))
    for s in stops:
        buf.write(struct.pack("<I", stop_ids.setdefault(s, len(stop_ids))))
for (p, hops), i in profiles.items():
    buf.write(struct.pack("<I", p))
    for a, dd in hops:
        buf.write(struct.pack("<HH", min(a // 30, 65535), min(dd // 30, 65535)))
    st = sorted(starts[i])
    buf.write(struct.pack("<H", len(st)))
    prev = 0
    for s in st:
        buf.write(struct.pack("<H", min(s - prev, 65535))); prev = s
raw = buf.getvalue()
print(f"date {day}: services {len(active)}, trips {len(seqs)}, stop events {events:,} (of {n_rows:,} rows in the feed)")
print(f"distinct stop patterns {len(patterns):,}, distinct timing profiles {len(profiles):,}, stops used {len(stop_ids):,}")
print(f"compact day: {len(raw)/1e6:.1f} MB raw, {len(lzma.compress(raw, preset=6))/1e6:.2f} MB xz (stop ids/names not included)")
