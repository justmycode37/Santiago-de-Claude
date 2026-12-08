#!/usr/bin/env python3
"""Join this timetable year's GTFS feed and the next year's into one feed, so the engine can plan trips on both sides
of the timetable change (second Sunday of December) in the weeks before it. fetch-data.sh runs it.

    merge-gtfs.py <this year.zip> <next year.zip> <out.zip>

- feed_info.txt: this year's row, valid until the next year's last day. Its feed_version stays, because the realtime
  feed uses this year's ids.
- agency.txt, stops.txt: one row per id. Where both years have an id, this year's row is kept.
- routes, services, trips: a next-year id that this year also uses gets the prefix `next:` (in 2027 only service ids
  clash), and every column that refers to it follows.
- transfers.txt: the next year's stop-to-stop rows (no route or trip) only where this year has none for that pair.

Exits 1 when the next year does not start the day after this year ends, because those days would hold both years'
trips.
"""
import csv
import datetime
import io
import sys
import zipfile

PREFIX = "next:"
SHARED = {"agency.txt": "agency_id", "stops.txt": "stop_id"}
# The kind of id each column holds. GTFS uses these column names the same way in every file.
REFS = {"route_id": "route", "from_route_id": "route", "to_route_id": "route", "service_id": "service",
        "trip_id": "trip", "from_trip_id": "trip", "to_trip_id": "trip"}
OWNERS = {"route": [("routes.txt", "route_id")], "trip": [("trips.txt", "trip_id")],
          "service": [("calendar.txt", "service_id"), ("calendar_dates.txt", "service_id")]}
GENERIC = ("from_route_id", "to_route_id", "from_trip_id", "to_trip_id")  # all empty: a transfer between two stops


def table(z, name):
    """(header, row iterator) of one member; ([], []) when the feed has no such member."""
    if name not in z.namelist():
        return [], iter(())
    r = csv.reader(io.TextIOWrapper(z.open(name), encoding="utf-8-sig", newline=""))
    return next(r, []), r


def column(z, name, col):
    head, rows = table(z, name)
    if col not in head:
        return
    i = head.index(col)
    for row in rows:
        if i < len(row):
            yield row[i]


def ymd(s):
    return datetime.datetime.strptime(s, "%Y%m%d").date()


def merge(this_path, next_path, out_path):
    this, nxt = zipfile.ZipFile(this_path), zipfile.ZipFile(next_path)
    info = []
    for z in (this, nxt):
        head, rows = table(z, "feed_info.txt")
        info.append(dict(zip(head, next(rows, []))))
    if not all(i.get("feed_start_date") and i.get("feed_end_date") for i in info):
        sys.exit("merge-gtfs: a feed_info.txt without feed_start_date and feed_end_date: not joining them")
    if ymd(info[1]["feed_start_date"]) != ymd(info[0]["feed_end_date"]) + datetime.timedelta(days=1):
        sys.exit(f"merge-gtfs: the next year starts {info[1]['feed_start_date']}, not the day after "
                 f"{info[0]['feed_end_date']}: not joining them")

    clash = {}
    for kind, owners in OWNERS.items():
        mine = {v for name, col in owners for v in column(this, name, col) if v}  # (an empty id is no id: never renamed)
        clash[kind] = {v for name, col in owners for v in column(nxt, name, col) if v in mine}

    with zipfile.ZipFile(out_path, "w", zipfile.ZIP_DEFLATED, compresslevel=1) as out:
        for name in dict.fromkeys(this.namelist() + nxt.namelist()):
            h1, rows1 = table(this, name)
            h2, rows2 = table(nxt, name)
            head = h1 + [c for c in h2 if c not in h1]
            with out.open(name, "w", force_zip64=True) as raw, io.TextIOWrapper(raw, encoding="utf-8", newline="") as f:
                w = csv.writer(f, lineterminator="\n")
                w.writerow(head)
                if name == "feed_info.txt":
                    row = dict(info[0], feed_end_date=info[1]["feed_end_date"])
                    w.writerow([row.get(c, "") for c in head])
                    continue

                key = SHARED.get(name)
                k1 = h1.index(key) if key in h1 else None
                generic = name == "transfers.txt"
                g1 = [h1.index(c) for c in GENERIC if c in h1]
                pair1 = [h1.index(c) for c in ("from_stop_id", "to_stop_id", "transfer_type") if c in h1]
                seen = set()
                pad = [""] * (len(head) - len(h1))
                for row in rows1:
                    if not row:  # a blank line
                        continue
                    if k1 is not None and k1 < len(row):
                        seen.add(row[k1])
                    elif generic and not any(row[i] for i in g1 if i < len(row)):
                        seen.add(tuple(row[i] if i < len(row) else "" for i in pair1))
                    w.writerow(row + pad if pad else row)

                # the next year's rows, in this file's column order; ids that clash renamed
                take = [h2.index(c) if c in h2 else None for c in head]
                renames = [(i, clash[REFS[c]]) for i, c in enumerate(head) if c in REFS and clash[REFS[c]]]
                k2 = h2.index(key) if key in h2 else None
                g2 = [h2.index(c) for c in GENERIC if c in h2]
                pair2 = [h2.index(c) for c in ("from_stop_id", "to_stop_id", "transfer_type") if c in h2]
                if take == list(range(len(h2))) and not renames and k2 is None and not generic:
                    w.writerows(rows2)  # nothing to change: the fast path stop_times.txt takes
                    continue
                for row in rows2:
                    if not row:
                        continue
                    if k2 is not None and k2 < len(row) and row[k2] in seen:
                        continue
                    if generic and not any(row[i] for i in g2 if i < len(row)) and \
                            tuple(row[i] if i < len(row) else "" for i in pair2) in seen:
                        continue
                    row = [row[i] if i is not None and i < len(row) else "" for i in take]
                    for i, ids in renames:
                        if row[i] in ids:
                            row[i] = PREFIX + row[i]
                    w.writerow(row)


if __name__ == "__main__":
    if len(sys.argv) != 4:
        sys.exit(__doc__)
    merge(*sys.argv[1:])
