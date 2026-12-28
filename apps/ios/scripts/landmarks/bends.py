"""How the street, the path or the track runs on behind a bridge's end: bends.json, {landmark: {"piece/end": radians it turns there in a metre, to the left}}, for the ends at which going on in
the bend of the bridge's own last metres would be beside it. `make.py` hands it to the app with the ends of the decks (`kit/ends.py`).

Usage: python apps/ios/scripts/landmarks/bends.py folder       (the one of make-bridges.py, with the lines of swissTLM3D)"""

import json, sys
import numpy as np
from kit import bridge, ends, frame as fr

sys.path.insert(0, str(fr.HERE.parent))
from swiss_lines import Lines  # noqa: E402


def follow(segments, p, d, far):
    """A line's places every metre from here on, as long as there is one; it may lie some way to the side, as a motorway's does, whose two carriageways are one line in the survey."""
    a, b = segments
    v = b - a
    long = np.hypot(*v.T)
    a, v, long = a[long > 1e-6], v[long > 1e-6], long[long > 1e-6]
    v = v / long[:, None]
    off, out = None, [p]
    for _ in range(far):
        q = p + d
        right = np.array([d[1], -d[0]])
        at = q + right * (off or 0.0)
        s = np.clip(((at - a) * v).sum(1), 0, long)
        foot = a + v * s[:, None]
        away = np.hypot(*(foot - at).T)
        same = v @ d
        away[abs(same) < 0.8] = np.inf
        k = int(np.argmin(away))
        if away[k] > (5.0 if off is None else 1.5):
            break
        if off is None:
            off = float((foot[k] - q) @ right)
        d = v[k] * np.sign(same[k])
        p = foot[k] - np.array([d[1], -d[0]]) * off
        out.append(p)
    return np.array(out)


def main(folder):
    survey = {k: Lines(folder, k) for k in ('road', 'rail')}
    tips = {k: (l.points[:, :2], np.repeat(np.arange(len(l)), l.t['counts'])) for k, l in survey.items()}
    found = {}
    for l in fr.landmarks():
        rows = ends.ends(l) if ends.spans(l) and fr.passed(l['id']) else []
        if not rows:
            continue
        F = fr.frame(l)
        pieces = {
            i: (k, bridge.Line(p))
            for i, k, _, _, p in bridge.pieces({**l, 'bridge': {'pieces': sorted({r['piece'] for r in rows})}})
        }
        near = {}
        for r in rows:
            kind, line = pieces[r['piece']]
            name = 'rail' if kind in ('rail', 'narrow', 'tram') else 'road'
            if name not in near:
                P, of = tips[name]
                m = np.array(F.to_lv95(0.0, 0.0)).ravel()[:2]
                ids = np.unique(of[(abs(P - m) < l['radius'] + 900).all(1)])
                a, b, _ = survey[name].pieces(ids)
                near[name] = [np.stack(F.from_lv95(q[:, 0], q[:, 1]), 1) for q in (a, b)]
            e = r['end']
            s = line.length * e
            p = line.at(s)[0]
            d = line.way(s) * (1 if e else -1)
            on = follow(near[name], p, d, int(max(14, 1.25 * (sum(r['deck']) - 6)))) - p
            x, left = on @ d, on @ np.array([-d[1], d[0]])
            if len(on) < 6:
                continue
            back = min(8, line.length)
            w = line.way(back if e == 0 else line.length - back) * (1 if e else -1)
            own = float(np.clip(np.arctan2(w[0] * d[1] - w[1] * d[0], w @ d) / max(4, back), -0.02, 0.02))
            bend = float(np.clip(2 * (left @ x**2) / (x**2 @ x**2), -0.15, 0.15))
            wrong = lambda k: float(abs(left - k * x**2 / 2).max())
            if wrong(own) > 0.3 and wrong(bend) < wrong(own) - 0.2:
                found.setdefault(l['id'], {})[f"{r['piece']}/{e}"] = round(bend, 3)
                print(
                    f"{l['id']:24} {r['piece']}/{e} {kind:8} {bend:+.3f}: {wrong(own):.1f} m beside it before, {wrong(bend):.1f} m now"
                )
    (fr.HERE / 'bends.json').write_text(
        '{\n' + ',\n'.join(f'"{k}": {json.dumps(v)}' for k, v in found.items()) + '\n}\n'
    )


if __name__ == '__main__':
    main(sys.argv[1])
