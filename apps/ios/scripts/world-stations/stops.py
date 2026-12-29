"""What OpenStreetMap knows of the stops of trams, buses and boats: their platforms, shelters, benches, machines, piers. `python stops.py fetch` reads the country's file once,
`python stops.py bake` makes `Resources/Stations/stops.bin` of it: the stations' own format, by squares of 640 m, heights counted from the land, which the app lays them on."""

import collections, json, sys, time
import numpy as np, shapely
from shapely import STRtree
from sources import SRC
import osm

OUT = SRC / 'stops.json'
KEYS = osm.KEYS + (
    'shelter_type',
    'kerb',
    'tactile_paving',
    'man_made',
    'floating',
    'highway',
    'colour',
    'lit',
    'bin',
    'shelter',
    'departures_board',
    'passenger_information_display',
    'uic_ref',
    'network',
    'trolleybus',
    'light_rail',
    'boat',
)
# (what a stop is made of anywhere, and what counts only beside one)
OWN = [
    ('highway', 'bus_stop'),
    ('highway', 'platform'),
    ('public_transport', 'platform'),
    ('railway', 'platform'),
    ('railway', 'tram_stop'),
    ('amenity', 'ferry_terminal'),
    ('man_made', 'pier'),
]
BESIDE = [('amenity', 'shelter'), ('amenity', 'bench'), ('amenity', 'vending_machine'), ('building', 'roof')]


ROADS = {
    'motorway_link',
    'trunk',
    'trunk_link',
    'primary',
    'primary_link',
    'secondary',
    'secondary_link',
    'tertiary',
    'tertiary_link',
    'unclassified',
    'residential',
    'living_street',
    'service',
    'pedestrian',
    'busway',
    'bus_guideway',
    'road',
}


def fetch():
    """Two walks through the file: what a stop is made of, then the streets and tram tracks right beside them (they say which way a stop looks)."""
    import osmium
    from catalogue import to_lv95

    osm.download()
    keep, nodes, ways, streets = (lambda t: {k: t[k] for k in KEYS if k in t}), [], [], []
    square = lambda lon, lat: (int(lon * 2500), int(lat * 3700))
    near = set()  # (30 m each way)

    def mark(lon, lat):
        a, b = square(lon, lat)
        near.update((a + i, b + j) for i in (-1, 0, 1) for j in (-1, 0, 1))

    lines = lambda o: [(n.lon, n.lat) for n in o.nodes if n.location.valid()]
    for o in (
        osmium.FileProcessor(str(osm.RAW), osmium.osm.NODE | osmium.osm.WAY)
        .with_locations('sparse_mem_array')
        .with_filter(osmium.filter.TagFilter(*OWN, *BESIDE))
    ):
        t = keep(o.tags)
        own = any(t.get(k) == v for k, v in OWN)
        if o.is_node():
            nodes.append((o.id, [(o.location.lon, o.location.lat)], t, own))
            if own:
                mark(o.location.lon, o.location.lat)
        elif len(p := lines(o)) > 1:
            own = own and t.get('man_made') != 'pier'
            ways.append((o.id, p, t, own))
            if own:
                [mark(*q) for q in p]
    there = lambda p: any(square(*q) in near for q in p)
    for o in (
        osmium.FileProcessor(str(osm.RAW), osmium.osm.NODE | osmium.osm.WAY)
        .with_locations('sparse_mem_array')
        .with_filter(osmium.filter.EntityFilter(osmium.osm.WAY))
        .with_filter(osmium.filter.KeyFilter('highway', 'railway'))
    ):
        k = o.tags.get('highway') or o.tags.get('railway')
        if (k in ROADS or k == 'tram') and there(p := lines(o)):
            streets.append(
                (
                    o.id,
                    p,
                    {
                        'kind': k,
                        **{
                            x: o.tags[x]
                            for x in ('oneway', 'lanes', 'width', 'bridge', 'tunnel', 'layer')
                            if x in o.tags
                        },
                    },
                )
            )

    def flat(p):
        return np.round(np.column_stack(to_lv95([q[0] for q in p], [q[1] for q in p])), 2).tolist()

    out = {
        'nodes': [[i, *flat(p)[0], t] for i, p, t, own in nodes if own or there(p)],
        'ways': [[i, flat(p), t] for i, p, t, own in ways if own or there(p)],
        'streets': [[i, flat(p), t] for i, p, t in streets],
    }
    OUT.write_text(json.dumps(out, ensure_ascii=False, separators=(',', ':')))
    print(*(f'{len(v)} {k}' for k, v in out.items()), OUT.stat().st_size, 'bytes')
    osm.RAW.unlink()


CELL, POLE, BENCH, SHELTER, MACHINE = 640.0, 8, 5, 6, 4


def shape_of(p, t):
    """A platform's outline: an area's own; a line's, as wide as it says, else 1.8 m, away from the street (`side`)."""
    if len(p) > 3 and p[0] == p[-1]:
        q = shapely.make_valid(shapely.Polygon(p))
        q = max(shapely.get_parts(q), key=lambda g: g.area) if not q.is_empty else q
        return q if q.geom_type == 'Polygon' and q.area > 1.5 else None
    return None


def single(q):
    """The largest part of what may have come apart."""
    return (
        max((g for g in shapely.get_parts(q) if g.geom_type == 'Polygon'), key=lambda g: g.area)
        if q.geom_type != 'Polygon'
        else q
    )


def number(v, other):
    try:
        return float(str(v).replace('m', '').replace(',', '.'))
    except ValueError:
        return other


def whole(edges, way, far, share=0.25):
    """A platform's side has the line all along or not at all: all along where a street or track is known beside a quarter of it.
    A side goes on over a bend of less than 40°; the short pieces of a round corner between two sides belong to none."""
    long = np.flatnonzero(far >= 1.0)
    if len(long) < 2:
        return edges
    n, out, angle = len(edges), np.zeros(len(edges), bool), np.arctan2(way[:, 1], way[:, 0])
    after = np.roll(long, -1)
    goes = np.abs((angle[after] - angle[long] + np.pi) % (2 * np.pi) - np.pi) < 0.7
    first = int(np.flatnonzero(~goes)[0]) + 1 if not goes.all() else 0
    sides = [[]]
    for k in range(len(long)):
        k = (first + k) % len(long)
        i = int(long[k])
        sides[-1].append(i)
        if not goes[k]:
            sides.append([])
            continue
        i = (i + 1) % n
        while i != after[k]:
            sides[-1].append(i)
            i = (i + 1) % n
    for q in sides:
        if q and far[q][edges[q]].sum() >= share * far[q].sum():
            out[q] = True
    return out


def things_of(d):
    """({platforms}, {roofs}, {things}, {decks}) of the whole country, LV95, heights over the land."""
    from catalogue import stations
    import shape

    rail = shapely.union_all([q for s in stations() for q, _ in s['platforms']]).buffer(1.5)
    shapely.prepare(rail)
    line = [shapely.LineString(p) for _, p, t in d['streets'] if len(p) > 1]
    about = [t for _, p, t in d['streets'] if len(p) > 1]
    tree = STRtree(line)
    half = [
        1.3 if t['kind'] == 'tram' else min(12, number(t.get('width'), max(1, number(t.get('lanes'), 2)) * 3.1)) / 2
        for t in about
    ]

    def street(q, reach=16.0):
        """(where the nearest street or tram track passes, its direction, the way from it to `q`)"""
        g = shapely.Point(q)
        best = None
        for k in tree.query(g, predicate='dwithin', distance=reach):
            if about[k]['kind'] == 'pedestrian':
                continue
            far = line[k].distance(g) - half[k]
            if best is None or far < best[0]:
                best = (far, k)
        if best is None:
            return None
        l = line[best[1]]
        a = l.project(g)
        at = np.array(l.interpolate(a).coords[0])
        u = np.array(l.interpolate(min(l.length, a + 2)).coords[0]) - np.array(l.interpolate(max(0, a - 2)).coords[0])
        u /= max(1e-6, np.hypot(*u))
        w = np.array([-u[1], u[0]])
        w = w if (np.asarray(q) - at) @ w >= 0 else -w
        return at, u, w, half[best[1]], about[best[1]]['kind']

    is_stop = lambda t: 'platform' in (t.get('public_transport'), t.get('highway'), t.get('railway'))
    trains = lambda t: (
        t.get('train') == 'yes'
        or t.get('tunnel') in ('yes', 'building_passage')
        or t.get('indoor') == 'yes'
        or number(t.get('layer', 0), 0) < 0
        or number(t.get('level', 0), 0) < 0
    )
    plats, tags = [], []
    for _, p, t in d['ways']:
        if not is_stop(t) or trains(t):
            continue
        q = shape_of(p, t)
        if q is None and len(p) > 1:
            l = shapely.LineString(p)
            m = np.array(l.interpolate(0.5, normalized=True).coords[0])
            s = street(m)
            wide = float(np.clip(number(t.get('width'), 1.8), 1.2, 6))
            if l.length < 2:
                continue
            e = np.array(p[-1]) - np.array(p[0])
            left = np.array([-e[1], e[0]])
            side = 1 if s is None or left @ s[2] >= 0 else -1
            q = l.buffer(side * wide, single_sided=True, join_style='mitre')
            if q.is_empty:
                continue
            q = max(shapely.get_parts(q), key=lambda g: g.area)
        if (
            q is None
            or q.geom_type != 'Polygon'
            or shapely.simplify(q, 0.05).area < 1.5
            or q.area > 6000
            or q.intersection(rail).area > 0.3 * q.area
        ):
            continue
        plats.append(single(shapely.simplify(q, 0.05)))
        tags.append(t)
    # (one drawn as an area and as a line is one)
    order = np.argsort([-q.area for q in plats])
    t2 = STRtree(plats)
    gone = set()
    for k in order:
        if k in gone:
            continue
        for j in t2.query(plats[k], predicate='intersects'):
            if (
                j != k
                and j not in gone
                and plats[j].area <= plats[k].area
                and plats[j].intersection(plats[k]).area > 0.35 * plats[j].area
            ):
                gone.add(j)
    keep = [k for k in range(len(plats)) if k not in gone]
    plats, tags = [plats[k] for k in keep], [tags[k] for k in keep]
    plats = shape.rounded(plats, 1.0)
    P, B, T, D = [], [], [], []
    for q, t in zip(plats, tags):
        tram, boat = t.get('tram') == 'yes' or t.get('railway') == 'platform', t.get('ferry') == 'yes'
        h = 0.27 if tram else 0.5 if boat else 0.1 if t.get('kerb') in ('no', 'lowered', 'flush') else 0.16
        q = shape.dense(q)
        rings = [
            np.column_stack([c := shapely.get_coordinates(r)[:-1], np.full(len(c), h)])
            for r in (q.exterior, *q.interiors)
        ]
        c = rings[0][:, :2]
        way = np.roll(c, -1, 0) - c
        far = np.hypot(*way.T)
        mid = c + way / 2
        edges = np.zeros(len(c), bool)
        for i in np.flatnonzero(far > 1.5):
            # (any street or track along it, not only the nearest: another may cross there)
            g = shapely.Point(mid[i])
            for k in tree.query(g, predicate='dwithin', distance=8.0):
                l = line[k]
                a = l.project(g)
                at = np.array(l.interpolate(a).coords[0])
                u = np.array(l.interpolate(min(l.length, a + 2)).coords[0]) - np.array(
                    l.interpolate(max(0, a - 2)).coords[0]
                )
                u /= max(1e-6, np.hypot(*u))
                if (
                    abs(way[i] / far[i] @ u) > 0.9
                    and np.hypot(*(mid[i] - at)) < half[k] + 2.2
                    and not shapely.LineString([at, mid[i]]).crosses(q)
                ):
                    edges[i] = True
                    break
        edges = whole(edges, way, far)
        # (the white line along the kerb: on tram platforms, and where there is one for the blind)
        mark = tram or t.get('tactile_paving') == 'yes'
        P.append(
            dict(
                poly=q,
                rings=rings,
                edges=[edges & mark] + [np.zeros(len(r), bool) for r in rings[1:]],
                over=h,
                deep=h + (1.6 if boat else 0.06),
            )
        )
    solid = STRtree(plats) if plats else None

    def top(q):
        k = solid.query(shapely.Point(q), predicate='dwithin', distance=0.15)
        return P[k[0]]['over'] if len(k) else 0.0

    def put(kind, q, facing, text='', size=0.0):
        if not rail.contains(shapely.Point(q)):
            T.append((kind, float(q[0]), float(q[1]), top(q), float(np.arctan2(facing[1], facing[0])), text, size))

    # Shelters: with their own outline where they have one, open to the street.
    placed = []
    for _, p, t in d['ways']:
        if (
            t.get('amenity') != 'shelter'
            or t.get('shelter_type', 'public_transport') != 'public_transport'
            or len(p) < 2
        ):
            continue
        r = shapely.minimum_rotated_rectangle(shapely.MultiPoint(p))
        if r.geom_type != 'Polygon':
            continue
        c = shapely.get_coordinates(r)[:4]
        e = np.diff(c[:3], axis=0)
        l = np.hypot(*e.T)
        k = int(l.argmax())
        long, wide = float(l[k]), float(l[1 - k])
        m = c.mean(0)
        if long < 1.2 or long > 60 or rail.contains(shapely.Point(m)):
            continue
        # (larger ones that are buildings are in the survey: the houses draw them)
        if t.get('building') and long * wide > 25:
            placed.append(m)
            continue
        s = street(m, 25.0)
        n = e[1 - k] / max(1e-6, l[1 - k])
        n = -n if s is not None and n @ (s[0] - m) < 0 else n
        placed.append(m)
        if long <= 14 and wide <= 3.2:
            put(SHELTER, m, n, '', long)
            continue
        q = shapely.Polygon(p) if len(p) > 3 else r
        q = q if q.is_valid and q.geom_type == 'Polygon' else r
        B.append(roof(shape.rounded([q], 0.8)[0], top(m)))
    points = [(np.array(x[1:3]), x[3]) for x in d['nodes']]
    for q, t in points:
        if t.get('amenity') == 'shelter' and t.get('shelter_type', 'public_transport') == 'public_transport':
            s = street(q)
            placed.append(q)
            put(SHELTER, q, -s[2] if s else (0, 1), '', 4.0)
    near = lambda q, list, r: len(list) and np.hypot(*(np.asarray(list) - q).T).min() < r
    from scipy.spatial import cKDTree

    had = cKDTree(np.array(placed))
    poles = []
    for q, t in points:
        if (
            not (t.get('highway') == 'bus_stop' or t.get('public_transport') == 'platform')
            or t.get('public_transport') == 'stop_position'
            or trains(t)
        ):
            continue
        s = street(q)
        # (drawn in the street itself: it stands at its edge)
        if s is not None and (q - s[0]) @ s[2] < s[3] + 0.4:
            q = s[0] + s[2] * (s[3] + 0.6)
        poles.append(q)
        face = s[1] if s else np.array([1.0, 0])
        put(POLE, q, face, t.get('local_ref', '')[:3] if len(t.get('local_ref', '')) < 4 else '')
        if s is None:
            continue
        if t.get('shelter') == 'yes' and had.query(q)[0] > 18:
            put(SHELTER, q + s[1] * 3.4 + s[2] * 1.3, -s[2], '', 3.6)
        elif t.get('bench') == 'yes' and t.get('shelter') != 'yes':
            put(BENCH, q + s[1] * 2.2 + s[2] * 0.6, -s[2])
    # Benches and machines in sight of a stop.
    around = cKDTree(np.array(poles + [np.array(q.centroid.coords[0]) for q in plats]))
    for q, t in points:
        k = (
            BENCH
            if t.get('amenity') == 'bench'
            else MACHINE
            if t.get('amenity') == 'vending_machine' and 'ticket' in t.get('vending', '')
            else None
        )
        if k is None or around.query(q)[0] > 14:
            continue
        s = street(q)
        put(k, q, -s[2] if s else (0, 1))
    # Landing stages: where a boat stops, out over the water.
    boats = [
        np.array(x[1:3]) for x in d['nodes'] if x[3].get('amenity') == 'ferry_terminal' or x[3].get('ferry') == 'yes'
    ]
    boats = cKDTree(np.array(boats)) if boats else None
    for _, p, t in d['ways']:
        if t.get('man_made') != 'pier' or boats is None or len(p) < 2 or boats.query(np.array(p))[0].min() > 25:
            continue
        q = shape_of(p, t)
        q = q if q is not None and shapely.simplify(q, 0.05).area > 1 else None
        if q is not None:
            q = shape.dense(shape.rounded([single(shapely.simplify(q, 0.05))], 0.8)[0])
            P.append(
                dict(
                    poly=q,
                    rings=[
                        np.column_stack([c := shapely.get_coordinates(r)[:-1], np.full(len(c), 0.9)])
                        for r in (q.exterior, *q.interiors)
                    ],
                    edges=[np.zeros(len(r.coords) - 1, bool) for r in (q.exterior, *q.interiors)],
                    over=0.9,
                    deep=2.6,
                )
            )
        else:
            c = shapely.get_coordinates(shapely.segmentize(shapely.LineString(p), 10.0))
            D.append(
                dict(
                    xyz=np.column_stack([c, np.full(len(c), 0.9)]),
                    width=float(np.clip(number(t.get('width'), 2.2), 1.2, 6)),
                    covered=False,
                )
            )
    return P, B, T, D


def roof(q, h, up=2.7, thick=0.16):
    """A roof on columns over an outline."""
    import mapbox_earcut

    q = single(shapely.simplify(shapely.force_2d(q), 0.05))
    c = shapely.get_coordinates(q.exterior)[:-1]
    n = len(c)
    t = mapbox_earcut.triangulate_float64(c, np.array([n], np.uint32)).reshape(-1, 3)
    v = np.vstack([np.column_stack([c, np.full(n, h + up)]), np.column_stack([c, np.full(n, h + up + thick)])])
    i = np.arange(n)
    j = (i + 1) % n
    r = shapely.get_coordinates(shapely.minimum_rotated_rectangle(q.buffer(-0.4) if q.buffer(-0.4).area > 1 else q))[:4]
    e = np.diff(np.vstack([r, r[:1]]), axis=0)
    l = np.hypot(*e.T)
    k = int(l.argmax())
    n2 = max(1, int(round(l[k] / 5)))
    feet = [
        r[k] + e[k] * a / n2 + e[(k + 1) % 4] * b
        for a in range(n2 + 1)
        for b in ((0.5,) if l[(k + 1) % 4] < 3 else (0, 1))
    ]
    feet = np.array([f for f in feet if q.buffer(0.1).contains(shapely.Point(f))]).reshape(-1, 2)
    return dict(
        id='',
        kind='roof',
        outline=q,
        mesh=(v, np.vstack([t[:, ::-1], t + n, np.column_stack([i, j, j + n]), np.column_stack([i, j + n, i + n])])),
        columns=np.column_stack([feet, np.full(len(feet), h), np.full(len(feet), h + up)]),
    )


def bake():
    import sst
    from catalogue import ROOT

    began = time.time()
    P, B, T, D = things_of(json.loads(OUT.read_text()))
    cells = collections.defaultdict(
        lambda: dict(
            name='',
            tracks=[],
            platforms=[],
            bodies=[],
            flights=[],
            lifts=[],
            decks=[],
            masts=[],
            things=[],
            beds=[],
            piers=[],
        )
    )

    def of(q):
        return cells[int(q[0] // CELL), int(q[1] // CELL)]

    for p in P:
        of(p['rings'][0].mean(0))['platforms'].append(p)
    for b in B:
        of(b['mesh'][0].mean(0))['bodies'].append(b)
    for t in T:
        of(t[1:3])['things'].append(t)
    for l in D:
        of(l['xyz'].mean(0))['decks'].append(l)
    rows = []
    for (a, b), s in sorted(cells.items()):
        m = ((a + 0.5) * CELL, (b + 0.5) * CELL)
        f = sst.Frame(*m)
        p = np.concatenate(
            [r for q in s['platforms'] for r in q['rings']]
            + [q['mesh'][0] for q in s['bodies']]
            + [l['xyz'] for l in s['decks']]
            + [np.array([t[1:4] for t in s['things']]).reshape(-1, 3)]
        )
        rows.append(
            (len(rows), f.lon, f.lat, 0.0, float(np.hypot(*(p[:, :2] - m).T).max()) + 6, -4.0, 6.0, sst.pack(s, f, 0.0))
        )
    out = ROOT / 'apps/ios/Santiago/Resources/Stations/stops.bin'
    if out.exists() and len(rows) < 0.95 * (had := int.from_bytes(out.read_bytes()[8:12], 'little')):
        sys.exit(f'only {len(rows)} squares, the app has {had}: nothing written')
    sst.write(out, rows, [], int(time.strftime('%Y%m%d')))
    n = collections.Counter(t[0] for t in T)
    print(
        len(rows),
        'squares,',
        out.stat().st_size,
        'bytes;',
        len(P),
        'platforms,',
        len(D),
        'landing stages,',
        n[SHELTER] + len(B),
        'shelters,',
        n[POLE],
        'poles,',
        n[BENCH],
        'benches,',
        n[MACHINE],
        'machines;',
        round(time.time() - began),
        's',
    )


if __name__ == '__main__':
    {'fetch': fetch, 'bake': bake}[sys.argv[1]]()
