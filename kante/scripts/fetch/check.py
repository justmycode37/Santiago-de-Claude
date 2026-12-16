#!/usr/bin/env python3
"""Validators and download helpers for kante/scripts/fetch/{lib,de,at}.sh.

Each subcommand validates an untrusted download before it replaces the file on disk (exit 0 when valid, 1 with a
reason on stderr otherwise), or extracts a current download URL / nested archive payload.
"""
import csv, datetime, gzip, io, json, os, pathlib, re, struct, sys, tarfile, urllib.parse, zipfile

def fail(why):
    print("  " + why, file=sys.stderr)
    sys.exit(1)
zip_csv = lambda z, name, sep=",": csv.reader(io.TextIOWrapper(z.open(name), encoding="utf-8-sig", newline=""), delimiter=sep)
gtfs_names = lambda z: {n.rsplit("/", 1)[-1]: n for n in z.namelist() if n.count("/") <= 1}


def floats(*vals):
    try: return [float(v.replace(",", ".")) for v in vals]
    except ValueError: return None


def _gtfs_end(z, names):
    def col(name, key):
        if name not in names: return []
        r = zip_csv(z, names[name]); head = [c.strip() for c in next(r, [])]
        if key not in head: return []
        i = head.index(key)
        return [s for row in r if len(row) > i and len(s := row[i].strip()) == 8 and s.isdigit()]
    return max(col("feed_info.txt", "feed_end_date") or [""]) or max(col("calendar.txt", "end_date") + col("calendar_dates.txt", "date") or [""])


def cmd_gtfs(path, least="1", prefix=""):
    bad = lambda m: fail("not a feed the engine reads: " + m)
    with zipfile.ZipFile(path) as z:
        names = gtfs_names(z)
        for name, cols in (("agency.txt", ["agency_name"]), ("routes.txt", ["route_id", "route_type"]),
                           ("trips.txt", ["route_id", "service_id", "trip_id"]), ("stops.txt", ["stop_id", "stop_name", "stop_lat", "stop_lon"]),
                           ("stop_times.txt", ["trip_id", "arrival_time", "departure_time", "stop_id", "stop_sequence"])):
            if name not in names: bad("no " + name)
            head = [c.strip() for c in next(zip_csv(z, names[name]), [])]
            if missing := [c for c in cols if c not in head]: bad(f"{name} has no column {', '.join(missing)}")
        if "calendar.txt" not in names and "calendar_dates.txt" not in names: bad("neither calendar.txt nor calendar_dates.txt")
        r = zip_csv(z, names["stops.txt"]); i = [c.strip() for c in next(r)].index("stop_id"); stops = ours = 0
        for row in r:
            if len(row) > i and row[i]: stops += 1; ours += row[i].startswith(prefix)
        if stops < int(least): bad(f"{stops} stops, at least {least} expected")
        if 2 * ours < stops: bad(f"{ours} of {stops} stop ids begin with {prefix}")
        if not (end := _gtfs_end(z, names)): bad("no service days")
        if end < datetime.date.today().strftime("%Y%m%d"): bad("its last service day was " + end)


def cmd_gtfs_days(path, days):
    try:
        with zipfile.ZipFile(path) as z:
            sys.exit(0 if _gtfs_end(z, gtfs_names(z)) >= (datetime.date.today() + datetime.timedelta(days=int(days))).strftime("%Y%m%d") else 1)
    except Exception: sys.exit(1)


def _count_csv_zip(path, member, sep, need, cols, pred, goal):
    with zipfile.ZipFile(path) as z:
        r = zip_csv(z, member(z), sep); head = next(r)
        if not need <= set(head): sys.exit(1)
        idx, ok = [head.index(c) for c in cols], 0
        for row in r:
            if len(row) == len(head) and pred([row[i] for i in idx]):
                if (ok := ok + 1) >= goal: return
    sys.exit(1)


def cmd_zhv(path):
    pick = lambda z: ns[0] if len(ns := [n for n in z.namelist() if n.lower().endswith(".csv")]) == 1 else sys.exit(1)
    _count_csv_zip(path, pick, ";", {"Type", "DHID", "Parent", "Name", "Latitude", "Longitude"}, ("Type", "DHID", "Latitude", "Longitude"),
                   lambda v: v[0] == "Q" and v[1].startswith("de:") and bool(xy := floats(v[2], v[3])) and 47 <= xy[0] <= 56 and 5 <= xy[1] <= 16, 300000)


def cmd_at_register(path):
    pick = lambda z: ns["ADRESSE.CSV"] if {"ADRESSE.CSV", "STRASSE.CSV", "GEMEINDE.CSV", "ORTSCHAFT.CSV"} <= set(ns := {n.upper(): n for n in z.namelist()}) else sys.exit(1)
    _count_csv_zip(path, pick, ";", {"GKZ", "OKZ", "SKZ", "PLZ", "HNR_ADR_ZUSAMMEN", "GNRADRESSE", "RW", "HW", "EPSG"}, ("HNR_ADR_ZUSAMMEN", "RW", "HW", "EPSG"),
                   lambda v: bool(v[0]) and v[3] in ("31254", "31255", "31256") and bool(floats(v[1], v[2])), 2000000)


def cmd_openstation(path):
    n, head = 0, b""
    try:
        with gzip.open(path) as f:
            for line in f:
                if len(head) < 2048: head += line
                if (n := n + line.count(b"<Key>EVA</Key>")) > 3000 and b"netex" in head: return
    except Exception: pass
    sys.exit(1)


def cmd_mvo_stops(path):
    try:
        with zipfile.ZipFile(path) as z:
            for m, cols in (("haltestellen.csv", "hst_globid hst_name hst_x hst_y hst_gem_name"), ("steige.csv", "stg_globid stg_name stg_x stg_y")):
                if not set(cols.split()) <= set(next(zip_csv(z, m))): sys.exit(1)
    except Exception: sys.exit(1)


def cmd_traewelling(path):
    with open(path, encoding="utf-8-sig", newline="") as f: rows = list(csv.DictReader(f))
    need = ["delfiAgencyID", "lineName", "backgroundColor", "textColor"]
    if not rows or any(c not in rows[0] for c in need): fail("not the list of line colours: no columns " + ", ".join(need))
    if (n := sum(1 for r in rows if r["delfiAgencyID"] and r["backgroundColor"].startswith("#"))) < 1000: fail(f"only {n} lines with an agency id and a colour")


def cmd_oebb_infra(path):
    with zipfile.ZipFile(path) as z:
        names = [n for n in z.namelist() if "SERVICEFRAME" in n.rsplit("/", 1)[-1] and n.lower().endswith(".xml")]
        if len(names) != 1: fail("no service frame (…SERVICEFRAME….xml)")
        doc = z.read(names[0])
    if doc.count(b"<ScheduledStopPoint ") < 1000 or doc.count(b"<SiteConnection ") < 1000: fail("fewer than 1000 platform edges or connections")


def cmd_wienerlinien(path):
    with zipfile.ZipFile(path) as z:
        if not {"agency.txt", "routes.txt"} <= set(z.namelist()): fail("no agency.txt and routes.txt")
        rows = list(csv.DictReader(io.TextIOWrapper(z.open("routes.txt"), encoding="utf-8-sig", newline="")))
    if not rows or "route_short_name" not in rows[0] or "route_color" not in rows[0]: fail("routes.txt has no route_short_name or route_color")
    if (n := sum(1 for r in rows if r["route_color"].strip())) < 100: fail(f"only {n} coloured lines")


def cmd_de_register(path):
    addr_re = re.compile(rb"<(?:fme:adressen|(?:ad:)?Address)[\s>]")
    with zipfile.ZipFile(path) as z:
        def gml():
            n = 0
            for name in (m for m in z.namelist() if m.lower().endswith((".gml", ".xml"))):
                if not addr_re.search(head := z.open(name).read(1 << 16)): continue
                if not re.search(rb"EPSG(::|/0/|:)2583[23]", head, re.I): return False
                for line in z.open(name):
                    if (n := n + len(addr_re.findall(line))) >= 50000: return True
            return False

        def shape():
            inner = [n for n in z.namelist() if n.lower().endswith(".zip")]
            zz = zipfile.ZipFile(io.BytesIO(z.read(inner[0]))) if inner and not any(n.lower().endswith(".shp") for n in z.namelist()) else z
            ns = {n.lower().rsplit(".", 1)[-1]: n for n in zz.namelist()}
            if not {"shp", "dbf", "prj"} <= set(ns): return False
            prj = zz.read(ns["prj"]).decode("latin-1")
            return "UTM" in prj and bool(re.search(r"3[23]N", prj)) and struct.unpack("<I", zz.open(ns["dbf"]).read(8)[4:8])[0] >= 50000

        def text():
            if not (ns := [i for i in z.infolist() if i.filename.lower().endswith((".txt", ".csv"))]): return False
            f = io.TextIOWrapper(z.open(max(ns, key=lambda i: i.file_size)), encoding="utf-8", errors="replace", newline="")
            sep, ok = (";" if f.readline().count(";") >= 10 else ","), 0
            for r in csv.reader(f, delimiter=sep):
                if len(r) >= 20 and r[3].strip().isdigit() and 1 <= int(r[3]) <= 16 and r[15].strip() and (r[17].strip() or r[18].strip()[:2]) in ("32", "33") and floats(r[18].strip(), r[19]):
                    if (ok := ok + 1) >= 50000: return True
            return False

        sys.exit(0 if gml() or shape() or text() else 1)


def cmd_calendar(archive, out, *countries):
    with tarfile.open(archive) as t:
        commit = t.pax_headers.get("comment", "")  # git archive commit in PAX header
        for m in t.getmembers():
            parts = m.name.split("/")
            if m.isfile() and len(parts) >= 4 and parts[1] == "src" and parts[2] in countries and not any(p in ("", ".", "..") for p in parts[2:]) and parts[-1].endswith(".csv"):
                p = pathlib.Path(out, *parts[2:]); p.parent.mkdir(parents=True, exist_ok=True); p.write_bytes(t.extractfile(m).read())
    for cc in countries:
        p = os.path.join(out, cc, "holidays", "holidays.public.csv")
        if not os.path.exists(p): sys.exit(f"no public holidays of {cc}")
        cmd_csv_cols(p, "utf-8-sig", "50", "StartDate", "Type", "Name")
    pathlib.Path(out, "SOURCE").write_text(f"openpotato/openholidaysapi.data@{commit}\n" if commit else "openpotato/openholidaysapi.data\n")


def cmd_csv_cols(path, encoding, least, *cols):
    with open(path, encoding=encoding, newline="") as f: rows = list(csv.reader(f, delimiter=";"))
    if not rows or not set(cols) <= set(rows[0]) or len(rows) < int(least): sys.exit(f"{path}: not the columns the engine reads, or too few rows")


def cmd_url(kind):
    if kind == "hh":
        u = sorted(x for p in json.load(sys.stdin)["result"]["results"] for r in p.get("resources", [])
                   if re.fullmatch(r"https://(www\.)?daten-hamburg\.de/opendata/ALKIS_Adressen/ALKIS_Adressen_HH_\d{4}-\d\d-\d\d\.zip", x := r.get("url", "")))
        print(u[-1]) if u else sys.exit(1)
    elif kind == "he":
        u = [x["downloadLink"]["uri"] for x in json.load(sys.stdin)["searchresult"]["downloads"] if x.get("downloadLink", {}).get("uri", "").endswith(".zip")]
        print("https://gds.hessen.de/" + urllib.parse.quote(u[0].lstrip("/"), safe="/-_.~")) if u else sys.exit(1)
    elif kind == "oebb_infra":
        u = sorted((m[1], m[0]) for m in re.finditer(r"/dam/jcr:[0-9a-f-]+/NETEX_(\d{4})_\d{4}\.zip", sys.stdin.read()))
        print("https://data.oebb.at" + u[-1][1]) if u else sys.exit(1)
    elif kind == "sh_set":
        rows = [f.get("properties") or {} for f in (json.load(sys.stdin).get("result") or {}).get("features") or []]
        b = max((r for r in rows if re.fullmatch(r"\d{6}_HK_\w+", str(r.get("bestand", "")))), key=lambda r: (str(r["bestand"]), int(r["ogc_fid"])), default=None)
        print(b["bestand"], b["ogc_fid"]) if b else sys.exit(1)
    elif kind == "sh_job":
        j = str(json.load(sys.stdin).get("id", ""))
        print(j) if re.fullmatch(r"[\w-]+", j) else sys.exit(1)
    elif kind == "sh_status": print(json.load(sys.stdin).get("status", ""))
    else: sys.exit(f"unknown url kind: {kind}")


def cmd_inner_zip(src, dest):
    with zipfile.ZipFile(src) as z:
        inner = [i for i in z.infolist() if i.filename.lower().endswith(".zip")]
        pathlib.Path(dest).write_bytes(z.read(max(inner, key=lambda i: i.file_size))) if inner else sys.exit(1)


def cmd_zip_ok(path):
    try:
        with zipfile.ZipFile(path) as z: sys.exit(0 if z.testzip() is None else 1)
    except Exception: sys.exit(1)


CMDS = {k[4:]: v for k, v in globals().items() if k.startswith("cmd_")}
if __name__ == "__main__":
    CMDS[sys.argv[1]](*sys.argv[2:])
