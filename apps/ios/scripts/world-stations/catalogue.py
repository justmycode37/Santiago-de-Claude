"""Which stations there are, and which surveyed platforms and tracks belong to each (LV95, metres above the sea)."""

import collections, csv, functools, json, os, pickle
from pathlib import Path
import numpy as np, pyogrio, shapely
from pyproj import Transformer
from shapely import STRtree
from sources import SRC

ROOT = Path(__file__).resolve().parents[4]
to_lv95 = Transformer.from_crs(4326, 2056, always_xy=True).transform
to_lonlat = Transformer.from_crs(2056, 4326, always_xy=True).transform


# Tracks in a building, or below a deck beside a slope: one sees in from the end (Le Châble).
INDOORS = 'in/auf Gebaeude'


def kept(make):
    """The result is written down beside the sources until this file or they change."""

    @functools.lru_cache(1)
    def out():
        f = SRC / f'{make.__name__}.pickle'
        new = max(
            p.stat().st_mtime for p in (Path(__file__), ROOT / 'data/stops/platforms.js', SRC / 'tlm/TLM_EISENBAHN.dbf')
        )
        if f.exists() and f.stat().st_mtime > new:
            return pickle.loads(f.read_bytes())
        v = make()
        t = f.with_suffix(f'.{os.getpid()}')
        t.write_bytes(pickle.dumps(v))
        t.rename(f)
        return v

    return out


def layer(name):
    m, _, g, f = pyogrio.raw.read(SRC / f'tlm/{name}.shp')
    return shapely.from_wkb(g), dict(zip(m['fields'], f))


@kept
def rails():
    """All tracks but trams': lines, and for each its gauge, structure, level, and whether it is a funicular's, a rack line's, a metro's, or in the street."""
    g, f = layer('TLM_EISENBAHN')
    keep = f['VERKEHRSMI'] != 'Tram'
    keep &= (f['AUSSER_BET'] != 'Wahr') | (f['MUSEUMSBAH'] == 'Wahr')
    f = {k: v[keep] for k, v in f.items()}
    yes = lambda k: f[k] == 'Wahr'
    gauge = np.select(
        [f['OBJEKTART'] == 'Normalspur', f['OBJEKTART'] == 'Schmalspur mit Normalspur', f['OBJEKTART'] == 'Kleinbahn'],
        [1.435, 1.435, 0.6],
        1.0,
    )
    return dict(
        line=g[keep],
        gauge=gauge,
        dual=f['OBJEKTART'] == 'Schmalspur mit Normalspur',
        kind=f['KUNSTBAUTE'],
        level=f['STUFE'].astype(int),
        funicular=yes('STANDSEILB'),
        rack=yes('ZAHNRADBAH'),
        metro=f['VERKEHRSMI'] == 'Metro',
        street=yes('AUF_STRASS'),
        under=(f['KUNSTBAUTE'] == 'Tunnel')
        | (f['STUFE'].astype(int) < 0) & ~np.isin(f['KUNSTBAUTE'], ['Unterfuehrung', INDOORS]),
        uuid=f['UUID'],
    )


@functools.lru_cache(1)
def rail_tree():
    return STRtree(rails()['line'])


@functools.lru_cache(1)
def trams():
    g, f = layer('TLM_EISENBAHN')
    return g[f['VERKEHRSMI'] == 'Tram']


def stops():
    """{number: (name, kind, places)}: railway stops of the app's own list, funiculars and metros of ATLAS."""
    t = (ROOT / 'data/stops/platforms.js').read_text()
    every = json.JSONDecoder().raw_decode(t[t.index('{') :])[0]['stops']
    out = {}
    for u, v in every.items():
        if v[1] == 't':
            out[u] = (
                v[0],
                'rail',
                [(*to_lv95(e[0] / 1e5, e[1] / 1e5), e[2] if len(e) > 2 and e[2] else '') for e in v[2]],
            )
    for r in csv.DictReader(open(SRC / 'sbb/haltestelle-haltekante.csv', encoding='utf-8-sig'), delimiter=';'):
        means = r['meansoftransport'] or ''
        kind = 'funicular' if 'CABLE_RAILWAY' in means else 'metro' if 'METRO' in means else None
        if kind and r['number'] not in out and r['geopos_haltestelle'] and r['uiccountrycode'] == '85':
            lat, lon = map(float, r['geopos_haltestelle'].split(','))
            out[r['number']] = (r['designationofficial'], kind, [(*to_lv95(lon, lat), '')])
    return out


def ways_of(p, reach=2.6):
    """The tracks a platform lies along: [(track, metres of its edge along it)]."""
    r, near = rails(), rail_tree().query(p, predicate='dwithin', distance=reach)
    out = []
    for k in near:
        part = shapely.intersection(r['line'][k], shapely.buffer(p, reach))
        if part.length > 4:
            out.append((int(k), part.length))
    return out


@kept
def stations():
    """[{key, name, kind, stops, places, platforms: [(polygon, is under the ground)]}]"""
    g, f = layer('TLM_VERKEHRSBAUTE_PLY')
    g = g[f['OBJEKTART'] == 'Perron']
    r = rails()
    tramways = STRtree(trams())
    plats = []
    for p in g:
        p = p if p.is_valid else max(shapely.get_parts(shapely.make_valid(p)), key=lambda q: q.area)
        if p.geom_type != 'Polygon' or p.area < 4:
            continue
        w = ways_of(p)
        if not w:
            k = rail_tree().query_nearest(p, max_distance=9)
            # (a tram's platform: not a station's)
            if len(k) == 0 or len(tramways.query(p, predicate='dwithin', distance=3)):
                continue
            w = [(int(k[0]), 1)]
        plats.append((p, sum(l for k, l in w if r['under'][k]) > 0.5 * sum(l for _, l in w)))
    all_stops = stops()
    ids = list(all_stops)
    pts = [shapely.MultiPoint([(x, y) for x, y, _ in all_stops[u][2]]) for u in ids]
    n = len(plats)
    parent = list(range(n + len(ids)))

    def root(i):
        while parent[i] != i:
            parent[i] = parent[parent[i]]
            i = parent[i]
        return i

    polys = np.array([p for p, _ in plats])
    tree = STRtree(polys)
    a, b = tree.query(polys, predicate='dwithin', distance=32)
    for i, j in zip(a, b):
        parent[root(i)] = root(j)
    for i, m in enumerate(pts):
        d = 90 if all_stops[ids[i]][1] != 'funicular' else 25
        near = tree.query_nearest(m, max_distance=d, all_matches=False)
        if len(near):
            parent[root(n + i)] = root(int(near[0]))
    # stops without a platform beside another one's (Bern's RBS, a funicular at its railway) go with it
    st = STRtree(pts)
    a, b = st.query(pts, predicate='dwithin', distance=60)
    for i, j in zip(a, b):
        parent[root(n + i)] = root(n + j)
    # platforms no stop is near (a second part of a station) go with the nearest platform that has one
    owned = {root(n + i) for i in range(len(ids))}
    lost = [i for i in range(n) if root(i) not in owned]
    kept = np.array([i for i in range(n) if root(i) in owned])
    near, far = STRtree(polys[kept]).query_nearest(polys[lost], max_distance=170, all_matches=False)
    for i, j in zip(near, far):
        parent[root(lost[i])] = root(int(kept[j]))
    groups = collections.defaultdict(list)
    for i in range(len(parent)):
        groups[root(i)].append(i)
    out = []
    for members in groups.values():
        mine = [ids[i - n] for i in members if i >= n]
        own = [plats[i] for i in members if i < n]
        if not mine:
            if sum(p.area for p, _ in own) < 60:
                continue
            c = shapely.union_all([p for p, _ in own]).centroid
            near = int(st.nearest(c))
            name, far = all_stops[ids[near]][0], c.distance(pts[near])
            if far > 400:
                continue
            key, kind = f'{ids[near]}-{int(c.x) % 1000}{int(c.y) % 1000}', 'rail'
        else:
            head = max(
                mine, key=lambda u: (all_stops[u][1] == 'rail', ',' not in all_stops[u][0], len(all_stops[u][2]), u)
            )
            key, (name, kind, _) = head, all_stops[head]
        places = [(x, y, ref, u) for u in mine for x, y, ref in all_stops[u][2]]
        if (
            not own
            and len(
                rail_tree().query(
                    shapely.MultiPoint([(x, y) for x, y, *_ in places]), predicate='dwithin', distance=150
                )
            )
            == 0
        ):
            continue  # (abroad)
        out.append(dict(key=key, name=name, kind=kind, stops=mine, places=places, platforms=own))
    return sorted(out, key=lambda s: s['key'])


if __name__ == '__main__':
    s = stations()
    print(
        len(s),
        'stations,',
        sum(len(x['platforms']) for x in s),
        'platforms,',
        sum(u for x in s for _, u in x['platforms']),
        'under the ground,',
        sum(not x['platforms'] for x in s),
        'without',
    )
    print(collections.Counter(x['kind'] for x in s), collections.Counter(x['kind'] for x in s if not x['platforms']))
    big = sorted(s, key=lambda x: -len(x['platforms']))[:12]
    print(
        [
            (
                x['name'],
                len(x['platforms']),
                len(x['stops']),
                [round(v) for v in shapely.union_all([p for p, _ in x['platforms']]).bounds[2:]][0]
                - round(shapely.union_all([p for p, _ in x['platforms']]).bounds[0]),
            )
            for x in big
        ]
    )
    print(
        [
            (x['name'], sum(u for _, u in x['platforms']), len(x['platforms']))
            for x in s
            if any(u for _, u in x['platforms'])
        ]
    )
    print([x['name'] for x in s if '-' in x['key']][:40])
    print([x['name'] for x in s if not x['platforms'] and x['kind'] == 'rail'][:140:3])
