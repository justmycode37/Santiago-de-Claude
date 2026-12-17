// What the tilted map's x-ray layer draws (app/xray-layer.ts, docs/map-terrain.md): the journey's walk and rides at
// their real heights, as lines; where a walk's stairs go (sloped(), stairTreads()); and where road tunnels begin and
// end (app/xray.ts).
//
// Pure geometry, no map and no WebGL: tested by tools/test_xray_geometry.mts.

import { SegmentGrid } from './geom2d.ts';

/** What a line is: the layer gives each kind its own width and colour. */
export const KIND = {
  /** The journey's walk where it leaves the street, at its floor's height: up (a footbridge, a deck) … */
  walk: 0,
  /** … and under ground: drawn over everything too (it is the way to go), in a lighter colour. */
  walkUnder: 1,
  /** The arrows on the walk, the way it goes, as on the flat map. */
  walkArrow: 2,
  /** The walk's dark edge, as on the flat map. */
  walkCasing: 3,
  /** The steps drawn across the walk where it goes up or down a stair. */
  walkTread: 4,
} as const;
export type Kind = typeof KIND[keyof typeof KIND];
export const KINDS = 5;

/** What the layer draws of one thing. */
export interface LineMesh {
  /** Thirteen numbers a line: the point before it, its two ends, the point after it (x, y, z each, metres) and its
   *  kind. The points before and after (the line's own end where it has no neighbour) let the layer join the lines of
   *  a path without a seam. In LINE_ORDER. */
  lines: Float32Array;
  /** The box round all of it (local metres): x0, y0, z0, x1, y1, z1; a thing off the screen is not drawn. */
  box: number[];
}

/** The order lines are drawn in: the walk's edge first, its arrows over all. */
export const LINE_ORDER: Kind[] = [KIND.walkCasing, KIND.walkUnder, KIND.walk, KIND.walkTread, KIND.walkArrow];

/** Collects lines, kept in LINE_ORDER. */
export class MeshBuilder {
  private parts: number[][] = [];
  /** One continuous line through `pts` (x, y, z), closed back to its start or not. */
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
    const lines = new Float32Array(this.parts.flat());
    const box = [Infinity, Infinity, Infinity, -Infinity, -Infinity, -Infinity];
    for (let i = 0; i < lines.length; i += 13) for (const o of [3, 6]) for (let c = 0; c < 3; c++) {
      const v = lines[i + o + c];
      if (v < box[c]) box[c] = v;
      if (v > box[c + 3]) box[c + 3] = v;
    }
    return { lines, box };
  }
}

// ---------------------------------------------------------------- road tunnels

/** Pieces of tunnel closer than this (m) at an end are one tunnel (the map's tiles cut them). */
const JOIN = 3;
/** A tunnel shorter than this (m: an underpass under a road) gets no icons. */
const MIN_TUNNEL = 40;

/** Where road tunnels begin and end: the ends of the pieces (in metres) that do not lie on another piece, of tunnels
 *  at least `minLength` long. `portalAt`: whether an end is one to show (not where the map's data stops). */
export function tunnelPortals(pieces: XY[][], portalAt: (p: XY) => boolean = () => true, minLength = MIN_TUNNEL): XY[] {
  const lines = pieces.filter((l) => l.length >= 2);
  const near = segmentsOf(lines);
  const parent = lines.map((_, i) => i);
  const root = (i: number): number => (parent[i] === i ? i : (parent[i] = root(parent[i])));
  const free: { piece: number; end: XY }[] = [];
  lines.forEach((l, i) => {
    for (const end of [l[0], l[l.length - 1]]) {
      const other = near.closest(end[0], end[1], JOIN, i);
      if (other < 0) free.push({ piece: i, end });
      else parent[root(i)] = root(near.tags[other]);
    }
  });
  const length = new Map<number, number>();
  lines.forEach((l, i) => {
    let d = 0;
    for (let k = 1; k < l.length; k++) d += Math.hypot(l[k][0] - l[k - 1][0], l[k][1] - l[k - 1][1]);
    length.set(root(i), (length.get(root(i)) ?? 0) + d);
  });
  return free.filter((f) => length.get(root(f.piece))! >= minLength && portalAt(f.end)).map((f) => f.end);
}

/** Whether a point lies within `within` metres of any of `lines`. */
export function nearLines(lines: XY[][], within: number): (p: XY) => boolean {
  const index = segmentsOf(lines);
  return (p) => index.closest(p[0], p[1], within) >= 0;
}

/** The lines' segments in a grid of 50 m cells, each tagged with its line's index. */
function segmentsOf(lines: XY[][]): SegmentGrid {
  const grid = new SegmentGrid(50);
  lines.forEach((l, i) => grid.addLine(l, i));
  return grid;
}

// ---------------------------------------------------------------- the walk's stairs

/** A change of level is drawn as a stair: one clean straight slope, RUN metres along the walk for each metre up or
 *  down (a real stair's 17 cm rise on 28 cm treads), no longer than it needs to be; its steps are drawn across it
 *  (stairTreads), about STEP metres apart in height (fewer and larger than real ones, so they read from afar). A lift
 *  goes straight up or down. */
const RUN = 1.65, STEP = 0.75;

/** The walk's points (x, y metres), with the height each is drawn at: level, and where it changes level, a straight
 *  slope no longer than it needs to be, centred on where the walk changes level (moved inwards where the walk begins
 *  or ends too soon for it); a point is put in where each slope begins and ends. `lift(i)`: the change between points
 *  i − 1 and i is a lift: straight up or down. */
export function sloped(xy: number[][], z: number[], lift: (i: number) => boolean = () => false): number[][] {
  // distance along the walk to each point
  const along = [0];
  for (let i = 1; i < xy.length; i++) along.push(along[i - 1] + Math.hypot(xy[i][0] - xy[i - 1][0], xy[i][1] - xy[i - 1][1]));
  const total = along[along.length - 1];
  // each change: where its slope begins and ends along the walk, and from and to which height
  const changes: { a: number; b: number; from: number; to: number }[] = [];
  for (let i = 1; i < xy.length; i++) {
    const dz = z[i] - z[i - 1];
    if (!dz) continue;
    const mid = (along[i] + along[i - 1]) / 2;
    const run = lift(i) ? 0 : Math.min(total, Math.abs(dz) * RUN);
    const a = Math.min(Math.max(mid - run / 2, 0), total - run);
    changes.push({ a, b: a + run, from: z[i - 1], to: z[i] });
  }
  if (!changes.length) return xy.map((p, i) => [p[0], p[1], z[i]]);
  const point = (d: number) => {
    let k = 1;
    while (k < along.length - 1 && along[k] < d) k++;
    const seg = along[k] - along[k - 1], f = seg ? Math.min(1, Math.max(0, (d - along[k - 1]) / seg)) : 0;
    return [xy[k - 1][0] + (xy[k][0] - xy[k - 1][0]) * f, xy[k - 1][1] + (xy[k][1] - xy[k - 1][1]) * f];
  };
  // the height at a distance along the walk (just before it, `before`: a lift's foot)
  const height = (d: number, before = false) => {
    let h = z[0];
    for (const c of changes) {
      if (c.b === c.a) { if (before ? d > c.b : d >= c.b) h += c.to - c.from; }
      else if (d >= c.b) h += c.to - c.from;
      else if (d > c.a) h += (c.to - c.from) * (d - c.a) / (c.b - c.a);
    }
    return h;
  };
  // the walk's own points and the ends of each slope (a lift: its foot and its top, at one spot), in order
  const marks: { d: number; before?: boolean }[] = along.map((d) => ({ d }));
  for (const c of changes) {
    if (c.a === c.b) marks.push({ d: c.a, before: true }, { d: c.a });
    else marks.push({ d: c.a }, { d: c.b });
  }
  marks.sort((x, y) => x.d - y.d || (x.before ? -1 : 0) - (y.before ? -1 : 0));
  const out: number[][] = [];
  for (const m of marks) {
    const q = point(m.d), p = [q[0], q[1], height(m.d, m.before)];
    const last = out[out.length - 1];
    if (!last || Math.hypot(p[0] - last[0], p[1] - last[1]) > 1e-6 || Math.abs(p[2] - last[2]) > 1e-6) out.push(p);
  }
  return out;
}

/** The steps across a walk's slopes (from sloped()): for each, the middle of its edge (x, y, z) and the way the walk
 *  goes there (ux, uy, a unit vector). A stair is the run of sloping pieces between two level ones (the walk's own
 *  points may lie on it, where it turns): its steps are spread evenly over all of it. A lift has none. */
export function stairTreads(pts: number[][]): number[][] {
  const out: number[][] = [];
  const sloping = (i: number) => {
    const len = Math.hypot(pts[i][0] - pts[i - 1][0], pts[i][1] - pts[i - 1][1]);
    return len >= 0.05 && pts[i][2] !== pts[i - 1][2];
  };
  for (let i = 1; i < pts.length; i++) {
    if (!sloping(i)) continue;
    let j = i;
    while (j + 1 < pts.length && sloping(j + 1) && Math.sign(pts[j + 1][2] - pts[j][2]) === Math.sign(pts[i][2] - pts[i - 1][2])) j++;
    // the stair from point i − 1 to point j: its steps at even heights along it
    const z0 = pts[i - 1][2], dz = pts[j][2] - z0, n = Math.max(1, Math.round(Math.abs(dz) / STEP));
    for (let k = 1; k < n; k++) {
      const h = z0 + dz * k / n;
      let m = i;
      while (m < j && (pts[m][2] - h) * Math.sign(dz) < 0) m++;
      const [ax, ay, az] = pts[m - 1], [bx, by, bz] = pts[m];
      const f = (h - az) / (bz - az), len = Math.hypot(bx - ax, by - ay);
      out.push([ax + (bx - ax) * f, ay + (by - ay) * f, h, (bx - ax) / len, (by - ay) / len]);
    }
    i = j;
  }
  return out;
}
