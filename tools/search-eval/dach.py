"""Deterministic DACH samples from map nodes and public timetable names, independent of the search index."""
import argparse, csv, io, random, re, zipfile
from pathlib import Path
import osmium

ap = argparse.ArgumentParser()
ap.add_argument("country", choices=["de", "at"])
ap.add_argument("out", type=Path)
ap.add_argument("maps", nargs="+")
ap.add_argument("--gtfs", type=Path, action="append")
ap.add_argument("--swiss", type=Path, help="Swiss GTFS for cross-border station cases")
args = ap.parse_args()
args.out.mkdir(exist_ok=True, parents=True)
rng = random.Random(20261214)
stations, samples = {}, {"address": [], "variant": [], "kind": []}
seen = dict.fromkeys(samples, 0)
FOLD = str.maketrans({"ä": "ae", "ö": "oe", "ü": "ue", "ß": "ss"})
AMENITIES = {"pharmacy", "bank", "restaurant", "cafe", "fuel", "atm", "parking", "toilets"}

def sample(group, item):
    seen[group] += 1
    pool = samples[group]
    if len(pool) < 80: pool.append(item)
    elif (i := rng.randrange(seen[group])) < len(pool): pool[i] = item

def variant(name): return name.lower().translate(FOLD).replace("strasse", "str.")
def row(f, *fields): print(*(re.sub(r"[\t\r\n]", " ", str(v)) for v in fields), sep="\t", file=f)

def read_stations(path, prefix):
    with zipfile.ZipFile(path) as z:
        source, = [e for e in z.infolist() if e.filename.split("/")[-1] == "stops.txt"]
        with z.open(source) as f:
            for s in csv.DictReader(io.TextIOWrapper(f, encoding="utf-8-sig")):
                raw = s["stop_id"].removeprefix("Parent").removeprefix("P")
                id_ = ":".join(raw.split(":")[:4 if prefix == "ch" else 3])
                if id_.startswith(prefix + ":") and s["stop_lat"] and s["stop_lon"] and s["stop_name"]:
                    stations.setdefault(id_, (s["stop_name"], float(s["stop_lat"]), float(s["stop_lon"])))

for path in args.gtfs or []: read_stations(path, args.country)
if args.swiss: read_stations(args.swiss, "ch")

for path in args.maps:
    for node in osmium.FileProcessor(path, osmium.osm.NODE).with_filter(osmium.filter.KeyFilter("addr:housenumber", "railway", "amenity")):
        if not node.location.valid(): continue
        t, lat, lon = node.tags, node.location.lat, node.location.lon
        if not args.gtfs and t.get("railway") in ("station", "halt") and t.get("name"):
            stations[f"{args.country}:osm:{node.id}"] = (t["name"], lat, lon)
        if t.get("amenity") in AMENITIES:
            sample("kind", (f"amenity:{t['amenity']}", f"poi:{node.id * 4}", lat, lon))
        street, num, pc = (t.get("addr:" + k, "") for k in ("street", "housenumber", "postcode"))
        if street and num and pc.isdigit() and len(pc) == (5 if args.country == "de" else 4):
            sample("address", (f"{street} {num} {pc}", num, lat, lon))
            if (v := variant(street)) != street.lower():
                sample("variant", (f"{v} {num} {pc}", num, lat, lon))

with (args.out / "stations.tsv").open("w", encoding="utf8") as f:
    for id_, station in stations.items(): row(f, id_, *station)

with (args.out / "cases.tsv").open("w", encoding="utf8") as f:
    for group, pool in samples.items():
        for item in pool:
            row(f, group, *item)
            if group == "address": row(f, "reverse", "-", *item[1:])
    eligible = [id_ for id_, (name, _, _) in stations.items() if id_.startswith(args.country + ":") and re.search(r"[^\W\d_]{6}", name)]
    for id_ in rng.sample(eligible, min(len(eligible), 60)):
        name, lat, lon = stations[id_]
        row(f, "station", name, "st:" + id_, lat, lon)
        i = re.search(r"[^\W\d_]{6}", name).start() + 2
        row(f, "typo", name[:i] + name[i + 1] + name[i] + name[i + 2:], "st:" + id_, lat, lon)
    for stem in ("Neustadt", "Frankfurt", "Freiburg"):
        points = []
        for _, _, lat, lon in sorted((len(n), id_, lat, lon) for id_, (n, lat, lon) in stations.items() if re.match(stem + r"\b", n)):
            if all(abs(lat - a) + abs(lon - b) > 0.25 for a, b in points):
                row(f, "ambiguous", stem, "-", lat, lon)
                points.append((lat, lon))
                if len(points) >= 4: break
    if args.swiss:
        swiss = sorted((len(n), lat, lon) for id_, (n, lat, lon) in stations.items() if id_.startswith("ch:") and n.startswith("Fribourg"))
        if swiss: row(f, "ambiguous", "Freiburg", "-", swiss[0][1], swiss[0][2])
print(args.country, len(stations), "stations", seen)
