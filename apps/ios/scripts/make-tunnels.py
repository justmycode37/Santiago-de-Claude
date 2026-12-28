#!/usr/bin/env python3
"""Makes `Resources/Data/Map/tunnels.bin`: the mouths of the tunnels of Switzerland for the 3D map, where each one is, how wide and how high, and how the land lies round it.

From swisstopo's swissTLM3D (`swiss_lines.py`): where a railway or a road goes from the open into a "Tunnel", a "Galerie" or an "Unterfuehrung", with its height there and on inside. Where exactly the front stands,
and how high and how wide it is, comes from swisstopo's land as the app draws it (`swiss_mesh.py`): it has a step at nearly every mouth, from the road to the top of the front, sharp to a metre.

The file is told in `write`; `TunnelFile` in the app reads it. Checked by `prove-tunnels.py`.

Usage: python apps/ios/scripts/make-tunnels.py --cache folder       (numpy, scipy; the folder is that of `make-bridges.py`, or 150 MB of lines are loaded into it; the land round the mouths is some 200 MB, asked for once)
"""

import argparse, collections, math, pathlib, struct, sys, zlib
import numpy as np
from scipy.spatial import cKDTree
import swiss_lines, swiss_mesh, tunnel_file, tunnel_galleries
from bridge_gaps import APART
from swiss_land import degrees

ROOT = pathlib.Path(__file__).resolve().parents[3]
OUT = ROOT / "apps/ios/Santiago/Resources/Data/Map/tunnels.bin"
COVERED = ["Tunnel", "Galerie", "Unterfuehrung"]
# What goes in.
RAIL, NARROW, MOTORWAY, ROAD, LANE, PATH = range(6)
# Metres one line of it takes inside, and the height that is free over it. (Usual ones: the survey has the kind of road and no width; a track's are those of the Swiss clearance, EBV O1/O2 and A.)
WIDE = {RAIL: 5.4, NARROW: 4.4, MOTORWAY: 10.0, ROAD: 8.4, LANE: 5.0, PATH: 3.0}
HIGH = {RAIL: 5.9, NARROW: 5.0, MOTORWAY: 5.6, ROAD: 5.0, LANE: 4.4, PATH: 2.8}
# The tallest of the app's own vehicles on each, and a little (`vehicles.json`: a double-deck train 4.63 m, on narrow tracks 4.02, a post bus with two decks 4.0, on a lane a coach 3.45, somebody on foot 1.9). They are drawn all the way through.
TALL = {RAIL: 4.7, NARROW: 4.1, MOTORWAY: 4.1, ROAD: 4.1, LANE: 3.6, PATH: 2.0}
# Metres before and behind the mouth, and to both sides of what goes in, at which the land is looked at.
BEFORE, BEHIND, ASIDE = 26, 44, 9
# Metres a tube may stand free before the slope takes it in.
FAR = 220
# Metres after the mouth within which the lines of two directions come together where both are in one tube (Göschenen: 392; the two boxes under Zürich's airport come together after 691).
ONE = 400


def sort_of(name, kind, means):
    if name == "rail":
        return RAIL if kind.startswith("Normal") or "mit Normal" in kind else NARROW
    return {
        "Autobahn": MOTORWAY,
        "Autostrasse": MOTORWAY,
        "10m Strasse": ROAD,
        "8m Strasse": ROAD,
        "6m Strasse": ROAD,
        "Raststaette": ROAD,
        "Ausfahrt": ROAD,
        "Einfahrt": ROAD,
        "Zufahrt": ROAD,
        "4m Strasse": LANE,
        "3m Strasse": LANE,
        "Dienstzufahrt": LANE,
        "2m Weg": PATH,
    }.get(kind)


class Net:
    """One kind of the survey's lines, as a net: which end meets which."""

    def __init__(self, cache, name):
        x = swiss_lines.Lines(cache, name)
        built, many = x.word("KUNSTBAUTE"), x.t["counts"] > 1
        self.name, covered = name, np.isin(built, COVERED) & many
        q = np.rint(x.points[:, :2] * 10).astype(np.int64)
        key = q[:, 0] << 32 | q[:, 1]
        first, last = key[x.first[:-1]], key[np.maximum(x.first[1:] - 1, 0)]
        # (only what is covered, what it leads to, and what that leads to: a hundredth of all roads)
        keep = covered
        for _ in range(2):
            ends = np.unique(np.concatenate([first[keep], last[keep]]))
            keep = many & (keep | np.isin(first, ends) | np.isin(last, ends))
        some = np.flatnonzero(keep)
        self.lines = [x[i] for i in some]
        self.built, self.kind = built[some], x.word("OBJEKTART")[some]
        self.means = x.word("VERKEHRSMI")[some] if name == "rail" else np.full(len(some), "")
        self.rope = x.word("STANDSEILB")[some] == "Wahr" if name == "rail" else np.zeros(len(some), bool)
        self.idle = x.word("AUSSER_BET")[some] == "Wahr" if name == "rail" else np.zeros(len(some), bool)
        self.divided = x.word("RICHTUNGSG")[some] == "Wahr" if name == "road" else np.zeros(len(some), bool)
        self.covered, self.id = covered[some], x.t["id"][some]
        self.sort = [sort_of(name, k, m) for k, m in zip(self.kind, self.means)]
        self.at = collections.defaultdict(list)
        for i, (a, b) in enumerate(zip(first[some], last[some])):
            self.at[a].append((i, 0))
            self.at[b].append((i, 1))
        self.ends = list(zip(first[some], last[some]))
        self.linked()

    def linked(self):
        """Pieces of a metre or two that only link the ends of others have no word for being covered: those that lead from tunnels to nothing but tunnels are in the mountain, too."""
        link, seen = self.kind == "Verbindung", set()
        for i in np.flatnonzero(link & ~self.covered):
            if i in seen:
                continue
            seen.add(i)
            group, inside, k = [i], [], 0
            while k < len(group):
                for node in self.ends[group[k]]:
                    for j, _ in self.at[node]:
                        if not link[j]:
                            inside.append(self.covered[j])
                        elif j not in seen:
                            seen.add(j)
                            group.append(j)
                k += 1
            if inside and all(inside):
                self.covered[group] = True

    def opened(self, galleries):
        """The same with the galleries as what they are (`tunnel_galleries.strips`): no tunnels. What of a line is one, or lies open, is uncovered, the rest of it a tunnel."""
        o = object.__new__(Net)
        o.__dict__.update(self.__dict__)
        for k in ("lines", "sort", "ends"):
            setattr(o, k, list(getattr(self, k)))
        more = {
            k: list(getattr(self, k)) for k in ("built", "kind", "means", "rope", "idle", "divided", "covered", "id")
        }
        gone = set()
        for g in galleries:
            if not g["free"].any():
                continue
            gone.update(g["ids"])
            cuts = np.flatnonzero(np.diff(g["free"].astype(int))) + 1
            for a, b in zip([0, *cuts], [*cuts, len(g["free"])]):
                # (a gallery ends where its last section is)
                free = bool(g["free"][a])
                s0, s1 = (g["s"][a if free or not a else a - 1], g["s"][b - 1 if free or b == len(g["s"]) else b])
                if s1 - s0 < 0.5:
                    continue
                r = run_of(g["line"])
                q = np.concatenate(
                    [
                        along(g["line"], s0)[None],
                        g["line"][(r > s0 + 0.05) & (r < s1 - 0.05)],
                        along(g["line"], s1)[None],
                    ]
                )
                i = g["ids"][0]
                for k in more:
                    more[k].append(more[k][i])
                more["covered"][-1], more["built"][-1] = (
                    not free,
                    "Strip" if free and g["strip"][a:b].any() else "Offen" if free else "Galerie",
                )
                o.lines.append(q)
                o.sort.append(g["sort"])
                key = np.rint(q[[0, -1], :2] * 10).astype(np.int64)
                o.ends.append(tuple(key[:, 0] << 32 | key[:, 1]))
        for k in more:
            setattr(o, k, np.array(more[k]))
        o.at = collections.defaultdict(list)
        for i, (a, b) in enumerate(o.ends):
            if i not in gone:
                o.at[a].append((i, 0))
                o.at[b].append((i, 1))
        o.gone = gone
        return o

    def way(self, i, end, long, covered):
        """The points from an end of a line on through it and what goes on straight behind it, as long as that is covered (or is not), up to so many metres; and what it ends at: "far", "open", "covered" or "dead"."""
        out, run, seen = [], 0.0, {i}
        while True:
            q = self.lines[i] if end == 0 else self.lines[i][::-1]
            out.extend(q if not out else q[1:])
            run += float(np.hypot(*np.diff(q[:, :2], axis=0).T).sum())
            if run >= long:
                return np.array(out), "far"
            node, d = self.ends[i][1 - end], q[-1, :2] - q[max(0, len(q) - 3), :2]
            best, others = None, False
            for j, e in self.at[node]:
                if j in seen:
                    continue
                if self.covered[j] != covered:
                    others = True
                    continue
                r = self.lines[j] if e == 0 else self.lines[j][::-1]
                v = r[min(len(r) - 1, 2), :2] - r[0, :2]
                c = float(d @ v) / max(1e-9, math.hypot(*d) * math.hypot(*v))
                if c > (best[0] if best else 0.5):
                    best = c, j, e
            if best is None:
                return np.array(out), ("open" if covered else "covered") if others else "dead"
            _, i, end = best
            seen.add(i)

    def through(self, i, end):
        """The points from an end of a covered line to where it comes out again, the straightest way that does: others may end in the mountain. None: none does."""
        todo, came, short = [(i, end, None, None)], {}, lambda q: run_of(q)[-1] < 15
        while todo:
            i, end, last, d = todo.pop()
            if i in came:
                continue
            came[i] = end, last
            q = self.lines[i][:: 1 - 2 * end]
            # (where two tubes become one, some metres across link them: they say nothing of where it goes)
            if d is None or not short(q):
                d = q[-1, :2] - q[max(0, len(q) - 3), :2]
            best, others = [], False
            for j, e in self.at[self.ends[i][1 - end]]:
                if j == i:
                    continue
                if not self.covered[j]:
                    others = True
                    continue
                r = self.lines[j][:: 1 - 2 * e]
                v = r[min(len(r) - 1, 2), :2] - r[0, :2]
                c = float(d @ v) / max(1e-9, math.hypot(*d) * math.hypot(*v))
                if c > 0.5 or short(r):
                    best.append((c, j, e))
            todo += [(j, e, i, d) for _, j, e in sorted(best, key=lambda x: x[0])]
            if best or not others:
                continue
            out = []
            while i is not None:
                end, last = came[i]
                out.append(self.lines[i][:: 1 - 2 * end])
                i = last
            return np.concatenate([out[-1][:1]] + [q[1:] for q in out[::-1]])
        return None

    def outwards(self, i):
        """How far the middle of what goes on line `i` lies beside it, metres to the right of the line as it is drawn: where the survey has one line for each direction it is the left edge of that carriageway, drawn as one drives."""
        return APART.get(str(self.kind[i]), 0.0) if self.divided[i] else 0.0

    def mouths(self):
        """Where a way goes from the open under something: the way in and the way out from there."""
        out = []
        for node, there in self.at.items():
            inside, outside = [x for x in there if self.covered[x[0]]], [x for x in there if not self.covered[x[0]]]
            if not inside or not outside:
                continue
            for i, e in inside:
                if self.sort[i] is None or self.idle[i]:
                    continue
                way, end = self.way(i, e, FAR + 20, True)
                # (what the way goes on into outside: the straightest)
                d = along(way, 6)[:2] - way[0, :2]
                best = max(
                    outside, key=lambda x: -float(d @ (along(self.lines[x[0]][:: 1 - 2 * x[1]], 6)[:2] - way[0, :2]))
                )
                before, stop = self.way(*best, 40, False)
                out.append(
                    dict(
                        sort=self.sort[i],
                        built=str(self.built[i]),
                        start=(i, e),
                        way=way,
                        end=end,
                        before=before,
                        free=run_of(before)[-1] if stop == "covered" else math.inf,
                        id=int(self.id[i]),
                        rope=bool(self.rope[i]),
                        tram=str(self.means[i]) in ("Tram", "Metro"),
                        strip=str(self.built[best[0]]) == "Strip",
                        bridge="Bruecke" in str(self.built[best[0]]) and "Unter" not in str(self.built[best[0]]),
                    )
                )
        # (metres to the right of who goes in)
        for m in out:
            m["aside"] = self.outwards(m["start"][0]) * (1 - 2 * m["start"][1])
        # (where a line for one direction ends in the mountain and one for both goes on)
        ends = []
        for there in self.at.values():
            some = [x for x in there if self.covered[x[0]]]
            if len(some) < 2 or all(self.divided[i] for i, _ in some):
                continue
            away = [
                (self.lines[i][-e], along(self.lines[i][:: 1 - 2 * e], 4)[:2] - self.lines[i][-e][:2])
                for i, e in some
                if self.divided[i]
            ]
            ends += [p for p, d in away if not any(d @ v < -0.5 * math.hypot(*d) * math.hypot(*v) for _, v in away)]
        tree = cKDTree(np.array(ends)) if ends else None
        for m in out:
            m["joins"] = None
            if not m["aside"] or tree is None:
                continue
            q, _ = self.way(*m["start"], ONE, True)
            q = q[run_of(q) < ONE]
            k = np.flatnonzero(tree.query(q)[0] < 0.3)
            if len(k):
                m["joins"] = q[k[0]]
        return out


def run_of(q):
    return np.concatenate([[0], np.cumsum(np.hypot(*np.diff(q[:, :2], axis=0).T))])


def along(q, s):
    """The place(s) so many metres along a line; beyond its end straight on."""
    r, s = run_of(q), np.asarray(s, float)
    p = np.stack([np.interp(s, r, q[:, c]) for c in range(3)], -1)
    over = np.maximum(0, s - r[-1])
    if np.any(over > 0) and r[-1] > 0:
        k = max(0, int(np.searchsorted(r, r[-1] - 6)) - 1)
        p = p + over[..., None] * (q[-1] - q[k]) / max(1e-6, r[-1] - r[k])
    return p


def fronts(all_):
    """Mouths side by side that share one front: tracks of one tube, two tubes of a motorway, a road and its pavement."""
    for m in all_:
        d = along(m["way"], 7)[:2] - along(m["before"], 5)[:2]
        m["d"], m["p"] = d / max(1e-9, math.hypot(*d)), m["way"][0]
    p = np.array([m["p"] for m in all_])
    tree, group = cKDTree(p[:, :2]), list(range(len(all_)))

    def root(i):
        while group[i] != i:
            i = group[i]
        return i

    for i, j in tree.query_pairs(34):
        a, b = all_[i], all_[j]
        if a["d"] @ b["d"] < 0.93 or abs(a["p"][2] - b["p"][2]) > 1.6:
            continue
        d = a["d"] + b["d"]
        d /= math.hypot(*d)
        v = b["p"][:2] - a["p"][:2]
        beside, ahead = abs(v[0] * d[1] - v[1] * d[0]), abs(v @ d)
        room = beside - (WIDE[a["sort"]] + WIDE[b["sort"]]) / 2
        if ahead < (2.5 if PATH in (a["sort"], b["sort"]) else 7 if room < 1 else 5) and room < 6:
            group[root(i)] = root(j)
    out = collections.defaultdict(list)
    for i in range(len(all_)):
        out[root(i)].append(all_[i])
    return list(out.values())


def frame(group):
    """The front's place and direction: in the middle of its mouths, looking in; `right` is to the right of who goes in."""
    d = sum(m["d"] for m in group)
    d = d / math.hypot(*d)
    right = np.array([d[1], -d[0]])
    p = np.mean([m["p"] for m in group], 0)
    for m in group:
        m["t"], m["s"] = float((m["p"][:2] - p[:2]) @ right), float((m["p"][:2] - p[:2]) @ d)
    group.sort(key=lambda m: m["t"])
    # (the middle of what goes in, not of the lines)
    for m in group:
        m["go"] = m["t"] + m["aside"]
    low, high = min(m["go"] - WIDE[m["sort"]] / 2 for m in group), max(m["go"] + WIDE[m["sort"]] / 2 for m in group)
    shift = (low + high) / 2
    for m in group:
        m["t"] -= shift
        m["go"] -= shift
    return dict(p=np.array([*(p[:2] + right * shift), p[2]]), d=d, right=right, half=(high - low) / 2, mouths=group)


def patches(some):
    """Of each front the places at which the land is asked for, every metre: along the way in (`S`), and to both sides."""
    S, out = np.arange(-BEFORE, BEHIND + 1.0), []
    for f in some:
        T = np.arange(-math.ceil(f["half"] + ASIDE), math.ceil(f["half"] + ASIDE) + 1.0)
        f["S"], f["T"] = S, T
        # (along the way itself, which may bend)
        m = f["mouths"][len(f["mouths"]) // 2]
        inside, outside = along(m["way"], np.maximum(0, S)), along(m["before"], np.maximum(0, -S))
        line = np.where((S >= 0)[:, None], inside, outside)
        f["z"] = line[:, 2]
        side = m["t"]
        t = np.gradient(line[:, :2], axis=0)
        t /= np.maximum(1e-9, np.hypot(*t.T))[:, None]
        r = np.column_stack([t[:, 1], -t[:, 0]])
        f["line"], f["across"] = line, r
        out.append((line[:, None, :2] + r[:, None] * (T[None, :, None] - side)).reshape(-1, 2))
    return out


def measured(cache, some, name):
    """`land` of each front: metres the land lies over the road or the rails, by `S` and `T`."""
    asked = patches(some)
    h, at = swiss_mesh.kept(cache, name, np.concatenate(asked)), 0
    for f, a in zip(some, asked):
        g = h[at : at + len(a)].reshape(len(f["S"]), len(f["T"]))
        at += len(a)
        f["land"] = np.where(np.abs(g) > 9000, np.nan, g) - f["z"][:, None]


def beyond(cache, some, name):
    """Of the fronts whose tube stands free for more than `BEHIND`: `over`, the land over the road at the front, along the way in from there on."""
    s = np.arange(BEHIND, FAR, 2.0)
    asked = []
    for f in some:
        m = f["mouths"][len(f["mouths"]) // 2]
        p, q = along(m["way"], s), along(m["way"], s + 1)[:, :2] - along(m["way"], s - 1)[:, :2]
        q /= np.maximum(1e-9, np.hypot(*q.T))[:, None]
        f["far"] = p[:, 2]
        asked.append(
            (
                p[:, None, :2]
                + np.column_stack([q[:, 1], -q[:, 0]])[:, None] * np.linspace(-1, 1, 5)[None, :, None] * f["half"]
            ).reshape(-1, 2)
        )
    h, i = swiss_mesh.kept(cache, "far-" + name, np.concatenate(asked)).reshape(-1, 5), 0
    for f in some:
        f["over"] = s, np.nanmedian(np.where(np.abs(h[i : i + len(s)]) > 9000, np.nan, h[i : i + len(s)]), 1) - f["far"]
        i += len(s)


def later(cache, some, name):
    """Of the fronts with no step in the land at the survey's mouth: those where the land stays open over the survey's tunnel and steps up only further in (up to `FAR` metres) begin there. (One in cut-and-cover that is not yet covered, or
    a mouth the survey has too far out.) As groups of mouths, moved."""
    s, asked = np.arange(0, FAR, 1.0), []
    for f in some:
        m = f["mouths"][len(f["mouths"]) // 2]
        p, q = along(m["way"], s), along(m["way"], s + 1)[:, :2] - along(m["way"], np.maximum(0, s - 1))[:, :2]
        q /= np.maximum(1e-9, np.hypot(*q.T))[:, None]
        f["far"] = p[:, 2]
        asked.append(
            (
                p[:, None, :2]
                + np.column_stack([q[:, 1], -q[:, 0]])[:, None]
                * (np.linspace(-1, 1, 5)[None, :, None] * (f["half"] - 0.5) - m["t"])
            ).reshape(-1, 2)
        )
    h, i, out = swiss_mesh.kept(cache, "later-" + name, np.concatenate(asked)).reshape(-1, 5), 0, []
    for f in some:
        up = np.nan_to_num(
            np.median(np.where(np.abs(h[i : i + len(s)]) > 9000, np.nan, h[i : i + len(s)]), 1) - f["far"], nan=-99
        )
        i += len(s)
        high = 0.55 * max(HIGH[m["sort"]] for m in f["mouths"])
        step = [k for k in range(8, len(s) - 5) if up[k] >= high and up[k - 2] < 2 and up[k : k + 5].min() >= high]
        # (open all the way up to there, and the tunnel is not over before)
        if not step or np.nanmax(np.abs(up[: step[0] - 1])) > 2.2:
            continue
        k = float(s[step[0]] - 1)
        if any(run_of(m["way"])[-1] < k + 15 for m in f["mouths"]):
            continue
        group = []
        for m in f["mouths"]:
            run = run_of(m["way"])
            cut, inner = along(m["way"], k)[None], m["way"][run > k + 0.05]
            group.append(
                dict(
                    m,
                    way=np.concatenate([cut, inner]),
                    before=np.concatenate([cut, m["way"][run < k - 0.05][::-1], m["before"][1:]]),
                )
            )
        for m in group:
            m["free"] += k
            d = along(m["way"], 7)[:2] - along(m["before"], 5)[:2]
            m["d"], m["p"], m["moved"] = d / max(1e-9, math.hypot(*d)), m["way"][0], k
        out.append((f, group))
    return out


def at(f, s, t, above=False):
    """The land at places of a front's own net: metres over the road there, or over the road at the front (`above`)."""
    s, t = np.broadcast_arrays(np.asarray(s, float), np.asarray(t, float))
    g, x, y = f["land"], np.clip(s - f["S"][0], 0, len(f["S"]) - 1.001), np.clip(t - f["T"][0], 0, len(f["T"]) - 1.001)
    i, j = x.astype(int), y.astype(int)
    x, y = x - i, y - j
    h = (g[i, j] * (1 - x) + g[i + 1, j] * x) * (1 - y) + (g[i, j + 1] * (1 - x) + g[i + 1, j + 1] * x) * y
    return h + np.interp(s, f["S"], f["z"]) - f["z0"] if above else h


def edge(f):
    """Where the land steps up over what goes in, as a line: metres along the way in at the middle, and more for each metre to the right; and how far beside the survey's line the opening lies. None: it does not."""
    S, T, g = f["S"], f["T"], f["land"]
    high, best = 0.55 * f.get("known", f["high"]), None
    h = np.where(np.isnan(g), -99.0, g)
    low = np.min([h[k : len(S) - 5 + k] for k in range(5)], 0)
    # (over it, and not only a wall beside it: for the next four metres, too)
    up = (h[2:-5] >= high) & (h[1:-6] < high) & (low[2:] > 0.55 * high)
    # What steps up before the open piece of the way begins is the cover before this one; and where the survey has none there, but the land steps up, falls to the way again and steps up at the survey's mouth, too, it is a bridge before it.
    begin, middle = (
        max(m["s"] - m["free"] for m in f["mouths"]),
        np.nanmedian(np.where(np.isnan(g), -99.0, g)[:, np.abs(T) <= 1.5], 1),
    )
    steps = [k for k in range(1, len(S) - 5) if middle[k] >= high > middle[k - 1] and middle[k : k + 4].min() >= high]
    near = min(steps, key=lambda k: abs(S[k]), default=0)
    if near and abs(S[near]) <= 5:
        # (the open piece right before the mouth: there may be more than one, as between teeth of rock)
        free = steps[0] + np.flatnonzero(middle[steps[0] : near] < 1.2)
        runs = [r for r in np.split(free, np.flatnonzero(np.diff(free) > 1) + 1) if len(r) > 1]
        if runs:
            begin = max(begin, S[runs[-1][0]])
    up &= (S[1:-6] > begin - 1)[:, None]
    first = up.argmax(0)
    j = np.arange(len(T))
    foot = np.where(
        up[first, j],
        S[1 + first] + (high - h[1 + first, j]) / np.maximum(1e-6, h[2 + first, j] - h[1 + first, j]),
        np.nan,
    )
    # (the survey's line may be metres beside the middle of the road: the opening goes where the land is open before it and closed behind)
    for shift in (0, 1, -1, 2, -2, 3, -3, 4, -4):
        some = np.abs(T - shift) <= max(1.6, f["half"] - 0.4)
        share = np.isfinite(foot[some]).mean()
        if share > (best[0] if best else 0.64) + 0.08:
            best = share, shift, some
        if best and best[0] > 0.9:
            break
    if best is None:
        return None
    _, shift, some = best
    some &= np.isfinite(foot)
    t, s = T[some] - shift, foot[some]
    if len(t) < 2:
        return None
    # (the middle of all slopes between two: a tree or a niche moves it little)
    i, j = np.triu_indices(len(t), 1)
    far = np.abs(t[j] - t[i]) > 1.5
    b = float(np.median((s[j] - s[i])[far] / (t[j] - t[i])[far])) if far.any() else 0.0
    rough = lambda b: float(np.percentile(np.abs(s - b * t - np.median(s - b * t)), 80))
    # (askew only where the land says so clearly: two tubes one behind the other, or a niche, are no slanting front)
    if abs(b) < 0.08 or abs(b) > 1.9 or not (rough(b) < 0.8 or rough(b) < 0.35 * rough(0)):
        b = 0.0
    off = np.sort(s - b * t)
    a, f["rough"] = float(np.median(off)), rough(b)
    if f["rough"] > 1.2:
        # Where it steps up in two places: the first of them that is a good part of the opening.
        n = [(np.abs(off - x) < 1.2).mean() for x in off]
        a = float(next(x for x, k in zip(off, n) if k >= min(0.4, max(n))))
        a = float(np.median(off[np.abs(off - a) < 1.2]))
    # (the front stands before what steps up within its opening, by half a metre)
    return max(a - 2.0, float(np.percentile(off, 15))) - 0.5, b, shift


def fit(f):
    """The front in the land: where it stands and which way it looks, how far it reaches and how high, what is to go before it and to be filled up behind."""
    f["high"] = f.get("clear") or max(HIGH[m["sort"]] for m in f["mouths"])
    f["z0"] = 0.0
    e = edge(f)
    if e is None:
        return "no step"
    a, b, shift = e
    turn = math.atan(b)
    c, k = math.cos(turn), math.sin(turn)
    f["a"], f["turn"], f["shift"] = a, turn, shift
    half = f["half"]
    # The floor is the land right before the front: the road is painted on that.
    inner = np.linspace(-half + 0.5, half - 0.5, 7)
    lie = at(f, a + inner * b - np.arange(1.5, 9, 1.5)[:, None], shift + inner)
    lift = float(np.nanmedian(lie))
    if abs(lift) > 0.8:
        # (hardly a road lies that far from the survey's: the land is open for some metres only, before the next cover, or soon falls away. The road is what lies right before the front as high as the survey has it, if there is enough of that)
        near = at(f, a + inner * b - np.arange(0, 3.1, 0.5)[:, None], shift + inner)
        road = np.abs(near[3:]) <= 0.5
        if road.mean() >= 0.4:
            lift = float(np.median(near[3:][road]))
        # (or it climbs away at once: then its lowest place there)
        elif lift > 0:
            lift = min(lift, max(0.0, float(np.nanmedian(near, 1).min())))
    # Over a bridge a road comes as high as the survey has it, like the bridge's deck: the land below says nothing about it.
    if any(m["bridge"] for m in f["mouths"]):
        lift = max(lift, 0.0)
    f["lift"] = max(-1.0, min(1.0, lift))
    f["z0"] = float(np.interp(a, f["S"], f["z"])) + f["lift"]
    # From metres along the front (to the right) and behind it to the land's net.
    place = lambda v, w: (a + np.asarray(v) * k + np.asarray(w) * c, shift + np.asarray(v) * c - np.asarray(w) * k)
    land = lambda v, w: at(f, *place(v, w), above=True)
    f["place"], f["wide"] = place, half / c
    half /= c
    inner = np.linspace(-half, half, 9)
    behind = np.nanmedian(land(inner, np.arange(0, 12.1, 0.5)[:, None]), 1)
    # The top of the front: the land right behind it. Where that goes on up as a face of rock nobody has measured how much of it is wall: a usual one.
    top = float(np.nanmedian(land(inner, np.array([2.0, 2.5, 3.0])[:, None])))
    f["rock"] = top
    small = all(m["sort"] == PATH for m in f["mouths"])
    top = (
        max(top + 0.3, f["high"] + 0.9)
        if top + 0.3 <= f["high"] + (2.5 if small else 4.5)
        else f["high"] + (0.9 if small else 2.0)
    )
    f["deep"] = 1.0
    full = np.flatnonzero(behind >= top - 0.6)
    if not len(full):
        # (little earth over it)
        top = f["high"] + 0.6
        full = np.flatnonzero(behind >= top - 0.9)
    if not len(full):
        # The tube stands free before the slope that takes it in.
        w = np.arange(1, 42.0)
        over = np.nanmedian(
            at(f, f["a"] + w[:, None], shift + np.linspace(-half, half, 7) * c, above=True)
            - (np.interp(f["a"] + w, f["S"], f["z"]) + f["lift"] - f["z0"])[:, None],
            1,
        )
        full = np.flatnonzero(over >= f["high"] + 0.3)
        if len(full):
            f["deep"] = float(w[full[0]]) + 0.5
        elif "over" in f and (f["over"][1] - f["lift"] >= f["high"] + 0.3).any():
            f["deep"] = float(f["over"][0][(f["over"][1] - f["lift"] >= f["high"] + 0.3).argmax()] - f["a"])
        else:
            return "no cover"
        full = [0]
    f["top"], f["fill"] = top, float(full[0] * 0.5)
    # To both sides as far as the land steps up there, too.
    f["ends"] = []
    for side in (-1, 1):
        v = np.arange(half + 0.9, half + 7.5, 0.5)
        low, up = land(side * v, -1.2), land(side * v, 2.0)
        n = int(np.argmin(np.append((up - low > 1.6) & (low < top - 1.2), False)))
        f["ends"].append((float(v[n - 1]), float(max(1.0, min(top, up[n - 1] + 0.3)))) if n else (half + 0.9, top))
    f["wings"] = [wing(f, side) for side in (-1, 1)]
    return "fits"


def wing(f, side):
    """The wall that holds the slope beside the way in, from the front outwards: where it begins and ends on the land's net, and how high it is there over the road. None: there is no such slope."""
    half, b = f["half"], math.tan(f["turn"])
    j = np.arange(0, 4.6, 0.5)
    s0 = f["a"] + side * (half + 0.3) * b
    # (no further than the way in itself: where that ends at another, across it, the bank on the other side is no wall beside it)
    far, d = np.arange(0.5, 22.5, 0.25), np.arange(0.5, 21, 2.0)
    over = (
        np.nan_to_num(
            np.percentile(at(f, s0 - far[:, None], f["shift"] + np.linspace(-half + 0.3, half - 0.3, 9)), 30, axis=1)
        )
        - f["lift"]
    )
    shut = (
        [k for k in range(int(np.argmax(over < 0.9)) + 1, len(far) - 8) if over[k : k + 8].min() > 1.5]
        if (over < 0.9).any()
        else []
    )
    # (a bank is steep: up a way that climbs out the wall goes on)
    if shut and max(over[k + 4] - over[k] for k in range(max(0, shut[0] - 8), shut[0] + 5)) < 1:
        shut = []
    if shut:
        d = np.append(d[d < far[shut[0]] - 0.8], far[shut[0]] - 0.3)
    s = s0 - d
    t = side * (half + 0.3 + j)
    h = at(f, s[:, None], f["shift"] + t) - f["lift"]
    bank = (h > 0.9) & (at(f, s[:, None], f["shift"] + t + side) - f["lift"] > 1.5)
    # (and not on beside the cover before this one)
    there, first = bank.any(1) & (s > max(m["s"] - m["free"] for m in f["mouths"]) - 0.5), bank.argmax(1)
    n = int(np.argmin(np.append(there, False)))
    if n < 3:
        return None
    v, up = (
        j[first[:n]],
        np.minimum(9, at(f, s[:n], f["shift"] + side * (half + 0.3 + j[first[:n]] + 1.3)) - f["lift"] + 0.25),
    )
    # (one straight wall: as long as the slope is no further than that from it)
    while n >= 3:
        line = v[0] + (v[n - 1] - v[0]) * np.arange(n) / (n - 1)
        if np.abs(line - v[:n]).max() < 1.1:
            break
        n -= 1
    if n < 3:
        return None
    return dict(
        s=(s0, float(s[n - 1])),
        t=(side * (half + 0.3 + float(v[0])), side * (half + 0.3 + float(v[n - 1]))),
        up=(float(max(1, up[0])), float(max(0.8, up[n - 1]))),
    )


def together(a, b):
    """Whether two directions that have a line each stand in one tube: the lines come together in the mountain soon after the mouth, or they are so close that no wall has room between them."""
    if a["aside"] * b["aside"] > 0:
        return False
    far = abs(a["t"] - b["t"])
    return (
        far < 1.2
        or far < 6
        and a["joins"] is not None
        and b["joins"] is not None
        and math.dist(a["joins"], b["joins"]) < 3
    )


def openings(f):
    """What goes in by one hole: tracks side by side in one tube, or a road. Each with its middle beside the front's (metres to the right, before the front is turned), its width, and the tracks in it."""
    out = []
    for m in sorted(f["mouths"], key=lambda m: m["go"]):
        w, last = WIDE[m["sort"]], out[-1]["mouths"][-1] if out else m
        if (
            last["sort"] == m["sort"]
            and last["aside"]
            and m["aside"]
            and m["go"] - last["go"] > 0.7 * w
            and not together(last, m)
        ):
            # (between the two directions of a divided road stands a wall)
            middle = (last["go"] + m["go"]) / 2
            out[-1]["to"] = min(out[-1]["to"], middle - 0.4)
            out.append(dict({"from": max(m["go"] - w / 2, middle + 0.4), "to": m["go"] + w / 2}, mouths=[m]))
        elif out and m["go"] - w / 2 < out[-1]["to"] + 0.9 and out[-1]["to"] - out[-1]["from"] + w < 24:
            out[-1]["to"] = max(out[-1]["to"], m["go"] + w / 2)
            out[-1]["mouths"].append(m)
        else:
            out.append(dict({"from": m["go"] - w / 2, "to": m["go"] + w / 2}, mouths=[m]))
    for o in out:
        if "within" in f:
            a, b = max(o["from"], f["within"][0]), min(o["to"], f["within"][1])
            if b - a > 2.4:
                o["from"], o["to"] = a, b
        o["t"], o["wide"] = (o["from"] + o["to"]) / 2, o["to"] - o["from"]
        # (the widest of it says what it is)
        o["main"] = max(o["mouths"], key=lambda m: WIDE[m["sort"]] - 1e-3 * abs(m["go"] - o["t"]))
        o["high"] = min(f["high"], max(HIGH[m["sort"]] for m in o["mouths"]))
    return out


INSIDE = 36.0
# How long the sill is between two halves of a tube whose ceilings are not as high as each other.
SILL = 0.25


def inwards(f, o):
    """The middle of an opening's floor by the metres from its front on (east, north, height), as its own mouth has it; and how far its front stands behind that mouth."""
    m, b = o["main"], math.tan(f["turn"])
    s0 = f["a"] + (o["t"] + 0.0) * b
    beside = o["t"] - m["t"] + f["shift"]
    # (what the survey has before the mouth may be shorter than what is looked at: straight on)
    whole = np.concatenate([along(m["before"], run_of(m["before"])[-1] + 45)[None], m["before"][::-1][:-1], m["way"]])
    zero = run_of(whole)[len(m["before"])] + s0 - m["s"]

    def at_(s):
        p = along(whole, zero + np.asarray(s, float))
        q = (
            along(whole, zero + np.asarray(s, float) + 0.5)[:, :2]
            - along(whole, zero + np.asarray(s, float) - 0.5)[:, :2]
        )
        q /= np.maximum(1e-9, np.hypot(*q.T))[:, None]
        return (
            np.column_stack([p[:, 0] + q[:, 1] * beside, p[:, 1] - q[:, 0] * beside, p[:, 2] + f["lift"]])
            + off * np.clip(1 - np.asarray(s, float) / 24, 0, 1)[:, None]
        )

    # (the front is where the line of another of its tracks says, which may bend: it goes in there, and comes to its own line further in)
    off = np.zeros(3)
    start, corner, u = (
        world(f, s0, f["shift"] + o["t"]),
        world(f, *f["place"](0, 0)),
        world(f, *f["place"](f["wide"], 0)) - world(f, *f["place"](-f["wide"], 0)),
    )
    # (in a bend the net's lines bend, too; the front is straight)
    n = np.array([-u[1], u[0]]) / math.hypot(*u)
    off[:2] = start - n * float((start - corner) @ n) - at_([0.0])[0, :2]
    return at_, s0


def met(f, o):
    """Where the halves of a short tube meet, each of which its own front draws: how long this one is, how far its end is moved to the middle between both (east, north, up), and how high the lower of their ceilings is there. Each mouth's floor is as
    high as the land before it, which the survey's line misses by another bit at each, and each stands where its own opening is: they ended up to a metre beside each other, and one looked out through the slit. None if there is no other."""
    m = o["main"]
    if m["end"] != "open" or "mate" not in m or f["deep"] > INSIDE:
        return None
    g, mate = m["mate"]
    p = next((x for x in openings(g) if any(y is mate for y in x["mouths"])), None)
    if p is None or g["deep"] > INSIDE or p["main"]["end"] != "open" or p["main"].get("other") is None:
        return None
    ends, halves = [], []
    for g_, p_ in ((f, o), (g, p)):
        at_, s0 = inwards(g_, p_)
        half = (run_of(p_["main"]["way"])[-1] - (s0 - p_["main"]["s"]) - p_["main"]["other"]) / 2
        if not 1 < half <= INSIDE:
            return None
        halves.append(half)
        ends.append(at_([half])[0])
    step = (ends[1] - ends[0]) / 2
    # (that front's own half may go to a third one, as where the tracks of one tube come out of two: where it ends counts, but beside it stays what lies beside it, and what leads elsewhere is no half of this one)
    if not any(p["main"].get("mate", (0, 0))[1] is y for y in o["mouths"]):
        to = met(g, p)
        if to is None or math.hypot(*(ends[1] - ends[0])[:2]) > 6 or abs(ends[1][2] + to[1][2] - ends[0][2]) > 1:
            return None
        return halves[0], np.array([0, 0, ends[1][2] + to[1][2] - ends[0][2]]), to[2]
    # (two tracks in one tube at this end, and in two at the other: beside each other they stay)
    if len(o["mouths"]) != len(p["mouths"]) or not all(
        any(y is x.get("mate", (0, 0))[1] for y in p["mouths"]) for x in o["mouths"]
    ):
        d = np.diff(inwards(f, o)[0]([halves[0] - 1, halves[0]])[:, :2], axis=0)[0]
        step[:2] = d * float(step[:2] @ d) / float(d @ d)
    # (what lies further apart is not the same tube)
    if math.hypot(*step[:2]) > min(2.0, 0.3 * min(halves)) or abs(step[2]) > 1:
        return None
    low = min(
        float(ceiling(g_, p_, half + 0.05, lambda s: sign * step[2] * np.clip(s / half, 0, 1))(half))
        for g_, p_, half, sign in ((f, o, halves[0], 1), (g, p, halves[1], -1))
    )
    return halves[0], step, low


def tube(f, o):
    """The middle of the floor from the front on inwards (east, north, height), as far as one looks in and the land is over it; how high the ceiling is at each of its places (`ceiling`); and whether one sees through to the other end; and
    up to where the land is to be raised over it, since it dips below that right behind the front or at one side: nobody has measured what covers the tube there, only that it is one."""
    m, b = o["main"], math.tan(f["turn"])
    (own_, s0), to = inwards(f, o), met(f, o)
    half, step, low = to or (1.0, np.zeros(3), None)

    def at_(s):
        return own_(s) + step * np.clip(np.asarray(s, float) / half, 0, 1)[:, None]

    # How far the land is over it.
    if f["deep"] > INSIDE:
        # (free for longer than one looks in: the line is that of its outside)
        long = min(f["deep"] + 2, run_of(m["way"])[-1] - (s0 - m["s"]) - 0.5)
        q = simple(at_(np.linspace(0, long, max(2, int(math.ceil(long / 3)) + 1))), 0.15)
        return q, np.full(len(q), o["high"]), False, at_, 0.0
    s = np.arange(f["deep"] + 1, min(INSIDE, BEHIND - f["a"] - 2) + 0.1)
    # (across it as askew as its front is)
    v = np.linspace(-o["wide"] / 2, o["wide"] / 2, 5)
    rise = lambda s: step[2] * np.clip(s / half, 0, 1)
    over = np.nan_to_num(
        at(f, s0 + s[:, None] + v * b, f["shift"] + o["t"] + v) - f["lift"] - rise(s)[:, None] - o["high"], nan=-99
    )
    thin = over.min(1) < 0.15
    bare = thin & (np.median(over, 1) < -2) & (s > max(f["fill"], f["deep"]) + 1)
    # (a joint between two covers is closed over, `settled`)
    if m.get("joint"):
        bare &= [np.median(over[k : k + OPEN_ + 2], 1).max() < -1 for k in range(len(s))]
    bare = np.flatnonzero(bare)
    long, through = float(s[bare[0]] - 0.7) if len(bare) else INSIDE, False
    # (the other end: both go to the middle)
    rest = run_of(m["way"])[-1] - (s0 - m["s"])
    if m["end"] == "open":
        other = m.get("other")
        if other is None:
            long = min(long, max(2.0, rest - 1.5))
        else:
            rest -= other
            if rest / 2 + 0.05 <= long:
                long, through = rest / 2 + 0.05, True
    elif m["end"] != "far":
        long = min(long, max(2.0, rest - 0.5))
    if long < f["deep"] + 0.8:
        return None
    n = max(2, int(math.ceil(long / 3)) + 1)
    q = simple(at_(np.linspace(0, long, n)), 0.15)
    # (a slip road that turns back on its spot is the survey's joint and no tube: up to there)
    d = np.diff(q[:, :2], axis=0)
    run = np.hypot(*d.T)
    d /= np.maximum(1e-9, run)[:, None]
    bad = np.flatnonzero((run[1:] < 0.3) | ((d[1:] * d[:-1]).sum(1) < 0.25))
    if len(bad):
        q, through = q[: bad[0] + 2], False
    # (nor is one that goes in flatter than some 60° to its front, as `shaped` has that)
    u = (world(f, *f["place"](f["wide"], 0)) - world(f, *f["place"](-f["wide"], 0)))[:2]
    flat = d[0] @ np.array([-u[1], u[0]]) < 0.45 * math.hypot(*u)
    long = run_of(q)[-1]
    if run[0] < 0.3 or long < f["deep"] + 0.8 or flat:
        return None
    # (the ceiling has places of its own along the same line)
    crown = full = ceiling(f, o, long, rise)
    sill = None
    if through and low is not None:
        # (in the middle as low as the other half's, which it comes down to on its last metres; but not below what drives through it: then there is a sill between the two, and nothing to look out through)
        last, end = min(6.0, half / 2), max(low, min(float(full(half)), o["high"], TALL[m["sort"]]))
        crown = lambda r: (
            full(r) - max(0.0, float(full(half)) - end) * np.clip((np.asarray(r) - half + last) / last, 0, 1)
        )
        if end > low + 0.05 and long > 2 * SILL:
            sill = low
    own, at_all = run_of(q), np.linspace(0, long, max(2, int(math.ceil(long / 0.5)) + 1))
    own = np.append(own[own < long - 0.3], long)
    more = simple(np.column_stack([at_all, crown(at_all)]), 0.15)[:, 0]
    if sill is not None:
        own = np.sort(np.append(own[np.abs(own - long + SILL) > 0.1], long - SILL))
    r = np.sort(np.concatenate([own, more[np.abs(more[:, None] - own).min(1) > 0.3]]))
    q = steady(
        np.column_stack([along(q, r), np.where((r == long) & (sill is not None), sill or 0.0, crown(r))]),
        np.isin(r, own),
        f,
        o,
    )
    q, high = q[:, :3], q[:, 3]
    o["alone"] = full(run_of(q))
    # (over an underpass sooner: there the land is thin on purpose, `cleared`)
    thin = s[
        (over.min(1) + o["high"] - np.interp(s, run_of(q), high) < (0.35 if "clear" in f else 0.15)) & (s < long + 1)
    ]
    return q, high, through, at_, float(min(long, thin[-1] + 0.6)) if len(thin) and f["deep"] <= 1.05 else 0.0


def ceiling(f, o, long, rise=lambda s: 0 * s):
    """How high a tube is so far behind its front. The land over it is measured and its height is a usual one: where there is less land over the way in than that needs, as over the A9's flat roof at Turtmann, the ceiling comes down below it, but to no
    less than what drives through needs (`TALL`), or its roof would come out of the meadow, nor than half of what is usual; where the land is lower than that it is raised. Right behind the front it is as high as its opening: the land's step is not
    sharp there, and that is filled up, as is what is shorter than 4 m. And it comes down once and stays there: nobody sees what it does behind that."""
    s = np.arange(0, long + 1.01, 0.5)
    v, b = np.linspace(-0.35, 0.35, 7) * o["wide"], math.tan(f["turn"])
    free = (
        (at(f, f["a"] + o["t"] * b + s[:, None] + v * b, f["shift"] + o["t"] + v) - f["lift"]).min(1) - rise(s) - 0.45
    )
    free = np.nan_to_num(free, nan=o["high"])

    # (a metre before and behind, too: between two places of the floor all goes straight)
    def over(v, of, far):
        return of([v[np.clip(np.arange(len(s)) + d, 0, len(s) - 1)] for d in range(-far, far + 1)], 0)

    free = over(free, np.min, 2)
    from_, to = (0.0, max(f["fill"] + 1, 2.0)) if f["deep"] <= 1.05 else (f["deep"] + 1.5, f["deep"] + 3)
    least = min(o["high"], max(TALL[o["main"]["sort"]], o["high"] / 2))
    all_ = over(over(np.where(s <= from_, o["high"], np.minimum(free, o["high"])), np.max, 4), np.min, 4)
    high = np.minimum.accumulate(np.where(s <= from_, o["high"], np.maximum(all_, least)))
    o["lids"] = float(np.maximum(0, high - free)[(s >= to) & (s <= long)].max(initial=0))
    inner = (s > from_) & (s < to)
    high[inner] = o["high"] + (np.interp(to, s, high) - o["high"]) * (s[inner] - from_) / (to - from_)
    return lambda r: np.interp(r, s, high)


def steady(q, own, f, o):
    """A tube's places without those at which one of its walls would go back: its front may be up to 60° askew, which its sections are less and less so (as the app has them, `TunnelMesh.sections`), and close to that each bend of its middle turns them.
    `own`: those of its line itself, which stay; the others are there for its ceiling."""
    u = (world(f, *f["place"](f["wide"], 0)) - world(f, *f["place"](-f["wide"], 0)))[:2]
    while len(q) > 2:
        d = np.diff(q[:, :2], axis=0)
        d /= np.maximum(1e-9, np.hypot(*d.T))[:, None]
        run, way = run_of(q), np.vstack([d[:1], q[2:, :2] - q[:-2, :2], d[-1:]])
        way /= np.maximum(1e-9, np.hypot(*way.T))[:, None]
        right = np.column_stack([way[:, 1], -way[:, 0]])
        lean = (u @ way[0]) / (u @ right[0])
        side = (
            right + way * (lean * (1 if o["wide"] / 2 * abs(lean) > run[-1] * 0.7 else 1 - run / run[-1]))[..., None]
        ) * (o["wide"] / 2)
        back = [
            k
            for i in range(len(d))
            if min((q[i + 1, :2] + g * side[i + 1] - q[i, :2] - g * side[i]) @ d[i] for g in (-1, 1)) < 0.1
            for k in (i + 1, i)
            if not own[k]
        ]
        if not back:
            break
        q, own = np.delete(q, back[0], 0), np.delete(own, back[0])
    return q


def simple(q, room):
    """Without the points the line does without."""
    keep, todo = {0, len(q) - 1}, [(0, len(q) - 1)]
    while todo:
        a, b = todo.pop()
        if b - a < 2:
            continue
        t = np.linspace(0, 1, b - a + 1)[1:-1, None]
        e = np.linalg.norm(q[a + 1 : b] - (q[a] + (q[b] - q[a]) * t), axis=1)
        k = int(e.argmax())
        if e[k] > room:
            keep.add(a + 1 + k)
            todo += [(a, a + 1 + k), (a + 1 + k, b)]
    return q[sorted(keep)]


def climb(way):
    """How steep a way is at most, over some 6 m."""
    s = run_of(way)
    a = np.arange(0, max(1, s[-1] - 5), 2.0)
    return float(
        np.max(
            np.abs(np.interp(a + 6, s, way[:, 2]) - np.interp(a, s, way[:, 2]))
            / np.minimum(6, np.maximum(1, s[-1] - a))
        )
    )


def roof(f, s, t, lift):
    """How high the land lies over an underpass so many metres from its mouth on, metres over its way. (Where there is a joint in what covers it, beside that.)"""
    h = at(f, s[:, None], t + np.linspace(-1.5, 1.5, 4)) - lift
    covered = np.nanmedian(h, 1) >= 2.4 if any(m.get("joint") for m in f["mouths"]) else np.zeros(0, bool)
    return float(np.nanmedian(h[covered] if covered.any() else h))


def cleared(some):
    """How high these underpasses are, once it is known where their fronts stand: that may be some metres further in than the survey's mouth, and what lies over the open way before them says nothing. What is over them is some 0.8 m thick, and thinner where
    what drives through needs that (`TALL`), but never less than 0.6 m: a tube is drawn 0.7 m nearer than it is (`TunnelShader`), and with less land over it the edge of its ceiling showed through that as a dark line."""
    pair(some)
    more = []
    for f in some:
        long = min(run_of(m["way"])[-1] - f["a"] - m.get("other", 0) for m in f["mouths"])
        s = f["a"] + np.arange(2, max(3.5, min(12, long - 2)), 1)
        over = roof(f, s, f["shift"], f["lift"])
        high = min(
            max(HIGH[m["sort"]] for m in f["mouths"]),
            max(over - 0.8, min(max(TALL[m["sort"]] for m in f["mouths"]), over - 0.6)),
        )
        kept = {
            k: f[k]
            for k in (
                "clear",
                "a",
                "turn",
                "shift",
                "lift",
                "z0",
                "place",
                "wide",
                "rock",
                "deep",
                "top",
                "fill",
                "ends",
                "wings",
                "rough",
                "high",
            )
        }
        if not abs(high - f["clear"]) > 0.05 or high < 2.4:
            continue
        # (the front stands where it did)
        f["known"], f["clear"] = f["high"], high
        if fit(f) == "fits" and f["deep"] <= kept["deep"]:
            more.append(high - kept["clear"])
        else:
            f.update(kept)
            del f["known"]
    more = np.array(more or [0.0])
    print(
        f"  underpasses higher than from the survey's mouth on: {(more > 0).sum()}, by {np.median(more[more > 0]) if (more > 0).any() else 0:.2f} m; lower: {(more < 0).sum()}, by {-np.median(more[more < 0]) if (more < 0).any() else 0:.2f} m",
        flush=True,
    )


def underpasses(net, cache):
    """The same for underpasses, where the land lies over the lower way as if it were a tunnel: both mouths, or none. They are as high as what is over them lets them be."""
    m = [x for x in net.mouths() if x["sort"] != PATH and x["built"] == "Unterfuehrung"]
    some = [frame(g) for g in fronts(m)]
    measured(cache, some, "under-" + net.name)
    some, others = settled(some)
    if others:
        measured(cache, others, "settled-" + net.name)
    some += others
    words = []
    for f in some:
        s = np.arange(2, max(3.5, min(12, run_of(f["mouths"][0]["way"])[-1] - 2)), 1)
        over = roof(f, s, 0, 0)
        f["clear"] = min(max(HIGH[x["sort"]] for x in f["mouths"]), over - 0.8)
        words.append(
            "open"
            if over < 1.5
            else "too low"
            if f["clear"] < 2.4
            else "too steep"
            if max(climb(x["way"]) for x in f["mouths"]) > 0.24
            else fit(f)
        )
    cleared([f for f, w in zip(some, words) if w == "fits"])
    for i, f in enumerate(some):
        # (a tube that stands before its slope is a tunnel's; here the step is another one's, as that of a ramp)
        if words[i] == "fits" and (abs(f["turn"]) > math.radians(60) or f["deep"] > 1.05):
            words[i] = "too askew" if f["deep"] <= 1.05 else "before the step"

    def leads(g):
        """How straight its flattest hole goes in (the cosine): one that lies askew needs more wall than there is."""
        d, u = np.array([h["path"][1][:2] - h["path"][0][:2] for h in g["holes"]]), g["u"][:2] / math.hypot(*g["u"][:2])
        return float(np.min(d @ np.array([-u[1], u[0]]) / np.hypot(*d.T)))

    out, many = [f for f, w in zip(some, words) if w == "fits"], -1
    while len(out) != many:
        many = len(out)
        pair(out)
        # (what is built of it may be steep, too, or nothing)
        good = [
            g["front"]
            for g in shaped(out)
            if len(g["holes"]) == len(openings(g["front"]))
            and max(climb(h["path"]) for h in g["holes"]) <= 0.24
            and leads(g) > 0.5
        ]
        known, out = {tuple(np.round(x["p"][:2], 1)) for f in good for x in f["mouths"]}, []
        for f in good:
            f["mouths"] = [x for x in f["mouths"] if x["end"] == "far" or tuple(np.round(x["way"][-1][:2], 1)) in known]
            if f["mouths"]:
                out.append(f)
    print(
        "  underpasses:",
        len(m),
        "mouths on",
        len(some),
        "fronts:",
        dict(collections.Counter(words)),
        "with both mouths",
        len(out),
        flush=True,
    )
    return out


# Metres from cover to cover that are left open in the land, which rounds both edges off; in the survey one less. With less the two fronts would stand up to 3 m in front of each other: that is a joint, and is closed over.
OPEN_ = 5


def settled(some):
    """Underpasses of which the land shows another cover than the survey: one with an open piece on the way, as between a road's bridge and a railway's or at a station's ramp, is two, one after the other; two with a gap between them that is closed in the land are one;
    and what lies across the way before a mouth, with the way open on both sides of it, is another one (a railway's bridge, which the survey does not call an underpass of the road). The fronts at which nothing changes, and the others."""
    place = lambda p: tuple(np.round(p[:2], 1))
    all_ = [(f, m) for f in some for m in f["mouths"]]
    home = {id(m): f for f, m in all_}
    known, new, touched, gone, count = (
        {place(m["p"]): m for _, m in all_},
        [],
        set(),
        set(),
        collections.defaultdict(list),
    )
    over = lambda f, m, s: np.nan_to_num(
        np.nanmedian(at(f, m["s"] + s[:, None], m["t"] + np.linspace(-1.5, 1.5, 5)), 1), nan=1.5
    )
    where = lambda p: "%.5f,%.5f" % degrees(*p[:2])[::-1]

    def sound(m):
        """Whether the land has a cover behind a mouth, as high as an underpass needs."""
        if m is None:
            return False
        h = at(
            home[id(m)],
            np.arange(2, max(3.5, min(12, run_of(m["way"])[-1] - 2)), 1)[:, None],
            np.linspace(-1.5, 1.5, 4),
        )
        covered = np.nanmedian(h, 1) >= 2.4
        return covered.any() and np.nanmedian(h[covered]) >= 3.2

    def cut(q, a, b):
        """A line from so many metres on to so many."""
        r = run_of(q)
        return np.concatenate([along(q, a)[None], q[(r > a + 0.05) & (r < b - 0.05)], along(q, b)[None]])

    for f, m in all_:
        next_, other = known.get(place(m["before"][-1])), known.get(place(m["way"][-1]))
        if (
            m["free"] >= BEFORE
            or next_ is m
            or other is None
            or m["end"] != "open"
            or {id(m), id(next_), id(other)} & touched
        ):
            continue
        last = None if next_ is None else known.get(place(next_["way"][-1]))
        # (in the land it may be open for longer than in the survey)
        s = np.arange(-min(BEFORE - 1, m["free"] + 8), 8, 0.5)
        up, k = over(f, m, s), int(np.abs(s + m["free"] / 2).argmin())
        low = np.flatnonzero(up >= 2.4)
        gap = 0 if up[k] >= 2.4 else (low[low > k].min(initial=len(s)) - low[low < k].max(initial=-1)) / 2 - 0.5
        if m["free"] >= OPEN_ - 1 and over(f, m, -np.arange(0.5, m["free"], 0.5)).min() < 2.4:
            continue
        # (over a joint only where there is a cover at both ends: one of the two may be none in the land, and the other stays what it is)
        if m["free"] < OPEN_ - 1 and gap > 0 and (gap >= OPEN_ or not (sound(other) and sound(last))):
            continue
        whole = np.concatenate([m["way"][::-1], m["before"][1:]])
        other["joint"] = gap > 0
        if next_ is None:
            # (what goes on behind the gap is no underpass: a tunnel)
            other["way"], other["end"] = whole, "far"
        else:
            if last is None or next_["end"] != "open" or id(last) in touched:
                continue
            whole = np.concatenate([whole, next_["way"][1:]])
            other["way"], last["way"], last["joint"] = whole, whole[::-1], gap > 0
            touched |= {id(next_), id(last)}
            gone.add(id(next_))
        touched |= {id(m), id(other)}
        gone.add(id(m))
        count["one instead of two"].append(where(m["p"]))
    for f, m in all_:
        if id(m) in touched:
            continue
        other, long = known.get(place(m["way"][-1])), run_of(m["way"])[-1]
        if m["end"] == "open" and other is not None and other is not m and id(other) not in touched:
            s = np.arange(0, min(long, BEHIND - 1 - m["s"]))
            up = over(f, m, s)

            def first(of, after):
                return next((k for k in range(after, len(s) - 1) if of[k] and of[k + 1]), None)

            a = first(up >= 2.4, 0)
            b = None if a is None else first(up < 1.2, a)
            c = None if b is None else first(up >= 2.4, b)
            if c is not None and 2 <= c - b < OPEN_ and sound(m) and sound(other):
                m["joint"] = other["joint"] = True
                count["a joint in one"].append(where(along(m["way"], s[b])))
            elif c is not None and c - b >= 2:
                (p, q), way = (s[b] - 0.5, s[c] - 0.5), m["way"]
                here, open_, there = cut(way, 0, p), cut(way, p, q), cut(way, q, long)
                middle = dict(free=float(q - p), bridge=False, strip=False)
                new += [
                    dict(other, way=here[::-1], before=open_, **middle),
                    dict(m, way=there, before=open_[::-1], **middle),
                ]
                m["way"], other["way"] = here, there[::-1]
                touched |= {id(m), id(other)}
                count["two instead of one"].append(where(open_[0]))
                continue
        # (as high as a way under something needs, and as much of the way open behind it as before it)
        # (the first metres are the mouth's own: the land may step up before it)
        s = np.arange(3, min(m["free"], BEFORE - 1, run_of(m["before"])[-1] - 5) + m["s"], 0.5)
        up = over(f, m, -s) if len(s) > 1 else np.zeros(0)
        high = np.flatnonzero(up >= 3.2)
        if not len(high) or len(f["mouths"]) > 1:
            continue
        a, b = high[0], high[-1]
        if not (
            a > 4
            and np.abs(up[: a - 2]).max() < 1.2
            and b < len(s) - 4
            and np.abs(up[b + 3 :]).max() < 1.2
            and up[a : b + 1].min() >= 3.2
            and s[b] - s[a] >= 3
        ):
            continue
        p, q, way = s[a] - 0.5, s[b] + 0.5, m["before"]
        under, both = cut(way, p, q), dict(end="open", bridge=False, strip=False, joins=None)
        new += [
            dict(m, way=under[::-1], before=cut(way, q, run_of(way)[-1]), free=m["free"] - q, **both),
            dict(m, way=under, before=cut(way, 0, p)[::-1], free=float(p), aside=-m["aside"], **both),
        ]
        m["before"], m["free"] = cut(way, 0, p), float(p)
        touched.add(id(m))
        count["one more before it"].append(where(way[0]))
    print(
        "  underpasses of which the land shows another cover:",
        {k: len(v) for k, v in count.items()},
        dict(count),
        flush=True,
    )
    same = [f for f in some if not any(id(m) in touched for m in f["mouths"])]
    other = [[m for m in f["mouths"] if id(m) not in gone] for f in some if any(id(m) in touched for m in f["mouths"])]
    return same, [frame(g) for g in other if g] + ([frame(g) for g in fronts(new)] if new else [])


def closed(f, walls):
    """The front at the end of a gallery behind which a tunnel goes on: a wall from edge to edge up to the ceiling."""
    m = next((m for m in f["mouths"] if tuple(np.round(m["p"][:2], 1)) in walls), None)
    if m is None:
        return "no gallery"
    *edges, high, lift = walls[tuple(np.round(m["p"][:2], 1))]
    f.update(
        high=min(high, max(HIGH[m["sort"]] for m in f["mouths"])),
        a=0.0,
        turn=0.0,
        shift=0.0,
        lift=lift,
        deep=1.0,
        fill=0.0,
        top=high + 0.25,
        wide=f["half"],
        wings=[],
        rough=0.0,
    )
    f["z0"] = float(np.interp(0, f["S"], f["z"])) + lift
    f["place"] = lambda v, w: (np.asarray(w, float), np.asarray(v, float))
    t = sorted(float((e - f["p"][:2]) @ f["right"]) for e in edges)
    # (where the roof runs out into the slope there is no room for an opening)
    if t[1] - t[0] < 2.8 or min(-t[0], t[1]) < 0.8:
        return "too narrow"
    if t[0] > -f["half"] or t[1] < f["half"]:
        f["half"] = f["wide"] = max(f["half"] * 0.5, min(-t[0], t[1]))
    f["ends"] = [(max(1.0, -t[0]), f["top"]), (max(1.0, t[1]), f["top"])]
    # (no opening is wider than the gallery before it)
    f["within"] = min(-0.8, t[0] + 0.2), max(0.8, t[1] - 0.2)
    return "fits"


def pair(some):
    """A short tunnel has two mouths: each is told which the other is, and how far that one's front stands inside of it."""
    known = {}
    for f in some:
        for m in f["mouths"]:
            known[tuple(np.round(m["p"][:2], 1))] = f, m
    for f in some:
        for m in f["mouths"]:
            if m["end"] != "open":
                continue
            g, o = known.get(tuple(np.round(m["way"][-1][:2], 1)), (None, None))
            if g is None or g is f:
                continue
            # (where it goes in there: a front that is turned stands further in at one side than at the other)
            t = next(x["t"] for x in openings(g) if any(y is o for y in x["mouths"]))
            m["mate"], m["other"] = (g, o), g["a"] + t * math.tan(g["turn"]) - o["s"]


def world(f, s, t):
    """A place of a front's own net in LV95."""
    side = f["mouths"][len(f["mouths"]) // 2]["t"]
    s, t = np.broadcast_arrays(np.asarray(s, float), np.asarray(t, float))
    p, r = ([np.interp(s, f["S"], f[k][:, c]) for c in (0, 1)] for k in ("line", "across"))
    return np.stack([p[0] + r[0] * (t - side), p[1] + r[1] * (t - side)], -1)


def ahead(f, o):
    """How far before the front the land lies over the way in, metres: that goes."""
    s0 = f["a"] + o["t"] * math.tan(f["turn"])
    s = s0 - np.arange(0.5, min(22.0, BEFORE + s0 - 1), 1)
    if not len(s):
        return 0.6
    bad = (
        np.nanmax(
            at(f, s[:, None], f["shift"] + o["t"] + np.linspace(-o["wide"] / 2 - 0.2, o["wide"] / 2 + 0.2, 7))
            - f["lift"],
            1,
        )
        > 0.3
    )
    far, clean = 0, 0
    for i, b in enumerate(bad):
        clean = 0 if b else clean + 1
        if b:
            far = i + 1
        if clean == 3:
            break
    return far + 0.6


def is_arch(f, o):
    """Whether the opening is round: those of railways, and of roads that go deep into the mountain. What was dug from above and covered, and galleries, are boxes. (Usual ones: no map says it.)"""
    m = o["main"]
    if m["built"] != "Tunnel":
        return False
    if m["sort"] in (RAIL, NARROW):
        return True
    deep = lambda f: float(np.nanmedian(at(f, min(BEHIND - 1, f["a"] + 34), f["shift"] + np.linspace(-3, 3, 7)))) > 14
    # (a short one is the same at both ends)
    return deep(f) or m["end"] == "open" and "mate" in m and m["mate"][1]["built"] == "Tunnel" and deep(m["mate"][0])


def beyond_of(net, g):
    """What goes on at the two ends of a gallery's line: the open, a tunnel, or another gallery."""
    out = []
    key = np.rint(g["line"][[0, -1], :2] * 10).astype(np.int64)
    for k in key[:, 0] << 32 | key[:, 1]:
        some = [i for i, _ in net.at[k] if i not in g["ids"] and net.covered[i]]
        out.append(NEXT if any(str(net.built[i]) == "Galerie" for i in some) else TUNNEL if some else OPEN)
    return out


def roofed(net, strips, fits):
    """The galleries as they are written, in pieces of at most some 150 m, their corners in LV95; and by the places where they end the two edges, the ceiling and how high the way lies. `fits`: the fronts as if they were tunnels, which say where a gallery's first metre is and how high its way lies in the land."""
    known, walls, out = {}, {}, []
    for f in fits:
        for m in f["mouths"]:
            known[tuple(np.round(m["p"][:2], 1))] = f, m
    for x in strips:
        g, (a, b) = x["of"], x["part"]
        lifts, begins = (
            [(g["s"][k], g["lift"][k]) for k in range(len(g["s"])) if np.isfinite(g["lift"][k])],
            [None, None],
        )
        for end, k in ((0, 0), (1, len(g["s"]) - 1)):
            f, m = known.get(tuple(np.round(g["line"][-end, :2], 1)), (None, None))
            if f is None:
                continue
            lifts.append((g["s"][k], f["lift"]))
            s = f["a"] + (m["t"] + f["shift"]) * math.tan(f["turn"]) - m["s"]
            # (looking in from this end)
            if (a, b)[end] == (0, len(g["s"]))[end] and -25 < s < 11:
                begins[end] = s, math.tan(f["turn"]) if abs(f["turn"]) < 0.8 else 0.0
        lifts.sort()
        lift = np.interp(g["s"][a:b], *np.array(lifts).T) if lifts else np.zeros(b - a)
        # Left, right, the way beside the left edge, floor, roof over it on both sides.
        rows = np.column_stack(
            [
                x["p"][:, :2] - x["right"] * x["edge"][:, :1],
                x["p"][:, :2] + x["right"] * x["edge"][:, 1:],
                x["edge"][:, 0],
                x["p"][:, 2] + lift,
                np.maximum(x["over"] - lift[:, None], x["high"] + 0.5),
            ]
        )
        s, long = g["s"][a:b], run_of(g["line"])[-1]
        # (the ceiling is even; how thick the roof is no survey says: a metre at least where there is room for it)
        side = 6 if x["open"] == 1 else 7
        high = float(
            min(max(x["high"], (rows[:, side] if x["open"] != 3 else rows[:, 6:].min(1)).min() - 0.9), x["high"] + 2)
        )
        # (a cliff over it is no roof: that ends some metres up, and the land goes on)
        rows[:, 6:] = np.clip(rows[:, 6:], high + 0.5, high + 10)
        for end, k in ((0, 0), (1, -1)):
            walls[tuple(np.round(x["p"][k, :2], 1))] = rows[k, :2].copy(), rows[k, 2:4].copy(), high, float(lift[k])
        whole = np.concatenate([along(g["line"][::-1], long + 40)[None], g["line"], along(g["line"], long + 40)[None]])
        for end in (0, 1):
            if begins[end] is None:
                continue
            at_, b_ = begins[end]
            k, sign = -end, 1 - 2 * end
            left, right = x["edge"][k]
            here = (0.0, long)[end] + sign * at_
            r = x["right"][k]
            d = np.array([-r[1], r[0]])
            new = rows[k].copy()
            on = along(whole, 40 + here)
            # (`b_`: metres further in for each to the right of who goes in: from the far end left and right are the other way round)
            new[:2], new[2:4] = on[:2] - r * left + d * (-left * b_), on[:2] + r * right + d * (right * b_)
            new[5] = on[2] + lift[k]
            stay = s > here + 1 if end == 0 else s < here - 1
            rows, s, lift = rows[stay], s[stay], lift[stay]
            rows, s, lift = (
                (np.concatenate([new[None], rows]), np.append(here, s), np.append(new[5] - on[2], lift))
                if end == 0
                else (np.concatenate([rows, new[None]]), np.append(s, here), np.append(lift, new[5] - on[2]))
            )
        if len(rows) < 2:
            continue
        keep = tunnel_galleries.corners(rows)
        # Beyond each end: the open, a tunnel, or another gallery.
        ends = []
        for end, k in ((0, a - 1), (1, b)):
            if 0 <= k < len(g["s"]):
                ends.append(TUNNEL if not g["free"][k] else NEXT if g["strip"][k] else OPEN)
            else:
                ends.append(beyond_of(net, g)[end])
        # In pieces: they are drawn, and cut out of the land, by where they are.
        run, first, parts = np.concatenate([[0], np.cumsum(np.hypot(*np.diff(rows[keep, :2], axis=0).T))]), 0, []
        for k in range(1, len(keep)):
            if k == len(keep) - 1 or run[k + 1] - run[first] > 150:
                parts.append((first, k))
                first = k
        others = sorted({round(float(t), 1) for t in x["tracks"]} | {0.0})
        for p, q in parts:
            out.append(
                dict(
                    sort=x["sort"],
                    open=x["open"],
                    high=high,
                    rows=rows[keep][p : q + 1],
                    ends=(ends[0] if p == 0 else NEXT, ends[1] if q == len(keep) - 1 else NEXT),
                    tracks=others,
                )
            )
    return out, walls


OPEN, NEXT, TUNNEL = range(3)


def shaped(some):
    """What is written of each front: all places in metres east and north of its middle, on Mercator's map as the app measures (`LocalFrame`), and up from its floor."""
    out = []
    for f in some:
        half = f["wide"]
        g = dict(
            o=world(f, *f["place"](0, 0)),
            u=world(f, *f["place"](half, 0)) - world(f, *f["place"](-half, 0)),
            top=f["top"],
            ends=f["ends"],
            fill=f["fill"],
            z=f["z0"],
            wings=[],
            holes=[],
            front=f,
        )
        # (the land falls away right before it, as under a bridge: the wall goes down there as far)
        v = np.arange(-half - 0.4, half + 0.41, 0.4)
        g["falls"] = bool((np.nan_to_num(at(f, *f["place"](v, -0.7), above=True), nan=0.0) < -1.5).sum() >= 2)
        for w in f["wings"]:
            if w:
                q = world(f, w["s"], np.add(w["t"], f["shift"]))
                if math.dist(q[0][:2], q[1][:2]) < 0.5:
                    continue
                low = np.interp(w["s"], f["S"], f["z"]) + f["lift"] - f["z0"]
                g["wings"].append(np.column_stack([q, low + w["up"]]))
        for o in openings(f):
            t = tube(f, o)
            if t is None:
                continue
            path, crown, through, at_, earth = t
            # (a small way whose step in the land is far from where the survey has its mouth: another's)
            if (
                o["main"]["sort"] == PATH
                and abs((path[0][:2] - g["o"]) @ np.array([-g["u"][1], g["u"][0]]) / math.hypot(*g["u"])) > 8
            ):
                continue
            far = ahead(f, o)
            first = at_([-far])[0]
            g["holes"].append(
                dict(
                    path=path,
                    at=at_,
                    crown=crown,
                    alone=o.get("alone", crown),
                    lids=o.get("lids", 0),
                    first=first,
                    through=through,
                    arch=is_arch(f, o),
                    sort=o["main"]["sort"],
                    wide=o["wide"],
                    high=o["high"],
                    deep=f["deep"],
                    earth=earth,
                    tracks=[m["t"] - o["t"] for m in o["mouths"]] if o["main"]["sort"] in (RAIL, NARROW) else [],
                    bridge=g["falls"] or any(m["bridge"] for m in o["mouths"]),
                    moved="moved" in o["main"],
                    under=o["main"]["built"] == "Unterfuehrung",
                )
            )
        if g["holes"]:
            out.append(g)
    return out


def alone(some):
    """A half of a short tube comes down to the ceiling of the other one where they meet: not where that does not come so far, as one whose way turns right behind its front."""
    halves = [(i, h) for i, g in enumerate(some) for h in g["holes"] if h["through"]]
    ends, count = np.array([h["path"][-1][:2] for _, h in halves]), 0
    tree = cKDTree(ends)
    for (i, h), e in zip(halves, ends):
        if any(halves[k][0] != i for k in tree.query_ball_point(e, 3)):
            continue
        h["crown"] = h["alone"]
        count += 1
    print(f"halves of short tubes that end alone: {count} of {len(halves)}", flush=True)
    return some


def single(roofs):
    """No gallery twice: a small way in a road's, or two tracks that meet in one."""
    places, of = [], []
    for i, g in enumerate(roofs):
        m = np.column_stack([(g["rows"][:, :2] + g["rows"][:, 2:4]) / 2, g["rows"][:, 5]])
        r = run_of(m)
        s = np.arange(1, max(2, r[-1] - 1), 2)
        places.append(np.stack([np.interp(s, r, m[:, k]) for k in range(3)], -1))
        of += [i] * len(s)
    p, of = np.concatenate(places), np.array(of)
    near = collections.defaultdict(set)
    for a, b in cKDTree(p[:, :2]).query_pairs(3.5):
        if of[a] != of[b] and abs(p[a, 2] - p[b, 2]) < 3:
            near[of[a], of[b]].add(a)
            near[of[b], of[a]].add(b)
    gone = set()
    for (i, j), some in sorted(near.items(), key=lambda x: len(places[x[0][0]])):
        if i not in gone and j not in gone and len(some) > 0.5 * len(places[i]):
            gone.add(i)
    return [g for i, g in enumerate(roofs) if i not in gone]


def apart(some):
    """No two fronts in one place: ways that meet in a mouth, or a road beside a railway, have found theirs each by itself. Of two for the same opening the wider stays; two side by side reach as far as the middle between them."""
    p = np.array([g["o"] for g in some])
    r = np.array([g["u"] / math.hypot(*g["u"]) for g in some])

    def reach(i, j):
        """What the openings of `j` take up on the front of `i`, metres to the right of its middle."""

        def wide(h):
            d = h["path"][1][:2] - h["path"][0][:2]
            return h["wide"] / 2 / max(0.4, abs(d @ np.array([-r[j][1], r[j][0]])) / math.hypot(*d))

        t = [((h["path"][0][:2] - p[i]) @ r[i], wide(h)) for h in some[j]["holes"]]
        return min(a - w for a, w in t), max(a + w for a, w in t)

    gone, gaps = set(), []
    for i, j in sorted(cKDTree(p).query_pairs(22)):
        v = p[j] - p[i]
        if (
            i not in gone
            and j not in gone
            and r[i] @ r[j] < 0.85
            and math.hypot(*v) < 3
            and abs(some[i]["z"] - some[j]["z"]) < 3
        ):
            # (but for the end of one cover and the beginning of the next, back to back: each has one half of a tube that is open at the other end)
            if r[i] @ r[j] < -0.85:
                gaps.append(p[i])
                continue
            # (they part right at the mouth: the wall of the narrower would stand across the way of the other)
            gone.add(min(i, j, key=lambda k: max(h["wide"] for h in some[k]["holes"])))
            continue
        if (
            i in gone
            or j in gone
            or r[i] @ r[j] < 0.85
            or abs(v @ np.array([-r[i][1], r[i][0]])) > 4
            or abs(some[i]["z"] - some[j]["z"]) > 3
        ):
            continue
        a, b = reach(i, i), reach(i, j)
        if min(a[1], b[1]) - max(a[0], b[0]) > 1.5:
            gone.add(i if a[1] - a[0] < b[1] - b[0] - 0.1 else j)
            continue
        for k, o, side in ((i, j, 1 if b[0] > a[0] else 0), (j, i, 0 if b[0] > a[0] else 1)):
            own, other = reach(k, k), reach(k, o)
            most = (own[1] + other[0]) / 2 if side else -(own[0] + other[1]) / 2
            (x, up), g = some[k]["ends"][side], some[k]
            g["ends"][side] = (max(1.0, min(x, most), (own[1] if side else -own[0]) + 0.2), up)
            # (nor does a wall stand before the other's way)
            if x > most:
                g["wings"] = [w for w in g["wings"] if ((w[0][:2] - p[k]) @ r[k] > (own[0] + own[1]) / 2) != bool(side)]
    for i, g in enumerate(some):
        t = [reach(i, i)] if len(g["holes"]) == 1 else []
        g["wings"] = [w for w in g["wings"] if not any(a + 0.25 < (w[0][:2] - p[i]) @ r[i] < b - 0.25 for a, b in t)]
    print(
        "gaps of less than 3 m between two covers:",
        len(gaps),
        *("%.5f,%.5f" % (b, a) for a, b in (np.column_stack(degrees(*np.array(gaps).T[:2])) if gaps else [])),
    )
    return [g for i, g in enumerate(some) if i not in gone]


def unblocked(some, roofs):
    """No front stands along the open side of a gallery, as high as that lies: where a way goes off from the road in it into the mountain, or out of it, the step in the land that was taken for the front's is the edge of the roof."""
    lines = [
        (g["rows"][k : k + 2, 2 * side : 2 * side + 2], g["rows"][k : k + 2, 5].mean())
        for g in roofs
        for side in (0, 1)
        if g["open"] >> side & 1
        for k in range(len(g["rows"]) - 1)
    ]
    if not lines:
        return some
    ends, floor = np.array([q for q, _ in lines]), np.array([z for _, z in lines])
    tree, stay, gone = cKDTree(ends.mean(1)), [], []
    for g in some:
        r = g["u"] / math.hypot(*g["u"])
        low, high = -g["ends"][0][0], g["ends"][1][0]
        near = [k for k in tree.query_ball_point(g["o"], 45) if abs(floor[k] - g["z"]) < 2.5]
        v = ends[near] - g["o"]
        t, s = np.sort(v @ r, 1), v @ np.array([-r[1], r[0]])
        along_ = (np.abs(np.diff(s, axis=1)[:, 0]) < 0.6 * (t[:, 1] - t[:, 0])) & (s.mean(1) > -2) & (s.mean(1) < 5)
        if np.maximum(0, np.minimum(t[:, 1], high) - np.maximum(t[:, 0], low))[along_].sum() > 0.6 * (high - low):
            gone.append(g["o"])
        else:
            stay.append(g)
    print(
        "fronts along the open side of a gallery, left out:",
        len(gone),
        *("%.5f,%.5f" % (b, a) for a, b in (np.column_stack(degrees(*np.array(gone).T)) if gone else [])),
    )
    return stay


def indoors(some, roofs):
    """No wall of a front stands in a gallery: that has its own. What of it lies outside stays, if that is a metre or more."""
    cut = gone = 0
    ring = [np.vstack([g["rows"][:, :2], g["rows"][::-1, 2:4]]) for g in roofs]
    low, high = np.array([q.min(0) for q in ring]), np.array([q.max(0) for q in ring])
    for g in some:
        stay = []
        for w in g["wings"]:
            n = max(2, int(math.dist(w[0][:2], w[1][:2]) / 0.25))
            t = (np.arange(n) + 0.5) / n
            p = w[0][:2] + (w[1] - w[0])[:2] * t[:, None]
            free = np.ones(n, bool)
            for i in np.flatnonzero((low < p.max(0)).all(1) & (high > p.min(0)).all(1)):
                a, b = ring[i], np.roll(ring[i], -1, 0)
                up = (a[:, 1] > p[:, 1:]) != (b[:, 1] > p[:, 1:])
                rise = np.where(a[:, 1] == b[:, 1], 1, b[:, 1] - a[:, 1])
                free &= (up & (p[:, :1] < a[:, 0] + (p[:, 1:] - a[:, 1]) * (b[:, 0] - a[:, 0]) / rise)).sum(1) % 2 == 0
            if free.all():
                stay.append(w)
                continue
            # (the longest piece outside)
            edge = np.flatnonzero(np.diff(np.concatenate([[0], free, [0]])))
            a, b = max(zip(edge[::2], edge[1::2]), key=lambda r: r[1] - r[0], default=(0, 0))
            if (b - a) / n * math.dist(w[0][:2], w[1][:2]) < 1:
                gone += 1
                continue
            stay.append(np.array([w[0] + (w[1] - w[0]) * a / n, w[0] + (w[1] - w[0]) * b / n]))
            cut += 1
        g["wings"] = stay
    print(f"walls of fronts in galleries: {gone} left out, {cut} shorter")
    return some


# Metres of a front's coping, as the app draws it (0.38), and a little; and the least an underpass is made lower for it.
COPING, LEAST = 0.42, 2.2


def walled(some):
    """Each front is a wall round its openings: wide enough for them, and with its coping over them. At the end of a gallery the roof is only some decimetres thicker than the opening is high: there the wall goes up into that. Of an underpass
    nobody has measured how high it is: that is a little lower under its wall."""
    raised, lowered, wider = 0, 0, 0
    for g in some:
        r = g["u"] / math.hypot(*g["u"])
        v = np.array([-r[1], r[0]])
        top, low, high = g["top"], [], []
        for h in g["holes"]:
            d = h["path"][1][:2] - h["path"][0][:2]
            half, t, floor = (
                h["wide"] / 2 / max(0.3, float(d @ v) / math.hypot(*d)),
                float((h["path"][0][:2] - g["o"]) @ r),
                h["path"][0][2] - g["z"],
            )
            low.append(t - half)
            high.append(t + half)
            if h["under"] and floor + h["high"] + COPING > top:
                new = max(min(h["high"], LEAST), top - COPING - floor)
                lowered += new < h["high"]
                h["high"] = new
            g["top"] = max(g["top"], floor + h["high"] + COPING)
        raised += g["top"] > top
        ends = [
            (max(v, least), g["top"] if up > top - 0.01 else up)
            for (v, up), least in zip(g["ends"], (0.2 - min(low), max(high) + 0.2))
        ]
        wider += any(a[0] > b[0] + 0.01 for a, b in zip(ends, g["ends"]))
        g["ends"] = ends
    print(
        f"fronts up to {COPING} m higher for their coping: {raised}, underpasses lower: {lowered}, fronts wider than they were: {wider}",
        flush=True,
    )
    return some


def room(some):
    """Where two tubes lie side by side and closer together than they are usually wide, each is as wide as the room leaves it, with a wall of 0.4 m between them, but no less than three quarters of what is usual: or the wall and the slope of the one
    stood in the opening of the other. (Two tracks 4 m apart whose tunnel begins askew have a front each: there it is 0.2 m, and half as wide as usual.)"""

    def line(h):
        """Its way in and its first 20 m, and from where on it is a tube."""
        run, start, d = run_of(h["path"]), h["path"][0], h["first"] - h["path"][0]
        before = np.arange(math.hypot(*d[:2]), 0.3, -0.5) / max(0.3, math.hypot(*d[:2]))
        return np.vstack(
            [
                start + d * before[:, None],
                [along(h["path"], float(s)) for s in np.arange(0, min(20.0, run[-1]) + 0.01, 0.5)],
            ]
        ), len(before)

    all_ = [(i, h, *line(h)) for i, g in enumerate(some) for h in g["holes"]]
    less = {}
    for a, b in cKDTree([h["path"][0][:2] for _, h, _, _ in all_]).query_pairs(45):
        (_, h, p, m), (_, o, q, n) = all_[a], all_[b]
        if len(p) < m + 3 or len(q) < n + 3:
            continue
        d, e = (p[m + 2] - p[m])[:2], (q[n + 2] - q[n])[:2]
        if d @ e < 0.7 * math.hypot(*d) * math.hypot(*e):
            continue
        away = np.hypot(p[:, None, 0] - q[None, :, 0], p[:, None, 1] - q[None, :, 1])
        # (beside each other, not one before the other; and not one over the other. Where both are in the open there is room)
        beside = (np.abs(((p[:, None, :2] - q[None, :, :2]) @ d) / math.hypot(*d)) < 1) & (
            np.abs(p[:, None, 2] - q[None, :, 2]) < 3
        )
        beside[:m, :n] = False
        if not beside.any():
            continue
        near, both = float(away[beside].min()), (h["wide"] + o["wide"]) / 2
        wall, least = (0.2, 0.55) if {h["sort"], o["sort"]} <= {RAIL, NARROW} else (0.4, 0.75)
        if near < both + wall and near > least * both + wall:
            for k in (a, b):
                less[k] = min(less.get(k, 1), (near - wall) / both)
    for k, f in less.items():
        all_[k][1]["wide"] *= f
    print(
        f"openings with less room than usual: {len(less)}, the narrowest {min(less.values(), default=1):.2f} of that",
        flush=True,
    )
    return some


def ending(some):
    """The way in to a front ends where the tube of another one begins: between two tunnels that follow each other there are often less than the 22 m it is looked at for, and it took the land off the other's tube."""
    tubes = [(h["path"], h["wide"] / 2, h["high"]) for g in some for h in g["holes"]]
    of = np.repeat(np.arange(len(some)), [len(g["holes"]) for g in some])
    tree, shorter = cKDTree([t[0][0][:2] for t in tubes]), 0

    def free_(i, h, first):
        """Of a way in that begins there: metres from the front, and whether it is outside of all others' tubes at each."""
        start, d = h["path"][0], first - h["path"][0]
        long = math.hypot(*d[:2])
        t, half = np.arange(0.25, long + 0.01, 0.25), max(0.5, h["wide"] / 2 - 0.5)
        if not len(t):
            return t, np.ones(0, bool)
        across = np.array([d[1], -d[0]]) / long
        p = start[:2] + d[:2] * (t / long)[:, None]
        p, z = p[:, None] + across * np.linspace(-half, half, 7)[None, :, None], start[2] + d[2] * t / long
        free = np.ones(len(t), bool)
        for k in tree.query_ball_point(start[:2], long + INSIDE + 4):
            if of[k] == i:
                continue
            q, wide, high = tubes[k]
            for n, (a, b) in enumerate(zip(q, q[1:])):
                e = (b - a)[:2]
                l = math.hypot(*e)
                if l < 0.01:
                    continue
                v = p - a[:2]
                s, x = v @ e / l, np.abs(v @ [e[1], -e[0]]) / l
                floor = a[2] + (b[2] - a[2]) * np.clip(s / l, 0, 1)
                free &= ~(
                    (s > (0.2 if n == 0 else 0)) & (s < l) & (x < wide - 0.15) & (z[:, None] < floor + high - 0.3)
                ).any(1)
        return t, free

    for i, g in enumerate(some):
        for h in g["holes"]:
            start, d = h["path"][0], h["first"] - h["path"][0]
            long = math.hypot(*d[:2])
            if long < 0.5:
                continue
            t, free = free_(i, h, h["first"])
            if free.all():
                continue
            # (up to the other's wall, and the land's step has to stand there, too)
            new = max(0.3, float(t[int(np.argmin(free))]) - 0.5)
            if new >= long:
                continue
            # (on the way itself: that may bend, and a wall beside it was cut. But not where its middle leaps to the side, as where the survey's line forks right there)
            on = h["at"]([-new])[0]
            h["first"] = (
                on
                if math.dist(on[:2], start[:2]) < new + 0.1 and free_(i, h, on)[1].all()
                else start + d * (new / long)
            )
            shorter += 1
    print(f"ways in that end at another front's tube: {shorter}", flush=True)
    return some


def clear(some):
    """No wall of a front stands in the way into another, or in its tube, nor one beside a road in that: each front was found by itself, and where one stands behind another, or askew to it, its wall reached into the other's opening. Of a
    wall beside the way in stays what is outside from its front on, if that is a metre or more; the front itself ends before it. (What lies over a tube stays: the app lets it end above the ceiling.)"""
    cut = gone = ends = 0

    def ways(g):
        """What has to be free: each a line, its middle, half as wide as the way; its first piece goes from up to 8 m before the front to that."""
        out = []
        for h in g["holes"]:
            q, d = h["path"], h["first"][:2] - h["path"][0][:2]
            # (two of its points may be the same)
            if math.hypot(*d) <= 1:
                d = next((d for d in q[0][:2] - q[1:, :2] if math.hypot(*d) > 0.01), np.array([g["u"][1], -g["u"][0]]))
            d = d / math.hypot(*d)
            run = run_of(q)
            inside = np.concatenate([q[run < INSIDE], along(q, min(INSIDE, run[-1]))[None]])
            out.append((np.concatenate([[[*(q[0][:2] + d * 8), q[0][2]]], inside]), h["wide"] / 2, h["high"]))
        return out

    way = [ways(g) for g in some]

    def free(p, up, floor, some_):
        """Which of some places on a wall, that is so high there and stands on a floor of that height, are in none of these ways."""
        ok = np.ones(len(p), bool)
        for q, half, high in some_:
            for a, b in zip(q, q[1:]):
                d = (b - a)[:2]
                long = math.hypot(*d)
                if long < 0.01:
                    continue
                v = p - a[:2]
                s, x = v @ d / long, np.abs(v @ [d[1], -d[0]]) / long
                z = a[2] + (b[2] - a[2]) * np.clip(s / long, 0, 1)
                ok &= ~((s > 0) & (s < long) & (x < half + 0.1) & (up > z + 0.3) & (floor < z + high - 0.3))
        return ok

    p = np.array([g["o"] for g in some])
    beside = [[] for _ in some]
    for i, j in cKDTree(p).query_pairs(60):
        beside[i].append(j)
        beside[j].append(i)
    for i, g in enumerate(some):
        r, stay = g["u"] / math.hypot(*g["u"]), []
        others = [w for j in beside[i] for w in way[j]]
        for w in g["wings"]:
            n = max(2, int(math.dist(w[0][:2], w[1][:2]) / 0.1))
            q = w[0] + (w[1] - w[0]) * ((np.arange(n) + 0.5) / n)[:, None]
            ok = free(q[:, :2], q[:, 2] + g["z"], g["z"], others)
            # (across its own way it ends, too. That may bend before the front, and is only known to a metre: a wall at its edge stays)
            across = ~free(
                q[:, :2], q[:, 2] + g["z"], g["z"], [(line[:2], half - 1.3, high) for line, half, high in way[i]]
            )
            if across.any():
                ok[int(np.argmax(across)) :] = False
            if ok.all():
                stay.append(w)
                continue
            # (a wall that only begins further out would stand there by itself)
            a = int(np.argmax(ok)) if ok[:6].any() else n
            b = a + int(np.argmin(np.concatenate([ok[a:], [False]])))
            if (b - a) * 0.1 < 1:
                gone += 1
                continue
            stay.append(np.array([w[0] + (w[1] - w[0]) * a / n, w[0] + (w[1] - w[0]) * b / n]))
            cut += 1
        g["wings"] = stay
        if not beside[i]:
            continue
        d = [(h["path"][1] - h["path"][0])[:2] for h in g["holes"]]
        half = [h["wide"] / 2 / max(0.3, float(e @ [-r[1], r[0]]) / math.hypot(*e)) for h, e in zip(g["holes"], d)]
        t = [float((h["path"][0][:2] - g["o"]) @ r) for h in g["holes"]]
        for side, sign, own in (
            (0, -1, -min(a - b for a, b in zip(t, half))),
            (1, 1, max(a + b for a, b in zip(t, half))),
        ):
            far, up = g["ends"][side]
            x = np.arange(own + 0.2, far, 0.05)
            # (its top goes down from a little beside the opening to its end)
            begin = min(far, own + 0.9)
            high = np.interp(x, [begin, max(far, begin + 0.01)], [g["top"], up])
            ok = free(g["o"] + r * (sign * x)[:, None], high + g["z"], g["z"], others) if len(x) else np.ones(0, bool)
            if ok.all():
                continue
            k = int(np.argmin(ok))
            new = max(own + 0.2, float(x[k]) - 0.1)
            g["ends"][side] = (new, float(np.interp(new, [begin, max(far, begin + 0.01)], [g["top"], up])))
            ends += 1
    print(
        f"walls in the way of another front or their own: {gone} left out, {cut} shorter, and {ends} ends of fronts",
        flush=True,
    )
    return some


# What of the survey's roads goes over a floor besides those of `sort_of`: on foot; and where one of its squares or links does.
SMALL = {
    "1m Weg": PATH,
    "1m Wegfragment": PATH,
    "2m Wegfragment": PATH,
    "Klettersteig": PATH,
    "Platz": LANE,
    "Verbindung": LANE,
}


def above(some, cache):
    """The ways that go over a floor nearly along it, each as far as it does: at a flat crossing neither the place nor the direction alone says which of the two somebody is on, but which of them is nearer."""
    # The floors in straight pieces: where one begins, its direction, how long, how steep and how far beside its middle the app has somebody in it (`TunnelFloors`), and whether rails lie on it.
    # (Only where the app knows a floor from both mouths: the halves end within 12 m of each other, and go towards each other.)
    halves = [
        (i, h, h["path"][-1], h["path"][-1][:2] - h["path"][-2][:2]) for i, g in enumerate(some) for h in g["holes"]
    ]
    is_rail, met = [h["sort"] in (RAIL, NARROW) for _, h, _, _ in halves], set()
    for a, b in cKDTree(np.array([e[:2] for _, _, e, _ in halves])).query_pairs(12):
        (i, _, e, d), (j, _, f, r) = halves[a], halves[b]
        if (
            i != j
            and is_rail[a] == is_rail[b]
            and abs(e[2] - f[2]) < 1.5
            and d @ r < -0.7 * math.hypot(*d) * math.hypot(*r)
        ):
            met |= {a, b}
    p = []
    for k, (_, h, _, _) in enumerate(halves):
        if k in met:
            q = h["path"]
            # (the other half may begin some metres further in)
            q = np.concatenate([q, [q[-1] + (q[-1] - q[-2]) * 6 / math.dist(q[-1][:2], q[-2][:2])]])
            for a, b in zip(q, q[1:]):
                long = math.dist(a[:2], b[:2])
                p.append((*a, *((b - a)[:2] / long), long, (b[2] - a[2]) / long, h["wide"] / 2 + 2, is_rail[k]))
    p = np.array(p)
    many = np.ceil(p[:, 5]).astype(int) + 1
    of = np.repeat(np.arange(len(p)), many)
    s = np.arange(len(of)) - np.repeat(np.cumsum(many) - many, many)
    places = p[of, :2] + p[of, 3:5] * np.minimum(s, p[of, 5])[:, None]
    tree, room = cKDTree(places), p[:, 7].max() + 2
    square = lambda q: np.floor(q[:, 0] / 32).astype(np.int64) << 32 | np.floor(q[:, 1] / 32).astype(np.int64)
    near, out, long = (
        np.unique(np.concatenate([square(places + [x, y]) for x in (-32, 0, 32) for y in (-32, 0, 32)])),
        [],
        0.0,
    )
    for name in ("rail", "road"):
        x = swiss_lines.Lines(cache, name)
        built, kind = x.word("KUNSTBAUTE"), x.word("OBJEKTART")
        means = x.word("VERKEHRSMI") if name == "rail" else np.full(len(kind), "")
        some, lines, sorts = (
            np.unique(np.repeat(np.arange(len(kind)), x.t["counts"])[np.isin(square(x.points), near)]),
            [],
            [],
        )
        for i in some:
            sort = sort_of(name, kind[i], means[i])
            if sort is None:
                sort = SMALL.get(kind[i])
            if sort is not None and built[i] not in COVERED and x.t["counts"][i] > 1 and run_of(x[i])[-1] >= 1:
                lines.append(x[i])
                sorts.append(sort)
        # Every metre of them, and which way it goes there; of each the floors that are nearest.
        runs = [run_of(q) for q in lines]
        s = [np.arange(0, r[-1], 1.0) for r in runs]
        which, s = np.repeat(np.arange(len(s)), [len(v) for v in s]), np.concatenate(s)
        a, b = (
            np.concatenate(
                [
                    np.stack([np.interp(np.clip(s_ + d, 0, r[-1]), r, q[:, c]) for c in range(3)], -1)
                    for q, r, s_ in zip(lines, runs, np.split(s, np.flatnonzero(np.diff(which)) + 1))
                ]
            )
            for d in (0, 1)
        )
        to = (b - a)[:, :2] / np.maximum(1e-9, np.hypot(*(b - a)[:, :2].T))[:, None]
        # (all that are near enough: of 24 some were missing where floors lie side by side, and which ones hung on their order)
        far, js = tree.query(a[:, :2], 64, distance_upper_bound=room)
        k, m = np.nonzero(np.isfinite(far))
        f, v = p[of[js[k, m]]], a[k, :2] - p[of[js[k, m]], :2]
        far = (v * f[:, 3:5]).sum(1)
        good = (
            (f[:, 8] == (name == "rail"))
            & (np.abs((f[:, 3:5] * to[k]).sum(1)) > 0.8)
            & (np.abs(v[:, 0] * f[:, 4] - v[:, 1] * f[:, 3]) < f[:, 7] + 2)
            & (far > -2)
            & (far < f[:, 5] + 2)
            & (a[k, 2] - f[:, 2] - f[:, 6] * far > 2.5)
        )
        on = np.unique(k[good])
        for part in np.split(on, np.flatnonzero((np.diff(on) > 4) | (np.diff(which[on]) > 0)) + 1) if len(on) else []:
            q, run = lines[which[part[0]]], runs[which[part[0]]]
            from_, end = max(0, s[part[0]] - 2), min(run[-1], s[part[-1]] + 2)
            if end - from_ < 1:
                continue
            line = np.concatenate(
                [along(q, from_)[None], q[(run > from_ + 0.05) & (run < end - 0.05)], along(q, end)[None]]
            )
            out.append((sorts[which[part[0]]], simple(line * [1, 1, 0], 0.15)[:, :2]))
            long += end - from_
    print(
        f"ways over a floor nearly along it: {len(out)}, {long / 1000:.1f} km, of railways {sum(k in (RAIL, NARROW) for k, _ in out)}",
        flush=True,
    )
    return out


# Metres outside of a gallery's open edge up to which the app sets the land as low as it is there (`LandCut.far`), and inside of it from which on a way runs in the gallery itself; and the highest over its floor that is still beside it, not a bridge.
BESIDE = 2.5, 0.7, 2.0
# What of the survey's ways lies on the land: no bridges, and nothing covered. (`k_W`: not known.) And metres from a way's middle to its edge (`TunnelMesh.edges`).
ON_LAND = ["Keine", "Treppe", "Furt", "Staudamm", "k_W"]
HALF = {RAIL: 1.75, NARROW: 1.3, MOTORWAY: 4.3, ROAD: 3.5, LANE: 1.8, PATH: 1.0}


def beside(roofs, cache):
    """How high the ways lie that run right beside a gallery's open edges, on the land: the app takes away what is left of the step there, down to what lies a little further out, and took a path along the pillars with it, and half a motorway. Of each corner, for the left and the
    right edge from it to the next, metres over the floor (the highest of them), as `beside` of the gallery; none: -inf."""
    at_, of = [], []
    for i, g in enumerate(roofs):
        q = g["rows"]
        g["beside"] = np.full((len(q), 2), -np.inf)
        for side in (0, 1):
            if not g["open"] >> side & 1:
                continue
            e, other = q[:, 2 * side : 2 * side + 2], q[:, 2 - 2 * side : 4 - 2 * side]
            for k, (a, b) in enumerate(zip(e, e[1:])):
                d = (b - a) / math.dist(a, b)
                out = np.array([d[1], -d[0]]) * (1 if np.array([d[1], -d[0]]) @ (a - other[k]) > 0 else -1)
                for t in np.linspace(0, 1, int(math.dist(a, b)) + 2):
                    at_.append((*(a + (b - a) * t), *out, q[k, 5] + (q[k + 1, 5] - q[k, 5]) * t))
                    of.append((i, k, side))
    at_, of = np.array(at_), np.array(of)
    tree, square = (
        cKDTree(at_[:, :2]),
        lambda q: np.floor(q[:, 0] / 32).astype(np.int64) << 32 | np.floor(q[:, 1] / 32).astype(np.int64),
    )
    near = np.unique(np.concatenate([square(at_[:, :2] + [x, y]) for x in (-32, 0, 32) for y in (-32, 0, 32)]))
    for name in ("rail", "road"):
        x = swiss_lines.Lines(cache, name)
        built, kind = x.word("KUNSTBAUTE"), x.word("OBJEKTART")
        means = x.word("VERKEHRSMI") if name == "rail" else np.full(len(kind), "")
        some = np.unique(np.repeat(np.arange(len(kind)), x.t["counts"])[np.isin(square(x.points), near)])
        sorts = {
            i: sort_of(name, kind[i], means[i]) if sort_of(name, kind[i], means[i]) is not None else SMALL.get(kind[i])
            for i in some
            if built[i] in ON_LAND and x.t["counts"][i] > 1
        }
        # Every half metre of them, and what of the edges is near.
        p, _, line = x.pieces([i for i in some if sorts.get(i) is not None], 0.5)
        half = np.array([HALF[sorts[i]] for i in line])
        near_ = tree.sparse_distance_matrix(cKDTree(p[:, :2]), BESIDE[0] + half.max() + 0.5, output_type="coo_matrix")
        i, j = near_.row, near_.col
        v = p[j, :2] - at_[i, :2]
        out, up = (v * at_[i, 2:4]).sum(1), p[j, 2] - at_[i, 4]
        ok = (
            (np.abs(v[:, 0] * at_[i, 3] - v[:, 1] * at_[i, 2]) < 0.8)
            & (out > -BESIDE[1])
            & (out < BESIDE[0] + half[j])
            & (up < BESIDE[2])
            & (up > -20)
        )
        for (r, k, side), z in zip(of[i[ok]], up[ok]):
            roofs[r]["beside"][k, side] = max(roofs[r]["beside"][k, side], z)
    long = [
        math.dist(g["rows"][k, 2 * side : 2 * side + 2], g["rows"][k + 1, 2 * side : 2 * side + 2])
        for g in roofs
        for k, side in zip(*np.nonzero(np.isfinite(g["beside"])))
    ]
    print(
        f"galleries with a way right beside an open edge: {sum(np.isfinite(g['beside']).any() for g in roofs)}, along {sum(long):.0f} m of it",
        flush=True,
    )
    return roofs


UNIT = 4_000_000


def passages(net, some):
    """The roads' tunnels that are longer than one looks in from both ends: each as one line from mouth to mouth, for whoever goes through. As high as the survey says, and at its ends as the land there."""
    place = lambda p: tuple(np.round(p[:2], 1))
    lift, out, seen = {place(m["way"][0]): f["lift"] for f in some for m in f["mouths"] if "moved" not in m}, [], set()
    none = []
    for f in some:
        for m in f["mouths"]:
            if m["sort"] not in (MOTORWAY, ROAD, LANE) or m["start"][0] in net.gone:
                continue
            q = net.through(*m["start"])
            if q is None:
                none.append(m)
                continue
            a, b, r = place(q[0]), place(q[-1]), run_of(q)
            if r[-1] < 2 * INSIDE or a == b or frozenset((a, b)) in seen:
                continue
            seen.add(frozenset((a, b)))
            q = along(q, np.linspace(0, r[-1], int(r[-1] / 10) + 2))
            q[:, 2] += np.linspace(lift.get(a, 0.0), lift.get(b, 0.0), len(q))
            # (what counts is how high it is so many metres in: to 0.3 m, and 5 m to the side)
            out.append((m["sort"], simple(q * [0.06, 0.06, 1], 0.3) / [0.06, 0.06, 1]))
    print(
        "  through",
        len(out),
        "tunnels,",
        round(sum(run_of(q)[-1] for _, q in out) / 1000),
        "km;",
        len(none),
        "mouths lead to no other:",
        *[
            f"{y:.4f},{x:.4f} ({run_of(m['way'])[-1]:.0f} m, {m['end']})"
            for m in none[:40]
            for x, y in [degrees(*m["way"][0][:2])]
        ],
        flush=True,
    )
    return out


def write(some, roofs, through, over, to):
    """ "SNTN", a version and how long the rest is unpacked, then packed with raw deflate: the numbers of fronts, wings, holes, tracks, points, galleries, their corners and their ways, passages and their places, upper ways and theirs, then the columns one after the other (`tunnel_file.NAMES`), each with its length before it.
    Numbers are folded (`step`: with a sign), those of a place are the difference to the one before. Metres are centimetres, but for `fill`, `deep`, `earth` (decimetres).
    A front: its middle (quarters of a millionth of a degree east and north, centimetres above the sea), which way its right is (hundredths of a degree from the east to the north), its top, how far it reaches to the left and
    to the right and how high it is there, how far behind it the land is to be filled up, how many wings and holes. A wing: its two ends (east, north, top). A hole: what goes in (bits 0-2), round (8), one sees through (16),
    a bridge ends there or the land falls away right before it (32), the survey has its mouth further out (64), an underpass (128); its width and height, how far behind the front the land begins, up to where that is to be raised over the tube, how many tracks and points; the place before the front from which on the land goes; the tracks beside its middle; the points of its floor, and how much lower than at the front its ceiling is over each.
    A gallery: its middle, as a front's; what goes in (bits 0-2), open on the left (8) and on the right (16), what is beyond its first end (bits 5-6: the open, another, a tunnel) and its last (7-8); its ceiling; how many corners and ways
    more than one; those, metres to the right of the first. A corner: left and right edge, and the floor, each from the corner before; how far the way lies from the left edge; the roof's height over the floor on both sides; and how far down the highest way is that runs beside the left and the right edge
    from there to the next (`beside`): decimetres below two metres over the floor, and one more; 0: none does.
    A passage: what goes through (bits 0-2) and how many places; each of those from the one before, also from one passage to the next: east and north (as a front's), and centimetres above the sea.
    An upper way, one that goes over a floor nearly along it: what goes there and how many places, written like a passage's, without their height."""
    lon, lat = degrees(*np.array([g["o"] for g in some]).T)
    order = np.lexsort((lon, np.floor(lat * 40)))
    some, lon, lat = [some[i] for i in order], lon[order], lat[order]
    lon, lat = np.rint(lon * UNIT).astype(int), np.rint(lat * UNIT).astype(int)

    def local(i, q):
        """(as `LocalFrame.metres`)"""
        q = np.atleast_2d(q)
        a, b = degrees(q[:, 0], q[:, 1])
        a0, b0 = lon[i] / UNIT, lat[i] / UNIT
        k = 40_075_016.685578488 * math.cos(math.radians(b0))
        y = lambda v: 0.5 - np.log((1 + np.sin(np.radians(v))) / (1 - np.sin(np.radians(v)))) / (4 * math.pi)
        return np.column_stack([(a - a0) / 360 * k, (y(b0) - y(b)) * k])

    cm = lambda v: int(round(float(v) * 100))
    fold = lambda v: v * 2 if v >= 0 else -v * 2 - 1

    def number(v):
        out = bytearray()
        while v > 127:
            out.append(v & 127 | 128)
            v >>= 7
        out.append(v)
        return out

    col, last = {k: bytearray() for k in tunnel_file.NAMES}, dict(lon=0, lat=0, z=0)

    def put(k, v):
        if v < 0:
            raise ValueError(f"{k}: {v}")
        col[k] += number(v)

    def step(k, v):
        col[k] += number(fold(v))

    count = dict(wings=0, holes=0, tracks=0, points=0)
    for i, g in enumerate(some):
        for k, v in (("lon", int(lon[i])), ("lat", int(lat[i])), ("z", cm(g["z"]))):
            step(k, v - last[k])
            last[k] = v
        a = local(i, np.array([g["o"], g["o"] + g["u"]]))
        u = a[1] - a[0]
        put("turn", int(round(math.degrees(math.atan2(u[1], u[0])) * 100)) % 36000)
        put("top", cm(g["top"]))
        for k, (v, up) in zip(("left", "right"), g["ends"]):
            put(k, cm(v))
            put(k + "Up", cm(up))
        put("fill", int(round(g["fill"] * 10)))
        put("parts", len(g["wings"]) | len(g["holes"]) << 2)
        for w in g["wings"]:
            count["wings"] += 1
            for (x, y), up in zip(local(i, w[:, :2]), w[:, 2]):
                step("wingAt", cm(x))
                step("wingAt", cm(y))
                step("wingUp", cm(up))
        for h in g["holes"]:
            count["holes"] += 1
            put(
                "kind",
                h["sort"] | h["arch"] << 3 | h["through"] << 4 | h["bridge"] << 5 | h["moved"] << 6 | h["under"] << 7,
            )
            put("wide", cm(h["wide"]))
            put("high", cm(h["high"]))
            put("deep", int(round(h["deep"] * 10)))
            put("earth", int(round(h["earth"] * 10)))
            put("many", len(h["tracks"]) | len(h["path"]) << 3)
            x, y = local(i, h["first"][:2])[0]
            step("before", cm(x))
            step("before", cm(y))
            step("beforeUp", cm(h["first"][2] - g["z"]))
            for t in h["tracks"]:
                step("tracks", cm(t))
                count["tracks"] += 1
            for v in h["crown"]:
                put("wayLow", max(0, cm(h["high"]) - cm(v)))
            was = (0, 0, 0)
            for (x, y), up in zip(local(i, h["path"][:, :2]), h["path"][:, 2] - g["z"]):
                p = cm(x), cm(y), cm(up)
                step("way", p[0] - was[0])
                step("way", p[1] - was[1])
                step("wayUp", p[2] - was[2])
                was = p
                count["points"] += 1
    # The galleries.
    mid = np.array([(g["rows"][[0, -1], :2] + g["rows"][[0, -1], 2:4]).sum(0) / 4 for g in roofs])
    glon, glat = degrees(*mid.T)
    order = np.lexsort((glon, np.floor(glat * 40)))
    # (from here on `local` is asked round these)
    roofs, lon, lat = (
        [roofs[i] for i in order],
        np.rint(glon[order] * UNIT).astype(int),
        np.rint(glat[order] * UNIT).astype(int),
    )
    count |= dict(roofs=len(roofs), corners=0, ways=0)
    last = dict(lon=0, lat=0, z=0)
    for i, g in enumerate(roofs):
        q, z = g["rows"], g["rows"][len(g["rows"]) // 2, 5]
        for k, v in (("lon", int(lon[i])), ("lat", int(lat[i])), ("z", cm(z))):
            step("roof" + k, v - last[k])
            last[k] = v
        others = [t for t in g["tracks"] if abs(t) > 0.5][:7]
        put("roofKind", g["sort"] | g["open"] << 3 | g["ends"][0] << 5 | g["ends"][1] << 7)
        put("roofHigh", cm(g["high"]))
        put("roofMany", len(others) | len(q) << 3)
        for t in others:
            step("roofWays", cm(t))
            count["ways"] += 1
        at_, was = np.column_stack([local(i, q[:, :2]), local(i, q[:, 2:4]), q[:, 5] - z]), np.zeros(5, int)
        for p, r, b in zip(at_, q, g["beside"]):
            p = np.array([cm(v) for v in p])
            for v in p[:4] - was[:4]:
                step("cornerAt", int(v))
            step("cornerFloor", int(p[4] - was[4]))
            put("cornerWay", cm(r[4]))
            put("cornerUp", cm(r[6]))
            put("cornerUp", cm(r[7]))
            for v in b:
                put("cornerBeside", 0 if v < -20 else 1 + int(math.ceil((BESIDE[2] - v) * 10)))
            was = p
            count["corners"] += 1
    # The passages.
    count |= dict(through=len(through), places=0)
    last = np.zeros(3, int)
    for kind, q in sorted(through, key=lambda x: tuple(x[1][0][:2])):
        put("through", kind | len(q) << 3)
        for p in np.rint(np.column_stack([*(np.array(degrees(q[:, 0], q[:, 1])) * UNIT), q[:, 2] * 100])).astype(int):
            step("throughAt", int(p[0] - last[0]))
            step("throughAt", int(p[1] - last[1]))
            step("throughUp", int(p[2] - last[2]))
            last = p
            count["places"] += 1
    # The ways over them.
    count |= dict(over=len(over), ends=0)
    last = np.zeros(2, int)
    for kind, q in sorted(over, key=lambda x: tuple(x[1][0])):
        put("over", kind | len(q) << 3)
        for p in np.rint(np.column_stack(degrees(q[:, 0], q[:, 1])) * UNIT).astype(int):
            step("overAt", int(p[0] - last[0]))
            step("overAt", int(p[1] - last[1]))
            last = p
            count["ends"] += 1
    raw = struct.pack("<12I", len(some), *count.values()) + b"".join(
        struct.pack("<I", len(col[k])) + bytes(col[k]) for k in tunnel_file.NAMES
    )
    z = zlib.compressobj(9, zlib.DEFLATED, -15)
    packed = b"SNTN" + struct.pack("<II", tunnel_file.VERSION, len(raw)) + z.compress(raw) + z.flush()
    # (what the app's reader refuses never takes the place of a file it reads)
    if bad := tunnel_file.refused(*tunnel_file.read(packed)):
        sys.exit(f"nothing written: the app would refuse {len(bad)} numbers, as {bad[:10]}")
    to.write_bytes(packed)
    print(f"{len(some)} fronts, {count}: {to.stat().st_size / 1e3:.0f} kB")


def main():
    a = argparse.ArgumentParser()
    a.add_argument("--cache", type=pathlib.Path, required=True)
    a.add_argument("--kept", type=pathlib.Path, default=pathlib.Path.home() / "Library/Caches/santiago-tunnels")
    a.add_argument("--out", type=pathlib.Path, default=OUT)
    a.add_argument(
        "--only", default="rail,road", help="rail or road: measure the land of these only, and write nothing"
    )
    o = a.parse_args()
    names = [n for n in ("rail", "road") if n in o.only.split(",")]
    if set(names) != set(o.only.split(",")):
        a.error(f"--only {o.only}: rail, road or both")
    o.kept.mkdir(parents=True, exist_ok=True)
    swiss_lines.fetch(o.cache)
    out, roofs, through = [], [], []
    for name in names:
        net = Net(o.cache, name)
        m = net.mouths()
        m = [x for x in m if x["built"] != "Unterfuehrung"]
        some = [frame(g) for g in fronts(m)]
        measured(o.kept, some, name)
        word = [fit(f) for f in some]
        far = [f for f, w in zip(some, word) if w == "no cover"]
        beyond(o.kept, far, name)
        word = [
            "no cover" if w == "no cover" and fit(f) != "fits" else "fits" if w == "no cover" else w
            for f, w in zip(some, word)
        ]
        moved = later(o.kept, [f for f, w in zip(some, word) if w == "no step"], name)
        new = [frame(g) for _, g in moved]
        measured(o.kept, new, "moved-" + name)
        for (old, _), f in zip(moved, new):
            if fit(f) == "fits":
                k = next(i for i, x in enumerate(some) if x is old)
                some[k], word[k] = f, "fits further in"
        fits = [f for f, w in zip(some, word) if w.startswith("fits")]
        print(name, len(m), "mouths on", len(some), "fronts:", dict(collections.Counter(word)), flush=True)
        # The galleries are no tunnels: the fronts at their beginning go, and where one ends in the mountain there is another.
        strips, lines, _ = tunnel_galleries.strips(net, o.kept, WIDE, HIGH)
        pieces, walls = roofed(net, strips, fits)
        roofs += pieces
        left = collections.defaultdict(list)
        whole = net.opened(lines)
        for x in whole.mouths():
            if x["built"] != "Unterfuehrung":
                left[tuple(np.round(x["way"][0][:2], 1)), x["sort"]].append(x)
        stay = []
        for f in fits:
            for m in f["mouths"]:
                new = left.pop((tuple(np.round(m["p"][:2], 1)), m["sort"]), []) if "moved" not in m else [m]
                m["is"] = bool(new)
                if new:
                    m.update({k: new[0][k] for k in ("way", "before", "free", "end", "strip", "built", "start")})
            f["mouths"] = [m for m in f["mouths"] if m["is"]]
            if f["mouths"]:
                stay.append(f)
        known = {tuple(np.round(m["p"][:2], 1)) for f in some for m in f["mouths"]}
        more = [frame(g) for g in fronts([x for (p, _), v in left.items() for x in v if p not in known])]
        measured(o.kept, more, "ends-" + name)
        word = [closed(f, walls) if any(m["strip"] for m in f["mouths"]) else fit(f) for f in more]
        fits = stay + [f for f, w in zip(more, word) if w == "fits"] + underpasses(net, o.kept)
        pair(fits)
        through += passages(whole, fits)
        print(
            "  with",
            len(pieces),
            "pieces of galleries",
            len(stay),
            "of these fronts, and",
            dict(collections.Counter(word)),
            "at the ends of galleries",
            flush=True,
        )
        out += shaped(fits)
    if len(names) < 2:
        print("measured, and nothing written: that takes rail and road")
        return
    roofs = beside(single(roofs), o.cache)
    out = ending(clear(room(walled(indoors(unblocked(apart(alone(out)), roofs), roofs)))))
    all_ = [h for g in out for h in g["holes"]]
    lids = [h["lids"] for h in all_ if h["lids"] > 0.3]
    print(
        f"openings {len(all_)}: with a ceiling that comes down behind them {sum(h['high'] - min(h['crown']) > 0.1 for h in all_)}, with land raised further in than 3 m {sum(h['earth'] > 3 for h in all_)}, over the middle by more than 0.3 m {len(lids)} (at most {max(lids, default=0):.1f})",
        flush=True,
    )
    write(out, roofs, through, above(out, o.cache), o.out)


if __name__ == "__main__":
    main()
