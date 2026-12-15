#!/usr/bin/env python3
"""Validators and extractors for kante/scripts/fetch/ (data only, never executed)."""
import csv, datetime, gzip, io, os, re, struct, sys, tarfile, zipfile


def _csv(fp, delim=","):
    return csv.reader(io.TextIOWrapper(fp, encoding="utf-8-sig", newline=""), delimiter=delim)


def _no(msg):
    print("  not a feed the engine reads: " + msg, file=sys.stderr)
    sys.exit(1)


def cmd_gtfs(path, least="1", prefix="", days="0"):
    least, days = int(least), int(days)
    z = zipfile.ZipFile(path)
    names = {n.rsplit("/", 1)[-1]: n for n in z.namelist() if n.count("/") <= 1}
    def col(n, c):
        if n not in names: return []
        r = _csv(z.open(names[n])); h = [x.strip() for x in next(r, [])]
        if c not in h: return []
        i = h.index(c)
        return [row[i].strip() for row in r if len(row) > i and len(row[i].strip()) == 8 and row[i].strip().isdigit()]
    if least > 0:
        need = {"agency.txt": ["agency_name"], "routes.txt": ["route_id", "route_type"], "trips.txt": ["route_id", "service_id", "trip_id"],
                "stops.txt": ["stop_id", "stop_name", "stop_lat", "stop_lon"], "stop_times.txt": ["trip_id", "arrival_time", "departure_time", "stop_id", "stop_sequence"]}
        for n, cols in need.items():
            if n not in names: _no("no " + n)
            h = [c.strip() for c in next(_csv(z.open(names[n])), [])]
            if miss := [c for c in cols if c not in h]: _no(n + " has no column " + ", ".join(miss))
        if "calendar.txt" not in names and "calendar_dates.txt" not in names: _no("neither calendar.txt nor calendar_dates.txt")
        r = _csv(z.open(names["stops.txt"])); i = [c.strip() for c in next(r)].index("stop_id"); stops = ours = 0
        for row in r:
            if len(row) > i and row[i]: stops += 1; ours += row[i].startswith(prefix)
        if stops < least: _no(f"{stops} stops, at least {least} expected")
        if 2 * ours < stops: _no(f"{ours} of {stops} stop ids begin with {prefix}")
    end = max(col("feed_info.txt", "feed_end_date") or [""]) or max(col("calendar.txt", "end_date") + col("calendar_dates.txt", "date") or [""])
    if not end: _no("no service days")
    if end < (datetime.date.today() + datetime.timedelta(days=days)).strftime("%Y%m%d"): _no("its last service day was " + end)


def cmd_zhv(path):
    z = zipfile.ZipFile(path); names = [n for n in z.namelist() if n.lower().endswith(".csv")]
    if len(names) != 1: sys.exit(1)
    r = _csv(z.open(names[0]), ";"); h = next(r)
    if not {"Type", "DHID", "Parent", "Name", "Latitude", "Longitude"} <= set(h): sys.exit(1)
    t, d, la, lo = (h.index(c) for c in ("Type", "DHID", "Latitude", "Longitude")); q = 0
    for row in r:
        if len(row) != len(h) or row[t] != "Q" or not row[d].startswith("de:"): continue
        try: lat, lon = float(row[la].replace(",", ".")), float(row[lo].replace(",", "."))
        except ValueError: continue
        if 47 <= lat <= 56 and 5 <= lon <= 16:
            q += 1
            if q >= 300000: return
    sys.exit(1)


def cmd_openstation(path):
    n, head = 0, b""
    with gzip.open(path) as f:
        for line in f:
            if len(head) < 2048: head += line
            n += line.count(b"<Key>EVA</Key>")
            if n > 3000 and b"netex" in head: return
    sys.exit(1)


def cmd_mvo_stops(path):
    z = zipfile.ZipFile(path)
    for m, cols in (("haltestellen.csv", "hst_globid hst_name hst_x hst_y hst_gem_name"), ("steige.csv", "stg_globid stg_name stg_x stg_y")):
        if not set(cols.split()) <= set(next(_csv(z.open(m)))): sys.exit(1)


def cmd_at_reg(path):
    z = zipfile.ZipFile(path); names = {n.upper(): n for n in z.namelist()}
    if not {"ADRESSE.CSV", "STRASSE.CSV", "GEMEINDE.CSV", "ORTSCHAFT.CSV"} <= set(names): sys.exit(1)
    r = _csv(z.open(names["ADRESSE.CSV"]), ";"); h = next(r)
    if not {"GKZ", "OKZ", "SKZ", "PLZ", "HNR_ADR_ZUSAMMEN", "GNRADRESSE", "RW", "HW", "EPSG"} <= set(h): sys.exit(1)
    nb, rw, hw, ep = (h.index(c) for c in ("HNR_ADR_ZUSAMMEN", "RW", "HW", "EPSG")); ok = 0
    for row in r:
        if len(row) != len(h) or not row[nb] or row[ep] not in ("31254", "31255", "31256"): continue
        try: float(row[rw]); float(row[hw])
        except ValueError: continue
        ok += 1
        if ok >= 2000000: return
    sys.exit(1)


def cmd_de_reg(path):
    z = zipfile.ZipFile(path)
    addr = re.compile(rb"<(?:fme:adressen|(?:ad:)?Address)[\s>]")
    n = 0
    for name in [m for m in z.namelist() if m.lower().endswith((".gml", ".xml"))]:
        head = z.open(name).read(1 << 16)
        if not addr.search(head): continue
        if not re.search(rb"EPSG(::|/0/|:)2583[23]", head, re.I): break
        for line in z.open(name):
            n += len(addr.findall(line))
            if n >= 50000: return
    zs = z
    inner = [m for m in z.namelist() if m.lower().endswith(".zip")]
    if inner and not any(m.lower().endswith(".shp") for m in z.namelist()): zs = zipfile.ZipFile(io.BytesIO(z.read(inner[0])))
    ns = {m.lower().rsplit(".", 1)[-1]: m for m in zs.namelist()}
    if {"shp", "dbf", "prj"} <= set(ns):
        prj = zs.read(ns["prj"]).decode("latin-1")
        if "UTM" in prj and re.search(r"3[23]N", prj) and struct.unpack("<I", zs.open(ns["dbf"]).read(8)[4:8])[0] >= 50000: return
    txts = [i for i in z.infolist() if i.filename.lower().endswith((".txt", ".csv"))]
    if txts:
        f = io.TextIOWrapper(z.open(max(txts, key=lambda i: i.file_size)), encoding="utf-8", errors="replace", newline="")
        sep = ";" if f.readline().count(";") >= 10 else ","; ok = 0
        for r in csv.reader(f, delimiter=sep):
            if len(r) < 20 or not r[3].strip().isdigit() or not 1 <= int(r[3]) <= 16 or not r[15].strip(): continue
            e = r[18].strip().replace(",", ".")
            if (r[17].strip() or e[:2]) not in ("32", "33"): continue
            try: float(e); float(r[19].replace(",", "."))
            except ValueError: continue
            ok += 1
            if ok >= 50000: return
    sys.exit(1)


def cmd_traewelling(path):
    with open(path, encoding="utf-8-sig", newline="") as f:
        rows = list(csv.DictReader(f))
    if not rows or not {"delfiAgencyID", "lineName", "backgroundColor", "textColor"} <= set(rows[0]): sys.exit(1)
    if sum(1 for r in rows if r["delfiAgencyID"] and r["backgroundColor"].startswith("#")) < 1000: sys.exit(1)


def cmd_wienerlinien(path):
    z = zipfile.ZipFile(path)
    if not {"agency.txt", "routes.txt"} <= set(z.namelist()): sys.exit(1)
    rows = list(csv.DictReader(io.TextIOWrapper(z.open("routes.txt"), encoding="utf-8-sig", newline="")))
    if not rows or not {"route_short_name", "route_color"} <= set(rows[0]) or sum(1 for r in rows if r["route_color"].strip()) < 100: sys.exit(1)


def cmd_mvv(path, enc, least, *cols):
    with open(path, encoding=enc, newline="") as f:
        rows = list(csv.reader(f, delimiter=";"))
    if not rows or not set(cols) <= set(rows[0]) or len(rows) < int(least): sys.exit(1)


def cmd_calendar(archive, out, *ccs):
    with tarfile.open(archive) as t:
        commit = t.pax_headers.get("comment", "")
        for m in t.getmembers():
            p = m.name.split("/")
            if not m.isfile() or len(p) < 4 or p[1] != "src" or p[2] not in ccs: continue
            rel = p[2:]
            if any(x in ("", ".", "..") for x in rel) or not rel[-1].endswith(".csv"): continue
            fp = os.path.join(out, *rel); os.makedirs(os.path.dirname(fp), exist_ok=True)
            with open(fp, "wb") as f: f.write(t.extractfile(m).read())
    for cc in ccs:
        p = os.path.join(out, cc, "holidays", "holidays.public.csv")
        if not os.path.exists(p): sys.exit(f"no public holidays of {cc}")
        with open(p, encoding="utf-8-sig", newline="") as f: rows = list(csv.reader(f, delimiter=";"))
        if not rows or not {"StartDate", "Type", "Name"} <= set(rows[0]) or len(rows) < 50: sys.exit(f"{p}: bad columns")
    with open(os.path.join(out, "SOURCE"), "w") as f:
        f.write(f"openpotato/openholidaysapi.data@{commit}\n" if commit else "openpotato/openholidaysapi.data\n")


CMDS = {"gtfs": cmd_gtfs, "zhv": cmd_zhv, "openstation": cmd_openstation, "mvo-stops": cmd_mvo_stops,
        "at-reg": cmd_at_reg, "de-reg": cmd_de_reg, "traewelling": cmd_traewelling, "wienerlinien": cmd_wienerlinien,
        "mvv": cmd_mvv, "calendar": cmd_calendar}
if __name__ == "__main__":
    CMDS[sys.argv[1]](*sys.argv[2:])
