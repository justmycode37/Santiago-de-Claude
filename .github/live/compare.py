"""compare.py <version 14> <the other>: what version 14 shows in a view and the other does not."""
import sys, collections, math
def read(path):
    views, v = collections.OrderedDict(), None
    for line in open(path, errors="replace"):
        q = line.rstrip("\n").split("\t")
        if q[0] == "view": v = views.setdefault(q[1], collections.defaultdict(dict)); v["whole"] = False; continue
        if v is None: 
            if q[0].startswith("trouble"): print(path, line[:300])
            continue
        k = q[0]
        if k == "done": v["done"] = q[1:]
        elif k == "rest": v["rest"][q[1]] = (q[2] == "true", int(q[3]), float(q[4]), q[5] if len(q) > 5 else "")
        elif k == "eye": v["eye"] = [float(x) for x in q[1:]]
        elif k == "land": v["land"][q[1]] = [float(x) for x in q[2:]]
        elif k == "house": v["house"][q[1]] = [float(x) for x in q[2:]]
        elif k == "stop": v["stop"][q[1]] = [float(x) for x in q[2:]]
        elif k in ("page", "span", "mouth"): v[k][q[1]] = [float(x) for x in q[2:]]
        elif k == "station": v["station"][q[1]] = float(q[2])
        elif k == "mark": v["mark"][q[1]] = 1
        elif k == "num": v["num"] = {a: float(b) for a, b in (x.split("=") for x in q[1:])}; v["whole"] = True
        elif k == "name": v["name"][tuple(q[1:])] = 1
    return views
a, b = read(sys.argv[1]), read(sys.argv[2])
both = [k for k in a if k in b and a[k]["whole"] and b[k]["whole"]]
# (the last one may still be being written)
both = both[:-1] if len(both) > 1 else both
bad = collections.defaultdict(list); sums = collections.Counter(); reach = []; took = ([], []); rests = collections.defaultdict(list); drawn = collections.defaultdict(list)
for k in both:
    x, y = a[k], b[k]
    for s, q in ((0, x), (1, y)):
        took[s].append(float(q["done"][2])); sums[f"not at rest {s}"] += q["done"][0] != "true"
    sums["views"] += 1
    for w, r in y["rest"].items():
        rests[w].append(r[2]); drawn[w].append(r[1]); sums["looks"] += 1
        if not r[0]: bad["NOT AT REST after 30 s"].append((k, w, f"{r[1]} frames", r[3]))
    # the land: coarser by a level or more, or a metre off
    for p, l in x["land"].items():
        m = y["land"].get(p); sums["land"] += 1
        if m is None: bad["land gone"].append((k, p, l)); continue
        if m[0] < l[0] - 0.5: bad["land coarser"].append((k, p, l[0], m[0], round(l[3])))
        if abs(m[2] - l[2]) > max(1.5, 1.2 * l[1]): bad["land higher or lower"].append((k, p, round(l[2], 1), round(m[2], 1), round(l[3])))
    for c, h in x["house"].items():
        reach.append((max(h[2], h[3]), h[4], c))
        if h[0] == 0: continue
        sums["cells"] += 1; sums["houses"] += int(h[0]); m = y["house"].get(c)
        if m is None: bad["houses' cell gone"].append((k, c, int(h[0]), round(h[1])))
        elif m[0] < h[0] * 0.9 - 1: bad["fewer houses"].append((k, c, int(h[0]), int(m[0])))
    for r, s in x["stop"].items():
        sums["stops"] += int(s[1]); m = y["stop"].get(r, [0, 0, math.nan, 0])
        if m[1] < s[1]: bad["stops gone"].append((k, r, f"{int(s[1])} platforms and signs", f"{int(m[1])} left"))
    for r, s in x["stop"].items(): sums["stops in the picture"] += int(s[0]); sums["stops version 14 lacks itself"] += int(s[0] - s[1])
    for r, s in y["stop"].items():
        if s[1] < s[0]: bad["stops in the picture and not there"].append((k, r, int(s[0]), int(s[1])))
    for r, l in x["station"].items():
        sums["stations"] += 1
        if r not in y["station"]: bad["station gone"].append((k, r))
    for r in x["mark"]:
        sums["landmarks"] += 1
        if r not in y["mark"]: bad["landmark gone"].append((k, r))
    for p, l in x["page"].items():
        sums["places on the ground's pages"] += 1; m = y["page"].get(p)
        if m and m[0] < l[0]: bad["ground page coarser"].append((k, p, l[0], m[0], round(l[1])))
    # (version 14 was counted before a bridge was cut at the picture's edges: no comparison)
    for p, l in (x["span"].items() if len(sys.argv) < 4 else ()):
        sums["bridges' triangles in the picture"] += int(l[0]); m = y["span"].get(p)
        if m is None: bad["bridge gone from the picture"].append((k, p, l))
        elif m[1] < l[1] * 0.99 - 5: bad["less of a bridge in the picture"].append((k, p, l, m))
        elif abs(m[2] - l[2]) > 0.3: bad["bridge at another height"].append((k, p, l, m))
    for p, l in x["mouth"].items():
        sums["tunnel mouths in the picture"] += 1; m = y["mouth"].get(p)
        if l[0] < l[1] and not (m and m[0] < m[1]): bad["land at a tunnel mouth too rough"].append((k, p, l, m))
    n, m = x["num"], y["num"]
    for w, least in (("beams", 1), ("masts", 1), ("bridges", 1), ("spans", 0.97), ("mouths", 1), ("groves", 1), ("trees", 0.95), ("names", 0.9), ("steps", 1), ("stoppieces", 1)):
        sums[w] += int(n[w])
        if m[w] < n[w] * least - (1 if w == "names" else 0): bad["fewer " + w].append((k, n[w], m[w]))
    if m["lacking"] > n["lacking"]: bad["ground pages lacking"].append((k, n["lacking"], m["lacking"]))
    if m["pages"] < n["pages"] * 0.95: bad["fewer ground pages"].append((k, n["pages"], m["pages"]))
    if y["eye"][0] > x["eye"][0] + 1.5: bad["eye lifted"].append((k, round(x["eye"][0], 1), round(y["eye"][0], 1)))
    if y["eye"][1] < x["eye"][1] - 0.5: bad["tilts less far"].append((k, x["eye"][1], y["eye"][1]))
print(f"{len(a)} and {len(b)} views, {len(both)} compared")
print(dict(sums))
for s in (0, 1):
    t = sorted(took[s]) or [0]; print(f"until at rest: median {t[len(t)//2]:.0f} ms, 9 of 10 within {t[len(t)*9//10]:.0f} ms")
for w, l in rests.items(): l.sort(); d = sorted(drawn[w]); print(f"at rest, {w}: {len(l)} looks, median {l[len(l)//2]:.0f} ms, at most {l[-1]:.0f} ms; frames median {d[len(d)//2]}, at most {d[-1]}")
if reach:
    r = sorted(set(reach)); print("houses reach out of their cell: median %.0f m, 95 of 100 %.0f m, 99 of 100 %.0f m, most %s" % (r[len(r)//2][0], r[len(r)*95//100][0], r[len(r)*99//100][0], [(round(q[0]), q[2]) for q in r[-6:]]), len({q[2] for q in r}), "cells; highest box", max(q[1] for q in r))
print("NOTHING MISSING" if not bad else "")
for k, l in sorted(bad.items()):
    print(f"\n{k}: {len(l)} in {len({q[0] for q in l})} views")
    for q in l[:60 if k in ("stops gone", "eye lifted", "tilts less far", "houses' cell gone") else 14]: print("   ", *q)
