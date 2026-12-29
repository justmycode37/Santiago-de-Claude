"""Where the cableways of Switzerland are, for `make-cableways.py`: each source read once and kept small in the cache folder.

- BAV, "Seilbahnen mit Bundeskonzession": the lines with a federal licence, their stations with the timetable's numbers, their supports (places, no heights).
- swissTLM3D, `TLM_UEBRIGE_BAHN`: all ropes, those with a cantonal licence, drag lifts and ropeways for goods too, each point with the surveyed height of the rope.
- OpenStreetMap: persons in a cabin, capacity, supports, and what is out of use, by Overpass.
- The timetable's stops: `data/stops/platforms.js` of the web app; and the rides of the year's timetable (GTFS of opentransportdata.swiss) to check with."""

import csv, io, json, os, pathlib, shutil, sqlite3, struct, sys, tempfile, time, urllib.parse, urllib.request, zipfile
from concurrent.futures import ThreadPoolExecutor
import numpy as np

ROOT = pathlib.Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "apps/ios/scripts"))
import swiss_lines
from swiss_land import land, metres

AGENT = {"User-Agent": "MapClient/1.0"}
BAV = "https://data.geo.admin.ch/ch.bav.seilbahnen-bundeskonzession/seilbahnen-bundeskonzession/seilbahnen-bundeskonzession_2056_de.gpkg"
TIMETABLE = "https://data.opentransportdata.swiss/en/dataset/timetable-2027-gtfs2020/permalink"
OVERPASS = ("https://overpass-api.de/api/interpreter", "https://overpass.private.coffee/api/interpreter")
# (a box and not the country's own area: the survey goes a little beyond the border too)
QUERY = """[out:json][timeout:300][bbox:45.8,5.9,47.85,10.55];(way[~"^(disused:|abandoned:|razed:|demolished:|removed:)?aerialway$"~"."];node["aerialway"="pylon"];);out body geom;"""
FOLDER = pathlib.Path.home() / "Library/Caches/santiago-cableways"


def _kept(name, make):
    """A file of the cache folder, made when it is not there."""
    f = FOLDER / name
    if not f.exists():
        FOLDER.mkdir(parents=True, exist_ok=True)
        half = f.with_suffix(f".{os.getpid()}")
        half.write_bytes(make())
        half.replace(f)
        print(f"{name}: {f.stat().st_size / 1e6:.1f} MB", flush=True)
    return f


def _get(url, data=None, timeout=330):
    with urllib.request.urlopen(urllib.request.Request(url, data=data, headers=AGENT), timeout=timeout) as r:
        return r.read()


def _shape(b):
    """The coordinates in a GeoPackage's geometry."""
    at = 8 + {0: 0, 1: 32, 2: 48, 3: 48, 4: 64}[b[3] >> 1 & 7]

    def one(at):
        o = "<" if b[at] else ">"
        kind, at = struct.unpack_from(o + "I", b, at + 1)[0], at + 5
        wide, kind = 2 + (kind // 1000 in (1, 2)) + 2 * (kind // 1000 == 3), kind % 1000
        if kind == 1:
            return struct.unpack_from(o + "d" * wide, b, at)[:2], at + 8 * wide
        n, at, out = struct.unpack_from(o + "I", b, at)[0], at + 4, []
        for _ in range(n):
            if kind == 2:
                v, at = struct.unpack_from(o + "d" * wide, b, at)[:2], at + 8 * wide
            else:
                v, at = one(at)
            out.append(v)
        return out, at

    return one(at)[0]


def federal():
    """The lines of the BAV: number, name, what hangs on it, since when, sloped length and height difference, its line, its supports, and its stations (number, name, "Tal-" | "Zwischen-" | "Berg-", place)."""
    db = sqlite3.connect(f"file:{_kept('bav.gpkg', lambda: _get(BAV))}?mode=ro", uri=True)
    supports, stations, out = {}, {}, []
    for g, s in db.execute("select geom, rStreckeLuftseilbahn from Seilstuetze"):
        supports.setdefault(s, []).append(_shape(g))
    for g, n, name, kind, a in db.execute("select geom, BP_Nummer, BP_Name, Stationstyp, rAnlage from Station"):
        stations.setdefault(a, []).append((n or 0, name or "", kind.replace("station", ""), np.array(_shape(g))))
    for (
        a,
        s,
        nr,
        name,
        on,
        since,
        long,
        high,
        g,
    ) in db.execute("""select a.xtf_id, s.xtf_id, AnlageNr, AnlageName, Fahrzeugtyp, BeginnGueltigkeit, LaengeSchief, Hoehendifferenz, s.geom
                                                                  from Anlage a join Seilbahnstrecke s on s.rAnlage = a.xtf_id where Bahntyp = 'Luftseilbahn' order by AnlageNr"""):
        parts = _shape(g)
        out.append(
            dict(
                nr=nr,
                name=name,
                on=on,
                since=int((since or "0")[:4]),
                long=long,
                high=high,
                line=np.concatenate([np.array(p) for p in parts]),
                supports=np.array(supports.get(s, [])).reshape(-1, 2),
                stations=stations.get(a, []),
            )
        )
    return out


def _tlm():
    z = zipfile.ZipFile(io.BufferedReader(swiss_lines.Remote(swiss_lines.ARCHIVE), 1 << 20))
    get = lambda end: z.read(next(i for i in z.infolist() if i.filename.endswith("swissTLM3D_TLM_UEBRIGE_BAHN." + end)))
    b, fields, at = get("dbf"), {}, 1
    n, start, long = struct.unpack("<IHH", b[4:12])
    for i in range(32, start - 1, 32):
        fields[b[i : i + 11].split(b"\0")[0].decode()] = at, b[i + 16]
        at += b[i + 16]
    word = lambda r, k: (
        b[start + r * long + fields[k][0] : start + r * long + sum(fields[k])].decode("utf8", "replace").strip()
    )
    counts, points = swiss_lines._shapes(io.BytesIO(get("shp")))
    first = np.concatenate([[0], np.cumsum(counts)])
    high = land(points[:, :2] / 100)
    return json.dumps(
        [
            dict(
                id=word(r, "UUID").strip("{}"),
                kind=word(r, "OBJEKTART"),
                name=word(r, "NAME"),
                closed=word(r, "AUSSER_BET") == "Wahr",
                own=word(r, "BETRIEBSBA") == "Wahr",
                year=int(word(r, "HERKUNFT_J") or 0),
                points=np.column_stack([points[a:e] / 100, high[a:e]]).round(2).tolist(),
            )
            for r, (a, e) in enumerate(zip(first, first[1:]))
        ],
        ensure_ascii=False,
    ).encode()


def surveyed():
    """The ropes of swissTLM3D; a point is (east, north, height of the rope, height of the land)."""
    return [
        r | {"points": np.array(r["points"])}
        for r in json.loads(_kept(f"{swiss_lines.EDITION}-ropes.json", _tlm).read_text())
    ]


def _ask():
    for wait in (0, 15, 60, 120, 240):
        time.sleep(wait)
        for host in OVERPASS:
            try:
                d = _get(host, urllib.parse.urlencode({"data": QUERY}).encode())
                if len(json.loads(d)["elements"]) > 5000:
                    return d
            except (OSError, ValueError):
                pass
    raise SystemExit("Overpass does not answer")


def _runs(tags):
    """Whether OpenStreetMap says of a line that it is there and in use."""
    return (
        tags.get("aerialway", "razed") not in ("razed", "construction", "proposed", "disused", "abandoned")
        and "yes" not in [tags.get(k) for k in ("disused", "abandoned", "construction", "planned")]
        and tags.get("operational_status") not in ("closed", "abandoned", "out_of_order")
    )


def mapped():
    """OpenStreetMap's lines (tags, points in LV95, whether they run), and its pylons."""
    all_ = json.loads(_kept("osm.json", _ask).read_text())["elements"]
    ways = [e for e in all_ if e["type"] == "way" and len(e.get("geometry", [])) > 1]
    e, n = metres([p["lon"] for w in ways for p in w["geometry"]], [p["lat"] for w in ways for p in w["geometry"]])
    points = np.split(np.column_stack([e, n]), np.cumsum([len(w["geometry"]) for w in ways])[:-1])
    pylons = [e for e in all_ if e["type"] == "node" and e["tags"].get("aerialway") == "pylon"]
    return [
        dict(tags=w["tags"], id=w["id"], line=p, runs=_runs(w["tags"])) for w, p in zip(ways, points)
    ], np.column_stack(metres([p["lon"] for p in pylons], [p["lat"] for p in pylons]))


def lands(places):
    """`land`, with every place asked for once only: nan beyond the border."""
    f, p = FOLDER / "lands.npz", np.round(np.asarray(places, float).reshape(-1, 2), 1)
    keys = np.rint(p[:, 0] * 10).astype(np.int64) * 10**8 + np.rint(p[:, 1] * 10).astype(np.int64)
    if f.exists():
        with np.load(f) as d:
            at, high = d["at"], d["high"]
    else:
        at, high = np.zeros(0, np.int64), np.zeros(0)
    new, first = np.unique(keys, return_index=True)
    fresh = ~np.isin(new, at)
    if fresh.any():
        ask = p[first[fresh]]
        with ThreadPoolExecutor(4) as pool:
            got = np.concatenate(list(pool.map(land, [ask[i : i + 1900] for i in range(0, len(ask), 1900)])))
        at, high = np.concatenate([at, new[fresh]]), np.concatenate([high, got])
        o = np.argsort(at)
        at, high = at[o], high[o]
        np.savez(half := f.with_suffix(f".{os.getpid()}.npz"), at=at, high=high)
        half.replace(f)
    return high[np.searchsorted(at, keys)]


def stops():
    """The timetable's stops of cableways: number, name, place in LV95."""
    t = (ROOT / "data/stops/platforms.js").read_text()
    all_ = json.JSONDecoder().raw_decode(t, t.index("{"))[0]["stops"]
    found = [(int(k), v[0], v[2][0][0] / 1e5, v[2][0][1] / 1e5) for k, v in all_.items() if v[1] == "c" and v[2]]
    e, n = metres([f[2] for f in found], [f[3] for f in found])
    return [(k, name, np.array([x, y])) for (k, name, *_), x, y in zip(found, e, n)]


def _rides():
    """(140 MB are fetched and not kept)"""
    with tempfile.TemporaryFile() as f:
        with urllib.request.urlopen(urllib.request.Request(TIMETABLE, headers=AGENT), timeout=60) as r:
            shutil.copyfileobj(r, f)
        z = zipfile.ZipFile(f)
        rows = lambda name: csv.DictReader(io.TextIOWrapper(z.open(name), "utf-8-sig"))
        routes = {
            r["route_id"]: r["route_long_name"] or r["route_short_name"]
            for r in rows("routes.txt")
            if r["route_type"] in ("1300", "1301", "1303")
        }
        trips = {b'"' + r["trip_id"].encode(): r["route_id"] for r in rows("trips.txt") if r["route_id"] in routes}
        calls = {}
        with z.open("stop_times.txt") as lines:
            for l in lines:
                trip, _, rest = l.partition(b'",')
                if trip in trips:
                    calls.setdefault(trip, []).append((int(rest.split(b'","')[3]), rest.split(b'","')[2].decode()))
        stops = {
            r["stop_id"]: (
                r["stop_name"],
                float(r["stop_lon"]),
                float(r["stop_lat"]),
                int(r["didok"] or 0) if r["didok"].isdigit() else 0,
            )
            for r in rows("stops.txt")
        }
    out = {}
    for t, c in calls.items():
        s = [stops[k] for _, k in sorted(c)]
        for a, b in zip(s, s[1:]):
            key = min((a, b), (b, a))
            out[key] = out.get(key, 0) + 1
    return json.dumps([dict(a=a, b=b, trips=n) for (a, b), n in sorted(out.items())], ensure_ascii=False).encode()


def rides():
    """What the timetable's cableways ride: pairs of stops that follow each other (name, longitude, latitude, number), and how many trips do."""
    return json.loads(_kept("rides-2027.json", _rides).read_text())


if __name__ == "__main__":
    ropes, lines = surveyed(), federal()
    print(
        len(lines),
        "lines of the BAV,",
        sum(len(l["supports"]) for l in lines),
        "supports;",
        len(ropes),
        "ropes of swissTLM3D;",
        *(len(x) for x in mapped()),
        "lines and pylons of OpenStreetMap;",
        len(stops()),
        "stops",
    )
