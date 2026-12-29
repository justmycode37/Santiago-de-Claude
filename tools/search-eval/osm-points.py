"""Build seeded OSM evaluation points for search-eval suites (CH + LI). See tools/search-eval/README.md."""

import gzip, json, math, random, sys, osmium

srcs, out = sys.argv[1:-1], sys.argv[-1]
LI_BOX = lambda lon, lat: 9.45 < lon < 9.65 and 47.03 < lat < 47.28
li_pc = lambda pc: pc.strip().isdigit() and 9485 <= int(pc) <= 9498
POI_KEYS = ('amenity', 'shop', 'tourism', 'leisure', 'office', 'craft', 'healthcare')
rng, KEEP, lists, seen, done = (
    random.Random(20261209),
    20000,
    {'addr': ([], []), 'poi': ([], [])},
    {'addr': 0, 'poi': 0},
    set(),
)
places, boxed, undecided, grid = {}, {}, {}, {}


def sample(kind, row):
    if (k := (kind, row['id'])) not in done:
        done.add(k)
        mine, rest = lists[kind]
        if row['li']:
            mine.append(row)
        else:
            seen[kind] += 1
            if len(rest) < KEEP:
                rest.append(row)
            elif (j := rng.randrange(seen[kind])) < KEEP:
                rest[j] = row


for o in (o for src in srcs for o in osmium.FileProcessor(src).with_locations()):
    t = o.tags
    pts = (
        ([(o.location.lon, o.location.lat)] if o.location.valid() else ())
        if o.is_node()
        else [(n.lon, n.lat) for n in o.nodes if n.location.valid()]
        if o.is_way() and o.is_closed() and any(k in t for k in ('building', 'addr:housenumber', *POI_KEYS))
        else ()
    )
    if not pts:
        continue
    lon, lat = sum(p[0] for p in pts) / len(pts), sum(p[1] for p in pts) / len(pts)
    ll, oid, in_li = [round(lon, 6), round(lat, 6)], ('N' if o.is_node() else 'W') + str(o.id), LI_BOX(lon, lat)
    if o.is_node() and t.get('place') in ('city', 'town', 'village') and t.get('name'):
        places.setdefault(
            oid,
            {
                'id': oid,
                'name': t['name'],
                'place': t['place'],
                'pop': t.get('population', ''),
                'll': ll,
                'li': None if in_li else False,
            },
        )
    if t.get('addr:housenumber') and t.get('addr:street') and t.get('addr:postcode'):
        sample(
            'addr',
            {
                'id': oid,
                'street': t['addr:street'],
                'hn': t['addr:housenumber'],
                'pc': t['addr:postcode'],
                'city': t.get('addr:city') or t.get('addr:place') or '',
                'll': ll,
                'li': li_pc(t['addr:postcode']),
            },
        )
    if t.get('addr:housenumber') and t.get('addr:postcode') and in_li:
        boxed.setdefault(oid, (lon, lat, li_pc(t['addr:postcode'])))
    if (tag := next((f'{k}:{t[k]}' for k in POI_KEYS if k in t), None)) and t.get('name'):
        row = {'id': oid, 'name': t['name'], 'tag': tag, 'll': ll, 'li': li_pc(t.get('addr:postcode', ''))}
        undecided.setdefault(oid, {**row, 'li': None}) if in_li and not row['li'] else sample('poi', row)
for x, y, isli in boxed.values():
    grid.setdefault((int(x * 100), int(y * 100)), []).append((x, y, isli))
nearest_li = lambda ll: min(
    (
        (math.hypot((x - ll[0]) * 0.68, y - ll[1]), isli)
        for dx in (-1, 0, 1)
        for dy in (-1, 0, 1)
        for x, y, isli in grid.get((int(ll[0] * 100) + dx, int(ll[1] * 100) + dy), ())
    ),
    default=(1e9, False),
)[1]
places_out = [{**p, 'li': nearest_li(p['ll']) if p['li'] is None else p['li']} for p in places.values()]
for row in undecided.values():
    sample('poi', {**row, 'li': nearest_li(row['ll'])})
addrs, pois = [a + b for a, b in lists.values()]
with gzip.open(out, 'wt', encoding='utf8') as f:
    json.dump(
        {
            'source': [x.replace('\\', '/').split('/')[-1] for x in srcs],
            'places': places_out,
            'addrs': addrs,
            'pois': pois,
        },
        f,
        ensure_ascii=False,
    )
print(
    f"{len(places_out)} towns and villages ({sum(p['li'] for p in places_out)} in Liechtenstein), {len(addrs)} addresses "
    f"({sum(a['li'] for a in addrs)}), {len(pois)} named places ({sum(p['li'] for p in pois)})"
)
