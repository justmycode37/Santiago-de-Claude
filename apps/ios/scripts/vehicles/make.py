#!/usr/bin/env python3
"""Builds vehicles into the app: make.py <id or part of it> ... (none: all). Writes Resources/Vehicles/<id>.svm and, from all that are there, the list `vehicles.json`.
--fleet   only the list and the lines' table (fleet/*.json -> Resources/Vehicles/fleet.json), checked against the timetable's operators
--quick   pictures packed fast and roughly, to look at
--jobs N  so many at a time (default 1: the Mac is shared)"""

import argparse, importlib, json, struct, sys, time
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

HERE = Path(__file__).resolve().parent
OUT = HERE.parents[1] / 'Santiago/Resources/Vehicles'
sys.path.insert(0, str(HERE))
NEAR, MIDDLE = 3000, 520


def load(only=None):
    from kit import REGISTRY

    for f in sorted((HERE / 'models').glob('*.py')):
        if f.stem.startswith('_') or only and not only(f):
            continue
        try:
            importlib.import_module('models.' + f.stem)
        except Exception as e:
            print(f'(models/{f.name} is left out: {type(e).__name__}: {e})', file=sys.stderr)
    return REGISTRY


def build(id, quick=False):
    from kit import Vehicle, svm

    t = time.time()
    f, k = load()[id]
    v = Vehicle(id, **k)
    f(v)
    path = OUT / f'{id}.svm'
    pages, note = svm.write(v, path, 10.0 if quick else 60.0)
    lines = [f'{id}: {len(pages)} page(s), {path.stat().st_size // 1024} kB, {time.time() - t:.0f} s']
    for name, (a, b) in note:
        lines.append(f'  {name:12} {a:5} / {b:4} triangles' + ('  TOO MANY' if a > NEAR or b > MIDDLE else ''))
    return '\n'.join(lines)


def head(p):
    d = p.read_bytes()
    (n,) = struct.unpack_from('<I', d, 4)
    return json.loads(d[8 : 8 + n])


def index():
    """The cars of all files, in an order that only grows with what is added: the app knows their sizes without opening a file."""
    cars = []
    for p in sorted(OUT.glob('*.svm')):
        h = head(p)
        cars += [
            {
                'id': f"{h['id']}/{c['name']}",
                'length': c['length'],
                'width': c['width'],
                'height': c['height'],
                'cabs': c['cabs'],
                'doors': c['doors'],
                'tone': c.get('tone', 'c8cacc'),
                'join': c['join'],
                'bogies': c.get('bogies', []),
                'shared': c.get('shared', [0, 0]),
            }
            for c in h['cars']
        ]
    return cars


def lists(cars):
    """Both lists, one right after the other: the lines' table names the cars by their number."""
    import fleet_table

    new = OUT / 'fleet.new'
    code = fleet_table.make(cars, new)
    (OUT / 'vehicles.json').write_text(
        '{"cars":[\n'
        + ',\n'.join(
            json.dumps({k: v for k, v in c.items() if k not in ('bogies', 'shared')}, separators=(',', ':'))
            for c in cars
        )
        + '\n]}\n'
    )
    new.rename(OUT / 'fleet.json')
    return code


if __name__ == '__main__':
    a = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    a.add_argument('ids', nargs='*')
    a.add_argument('--fleet', action='store_true')
    a.add_argument('--quick', action='store_true')
    a.add_argument('--jobs', type=int, default=1)
    q = a.parse_args()
    OUT.mkdir(exist_ok=True, parents=True)
    bad = False
    from kit.turn import again, wait

    wait()
    if not q.fleet:
        ids = [i for i in load() if not q.ids or any(w in i for w in q.ids)]
        if not ids:
            sys.exit('no such vehicle')
        if q.jobs == 1:
            for n, i in enumerate(ids):
                if n:
                    again()
                print(build(i, q.quick), flush=True)
        else:
            with ProcessPoolExecutor(q.jobs) as pool:
                for s in pool.map(build, ids, [q.quick] * len(ids)):
                    print(s, flush=True)
    cars = index()
    print(f'{len(cars)} cars in all, {sum(p.stat().st_size for p in OUT.glob("*.svm")) / 1e6:.1f} MB')
    sys.exit(lists(cars))
