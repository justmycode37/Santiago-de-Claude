"""Puts fleet/*.json together into the app's `fleet.json`: which formations there are, and which run on which lines. See README.md, "Lines"."""

import json, re, sys
from itertools import product
from pathlib import Path

HERE = Path(__file__).resolve().parent
MODES = {'rail', 'tram', 'metro', 'funicular', 'rack', 'cable', 'boat', 'bus'}


def cars_of(spec, numbers, where, wrong):
    """ "sbb-ic2000/bt<" → [[number, turned]]; "x*3": three of them."""
    out = []
    for s in spec:
        m = re.fullmatch(r'([\w./-]+?)(<?)(?:\*(\d+))?', s)
        if not m or m[1] not in numbers:
            wrong.append(f'{where}: no car "{s}"')
            continue
        out += [[numbers[m[1]], 1 if m[2] else 0]] * int(m[3] or 1)
    return out


def bogies(cars, formation, gap, where):
    """Two cars share the bogie between them, or each stands on its own: both have a half of it (or one has the whole of it) or neither has, the halves meet in the middle of the joint, and no two bogies lie in one place."""
    wrong, at, end = [], 0.0, None
    for n, turned in formation:
        c = cars[n]
        rear, front = c['shared'][::-1] if turned else c['shared']
        L = c['length']
        own = sorted((at + (L - x if turned else x), base) for x, base in c['bogies'])
        if end is None and rear:
            wrong.append(f'{where}: {c["id"]} shares a bogie with nobody behind it')
        if end is not None:
            shares, last, before = end
            halves = [q for q in (shares, rear) if q]
            joint = f'{where}: between {before} and {c["id"]}'
            if sum(q[0] for q in halves) not in (0, 2):
                wrong.append(
                    f'{joint} {"only one of them has its half of the bogie" if len(halves) == 1 else "there are two bogies"}'
                )
            elif len(halves) == 2 and halves[0][2] != halves[1][2]:
                wrong.append(f'{joint} the axles of the bogie are {halves[0][2]} m and {halves[1][2]} m apart')
            elif halves and abs(sum(q[1] for q in halves) * 2 / len(halves) - gap) > 0.21:
                wrong.append(f'{joint} the bogie is not in the middle: {[q[1] for q in halves]} in {gap} m')
            if last and own and own[0][0] - last[0] < (own[0][1] + last[1]) / 2 + 0.5:
                wrong.append(f'{where}: the bogies of {before} and {c["id"]} lie in one another')
        for x, base in (own[0], own[-1]) if own else ():
            for s, e in ((rear, at), (front, at + L)):
                if s and abs(x - e) < base + 0.5:
                    wrong.append(f'{where}: {c["id"]} has a bogie of its own where it shares one')
        end = (front, own[-1] if own else None, c['id'])
        at += L + gap
    if end and end[0]:
        wrong.append(f'{where}: {end[2]} shares a bogie with nobody before it')
    return wrong


def words(x):
    return x.split() if isinstance(x, str) else list(x)


def uses(x):
    """A name, a list of names, or {name: how likely}: names, each as often as it is likely."""
    if isinstance(x, str):
        return [x]
    if isinstance(x, list):
        return x
    from math import gcd
    from functools import reduce

    # (shares like 0.15: in twentieths)
    if any(n != int(n) for n in x.values()):
        x = {k: max(1, round(n * 20 / sum(x.values()))) for k, n in x.items()}
    x = {k: int(n) for k, n in x.items()}
    g = reduce(gcd, x.values())
    return [k for k, n in x.items() for _ in range(n // g)]


def make(cars, out):
    numbers = {c['id']: i for i, c in enumerate(cars)}
    table = {'formations': {}, 'operators': {}, 'regions': {}, 'rules': []}
    wrong = []
    for f in sorted((HERE / 'fleet').glob('*.json')):
        try:
            t = json.loads(f.read_text())
        except ValueError as e:
            wrong.append(f'{f.name} is left out: {e}')
            continue
        for k in t:
            if k not in ('formations', 'operators', 'regions', 'rules', 'about'):
                wrong.append(f'{f.name}: what is "{k}"?')
        for name, q in t.get('formations', {}).items():
            q = {'cars': q} if isinstance(q, list) else q
            if name in table['formations']:
                wrong.append(f'{f.name}: {name} is there twice')
            c = cars_of(q['cars'], numbers, f'{f.name}: {name}', wrong)
            if not c:
                continue
            first, last = cars[c[0][0]]['cabs'][c[0][1]], cars[c[-1][0]]['cabs'][1 - c[-1][1]]
            wrong += bogies(cars, c, q.get('gap', 0.6), f'{f.name}: {name}')
            table['formations'][name] = {'cars': c, 'gap': q.get('gap', 0.6), 'cabs': q.get('cabs', 2 if first else 1)}
        for key, names in t.get('operators', {}).items():
            have = table['operators'].setdefault(key, [])
            have += [n for n in names if n not in have]
        for key, circles in t.get('regions', {}).items():
            table['regions'].setdefault(key, []).extend(circles)
        for r in t.get('rules', []):
            n = {}
            for k in r:
                if k not in ('op', 'mode', 'cat', 'line', 'in', 'use', 'about'):
                    wrong.append(f'{f.name}: a rule with "{k}"')
            if 'op' in r:
                n['op'] = r['op']
            for k in ('mode', 'cat', 'line', 'in'):
                if k in r:
                    n[k] = [str(q) for q in words(r[k])]
            for k in ('cat', 'line'):
                if k in n:
                    n[k] = [q.upper() for q in n[k]]
            if bad := set(n.get('mode', [])) - MODES:
                wrong.append(f'{f.name}: no such mode: {bad}')
            n['use'] = uses(r['use'])
            n['from'] = f.name
            table['rules'].append(n)
    said = {}
    for r in table['rules']:
        for key in product([r.get('op')], *(r.get(k, ['']) for k in ('mode', 'cat', 'line', 'in'))):
            if said.setdefault(key, r) is not r:
                wrong.append(f"{said[key]['from']} and {r['from']} both say what {' '.join(q for q in key if q)} is")
    owners = {}
    for key, names in table['operators'].items():
        for n in names:
            if owners.setdefault(n.strip().lower(), key) != key:
                wrong.append(f'"{n}" is of {owners[n.strip().lower()]} and of {key}')
    for r in table['rules']:
        f = r.pop('from')
        if 'op' in r and r['op'] not in table['operators']:
            wrong.append(f'{f}: no operator {r["op"]}')
        for q in r.get('in', []):
            if q not in table['regions']:
                wrong.append(f'{f}: no region {q}')
        for q in r['use']:
            if q not in table['formations']:
                wrong.append(f'{f}: no formation {q}')
    # What says more goes first: a line before a category, that before a kind of traffic.
    weight = lambda r: 8 * ('line' in r) + 4 * ('in' in r) + 2 * ('cat' in r) + ('mode' in r)
    table['rules'].sort(key=lambda r: -weight(r))
    used = {q for r in table['rules'] for q in r['use']}
    for n in sorted(set(table['formations']) - used):
        print(f'  (nobody uses {n})')
    out.write_text(json.dumps(table, ensure_ascii=False, separators=(',', ':')) + '\n')
    check(table, wrong)
    print(f"{len(table['formations'])} formations, {len(table['operators'])} operators, {len(table['rules'])} rules")
    [print('WRONG', w, file=sys.stderr) for w in wrong]
    return 1 if wrong else 0


def check(table, wrong):
    """The names of the operators against those of the timetable (operators.json, from `gtfs.py`), and how many of its trips get a vehicle of their own."""
    p = HERE / 'operators.json'
    if not p.exists():
        return
    known = json.loads(p.read_text())
    all_ = {o.lower() for m in known.values() for o in m}
    for k, names in table['operators'].items():
        for n in names:
            if n.strip().lower() not in all_:
                wrong.append(f'the timetable has no operator "{n}" ({k})')
    mine = {n.strip().lower(): k for k, names in table['operators'].items() for n in names}
    for mode, ops in known.items():
        total = sum(ops.values())
        have = sum(n for o, n in ops.items() if o.lower() in mine)
        if total:
            print(f'  {mode:10} {have / total:4.0%} of the trips have an operator here')
