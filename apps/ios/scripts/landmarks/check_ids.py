#!/usr/bin/env python3
"""Whether the surveyed buildings that the landmarks stand for are still in swisstopo's data under the same numbers.
Run it when swisstopo has made its buildings anew (the date in the sets' folder changes), and before a release:

    python3 apps/ios/scripts/landmarks/check_ids.py

It needs nothing but Python. Exit code 1: some number is gone. The app then hides the plain building by its place (`Footprint`), but the
model should be looked at again: a building that was surveyed anew may have changed."""

import json, math, re, struct, sys, urllib.error, urllib.request
from pathlib import Path

ROOT = 'https://3d.geo.admin.ch/ch.swisstopo.swissbuildings3d.3d/v1/'
LEVELS = {'sb3_0': 11, 'sb2_0': 9}
LIST = Path(__file__).resolve().parents[2] / 'Santiago/Resources/Landmarks/landmarks.json'


def get(url):
    with urllib.request.urlopen(urllib.request.Request(url, headers={'User-Agent': 'MapClient/1.0'}), timeout=30) as r:
        return r.read()


def sets():
    for c in json.loads(get(ROOT + 'tileset.json'))['root']['children']:
        m = re.search(r'(\w+)/tileset\.json$', c['content']['uri'])
        if m and m[1] in LEVELS:
            url = ROOT + c['content']['uri']
            yield (
                m[1],
                url[: -len('tileset.json')],
                json.loads(get(url))['root']['boundingVolume']['region'],
                LEVELS[m[1]],
            )


def names(tile):
    """The numbers in a b3dm's table: they stand before the shapes, unpacked."""
    ft, fb, bt = struct.unpack('<3I', tile[12:24])
    return set(json.loads(tile[28 + ft + fb : 28 + ft + fb + bt].rstrip(b'\0 ') or b'{}').get('gml:id', []))


def around(all_sets, known, lat, lon, reach):
    out = set()
    dy = reach / 6378137
    dx = dy / math.cos(math.radians(lat))
    x0, y0 = math.radians(lon), math.radians(lat)
    for name, base, r, level in all_sets:
        n = 1 << level
        w, h = (r[2] - r[0]) / n, (r[3] - r[1]) / n
        for x in range(int((x0 - dx - r[0]) // w), int((x0 + dx - r[0]) // w) + 1):
            for y in range(int((y0 - dy - r[1]) // h), int((y0 + dy - r[1]) // h) + 1):
                url = f'{base}{level}/{x}/{y}.b3dm'
                if url not in known:
                    try:
                        known[url] = names(get(url))
                    except urllib.error.HTTPError as e:
                        if e.code not in (403, 404):
                            raise
                        known[url] = set()
                out |= known[url]
    return out


def main():
    all_sets, known, gone = list(sets()), {}, 0
    if len(all_sets) != 2:
        sys.exit(f'{len(all_sets)} sets in the list, not 2')
    print(*(s[1] for s in all_sets), sep='\n')
    for l in json.loads(LIST.read_text())['landmarks']:
        # (a building stands in the tile of its middle, which may be a little further out)
        there = around(all_sets, known, l['lat'], l['lon'], l['reach'] + 60)
        lost = [i for i in l['replaces'] if i not in there]
        gone += len(lost)
        print(
            f"{l['id']:28}",
            f"{len(l['replaces'])} there" if not lost else f"GONE: {', '.join(lost)} (of {len(l['replaces'])})",
        )
    sys.exit(1 if gone else 0)


if __name__ == '__main__':
    main()
