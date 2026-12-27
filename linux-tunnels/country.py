"""Random square kilometres along the railways: `country.py <part> <parts> <each>` prints boxes for make-walls.py; `country.py all` says how many there are."""
import importlib.util, pathlib, random, sys, numpy as np
at = pathlib.Path("ios/scripts").resolve(); sys.path[:0] = [str(at), str(at / "world-stations")]
s = importlib.util.spec_from_file_location("mw", at / "make-walls.py"); m = importlib.util.module_from_spec(s); s.loader.exec_module(m)
long = {}
for k, p in m.rails():
    if k & (m.UNDER | m.TRAM): continue
    q = m.shore_walls.stations(p[:, :2], 5.0)[0]
    c, n = np.unique((q // 1000).astype(int), axis=0, return_counts=True)
    for a, b in zip(c.tolist(), n.tolist()): long[tuple(a)] = long.get(tuple(a), 0) + b * 5
cells = sorted(c for c, n in long.items() if n >= 100)
if sys.argv[1] == "all":
    v = np.array([long[c] for c in cells]); print(len(cells), "cells,", v.sum() / 1000, "km of track; km a cell p50/90/max", np.percentile(v / 1000, [50, 90, 100]).round(1))
else:
    part, parts, each = map(int, sys.argv[1:4]); r = random.Random(7).sample(cells, parts * each)[part::parts]
    print(" ".join(f"--box {e} {n} {e + 1} {n + 1}" for e, n in r))
