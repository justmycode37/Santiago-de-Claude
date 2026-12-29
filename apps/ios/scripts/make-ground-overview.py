#!/usr/bin/env python3
"""Makes `Resources/Data/Map/ground-overview.bin`: swisstopo's open vector map (`ch.swisstopo.base.vt`)
at coarse levels (z 6 to 8) covering Switzerland, for the app to have with it.
Bridges cold starts until the live vector tiles arrive, and never replaces a newer tile on disk.

Format ("SNGO"):
  "SNGO" (4 bytes), tile count (UInt32 LE),
  then for each tile: level, x, y, offset, size (5 × UInt32 LE),
  then the raw deflate-compressed MVT payloads (filtered to `VectorSource.names`).
`GroundOverview` in the app reads it.

Usage: apps/ios/scripts/make-ground-overview.py [--last 8] [--cache folder]
"""
import argparse, gzip, json, math, pathlib, struct, sys, time, urllib.error, urllib.request, zlib

ROOT = "https://vectortiles.geo.admin.ch/tiles/ch.swisstopo.base.vt/v1.0.0"
FIRST = 6
OUT = pathlib.Path(__file__).resolve().parent.parent / "Santiago/Resources/Data/Map/ground-overview.bin"
# Same bounds as `GroundMaker.Kind.map.bounds` (Switzerland plus border buffer).
BOUNDS = (4.6, 45.0, 12.2, 48.5)
# Exact layer set kept by `VectorSource.names` in `GroundMaker.swift`.
KEEP_LAYERS = {
    "landcover", "landuse", "water", "waterway", "transportation", "building", "building_ln",
    "contour_line", "aeroway", "construct", "boundary", "park", "hachure", "scree",
    "place", "mountain_peak", "water_name", "poi", "transportation_name", "area_name",
    "aerodrome_label", "spot_elevation",
}


def get(url):
    req = urllib.request.Request(url, headers={"User-Agent": "MapClient/1.0", "Accept-Encoding": "gzip"})
    try:
        with urllib.request.urlopen(req, timeout=20) as r:
            data = r.read()
            ce = (r.headers.get("Content-Encoding") or "").lower()
    except urllib.error.HTTPError as e:
        if e.code in (204, 403, 404):
            return None
        raise
    return gzip.decompress(data) if (ce == "gzip" or data[:2] == b"\x1f\x8b") else data


def tile_range(level):
    west, south, east, north = BOUNDS
    n = 1 << level
    def x_of(lon): return max(0, min(n - 1, int((lon + 180.0) / 360.0 * n)))
    def y_of(lat):
        s = math.sin(math.radians(lat))
        return max(0, min(n - 1, int((0.5 - math.log((1.0 + s) / (1.0 - s)) / (4.0 * math.pi)) * n)))
    return range(x_of(west), x_of(east) + 1), range(y_of(north), y_of(south) + 1)


def read_varint(buf, i):
    val, shift = 0, 0
    while i < len(buf):
        b = buf[i]; i += 1
        val |= (b & 0x7F) << shift
        if not (b & 0x80):
            return val, i
        shift += 7
    raise ValueError("truncated varint")


def skip_field(buf, i, wire):
    if wire == 0:
        _, i = read_varint(buf, i); return i
    if wire == 1:
        return i + 8
    if wire == 2:
        n, i = read_varint(buf, i); return i + n
    if wire == 5:
        return i + 4
    raise ValueError(f"unsupported protobuf wire type {wire}")


def layer_name(layer_bytes):
    i, end = 0, len(layer_bytes)
    while i < end:
        tag, i = read_varint(layer_bytes, i)
        field, wire = tag >> 3, tag & 7
        if field == 1 and wire == 2:
            n, i = read_varint(layer_bytes, i)
            return layer_bytes[i:i + n].decode("utf-8", "replace")
        i = skip_field(layer_bytes, i, wire)
    return ""


def filter_mvt(data, keep):
    """Keep only top-level MVT Layer messages (field 3, wire 2) whose name is in `keep`."""
    out = bytearray()
    i, end = 0, len(data)
    while i < end:
        start = i
        tag, i = read_varint(data, i)
        field, wire = tag >> 3, tag & 7
        if field == 3 and wire == 2:
            n, body_start = read_varint(data, i)
            body_end = body_start + n
            if layer_name(data[body_start:body_end]) in keep:
                out.extend(data[start:body_end])
            i = body_end
        else:
            i = skip_field(data, i, wire)
    return bytes(out)


def make(last, cache, out, pause=0.03):
    if cache:
        cache.mkdir(parents=True, exist_ok=True)
    meta = json.loads(get(f"{ROOT}/tiles.json") or b"{}")
    print(f"tiles.json: name={meta.get('name')} version={meta.get('version')} attribution={meta.get('attribution')}")
    tiles, raw_total, kept_total = [], 0, 0
    for z in range(FIRST, last + 1):
        xs, ys = tile_range(z)
        z_size, z_count = 0, 0
        for x in xs:
            for y in ys:
                cached = cache / f"{z}-{x}-{y}.pbf" if cache else None
                if cached and cached.exists() and cached.stat().st_size:
                    data = cached.read_bytes()
                else:
                    data = get(f"{ROOT}/{z}/{x}/{y}.pbf")
                    time.sleep(pause)
                    if data and cached:
                        cached.write_bytes(data)
                if not data:
                    continue
                raw_total += len(data)
                filtered = filter_mvt(data, KEEP_LAYERS)
                kept_total += len(filtered)
                if filtered:
                    c = zlib.compressobj(9, zlib.DEFLATED, -15)
                    packed = c.compress(filtered) + c.flush()
                else:
                    packed = b""
                z_size += len(packed)
                z_count += 1
                tiles.append((z, x, y, packed))
        print(f"level {z}: {z_count}/{len(xs) * len(ys)} tiles, {z_size / 1e6:.2f} MB")
    if len(tiles) < 10:
        sys.exit(f"only {len(tiles)} tiles downloaded: nothing written")
    head = b"SNGO" + struct.pack("<I", len(tiles))
    at = 8 + len(tiles) * 20
    for z, x, y, packed in tiles:
        head += struct.pack("<5I", z, x, y, at, len(packed))
        at += len(packed)
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_bytes(head + b"".join(t[3] for t in tiles))
    print(f"{len(tiles)} tiles, raw={raw_total / 1e6:.2f} MB -> kept={kept_total / 1e6:.2f} MB -> packed={at / 1e6:.2f} MB: {out}")


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("--last", type=int, default=8)
    p.add_argument("--cache", type=pathlib.Path)
    a = p.parse_args()
    make(a.last, a.cache, OUT)
