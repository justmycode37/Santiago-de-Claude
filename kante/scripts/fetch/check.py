#!/usr/bin/env python3
"""Validators and extractors for kante/scripts/fetch/ (data only, never executed)."""
import csv
import datetime
import gzip
import io
import os
import re
import struct
import sys
import tarfile
import zipfile


def _csv(fp, delim=","):
    return csv.reader(io.TextIOWrapper(fp, encoding="utf-8-sig", newline=""), delimiter=delim)


def _no(msg):
    print("  not a feed the engine reads: " + msg, file=sys.stderr)
    sys.exit(1)


def cmd_gtfs(path, least="1", prefix="", days="0"):
    least = int(least)
    days = int(days)
    z = zipfile.ZipFile(path)
    names = {n.rsplit("/", 1)[-1]: n for n in z.namelist() if n.count("/") <= 1}

    def col(name, col_name):
        if name not in names:
            return []
        r = _csv(z.open(names[name]))
        head = [x.strip() for x in next(r, [])]
        if col_name not in head:
            return []
        i = head.index(col_name)
        return [row[i].strip() for row in r if len(row) > i and len(row[i].strip()) == 8 and row[i].strip().isdigit()]

    if least > 0:
        need = {
            "agency.txt": ["agency_name"],
            "routes.txt": ["route_id", "route_type"],
            "trips.txt": ["route_id", "service_id", "trip_id"],
            "stops.txt": ["stop_id", "stop_name", "stop_lat", "stop_lon"],
            "stop_times.txt": ["trip_id", "arrival_time", "departure_time", "stop_id", "stop_sequence"],
        }
        for name, cols in need.items():
            if name not in names:
                _no("no " + name)
            head = [c.strip() for c in next(_csv(z.open(names[name])), [])]
            missing = [c for c in cols if c not in head]
            if missing:
                _no(name + " has no column " + ", ".join(missing))
        if "calendar.txt" not in names and "calendar_dates.txt" not in names:
            _no("neither calendar.txt nor calendar_dates.txt")
        r = _csv(z.open(names["stops.txt"]))
        i = [c.strip() for c in next(r)].index("stop_id")
        stops = 0
        ours = 0
        for row in r:
            if len(row) > i and row[i]:
                stops += 1
                ours += row[i].startswith(prefix)
        if stops < least:
            _no("%d stops, at least %d expected" % (stops, least))
        if 2 * ours < stops:
            _no("%d of %d stop ids begin with %s" % (ours, stops, prefix))

    end = max(col("feed_info.txt", "feed_end_date") or [""])
    if not end:
        end = max(col("calendar.txt", "end_date") + col("calendar_dates.txt", "date") or [""])
    if not end:
        _no("no service days")
    until = (datetime.date.today() + datetime.timedelta(days=days)).strftime("%Y%m%d")
    if end < until:
        _no("its last service day was " + end)


def cmd_zhv(path):
    z = zipfile.ZipFile(path)
    names = [n for n in z.namelist() if n.lower().endswith(".csv")]
    if len(names) != 1:
        sys.exit(1)
    r = _csv(z.open(names[0]), ";")
    head = next(r)
    if not {"Type", "DHID", "Parent", "Name", "Latitude", "Longitude"} <= set(head):
        sys.exit(1)
    t, d, la, lo = (head.index(c) for c in ("Type", "DHID", "Latitude", "Longitude"))
    quays = 0
    for row in r:
        if len(row) != len(head) or row[t] != "Q" or not row[d].startswith("de:"):
            continue
        try:
            lat = float(row[la].replace(",", "."))
            lon = float(row[lo].replace(",", "."))
        except ValueError:
            continue
        if 47 <= lat <= 56 and 5 <= lon <= 16:
            quays += 1
            if quays >= 300000:
                return
    sys.exit(1)


def cmd_openstation(path):
    n = 0
    head = b""
    with gzip.open(path) as f:
        for line in f:
            if len(head) < 2048:
                head += line
            n += line.count(b"<Key>EVA</Key>")
            if n > 3000 and b"netex" in head:
                return
    sys.exit(1)


def cmd_mvo_stops(path):
    z = zipfile.ZipFile(path)
    for member, cols in (
        ("haltestellen.csv", "hst_globid hst_name hst_x hst_y hst_gem_name"),
        ("steige.csv", "stg_globid stg_name stg_x stg_y"),
    ):
        with z.open(member) as f:
            head = next(_csv(f))
        if not set(cols.split()) <= set(head):
            sys.exit(1)


def cmd_at_reg(path):
    z = zipfile.ZipFile(path)
    names = {n.upper(): n for n in z.namelist()}
    if not {"ADRESSE.CSV", "STRASSE.CSV", "GEMEINDE.CSV", "ORTSCHAFT.CSV"} <= set(names):
        sys.exit(1)
    r = _csv(z.open(names["ADRESSE.CSV"]), ";")
    head = next(r)
    need = {"GKZ", "OKZ", "SKZ", "PLZ", "HNR_ADR_ZUSAMMEN", "GNRADRESSE", "RW", "HW", "EPSG"}
    if not need <= set(head):
        sys.exit(1)
    nb, rw, hw, ep = (head.index(c) for c in ("HNR_ADR_ZUSAMMEN", "RW", "HW", "EPSG"))
    ok = 0
    for row in r:
        if len(row) != len(head) or not row[nb] or row[ep] not in ("31254", "31255", "31256"):
            continue
        try:
            float(row[rw])
            float(row[hw])
        except ValueError:
            continue
        ok += 1
        if ok >= 2000000:
            return
    sys.exit(1)


def cmd_de_reg(path):
    z = zipfile.ZipFile(path)
    addr = re.compile(rb"<(?:fme:adressen|(?:ad:)?Address)[\s>]")
    n = 0
    for name in [m for m in z.namelist() if m.lower().endswith((".gml", ".xml"))]:
        head = z.open(name).read(1 << 16)
        if not addr.search(head):
            continue
        if not re.search(rb"EPSG(::|/0/|:)2583[23]", head, re.I):
            break
        for line in z.open(name):
            n += len(addr.findall(line))
            if n >= 50000:
                return

    zs = z
    inner = [m for m in z.namelist() if m.lower().endswith(".zip")]
    if inner and not any(m.lower().endswith(".shp") for m in z.namelist()):
        zs = zipfile.ZipFile(io.BytesIO(z.read(inner[0])))
    ns = {m.lower().rsplit(".", 1)[-1]: m for m in zs.namelist()}
    if {"shp", "dbf", "prj"} <= set(ns):
        prj = zs.read(ns["prj"]).decode("latin-1")
        if "UTM" in prj and re.search(r"3[23]N", prj) and struct.unpack("<I", zs.open(ns["dbf"]).read(8)[4:8])[0] >= 50000:
            return

    txts = [i for i in z.infolist() if i.filename.lower().endswith((".txt", ".csv"))]
    if txts:
        f = io.TextIOWrapper(z.open(max(txts, key=lambda i: i.file_size)), encoding="utf-8", errors="replace", newline="")
        first = f.readline()
        sep = ";" if first.count(";") >= 10 else ","
        ok = 0
        for r in csv.reader(f, delimiter=sep):
            if len(r) < 20 or not r[3].strip().isdigit() or not 1 <= int(r[3]) <= 16 or not r[15].strip():
                continue
            e = r[18].strip().replace(",", ".")
            zone = r[17].strip() or e[:2]
            if zone not in ("32", "33"):
                continue
            try:
                float(e)
                float(r[19].replace(",", "."))
            except ValueError:
                continue
            ok += 1
            if ok >= 50000:
                return
    sys.exit(1)


def cmd_traewelling(path):
    with open(path, encoding="utf-8-sig", newline="") as f:
        rows = list(csv.DictReader(f))
    need = ["delfiAgencyID", "lineName", "backgroundColor", "textColor"]
    if not rows or any(c not in rows[0] for c in need):
        print("  not the list of line colours: no columns " + ", ".join(need), file=sys.stderr)
        sys.exit(1)
    n = sum(1 for r in rows if r["delfiAgencyID"] and r["backgroundColor"].startswith("#"))
    if n < 1000:
        print("  only %d lines with an agency id and a colour" % n, file=sys.stderr)
        sys.exit(1)


def cmd_wienerlinien(path):
    z = zipfile.ZipFile(path)
    if not {"agency.txt", "routes.txt"} <= set(z.namelist()):
        print("  no agency.txt and routes.txt", file=sys.stderr)
        sys.exit(1)
    rows = list(csv.DictReader(io.TextIOWrapper(z.open("routes.txt"), encoding="utf-8-sig", newline="")))
    if not rows or "route_short_name" not in rows[0] or "route_color" not in rows[0]:
        print("  routes.txt has no route_short_name or route_color", file=sys.stderr)
        sys.exit(1)
    n = sum(1 for r in rows if r["route_color"].strip())
    if n < 100:
        print("  only %d coloured lines" % n, file=sys.stderr)
        sys.exit(1)


def cmd_mvv(path, enc, least, *cols):
    with open(path, encoding=enc, newline="") as f:
        rows = list(csv.reader(f, delimiter=";"))
    if not rows or not set(cols) <= set(rows[0]) or len(rows) < int(least):
        sys.exit(f"{path}: not the columns the engine reads, or too few rows")


def cmd_calendar(archive, out, *ccs):
    with tarfile.open(archive) as t:
        commit = t.pax_headers.get("comment", "")
        for m in t.getmembers():
            parts = m.name.split("/")
            if not m.isfile() or len(parts) < 4 or parts[1] != "src" or parts[2] not in ccs:
                continue
            rel = parts[2:]
            if any(x in ("", ".", "..") for x in rel) or not rel[-1].endswith(".csv"):
                continue
            fp = os.path.join(out, *rel)
            os.makedirs(os.path.dirname(fp), exist_ok=True)
            with open(fp, "wb") as f:
                f.write(t.extractfile(m).read())
    need = {"StartDate", "Type", "Name"}
    for cc in ccs:
        p = os.path.join(out, cc, "holidays", "holidays.public.csv")
        if not os.path.exists(p):
            sys.exit(f"no public holidays of {cc}")
        with open(p, encoding="utf-8-sig", newline="") as f:
            rows = list(csv.reader(f, delimiter=";"))
        if not rows or not need <= set(rows[0]) or len(rows) < 50:
            sys.exit(f"{p}: not the columns the engine reads")
    with open(os.path.join(out, "SOURCE"), "w", encoding="utf-8") as f:
        f.write(f"openpotato/openholidaysapi.data@{commit}\n" if commit else "openpotato/openholidaysapi.data\n")


CMDS = {
    "gtfs": cmd_gtfs,
    "zhv": cmd_zhv,
    "openstation": cmd_openstation,
    "mvo-stops": cmd_mvo_stops,
    "at-reg": cmd_at_reg,
    "de-reg": cmd_de_reg,
    "traewelling": cmd_traewelling,
    "wienerlinien": cmd_wienerlinien,
    "mvv": cmd_mvv,
    "calendar": cmd_calendar,
}
if __name__ == "__main__":
    CMDS[sys.argv[1]](*sys.argv[2:])
