"""Where swisstopo's land of half a metre (swissALTI3D) has an upright step: a retaining wall is one of a cell or two. Lines along them, straight where the wall is, the low side on the left."""

import math
import numpy as np
from scipy import ndimage

CELL = 0.5
# Metres over a metre and a half across: from the first on a step begins, down to the second it goes on.
HIGH, LOW = 0.9, 0.45


def across(h, x, y, nx, ny, d):
    """The height so many metres up the slope from cells, between the four round it."""
    return ndimage.map_coordinates(h, [y + ny * d / CELL, x + nx * d / CELL], order=1, mode="nearest", cval=np.nan)


def steps(h):
    """Cells of a grid (rows to the north) that are the steepest across a step, where that is within them to a tenth of a cell, and the way up; and which are strong."""
    k = np.where(np.isfinite(h), h, np.nanmedian(h))
    gy, gx = ndimage.sobel(k, 0) / (8 * CELL), ndimage.sobel(k, 1) / (8 * CELL)
    g = np.hypot(gx, gy)
    y, x = np.nonzero(g > 0.4)
    nx, ny = gx[y, x] / g[y, x], gy[y, x] / g[y, x]
    a, b, c = (ndimage.map_coordinates(g, [y + ny * t, x + nx * t], order=1, mode="nearest") for t in (-1, 0, 1))
    top = (b >= a) & (b > c)
    x, y, nx, ny, a, b, c = (v[top] for v in (x, y, nx, ny, a, b, c))
    off = np.clip((a - c) / np.minimum(-1e-9, 2 * (a - 2 * b + c)), -0.5, 0.5)
    v = {d: across(k, x, y, nx, ny, off * CELL + d) for d in (-2.0, -1.25, -0.75, 0.75, 1.25, 2.0)}
    high = v[0.75] - v[-0.75]
    # (to both sides it is flatter: a bank as steep as that all the way is none)
    side = np.maximum(np.abs(v[2.0] - v[0.75]), np.abs(v[-0.75] - v[-2.0])) / 1.25
    ok = (high > LOW) & (side < 0.8 * high / 1.5)
    keep = lambda q: q[ok]
    return (
        keep(x) + keep(off) * keep(nx),
        keep(y) + keep(off) * keep(ny),
        keep(nx),
        keep(ny),
        keep(high),
        keep(x),
        keep(y),
    )


def chains(h):
    """Lines of such cells, one after the other, with a strong one in each: places in cells and the height of the step."""
    X, Y, nx, ny, high, x, y = steps(h)
    at = np.full(h.shape, -1, np.int64)
    at[y, x] = np.arange(len(x))
    used, out = np.zeros(len(x), bool), []

    def on(i, turn):
        """The next cell along the wall, with the low side to the left for turn = 1."""
        tx, ty = -ny[i] * -turn, nx[i] * -turn
        best, to = 0.3, -1
        for dy in (-2, -1, 0, 1, 2):
            for dx in (-2, -1, 0, 1, 2):
                r, c = y[i] + dy, x[i] + dx
                if not (0 <= r < h.shape[0] and 0 <= c < h.shape[1]) or (j := at[r, c]) < 0 or j == i or used[j]:
                    continue
                ex, ey = X[j] - X[i], Y[j] - Y[i]
                d = math.hypot(ex, ey)
                if d < 0.3 or d > 2.6:
                    continue
                go, like = (ex * tx + ey * ty) / d, nx[i] * nx[j] + ny[i] * ny[j]
                if go < 0.35 or like < 0.2:
                    continue
                s = go * 0.6 + like * 0.4 - 0.22 * d - 0.15 * abs(high[j] - high[i]) / max(high[i], 0.5)
                if s > best - 1:
                    best, to = s + 1, j
        return to

    for i in np.argsort(-high):
        if used[i] or high[i] < HIGH:
            continue
        used[i] = True
        line = [i]
        for turn in (1, -1):
            j, some = i, []
            while (j := on(j, turn)) >= 0:
                used[j] = True
                some.append(j)
            line = line + some if turn == 1 else some[::-1] + line
        # (what lies beside the line, the second cell of a slanting one, is of it)
        for j in line:
            used[
                at[max(0, y[j] - 1) : y[j] + 2, max(0, x[j] - 1) : x[j] + 2].ravel()[
                    at[max(0, y[j] - 1) : y[j] + 2, max(0, x[j] - 1) : x[j] + 2].ravel() >= 0
                ]
            ] = True
        if len(line) > 8:
            out.append((np.column_stack([X[line], Y[line]]), high[line]))
    return out


def fitted(p, most=0.22, least=1.2):
    """A line of cells as a wall is built: straight pieces through the cells' middle, that meet at corners."""
    keep, todo = {0, len(p) - 1}, [(0, len(p) - 1)]
    while todo:
        a, b = todo.pop()
        if b - a < 3:
            continue
        v = p[b] - p[a]
        e = p[a + 1 : b] - p[a]
        off = (
            np.abs(e[:, 0] * v[1] - e[:, 1] * v[0]) / max(1e-9, math.hypot(*v))
            if math.hypot(*v) > 0.5
            else np.hypot(*e.T)
        )
        k = int(off.argmax())
        if off[k] > most * 1.6:
            keep.add(a + 1 + k)
            todo += [(a, a + 1 + k), (a + 1 + k, b)]
    k = sorted(keep)

    # each piece through its own cells; where two meet is the corner, unless that is far away
    def through(a, b):
        q = p[a : b + 1] if b - a < 4 else p[a + 1 : b]
        m = q.mean(0)
        u, s, w = np.linalg.svd(q - m, full_matrices=False)
        return m, w[0]

    lines = [through(a, b) for a, b in zip(k, k[1:])]
    out = [lines[0][0] + lines[0][1] * ((p[0] - lines[0][0]) @ lines[0][1])]
    for (m, d), (n, e), i in zip(lines, lines[1:], k[1:]):
        c = d[0] * e[1] - d[1] * e[0]
        q = p[i]
        if abs(c) > 0.05:
            t = ((n - m)[0] * e[1] - (n - m)[1] * e[0]) / c
            if math.hypot(*(m + d * t - q)) < 1.0:
                q = m + d * t
        out.append(q)
    out.append(lines[-1][0] + lines[-1][1] * ((p[-1] - lines[-1][0]) @ lines[-1][1]))
    out = np.array(out)
    far = np.concatenate([[True], np.hypot(*np.diff(out, axis=0).T) > 0.3])
    return out[far]
