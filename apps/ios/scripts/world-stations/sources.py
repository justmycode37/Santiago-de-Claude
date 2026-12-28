#!/usr/bin/env python3
"""Fetches the open data the stations are baked from into ~/Library/Caches/santiago-stations/src/.

sources.py tlm | sbb | osm     (each by itself; what is there already stays, --again fetches anew)

tlm  swissTLM3D: railways, stops, platforms and other railway structures. Only these members of the 3.6 GB archive, by range requests.
sbb  data.sbb.ch: kerbs with their heights, platforms, clocks, sector signs, ticket machines, waiting rooms, furniture; ATLAS' stop edges
osm  OpenStreetMap (Geofabrik's Switzerland): what lies round a railway stop, kept as one small file; the extract is deleted again
"""

import json, struct, sys, urllib.request, zlib
from pathlib import Path

CACHE = Path.home() / 'Library/Caches/santiago-stations'
SRC = CACHE / 'src'
AGENT = {'User-Agent': 'curl/8'}
TLM = 'https://data.geo.admin.ch/ch.swisstopo.swisstlm3d/swisstlm3d_2026-02/swisstlm3d_2026-02_2056_5728.shp.zip'
SBB = 'https://data.sbb.ch/api/explore/v2.1/catalog/datasets/{}/exports/csv?delimiter=%3B'
OSM = 'https://download.geofabrik.de/europe/switzerland-latest.osm.pbf'
LAYERS = ('TLM_EISENBAHN', 'TLM_HALTESTELLE', 'TLM_UEBRIGE_BAHN', 'TLM_VERKEHRSBAUTE_PLY', 'TLM_VERKEHRSBAUTE_LIN')
SETS = (
    '21196_behig-haltekantepunkt',
    'haltestelle-haltekante',
    'perronoberflache',
    'perron',
    'haltestelle-wartehallen',
    'mobiliar-im-bahnhof',
    'haltestelle-uhr',
    'sektortafel',
    'billetautomat',
    'haltestelle-visuell-taktile-sicherheitslinie',
)


def get(url, first=None, last=None):
    h = dict(AGENT, **({'Range': f'bytes={first}-{last}'} if first is not None else {}))
    with urllib.request.urlopen(urllib.request.Request(url, headers=h), timeout=120) as r:
        return r.read()


def members(url):
    """The table at the end of a zip archive: {name: (method, packed size, where its header begins)}."""
    with urllib.request.urlopen(urllib.request.Request(url, headers=AGENT, method='HEAD'), timeout=60) as r:
        n = int(r.headers['Content-Length'])
    tail = get(url, n - 70000, n - 1)
    i = tail.rfind(b'PK\5\6')
    size, at = struct.unpack('<II', tail[i + 12 : i + 20])
    if 0xFFFFFFFF in (size, at):
        j = tail.rfind(b'PK\6\6')
        size, at = struct.unpack('<QQ', tail[j + 40 : j + 56])
    table, p, out = get(url, at, at + size - 1), 0, {}
    while table[p : p + 4] == b'PK\1\2':
        method, packed, (nl, el, kl), where = (
            struct.unpack('<H', table[p + 10 : p + 12])[0],
            struct.unpack('<I', table[p + 20 : p + 24])[0],
            struct.unpack('<HHH', table[p + 28 : p + 34]),
            struct.unpack('<I', table[p + 42 : p + 46])[0],
        )
        out[table[p + 46 : p + 46 + nl].decode()] = (method, packed, where)
        p += 46 + nl + el + kl
    return out


def member(url, m):
    method, packed, where = m
    head = get(url, where, where + 29)
    skip = 30 + sum(struct.unpack('<HH', head[26:30]))
    raw = get(url, where + skip, where + skip + packed - 1) if packed else b''
    return zlib.decompress(raw, -15) if method == 8 else raw


def tlm(again):
    to = SRC / 'tlm'
    to.mkdir(parents=True, exist_ok=True)
    table = None
    for layer in LAYERS:
        for ext in ('shp', 'shx', 'dbf', 'prj', 'cpg'):
            f = to / f'{layer}.{ext}'
            if f.exists() and not again:
                continue
            table = table or members(TLM)
            name = next((k for k in table if k.lower().endswith(f'swisstlm3d_{layer}.{ext}'.lower())), None)
            if name:
                f.write_bytes(member(TLM, table[name]))
                print(f.name, f.stat().st_size, flush=True)


def sbb(again):
    to = SRC / 'sbb'
    to.mkdir(parents=True, exist_ok=True)
    for s in SETS:
        f = to / f'{s}.csv'
        if f.exists() and not again:
            continue
        f.write_bytes(get(SBB.format(s)))
        print(f.name, f.stat().st_size, flush=True)


if __name__ == '__main__':
    what, again = [a for a in sys.argv[1:] if not a.startswith('-')], '--again' in sys.argv
    if not what:
        sys.exit(__doc__)
    for w in what:
        if w == 'osm':
            from osm import fetch

            fetch(again)
        else:
            {'tlm': tlm, 'sbb': sbb}[w](again)
