// Pure geometry for the tilted map's x-ray layer: line meshes, tunnel portals, stairs (docs/map-terrain.md)
import { SegmentGrid } from './geom2d.ts';
export const KIND = { walk: 0, walkUnder: 1, walkArrow: 2, walkCasing: 3, walkTread: 4 } as const;
export type Kind = typeof KIND[keyof typeof KIND];
export const KINDS = 5;
export const LINE_ORDER: Kind[] = [KIND.walkCasing, KIND.walkUnder, KIND.walk, KIND.walkTread, KIND.walkArrow];
export interface LineMesh { lines: Float32Array; box: number[] }
export class MeshBuilder {
  private parts: number[][] = [];
  path(pts: readonly (readonly number[])[], closed: boolean, kind: Kind) {
    const n = pts.length, part = (this.parts[LINE_ORDER.indexOf(kind)] ||= []);
    for (let i = 0; i < (closed ? n : n - 1); i++) {
      const a = pts[i], b = pts[(i + 1) % n];
      if (a[0] === b[0] && a[1] === b[1] && a[2] === b[2]) continue;
      const prev = closed || i > 0 ? pts[(i + n - 1) % n] : a, next = closed || i + 2 < n ? pts[(i + 2) % n] : b;
      part.push(prev[0], prev[1], prev[2], a[0], a[1], a[2], b[0], b[1], b[2], next[0], next[1], next[2], kind);
    }
  }
  build(): LineMesh {
    const lines = new Float32Array(this.parts.flat()), box = [Infinity, Infinity, Infinity, -Infinity, -Infinity, -Infinity];
    for (let i = 0; i < lines.length; i += 13)
      for (const o of [3, 6])
        for (let c = 0; c < 3; c++) [box[c], box[c + 3]] = [Math.min(box[c], lines[i + o + c]), Math.max(box[c + 3], lines[i + o + c])];
    return { lines, box };
  }
}
function gridOf(lines: XY[][]): SegmentGrid {
  const g = new SegmentGrid(50);
  lines.forEach((l, i) => g.addLine(l, i));
  return g;
}
export const nearLines = (lines: XY[][], within: number, index = gridOf(lines)): ((p: XY) => boolean) =>
  (p) => index.closest(p[0], p[1], within) >= 0;
export function tunnelPortals(pieces: XY[][], portalAt: (p: XY) => boolean = () => true, minLength = 40): XY[] {
  const lines = pieces.filter((l) => l.length >= 2), near = gridOf(lines), parent = lines.map((_, i) => i);
  const root = (i: number): number => (parent[i] === i ? i : (parent[i] = root(parent[i])));
  const free: [number, XY][] = [], len = new Map<number, number>();
  lines.forEach((l, i) => {
    for (const end of [l[0], l[l.length - 1]]) {
      const other = near.closest(end[0], end[1], 3, i);
      if (other < 0) free.push([i, end]);
      else parent[root(i)] = root(near.tags[other]);
    }
  });
  lines.forEach((l, i) => {
    let d = 0;
    for (let k = 1; k < l.length; k++) d += Math.hypot(l[k][0] - l[k - 1][0], l[k][1] - l[k - 1][1]);
    len.set(root(i), (len.get(root(i)) ?? 0) + d);
  });
  return free.filter(([p, end]) => len.get(root(p))! >= minLength && portalAt(end)).map(([, end]) => end);
}
export function sloped(xy: number[][], z: number[], lift: (i: number) => boolean = () => false): number[][] {
  const along = [0];
  for (let i = 1; i < xy.length; i++) along.push(along[i - 1] + Math.hypot(xy[i][0] - xy[i - 1][0], xy[i][1] - xy[i - 1][1]));
  const total = along[along.length - 1], changes: [number, number, number][] = [];
  for (let i = 1; i < xy.length; i++) {
    const dz = z[i] - z[i - 1];
    if (!dz) continue;
    const mid = (along[i] + along[i - 1]) / 2, run = lift(i) ? 0 : Math.min(total, Math.abs(dz) * 1.65);
    const a = Math.min(Math.max(mid - run / 2, 0), total - run);
    changes.push([a, a + run, dz]);
  }
  if (!changes.length) return xy.map((p, i) => [p[0], p[1], z[i]]);
  const marks: [number, number][] = along.map((d) => [d, 0]);
  for (const [a, b] of changes) marks.push(...(a === b ? [[a, 1], [a, 0]] : [[a, 0], [b, 0]]) as [number, number][]);
  const out: number[][] = [];
  for (const [d, before] of marks.sort((x, y) => x[0] - y[0] || y[1] - x[1])) {
    let k = 1, h = z[0];
    while (k < along.length - 1 && along[k] < d) k++;
    const seg = along[k] - along[k - 1], f = seg ? Math.min(1, Math.max(0, (d - along[k - 1]) / seg)) : 0;
    for (const [a, b, dz] of changes) h += b === a ? ((before ? d > b : d >= b) ? dz : 0) : d >= b ? dz : d > a ? (dz * (d - a)) / (b - a) : 0;
    const p = [xy[k - 1][0] + (xy[k][0] - xy[k - 1][0]) * f, xy[k - 1][1] + (xy[k][1] - xy[k - 1][1]) * f, h], last = out[out.length - 1];
    if (!last || Math.hypot(p[0] - last[0], p[1] - last[1]) > 1e-6 || Math.abs(p[2] - last[2]) > 1e-6) out.push(p);
  }
  return out;
}
export function stairTreads(pts: number[][]): number[][] {
  const out: number[][] = [];
  const sloping = (i: number) => Math.hypot(pts[i][0] - pts[i - 1][0], pts[i][1] - pts[i - 1][1]) >= 0.05 && pts[i][2] !== pts[i - 1][2];
  for (let i = 1; i < pts.length; i++) {
    if (!sloping(i)) continue;
    let j = i;
    const dir = Math.sign(pts[i][2] - pts[i - 1][2]);
    while (j + 1 < pts.length && sloping(j + 1) && Math.sign(pts[j + 1][2] - pts[j][2]) === dir) j++;
    const z0 = pts[i - 1][2], dz = pts[j][2] - z0, n = Math.max(1, Math.round(Math.abs(dz) / 0.75));
    for (let k = 1; k < n; k++) {
      const h = z0 + (dz * k) / n;
      let m = i;
      while (m < j && (pts[m][2] - h) * dir < 0) m++;
      const [ax, ay, az] = pts[m - 1], [bx, by, bz] = pts[m], f = (h - az) / (bz - az), len = Math.hypot(bx - ax, by - ay);
      out.push([ax + (bx - ax) * f, ay + (by - ay) * f, h, (bx - ax) / len, (by - ay) / len]);
    }
    i = j;
  }
  return out;
}
