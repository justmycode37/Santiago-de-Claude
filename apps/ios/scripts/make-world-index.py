#!/usr/bin/env python3
"""Makes `Resources/Data/Map/world-index.bin`: exact tile availability for all of Switzerland
(swissBUILDINGS3D sb3_0 & sb2_0, vegetation trees, and swisstopo terrain levels 10-18)
so the 3D world never requests missing tiles in vain.

Format ("SNWI", v1, little-endian):
  Header (16 B): magic "SNWI", version=1, sectionCount, reserved=0
  Section[sectionCount] (24 B each): kind, tag (YYYYMMDD), level, rawSize, offset, packedSize
    kind=1: sb3_0 2048x2048 presence bitmap (raw deflate)
    kind=2: sb2_0  512x512  presence bitmap (raw deflate)
    kind=3: trees 1024x1024 presence bitmap (raw deflate)
    kind=4: terrain levels 10..18 availability buckets over LandGrid.bounds(10) (raw deflate)
      Bucket layout (raw):
        UInt32: x0 (1055), y0 (770), w (32), h (16)
        UInt32[w*h]: flags (bit 0 = level 10 exists)
        UInt32[w*h*8 + 1]: rect index offsets for each (bucket * 8 + (level - 11)), level in 11..18
        Rect[totalRects]: 4 x UInt32 (startX, startY, endX, endY), inclusive

Usage: apps/ios/scripts/make-world-index.py
"""

import concurrent.futures
import gzip
import json
import pathlib
import struct
import time
import urllib.error
import urllib.request
import zlib

HEADERS = {"User-Agent": "MapClient/1.0"}
TERRAIN_BASE = "https://3d.geo.admin.ch/ch.swisstopo.terrain.3d/v1/20250101"
TERRAIN_VER = "1.43646.0"
BUILDINGS_DAY = 20261116
TREES_DAY = 20250728
TERRAIN_DAY = 20250101


def _http_get(url):
    req = urllib.request.Request(url, headers=HEADERS)
    try:
        with urllib.request.urlopen(req, timeout=25) as r:
            return r.status, r.read()
    except urllib.error.HTTPError as e:
        return e.code, b""


def fetch_bytes(url, proof_url=None, retries=4):
    """Fetches a swisstopo tile/manifest, verifying a proof URL on HTTP 403 and retrying transient errors so a temporary block is never recorded as 'absent'."""
    for attempt in range(retries):
        try:
            st, body = _http_get(url)
            if st == 200:
                return st, body
            if st in (204, 404):
                return st, b""
            if st == 403:
                if proof_url is None:
                    return st, b""
                pst, _ = _http_get(proof_url)
                if pst == 200:
                    return st, b""
                # Proof failed too -> transient refusal / throttling; retry after backoff.
            # 429, 503, or failed 403 proof: back off and retry.
        except urllib.error.URLError:
            pass
        if attempt + 1 < retries:
            time.sleep(1.5 * (2**attempt))
    raise RuntimeError(f"Failed to fetch {url} reliably after {retries} attempts (proof={proof_url})")


def crawl_tileset(base, ext, level):
    proof = base + "tileset.json"
    seen = {"tileset.json"}
    queue = ["tileset.json"]
    side = 1 << level
    bits = bytearray(side * side // 8)
    count = 0
    with concurrent.futures.ThreadPoolExecutor(max_workers=12) as ex:
        while queue:
            futs = {ex.submit(fetch_bytes, base + u, proof): u for u in queue}
            queue = []
            for f in concurrent.futures.as_completed(futs):
                st, raw = f.result()
                if st != 200 or not raw:
                    continue
                data = json.loads(raw)
                stack = [data.get("root", {})]
                while stack:
                    n = stack.pop()
                    uri = n.get("content", {}).get("uri", "")
                    if uri.endswith(".json") and uri not in seen:
                        seen.add(uri)
                        queue.append(uri)
                    elif uri.endswith(ext):
                        parts = uri[: -len(ext)].split("/")
                        if len(parts) == 3:
                            l, x, y = int(parts[0]), int(parts[1]), int(parts[2])
                            if l == level and 0 <= x < side and 0 <= y < side:
                                idx = y * side + x
                                if not (bits[idx >> 3] & (1 << (idx & 7))):
                                    bits[idx >> 3] |= 1 << (idx & 7)
                                    count += 1
                    stack.extend(n.get("children", []))
    return count, bytes(bits)


def parse_terrain_availability(data):
    """Extracts Cesium quantized-mesh extension 4 (metadata) availability ranges for levels 11..18."""
    if data[:2] == b"\x1f\x8b":
        data = gzip.decompress(data)
    if len(data) < 92:
        return [[] for _ in range(8)]
    at = 88
    n = struct.unpack_from("<I", data, at)[0]
    at += 4 + n * 6
    wide = n > 65536
    if wide:
        at = (at + 3) & ~3
    tc = struct.unpack_from("<I", data, at)[0] * 3
    at += 4 + tc * (4 if wide else 2)
    for _ in range(4):
        ec = struct.unpack_from("<I", data, at)[0]
        at += 4 + ec * (4 if wide else 2)
    while at + 5 <= len(data):
        ext_id = data[at]
        at += 1
        ext_len = struct.unpack_from("<I", data, at)[0]
        at += 4
        if at + ext_len > len(data):
            break
        if ext_id == 4 and ext_len >= 4:
            jlen = struct.unpack_from("<I", data, at)[0]
            meta = json.loads(data[at + 4 : at + 4 + jlen].decode("utf-8"))
            avail = meta.get("available", [])
            out = []
            for i in range(8):  # levels 11..18
                rects = []
                if i < len(avail) and avail[i]:
                    for r in avail[i]:
                        rects.append((int(r["startX"]), int(r["startY"]), int(r["endX"]), int(r["endY"])))
                out.append(rects)
            return out
        at += ext_len
    return [[] for _ in range(8)]


def fetch_terrain_index():
    x0, x1 = 1055, 1086
    y0, y1 = 770, 785
    w, h = x1 - x0 + 1, y1 - y0 + 1
    coords = [(x, y) for y in range(y0, y1 + 1) for x in range(x0, x1 + 1)]
    flags = [0] * (w * h)
    bucket_rects = [[[] for _ in range(8)] for _ in range(w * h)]

    proof = f"{TERRAIN_BASE}/layer.json"

    def one(xy):
        x, y = xy
        url = f"{TERRAIN_BASE}/10/{x}/{y}.terrain?v={TERRAIN_VER}"
        st, raw = fetch_bytes(url, proof_url=proof)
        if st != 200 or not raw:
            return x, y, False, [[] for _ in range(8)]
        return x, y, True, parse_terrain_availability(raw)

    present = 0
    total_rects = 0
    with concurrent.futures.ThreadPoolExecutor(max_workers=16) as ex:
        for x, y, ok, levels in ex.map(one, coords):
            b = (y - y0) * w + (x - x0)
            if ok:
                flags[b] = 1
                present += 1
                bucket_rects[b] = levels
                total_rects += sum(len(r) for r in levels)

    # Pack raw binary
    offsets = []
    flat_rects = []
    for b in range(w * h):
        for li in range(8):
            offsets.append(len(flat_rects))
            flat_rects.extend(bucket_rects[b][li])
    offsets.append(len(flat_rects))

    buf = bytearray()
    buf += struct.pack("<4I", x0, y0, w, h)
    buf += struct.pack(f"<{len(flags)}I", *flags)
    buf += struct.pack(f"<{len(offsets)}I", *offsets)
    for r in flat_rects:
        buf += struct.pack("<4I", *r)
    return present, total_rects, bytes(buf)


def deflate(raw):
    c = zlib.compressobj(9, zlib.DEFLATED, -15)
    return c.compress(raw) + c.flush()


def main():
    out = pathlib.Path(__file__).resolve().parent.parent / "Santiago/Resources/Data/Map/world-index.bin"
    sections = []

    print("Crawling sb3_0...")
    n3, b3 = crawl_tileset(
        f"https://3d.geo.admin.ch/ch.swisstopo.swissbuildings3d.3d/v1/{BUILDINGS_DAY}/sb3_0/", ".b3dm", 11
    )
    p3 = deflate(b3)
    print(f"  sb3_0: {n3} tiles, raw={len(b3)}B, packed={len(p3)}B ({len(p3) / 1024:.1f}KB)")
    sections.append((1, BUILDINGS_DAY, 11, len(b3), p3))

    print("Crawling sb2_0...")
    n2, b2 = crawl_tileset(
        f"https://3d.geo.admin.ch/ch.swisstopo.swissbuildings3d.3d/v1/{BUILDINGS_DAY}/sb2_0/", ".b3dm", 9
    )
    p2 = deflate(b2)
    print(f"  sb2_0: {n2} tiles, raw={len(b2)}B, packed={len(p2)}B ({len(p2) / 1024:.1f}KB)")
    sections.append((2, BUILDINGS_DAY, 9, len(b2), p2))

    print("Crawling trees...")
    nt, bt = crawl_tileset(f"https://3d.geo.admin.ch/ch.swisstopo.vegetation.3d/v1/{TREES_DAY}/", ".i3dm", 10)
    pt = deflate(bt)
    print(f"  trees: {nt} tiles, raw={len(bt)}B, packed={len(pt)}B ({len(pt) / 1024:.1f}KB)")
    sections.append((3, TREES_DAY, 10, len(bt), pt))

    print("Fetching terrain z10 availability metadata (512 tiles)...")
    nl, nrects, bl = fetch_terrain_index()
    pl = deflate(bl)
    print(
        f"  terrain: {nl}/512 z10 tiles, {nrects} avail rects, raw={len(bl)}B, packed={len(pl)}B ({len(pl) / 1024:.1f}KB)"
    )
    sections.append((4, TERRAIN_DAY, 10, len(bl), pl))

    at = 16 + len(sections) * 24
    head = bytearray(b"SNWI" + struct.pack("<3I", 1, len(sections), 0))
    body = bytearray()
    for kind, tag, level, raw_size, packed in sections:
        head += struct.pack("<6I", kind, tag, level, raw_size, at, len(packed))
        body += packed
        at += len(packed)

    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_bytes(head + body)
    print(f"Wrote {out}: {(len(head) + len(body)) / 1024:.1f} KB total")


if __name__ == "__main__":
    main()
