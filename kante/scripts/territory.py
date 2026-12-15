#!/usr/bin/env python3
"""Writes a region's territory file (kante-core's `region/<id>.territory`) from swisstopo's swissBOUNDARIES3D.

    python3 -I territory.py swissboundaries3d_<edition>_2056_5728.shp.zip ch.territory [CH LI]

The archive is swisstopo's (open data, "Source: Federal Office of Topography swisstopo"):
https://data.geo.admin.ch/ch.swisstopo.swissboundaries3d/swissboundaries3d_2026-01/swissboundaries3d_2026-01_2056_5728.shp.zip
Its layer TLM_LANDESGEBIET holds the national territories as polygons: Switzerland (with Büsingen and Campione
d'Italia as holes) and Liechtenstein. Every vertex is kept; the coordinates go from LV95 to WGS84 with swisstopo's
approximate formulas (about a metre, as kante-core's `swiss::lv95_to_wgs84`).

The file (little-endian), read by `kante_core::region::Territory`:

    "KTERR1\\0\\0"
    u32 countries
    per country:  2 bytes ISO code, lowercase ("ch") · u16 rings
                  per ring:  u32 points · points × (i32 lat, i32 lon), degrees × 1e7, not closed
                  (a point is in the country when it is inside an odd number of its rings)

Only the standard library; the archive is read as data (nothing in it is run).
"""
import struct
import sys
import zipfile

LAYER = "swissBOUNDARIES3D_1_5_TLM_LANDESGEBIET"


def lv95_to_wgs84(e, n):
    y = (e - 2_600_000.0) / 1e6
    x = (n - 1_200_000.0) / 1e6
    lon = 2.6779094 + 4.728982 * y + 0.791484 * y * x + 0.1306 * y * x * x - 0.0436 * y**3
    lat = 16.9023892 + 3.238272 * x - 0.270978 * y * y - 0.002528 * x * x - 0.0447 * y * y * x - 0.0140 * x**3
    return lat * 100 / 36, lon * 100 / 36


def dbf_rows(b):
    n, header, record = struct.unpack("<IHH", b[4:12])
    fields = []
    p = 32
    while b[p] != 0x0D:
        fields.append((b[p : p + 11].split(b"\0")[0].decode("ascii"), b[p + 16]))
        p += 32
    rows = []
    for i in range(n):
        r = b[header + i * record : header + (i + 1) * record]
        o = 1
        row = {}
        for name, length in fields:
            row[name] = r[o : o + length].decode("utf-8", "replace").strip()
            o += length
        rows.append(row)
    return rows


def shp_polygons(b):
    """The records' rings, each a list of (E, N)."""
    out = []
    p = 100
    while p < len(b):
        (words,) = struct.unpack(">I", b[p + 4 : p + 8])
        rec = b[p + 8 : p + 8 + 2 * words]
        p += 8 + 2 * words
        (kind,) = struct.unpack("<I", rec[:4])
        if kind not in (5, 15, 25):
            raise SystemExit(f"shape type {kind}: not a polygon layer")
        n_parts, n_points = struct.unpack("<II", rec[36:44])
        parts = list(struct.unpack(f"<{n_parts}I", rec[44 : 44 + 4 * n_parts])) + [n_points]
        o = 44 + 4 * n_parts
        xy = struct.unpack(f"<{2 * n_points}d", rec[o : o + 16 * n_points])
        out.append([[(xy[2 * i], xy[2 * i + 1]) for i in range(parts[k], parts[k + 1])] for k in range(n_parts)])
    return out


def area_km2(ring):
    n = len(ring)
    return abs(sum(ring[i][0] * ring[(i + 1) % n][1] - ring[(i + 1) % n][0] * ring[i][1] for i in range(n))) / 2e6


def main():
    if len(sys.argv) < 3:
        raise SystemExit(__doc__)
    archive = sys.argv[1]
    out = sys.argv[2]
    want = [c.upper() for c in sys.argv[3:]] or ["CH", "LI"]
    z = zipfile.ZipFile(archive)
    rows = dbf_rows(z.read(LAYER + ".dbf"))
    shapes = shp_polygons(z.read(LAYER + ".shp"))
    if len(rows) != len(shapes):
        raise SystemExit("the layer's table and its shapes differ in length")
    by_code = {row["ICC"]: rings for row, rings in zip(rows, shapes)}
    body = bytearray(b"KTERR1\0\0") + struct.pack("<I", len(want))
    for code in want:
        if code not in by_code:
            raise SystemExit(f"no territory {code} in the layer (it has {sorted(by_code)})")
        rings = by_code[code]
        body += code.lower().encode("ascii") + struct.pack("<H", len(rings))
        for ring in rings:
            if ring[0] == ring[-1]:
                ring = ring[:-1]
            pts = []
            for e, n in ring:
                lat, lon = lv95_to_wgs84(e, n)
                q = (round(lat * 1e7), round(lon * 1e7))
                if not pts or pts[-1] != q:
                    pts.append(q)
            if len(pts) > 1 and pts[0] == pts[-1]:
                pts.pop()
            body += struct.pack("<I", len(pts))
            for q in pts:
                body += struct.pack("<ii", *q)
            print(f"{code}: ring of {len(pts)} points, {area_km2(ring):.3f} km2")
    with open(out, "wb") as f:
        f.write(body)
    print(f"wrote {out}: {len(body)} bytes")


if __name__ == "__main__":
    main()
