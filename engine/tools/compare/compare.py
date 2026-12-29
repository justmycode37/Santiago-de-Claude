#!/usr/bin/env python3
"""Unified Kante evaluation CLI: diff | audit | same | requests | fastest | regressions | outside | refwalks."""

import argparse, bisect, concurrent.futures as cf, csv, datetime as dt, functools, glob, gzip, http.client, importlib.util
import io, json, math, os, random, re, statistics, struct, subprocess, sys, threading, time, unicodedata, urllib.parse, urllib.request, zipfile, zoneinfo
from collections import Counter, defaultdict
from multiprocessing import Pool
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from kante_client import AGENT, SERVICE, Engine, KanteError, as_dict, flat_walk, lonlat, message, pb, to_json  # noqa: E402

LIMITS, DAY0, DAY_SAME = [5, 10, 20], 1795474800, 1796857200
PROFILES = {
    'normal': {},
    'stepfree': {'stairs': 'never', 'escalators': False},
    'wheelchair': {'stairs': 'never', 'escalators': False, 'wheelchair': True},
}
REF_PROFILES, EVAL_DIR, ENGINES = (
    {'normal': {}, 'stepfree': PROFILES['wheelchair']},
    Path(__file__).resolve().parents[3] / 'tools' / 'search-eval',
    {},
)


def wtext(p, s):  # s: a string, or lines written one by one (a big .jsonl is never held whole)
    with (
        gzip.open(p, 'wt', encoding='utf-8') if str(p).endswith('.gz') else open(p, 'w', encoding='utf-8', newline='\n')
    ) as f:
        f.write(s) if isinstance(s, str) else f.writelines(s)


rjson = lambda p: json.loads(
    gzip.decompress(Path(p).read_bytes()) if str(p).endswith('.gz') else Path(p).read_text(encoding='utf-8')
)
wjson, wjsonl = (
    (lambda p, v, **kw: wtext(p, json.dumps(v, **kw))),
    (lambda p, rows, **kw: wtext(p, (json.dumps(r, **kw) + '\n' for r in rows))),
)
run_bin = lambda b, cmd, *a, inp='': (
    subprocess.run([b, cmd, *a], input=inp, capture_output=True, text=True, check=True).stdout
)
run_jsonl = lambda b, cmd, *a, rows=(): [
    json.loads(x)
    for x in run_bin(
        b, cmd, *a, inp='\n'.join(r if isinstance(r, str) else json.dumps(r) for r in rows) + ('\n' if rows else '')
    ).splitlines()
]


def ex_map(fn, items, n=8):
    with cf.ThreadPoolExecutor(n) as ex:
        return list(ex.map(fn, items))


def group_by(items, key):
    g = defaultdict(list)
    for x in items:
        g[key(x)].append(x)
    return g


lv95_to_wgs84 = lambda e, n: (
    lambda x, y: (
        (16.9023892 + 3.238272 * x - 0.270978 * y * y - 0.002528 * x * x - 0.0447 * y * y * x - 0.0140 * x**3)
        * 100
        / 36,
        (2.6779094 + 4.728982 * y + 0.791484 * y * x + 0.1306 * y * x * x - 0.0436 * y**3) * 100 / 36,
    )
)((n - 1200000) / 1e6, (e - 2600000) / 1e6)


def iter_register(data):
    with zipfile.ZipFile(Path(data) / 'raw/register/adr.csv.zip') as z:
        r = csv.reader(
            io.TextIOWrapper(z.open(next(n for n in z.namelist() if n.endswith('.csv'))), encoding='utf-8-sig'),
            delimiter=';',
        )
        head = next(r)
        ix = {c: i for i, c in enumerate(head)}
        for row in (r for r in r if len(r) == len(head) and r[ix['ADR_STATUS']] == 'real' and r[ix['ADR_EASTING']]):
            try:
                la, lo = lv95_to_wgs84(float(row[ix['ADR_EASTING']]), float(row[ix['ADR_NORTHING']]))
                yield la, lo, row, ix  # unrounded: the samplers filter first, then round what they keep
            except ValueError:
                pass


pos_of = lambda p: {'lat': p['lat'], 'lon': p['lon']} if isinstance(p, dict) else {'lat': p[0], 'lon': p[1]}
ll_of = lambda p: (p['lat'], p['lon']) if isinstance(p, dict) else (p[0], p[1])
dist_m = lambda a, b, m=111195: (
    lambda p, q: math.hypot((p[0] - q[0]) * m, (p[1] - q[1]) * m * math.cos(math.radians(p[0])))
)(ll_of(a), ll_of(b))
dist_km = lambda a, b: (
    lambda p, q: math.hypot((p[0] - q[0]) * 111.2, (p[1] - q[1]) * 111.2 * math.cos(math.radians((p[0] + q[0]) / 2)))
)(ll_of(a), ll_of(b))
zurich_ts = lambda s: int(dt.datetime.fromisoformat(s).replace(tzinfo=zoneinfo.ZoneInfo('Europe/Zurich')).timestamp())
zurich_hm = lambda t: dt.datetime.fromtimestamp(t, zoneinfo.ZoneInfo('Europe/Zurich')).strftime('%a %H:%M')


def post(base, method, body, timeout=60):
    kante, t = ENGINES.setdefault(base, Engine(base)), time.perf_counter()
    try:
        return 'OK', kante.ask(method, body, timeout), time.perf_counter() - t
    except Exception as e:
        code = (0 if e.code == 'UNAVAILABLE' else e.code) if isinstance(e, KanteError) else 0
        msg = str(e) if isinstance(e, KanteError) else f'{type(e).__name__}: {e}'
        return code, {'error': msg[:300]}, time.perf_counter() - t


post_ans = lambda base, method, body, timeout=60: post(base, method, body, timeout)[1:]
ask_both = lambda a, b, method, body, to=60: [post_ans(e, method, body, to)[0] for e in (a, b)]


def pool_map(pool, fn, items, log_every=20000):
    out, futs = [None] * len(items), {pool.submit(fn, it): i for i, it in enumerate(items)}
    for n, f in enumerate(cf.as_completed(futs)):
        out[futs[f]] = f.result()
        if log_every and n % log_every == log_every - 1:
            print(f'  {n + 1}/{len(items)}', file=sys.stderr)
    return out


pct = lambda xs, p: sorted(xs)[min(len(xs) - 1, int(p / 100 * len(xs)))] if xs else None
pstats, frac = (
    (lambda xs, ps=(50, 95): [pct(xs, p) for p in ps] + [max(xs) if xs else None]),
    (lambda num, den, d=3: round(num / max(1, den), d)),
)
place = lambda p, with_name=True: (
    {'id': p['id']} if p.get('id') else {'pos': pos_of(p), **({'name': p['kind']} if with_name and 'kind' in p else {})}
)
walk_body = lambda a, b, prof='normal', **kw: {'from': place(a), 'to': place(b), 'options': PROFILES[prof], **kw}
reach_body = lambda p, prof, lim: {'from': place(p), 'options': {'maxWalkMin': lim, **PROFILES[prof]}}
bounds = lambda pts: (min(p[0] for p in pts), max(p[0] for p in pts), min(p[1] for p in pts), max(p[1] for p in pts))
stops_of = lambda r: {x['quayId']: (x['secs'], x.get('via', '')) for x in r.get('stops', [])}
journeys_of = lambda p: [] if 'error' in p else p.get('journeys', [])
first_j = lambda js, nb=0: min((j for j in js if j['dep'] >= nb), key=lambda j: j['arr'], default=None)
routed = lambda w: 'error' not in w and not w.get('approximate')
ends_of = lambda w, side: (
    (w['network']['from'], w['network']['to'])
    if side == 'b' and w.get('network')
    else ((1 if (nv := len(w['geometry'])) > 2 else 0), (nv - 2 if nv > 2 else nv - 1))
)


def through_row(k, w, s):
    g, (n0, n1) = w.get('geometry') or [], ends_of(w, s)
    ends = ([[n0 - 1, False]] if n0 > 0 else []) + ([[n1, True]] if n1 < len(g) - 1 else [])
    return json.dumps({'key': k, 'geometry': lonlat(g), 'ends': ends})


def split_through(w, segs, side):
    (n0, n1), cov = ends_of(w, side), [(c['from'], c['to']) for c in w.get('covered', [])]
    net = any(n0 <= s < n1 and not any(a <= s < b for a, b in cov) for s in segs)
    conn, a0, a1 = [s for s in segs if s < n0 or s >= n1], w.get('approxStart'), w.get('approxEnd')
    return (
        n0,
        n1,
        a0,
        a1,
        net,
        conn,
        [s for s in conn if not ((a0 is not None and s < a0) or (a1 is not None and s >= a1))],
    )


# ---------------------------------------------------------------- diff (A vs B)
def explain(args, records):
    if not records:
        return []
    out = run_bin(args.bin, 'explain', args.data_a, args.data_b, inp='\n'.join(map(json.dumps, records)) + '\n')
    res = [json.loads(x) for x in out.splitlines()]
    if args.main_probe:
        probe = run_bin(args.main_probe, str(Path(args.data_b) / 'built/walkgraph.bin'), inp=out)
        reach = {json.dumps(x['key']): x['a_code_on_b_graph'] for x in map(json.loads, probe.splitlines())}
        for r in res:
            r['a_code_on_b_graph'] = reach.get(json.dumps(r['key']))
            if r['cause'] == 'unexplained' and r['a_code_on_b_graph'] is None:
                r['cause'] = "graph: not pinned to one edge (A's own search on B's graph does not reach it either)"
    return res


def _reach_summary(args, S, jobs, res):
    lost = [
        {'key': [i, p, l, s], 'point': S['points'][i], 'options': PROFILES[p], 'limit': l, 'stop': s, 'a_secs': t}
        for (i, p, l), (ra, rb) in zip(jobs, res)
        if 'error' not in ra and 'error' not in rb
        for b in [stops_of(rb)]
        for s, (t, _) in stops_of(ra).items()
        if s not in b
    ]
    causes = {tuple(x['key']): x for x in explain(args, lost)}
    wjsonl(
        Path(args.out) / 'lost.jsonl',
        [
            {**r, **{k: causes.get(tuple(r['key']), {}).get(k) for k in ('cause', 'reproduced', 'a_code_on_b_graph')}}
            for r in lost
        ],
    )
    by, out = group_by(zip(jobs, res), lambda jr: jr[0][1:]), {}
    for prof, lim in ((p, l) for p in PROFILES for l in LIMITS):
        grp = by[(prof, lim)]
        ok = [(i, stops_of(ra), stops_of(rb)) for (i, _, _), (ra, rb) in grp if 'error' not in ra and 'error' not in rb]
        lost_is = [(i, s) for i, a, b in ok for s in a if s not in b]
        common = [(b[s][0] - t, b[s][1]) for _, a, b in ok for s, (t, _) in a.items() if s in b]
        later = [d for d, _ in common if d > 0]
        out[f'{prof} {lim} min'] = {
            'points': len(grp),
            'errors': len(grp) - len(ok),
            'stops_a': sum(len(a) for _, a, _ in ok),
            'stops_b': sum(len(b) for _, _, b in ok),
            'lost': len(lost_is),
            'gained': sum(s not in a for _, a, b in ok for s in b),
            'earlier': sum(d < 0 for d, _ in common),
            'same': sum(d == 0 for d, _ in common),
            'later': len(later),
            'later_s_p50_p95_max': pstats(later),
            'later_over_60s': sum(d > 60 for d in later),
            'later_via': Counter(v for d, v in common if d > 0),
            'lost_by_kind': Counter(S['points'][i]['kind'] for i, _ in lost_is),
            'causes': Counter(
                (causes.get((i, prof, lim, s), {}).get('cause') or '?').split(' (')[0] for i, s in lost_is
            ),
        }
    return {
        **out,
        'unreproduced': sum(not c.get('reproduced') for c in causes.values()),
        'a_code_on_b_graph_reaches': sum(c.get('a_code_on_b_graph') is not None for c in causes.values()),
    }


def _walk_summary(S, jobs, res):
    by = group_by(zip(jobs, res), lambda jr: jr[0][1])

    def one(g):
        both = [
            (i, wa, wb, wb['distanceM'] / wa['distanceM'], wb['durationS'] / max(1, wa['durationS']))
            for (i, _), (wa, wb) in g
            if routed(wa) and routed(wb) and wa['distanceM'] > 0
        ]
        over = [
            {
                'walk': i,
                'a_m': wa['distanceM'],
                'b_m': wb['distanceM'],
                'a_s': wa['durationS'],
                'b_s': wb['durationS'],
                'from': S['walks'][i]['from'],
                'to': S['walks'][i]['to'],
                'b_start_door': bool(wb.get('startDoor')),
                'b_door': bool(wb.get('door')),
                'b_guess': [wb.get('approxStart'), wb.get('approxEnd')],
            }
            for i, wa, wb, rd, rt in both
            if rd > 1.5 or rt > 1.5
        ]
        return {
            'pairs': len(g),
            'a_routed': sum(routed(wa) for _, (wa, _) in g),
            'b_routed': sum(routed(wb) for _, (_, wb) in g),
            'routed_a_not_b': [
                {'walk': i, 'from': S['walks'][i]['from'], 'to': S['walks'][i]['to']}
                for (i, _), (wa, wb) in g
                if routed(wa) and not routed(wb)
            ],
            'over_1_5': over,
            'count_over_1_5': len(over),
            'ratio_dist_p5_p50_p95_max': pstats([x[3] for x in both], (5, 50, 95)),
            'ratio_time_p5_p50_p95_max': pstats([x[4] for x in both], (5, 50, 95)),
        }

    return {p: one(by[p]) for p in PROFILES}


def _through_summary(args, jobs, res):
    lines = [
        through_row([n, s], w, s) for n, (_, ws) in enumerate(zip(jobs, res)) for s, w in zip('ab', ws) if routed(w)
    ]
    hits = {tuple(v['key']): v['through'] for v in run_jsonl(args.bin, 'through', args.data_b, rows=lines)}

    def one(s):
        rows = [
            (i, p, ws[s == 'b'], *split_through(ws[s == 'b'], hits[(n, s)], s))
            for n, ((i, p), ws) in enumerate(zip(jobs, res))
            if (n, s) in hits
        ]
        conns, solids = [r for r in rows if r[8]], [r for r in rows if r[8] and r[9]]
        return {
            'walks': len(rows),
            'with_connector_through': len(conns),
            'connector_through_drawn_solid': len(solids),
            'connector_through_step_free': sum(bool(r[2].get('stepFree')) for r in conns),
            'network_through': sum(r[7] for r in rows),
            'solid_examples': [
                {
                    'walk': r[0],
                    'profile': r[1],
                    'segments': r[9],
                    'geometry': [lonlat(r[2]['geometry'][x : x + 2]) for x in r[9]],
                }
                for r in solids[:30]
            ],
        }

    return {s: one(s) for s in 'ab'}


def _plan_summary(args, S, jobs, res):
    q = lambda l, k: ((l or {}).get(k) or {}).get('quay', {}).get('id')
    pairs = [(i, journeys_of(pa), journeys_of(pb_)) for i, (pa, pb_) in zip(jobs, res)]
    both = [(i, min(j['arr'] for j in ja), min(j['arr'] for j in jb)) for i, ja, jb in pairs if ja and jb]
    later = [ab - aa for _, aa, ab in both if ab > aa]
    worse = [{'trip': i, 'a_arr': min(j['arr'] for j in ja), 'b_arr': None} for i, ja, jb in pairs if ja and not jb] + [
        {'trip': i, 'a_arr': aa, 'b_arr': ab} for i, aa, ab in both if ab - aa > 300
    ]
    st, lost = (
        {
            'trips': len(jobs),
            'a_journey': sum(bool(ja) for _, ja, _ in pairs),
            'b_journey': sum(bool(jb) for _, _, jb in pairs),
            'earlier': sum(ab < aa for _, aa, ab in both),
            'same': sum(ab == aa for _, aa, ab in both),
            'worse': worse,
            'later_count': len(later),
            'later_s_p50_p95_max': pstats(later),
        },
        [],
    )
    for w in worse:
        t, j, why = S['trips'][w['trip']], first_j(journeys_of(res[w['trip']][0])), []
        prof, opts, rides = t['profile'], PROFILES[t['profile']], [l for l in j['legs'] if l.get('type') == 'ride']
        for side, end, fk in (('access', 'from', 'to'), ('egress', 'to', 'from')):
            if (leg := next((l for l in j['legs'] if l.get('kind') == side), None)) and (stop := q(leg, fk)):
                a, b = map(stops_of, ask_both(args.a, args.b, 'Reach', reach_body(t[end], prof, 20)))
                if stop not in b:
                    why.append(f'{side} stop {stop} lost')
                    lost.append(
                        {
                            'key': [w['trip'], side],
                            'point': t[end],
                            'options': opts,
                            'limit': 20,
                            'stop': stop,
                            'a_secs': a.get(stop, (leg['durationS'], ''))[0],
                        }
                    )
                elif stop in a and b[stop][0] > a[stop][0]:
                    why.append(f'{side} stop {stop} {b[stop][0] - a[stop][0]} s later on B (via {b[stop][1]})')
        if ch := [
            (x, y)
            for a, b in zip(rides, rides[1:])
            if not b.get('stayOnBoard') and (x := q(a, 'to')) and (y := q(b, 'from')) and x != y
        ]:
            rows = [
                {'key': k, 'set': 'normal' if prof == 'normal' else 'step_free', 'from': a, 'to': b}
                for k, (a, b) in enumerate(ch)
            ]
            for (a, b), f in zip(ch, run_jsonl(args.bin, 'footpaths', args.data_a, args.data_b, rows=rows)):
                if f['a'] is not None and f['b'] is None:
                    why.append(f'change {a} → {b} ({f["a"]:.0f} s on A) not a footpath on B')
                    lost.append(
                        {
                            'key': [w['trip'], f'change {a}'],
                            'from_stop': a,
                            'point': {},
                            'options': opts,
                            'limit': 20,
                            'stop': b,
                            'a_secs': f['a'],
                        }
                    )
                elif f['a'] is not None and f['b'] > f['a'] + 1:
                    why.append(
                        f'change {a} → {b} {f["b"] - f["a"]:.0f} s longer on B (the linker is A\'s code: by the graph and links)'
                    )
        w['profile'], w['why'] = prof, why or ["every walk of A's journey as quick on B: the search"]
    by_t = {w['trip']: w for w in worse}
    for c in explain(args, lost):
        w, tag = by_t[c['key'][0]], f"{c['key'][1]} stop" if c['key'][1] in ('access', 'egress') else c['key'][1]
        cause = (
            "graph: not pinned to one edge (the linker is A's code: the footpath differs by the graph and links)"
            if tag.startswith('change') and (c['cause'] == 'unexplained' or c['cause'].startswith('graph: not pinned'))
            else c['cause']
        )
        w['why'] = [
            f'{x}: {cause}' if x.startswith(tag) and (x.endswith('lost') or x.endswith('not a footpath on B')) else x
            for x in w['why']
        ]
    worse.sort(key=lambda w: -((w['b_arr'] or 10**10) - w['a_arr']))
    return st


def cmd_diff(args):
    out, S, only = Path(args.out), rjson(args.samples), set(args.only.split(','))
    out.mkdir(parents=True, exist_ok=True)
    pts, wls, trs, pool = S['points'], S['walks'], S['trips'], cf.ThreadPoolExecutor(args.threads)
    summary, both = {'samples': Counter(p['kind'] for p in pts)}, lambda m, b, to=60: ask_both(args.a, args.b, m, b, to)

    def run_sec(name, jobs, fn, row_fn):
        res = pool_map(pool, fn, jobs)
        wjsonl(out / f'{name}.jsonl', (row_fn(j, r) for j, r in zip(jobs, res)))
        return res

    if 'reach' in only:
        jobs = [(i, p, l) for i in range(len(pts)) for p in PROFILES for l in LIMITS]
        res = run_sec(
            'reach',
            jobs,
            lambda j: both('Reach', reach_body(pts[j[0]], j[1], j[2])),
            lambda j, r: {'point': j[0], 'profile': j[1], 'limit': j[2], 'a': r[0], 'b': r[1]},
        )
        summary['reach'] = _reach_summary(args, S, jobs, res)
    if 'walks' in only:
        jobs = [(i, p) for i in range(len(wls)) for p in PROFILES]
        res = run_sec(
            'walks',
            jobs,
            lambda j: both('PlanWalk', walk_body(wls[j[0]]['from'], wls[j[0]]['to'], j[1])),
            lambda j, r: {'walk': j[0], 'profile': j[1], 'a': r[0], 'b': r[1]},
        )
        summary['walks'], summary['through'] = _walk_summary(S, jobs, res), _through_summary(args, jobs, res)
    if 'plans' in only:
        jobs = list(range(len(trs)))
        res = run_sec(
            'plans',
            jobs,
            lambda i: both(
                'Plan',
                walk_body(trs[i]['from'], trs[i]['to'], trs[i]['profile'], time=DAY0 + trs[i]['hour'] * 3600),
                120,
            ),
            lambda i, r: {'trip': i, 'a': r[0], 'b': r[1]},
        )
        summary['plans'] = _plan_summary(args, S, jobs, res)
    if 'cost' in only:
        cp, ms_p = cf.ThreadPoolExecutor(4), lambda xs: [round(pct(xs, 50) * 1e3, 1), round(pct(xs, 95) * 1e3, 1)]
        wr = [{'from': place(w['from']), 'to': place(w['to'])} for w in wls[:2000]]
        pr = [{'from': place(t['from']), 'to': place(t['to']), 'time': DAY0 + 8 * 3600} for t in trs[:400]]
        timed = lambda e, m, rs, to=60: ms_p([x[1] for x in pool_map(cp, lambda b: post_ans(e, m, b, to), rs)])
        summary['cost'] = {
            n: {'walk_ms_p50_p95': timed(e, 'PlanWalk', wr), 'plan_ms_p50_p95': timed(e, 'Plan', pr, 120)}
            for n, e in (('a', args.a), ('b', args.b))
        }
    wjson(out / 'summary.json', summary, indent=1)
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


def cmd_audit(args):
    eng, found, seen, lock, no_stop = args.engine.rstrip('/'), defaultdict(list), {}, threading.Lock(), [0]
    pool, to = cf.ThreadPoolExecutor(args.threads), args.timeout
    wkey = lambda p, w: (p, w.get('kind'), json.dumps(w.get('geometry')))
    guessed = lambda w: w.get('approxStart') is not None or w.get('approxEnd') is not None
    unsure = lambda al, leg: any(
        a.get('kind') == 'other' and 'step-free' in a.get('text', '') and (leg is None or a.get('leg') == leg)
        for a in al or []
    )

    def add(inv, path, body, what, dedup=None, **detail):
        with lock:
            if dedup is not None and (v := seen.get((inv, dedup))):
                v['answers'] += 1
            else:
                v = {'endpoint': path, 'body': body, 'what': what, 'answers': 1, **detail}
                found[inv].append(seen.setdefault((inv, dedup), v) if dedup is not None else v)

    def ask(path, body):
        st, r, _ = post(eng, path, body, to)
        if st == 'INVALID_ARGUMENT' and isinstance(r, dict) and 'within walking distance' in str(r.get('error', '')):
            with lock:
                no_stop[0] += 1
        elif st != 'OK' or not isinstance(r, dict) or 'error' in r:
            why = re.sub(r'^[A-Z_]+: ', '', str((r or {}).get('error', '')))  # the code is in `st` already
            add(6, path, body, f'{st or "no answer"}: {why}'[:200], status=st)
        else:
            return r

    def chk_walk(path, body, w, prof, leg=None, jid=None, alerts=None, wo=False):
        k, kw = wkey(prof, w), ({'journey': jid, 'leg': leg} if leg is not None else {})
        pfx = f"leg {leg} ({w.get('kind')}) " if leg is not None else ''
        ap = f"{pfx}approx [{w.get('approxStart')}, {w.get('approxEnd')}]"
        if guessed(w) and w.get('stepFree'):
            add(1, path, body, f'{ap} stepFree', dedup=k, **kw)
        if leg is not None and guessed(w) and prof != 'normal' and not unsure(alerts, None if wo else leg):
            add(2, path, body, f'{ap}, no alert', dedup=k, alerts=alerts or [], **kw)
        return {'path': path, 'body': body, 'leg': leg, 'journey': jid, 'w': w, 'dedup': k}

    def check_journey(path, body, j, prof, dl, wo, legs_out, tag):
        legs, jid = j.get('legs') or [], (tag, j.get('id'))
        legs_out += [
            chk_walk(path, body, l, prof, i, j.get('id'), j.get('alerts'), wo)
            for i, l in enumerate(legs)
            if l.get('type') == 'walk'
        ]
        if not legs:
            return
        ts = [(l['from']['dep'], l['to']['arr']) if l.get('type') == 'ride' else (l['dep'], l['arr']) for l in legs]
        for b in (
            [f'leg {i} arrives {d - a} s before it leaves' for i, (d, a) in enumerate(ts) if a < d]
            + [
                f'leg {i} (ride) boarded {ts[i - 1][1] - d} s before the walk before it ends'
                if legs[i].get('type') == 'ride' and legs[i - 1].get('type') == 'walk'
                else f"leg {i} ({legs[i].get('type')}) leaves {ts[i - 1][1] - d} s before leg {i - 1} ({legs[i - 1].get('type')}) arrives"
                for i, (d, _) in enumerate(ts)
                if i and d < ts[i - 1][1]
            ]
            + [
                f"journey {k} {j.get(k)} is not its {lbl} leg's {val} ({j.get(k) - val:+d} s)"
                for k, lbl, val in (('dep', 'first', ts[0][0]), ('arr', 'last', ts[-1][1]))
                if j.get(k) != val
            ]
            + (
                [f"arrives {j.get('arr') - dl} s after the deadline {dl}"]
                if dl is not None and j.get('arr') > dl
                else []
            )
        ):
            add(4, path, body, b, dedup=(jid, b), journey=j.get('id'))

    def plan_job(t, prof, ab):
        base = walk_body(t['from'], t['to'], prof)
        body = {**base, 'time': DAY0 + (t['hour'] + (3 if ab else 0)) * 3600, **({'arriveBy': True} if ab else {})}
        out_, r, tag = [], ask('Plan', body), (json.dumps(base, sort_keys=True), prof)
        pages = [
            (pb_, ask('Plan', pb_), None)
            for c in ('earlier', 'later')
            if r and r.get(c)
            for pb_ in ({**base, 'page': r[c]},)
        ]
        for b, a, dl in ((b, a, dl) for b, a, dl in [(body, r, body['time'] if ab else None), *pages] if a is not None):
            try:
                for j, d, wo in [
                    *((j, dl, False) for j in a.get('journeys') or []),
                    *((a['walkOnly'], None, True) for _ in (1,) if a.get('walkOnly')),
                ]:
                    check_journey('Plan', b, j, prof, d, wo, out_, tag)
            except (KeyError, TypeError) as e:
                add(6, 'Plan', b, f'unreadable answer: {type(e).__name__} {e}')
        return out_

    walk_job = lambda w, prof: (
        []
        if (r := ask('PlanWalk', b := walk_body(w['from'], w['to'], prof))) is None
        else [chk_walk('PlanWalk', b, r, prof)]
        if 'geometry' in r
        else (add(6, 'PlanWalk', b, 'unreadable answer: no geometry') or [])
    )

    def reach_job(p, prof):
        sets, top3 = [], lambda d, fmt: ', '.join(fmt(k, v) for k, v in list(d.items())[:3])
        for lim in LIMITS:
            if (r := ask('Reach', body := reach_body(p, prof, lim))) is None:
                return
            try:
                s = {x['quayId']: x['secs'] for x in r.get('stops', [])}
            except (IndexError, TypeError) as e:
                return add(6, 'Reach', body, f'unreadable answer: {type(e).__name__} {e}')
            if over := {k: v for k, v in s.items() if v > lim * 60}:
                add(
                    5,
                    'Reach',
                    body,
                    f'{len(over)} stops over {lim * 60} s: {top3(over, lambda k, v: f"{k} {v} s")}',
                    stops=over,
                )
            sets.append((lim, body, s))
        for (l0, b0, s0), (l1, b1, s1) in zip(sets, sets[1:]):
            if lost := {k: v for k, v in s0.items() if k not in s1}:
                add(
                    5,
                    'Reach',
                    b1,
                    f'{len(lost)} stops reached in {l0} min and not in {l1}: {top3(lost, lambda k, v: f"{k} ({v} s)")}',
                    stops=lost,
                    shorter=b0,
                )

    def examples(vs, n=5):
        seen_, fk = set(), lambda v: json.dumps([v['body'].get('from'), v['body'].get('to')], sort_keys=True)
        out_ = [v for v in vs if len(seen_) < n and (k := fk(v)) not in seen_ and not seen_.add(k)]
        return out_ + [v for v in vs if v not in out_][: n - len(out_)]

    curl = lambda v: (
        f"npx -y @bufbuild/buf@1.76.0 curl --schema engine/proto --protocol grpcweb -d "
        f"'{to_json(message(getattr(pb, m.input_type.name), v['body']), indent=None)}' {eng}/kante.v1.Engine/{v['endpoint']}"
        if (m := SERVICE.methods_by_name.get(v['endpoint']))
        else '(no request to replay)'
    )
    out, t0 = Path(args.out or f'audit-{args.seed}'), time.time()
    out.mkdir(parents=True, exist_ok=True)
    log = lambda m: print(f'[{time.time() - t0:6.0f} s] {m}', file=sys.stderr, flush=True)
    try:
        S = json.loads(run_bin(args.bin, 'sample', args.data, str(args.points), str(args.seed)))
    except subprocess.CalledProcessError as e:
        sys.exit(f'compare sample failed: {(e.stderr or "")[-500:]}')
    S['trips'] = S['trips'][: args.trips]
    wjson(out / 'samples.json', S)
    log(f"sample: {len(S['points'])} points, {len(S['walks'])} walks, {len(S['trips'])} trips")

    def run_jobs(name, fn, jobs):
        res = []
        for n, f in enumerate(cf.as_completed([pool.submit(fn, *j) for j in jobs])):
            try:
                res.append(f.result())
            except Exception as e:
                add(6, '?', {}, f'checker failed: {type(e).__name__} {e}')
            if n % 2000 == 1999:
                log(f'  {name} {n + 1}/{len(jobs)}')
        log(f'{name}: {len(jobs)} done')
        return res

    legs = [
        x
        for xs in run_jobs(
            'plans', plan_job, [(t, p, ab) for t in S['trips'] for p in PROFILES for ab in (False, True)]
        )
        + run_jobs('walks', walk_job, [(w, p) for w in S['walks'] for p in PROFILES])
        for x in (xs or [])
    ]
    run_jobs('reach', reach_job, [(p, prof) for p in S['points'] for prof in PROFILES])
    log(f'through: {len(legs)} walk legs')
    try:
        rows = [
            through_row(k, x['w'], 'b')
            for k, x in enumerate(legs)
            if not x['w'].get('approximate') and len(x['w'].get('geometry') or []) >= 2
        ]
        net_through = 0
        for v in (v for v in (run_jsonl(args.bin, 'through', args.data, rows=rows) if rows else []) if v['through']):
            x, w = legs[v['key']], legs[v['key']]['w']
            n0, n1, a0, a1, net, conn, unmarked = split_through(w, v['through'], 'b')
            net_through += net
            if unmarked or (conn and w.get('stepFree')):
                pfx = f"leg {x['leg']} ({w.get('kind')}) " if x['leg'] is not None else ''
                what = f"{pfx}segments {conn} through a building; network {[n0, n1]}, approx [{a0}, {a1}], stepFree {w.get('stepFree')}"
                add(
                    3,
                    x['path'],
                    x['body'],
                    what,
                    dedup=x['dedup'],
                    journey=x['journey'],
                    leg=x['leg'],
                    segments=conn,
                    unmarked=unmarked,
                    lines=[lonlat(w['geometry'][s : s + 2]) for s in conn],
                )
        th = {'legs': len(rows), 'network_through': net_through}
    except Exception as e:
        why = f'compare through failed: {e.stderr[-500:]}' if isinstance(e, subprocess.CalledProcessError) else str(e)
        th = {'error': why}
        add(6, '(compare through)', {}, f'invariant 3 not checked: {why}')
    log('through: done')
    counts, path = {i: len(found[i]) for i in AUDIT_NAMES}, out / 'violations.json'
    wjson(
        path,
        {
            'engine': args.engine,
            'seed': args.seed,
            'points': args.points,
            'trips': len(S['trips']),
            'through': th,
            'counts': {AUDIT_NAMES[i]: n for i, n in counts.items()},
            'violations': {str(i): found[i] for i in AUDIT_NAMES},
        },
        indent=1,
    )
    print(
        '\n'.join(
            [
                f"audit of {args.engine}, seed {args.seed}: {len(S['points'])} points, {len(S['walks'])} walks, {len(S['trips'])} trips; "
                f"{th.get('legs', '?')} walk legs tested for 3 ({th.get('network_through', '?')} with a mapped way through a building, not counted); "
                f"{no_stop[0]} answers 'no stop within walking distance' (a remote place, not counted)",
                *(
                    line
                    for i, name in AUDIT_NAMES.items()
                    for vs in (found[i],)
                    for line in (
                        f"{i}. {name}: {len(vs)}"
                        + (
                            f" (in {sum(v['answers'] for v in vs)} answers)"
                            if any(v['answers'] > 1 for v in vs)
                            else ''
                        ),
                        *(
                            f'     {n:6d} × {what}'
                            for what, n in (Counter(v['what'][:90] for v in vs).most_common(5) if i == 6 else ())
                        ),
                        *(
                            f"   - {v['what']}"
                            + (f" (in {v['answers']} answers)" if v['answers'] > 1 else '')
                            + f"\n     {curl(v)}"
                            for v in examples(vs)
                        ),
                    )
                ),
                f'all violations: {path}',
            ]
        )
    )
    sys.exit(1 if any(counts.values()) else 0)


_CONNS = threading.local()


def _same_call(base, method, body):
    m = SERVICE.methods_by_name[method]
    frame = struct.pack('>BI', 0, len(d := message(getattr(pb, m.input_type.name), body).SerializeToString())) + d
    hdrs = {
        'Content-Type': 'application/grpc-web+proto',
        'X-Grpc-Web': '1',
        'Accept': 'application/grpc-web+proto',
        'User-Agent': AGENT,
    }
    cs = _CONNS.__dict__.setdefault('c', {})
    for attempt in range(2):
        try:
            if base not in cs:
                u = urllib.parse.urlsplit(base)
                cs[base] = http.client.HTTPConnection(u.hostname, u.port or 80, timeout=300)
            t = time.perf_counter()
            cs[base].request('POST', f'/kante.v1.Engine/{method}', frame, hdrs)
            r = cs[base].getresponse()
            raw, secs = r.read(), time.perf_counter() - t
            break
        except (http.client.HTTPException, OSError) as e:
            if old := cs.pop(base, None):
                old.close()
            if attempt:
                return {'error': f'UNAVAILABLE: {e}'}, 0.0
    hdr = {k.lower(): v for k, v in r.getheaders()}
    if r.status != 200 and 'grpc-status' not in hdr:
        return {'error': f'UNAVAILABLE: HTTP {r.status}'}, secs
    try:
        return as_dict(
            Engine._first(
                Engine._answers(type('R', (io.BytesIO,), {'headers': hdr})(raw), getattr(pb, m.output_type.name)),
                method,
            )
        ), secs
    except KanteError as e:
        return {'error': str(e)}, secs


def _diff(a, b, path='', out=None):
    out = [] if out is None else out
    if isinstance(a, dict) and isinstance(b, dict):
        for k in dict.fromkeys((*a, *b)):
            p = f'{path}.{k}' if path else k
            _diff(a[k], b[k], p, out) if k in a and k in b else out.append(
                [p, a.get(k, '<absent>'), b.get(k, '<absent>')]
            )
    elif isinstance(a, list) and isinstance(b, list):
        for i in range(max(len(a), len(b))):
            (
                _diff(a[i], b[i], f'{path}[{i}]', out)
                if i < len(a) and i < len(b)
                else out.append(
                    [f'{path}[{i}]', a[i] if i < len(a) else '<absent>', b[i] if i < len(b) else '<absent>']
                )
            )
    elif a != b or type(a) is not type(b):
        out.append([path, a, b])
    return out


def cmd_same(args):
    if not args.only_latency and not args.b:
        print('same: error: --b is needed (or --only-latency)', file=sys.stderr)
        sys.exit(2)
    ignored = (
        {}
        if args.no_ignore
        else {
            'Plan': {'tookMs': "the search's own run time in ms"},
            **(
                {
                    'GetMeta': {
                        'commit': 'the commit the binary was built from',
                        'release': "the name of the binary's folder",
                    }
                }
                if args.ignore_build
                else {}
            ),
        }
    )
    only_m = set(args.only.split(',')) if args.only else None
    reqs = [
        r
        for x in open(args.requests, encoding='utf-8')
        if x.strip() and (r := json.loads(x)) and (not only_m or r['method'] in only_m)
    ]
    engines, out, ol, t0 = (
        ([args.a] if args.only_latency else [args.a, args.b]),
        Path(args.out),
        args.only_latency,
        time.time(),
    )
    out.mkdir(parents=True, exist_ok=True)

    def drop(v, pat):
        if pat and isinstance(v, dict) and (key := pat[0][:-2] if (idx := pat[0].endswith('[]')) else pat[0]) in v:
            if not pat[1:] and not idx:
                del v[key]
            else:
                for e in v[key] if idx else (v[key],):
                    drop(e, pat[1:])

    def ask_one(req):
        res = [(e, *_same_call(e, req['method'], req['body'])) for _ in range(args.repeat) for e in engines]
        return [
            {
                'answer': mine[0][0],
                'secs': statistics.median(s for _, s in mine),
                'stable': len({json.dumps(a, sort_keys=True) for a, _ in mine}) == 1,
            }
            for e in engines
            if (
                mine := [
                    (([drop(a, p.split('.')) for p in ignored.get(req['method'], {})], a)[1], s)
                    for x, a, s in res
                    if x == e
                ]
            )
        ]

    with cf.ThreadPoolExecutor(args.threads) as pool:
        results = pool_map(pool, ask_one, reqs, 500)
    by = group_by(zip(reqs, results), lambda rr: rr[0]['method'])
    lat = lambda xs: dict(zip(('p50', 'p95', 'max'), (round(v * 1e3, 2) for v in pstats(xs)))) if xs else None
    diffs = [
        {
            'id': r['id'],
            'method': r['method'],
            'request': r['body'],
            'paths': len(d),
            'diff': d[:200],
            'a': res[0]['answer'],
            'b': res[1]['answer'],
        }
        for r, res in zip(reqs, results)
        if not ol and (d := _diff(res[0]['answer'], res[1]['answer']))
    ]
    unstables = [
        {'id': r['id'], 'engine': n, 'request': r['body']}
        for r, res in zip(reqs, results)
        for n, x in zip('ab', res)
        if not x['stable']
    ]
    diff_m, sides = Counter(d['method'] for d in diffs), list(enumerate('ab'[: len(engines)]))
    summary = {
        m: {
            'count': len(g),
            **{f'errors_{n}': sum('error' in res[i]['answer'] for _, res in g) for i, n in sides},
            **{f'unstable_{n}': sum(not res[i]['stable'] for _, res in g) for i, n in sides},
            **({} if ol else {'identical': len(g) - diff_m[m], 'different': diff_m[m]}),
            **{f'latency_ms_{n}': lat([res[i]['secs'] for _, res in g]) for i, n in sides},
        }
        for m, g in by.items()
    }
    wjsonl(out / 'diffs.jsonl', diffs, ensure_ascii=False)
    wjsonl(out / 'unstable.jsonl', unstables, ensure_ascii=False)
    total = {
        k: sum(s.get(k, 0) for s in summary.values())
        for k in ('count', 'identical', 'different', 'errors_a', 'errors_b')
    }
    wjson(
        out / 'summary.json',
        {
            'a': args.a,
            'b': args.b,
            'requests': args.requests,
            'threads': args.threads,
            'repeat': args.repeat,
            'seconds': round(time.time() - t0, 1),
            'ignored': ignored,
            'total': total,
            'methods': summary,
        },
        indent=1,
        ensure_ascii=False,
    )
    w = max(len(m) for m in by)
    print(
        '\n'.join(
            [
                f"{m:<{w}} {s['count']:5}"
                + (
                    ''
                    if ol
                    else f"  same {s['identical']:5}  differ {s['different']:4}  err {s['errors_a']}/{s['errors_b']}"
                )
                + f"  A p50/p95/max {la['p50']:.1f}/{la['p95']:.1f}/{la['max']:.1f} ms"
                + (f"  B {lb['p50']:.1f}/{lb['p95']:.1f}/{lb['max']:.1f} ms" if (lb := s.get('latency_ms_b')) else '')
                for m, s in summary.items()
                for la in (s['latency_ms_a'],)
            ]
            + ([] if ol else [f'{len(diffs)} of {len(reqs)} requests differ ({args.out}/diffs.jsonl)'])
        )
    )
    sys.exit(1 if diffs else 0)


def cmd_requests(args):
    rng, rng2, S = random.Random(args.seed), random.Random(args.seed + 1), rjson(args.samples)
    at = lambda r, lo=5, hi=23: DAY_SAME + r.randint(lo, hi) * 3600 + r.randint(0, 59) * 60
    opts = lambda i: {
        **PROFILES[list(PROFILES)[i % 3]],
        **({'hills': 'avoid'} if i % 7 == 3 else {'hills': 'ignore'} if i % 11 == 5 else {}),
    }
    near_of, mk = (
        (lambda c: {'lat': c['at'][1], 'lon': c['at'][0]}),
        (lambda m, bs: [{'method': m, 'body': b} for b in bs]),
    )
    bbox = lambda lat, lon, dl, do: {
        'southWest': {'lat': lat - dl, 'lon': lon - do},
        'northEast': {'lat': lat + dl, 'lon': lon + do},
    }
    pl, ev, smp, ch, s2 = (
        (lambda p: place(p, False)),
        (lambda s='': rjson(EVAL_DIR / f'cases{s}.json')),
        rng.sample,
        rng.choice,
        rng2.sample,
    )
    pts, cases = S['points'], ev()
    stations, station_pos, groups = (
        [p for p in pts if p.get('id')],
        [p for p in pts if p['kind'] == 'station'],
        group_by(cases, lambda c: c['group']),
    )
    picked = [
        x
        for g in sorted(groups)
        for x in smp(groups[g], min(len(groups[g]), max(10, round(len(groups[g]) * 260 / len(cases)))))
    ] + smp(ev('-li'), 50)
    kinds = smp(ev('-kinds'), 60)
    reverse = [near_of(c) for c in smp(ev('-reverse'), 200)] + [pos_of(p) for p in smp(pts, 100)]
    ends = (
        [(pl(t['from']), {'pos': pos_of(t['to'])}) for t in smp(S['trips'], 120)]
        + [(pl(a), pl(b)) for a, b in (smp(stations, 2) for _ in range(60))]
        + [(pl(ch(stations)), {'pos': pos_of(ch(S['trips'])['to'])}) for _ in range(60)]
        + [({'pos': pos_of(ch(pts))}, pl(ch(stations))) for _ in range(60)]
    )
    plans = mk(
        'Plan',
        [
            {'from': a, 'to': b, 'time': at(rng), 'options': opts(i), **({'arriveBy': True} if i % 3 == 2 else {})}
            for i, (a, b) in enumerate(ends)
        ],
    )
    walks = [(w['from'], w['to']) for w in smp(S['walks'], 250)]
    while len(walks) < 300:
        a = ch(pts)
        if near := [q for q in pts if 1.5 <= dist_m(a, q, 111200) / 1000 <= 3.0]:
            walks.append((a, ch(near)))
    reqs = (
        mk(
            'Search',
            [
                {'q': c['q'], **({'near': near_of(c)} if i % 5 else {}), **({'limit': 5} if i % 9 == 4 else {})}
                for i, c in enumerate(picked)
            ]
            + [
                {
                    'q': c['query'],
                    'near': (n := near_of(c)),
                    **(
                        {'radiusM': 2000}
                        if i % 3 == 1
                        else {'within': bbox(n['lat'], n['lon'], 0.02, 0.02)}
                        if i % 3 == 2
                        else {}
                    ),
                }
                for i, c in enumerate(kinds)
            ],
        )
        + mk('Reverse', [{'pos': p} for p in reverse])
        + plans
        + mk(
            'PlanWalk',
            [
                {
                    'from': pl(a),
                    'to': {'pos': pos_of(b)},
                    'time': at(rng, 0, 23),
                    'options': opts(i),
                    **({'limitS': 900.0} if i % 13 == 6 else {}),
                }
                for i, (a, b) in enumerate(walks)
            ],
        )
        + mk(
            'Reach',
            [
                {'from': pl(p), 'options': {**PROFILES[list(PROFILES)[i % 3]], 'maxWalkMin': LIMITS[i // 3 % 3]}}
                for i, p in enumerate(smp(pts, 200))
            ],
        )
        + mk(
            'Departures',
            [
                {
                    'station': p['id'],
                    'time': at(rng, 0, 23),
                    **({'topUp': 6} if i % 2 else {}),
                    **({'limit': 100} if i % 5 == 3 else {}),
                }
                for i, p in enumerate(smp(stations, 150))
            ],
        )
        + mk(
            'Due',
            [
                {
                    'station': p['id'],
                    't': at(rng),
                    **({'before': 300, 'after': 1800, 'limit': 60} if i % 4 == 1 else {}),
                }
                for i, p in enumerate(smp(stations, 40))
            ]
            + [
                {'near': pos_of(p), 't': at(rng), **({'radius': 300.0} if i % 2 else {})}
                for i, p in enumerate(smp(station_pos, 30))
            ],
        )
        + mk(
            'Vehicles',
            [
                {'bbox': bbox(p['lat'], p['lon'], h := ch([0.005, 0.01, 0.02, 0.045]), h * 1.5), 't': at(rng)}
                for p in smp(pts, 50)
            ],
        )
        + mk('GetMeta', [{}])
    )

    def ask_k(r):
        st, a, _ = post(args.engine, r['method'], r['body'], 120)
        return a if st == 'OK' else None

    plan_ans = [(i, r, a) for i, r in enumerate(r for r in reqs if r['method'] == 'Plan') if (a := ask_k(r))]
    rides = [leg for _, _, a in plan_ans for j in a.get('journeys', []) for leg in j['legs'] if leg['type'] == 'ride']
    dep_ans = [a for r in reqs if r['method'] == 'Departures' and (a := ask_k(r))]
    deps, uq = (
        [d for a in dep_ans for d in a.get('departures', [])],
        sorted({q['id'] for a in dep_ans for q in a.get('quays', [])}),
    )
    vehicles = [
        (r['body']['t'], v)
        for r in reqs
        if r['method'] == 'Vehicles' and (a := ask_k(r))
        for v in a.get('vehicles', [])
        if v.get('point')
    ]
    trips = {(x['tripId'], x['serviceDate']): x for x in reversed(rides + deps)}
    rides_m = [r for r in rides if r['from'].get('quay', {}).get('stationId') and 'dep' in r['from']]
    derived = (
        mk(
            'Plan',
            [
                {**r['body'], 'page': a[k]}
                for i, r, a in plan_ans
                for k in ('earlier', 'later')
                if i % 6 == 0 and a.get(k)
            ],
        )
        + mk('Departures', [{'quay': q, 'time': at(rng2, 0, 23)} for q in s2(uq, 50)])
        + mk('Due', [{'quay': q, 't': at(rng2)} for q in s2(uq, 30)])
        + mk(
            'GetTrip',
            [
                {
                    'id': tid,
                    'date': date,
                    't': (x['from']['dep'] if 'from' in x else x['dep'])
                    + rng2.choice([-3600, -300, 60, 600, 1800, 7200]),
                }
                for tid, date in s2(sorted(trips), min(150, len(trips)))
                if (x := trips[(tid, date)])
            ],
        )
        + mk(
            'Match',
            [
                {
                    'from': r['from']['quay']['stationId'],
                    'dep': r['from'].get('aimedDep', r['from']['dep']),
                    'line': r['line'].get('name', ''),
                    'number': r.get('number', ''),
                    **(
                        {'to': r['to']['quay']['stationId'], 'arr': r['to'].get('aimedArr', r['to']['arr'])}
                        if rng2.random() < 0.7 and r['to'].get('quay', {}).get('stationId') and 'arr' in r['to']
                        else {}
                    ),
                }
                for r in s2(rides_m, min(50, len(rides_m)))
            ],
        )
        + mk(
            'Identify',
            [
                {
                    'pos': v['point'],
                    't': t,
                    'line': v['line'].get('name', ''),
                    'headsign': v.get('headsign', '') if i % 4 else '',
                    **({'bearing': v['heading']} if 'heading' in v and i % 3 else {}),
                }
                for i, (t, v) in enumerate(s2(vehicles, min(50, len(vehicles))))
            ],
        )
    )
    order = 'GetMeta Search Reverse Plan PlanWalk Reach Departures Due GetTrip Vehicles Identify Match'.split()
    by_m = group_by(reqs + derived, lambda r: r['method'])
    wjsonl(args.out, [{'id': f'{m}/{i:04d}', **r} for m in order for i, r in enumerate(by_m[m], 1)], ensure_ascii=False)
    print(json.dumps({m: len(by_m[m]) for m in order if by_m[m]}), file=sys.stderr)


FAST_OPTS = {
    'walkSpeed': 1.306,
    'stairs': 'ok',
    'escalators': True,
    'wheelchair': False,
    'hills': 'normal',
    'flatterChanges': True,
    'transferMarginS': 0,
    'maxWalkMin': 20,
}
HUBS = {
    'Zürich HB',
    'Bern',
    'Basel SBB',
    'Lausanne',
    'Genève',
    'Luzern',
    'St. Gallen',
    'Lugano',
    'Chur',
    'Sion',
    'Biel/Bienne',
    'Winterthur',
    'Olten',
    'Neuchâtel',
    'Fribourg/Freiburg',
    'Bellinzona',
    'Thun',
    'Interlaken Ost',
    'Visp',
    'Locarno',
}


def cmd_fastest(args):
    km = lambda a, b: math.hypot((a['lat'] - b['lat']) * 111.2, (a['lon'] - b['lon']) * 76.0)
    first, first_arr = (
        (lambda side, nb=0: first_j(side.get('js', []), nb)),
        (lambda side, nb=0: (j := first(side, nb)) and j['arr']),
    )
    save = lambda res, path: (wjson(path + '.tmp', res, ensure_ascii=False), os.replace(path + '.tmp', path))
    options = {
        **FAST_OPTS,
        **{k: json.loads(v) for kv in (getattr(args, 'set', None) or []) for k, v in [kv.split('=', 1)]},
    }

    def ask_engine(q, at=None):
        ref, t0 = (lambda e: {'pos': pos_of(e)} if q.get('points') else {'id': e['kid']}), time.time()
        try:
            d = Engine(args.engine, agent='kante-fastest').ask(
                'Plan',
                {'from': ref(q['from']), 'to': ref(q['to']), 'time': at or zurich_ts(q['when']), 'options': options},
            )
        except KanteError as e:
            if e.code != 'INVALID_ARGUMENT':
                raise
            return {'js': [], 'err': e.message[:200]}
        return {
            'ms': d.get('tookMs'),
            'wall': time.time() - t0,
            'js': [
                {
                    'dep': j['dep'],
                    'arr': j['arr'],
                    'tr': j['transfers'],
                    'alerts': [a['text'] for a in j.get('alerts', [])],
                    'long': any(a['kind'] == 'long-walk' for a in j.get('alerts', [])),
                    'legs': [
                        f"{l['line'].get('name')} {l['from']['quay']['stationName']} {zurich_hm(l['from']['dep'])} > "
                        f"{l['to']['quay']['stationName']} {zurich_hm(l['to']['arr'])}"
                        if l['type'] == 'ride'
                        else f"  walk ({l['kind']}) {l['durationS'] / 60:.1f} min, {l['distanceM']} m"
                        for l in j['legs']
                        if l['type'] == 'ride' or l['durationS'] >= 60
                    ],
                }
                for j in d['journeys']
            ],
        }

    def ask_sbb(q):
        w, end = (
            dt.datetime.fromisoformat(q['when']),
            lambda e: f"{e['lat']:.6f},{e['lon']:.6f}" if q.get('points') else e['hid'],
        )
        url = 'https://transport.opendata.ch/v1/connections?' + urllib.parse.urlencode(
            {
                'from': end(q['from']),
                'to': end(q['to']),
                'date': w.strftime('%Y-%m-%d'),
                'time': w.strftime('%H:%M'),
                'limit': 6,
            }
        )
        with urllib.request.urlopen(
            urllib.request.Request(url, headers={'user-agent': 'kante-fastest'}), timeout=60
        ) as r:
            d = json.load(r)
        return {
            'js': [
                {
                    'dep': c['from']['departureTimestamp'],
                    'arr': c['to']['arrivalTimestamp'],
                    'tr': len(rides := [s for s in c['sections'] if s.get('journey')]) - 1,
                    'legs': [
                        f"{s['journey']['category']}{s['journey']['number']} {s['departure']['station']['name']} "
                        f"{zurich_hm(s['departure']['departureTimestamp'])} > {s['arrival']['station']['name']} "
                        f"{zurich_hm(s['arrival']['arrivalTimestamp'])}"
                        for s in rides
                    ],
                }
                for c in d.get('connections', [])
            ]
        }

    def report(path, min_diff, show_legs):
        res = rjson(path)
        pairs = [(q, first_arr(q['k']), first_arr(q['s'], zurich_ts(q['when']) - 60)) for q in res]
        both = [(q, (ka - sa) / 60) for q, ka, sa in pairs if ka is not None and sa is not None]
        later, none_k = (
            [(d, q) for q, d in both if d > min_diff],
            [q for q, ka, sa in pairs if ka is None and sa is not None],
        )
        print(
            f"{len(res)} trips, {len(both)} answered by both: the engine arrives more than {min_diff} min after SBB in {len(later)}, "
            f"more than {min_diff} min before it in {sum(d < -min_diff for _, d in both)}; no journey from the engine where SBB has one: {len(none_k)}; "
            f"none from SBB: {sum(ka is not None and sa is None for _, ka, sa in pairs)}; "
            f"from neither: {sum(ka is None and sa is None for _, ka, sa in pairs)}"
        )
        for d, q in [(None, q) for q in none_k] + sorted(later, key=lambda r: -r[0]):
            print(
                f"\n{'no journey' if d is None else f'{d:+.0f} min'}  {q['from']['name']} -> {q['to']['name']}  {q['when']}  ({q['km']} km)"
            )
            if show_legs:
                for name, side, nb in (('engine', q['k'], 0), ('SBB', q['s'], zurich_ts(q['when']) - 60)):
                    best = first(side, nb)
                    msg = (
                        f"{zurich_hm(best['dep'])} -> {zurich_hm(best['arr'])}, {best['tr']} changes"
                        if best
                        else side.get('err', 'none')
                    )
                    print('\n'.join([f'  {name}: {msg}', *('      ' + l for l in (best or {}).get('legs', []))]))

    if args.fcmd == 'sample':
        with zipfile.ZipFile(args.gtfs) as z:
            st = [
                {'kid': 'st:' + r['stop_id'], 'hid': str(d), 'name': r['stop_name'], 'lat': lat, 'lon': lon}
                for r in csv.DictReader(io.TextIOWrapper(z.open('stops.txt'), encoding='utf-8-sig'))
                if r['location_type'] == '1'
                and r['didok'].isdigit()
                and 8500000 <= (d := int(r['didok'])) < 8600000
                and 45.8 < (lat := float(r['stop_lat'])) < 47.85
                and 5.9 < (lon := float(r['stop_lon'])) < 10.5
            ]
        rnd, hubs, days = random.Random(args.seed), [s for s in st if s['name'] in HUBS], args.days.split(',')
        res = rjson(args.out) if os.path.exists(args.out) else []
        asked, draw, hours = (
            max((q.get('draw', i + 1) for i, q in enumerate(res)), default=0),
            0,
            [5, 6, 7, 8, 9, 11, 13, 15, 16, 17, 18, 19, 20, 21, 22, 23],
        )
        beside = lambda e: (
            lambda r_, th: {
                **e,
                'lat': e['lat'] + r_ * math.cos(th) / 111200,
                'lon': e['lon'] + r_ * math.sin(th) / 76000,
                'name': 'near ' + e['name'],
            }
        )(rnd.uniform(50, 600), rnd.uniform(0, 2 * math.pi))
        while len(res) < args.trips:
            kind, a = rnd.choice(['any', 'any', 'hub', 'near']), rnd.choice(st)
            b = (
                rnd.choice(st)
                if kind == 'any'
                else rnd.choice(hubs)
                if kind == 'hub'
                else rnd.choice([s for s in st if 3 < km(a, s) < 60])
            )
            a, b = (b, a) if kind == 'hub' and rnd.random() < 0.5 else (a, b)
            when = f"{rnd.choice(days)}T{rnd.choice(hours):02d}:{rnd.choice([0, 10, 20, 30, 40, 50]):02d}"
            q = {
                'kind': kind,
                'from': beside(a) if args.points else a,
                'to': beside(b) if args.points else b,
                'when': when,
                'km': round(km(a, b), 1),
                **({'points': True} if args.points else {}),
            }
            if km(a, b) < 2:
                continue
            if (draw := draw + 1) <= asked:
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
            print(
                len(res),
                q['from']['name'],
                '->',
                q['to']['name'],
                when,
                '| engine',
                ka and zurich_hm(ka),
                '| SBB',
                sa and zurich_hm(sa),
                '' if not (ka and sa) else f'{round((ka - sa) / 60):+d} min',
                flush=True,
            )
            time.sleep(1)
    elif args.fcmd == 'rerun':
        save(res := ex_map(lambda q: {**q, 'k': ask_engine(q)}, rjson(args.inp), 4), args.out)
        ms = sorted(q['k'].get('ms') or 0 for q in res)
        print(
            f"{len(res)} trips; the engine's own time: median {ms[len(ms) // 2]:.0f} ms, 90 % under {ms[int(len(ms) * 0.9)]:.0f} ms, longest {ms[-1]:.0f} ms"
        )
        report(args.out, 5, False)
    elif args.fcmd == 'report':
        report(args.inp, args.min, args.legs)
    elif args.fcmd == 'later':
        res, within = rjson(args.inp), lambda side: {'js': [j for j in side['js'] if not j.get('long')]}

        def one(q):
            t, asked = zurich_ts(q['when']), ask_engine(q)
            arr0 = first_arr(within(asked))
            return (
                None
                if arr0 is None and asked['js']
                else next(
                    (
                        (q, arr0, dh, b)
                        for dh in (2, 5, 9)
                        if (b := first(within(ask_engine(q, at=t + dh * 3600))))
                        and (arr0 is None or b['arr'] < arr0 - 60)
                    ),
                    None,
                )
            )

        bad = [r for r in ex_map(one, res, 4) if r]
        print(
            '\n'.join(
                [
                    *(
                        f"{q['from']['name']} -> {q['to']['name']} {q['when']}: first arrival {arr0 and zurich_hm(arr0)}; asked {dh} h later: "
                        f"{zurich_hm(b['dep'])} -> {zurich_hm(b['arr'])}"
                        for q, arr0, dh, b in bad
                    ),
                    f"{len(bad)} of {len(res)} trips: a later question found an earlier arrival",
                ]
            )
        )
        sys.exit(1 if bad else 0)


def cmd_regressions(args):
    A, B, failed = args.a, args.b, 0
    pt = lambda lat, lon, name: {'pos': {'lat': lat, 'lon': lon}, 'name': name}
    walk = lambda e, frm, to, prof: post_ans(e, 'PlanWalk', {'from': frm, 'to': to, 'options': PROFILES[prof]})[0]
    reach = lambda e, frm, p, lim: {
        k: v[0]
        for k, v in stops_of(
            post_ans(e, 'Reach', {'from': frm, 'options': {'maxWalkMin': lim, **PROFILES[p]}})[0]
        ).items()
    }
    plan = lambda e, frm, to, h, prof: post_ans(
        e, 'Plan', {'from': frm, 'to': to, 'time': DAY0 + h * 3600, 'options': PROFILES[prof]}, 120
    )[0]
    first = lambda w: dist_m(w['geometry'][0], w['geometry'][1], 111320) if len(w.get('geometry', [])) > 1 else None

    def case(name, ok, b_says, a_says=''):
        nonlocal failed
        failed += not ok
        print(
            f"{'ok  ' if ok else 'FAIL'}  {name}\n      branch: {b_says}"
            + (f"\n      main:   {a_says}" if a_says else '')
        )

    for prof in PROFILES:
        wa, wb = ask_both(
            A,
            B,
            'PlanWalk',
            {
                'from': pt(47.546155, 7.758926, 'street'),
                'to': pt(47.5500, 7.7630, 'address'),
                'options': PROFILES[prof],
            },
        )
        case(
            f'#16572 {prof}: starts on a way at hand (under 3 m), not a guess',
            first(wb) is not None and first(wb) < 3.0 and wb.get('approxStart') is None,
            f"first line {first(wb):.2f} m, approxStart {wb.get('approxStart')}, stepFree {wb.get('stepFree')}",
            f"first line {first(wa):.2f} m",
        )
    stop, (ra, rb) = (
        'ch:1:sloid:95021:0:22341',
        (reach(e, pt(46.194838, 6.145331, 'street'), 'normal', 10) for e in (A, B)),
    )
    case(f'#13520 normal 10 min: {stop} reached', stop in rb, f'{rb.get(stop)} s', f'{ra.get(stop)} s')
    for prof in PROFILES:
        sets = [reach(B, pt(46.750593, 7.208789, 'address'), prof, lim) for lim in LIMITS]
        lost = [s for k in range(2) for s in sets[k] if s not in sets[k + 1]]
        case(
            f'#846 {prof}: a stop reached in 5 or 10 min is reached with more time',
            not lost,
            f'{len(lost)} lost with more time: {lost[:3]}',
        )
    aa, ab = (
        min(
            (
                j['arr']
                for j in plan(
                    e, pt(46.075076, 9.0179, 'address'), pt(46.179886, 8.799636, 'address'), 8, 'wheelchair'
                ).get('journeys')
                or []
            ),
            default=None,
        )
        for e in (A, B)
    )
    case(
        '#4460 wheelchair 08:00: arrives no later than main (5 min)',
        ab is not None and (aa is None or ab <= aa + 300),
        f'first arrival {ab}',
        f'{aa}',
    )
    wo = (
        plan(B, pt(47.096772, 7.129509, 'address'), pt(47.099791, 7.131613, 'address'), 12, 'wheelchair').get(
            'walkOnly'
        )
        or {}
    )
    leg, said = (
        (wo.get('legs') or [{}])[0],
        any(a.get('kind') == 'other' and 'step-free' in a.get('text', '') for a in wo.get('alerts') or []),
    )
    case(
        '#20 wheelchair walking only: a guessed end carries the alert',
        (leg.get('approxStart') is None and leg.get('approxEnd') is None) or said or leg.get('stepFree'),
        f"approxStart {leg.get('approxStart')} approxEnd {leg.get('approxEnd')} stepFree {leg.get('stepFree')} alert {said}",
    )
    frm, to = pt(47.450808, 7.805682, 'address'), pt(47.046756, 8.301144, 'address')
    qof = lambda l: (l['from'] if l['kind'] == 'egress' else l['to']).get('quay') or {}
    bad = [
        (l['kind'], l['durationS'], wq.get('durationS'))
        for j in plan(B, frm, to, 23, 'normal').get('journeys') or []
        for l in j['legs']
        if l.get('type') == 'walk'
        and l.get('kind') in ('access', 'egress')
        and not l.get('approximate')
        and (qid := qof(l).get('sloid') or qof(l).get('id'))
        and abs(
            (wq := walk(B, *({'quay': qid}, to) if l['kind'] == 'egress' else (frm, {'quay': qid}), 'normal')).get(
                'durationS', 0
            )
            - l['durationS']
        )
        > 1
    ]
    case(
        '#4644 normal 23:00: each first and last walk takes what the same walk asked alone takes (within 1 s)',
        not bad,
        f'{len(bad)} differ: {bad[:3]}',
    )
    print(f"\n{'all passed' if not failed else f'{failed} failed'}")
    sys.exit(1 if failed else 0)


OUT_CITIES = {
    'Zürich': (47.3779, 8.5402),
    'Bern': (46.9490, 7.4391),
    'Basel': (47.5476, 7.5897),
    'Genève': (46.2102, 6.1424),
    'Lausanne': (46.5168, 6.6291),
    'Luzern': (47.0502, 8.3102),
    'Winterthur': (47.5003, 8.7237),
    'St. Gallen': (47.4233, 9.3696),
}
VARIANTS = {
    'default': {},
    'walk8': {'maxWalkMin': 8},
    'walk5': {'maxWalkMin': 5},
    'margin2': {'transferMarginS': 120},
    'walk5margin2': {'maxWalkMin': 5, 'transferMarginS': 120},
}
WEIGHTS = {
    'cold': {'open': 1.0, 'roof': 0.5, 'under': 0.25, 'indoor': 0.0},
    'rain': {'open': 1.0, 'roof': 0.1, 'under': 0.0, 'indoor': 0.0},
    'open-only': {'open': 1.0, 'roof': 1.0, 'under': 1.0, 'indoor': 0.0},
}
CLASS_PART = {'open': 'open', 'roof': 'roof', 'underground': 'under', 'indoor': 'indoor'}
REFUGE_MARGIN_S, LIVE_BUFFER_S, MISSED_WAIT_MAX_S, CATCH_S, SLACK_BUCKETS = 60, 90, 3600, 10, (0, 30, 60, 120, 240, 480)
norm_line = lambda s: ''.join(
    c for c in unicodedata.normalize('NFKD', s or '').encode('ascii', 'ignore').decode().lower() if c.isalnum()
)
station_uic = lambda sloid, fb=None: (
    str(8500000 + int(p[1].split(':')[0]))
    if len(p := (sloid or '').split('sloid:')) == 2 and p[1].split(':')[0].isdigit()
    else fb
)


@functools.lru_cache(1)
def _hops():
    spec = importlib.util.spec_from_file_location(
        'ist_daten_hops', Path(__file__).resolve().parents[3] / 'engine/tools/measure/ist_daten_hops.py'
    )
    spec.loader.exec_module(m := importlib.util.module_from_spec(spec))
    return m


def _unix(s):
    t = dt.datetime.strptime(s, '%d.%m.%Y %H:%M:%S' if s.count(':') == 2 else '%d.%m.%Y %H:%M')
    last = lambda m, h: dt.datetime(t.year, m, 31, h) - dt.timedelta(days=(dt.date(t.year, m, 31).weekday() + 1) % 7)
    return int(
        (t - dt.timedelta(hours=2 if last(3, 2) <= t < last(10, 3) else 1)).replace(tzinfo=dt.timezone.utc).timestamp()
    )


def reduce_day(args):
    cache, day, url = args
    out, raw, h = Path(cache) / f'{day}.csv.gz', Path(cache) / f'{day}_istdaten.csv', _hops()
    if out.exists():
        return day, 'cached'
    if not raw.exists():
        h.download(url, str(raw))
    n, tmp, ux = 0, str(out) + '.part', lambda s: str(_unix(s)) if (s := s.strip()) else ''
    with open(raw, encoding='utf-8-sig', newline='') as f, gzip.open(tmp, 'wt', newline='') as g:
        r = csv.reader(f, delimiter=';')
        ix, w = {c: i for i, c in enumerate(next(r))}, csv.writer(g)
        w.writerow('fahrt station line product sched_arr arr arr_real sched_dep dep dep_real cancelled extra'.split())
        for n, row in enumerate(
            (row for row in r if row[ix['BPUIC']].startswith('85') and row[ix['DURCHFAHRT_TF']] != 'true'), 1
        ):
            c = lambda k: row[ix[k]]
            w.writerow(
                [
                    c('FAHRT_BEZEICHNER'),
                    station_uic(c('SLOID'), c('BPUIC')[:7]),
                    norm_line(c('LINIEN_TEXT')),
                    c('PRODUKT_ID').strip(),
                    ux(c('ANKUNFTSZEIT')),
                    ux(c('AN_PROGNOSE')),
                    int(c('AN_PROGNOSE_STATUS') == 'REAL'),
                    ux(c('ABFAHRTSZEIT')),
                    ux(c('AB_PROGNOSE')),
                    int(c('AB_PROGNOSE_STATUS') == 'REAL'),
                    int(c('FAELLT_AUS_TF') == 'true'),
                    int(c('ZUSATZFAHRT_TF') == 'true'),
                ]
            )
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
        item = (round(lat, 6), round(lon, 6), row[ix['BDG_CATEGORY']] == 'residential')
        if (com := row[ix['COM_NAME']]) in OUT_CITIES:
            out[com]['core'].append(item)
        elif c := next((c for c, hub in OUT_CITIES.items() if 4 <= dist_km((lat, lon), hub) <= 18), None):
            out[c]['agglo'].append(item)
    return out


def sample_trips(addr, n, days, rng):
    cities, home, trips = (
        list(OUT_CITIES),
        {c: {k: [a for a in v if a[2]] for k, v in d.items()} for c, d in addr.items()},
        [],
    )
    while len(trips) < n:
        u, c = rng.random(), rng.choice(cities)
        if u < 0.60:
            kind, o, d = 'urban', rng.choice(home[c]['core']), rng.choice(addr[c]['core'])
            if dist_km(o, d) < 1.2:
                continue
        elif u < 0.85:
            kind, o, d = 'agglo', rng.choice(home[c]['agglo']), rng.choice(addr[c]['core'])
            o, d = (d, o) if rng.random() < 0.5 else (o, d)
        else:
            c2 = rng.choice([x for x in cities if x != c])
            kind, o, d, c = 'intercity', rng.choice(home[c]['core']), rng.choice(addr[c2]['core']), f'{c}-{c2}'
        day, m = rng.choice(days), rng.randint(390, 1230)
        t = dt.datetime.fromisoformat(day).replace(
            hour=m // 60, minute=m % 60, tzinfo=dt.timezone(dt.timedelta(hours=1))
        )
        trips.append(
            {
                'id': len(trips),
                'kind': kind,
                'city': c,
                'from': o[:2],
                'to': d[:2],
                'day': day,
                'time': int(t.timestamp()),
                'km': round(dist_km(o, d), 2),
            }
        )
    return trips


def walk_parts(w):
    pts, lv, parts = w.get('geometry', []), w.get('levels', []), {'open': 0.0, 'roof': 0.0, 'under': 0.0, 'indoor': 0.0}
    cover = {i: c['kind'] for c in w.get('covered', []) for i in range(c['from'], c['to'])}
    for i in range(len(pts) - 1):
        k, la, lb = (
            cover.get(i),
            (lv[i].get('level', 0) if i < len(lv) else 0),
            (lv[i + 1].get('level', 0) if i + 1 < len(lv) else 0),
        )
        key = (
            'indoor'
            if k == 'indoors'
            else 'under'
            if k == 'underpass' or (la + lb) / 2 < 0
            else 'roof'
            if k in ('arcade', 'passage')
            else 'open'
        )
        parts[key] += dist_km(pts[i], pts[i + 1]) * 1000
    return (
        {'open': round(sum(parts.values()) or w.get('distanceM', 0)), 'roof': 0, 'under': 0, 'indoor': 0}
        if w.get('approximate')
        else {k: round(v) for k, v in parts.items()}
    )


def journey_of(j):
    call = lambda c: {
        'quay': (q := c.get('quay', {})).get('id', ''),
        'station': q.get('stationId', ''),
        'name': q.get('stationName', ''),
        'level': q.get('level'),
        **{k: c.get(k) for k in ('aimedArr', 'aimedDep', 'arr', 'dep')},
    }
    return {
        'dep': j['dep'],
        'arr': j['arr'],
        'transfers': j['transfers'],
        'walkS': j['walkS'],
        'alerts': [a['kind'] for a in j.get('alerts', [])],
        'legs': [
            {
                't': 'walk',
                'kind': l['kind'],
                'dep': l['dep'],
                'arr': l['arr'],
                's': l['durationS'],
                'm': l['distanceM'],
                'approx': l.get('approximate', False),
                'parts': walk_parts(l),
                'to': (l['to'].get('quay') or {}).get('id'),
            }
            if l['type'] == 'walk'
            else {
                't': 'ride',
                'line': l['line'].get('name', ''),
                'cat': l['line'].get('category', ''),
                'mode': l['line'].get('mode', ''),
                'trip': l['tripId'],
                'date': l['serviceDate'],
                'from': call(l['from']),
                'to': call(l['to']),
                'seated': l.get('stayOnBoard', False),
                'headway': l.get('headwayS'),
            }
            for l in j['legs']
        ],
    }


def plan_trip(engine, trip):
    found, errors, base = (
        {},
        [],
        {'from': {'pos': pos_of(trip['from'])}, 'to': {'pos': pos_of(trip['to'])}, 'time': trip['time']},
    )
    for name, opts in VARIANTS.items():
        req, p = ({**base, 'options': opts} if opts else dict(base)), None
        for tag in (name, f'{name}+later') if name == 'default' else (name,):
            try:
                res = engine.ask('Plan', {**req, 'page': p} if p else req, timeout=60)
            except KanteError as e:
                errors.append(f'{name}: {e}')
                break
            for jj in (journey_of(j) for j in res.get('journeys', [])):
                sig = tuple(
                    (l['trip'], l['from']['quay'], l['to']['quay']) if l['t'] == 'ride' else (l['kind'], l['m'])
                    for l in jj['legs']
                ) + (jj['dep'],)
                found.setdefault(sig, {**jj, 'found': []})['found'].append(tag)
            if not (p := res.get('later')):
                break
    return {**trip, 'journeys': list(found.values()), 'errors': errors}


def cmd_sample(a):
    cache = Path(a.out).with_suffix('.addresses.json.gz')
    addr = rjson(cache) if cache.exists() else (wjson(cache, v := load_addresses(a.data)), v)[1]
    print({c: {k: len(v) for k, v in d.items()} for c, d in addr.items()}, file=sys.stderr)
    trips, engine = sample_trips(addr, a.trips, a.days.split(','), random.Random(a.seed)), Engine(a.engine)
    with gzip.open(a.out, 'wt') as out, cf.ThreadPoolExecutor(a.workers) as ex:
        for done, rec in enumerate(ex.map(lambda t: plan_trip(engine, t), trips), 1):
            out.write(json.dumps(rec, separators=(',', ':')) + '\n')
            if done % 200 == 0:
                print(f'{done}/{len(trips)}', file=sys.stderr, flush=True)


def load_shelter(path):
    by, refuge, order = defaultdict(Counter), {}, ['open', 'roof', 'underground', 'indoor']
    for r in csv.DictReader(open(path, encoding='utf-8')):
        by[r['sloid']][r['class']] += 1
        if r['refuge_s']:
            refuge[r['sloid']] = min(float(r['refuge_s']), refuge.get(r['sloid'], 1e9))
    return {s: max(c.items(), key=lambda kv: (kv[1], -order.index(kv[0])))[0] for s, c in by.items()}, refuge


walk_exposure = lambda l, w: (lambda secs: (sum(w[k] * v for k, v in secs.items()), secs))(
    {k: (l['s'] * v / m if (m := sum(l['parts'].values())) > 0 else 0.0) for k, v in l['parts'].items()}
)


def wait_exposure(quay, t, dep, varr, shelter, w, refuge_ok):
    out_s = max(0.0, max(0, dep - t) - (max(0, dep - max(t, varr)) if varr and varr < dep else 0))
    part, r = CLASS_PART[shelter[0].get(quay, 'open')], shelter[1].get(quay)
    e = out_s * w[part]
    return (
        min(e, 2 * r * w['open'] + REFUGE_MARGIN_S * w[part])
        if refuge_ok and r is not None and out_s >= 2 * r + REFUGE_MARGIN_S
        else e
    ), out_s


def scheduled(j, shelter, w):
    walk_e = wait_e = walk_open = 0.0
    t = j['dep']
    for l in j['legs']:
        if l['t'] == 'walk':
            e, secs = walk_exposure(l, w)
            walk_e, walk_open, t = walk_e + e, walk_open + secs['open'], l['arr']
        else:
            f_ = l['from']
            wait_e += (
                0
                if l['seated']
                else wait_exposure(f_['quay'], t, f_['aimedDep'] or f_['dep'], f_['aimedArr'], shelter, w, False)[0]
            )
            t = l['to']['aimedArr'] or l['to']['arr']
    return {'exp': walk_e + wait_e, 'walk': walk_e, 'wait': wait_e, 'walk_open_s': walk_open}


class Day:
    def __init__(self, path):
        self.calls, self.deps, self.by_minute, num = (
            defaultdict(dict),
            defaultdict(list),
            defaultdict(list),
            lambda x: int(x) if x else None,
        )
        with gzip.open(path, 'rt', newline='') as f:
            r = csv.reader(f)
            next(r)
            for fahrt, st, line, _p, sa, a, _ar, sd, d, _dr, canc, _ex in r:
                self.calls[fahrt][st] = rec = (num(sa), num(a) or num(sa), num(sd), num(d) or num(sd), canc == '1')
                if rec[2] is not None:
                    self.deps[(st, line)].append((rec[2], fahrt))
                    self.by_minute[(st, rec[2])].append((line, fahrt))
        for v in self.deps.values():
            v.sort()

    def find(self, st, line, sched_dep, to_st, sched_arr):
        cands = self.by_minute.get((st, sched_dep), [])
        for exact, fs in (
            (True, [f for ln, f in cands if ln == line]),
            (False, [f for ln, f in cands if ln.endswith(line) or line.endswith(ln)]),
            (False, [f for _, f in cands]),
        ):
            fs = [f for f in fs if to_st in self.calls[f] and (self.calls[f][to_st][0] or 0) >= sched_dep]
            if (fs := [f for f in fs if self.calls[f][to_st][0] == sched_arr] or fs) and (exact or len(fs) == 1):
                return fs[0]

    def headway(self, st, line, to_st, sched_dep):
        v = self.deps.get((st, line), [])
        return next(
            (
                sd - sched_dep
                for sd, f in v[bisect.bisect_right(v, (sched_dep, '\uffff')) :][:40]
                if sd > sched_dep and to_st in self.calls[f] and (self.calls[f][to_st][0] or 0) > sd
            ),
            None,
        )

    def next_reaching(self, st, line, to_st, t, after_sched):
        best = None
        for sd, f in self.deps.get((st, line), []):
            c = self.calls[f]
            if (
                sd >= after_sched - 1800
                and (a := c.get(st))
                and (b := c.get(to_st))
                and not a[4]
                and not b[4]
                and a[3] is not None
                and b[1] is not None
            ):
                if t <= a[3] < b[1] and (best is None or a[3] < best[0]):
                    best = (a[3], b[1], f)
                if sd > t + MISSED_WAIT_MAX_S:
                    break
        return best


def replay(j, day, shelter, w, live, to=None, replan=None, t_start=None, depth=0):
    legs, rides = j['legs'], [l for l in j['legs'] if l['t'] == 'ride']
    plan = [
        (a, b, day.find(a, norm_line(l['line']), sd, b, l['to']['aimedArr']))
        if (a := station_uic(l['from']['quay']))
        and (b := station_uic(l['to']['quay']))
        and (sd := l['from']['aimedDep']) is not None
        else None
        for l in rides
    ]
    if any(p is None or p[2] is None for p in plan):
        return None
    t = j['dep'] if t_start is None else t_start
    if (
        live
        and t_start is None
        and rides
        and legs[0]['t'] == 'walk'
        and not (first := day.calls[plan[0][2]][plan[0][0]])[4]
        and first[3] is not None
    ):
        t = max(j['dep'], first[3] - legs[0]['s'] - LIVE_BUFFER_S)
    wait_e, walk_e, out_wait, missed, held, here, ri = 0.0, 0.0, 0.0, 0, [], None, 0
    mk = lambda arr, e, wk, wt, ms, ow, rp: {
        'stranded': False,
        'arr': arr,
        'exp': e,
        'walk': wk,
        'wait': wt,
        'missed': ms,
        'out_wait_s': ow,
        'replanned': rp,
        'held': held,
    }
    for l in legs:
        if l['t'] == 'walk':
            walk_e, t, here = walk_e + walk_exposure(l, w)[0], t + l['s'], l['arr']
            continue
        (a, b, f), ri = plan[ri], ri + 1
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
            if (
                again is not None
                and (
                    rest := replay(
                        again, day, shelter, w, live, to, replan, t_start=max(t, again['dep']), depth=depth + 1
                    )
                )
                is not None
            ):
                return (
                    rest
                    if rest.get('stranded')
                    else mk(
                        rest['arr'],
                        walk_e + wait_e + rest['exp'],
                        walk_e + rest['walk'],
                        wait_e + rest['wait'],
                        missed + rest['missed'],
                        out_wait + rest['out_wait_s'],
                        1 + rest.get('replanned', 0),
                    )
                )
            if not (nxt := day.next_reaching(a, norm_line(l['line']), b, t, l['from']['aimedDep'])):
                return {'stranded': True}
            dep, arr, varr = nxt[0], nxt[1], None
        else:
            arr, varr = cb[1], (ca[1] if ca[0] is not None else None)
        e, o = wait_exposure(l['from']['quay'], t, dep, varr, shelter, w, live)
        wait_e, out_wait, t, here = wait_e + e, out_wait + o, arr, l['to']['aimedArr']
    return mk(t, walk_e + wait_e, walk_e, wait_e, missed, out_wait, 0)


bucket = lambda slack: max(i for i, b in enumerate(SLACK_BUCKETS) if slack >= b) if slack >= 0 else 0


def risk(j, shelter, w, pmiss, day=None):
    cls, rt, re_, here, first = shelter[0], 0.0, 0.0, None, True
    for l in j['legs']:
        if l['t'] == 'walk':
            here = l['arr']
            continue
        if not first and not l['seated'] and here is not None:
            p, h = pmiss[bucket(l['from']['aimedDep'] - here)], l.get('headway')
            if h is None and day is not None:
                h = day.headway(
                    station_uic(l['from']['quay']),
                    norm_line(l['line']),
                    station_uic(l['to']['quay']),
                    l['from']['aimedDep'],
                )
            h = min(h or 900, 1800)
            rt, re_ = rt + p * h, re_ + p * h * w[CLASS_PART[cls.get(l['from']['quay'], 'open')]]
        first, here = False, l['to']['aimedArr']
    return rt, re_


pick_policy = lambda trip, base, sched, wt, cap, extra=None: min(
    (j for j in trip['journeys'] if j['arr'] <= base['arr'] + cap),
    key=lambda j: round(
        j['arr']
        + (ex := extra(j) if extra else (0.0, 0.0))[0]
        + wt * (sched[id(j)]['exp'] + ex[1])
        + max(0, base['dep'] - j['dep']),
        5,
    ),
    default=None,
)
summary_stats = lambda rows, f: (
    lambda xs: {
        'n': len(xs),
        'mean': round(statistics.fmean(xs), 2) if xs else None,
        'p50': round(xs[min(len(xs) - 1, int(0.5 * (len(xs) - 1) + 0.5))], 2) if xs else float('nan'),
        'p90': round(xs[min(len(xs) - 1, int(0.9 * (len(xs) - 1) + 0.5))], 2) if xs else float('nan'),
    }
)(sorted(x for r in rows if (x := f(r)) is not None))


def cmd_analyse(a):
    rcache, asked, w, shelter = {}, [0], WEIGHTS[a.weights], load_shelter(a.shelter)

    def replan(station, to, t):
        if a.engine is None or not station:
            return None
        if (k := (station, tuple(to), t // 60)) not in rcache:
            asked[0] += 1
            st, res, _ = post(a.engine, 'Plan', {'from': {'id': station}, 'to': {'pos': pos_of(to)}, 'time': t}, 60)
            rcache[k] = min(
                [journey_of(j) for j in (res.get('journeys', []) if st == 'OK' else [])],
                key=lambda j: (j['arr'], j['transfers']),
                default=None,
            )
        return rcache[k]

    trips = [t for l in gzip.open(a.candidates, 'rt') if (t := json.loads(l))['journeys']]
    os.makedirs(a.out, exist_ok=True)
    print(f'{len(trips)} trips with journeys', file=sys.stderr)
    settings, KINDS, S, MAIN = (
        [(wt, cap) for wt in (1, 2, 4) for cap in (300, 600, 900)],
        ('urban', 'agglo', 'intercity'),
        summary_stats,
        (2, 600),
    )
    by_k, cfrac = (
        (lambda rows, k: [r for r in rows if r['kind'] == k]),
        (lambda rows, fn: frac(sum(fn(r) for r in rows), len(rows))),
    )
    m60 = lambda rows, fn: S(rows, lambda r: fn(r) / 60)
    per_trip = [
        {
            **{k: t[k] for k in ('id', 'kind', 'city', 'day', 'km')},
            'base': base,
            'sched': sched,
            'trip': t,
            'b': sched[id(base)],
            'picks': {s: pick_policy(t, base, sched, *s) for s in settings},
            'floor': min(sched[id(j)]['exp'] for j in t['journeys'] if j['arr'] <= base['arr'] + 900),
        }
        for t in trips
        if (js := [j for j in t['journeys'] if 'default' in j['found']])
        for base, sched in (
            (
                min(js, key=lambda j: (j['arr'], j['transfers'], -j['dep'])),
                {id(j): scheduled(j, shelter, w) for j in t['journeys']},
            ),
        )
    ]

    def tt_row(s):
        ch, sv = (
            [r for r in per_trip if r['picks'][s] is not r['base']],
            lambda r: (r['b']['exp'] - r['sched'][id(r['picks'][s])]['exp']) / 60,
        )
        lt = lambda r: (r['picks'][s]['arr'] - r['base']['arr']) / 60
        return {
            'w': s[0],
            'cap_min': s[1] // 60,
            'changed': frac(len(ch), len(per_trip)),
            'saved_all': S(per_trip, sv),
            'later_all': S(per_trip, lt),
            'saved_changed': S(ch, sv),
            'later_changed': S(ch, lt),
            'saved_ge2': cfrac(per_trip, lambda r: sv(r) >= 2),
            'saved_ge5': cfrac(per_trip, lambda r: sv(r) >= 5),
            'rel_saved': frac(sum(sv(r) for r in per_trip) * 60, sum(r['b']['exp'] for r in per_trip)),
            'by_kind': {
                k: {'changed': frac(len(by_k(ch, k)), len(rs)), 'saved': S(rs, sv), 'later': S(rs, lt)}
                for k in KINDS
                if (rs := by_k(per_trip, k)) or 1
            },
        }

    report = {
        'weights': a.weights,
        'trips': len(per_trip),
        'by_kind': Counter(r['kind'] for r in per_trip),
        'fastest': {
            **{
                f'{m}_min': m60(per_trip, lambda r, k=k: r['b'][k])
                for m, k in (('outside', 'exp'), ('walk', 'walk'), ('wait', 'wait'))
            },
            'duration_min': m60(per_trip, lambda r: r['base']['arr'] - r['base']['dep']),
            'share_wait': frac(sum(r['b']['wait'] for r in per_trip), sum(r['b']['exp'] for r in per_trip)),
        },
        'floor_within_15': m60(per_trip, lambda r: r['b']['exp'] - r['floor']),
        'timetable': [tt_row(s) for s in settings],
    }
    paths = {d: Path(a.istdaten) / f'{d}.csv.gz' for d in sorted({r['day'] for r in per_trip})}
    for d in (d for d, p in paths.items() if not p.exists()):
        print(f'no measured times for {d}', file=sys.stderr)
    days, tally = [d for d, p in paths.items() if p.exists()], defaultdict(lambda: [0, 0])
    for d in days:
        day = Day(paths[d])
        for slack, gone, _ in (
            h
            for r in per_trip
            if r['day'] == d
            for h in (replay(r['base'], day, shelter, w, False, r['trip']['to'], replan) or {}).get('held', [])
        ):
            b = tally[bucket(slack)]
            b[0], b[1] = b[0] + 1, b[1] + int(gone)
        print(f'{d}: fitted ({asked[0]} replans asked)', file=sys.stderr)
    pmiss, POLICIES = (
        [tally[i][1] / tally[i][0] if tally[i][0] else 0.0 for i in range(len(SLACK_BUCKETS))],
        ('fastest', 'less', 'robust'),
    )
    KEYS, replays = [p + l for p in POLICIES for l in ('', '+live')], []
    for d in days:
        day = Day(paths[d])
        for r in (r for r in per_trip if r['day'] == d):
            r['robust'] = pick_policy(
                r['trip'], r['base'], r['sched'], *MAIN, extra=lambda j: risk(j, shelter, w, pmiss, day)
            )
            replays.append(
                {
                    'id': r['id'],
                    'kind': r['kind'],
                    'base_sched': r['b']['exp'],
                    'base_arr': r['base']['arr'],
                    **{
                        f"{pol}{'+live' if live else ''}": replay(j, day, shelter, w, live, r['trip']['to'], replan)
                        for pol, j in (('fastest', r['base']), ('less', r['picks'][MAIN]), ('robust', r['robust']))
                        for live in (False, True)
                    },
                }
            )
        print(f'{d}: {len(replays)} trips replayed ({asked[0]} replans asked)', file=sys.stderr)
    rob, ok = (
        [r for r in per_trip if 'robust' in r],
        [r for r in replays if all(r[k] and not r[k]['stranded'] for k in KEYS)],
    )
    report.update(
        missed_by_slack=[
            {'from_s': b, 'changes': tally[i][0], 'missed': round(pmiss[i], 3)} for i, b in enumerate(SLACK_BUCKETS)
        ],
        timetable_robust={
            'changed': cfrac(rob, lambda r: r['robust'] is not r['base']),
            'saved': m60(rob, lambda r: r['b']['exp'] - r['sched'][id(r['robust'])]['exp']),
            'later': m60(rob, lambda r: r['robust']['arr'] - r['base']['arr']),
            'transfers': S(rob, lambda r: r['robust']['transfers'] - r['base']['transfers']),
        },
        replay={
            'trips': len(replays),
            'matched': len(ok),
            'stranded': {k: sum(bool(r[k] and r[k]['stranded']) for r in replays) for k in POLICIES},
            'planned_vs_real_fastest_outside_min': m60(ok, lambda r: r['fastest']['exp'] - r['base_sched']),
            **{
                k: {
                    **{
                        f'{m}_min': m60(ok, lambda r, k=k, f=f: r[k][f])
                        for m, f in (('outside', 'exp'), ('walk', 'walk'), ('wait', 'wait'))
                    },
                    'late_vs_fastest_plan_min': m60(ok, lambda r, k=k: r[k]['arr'] - r['base_arr']),
                    'missed_share': cfrac(ok, lambda r, k=k: bool(r[k]['missed'])),
                    'replanned_share': cfrac(ok, lambda r, k=k: bool(r[k].get('replanned'))),
                }
                for k in KEYS
            },
            **{
                name: val
                for k in KEYS[1:]
                for name, val in (
                    (f'saved_{k}', m60(ok, lambda r, k=k: r['fastest']['exp'] - r[k]['exp'])),
                    (f'saved_{k}_ge5', cfrac(ok, lambda r, k=k: r['fastest']['exp'] - r[k]['exp'] >= 300)),
                    (f'worse_{k}_ge2', cfrac(ok, lambda r, k=k: r[k]['exp'] - r['fastest']['exp'] >= 120)),
                    (f'later_{k}', m60(ok, lambda r, k=k: r[k]['arr'] - r['fastest']['arr'])),
                )
            },
            'by_kind': {
                kind: {
                    k: {
                        'outside': m60(rs, lambda r, k=k: r[k]['exp'])['mean'],
                        'later': m60(rs, lambda r, k=k: r[k]['arr'] - r['fastest']['arr'])['mean'],
                    }
                    for k in KEYS
                }
                for kind in KINDS
                if (rs := by_k(ok, kind)) or 1
            },
        },
    )
    wjson(Path(a.out) / f'report-{a.weights}.json', report, indent=1, default=str)
    with open(Path(a.out) / f'trips-{a.weights}.csv', 'w', newline='') as f:
        wr, rp, r60 = csv.writer(f), {r['id']: r for r in ok}, lambda v, d=2: round(v / 60, d)
        wr.writerow(
            'id kind city km base_min base_outside base_walk base_wait less_outside less_later floor15 '
            'real_fastest real_fastest_live real_less real_less_live real_less_live_later real_robust_live real_robust_live_later'.split()
        )
        wr.writerows(
            [
                [
                    r['id'],
                    r['kind'],
                    r['city'],
                    r['km'],
                    r60(r['base']['arr'] - r['base']['dep'], 1),
                    r60(r['b']['exp']),
                    r60(r['b']['walk']),
                    r60(r['b']['wait']),
                    r60(r['sched'][id(p := r['picks'][MAIN])]['exp']),
                    r60(p['arr'] - r['base']['arr'], 1),
                    r60(r['floor']),
                    *(
                        r60(x[k]['exp']) if (x := rp.get(r['id'])) else ''
                        for k in ('fastest', 'fastest+live', 'less', 'less+live')
                    ),
                    r60(x['less+live']['arr'] - x['fastest']['arr'], 1) if x else '',
                    r60(x['robust+live']['exp']) if x else '',
                    r60(x['robust+live']['arr'] - x['fastest']['arr'], 1) if x else '',
                ]
                for r in per_trip
            ]
        )
    print(json.dumps(report, indent=1, default=str))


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
QUOTA, MIN_M = {'road': 45, 'cross': 30, 'door': 25, 'zigzag': 20, 'control': 30}, 15.0
TILE = 'https://wmts.geo.admin.ch/1.0.0/ch.swisstopo.swissimage/default/current/3857/{z}/{x}/{y}.jpeg'
EDGE_STYLE = {
    'Crossing': ((255, 140, 0, 230), 2),
    **{k: ((255, 230, 0, 200), 1) for k in ('Footway', 'Sidewalk', 'Path', 'Pedestrian', 'Steps')},
}


def post_walk(base, w, at=None, hills=None, timeout=60):
    st, r, _ = post(
        base,
        'PlanWalk',
        {
            'from': {'pos': pos_of(w['from'])},
            'to': {'pos': pos_of(w['to'])},
            'options': {**REF_PROFILES[w['profile']], **({'hills': hills} if hills else {})},
            **({'time': at} if at is not None else {}),
        },
        timeout,
    )
    return flat_walk(r) if st == 'OK' else r


run_metrics = lambda bin_, data, items: {
    m.pop('key'): m for m in run_jsonl(bin_, 'metrics', data, rows=[{'key': k, 'geometry': g} for k, g in items if g])
}
dump_refwalks = lambda doc: (
    json.dumps({k: v for k, v in doc.items() if k != 'walks'}, ensure_ascii=False, separators=(',', ':'))[:-1]
    + ',"walks":[\n'
    + ',\n'.join(json.dumps(w, ensure_ascii=False, separators=(',', ':')) for w in doc['walks'])
    + '\n]}\n'
)


def cmd_mine(args):
    rnd, adr, walks = random.Random(args.seed), {c: [] for c in REF_CITIES}, []
    for lat, lon, row, ix in ((la, lo, r, ix) for la, lo, r, ix in iter_register(args.data) if r[ix['ADR_NUMBER']]):
        for c in (c for c, ((s, w, no, ea), _) in REF_CITIES.items() if s <= lat <= no and w <= lon <= ea):
            adr[c].append((round(lat, 6), round(lon, 6), f"{row[ix['STN_LABEL']]} {row[ix['ADR_NUMBER']]}"))
    for c, (_, station) in REF_CITIES.items():
        pool, end = adr[c], len(walks) + args.per_city
        print(f'{c}: {len(pool)} addresses', file=sys.stderr)
        while len(walks) < end and pool:
            to, fr = (
                rnd.choice(pool),
                ((station[0], station[1], 'station') if rnd.random() < 0.33 else rnd.choice(pool)),
            )
            if 200 <= (d := dist_m(fr, to)) <= 1500:
                walks.append(
                    {
                        'city': c,
                        'profile': 'stepfree' if rnd.random() < 0.3 else 'normal',
                        'from': [fr[0], fr[1]],
                        'from_name': fr[2],
                        'to': [to[0], to[1]],
                        'to_name': to[2],
                        'beeline_m': round(d),
                    }
                )
    keep = (
        'distanceM',
        'durationS',
        'approximate',
        'approxStart',
        'approxEnd',
        'door',
        'startDoor',
        'stepFree',
        'geometry',
    )
    slim = lambda r: r if 'error' in r else {k: r.get(k) for k in keep}
    for w, (a, b) in zip(walks, ex_map(lambda w: (slim(post_walk(args.a, w)), slim(post_walk(args.b, w))), walks)):
        w['a'], w['b'] = a, b
    for k, v in run_metrics(
        args.bin, args.data, [(f'{i}/{s}', (w.get(s) or {}).get('geometry')) for i, w in enumerate(walks) for s in 'ab']
    ).items():
        walks[int(k.split('/')[0])][k.split('/')[1]]['metrics'] = v
    wjson(f'{args.out}/candidates.json', walks)
    print(f'{len(walks)} candidates', file=sys.stderr)


def cmd_select(args):
    cat_of = lambda w: (
        'road'
        if (a := w['a'].get('metrics') or {}).get('sep_m', 0) >= 30
        else 'cross'
        if a.get('crossings', 0) >= 1
        else 'door'
        if (da := w['a'].get('door') or {}).get('lat') != (db := w['b'].get('door') or {}).get('lat')
        or da.get('lon') != db.get('lon')
        else 'zigzag'
        if a.get('len_m', 0) > 100 and a.get('turns', 0) * 1000 / a['len_m'] >= 12
        else 'control'
    )
    rnd, W = (
        random.Random(args.seed),
        [w for w in rjson(args.candidates) if all('error' not in w[s] and w[s].get('geometry') for s in 'ab')],
    )
    by, chosen = group_by(range(len(W)), lambda i: cat_of(W[i])), []
    for cat, n in QUOTA.items():
        rnd.shuffle(pool := by[cat])
        per_city, picked = group_by(pool, lambda i: W[i]['city']), []
        while len(picked) < n and any(per_city.values()):
            for c in sorted(per_city):
                if per_city[c] and len(picked) < n:
                    picked.append(per_city[c].pop())
        chosen += [(cat, i) for i in picked]
    out = [
        {
            'id': f'{W[i]["city"]}-{k + 1:03d}',
            'city': W[i]['city'],
            'category': cat,
            **{f: W[i][f] for f in ('profile', 'from', 'from_name', 'to', 'to_name')},
            'check': None,
        }
        for k, (cat, i) in enumerate(chosen)
    ]
    Path(args.out).write_text(
        dump_refwalks(
            {
                'data': 'OpenStreetMap Switzerland 2026-11-21 (switzerland-latest.osm.pbf), register 2026-11-24',
                'walks': out,
            }
        ),
        encoding='utf-8',
    )
    print(*(Counter(w[k] for w in out) for k in ('category', 'city', 'profile')))


_world = lambda lon, lat, z: (
    (lon + 180) / 360 * (n := 256 * 2**z),
    (0.5 - math.log((1 + (s := math.sin(math.radians(lat)))) / (1 - s)) / (4 * math.pi)) * n,
)


def _apart(g, h, tol=3.0):
    def segd(p, u, v):
        k = math.cos(math.radians(p[1])) * 111195
        px_, py_, dx, dy = (p[0] - u[0]) * k, (p[1] - u[1]) * 111195, (v[0] - u[0]) * k, (v[1] - u[1]) * 111195
        t = 0 if (L := dx * dx + dy * dy) == 0 else max(0, min(1, (px_ * dx + py_ * dy) / L))
        return math.hypot(px_ - t * dx, py_ - t * dy)

    return [
        p
        for u, v in zip(g, g[1:])
        for n in (max(1, int(math.hypot((v[0] - u[0]) * 76000, (v[1] - u[1]) * 111195) / 5)),)
        for i in range(n + 1)
        for p in ([u[0] + (v[0] - u[0]) * i / n, u[1] + (v[1] - u[1]) * i / n],)
        if all(segd(p, a, b) > tol for a, b in zip(h, h[1:]))
    ]


def _clusters(pts, size_m=200.0, keep=3):
    runs = []
    for p in pts:
        lo0, lo1, la0, la1 = bounds((runs[-1] + [p]) if runs else [p])
        runs.append([p]) if not runs or (la1 - la0) * 111195 > size_m or (lo1 - lo0) * 76000 > size_m else runs[
            -1
        ].append(p)
    return sorted([r for r in runs if len(r) >= 2], key=len, reverse=True)[:keep]


def cmd_render(args):
    from PIL import Image, ImageDraw, ImageFont

    walk_pts = lambda w, a, b: (
        [p for r in (a, b) for p in (r.get('geometry') or [])]
        + [[w['from'][1], w['from'][0]], [w['to'][1], w['to'][0]]]
    )
    near_m, out = (lambda u, v, m: abs(u[0] - v[0]) * 76000 < m and abs(u[1] - v[1]) * 111195 < m), Path(args.out)

    def tile(cache, z, x, y):
        if not (p := cache / f'{z}_{x}_{y}.jpeg').exists():
            try:
                with urllib.request.urlopen(
                    urllib.request.Request(TILE.format(z=z, x=x, y=y), headers={'User-Agent': 'kante-refwalks/0.1'}),
                    timeout=30,
                ) as r:
                    p.write_bytes(r.read())
            except Exception:
                return Image.new('RGB', (256, 256), (60, 60, 60))
        return Image.open(p).convert('RGB')

    def render_one(w, a, b, geo, cache, path, focus=None):
        lo0, lo1, la0, la1 = bounds(focus or walk_pts(w, a, b))
        m, cap = 40 / 111195, 1000 if focus else 1400
        la0, la1, lo0, lo1 = (
            la0 - m,
            la1 + m,
            lo0 - m / math.cos(math.radians(la0)),
            lo1 + m / math.cos(math.radians(la0)),
        )
        z = next(
            (
                z
                for z in range(20, 14, -1)
                if _world(lo1, la0, z)[0] - _world(lo0, la1, z)[0] <= cap
                and _world(lo1, la0, z)[1] - _world(lo0, la1, z)[1] <= cap
            ),
            14,
        )
        (x0, y0), (x1, y1) = _world(lo0, la1, z), _world(lo1, la0, z)
        tx0, ty0, tx1, ty1 = int(x0 // 256), int(y0 // 256), int(x1 // 256), int(y1 // 256)
        img = Image.new('RGB', ((tx1 - tx0 + 1) * 256, (ty1 - ty0 + 1) * 256))
        for tx, ty in ((tx, ty) for tx in range(tx0, tx1 + 1) for ty in range(ty0, ty1 + 1)):
            img.paste(tile(cache, z, tx, ty), ((tx - tx0) * 256, (ty - ty0) * 256))
        crop = img.crop((int(x0) - tx0 * 256, int(y0) - ty0 * 256, int(x1) - tx0 * 256, int(y1) - ty0 * 256))
        img = Image.blend(crop, Image.new('RGB', (int(x1) - int(x0), int(y1) - int(y0)), (0, 0, 0)), 0.25)
        d, font, white = ImageDraw.Draw(img, 'RGBA'), ImageFont.load_default(), (255, 255, 255, 255)
        px, box = (
            (lambda p: (_world(p[0], p[1], z)[0] - x0, _world(p[0], p[1], z)[1] - y0)),
            (lambda p, r: (p[0] - r, p[1] - r, p[0] + r, p[1] + r)),
        )
        for o in (o for o in geo['buildings'] if len(o) >= 3):
            d.polygon([px(p) for p in o], outline=(170, 170, 170, 200))
        for kind, road, apart_, _s, _n, g in geo['edges']:
            col, wd = (
                ((255, 0, 255, 230) if apart_ else (255, 255, 255, 200), 3 if road >= 3 else 2)
                if kind in ('Road', 'RoadBusy')
                else EDGE_STYLE.get(kind, ((160, 220, 160, 180), 1))
            )
            d.line([px(p) for p in g], fill=col, width=wd)
        for lon, lat, sig in geo['crossings']:
            d.ellipse(box(px([lon, lat]), 4), fill=(0, 255, 255, 230) if sig else (0, 230, 0, 230))
        for lon, lat, _k, _f in geo['doors']:
            d.rectangle(box(px([lon, lat]), 2), fill=(255, 255, 255, 230))
        for r, lcol, wd in ((a, (255, 40, 40, 170), 7), (b, (40, 120, 255, 190), 4)):
            if g := r.get('geometry'):
                d.line([px(p) for p in g], fill=lcol, width=wd, joint='curve')
        for r, dcol in ((a, (255, 40, 40, 255)), (b, (40, 120, 255, 255))):
            if dr := r.get('door'):
                d.ellipse(box(px([dr['lon'], dr['lat']]), 9), outline=dcol, width=3)
        for p, t in ((w['from'], 'S'), (w['to'], 'E')):
            x, y = px([p[1], p[0]])
            d.ellipse(box((x, y), 8), fill=(0, 0, 0, 220), outline=white, width=2)
            d.text((x - 3, y - 6), t, fill=white, font=font)
        d.rectangle((0, 0, img.size[0], 14), fill=(0, 0, 0, 200))
        d.text(
            (3, 1),
            f"{'DETAIL ' if focus else ''}{w['id']} {w['profile']}  A(red): {a.get('distanceM')} m {a.get('durationS')} s   "
            f"B(blue): {b.get('distanceM')} m {b.get('durationS')} s   {w['from_name']} -> {w['to_name']}",
            fill=white,
            font=font,
        )
        k = 256 * 2**z / (40075016.7 * math.cos(math.radians((la0 + la1) / 2)))
        d.line((10, img.size[1] - 12, 10 + 50 * k, img.size[1] - 12), fill=white, width=3)
        d.text((14 + 50 * k, img.size[1] - 18), '50 m', fill=white, font=font)
        img.save(path)

    S, tiles = (
        [w for w in rjson(args.set)['walks'] if not args.only or w['id'] in set(args.only.split(','))],
        out / 'tiles',
    )
    tiles.mkdir(parents=True, exist_ok=True)
    ans, m = ex_map(lambda w: (post_walk(args.a, w), post_walk(args.b, w)), S), 60 / 111195
    boxes = [
        f"{w['id']} {la0 - m} {lo0 - 1.5 * m} {la1 + m} {lo1 + 1.5 * m}"
        for w, (a, b) in zip(S, ans)
        for lo0, lo1, la0, la1 in (bounds(walk_pts(w, a, b)),)
    ]
    geos, record = {g['key']: g for g in run_jsonl(args.bin, 'geo', args.data, rows=boxes)}, {}
    for w, (a, b) in zip(S, ans):
        render_one(w, a, b, geos[w['id']], tiles, out / (w['id'] + '.png'))
        ga, gb = a.get('geometry') or [], b.get('geometry') or []
        parts, shown = ((_clusters(_apart(ga, gb)) + _clusters(_apart(gb, ga))) if ga and gb else []), []
        for run in sorted(parts, key=len, reverse=True):
            c = (sum(p[0] for p in run) / len(run), sum(p[1] for p in run) / len(run))
            if not any(near_m(c, s, 120) for s in shown):
                shown.append(c)
        focus_sets = [[p for run in parts for p in run if near_m(p, c, 150)] for c in shown[:3]]
        if (
            (w['category'] == 'door' or not focus_sets)
            and (end := ga[-8:] + gb[-8:])
            and (w['category'] == 'door' or ga != gb)
        ):
            focus_sets.append(end)
        for k, focus in enumerate(focus_sets):
            render_one(w, a, b, geos[w['id']], tiles, out / f"{w['id']}-detail{k + 1}.png", focus)
        record[w['id']] = {'a': a, 'b': b}
        print(w['id'], file=sys.stderr)
    wjson(out / 'walks.json', record)


def cmd_verdict(args):
    doc, ans = rjson(args.set), rjson(args.walks)
    V = {
        v['id']: v
        for f in sorted(glob.glob(args.verdicts + '/verdicts-*.jsonl'))
        for line in open(f, encoding='utf-8')
        if line.strip() and (v := json.loads(line))
    }
    M = run_metrics(
        args.bin, args.data, [(f'{wid}/{s}', (r[s] or {}).get('geometry')) for wid, r in ans.items() for s in 'ab']
    )
    today, n_golden, wdiff = (
        dt.date.today().isoformat(),
        0,
        lambda a, b: [[k, round(m)] for k, m in a.items() if m >= MIN_M and b.get(k, 0) < 0.3 * m],
    )
    for w, v in ((w, v) for w in doc['walks'] if (v := V.get(w['id']))):
        chk = {
            **{k: v.get(k) for k in ('verdict', 'confidence', 'issue', 'reason')},
            'checked': today,
            'how': 'by eye on SWISSIMAGE with the OpenStreetMap overlay (render.py), A = main, B = this change',
        }
        if (good := {'A': 'a', 'B': 'b'}.get(v['verdict'])) and v.get('confidence') in ('high', 'medium'):
            bad = 'b' if good == 'a' else 'a'
            mg, mb = (
                {x[0]: x[1] for x in (M.get(f"{w['id']}/{s}") or {}).get('ways', []) if x[0] != 0} for s in (good, bad)
            )
            chk['must_use'], chk['must_avoid'] = wdiff(mg, mb), wdiff(mb, mg)
            door, other = (ans[w['id']][good] or {}).get('door'), (ans[w['id']][bad] or {}).get('door')
            if door and (not other or (door['lat'], door['lon']) != (other['lat'], other['lon'])):
                chk['door'] = [door['lat'], door['lon']]
            chk['right_m'], chk['golden'] = (
                (ans[w['id']][good] or {}).get('distanceM'),
                bool(chk['must_use'] or chk['must_avoid'] or chk.get('door')),
            )
            n_golden += chk['golden']
        else:
            chk['golden'] = False
        w['check'] = chk
    Path(args.set).write_text(dump_refwalks(doc), encoding='utf-8')
    print(f'{len(V)} verdicts, {n_golden} golden walks')


def cmd_score(args):
    at, W = (zurich_ts(args.time) if args.time else None), rjson(args.set)['walks']
    R = ex_map(lambda w: post_walk(args.engine, w, at=at, hills=args.hills), W)
    M = run_metrics(args.bin, args.data, [(w['id'], r.get('geometry')) for w, r in zip(W, R)])
    tot, groups, fails, per = Counter(), defaultdict(lambda: [0, 0]), [], []

    def mark_golden(keys, w, c, why):
        for key in keys:
            groups[key][0], groups[key][1] = groups[key][0] + (not why), groups[key][1] + 1
        if why:
            fails.append(
                {
                    'id': w['id'],
                    'category': w['category'],
                    'issue': c.get('issue'),
                    'why': why,
                    'check': c.get('reason'),
                }
            )
        return not why

    for w, r in zip(W, R):
        m, c = M.get(w['id'], {}), w.get('check') or {}
        keys = [
            ('all',),
            ('category', w['category']),
            ('city', w['city']),
            ('profile', w['profile']),
            ('issue', c.get('issue')),
        ]
        if 'error' in r or not m:
            tot['errors'] += 1
            if c.get('golden'):
                mark_golden(keys, w, c, ['no answer or no line: ' + str(r.get('error', ''))])
            continue
        tot.update(
            {
                **{k: m.get(k, 0) for k in ('sep_m', 'busy_m', 'car_m', 'crossings', 'blocked', 'turns', 'len_m')},
                'walks': 1,
                'walks_sep': int(m.get('sep_m', 0) > 0),
                'walks_cross': int(m.get('crossings', 0) > 0),
                'closed_m': r.get('closedM', 0),
                'distance_m': r.get('distanceM', 0),
                'duration_s': r.get('durationS', 0),
            }
        )
        rec = {
            'id': w['id'],
            'distanceM': r.get('distanceM'),
            'durationS': r.get('durationS'),
            'sep_m': m.get('sep_m'),
            'crossings': m.get('crossings'),
        }
        if c.get('golden'):
            ways, need = dict(m.get('ways', [])), sum(v for _, v in c.get('must_use', []))
            got, bad = (
                sum(min(ways.get(k, 0), v) for k, v in c.get('must_use', [])),
                sum(ways.get(k, 0) for k, _ in c.get('must_avoid', [])),
            )
            why = (
                ([f'uses {got:.0f} of {need:.0f} m of the right ways'] if need and got < 0.7 * need else [])
                + ([f'{bad:.0f} m on ways the wrong walk took'] if bad > 15 else [])
                + (
                    ['another door']
                    if c.get('door') and (not r.get('door') or dist_m(r['door'], c['door']) > 5)
                    else []
                )
            )
            rec['golden'] = mark_golden(keys, w, c, why)
        per.append(rec)
    sgrp = sorted(groups.items(), key=lambda x: (len(x[0]), x[0]))
    res = {
        'engine': args.engine,
        'time': args.time,
        'totals': dict(tot),
        'golden': {' '.join(map(str, k)): f'{v[0]}/{v[1]}' for k, v in sgrp},
        'failures': fails,
        'walks': per,
    }
    print(
        '\n'.join(
            [
                f"golden walks passed: {groups[('all',)][0]} of {groups[('all',)][1]}",
                *(f'  {k[0]:8} {str(k[1]):12} {v[0]}/{v[1]}' for k, v in sgrp if len(k) > 1),
                f"all {tot['walks']} walks: {tot['sep_m']:.0f} m on carriageways with sidewalks drawn apart ({tot['walks_sep']} walks), "
                f"{tot['busy_m']:.0f} m on busy carriageways, {tot['car_m']:.0f} m car-only, "
                f"{tot['crossings']} busy roads walked over without a crossing ({tot['walks_cross']} walks), {tot['blocked']} crossing=no, "
                f"{tot['closed_m']} m closed; {tot['distance_m']} m, {tot['duration_s']} s, {tot['turns']} turns; {tot['errors']} errors",
            ]
        )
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
                p.add_argument(
                    k if pos or k.startswith('-') else '--' + k,
                    **({} if pos else {'required': True}),
                    **({'nargs': '+'} if pos and k == 'days' else {}),
                )
            for flag, v in opts:
                p.add_argument(
                    flag,
                    **(
                        v
                        if isinstance(v, dict)
                        else {'action': 'store_true'}
                        if isinstance(v, bool)
                        else {'type': int, 'default': v}
                        if isinstance(v, int)
                        else {'type': float, 'default': v}
                        if isinstance(v, float)
                        else ({'default': v} if v is not None else {})
                    ),
                )

    in_arg, set_arg = ('--in', {'dest': 'inp', 'required': True}), ('--set', {'action': 'append'})
    spec(
        sub,
        [
            (
                'diff',
                ('a', 'b', 'samples', 'data-a', 'data-b', 'bin', 'out'),
                [('--threads', 32), ('--only', 'reach,walks,plans,cost'), ('--main-probe', None)],
            ),
            (
                'audit',
                ('engine', 'data', 'bin'),
                [
                    ('--seed', {'type': int, 'required': True}),
                    ('--points', 5000),
                    ('--trips', 1000),
                    ('--out', None),
                    ('--threads', 32),
                    ('--timeout', 120.0),
                ],
            ),
            (
                'same',
                ('a', 'requests', 'out'),
                [
                    ('--b', None),
                    ('--threads', 1),
                    ('--repeat', 1),
                    ('--only', None),
                    ('--only-latency', False),
                    ('--ignore-build', False),
                    ('--no-ignore', False),
                ],
            ),
            ('requests', ('samples', 'engine', 'out'), [('--seed', 1)]),
            ('regressions', ('a', 'b'), []),
        ],
    )
    for pname, dest, defs in (
        (
            'fastest',
            'fcmd',
            [
                (
                    'sample',
                    ('gtfs', 'engine', 'out'),
                    [
                        ('--trips', 200),
                        ('--seed', 1),
                        ('--days', '2026-11-25,2026-11-25,2026-11-26,2026-11-28,2026-11-29'),
                        ('--points', False),
                        set_arg,
                    ],
                ),
                ('rerun', ('engine', 'out'), [in_arg, set_arg]),
                ('report', (), [in_arg, ('--min', 5), ('--legs', False)]),
                ('later', ('engine',), [in_arg, set_arg]),
            ],
        ),
        (
            'outside',
            'ocmd',
            [
                ('istdaten', ('cache', 'days'), []),
                (
                    'sample',
                    ('--data', '--days', '--out'),
                    [('--engine', 'http://127.0.0.1:18093'), ('--trips', 3000), ('--seed', 1), ('--workers', 8)],
                ),
                (
                    'analyse',
                    ('candidates', 'shelter', 'istdaten', 'out'),
                    [('--weights', {'default': 'cold', 'choices': list(WEIGHTS)}), ('--engine', None)],
                ),
            ],
        ),
        (
            'refwalks',
            'rcmd',
            [
                ('mine', ('a', 'b', 'data', 'bin', 'out'), [('--per-city', 90), ('--seed', 11)]),
                ('select', ('candidates', 'out'), [('--seed', 5)]),
                ('render', ('set', 'a', 'b', 'data', 'bin', 'out'), [('--only', '')]),
                ('verdict', ('set', 'verdicts', 'walks', 'data', 'bin'), []),
                ('score', ('set', 'engine', 'data', 'bin'), [('--out', None), ('--time', None), ('--hills', None)]),
            ],
        ),
    ):
        spec(sub.add_parser(pname).add_subparsers(dest=dest, required=True), defs)
    argv = sys.argv[1:]
    args = ap.parse_args((['diff'] + argv) if argv and argv[0].startswith('--') and '--samples' in argv else argv)
    {
        'outside': lambda a: {'istdaten': cmd_istdaten, 'sample': cmd_sample, 'analyse': cmd_analyse}[a.ocmd](a),
        'refwalks': lambda a: {
            'mine': cmd_mine,
            'select': cmd_select,
            'render': cmd_render,
            'verdict': cmd_verdict,
            'score': cmd_score,
        }[a.rcmd](a),
        'diff': cmd_diff,
        'audit': cmd_audit,
        'same': cmd_same,
        'requests': cmd_requests,
        'fastest': cmd_fastest,
        'regressions': cmd_regressions,
    }[args.cmd](args)


if __name__ == '__main__':
    main()
