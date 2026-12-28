#!/usr/bin/env python3
"""Join this year's and next year's consecutive GTFS feeds: merge-gtfs.py <this.zip> <next.zip> <out.zip>"""

import csv, datetime, io, sys, zipfile

PREFIX, SHARED = "next:", {"agency.txt": "agency_id", "stops.txt": "stop_id"}
REFS = {
    k: k.rsplit("_", 1)[0].split("_")[-1]
    for k in ("route_id", "from_route_id", "to_route_id", "service_id", "trip_id", "from_trip_id", "to_trip_id")
}
OWNERS = {
    "route": [("routes.txt", "route_id")],
    "trip": [("trips.txt", "trip_id")],
    "service": [("calendar.txt", "service_id"), ("calendar_dates.txt", "service_id")],
}
GENERIC, PAIR_COLS = (
    ("from_route_id", "to_route_id", "from_trip_id", "to_trip_id"),
    ("from_stop_id", "to_stop_id", "transfer_type"),
)
ymd = lambda s: datetime.datetime.strptime(s, "%Y%m%d").date()
cell = lambda r, i: r[i] if i is not None and i < len(r) else ""


def table(z, name):
    if name not in z.namelist():
        return [], iter(())
    r = csv.reader(io.TextIOWrapper(z.open(name), encoding="utf-8-sig", newline=""))
    return next(r, []), r


def column(z, name, col):
    head, rows = table(z, name)
    if col in head:
        i = head.index(col)
        yield from (row[i] for row in rows if i < len(row))


def merge(this_path, next_path, out_path):
    this, nxt = zipfile.ZipFile(this_path), zipfile.ZipFile(next_path)
    info = [dict(zip(h, next(r, []))) for h, r in (table(z, "feed_info.txt") for z in (this, nxt))]
    if not all(i.get("feed_start_date") and i.get("feed_end_date") for i in info):
        sys.exit("merge-gtfs: a feed_info.txt without feed_start_date and feed_end_date: not joining them")
    if ymd(info[1]["feed_start_date"]) != ymd(info[0]["feed_end_date"]) + datetime.timedelta(days=1):
        sys.exit(
            f"merge-gtfs: the next year starts {info[1]['feed_start_date']}, not the day after {info[0]['feed_end_date']}: not joining them"
        )
    clash = {
        k: {v for n, c in ow for v in column(nxt, n, c) if v in mine}
        for k, ow in OWNERS.items()
        for mine in ({v for n, c in ow for v in column(this, n, c) if v},)
    }
    with zipfile.ZipFile(out_path, "w", zipfile.ZIP_DEFLATED, compresslevel=1) as out:
        for name in dict.fromkeys(this.namelist() + nxt.namelist()):
            (h1, rows1), (h2, rows2) = table(this, name), table(nxt, name)
            head = h1 + [c for c in h2 if c not in h1]
            with out.open(name, "w", force_zip64=True) as raw, io.TextIOWrapper(raw, encoding="utf-8", newline="") as f:
                w = csv.writer(f, lineterminator="\n")
                w.writerow(head)
                if name == "feed_info.txt":
                    w.writerow([dict(info[0], feed_end_date=info[1]["feed_end_date"]).get(c, "") for c in head])
                    continue
                key, generic = SHARED.get(name), name == "transfers.txt"
                k1, k2 = (h.index(key) if key in h else None for h in (h1, h2))
                g1, g2 = ([h.index(c) for c in GENERIC if c in h] for h in (h1, h2))
                p1, p2 = ([h.index(c) for c in PAIR_COLS if c in h] for h in (h1, h2))
                tkey = lambda r, gs, ps: None if any(cell(r, i) for i in gs) else tuple(cell(r, i) for i in ps)
                seen, pad = set(), [""] * (len(head) - len(h1))
                for row in (r for r in rows1 if r):
                    if k1 is not None and k1 < len(row):
                        seen.add(row[k1])
                    elif generic and (tk := tkey(row, g1, p1)) is not None:
                        seen.add(tk)
                    w.writerow(row + pad if pad else row)
                take = [h2.index(c) if c in h2 else None for c in head]
                renames = [(i, clash[REFS[c]]) for i, c in enumerate(head) if c in REFS and clash[REFS[c]]]
                if take == list(range(len(h2))) and not renames and k2 is None and not generic:
                    w.writerows(rows2)
                    continue
                for row in (r for r in rows2 if r):
                    if (k2 is not None and k2 < len(row) and row[k2] in seen) or (
                        generic and tkey(row, g2, p2) in seen
                    ):
                        continue
                    row = [cell(row, i) for i in take]
                    for i, ids in renames:
                        if row[i] in ids:
                            row[i] = PREFIX + row[i]
                    w.writerow(row)


if __name__ == "__main__":
    if len(sys.argv) != 4:
        sys.exit(__doc__)
    merge(*sys.argv[1:])
