#!/usr/bin/env python3
"""Makes `Resources/Data/Map/land-overview.bin`: swisstopo's terrain of all of Switzerland, coarse (levels 6 to 9), for the app to have with it.
So the first frame of the 3D map has mountains, and there are some without a connection.

The file: "SNLO", the number of tiles, then of each its level, x, y, where it begins and how long it is (32 bits each, little-endian), then the tiles, each
as swisstopo has it ("quantized-mesh" with normals), packed with raw deflate. `LandOverview` in the app reads it.

Usage: ios/scripts/make-land-overview.py [--last 9] [--cache folder]
"""
import argparse, gzip, pathlib, struct, sys, time, urllib.error, urllib.request, zlib

URL = "https://3d.geo.admin.ch/ch.swisstopo.terrain.3d/v1/20250101/{z}/{x}/{y}.terrain?v=1.43646.0"
FIRST = 6


def bounds(level):
    """The same as `LandGrid.bounds`: the tiles of level 10 there may be any of, seen from another level."""
    up = 10 - level
    return range(1055 >> up, (1086 >> up) + 1), range(770 >> up, (785 >> up) + 1)


def load(z, x, y, cache):
    kept = cache / f"{z}-{x}-{y}" if cache else None
    if kept and kept.exists():
        return kept.read_bytes()
    try:
        with urllib.request.urlopen(urllib.request.Request(URL.format(z=z, x=x, y=y), headers={"User-Agent": "MapClient/1.0"}), timeout=20) as r:
            data = r.read()
    except urllib.error.HTTPError as e:
        if e.code not in (403, 404):
            raise
        data = b""
    if data[:2] == b"\x1f\x8b":
        data = gzip.decompress(data)
    if kept:
        kept.write_bytes(data)
    time.sleep(0.02)
    return data


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--last", type=int, default=9)
    p.add_argument("--cache", type=pathlib.Path)
    a = p.parse_args()
    if a.cache:
        a.cache.mkdir(parents=True, exist_ok=True)
    out = pathlib.Path(__file__).resolve().parent.parent / "Santiago/Resources/Data/Map/land-overview.bin"
    tiles, missing = [], 0
    for z in range(FIRST, a.last + 1):
        xs, ys = bounds(z)
        size = 0
        for x in xs:
            for y in ys:
                data = load(z, x, y, a.cache)
                if not data:
                    missing += 1
                    continue
                c = zlib.compressobj(9, zlib.DEFLATED, -15)
                packed = c.compress(data) + c.flush()
                size += len(packed)
                tiles.append((z, x, y, packed))
        print(f"level {z}: {len(xs) * len(ys)} tiles, {size / 1e6:.2f} MB")
    if not any(t[0] == FIRST for t in tiles):
        sys.exit("no tile of the first level: nothing written")
    head, at = b"SNLO" + struct.pack("<I", len(tiles)), 8 + len(tiles) * 20
    for z, x, y, packed in tiles:
        head += struct.pack("<5I", z, x, y, at, len(packed))
        at += len(packed)
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_bytes(head + b"".join(t[3] for t in tiles))
    print(f"{len(tiles)} tiles, {missing} that do not exist, {at / 1e6:.2f} MB: {out}")


main()
