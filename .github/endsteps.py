"""How far the strip behind a deck's end lies over or under the deck there, cm: endsteps.py old.json new.json"""
import sys, json, math; sys.path.insert(0, '.')
import numpy as np
from kit import bridge, ends, frame as fr
rows = {}
for name in sys.argv[1:3]:
    out = {}
    for r in json.load(open(name))['landmarks']:
        if not r.get('bridge') or not r.get('ends'): continue
        l = fr.landmark(r['id']); deck = ends.Deck(r['id']); P = {p[0]: bridge.Line(p[4]) for p in bridge.pieces({**l, 'bridge': {'pieces': ends.own(l)}})}
        for e in r['ends']:
            line = P[e['piece']]; s = line.length * e['end']; p = line.at(s)[0]; d = line.way(s) * (1 if e['end'] else -1); side = np.array([d[1], -d[0]]); on = e.get('on', 0); up = e.get('rise', [0] * 5); L, R = e['way']; xs = [-L * 0.9, -L / 2, 0, R / 2, R * 0.9] if L else [-min(0.8, e['deck'][0] / 2), 0, min(0.8, e['deck'][1] / 2)]
            us = [up[1], (up[1] + up[2]) / 2, up[2], (up[2] + up[3]) / 2, up[3]] if L else [up[1], up[2], up[3]]
            for a in (0.0, 0.02, 0.05, 0.1, 0.15, 0.2, 0.25):                       # the deck's very last line
                h, _ = deck.at(p + d * (on + a) + np.multiply.outer(xs, side), line.z(s) + up[2], 0.4)
                if a and np.isfinite(h).sum() < 2: break
                if np.isfinite(h).any() and np.nanmax(abs(h)) < 0.3: last = h
            out[f"{r['id']} {e['piece']}/{e['end']}"] = float(np.nanmax(last + up[2] - us)) * 100     # > 0: the deck's cut shows
    rows[name] = out
A, B = (rows[n] for n in sys.argv[1:3])
for n, o in ((sys.argv[1], A), (sys.argv[2], B)):
    v = np.array(list(o.values())); print(n, len(v), 'ends; the deck stands over what goes on: median %.1f cm, 90 %% %.1f, most %.1f; more than 0.5 cm at %d, more than 1 cm at %d, more than 2 cm at %d' % (np.median(v), np.percentile(v, 90), v.max(), (v > .5).sum(), (v > 1).sum(), (v > 2).sum()))
for k in sorted(B, key=lambda k: -B[k])[:14]: print('  %-44s %5.1f before, %5.1f now' % (k, A.get(k, float('nan')), B[k]))
print('only before:', sorted(set(A) - set(B)), 'only now:', sorted(set(B) - set(A)))
