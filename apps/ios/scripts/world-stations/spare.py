"""Platforms for stations the survey has none of: OpenStreetMap's, else a short one along the track, and stairs beside it where a funicular is steep."""

import numpy as np, shapely, shapely.ops
import rasters, ways


def beside(line, lines):
    """A platform drawn as a line: 2.8 m wide, or if a track is right beside it from there to the line's other side."""
    if line.distance(lines) > 2.9:
        return line.buffer(1.4, cap_style='flat')
    return max(
        shapely.get_parts(line.buffer(2.8, cap_style='flat').difference(lines.buffer(1.52, cap_style='flat'))),
        key=lambda q: q.area,
        default=shapely.Polygon(),
    )


def edges(core, lines):
    """Outlines from the edges alone: what lies between two of one platform, or 3 m behind one."""
    es = [
        shapely.LineString(p)
        for _, _, p, t in ways.around(core, 60)[1]
        if t.get('railway') == 'platform_edge' and ways.layer_of(t) >= 0
    ]
    out = []
    used = set()
    for i, a in enumerate(es):
        for j in range(i + 1, len(es)):
            b = es[j]
            q = shapely.convex_hull(shapely.union_all([a, b]))
            inner = q.buffer(-0.3)
            if (
                {i, j} & used
                or not 2 < a.distance(b) < 14
                or q.area > 14 * max(a.length, b.length)
                or shapely.intersection(lines, inner).length > 0.2 * min(a.length, b.length)
            ):
                continue
            used |= {i, j}
            out.append(q)
    for i, a in enumerate(es):
        if i in used or a.length < 8:
            continue
        behind = max(
            (a.buffer(3 * g, single_sided=True) for g in (1, -1)),
            key=lambda q: q.distance(lines) if q.disjoint(lines) else -1,
        )
        if behind.geom_type == 'Polygon' and behind.disjoint(lines):
            out.append(behind)
    return out


def polygons(s, core, rail):
    """(outlines, flights)"""
    tracks = [shapely.LineString(t['xyz'][:, :2]) for t in rail.ts if not t['street']]
    if not tracks:
        return [], []
    lines = shapely.union_all(tracks)
    out = []
    for _, _, p, t in ways.around(core, 60)[1]:
        if (
            'platform' not in (t.get('railway'), t.get('public_transport'))
            or t.get('bus') == 'yes'
            and t.get('train') != 'yes'
            or t.get('tram') == 'yes'
            and t.get('train') != 'yes'
            or ways.layer_of(t) < 0
        ):
            continue
        # (a bus's on the street below, as Central's under the Polybahn: `stops.py` has it)
        if t.get('highway') == 'platform' and t.get('railway') != 'platform' and t.get('train') != 'yes':
            continue
        line = shapely.LineString(p)
        shape = shapely.Polygon(p) if len(p) > 3 and p[0] == p[-1] and t.get('area') != 'no' else beside(line, lines)
        shape = shape if shape.is_valid else shape.buffer(0)
        if (
            shape.area < 8
            or shape.distance(lines) > 4
            or any(shape.intersection(q).area > 0.3 * shape.area for q in out)
        ):
            continue
        out.append(shape)
    out = out or edges(core, lines)
    if out:
        return out, []
    flights, had = [], []
    for x, y, *_ in s['places']:
        # (not beside a last bit of track inside the building)
        p = shapely.Point(x, y)
        k = int(np.argmin([l.distance(p) + 99 * (l.length < 3) for l in tracks]))
        l, t = tracks[k], rail.ts[k]
        if l.distance(p) > 45:
            continue
        at = l.project(p)
        m = l.interpolate(at)
        if any(m.distance(h) < 15 for h in had):
            continue
        had.append(m)
        steep = t['funicular']
        half = min(l.length / 2, 10.0 if steep or s['kind'] != 'rail' else 22.0)
        a, b = max(0, min(at - half, l.length - 2 * half)), min(l.length, max(at + half, 2 * half))
        piece = shapely.ops.substring(l, a, b)
        d = np.array(l.interpolate(min(l.length, at + 1)).coords[0]) - np.array(l.interpolate(max(0, at - 1)).coords[0])
        side = 1 if d[0] * (y - m.y) - d[1] * (x - m.x) >= 0 else -1
        near, wide = (1.5 if t['gauge'] < 1.2 else 1.69), 2.2
        # (not on the other track)
        for g in (side, -side):
            mid = piece.offset_curve(g * (near + wide / 2))
            others = [q for j, q in enumerate(tracks) if j != k]
            if mid.length > 3 and not any(q.distance(mid) < wide / 2 + 1.2 for q in others):
                break
        if mid.geom_type != 'LineString' or mid.length < 3:
            continue
        q = shapely.get_coordinates(shapely.segmentize(mid, 6))
        z = rail.at(q)[1]
        if not np.isfinite(z).all():
            continue
        fall = abs(z[-1] - z[0]) / mid.length
        if fall < 0.12:
            out.append(mid.buffer(wide / 2, cap_style='flat'))
            continue
        xyz = np.column_stack([q, z + 0.25])
        xyz = xyz if xyz[0, 2] > xyz[-1, 2] else xyz[::-1]
        flights.append(
            dict(
                kind='stairs',
                guess=True,
                xyz=xyz,
                width=1.8,
                steps=max(2, int(round(abs(z[-1] - z[0]) / 0.17))),
                well=False,
                line=shapely.LineString(xyz[:, :2]),
            )
        )
    return out, flights
