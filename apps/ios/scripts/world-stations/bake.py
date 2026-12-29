#!/usr/bin/env python3
"""Bakes the stations: bake.py [name or number …] [--out file] [--jobs 2]. Without a name: all of them, into the app, if none failed and there are no fewer than before (`--fewer`: they may be). Each station's result is kept in the cache
(`baked/<key>.pickle`), so that `--write` alone puts the file together from what is there."""

import argparse, os, pickle, struct, sys, time, traceback
from pathlib import Path
import numpy as np, shapely, warnings

warnings.filterwarnings('ignore', category=RuntimeWarning)
import buildings, rasters, shape, spare, sst, ways
from catalogue import ROOT, stations
from sources import CACHE

BAKED, APP = CACHE / 'baked', ROOT / 'apps/ios/Santiago/Resources/Stations/stations.bin'
LANDMARK_OF = {}


def bake(s):
    c = rasters.crop(s['key'], rasters.area(s))
    core = shapely.union_all([p for p, under in s['platforms'] if not under])
    note = {}
    soft = (
        shape.rounded if s['kind'] != 'funicular' else list
    )  # (a funicular's platforms are slopes and stairs, with corners)
    if core.is_empty:
        core = shapely.MultiPoint([(x, y) for x, y, *_ in s['places']]).buffer(6)
    ts = shape.tracks(c, core)
    rail = shape.Rail(ts)
    pieces = [(q, under) for whole, under in s['platforms'] for q in shape.split(whole, ts)]
    pieces = list(zip(soft([q for q, _ in pieces]), [u for _, u in pieces]))
    plats = [
        p for q, under in pieces if (p := shape.platform(c, q, rail)) is not None and not (under and p['seen'] < 0.5)
    ]
    beside = []
    if not pieces and ts:
        more, beside = spare.polygons(s, core, rail)
        beside = [f for f in beside if shape.over_ground(c, f['xyz']) < shape.AIR]
        # (its platforms are where the tracks are drawn round, not the point alone)
        if more and not core.buffer(30).contains(shapely.union_all(more)):
            ts = shape.tracks(c, shapely.union_all([core, *more]))
            rail = shape.Rail(ts)
        plats = [
            p
            for q in soft([q for whole in more for q in shape.split(whole, ts)])
            if (p := shape.platform(c, q, rail)) is not None
        ]
    stairs = [shape.evened(p, rail) for p in plats]
    plats = [p for p, f in zip(plats, stairs) if f is None]
    beside += [f for f in stairs if f is not None]
    flights, lifts = ways.flights(s, c, plats, ts, rail, core)
    flights += beside
    decks = ways.decks(c, core, ts, rail)
    wells = [q['line'].buffer(q['width'] / 2 + 0.2, cap_style='flat') for q in flights] + [
        shapely.Point(l['xy']).buffer(1.7) for l in lifts
    ]
    taken = shapely.union_all(wells) if wells else shapely.Polygon()
    bs = shape.bodies(c, s['key'], plats, ts, rail, ways.glass(core))
    houses = (
        shapely.union_all([b['outline'] for b in bs if b['kind'] == 'house'])
        if any(b['kind'] == 'house' for b in bs)
        else shapely.Polygon()
    )
    for b in bs:
        b['columns'] = shape.columns(b, plats, rail, taken) if b['kind'] != 'house' else np.zeros((0, 4))
        b['mesh'] = shape.weld(b['tris'])
    bs = [b for b in bs if len(b['mesh'][1])]
    shape.under_all(bs)
    for l in lifts:
        d = rail.at(l['xy'][None])[3][0]
        l['turn'] = float(np.arctan2(d[1], d[0]))
    piers = shape.supports(c, plats, ts)
    over = shapely.union_all([b['outline'] for b in bs]).buffer(1) if bs else shapely.Polygon()
    for t in ts:
        t['wire'] = ways.is_electric(s, t)
        t['sky'] = shape.open_sky(c, t, over) if t['wire'] else []
    lifts = [l for l in lifts if not houses.contains(shapely.Point(l['xy']))]
    flights = [q for q in flights if not (houses.area and houses.contains(q['line']))]
    covers = [b['outline'] for b in bs if b['kind'] != 'house']
    things = ways.things(s, c, plats, rail, core, taken, covers)
    masts = ways.masts(s, c, core, ts, rail, plats, covers + ([houses] if houses.area else []))
    return dict(
        key=s['key'],
        name=s['name'],
        kind=s['kind'],
        tracks=ts,
        platforms=plats,
        bodies=bs,
        flights=flights,
        lifts=lifts,
        decks=decks,
        things=things,
        masts=masts,
        beds=shape.beds(ts, plats, houses),
        piers=piers,
    )


def every_point(b):
    p = (
        [t['xyz'] for t in b['tracks']]
        + [r for q in b['platforms'] for r in q['rings']]
        + [q['mesh'][0] for q in b['bodies']]
        + [q['xyz'] for q in b['flights'] + b['decks']]
    )
    return np.concatenate(p) if p else np.zeros((0, 3))


def one(s):
    f = BAKED / f"{s['key']}.pickle"
    try:
        b = bake(s)
    except Exception:
        f.unlink(missing_ok=True)  # (an older one would pass for this one)
        return s['key'], s['name'], traceback.format_exc(limit=-3)
    BAKED.mkdir(parents=True, exist_ok=True)
    t = f.with_suffix('.tmp')
    t.write_bytes(pickle.dumps(b))
    t.rename(f)
    return None


def count(f):
    return struct.unpack('<4sIII', f.read_bytes()[:16])[2] if f.exists() else 0


def put_together(out, only, fewer=False):
    """The file of the stations `only`, of what is baked. What is missing or cannot be written stops it before anything is overwritten."""
    if gone := [k for k in only if not (BAKED / f'{k}.pickle').exists()]:
        sys.exit(f'{len(gone)} stations are not baked, nothing written: {" ".join(sorted(gone)[:20])}')
    rows, hidden, day, trouble = [], {}, int(time.strftime('%Y%m%d')), []
    files = sorted(BAKED.glob('*.pickle'))
    for f in files:
        if f.stem not in only:
            continue  # (left from an older catalogue)
        b = pickle.loads(f.read_bytes())
        p = every_point(b)
        if len(p) == 0:
            continue
        near = np.concatenate([r for q in b['platforms'] for r in q['rings']]) if b['platforms'] else p
        m = (near[:, :2].min(0) + near[:, :2].max(0)) / 2
        frame = sst.Frame(*m)
        level = float(np.floor(np.median(near[:, 2])))
        try:
            raw = sst.pack(b, frame, level)
        except AssertionError as e:
            trouble.append((b['name'], str(e)))
            continue
        rows.append(
            (
                int(b['key'].split('-')[0]) * 10 + ('-' in b['key']),
                frame.lon,
                frame.lat,
                level,
                float(np.hypot(*(p[:, :2] - m).T).max()) + 10,
                float(p[:, 2].min()) - level - 6,
                float(p[:, 2].max()) - level + 9,
                raw,
            )
        )
        hidden[rows[-1][0]] = [sst.key_of(q['id']) for q in b['bodies']]
    if trouble:
        sys.exit(f'{len(trouble)} stations cannot be written, nothing written: {trouble[:12]}')
    if out == APP and len(rows) < (had := count(out)) and not fewer:
        sys.exit(f'only {len(rows)} stations, the app has {had}, nothing written (--fewer: it is meant so)')
    order = {r[0]: i for i, r in enumerate(sorted(rows, key=lambda r: r[0]))}
    ids = {k: order[u] for u, ks in hidden.items() for k in ks if k}
    n = sst.write(out, rows, list(ids.items()), day)
    print(
        len(rows),
        'stations,',
        out.stat().st_size,
        'bytes,',
        len(ids),
        'surveyed buildings of their own;',
        n // max(1, len(rows)),
        'bytes each',
    )
    return rows


if __name__ == '__main__':
    a = argparse.ArgumentParser(description=__doc__)
    a.add_argument('which', nargs='*')
    a.add_argument('--out', type=Path)
    a.add_argument('--jobs', type=int, default=2)
    a.add_argument('--write', action='store_true')
    a.add_argument('--fewer', action='store_true')
    a.add_argument('--missing', action='store_true', help='only what is not baked yet and whose data is there')
    a = a.parse_args()
    began = time.time()
    some = [s for s in stations() if not a.which or s['name'] in a.which or s['key'] in a.which]
    if a.missing:
        some = [
            s
            for s in some
            if not (BAKED / f"{s['key']}.pickle").exists()
            and (rasters.CROPS / f"{s['key']}.npz").exists()
            and (buildings.OUT / f"{s['key']}.npz").exists()
        ]
    if not a.write:
        if a.jobs > 1 and len(some) > 3:
            from multiprocessing import Pool

            with Pool(a.jobs) as pool:
                bad = [r for r in pool.imap_unordered(one, some, chunksize=4) if r]
        else:
            bad = [r for r in map(one, some) if r]
        for b in bad[:12]:
            print(*b)
        print(len(some) - len(bad), 'baked', len(bad), 'failed', round(time.time() - began), 's')
        if bad:
            sys.exit('nothing written')
    if not some:
        sys.exit('no such station')
    put_together(
        a.out or (APP if not a.which else CACHE / 'some.bin'),
        {s['key'] for s in (some if a.which else stations())},
        a.fewer,
    )
