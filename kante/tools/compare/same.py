#!/usr/bin/env python3
"""Do two engines give the same answers? Asks both every request of a fixed set (same_requests.py) and reports every
difference, exactly, and each method's latency (README.md, "Same answers").

    same.py --a http://127.0.0.1:8211 --b http://127.0.0.1:8212 --requests same-requests.jsonl --out DIR \
            [--threads 1] [--repeat 1] [--interleaved] [--path-tol 2.0] [--geom-tol 0.25] [--accepted FILE] [--exact]
    same.py --a http://127.0.0.1:8211 --requests same-requests.jsonl --out DIR --only-latency [--repeat 3]

Writes DIR/diffs.jsonl (each request whose answers differ beyond tolerance and outside the accepted list),
DIR/within-tol.jsonl (each request differing only within ride-line tolerance or accepted known diffs), and
DIR/summary.json (per method: count, identical, within_tol, accepted, different, errors; latency p50/p95/max of A and
of B in ms, paired difference median + 95% CI in ms; geometry deviation distribution p50/p95/max). Exits 1 if any
unaccepted difference remains.

Geometry tolerance and accepted list (commit 437c9638):
  When enabled (default; disable with --exact or --no-ignore), ONLY fields derived from the drawn line of a ride
  (`RideLeg.path`, `RideLeg.pathAt`, `RideLeg.bearing`, `Trip.path`, `Trip.pathAt`, `Position`/`Vehicle` `point`,
  `heading`, `frac`, `way`/`behind`/`onward.way` `HopWay`, and `Identify`'s `confidence`, `score`, `distanceM`,
  `bearingDiff`) are compared numerically:
    - drawn ride polylines (`path`, `HopWay.path`): symmetric max point-to-polyline distance <= --path-tol (default
      2.0 m: 1 m matcher simplification + ~1.1 m precision-5 encoding);
    - positions on an unchanged line (`pathAt` stop vertices, vehicle `point`): <= --geom-tol (default 0.25 m);
    - headings / bearings within --heading-tol (default 5 deg, relaxed near polyline vertices);
    - `Identify` integer `distanceM` within ceil(--geom-tol) (1 m), `score`/`confidence` within equivalent delta.
  If a ride polyline moves > --path-tol, it is split hop-by-hop via `pathAt` and each moved hop `(mode, line, from, to)`
  is checked against `--accepted` (default: `same-accepted.json` beside `same.py`). Only hops listed with verdict
  `"equal"` or `"better"` pass; any other hop > --path-tol fails and is printed one by one. Known single differences
  (e.g. a border-case quay side or 1 s `motion::fit` boundary) are also checked by exact `(request_id, path, a, b)`
  against `--accepted`. Every other field stays byte-exact.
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
# What the branch for more regions (docs/engine-contract.md, "Swiss answers stay as they were") adds to an answer and `main` has not got: left out always,
# so that the Swiss gate compares what both engines say. Only additions that cannot be left unset for Switzerland are
# here; every other added field is empty in a Swiss answer.
ADDED = {
    'GetMeta': {'regions': 'the regions the engine covers: main lists none', 'tiles': 'the static tiles the engine serves: main lists none'},
}
# Items the branch adds to a list both have, by method and field: left out of that list always, the rest compared.
HOLIDAYS_CREDIT = "Holidays: OpenHolidays, on © OpenStreetMap contributors' boundaries (ODbL)"
ADDED_ITEMS = {
    'GetMeta': {
        'features': {'holidays': 'the holidays of the regions (GetHolidays): main has none'},
        'attribution': {HOLIDAYS_CREDIT: "the holidays' credit (OpenHolidays on OpenStreetMap's boundaries, ODbL)"},
    },
}
# How many paths of one request's difference to write (the count is always whole)
MAX_PATHS = 200
# Local-metre vs 46.8 N cos-frame length ratio reaches ~1.8% at Swiss north/south borders (45.8 N / 47.8 N).
LEN_REL_TOL = 0.025
DEFAULT_ACCEPTED = Path(__file__).resolve().with_name('same-accepted.json')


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
    if isinstance(x, dict):
        for key, items in ADDED_ITEMS.get(method, {}).items():
            if isinstance(x.get(key), list):
                x[key] = [v for v in x[key] if v not in items]
    return x


# ------------------------------------------------------------------ accepted list

def load_accepted(path):
    """Load checked-in accepted moved hops and known single diffs from JSON."""
    if not path or not os.path.exists(path):
        return None
    raw = json.loads(Path(path).read_text(encoding='utf-8'))
    hops_ok = {}
    hops_worse = {}
    for h in raw.get('hops', []):
        key = (h.get('mode', ''), h.get('line', ''), h.get('from', ''), h.get('to', ''))
        verdict = (h.get('verdict') or '').lower()
        if verdict in ('better', 'equal'):
            hops_ok[key] = h
        else:
            hops_worse[key] = h
    singles = []
    for s in raw.get('single_diffs', []):
        if s.get('accepted', True):
            singles.append(s)
    return {'path': str(path), 'hops_ok': hops_ok, 'hops_worse': hops_worse, 'singles': singles}


def _match_single_diff(accepted, req_id, field_path, va, vb):
    if not accepted:
        return None
    for rule in accepted['singles']:
        if rule.get('id') != req_id:
            continue
        rp = rule.get('path')
        cp = rule.get('cascade_prefix')
        if rp and field_path == rp:
            if 'a' in rule and rule['a'] != va:
                continue
            if 'b' in rule and rule['b'] != vb:
                continue
            return rule
        if cp and (field_path == cp or field_path.startswith(cp + '.')):
            return rule
    return None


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


def _stop_names(parent, ctx):
    """Extract ordered stop station names for a RideLeg (`ride`) or Trip (`trip`)."""
    def name_of(call_obj):
        if not isinstance(call_obj, dict):
            return ''
        q = call_obj.get('quay') or {}
        return q.get('stationName') or call_obj.get('name') or ''

    if ctx == 'trip':
        return [name_of(c) for c in (parent.get('calls') or [])]
    if ctx == 'ride':
        calls = []
        if parent.get('from'):
            calls.append(parent['from'])
        calls.extend(parent.get('intermediate') or [])
        if parent.get('to'):
            calls.append(parent['to'])
        return [name_of(c) for c in calls]
    return []


def _moved_hops(parent_a, parent_b, ctx, path_tol_m):
    """Split a RideLeg/Trip polyline by `pathAt` into individual hops and return every hop moving > path_tol_m."""
    pa = parent_a.get('path') or []
    pb = parent_b.get('path') or []
    at_a = parent_a.get('pathAt') or []
    at_b = parent_b.get('pathAt') or []
    line_obj = parent_a.get('line') or {}
    mode = line_obj.get('mode', '')
    line = line_obj.get('name', '')
    names = _stop_names(parent_a, ctx)

    moved = []
    if len(at_a) == len(at_b) and len(at_a) >= 2 and len(names) == len(at_a):
        for i in range(len(at_a) - 1):
            a0, a1 = at_a[i], at_a[i + 1]
            b0, b1 = at_b[i], at_b[i + 1]
            if a1 < a0 or b1 < b0 or a1 >= len(pa) or b1 >= len(pb):
                continue
            seg_a = pa[a0:a1 + 1]
            seg_b = pb[b0:b1 + 1]
            if seg_a == seg_b:
                continue
            d, coord = polyline_dist_m(seg_a, seg_b)
            if d > path_tol_m:
                moved.append({
                    'hop_idx': i,
                    'mode': mode,
                    'line': line,
                    'from': names[i],
                    'to': names[i + 1],
                    'max_m': round(d, 3),
                    'coord': coord,
                })
        if moved:
            return moved

    # Fallback: whole leg/trip as one entry if pathAt missing/mismatched
    d, coord = polyline_dist_m(pa, pb)
    return [{
        'hop_idx': -1,
        'mode': mode,
        'line': line,
        'from': names[0] if names else '',
        'to': names[-1] if names else '',
        'max_m': round(d, 3),
        'coord': coord,
    }]


# ------------------------------------------------------------------ diff with optional ride-line tolerance & allowlist

def diff(a, b, path='', out=None, geom_tol=None, devs=None, method=None, ctx=None,
         accepted=None, accepted_hits=None, req_id=None, unaccepted_hops=None, _leg_moved=None):
    """Every path where a and b differ beyond tolerance and outside the accepted list.

    `geom_tol` is None (exact) or {'m': 0.25, 'path_m': 2.0, 'deg': 5.0}.
    """
    out = [] if out is None else out
    if isinstance(a, dict) and isinstance(b, dict):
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

        # Track whether this ride/trip has accepted moved hops (so its stop-vertex pathAt can move with the line)
        leg_moved_stops = set() if my_ctx in ('ride', 'trip') else _leg_moved

        # Ensure `path` is evaluated before `pathAt` inside a ride/trip so accepted moved hops populate leg_moved_stops
        keys = list(a) + [k for k in b if k not in a]
        if my_ctx in ('ride', 'trip') and 'path' in keys and 'pathAt' in keys:
            keys.remove('path')
            keys.insert(0, 'path')

        for k in keys:
            p = f'{path}.{k}' if path else k
            if k not in b:
                if _match_single_diff(accepted, req_id, p, a[k], '<absent>'):
                    if accepted_hits is not None:
                        accepted_hits.append({'kind': 'single', 'path': p})
                else:
                    out.append([p, a[k], '<absent>'])
            elif k not in a:
                if _match_single_diff(accepted, req_id, p, '<absent>', b[k]):
                    if accepted_hits is not None:
                        accepted_hits.append({'kind': 'single', 'path': p})
                else:
                    out.append([p, '<absent>', b[k]])
            elif geom_tol is not None and _compare_tol_field(
                k, p, a, b, my_ctx, geom_tol, out, devs,
                accepted=accepted, accepted_hits=accepted_hits, req_id=req_id,
                unaccepted_hops=unaccepted_hops, leg_moved_stops=leg_moved_stops,
            ):
                continue
            else:
                diff(a[k], b[k], p, out, geom_tol, devs, method, my_ctx,
                     accepted=accepted, accepted_hits=accepted_hits, req_id=req_id,
                     unaccepted_hops=unaccepted_hops, _leg_moved=leg_moved_stops)
    elif isinstance(a, list) and isinstance(b, list):
        for i in range(max(len(a), len(b))):
            p = f'{path}[{i}]'
            if i >= len(b):
                out.append([p, a[i], '<absent>'])
            elif i >= len(a):
                out.append([p, '<absent>', b[i]])
            else:
                diff(a[i], b[i], p, out, geom_tol, devs, method, ctx,
                     accepted=accepted, accepted_hits=accepted_hits, req_id=req_id,
                     unaccepted_hops=unaccepted_hops, _leg_moved=_leg_moved)
    elif a != b or type(a) is not type(b):
        if _match_single_diff(accepted, req_id, path, a, b):
            if accepted_hits is not None:
                accepted_hits.append({'kind': 'single', 'path': path})
        else:
            out.append([path, a, b])
    return out


def _record_dev(devs, kind, val, path, coord, within):
    if devs is not None and val > 0:
        devs.append({'kind': kind, 'val': round(float(val), 4), 'path': path, 'coord': coord, 'within': within})


def _compare_tol_field(k, p, parent_a, parent_b, ctx, tol, out, devs,
                       accepted=None, accepted_hits=None, req_id=None,
                       unaccepted_hops=None, leg_moved_stops=None):
    """Return True if field `k` in `ctx` is handled under ride-line geometry tolerance."""
    va, vb = parent_a[k], parent_b[k]
    tol_m = tol['m']
    path_tol_m = tol.get('path_m', tol_m)
    tol_deg = tol['deg']

    # 1. RideLeg / Trip: `path`, `pathAt`, `bearing`
    if ctx in ('ride', 'trip'):
        if k == 'path' and isinstance(va, list) and isinstance(vb, list):
            if va == vb:
                return True
            d, coord = polyline_dist_m(va, vb)
            ok = d <= path_tol_m
            _record_dev(devs, 'path_m', d, p, coord, ok)
            if not ok:
                hops = _moved_hops(parent_a, parent_b, ctx, path_tol_m)
                bad_hops = []
                for h in hops:
                    key = (h['mode'], h['line'], h['from'], h['to'])
                    if accepted and key in accepted['hops_ok']:
                        if accepted_hits is not None:
                            accepted_hits.append({'kind': 'hop', 'path': p, **h, 'verdict': accepted['hops_ok'][key]['verdict']})
                        if leg_moved_stops is not None and h['hop_idx'] >= 0:
                            leg_moved_stops.add(h['hop_idx'])
                            leg_moved_stops.add(h['hop_idx'] + 1)
                    else:
                        bad_hops.append(h)
                        if unaccepted_hops is not None:
                            verdict = accepted['hops_worse'][key]['verdict'] if (accepted and key in accepted['hops_worse']) else 'unlisted'
                            unaccepted_hops.append({'id': req_id, 'path': p, 'verdict': verdict, **h})
                if bad_hops:
                    desc = '; '.join(f"{h['mode']} {h['line']} {h['from']}->{h['to']} ({h['max_m']:.2f}m)" for h in bad_hops[:5])
                    out.append([p, f'polyline({len(va)} pts)', f'polyline({len(vb)} pts, max_dist={d:.3f}m; unaccepted: {desc})'])
            return True
        if k == 'pathAt' and isinstance(va, list) and isinstance(vb, list):
            if va == vb:
                return True
            if len(va) != len(vb):
                out.append([p, va, vb])
                return True
            pa, pb_pts = parent_a.get('path') or [], parent_b.get('path') or []
            # If the drawn line itself changed within path_tol (e.g. 1 m DP simplification),
            # a stop vertex on that line can shift up to path_tol; on an unchanged line, <= tol_m (0.25 m).
            line_changed = (pa != pb_pts)
            stop_lim = path_tol_m if line_changed else tol_m
            max_d, worst_c = 0.0, None
            max_unmoved_d, worst_unmoved_c = 0.0, None
            for idx, (ia, ib) in enumerate(zip(va, vb)):
                if ia >= len(pa) or ib >= len(pb_pts):
                    out.append([f'{p}[{idx}]', ia, ib])
                    return True
                d = coord_dist_m(pa[ia], pb_pts[ib])
                if d > max_d:
                    max_d, worst_c = d, pb_pts[ib]
                if leg_moved_stops is None or idx not in leg_moved_stops:
                    if d > max_unmoved_d:
                        max_unmoved_d, worst_unmoved_c = d, pb_pts[ib]
            ok = max_unmoved_d <= stop_lim
            _record_dev(devs, 'point_m', max_d, p, worst_c, ok)
            if not ok:
                if _match_single_diff(accepted, req_id, p, va, vb):
                    if accepted_hits is not None:
                        accepted_hits.append({'kind': 'single', 'path': p})
                else:
                    out.append([p, va, f'{vb} (max_stop_vertex_dist={max_unmoved_d:.3f}m at {worst_unmoved_c})'])
            return True
        if k == 'bearing' and isinstance(va, (int, float)) and isinstance(vb, (int, float)):
            if va == vb:
                return True
            ad = angle_diff_deg(va, vb)
            ok = ad <= tol_deg
            _record_dev(devs, 'heading_deg', ad, p, None, ok)
            if not ok:
                if _match_single_diff(accepted, req_id, p, va, vb):
                    if accepted_hits is not None:
                        accepted_hits.append({'kind': 'single', 'path': p})
                else:
                    out.append([p, va, f'{vb} (diff={ad:.2f}deg)'])
            return True

    # 2. Position / Vehicle: `point`, `heading`, `frac`
    if ctx == 'vehicle':
        if k == 'point' and _is_coord(va) and _is_coord(vb):
            if va == vb:
                return True
            d = coord_dist_m(va, vb)
            # 0.25 m on an unchanged line; if the simplified HopWay.path itself moved by d_way <= path_tol,
            # a vehicle interpolated on that simplified line may shift by up to min(path_tol, tol_m + d_way).
            way_a = (parent_a.get('way') or {}).get('path') or []
            way_b = (parent_b.get('way') or {}).get('path') or []
            pt_lim = tol_m
            if way_a and way_b and way_a != way_b:
                d_way, _ = polyline_dist_m(way_a, way_b)
                if d_way <= path_tol_m:
                    pt_lim = min(path_tol_m, tol_m + d_way)
            ok = d <= pt_lim
            _record_dev(devs, 'point_m', d, p, vb, ok)
            if not ok:
                if _match_single_diff(accepted, req_id, p, va, vb):
                    if accepted_hits is not None:
                        accepted_hits.append({'kind': 'single', 'path': p})
                else:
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
                if _match_single_diff(accepted, req_id, p, va, vb):
                    if accepted_hits is not None:
                        accepted_hits.append({'kind': 'single', 'path': p})
                else:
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
                if _match_single_diff(accepted, req_id, p, va, vb):
                    if accepted_hits is not None:
                        accepted_hits.append({'kind': 'single', 'path': p})
                else:
                    out.append([p, va, f'{vb} (diff={df:.6f})'])
            return True

    # 3. HopWay: precision-5 `path`, `span`, `motion`
    if ctx == 'hopway' and k == 'path' and isinstance(va, list) and isinstance(vb, list):
        if va == vb:
            return True
        d, coord = polyline_dist_m(va, vb)
        ok = d <= path_tol_m
        _record_dev(devs, 'hop_path_m', d, p, coord, ok)
        if not ok:
            if _match_single_diff(accepted, req_id, p, va, vb):
                if accepted_hits is not None:
                    accepted_hits.append({'kind': 'single', 'path': p})
            else:
                out.append([p, f'hop_polyline({len(va)} pts)', f'hop_polyline({len(vb)} pts, max_dist={d:.3f}m at {coord})'])
        return True
    if ctx == 'hopway_span' and k in ('start', 'end') and isinstance(va, (int, float)) and isinstance(vb, (int, float)):
        if va == vb:
            return True
        ds = abs(va - vb)
        ok = ds <= 0.01
        _record_dev(devs, 'span', ds, p, None, ok)
        if not ok:
            if _match_single_diff(accepted, req_id, p, va, vb):
                if accepted_hits is not None:
                    accepted_hits.append({'kind': 'single', 'path': p})
            else:
                out.append([p, va, f'{vb} (diff={ds:.5f})'])
        return True
    if ctx == 'hopway_motion' and k in ('lenM', 'accel', 'brake', 'cruise') and isinstance(va, (int, float)) and isinstance(vb, (int, float)):
        if va == vb:
            return True
        dm = abs(va - vb)
        if k == 'lenM':
            ok = dm <= max(path_tol_m, LEN_REL_TOL * max(abs(va), abs(vb)))
            _record_dev(devs, 'len_m', dm, p, None, ok)
        else:
            ok = dm <= max(0.02, LEN_REL_TOL * max(abs(va), abs(vb)))
            _record_dev(devs, 'motion', dm, p, None, ok)
        if not ok:
            if _match_single_diff(accepted, req_id, p, va, vb):
                if accepted_hits is not None:
                    accepted_hits.append({'kind': 'single', 'path': p})
            else:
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
            if _match_single_diff(accepted, req_id, p, va, vb):
                if accepted_hits is not None:
                    accepted_hits.append({'kind': 'single', 'path': p})
            else:
                out.append([p, va, f'{vb} (diff={ds:.5f})'])
        return True
    if ctx == 'id_cand' and k == 'score' and isinstance(va, (int, float)) and isinstance(vb, (int, float)):
        if va == vb:
            return True
        ds = abs(va - vb)
        ok = ds <= 0.02
        _record_dev(devs, 'identify_score', ds, p, None, ok)
        if not ok:
            if _match_single_diff(accepted, req_id, p, va, vb):
                if accepted_hits is not None:
                    accepted_hits.append({'kind': 'single', 'path': p})
            else:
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
                if _match_single_diff(accepted, req_id, p, va, vb):
                    if accepted_hits is not None:
                        accepted_hits.append({'kind': 'single', 'path': p})
                else:
                    out.append([p, va, f'{vb} (diff={dd}m)'])
            return True
        if k == 'bearingDiff' and isinstance(va, (int, float)) and isinstance(vb, (int, float)):
            if va == vb:
                return True
            ad = abs(va - vb)
            ok = ad <= tol_deg
            _record_dev(devs, 'heading_deg', ad, p, None, ok)
            if not ok:
                if _match_single_diff(accepted, req_id, p, va, vb):
                    if accepted_hits is not None:
                        accepted_hits.append({'kind': 'single', 'path': p})
                else:
                    out.append([p, va, f'{vb} (diff={ad:.2f}deg)'])
            return True

    return False


# ------------------------------------------------------------------ latency & paired CI

def pct(xs, p):
    """The p-th percentile of sorted, non-empty xs (nearest rank below)."""
    return xs[min(len(xs) - 1, int(p / 100 * len(xs)))]


def lat(xs):
    ms = sorted(x * 1000 for x in xs)
    return {'p50': round(pct(ms, 50), 2), 'p95': round(pct(ms, 95), 2), 'max': round(ms[-1], 2)} if ms else None


def paired_median_ci(secs_a, secs_b):
    """Distribution-free median and 95% CI of paired differences (B - A) in ms."""
    n = min(len(secs_a), len(secs_b))
    if n == 0:
        return None
    diffs = sorted((secs_b[i] - secs_a[i]) * 1000.0 for i in range(n))
    med = statistics.median(diffs)
    mean = sum(diffs) / n
    if n == 1:
        lo_idx = hi_idx = 0
    elif n <= 100:
        # Exact binomial 95% CI (two-sided alpha <= 0.05)
        denom = float(1 << n)
        cum = 0.0
        lo_idx = 0
        for k in range(n):
            p = math.comb(n, k) / denom
            if cum + p > 0.025:
                lo_idx = k
                break
            cum += p
        hi_idx = n - 1 - lo_idx
    else:
        # Normal approximation to binomial(n, 0.5)
        lo_idx = max(0, int(math.floor(0.5 * n - 1.96 * math.sqrt(n) / 2.0)))
        hi_idx = min(n - 1, int(math.ceil(0.5 * n + 1.96 * math.sqrt(n) / 2.0)) - 1)
    if lo_idx > hi_idx:
        lo_idx, hi_idx = 0, n - 1
    ref_p50 = lat(secs_a)['p50']
    lo, hi = diffs[lo_idx], diffs[hi_idx]
    out = {
        'n': n,
        'median_ms': round(med, 3),
        'ci95_low_ms': round(lo, 3),
        'ci95_high_ms': round(hi, 3),
        'mean_ms': round(mean, 3),
    }
    if ref_p50 and ref_p50 > 0:
        out['median_pct'] = round(med / ref_p50 * 100.0, 1)
        out['ci95_low_pct'] = round(lo / ref_p50 * 100.0, 1)
        out['ci95_high_pct'] = round(hi / ref_p50 * 100.0, 1)
    return out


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


def ask(engines, req, repeat, reverse_first=False):
    """Each engine's answer (its first, IGNORED fields left out), its time (median of the repeats), and whether its
    repeats all agree. When `reverse_first` is True, alternates B-then-A / A-then-B (for A, B, B, A interleaving)."""
    res = []
    for rep in range(repeat):
        flip = reverse_first ^ (rep % 2 == 1)
        order = list(reversed(engines)) if (len(engines) == 2 and flip) else list(engines)
        for e in order:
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
    ap.add_argument('--interleaved', action='store_true',
                    help='alternate A-B / B-A on consecutive requests (A, B, B, A ...) for load-robust paired timing')
    ap.add_argument('--only', help='methods to ask, comma-separated (default: all)')
    ap.add_argument('--only-latency', action='store_true', help='ask only --a, and report its latency')
    ap.add_argument('--ignore-build', action='store_true', help="leave out what names the build (BUILD): GetMeta's commit and release")
    ap.add_argument('--no-ignore', action='store_true', help='leave out nothing (to find what differs run to run)')
    ap.add_argument('--path-tol', type=float, default=2.0, help='ride drawn polyline tolerance in metres (default: 2.0)')
    ap.add_argument('--geom-tol', type=float, default=0.25, help='position on unchanged line tolerance in metres (default: 0.25; 0 disables)')
    ap.add_argument('--heading-tol', type=float, default=5.0, help='ride-line heading/bearing tolerance in degrees (default: 5.0)')
    ap.add_argument('--accepted', default=str(DEFAULT_ACCEPTED),
                    help='JSON list of accepted moved hops (equal/better) and known single diffs (default: same-accepted.json)')
    ap.add_argument('--no-accepted', action='store_true', help='do not apply same-accepted.json allowlist')
    ap.add_argument('--exact', action='store_true', help='disable geometry tolerance and accepted list (byte-exact on all fields)')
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
        ADDED_ITEMS.clear()
        geom_tol = None
        accepted = None
    else:
        if args.ignore_build:
            for m, fields in BUILD.items():
                IGNORED.setdefault(m, {}).update(fields)
        geom_tol = None if (args.exact or (args.geom_tol <= 0 and args.path_tol <= 0)) else {
            'm': args.geom_tol,
            'path_m': args.path_tol,
            'deg': args.heading_tol,
        }
        accepted = None if (args.exact or args.no_accepted) else load_accepted(args.accepted)
    os.makedirs(args.out, exist_ok=True)

    t0 = time.time()
    with cf.ThreadPoolExecutor(args.threads) as pool:
        futs = [
            pool.submit(ask, engines, r, args.repeat, reverse_first=(args.interleaved and (idx % 2 == 1)))
            for idx, r in enumerate(reqs)
        ]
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
        summary[m] = {'count': 0, 'identical': 0, 'within_tol': 0, 'accepted': 0, 'different': 0, 'errors_a': 0, 'unstable_a': 0}
        if not args.only_latency:
            summary[m].update(errors_b=0, unstable_b=0)
    secs = {m: [[] for _ in engines] for m in methods}
    paired_ok = {m: ([], []) for m in methods}
    ndiff = 0
    nwithin = 0
    naccepted = 0
    dev_by_kind = {}
    beyond_list = []
    unaccepted_hops_all = []
    accepted_hops_used = {}
    accepted_singles_used = []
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
            if 'error' not in res[0]['answer'] and 'error' not in res[1]['answer']:
                paired_ok[r['method']][0].append(res[0]['secs'])
                paired_ok[r['method']][1].append(res[1]['secs'])
            devs = [] if geom_tol is not None else None
            acc_hits = [] if accepted is not None else None
            bad_hops = []
            d = diff(
                res[0]['answer'], res[1]['answer'],
                geom_tol=geom_tol, devs=devs, method=r['method'],
                accepted=accepted, accepted_hits=acc_hits, req_id=r['id'],
                unaccepted_hops=bad_hops,
            )
            if devs:
                for dv in devs:
                    dev_by_kind.setdefault(dv['kind'], []).append({'id': r['id'], **dv})
            unaccepted_hops_all.extend(bad_hops)
            if acc_hits:
                for h in acc_hits:
                    if h['kind'] == 'hop':
                        hk = f"{h['mode']} {h['line']}: {h['from']} -> {h['to']}"
                        prev = accepted_hops_used.get(hk)
                        if not prev or h['max_m'] > prev['max_m']:
                            accepted_hops_used[hk] = {'verdict': h['verdict'], 'max_m': h['max_m'], 'count': (prev['count'] + 1) if prev else 1}
                        else:
                            prev['count'] += 1
                    elif h['kind'] == 'single':
                        accepted_singles_used.append({'id': r['id'], 'path': h['path']})
            if d:
                ndiff += 1
                s['different'] += 1
                beyond_list.append({'id': r['id'], 'method': r['method'], 'paths': len(d), 'first': d[0]})
                fd.write(json.dumps({'id': r['id'], 'method': r['method'], 'request': r['body'], 'paths': len(d),
                                     'diff': d[:MAX_PATHS], 'a': res[0]['answer'], 'b': res[1]['answer']}, ensure_ascii=False) + '\n')
            elif acc_hits:
                naccepted += 1
                s['accepted'] += 1
                fw.write(json.dumps({'id': r['id'], 'method': r['method'], 'accepted': acc_hits}, ensure_ascii=False) + '\n')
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
        if not args.only_latency:
            summary[m]['paired_diff_ms'] = paired_median_ci(paired_ok[m][0], paired_ok[m][1])
        else:
            del summary[m]['identical'], summary[m]['within_tol'], summary[m]['accepted'], summary[m]['different']
    total = {k: sum(s.get(k, 0) for s in summary.values())
             for k in ('count', 'identical', 'within_tol', 'accepted', 'different', 'errors_a', 'errors_b')}
    geom_report = None
    if geom_tol is not None and not args.only_latency:
        # Collapse unaccepted moved hops by unique (mode, line, from, to)
        uniq_bad = {}
        for h in unaccepted_hops_all:
            k = (h['mode'], h['line'], h['from'], h['to'])
            prev = uniq_bad.get(k)
            if not prev or h['max_m'] > prev['max_m']:
                uniq_bad[k] = {**h, 'requests': sorted({*(prev['requests'] if prev else ()), h['id']})}
            else:
                if h['id'] not in prev['requests']:
                    prev['requests'].append(h['id'])
        geom_report = {
            'path_tol_m': geom_tol['path_m'],
            'tol_m': geom_tol['m'],
            'tol_deg': geom_tol['deg'],
            'len_rel_tol': LEN_REL_TOL,
            'accepted_file': accepted['path'] if accepted else None,
            'within_tol_requests': nwithin,
            'accepted_requests': naccepted,
            'beyond_tol_requests': ndiff,
            'accepted_hops_used': accepted_hops_used,
            'accepted_singles_used': accepted_singles_used,
            'unaccepted_hops': sorted(uniq_bad.values(), key=lambda x: -x['max_m']),
            'deviations': {k: dist_summary(v) for k, v in sorted(dev_by_kind.items())},
        }
    out = {'a': args.a, 'b': args.b, 'requests': args.requests, 'threads': args.threads, 'repeat': args.repeat,
           'interleaved': args.interleaved, 'seconds': round(time.time() - t0, 1), 'ignored': IGNORED,
           'geom_tol': geom_report, 'total': total, 'methods': summary}
    with open(os.path.join(args.out, 'summary.json'), 'w', encoding='utf-8', newline='\n') as f:
        json.dump(out, f, indent=1, ensure_ascii=False)
    w = max(len(m) for m in methods)
    for m in methods:
        s = summary[m]
        la, lb = s['latency_ms_a'], s.get('latency_ms_b')
        pd = s.get('paired_diff_ms')
        line = f"{m:<{w}} {s['count']:5}"
        if not args.only_latency:
            if geom_tol is not None:
                line += f"  exact {s['identical']:5}  tol {s['within_tol']:4}  acc {s['accepted']:3}  differ {s['different']:4}  err {s['errors_a']}/{s['errors_b']}"
            else:
                line += f"  same {s['identical']:5}  differ {s['different']:4}  err {s['errors_a']}/{s['errors_b']}"
        line += f"  A {la['p50']:.1f}/{la['p95']:.1f} ms"
        if lb:
            line += f"  B {lb['p50']:.1f}/{lb['p95']:.1f} ms"
        if pd:
            pct_s = f" ({pd['median_pct']:+.1f}%)" if 'median_pct' in pd else ''
            line += f"  paired {pd['median_ms']:+.2f} [{pd['ci95_low_ms']:+.2f},{pd['ci95_high_ms']:+.2f}] ms{pct_s}"
        print(line)
    if not args.only_latency:
        if geom_report:
            print(f"\nGeometry tolerance (lines <= {geom_tol['path_m']} m, positions <= {geom_tol['m']} m, headings <= {geom_tol['deg']} deg): "
                  f"{nwithin} within tol, {naccepted} accepted known, {ndiff} unaccepted")
            for k, ds in geom_report['deviations'].items():
                print(f"  {k:<16} n={ds['count']:5}  p50={ds['p50']}  p95={ds['p95']}  max={ds['max']}  (worst: {ds['worst_id']} {ds['worst_path']})")
            if geom_report['unaccepted_hops']:
                print(f"\nUnaccepted moved hops (> {geom_tol['path_m']} m):")
                for h in geom_report['unaccepted_hops']:
                    print(f"  HOP [{h['verdict']}] {h['max_m']:7.2f} m  {h['mode']:<5} {h['line']:<8} {h['from']} -> {h['to']}  reqs={h['requests'][:5]}")
        print(f'{ndiff} of {len(reqs)} requests differ beyond tolerance/accepted ({args.out}/diffs.jsonl)')
        for b in beyond_list:
            print(f"  DIFF {b['id']:<18} ({b['paths']} paths) {b['first'][0]}: {str(b['first'][1])[:60]} -> {str(b['first'][2])[:60]}")
    sys.exit(1 if ndiff else 0)


if __name__ == '__main__':
    main()
