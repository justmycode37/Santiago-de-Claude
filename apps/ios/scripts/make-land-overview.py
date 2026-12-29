#!/usr/bin/env python3
"""Makes `Resources/Data/Map/land-overview.bin`: swisstopo's terrain of all of Switzerland, coarse (levels 6 to 9), for the app to have with it.
So the first frame of the 3D map has mountains, and there are some without a connection.

The file: "SNLO", the number of tiles, then of each its level, x, y, where it begins and how long it is (32 bits each, little-endian), then the tiles, each
as swisstopo has it ("quantized-mesh" with normals), packed with raw deflate. `LandOverview` in the app reads it.

The folder with the newest day is read from the service. It says 403 both for "no such tile" and for "not now": the first is only believed while a file of
that folder is to be had, and nothing is written with fewer tiles than there are known to be.

Usage: apps/ios/scripts/make-land-overview.py [--last 9] [--cache folder]
"""

import argparse, gzip, json, pathlib, re, struct, sys, time, urllib.error, urllib.request, zlib

ROOT = "https://3d.geo.admin.ch/ch.swisstopo.terrain.3d/v1"
FIRST = 6
# How many tiles there are up to a level, as counted in 2025.
KNOWN = {6: 6, 7: 21, 8: 66, 9: 202}
OUT = pathlib.Path(__file__).resolve().parent.parent / "Santiago/Resources/Data/Map/land-overview.bin"


def get(url):
    """The answer's body; None where the service says that there is nothing."""
    try:
        with urllib.request.urlopen(
            urllib.request.Request(url, headers={"User-Agent": "MapClient/1.0"}), timeout=20
        ) as r:
            data = r.read()
    except urllib.error.HTTPError as e:
        if e.code not in (403, 404):
            raise
        return None
    return gzip.decompress(data) if data[:2] == b"\x1f\x8b" else data


def bounds(level):
    """The same as `LandGrid.bounds`: the tiles of level 10 there may be any of, seen from another level."""
    up = 10 - level
    return range(1055 >> up, (1086 >> up) + 1), range(770 >> up, (785 >> up) + 1)


def place(get):
    """The day of the folder and the version of its tiles."""
    about = json.loads(get(f"{ROOT}/layer.json") or b"{}")
    day = re.match(r"(\d{8})/\{z\}", (about.get("tiles") or [""])[0])
    if not day or not re.fullmatch(r"[\w.]+", str(about.get("version", ""))):
        sys.exit("the service does not say where its tiles are: nothing written")
    return day[1], about["version"]


def load(k, at, cache, get, pause=0.02):
    """A tile, or None. Only tiles are kept in the cache, never that there is none."""
    (z, x, y), (day, version) = k, at
    kept = cache / f"{day}-{version}-{z}-{x}-{y}" if cache else None
    if kept and kept.exists() and kept.stat().st_size:
        return kept.read_bytes()
    data = get(f"{ROOT}/{day}/{z}/{x}/{y}.terrain?v={version}")
    time.sleep(pause)
    if not data:
        if not get(f"{ROOT}/{day}/layer.json"):
            sys.exit(f"the service refuses {z}/{x}/{y} and all others: nothing written")
        return None
    if kept:
        kept.write_bytes(data)
    return data


def make(last, cache, out, get=get, pause=0.02, known=KNOWN):
    if cache:
        cache.mkdir(parents=True, exist_ok=True)
    at, tiles, missing = place(get), [], 0
    for z in range(FIRST, last + 1):
        xs, ys = bounds(z)
        size = 0
        for x in xs:
            for y in ys:
                data = load((z, x, y), at, cache, get, pause)
                if not data:
                    missing += 1
                    continue
                c = zlib.compressobj(9, zlib.DEFLATED, -15)
                packed = c.compress(data) + c.flush()
                size += len(packed)
                tiles.append((z, x, y, packed))
        print(f"level {z}: {len(xs) * len(ys)} tiles, {size / 1e6:.2f} MB")
    least = known.get(last, known[max(known)])
    if len(tiles) < least:
        sys.exit(f"only {len(tiles)} tiles, there were {least}: nothing written")
    head, at = b"SNLO" + struct.pack("<I", len(tiles)), 8 + len(tiles) * 20
    for z, x, y, packed in tiles:
        head += struct.pack("<5I", z, x, y, at, len(packed))
        at += len(packed)
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_bytes(head + b"".join(t[3] for t in tiles))
    print(f"{len(tiles)} tiles, {missing} that do not exist, {at / 1e6:.2f} MB: {out}")


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("--last", type=int, default=9)
    p.add_argument("--cache", type=pathlib.Path)
    a = p.parse_args()
    make(a.last, a.cache, OUT)
