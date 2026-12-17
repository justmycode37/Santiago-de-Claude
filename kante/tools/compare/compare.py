#!/usr/bin/env python3
"""Unified Kante evaluation CLI: diff | audit | same | requests | fastest | regressions | outside | refwalks."""
import argparse, bisect, collections, concurrent.futures as cf, csv, datetime as dt, glob, gzip
import http.client, importlib.util, io, json, math, os, random, statistics, struct, subprocess
import sys, threading, time, unicodedata, urllib.parse, urllib.request, zipfile, zoneinfo
from multiprocessing import Pool
from pathlib import Path
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
from kante_client import AGENT, SERVICE, Engine, KanteError, _frames, _status, _trailers, as_dict, flat_walk, lonlat, message, pb, to_json  # noqa: E402
LIMITS = [5, 10, 20]
PROFILES = {'normal': {}, 'stepfree': {'stairs': 'never', 'escalators': False}, 'wheelchair': {'stairs': 'never', 'escalators': False, 'wheelchair': True}}
REF_PROFILES = {'normal': {}, 'stepfree': PROFILES['wheelchair']}
DAY0, DAY_SAME = 1795474800, 1796857200
EVAL_DIR = Path(__file__).resolve().parents[3] / 'tools' / 'search-eval'
ENGINES = {}
def rjson(p):
    with (gzip.open(p, 'rt', encoding='utf-8') if str(p).endswith('.gz') else open(p, encoding='utf-8')) as f:
        return json.load(f)
def wjson(p, v, **kw):
    with (gzip.open(p, 'wt', encoding='utf-8') if str(p).endswith('.gz') else open(p, 'w', encoding='utf-8', newline='\n')) as f:
        json.dump(v, f, **kw)
def wjsonl(p, rows, **kw):
    with open(p, 'w', encoding='utf-8', newline='\n') as f:
        f.writelines(json.dumps(r, **kw) + '\n' for r in rows)
def run_bin(bin_, cmd, *args, inp=''):
    return subprocess.run([bin_, cmd, *args], input=inp, capture_output=True, text=True, check=True).stdout
def run_jsonl(bin_, cmd, *args, rows=()):
    inp = '\n'.join(r if isinstance(r, str) else json.dumps(r) for r in rows) + ('\n' if rows else '')
    return [json.loads(x) for x in run_bin(bin_, cmd, *args, inp=inp).splitlines()]
def ex_map(fn, items, n=8):
    with cf.ThreadPoolExecutor(n) as ex:
        return list(ex.map(fn, items))
def lv95_to_wgs84(e, n):
    y, x = (e - 2600000) / 1e6, (n - 1200000) / 1e6
    lon = 2.6779094 + 4.728982 * y + 0.791484 * y * x + 0.1306 * y * x * x - 0.0436 * y ** 3
    lat = 16.9023892 + 3.238272 * x - 0.270978 * y * y - 0.002528 * x * x - 0.0447 * y * y * x - 0.0140 * x ** 3
    return lat * 100 / 36, lon * 100 / 36
def iter_register(data):
    with zipfile.ZipFile(Path(data) / 'raw/register/adr.csv.zip') as z:
        r = csv.reader(io.TextIOWrapper(z.open(next(n for n in z.namelist() if n.endswith('.csv'))), encoding='utf-8-sig'), delimiter=';')
        head = next(r)
        ix = {c: i for i, c in enumerate(head)}
        for row in r:
            if len(row) != len(head) or row[ix['ADR_STATUS']] != 'real' or not row[ix['ADR_EASTING']]:
                continue
            try:
                lat, lon = lv95_to_wgs84(float(row[ix['ADR_EASTING']]), float(row[ix['ADR_NORTHING']]))
            except ValueError:
                continue
            yield round(lat, 6), round(lon, 6), row, ix
def pos_of(p):
    return {'lat': p['lat'], 'lon': p['lon']} if isinstance(p, dict) else {'lat': p[0], 'lon': p[1]}
def latlon_of(p):
    return (p['lat'], p['lon']) if isinstance(p, dict) else (p[0], p[1])
def dist_m(a, b):
    la1, lo1 = latlon_of(a)
    la2, lo2 = latlon_of(b)
    return math.hypot((la1 - la2) * 111195, (lo1 - lo2) * 111195 * math.cos(math.radians((la1 + la2) / 2)))
def dist_km(a, b):
    return dist_m(a, b) / 1000.0
def zurich_ts(s):
    return int(dt.datetime.fromisoformat(s).replace(tzinfo=zoneinfo.ZoneInfo('Europe/Zurich')).timestamp())
def zurich_hm(t):
    return dt.datetime.fromtimestamp(t, zoneinfo.ZoneInfo('Europe/Zurich')).strftime('%a %H:%M')
def post(base, method, body, timeout=60):
    kante = ENGINES.setdefault(base, Engine(base))
    t = time.perf_counter()
    try:
        return 'OK', kante.ask(method, body, timeout), time.perf_counter() - t
    except KanteError as e:
        return (0 if e.code == 'UNAVAILABLE' else e.code), {'error': str(e)[:300]}, time.perf_counter() - t
    except Exception as e:
        return 0, {'error': f'{type(e).__name__}: {e}'[:300]}, time.perf_counter() - t
def post_ans(base, method, body, timeout=60):
    return post(base, method, body, timeout)[1:]
def pool_map(pool, fn, items, log_every=20000):
    out, futs = [None] * len(items), {pool.submit(fn, it): i for i, it in enumerate(items)}
    for n, f in enumerate(cf.as_completed(futs)):
        out[futs[f]] = f.result()
        if log_every and n % log_every == log_every - 1:
            print(f'  {n + 1}/{len(items)}', file=sys.stderr)
    return out
def pct(xs, p):
    if not xs:
        return None
    s = sorted(xs)
    return s[min(len(s) - 1, int(p / 100 * len(s)))]
def pstats(xs, ps=(50, 95)):
    return [pct(xs, p) for p in ps] + [max(xs) if xs else None]
def place(p, with_name=True):
    if p.get('id'):
        return {'id': p['id']}
    d = {'pos': pos_of(p)}
    if with_name and 'kind' in p:
        d['name'] = p['kind']
    return d
def stops_of(r):
    return {x['quayId']: (x['secs'], x.get('via', '')) for x in r.get('stops', [])}
def ends_of(w, side):
    nv = len(w['geometry'])
    if side == 'b' and w.get('network'):
        return w['network']['from'], w['network']['to']
    return (1 if nv > 2 else 0), (nv - 2 if nv > 2 else nv - 1)
def through_row(key, w, side):
    g = w.get('geometry') or []
    n0, n1 = ends_of(w, side)
    ends = ([[n0 - 1, False]] if n0 > 0 else []) + ([[n1, True]] if n1 < len(g) - 1 else [])
    return json.dumps({'key': key, 'geometry': lonlat(g), 'ends': ends})
def split_through(w, segs, side):
    n0, n1 = ends_of(w, side)
    covered = [(c['from'], c['to']) for c in w.get('covered', [])]
    net = any(n0 <= s < n1 and not any(a <= s < b for a, b in covered) for s in segs)
    conn = [s for s in segs if s < n0 or s >= n1]
    a0, a1 = w.get('approxStart'), w.get('approxEnd')
    unmarked = [s for s in conn if not ((a0 is not None and s < a0) or (a1 is not None and s >= a1))]
    return n0, n1, a0, a1, net, conn, unmarked

# ---------------------------------------------------------------- diff (A vs B)
def explain(args, records):
    if not records:
        return []
    out = run_bin(args.bin, 'explain', args.data_a, args.data_b, inp='\n'.join(map(json.dumps, records)) + '\n')
    res = [json.loads(x) for x in out.splitlines()]
    if args.main_probe:
        probe = run_bin(args.main_probe, os.path.join(args.data_b, 'built/walkgraph.bin'), inp=out)
        reach = {json.dumps(x['key']): x['a_code_on_b_graph'] for x in map(json.loads, probe.splitlines())}
        for r in res:
            r['a_code_on_b_graph'] = reach.get(json.dumps(r['key']))
            if r['cause'] == 'unexplained' and r['a_code_on_b_graph'] is None:
                r['cause'] = "graph: not pinned to one edge (A's own search on B's graph does not reach it either)"
    return res
def _reach_summary(args, S, jobs, res):
    out, lost_records = {}, []
    for (i, prof, lim), (ra, rb) in zip(jobs, res):
        if 'error' in ra or 'error' in rb:
            continue
        a, b = stops_of(ra), stops_of(rb)
        lost_records += [
            {'key': [i, prof, lim, s], 'point': S['points'][i], 'options': PROFILES[prof], 'limit': lim, 'stop': s, 'a_secs': t}
            for s, (t, _) in a.items() if s not in b
        ]
    causes = {tuple(x['key']): x for x in explain(args, lost_records)}
    wjsonl(os.path.join(args.out, 'lost.jsonl'), [
        {**r, **{k: causes.get(tuple(r['key']), {}).get(k) for k in ('cause', 'reproduced', 'a_code_on_b_graph')}}
        for r in lost_records
    ])
    for prof in PROFILES:
        for lim in LIMITS:
            st = {
                'points': 0, 'errors': 0, 'stops_a': 0, 'stops_b': 0, 'lost': 0, 'gained': 0,
                'earlier': 0, 'same': 0, 'causes': collections.Counter(), 'later_via': collections.Counter(),
                'lost_by_kind': collections.Counter(),
            }
            later = []
            for (i, p, l), (ra, rb) in zip(jobs, res):
                if p != prof or l != lim:
                    continue
                st['points'] += 1
                if 'error' in ra or 'error' in rb:
                    st['errors'] += 1
                    continue
                a, b = stops_of(ra), stops_of(rb)
                st['stops_a'] += len(a)
                st['stops_b'] += len(b)
                st['gained'] += sum(1 for s in b if s not in a)
                for s, (t, _) in a.items():
                    if s not in b:
                        st['lost'] += 1
                        st['causes'][(causes.get((i, p, l, s), {}).get('cause') or '?').split(' (')[0]] += 1
                        st['lost_by_kind'][S['points'][i]['kind']] += 1
                    elif (d := b[s][0] - t) > 0:
                        later.append(d)
                        st['later_via'][b[s][1]] += 1
                    else:
                        st['earlier' if d < 0 else 'same'] += 1
            st.update(later=len(later), later_s_p50_p95_max=pstats(later), later_over_60s=sum(1 for d in later if d > 60))
            out[f'{prof} {lim} min'] = st
    out['unreproduced'] = sum(1 for c in causes.values() if not c.get('reproduced'))
    out['a_code_on_b_graph_reaches'] = sum(1 for c in causes.values() if c.get('a_code_on_b_graph') is not None)
    return out
def _walk_summary(S, jobs, res):
    out = {}
    for prof in PROFILES:
        st = {'pairs': 0, 'a_routed': 0, 'b_routed': 0, 'routed_a_not_b': [], 'over_1_5': []}
        rd_all, rt_all = [], []
        for (i, p), (wa, wb) in zip(jobs, res):
            if p != prof:
                continue
            st['pairs'] += 1
            ra = 'error' not in wa and not wa.get('approximate')
            rb = 'error' not in wb and not wb.get('approximate')
            st['a_routed'] += ra
            st['b_routed'] += rb
            if ra and not rb:
                st['routed_a_not_b'].append({'walk': i, 'from': S['walks'][i]['from'], 'to': S['walks'][i]['to']})
            if ra and rb and wa['distanceM'] > 0:
                rd, rt = wb['distanceM'] / wa['distanceM'], wb['durationS'] / max(1, wa['durationS'])
                rd_all.append(rd)
                rt_all.append(rt)
                if rd > 1.5 or rt > 1.5:
                    st['over_1_5'].append({
                        'walk': i, 'a_m': wa['distanceM'], 'b_m': wb['distanceM'],
                        'a_s': wa['durationS'], 'b_s': wb['durationS'],
                        'from': S['walks'][i]['from'], 'to': S['walks'][i]['to'],
                        'b_start_door': bool(wb.get('startDoor')), 'b_door': bool(wb.get('door')),
                        'b_guess': [wb.get('approxStart'), wb.get('approxEnd')],
                    })
        st.update(
            ratio_dist_p5_p50_p95_max=pstats(rd_all, (5, 50, 95)),
            ratio_time_p5_p50_p95_max=pstats(rt_all, (5, 50, 95)),
            count_over_1_5=len(st['over_1_5']),
        )
        out[prof] = st
    return out
def _through_summary(args, jobs, res):
    lines = [through_row([n, side], w, side) for n, (_, (wa, wb)) in enumerate(zip(jobs, res))
             for side, w in (('a', wa), ('b', wb)) if 'error' not in w and not w.get('approximate')]
    hits = {tuple(v['key']): v['through'] for v in run_jsonl(args.bin, 'through', args.data_b, rows=lines)}
    out = {}
    for side in ('a', 'b'):
        st = {
            'walks': 0, 'with_connector_through': 0, 'connector_through_drawn_solid': 0,
            'connector_through_step_free': 0, 'network_through': 0, 'solid_examples': [],
        }
        for n, ((i, p), ws) in enumerate(zip(jobs, res)):
            if (n, side) not in hits:
                continue
            w = ws[0 if side == 'a' else 1]
            st['walks'] += 1
            _, _, _, _, net, conn, solid = split_through(w, hits[(n, side)], side)
            st['network_through'] += net
            if conn:
                st['with_connector_through'] += 1
                if solid:
                    st['connector_through_drawn_solid'] += 1
                    if len(st['solid_examples']) < 30:
                        st['solid_examples'].append({
                            'walk': i, 'profile': p, 'segments': solid,
                            'geometry': [lonlat(w['geometry'][s:s + 2]) for s in solid],
                        })
                st['connector_through_step_free'] += bool(w.get('stepFree'))
        out[side] = st
    return out
def _plan_summary(args, S, jobs, res):
    def legs_of(p):
        if not (js := [] if 'error' in p else p.get('journeys', [])):
            return None
        j = min(js, key=lambda j: j['arr'])
        q = lambda l, k: ((l or {}).get(k) or {}).get('quay', {}).get('id')
        acc = next((l for l in j['legs'] if l.get('kind') == 'access'), None)
        egr = next((l for l in j['legs'] if l.get('kind') == 'egress'), None)
        rides = [l for l in j['legs'] if l.get('type') == 'ride']
        return {
            'arr': j['arr'], 'access': (q(acc, 'to'), acc and acc['durationS']),
            'egress': (q(egr, 'from'), egr and egr['durationS']),
            'changes': [(q(a, 'to'), q(b, 'from')) for a, b in zip(rides, rides[1:]) if not b.get('stayOnBoard')],
        }
    st = {'trips': len(jobs), 'a_journey': 0, 'b_journey': 0, 'earlier': 0, 'same': 0, 'worse': []}
    later = []
    for i, (pa, pb_) in zip(jobs, res):
        ja, jb = ([] if 'error' in x else x.get('journeys', []) for x in (pa, pb_))
        st['a_journey'] += bool(ja)
        st['b_journey'] += bool(jb)
        if ja and not jb:
            st['worse'].append({'trip': i, 'a_arr': min(j['arr'] for j in ja), 'b_arr': None})
        elif ja and jb:
            aa, ab = min(j['arr'] for j in ja), min(j['arr'] for j in jb)
            if ab > aa:
                later.append(ab - aa)
                if ab - aa > 300:
                    st['worse'].append({'trip': i, 'a_arr': aa, 'b_arr': ab})
            else:
                st['earlier' if ab < aa else 'same'] += 1
    st.update(later_count=len(later), later_s_p50_p95_max=pstats(later))
    lost = []
    for w in st['worse']:
        t, la = S['trips'][w['trip']], legs_of(res[w['trip']][0])
        w['profile'], w['why'] = t['profile'], []
        for side, end in (('access', 'from'), ('egress', 'to')):
            stop, secs = la[side]
            if not stop:
                continue
            body = {'from': place(t[end]), 'options': {'maxWalkMin': 20, **PROFILES[t['profile']]}}
            b, a = stops_of(post_ans(args.b, 'Reach', body)[0]), stops_of(post_ans(args.a, 'Reach', body)[0])
            if stop not in b:
                w['why'].append(f'{side} stop {stop} lost')
                lost.append({
                    'key': [w['trip'], side], 'point': t[end], 'options': PROFILES[t['profile']],
                    'limit': 20, 'stop': stop, 'a_secs': a.get(stop, (secs, ''))[0],
                })
            elif stop in a and b[stop][0] > a[stop][0]:
                w['why'].append(f'{side} stop {stop} {b[stop][0] - a[stop][0]} s later on B (via {b[stop][1]})')
        fset = 'normal' if t['profile'] == 'normal' else 'step_free'
        if ch := [c for c in la['changes'] if c[0] and c[1] and c[0] != c[1]]:
            fps = run_jsonl(args.bin, 'footpaths', args.data_a, args.data_b,
                            rows=[{'key': k, 'set': fset, 'from': a, 'to': b} for k, (a, b) in enumerate(ch)])
            for (a, b), f in zip(ch, fps):
                if f['a'] is not None and f['b'] is None:
                    w['why'].append(f'change {a} → {b} ({f["a"]:.0f} s on A) not a footpath on B')
                    lost.append({
                        'key': [w['trip'], f'change {a}'], 'from_stop': a, 'point': {},
                        'options': PROFILES[t['profile']], 'limit': 20, 'stop': b, 'a_secs': f['a'],
                    })
                elif f['a'] is not None and f['b'] > f['a'] + 1:
                    w['why'].append(f'change {a} → {b} {f["b"] - f["a"]:.0f} s longer on B (the linker is A\'s code: by the graph and links)')
        if not w['why']:
            w['why'].append("every walk of A's journey as quick on B: the search")
    for c in explain(args, lost):
        w = next(x for x in st['worse'] if x['trip'] == c['key'][0])
        tag = f"{c['key'][1]} stop" if c['key'][1] in ('access', 'egress') else c['key'][1]
        if tag.startswith('change') and (c['cause'] == 'unexplained' or c['cause'].startswith('graph: not pinned')):
            c['cause'] = "graph: not pinned to one edge (the linker is A's code: the footpath differs by the graph and links)"
        w['why'] = [f"{x}: {c['cause']}" if x.startswith(tag) and (x.endswith('lost') or x.endswith('not a footpath on B')) else x for x in w['why']]
    st['worse'].sort(key=lambda w: -((w['b_arr'] or 10 ** 10) - w['a_arr']))
    return st
def cmd_diff(args):
    os.makedirs(args.out, exist_ok=True)
    S, only, pool = rjson(args.samples), set(args.only.split(',')), cf.ThreadPoolExecutor(args.threads)
    summary = {'samples': collections.Counter(p['kind'] for p in S['points'])}
    ask_both = lambda m, body, to=60: [post_ans(e, m, body, to)[0] for e in (args.a, args.b)]
    if 'reach' in only:
        jobs = [(i, prof, lim) for i in range(len(S['points'])) for prof in PROFILES for lim in LIMITS]
        res = pool_map(pool, lambda j: ask_both('Reach', {'from': place(S['points'][j[0]]), 'options': {'maxWalkMin': j[2], **PROFILES[j[1]]}}), jobs)
        wjsonl(os.path.join(args.out, 'reach.jsonl'), [
            {'point': j[0], 'profile': j[1], 'limit': j[2], 'a': ra, 'b': rb} for j, (ra, rb) in zip(jobs, res)
        ])
        summary['reach'] = _reach_summary(args, S, jobs, res)
    if 'walks' in only:
        jobs = [(i, prof) for i in range(len(S['walks'])) for prof in PROFILES]
        res = pool_map(pool, lambda j: ask_both(
            'PlanWalk', {'from': place(S['walks'][j[0]]['from']), 'to': place(S['walks'][j[0]]['to']), 'options': PROFILES[j[1]]}), jobs)
        wjsonl(os.path.join(args.out, 'walks.jsonl'), [{'walk': j[0], 'profile': j[1], 'a': wa, 'b': wb} for j, (wa, wb) in zip(jobs, res)])
        summary['walks'], summary['through'] = _walk_summary(S, jobs, res), _through_summary(args, jobs, res)
    if 'plans' in only:
        jobs = list(range(len(S['trips'])))
        body_of = lambda i: {
            'from': place(S['trips'][i]['from']), 'to': place(S['trips'][i]['to']),
            'time': DAY0 + S['trips'][i]['hour'] * 3600, 'options': PROFILES[S['trips'][i]['profile']],
        }
        res = pool_map(pool, lambda i: ask_both('Plan', body_of(i), 120), jobs)
        wjsonl(os.path.join(args.out, 'plans.jsonl'), [{'trip': i, 'a': pa, 'b': pb_} for i, (pa, pb_) in zip(jobs, res)])
        summary['plans'] = _plan_summary(args, S, jobs, res)
    if 'cost' in only:
        c_pool, out = cf.ThreadPoolExecutor(4), {}
        walks = [{'from': place(w['from']), 'to': place(w['to'])} for w in S['walks'][:2000]]
        plans = [{'from': place(t['from']), 'to': place(t['to']), 'time': DAY0 + 8 * 3600} for t in S['trips'][:400]]
        ms_p = lambda xs: [round(pct(xs, 50) * 1e3, 1), round(pct(xs, 95) * 1e3, 1)]
        for name, base in (('a', args.a), ('b', args.b)):
            tw = [x[1] for x in pool_map(c_pool, lambda b: post_ans(base, 'PlanWalk', b), walks)]
            tp = [x[1] for x in pool_map(c_pool, lambda b: post_ans(base, 'Plan', b, 120), plans)]
            out[name] = {'walk_ms_p50_p95': ms_p(tw), 'plan_ms_p50_p95': ms_p(tp)}
        summary['cost'] = out
    wjson(os.path.join(args.out, 'summary.json'), summary, indent=1)
    print(json.dumps(summary, indent=1))

# ---------------------------------------------------------------- audit
AUDIT_NAMES = {
    1: 'guessed end labelled step-free',
    2: 'step-free profile: guessed end without its alert',
    3: 'straight line through a building, not marked a guess (or step-free)',
    4: 'times: legs out of order, journey bounds, arrive-by deadline',
    5: 'reach: over the limit, or lost with a longer limit',
    6: 'error, not OK, timeout or unreadable answer',
}
class Audit:
    def __init__(self, engine):
        self.engine, self.found, self.seen, self.lock, self.no_stop = engine, collections.defaultdict(list), {}, threading.Lock(), 0
    def add(self, inv, path, body, what, dedup=None, **detail):
        with self.lock:
            if dedup is not None and (inv, dedup) in self.seen:
                self.seen[(inv, dedup)]['answers'] += 1
                return
            v = {'endpoint': path, 'body': body, 'what': what, 'answers': 1, **detail}
            if dedup is not None:
                self.seen[(inv, dedup)] = v
            self.found[inv].append(v)
    def ask(self, path, body, timeout):
        status, r, _ = post(self.engine, path, body, timeout)
        if status == 'INVALID_ARGUMENT' and isinstance(r, dict) and 'within walking distance' in str(r.get('error', '')):
            with self.lock:
                self.no_stop += 1
            return None
        if status != 'OK' or not isinstance(r, dict) or 'error' in r:
            self.add(6, path, body, f'{status or "no answer"}: {(r or {}).get("error", "")}'[:200], status=status)
            return None
        return r
def cmd_audit(args):
    walk_key = lambda prof, w: (prof, w.get('kind'), json.dumps(w.get('geometry')))
    guessed = lambda w: w.get('approxStart') is not None or w.get('approxEnd') is not None
    has_unsure = lambda alerts, leg: any(
        a.get('kind') == 'other' and 'step-free' in a.get('text', '') and (leg is None or a.get('leg') == leg)
        for a in alerts or []
    )
    def check_journey(au, path, body, j, prof, deadline, walk_only, legs_out, tag):
        legs, jid = j.get('legs') or [], (tag, j.get('id'))
        for i, l in enumerate(legs):
            if l.get('type') != 'walk':
                continue
            k, approx = walk_key(prof, l), f"leg {i} ({l.get('kind')}) approx [{l.get('approxStart')}, {l.get('approxEnd')}]"
            if guessed(l) and l.get('stepFree'):
                au.add(1, path, body, f'{approx} stepFree', dedup=k, journey=j.get('id'), leg=i)
            if prof != 'normal' and guessed(l) and not has_unsure(j.get('alerts'), None if walk_only else i):
                au.add(2, path, body, f'{approx}, no alert', dedup=k, journey=j.get('id'), leg=i, alerts=j.get('alerts', []))
            legs_out.append({'path': path, 'body': body, 'leg': i, 'journey': j.get('id'), 'w': l, 'dedup': k})
        if not legs:
            return
        bad, times = [], [(l['from']['dep'], l['to']['arr']) if l.get('type') == 'ride' else (l['dep'], l['arr']) for l in legs]
        for i, (d, a) in enumerate(times):
            if a < d:
                bad.append(f'leg {i} arrives {d - a} s before it leaves')
            if i and d < times[i - 1][1]:
                prev, cur, gap = legs[i - 1].get('type'), legs[i].get('type'), times[i - 1][1] - d
                bad.append(
                    f'leg {i} (ride) boarded {gap} s before the walk before it ends' if cur == 'ride' and prev == 'walk'
                    else f'leg {i} ({cur}) leaves {gap} s before leg {i - 1} ({prev}) arrives'
                )
        for key, label, val in (('dep', 'first', times[0][0]), ('arr', 'last', times[-1][1])):
            if j.get(key) != val:
                bad.append(f"journey {key} {j.get(key)} is not its {label} leg's {val} ({j.get(key) - val:+d} s)")
        if deadline is not None and j.get('arr') > deadline:
            bad.append(f"arrives {j.get('arr') - deadline} s after the deadline {deadline}")
        for b in bad:
            au.add(4, path, body, b, dedup=(jid, b), journey=j.get('id'))
    def plan_job(au, t, prof, ab):
        base = {'from': place(t['from']), 'to': place(t['to']), 'options': PROFILES[prof]}
        body = {**base, 'time': DAY0 + (t['hour'] + (3 if ab else 0)) * 3600, **({'arriveBy': True} if ab else {})}
        out, r = [], au.ask('Plan', body, args.timeout)
        answers = [(body, r, body['time'] if ab else None)]
        if r is not None:
            for cur in ('earlier', 'later'):
                if r.get(cur):
                    pb_ = {**base, 'page': r[cur]}
                    answers.append((pb_, au.ask('Plan', pb_, args.timeout), None))
        for b, a, deadline in answers:
            if a is None:
                continue
            try:
                tag = (json.dumps(base, sort_keys=True), prof)
                for j in a.get('journeys') or []:
                    check_journey(au, 'Plan', b, j, prof, deadline, False, out, tag)
                if a.get('walkOnly'):
                    check_journey(au, 'Plan', b, a['walkOnly'], prof, None, True, out, tag)
            except (KeyError, TypeError) as e:
                au.add(6, 'Plan', b, f'unreadable answer: {type(e).__name__} {e}')
        return out
    def walk_job(au, w, prof):
        body = {'from': place(w['from']), 'to': place(w['to']), 'options': PROFILES[prof]}
        if (r := au.ask('PlanWalk', body, args.timeout)) is None:
            return []
        if 'geometry' not in r:
            au.add(6, 'PlanWalk', body, 'unreadable answer: no geometry')
            return []
        k = walk_key(prof, r)
        if guessed(r) and r.get('stepFree'):
            au.add(1, 'PlanWalk', body, f"approx [{r.get('approxStart')}, {r.get('approxEnd')}] stepFree", dedup=k)
        return [{'path': 'PlanWalk', 'body': body, 'leg': None, 'journey': None, 'w': r, 'dedup': k}]
    def reach_job(au, p, prof):
        sets = []
        for lim in LIMITS:
            body = {'from': place(p), 'options': {'maxWalkMin': lim, **PROFILES[prof]}}
            if (r := au.ask('Reach', body, args.timeout)) is None:
                return
            try:
                s = {x['quayId']: x['secs'] for x in r.get('stops', [])}
            except (IndexError, TypeError) as e:
                au.add(6, 'Reach', body, f'unreadable answer: {type(e).__name__} {e}')
                return
            if over := {k: v for k, v in s.items() if v > lim * 60}:
                msg = f'{len(over)} stops over {lim * 60} s: ' + ', '.join(f'{k} {v} s' for k, v in list(over.items())[:3])
                au.add(5, 'Reach', body, msg, stops=over)
            sets.append((lim, body, s))
        for (l0, b0, s0), (l1, b1, s1) in zip(sets, sets[1:]):
            if lost := {k: v for k, v in s0.items() if k not in s1}:
                msg = f'{len(lost)} stops reached in {l0} min and not in {l1}: ' + ', '.join(f'{k} ({v} s)' for k, v in list(lost.items())[:3])
                au.add(5, 'Reach', b1, msg, stops=lost, shorter=b0)
    def run_through(au, legs):
        rows = [through_row(k, x['w'], 'b') for k, x in enumerate(legs) if not x['w'].get('approximate') and len(x['w'].get('geometry') or []) >= 2]
        if not rows:
            return {'legs': 0, 'network_through': 0}
        r = subprocess.run([args.bin, 'through', args.data], input='\n'.join(rows) + '\n', capture_output=True, text=True)
        if r.returncode != 0:
            raise RuntimeError(f'compare through failed: {r.stderr[-500:]}')
        net_through = 0
        for line in r.stdout.splitlines():
            v = json.loads(line)
            x, segs = legs[v['key']], v['through']
            if not segs:
                continue
            w = x['w']
            n0, n1, a0, a1, net, conn, unmarked = split_through(w, segs, 'b')
            net_through += net
            if unmarked or (conn and w.get('stepFree')):
                pfx = f"leg {x['leg']} ({w.get('kind')}) " if x['leg'] is not None else ''
                what = f"{pfx}segments {conn} through a building; network {[n0, n1]}, approx [{a0}, {a1}], stepFree {w.get('stepFree')}"
                au.add(3, x['path'], x['body'], what, dedup=x['dedup'], journey=x['journey'], leg=x['leg'], segments=conn,
                       unmarked=unmarked, lines=[lonlat(w['geometry'][s:s + 2]) for s in conn])
        return {'legs': len(rows), 'network_through': net_through}
    def examples(vs, n=5):
        seen, out = set(), []
        for v in vs:
            k = json.dumps([v['body'].get('from'), v['body'].get('to')], sort_keys=True)
            if k not in seen and len(out) < n:
                seen.add(k)
                out.append(v)
        return out + [v for v in vs if v not in out][:n - len(out)]
    def curl(engine, v):
        if (m := SERVICE.methods_by_name.get(v['endpoint'])) is None:
            return '(no request to replay)'
        body = to_json(message(getattr(pb, m.input_type.name), v['body']), indent=None)
        return f"npx -y @bufbuild/buf@1.76.0 curl --schema kante/proto --protocol grpcweb -d '{body}' {engine}/kante.v1.Engine/{v['endpoint']}"
    out, t0 = args.out or f'audit-{args.seed}', time.time()
    os.makedirs(out, exist_ok=True)
    log = lambda m: print(f'[{time.time() - t0:6.0f} s] {m}', file=sys.stderr, flush=True)
    r = subprocess.run([args.bin, 'sample', args.data, str(args.points), str(args.seed)], capture_output=True, text=True)
    if r.returncode != 0:
        sys.exit(f'compare sample failed: {r.stderr[-500:]}')
    S = json.loads(r.stdout)
    S['trips'] = S['trips'][:args.trips]
    wjson(os.path.join(out, 'samples.json'), S)
    log(f"sample: {len(S['points'])} points, {len(S['walks'])} walks, {len(S['trips'])} trips")
    au, pool = Audit(args.engine.rstrip('/')), cf.ThreadPoolExecutor(args.threads)
    def run_jobs(name, fn, jobs):
        res, futs = [], [pool.submit(fn, *j) for j in jobs]
        for n, f in enumerate(cf.as_completed(futs)):
            try:
                res.append(f.result())
            except Exception as e:
                au.add(6, '?', {}, f'checker failed: {type(e).__name__} {e}')
            if n % 2000 == 1999:
                log(f'  {name} {n + 1}/{len(jobs)}')
        log(f'{name}: {len(jobs)} done')
        return res
    plan_jobs = [(t, p, ab) for t in S['trips'] for p in PROFILES for ab in (False, True)]
    legs = [x for xs in run_jobs('plans', lambda t, p, ab: plan_job(au, t, p, ab), plan_jobs) for x in (xs or [])]
    legs += [x for xs in run_jobs('walks', lambda w, p: walk_job(au, w, p), [(w, p) for w in S['walks'] for p in PROFILES]) for x in (xs or [])]
    run_jobs('reach', lambda p, prof: reach_job(au, p, prof), [(p, prof) for p in S['points'] for prof in PROFILES])
    log(f'through: {len(legs)} walk legs')
    try:
        th = run_through(au, legs)
    except Exception as e:
        th = {'error': str(e)}
        au.add(6, '(compare through)', {}, f'invariant 3 not checked: {e}')
    counts = {i: len(au.found[i]) for i in AUDIT_NAMES}
    print(
        f"audit of {args.engine}, seed {args.seed}: {len(S['points'])} points, {len(S['walks'])} walks, {len(S['trips'])} trips; "
        f"{th.get('legs', '?')} walk legs tested for 3 ({th.get('network_through', '?')} with a mapped way through a building, not counted); "
        f"{au.no_stop} answers 'no stop within walking distance' (a remote place, not counted)"
    )
    for i, name in AUDIT_NAMES.items():
        vs = au.found[i]
        more = f" (in {sum(v['answers'] for v in vs)} answers)" if any(v['answers'] > 1 for v in vs) else ''
        print(f'{i}. {name}: {len(vs)}{more}')
        if i == 6 and vs:
            for what, n in collections.Counter(v['what'][:90] for v in vs).most_common(5):
                print(f'     {n:6d} × {what}')
        for v in examples(vs):
            cnt = f" (in {v['answers']} answers)" if v['answers'] > 1 else ''
            print(f"   - {v['what']}{cnt}\n     {curl(au.engine, v)}")
    path = os.path.join(out, 'violations.json')
    wjson(path, {
        'engine': args.engine, 'seed': args.seed, 'points': args.points, 'trips': len(S['trips']), 'through': th,
        'counts': {AUDIT_NAMES[i]: n for i, n in counts.items()}, 'violations': {str(i): au.found[i] for i in AUDIT_NAMES},
    }, indent=1)
    print(f'all violations: {path}')
    sys.exit(1 if any(counts.values()) else 0)

# ---------------------------------------------------------------- same (exact diff + keep-alive latency)
class _Conn(threading.local):
    def get(self, base):
        c = self.__dict__.setdefault('c', {})
        if base not in c:
            u = urllib.parse.urlsplit(base)
            c[base] = http.client.HTTPConnection(u.hostname, u.port or 80, timeout=300)
        return c[base]
    def drop(self, base):
        if c := self.__dict__.get('c', {}).pop(base, None):
            c.close()
_CONN = _Conn()
def _same_call(base, method, body):
    m = SERVICE.methods_by_name[method]
    data = message(getattr(pb, m.input_type.name), body).SerializeToString()
    frame = struct.pack('>BI', 0, len(data)) + data
    hdrs = {'Content-Type': 'application/grpc-web+proto', 'X-Grpc-Web': '1', 'Accept': 'application/grpc-web+proto', 'User-Agent': AGENT}
    for attempt in range(2):
        try:
            c, t = _CONN.get(base), time.perf_counter()
            c.request('POST', f'/kante.v1.Engine/{method}', frame, hdrs)
            r = c.getresponse()
            raw, secs = r.read(), time.perf_counter() - t
            break
        except (http.client.HTTPException, OSError) as e:
            _CONN.drop(base)
            if attempt:
                return {'error': f'UNAVAILABLE: {e}'}, 0.0
    hdr = {k.lower(): v for k, v in r.getheaders()}
    try:
        if 'grpc-status' in hdr and (err := _status(hdr)):
            raise err
        if r.status != 200:
            raise KanteError('UNAVAILABLE', f'HTTP {r.status}')
        out, cls = None, getattr(pb, m.output_type.name)
        for flag, chunk in _frames(io.BytesIO(raw).read):
            if flag & 0x80:
                if err := _status(_trailers(chunk)):
                    raise err
                break
            out = out or as_dict(cls.FromString(chunk))
        if out is None:
            raise KanteError('INTERNAL', 'no answer')
        return out, secs
    except KanteError as e:
        return {'error': str(e)}, secs
def _diff(a, b, path='', out=None):
    out = [] if out is None else out
    if isinstance(a, dict) and isinstance(b, dict):
        for k in dict.fromkeys((*a, *b)):
            p = f'{path}.{k}' if path else k
            if k not in b or k not in a:
                out.append([p, a.get(k, '<absent>'), b.get(k, '<absent>')])
            else:
                _diff(a[k], b[k], p, out)
    elif isinstance(a, list) and isinstance(b, list):
        for i in range(max(len(a), len(b))):
            p = f'{path}[{i}]'
            if i >= len(b) or i >= len(a):
                out.append([p, a[i] if i < len(a) else '<absent>', b[i] if i < len(b) else '<absent>'])
            else:
                _diff(a[i], b[i], p, out)
    elif a != b or type(a) is not type(b):
        out.append([path, a, b])
    return out
def cmd_same(args):
    if not args.only_latency and not args.b:
        sys.exit('--b is needed (or --only-latency)')
    ignored = {} if args.no_ignore else {'Plan': {'tookMs': "the search's own run time in ms"}}
    if not args.no_ignore and args.ignore_build:
        ignored.setdefault('GetMeta', {}).update({'commit': 'build commit', 'release': 'release folder'})
    reqs = [json.loads(x) for x in open(args.requests, encoding='utf-8') if x.strip()]
    if args.only:
        only = set(args.only.split(','))
        reqs = [r for r in reqs if r['method'] in only]
    engines = [args.a] if args.only_latency else [args.a, args.b]
    os.makedirs(args.out, exist_ok=True)
    def strip_ignored(method, x):
        def drop(v, pat):
            if not pat or not isinstance(v, dict):
                return
            head, rest = pat[0], pat[1:]
            key, idx = (head[:-2], True) if head.endswith('[]') else (head, False)
            if key not in v:
                return
            if not rest and not idx:
                del v[key]
            elif idx:
                for e in v[key]:
                    drop(e, rest)
            else:
                drop(v[key], rest)
        for p in ignored.get(method, {}):
            drop(x, p.split('.'))
        return x
    def ask_one(req):
        res = [(e, *_same_call(e, req['method'], req['body'])) for _ in range(args.repeat) for e in engines]
        out = []
        for e in engines:
            mine = [(strip_ignored(req['method'], a), s) for x, a, s in res if x == e]
            out.append({
                'answer': mine[0][0], 'secs': statistics.median(s for _, s in mine),
                'stable': len({json.dumps(a, sort_keys=True) for a, _ in mine}) == 1,
            })
        return out
    t0 = time.time()
    with cf.ThreadPoolExecutor(args.threads) as pool:
        results = []
        for i, f in enumerate([pool.submit(ask_one, r) for r in reqs]):
            results.append(f.result())
            if i % 500 == 499:
                print(f'  {i + 1}/{len(reqs)}', file=sys.stderr)
    methods = list(dict.fromkeys(r['method'] for r in reqs))
    summary = {
        m: {'count': 0, 'identical': 0, 'different': 0, 'errors_a': 0, 'unstable_a': 0, **({} if args.only_latency else {'errors_b': 0, 'unstable_b': 0})}
        for m in methods
    }
    secs, diffs, unstables = {m: [[] for _ in engines] for m in methods}, [], []
    for r, res in zip(reqs, results):
        s = summary[r['method']]
        s['count'] += 1
        for name, x, sec in zip('ab', res, secs[r['method']]):
            sec.append(x['secs'])
            s[f'errors_{name}'] += 'error' in x['answer']
            if not x['stable']:
                s[f'unstable_{name}'] += 1
                unstables.append({'id': r['id'], 'engine': name, 'request': r['body']})
        if args.only_latency:
            continue
        if d := _diff(res[0]['answer'], res[1]['answer']):
            s['different'] += 1
            diffs.append({
                'id': r['id'], 'method': r['method'], 'request': r['body'],
                'paths': len(d), 'diff': d[:200], 'a': res[0]['answer'], 'b': res[1]['answer'],
            })
        else:
            s['identical'] += 1
    wjsonl(os.path.join(args.out, 'diffs.jsonl'), diffs, ensure_ascii=False)
    wjsonl(os.path.join(args.out, 'unstable.jsonl'), unstables, ensure_ascii=False)
    lat = lambda xs: {'p50': round(pct(xs, 50) * 1e3, 2), 'p95': round(pct(xs, 95) * 1e3, 2), 'max': round(max(xs) * 1e3, 2)} if xs else None
    for m in methods:
        for name, sec in zip('ab', secs[m]):
            summary[m][f'latency_ms_{name}'] = lat(sec)
        if args.only_latency:
            del summary[m]['identical'], summary[m]['different']
    total = {k: sum(s.get(k, 0) for s in summary.values()) for k in ('count', 'identical', 'different', 'errors_a', 'errors_b')}
    wjson(os.path.join(args.out, 'summary.json'), {
        'a': args.a, 'b': args.b, 'requests': args.requests, 'threads': args.threads, 'repeat': args.repeat,
        'seconds': round(time.time() - t0, 1), 'ignored': ignored, 'total': total, 'methods': summary,
    }, indent=1, ensure_ascii=False)
    w = max(len(m) for m in methods)
    for m in methods:
        s = summary[m]
        la, lb = s['latency_ms_a'], s.get('latency_ms_b')
        mid = '' if args.only_latency else f"  same {s['identical']:5}  differ {s['different']:4}  err {s['errors_a']}/{s['errors_b']}"
        tail = f"  B {lb['p50']:.1f}/{lb['p95']:.1f}/{lb['max']:.1f} ms" if lb else ''
        print(f"{m:<{w}} {s['count']:5}{mid}  A p50/p95/max {la['p50']:.1f}/{la['p95']:.1f}/{la['max']:.1f} ms{tail}")
    if not args.only_latency:
        print(f'{len(diffs)} of {len(reqs)} requests differ ({args.out}/diffs.jsonl)')
    sys.exit(1 if diffs else 0)

# ---------------------------------------------------------------- requests (build same-requests.jsonl)
def cmd_requests(args):
    rng, S = random.Random(args.seed), rjson(args.samples)
    at = lambda r, lo=5, hi=23: DAY_SAME + r.randint(lo, hi) * 3600 + r.randint(0, 59) * 60
    opts = lambda i: {**PROFILES[list(PROFILES)[i % 3]], **({'hills': 'avoid'} if i % 7 == 3 else {'hills': 'ignore'} if i % 11 == 5 else {})}
    reqs, pts = [], S['points']
    add = lambda method, body: reqs.append({'method': method, 'body': body})
    stations, station_pos = [p for p in pts if p.get('id')], [p for p in pts if p['kind'] == 'station']
    cases, groups = rjson(EVAL_DIR / 'cases.json'), collections.defaultdict(list)
    for c in cases:
        groups[c['group']].append(c)
    picked = [
        x for g in sorted(groups)
        for x in rng.sample(groups[g], min(len(groups[g]), max(10, round(len(groups[g]) * 260 / len(cases)))))
    ] + rng.sample(rjson(EVAL_DIR / 'cases-li.json'), 50)
    for i, c in enumerate(picked):
        add('Search', {'q': c['q'], **({'near': {'lat': c['at'][1], 'lon': c['at'][0]}} if i % 5 else {}), **({'limit': 5} if i % 9 == 4 else {})})
    for i, c in enumerate(rng.sample(rjson(EVAL_DIR / 'cases-kinds.json'), 60)):
        near = {'lat': c['at'][1], 'lon': c['at'][0]}
        box = {'southWest': {'lat': near['lat'] - 0.02, 'lon': near['lon'] - 0.02}, 'northEast': {'lat': near['lat'] + 0.02, 'lon': near['lon'] + 0.02}}
        extra = {'radiusM': 2000} if i % 3 == 1 else {'within': box} if i % 3 == 2 else {}
        add('Search', {'q': c['query'], 'near': near, **extra})
    for c in rng.sample(rjson(EVAL_DIR / 'cases-reverse.json'), 200):
        add('Reverse', {'pos': {'lat': c['at'][1], 'lon': c['at'][0]}})
    for p in rng.sample(pts, 100):
        add('Reverse', {'pos': pos_of(p)})
    ends = (
        [(place(t['from'], False), {'pos': pos_of(t['to'])}) for t in rng.sample(S['trips'], 120)]
        + [(place(a, False), place(b, False)) for a, b in (rng.sample(stations, 2) for _ in range(60))]
        + [(place(rng.choice(stations), False), {'pos': pos_of(rng.choice(S['trips'])['to'])}) for _ in range(60)]
        + [({'pos': pos_of(rng.choice(pts))}, place(rng.choice(stations), False)) for _ in range(60)]
    )
    for i, (a, b) in enumerate(ends):
        add('Plan', {'from': a, 'to': b, 'time': at(rng), 'options': opts(i), **({'arriveBy': True} if i % 3 == 2 else {})})
    walks = [(w['from'], w['to']) for w in rng.sample(S['walks'], 250)]
    while len(walks) < 300:
        a = rng.choice(pts)
        if near := [q for q in pts if 1.5 <= dist_km(a, q) <= 3.0]:
            walks.append((a, rng.choice(near)))
    for i, (a, b) in enumerate(walks):
        add('PlanWalk', {
            'from': place(a, False), 'to': {'pos': pos_of(b)}, 'time': at(rng, 0, 23),
            'options': opts(i), **({'limitS': 900.0} if i % 13 == 6 else {}),
        })
    for i, p in enumerate(rng.sample(pts, 200)):
        add('Reach', {'from': place(p, False), 'options': {**PROFILES[list(PROFILES)[i % 3]], 'maxWalkMin': LIMITS[i // 3 % 3]}})
    for i, p in enumerate(rng.sample(stations, 150)):
        add('Departures', {'station': p['id'], 'time': at(rng, 0, 23), **({'topUp': 6} if i % 2 else {}), **({'limit': 100} if i % 5 == 3 else {})})
    for i, p in enumerate(rng.sample(stations, 40)):
        add('Due', {'station': p['id'], 't': at(rng), **({'before': 300, 'after': 1800, 'limit': 60} if i % 4 == 1 else {})})
    for i, p in enumerate(rng.sample(station_pos, 30)):
        add('Due', {'near': pos_of(p), 't': at(rng), **({'radius': 300.0} if i % 2 else {})})
    for p in rng.sample(pts, 50):
        h = rng.choice([0.005, 0.01, 0.02, 0.045])
        box = {'southWest': {'lat': p['lat'] - h, 'lon': p['lon'] - h * 1.5}, 'northEast': {'lat': p['lat'] + h, 'lon': p['lon'] + h * 1.5}}
        add('Vehicles', {'bbox': box, 't': at(rng)})
    add('GetMeta', {})
    rng2, kante = random.Random(args.seed + 1), Engine(args.engine)
    def ask_k(r):
        try:
            return kante.ask(r['method'], r['body'], 120)
        except KanteError:
            return None
    rides, quays, deps, vehicles, derived = [], [], [], [], []
    add_d = lambda method, body: derived.append({'method': method, 'body': body})
    for i, r in enumerate([r for r in reqs if r['method'] == 'Plan']):
        if a := ask_k(r):
            rides += [leg for j in a.get('journeys', []) for leg in j['legs'] if leg['type'] == 'ride']
            if i % 6 == 0:
                for k in ('earlier', 'later'):
                    if a.get(k):
                        add_d('Plan', {**r['body'], 'page': a[k]})
    for r in [r for r in reqs if r['method'] == 'Departures']:
        if a := ask_k(r):
            deps += a.get('departures', [])
            quays += [q['id'] for q in a.get('quays', [])]
    for r in [r for r in reqs if r['method'] == 'Vehicles']:
        if a := ask_k(r):
            vehicles += [(r['body']['t'], v) for v in a.get('vehicles', [])]
    for q in rng2.sample(sorted(set(quays)), 50):
        add_d('Departures', {'quay': q, 'time': at(rng2, 0, 23)})
    for q in rng2.sample(sorted(set(quays)), 30):
        add_d('Due', {'quay': q, 't': at(rng2)})
    trips = {}
    for x in rides + deps:
        trips.setdefault((x['tripId'], x['serviceDate']), x)
    for tid, date in rng2.sample(sorted(trips), min(150, len(trips))):
        x = trips[(tid, date)]
        dep = x['from']['dep'] if 'from' in x else x['dep']
        add_d('GetTrip', {'id': tid, 'date': date, 't': dep + rng2.choice([-3600, -300, 60, 600, 1800, 7200])})
    rides = [r for r in rides if r['from'].get('quay', {}).get('stationId') and 'dep' in r['from']]
    for r in rng2.sample(rides, min(50, len(rides))):
        b = {'from': r['from']['quay']['stationId'], 'dep': r['from'].get('aimedDep', r['from']['dep']),
             'line': r['line'].get('name', ''), 'number': r.get('number', '')}
        if rng2.random() < 0.7 and r['to'].get('quay', {}).get('stationId') and 'arr' in r['to']:
            b.update(to=r['to']['quay']['stationId'], arr=r['to'].get('aimedArr', r['to']['arr']))
        add_d('Match', b)
    vehicles = [(t, v) for t, v in vehicles if v.get('point')]
    for i, (t, v) in enumerate(rng2.sample(vehicles, min(50, len(vehicles)))):
        add_d('Identify', {
            'pos': v['point'], 't': t, 'line': v['line'].get('name', ''),
            'headsign': v.get('headsign', '') if i % 4 else '',
            **({'bearing': v['heading']} if 'heading' in v and i % 3 else {}),
        })
    order = ['GetMeta', 'Search', 'Reverse', 'Plan', 'PlanWalk', 'Reach', 'Departures', 'Due', 'GetTrip', 'Vehicles', 'Identify', 'Match']
    reqs = sorted(reqs + derived, key=lambda r: order.index(r['method']))
    n, rows = collections.Counter(), []
    for r in reqs:
        n[r['method']] += 1
        rows.append({'id': f"{r['method']}/{n[r['method']]:04d}", **r})
    wjsonl(args.out, rows, ensure_ascii=False)
    print(json.dumps(dict(n)), file=sys.stderr)

# ---------------------------------------------------------------- fastest (vs SBB + monotonicity)
FAST_OPTS = {
    'walkSpeed': 1.306, 'stairs': 'ok', 'escalators': True, 'wheelchair': False,
    'hills': 'normal', 'flatterChanges': True, 'transferMarginS': 0, 'maxWalkMin': 20,
}
HUBS = {
    'Zürich HB', 'Bern', 'Basel SBB', 'Lausanne', 'Genève', 'Luzern', 'St. Gallen', 'Lugano', 'Chur', 'Sion',
    'Biel/Bienne', 'Winterthur', 'Olten', 'Neuchâtel', 'Fribourg/Freiburg', 'Bellinzona', 'Thun', 'Interlaken Ost', 'Visp', 'Locarno',
}
def cmd_fastest(args):
    first = lambda side, nb=0: min((j for j in side.get('js', []) if j['dep'] >= nb), key=lambda j: j['arr'], default=None)
    first_arr = lambda side, nb=0: (j := first(side, nb)) and j['arr']
    save = lambda res, path: (wjson(path + '.tmp', res, ensure_ascii=False), os.replace(path + '.tmp', path))
    options = {**FAST_OPTS, **{k: json.loads(v) for kv in (getattr(args, 'set', None) or []) for k, v in [kv.split('=', 1)]}}
    def ask_engine(q, at=None):
        ref = lambda e: {'pos': pos_of(e)} if q.get('points') else {'id': e['kid']}
        t0 = time.time()
        try:
            d = Engine(args.engine, agent='kante-fastest').ask(
                'Plan', {'from': ref(q['from']), 'to': ref(q['to']), 'time': at or zurich_ts(q['when']), 'options': options})
        except KanteError as e:
            if e.code != 'INVALID_ARGUMENT':
                raise
            return {'js': [], 'err': e.message[:200]}
        js = [{
            'dep': j['dep'], 'arr': j['arr'], 'tr': j['transfers'],
            'legs': [
                f"{l['line'].get('name')} {l['from']['quay']['stationName']} {zurich_hm(l['from']['dep'])} > "
                f"{l['to']['quay']['stationName']} {zurich_hm(l['to']['arr'])}"
                if l['type'] == 'ride' else f"  walk ({l['kind']}) {l['durationS'] / 60:.1f} min, {l['distanceM']} m"
                for l in j['legs'] if l['type'] == 'ride' or l['durationS'] >= 60
            ],
            'alerts': [a['text'] for a in j.get('alerts', [])],
            'long': any(a['kind'] == 'long-walk' for a in j.get('alerts', [])),
        } for j in d['journeys']]
        return {'js': js, 'ms': d.get('tookMs'), 'wall': time.time() - t0}
    def ask_sbb(q):
        w = dt.datetime.fromisoformat(q['when'])
        end = lambda e: f"{e['lat']:.6f},{e['lon']:.6f}" if q.get('points') else e['hid']
        qs = urllib.parse.urlencode({'from': end(q['from']), 'to': end(q['to']), 'date': w.strftime('%Y-%m-%d'), 'time': w.strftime('%H:%M'), 'limit': 6})
        req = urllib.request.Request('https://transport.opendata.ch/v1/connections?' + qs, headers={'user-agent': 'kante-fastest'})
        with urllib.request.urlopen(req, timeout=60) as r:
            d = json.load(r)
        return {'js': [{
            'dep': c['from']['departureTimestamp'], 'arr': c['to']['arrivalTimestamp'],
            'tr': len(rides := [s for s in c['sections'] if s.get('journey')]) - 1,
            'legs': [
                f"{s['journey']['category']}{s['journey']['number']} {s['departure']['station']['name']} "
                f"{zurich_hm(s['departure']['departureTimestamp'])} > {s['arrival']['station']['name']} {zurich_hm(s['arrival']['arrivalTimestamp'])}"
                for s in rides
            ],
        } for c in d.get('connections', [])]}
    def report(path, min_diff, show_legs):
        res, later, earlier, none_k, none_s, neither, compared = rjson(path), [], 0, [], 0, 0, 0
        for q in res:
            ka, sa = first_arr(q['k']), first_arr(q['s'], zurich_ts(q['when']) - 60)
            if ka is None and sa is None:
                neither += 1
            elif ka is None:
                none_k.append(q)
            elif sa is None:
                none_s += 1
            else:
                compared += 1
                d = (ka - sa) / 60
                if d > min_diff:
                    later.append((d, q))
                earlier += d < -min_diff
        print(
            f"{len(res)} trips, {compared} answered by both: the engine arrives more than {min_diff} min after SBB in {len(later)}, "
            f"more than {min_diff} min before it in {earlier}; no journey from the engine where SBB has one: {len(none_k)}; "
            f"none from SBB: {none_s}; from neither: {neither}"
        )
        for d, q in [(None, q) for q in none_k] + sorted(later, key=lambda r: -r[0]):
            print(f"\n{'no journey' if d is None else f'{d:+.0f} min'}  {q['from']['name']} -> {q['to']['name']}  {q['when']}  ({q['km']} km)")
            if show_legs:
                for name, side, nb in (('engine', q['k'], 0), ('SBB', q['s'], zurich_ts(q['when']) - 60)):
                    best = first(side, nb)
                    msg = f"{zurich_hm(best['dep'])} -> {zurich_hm(best['arr'])}, {best['tr']} changes" if best else side.get('err', 'none')
                    print(f'  {name}: {msg}')
                    for l in (best or {}).get('legs', []):
                        print('      ' + l)
    if args.fcmd == 'sample':
        st = []
        with zipfile.ZipFile(args.gtfs) as z:
            for row in csv.DictReader(io.TextIOWrapper(z.open('stops.txt'), encoding='utf-8-sig')):
                if row['location_type'] == '1' and row['didok'].isdigit():
                    d, lat, lon = int(row['didok']), float(row['stop_lat']), float(row['stop_lon'])
                    if 8500000 <= d < 8600000 and 45.8 < lat < 47.85 and 5.9 < lon < 10.5:
                        st.append({'kid': 'st:' + row['stop_id'], 'hid': str(d), 'name': row['stop_name'], 'lat': lat, 'lon': lon})
        rnd, hubs, days = random.Random(args.seed), [s for s in st if s['name'] in HUBS], args.days.split(',')
        res = rjson(args.out) if os.path.exists(args.out) else []
        asked, draw = max((q.get('draw', i + 1) for i, q in enumerate(res)), default=0), 0
        hours = [5, 6, 7, 8, 9, 11, 13, 15, 16, 17, 18, 19, 20, 21, 22, 23]
        while len(res) < args.trips:
            kind, a = rnd.choice(['any', 'any', 'hub', 'near']), rnd.choice(st)
            if kind == 'any':
                b = rnd.choice(st)
            elif kind == 'hub':
                b = rnd.choice(hubs)
                if rnd.random() < 0.5:
                    a, b = b, a
            else:
                b = rnd.choice([s for s in st if 3 < dist_km(a, s) < 60])
            if dist_km(a, b) < 2:
                continue
            when = f"{rnd.choice(days)}T{rnd.choice(hours):02d}:{rnd.choice([0, 10, 20, 30, 40, 50]):02d}"
            q = {'kind': kind, 'from': a, 'to': b, 'when': when, 'km': round(dist_km(a, b), 1)}
            if args.points:
                def beside(e):
                    r_, th = rnd.uniform(50, 600), rnd.uniform(0, 2 * math.pi)
                    return {**e, 'lat': e['lat'] + r_ * math.cos(th) / 111200, 'lon': e['lon'] + r_ * math.sin(th) / 76000, 'name': 'near ' + e['name']}
                q['from'], q['to'], q['points'] = beside(a), beside(b), True
            draw += 1
            if draw <= asked:
                continue
            q['draw'] = draw
            try:
                q['k'], q['s'] = ask_engine(q), ask_sbb(q)
            except Exception as e:
                print(f"failed, left out: {q['from']['name']} -> {q['to']['name']} {when}: {e}", file=sys.stderr)
                time.sleep(5)
                continue
            res.append(q)
            save(res, args.out)
            ka, sa = first_arr(q['k']), first_arr(q['s'], zurich_ts(when) - 60)
            diff = '' if not (ka and sa) else f'{round((ka - sa) / 60):+d} min'
            print(len(res), q['from']['name'], '->', q['to']['name'], when, '| engine', ka and zurich_hm(ka), '| SBB', sa and zurich_hm(sa), diff, flush=True)
            time.sleep(1)
    elif args.fcmd == 'rerun':
        res = ex_map(lambda q: {**q, 'k': ask_engine(q)}, rjson(args.inp), 4)
        save(res, args.out)
        ms = sorted(q['k'].get('ms') or 0 for q in res)
        print(f"{len(res)} trips; the engine's own time: median {ms[len(ms) // 2]:.0f} ms, 90 % under {ms[int(len(ms) * 0.9)]:.0f} ms, longest {ms[-1]:.0f} ms")
        report(args.out, 5, False)
    elif args.fcmd == 'report':
        report(args.inp, args.min, args.legs)
    elif args.fcmd == 'later':
        res, within = rjson(args.inp), lambda side: {'js': [j for j in side['js'] if not j.get('long')]}
        def one(q):
            t, asked = zurich_ts(q['when']), ask_engine(q)
            arr0 = first_arr(within(asked))
            if arr0 is None and asked['js']:
                return None
            for dh in (2, 5, 9):
                if (b := first(within(ask_engine(q, at=t + dh * 3600)))) and (arr0 is None or b['arr'] < arr0 - 60):
                    return q, arr0, dh, b
        bad = [r for r in ex_map(one, res, 4) if r]
        for q, arr0, dh, b in bad:
            print(
                f"{q['from']['name']} -> {q['to']['name']} {q['when']}: first arrival {arr0 and zurich_hm(arr0)}; "
                f"asked {dh} h later: {zurich_hm(b['dep'])} -> {zurich_hm(b['arr'])}"
            )
        print(f"{len(bad)} of {len(res)} trips: a later question found an earlier arrival")
        sys.exit(1 if bad else 0)

# ---------------------------------------------------------------- regressions
def cmd_regressions(args):
    pt = lambda lat, lon, name: {'pos': {'lat': lat, 'lon': lon}, 'name': name}
    walk = lambda e, frm, to, prof: post_ans(e, 'PlanWalk', {'from': frm, 'to': to, 'options': PROFILES[prof]})[0]
    reach = lambda e, frm, prof, lim: {
        x['quayId']: x['secs'] for x in post_ans(e, 'Reach', {'from': frm, 'options': {'maxWalkMin': lim, **PROFILES[prof]}})[0].get('stops', [])
    }
    plan = lambda e, frm, to, hour, prof: post_ans(e, 'Plan', {'from': frm, 'to': to, 'time': DAY0 + hour * 3600, 'options': PROFILES[prof]}, 120)[0]
    failed = 0
    def case(name, ok, b_says, a_says=''):
        nonlocal failed
        failed += not ok
        print(f"{'ok  ' if ok else 'FAIL'}  {name}\n      branch: {b_says}" + (f"\n      main:   {a_says}" if a_says else ''))
    frm, to = pt(47.546155, 7.758926, 'street'), pt(47.5500, 7.7630, 'address')
    for prof in PROFILES:
        wb, wa = walk(args.b, frm, to, prof), walk(args.a, frm, to, prof)
        first = lambda w: dist_m(w['geometry'][0], w['geometry'][1]) if len(w.get('geometry', [])) > 1 else None
        case(f'#16572 {prof}: starts on a way at hand (under 3 m), not a guess',
             first(wb) is not None and first(wb) < 3.0 and wb.get('approxStart') is None,
             f"first line {first(wb):.2f} m, approxStart {wb.get('approxStart')}, stepFree {wb.get('stepFree')}",
             f"first line {first(wa):.2f} m")
    frm, stop = pt(46.194838, 6.145331, 'street'), 'ch:1:sloid:95021:0:22341'
    rb, ra = reach(args.b, frm, 'normal', 10), reach(args.a, frm, 'normal', 10)
    case(f'#13520 normal 10 min: {stop} reached', stop in rb, f'{rb.get(stop)} s', f'{ra.get(stop)} s')
    frm = pt(46.750593, 7.208789, 'address')
    for prof in PROFILES:
        sets = [reach(args.b, frm, prof, lim) for lim in LIMITS]
        lost = [s for k in range(2) for s in sets[k] if s not in sets[k + 1]]
        case(f'#846 {prof}: a stop reached in 5 or 10 min is reached with more time', not lost, f'{len(lost)} lost with more time: {lost[:3]}')
    frm, to = pt(46.075076, 9.0179, 'address'), pt(46.179886, 8.799636, 'address')
    first_arr = lambda p: min((j['arr'] for j in p.get('journeys') or []), default=None)
    ab, aa = first_arr(plan(args.b, frm, to, 8, 'wheelchair')), first_arr(plan(args.a, frm, to, 8, 'wheelchair'))
    case('#4460 wheelchair 08:00: arrives no later than main (5 min)', ab is not None and (aa is None or ab <= aa + 300), f'first arrival {ab}', f'{aa}')
    wo = plan(args.b, pt(47.096772, 7.129509, 'address'), pt(47.099791, 7.131613, 'address'), 12, 'wheelchair').get('walkOnly') or {}
    leg = (wo.get('legs') or [{}])[0]
    guessed = leg.get('approxStart') is not None or leg.get('approxEnd') is not None
    said = any(a.get('kind') == 'other' and 'step-free' in a.get('text', '') for a in wo.get('alerts') or [])
    case('#20 wheelchair walking only: a guessed end carries the alert', not guessed or said or leg.get('stepFree'),
         f"approxStart {leg.get('approxStart')} approxEnd {leg.get('approxEnd')} stepFree {leg.get('stepFree')} alert {said}")
    frm, to = pt(47.450808, 7.805682, 'address'), pt(47.046756, 8.301144, 'address')
    bad = []
    for j in plan(args.b, frm, to, 23, 'normal').get('journeys') or []:
        for l in j['legs']:
            if l.get('type') == 'walk' and l.get('kind') in ('access', 'egress') and not l.get('approximate'):
                q = (l['from'] if l['kind'] == 'egress' else l['to']).get('quay') or {}
                if not (qid := q.get('sloid') or q.get('id')):
                    continue
                wq = walk(args.b, {'quay': qid}, to, 'normal') if l['kind'] == 'egress' else walk(args.b, frm, {'quay': qid}, 'normal')
                if abs(wq.get('durationS', 0) - l['durationS']) > 1:
                    bad.append((l['kind'], l['durationS'], wq.get('durationS')))
    case('#4644 normal 23:00: each first and last walk takes what the same walk asked alone takes (within 1 s)', not bad, f'{len(bad)} differ: {bad[:3]}')
    print(f"\n{'all passed' if not failed else f'{failed} failed'}")
    sys.exit(1 if failed else 0)

# ---------------------------------------------------------------- outside
OUT_CITIES = {
    'Zürich': (47.3779, 8.5402), 'Bern': (46.9490, 7.4391), 'Basel': (47.5476, 7.5897), 'Genève': (46.2102, 6.1424),
    'Lausanne': (46.5168, 6.6291), 'Luzern': (47.0502, 8.3102), 'Winterthur': (47.5003, 8.7237), 'St. Gallen': (47.4233, 9.3696),
}
VARIANTS = {
    'default': {}, 'walk8': {'maxWalkMin': 8}, 'walk5': {'maxWalkMin': 5},
    'margin2': {'transferMarginS': 120}, 'walk5margin2': {'maxWalkMin': 5, 'transferMarginS': 120},
}
WEIGHTS = {
    'cold': {'open': 1.0, 'roof': 0.5, 'under': 0.25, 'indoor': 0.0},
    'rain': {'open': 1.0, 'roof': 0.1, 'under': 0.0, 'indoor': 0.0},
    'open-only': {'open': 1.0, 'roof': 1.0, 'under': 1.0, 'indoor': 0.0},
}
CLASS_PART = {'open': 'open', 'roof': 'roof', 'underground': 'under', 'indoor': 'indoor'}
REFUGE_MARGIN_S, LIVE_BUFFER_S, MISSED_WAIT_MAX_S, CATCH_S = 60, 90, 3600, 10
SLACK_BUCKETS = (0, 30, 60, 120, 240, 480)
def norm_line(s):
    s = unicodedata.normalize('NFKD', s or '').encode('ascii', 'ignore').decode().lower()
    return ''.join(c for c in s if c.isalnum())
def station_uic(sloid, fallback=None):
    p = (sloid or '').split('sloid:')
    return str(8500000 + int(p[1].split(':')[0])) if len(p) == 2 and p[1].split(':')[0].isdigit() else fallback
def _hops():
    spec = importlib.util.spec_from_file_location('ist_daten_hops', Path(__file__).resolve().parents[3] / 'livemap/measure/ist_daten_hops.py')
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    return m
def _swiss_unix(s):
    if not (s := s.strip()):
        return ''
    t = dt.datetime.strptime(s, '%d.%m.%Y %H:%M:%S' if s.count(':') == 2 else '%d.%m.%Y %H:%M')
    last_sun = lambda m: (d := dt.date(t.year, m + 1, 1) - dt.timedelta(days=1)) - dt.timedelta(days=(d.weekday() + 1) % 7)
    summer = dt.datetime.combine(last_sun(3), dt.time(2)) <= t < dt.datetime.combine(last_sun(10), dt.time(3))
    return str(int((t - dt.timedelta(hours=2 if summer else 1)).replace(tzinfo=dt.timezone.utc).timestamp()))
def reduce_day(args):
    cache, day, url = args
    out = Path(cache) / f'{day}.csv.gz'
    if out.exists():
        return day, 'cached'
    raw = Path(cache) / f'{day}_istdaten.csv'
    if not raw.exists():
        _hops().download(url, str(raw))
    n, tmp = 0, str(out) + '.part'
    with open(raw, encoding='utf-8-sig', newline='') as f, gzip.open(tmp, 'wt', newline='') as g:
        r = csv.reader(f, delimiter=';')
        ix, w = {c: i for i, c in enumerate(next(r))}, csv.writer(g)
        w.writerow(['fahrt', 'station', 'line', 'product', 'sched_arr', 'arr', 'arr_real', 'sched_dep', 'dep', 'dep_real', 'cancelled', 'extra'])
        for row in r:
            bp = row[ix['BPUIC']]
            if not bp.startswith('85') or row[ix['DURCHFAHRT_TF']] == 'true':
                continue
            w.writerow([
                row[ix['FAHRT_BEZEICHNER']], station_uic(row[ix['SLOID']], bp[:7]), norm_line(row[ix['LINIEN_TEXT']]), row[ix['PRODUKT_ID']].strip(),
                _swiss_unix(row[ix['ANKUNFTSZEIT']]), _swiss_unix(row[ix['AN_PROGNOSE']]), int(row[ix['AN_PROGNOSE_STATUS']] == 'REAL'),
                _swiss_unix(row[ix['ABFAHRTSZEIT']]), _swiss_unix(row[ix['AB_PROGNOSE']]), int(row[ix['AB_PROGNOSE_STATUS']] == 'REAL'),
                int(row[ix['FAELLT_AUS_TF']] == 'true'), int(row[ix['ZUSATZFAHRT_TF']] == 'true'),
            ])
            n += 1
    os.replace(tmp, out)
    raw.unlink()
    return day, n
def cmd_istdaten(a):
    os.makedirs(a.cache, exist_ok=True)
    links = _hops().discover_links()
    if missing := [d for d in a.days if d not in links]:
        raise SystemExit(f'not published: {missing}')
    with Pool(min(len(a.days), 8)) as p:
        for day, n in p.imap_unordered(reduce_day, [(a.cache, d, links[d]) for d in a.days]):
            print(day, n, flush=True)
def load_addresses(data):
    out = {c: {'core': [], 'agglo': []} for c in OUT_CITIES}
    for lat, lon, row, ix in iter_register(data):
        item = (lat, lon, row[ix['BDG_CATEGORY']] == 'residential')
        if (com := row[ix['COM_NAME']]) in OUT_CITIES:
            out[com]['core'].append(item)
            continue
        for c, hub in OUT_CITIES.items():
            if 4 <= dist_km((lat, lon), hub) <= 18:
                out[c]['agglo'].append(item)
                break
    return out
def sample_trips(addr, n, days, rng):
    cities = list(OUT_CITIES)
    home = {c: {k: [a for a in v if a[2]] for k, v in d.items()} for c, d in addr.items()}
    trips = []
    while len(trips) < n:
        u, c = rng.random(), rng.choice(cities)
        if u < 0.60:
            kind, o, d = 'urban', rng.choice(home[c]['core']), rng.choice(addr[c]['core'])
            if dist_km(o, d) < 1.2:
                continue
        elif u < 0.85:
            kind, o, d = 'agglo', rng.choice(home[c]['agglo']), rng.choice(addr[c]['core'])
            if rng.random() < 0.5:
                o, d = d, o
        else:
            c2 = rng.choice([x for x in cities if x != c])
            kind, o, d, c = 'intercity', rng.choice(home[c]['core']), rng.choice(addr[c2]['core']), f'{c}-{c2}'
        day, minute = rng.choice(days), rng.randint(390, 1230)
        t = dt.datetime.fromisoformat(day).replace(hour=minute // 60, minute=minute % 60, tzinfo=dt.timezone(dt.timedelta(hours=1)))
        trips.append({
            'id': len(trips), 'kind': kind, 'city': c, 'from': o[:2], 'to': d[:2],
            'day': day, 'time': int(t.timestamp()), 'km': round(dist_km(o, d), 2),
        })
    return trips
def walk_parts(w):
    pts, lv = w.get('geometry', []), w.get('levels', [])
    cover = {i: c['kind'] for c in w.get('covered', []) for i in range(c['from'], c['to'])}
    parts = {'open': 0.0, 'roof': 0.0, 'under': 0.0, 'indoor': 0.0}
    for i in range(len(pts) - 1):
        m = dist_m(pts[i], pts[i + 1])
        k = cover.get(i)
        la, lb = (lv[i].get('level', 0) if i < len(lv) else 0), (lv[i + 1].get('level', 0) if i + 1 < len(lv) else 0)
        key = 'indoor' if k == 'indoors' else 'under' if (k == 'underpass' or (la + lb) / 2 < 0) else 'roof' if k in ('arcade', 'passage') else 'open'
        parts[key] += m
    if w.get('approximate'):
        parts = {'open': sum(parts.values()) or w.get('distanceM', 0), 'roof': 0.0, 'under': 0.0, 'indoor': 0.0}
    return {k: round(v) for k, v in parts.items()}
def journey_of(j):
    def call_of(c):
        q = c.get('quay', {})
        return {
            'quay': q.get('id', ''), 'station': q.get('stationId', ''), 'name': q.get('stationName', ''),
            'level': q.get('level'), **{k: c.get(k) for k in ('aimedArr', 'aimedDep', 'arr', 'dep')},
        }
    legs = [
        {'t': 'walk', 'kind': l['kind'], 'dep': l['dep'], 'arr': l['arr'], 's': l['durationS'], 'm': l['distanceM'],
         'approx': l.get('approximate', False), 'parts': walk_parts(l), 'to': (l['to'].get('quay') or {}).get('id')}
        if l['type'] == 'walk' else
        {'t': 'ride', 'line': l['line'].get('name', ''), 'cat': l['line'].get('category', ''), 'mode': l['line'].get('mode', ''),
         'trip': l['tripId'], 'date': l['serviceDate'], 'from': call_of(l['from']), 'to': call_of(l['to']),
         'seated': l.get('stayOnBoard', False), 'headway': l.get('headwayS')}
        for l in j['legs']
    ]
    return {
        'dep': j['dep'], 'arr': j['arr'], 'transfers': j['transfers'],
        'walkS': j['walkS'], 'legs': legs, 'alerts': [a['kind'] for a in j.get('alerts', [])],
    }
def plan_trip(engine, trip):
    found, order, errors = {}, [], []
    base = {'from': {'pos': pos_of(trip['from'])}, 'to': {'pos': pos_of(trip['to'])}, 'time': trip['time']}
    for name, opts in VARIANTS.items():
        req = dict(base, options=opts) if opts else dict(base)
        pages, res = [req, None] if name == 'default' else [req], None
        for i, p in enumerate(pages):
            if p is None:
                if not res or not res.get('later'):
                    break
                p = dict(req, page=res['later'])
            try:
                res = engine.ask('Plan', p, timeout=60)
            except KanteError as e:
                errors.append(f'{name}: {e}')
                break
            for j in res.get('journeys', []):
                jj = journey_of(j)
                sig = tuple((l['trip'], l['from']['quay'], l['to']['quay']) if l['t'] == 'ride' else (l['kind'], l['m']) for l in jj['legs']) + (jj['dep'],)
                if sig not in found:
                    found[sig] = dict(jj, found=[])
                    order.append(sig)
                found[sig]['found'].append(name if i == 0 else f'{name}+later')
    return dict(trip, journeys=[found[s] for s in order], errors=errors)
def cmd_sample(a):
    cache = Path(a.out).with_suffix('.addresses.json.gz')
    addr = rjson(cache) if cache.exists() else load_addresses(a.data)
    if not cache.exists():
        wjson(cache, addr)
    print({c: {k: len(v) for k, v in d.items()} for c, d in addr.items()}, file=sys.stderr)
    trips = sample_trips(addr, a.trips, a.days.split(','), random.Random(a.seed))
    engine, done = Engine(a.engine), 0
    with gzip.open(a.out, 'wt') as out, cf.ThreadPoolExecutor(a.workers) as ex:
        for rec in ex.map(lambda t: plan_trip(engine, t), trips):
            out.write(json.dumps(rec, separators=(',', ':')) + '\n')
            done += 1
            if done % 200 == 0:
                print(f'{done}/{len(trips)}', file=sys.stderr, flush=True)
def load_shelter(path):
    by, refuge = collections.defaultdict(collections.Counter), {}
    for r in csv.DictReader(open(path, encoding='utf-8')):
        by[r['sloid']][r['class']] += 1
        if r['refuge_s']:
            refuge[r['sloid']] = min(float(r['refuge_s']), refuge.get(r['sloid'], 1e9))
    order = ['open', 'roof', 'underground', 'indoor']
    return {s: max(c.items(), key=lambda kv: (kv[1], -order.index(kv[0])))[0] for s, c in by.items()}, refuge
def walk_exposure(leg, w):
    parts, m = leg['parts'], sum(leg['parts'].values())
    if m <= 0:
        return 0.0, {'open': 0.0, 'roof': 0.0, 'under': 0.0, 'indoor': 0.0}
    secs = {k: leg['s'] * v / m for k, v in parts.items()}
    return sum(w[k] * v for k, v in secs.items()), secs
def wait_exposure(quay, wait_s, in_vehicle_s, shelter, w, refuge_ok):
    cls, refuge = shelter
    out_s, part = max(0.0, wait_s - in_vehicle_s), CLASS_PART[cls.get(quay, 'open')]
    e = out_s * w[part]
    if refuge_ok and quay in refuge and out_s >= 2 * refuge[quay] + REFUGE_MARGIN_S:
        e = min(e, 2 * refuge[quay] * w['open'] + REFUGE_MARGIN_S * w[part])
    return e, out_s, part
def scheduled(j, shelter, w):
    walk_e = wait_e = walk_open = 0.0
    t = j['dep']
    for l in j['legs']:
        if l['t'] == 'walk':
            e, secs = walk_exposure(l, w)
            walk_e += e
            walk_open += secs['open']
            t = l['arr']
        else:
            if not l['seated']:
                dep, varr = l['from']['aimedDep'] or l['from']['dep'], l['from']['aimedArr']
                in_v = max(0, dep - max(t, varr)) if varr and varr < dep else 0
                wait_e += wait_exposure(l['from']['quay'], max(0, dep - t), in_v, shelter, w, False)[0]
            t = l['to']['aimedArr'] or l['to']['arr']
    return {'exp': walk_e + wait_e, 'walk': walk_e, 'wait': wait_e, 'walk_open_s': walk_open}
class Day:
    def __init__(self, path):
        self.calls, self.deps, self.by_minute = collections.defaultdict(dict), collections.defaultdict(list), collections.defaultdict(list)
        num = lambda x: int(x) if x else None
        with gzip.open(path, 'rt', newline='') as f:
            r = csv.reader(f)
            next(r)
            for fahrt, st, line, _p, sa, a, _ar, sd, d, _dr, canc, _ex in r:
                rec = (num(sa), num(a) or num(sa), num(sd), num(d) or num(sd), canc == '1')
                self.calls[fahrt][st] = rec
                if rec[2] is not None:
                    self.deps[(st, line)].append((rec[2], fahrt))
                    self.by_minute[(st, rec[2])].append((line, fahrt))
        for v in self.deps.values():
            v.sort()
    def find(self, st, line, sched_dep, to_st, sched_arr):
        cands = self.by_minute.get((st, sched_dep), [])
        def reaching(fs):
            fs = [f for f in fs if to_st in self.calls[f] and (self.calls[f][to_st][0] or 0) >= sched_dep]
            return [f for f in fs if self.calls[f][to_st][0] == sched_arr] or fs
        if same := reaching([f for ln, f in cands if ln == line]):
            return same[0]
        if len(loose := reaching([f for ln, f in cands if ln.endswith(line) or line.endswith(ln)])) == 1:
            return loose[0]
        return anyl[0] if len(anyl := reaching([f for _, f in cands])) == 1 else None
    def headway(self, st, line, to_st, sched_dep):
        v = self.deps.get((st, line), [])
        for sd, f in v[bisect.bisect_right(v, (sched_dep, '\uffff')):][:40]:
            if sd > sched_dep and to_st in self.calls[f] and (self.calls[f][to_st][0] or 0) > sd:
                return sd - sched_dep
        return None
    def next_reaching(self, st, line, to_st, t, after_sched):
        best = None
        for sd, f in self.deps.get((st, line), []):
            if sd < after_sched - 1800:
                continue
            a, b = self.calls[f].get(st), self.calls[f].get(to_st)
            if not a or not b or a[4] or b[4] or a[3] is None or b[1] is None:
                continue
            if a[3] >= t and b[1] > a[3] and (best is None or a[3] < best[0]):
                best = (a[3], b[1], f)
            if sd > t + MISSED_WAIT_MAX_S:
                break
        return best
class Replanner:
    def __init__(self, engine):
        self.engine, self.cache, self.asked = engine, {}, 0
    def __call__(self, station, to, t):
        if self.engine is None or not station:
            return None
        key = (station, tuple(to), t // 60)
        if key not in self.cache:
            self.asked += 1
            try:
                res = self.engine.ask('Plan', {'from': {'id': station}, 'to': {'pos': pos_of(to)}, 'time': t}, timeout=60)
                js = [journey_of(j) for j in res.get('journeys', [])]
            except Exception:
                js = []
            self.cache[key] = min(js, key=lambda j: (j['arr'], j['transfers'])) if js else None
        return self.cache[key]
def replay(j, day, shelter, w, live, to=None, replan=None, t_start=None, depth=0):
    legs, plan = j['legs'], []
    rides = [l for l in legs if l['t'] == 'ride']
    for l in rides:
        a, b, sd = station_uic(l['from']['quay']), station_uic(l['to']['quay']), l['from']['aimedDep']
        if not a or not b or sd is None or (f := day.find(a, norm_line(l['line']), sd, b, l['to']['aimedArr'])) is None:
            return None
        plan.append((a, b, f))
    t = j['dep'] if t_start is None else t_start
    if live and t_start is None and rides and legs[0]['t'] == 'walk':
        first = day.calls[plan[0][2]][plan[0][0]]
        if not first[4] and first[3] is not None:
            t = max(j['dep'], first[3] - legs[0]['s'] - LIVE_BUFFER_S)
    wait_e = walk_e = out_wait = 0.0
    missed, held, here, ri = 0, [], None, 0
    for l in legs:
        if l['t'] == 'walk':
            walk_e += walk_exposure(l, w)[0]
            t += l['s']
            here = l['arr']
            continue
        a, b, f = plan[ri]
        ri += 1
        ca, cb = day.calls[f][a], day.calls[f][b]
        if l['seated'] and not ca[4]:
            t = max(t, cb[1] or t)
            continue
        dep = ca[3]
        gone = ca[4] or dep is None or dep < t - CATCH_S or cb[4] or cb[1] is None
        if ri > 1 and here is not None:
            held.append((l['from']['aimedDep'] - here, gone, l['mode']))
        if gone:
            missed += 1
            again = replan(l['from']['station'], to, t) if replan and to and depth < 3 else None
            if again is not None and (rest := replay(again, day, shelter, w, live, to, replan, t_start=max(t, again['dep']), depth=depth + 1)) is not None:
                if rest.get('stranded'):
                    return rest
                return {
                    'stranded': False, 'arr': rest['arr'], 'exp': walk_e + wait_e + rest['exp'],
                    'walk': walk_e + rest['walk'], 'wait': wait_e + rest['wait'], 'missed': missed + rest['missed'],
                    'out_wait_s': out_wait + rest['out_wait_s'], 'replanned': 1 + rest.get('replanned', 0), 'held': held,
                }
            if not (nxt := day.next_reaching(a, norm_line(l['line']), b, t, l['from']['aimedDep'])):
                return {'stranded': True}
            dep, arr, varr = nxt[0], nxt[1], None
        else:
            arr, varr = cb[1], (ca[1] if ca[0] is not None else None)
        in_v = max(0, dep - max(t, varr)) if varr and varr < dep else 0
        e, o, _ = wait_exposure(l['from']['quay'], max(0, dep - t), in_v, shelter, w, live)
        wait_e += e
        out_wait += o
        t, here = arr, l['to']['aimedArr']
    return {
        'stranded': False, 'arr': t, 'exp': walk_e + wait_e, 'walk': walk_e, 'wait': wait_e,
        'missed': missed, 'out_wait_s': out_wait, 'replanned': 0, 'held': held,
    }
def bucket(slack):
    return max(i for i, b in enumerate(SLACK_BUCKETS) if slack >= b) if slack >= 0 else 0
def risk(j, shelter, w, pmiss, day=None):
    cls, rt, re_, here, first = shelter[0], 0.0, 0.0, None, True
    for l in j['legs']:
        if l['t'] == 'walk':
            here = l['arr']
            continue
        if not first and not l['seated'] and here is not None:
            p = pmiss[bucket(l['from']['aimedDep'] - here)]
            h = l.get('headway')
            if h is None and day is not None:
                h = day.headway(station_uic(l['from']['quay']), norm_line(l['line']), station_uic(l['to']['quay']), l['from']['aimedDep'])
            h = min(h or 900, 1800)
            rt += p * h
            re_ += p * h * w[CLASS_PART[cls.get(l['from']['quay'], 'open')]]
        first, here = False, l['to']['aimedArr']
    return rt, re_
def pick_policy(trip, base, sched, wt, cap, extra=None):
    best = best_c = None
    for j in trip['journeys']:
        if j['arr'] > base['arr'] + cap:
            continue
        rt, re_ = extra(j) if extra else (0.0, 0.0)
        c = j['arr'] + rt + wt * (sched[id(j)]['exp'] + re_) + max(0, base['dep'] - j['dep'])
        if best_c is None or c < best_c - 1e-6:
            best, best_c = j, c
    return best
def summary_stats(rows, f):
    xs = sorted(x for r in rows if (x := f(r)) is not None)
    q = lambda p: xs[min(len(xs) - 1, int(p * (len(xs) - 1) + 0.5))] if xs else float('nan')
    return {'n': len(xs), 'mean': round(statistics.fmean(xs), 2) if xs else None, 'p50': round(q(0.5), 2), 'p90': round(q(0.9), 2)}
def cmd_analyse(a):
    replan, w, shelter = Replanner(Engine(a.engine) if a.engine else None), WEIGHTS[a.weights], load_shelter(a.shelter)
    trips = [t for l in gzip.open(a.candidates, 'rt') if (t := json.loads(l))['journeys']]
    os.makedirs(a.out, exist_ok=True)
    print(f'{len(trips)} trips with journeys', file=sys.stderr)
    settings, per_trip = [(wt, cap) for wt in (1, 2, 4) for cap in (300, 600, 900)], []
    for t in trips:
        if not (js := [j for j in t['journeys'] if 'default' in j['found']]):
            continue
        base = min(js, key=lambda j: (j['arr'], j['transfers'], -j['dep']))
        sched = {id(j): scheduled(j, shelter, w) for j in t['journeys']}
        per_trip.append({
            **{k: t[k] for k in ('id', 'kind', 'city', 'day', 'km')}, 'base': base, 'sched': sched, 'trip': t, 'b': sched[id(base)],
            'picks': {s: pick_policy(t, base, sched, *s) for s in settings},
            'floor': min(sched[id(j)]['exp'] for j in t['journeys'] if j['arr'] <= base['arr'] + 900),
        })
    share = lambda num, den: round(num / max(1, den), 3)
    KINDS, S = ('urban', 'agglo', 'intercity'), summary_stats
    report = {
        'weights': a.weights, 'trips': len(per_trip), 'by_kind': collections.Counter(r['kind'] for r in per_trip),
        'fastest': {
            'outside_min': S(per_trip, lambda r: r['b']['exp'] / 60), 'walk_min': S(per_trip, lambda r: r['b']['walk'] / 60),
            'wait_min': S(per_trip, lambda r: r['b']['wait'] / 60), 'duration_min': S(per_trip, lambda r: (r['base']['arr'] - r['base']['dep']) / 60),
            'share_wait': share(sum(r['b']['wait'] for r in per_trip), sum(r['b']['exp'] for r in per_trip)),
        },
        'floor_within_15': S(per_trip, lambda r: (r['b']['exp'] - r['floor']) / 60), 'timetable': [],
    }
    for wt, cap in settings:
        changed = [r for r in per_trip if r['picks'][(wt, cap)] is not r['base']]
        saved = lambda r, s=(wt, cap): (r['b']['exp'] - r['sched'][id(r['picks'][s])]['exp']) / 60
        later = lambda r, s=(wt, cap): (r['picks'][s]['arr'] - r['base']['arr']) / 60
        report['timetable'].append({
            'w': wt, 'cap_min': cap // 60, 'changed': share(len(changed), len(per_trip)),
            'saved_all': S(per_trip, saved), 'later_all': S(per_trip, later), 'saved_changed': S(changed, saved), 'later_changed': S(changed, later),
            'saved_ge2': share(sum(1 for r in per_trip if saved(r) >= 2), len(per_trip)),
            'saved_ge5': share(sum(1 for r in per_trip if saved(r) >= 5), len(per_trip)),
            'rel_saved': share(sum(saved(r) for r in per_trip) * 60, sum(r['b']['exp'] for r in per_trip)),
            'by_kind': {k: {'changed': share(sum(1 for r in changed if r['kind'] == k), sum(1 for r in per_trip if r['kind'] == k)),
                            'saved': S([r for r in per_trip if r['kind'] == k], saved),
                            'later': S([r for r in per_trip if r['kind'] == k], later)} for k in KINDS},
        })
    MAIN, all_days = (2, 600), sorted({r['day'] for r in per_trip})
    paths = {d: Path(a.istdaten) / f'{d}.csv.gz' for d in all_days}
    for d in all_days:
        if not paths[d].exists():
            print(f'no measured times for {d}', file=sys.stderr)
    days, tally = [d for d in all_days if paths[d].exists()], collections.defaultdict(lambda: [0, 0])
    for d in days:
        day = Day(paths[d])
        for r in (r for r in per_trip if r['day'] == d):
            for slack, gone, _ in (replay(r['base'], day, shelter, w, False, r['trip']['to'], replan) or {}).get('held', []):
                tally[bucket(slack)][0] += 1
                tally[bucket(slack)][1] += int(gone)
        print(f'{d}: fitted ({replan.asked} replans asked)', file=sys.stderr)
    pmiss = [tally[i][1] / tally[i][0] if tally[i][0] else 0.0 for i in range(len(SLACK_BUCKETS))]
    report['missed_by_slack'] = [{'from_s': b, 'changes': tally[i][0], 'missed': round(pmiss[i], 3)} for i, b in enumerate(SLACK_BUCKETS)]
    POLICIES, replays = ('fastest', 'less', 'robust'), []
    KEYS = [p + l for p in POLICIES for l in ('', '+live')]
    for d in days:
        day = Day(paths[d])
        for r in (r for r in per_trip if r['day'] == d):
            r['robust'] = pick_policy(r['trip'], r['base'], r['sched'], *MAIN, extra=lambda j: risk(j, shelter, w, pmiss, day))
            out = {'id': r['id'], 'kind': r['kind'], 'base_sched': r['b']['exp'], 'base_arr': r['base']['arr']}
            for pol, j in (('fastest', r['base']), ('less', r['picks'][MAIN]), ('robust', r['robust'])):
                for live in (False, True):
                    out[f"{pol}{'+live' if live else ''}"] = replay(j, day, shelter, w, live, r['trip']['to'], replan)
            replays.append(out)
        print(f'{d}: {len(replays)} trips replayed ({replan.asked} replans asked)', file=sys.stderr)
    rob = [r for r in per_trip if 'robust' in r]
    report['timetable_robust'] = {
        'changed': share(sum(1 for r in rob if r['robust'] is not r['base']), len(rob)),
        'saved': S(rob, lambda r: (r['b']['exp'] - r['sched'][id(r['robust'])]['exp']) / 60),
        'later': S(rob, lambda r: (r['robust']['arr'] - r['base']['arr']) / 60),
        'transfers': S(rob, lambda r: r['robust']['transfers'] - r['base']['transfers']),
    }
    ok = [r for r in replays if all(r[k] and not r[k]['stranded'] for k in KEYS)]
    rep = {
        'trips': len(replays), 'matched': len(ok),
        'stranded': {k: sum(1 for r in replays if r[k] and r[k]['stranded']) for k in POLICIES},
        'planned_vs_real_fastest_outside_min': S(ok, lambda r: (r['fastest']['exp'] - r['base_sched']) / 60),
    }
    for k in KEYS:
        rep[k] = {
            'outside_min': S(ok, lambda r, k=k: r[k]['exp'] / 60), 'walk_min': S(ok, lambda r, k=k: r[k]['walk'] / 60),
            'wait_min': S(ok, lambda r, k=k: r[k]['wait'] / 60), 'late_vs_fastest_plan_min': S(ok, lambda r, k=k: (r[k]['arr'] - r['base_arr']) / 60),
            'missed_share': share(sum(1 for r in ok if r[k]['missed']), len(ok)),
            'replanned_share': share(sum(1 for r in ok if r[k].get('replanned')), len(ok)),
        }
    for k in KEYS[1:]:
        rep[f'saved_{k}'] = S(ok, lambda r, k=k: (r['fastest']['exp'] - r[k]['exp']) / 60)
        rep[f'saved_{k}_ge5'] = share(sum(1 for r in ok if r['fastest']['exp'] - r[k]['exp'] >= 300), len(ok))
        rep[f'worse_{k}_ge2'] = share(sum(1 for r in ok if r[k]['exp'] - r['fastest']['exp'] >= 120), len(ok))
        rep[f'later_{k}'] = S(ok, lambda r, k=k: (r[k]['arr'] - r['fastest']['arr']) / 60)
    rep['by_kind'] = {
        kind: {k: {'outside': S([r for r in ok if r['kind'] == kind], lambda r, k=k: r[k]['exp'] / 60)['mean'],
                   'later': S([r for r in ok if r['kind'] == kind], lambda r, k=k: (r[k]['arr'] - r['fastest']['arr']) / 60)['mean']}
               for k in KEYS} for kind in KINDS
    }
    report['replay'] = rep
    wjson(Path(a.out) / f'report-{a.weights}.json', report, indent=1, default=str)
    with open(Path(a.out) / f'trips-{a.weights}.csv', 'w', newline='') as f:
        wr, rp = csv.writer(f), {r['id']: r for r in ok}
        wr.writerow(['id', 'kind', 'city', 'km', 'base_min', 'base_outside', 'base_walk', 'base_wait', 'less_outside', 'less_later',
                     'floor15', 'real_fastest', 'real_fastest_live', 'real_less', 'real_less_live', 'real_less_live_later',
                     'real_robust_live', 'real_robust_live_later'])
        for r in per_trip:
            p, x = r['picks'][MAIN], rp.get(r['id'])
            g = lambda k: round(x[k]['exp'] / 60, 2) if x else ''
            dt_ = lambda k: round((x[k]['arr'] - x['fastest']['arr']) / 60, 1) if x else ''
            wr.writerow([
                r['id'], r['kind'], r['city'], r['km'], round((r['base']['arr'] - r['base']['dep']) / 60, 1),
                round(r['b']['exp'] / 60, 2), round(r['b']['walk'] / 60, 2), round(r['b']['wait'] / 60, 2),
                round(r['sched'][id(p)]['exp'] / 60, 2), round((p['arr'] - r['base']['arr']) / 60, 1), round(r['floor'] / 60, 2),
                g('fastest'), g('fastest+live'), g('less'), g('less+live'), dt_('less+live'), g('robust+live'), dt_('robust+live'),
            ])
    print(json.dumps(report, indent=1, default=str))

# ---------------------------------------------------------------- refwalks
REF_CITIES = {
    'bern': ((46.935, 7.420, 46.962, 7.462), (46.9490, 7.4391)),
    'zurich': ((47.362, 8.520, 47.392, 8.556), (47.3779, 8.5403)),
    'basel': ((47.540, 7.575, 47.567, 7.607), (47.5476, 7.5897)),
    'geneva': ((46.193, 6.130, 46.215, 6.160), (46.2102, 6.1424)),
    'lausanne': ((46.510, 6.617, 46.528, 6.646), (46.5167, 6.6291)),
    'luzern': ((47.040, 8.293, 47.058, 8.322), (47.0502, 8.3102)),
    'winterthur': ((47.492, 8.715, 47.508, 8.740), (47.5003, 8.7237)),
    'stgallen': ((47.418, 9.357, 47.432, 9.385), (47.4232, 9.3700)),
    'lugano': ((45.995, 8.942, 46.012, 8.962), (46.0054, 8.9469)),
    'biel': ((47.128, 7.233, 47.146, 7.258), (47.1325, 7.2430)),
}
QUOTA = {'road': 45, 'cross': 30, 'door': 25, 'zigzag': 20, 'control': 30}
TILE = 'https://wmts.geo.admin.ch/1.0.0/ch.swisstopo.swissimage/default/current/3857/{z}/{x}/{y}.jpeg'
MIN_M = 15.0
def post_walk(base, w, at=None, hills=None, timeout=60):
    opts = {**REF_PROFILES[w['profile']], **({'hills': hills} if hills else {})}
    body = {'from': {'pos': pos_of(w['from'])}, 'to': {'pos': pos_of(w['to'])}, 'options': opts}
    if at is not None:
        body['time'] = at
    try:
        return flat_walk(Engine(base).ask('PlanWalk', body, timeout))
    except Exception as ex:
        return {'error': str(ex)}
def run_metrics(bin_, data, items):
    return {m.pop('key'): m for m in run_jsonl(bin_, 'metrics', data, rows=[{'key': k, 'geometry': g} for k, g in items if g])}
def dump_refwalks(doc):
    head = json.dumps({k: v for k, v in doc.items() if k != 'walks'}, ensure_ascii=False, separators=(',', ':'))[:-1]
    return head + ',"walks":[\n' + ',\n'.join(json.dumps(w, ensure_ascii=False, separators=(',', ':')) for w in doc['walks']) + '\n]}\n'
def cmd_mine(args):
    rnd, adr = random.Random(args.seed), {c: [] for c in REF_CITIES}
    for lat, lon, row, ix in iter_register(args.data):
        if not row[ix['ADR_NUMBER']]:
            continue
        for c, ((s, w, no, ea), _) in REF_CITIES.items():
            if s <= lat <= no and w <= lon <= ea:
                adr[c].append((lat, lon, f"{row[ix['STN_LABEL']]} {row[ix['ADR_NUMBER']]}"))
    walks = []
    for c, (_, station) in REF_CITIES.items():
        pool, got = adr[c], 0
        print(f'{c}: {len(pool)} addresses', file=sys.stderr)
        while got < args.per_city and pool:
            to = rnd.choice(pool)
            fr = (station[0], station[1], 'station') if rnd.random() < 0.33 else rnd.choice(pool)
            if 200 <= (d := dist_m(fr, to)) <= 1500:
                walks.append({
                    'city': c, 'profile': 'stepfree' if rnd.random() < 0.3 else 'normal',
                    'from': [fr[0], fr[1]], 'from_name': fr[2], 'to': [to[0], to[1]], 'to_name': to[2], 'beeline_m': round(d),
                })
                got += 1
    keep = ['distanceM', 'durationS', 'approximate', 'approxStart', 'approxEnd', 'door', 'startDoor', 'stepFree', 'geometry']
    slim = lambda r: r if 'error' in r else {k: r.get(k) for k in keep}
    for i, (a, b) in enumerate(ex_map(lambda w: (slim(post_walk(args.a, w)), slim(post_walk(args.b, w))), walks)):
        walks[i]['a'], walks[i]['b'] = a, b
    m = run_metrics(args.bin, args.data, [(f'{i}/{s}', (w.get(s) or {}).get('geometry')) for i, w in enumerate(walks) for s in 'ab'])
    for i, w in enumerate(walks):
        for s in 'ab':
            if f'{i}/{s}' in m:
                w[s]['metrics'] = m[f'{i}/{s}']
    wjson(f'{args.out}/candidates.json', walks)
    print(f'{len(walks)} candidates', file=sys.stderr)
def cmd_select(args):
    def category(w):
        a = w['a'].get('metrics') or {}
        if a.get('sep_m', 0) >= 30:
            return 'road'
        if a.get('crossings', 0) >= 1:
            return 'cross'
        da, db = w['a'].get('door') or {}, w['b'].get('door') or {}
        if (da.get('lat'), da.get('lon')) != (db.get('lat'), db.get('lon')):
            return 'door'
        return 'zigzag' if a.get('len_m', 0) > 100 and a.get('turns', 0) * 1000 / a['len_m'] >= 12 else 'control'
    rnd = random.Random(args.seed)
    W = [w for w in rjson(args.candidates) if 'error' not in w['a'] and 'error' not in w['b'] and w['a'].get('geometry') and w['b'].get('geometry')]
    by = collections.defaultdict(list)
    for i, w in enumerate(W):
        by[category(w)].append(i)
    chosen = []
    for cat, n in QUOTA.items():
        pool = by[cat]
        rnd.shuffle(pool)
        per_city = collections.defaultdict(list)
        for i in pool:
            per_city[W[i]['city']].append(i)
        picked = []
        while len(picked) < n and any(per_city.values()):
            for c in sorted(per_city):
                if per_city[c] and len(picked) < n:
                    picked.append(per_city[c].pop())
        chosen += [(cat, i) for i in picked]
    out = [{
        'id': f'{W[i]["city"]}-{k + 1:03d}', 'category': cat, 'check': None,
        **{f: W[i][f] for f in ('city', 'profile', 'from', 'from_name', 'to', 'to_name')},
    } for k, (cat, i) in enumerate(chosen)]
    Path(args.out).write_text(dump_refwalks({
        'data': 'OpenStreetMap Switzerland 2026-11-21 (switzerland-latest.osm.pbf), register 2026-11-24', 'walks': out,
    }), encoding='utf-8')
    print(*(collections.Counter(w[k] for w in out) for k in ('category', 'city', 'profile')))
def _world(lon, lat, z):
    n, s = 256 * 2 ** z, math.sin(math.radians(lat))
    return (lon + 180) / 360 * n, (0.5 - math.log((1 + s) / (1 - s)) / (4 * math.pi)) * n
def _apart(g, h, tol=3.0):
    def segd(p, u, v):
        k = math.cos(math.radians(p[1])) * 111195
        px_, py_, dx, dy = (p[0] - u[0]) * k, (p[1] - u[1]) * 111195, (v[0] - u[0]) * k, (v[1] - u[1]) * 111195
        L = dx * dx + dy * dy
        t = 0 if L == 0 else max(0, min(1, (px_ * dx + py_ * dy) / L))
        return math.hypot(px_ - t * dx, py_ - t * dy)
    out = []
    for u, v in zip(g, g[1:]):
        n = max(1, int(math.hypot((v[0] - u[0]) * 76000, (v[1] - u[1]) * 111195) / 5))
        for i in range(n + 1):
            p = [u[0] + (v[0] - u[0]) * i / n, u[1] + (v[1] - u[1]) * i / n]
            if all(segd(p, a, b) > tol for a, b in zip(h, h[1:])):
                out.append(p)
    return out
def _clusters(pts, size_m=200.0, keep=3):
    runs, cur = [], []
    for p in pts:
        if cur:
            la, lo = [q[1] for q in cur] + [p[1]], [q[0] for q in cur] + [p[0]]
            if (max(la) - min(la)) * 111195 > size_m or (max(lo) - min(lo)) * 76000 > size_m:
                runs.append(cur)
                cur = []
        cur.append(p)
    if cur:
        runs.append(cur)
    return sorted([r for r in runs if len(r) >= 2], key=len, reverse=True)[:keep]
def cmd_render(args):
    from PIL import Image, ImageDraw, ImageFont
    def tile(cache, z, x, y):
        p = os.path.join(cache, f'{z}_{x}_{y}.jpeg')
        if not os.path.exists(p):
            try:
                req = urllib.request.Request(TILE.format(z=z, x=x, y=y), headers={'User-Agent': 'kante-refwalks/0.1'})
                with urllib.request.urlopen(req, timeout=30) as r:
                    Path(p).write_bytes(r.read())
            except Exception:
                return Image.new('RGB', (256, 256), (60, 60, 60))
        return Image.open(p).convert('RGB')
    def render_one(w, a, b, geo, cache, path, focus=None):
        lines = [x['geometry'] for x in (a, b) if x.get('geometry')]
        pts = focus or ([p for g in lines for p in g] + [[w['from'][1], w['from'][0]], [w['to'][1], w['to'][0]]])
        lo0, lo1, la0, la1 = min(p[0] for p in pts), max(p[0] for p in pts), min(p[1] for p in pts), max(p[1] for p in pts)
        m = 40 / 111195
        la0, la1, lo0, lo1 = la0 - m, la1 + m, lo0 - m / math.cos(math.radians(la0)), lo1 + m / math.cos(math.radians(la0))
        z, cap = 20, 1000 if focus else 1400
        while z > 14:
            x0, y0 = _world(lo0, la1, z)
            x1, y1 = _world(lo1, la0, z)
            if x1 - x0 <= cap and y1 - y0 <= cap:
                break
            z -= 1
        x0, y0 = _world(lo0, la1, z)
        x1, y1 = _world(lo1, la0, z)
        tx0, ty0, tx1, ty1 = int(x0 // 256), int(y0 // 256), int(x1 // 256), int(y1 // 256)
        img = Image.new('RGB', ((tx1 - tx0 + 1) * 256, (ty1 - ty0 + 1) * 256))
        for tx in range(tx0, tx1 + 1):
            for ty in range(ty0, ty1 + 1):
                img.paste(tile(cache, z, tx, ty), ((tx - tx0) * 256, (ty - ty0) * 256))
        crop = img.crop((int(x0) - tx0 * 256, int(y0) - ty0 * 256, int(x1) - tx0 * 256, int(y1) - ty0 * 256))
        img = Image.blend(crop, Image.new('RGB', (int(x1) - int(x0), int(y1) - int(y0)), (0, 0, 0)), 0.25)
        d, font = ImageDraw.Draw(img, 'RGBA'), ImageFont.load_default()
        px = lambda p: (_world(p[0], p[1], z)[0] - x0, _world(p[0], p[1], z)[1] - y0)
        for o in geo['buildings']:
            if len(o) >= 3:
                d.polygon([px(p) for p in o], outline=(170, 170, 170, 200))
        for kind, road, apart_, _side, _name, g in geo['edges']:
            col, wd = (
                ((255, 0, 255, 230) if apart_ else (255, 255, 255, 200), 3 if road >= 3 else 2) if kind in ('Road', 'RoadBusy')
                else ((255, 140, 0, 230), 2) if kind == 'Crossing'
                else ((255, 230, 0, 200), 1) if kind in ('Footway', 'Sidewalk', 'Path', 'Pedestrian', 'Steps')
                else ((160, 220, 160, 180), 1)
            )
            d.line([px(p) for p in g], fill=col, width=wd)
        for lon, lat, sig in geo['crossings']:
            x, y = px([lon, lat])
            d.ellipse((x - 4, y - 4, x + 4, y + 4), fill=(0, 255, 255, 230) if sig else (0, 230, 0, 230))
        for lon, lat, _kind, _faces in geo['doors']:
            x, y = px([lon, lat])
            d.rectangle((x - 2, y - 2, x + 2, y + 2), fill=(255, 255, 255, 230))
        for g, col, wd in [(a.get('geometry'), (255, 40, 40, 170), 7), (b.get('geometry'), (40, 120, 255, 190), 4)]:
            if g:
                d.line([px(p) for p in g], fill=col, width=wd, joint='curve')
        for r, col in [(a, (255, 40, 40, 255)), (b, (40, 120, 255, 255))]:
            if r.get('door'):
                x, y = px([r['door']['lon'], r['door']['lat']])
                d.ellipse((x - 9, y - 9, x + 9, y + 9), outline=col, width=3)
        for p, t in [(w['from'], 'S'), (w['to'], 'E')]:
            x, y = px([p[1], p[0]])
            d.ellipse((x - 8, y - 8, x + 8, y + 8), fill=(0, 0, 0, 220), outline=(255, 255, 255, 255), width=2)
            d.text((x - 3, y - 6), t, fill=(255, 255, 255, 255), font=font)
        head = (
            ('DETAIL ' if focus else '')
            + f"{w['id']} {w['profile']}  A(red): {a.get('distanceM')} m {a.get('durationS')} s   "
            + f"B(blue): {b.get('distanceM')} m {b.get('durationS')} s   {w['from_name']} -> {w['to_name']}"
        )
        d.rectangle((0, 0, img.size[0], 14), fill=(0, 0, 0, 200))
        d.text((3, 1), head, fill=(255, 255, 255, 255), font=font)
        k = 256 * 2 ** z / (40075016.7 * math.cos(math.radians((la0 + la1) / 2)))
        d.line((10, img.size[1] - 12, 10 + 50 * k, img.size[1] - 12), fill=(255, 255, 255, 255), width=3)
        d.text((14 + 50 * k, img.size[1] - 18), '50 m', fill=(255, 255, 255, 255), font=font)
        img.save(path)
    S = rjson(args.set)['walks']
    if args.only:
        keep = set(args.only.split(','))
        S = [w for w in S if w['id'] in keep]
    os.makedirs(os.path.join(args.out, 'tiles'), exist_ok=True)
    ans = ex_map(lambda w: (post_walk(args.a, w), post_walk(args.b, w)), S)
    m, boxes = 60 / 111195, []
    for w, (a, b) in zip(S, ans):
        pts = [p for r in (a, b) for p in (r.get('geometry') or [])] + [[w['from'][1], w['from'][0]], [w['to'][1], w['to'][0]]]
        lo0, lo1, la0, la1 = min(p[0] for p in pts), max(p[0] for p in pts), min(p[1] for p in pts), max(p[1] for p in pts)
        boxes.append(f"{w['id']} {la0 - m} {lo0 - 1.5 * m} {la1 + m} {lo1 + 1.5 * m}")
    geos = {g['key']: g for g in run_jsonl(args.bin, 'geo', args.data, rows=boxes)}
    record = {}
    for w, (a, b) in zip(S, ans):
        tiles = os.path.join(args.out, 'tiles')
        render_one(w, a, b, geos[w['id']], tiles, os.path.join(args.out, w['id'] + '.png'))
        ga, gb = a.get('geometry') or [], b.get('geometry') or []
        parts = (_clusters(_apart(ga, gb)) + _clusters(_apart(gb, ga))) if ga and gb else []
        shown = []
        for run in sorted(parts, key=len, reverse=True):
            c = (sum(p[0] for p in run) / len(run), sum(p[1] for p in run) / len(run))
            if not any(abs(c[0] - s[0]) * 76000 < 120 and abs(c[1] - s[1]) * 111195 < 120 for s in shown):
                shown.append(c)
        focus_sets = [[p for run in parts for p in run if abs(p[0] - c[0]) * 76000 < 150 and abs(p[1] - c[1]) * 111195 < 150] for c in shown[:3]]
        if (w['category'] == 'door' or not focus_sets) and (end := ga[-8:] + gb[-8:]) and (w['category'] == 'door' or ga != gb):
            focus_sets.append(end)
        for k, focus in enumerate(focus_sets):
            render_one(w, a, b, geos[w['id']], tiles, os.path.join(args.out, f"{w['id']}-detail{k + 1}.png"), focus)
        record[w['id']] = {'a': a, 'b': b}
        print(w['id'], file=sys.stderr)
    wjson(os.path.join(args.out, 'walks.json'), record)
def cmd_verdict(args):
    doc = rjson(args.set)
    V = {
        v['id']: v
        for f in sorted(glob.glob(args.verdicts + '/verdicts-*.jsonl'))
        for line in open(f, encoding='utf-8') if line.strip() and (v := json.loads(line))
    }
    ans = rjson(args.walks)
    M = run_metrics(args.bin, args.data, [(f'{wid}/{s}', (r[s] or {}).get('geometry')) for wid, r in ans.items() for s in 'ab'])
    today, n_golden = dt.date.today().isoformat(), 0
    for w in doc['walks']:
        if not (v := V.get(w['id'])):
            continue
        chk = {
            **{k: v.get(k) for k in ('verdict', 'confidence', 'issue', 'reason')},
            'checked': today, 'golden': False,
            'how': 'by eye on SWISSIMAGE with the OpenStreetMap overlay (render.py), A = main, B = this change',
        }
        if (good := {'A': 'a', 'B': 'b'}.get(v['verdict'])) and v.get('confidence') in ('high', 'medium'):
            bad = 'b' if good == 'a' else 'a'
            mg = {x[0]: x[1] for x in (M.get(f"{w['id']}/{good}") or {}).get('ways', []) if x[0] != 0}
            mb = {x[0]: x[1] for x in (M.get(f"{w['id']}/{bad}") or {}).get('ways', []) if x[0] != 0}
            chk['must_use'] = [[k, round(m)] for k, m in mg.items() if m >= MIN_M and mb.get(k, 0) < 0.3 * m]
            chk['must_avoid'] = [[k, round(m)] for k, m in mb.items() if m >= MIN_M and mg.get(k, 0) < 0.3 * m]
            door, other = (ans[w['id']][good] or {}).get('door'), (ans[w['id']][bad] or {}).get('door')
            if door and (not other or (door['lat'], door['lon']) != (other['lat'], other['lon'])):
                chk['door'] = [door['lat'], door['lon']]
            chk['right_m'] = (ans[w['id']][good] or {}).get('distanceM')
            chk['golden'] = bool(chk['must_use'] or chk['must_avoid'] or chk.get('door'))
            n_golden += chk['golden']
        w['check'] = chk
    Path(args.set).write_text(dump_refwalks(doc), encoding='utf-8')
    print(f'{len(V)} verdicts, {n_golden} golden walks')
def cmd_score(args):
    at = zurich_ts(args.time) if args.time else None
    W = rjson(args.set)['walks']
    R = ex_map(lambda w: post_walk(args.engine, w, at=at, hills=args.hills), W)
    M = run_metrics(args.bin, args.data, [(w['id'], r.get('geometry')) for w, r in zip(W, R)])
    tot, groups, fails, per = collections.Counter(), collections.defaultdict(lambda: [0, 0]), [], []
    for w, r in zip(W, R):
        m, c = M.get(w['id'], {}), w.get('check') or {}
        keys = [('all',), ('category', w['category']), ('city', w['city']), ('profile', w['profile']), ('issue', c.get('issue'))]
        if 'error' in r or not m:
            tot['errors'] += 1
            if c.get('golden'):
                for key in keys:
                    groups[key][1] += 1
                fails.append({'id': w['id'], 'category': w['category'], 'issue': c.get('issue'),
                              'why': ['no answer or no line: ' + str(r.get('error', ''))], 'check': c.get('reason')})
            continue
        for k in ('sep_m', 'busy_m', 'car_m', 'crossings', 'blocked', 'turns', 'len_m'):
            tot[k] += m.get(k, 0)
        tot.update(walks=1, walks_sep=int(m.get('sep_m', 0) > 0), walks_cross=int(m.get('crossings', 0) > 0),
                   closed_m=r.get('closedM', 0), distance_m=r.get('distanceM', 0), duration_s=r.get('durationS', 0))
        rec = {'id': w['id'], 'distanceM': r.get('distanceM'), 'durationS': r.get('durationS'), 'sep_m': m.get('sep_m'), 'crossings': m.get('crossings')}
        if c.get('golden'):
            ways = dict(m.get('ways', []))
            need = sum(v for _, v in c.get('must_use', []))
            got = sum(min(ways.get(k, 0), v) for k, v in c.get('must_use', []))
            bad = sum(ways.get(k, 0) for k, _ in c.get('must_avoid', []))
            why = [f'uses {got:.0f} of {need:.0f} m of the right ways'] if need and got < 0.7 * need else []
            if bad > 15:
                why.append(f'{bad:.0f} m on ways the wrong walk took')
            if c.get('door') and (not r.get('door') or dist_m(r['door'], c['door']) > 5):
                why.append('another door')
            ok = not why
            rec['golden'] = ok
            for key in keys:
                groups[key][0] += ok
                groups[key][1] += 1
            if not ok:
                fails.append({'id': w['id'], 'category': w['category'], 'issue': c.get('issue'), 'why': why, 'check': c.get('reason')})
        per.append(rec)
    res = {
        'engine': args.engine, 'time': args.time, 'totals': dict(tot), 'failures': fails, 'walks': per,
        'golden': {' '.join(map(str, k)): f'{v[0]}/{v[1]}' for k, v in sorted(groups.items(), key=lambda x: (len(x[0]), x[0]))},
    }
    g = groups[('all',)]
    print(f'golden walks passed: {g[0]} of {g[1]}')
    for k, v in sorted(groups.items(), key=lambda x: (len(x[0]), x[0])):
        if len(k) > 1:
            print(f'  {k[0]:8} {str(k[1]):12} {v[0]}/{v[1]}')
    print(
        f"all {tot['walks']} walks: {tot['sep_m']:.0f} m on carriageways with sidewalks drawn apart ({tot['walks_sep']} walks), "
        f"{tot['busy_m']:.0f} m on busy carriageways, {tot['car_m']:.0f} m car-only, "
        f"{tot['crossings']} busy roads walked over without a crossing ({tot['walks_cross']} walks), {tot['blocked']} crossing=no, "
        f"{tot['closed_m']} m closed; {tot['distance_m']} m, {tot['duration_s']} s, {tot['turns']} turns; {tot['errors']} errors"
    )
    if args.out:
        wjson(args.out, res, indent=1, ensure_ascii=False)

def main():
    ap = argparse.ArgumentParser(description=__doc__)
    sub = ap.add_subparsers(dest='cmd', required=True)
    def spec(parent, defs):
        for name, reqs, opts in defs:
            p = parent.add_parser(name)
            for k in reqs:
                pos = k in ('cache', 'days') and not k.startswith('-')
                p.add_argument(k if pos or k.startswith('-') else '--' + k,
                               **({} if pos else {'required': True}), **({'nargs': '+'} if pos and k == 'days' else {}))
            for flag, kw in opts:
                p.add_argument(flag, **kw)
    spec(sub, [
        ('diff', ('a', 'b', 'samples', 'data-a', 'data-b', 'bin', 'out'),
         [('--threads', {'type': int, 'default': 32}), ('--only', {'default': 'reach,walks,plans,cost'}), ('--main-probe', {})]),
        ('audit', ('engine', 'data', 'bin'),
         [('--seed', {'type': int, 'required': True}), ('--points', {'type': int, 'default': 5000}),
          ('--trips', {'type': int, 'default': 1000}), ('--out', {}), ('--threads', {'type': int, 'default': 32}),
          ('--timeout', {'type': float, 'default': 120})]),
        ('same', ('a', 'requests', 'out'),
         [('--b', {}), ('--threads', {'type': int, 'default': 1}), ('--repeat', {'type': int, 'default': 1}), ('--only', {}),
          ('--only-latency', {'action': 'store_true'}), ('--ignore-build', {'action': 'store_true'}), ('--no-ignore', {'action': 'store_true'})]),
        ('requests', ('samples', 'engine', 'out'), [('--seed', {'type': int, 'default': 1})]),
        ('regressions', ('a', 'b'), []),
    ])
    spec(sub.add_parser('fastest').add_subparsers(dest='fcmd', required=True), [
        ('sample', ('gtfs', 'engine', 'out'), [
            ('--trips', {'type': int, 'default': 200}), ('--seed', {'type': int, 'default': 1}),
            ('--days', {'default': '2026-11-25,2026-11-25,2026-11-26,2026-11-28,2026-11-29'}),
            ('--points', {'action': 'store_true'}), ('--set', {'action': 'append'}),
        ]),
        ('rerun', ('engine', 'out'), [('--in', {'dest': 'inp', 'required': True}), ('--set', {'action': 'append'})]),
        ('report', (), [('--in', {'dest': 'inp', 'required': True}), ('--min', {'type': int, 'default': 5}), ('--legs', {'action': 'store_true'})]),
        ('later', ('engine',), [('--in', {'dest': 'inp', 'required': True}), ('--set', {'action': 'append'})]),
    ])
    spec(sub.add_parser('outside').add_subparsers(dest='ocmd', required=True), [
        ('istdaten', ('cache', 'days'), []),
        ('sample', ('--data', '--days', '--out'), [('--engine', {'default': 'http://127.0.0.1:18093'}),
         ('--trips', {'type': int, 'default': 3000}), ('--seed', {'type': int, 'default': 1}), ('--workers', {'type': int, 'default': 8})]),
        ('analyse', ('candidates', 'shelter', 'istdaten', 'out'), [('--weights', {'default': 'cold', 'choices': list(WEIGHTS)}), ('--engine', {})]),
    ])
    spec(sub.add_parser('refwalks').add_subparsers(dest='rcmd', required=True), [
        ('mine', ('a', 'b', 'data', 'bin', 'out'), [('--per-city', {'type': int, 'default': 90}), ('--seed', {'type': int, 'default': 11})]),
        ('select', ('candidates', 'out'), [('--seed', {'type': int, 'default': 5})]),
        ('render', ('set', 'a', 'b', 'data', 'bin', 'out'), [('--only', {'default': ''})]),
        ('verdict', ('set', 'verdicts', 'walks', 'data', 'bin'), []),
        ('score', ('set', 'engine', 'data', 'bin'), [('--out', {}), ('--time', {}), ('--hills', {})]),
    ])
    argv = sys.argv[1:]
    if argv and argv[0].startswith('--') and '--samples' in argv:
        argv = ['diff'] + argv
    args = ap.parse_args(argv)
    dispatch = {
        'outside': lambda a: {'istdaten': cmd_istdaten, 'sample': cmd_sample, 'analyse': cmd_analyse}[a.ocmd](a),
        'refwalks': lambda a: {'mine': cmd_mine, 'select': cmd_select, 'render': cmd_render, 'verdict': cmd_verdict, 'score': cmd_score}[a.rcmd](a),
        'diff': cmd_diff, 'audit': cmd_audit, 'same': cmd_same, 'requests': cmd_requests, 'fastest': cmd_fastest, 'regressions': cmd_regressions,
    }
    dispatch[args.cmd](args)

if __name__ == '__main__':
    main()
