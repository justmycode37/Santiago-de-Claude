# The points the "kinds", "reverse" and "li" suites are made from (make-suites.mts), read from OpenStreetMap
# extracts: towns and villages, a sample of addresses and of named places, and all of Liechtenstein's
# (osm-amenities.json.gz has none of Liechtenstein, and Geofabrik's Switzerland, the engine's, only a strip along the
# Rhine: Geofabrik's Liechtenstein is read too). Seeded: the same files give the same points.
#   uv run --no-project --with osmium python -I tools/search-eval/osm-points.py <switzerland-latest.osm.pbf> \
#     <liechtenstein-latest.osm.pbf> <out.json.gz>
# See tools/search-eval/README.md.
import gzip
import json
import math
import random
import sys

import osmium

srcs, out = sys.argv[1:-1], sys.argv[-1]

# Liechtenstein's postcodes are 9485 to 9498. A point without one is Liechtenstein's when the nearest address
# around it is (the border is not in the extract as a polygon)
LI_BOX = lambda lon, lat: 9.45 < lon < 9.65 and 47.03 < lat < 47.28
li_pc = lambda pc: pc.strip().isdigit() and 9485 <= int(pc) <= 9498
boxed = []  # [lon, lat, is Liechtenstein's] of every address in the box

rng = random.Random(20261209)
KEEP = 20000
places = []
# all of Liechtenstein's; a reservoir sample of KEEP of the rest
lists = {'addr': ([], []), 'poi': ([], [])}
seen = {'addr': 0, 'poi': 0}


done = set()  # the ids read already (the extracts overlap)


def sample(kind, row):
    if (kind, row['id']) in done:
        return
    done.add((kind, row['id']))
    mine, rest = lists[kind]
    if row['li']:
        mine.append(row)
        return
    seen[kind] += 1
    if len(rest) < KEEP:
        rest.append(row)
    else:
        j = rng.randrange(seen[kind])
        if j < KEEP:
            rest[j] = row


undecided = []  # named places in the box without a Liechtenstein postcode
POI_KEYS = ('amenity', 'shop', 'tourism', 'leisure', 'office', 'craft', 'healthcare')
for o in (o for src in srcs for o in osmium.FileProcessor(src).with_locations()):
    t = o.tags
    if o.is_node():
        if not o.location.valid():
            continue
        lon, lat = o.location.lon, o.location.lat
    elif o.is_way() and o.is_closed() and ('building' in t or 'addr:housenumber' in t or any(k in t for k in POI_KEYS)):
        pts = [(n.lon, n.lat) for n in o.nodes if n.location.valid()]
        if not pts:
            continue
        lon, lat = sum(p[0] for p in pts) / len(pts), sum(p[1] for p in pts) / len(pts)
    else:
        continue
    ll = [round(lon, 6), round(lat, 6)]
    oid = ('N' if o.is_node() else 'W') + str(o.id)
    if o.is_node() and t.get('place') in ('city', 'town', 'village') and t.get('name') and ('place', oid) not in done:
        done.add(('place', oid))
        places.append({'id': oid, 'name': t['name'], 'place': t['place'], 'pop': t.get('population', ''), 'll': ll, 'li': None if LI_BOX(lon, lat) else False})
    if t.get('addr:housenumber') and t.get('addr:street') and t.get('addr:postcode'):
        sample('addr', {'id': oid, 'street': t['addr:street'], 'hn': t['addr:housenumber'], 'pc': t['addr:postcode'],
                        'city': t.get('addr:city') or t.get('addr:place') or '', 'll': ll, 'li': li_pc(t['addr:postcode'])})
    if t.get('addr:housenumber') and t.get('addr:postcode') and LI_BOX(lon, lat):
        if ('boxed', oid) not in done:
            done.add(('boxed', oid))
            boxed.append((lon, lat, li_pc(t['addr:postcode'])))
    tag = next((f'{k}:{t[k]}' for k in POI_KEYS if k in t), None)
    if tag and t.get('name'):
        row = {'id': oid, 'name': t['name'], 'tag': tag, 'll': ll, 'li': li_pc(t.get('addr:postcode', ''))}
        if LI_BOX(lon, lat) and not row['li']:
            row['li'] = None
            if ('undecided', oid) not in done:
                done.add(('undecided', oid))
                undecided.append(row)
        else:
            sample('poi', row)

# the box's places and named places: Liechtenstein's when the nearest address is
grid = {}
for x, y, isli in boxed:
    grid.setdefault((int(x * 100), int(y * 100)), []).append((x, y, isli))


def nearest_li(ll):
    gx, gy = int(ll[0] * 100), int(ll[1] * 100)
    best = (1e9, False)
    for dx in (-1, 0, 1):
        for dy in (-1, 0, 1):
            for x, y, isli in grid.get((gx + dx, gy + dy), []):
                d = math.hypot((x - ll[0]) * 0.68, y - ll[1])
                if d < best[0]:
                    best = (d, isli)
    return best[1]


for p in places:
    if p['li'] is None:
        p['li'] = nearest_li(p['ll'])
for row in undecided:
    row['li'] = nearest_li(row['ll'])
    sample('poi', row)
addrs, pois = [a + b for a, b in lists.values()]
with gzip.open(out, 'wt', encoding='utf8') as f:
    json.dump({'source': [x.replace('\\', '/').split('/')[-1] for x in srcs], 'places': places, 'addrs': addrs, 'pois': pois}, f, ensure_ascii=False)
print(f"{len(places)} towns and villages ({sum(p['li'] for p in places)} in Liechtenstein), {len(addrs)} addresses "
      f"({sum(a['li'] for a in addrs)}), {len(pois)} named places ({sum(p['li'] for p in pois)})")
