"""The galleries of roads and railways for `make-tunnels.py`: a roof along the slope with one side open. swisstopo's terrain tiles have the roof as land, closed down to its open edge, sharp to a metre. From that come here
the back wall, the open edge and the roof's height; swissTLM3D has the way in it with its height."""

import collections, math
import numpy as np
from scipy.spatial import cKDTree
import swiss_mesh

# Metres along the way and across it at which the land is looked at.
ALONG, ACROSS = 4.0, np.arange(-24, 24.1, 0.5)


def chains(net):
    """The survey's galleries as long as they go: pieces of one kind that meet end to end are one line."""
    is_one = [str(b) == "Galerie" and s is not None and not i for b, s, i in zip(net.built, net.sort, net.idle)]
    left = {i for i, y in enumerate(is_one) if y}

    def on(i, end):
        """The only other gallery at an end of a line, and by which end it is met."""
        some = [(j, e) for j, e in net.at[net.ends[i][end]] if j != i and is_one[j]]
        return some[0] if len(some) == 1 and some[0][0] in left and net.sort[some[0][0]] == net.sort[i] else None

    out = []
    while left:
        i = min(left)
        left.discard(i)
        line, ids = [net.lines[i]], [i]
        for end in (1, 0):
            k, e = i, end
            while (n := on(k, e)) is not None:
                k, e = n[0], 1 - n[1]
                left.discard(k)
                ids.append(k)
                q = net.lines[k] if n[1] == 0 else net.lines[k][::-1]
                if end == 1:
                    line.append(q[1:])
                else:
                    line.insert(0, q[::-1][:-1])
        out.append((net.sort[i], np.concatenate(line), ids))
    return out


def along(q, s):
    r = np.concatenate([[0], np.cumsum(np.hypot(*np.diff(q[:, :2], axis=0).T))])
    return np.stack([np.interp(s, r, q[:, c]) for c in range(3)], -1)


def sections(some, wide, high, cache, name, outwards):
    """Every `ALONG` metres of each line: its place, what is to its right, and what the land has there."""
    out, asked = [], []
    for sort, q, ids in some:
        long = np.hypot(*np.diff(q[:, :2], axis=0).T).sum()
        if long < 6:
            continue
        s = np.linspace(0, long, max(2, int(round(long / ALONG)) + 1))
        p, d = along(q, s), along(q, np.minimum(long, s + 3))[:, :2] - along(q, np.maximum(0, s - 3))[:, :2]
        d /= np.maximum(1e-9, np.hypot(*d.T))[:, None]
        g = dict(
            sort=sort,
            line=q,
            ids=ids,
            s=s,
            p=p,
            right=np.column_stack([d[:, 1], -d[:, 0]]),
            half=wide[sort] / 2,
            high=high[sort],
            aside=outwards(ids[0]),
        )
        out.append(g)
        asked.append((p[:, None, :2] + g["right"][:, None] * ACROSS[None, :, None]).reshape(-1, 2))
    h, at = swiss_mesh.kept(cache, "strip-" + name, np.concatenate(asked)).reshape(-1, len(ACROSS)), 0
    for g in out:
        n = len(g["s"])
        g["land"] = np.where(np.abs(h[at : at + n]) > 9000, np.nan, h[at : at + n]) - g["p"][:, 2:3]
        at += n
    return out


def beside(all_):
    """Ways side by side under one roof: the longest has the gallery, the others only make it wider. Sets `low` and `up`, metres to the left and right that ways take up, and `gone` for the sections of the others."""
    p = np.concatenate([g["p"] for g in all_])
    of = np.repeat(np.arange(len(all_)), [len(g["s"]) for g in all_])
    first = np.concatenate([[0], np.cumsum([len(g["s"]) for g in all_])])
    tree = cKDTree(p[:, :2])
    # (the line itself is in it, too)
    for g in all_:
        g["low"], g["up"], g["gone"] = (
            np.full(len(g["s"]), min(g["aside"] - g["half"], -0.8)),
            np.full(len(g["s"]), max(g["aside"] + g["half"], 0.8)),
            np.zeros(len(g["s"]), bool),
        )
    for g in all_:
        g["host"], g["also"] = [None] * len(g["s"]), [[] for _ in g["s"]]
    for i in sorted(range(len(all_)), key=lambda i: -all_[i]["s"][-1]):
        g = all_[i]
        for k, near in enumerate(tree.query_ball_point(g["p"][:, :2], 13)):
            if g["gone"][k]:
                continue
            for n in near:
                j = of[n]
                o, m = all_[j], n - first[j]
                if (
                    j == i
                    or o["gone"][m]
                    or abs(o["p"][m, 2] - g["p"][k, 2]) > 1.5
                    or abs(o["right"][m] @ g["right"][k]) < 0.94
                ):
                    continue
                d = p[n, :2] - g["p"][k, :2]
                t = float(d @ g["right"][k])
                if abs(d @ np.array([-g["right"][k][1], g["right"][k][0]])) > 2.6:
                    continue
                if abs(t) < 1:
                    o["gone"][m], o["host"][m] = True, (i, k)
                    continue
                a, b = sorted((0, t))
                over = g["land"][k][(ACROSS > a) & (ACROSS < b)]
                if len(over) and np.nanmin(over) < 0.5 * g["high"]:
                    continue
                middle = t + math.copysign(o["aside"], o["aside"] * float(o["right"][m] @ g["right"][k]))
                g["low"][k], g["up"][k] = min(g["low"][k], middle - o["half"]), max(g["up"][k], middle + o["half"])
                g["also"][k].append(t)
                o["gone"][m], o["host"][m] = True, (i, k)


def looked(g):
    """What each section is: `roof` in the land or not, which sides are open (1 left, 2 right), where the edge is on both sides and how high the roof is there."""
    n = len(g["s"])
    g["open"], g["edge"], g["over"], g["is"], g["closed"], g["lift"] = (
        np.zeros(n, int),
        np.zeros((n, 2)),
        np.zeros((n, 2)),
        np.zeros(n, bool),
        np.ones(n, bool),
        np.full(n, np.nan),
    )
    for k in range(n):
        if g["gone"][k]:
            continue
        h, a, b = g["land"][k], g["low"][k], g["up"][k]
        over = h[(ACROSS >= a + 0.5) & (ACROSS <= b - 0.5)]
        if np.isnan(h).any():
            continue
        mid = float(np.median(over))
        closed = mid > 0.6 * g["high"]
        for side, (t, x) in enumerate(((-ACROSS[::-1], h[::-1]), (ACROSS, h))):
            edge = -a if side == 0 else b
            out = (t >= edge - 1.6) & (t <= edge + 6.5)
            low = np.flatnonzero(x[out] < min(2.2, 0.45 * mid) if closed else x[out] < 0.8)
            if closed and len(low) and low[0] > 0:
                # (half way down from the roof)
                i = int(np.flatnonzero(out)[low[0]])
                half = 0.5 * (x[i - 1] + x[i]) if x[i - 1] - x[i] > 1.5 else 0.5 * mid
                j = i
                while j > 1 and x[j - 1] < half:
                    j -= 1
                g["edge"][k, side] = max(edge - 0.6, t[j] - (half - x[j]) / max(1e-6, x[j - 1] - x[j]) * 0.5)
                inner = (t > g["edge"][k, side] - 2.6) & (t < g["edge"][k, side] - 0.6)
                g["over"][k, side], g["open"][k] = float(np.median(x[inner])), g["open"][k] | 1 << side
            elif not closed and len(low) > 0.7 * out.sum():
                g["edge"][k, side], g["over"][k, side], g["open"][k] = (
                    edge + 0.5,
                    g["high"] + 0.8,
                    g["open"][k] | 1 << side,
                )
            else:
                wall = (t >= edge) & (t <= edge + 1)
                g["edge"][k, side], g["over"][k, side] = (
                    edge + 0.4,
                    float(np.median(x[wall])) if closed else g["high"] + 0.8,
                )
        # Thick earth over it is a tunnel's; and nothing at all, with both sides low, the survey's word only.
        g["is"][k] = (
            g["open"][k] != 0
            and (closed or g["open"][k] != 3)
            and (not closed or g["over"][k][[s for s in (0, 1) if g["open"][k] >> s & 1]].max() < g["high"] + 5)
        )
        g["closed"][k] = closed
        # (where the land is open it says how high the way lies in it)
        if not closed and abs(mid) < 1.2:
            g["lift"][k] = mid


def runs(g):
    """Sections one after the other with the same side open, one odd one between them set right."""
    word = np.where(g["is"], g["open"], 0)
    for k in range(1, len(word) - 1):
        if word[k] != word[k - 1] and word[k - 1] == word[k + 1] and word[k - 1] and not g["gone"][k]:
            word[k] = word[k - 1]
            for x in ("edge", "over"):
                g[x][k] = (g[x][k - 1] + g[x][k + 1]) / 2
    # A section or two in between, or at the end of the line, where the land has a roof but no edge: the gallery goes on there.
    ends = [0, *(np.flatnonzero(np.diff(word)) + 1), len(word)]
    for a, b in zip(ends, ends[1:]):
        if word[a] or b - a > 2 or g["gone"][a:b].any() or not g["closed"][a:b].all():
            continue
        left, right = word[a - 1] if a else 0, word[b] if b < len(word) else 0
        if (left and right and left != right) or not (left or right) or (a and b < len(word) and not (left and right)):
            continue
        for k in range(a, b):
            near = a - 1 if left else b
            word[k] = left or right
            for x in ("edge", "over"):
                g[x][k] = g[x][near]
    ends = np.flatnonzero(np.diff(word)) + 1
    return [(int(word[a]), a, b) for a, b in zip([0, *ends], [*ends, len(word)]) if word[a] and b - a >= 3]


def calm(v, k=5):
    """Without what only one section or two have."""
    v = np.pad(v, (k // 2, k // 2), mode="edge")
    return np.median(np.lib.stride_tricks.sliding_window_view(v, k), -1)


def strips(net, cache, wide, high):
    """The galleries: `sort`, `open` (1 left, 2 right), and for each section of its line the middle of the way (east, north, height), the left edge and the right one, the roof's height over the way at both. And all the
    lines they are of, with `free`: which sections are no tunnel, as they are a gallery or as the land is open."""
    all_ = sections(chains(net), wide, high, cache, net.name, net.outwards)
    for g in all_:
        g["strip"] = np.zeros(len(g["s"]), bool)
    beside(all_)
    out, words = [], collections.Counter()
    for g in all_:
        looked(g)
        for k in range(len(g["s"])):
            words[
                "another's"
                if g["gone"][k]
                else ("roof in the land, " if g["closed"][k] else "open land, ")
                + ("none", "left", "right", "both")[g["open"][k]]
                + ("" if g["is"][k] else ", left out")
            ] += 1
        for word, a, b in runs(g):
            edge = np.column_stack([calm(g["edge"][a:b, i]) for i in (0, 1)])
            # (roofs are even: what the slope has brought down on one lies on it)
            over = np.maximum(np.column_stack([calm(g["over"][a:b, i], 9) for i in (0, 1)]), g["high"] + 0.5)
            q = np.column_stack([g["p"][a:b], edge, over])
            g["strip"][a:b] = True
            # (the others that go along in it, metres to the right)
            also = sorted(t for k in range(a, b) for t in g["also"][k])
            also = [v for v in np.split(also, np.flatnonzero(np.diff(also) > 1.2) + 1) if len(v) > 0.4 * (b - a)]
            out.append(
                dict(
                    sort=g["sort"],
                    open=word,
                    half=g["half"],
                    high=g["high"],
                    p=q[:, :3],
                    right=g["right"][a:b],
                    edge=q[:, 3:5],
                    over=q[:, 5:7],
                    of=g,
                    part=(a, b),
                    tracks=[float(np.median(v)) for v in also],
                )
            )
    for g in all_:
        g["free"] = g["strip"] | ~g["closed"]
        for k, h in enumerate(g["host"]):
            if h:
                g["strip"][k], g["free"][k] = (
                    all_[h[0]]["strip"][h[1]],
                    all_[h[0]]["strip"][h[1]] or not all_[h[0]]["closed"][h[1]],
                )
    return out, all_, words


def corners(q):
    """The sections one needs: between two of them the edges, the way and the roof go straight. `q`: left and right edge (east, north), the way beside the left one, its height, the roof over it on the left and the right."""
    v = q / np.array([0.3] * 5 + [0.25] + [0.35] * 2)
    keep, todo = {0, len(q) - 1}, [(0, len(q) - 1)]
    while todo:
        a, b = todo.pop()
        if b - a < 2:
            continue
        t = np.linspace(0, 1, b - a + 1)[1:-1, None]
        e = np.abs(v[a + 1 : b] - (v[a] + (v[b] - v[a]) * t)).max(1)
        k = int(e.argmax())
        if e[k] > 1 or b - a > 10:
            keep.add(a + 1 + k)
            todo += [(a, a + 1 + k), (a + 1 + k, b)]
    return sorted(keep)
