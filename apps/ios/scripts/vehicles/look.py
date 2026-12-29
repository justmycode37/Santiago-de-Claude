#!/usr/bin/env python3
"""Draws vehicles as the app does: look.py <formation, or a list of cars like "sbb-rabe511/end< sbb-rabe511/mid sbb-rabe511/end"> [more ...] --out picture.png
Without more: a sheet of one formation: its front and its rear from near, its side, its roofs, and as the map shows it at zoom 19, 17.5 and 16, light and dark.
--row     several formations beside each other, from the map's usual camera: do they belong together?
--slope P the track climbs by P in a hundred, seen from the side
--side    only the sides, long and large (all cars, in rows of 80 m)
--level N 0 the near shapes, 1 the middle ones, 2 the far box (else: what the app would take)"""

import argparse, hashlib, json, math, re, subprocess, sys, tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
APP = HERE.parents[1] / 'Santiago'
OUT = APP / 'Resources/Vehicles'
SOURCES = [
    HERE / 'look.swift',
    APP / 'World/Render/WorldShaders.swift',
    APP / 'World/Traffic/TrafficShader.swift',
    APP / 'World/Traffic/ModelShader.swift',
    APP / 'World/Model/VehicleModel.swift',
]


def tool():
    key = hashlib.sha1(b''.join(p.read_bytes() for p in SOURCES)).hexdigest()[:12]
    exe = Path.home() / f'Library/Caches/santiago-vehicles/look-{key}'
    if not exe.exists():
        exe.parent.mkdir(parents=True, exist_ok=True)
        part = exe.with_suffix(f'.{hashlib.sha1(str(HERE).encode()).hexdigest()[:6]}')
        r = subprocess.run(
            [
                'swiftc',
                '-Onone',
                '-swift-version',
                '5',
                '-parse-as-library',
                '-default-isolation',
                'MainActor',
                '-o',
                str(part),
                *map(str, SOURCES),
            ],
            capture_output=True,
            text=True,
        )
        if r.returncode:
            sys.exit(r.stderr)
        part.rename(exe)
    return exe


def cars(what, table, sizes):
    if what in table['formations']:
        f = table['formations'][what]
        names = list(sizes)
        return [(names[c], bool(t)) for c, t in f['cars']], f['gap'], f['cabs']
    out = []
    for s in what.split():
        m = re.fullmatch(r'([\w./-]+?)(<?)(?:\*(\d+))?', s)
        if not m or m[1] not in sizes:
            sys.exit(f'no formation or car "{s}"; there are: ' + ' '.join(sorted(table['formations']))[:3000])
        out += [(m[1], bool(m[2]))] * int(m[3] or 1)
    return out, 0.6, 2


def main():
    a = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    a.add_argument('what', nargs='+')
    a.add_argument('--out', required=True)
    a.add_argument('--row', action='store_true')
    a.add_argument('--side', action='store_true')
    a.add_argument('--slope', type=float, default=0)
    a.add_argument('--level', type=int, default=-1)
    a.add_argument('--dark', action='store_true')
    q = a.parse_args()
    sys.path.insert(0, str(HERE))
    from kit.turn import wait

    wait()
    sizes = {c['id']: c for c in json.loads((OUT / 'vehicles.json').read_text())['cars']}
    table = json.loads((OUT / 'fleet.json').read_text()) if (OUT / 'fleet.json').exists() else {'formations': {}}
    coaches, rows, cabs = [], [], 2
    for i, w in enumerate(q.what):
        list_, gap, cabs = cars(w, table, sizes)
        x = 0
        tall = max(sizes[c]['height'] for c, _ in list_)
        rows.append([-i * 5.0, 0, tall, 0])
        for k, (c, t) in enumerate(list_):
            # (nobody walks through a cab into the next train: nothing joins them)
            after = list_[k + 1] if k + 1 < len(list_) else None
            joined = bool(after) and not sizes[c]['cabs'][not t] and not sizes[after[0]]['cabs'][after[1]]
            coaches.append(
                {'file': c.split('/')[0], 'name': c.split('/')[1], 'turned': t, 'joined': joined, 'x': x, 'y': -i * 5.0}
            )
            x += sizes[c]['length'] + gap
        rows[-1][1] = x - gap
        rows[-1][3] = sizes[list_[-1][0]]['length']
    # (all fronts side by side: a tram beside a train of 400 m is to be seen, too)
    longest = max(r[1] for r in rows)
    for c in coaches:
        c['x'] += longest - rows[round(-c['y'] / 5.0)][1]
    for r in rows:
        r[1] = longest
    # (a slope: along it as far as before, its lower end on the ground)
    if q.slope:
        k = math.hypot(1, q.slope / 100)
        [
            c.update(z=c['x'] * q.slope / 100 / k + 0.02, x=longest + (c['x'] - longest) / k, rise=q.slope / 100)
            for c in coaches
        ]
    L, H, first = rows[0][1], rows[0][2], rows[0][3]
    V = []

    def view(box, eye, at, degrees=30, dark=q.dark, level=q.level):
        V.append(
            {
                'box': list(map(int, box)),
                'eye': list(map(float, eye)),
                'at': list(map(float, at)),
                'degrees': degrees,
                'dark': dark,
                'level': level,
            }
        )

    def flat(box, x0, x1, dark=q.dark, top=False, y=0.0):
        """Straight on, from so far away that nothing converges."""
        w = x1 - x0
        h = w * box[3] / box[2]
        d = 900.0
        deg = math.degrees(2 * math.atan(h / 2 / d))
        m = (x0 + x1) / 2
        view(
            box,
            (m, -d, H * 0.47) if not top else (m, y - 0.001, d),
            (m, 0, H * 0.47) if not top else (m, y, 0),
            deg,
            dark,
            q.level if q.level >= 0 else 0,
        )

    def map_(box, at, zoom, dark, bearing=35):
        """The map's camera, tilted by 60 degrees; `zoom` as the app counts, 3 pixels a point."""
        px = 512 * 2**zoom / (40075016.7 * math.cos(math.radians(46.9))) * 3
        deg = 36.87
        d = box[3] / 2 / math.tan(math.radians(deg / 2)) / px
        b = math.radians(bearing)
        s, c = math.sin(math.radians(60)), math.cos(math.radians(60))
        view(box, (at[0] + d * s * math.sin(b), at[1] - d * s * math.cos(b), d * c), (*at, 0), deg, dark)

    if q.slope:
        run = L / math.hypot(1, q.slope / 100)
        w = min(run, 60) + 4
        up = w * q.slope / 100 + H + 3
        size = (1800, int(1800 * up / w))
        d = 900.0
        m = L + 2 - w / 2
        z = (m - L + run) * q.slope / 100 + H / 2
        view(
            (0, 0, *size),
            (m, -d, z),
            (m, 0, z),
            math.degrees(2 * math.atan(up / 2 / d)),
            q.dark,
            q.level if q.level >= 0 else 0,
        )
    elif q.side:
        W, n = 2400, math.ceil(L / 80)
        wide = min(L + 1, 80)
        h = int(W / wide * (H + 1.4))
        size = (W, h * n)
        for i in range(n):
            flat((0, i * h, W, h), i * wide - 0.5, (i + 1) * wide - 0.5)
    elif q.row or len(q.what) > 1:
        size = (1800, 1500)
        m = -(len(rows) - 1) * 2.5
        far = max(26, len(rows) * 6.5)
        at = (longest - min(longest / 2, far * 0.5), m, 1.5)
        for k, dark in enumerate((False, True)):
            view((0, k * 750, 1800, 750), (at[0] + far * 1.1, m - far * 1.5, far * 1.0), at, 30, dark)
    else:
        size = (1800, 2010)
        near = max(5.0, min(first * 0.62, 9.5, H * 2.6))
        back = min(near, L)
        view((0, 0, 900, 560), (L + near * 0.95, -near * 1.05, H * 1.15), (L - near * 0.42, 0, H * 0.42), 36)
        view((900, 0, 900, 560), (-back * 0.95, -back * 1.15, H * 2.0), (back * 0.36, 0, H * 0.4), 34)
        s = min(max(L + 1, 28), 56)
        h = 1800 / s * (H + 1.6)
        h = int(min(h, 380))
        flat((0, 560, 1800, h), L + 0.6 - s, L + 0.6)
        r = int(min(200, 1800 / s * 4.4))
        flat((0, 560 + h, 1800, r), L + 0.6 - s, L + 0.6, top=True)
        y = 560 + h + r
        hh = (2010 - y) // 2
        for k, dark in enumerate((False, True)):
            for i, z in enumerate((19, 17.5, 16)):
                map_((i * 600, y + k * hh, 600, hh), (L - min(L / 2, (6, 18, 60)[i]), 0), z, dark)
    out = Path(q.out).resolve()
    out.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile('w', suffix='.json') as f:
        json.dump(
            {
                'folder': str(OUT),
                'coaches': coaches,
                'views': V,
                'width': size[0],
                'height': size[1],
                'out': str(out),
                'cabRear': cabs == 2,
            },
            f,
        )
        f.flush()
        r = subprocess.run([str(tool()), f.name], capture_output=True, text=True)
    if r.returncode:
        sys.exit(r.stderr or f'look failed: {r.returncode}')
    print(out)


main()
