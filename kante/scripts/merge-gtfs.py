#!/usr/bin/env python3
"""Join this year's and next year's consecutive GTFS feeds: merge-gtfs.py <this.zip> <next.zip> <out.zip>"""
import csv, datetime, io, sys, zipfile

PREFIX = "next:"
SHARED = {"agency.txt": "agency_id", "stops.txt": "stop_id"}
REFS = {"route_id": "route", "from_route_id": "route", "to_route_id": "route", "service_id": "service",
        "trip_id": "trip", "from_trip_id": "trip", "to_trip_id": "trip"}
OWNERS = {"route": [("routes.txt", "route_id")], "trip": [("trips.txt", "trip_id")],
          "service": [("calendar.txt", "service_id"), ("calendar_dates.txt", "service_id")]}
GENERIC = ("from_route_id", "to_route_id", "from_trip_id", "to_trip_id")
PAIR_COLS = ("from_stop_id", "to_stop_id", "transfer_type")


def table(z, name):
    if name not in z.namelist():
        return [], iter(())
    r = csv.reader(io.TextIOWrapper(z.open(name), encoding="utf-8-sig", newline=""))
    return next(r, []), r


def column(z, name, col):
    head, rows = table(z, name)
    if col in head:
        i = head.index(col)
        for row in rows:
            if i < len(row):
                yield row[i]


def ymd(s):
    return datetime.datetime.strptime(s, "%Y%m%d").date()


def merge(this_path, next_path, out_path):
    this, nxt = zipfile.ZipFile(this_path), zipfile.ZipFile(next_path)
    info = [dict(zip(h, next(r, []))) for h, r in (table(z, "feed_info.txt") for z in (this, nxt))]
    if not all(i.get("feed_start_date") and i.get("feed_end_date") for i in info):
        sys.exit("merge-gtfs: a feed_info.txt without feed_start_date and feed_end_date: not joining them")
    if ymd(info[1]["feed_start_date"]) != ymd(info[0]["feed_end_date"]) + datetime.timedelta(days=1):
        sys.exit(f"merge-gtfs: the next year starts {info[1]['feed_start_date']}, not the day after {info[0]['feed_end_date']}: not joining them")

    clash = {}
    for kind, owners in OWNERS.items():
        mine = {v for name, col in owners for v in column(this, name, col) if v}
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
                key, generic = SHARED.get(name), name == "transfers.txt"
                k1, k2 = (h.index(key) if key in h else None for h in (h1, h2))
                g1, g2 = ([h.index(c) for c in GENERIC if c in h] for h in (h1, h2))
                p1, p2 = ([h.index(c) for c in PAIR_COLS if c in h] for h in (h1, h2))
                seen, pad = set(), [""] * (len(head) - len(h1))
                for row in rows1:
                    if not row:
                        continue
                    if k1 is not None and k1 < len(row):
                        seen.add(row[k1])
                    elif generic and not any(row[i] for i in g1 if i < len(row)):
                        seen.add(tuple(row[i] if i < len(row) else "" for i in p1))
                    w.writerow(row + pad if pad else row)
                take = [h2.index(c) if c in h2 else None for c in head]
                renames = [(i, clash[REFS[c]]) for i, c in enumerate(head) if c in REFS and clash[REFS[c]]]
                if take == list(range(len(h2))) and not renames and k2 is None and not generic:
                    w.writerows(rows2)
                    continue
                for row in rows2:
                    if not row or (k2 is not None and k2 < len(row) and row[k2] in seen):
                        continue
                    if generic and not any(row[i] for i in g2 if i < len(row)) and tuple(row[i] if i < len(row) else "" for i in p2) in seen:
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
