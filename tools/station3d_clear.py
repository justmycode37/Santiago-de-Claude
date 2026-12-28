#!/usr/bin/env python3
"""Repair a station model's walking graph so edges stay clear of wells, lift shafts, railings, and walls.
Usage: python tools/station3d_clear.py <key> [--dry]
"""

import heapq, json, math, os, sys
from collections import defaultdict
import numpy as np, shapely, shapely.ops
from shapely.geometry import LineString, Point, Polygon
from shapely.ops import unary_union
from shapely.prepared import prep

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from tool_lib import ROOT, read_js, write_js  # noqa: E402

LIFT_R, LINE_W, APRON, CLEAR, CELL, NODE_MOVE, STEEP, CORRIDOR = 0.9, 0.12, 1.6, 0.35, 0.3, 4.0, 0.08, (6.0, 18.0)
steep = lambda e: abs(e.get('incline') or 0) > STEEP
detour_limit = lambda length: max(1.6 * length, length + 25.0)


class Level:
    def __init__(self, solid, lv):
        slabs = [s for s in solid['slabs'] if s['level'] == lv]
        self.floor = unary_union([Polygon(s['rings'][0], s['rings'][1:]).buffer(0) for s in slabs]) if slabs else None
        outer = unary_union([Polygon(s['rings'][0]).buffer(0) for s in slabs]) if slabs else None
        self.wells = outer.difference(self.floor) if outer is not None else None
        z = next((l['z'] for l in solid['levels'] if l['id'] == lv), None)
        self.lifts = [
            tuple(c['xy'])
            for c in solid['connectors']
            if c['kind'] == 'elevator' and z is not None and any(abs(q - z) < 0.6 for q in c['zs'])
        ]
        lines = [w['line'] for w in solid['walls'] if w['level'] == lv and w['kind'] in ('rail', 'wall')] + [
            w['line'] for w in (solid.get('av') or {}).get('walls', []) if w['level'] == lv
        ]
        self.lines = [LineString(l) for l in lines if len(l) >= 2]
        parts = [Point(p).buffer(LIFT_R, quad_segs=4) for p in self.lifts] + [
            l.buffer(LINE_W, cap_style='flat') for l in self.lines
        ]
        if self.wells is not None and not self.wells.is_empty:
            parts.append(self.wells)
        self.block = unary_union(parts) if parts else None
        self.block_p = prep(self.block) if self.block is not None and not self.block.is_empty else None
        self.lines_u = unary_union(self.lines) if self.lines else None


def one_pass(key, model, solid):
    nodes, edges = model['graph']['nodes'], model['graph']['edges']
    conn_end = {n for e in edges if e['kind'] != 'walk' for n in (e['a'], e['b'])}
    has_walk = {n for e in edges if e['kind'] == 'walk' for n in (e['a'], e['b'])}
    levels, moved = {}, 0
    level, whole = lambda lv: levels.setdefault(lv, Level(solid, lv)), lambda v: abs(v - round(v)) < 1e-6
    for i, n in enumerate(nodes):
        if i in conn_end or i not in has_walk or not whole(n[2]):
            continue
        L = level(int(round(n[2])))
        if L.block_p is None or L.floor is None or not L.block_p.intersects((p := Point(n[:2])).buffer(0.15)):
            continue
        if not hasattr(L, 'clear'):
            L.clear = L.floor.difference(L.block.buffer(CLEAR + 0.1, quad_segs=4))
        if L.clear.is_empty or L.clear.distance(p) > NODE_MOVE:
            continue
        q = shapely.ops.nearest_points(L.clear, p)[0]
        nodes[i], moved = [round(q.x, 2), round(q.y, 2), n[2]], moved + 1
        for thing in (model.get('stops') or []) + (model.get('entrances') or []):
            if thing.get('node') == i:
                thing['xy'] = nodes[i][:2]
    if moved:
        for e in edges:
            if e['kind'] == 'walk' and nodes[e['a']][2] == nodes[e['b']][2]:
                e['len'] = round(math.dist(nodes[e['a']][:2], nodes[e['b']][:2]), 2)

    def blocked(e):
        a, b = nodes[e['a']], nodes[e['b']]
        if a[2] != b[2] or not whole(a[2]) or (L := level(int(round(a[2])))).block_p is None:
            return None
        seg = LineString([a[:2], b[:2]])
        if seg.length < 0.3 or not L.block_p.intersects(seg):
            return None
        keep_out = [Point(p[:2]).buffer(APRON, quad_segs=4) for i, p in ((e['a'], a), (e['b'], b)) if i in conn_end]
        keep_out += [
            Point(q).buffer(LIFT_R + 1.6, quad_segs=4)
            for q in L.lifts
            if (e['a'] in conn_end and math.dist(q, a[:2]) < 2.5) or (e['b'] in conn_end and math.dist(q, b[:2]) < 2.5)
        ]
        rest = seg.difference(unary_union(keep_out)) if keep_out else seg
        if rest.is_empty or rest.length < 0.2:
            return None
        hit, crosses_line = L.block.intersection(rest), L.lines_u is not None and rest.intersects(L.lines_u)
        if (hit.is_empty or hit.length < 0.25) and not crosses_line:
            return None
        why = (
            (['well'] if L.wells is not None and L.wells.intersection(rest).length > 0.25 else [])
            + (['lift'] if any(rest.distance(Point(q)) < LIFT_R for q in L.lifts) else [])
            + (['wall'] if crosses_line else [])
        )
        return why or ['obstacle']

    ends = (
        {s['node'] for s in model['stops'] if s.get('node') is not None}
        | {n for s in model['stops'] for n in (s.get('nodes') or [])}
        | {en['node'] for en in model['entrances']}
    )

    def signature(es):
        out = {}
        for sf in (False, True):
            for oo in (False, True):
                adj = defaultdict(list)
                for e in es:
                    if (sf and (e['kind'] in ('stairs', 'escalator') or e.get('wheelchair') is False or steep(e))) or (
                        oo and e.get('closed')
                    ):
                        continue
                    adj[e['a']].append(e['b'])
                    if not e.get('oneway'):
                        adj[e['b']].append(e['a'])
                for s in ends:
                    seen, st = {s}, [s]
                    while st:
                        for v in adj[st.pop()]:
                            if v not in seen:
                                seen.add(v)
                                st.append(v)
                    out[(sf, oo, s)] = frozenset(seen & ends)
        return out

    bad = [(k, why) for k, e in enumerate(edges) if e['kind'] == 'walk' and (why := blocked(e))]
    print(
        f'  {len(bad)} walk edges cross an obstacle '
        + json.dumps({w: sum(w in ws for _, ws in bad) for w in ('well', 'lift', 'wall', 'obstacle')})
    )
    bad_set, dropped, bent, left, adj_walk = {k for k, _ in bad}, set(), {}, [], defaultdict(list)
    for j, e in enumerate(edges):
        if e['kind'] == 'walk':
            adj_walk[e['a']].append((j, e['b']))
            if not e.get('oneway'):
                adj_walk[e['b']].append((j, e['a']))

    def one_way_round(k, src, dst):
        e = edges[k]
        lv, limit, tgt = nodes[src][2], detour_limit(e['len']), nodes[dst]
        dist, heap = {src: 0.0}, [(math.dist(nodes[src][:2], tgt[:2]), 0.0, src)]
        while heap:
            _, d, u = heapq.heappop(heap)
            if u == dst:
                return d
            if d > dist.get(u, 1e18):
                continue
            for j, v in adj_walk[u]:
                if j == k or j in bad_set or j in dropped or nodes[v][2] != lv:
                    continue
                o = edges[j]
                if (
                    (o.get('closed') and not e.get('closed'))
                    or (o.get('wheelchair') is False and e.get('wheelchair') is not False)
                    or (steep(o) and not steep(e))
                ):
                    continue
                if (nd := d + o['len']) < dist.get(v, 1e18) and nd + (h := math.dist(nodes[v][:2], tgt[:2])) <= limit:
                    dist[v] = nd
                    heapq.heappush(heap, (nd + h, nd, v))
        return None

    for k, why in bad:
        e = edges[k]
        if e.get('oneway'):
            left.append((k, why, 'one-way'))
        elif one_way_round(k, e['a'], e['b']) is not None and one_way_round(k, e['b'], e['a']) is not None:
            dropped.add(k)
        elif path := way_round(
            level(int(round(nodes[e['a']][2]))),
            nodes[e['a']][:2],
            nodes[e['b']][:2],
            e['a'] in conn_end,
            e['b'] in conn_end,
            e['len'],
            bool(e.get('outdoor')),
        ):
            bent[k] = path
        else:
            left.append((k, why, 'no way round'))

    new_nodes, new_edges = [list(n) for n in nodes], []
    for k, e in enumerate(edges):
        if k in dropped:
            continue
        if k not in bent:
            new_edges.append(e)
            continue
        lv, base = nodes[e['a']][2], len(new_nodes)
        new_nodes += [[round(p[0], 2), round(p[1], 2), lv] for p in bent[k]]
        ids = [e['a'], *range(base, len(new_nodes)), e['b']]
        new_edges += [
            {**e, 'a': u, 'b': v, 'len': round(math.dist(new_nodes[u][:2], new_nodes[v][:2]), 2)}
            for u, v in zip(ids, ids[1:])
        ]
    lost = []
    if dropped or bent:
        before, after = signature(edges), signature(new_edges)
        lost = [(sf, s, sorted(before[k] - after[k])) for k in before if before[k] - after[k] for sf, _, s in [k]]
    print(
        f'  moved {moved}, dropped {len(dropped)}, bent {len(bent)}, left {len(left)}, +{len(new_nodes) - len(nodes)} nodes'
    )
    for k, why, how in left:
        a, b = nodes[edges[k]['a']], nodes[edges[k]['b']]
        print(
            f'    left: edge {edges[k]["a"]}-{edges[k]["b"]} ({a[0]:.0f}, {a[1]:.0f}) -> ({b[0]:.0f}, {b[1]:.0f}) level {a[2]:g}, {edges[k]["len"]:.0f} m: {",".join(why)} ({how})'
        )
    for sf, s, l in lost[:10]:
        print(f'    LOST ({"step-free" if sf else "walking"}): from node {s} no longer reaches {l}')
    if lost:
        raise SystemExit(f'{key}: repair would disconnect stops/entrances ({len(lost)}); nothing written')
    model['graph']['nodes'], model['graph']['edges'] = new_nodes, new_edges
    return bool(moved or dropped or bent)


def way_round(L, a, b, a_conn, b_conn, length, outdoor=False):
    corridor = LineString([a, b]).buffer(max(CORRIDOR[0], min(CORRIDOR[1], 0.45 * length)))
    if not outdoor and L.floor is None:
        return None
    room = (
        (corridor.difference(L.wells) if L.floor is not None and L.wells is not None else corridor)
        if outdoor
        else L.floor.intersection(corridor)
    )
    if L.block is not None:
        room = room.difference(L.block.buffer(CLEAR, quad_segs=4))
    for p, conn in ((a, a_conn), (b, b_conn)):
        disc = Point(p).buffer(APRON if conn else 0.8, quad_segs=6)
        if L.block is not None and not conn:
            disc = disc.difference(L.block.buffer(0.05))
        room = room.union(disc.intersection(corridor))
    if room.is_empty:
        return None
    x0, y0, x1, y1 = room.bounds
    nx, ny = int(math.ceil((x1 - x0) / CELL)) + 1, int(math.ceil((y1 - y0) / CELL)) + 1
    if nx * ny > 900_000:
        return None
    xs, ys = x0 + np.arange(nx) * CELL, y0 + np.arange(ny) * CELL
    free = shapely.contains_xy(room, *np.meshgrid(xs, ys, indexing='ij'))
    sa, sb = (
        (int(round((a[0] - x0) / CELL)), int(round((a[1] - y0) / CELL))),
        (int(round((b[0] - x0) / CELL)), int(round((b[1] - y0) / CELL))),
    )
    for s in (sa, sb):
        if not (0 <= s[0] < nx and 0 <= s[1] < ny):
            return None
        free[s] = True
    limit, D = detour_limit(length), math.sqrt(2) * CELL
    steps = [(1, 0, CELL), (-1, 0, CELL), (0, 1, CELL), (0, -1, CELL), (1, 1, D), (1, -1, D), (-1, 1, D), (-1, -1, D)]
    g, prev, tb, heap, found = {sa: 0.0}, {}, (xs[sb[0]], ys[sb[1]]), [(0.0, 0.0, sa)], False
    while heap:
        _, d, u = heapq.heappop(heap)
        if u == sb:
            found = True
            break
        if d > g.get(u, 1e18):
            continue
        for dx, dy, c in steps:
            v = (u[0] + dx, u[1] + dy)
            if (
                not (0 <= v[0] < nx and 0 <= v[1] < ny)
                or not free[v]
                or (dx and dy and not (free[u[0] + dx, u[1]] and free[u[0], u[1] + dy]))
            ):
                continue
            if (nd := d + c) < g.get(v, 1e18) and nd + (h := math.hypot(xs[v[0]] - tb[0], ys[v[1]] - tb[1])) <= limit:
                g[v], prev[v] = nd, u
                heapq.heappush(heap, (nd + h, nd, v))
    if not found:
        return None
    cells = [sb]
    while cells[-1] != sa:
        cells.append(prev[cells[-1]])
    pts = [a] + [(xs[i], ys[j]) for i, j in reversed(cells[1:-1])] + [b]
    room_p, out, i = prep(room.buffer(0.01)), [pts[0]], 0
    while i < len(pts) - 1:
        j = len(pts) - 1
        while j > i + 1 and not room_p.covers(LineString([pts[i], pts[j]])):
            j -= 1
        out.append(pts[j])
        i = j
    return out[1:-1] if len(out) >= 3 and sum(math.dist(p, q) for p, q in zip(out, out[1:])) <= limit else None


def main():
    args, dry = [a for a in sys.argv[1:] if not a.startswith('--')], '--dry' in sys.argv
    if not args:
        raise SystemExit(__doc__)
    key = args[0]
    mpath = os.path.join(ROOT, 'data/stations3d', key + '.js')
    (head, model), (_, solid) = read_js(mpath), read_js(os.path.join(ROOT, 'data/stations3d', key + '.solid.js'))
    changed = False
    for n in range(4):
        print(f'{key}, pass {n + 1}:')
        if not one_pass(key, model, solid):
            break
        changed = True
        if dry:
            break
    if dry or not changed:
        print('  (dry run: nothing written)' if dry else '  nothing written')
        return
    write_js(mpath, head, model)
    print(f'  wrote {os.path.relpath(mpath, ROOT)}')


if __name__ == '__main__':
    main()
