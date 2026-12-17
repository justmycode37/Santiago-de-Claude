#!/usr/bin/env python3
"""Engine comparison, invariant audit, exact-diff, request-set, SBB fastest check, and regressions.

  compare.py diff        --a URL --b URL --samples S.json --data-a A --data-b B --bin compare --out DIR
  compare.py audit       --engine URL --data DATA --bin compare --seed N [--points 5000] [--trips 1000]
  compare.py same        --a URL [--b URL | --only-latency] --requests R.jsonl --out DIR
  compare.py requests    --samples S.json --engine URL --out same-requests.jsonl [--seed 1]
  compare.py fastest     {sample,rerun,report,later} ...
  compare.py regressions --a URL --b URL
"""
import argparse
import collections
import concurrent.futures as cf
import csv
import datetime
import http.client
import io
import json
import math
import os
from pathlib import Path
import random
import statistics
import struct
import subprocess
import sys
import threading
import time
import urllib.parse
import urllib.request
import zipfile
import zoneinfo

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
from kante_client import AGENT, SERVICE, Engine, KanteError, _frames, _status, _trailers, as_dict, lonlat, message, pb, to_json  # noqa: E402

LIMITS = [5, 10, 20]
PROFILES = {'normal': {}, 'stepfree': {'stairs': 'never', 'escalators': False}, 'wheelchair': {'stairs': 'never', 'escalators': False, 'wheelchair': True}}
DAY0 = 1795474800  # 2026-11-24 00:00 Europe/Zurich
DAY_SAME = 1796857200  # 2026-12-10 00:00 Europe/Zurich
EVAL_DIR = Path(__file__).resolve().parents[3] / 'tools' / 'search-eval'
ENGINES = {}


def post(base, method, body, timeout=60):
    kante = ENGINES.setdefault(base, Engine(base))
    t = time.perf_counter()
    try:
        return 'OK', kante.ask(method, body, timeout), time.perf_counter() - t
    except KanteError as e:
        return (0 if e.code == 'UNAVAILABLE' else e.code), {'error': str(e)[:300]}, time.perf_counter() - t
    except Exception as e:  # noqa: BLE001
        return 0, {'error': f'{type(e).__name__}: {e}'[:300]}, time.perf_counter() - t


def post_ans(base, method, body, timeout=60):
    _, r, secs = post(base, method, body, timeout)
    return r, secs


def pool_map(pool, fn, items, log_every=20000):
    out = [None] * len(items)
    futs = {pool.submit(fn, it): i for i, it in enumerate(items)}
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


def place(p, with_name=True):
    if p.get('id'):
        return {'id': p['id']}
    d = {'pos': {'lat': p['lat'], 'lon': p['lon']}}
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


def km(a, b):
    dy = (a['lat'] - b['lat']) * 111.2
    dx = (a['lon'] - b['lon']) * 111.2 * math.cos(math.radians(a['lat']))
    return math.hypot(dx, dy)


# ---------------------------------------------------------------- diff (A vs B)

def explain(args, records):
    if not records:
        return []
    inp = '\n'.join(json.dumps(r) for r in records) + '\n'
    out = subprocess.run([args.bin, 'explain', args.data_a, args.data_b], input=inp, capture_output=True, text=True, check=True).stdout
    res = [json.loads(x) for x in out.splitlines()]
    if args.main_probe:
        probe = subprocess.run([args.main_probe, os.path.join(args.data_b, 'built/walkgraph.bin')], input=out, capture_output=True, text=True, check=True).stdout
        reach = {json.dumps(json.loads(x)['key']): json.loads(x)['a_code_on_b_graph'] for x in probe.splitlines()}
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
        for s, (t, _) in a.items():
            if s not in b:
                lost_records.append({'key': [i, prof, lim, s], 'point': S['points'][i], 'options': PROFILES[prof], 'limit': lim, 'stop': s, 'a_secs': t})
    causes = {tuple(x['key']): x for x in explain(args, lost_records)}
    with open(os.path.join(args.out, 'lost.jsonl'), 'w') as f:
        for r in lost_records:
            c = causes.get(tuple(r['key']), {})
            f.write(json.dumps({**r, 'cause': c.get('cause'), 'reproduced': c.get('reproduced'), 'a_code_on_b_graph': c.get('a_code_on_b_graph')}) + '\n')
    for prof in PROFILES:
        for lim in LIMITS:
            st = {'points': 0, 'errors': 0, 'stops_a': 0, 'stops_b': 0, 'lost': 0, 'gained': 0, 'later': [], 'earlier': 0, 'same': 0,
                  'causes': collections.Counter(), 'later_via': collections.Counter(), 'lost_by_kind': collections.Counter()}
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
                    else:
                        d = b[s][0] - t
                        if d > 0:
                            st['later'].append(d)
                            st['later_via'][b[s][1]] += 1
                        elif d < 0:
                            st['earlier'] += 1
                        else:
                            st['same'] += 1
            later = st.pop('later')
            st.update(later=len(later), later_s_p50_p95_max=[pct(later, 50), pct(later, 95), max(later) if later else None],
                      later_over_60s=sum(1 for d in later if d > 60))
            out[f'{prof} {lim} min'] = st
    out['unreproduced'] = sum(1 for c in causes.values() if not c.get('reproduced'))
    out['a_code_on_b_graph_reaches'] = sum(1 for c in causes.values() if c.get('a_code_on_b_graph') is not None)
    return out


def _walk_summary(S, jobs, res):
    out = {}
    for prof in PROFILES:
        st = {'pairs': 0, 'a_routed': 0, 'b_routed': 0, 'routed_a_not_b': [], 'ratios_dist': [], 'ratios_time': [], 'over_1_5': []}
        for (i, p), (wa, wb) in zip(jobs, res):
            if p != prof:
                continue
            st['pairs'] += 1
            ra, rb = 'error' not in wa and not wa.get('approximate'), 'error' not in wb and not wb.get('approximate')
            st['a_routed'] += ra
            st['b_routed'] += rb
            if ra and not rb:
                st['routed_a_not_b'].append({'walk': i, 'from': S['walks'][i]['from'], 'to': S['walks'][i]['to']})
            if ra and rb and wa['distanceM'] > 0:
                rd, rt = wb['distanceM'] / wa['distanceM'], wb['durationS'] / max(1, wa['durationS'])
                st['ratios_dist'].append(rd)
                st['ratios_time'].append(rt)
                if rd > 1.5 or rt > 1.5:
                    st['over_1_5'].append({'walk': i, 'a_m': wa['distanceM'], 'b_m': wb['distanceM'], 'a_s': wa['durationS'], 'b_s': wb['durationS'],
                                           'from': S['walks'][i]['from'], 'to': S['walks'][i]['to'], 'b_start_door': bool(wb.get('startDoor')),
                                           'b_door': bool(wb.get('door')), 'b_guess': [wb.get('approxStart'), wb.get('approxEnd')]})
        rd, rt = st.pop('ratios_dist'), st.pop('ratios_time')
        st['ratio_dist_p5_p50_p95_max'] = [pct(rd, 5), pct(rd, 50), pct(rd, 95), max(rd) if rd else None]
        st['ratio_time_p5_p50_p95_max'] = [pct(rt, 5), pct(rt, 50), pct(rt, 95), max(rt) if rt else None]
        st['count_over_1_5'] = len(st['over_1_5'])
        out[prof] = st
    return out


def _through_summary(args, jobs, res):
    lines = []
    for n, ((_i, _p), (wa, wb)) in enumerate(zip(jobs, res)):
        for side, w in (('a', wa), ('b', wb)):
            if 'error' not in w and not w.get('approximate'):
                n0, n1 = ends_of(w, side)
                ends = ([[n0 - 1, False]] if n0 > 0 else []) + ([[n1, True]] if n1 < len(w['geometry']) - 1 else [])
                lines.append(json.dumps({'key': [n, side], 'geometry': lonlat(w['geometry']), 'ends': ends}))
    r = subprocess.run([args.bin, 'through', args.data_b], input='\n'.join(lines) + '\n', capture_output=True, text=True, check=True)
    hits = {tuple(v['key']): v['through'] for v in map(json.loads, r.stdout.splitlines())}
    out = {}
    for side in ('a', 'b'):
        st = {'walks': 0, 'with_connector_through': 0, 'connector_through_drawn_solid': 0, 'connector_through_step_free': 0, 'network_through': 0, 'solid_examples': []}
        for n, ((i, p), ws) in enumerate(zip(jobs, res)):
            w = ws[0 if side == 'a' else 1]
            if (n, side) not in hits:
                continue
            st['walks'] += 1
            n0, n1 = ends_of(w, side)
            covered = [(c['from'], c['to']) for c in w.get('covered', [])]
            segs = hits[(n, side)]
            conn = [s for s in segs if s < n0 or s >= n1]
            if any(n0 <= s < n1 and not any(a <= s < b for a, b in covered) for s in segs):
                st['network_through'] += 1
            if conn:
                st['with_connector_through'] += 1
                a0, a1 = w.get('approxStart'), w.get('approxEnd')
                solid = [s for s in conn if not ((a0 is not None and s < a0) or (a1 is not None and s >= a1))]
                if solid:
                    st['connector_through_drawn_solid'] += 1
                    if len(st['solid_examples']) < 30:
                        st['solid_examples'].append({'walk': i, 'profile': p, 'segments': solid, 'geometry': [lonlat(w['geometry'][s:s + 2]) for s in solid]})
                if w.get('stepFree'):
                    st['connector_through_step_free'] += 1
        out[side] = st
    return out


def _plan_summary(args, S, jobs, res):
    def legs_of(p):
        js = [] if 'error' in p else p.get('journeys', [])
        if not js:
            return None
        j = min(js, key=lambda j: j['arr'])
        acc = next((l for l in j['legs'] if l.get('kind') == 'access'), None)
        egr = next((l for l in j['legs'] if l.get('kind') == 'egress'), None)
        q = lambda l, k: ((l or {}).get(k) or {}).get('quay', {}).get('id')
        rides = [l for l in j['legs'] if l.get('type') == 'ride']
        return {'arr': j['arr'], 'access': (q(acc, 'to'), acc and acc['durationS']), 'egress': (q(egr, 'from'), egr and egr['durationS']),
                'changes': [(q(a, 'to'), q(b, 'from')) for a, b in zip(rides, rides[1:]) if not b.get('stayOnBoard')]}

    st = {'trips': len(jobs), 'a_journey': 0, 'b_journey': 0, 'earlier': 0, 'same': 0, 'later': [], 'worse': []}
    for i, (pa, pb) in zip(jobs, res):
        ja, jb = [] if 'error' in pa else pa.get('journeys', []), [] if 'error' in pb else pb.get('journeys', [])
        st['a_journey'] += bool(ja)
        st['b_journey'] += bool(jb)
        if ja and not jb:
            st['worse'].append({'trip': i, 'a_arr': min(j['arr'] for j in ja), 'b_arr': None})
        if ja and jb:
            aa, ab = min(j['arr'] for j in ja), min(j['arr'] for j in jb)
            if ab > aa:
                st['later'].append(ab - aa)
                if ab - aa > 300:
                    st['worse'].append({'trip': i, 'a_arr': aa, 'b_arr': ab})
            elif ab < aa:
                st['earlier'] += 1
            else:
                st['same'] += 1
    later = st.pop('later')
    st.update(later_count=len(later), later_s_p50_p95_max=[pct(later, 50), pct(later, 95), max(later) if later else None])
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
                lost.append({'key': [w['trip'], side], 'point': t[end], 'options': PROFILES[t['profile']], 'limit': 20, 'stop': stop, 'a_secs': a.get(stop, (secs, ''))[0]})
            elif stop in a and b[stop][0] > a[stop][0]:
                w['why'].append(f'{side} stop {stop} {b[stop][0] - a[stop][0]} s later on B (via {b[stop][1]})')
        fset = 'normal' if t['profile'] == 'normal' else 'step_free'
        ch = [c for c in la['changes'] if c[0] and c[1] and c[0] != c[1]]
        if ch:
            inp = '\n'.join(json.dumps({'key': k, 'set': fset, 'from': a, 'to': b}) for k, (a, b) in enumerate(ch)) + '\n'
            fps = [json.loads(x) for x in subprocess.run([args.bin, 'footpaths', args.data_a, args.data_b], input=inp, capture_output=True, text=True, check=True).stdout.splitlines()]
            for (a, b), f in zip(ch, fps):
                if f['a'] is not None and f['b'] is None:
                    w['why'].append(f'change {a} → {b} ({f["a"]:.0f} s on A) not a footpath on B')
                    lost.append({'key': [w['trip'], f'change {a}'], 'from_stop': a, 'point': {}, 'options': PROFILES[t['profile']], 'limit': 20, 'stop': b, 'a_secs': f['a']})
                elif f['a'] is not None and f['b'] > f['a'] + 1:
                    w['why'].append(f'change {a} → {b} {f["b"] - f["a"]:.0f} s longer on B (the linker is A\'s code: by the graph and links)')
        if not w['why']:
            w['why'].append("every walk of A's journey as quick on B: the search")
    for c in explain(args, lost):
        w = next(x for x in st['worse'] if x['trip'] == c['key'][0])
        tag = f"{c['key'][1]} stop" if c['key'][1] in ('access', 'egress') else c['key'][1]
        if tag.startswith('change') and (c['cause'] == 'unexplained' or c['cause'].startswith('graph: not pinned')):
            c['cause'] = "graph: not pinned to one edge (the linker is A's code: the footpath differs by the graph and links)"
        w['why'] = [x + f": {c['cause']}" if x.startswith(tag) and (x.endswith('lost') or x.endswith('not a footpath on B')) else x for x in w['why']]
    st['worse'].sort(key=lambda w: -((w['b_arr'] or 10 ** 10) - w['a_arr']))
    return st


def cmd_diff(args):
    os.makedirs(args.out, exist_ok=True)
    S = json.load(open(args.samples))
    only = set(args.only.split(','))
    pool = cf.ThreadPoolExecutor(args.threads)
    summary = {'samples': collections.Counter(p['kind'] for p in S['points'])}

    if 'reach' in only:
        jobs = [(i, prof, lim) for i in range(len(S['points'])) for prof in PROFILES for lim in LIMITS]
        res = pool_map(pool, lambda j: [post_ans(e, 'Reach', {'from': place(S['points'][j[0]]), 'options': {'maxWalkMin': j[2], **PROFILES[j[1]]}})[0] for e in (args.a, args.b)], jobs)
        with open(os.path.join(args.out, 'reach.jsonl'), 'w') as f:
            for job, (ra, rb) in zip(jobs, res):
                f.write(json.dumps({'point': job[0], 'profile': job[1], 'limit': job[2], 'a': ra, 'b': rb}) + '\n')
        summary['reach'] = _reach_summary(args, S, jobs, res)

    if 'walks' in only:
        jobs = [(i, prof) for i in range(len(S['walks'])) for prof in PROFILES]
        res = pool_map(pool, lambda j: [post_ans(e, 'PlanWalk', {'from': place(S['walks'][j[0]]['from']), 'to': place(S['walks'][j[0]]['to']), 'options': PROFILES[j[1]]})[0] for e in (args.a, args.b)], jobs)
        with open(os.path.join(args.out, 'walks.jsonl'), 'w') as f:
            for job, (wa, wb) in zip(jobs, res):
                f.write(json.dumps({'walk': job[0], 'profile': job[1], 'a': wa, 'b': wb}) + '\n')
        summary['walks'] = _walk_summary(S, jobs, res)
        summary['through'] = _through_summary(args, jobs, res)

    if 'plans' in only:
        jobs = list(range(len(S['trips'])))
        body_of = lambda i: {'from': place(S['trips'][i]['from']), 'to': place(S['trips'][i]['to']), 'time': DAY0 + S['trips'][i]['hour'] * 3600, 'options': PROFILES[S['trips'][i]['profile']]}
        res = pool_map(pool, lambda i: [post_ans(e, 'Plan', body_of(i), 120)[0] for e in (args.a, args.b)], jobs)
        with open(os.path.join(args.out, 'plans.jsonl'), 'w') as f:
            for i, (pa, pb) in zip(jobs, res):
                f.write(json.dumps({'trip': i, 'a': pa, 'b': pb}) + '\n')
        summary['plans'] = _plan_summary(args, S, jobs, res)

    if 'cost' in only:
        c_pool, out = cf.ThreadPoolExecutor(4), {}
        walks = [{'from': place(w['from']), 'to': place(w['to'])} for w in S['walks'][:2000]]
        plans = [{'from': place(t['from']), 'to': place(t['to']), 'time': DAY0 + 8 * 3600} for t in S['trips'][:400]]
        for name, base in (('a', args.a), ('b', args.b)):
            tw = [x[1] for x in pool_map(c_pool, lambda b: post_ans(base, 'PlanWalk', b), walks)]
            tp = [x[1] for x in pool_map(c_pool, lambda b: post_ans(base, 'Plan', b, 120), plans)]
            out[name] = {'walk_ms_p50_p95': [round(pct(tw, 50) * 1e3, 1), round(pct(tw, 95) * 1e3, 1)],
                         'plan_ms_p50_p95': [round(pct(tp, 50) * 1e3, 1), round(pct(tp, 95) * 1e3, 1)]}
        summary['cost'] = out

    json.dump(summary, open(os.path.join(args.out, 'summary.json'), 'w'), indent=1)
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
    has_unsure = lambda alerts, leg: any(a.get('kind') == 'other' and 'step-free' in a.get('text', '') and (leg is None or a.get('leg') == leg) for a in alerts or [])

    def check_journey(au, path, body, j, prof, deadline, walk_only, legs_out, tag):
        legs, jid = j.get('legs') or [], (tag, j.get('id'))
        for i, l in enumerate(legs):
            if l.get('type') != 'walk':
                continue
            k = walk_key(prof, l)
            if guessed(l) and l.get('stepFree'):
                au.add(1, path, body, f"leg {i} ({l.get('kind')}) approx [{l.get('approxStart')}, {l.get('approxEnd')}] stepFree", dedup=k, journey=j.get('id'), leg=i)
            if prof != 'normal' and guessed(l) and not has_unsure(j.get('alerts'), None if walk_only else i):
                au.add(2, path, body, f"leg {i} ({l.get('kind')}) approx [{l.get('approxStart')}, {l.get('approxEnd')}], no alert", dedup=k, journey=j.get('id'), leg=i, alerts=j.get('alerts', []))
            legs_out.append({'path': path, 'body': body, 'leg': i, 'journey': j.get('id'), 'w': l, 'dedup': k})
        if not legs:
            return
        bad, times = [], [(l['from']['dep'], l['to']['arr']) if l.get('type') == 'ride' else (l['dep'], l['arr']) for l in legs]
        for i, (d, a) in enumerate(times):
            if a < d:
                bad.append(f'leg {i} arrives {d - a} s before it leaves')
            if i and d < times[i - 1][1]:
                prev, cur, gap = legs[i - 1].get('type'), legs[i].get('type'), times[i - 1][1] - d
                bad.append(f'leg {i} (ride) boarded {gap} s before the walk before it ends' if cur == 'ride' and prev == 'walk'
                           else f'leg {i} ({cur}) leaves {gap} s before leg {i - 1} ({prev}) arrives')
        if j.get('dep') != times[0][0]:
            bad.append(f"journey dep {j.get('dep')} is not its first leg's {times[0][0]} ({j.get('dep') - times[0][0]:+d} s)")
        if j.get('arr') != times[-1][1]:
            bad.append(f"journey arr {j.get('arr')} is not its last leg's {times[-1][1]} ({j.get('arr') - times[-1][1]:+d} s)")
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
        r = au.ask('PlanWalk', body, args.timeout)
        if r is None:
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
            r = au.ask('Reach', body, args.timeout)
            if r is None:
                return
            try:
                s = {x['quayId']: x['secs'] for x in r.get('stops', [])}
            except (IndexError, TypeError) as e:
                au.add(6, 'Reach', body, f'unreadable answer: {type(e).__name__} {e}')
                return
            over = {k: v for k, v in s.items() if v > lim * 60}
            if over:
                au.add(5, 'Reach', body, f'{len(over)} stops over {lim * 60} s: ' + ', '.join(f'{k} {v} s' for k, v in list(over.items())[:3]), stops=over)
            sets.append((lim, body, s))
        for (l0, b0, s0), (l1, b1, s1) in zip(sets, sets[1:]):
            lost = {k: v for k, v in s0.items() if k not in s1}
            if lost:
                au.add(5, 'Reach', b1, f'{len(lost)} stops reached in {l0} min and not in {l1}: ' + ', '.join(f'{k} ({v} s)' for k, v in list(lost.items())[:3]), stops=lost, shorter=b0)

    def run_through(au, legs):
        rows = []
        for k, x in enumerate(legs):
            w, g = x['w'], x['w'].get('geometry') or []
            if w.get('approximate') or len(g) < 2:
                continue
            n0, n1 = ends_of(w, 'b')
            ends = ([[n0 - 1, False]] if n0 > 0 else []) + ([[n1, True]] if n1 < len(g) - 1 else [])
            rows.append(json.dumps({'key': k, 'geometry': lonlat(g), 'ends': ends}))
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
            n0, n1 = ends_of(w, 'b')
            a0, a1 = w.get('approxStart'), w.get('approxEnd')
            conn = [s for s in segs if s < n0 or s >= n1]
            covered = [(c['from'], c['to']) for c in w.get('covered', [])]
            if any(n0 <= s < n1 and not any(a <= s < b for a, b in covered) for s in segs):
                net_through += 1
            unmarked = [s for s in conn if not ((a0 is not None and s < a0) or (a1 is not None and s >= a1))]
            if unmarked or (conn and w.get('stepFree')):
                what = (f"leg {x['leg']} ({w.get('kind')}) " if x['leg'] is not None else '') + f"segments {conn} through a building; network {[n0, n1]}, approx [{a0}, {a1}], stepFree {w.get('stepFree')}"
                au.add(3, x['path'], x['body'], what, dedup=x['dedup'], journey=x['journey'], leg=x['leg'], segments=conn, unmarked=unmarked,
                       lines=[lonlat(w['geometry'][s:s + 2]) for s in conn])
        return {'legs': len(rows), 'network_through': net_through}

    def examples(vs, n=5):
        key = lambda v: json.dumps([v['body'].get('from'), v['body'].get('to')], sort_keys=True)
        seen, out = set(), []
        for v in vs:
            if key(v) not in seen and len(out) < n:
                seen.add(key(v))
                out.append(v)
        return out + [v for v in vs if v not in out][:n - len(out)]

    def curl(engine, v):
        m = pb.DESCRIPTOR.services_by_name['Engine'].methods_by_name.get(v['endpoint'])
        if m is None:
            return '(no request to replay)'
        body = to_json(message(getattr(pb, m.input_type.name), v['body']), indent=None)
        return f"npx -y @bufbuild/buf@1.76.0 curl --schema kante/proto --protocol grpcweb -d '{body}' {engine}/kante.v1.Engine/{v['endpoint']}"

    out = args.out or f'audit-{args.seed}'
    os.makedirs(out, exist_ok=True)
    t0 = time.time()
    log = lambda m: print(f'[{time.time() - t0:6.0f} s] {m}', file=sys.stderr, flush=True)
    r = subprocess.run([args.bin, 'sample', args.data, str(args.points), str(args.seed)], capture_output=True, text=True)
    if r.returncode != 0:
        sys.exit(f'compare sample failed: {r.stderr[-500:]}')
    S = json.loads(r.stdout)
    S['trips'] = S['trips'][:args.trips]
    json.dump(S, open(os.path.join(out, 'samples.json'), 'w'))
    log(f"sample: {len(S['points'])} points, {len(S['walks'])} walks, {len(S['trips'])} trips")
    au, pool = Audit(args.engine.rstrip('/')), cf.ThreadPoolExecutor(args.threads)

    def run_jobs(name, fn, jobs):
        res, futs = [], [pool.submit(fn, *j) for j in jobs]
        for n, f in enumerate(cf.as_completed(futs)):
            try:
                res.append(f.result())
            except Exception as e:  # noqa: BLE001
                au.add(6, '?', {}, f'checker failed: {type(e).__name__} {e}')
            if n % 2000 == 1999:
                log(f'  {name} {n + 1}/{len(jobs)}')
        log(f'{name}: {len(jobs)} done')
        return res

    legs = [x for xs in run_jobs('plans', lambda t, p, ab: plan_job(au, t, p, ab), [(t, p, ab) for t in S['trips'] for p in PROFILES for ab in (False, True)]) for x in (xs or [])]
    legs += [x for xs in run_jobs('walks', lambda w, p: walk_job(au, w, p), [(w, p) for w in S['walks'] for p in PROFILES]) for x in (xs or [])]
    run_jobs('reach', lambda p, prof: reach_job(au, p, prof), [(p, prof) for p in S['points'] for prof in PROFILES])
    log(f'through: {len(legs)} walk legs')
    try:
        th = run_through(au, legs)
    except Exception as e:  # noqa: BLE001
        th = {'error': str(e)}
        au.add(6, '(compare through)', {}, f'invariant 3 not checked: {e}')
    counts = {i: len(au.found[i]) for i in AUDIT_NAMES}
    print(f"audit of {args.engine}, seed {args.seed}: {len(S['points'])} points, {len(S['walks'])} walks, {len(S['trips'])} trips; "
          f"{th.get('legs', '?')} walk legs tested for 3 ({th.get('network_through', '?')} with a mapped way through a building, not counted); "
          f"{au.no_stop} answers 'no stop within walking distance' (a remote place, not counted)")
    for i, name in AUDIT_NAMES.items():
        vs = au.found[i]
        print(f'{i}. {name}: {len(vs)}' + (f" (in {sum(v['answers'] for v in vs)} answers)" if any(v['answers'] > 1 for v in vs) else ''))
        if i == 6 and vs:
            for what, n in collections.Counter(v['what'][:90] for v in vs).most_common(5):
                print(f'     {n:6d} × {what}')
        for v in examples(vs):
            print(f"   - {v['what']}" + (f" (in {v['answers']} answers)" if v['answers'] > 1 else '') + f"\n     {curl(au.engine, v)}")
    path = os.path.join(out, 'violations.json')
    json.dump({'engine': args.engine, 'seed': args.seed, 'points': args.points, 'trips': len(S['trips']), 'through': th,
               'counts': {AUDIT_NAMES[i]: n for i, n in counts.items()}, 'violations': {str(i): au.found[i] for i in AUDIT_NAMES}}, open(path, 'w'), indent=1)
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
    headers = {'Content-Type': 'application/grpc-web+proto', 'X-Grpc-Web': '1', 'Accept': 'application/grpc-web+proto', 'User-Agent': AGENT}
    for attempt in range(2):
        try:
            c = _CONN.get(base)
            t = time.perf_counter()
            c.request('POST', f'/kante.v1.Engine/{method}', frame, headers)
            r = c.getresponse()
            raw, secs = r.read(), time.perf_counter() - t
            break
        except (http.client.HTTPException, OSError) as e:
            _CONN.drop(base)
            if attempt:
                return {'error': f'UNAVAILABLE: {e}'}, 0.0
    hdr = {k.lower(): v for k, v in r.getheaders()}
    try:
        if 'grpc-status' in hdr:
            if err := _status(hdr):
                raise err
            if not raw:
                raise KanteError('INTERNAL', 'no answer')
        if r.status != 200:
            raise KanteError('UNAVAILABLE', f'HTTP {r.status}')
        out, cls = None, getattr(pb, m.output_type.name)
        for flag, chunk in _frames(io.BytesIO(raw).read):
            if flag & 0x80:
                if err := _status(_trailers(chunk)):
                    raise err
                break
            if out is None:
                out = as_dict(cls.FromString(chunk))
        if out is None:
            raise KanteError('INTERNAL', 'no answer')
        return out, secs
    except KanteError as e:
        return {'error': str(e)}, secs


def _diff(a, b, path='', out=None):
    out = [] if out is None else out
    if isinstance(a, dict) and isinstance(b, dict):
        for k in list(a) + [k for k in b if k not in a]:
            p = f'{path}.{k}' if path else k
            if k not in b:
                out.append([p, a[k], '<absent>'])
            elif k not in a:
                out.append([p, '<absent>', b[k]])
            else:
                _diff(a[k], b[k], p, out)
    elif isinstance(a, list) and isinstance(b, list):
        for i in range(max(len(a), len(b))):
            p = f'{path}[{i}]'
            if i >= len(b):
                out.append([p, a[i], '<absent>'])
            elif i >= len(a):
                out.append([p, '<absent>', b[i]])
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
            out.append({'answer': mine[0][0], 'secs': statistics.median(s for _, s in mine),
                        'stable': len({json.dumps(a, sort_keys=True) for a, _ in mine}) == 1})
        return out

    t0 = time.time()
    with cf.ThreadPoolExecutor(args.threads) as pool:
        futs = [pool.submit(ask_one, r) for r in reqs]
        results = []
        for i, f in enumerate(futs):
            results.append(f.result())
            if i % 500 == 499:
                print(f'  {i + 1}/{len(reqs)}', file=sys.stderr)
    methods = list(dict.fromkeys(r['method'] for r in reqs))
    summary = {m: {'count': 0, 'identical': 0, 'different': 0, 'errors_a': 0, 'unstable_a': 0, **({} if args.only_latency else {'errors_b': 0, 'unstable_b': 0})} for m in methods}
    secs = {m: [[] for _ in engines] for m in methods}
    ndiff = 0
    with open(os.path.join(args.out, 'diffs.jsonl'), 'w', encoding='utf-8', newline='\n') as fd, \
            open(os.path.join(args.out, 'unstable.jsonl'), 'w', encoding='utf-8', newline='\n') as fu:
        for r, res in zip(reqs, results):
            s = summary[r['method']]
            s['count'] += 1
            for name, x, sec in zip('ab', res, secs[r['method']]):
                sec.append(x['secs'])
                s[f'errors_{name}'] += 'error' in x['answer']
                if not x['stable']:
                    s[f'unstable_{name}'] += 1
                    fu.write(json.dumps({'id': r['id'], 'engine': name, 'request': r['body']}, ensure_ascii=False) + '\n')
            if args.only_latency:
                continue
            d = _diff(res[0]['answer'], res[1]['answer'])
            if d:
                ndiff += 1
                s['different'] += 1
                fd.write(json.dumps({'id': r['id'], 'method': r['method'], 'request': r['body'], 'paths': len(d),
                                     'diff': d[:200], 'a': res[0]['answer'], 'b': res[1]['answer']}, ensure_ascii=False) + '\n')
            else:
                s['identical'] += 1
    lat = lambda xs: {'p50': round(pct(xs, 50) * 1e3, 2), 'p95': round(pct(xs, 95) * 1e3, 2), 'max': round(max(xs) * 1e3, 2)} if xs else None
    for m in methods:
        for name, sec in zip('ab', secs[m]):
            summary[m][f'latency_ms_{name}'] = lat(sec)
        if args.only_latency:
            del summary[m]['identical'], summary[m]['different']
    total = {k: sum(s.get(k, 0) for s in summary.values()) for k in ('count', 'identical', 'different', 'errors_a', 'errors_b')}
    out = {'a': args.a, 'b': args.b, 'requests': args.requests, 'threads': args.threads, 'repeat': args.repeat,
           'seconds': round(time.time() - t0, 1), 'ignored': ignored, 'total': total, 'methods': summary}
    json.dump(out, open(os.path.join(args.out, 'summary.json'), 'w', encoding='utf-8', newline='\n'), indent=1, ensure_ascii=False)
    w = max(len(m) for m in methods)
    for m in methods:
        s = summary[m]
        la, lb = s['latency_ms_a'], s.get('latency_ms_b')
        line = f"{m:<{w}} {s['count']:5}"
        if not args.only_latency:
            line += f"  same {s['identical']:5}  differ {s['different']:4}  err {s['errors_a']}/{s['errors_b']}"
        line += f"  A p50/p95/max {la['p50']:.1f}/{la['p95']:.1f}/{la['max']:.1f} ms"
        if lb:
            line += f"  B {lb['p50']:.1f}/{lb['p95']:.1f}/{lb['max']:.1f} ms"
        print(line)
    if not args.only_latency:
        print(f'{ndiff} of {len(reqs)} requests differ ({args.out}/diffs.jsonl)')
    sys.exit(1 if ndiff else 0)


# ---------------------------------------------------------------- requests (build same-requests.jsonl)

def cmd_requests(args):
    rng = random.Random(args.seed)
    S = json.load(open(args.samples, encoding='utf-8'))
    pos = lambda p: {'lat': p['lat'], 'lon': p['lon']}
    at = lambda r, lo=5, hi=23: DAY_SAME + r.randint(lo, hi) * 3600 + r.randint(0, 59) * 60
    opts = lambda i: {**PROFILES[list(PROFILES)[i % 3]], **({'hills': 'avoid'} if i % 7 == 3 else {'hills': 'ignore'} if i % 11 == 5 else {})}
    load_eval = lambda name: json.load(open(EVAL_DIR / name, encoding='utf-8'))

    reqs = []
    add = lambda method, body: reqs.append({'method': method, 'body': body})
    pts = S['points']
    stations = [p for p in pts if p.get('id')]
    station_pos = [p for p in pts if p['kind'] == 'station']

    cases = load_eval('cases.json')
    groups = collections.defaultdict(list)
    for c in cases:
        groups[c['group']].append(c)
    picked = [x for g in sorted(groups) for x in rng.sample(groups[g], min(len(groups[g]), max(10, round(len(groups[g]) * 260 / len(cases)))))]
    picked += rng.sample(load_eval('cases-li.json'), 50)
    for i, c in enumerate(picked):
        b = {'q': c['q']}
        if i % 5:
            b['near'] = {'lat': c['at'][1], 'lon': c['at'][0]}
        if i % 9 == 4:
            b['limit'] = 5
        add('Search', b)
    for i, c in enumerate(rng.sample(load_eval('cases-kinds.json'), 60)):
        near = {'lat': c['at'][1], 'lon': c['at'][0]}
        b = {'q': c['query'], 'near': near}
        if i % 3 == 1:
            b['radiusM'] = 2000
        elif i % 3 == 2:
            b['within'] = {'southWest': {'lat': near['lat'] - 0.02, 'lon': near['lon'] - 0.02}, 'northEast': {'lat': near['lat'] + 0.02, 'lon': near['lon'] + 0.02}}
        add('Search', b)
    for c in rng.sample(load_eval('cases-reverse.json'), 200):
        add('Reverse', {'pos': {'lat': c['at'][1], 'lon': c['at'][0]}})
    for p in rng.sample(pts, 100):
        add('Reverse', {'pos': pos(p)})

    ends = [(place(t['from'], False), {'pos': pos(t['to'])}) for t in rng.sample(S['trips'], 120)]
    ends += [(place(a, False), place(b, False)) for a, b in (rng.sample(stations, 2) for _ in range(60))]
    ends += [(place(rng.choice(stations), False), {'pos': pos(rng.choice(S['trips'])['to'])}) for _ in range(60)]
    ends += [({'pos': pos(rng.choice(pts))}, place(rng.choice(stations), False)) for _ in range(60)]
    for i, (a, b) in enumerate(ends):
        add('Plan', {'from': a, 'to': b, 'time': at(rng), 'options': opts(i), **({'arriveBy': True} if i % 3 == 2 else {})})

    walks = [(w['from'], w['to']) for w in rng.sample(S['walks'], 250)]
    while len(walks) < 300:
        a = rng.choice(pts)
        near = [q for q in pts if 1.5 <= km(a, q) <= 3.0]
        if near:
            walks.append((a, rng.choice(near)))
    for i, (a, b) in enumerate(walks):
        add('PlanWalk', {'from': place(a, False), 'to': {'pos': pos(b)}, 'time': at(rng, 0, 23), 'options': opts(i), **({'limitS': 900.0} if i % 13 == 6 else {})})
    for i, p in enumerate(rng.sample(pts, 200)):
        add('Reach', {'from': place(p, False), 'options': {**PROFILES[list(PROFILES)[i % 3]], 'maxWalkMin': [5, 10, 20][i // 3 % 3]}})
    for i, p in enumerate(rng.sample(stations, 150)):
        add('Departures', {'station': p['id'], 'time': at(rng, 0, 23), **({'topUp': 6} if i % 2 else {}), **({'limit': 100} if i % 5 == 3 else {})})
    for i, p in enumerate(rng.sample(stations, 40)):
        add('Due', {'station': p['id'], 't': at(rng), **({'before': 300, 'after': 1800, 'limit': 60} if i % 4 == 1 else {})})
    for i, p in enumerate(rng.sample(station_pos, 30)):
        add('Due', {'near': pos(p), 't': at(rng), **({'radius': 300.0} if i % 2 else {})})
    for p in rng.sample(pts, 50):
        h = rng.choice([0.005, 0.01, 0.02, 0.045])
        add('Vehicles', {'bbox': {'southWest': {'lat': p['lat'] - h, 'lon': p['lon'] - h * 1.5}, 'northEast': {'lat': p['lat'] + h, 'lon': p['lon'] + h * 1.5}}, 't': at(rng)})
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
    keys = sorted(trips)
    for tid, date in rng2.sample(keys, min(150, len(keys))):
        x = trips[(tid, date)]
        dep = x['from']['dep'] if 'from' in x else x['dep']
        add_d('GetTrip', {'id': tid, 'date': date, 't': dep + rng2.choice([-3600, -300, 60, 600, 1800, 7200])})
    rides = [r for r in rides if r['from'].get('quay', {}).get('stationId') and 'dep' in r['from']]
    for r in rng2.sample(rides, min(50, len(rides))):
        b = {'from': r['from']['quay']['stationId'], 'dep': r['from'].get('aimedDep', r['from']['dep']), 'line': r['line'].get('name', ''), 'number': r.get('number', '')}
        if rng2.random() < 0.7 and r['to'].get('quay', {}).get('stationId') and 'arr' in r['to']:
            b.update(to=r['to']['quay']['stationId'], arr=r['to'].get('aimedArr', r['to']['arr']))
        add_d('Match', b)
    vehicles = [(t, v) for t, v in vehicles if v.get('point')]
    for i, (t, v) in enumerate(rng2.sample(vehicles, min(50, len(vehicles)))):
        b = {'pos': v['point'], 't': t, 'line': v['line'].get('name', ''), 'headsign': v.get('headsign', '') if i % 4 else ''}
        if 'heading' in v and i % 3:
            b['bearing'] = v['heading']
        add_d('Identify', b)

    reqs += derived
    order = ['GetMeta', 'Search', 'Reverse', 'Plan', 'PlanWalk', 'Reach', 'Departures', 'Due', 'GetTrip', 'Vehicles', 'Identify', 'Match']
    reqs.sort(key=lambda r: order.index(r['method']))
    n = collections.Counter()
    with open(args.out, 'w', encoding='utf-8', newline='\n') as f:
        for r in reqs:
            n[r['method']] += 1
            f.write(json.dumps({'id': f"{r['method']}/{n[r['method']]:04d}", **r}, ensure_ascii=False) + '\n')
    print(json.dumps(dict(n)), file=sys.stderr)


# ---------------------------------------------------------------- fastest (vs SBB + monotonicity)

FAST_OPTS = {'walkSpeed': 1.306, 'stairs': 'ok', 'escalators': True, 'wheelchair': False, 'hills': 'normal', 'flatterChanges': True, 'transferMarginS': 0, 'maxWalkMin': 20}
HUBS = {'Zürich HB', 'Bern', 'Basel SBB', 'Lausanne', 'Genève', 'Luzern', 'St. Gallen', 'Lugano', 'Chur', 'Sion', 'Biel/Bienne', 'Winterthur',
        'Olten', 'Neuchâtel', 'Fribourg/Freiburg', 'Bellinzona', 'Thun', 'Interlaken Ost', 'Visp', 'Locarno'}


def cmd_fastest(args):
    zurich = zoneinfo.ZoneInfo('Europe/Zurich')
    hm = lambda t: datetime.datetime.fromtimestamp(t, zurich).strftime('%a %H:%M')
    unix = lambda w: int(datetime.datetime.fromisoformat(w).replace(tzinfo=zurich).timestamp())
    first = lambda side, nb=0: min((j for j in side.get('js', []) if j['dep'] >= nb), key=lambda j: j['arr'], default=None)
    first_arr = lambda side, nb=0: (j := first(side, nb)) and j['arr']
    save = lambda res, path: (json.dump(res, open(path + '.tmp', 'w'), ensure_ascii=False), os.replace(path + '.tmp', path))
    options = {**FAST_OPTS, **{k: json.loads(v) for kv in (getattr(args, 'set', None) or []) for k, v in [kv.split('=', 1)]}}

    def ask_engine(q, at=None):
        ref = lambda e: {'pos': {'lat': e['lat'], 'lon': e['lon']}} if q.get('points') else {'id': e['kid']}
        t0 = time.time()
        try:
            d = Engine(args.engine, agent='kante-fastest').ask('Plan', {'from': ref(q['from']), 'to': ref(q['to']), 'time': at or unix(q['when']), 'options': options})
        except KanteError as e:
            if e.code != 'INVALID_ARGUMENT':
                raise
            return {'js': [], 'err': e.message[:200]}
        js = []
        for j in d['journeys']:
            legs = [f"{l['line'].get('name')} {l['from']['quay']['stationName']} {hm(l['from']['dep'])} > {l['to']['quay']['stationName']} {hm(l['to']['arr'])}"
                    if l['type'] == 'ride' else f"  walk ({l['kind']}) {l['durationS'] / 60:.1f} min, {l['distanceM']} m"
                    for l in j['legs'] if l['type'] == 'ride' or l['durationS'] >= 60]
            js.append({'dep': j['dep'], 'arr': j['arr'], 'tr': j['transfers'], 'legs': legs, 'alerts': [a['text'] for a in j.get('alerts', [])],
                       'long': any(a['kind'] == 'long-walk' for a in j.get('alerts', []))})
        return {'js': js, 'ms': d.get('tookMs'), 'wall': time.time() - t0}

    def ask_sbb(q):
        w = datetime.datetime.fromisoformat(q['when'])
        end = lambda e: f"{e['lat']:.6f},{e['lon']:.6f}" if q.get('points') else e['hid']
        url = 'https://transport.opendata.ch/v1/connections?' + urllib.parse.urlencode({'from': end(q['from']), 'to': end(q['to']), 'date': w.strftime('%Y-%m-%d'), 'time': w.strftime('%H:%M'), 'limit': 6})
        with urllib.request.urlopen(urllib.request.Request(url, headers={'user-agent': 'kante-fastest'}), timeout=60) as r:
            d = json.load(r)
        return {'js': [{'dep': c['from']['departureTimestamp'], 'arr': c['to']['arrivalTimestamp'],
                        'tr': len(rides := [s for s in c['sections'] if s.get('journey')]) - 1,
                        'legs': [f"{s['journey']['category']}{s['journey']['number']} {s['departure']['station']['name']} {hm(s['departure']['departureTimestamp'])} > "
                                 f"{s['arrival']['station']['name']} {hm(s['arrival']['arrivalTimestamp'])}" for s in rides]} for c in d.get('connections', [])]}

    def report(path, min_diff, show_legs):
        res = json.load(open(path))
        later, earlier, none_k, none_s, neither, compared = [], 0, [], 0, 0, 0
        for q in res:
            ka, sa = first_arr(q['k']), first_arr(q['s'], unix(q['when']) - 60)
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
        print(f"{len(res)} trips, {compared} answered by both: the engine arrives more than {min_diff} min after SBB in {len(later)}, more than {min_diff} min before it in "
              f"{earlier}; no journey from the engine where SBB has one: {len(none_k)}; none from SBB: {none_s}; from neither: {neither}")
        for d, q in [(None, q) for q in none_k] + sorted(later, key=lambda r: -r[0]):
            print(f"\n{'no journey' if d is None else f'{d:+.0f} min'}  {q['from']['name']} -> {q['to']['name']}  {q['when']}  ({q['km']} km)")
            if show_legs:
                for name, side, nb in (('engine', q['k'], 0), ('SBB', q['s'], unix(q['when']) - 60)):
                    best = first(side, nb)
                    print(f"  {name}: " + (f"{hm(best['dep'])} -> {hm(best['arr'])}, {best['tr']} changes" if best else side.get('err', 'none')))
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
        res = json.load(open(args.out)) if os.path.exists(args.out) else []
        asked, draw = max((q.get('draw', i + 1) for i, q in enumerate(res)), default=0), 0
        while len(res) < args.trips:
            kind, a = rnd.choice(['any', 'any', 'hub', 'near']), rnd.choice(st)
            if kind == 'any':
                b = rnd.choice(st)
            elif kind == 'hub':
                b = rnd.choice(hubs)
                if rnd.random() < 0.5:
                    a, b = b, a
            else:
                b = rnd.choice([s for s in st if 3 < km(a, s) < 60])
            if km(a, b) < 2:
                continue
            when = f"{rnd.choice(days)}T{rnd.choice([5, 6, 7, 8, 9, 11, 13, 15, 16, 17, 18, 19, 20, 21, 22, 23]):02d}:{rnd.choice([0, 10, 20, 30, 40, 50]):02d}"
            q = {'kind': kind, 'from': a, 'to': b, 'when': when, 'km': round(km(a, b), 1)}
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
            ka, sa = first_arr(q['k']), first_arr(q['s'], unix(when) - 60)
            print(len(res), q['from']['name'], '->', q['to']['name'], when, '| engine', ka and hm(ka), '| SBB', sa and hm(sa), '' if not (ka and sa) else f'{round((ka - sa) / 60):+d} min', flush=True)
            time.sleep(1)
    elif args.fcmd == 'rerun':
        res = json.load(open(args.inp))
        with cf.ThreadPoolExecutor(4) as ex:
            res = list(ex.map(lambda q: {**q, 'k': ask_engine(q)}, res))
        save(res, args.out)
        ms = sorted(q['k'].get('ms') or 0 for q in res)
        print(f"{len(res)} trips; the engine's own time: median {ms[len(ms) // 2]:.0f} ms, 90 % under {ms[int(len(ms) * 0.9)]:.0f} ms, longest {ms[-1]:.0f} ms")
        report(args.out, 5, False)
    elif args.fcmd == 'report':
        report(args.inp, args.min, args.legs)
    elif args.fcmd == 'later':
        res = json.load(open(args.inp))
        within = lambda side: {'js': [j for j in side['js'] if not j.get('long')]}
        def one(q):
            t, asked = unix(q['when']), ask_engine(q)
            arr0 = first_arr(within(asked))
            if arr0 is None and asked['js']:
                return None
            for dh in (2, 5, 9):
                b = first(within(ask_engine(q, at=t + dh * 3600)))
                if b and (arr0 is None or b['arr'] < arr0 - 60):
                    return q, arr0, dh, b
            return None
        with cf.ThreadPoolExecutor(4) as ex:
            bad = [r for r in ex.map(one, res) if r]
        for q, arr0, dh, b in bad:
            print(f"{q['from']['name']} -> {q['to']['name']} {q['when']}: first arrival {arr0 and hm(arr0)}; asked {dh} h later: {hm(b['dep'])} -> {hm(b['arr'])}")
        print(f"{len(bad)} of {len(res)} trips: a later question found an earlier arrival")
        sys.exit(1 if bad else 0)


# ---------------------------------------------------------------- regressions

def cmd_regressions(args):
    dist = lambda a, b: math.hypot((a[0] - b[0]) * math.cos(math.radians(a[1])) * 111320, (a[1] - b[1]) * 111320)
    walk = lambda e, frm, to, prof: post_ans(e, 'PlanWalk', {'from': frm, 'to': to, 'options': PROFILES[prof]})[0]
    reach = lambda e, frm, prof, lim: {x['quayId']: x['secs'] for x in post_ans(e, 'Reach', {'from': frm, 'options': {'maxWalkMin': lim, **PROFILES[prof]}})[0].get('stops', [])}
    plan = lambda e, frm, to, hour, prof: post_ans(e, 'Plan', {'from': frm, 'to': to, 'time': DAY0 + hour * 3600, 'options': PROFILES[prof]}, 120)[0]
    failed = 0

    def case(name, ok, b_says, a_says=''):
        nonlocal failed
        failed += not ok
        print(f"{'ok  ' if ok else 'FAIL'}  {name}\n      branch: {b_says}" + (f"\n      main:   {a_says}" if a_says else ''))

    frm, to = {'pos': {'lat': 47.546155, 'lon': 7.758926}, 'name': 'street'}, {'pos': {'lat': 47.5500, 'lon': 7.7630}, 'name': 'address'}
    for prof in PROFILES:
        wb, wa = walk(args.b, frm, to, prof), walk(args.a, frm, to, prof)
        first = lambda w: dist(*lonlat(w['geometry'][:2])) if len(w.get('geometry', [])) > 1 else None
        ok = first(wb) is not None and first(wb) < 3.0 and wb.get('approxStart') is None
        case(f'#16572 {prof}: starts on a way at hand (under 3 m), not a guess', ok,
             f"first line {first(wb):.2f} m, approxStart {wb.get('approxStart')}, stepFree {wb.get('stepFree')}", f"first line {first(wa):.2f} m")

    frm, stop = {'pos': {'lat': 46.194838, 'lon': 6.145331}, 'name': 'street'}, 'ch:1:sloid:95021:0:22341'
    rb, ra = reach(args.b, frm, 'normal', 10), reach(args.a, frm, 'normal', 10)
    case(f'#13520 normal 10 min: {stop} reached', stop in rb, f'{rb.get(stop)} s', f'{ra.get(stop)} s')

    frm = {'pos': {'lat': 46.750593, 'lon': 7.208789}, 'name': 'address'}
    for prof in PROFILES:
        sets = [reach(args.b, frm, prof, lim) for lim in LIMITS]
        lost = [s for k in range(2) for s in sets[k] if s not in sets[k + 1]]
        case(f'#846 {prof}: a stop reached in 5 or 10 min is reached with more time', not lost, f'{len(lost)} lost with more time: {lost[:3]}')

    frm, to = {'pos': {'lat': 46.075076, 'lon': 9.0179}, 'name': 'address'}, {'pos': {'lat': 46.179886, 'lon': 8.799636}, 'name': 'address'}
    first_arr = lambda p: min((j['arr'] for j in p.get('journeys') or []), default=None)
    ab, aa = first_arr(plan(args.b, frm, to, 8, 'wheelchair')), first_arr(plan(args.a, frm, to, 8, 'wheelchair'))
    case('#4460 wheelchair 08:00: arrives no later than main (5 min)', ab is not None and (aa is None or ab <= aa + 300), f'first arrival {ab}', f'{aa}')

    pb_ = plan(args.b, {'pos': {'lat': 47.096772, 'lon': 7.129509}, 'name': 'address'}, {'pos': {'lat': 47.099791, 'lon': 7.131613}, 'name': 'address'}, 12, 'wheelchair')
    wo = pb_.get('walkOnly') or {}
    leg = (wo.get('legs') or [{}])[0]
    guessed = leg.get('approxStart') is not None or leg.get('approxEnd') is not None
    said = any(a.get('kind') == 'other' and 'step-free' in a.get('text', '') for a in wo.get('alerts') or [])
    case('#20 wheelchair walking only: a guessed end carries the alert', not guessed or said or leg.get('stepFree'),
         f"approxStart {leg.get('approxStart')} approxEnd {leg.get('approxEnd')} stepFree {leg.get('stepFree')} alert {said}")

    frm, to = {'pos': {'lat': 47.450808, 'lon': 7.805682}, 'name': 'address'}, {'pos': {'lat': 47.046756, 'lon': 8.301144}, 'name': 'address'}
    pb_ = plan(args.b, frm, to, 23, 'normal')
    bad = []
    for j in pb_.get('journeys') or []:
        for l in j['legs']:
            if l.get('type') == 'walk' and l.get('kind') in ('access', 'egress') and not l.get('approximate'):
                q = (l['from'] if l['kind'] == 'egress' else l['to']).get('quay') or {}
                if not q.get('sloid') and not q.get('id'):
                    continue
                ref = {'quay': q.get('sloid') or q.get('id')}
                wq = walk(args.b, ref, to, 'normal') if l['kind'] == 'egress' else walk(args.b, frm, ref, 'normal')
                if abs(wq.get('durationS', 0) - l['durationS']) > 1:
                    bad.append((l['kind'], l['durationS'], wq.get('durationS')))
    case('#4644 normal 23:00: each first and last walk takes what the same walk asked alone takes (within 1 s)', not bad, f'{len(bad)} differ: {bad[:3]}')
    print(f"\n{'all passed' if not failed else f'{failed} failed'}")
    sys.exit(1 if failed else 0)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest='cmd', required=True)

    p = sub.add_parser('diff')
    for k in ('a', 'b', 'samples', 'data-a', 'data-b', 'bin', 'out'):
        p.add_argument('--' + k, required=True)
    p.add_argument('--threads', type=int, default=32)
    p.add_argument('--only', default='reach,walks,plans,cost')
    p.add_argument('--main-probe')

    p = sub.add_parser('audit')
    for k in ('engine', 'data', 'bin'):
        p.add_argument('--' + k, required=True)
    p.add_argument('--seed', type=int, required=True)
    p.add_argument('--points', type=int, default=5000)
    p.add_argument('--trips', type=int, default=1000)
    p.add_argument('--out')
    p.add_argument('--threads', type=int, default=32)
    p.add_argument('--timeout', type=float, default=120)

    p = sub.add_parser('same')
    p.add_argument('--a', required=True)
    p.add_argument('--b')
    p.add_argument('--requests', required=True)
    p.add_argument('--out', required=True)
    p.add_argument('--threads', type=int, default=1)
    p.add_argument('--repeat', type=int, default=1)
    p.add_argument('--only')
    p.add_argument('--only-latency', action='store_true')
    p.add_argument('--ignore-build', action='store_true')
    p.add_argument('--no-ignore', action='store_true')

    p = sub.add_parser('requests')
    p.add_argument('--samples', required=True)
    p.add_argument('--engine', required=True)
    p.add_argument('--seed', type=int, default=1)
    p.add_argument('--out', required=True)

    pf = sub.add_parser('fastest')
    fsub = pf.add_subparsers(dest='fcmd', required=True)
    fs = fsub.add_parser('sample')
    fs.add_argument('--gtfs', required=True)
    fs.add_argument('--trips', type=int, default=200)
    fs.add_argument('--seed', type=int, default=1)
    fs.add_argument('--days', default='2026-11-25,2026-11-25,2026-11-26,2026-11-28,2026-11-29')
    fs.add_argument('--points', action='store_true')
    fr = fsub.add_parser('rerun')
    fp = fsub.add_parser('report')
    fp.add_argument('--min', type=int, default=5)
    fp.add_argument('--legs', action='store_true')
    fl = fsub.add_parser('later')
    for x in (fs, fr, fl):
        x.add_argument('--engine', required=True)
        x.add_argument('--set', action='append')
    for x in (fr, fp, fl):
        x.add_argument('--in', dest='inp', required=True)
    for x in (fs, fr):
        x.add_argument('--out', required=True)

    p = sub.add_parser('regressions')
    p.add_argument('--a', required=True)
    p.add_argument('--b', required=True)

    argv = sys.argv[1:]
    if argv and argv[0].startswith('--') and '--samples' in argv:
        argv = ['diff'] + argv
    args = ap.parse_args(argv)
    {'diff': cmd_diff, 'audit': cmd_audit, 'same': cmd_same, 'requests': cmd_requests, 'fastest': cmd_fastest, 'regressions': cmd_regressions}[args.cmd](args)


if __name__ == '__main__':
    main()
