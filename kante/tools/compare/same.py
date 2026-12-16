#!/usr/bin/env python3
"""Do two engines give the same answers? Asks both every request of a fixed set (same_requests.py) and reports every
difference, exactly, and each method's latency (README.md, "Same answers").

    same.py --a http://127.0.0.1:8211 --b http://127.0.0.1:8212 --requests same-requests.jsonl --out DIR \
            [--threads 1] [--repeat 1] [--interleaved] [--path-tol 2.0] [--geom-tol 0.25] [--accepted FILE] [--exact]
    same.py --a http://127.0.0.1:8211 --requests same-requests.jsonl --out DIR --only-latency [--repeat 3]

Writes DIR/{diffs,within-tol,unstable}.jsonl and DIR/summary.json; exits 1 on unaccepted diffs. Unless --exact,
ride-line geometry uses numerical tolerances and --accepted (default: same-accepted.json).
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
# Multi-region additions omitted for CH parity comparison (docs/engine-contract.md).
ADDED = {'GetMeta': {'regions': 'regions covered (main lists none)', 'tiles': 'static tiles (main lists none)'}}
HOLIDAYS_CREDIT = "Holidays: OpenHolidays, on © OpenStreetMap contributors' boundaries (ODbL)"
ADDED_ITEMS = {'GetMeta': {'features': {'holidays': 'GetHolidays'}, 'attribution': {HOLIDAYS_CREDIT: 'OpenHolidays credit'}}}
# How many paths of one request's difference to write (the count is always whole)
MAX_PATHS = 200
LEN_REL_TOL = 0.025  # local-metre vs 46.8 N cos-frame length ratio (~1.8% at CH borders)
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


def load_accepted(path):
    if not path or not os.path.exists(path): return None
    raw = json.loads(Path(path).read_text(encoding='utf-8'))
    ok, worse = {}, {}
    for h in raw.get('hops', []):
        (ok if (h.get('verdict') or '').lower() in ('better', 'equal') else worse)[tuple(h.get(f, '') for f in ('mode', 'line', 'from', 'to'))] = h
    return {'path': str(path), 'hops_ok': ok, 'hops_worse': worse, 'singles': [s for s in raw.get('single_diffs', []) if s.get('accepted', True)]}

def _match_single_diff(accepted, req_id, fp, va, vb):
    for r in (accepted or {}).get('singles', ()):
        if r.get('id') != req_id: continue
        rp, cp = r.get('path'), r.get('cascade_prefix')
        if ((rp and fp == rp) or fp in (r.get('paths') or ())) and ('a' not in r or r['a'] == va) and ('b' not in r or r['b'] == vb): return r
        if cp and (fp == cp or fp.startswith(cp + '.')): return r
    return None

def coord_dist_m(a, b):
    return math.hypot((a['lon'] - b['lon']) * 111319.49079327358 * math.cos(math.radians(0.5 * (a['lat'] + b['lat']))), (a['lat'] - b['lat']) * 111319.49079327358)

def angle_diff_deg(a, b):
    d = abs(a - b) % 360.0
    return 360.0 - d if d > 180.0 else d

def _seg_dist_sq(px, py, ax, ay, bx, by):
    vx, vy = bx - ax, by - ay
    dn = vx * vx + vy * vy
    t = 0.0 if dn <= 0.0 else max(0.0, min(1.0, ((px - ax) * vx + (py - ay) * vy) / dn))
    return (px - (ax + t * vx)) ** 2 + (py - (ay + t * vy)) ** 2

def _directed_polyline_max_m(pts_a, xy_a, xy_b):
    if not xy_b: return float('inf'), pts_a[0] if pts_a else None
    if len(xy_b) == 1:
        bx, by = xy_b[0]
        w_sq, w_i = max((((px - bx) ** 2 + (py - by) ** 2, i) for i, (px, py) in enumerate(xy_a)), default=(0.0, 0))
        return math.sqrt(w_sq), pts_a[w_i]
    segs = [(ax, ay, bx, by, min(ax, bx), max(ax, bx), min(ay, by), max(ay, by)) for (ax, ay), (bx, by) in zip(xy_b, xy_b[1:])]
    nseg, w_sq, w_i, hint = len(segs), 0.0, 0, 0
    for i, (px, py) in enumerate(xy_a):
        lo, hi = max(0, hint - 8), min(nseg, hint + 24)
        b_sq, b_j = min(((_seg_dist_sq(px, py, *segs[j][:4]), j) for j in range(lo, hi)), default=(float('inf'), hint))
        if b_sq > 1e-8:
            b_d = math.sqrt(b_sq)
            for j, (ax, ay, bx, by, x0, x1, y0, y1) in enumerate(segs):
                if (lo <= j < hi) or px + b_d < x0 or px - b_d > x1 or py + b_d < y0 or py - b_d > y1: continue
                if (d2 := _seg_dist_sq(px, py, ax, ay, bx, by)) < b_sq: b_sq, b_d, b_j = d2, math.sqrt(d2), j
        hint = b_j
        if b_sq > w_sq: w_sq, w_i = b_sq, i
    return math.sqrt(w_sq), pts_a[w_i]

def polyline_dist_m(a, b):
    if a == b: return 0.0, None
    if not a or not b: return float('inf'), (a[0] if a else (b[0] if b else None))
    lat0, lon0, ky = a[0]['lat'], a[0]['lon'], 111319.49079327358; kx = ky * math.cos(math.radians(lat0))
    xy_a, xy_b = [((p['lon'] - lon0) * kx, (p['lat'] - lat0) * ky) for p in a], [((p['lon'] - lon0) * kx, (p['lat'] - lat0) * ky) for p in b]
    d1, c1 = _directed_polyline_max_m(a, xy_a, xy_b); d2, c2 = _directed_polyline_max_m(b, xy_b, xy_a)
    return (d1, c1) if d1 >= d2 else (d2, c2)

def _moved_hops(pa_obj, pb_obj, ctx, path_tol_m):
    pa, pb_pts, at_a, at_b = pa_obj.get('path') or [], pb_obj.get('path') or [], pa_obj.get('pathAt') or [], pb_obj.get('pathAt') or []
    lo = pa_obj.get('line') or {}; mode, line = lo.get('mode', ''), lo.get('name', '')
    calls = (pa_obj.get('calls') or []) if ctx == 'trip' else (([pa_obj['from']] if pa_obj.get('from') else []) + (pa_obj.get('intermediate') or []) + ([pa_obj['to']] if pa_obj.get('to') else []))
    names = [((c.get('quay') or {}).get('stationName') or c.get('name') or '') if isinstance(c, dict) else '' for c in calls]
    moved = []
    if len(at_a) == len(at_b) >= 2 and len(names) == len(at_a):
        for i in range(len(at_a) - 1):
            a0, a1, b0, b1 = at_a[i], at_a[i + 1], at_b[i], at_b[i + 1]
            if a0 <= a1 < len(pa) and b0 <= b1 < len(pb_pts) and pa[a0:a1 + 1] != pb_pts[b0:b1 + 1]:
                if (dc := polyline_dist_m(pa[a0:a1 + 1], pb_pts[b0:b1 + 1]))[0] > path_tol_m:
                    moved.append({'hop_idx': i, 'mode': mode, 'line': line, 'from': names[i], 'to': names[i + 1], 'max_m': round(dc[0], 3), 'coord': dc[1]})
        if moved: return moved
    d, coord = polyline_dist_m(pa, pb_pts)
    return [{'hop_idx': -1, 'mode': mode, 'line': line, 'from': names[0] if names else '', 'to': names[-1] if names else '', 'max_m': round(d, 3), 'coord': coord}]

def _sub_ctx(ctx, method, path, a, b):
    if path == '' and method in ('GetTrip', 'Identify'): return 'trip' if method == 'GetTrip' else 'identify'
    if a.get('type') == 'ride' and b.get('type') == 'ride': return 'ride'
    if a.get('type') == 'walk' or b.get('type') == 'walk': return 'walk'
    if (ctx == 'trip' and (path == 'position' or path.endswith('.position'))) or (method == 'Vehicles' and path.startswith('vehicles[') and path.endswith(']')): return 'vehicle'
    if ctx == 'vehicle': return 'hopway' if path.endswith(('.way', '.behind')) else ('onward' if path.endswith('.onward') else ctx)
    if ctx == 'onward' and path.endswith('.way'): return 'hopway'
    if ctx == 'hopway': return 'hopway_span' if path.endswith('.span') else ('hopway_motion' if path.endswith('.motion') else ctx)
    if ctx == 'identify' and path.startswith('candidates[') and path.endswith(']'): return 'id_cand'
    return 'id_ev' if (ctx == 'id_cand' and path.endswith('.evidence')) else ctx

def _accept_or_emit(accepted, accepted_hits, req_id, path, va, vb, out, disp_a=None, disp_b=None):
    if _match_single_diff(accepted, req_id, path, va, vb):
        if accepted_hits is not None: accepted_hits.append({'kind': 'single', 'path': path})
    else: out.append([path, va if disp_a is None else disp_a, vb if disp_b is None else disp_b])

def diff(a, b, path='', out=None, geom_tol=None, devs=None, method=None, ctx=None,
         accepted=None, accepted_hits=None, req_id=None, unaccepted_hops=None, _leg_moved=None):
    out = [] if out is None else out
    kw = dict(accepted=accepted, accepted_hits=accepted_hits, req_id=req_id, unaccepted_hops=unaccepted_hops)
    if isinstance(a, dict) and isinstance(b, dict):
        my_ctx = _sub_ctx(ctx, method, path, a, b)
        lm = set() if my_ctx in ('ride', 'trip') else _leg_moved
        keys = list(a) + [k for k in b if k not in a]
        if my_ctx in ('ride', 'trip') and 'path' in keys and 'pathAt' in keys: keys.remove('path'); keys.insert(0, 'path')
        for k in keys:
            p = f'{path}.{k}' if path else k
            if k not in b: _accept_or_emit(accepted, accepted_hits, req_id, p, a[k], '<absent>', out)
            elif k not in a: _accept_or_emit(accepted, accepted_hits, req_id, p, '<absent>', b[k], out)
            elif geom_tol is None or not _compare_tol_field(k, p, a, b, my_ctx, geom_tol, out, devs, leg_moved_stops=lm, **kw):
                diff(a[k], b[k], p, out, geom_tol, devs, method, my_ctx, _leg_moved=lm, **kw)
    elif isinstance(a, list) and isinstance(b, list):
        for i in range(max(len(a), len(b))):
            p = f'{path}[{i}]'
            if i >= len(b): out.append([p, a[i], '<absent>'])
            elif i >= len(a): out.append([p, '<absent>', b[i]])
            else: diff(a[i], b[i], p, out, geom_tol, devs, method, ctx, _leg_moved=_leg_moved, **kw)
    elif a != b or type(a) is not type(b): _accept_or_emit(accepted, accepted_hits, req_id, path, a, b, out)
    return out

def _compare_tol_field(k, p, pa_obj, pb_obj, ctx, tol, out, devs, accepted=None, accepted_hits=None, req_id=None, unaccepted_hops=None, leg_moved_stops=None):
    va, vb, tol_m, path_tol_m, tol_deg = pa_obj[k], pb_obj[k], tol['m'], tol.get('path_m', tol['m']), tol['deg']
    is_num, is_list = isinstance(va, (int, float)) and isinstance(vb, (int, float)), isinstance(va, list) and isinstance(vb, list)
    def chk(ok, kind, val, coord, disp_b, disp_a=None):
        if devs is not None and val > 0: devs.append({'kind': kind, 'val': round(float(val), 4), 'path': p, 'coord': coord, 'within': ok})
        if not ok: _accept_or_emit(accepted, accepted_hits, req_id, p, va, vb, out, disp_a=disp_a, disp_b=disp_b)
        return True
    if ctx in ('ride', 'trip') and k == 'path' and is_list:
        if va == vb: return True
        d, coord = polyline_dist_m(va, vb)
        if devs is not None and d > 0: devs.append({'kind': 'path_m', 'val': round(float(d), 4), 'path': p, 'coord': coord, 'within': d <= path_tol_m})
        if d > path_tol_m:
            bad = []
            for h in _moved_hops(pa_obj, pb_obj, ctx, path_tol_m):
                key = (h['mode'], h['line'], h['from'], h['to'])
                if accepted and key in accepted['hops_ok']:
                    if accepted_hits is not None: accepted_hits.append({'kind': 'hop', 'path': p, **h, 'verdict': accepted['hops_ok'][key]['verdict']})
                    if leg_moved_stops is not None and h['hop_idx'] >= 0: leg_moved_stops.update((h['hop_idx'], h['hop_idx'] + 1))
                else:
                    bad.append(h)
                    if unaccepted_hops is not None:
                        unaccepted_hops.append({'id': req_id, 'path': p, 'verdict': accepted['hops_worse'][key]['verdict'] if (accepted and key in accepted['hops_worse']) else 'unlisted', **h})
            if bad:
                desc = '; '.join(f"{h['mode']} {h['line']} {h['from']}->{h['to']} ({h['max_m']:.2f}m)" for h in bad[:5])
                out.append([p, f'polyline({len(va)} pts)', f'polyline({len(vb)} pts, max_dist={d:.3f}m; unaccepted: {desc})'])
        return True
    if ctx in ('ride', 'trip') and k == 'pathAt' and is_list:
        if va == vb: return True
        if len(va) != len(vb): out.append([p, va, vb]); return True
        pa, pb_pts = pa_obj.get('path') or [], pb_obj.get('path') or []
        max_d = max_ud = 0.0; worst_c = worst_uc = None
        for idx, (ia, ib) in enumerate(zip(va, vb)):
            if ia >= len(pa) or ib >= len(pb_pts): out.append([f'{p}[{idx}]', ia, ib]); return True
            d = coord_dist_m(pa[ia], pb_pts[ib])
            if d > max_d: max_d, worst_c = d, pb_pts[ib]
            if (leg_moved_stops is None or idx not in leg_moved_stops) and d > max_ud: max_ud, worst_uc = d, pb_pts[ib]
        return chk(max_ud <= (path_tol_m if pa != pb_pts else tol_m), 'point_m', max_d, worst_c, f'{vb} (max_stop_vertex_dist={max_ud:.3f}m at {worst_uc})')
    if ctx == 'vehicle' and k == 'point' and all(isinstance(v, dict) and 'lat' in v and 'lon' in v and len(v) == 2 for v in (va, vb)):
        if va == vb: return True
        d, lim, wa, wb = coord_dist_m(va, vb), tol_m, (pa_obj.get('way') or {}).get('path') or [], (pb_obj.get('way') or {}).get('path') or []
        if wa and wb and wa != wb and (dw := polyline_dist_m(wa, wb)[0]) <= path_tol_m: lim = min(path_tol_m, tol_m + dw)
        return chk(d <= lim, 'point_m', d, vb, f'{vb} (dist={d:.3f}m)')
    if ctx == 'hopway' and k == 'path' and is_list:
        if va == vb: return True
        d, coord = polyline_dist_m(va, vb)
        return chk(d <= path_tol_m, 'hop_path_m', d, coord, f'hop_polyline({len(vb)} pts, max_dist={d:.3f}m at {coord})', disp_a=f'hop_polyline({len(va)} pts)')
    if not is_num: return False
    if ctx == 'vehicle' and k == 'heading':
        if va == vb: return True
        ad, pt = angle_diff_deg(va, vb), pb_obj.get('point') or pa_obj.get('point')
        nv = bool(pt and any(len(w) >= 3 and any(coord_dist_m(pt, v) <= 2.5 for v in w[1:-1]) for w in ((pr.get('way') or {}).get('path') or [] for pr in (pa_obj, pb_obj))))
        return chk(ad <= tol_deg or (nv and ad <= 45.0), 'heading_deg', ad, pt, f'{vb} (diff={ad:.2f}deg, near_vertex={nv})')
    if ctx == 'vehicle' and k == 'frac':
        return True if va == vb else chk((df := abs(va - vb)) <= max(0.002, tol_m / max(((pa_obj.get('way') or {}).get('motion') or {}).get('lenM') or 100.0, 10.0)), 'frac', df, pb_obj.get('point'), f'{vb} (diff={df:.6f})')
    spec = {('ride', 'bearing'): ('heading_deg', angle_diff_deg, tol_deg, 'deg'), ('trip', 'bearing'): ('heading_deg', angle_diff_deg, tol_deg, 'deg'),
            ('hopway_span', 'start'): ('span', lambda a, b: abs(a - b), 0.01, ''), ('hopway_span', 'end'): ('span', lambda a, b: abs(a - b), 0.01, ''),
            ('identify', 'confidence'): ('identify_score', lambda a, b: abs(a - b), 0.02, ''), ('id_cand', 'score'): ('identify_score', lambda a, b: abs(a - b), 0.02, ''),
            ('id_ev', 'distanceM'): ('identify_dist_m', lambda a, b: abs(a - b), max(1, math.ceil(tol_m)), 'm'), ('id_ev', 'bearingDiff'): ('heading_deg', lambda a, b: abs(a - b), tol_deg, 'deg')}.get((ctx, k))
    if spec:
        return True if va == vb else chk((dv := spec[1](va, vb)) <= spec[2], spec[0], dv, None, f'{vb} (diff={dv:.4f}{spec[3]})')
    if ctx == 'hopway_motion' and k in ('lenM', 'accel', 'brake', 'cruise'):
        return True if va == vb else chk((dm := abs(va - vb)) <= max(path_tol_m if k == 'lenM' else 0.02, LEN_REL_TOL * max(abs(va), abs(vb))), 'len_m' if k == 'lenM' else 'motion', dm, None, f'{vb} (diff={dm:.4f})')
    return False


def pct(xs, p):
    """The p-th percentile of sorted, non-empty xs (nearest rank below)."""
    return xs[min(len(xs) - 1, int(p / 100 * len(xs)))]


def lat(xs):
    ms = sorted(x * 1000 for x in xs)
    return {'p50': round(pct(ms, 50), 2), 'p95': round(pct(ms, 95), 2), 'max': round(ms[-1], 2)} if ms else None


def paired_median_ci(secs_a, secs_b):
    n = min(len(secs_a), len(secs_b))
    if not n: return None
    diffs = sorted((secs_b[i] - secs_a[i]) * 1000.0 for i in range(n))
    med, mean = statistics.median(diffs), sum(diffs) / n
    if n == 1: lo_i = hi_i = 0
    elif n <= 100:
        cum = 0.0
        lo_i = next((k for k in range(n) if (cum := cum + math.comb(n, k) / float(1 << n)) > 0.025), 0)
        hi_i = n - 1 - lo_i
    else:
        lo_i, hi_i = max(0, int(math.floor(0.5 * n - 1.96 * math.sqrt(n) / 2.0))), min(n - 1, int(math.ceil(0.5 * n + 1.96 * math.sqrt(n) / 2.0)) - 1)
    if lo_i > hi_i: lo_i, hi_i = 0, n - 1
    ref, lo, hi = lat(secs_a)['p50'], diffs[lo_i], diffs[hi_i]
    out = {'n': n, 'median_ms': round(med, 3), 'ci95_low_ms': round(lo, 3), 'ci95_high_ms': round(hi, 3), 'mean_ms': round(mean, 3)}
    if ref and ref > 0: out.update(median_pct=round(med / ref * 100.0, 1), ci95_low_pct=round(lo / ref * 100.0, 1), ci95_high_pct=round(hi / ref * 100.0, 1))
    return out

def dist_summary(vals):
    if not vals: return None
    s = sorted(vals, key=lambda x: x['val']); nums, w = [x['val'] for x in s], s[-1]
    return {'count': len(s), 'p50': round(pct(nums, 50), 4), 'p95': round(pct(nums, 95), 4), 'max': round(w['val'], 4),
            'worst_id': w['id'], 'worst_path': w['path'], 'worst_coord': w['coord']}


def ask(engines, req, repeat, reverse_first=False):
    """Each engine's answer (its first, IGNORED fields left out), its time (median of the repeats), and whether its
    repeats all agree."""
    res = []
    for rep in range(repeat):
        for e in (list(reversed(engines)) if (len(engines) == 2 and (reverse_first ^ (rep % 2 == 1))) else engines):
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
    for f, kw in (('--interleaved', dict(action='store_true', help='alternate A-B/B-A')), ('--path-tol', dict(type=float, default=2.0)),
                  ('--geom-tol', dict(type=float, default=0.25)), ('--heading-tol', dict(type=float, default=5.0)),
                  ('--accepted', dict(default=str(DEFAULT_ACCEPTED))), ('--no-accepted', dict(action='store_true')), ('--exact', dict(action='store_true'))):
        ap.add_argument(f, **kw)
    args = ap.parse_args()
    if not args.only_latency and not args.b:
        ap.error('--b is needed (or --only-latency)')
    with open(args.requests, encoding='utf-8') as f:
        reqs = [json.loads(x) for x in f if x.strip()]
    if args.only:
        only = set(args.only.split(','))
        reqs = [r for r in reqs if r['method'] in only]
    engines = [args.a] if args.only_latency else [args.a, args.b]
    geom_tol = accepted = None
    if args.no_ignore:
        IGNORED.clear(); ADDED.clear(); ADDED_ITEMS.clear()
    else:
        if args.ignore_build:
            for m, fields in BUILD.items():
                IGNORED.setdefault(m, {}).update(fields)
        if not args.exact:
            if args.geom_tol > 0 or args.path_tol > 0: geom_tol = {'m': args.geom_tol, 'path_m': args.path_tol, 'deg': args.heading_tol}
            if not args.no_accepted: accepted = load_accepted(args.accepted)
    os.makedirs(args.out, exist_ok=True)

    t0 = time.time()
    with cf.ThreadPoolExecutor(args.threads) as pool:
        futs = [pool.submit(ask, engines, r, args.repeat, reverse_first=(args.interleaved and (idx % 2 == 1))) for idx, r in enumerate(reqs)]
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
    secs, paired_ok = {m: [[] for _ in engines] for m in methods}, {m: ([], []) for m in methods}
    ndiff = nwithin = naccepted = 0
    dev_by_kind, beyond, bad_hops_all, acc_hops_used, acc_singles_used = {}, [], [], {}, []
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
                paired_ok[r['method']][0].append(res[0]['secs']); paired_ok[r['method']][1].append(res[1]['secs'])
            devs, acc_hits, bad_hops = ([] if geom_tol is not None else None), ([] if accepted is not None else None), []
            d = diff(res[0]['answer'], res[1]['answer'], geom_tol=geom_tol, devs=devs, method=r['method'],
                     accepted=accepted, accepted_hits=acc_hits, req_id=r['id'], unaccepted_hops=bad_hops)
            for dv in (devs or ()): dev_by_kind.setdefault(dv['kind'], []).append({'id': r['id'], **dv})
            bad_hops_all.extend(bad_hops)
            for h in (acc_hits or ()):
                if h['kind'] == 'hop':
                    hk = f"{h['mode']} {h['line']}: {h['from']} -> {h['to']}"; prev = acc_hops_used.get(hk)
                    acc_hops_used[hk] = {'verdict': h['verdict'], 'max_m': max(h['max_m'], prev['max_m']) if prev else h['max_m'], 'count': (prev['count'] if prev else 0) + 1}
                elif h['kind'] == 'single': acc_singles_used.append({'id': r['id'], 'path': h['path']})
            if d:
                ndiff += 1
                s['different'] += 1
                beyond.append({'id': r['id'], 'method': r['method'], 'paths': len(d), 'first': d[0]})
                fd.write(json.dumps({'id': r['id'], 'method': r['method'], 'request': r['body'], 'paths': len(d),
                                     'diff': d[:MAX_PATHS], 'a': res[0]['answer'], 'b': res[1]['answer']}, ensure_ascii=False) + '\n')
            elif acc_hits:
                naccepted += 1; s['accepted'] += 1
                fw.write(json.dumps({'id': r['id'], 'method': r['method'], 'accepted': acc_hits}, ensure_ascii=False) + '\n')
            elif devs:
                nwithin += 1; s['within_tol'] += 1
                mbk = {}
                for dv in devs: mbk[dv['kind']] = max(mbk.get(dv['kind'], -1.0), dv['val'])
                fw.write(json.dumps({'id': r['id'], 'method': r['method'], 'fields': len(devs), 'max_dev': mbk}, ensure_ascii=False) + '\n')
            else:
                s['identical'] += 1
    for m in methods:
        for name, sec in zip('ab', secs[m]):
            summary[m][f'latency_ms_{name}'] = lat(sec)
        if args.only_latency:
            for k in ('identical', 'within_tol', 'accepted', 'different'): del summary[m][k]
        else: summary[m]['paired_diff_ms'] = paired_median_ci(*paired_ok[m])
    total = {k: sum(s.get(k, 0) for s in summary.values()) for k in ('count', 'identical', 'within_tol', 'accepted', 'different', 'errors_a', 'errors_b')}
    geom_report = None
    if geom_tol is not None and not args.only_latency:
        uniq = {}
        for h in bad_hops_all:
            k = (h['mode'], h['line'], h['from'], h['to']); prev = uniq.get(k)
            uniq[k] = {**(h if not prev or h['max_m'] > prev['max_m'] else prev), 'requests': sorted({*(prev['requests'] if prev else ()), h['id']})}
        geom_report = {'path_tol_m': geom_tol['path_m'], 'tol_m': geom_tol['m'], 'tol_deg': geom_tol['deg'], 'len_rel_tol': LEN_REL_TOL,
                       'accepted_file': accepted['path'] if accepted else None, 'within_tol_requests': nwithin, 'accepted_requests': naccepted,
                       'beyond_tol_requests': ndiff, 'accepted_hops_used': acc_hops_used, 'accepted_singles_used': acc_singles_used,
                       'unaccepted_hops': sorted(uniq.values(), key=lambda x: -x['max_m']), 'deviations': {k: dist_summary(v) for k, v in sorted(dev_by_kind.items())}}
    out = {'a': args.a, 'b': args.b, 'requests': args.requests, 'threads': args.threads, 'repeat': args.repeat,
           'interleaved': args.interleaved, 'seconds': round(time.time() - t0, 1), 'ignored': IGNORED, 'geom_tol': geom_report, 'total': total, 'methods': summary}
    with open(os.path.join(args.out, 'summary.json'), 'w', encoding='utf-8', newline='\n') as f:
        json.dump(out, f, indent=1, ensure_ascii=False)
    w = max(len(m) for m in methods)
    for m in methods:
        s = summary[m]
        la, lb, pd = s['latency_ms_a'], s.get('latency_ms_b'), s.get('paired_diff_ms')
        line = f"{m:<{w}} {s['count']:5}"
        if not args.only_latency:
            line += (f"  exact {s['identical']:5}  tol {s['within_tol']:4}  acc {s['accepted']:3}  differ {s['different']:4}  err {s['errors_a']}/{s['errors_b']}"
                     if geom_tol is not None else f"  same {s['identical']:5}  differ {s['different']:4}  err {s['errors_a']}/{s['errors_b']}")
        line += f"  A {la['p50']:.1f}/{la['p95']:.1f} ms" + (f"  B {lb['p50']:.1f}/{lb['p95']:.1f} ms" if lb else '')
        if pd: line += f"  paired {pd['median_ms']:+.2f} [{pd['ci95_low_ms']:+.2f},{pd['ci95_high_ms']:+.2f}] ms" + (f" ({pd['median_pct']:+.1f}%)" if 'median_pct' in pd else '')
        print(line)
    if not args.only_latency:
        if geom_report:
            print(f"\nGeometry tolerance (lines <= {geom_tol['path_m']} m, positions <= {geom_tol['m']} m, headings <= {geom_tol['deg']} deg): {nwithin} within tol, {naccepted} accepted known, {ndiff} unaccepted")
            for k, ds in geom_report['deviations'].items(): print(f"  {k:<16} n={ds['count']:5}  p50={ds['p50']}  p95={ds['p95']}  max={ds['max']}  (worst: {ds['worst_id']} {ds['worst_path']})")
            if geom_report['unaccepted_hops']:
                print(f"\nUnaccepted moved hops (> {geom_tol['path_m']} m):")
                for h in geom_report['unaccepted_hops']: print(f"  HOP [{h['verdict']}] {h['max_m']:7.2f} m  {h['mode']:<5} {h['line']:<8} {h['from']} -> {h['to']}  reqs={h['requests'][:5]}")
        print(f'{ndiff} of {len(reqs)} requests differ beyond tolerance/accepted ({args.out}/diffs.jsonl)')
        for b in beyond: print(f"  DIFF {b['id']:<18} ({b['paths']} paths) {b['first'][0]}: {str(b['first'][1])[:60]} -> {str(b['first'][2])[:60]}")
    sys.exit(1 if ndiff else 0)


if __name__ == '__main__':
    main()
