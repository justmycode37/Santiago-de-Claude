#!/usr/bin/env python3
"""Validators and download helpers for kante/scripts/fetch/{lib,de,at}.sh.

Each subcommand validates an untrusted download before it replaces the file on disk (exit 0 when valid, 1 with a
reason on stderr otherwise), or extracts a current download URL / nested archive payload.
"""
import csv, datetime, gzip, io, json, os, re, struct, sys, tarfile, urllib.parse, zipfile


def fail(why):
    print("  " + why, file=sys.stderr)
    sys.exit(1)


def zip_csv(z, name, sep=","):
    return csv.reader(io.TextIOWrapper(z.open(name), encoding="utf-8-sig", newline=""), delimiter=sep)


def _gtfs_end(z, names):
    def col(name, key):
        if name not in names:
            return []
        r = zip_csv(z, names[name])
        head = [c.strip() for c in next(r, [])]
        if key not in head:
            return []
        i = head.index(key)
        return [s for row in r if len(row) > i and len(s := row[i].strip()) == 8 and s.isdigit()]

    return max(col("feed_info.txt", "feed_end_date") or [""]) or max(
        col("calendar.txt", "end_date") + col("calendar_dates.txt", "date") or [""]
    )


def cmd_gtfs(path, least="1", prefix=""):
    z = zipfile.ZipFile(path)
    names = {n.rsplit("/", 1)[-1]: n for n in z.namelist() if n.count("/") <= 1}
    need = {
        "agency.txt": ["agency_name"], "routes.txt": ["route_id", "route_type"],
        "trips.txt": ["route_id", "service_id", "trip_id"],
        "stops.txt": ["stop_id", "stop_name", "stop_lat", "stop_lon"],
        "stop_times.txt": ["trip_id", "arrival_time", "departure_time", "stop_id", "stop_sequence"],
    }
    for name, cols in need.items():
        if name not in names:
            fail("not a feed the engine reads: no " + name)
        head = [c.strip() for c in next(zip_csv(z, names[name]), [])]
        missing = [c for c in cols if c not in head]
        if missing:
            fail(f"not a feed the engine reads: {name} has no column {', '.join(missing)}")
    if "calendar.txt" not in names and "calendar_dates.txt" not in names:
        fail("not a feed the engine reads: neither calendar.txt nor calendar_dates.txt")
    r = zip_csv(z, names["stops.txt"])
    i = [c.strip() for c in next(r)].index("stop_id")
    stops = ours = 0
    for row in r:
        if len(row) > i and row[i]:
            stops += 1
            ours += row[i].startswith(prefix)
    if stops < int(least):
        fail(f"not a feed the engine reads: {stops} stops, at least {least} expected")
    if 2 * ours < stops:
        fail(f"not a feed the engine reads: {ours} of {stops} stop ids begin with {prefix}")
    end = _gtfs_end(z, names)
    if not end:
        fail("not a feed the engine reads: no service days")
    if end < datetime.date.today().strftime("%Y%m%d"):
        fail("not a feed the engine reads: its last service day was " + end)


def cmd_gtfs_days(path, days):
    try:
        z = zipfile.ZipFile(path)
        names = {n.rsplit("/", 1)[-1]: n for n in z.namelist() if n.count("/") <= 1}
        until = (datetime.date.today() + datetime.timedelta(days=int(days))).strftime("%Y%m%d")
        sys.exit(0 if _gtfs_end(z, names) >= until else 1)
    except Exception:
        sys.exit(1)


def cmd_zhv(path):
    z = zipfile.ZipFile(path)
    names = [n for n in z.namelist() if n.lower().endswith(".csv")]
    if len(names) != 1:
        sys.exit(1)
    r = zip_csv(z, names[0], ";")
    head = next(r)
    if not {"Type", "DHID", "Parent", "Name", "Latitude", "Longitude"} <= set(head):
        sys.exit(1)
    t, d, la, lo = (head.index(c) for c in ("Type", "DHID", "Latitude", "Longitude"))
    quays = 0
    for row in r:
        if len(row) != len(head) or row[t] != "Q" or not row[d].startswith("de:"):
            continue
        try:
            lat, lon = float(row[la].replace(",", ".")), float(row[lo].replace(",", "."))
        except ValueError:
            continue
        if 47 <= lat <= 56 and 5 <= lon <= 16:
            quays += 1
            if quays >= 300000:
                return
    sys.exit(1)


def cmd_openstation(path):
    n, head = 0, b""
    try:
        with gzip.open(path) as f:
            for line in f:
                if len(head) < 2048:
                    head += line
                n += line.count(b"<Key>EVA</Key>")
                if n > 3000 and b"netex" in head:
                    return
    except Exception:
        pass
    sys.exit(1)


def cmd_mvo_stops(path):
    try:
        z = zipfile.ZipFile(path)
        for member, cols in (
            ("haltestellen.csv", "hst_globid hst_name hst_x hst_y hst_gem_name"),
            ("steige.csv", "stg_globid stg_name stg_x stg_y"),
        ):
            if not set(cols.split()) <= set(next(zip_csv(z, member))):
                sys.exit(1)
    except Exception:
        sys.exit(1)


def cmd_traewelling(path):
    with open(path, encoding="utf-8-sig", newline="") as f:
        rows = list(csv.DictReader(f))
    need = ["delfiAgencyID", "lineName", "backgroundColor", "textColor"]
    if not rows or any(c not in rows[0] for c in need):
        fail("not the list of line colours: no columns " + ", ".join(need))
    n = sum(1 for r in rows if r["delfiAgencyID"] and r["backgroundColor"].startswith("#"))
    if n < 1000:
        fail(f"only {n} lines with an agency id and a colour")


def cmd_oebb_infra(path):
    z = zipfile.ZipFile(path)
    names = [n for n in z.namelist() if "SERVICEFRAME" in n.rsplit("/", 1)[-1] and n.lower().endswith(".xml")]
    if len(names) != 1:
        fail("no service frame (…SERVICEFRAME….xml)")
    doc = z.read(names[0])
    if doc.count(b"<ScheduledStopPoint ") < 1000 or doc.count(b"<SiteConnection ") < 1000:
        fail("fewer than 1000 platform edges or connections")


def cmd_wienerlinien(path):
    z = zipfile.ZipFile(path)
    if not {"agency.txt", "routes.txt"} <= set(z.namelist()):
        fail("no agency.txt and routes.txt")
    rows = list(csv.DictReader(io.TextIOWrapper(z.open("routes.txt"), encoding="utf-8-sig", newline="")))
    if not rows or "route_short_name" not in rows[0] or "route_color" not in rows[0]:
        fail("routes.txt has no route_short_name or route_color")
    if (n := sum(1 for r in rows if r["route_color"].strip())) < 100:
        fail(f"only {n} coloured lines")


def cmd_at_register(path):
    z = zipfile.ZipFile(path)
    names = {n.upper(): n for n in z.namelist()}
    if not {"ADRESSE.CSV", "STRASSE.CSV", "GEMEINDE.CSV", "ORTSCHAFT.CSV"} <= set(names):
        sys.exit(1)
    r = zip_csv(z, names["ADRESSE.CSV"], ";")
    head = next(r)
    if not {"GKZ", "OKZ", "SKZ", "PLZ", "HNR_ADR_ZUSAMMEN", "GNRADRESSE", "RW", "HW", "EPSG"} <= set(head):
        sys.exit(1)
    nb, rw, hw, ep = (head.index(c) for c in ("HNR_ADR_ZUSAMMEN", "RW", "HW", "EPSG"))
    ok = 0
    for row in r:
        if len(row) != len(head) or not row[nb] or row[ep] not in ("31254", "31255", "31256"):
            continue
        try:
            float(row[rw]); float(row[hw])
        except ValueError:
            continue
        ok += 1
        if ok >= 2000000:
            return
    sys.exit(1)


def cmd_de_register(path):
    z, addr_re = zipfile.ZipFile(path), re.compile(rb"<(?:fme:adressen|(?:ad:)?Address)[\s>]")

    def gml():
        n = 0
        for name in (m for m in z.namelist() if m.lower().endswith((".gml", ".xml"))):
            head = z.open(name).read(1 << 16)
            if not addr_re.search(head):
                continue
            if not re.search(rb"EPSG(::|/0/|:)2583[23]", head, re.I):
                return False
            for line in z.open(name):
                n += len(addr_re.findall(line))
                if n >= 50000:
                    return True
        return False

    def shape():
        zz = z
        inner = [n for n in zz.namelist() if n.lower().endswith(".zip")]
        if inner and not any(n.lower().endswith(".shp") for n in zz.namelist()):
            zz = zipfile.ZipFile(io.BytesIO(zz.read(inner[0])))
        names = {n.lower().rsplit(".", 1)[-1]: n for n in zz.namelist()}
        if not {"shp", "dbf", "prj"} <= set(names):
            return False
        prj = zz.read(names["prj"]).decode("latin-1")
        return "UTM" in prj and bool(re.search(r"3[23]N", prj)) and struct.unpack("<I", zz.open(names["dbf"]).read(8)[4:8])[0] >= 50000

    def text():
        names = [i for i in z.infolist() if i.filename.lower().endswith((".txt", ".csv"))]
        if not names:
            return False
        f = io.TextIOWrapper(z.open(max(names, key=lambda i: i.file_size)), encoding="utf-8", errors="replace", newline="")
        sep, ok = (";" if f.readline().count(";") >= 10 else ","), 0
        for r in csv.reader(f, delimiter=sep):
            if len(r) < 20 or not r[3].strip().isdigit() or not 1 <= int(r[3]) <= 16 or not r[15].strip():
                continue
            e = r[18].strip().replace(",", ".")
            if (r[17].strip() or e[:2]) not in ("32", "33"):
                continue
            try:
                float(e); float(r[19].replace(",", "."))
            except ValueError:
                continue
            ok += 1
            if ok >= 50000:
                return True
        return False

    sys.exit(0 if gml() or shape() or text() else 1)


def cmd_calendar(archive, out, *countries):
    with tarfile.open(archive) as t:
        commit = t.pax_headers.get("comment", "")  # git archive commit in PAX header
        for m in t.getmembers():
            parts = m.name.split("/")
            if not m.isfile() or len(parts) < 4 or parts[1] != "src" or parts[2] not in countries:
                continue
            rel = parts[2:]
            if any(p in ("", ".", "..") for p in rel) or not rel[-1].endswith(".csv"):
                continue
            path = os.path.join(out, *rel)
            os.makedirs(os.path.dirname(path), exist_ok=True)
            with open(path, "wb") as f:
                f.write(t.extractfile(m).read())
    for cc in countries:
        p = os.path.join(out, cc, "holidays", "holidays.public.csv")
        if not os.path.exists(p):
            sys.exit(f"no public holidays of {cc}")
        cmd_csv_cols(p, "utf-8-sig", "50", "StartDate", "Type", "Name")
    with open(os.path.join(out, "SOURCE"), "w") as f:
        f.write(f"openpotato/openholidaysapi.data@{commit}\n" if commit else "openpotato/openholidaysapi.data\n")


def cmd_csv_cols(path, encoding, least, *cols):
    with open(path, encoding=encoding, newline="") as f:
        rows = list(csv.reader(f, delimiter=";"))
    if not rows or not set(cols) <= set(rows[0]) or len(rows) < int(least):
        sys.exit(f"{path}: not the columns the engine reads, or too few rows")


def cmd_url(kind):
    if kind == "hh":
        urls = sorted(u for p in json.load(sys.stdin)["result"]["results"] for r in p.get("resources", [])
                      if re.fullmatch(r"https://(www\.)?daten-hamburg\.de/opendata/ALKIS_Adressen/ALKIS_Adressen_HH_\d{4}-\d\d-\d\d\.zip", u := r.get("url", "")))
        print(urls[-1]) if urls else sys.exit(1)
    elif kind == "he":
        u = [x["downloadLink"]["uri"] for x in json.load(sys.stdin)["searchresult"]["downloads"] if x.get("downloadLink", {}).get("uri", "").endswith(".zip")]
        print("https://gds.hessen.de/" + urllib.parse.quote(u[0].lstrip("/"), safe="/-_.~")) if u else sys.exit(1)
    elif kind == "oebb_infra":
        found = sorted((m[1], m[0]) for m in re.finditer(r"/dam/jcr:[0-9a-f-]+/NETEX_(\d{4})_\d{4}\.zip", sys.stdin.read()))
        print("https://data.oebb.at" + found[-1][1]) if found else sys.exit(1)
    elif kind == "sh_set":
        rows = [f.get("properties") or {} for f in (json.load(sys.stdin).get("result") or {}).get("features") or []]
        best = max((r for r in rows if re.fullmatch(r"\d{6}_HK_\w+", str(r.get("bestand", "")))), key=lambda r: (str(r["bestand"]), int(r["ogc_fid"])), default=None)
        print(best["bestand"], best["ogc_fid"]) if best else sys.exit(1)
    elif kind == "sh_job":
        j = str(json.load(sys.stdin).get("id", ""))
        print(j) if re.fullmatch(r"[\w-]+", j) else sys.exit(1)
    elif kind == "sh_status":
        print(json.load(sys.stdin).get("status", ""))
    else:
        sys.exit(f"unknown url kind: {kind}")


def cmd_inner_zip(src, dest):
    z = zipfile.ZipFile(src)
    inner = [i for i in z.infolist() if i.filename.lower().endswith(".zip")]
    if not inner:
        sys.exit(1)
    with open(dest, "wb") as f:
        f.write(z.read(max(inner, key=lambda i: i.file_size)))


def cmd_zip_ok(path):
    try:
        sys.exit(0 if zipfile.ZipFile(path).testzip() is None else 1)
    except Exception:
        sys.exit(1)


CMDS = {k[4:]: v for k, v in globals().items() if k.startswith("cmd_")}
if __name__ == "__main__":
    CMDS[sys.argv[1]](*sys.argv[2:])
