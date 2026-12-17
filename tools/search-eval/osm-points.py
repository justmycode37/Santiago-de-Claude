"""Build seeded OSM evaluation points for search-eval suites (CH + LI). See tools/search-eval/README.md."""
import gzip, json, math, random, sys
import osmium

srcs, out = sys.argv[1:-1], sys.argv[-1]
LI_BOX = lambda lon, lat: 9.45 < lon < 9.65 and 47.03 < lat < 47.28
li_pc = lambda pc: pc.strip().isdigit() and 9485 <= int(pc) <= 9498
boxed, rng, KEEP, places, undecided = [], random.Random(20261209), 20000, [], []
lists, seen, done = {'addr': ([], []), 'poi': ([], [])}, {'addr': 0, 'poi': 0}, set()
POI_KEYS = ('amenity', 'shop', 'tourism', 'leisure', 'office', 'craft', 'healthcare')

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
    elif (j := rng.randrange(seen[kind])) < KEEP:
        rest[j] = row

for o in (o for src in srcs for o in osmium.FileProcessor(src).with_locations()):
    t = o.tags
    if o.is_node():
        if not o.location.valid():
            continue
        lon, lat = o.location.lon, o.location.lat
    elif o.is_way() and o.is_closed() and ('building' in t or 'addr:housenumber' in t or any(k in t for k in POI_KEYS)):
        if not (pts := [(n.lon, n.lat) for n in o.nodes if n.location.valid()]):
            continue
        lon, lat = sum(p[0] for p in pts) / len(pts), sum(p[1] for p in pts) / len(pts)
    else:
        continue
    ll, oid = [round(lon, 6), round(lat, 6)], ('N' if o.is_node() else 'W') + str(o.id)
    if o.is_node() and t.get('place') in ('city', 'town', 'village') and t.get('name') and ('place', oid) not in done:
        done.add(('place', oid))
        places.append({'id': oid, 'name': t['name'], 'place': t['place'], 'pop': t.get('population', ''), 'll': ll, 'li': None if LI_BOX(lon, lat) else False})
    if t.get('addr:housenumber') and t.get('addr:street') and t.get('addr:postcode'):
        sample('addr', {'id': oid, 'street': t['addr:street'], 'hn': t['addr:housenumber'], 'pc': t['addr:postcode'],
                        'city': t.get('addr:city') or t.get('addr:place') or '', 'll': ll, 'li': li_pc(t['addr:postcode'])})
    if t.get('addr:housenumber') and t.get('addr:postcode') and LI_BOX(lon, lat) and ('boxed', oid) not in done:
        done.add(('boxed', oid))
        boxed.append((lon, lat, li_pc(t['addr:postcode'])))
    if (tag := next((f'{k}:{t[k]}' for k in POI_KEYS if k in t), None)) and t.get('name'):
        row = {'id': oid, 'name': t['name'], 'tag': tag, 'll': ll, 'li': li_pc(t.get('addr:postcode', ''))}
        if LI_BOX(lon, lat) and not row['li']:
            row['li'] = None
            if ('undecided', oid) not in done:
                done.add(('undecided', oid))
                undecided.append(row)
        else:
            sample('poi', row)

grid = {}
for x, y, isli in boxed:
    grid.setdefault((int(x * 100), int(y * 100)), []).append((x, y, isli))

def nearest_li(ll):
    gx, gy = int(ll[0] * 100), int(ll[1] * 100)
    return min(((math.hypot((x - ll[0]) * 0.68, y - ll[1]), isli)
                for dx in (-1, 0, 1) for dy in (-1, 0, 1) for x, y, isli in grid.get((gx + dx, gy + dy), ())),
               default=(1e9, False))[1]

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
