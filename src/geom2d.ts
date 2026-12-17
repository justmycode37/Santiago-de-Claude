import { segAt } from './geo.ts';
export { segAt };

export type Pt = readonly [number, number, ...number[]] | readonly number[];
export type XY = [x: number, y: number];

export function inRing(x: number, y: number, ring: readonly Pt[]): boolean {
  let inside = false;
  for (let i = 0, j = ring.length - 1; i < ring.length; j = i++) {
    const xi = ring[i][0], yi = ring[i][1], xj = ring[j][0], yj = ring[j][1];
    if ((yi > y) !== (yj > y) && x < (xj - xi) * (y - yi) / (yj - yi) + xi) inside = !inside;
  }
  return inside;
}

export function segT(x: number, y: number, ax: number, ay: number, bx: number, by: number): number {
  const dx = bx - ax, dy = by - ay, l2 = dx * dx + dy * dy;
  return l2 > 1e-12 ? Math.max(0, Math.min(1, ((x - ax) * dx + (y - ay) * dy) / l2)) : 0;
}

export function segDist(x: number, y: number, ax: number, ay: number, bx: number, by: number): number {
  const t = segT(x, y, ax, ay, bx, by);
  return Math.hypot(x - ax - (bx - ax) * t, y - ay - (by - ay) * t);
}

export function lineDist(x: number, y: number, line: readonly Pt[]): number {
  if (line.length === 1) return Math.hypot(x - line[0][0], y - line[0][1]);
  let best = Infinity;
  for (let i = 1; i < line.length; i++) best = Math.min(best, segDist(x, y, line[i - 1][0], line[i - 1][1], line[i][0], line[i][1]));
  return best;
}

export function cumLength(pts: readonly Pt[]): number[] {
  const out = [0];
  for (let k = 1; k < pts.length; k++) out.push(out[k - 1] + Math.hypot(pts[k][0] - pts[k - 1][0], pts[k][1] - pts[k - 1][1]));
  return out;
}

export function pointAtLength<P extends Pt>(pts: readonly P[], cum: ArrayLike<number>, s: number): number[] {
  if (pts.length < 2) return pts[0].slice();
  const k = segAt(cum, s), a = pts[k - 1], b = pts[k], l = cum[k] - cum[k - 1];
  const t = l > 0 && s > cum[k - 1] ? Math.min(1, (s - cum[k - 1]) / l) : 0;
  return Array.from(a, (v, i) => v + (b[i] - v) * t);
}

export function nearestOnLine(pts: readonly Pt[], cum: ArrayLike<number>, x: number, y: number): { s: number; d: number; i: number; t: number } | null {
  let best: { s: number; d: number; i: number; t: number } | null = null;
  for (let i = 0; i + 1 < pts.length; i++) {
    const a = pts[i], b = pts[i + 1], t = segT(x, y, a[0], a[1], b[0], b[1]);
    const d = Math.hypot(x - a[0] - (b[0] - a[0]) * t, y - a[1] - (b[1] - a[1]) * t);
    if (!best || d < best.d) best = { s: cum[i] + (cum[i + 1] - cum[i]) * t, d, i, t };
  }
  return best;
}

export class SegmentGrid {
  readonly segs: number[] = [];
  readonly tags: number[] = [];
  private cells = new Map<string, number[]>();
  private seen: number[] = [];
  private stamp = 0;
  readonly cell: number;
  constructor(cell: number) { this.cell = cell; }
  get size() { return this.tags.length; }

  add(ax: number, ay: number, bx: number, by: number, tag = -1): number {
    const i = this.tags.length;
    this.segs.push(ax, ay, bx, by);
    this.tags.push(tag);
    this.seen.push(0);
    const c = this.cell;
    for (let gx = Math.floor(Math.min(ax, bx) / c); gx <= Math.floor(Math.max(ax, bx) / c); gx++) {
      for (let gy = Math.floor(Math.min(ay, by) / c); gy <= Math.floor(Math.max(ay, by) / c); gy++) {
        const k = gx + ',' + gy, list = this.cells.get(k);
        if (list) list.push(i); else this.cells.set(k, [i]);
      }
    }
    return i;
  }

  addLine(line: readonly Pt[], tag = -1) {
    for (let k = 1; k < line.length; k++) this.add(line[k - 1][0], line[k - 1][1], line[k][0], line[k][1], tag);
  }

  inBox(x0: number, y0: number, x1: number, y1: number, visit: (i: number) => boolean | void): boolean {
    const c = this.cell, stamp = ++this.stamp;
    for (let gx = Math.floor(x0 / c); gx <= Math.floor(x1 / c); gx++) {
      for (let gy = Math.floor(y0 / c); gy <= Math.floor(y1 / c); gy++) {
        const list = this.cells.get(gx + ',' + gy);
        if (list) for (const i of list) {
          if (this.seen[i] === stamp) continue;
          this.seen[i] = stamp;
          if (visit(i)) return true;
        }
      }
    }
    return false;
  }

  near(x: number, y: number, r: number, visit: (i: number) => boolean | void): boolean {
    return this.inBox(x - r, y - r, x + r, y + r, visit);
  }

  seg(i: number): [ax: number, ay: number, bx: number, by: number] {
    const s = this.segs;
    return [s[4 * i], s[4 * i + 1], s[4 * i + 2], s[4 * i + 3]];
  }

  dist(i: number, x: number, y: number): number {
    const s = this.segs;
    return segDist(x, y, s[4 * i], s[4 * i + 1], s[4 * i + 2], s[4 * i + 3]);
  }

  closest(x: number, y: number, within: number, skip?: number): number {
    let best = -1, bestD = within;
    this.near(x, y, within, (i) => {
      if (skip !== undefined && this.tags[i] === skip) return;
      const d = this.dist(i, x, y);
      if (d <= bestD) { bestD = d; best = i; }
    });
    return best;
  }
}
