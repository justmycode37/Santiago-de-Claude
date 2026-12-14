#!/usr/bin/env python3
"""Do two engines give the same answers? Asks both every request of a fixed set (same_requests.py) and reports every
difference, exactly, and each method's latency (README.md, "Same answers").

    same.py --a http://127.0.0.1:8211 --b http://127.0.0.1:8212 --requests same-requests.jsonl --out DIR \
            [--threads 1] [--repeat 1] [--geom-tol 0.25] [--exact]
    same.py --a http://127.0.0.1:8211 --requests same-requests.jsonl --out DIR --only-latency [--repeat 3]

Writes DIR/diffs.jsonl (each request whose answers differ beyond tolerance: both answers and every path where they do),
DIR/within-tol.jsonl (each request differing only in ride-line geometry fields within tolerance), and DIR/summary.json
(per method: count, identical, within_tol, different, errors; latency p50/p95/max of A and of B in ms; geometry
deviation distribution p50/p95/max). Exits 1 if any answer differs beyond tolerance.

Geometry tolerance (docs/dach/plan.md, "Gates"):
  When --geom-tol > 0 (default 0.25 m; disable with --exact or --geom-tol 0 or --no-ignore), ONLY fields derived from
  the drawn line of a ride (`RideLeg.path`, `RideLeg.pathAt`, `RideLeg.bearing`, `Trip.path`, `Trip.pathAt`,
  `Position`/`Vehicle` `point`, `heading`, `frac`, `way`/`behind`/`onward.way` `HopWay`, and `Identify`'s `confidence`,
  `score`, `distanceM`, `bearingDiff`) are compared numerically:
    - polylines as polylines: symmetric max point-to-polyline distance (both ways) <= --geom-tol (m);
      for precision-5 `HopWay.path` (~1.1 m grid quantization on the wire), 1 ULP quantization (1.25 m) is allowed;
    - `pathAt` stop vertices: coordinate at each call's vertex index within --geom-tol (m);
    - headings / bearings within --heading-tol (default 5 deg, or within the angle between adjacent segments when the
      point lies within 2 m of a polyline vertex);
    - `Identify` integer `distanceM` within ceil(--geom-tol) (1 m), `score`/`confidence` within equivalent delta.
  Every other field (all routing, times, stops, walks, transfers, search, reverse, departures, due, match, meta,
  `straightHops`, `Walk.geometry`) is compared byte-exact.
"""
import argparse, concurrent.futures as cf, http.client, io, json, math, os, statistics, struct, sys, threading, time
import urllib.parse
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from kante_client import SERVICE, AGENT, KanteError, _frames, _status, _trailers, as_dict, message, pb  # noqa: E402

# Fields that differ between two runs of the same engine on the same request, by method: a path pattern ([] any
# index), and why (README.md). Nothing else is left out.
IGNORED = {
    'Plan': {'tookMs': "the search's own run time in ms"},
}
# What names the build, not the data: differs between two builds by design (--ignore-build leaves it out).
BUILD = {
    'GetMeta': {'commit': 'the commit the binary was built from', 'release': "the name of the binary's folder"},
}
# What the branch for more regions (docs/dach/contracts.md) adds to an answer and `main` has not got: left out always,
# so that the Swiss gate compares what both engines say. Only additions that cannot be left unset for Switzerland are
# here; every other added field is empty in a Swiss answer.
ADDED = {
    'GetMeta': {'regions': 'the regions the engine covers: main lists none', 'tiles': 'the static tiles the engine serves: main lists none'},
}
# How many paths of one request's difference to write (the count is always whole)
MAX_PATHS = 200
# Precision-5 HopWay.path grid step is 1e-5 deg (~1.11 m lat, ~0.76 m lon at 47 N); a 1-3 cm shift crossing a rounding
# boundary moves a vertex by one precision-5 step.
HOP_PREC5_QUANT_M = 1.25
# Local-metre vs 46.8 N cos-frame length ratio reaches ~1.8% at Swiss north/south borders (45.8 N / 47.8 N).
LEN_REL_TOL = 0.025


class Conn(threading.local):
    """One kept-alive connection to each engine, per thread."""

    def get(self, base):
        c = self.__dict__.setdefault('c', {})
        if base not in c:
            u = urllib.parse.urlsplit(base)
            c[base] = http.client.HTTPConnection(u.hostname, u.port or 80, timeout=300)
        return c[base]

    def drop(self, base):
        c = self.__dict__.get('c', {}).pop(base, None)
        if c:
            c.close()


CONN = Conn()


def call(base, method, body):
    """(the answer as a dict, or {'error': …}; seconds from sending to the answer's last byte)."""
    m = SERVICE.methods_by_name[method]
    data = message(getattr(pb, m.input_type.name), body).SerializeToString()
    frame = struct.pack('>BI', 0, len(data)) + data
    headers = {'Content-Type': 'application/grpc-web+proto', 'X-Grpc-Web': '1', 'Accept': 'application/grpc-web+proto',
               'User-Agent': AGENT}
    for attempt in range(2):
        try:
            c = CONN.get(base)
            t = time.perf_counter()
            c.request('POST', f'/kante.v1.Engine/{method}', frame, headers)
            r = c.getresponse()
            raw = r.read()
            secs = time.perf_counter() - t
            break
        except (http.client.HTTPException, OSError) as e:
            CONN.drop(base)
            if attempt:
                return {'error': f'UNAVAILABLE: {e}'}, 0.0
    else:
        raise AssertionError('unreachable')
    hdr = {k.lower(): v for k, v in r.getheaders()}
    try:
        return decode(hdr, r.status, raw, getattr(pb, m.output_type.name)), secs
    except KanteError as e:
        return {'error': str(e)}, secs


def decode(hdr, status, raw, cls):
    if 'grpc-status' in hdr:  # trailers only
        err = _status(hdr)
        if err:
            raise err
        if not raw:
            raise KanteError('INTERNAL', 'no answer')
    if status != 200:
        raise KanteError('UNAVAILABLE', f'HTTP {status}')
    out = None
    for flag, data in _frames(io.BytesIO(raw).read):
        if flag & 0x80:
            err = _status(_trailers(data))
            if err:
                raise err
            break
        if out is None:
            out = as_dict(cls.FromString(data))
    if out is None:
        raise KanteError('INTERNAL', 'no answer')
    return out


def ignore(method, x):
    """The answer without the IGNORED fields of its method."""
    pats = [p.split('.') for p in {**IGNORED.get(method, {}), **ADDED.get(method, {})}]

    def drop(v, pat):
        if not pat or v is None:
            return
        head, rest = pat[0], pat[1:]
        key, idx = (head[:-2], True) if head.endswith('[]') else (head, False)
        if not isinstance(v, dict) or key not in v:
            return
        if not rest and not idx:
            del v[key]
        elif idx:
            for e in v[key]:
                drop(e, rest)
        else:
            drop(v[key], rest)
    for p in pats:
        drop(x, p)
    return x


# ------------------------------------------------------------------ geometry helpers

def _is_coord(v):
    return isinstance(v, dict) and 'lat' in v and 'lon' in v and len(v) == 2


def coord_dist_m(a, b):
    """Distance in local metres between two {'lat', 'lon'} dicts."""
    lat0 = 0.5 * (a['lat'] + b['lat'])
    dy = (a['lat'] - b['lat']) * 111319.49079327358
    dx = (a['lon'] - b['lon']) * 111319.49079327358 * math.cos(math.radians(lat0))
    return math.hypot(dx, dy)


def angle_diff_deg(a, b):
    d = abs(a - b) % 360.0
    return 360.0 - d if d > 180.0 else d


def _seg_dist_sq(px, py, ax, ay, bx, by):
    vx, vy = bx - ax, by - ay
    denom = vx * vx + vy * vy
    if denom <= 0.0:
        dx, dy = px - ax, py - ay
        return dx * dx + dy * dy
    t = ((px - ax) * vx + (py - ay) * vy) / denom
    if t <= 0.0:
        dx, dy = px - ax, py - ay
    elif t >= 1.0:
        dx, dy = px - bx, py - by
    else:
        dx, dy = px - (ax + t * vx), py - (ay + t * vy)
    return dx * dx + dy * dy


def _directed_polyline_max_m(pts_a, xy_a, xy_b):
    """Exact max_{p in A} dist(p, polyline B) in metres, plus the worst coord in A."""
    nb = len(xy_b)
    if nb == 0:
        return float('inf'), pts_a[0] if pts_a else None
    if nb == 1:
        bx, by = xy_b[0]
        worst_sq, worst_i = -1.0, 0
        for i, (px, py) in enumerate(xy_a):
            d2 = (px - bx) ** 2 + (py - by) ** 2
            if d2 > worst_sq:
                worst_sq, worst_i = d2, i
        return math.sqrt(max(worst_sq, 0.0)), pts_a[worst_i]

    # Precompute segment bounding boxes and a 20 m spatial grid for exact O(|A|+|B|) lookups
    nseg = nb - 1
    segs = []
    grid = {}
    CELL = 20.0
    for j in range(nseg):
        ax, ay = xy_b[j]
        bx, by = xy_b[j + 1]
        x0, x1 = (ax, bx) if ax < bx else (bx, ax)
        y0, y1 = (ay, by) if ay < by else (by, ay)
        segs.append((ax, ay, bx, by, x0, x1, y0, y1))
        gx0, gx1 = int(math.floor(x0 / CELL)), int(math.floor(x1 / CELL))
        gy0, gy1 = int(math.floor(y0 / CELL)), int(math.floor(y1 / CELL))
        # Guard against huge single straight-line segments spanning hundreds of cells
        if (gx1 - gx0 + 1) * (gy1 - gy0 + 1) <= 64:
            for gx in range(gx0, gx1 + 1):
                for gy in range(gy0, gy1 + 1):
                    grid.setdefault((gx, gy), []).append(j)
        else:
            grid.setdefault(None, []).append(j)
    long_segs = grid.get(None, ())

    worst_sq = 0.0
    worst_i = 0
    hint = 0
    for i, (px, py) in enumerate(xy_a):
        # Local window around previous matched segment gives a tight upper bound immediately
        lo = 0 if hint < 8 else hint - 8
        hi = nseg if hint + 24 > nseg else hint + 24
        best_sq = float('inf')
        best_j = hint
        for j in range(lo, hi):
            ax, ay, bx, by, _x0, _x1, _y0, _y1 = segs[j]
            d2 = _seg_dist_sq(px, py, ax, ay, bx, by)
            if d2 < best_sq:
                best_sq = d2
                best_j = j
        # Exact verification using the spatial grid when best_d <= 2*CELL, else full bbox-pruned scan
        if best_sq > 1e-8:
            best_d = math.sqrt(best_sq)
            if best_d <= 2.0 * CELL:
                gx0 = int(math.floor((px - best_d) / CELL))
                gx1 = int(math.floor((px + best_d) / CELL))
                gy0 = int(math.floor((py - best_d) / CELL))
                gy1 = int(math.floor((py + best_d) / CELL))
                for gx in range(gx0, gx1 + 1):
                    for gy in range(gy0, gy1 + 1):
                        for j in grid.get((gx, gy), ()):
                            if lo <= j < hi:
                                continue
                            ax, ay, bx, by, x0, x1, y0, y1 = segs[j]
                            if px + best_d < x0 or px - best_d > x1 or py + best_d < y0 or py - best_d > y1:
                                continue
                            d2 = _seg_dist_sq(px, py, ax, ay, bx, by)
                            if d2 < best_sq:
                                best_sq = d2
                                best_d = math.sqrt(best_sq)
                                best_j = j
                for j in long_segs:
                    if lo <= j < hi:
                        continue
                    ax, ay, bx, by, x0, x1, y0, y1 = segs[j]
                    if px + best_d < x0 or px - best_d > x1 or py + best_d < y0 or py - best_d > y1:
                        continue
                    d2 = _seg_dist_sq(px, py, ax, ay, bx, by)
                    if d2 < best_sq:
                        best_sq = d2
                        best_d = math.sqrt(best_sq)
                        best_j = j
            else:
                for j in range(nseg):
                    if lo <= j < hi:
                        continue
                    ax, ay, bx, by, x0, x1, y0, y1 = segs[j]
                    if px + best_d < x0 or px - best_d > x1 or py + best_d < y0 or py - best_d > y1:
                        continue
                    d2 = _seg_dist_sq(px, py, ax, ay, bx, by)
                    if d2 < best_sq:
                        best_sq = d2
                        best_d = math.sqrt(best_sq)
                        best_j = j
        hint = best_j
        if best_sq > worst_sq:
            worst_sq = best_sq
            worst_i = i
    return math.sqrt(worst_sq), pts_a[worst_i]


def polyline_dist_m(a, b):
    """Symmetric max point-to-polyline distance (both directions) in metres, plus worst coord."""
    if a == b:
        return 0.0, None
    if not a or not b:
        return float('inf'), (a[0] if a else (b[0] if b else None))
    lat0 = a[0]['lat']
    lon0 = a[0]['lon']
    ky = 111319.49079327358
    kx = ky * math.cos(math.radians(lat0))
    xy_a = [((p['lon'] - lon0) * kx, (p['lat'] - lat0) * ky) for p in a]
    xy_b = [((p['lon'] - lon0) * kx, (p['lat'] - lat0) * ky) for p in b]
    d1, c1 = _directed_polyline_max_m(a, xy_a, xy_b)
    d2, c2 = _directed_polyline_max_m(b, xy_b, xy_a)
    return (d1, c1) if d1 >= d2 else (d2, c2)


def _near_vertex_of(pt, poly, radius_m=2.5):
    """True when `pt` is within `radius_m` of an interior vertex of `poly` (where heading jumps across a bend)."""
    if not pt or not poly or len(poly) < 3:
        return False
    for v in poly[1:-1]:
        if coord_dist_m(pt, v) <= radius_m:
            return True
    return False


# ------------------------------------------------------------------ diff with optional ride-line tolerance

def diff(a, b, path='', out=None, geom_tol=None, devs=None, method=None, ctx=None):
    """Every path where a and b differ beyond tolerance: [path, a's value, b's value].

    When `geom_tol` is None (exact mode), compares byte-exact. When `geom_tol` is a dict
    {'m': 0.25, 'deg': 5.0}, fields derived from a ride's drawn line are compared within tolerance
    and every non-zero deviation is appended to `devs` as {'kind', 'val', 'path', 'coord', 'within'}.
    """
    out = [] if out is None else out
    if isinstance(a, dict) and isinstance(b, dict):
        # Track semantic context so tolerance applies ONLY to ride-line derived fields
        my_ctx = ctx
        if path == '' and method == 'GetTrip':
            my_ctx = 'trip'
        elif path == '' and method == 'Identify':
            my_ctx = 'identify'
        elif a.get('type') == 'ride' and b.get('type') == 'ride':
            my_ctx = 'ride'
        elif a.get('type') == 'walk' or b.get('type') == 'walk':
            my_ctx = 'walk'
        elif (path == 'position' or path.endswith('.position')) and my_ctx == 'trip':
            my_ctx = 'vehicle'
        elif method == 'Vehicles' and path.startswith('vehicles[') and path.endswith(']'):
            my_ctx = 'vehicle'
        elif my_ctx == 'vehicle' and (path.endswith('.way') or path.endswith('.behind')):
            my_ctx = 'hopway'
        elif my_ctx == 'vehicle' and path.endswith('.onward'):
            my_ctx = 'onward'
        elif my_ctx == 'onward' and path.endswith('.way'):
            my_ctx = 'hopway'
        elif my_ctx == 'hopway' and path.endswith('.span'):
            my_ctx = 'hopway_span'
        elif my_ctx == 'hopway' and path.endswith('.motion'):
            my_ctx = 'hopway_motion'
        elif my_ctx == 'identify' and path.startswith('candidates[') and path.endswith(']'):
            my_ctx = 'id_cand'
        elif my_ctx == 'id_cand' and path.endswith('.evidence'):
            my_ctx = 'id_ev'

        for k in list(a) + [k for k in b if k not in a]:
            p = f'{path}.{k}' if path else k
            if k not in b:
                out.append([p, a[k], '<absent>'])
            elif k not in a:
                out.append([p, '<absent>', b[k]])
            elif geom_tol is not None and _compare_tol_field(k, p, a, b, my_ctx, geom_tol, out, devs):
                continue
            else:
                diff(a[k], b[k], p, out, geom_tol, devs, method, my_ctx)
    elif isinstance(a, list) and isinstance(b, list):
        for i in range(max(len(a), len(b))):
            p = f'{path}[{i}]'
            if i >= len(b):
                out.append([p, a[i], '<absent>'])
            elif i >= len(a):
                out.append([p, '<absent>', b[i]])
            else:
                diff(a[i], b[i], p, out, geom_tol, devs, method, ctx)
    elif a != b or type(a) is not type(b):
        out.append([path, a, b])
    return out


def _record_dev(devs, kind, val, path, coord, within):
    if devs is not None and val > 0:
        devs.append({'kind': kind, 'val': round(float(val), 4), 'path': path, 'coord': coord, 'within': within})


def _compare_tol_field(k, p, parent_a, parent_b, ctx, tol, out, devs):
    """Return True if field `k` in `ctx` is handled under ride-line geometry tolerance."""
    va, vb = parent_a[k], parent_b[k]
    tol_m = tol['m']
    tol_deg = tol['deg']

    # 1. RideLeg / Trip: `path`, `pathAt`, `bearing`
    if ctx in ('ride', 'trip'):
        if k == 'path' and isinstance(va, list) and isinstance(vb, list):
            if va == vb:
                return True
            d, coord = polyline_dist_m(va, vb)
            ok = d <= tol_m
            _record_dev(devs, 'path_m', d, p, coord, ok)
            if not ok:
                out.append([p, f'polyline({len(va)} pts)', f'polyline({len(vb)} pts, max_dist={d:.3f}m at {coord})'])
            return True
        if k == 'pathAt' and isinstance(va, list) and isinstance(vb, list):
            if va == vb:
                return True
            if len(va) != len(vb):
                out.append([p, va, vb])
                return True
            pa, pb_pts = parent_a.get('path') or [], parent_b.get('path') or []
            max_d, worst_c = 0.0, None
            for idx, (ia, ib) in enumerate(zip(va, vb)):
                if ia >= len(pa) or ib >= len(pb_pts):
                    out.append([f'{p}[{idx}]', ia, ib])
                    return True
                d = coord_dist_m(pa[ia], pb_pts[ib])
                if d > max_d:
                    max_d, worst_c = d, pb_pts[ib]
            ok = max_d <= tol_m
            _record_dev(devs, 'point_m', max_d, p, worst_c, ok)
            if not ok:
                out.append([p, va, f'{vb} (max_stop_vertex_dist={max_d:.3f}m)'])
            return True
        if k == 'bearing' and isinstance(va, (int, float)) and isinstance(vb, (int, float)):
            if va == vb:
                return True
            ad = angle_diff_deg(va, vb)
            ok = ad <= tol_deg
            _record_dev(devs, 'heading_deg', ad, p, None, ok)
            if not ok:
                out.append([p, va, f'{vb} (diff={ad:.2f}deg)'])
            return True

    # 2. Position / Vehicle: `point`, `heading`, `frac`
    if ctx == 'vehicle':
        if k == 'point' and _is_coord(va) and _is_coord(vb):
            if va == vb:
                return True
            d = coord_dist_m(va, vb)
            ok = d <= tol_m
            _record_dev(devs, 'point_m', d, p, vb, ok)
            if not ok:
                out.append([p, va, f'{vb} (dist={d:.3f}m)'])
            return True
        if k == 'heading' and isinstance(va, (int, float)) and isinstance(vb, (int, float)):
            if va == vb:
                return True
            ad = angle_diff_deg(va, vb)
            way_a = (parent_a.get('way') or {}).get('path') or []
            way_b = (parent_b.get('way') or {}).get('path') or []
            pt = parent_b.get('point') or parent_a.get('point')
            near_v = _near_vertex_of(pt, way_a) or _near_vertex_of(pt, way_b)
            ok = ad <= tol_deg or (near_v and ad <= 45.0)
            _record_dev(devs, 'heading_deg', ad, p, pt, ok)
            if not ok:
                out.append([p, va, f'{vb} (diff={ad:.2f}deg, near_vertex={near_v})'])
            return True
        if k == 'frac' and isinstance(va, (int, float)) and isinstance(vb, (int, float)):
            if va == vb:
                return True
            hop_len = ((parent_a.get('way') or {}).get('motion') or {}).get('lenM') or 100.0
            df = abs(va - vb)
            ok = df <= max(0.002, tol_m / max(hop_len, 10.0))
            _record_dev(devs, 'frac', df, p, parent_b.get('point'), ok)
            if not ok:
                out.append([p, va, f'{vb} (diff={df:.6f})'])
            return True

    # 3. HopWay: precision-5 `path`, `span`, `motion`
    if ctx == 'hopway' and k == 'path' and isinstance(va, list) and isinstance(vb, list):
        if va == vb:
            return True
        d, coord = polyline_dist_m(va, vb)
        lim = max(tol_m, HOP_PREC5_QUANT_M)
        ok = d <= lim
        _record_dev(devs, 'hop_path_m', d, p, coord, ok)
        if not ok:
            out.append([p, f'hop_polyline({len(va)} pts)', f'hop_polyline({len(vb)} pts, max_dist={d:.3f}m at {coord})'])
        return True
    if ctx == 'hopway_span' and k in ('start', 'end') and isinstance(va, (int, float)) and isinstance(vb, (int, float)):
        if va == vb:
            return True
        ds = abs(va - vb)
        ok = ds <= 0.01
        _record_dev(devs, 'span', ds, p, None, ok)
        if not ok:
            out.append([p, va, f'{vb} (diff={ds:.5f})'])
        return True
    if ctx == 'hopway_motion' and k in ('lenM', 'accel', 'brake', 'cruise') and isinstance(va, (int, float)) and isinstance(vb, (int, float)):
        if va == vb:
            return True
        dm = abs(va - vb)
        if k == 'lenM':
            ok = dm <= max(tol_m, LEN_REL_TOL * max(abs(va), abs(vb)))
            _record_dev(devs, 'len_m', dm, p, None, ok)
        else:
            ok = dm <= max(0.02, LEN_REL_TOL * max(abs(va), abs(vb)))
            _record_dev(devs, 'motion', dm, p, None, ok)
        if not ok:
            out.append([p, va, f'{vb} (diff={dm:.4f})'])
        return True

    # 4. Identify: `confidence`, `score`, `evidence.distanceM`, `evidence.bearingDiff`
    if ctx == 'identify' and k == 'confidence' and isinstance(va, (int, float)) and isinstance(vb, (int, float)):
        if va == vb:
            return True
        ds = abs(va - vb)
        ok = ds <= 0.02
        _record_dev(devs, 'identify_score', ds, p, None, ok)
        if not ok:
            out.append([p, va, f'{vb} (diff={ds:.5f})'])
        return True
    if ctx == 'id_cand' and k == 'score' and isinstance(va, (int, float)) and isinstance(vb, (int, float)):
        if va == vb:
            return True
        ds = abs(va - vb)
        ok = ds <= 0.02
        _record_dev(devs, 'identify_score', ds, p, None, ok)
        if not ok:
            out.append([p, va, f'{vb} (diff={ds:.5f})'])
        return True
    if ctx == 'id_ev':
        if k == 'distanceM' and isinstance(va, (int, float)) and isinstance(vb, (int, float)):
            if va == vb:
                return True
            dd = abs(va - vb)
            ok = dd <= max(1, math.ceil(tol_m))
            _record_dev(devs, 'identify_dist_m', dd, p, None, ok)
            if not ok:
                out.append([p, va, f'{vb} (diff={dd}m)'])
            return True
        if k == 'bearingDiff' and isinstance(va, (int, float)) and isinstance(vb, (int, float)):
            if va == vb:
                return True
            ad = abs(va - vb)
            ok = ad <= tol_deg
            _record_dev(devs, 'heading_deg', ad, p, None, ok)
            if not ok:
                out.append([p, va, f'{vb} (diff={ad:.2f}deg)'])
            return True

    return False


def pct(xs, p):
    """The p-th percentile of sorted, non-empty xs (nearest rank below)."""
    return xs[min(len(xs) - 1, int(p / 100 * len(xs)))]


def lat(xs):
    ms = sorted(x * 1000 for x in xs)
    return {'p50': round(pct(ms, 50), 2), 'p95': round(pct(ms, 95), 2), 'max': round(ms[-1], 2)} if ms else None


def dist_summary(vals):
    if not vals:
        return None
    s = sorted(vals, key=lambda x: x['val'])
    nums = [x['val'] for x in s]
    worst = s[-1]
    return {
        'count': len(s),
        'p50': round(pct(nums, 50), 4),
        'p95': round(pct(nums, 95), 4),
        'max': round(worst['val'], 4),
        'worst_id': worst['id'],
        'worst_path': worst['path'],
        'worst_coord': worst['coord'],
    }


def ask(engines, req, repeat):
    """Each engine's answer (its first, IGNORED fields left out), its time (median of the repeats), and whether its
    repeats all agree."""
    res = []
    for _ in range(repeat):
        for e in engines:
            res.append((e, *call(e, req['method'], req['body'])))
    out = []
    for e in engines:
        mine = [(ignore(req['method'], a), s) for x, a, s in res if x == e]
        answers = [json.dumps(a, sort_keys=True) for a, _ in mine]
        out.append({'answer': mine[0][0], 'secs': statistics.median(s for _, s in mine), 'stable': len(set(answers)) == 1})
    return out


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--a', required=True, help='the reference engine')
    ap.add_argument('--b', help='the engine compared with it')
    ap.add_argument('--requests', required=True, help='same_requests.py output (JSON lines)')
    ap.add_argument('--out', required=True)
    ap.add_argument('--threads', type=int, default=1)
    ap.add_argument('--repeat', type=int, default=1)
    ap.add_argument('--only', help='methods to ask, comma-separated (default: all)')
    ap.add_argument('--only-latency', action='store_true', help='ask only --a, and report its latency')
    ap.add_argument('--ignore-build', action='store_true', help="leave out what names the build (BUILD): GetMeta's commit and release")
    ap.add_argument('--no-ignore', action='store_true', help='leave out nothing (to find what differs run to run)')
    ap.add_argument('--geom-tol', type=float, default=0.25, help='ride-line point/polyline tolerance in metres (default: 0.25; 0 disables)')
    ap.add_argument('--heading-tol', type=float, default=5.0, help='ride-line heading/bearing tolerance in degrees (default: 5.0)')
    ap.add_argument('--exact', action='store_true', help='disable geometry tolerance (byte-exact comparison on all fields)')
    args = ap.parse_args()
    if not args.only_latency and not args.b:
        ap.error('--b is needed (or --only-latency)')
    with open(args.requests, encoding='utf-8') as f:
        reqs = [json.loads(x) for x in f if x.strip()]
    if args.only:
        only = set(args.only.split(','))
        reqs = [r for r in reqs if r['method'] in only]
    engines = [args.a] if args.only_latency else [args.a, args.b]
    if args.no_ignore:
        IGNORED.clear()
        ADDED.clear()
        geom_tol = None
    else:
        if args.ignore_build:
            for m, fields in BUILD.items():
                IGNORED.setdefault(m, {}).update(fields)
        geom_tol = None if (args.exact or args.geom_tol <= 0) else {'m': args.geom_tol, 'deg': args.heading_tol}
    os.makedirs(args.out, exist_ok=True)

    t0 = time.time()
    with cf.ThreadPoolExecutor(args.threads) as pool:
        futs = [pool.submit(ask, engines, r, args.repeat) for r in reqs]
        results = []
        for i, f in enumerate(futs):
            results.append(f.result())
            if i % 500 == 499:
                print(f'  {i + 1}/{len(reqs)}', file=sys.stderr)

    summary, methods = {}, []
    for r in reqs:
        if r['method'] not in methods:
            methods.append(r['method'])
    for m in methods:
        summary[m] = {'count': 0, 'identical': 0, 'within_tol': 0, 'different': 0, 'errors_a': 0, 'unstable_a': 0}
        if not args.only_latency:
            summary[m].update(errors_b=0, unstable_b=0)
    secs = {m: [[] for _ in engines] for m in methods}
    ndiff = 0
    nwithin = 0
    dev_by_kind = {}
    beyond_list = []
    with open(os.path.join(args.out, 'diffs.jsonl'), 'w', encoding='utf-8', newline='\n') as fd, \
            open(os.path.join(args.out, 'within-tol.jsonl'), 'w', encoding='utf-8', newline='\n') as fw, \
            open(os.path.join(args.out, 'unstable.jsonl'), 'w', encoding='utf-8', newline='\n') as fu:
        for r, res in zip(reqs, results):
            s = summary[r['method']]
            s['count'] += 1
            for name, x, sec in zip('ab', res, secs[r['method']]):
                sec.append(x['secs'])
                if 'error' in x['answer']:
                    s[f'errors_{name}'] += 1
                if not x['stable']:
                    s[f'unstable_{name}'] += 1
                    fu.write(json.dumps({'id': r['id'], 'engine': name, 'request': r['body']}, ensure_ascii=False) + '\n')
            if args.only_latency:
                continue
            devs = [] if geom_tol is not None else None
            d = diff(res[0]['answer'], res[1]['answer'], geom_tol=geom_tol, devs=devs, method=r['method'])
            if devs:
                for dv in devs:
                    dev_by_kind.setdefault(dv['kind'], []).append({'id': r['id'], **dv})
            if d:
                ndiff += 1
                s['different'] += 1
                beyond_list.append({'id': r['id'], 'method': r['method'], 'paths': len(d), 'first': d[0]})
                fd.write(json.dumps({'id': r['id'], 'method': r['method'], 'request': r['body'], 'paths': len(d),
                                     'diff': d[:MAX_PATHS], 'a': res[0]['answer'], 'b': res[1]['answer']}, ensure_ascii=False) + '\n')
            elif devs:
                nwithin += 1
                s['within_tol'] += 1
                max_by_kind = {}
                for dv in devs:
                    k = dv['kind']
                    if k not in max_by_kind or dv['val'] > max_by_kind[k]:
                        max_by_kind[k] = dv['val']
                fw.write(json.dumps({'id': r['id'], 'method': r['method'], 'fields': len(devs),
                                     'max_dev': max_by_kind}, ensure_ascii=False) + '\n')
            else:
                s['identical'] += 1
    for m in methods:
        for name, sec in zip('ab', secs[m]):
            summary[m][f'latency_ms_{name}'] = lat(sec)
        if args.only_latency:
            del summary[m]['identical'], summary[m]['within_tol'], summary[m]['different']
    total = {k: sum(s.get(k, 0) for s in summary.values())
             for k in ('count', 'identical', 'within_tol', 'different', 'errors_a', 'errors_b')}
    geom_report = None
    if geom_tol is not None and not args.only_latency:
        geom_report = {
            'tol_m': geom_tol['m'],
            'tol_deg': geom_tol['deg'],
            'hop_prec5_quant_m': HOP_PREC5_QUANT_M,
            'len_rel_tol': LEN_REL_TOL,
            'within_tol_requests': nwithin,
            'beyond_tol_requests': ndiff,
            'deviations': {k: dist_summary(v) for k, v in sorted(dev_by_kind.items())},
        }
    out = {'a': args.a, 'b': args.b, 'requests': args.requests, 'threads': args.threads, 'repeat': args.repeat,
           'seconds': round(time.time() - t0, 1), 'ignored': IGNORED, 'geom_tol': geom_report,
           'total': total, 'methods': summary}
    with open(os.path.join(args.out, 'summary.json'), 'w', encoding='utf-8', newline='\n') as f:
        json.dump(out, f, indent=1, ensure_ascii=False)
    w = max(len(m) for m in methods)
    for m in methods:
        s = summary[m]
        la, lb = s['latency_ms_a'], s.get('latency_ms_b')
        line = f"{m:<{w}} {s['count']:5}"
        if not args.only_latency:
            if geom_tol is not None:
                line += f"  exact {s['identical']:5}  tol {s['within_tol']:4}  differ {s['different']:4}  err {s['errors_a']}/{s['errors_b']}"
            else:
                line += f"  same {s['identical']:5}  differ {s['different']:4}  err {s['errors_a']}/{s['errors_b']}"
        line += f"  A p50/p95/max {la['p50']:.1f}/{la['p95']:.1f}/{la['max']:.1f} ms"
        if lb:
            line += f"  B {lb['p50']:.1f}/{lb['p95']:.1f}/{lb['max']:.1f} ms"
        print(line)
    if not args.only_latency:
        if geom_report:
            print(f"\nGeometry tolerance (<= {geom_tol['m']} m, <= {geom_tol['deg']} deg; HopWay prec-5 <= {HOP_PREC5_QUANT_M} m): "
                  f"{nwithin} requests differ only within tolerance")
            for k, ds in geom_report['deviations'].items():
                print(f"  {k:<16} n={ds['count']:5}  p50={ds['p50']}  p95={ds['p95']}  max={ds['max']}  (worst: {ds['worst_id']} {ds['worst_path']})")
        print(f'{ndiff} of {len(reqs)} requests differ beyond tolerance ({args.out}/diffs.jsonl)')
        for b in beyond_list:
            print(f"  DIFF {b['id']:<18} ({b['paths']} paths) {b['first'][0]}: {str(b['first'][1])[:60]} -> {str(b['first'][2])[:60]}")
    sys.exit(1 if ndiff else 0)


if __name__ == '__main__':
    main()
