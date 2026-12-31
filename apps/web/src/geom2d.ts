import { clamp, segAt } from './geo.ts';
export { segAt };
export type Pt = readonly [number, number, ...number[]] | readonly number[];
export type XY = [x: number, y: number];
export const inRing = (x: number, y: number, ring: readonly Pt[]): boolean =>
  ring.reduce(
    (inside, [xi, yi], i) =>
      (([xj, yj]) => (yi > y !== yj > y && x < ((xj - xi) * (y - yi)) / (yj - yi) + xi ? !inside : inside))(
        ring[(i || ring.length) - 1],
      ),
    false,
  );
export const segT = (x: number, y: number, ax: number, ay: number, bx: number, by: number): number =>
  ((dx, dy) => ((l2) => (l2 > 1e-12 ? clamp(((x - ax) * dx + (y - ay) * dy) / l2, 0, 1) : 0))(dx * dx + dy * dy))(
    bx - ax,
    by - ay,
  );
export const segDist = (x: number, y: number, ax: number, ay: number, bx: number, by: number): number =>
  ((t) => Math.hypot(x - ax - (bx - ax) * t, y - ay - (by - ay) * t))(segT(x, y, ax, ay, bx, by));
export const lineDist = (x: number, y: number, line: readonly Pt[]): number =>
  line.length === 1
    ? Math.hypot(x - line[0][0], y - line[0][1])
    : Math.min(...line.slice(1).map((p, i) => segDist(x, y, line[i][0], line[i][1], p[0], p[1])));
export function cumLength(pts: readonly Pt[]): number[] {
  let s = 0;
  return pts.length ? pts.map((p, k) => (k ? (s += Math.hypot(p[0] - pts[k - 1][0], p[1] - pts[k - 1][1])) : 0)) : [0];
}
export const pointAtLength = <P extends Pt>(pts: readonly P[], cum: ArrayLike<number>, s: number): number[] =>
  pts.length < 2
    ? pts[0].slice()
    : ((k) =>
        ((a, b, l) =>
          ((t) => Array.from(a, (v, i) => v + (b[i] - v) * t))(
            l > 0 && s > cum[k - 1] ? Math.min(1, (s - cum[k - 1]) / l) : 0,
          ))(pts[k - 1], pts[k], cum[k] - cum[k - 1]))(segAt(cum, s));
export const nearestOnLine = (pts: readonly Pt[], cum: ArrayLike<number>, x: number, y: number) =>
  pts.slice(0, -1).reduce<{ s: number; d: number; i: number; t: number } | null>((best, a, i) => {
    const b = pts[i + 1],
      t = segT(x, y, a[0], a[1], b[0], b[1]),
      d = Math.hypot(x - a[0] - (b[0] - a[0]) * t, y - a[1] - (b[1] - a[1]) * t);
    return !best || d < best.d ? { s: cum[i] + (cum[i + 1] - cum[i]) * t, d, i, t } : best;
  }, null);
export const TARGET = 44;
export interface BarSpan {
  kind: 'ride' | 'gap';
  x0: number;
  x1: number;
}
export interface BarTarget {
  lo: number;
  hi: number;
  kind: 'ride' | 'gap';
  parts: number[];
}
export function barTargets(spans: readonly BarSpan[], W: number, min = TARGET): BarTarget[] {
  if (!spans.length) return [];
  const t: BarTarget[] = spans.map((s, i) => ({ lo: s.x0, hi: s.x1, kind: s.kind, parts: [i] })),
    w = (x: BarTarget) => x.hi - x.lo;
  [t[0].lo, t[t.length - 1].hi] = [0, W];
  const dissolve = (i: number) => {
    const g = t[i],
      a = t[i - 1],
      b = t[i + 1];
    if (a && b) a.hi = b.lo = (g.lo + g.hi) / 2;
    else if (a) a.hi = g.hi;
    else if (b) b.lo = g.lo;
    return t.splice(i, 1);
  };
  for (;;) {
    const gi = t.length > 1 ? t.findIndex((x) => x.kind === 'gap' && w(x) < min) : -1;
    if (gi >= 0 && dissolve(gi)) continue;
    const ri = t.reduce((b, x, i) => (x.kind === 'ride' && w(x) < min && (b < 0 || w(x) < w(t[b])) ? i : b), -1);
    if (ri < 0) break;
    const r = t[ri],
      before = t[ri - 1],
      after = t[ri + 1];
    const pick = (k: BarTarget['kind'], dir: number) =>
      [before, after].filter((x): x is BarTarget => !!x && x.kind === k).sort((p, q) => dir * (w(p) - w(q)))[0];
    const gap = pick('gap', -1);
    if (gap) {
      const need = min - w(r);
      if (w(gap) - need < min) dissolve(t.indexOf(gap));
      else if (gap === before) [gap.hi, r.lo] = [gap.hi - need, r.lo - need];
      else [gap.lo, r.hi] = [gap.lo + need, r.hi + need];
      continue;
    }
    const other = pick('ride', 1);
    if (!other) break;
    const [p, q] = other === before ? [before, r] : [r, after];
    t.splice(ri - (other === before ? 1 : 0), 2, { ...p, hi: q.hi, parts: [...p.parts, ...q.parts] });
  }
  return t;
}
