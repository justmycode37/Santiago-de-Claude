"""Emit station-eval compare rows for Search requests or dach-eval cases."""
import argparse
import json
from pathlib import Path


def emit(country, query, lat="", lon="", limit=10, box=("", "", "", "")):
    query = query.replace("\t", " ").replace("\n", " ").replace("\r", " ")
    print(country, limit, lat, lon, *box, query, sep="\t")


def requests(path):
    for line in path.read_text(encoding="utf8").splitlines():
        r = json.loads(line)
        if r["method"] != "Search":
            continue
        b = r["body"]
        if b.get("tags"):
            continue
        n = b.get("near", {})
        bounds = b.get("within", {})
        box = [bounds.get(p, {}).get(k, "") for p in ("southWest", "northEast")
               for k in ("lat", "lon")]
        if bounds and not n:
            n = {"lat": (box[0]+box[2])/2, "lon": (box[1]+box[3])/2}
        emit("ch", b["q"], n.get("lat", ""), n.get("lon", ""), b.get("limit", 10), box)


def cases(country, path):
    for line in path.read_text(encoding="utf8").splitlines():
        group, q, _, lat, lon = line.split("\t")
        if group in ("address", "variant"):
            emit(country, q)
        elif group not in ("reverse", "kind"):
            emit(country, q, float(lat) + .001, float(lon) + .001)


parser = argparse.ArgumentParser(description=__doc__)
for key in ("requests", "de", "at"):
    parser.add_argument("--" + key, type=Path)
args = parser.parse_args()
if args.requests:
    requests(args.requests)
if args.de:
    cases("de", args.de)
if args.at:
    cases("at", args.at)
