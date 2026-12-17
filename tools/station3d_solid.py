#!/usr/bin/env python3
"""Build stations3d/<key>.solid.js: continuous 3D architectural companion for station3d-solid.js.

Usage: python tools/station3d_solid.py <key>
"""
import json, math, os, re, sys
from shapely.geometry import LineString, Point, Polygon
from shapely.ops import polygonize, unary_union

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import build_station3d as B  # noqa: E402
import station3d_av as AV  # noqa: E402
from tool_lib import lines_of, local_proj, polys_of as polys, read_js, rnd2 as rnd, write_js  # noqa: E402

STEP_RISE, WALL_GAP, ROOM_REACH = 0.17, 0.6, 3.0
SHOP_KINDS = {
    'food': {'restaurant', 'fast_food', 'cafe', 'bar', 'pub', 'ice_cream', 'bakery', 'confectionery', 'pastry', 'deli', 'food_court', 'biergarten'},
    'service': {'ticket', 'travel_agency', 'information', 'bureau_de_change', 'bank', 'atm', 'post_office',
                'pharmacy', 'luggage_locker', 'left_luggage', 'police', 'lost_property_office', 'office'},
    'toilets': {'toilets', 'shower'},
}
ALL_AMENITIES = set().union(*SHOP_KINDS.values())


def shop_kind(t, default='shop'):
    am, sh = t.get('amenity', ''), t.get('shop', '')
    if am in SHOP_KINDS['toilets']: return 'toilets'
    if am in SHOP_KINDS['food'] or sh in SHOP_KINDS['food']: return 'food'
    if am in SHOP_KINDS['service'] or (default == 'room' and t.get('office')): return 'service'
    return 'shop' if sh else default


def main():
    if len(sys.argv) < 2:
        raise SystemExit(__doc__)
    key = sys.argv[1]
    cfg = B.STATIONS[key]
    _, m = read_js(os.path.join(B.OUT_DIR, f'{key}.js'))
    levels = sorted(m['levels'], key=lambda l: l['id'])
    zs = [(l['id'], l['z']) for l in levels]
    ids = [l['id'] for l in levels]

    def z_of(level):
        if level <= zs[0][0]:
            return zs[0][1] + (level - zs[0][0]) * 4.0
        for (a, za), (b, zb) in zip(zs, zs[1:]):
            if level <= b:
                return za + (zb - za) * (level - a) / (b - a)
        return zs[-1][1] + (level - zs[-1][0]) * 4.0

    outdoor, walk, open_floor, derived = ({l: [] for l in ids} for _ in range(4))
    for a in m['areas']:
        lv = a['level']
        if lv not in walk:
            continue
        try:
            P = Polygon(a['ring'], a.get('holes') or []).buffer(0)
        except Exception:
            continue
        walk[lv].append(P)
        if a['kind'] != 'room': open_floor[lv].append(P)
        if a.get('derived'): derived[lv].append(P)
        if a['kind'] == 'plaza' or (a['kind'] == 'platform' and lv >= 0): outdoor[lv].append(P)
    walk = {l: unary_union(v).buffer(0.05).buffer(-0.05) if v else Polygon() for l, v in walk.items()}
    open_floor = {l: unary_union(v) if v else Polygon() for l, v in open_floor.items()}
    outdoor = {l: unary_union(v) if v else Polygon() for l, v in outdoor.items()}
    derived = {l: unary_union(v) if v else Polygon() for l, v in derived.items()}

    wells, landings = {l: [] for l in ids}, {l: [] for l in ids}
    for c in m['connectors']:
        if c['kind'] == 'elevator':
            continue
        pts = c['line']
        w_base = max(c.get('width') or 1.5, 1.0) / 2
        for x, y, lv in (pts[0], pts[-1]):
            if lv in landings:
                landings[lv].append(Point(x, y).buffer(w_base + 1.5))
        lo, hi = min(p[2] for p in pts), max(p[2] for p in pts)
        for L in ids:
            if not (lo < L <= hi + 0.01) or L - lo < 0.3:
                continue
            cut = L - 0.02
            for (x1, y1, l1), (x2, y2, l2) in zip(pts, pts[1:]):
                if l1 < cut or l2 < cut:
                    t1 = max(0.0, min(1.0, 0.0 if l1 < cut else (cut - l1) / (l2 - l1)))
                    t2 = max(0.0, min(1.0, 1.0 if l2 < cut else (cut - l1) / (l2 - l1)))
                    a, b = (x1 + (x2 - x1) * t1, y1 + (y2 - y1) * t1), (x1 + (x2 - x1) * t2, y1 + (y2 - y1) * t2)
                    if math.dist(a, b) > 0.3:
                        wells[L].append(LineString([a, b]).buffer(w_base + 0.35, cap_style='flat', join_style='mitre'))
    landings = {l: unary_union(v) if v else None for l, v in landings.items()}

    slabs, walls = [], []
    for L in ids:
        S = walk[L]
        if S.is_empty:
            continue
        holes = unary_union(wells[L]) if wells[L] else Polygon()
        S2 = S.difference(holes).buffer(0) if not holes.is_empty else S
        for P in polys(S2.simplify(0.15)):
            if P.area >= 2:
                slabs.append({'level': L, 'z': z_of(L), 'rings': [rnd(P.exterior.coords)] + [rnd(r.coords) for r in P.interiors]})
        if not holes.is_empty:
            ring = holes.boundary.intersection(S.buffer(-0.2))
            if landings[L] is not None:
                ring = ring.difference(landings[L])
            for g in lines_of(ring):
                if g.length > 1:
                    walls.append({'level': L, 'z': z_of(L), 'line': rnd(g.simplify(0.1).coords), 'kind': 'rail'})

    osm = json.load(open(os.path.join(B.CACHE_DIR, f'{key}.osm.json'), encoding='utf-8'))['elements']
    if renames := cfg.get('level_map', {}):
        for e in osm:
            if 'level' in (tags := e.get('tags', {})):
                tags['level'] = B.rename_levels(tags, renames)
    lon0, lat0 = cfg['origin']
    kx, ky = local_proj(lon0, lat0)
    to_xy = lambda g: ((g['lon'] - lon0) * kx, (g['lat'] - lat0) * ky)

    tracks_by_level = {l: [LineString(t['line']) for t in m['tracks'] if t['level'] == l] for l in ids}
    tracks_union = {l: unary_union(v) if v else None for l, v in tracks_by_level.items()}
    for L in ids:
        S = walk[L]
        if S.is_empty:
            continue
        indoor = S.difference(outdoor[L].buffer(WALL_GAP)) if not outdoor[L].is_empty else S
        if indoor.is_empty:
            continue
        edge = S.boundary
        if not outdoor[L].is_empty: edge = edge.difference(outdoor[L].buffer(WALL_GAP))
        if tracks_union[L] is not None: edge = edge.difference(tracks_union[L].buffer(4.0))
        if not derived[L].is_empty: edge = edge.difference(derived[L].buffer(WALL_GAP))
        for g in lines_of(edge.intersection(indoor.buffer(WALL_GAP))):
            if g.length > 1.5:
                walls.append({'level': L, 'z': z_of(L), 'line': rnd(g.simplify(0.15).coords), 'kind': 'edge'})

    doors = {l: [] for l in ids}
    step_counts = []
    for e in osm:
        t = e.get('tags', {})
        if e['type'] == 'node' and (t.get('door') or t.get('entrance')) and t.get('level'):
            for L in (B.parse_levels(t) or []):
                if L in doors:
                    doors[L].append(Point(to_xy(e)).buffer(0.9))
        elif e['type'] == 'way' and t.get('highway') == 'steps' and t.get('step_count') and e.get('geometry'):
            digits = re.sub(r'\D', '', t['step_count'])
            if digits:
                step_counts.append((LineString([to_xy(p) for p in e['geometry']]).centroid, int(digits)))
    doors = {l: unary_union(v) if v else None for l, v in doors.items()}
    near_walk = {l: walk[l].buffer(ROOM_REACH) for l in ids}

    rooms, pins = [], []
    for e in osm:
        t = e.get('tags', {})
        if not t.get('level'):
            continue
        lv = B.parse_levels(t)
        if not lv or len(lv) != 1 or lv[0] not in walk:
            continue
        L = lv[0]
        if e['type'] == 'node':
            am, sh = t.get('amenity', ''), t.get('shop', '')
            if (sh or am in ALL_AMENITIES) and walk[L].distance(Point(xy := to_xy(e))) <= 12:
                pins.append({'level': L, 'z': round(z_of(L), 2), 'x': round(xy[0], 1), 'y': round(xy[1], 1),
                             'name': t.get('name') or t.get('brand') or '', 'kind': shop_kind(t, 'shop')})
            continue
        geom, rel_poly = e.get('geometry') or [], None
        if e['type'] == 'relation':
            outer = [LineString([to_xy(p) for p in mem['geometry'] if p]) for mem in e.get('members', [])
                     if mem.get('role') == 'outer' and len(mem.get('geometry') or []) >= 2]
            rel_poly = unary_union(list(polygonize(outer))) if outer else None
            geom = [p for mem in e.get('members', []) if mem.get('role') == 'outer' for p in (mem.get('geometry') or [])]
        pts = [to_xy(p) for p in geom if p]
        if len(pts) < 2:
            continue
        if t.get('indoor') == 'wall':
            g = LineString(pts)
            if g.intersects(near_walk[L]):
                for q in lines_of(g.difference(doors[L]) if doors[L] is not None else g):
                    if q.length > 0.5:
                        walls.append({'level': L, 'z': z_of(L), 'line': rnd(q.coords), 'kind': 'wall'})
            continue
        if len(pts) < 4 or t.get('indoor') in ('corridor', 'level') or t.get('access') in ('private', 'no'):
            continue
        if not (t.get('indoor') in ('room', 'area') or 'shop' in t or t.get('amenity') in ALL_AMENITIES):
            continue
        if not (t.get('shop') or t.get('amenity') or t.get('name')):
            continue
        try:
            P = rel_poly if rel_poly is not None else Polygon(pts).buffer(0)
        except Exception:
            continue
        if P is None or P.is_empty or not (3 <= P.area <= 1500) or not P.intersects(near_walk[L]) or P.intersection(open_floor[L]).area > 0.3 * P.area:
            continue
        kind = shop_kind(t, 'room')
        for Q in polys(P.simplify(0.15)):
            rooms.append({'level': L, 'z': z_of(L), 'ring': rnd(Q.exterior.coords),
                          'name': t.get('name') or t.get('brand') or '', 'kind': kind, 'height': 2.6})

    conns = []
    for c in m['connectors']:
        if c['kind'] == 'elevator':
            conns.append({'kind': 'elevator', 'xy': rnd([c['xy']])[0], 'zs': [round(z_of(l), 2) for l in c['levels']]})
            continue
        pts = [[round(p[0], 2), round(p[1], 2), round(z_of(p[2]), 2)] for p in c['line']]
        item = {'kind': c['kind'], 'pts': pts, 'width': c.get('width') or 1.5,
                'levels': [round(min(p[2] for p in c['line']), 2), round(max(p[2] for p in c['line']), 2)]}
        if c.get('oneway'): item['dir'] = c['oneway']
        line2d = LineString([(p[0], p[1]) for p in pts])
        rise = abs(pts[-1][2] - pts[0][2])
        if line2d.length > 0 and math.degrees(math.atan2(rise, line2d.length)) > 40:
            item['steep'] = True
        if c['kind'] == 'stairs':
            osm_n = min(((line2d.centroid.distance(q), n) for q, n in step_counts), default=(99, 0))
            item['steps'] = osm_n[1] if osm_n[0] < 3 and abs(osm_n[1] * STEP_RISE - rise) < 2.5 else max(1, round(rise / STEP_RISE))
        conns.append(item)

    depths = {l: h + 0.15 for l, h in cfg.get('platform_heights', {}).items()}
    tracks = [{'z': round(z_of(t['level']) - (0.0 if t.get('kind') == 'tram' else depths.get(t['level'], 1.1)), 2),
               'line': rnd(t['line']), **({'kind': t['kind']} if t.get('kind') else {})}
              for t in m['tracks'] if t['level'] in walk]

    labels, seen = [], set()
    for a in m['areas']:
        if a['kind'] == 'platform' and a.get('refs'):
            if all(ref in cfg.get('label_edges', []) for ref in a['refs']):
                stops = [s for s in m['stops'] if s['level'] == a['level'] and s['ref'] in a['refs']]
                if len(stops) == len(a['refs']):
                    labels.extend({'kind': 'platform', 'text': s['ref'], 'x': s['xy'][0], 'y': s['xy'][1], 'z': round(z_of(s['level']), 2)} for s in stops)
                    continue
            txt = ' / '.join(a['refs'])
            if (txt, a['level']) not in seen:
                seen.add((txt, a['level']))
                P = Polygon(a['ring'], a.get('holes')).representative_point()
                labels.append({'kind': 'platform', 'text': txt, 'x': round(P.x, 1), 'y': round(P.y, 1), 'z': round(z_of(a['level']), 2)})
        elif a.get('name') and a['kind'] in ('floor', 'plaza') and (a['name'], a['level']) not in seen:
            seen.add((a['name'], a['level']))
            P = Polygon(a['ring']).representative_point()
            labels.append({'kind': 'place', 'text': a['name'], 'x': round(P.x, 1), 'y': round(P.y, 1), 'z': round(z_of(a['level']), 2)})
    for edge in m['graph']['edges']:
        if edge['kind'] == 'stairs' and edge.get('name') in cfg.get('access_labels', []):
            for i in (edge['a'], edge['b']):
                x, y, lv = m['graph']['nodes'][i]
                if (edge['name'], lv) not in seen:
                    seen.add((edge['name'], lv))
                    labels.append({'kind': 'place', 'text': edge['name'], 'x': x, 'y': y, 'z': round(z_of(lv), 2)})
    for s in m.get('sectors', []):
        lv = next((st['level'] for st in m['stops'] if st.get('ref') == s['ref']), 0)
        labels.append({'kind': 'sector', 'text': s['name'], 'ref': s['ref'], 'x': s['xy'][0], 'y': s['xy'][1], 'z': round(z_of(lv), 2)})
    for e in m.get('entrances', []):
        labels.append({'kind': 'entrance', 'text': e['name'], 'x': e['xy'][0], 'y': e['xy'][1], 'z': round(z_of(e['level']), 2)})
    for r in rooms:
        if r['name']:
            P = Polygon(r['ring']).representative_point()
            labels.append({'kind': 'room', 'text': r['name'], 'x': round(P.x, 1), 'y': round(P.y, 1), 'z': round(r['z'] + r['height'], 2)})

    out = {'key': key, 'name': m['name'], 'origin': m['origin'], 'built': m['built'], 'attribution': list(m['attribution']),
           'levels': [{'id': l['id'], 'z': l['z'], 'name': l.get('name', '')} for l in levels],
           'slabs': slabs, 'walls': walls, 'rooms': rooms, 'pins': pins, 'connectors': conns,
           'tracks': tracks, 'labels': labels, 'shell': m.get('shell', [])}
    if depths:
        out['trackBedDepths'] = {l: round(d, 2) for l, d in depths.items()}
    if (objs := AV.load_cached(key)) is not None:
        out['av'] = AV.layer(m, out, objs)
        if AV.credit(key) and AV.credit(key) not in out['attribution']:
            out['attribution'].append(AV.credit(key))
    path = os.path.join(B.OUT_DIR, f'{key}.solid.js')
    head = (f'// Generated by tools/station3d_solid.py from stations3d/{key}.js and OpenStreetMap. Read by station3d-solid.js.\n'
            f'(window.STATION3D_SOLID = window.STATION3D_SOLID || {{}})[{json.dumps(key)}] = ')
    write_js(path, head, out)
    keys = sorted(f[:-len('.solid.js')] for f in os.listdir(B.OUT_DIR) if f.endswith('.solid.js'))
    with open(os.path.join(B.OUT_DIR, 'solid-index.js'), 'w', encoding='utf-8') as f:
        f.write('// Generated by tools/station3d_solid.py\nwindow.STATION3D_SOLID_INDEX = '
                + json.dumps({k: {'file': f'stations3d/{k}.solid.js'} for k in keys}) + ';\n')
    print(f'{key}: {len(slabs)} slabs, {len(walls)} walls, {len(rooms)} rooms, {len(conns)} connectors -> {path} ({os.path.getsize(path) // 1024} KB)')


if __name__ == '__main__':
    main()
