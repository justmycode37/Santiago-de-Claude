// What is dug into the ground of the 3D map, as shapes: ways down to underpasses and tunnel mouths, retaining walls and quays (docs/map-terrain.md).
// The land that is drawn is too coarse to be cut. So each of them has `lids`: the pieces of drawn land that lie over it. The layer (app/map13-dug.ts)
// takes those out of the picture, and what lies below is seen. All of it goes by the land as it is drawn, or there would be gaps.
import { clamp } from './geo.ts';

/** The squares the files are made of, and those the shapes are. */
export const DUG_Z = 12,
  CELL_Z = 15;
/** `p`: millionths of a degree, 5 cm of the foot over the sea and of the height, half metres to both sides; each less the one before. The land is on its right. `dry` 1: no water before it. */
export type DugWall = { dry: number; p: number[] };
/** A tunnel's front as in TunnelFile.swift: metres round `at`, and above its floor. */
export type DugHole = {
  /** 0 to 5: railway, narrow gauge, motorway, road, lane, path; 8: an arch; 128: an underpass. */
  kind: number;
  wide: number;
  high: number;
  before: number[];
  tracks: number[];
  /** The middle of its floor inwards, and how much lower the ceiling is there. */
  line: number[][];
};
export type DugFront = {
  at: LngLat;
  sea: number;
  turn: number;
  top: number;
  left: [number, number];
  right: [number, number];
  wings: number[][];
  holes: DugHole[];
};
export type DugCell = { walls: DugWall[]; fronts: DugFront[] };
/** How high the land is drawn at a place, metres east and north; nothing where there is none yet. */
export type Land = (x: number, y: number) => number | undefined;
export type ToXY = (p: LngLat) => [number, number];
type XY = readonly [number, number];
type V = readonly [number, number, number];
/** A way down, for who drives on it: from the front (`s` = 0) outwards, and inwards with less than nothing. `z`: its floor as it is drawn, at each `s` from its left edge to its right one. */
export type Ramp = {
  x: number;
  y: number;
  out: XY;
  right: XY;
  half: number;
  s: number[];
  z: number[][];
  rail: boolean;
};
/** `misses`: some of it is not there, as the land under it is not yet. */
export type Dug = { lids: Float32Array; solids: Float32Array; linings: Float32Array; ramps: Ramp[]; misses: boolean };
/** What drives somewhere: on rails, on a street (a tram on either), and where to, if one knows. */
export type Drives = { rail: boolean; road: boolean; to: XY | null };

/** Numbers of a corner of `solids` and `linings`: place, metres over the foot (of a floor: under the land), tone, metres inside. */
export const CORNER = 6;
export const TONE = { wall: 0, road: 1, bed: 2, track: 3, water: 4, ground: 5 } as const;
/** Metres the lids lie over the land that is drawn: it is known to some decimetres only. The edges round them reach as high, as a kerb. */
const KERB = 0.22,
  STEP = 2,
  /** Metres a tube is built inwards; how far a way goes on until it has come up, and how steeply. */
  INSIDE = 24,
  RUN_UP = 24,
  STEEP = 0.13,
  /** Metres a front is moved so that its top is where the land behind it is drawn. */
  DOWN = 3.5,
  UP = 1.5;
const unit = (x: number, y: number, l = Math.hypot(x, y)): XY => (l > 1e-9 ? [x / l, y / l] : [0, 1]);
const mix = (a: number, b: number, t: number) => a + (b - a) * t;

class Shapes {
  lids: number[] = [];
  solids: number[] = [];
  linings: number[] = [];
  ramps: Ramp[] = [];
  add(s: Shapes) {
    for (const k of ['lids', 'solids', 'linings'] as const) for (const v of s[k]) this[k].push(v);
    this.ramps.push(...s.ramps);
  }
  /** Four corners in a row round a face that looks to `n`. */
  lid(q: readonly V[], n: V) {
    for (const i of turned(q, n)) this.lids.push(...q[i]);
  }
  face(
    to: number[],
    q: readonly V[],
    n: V,
    tone: number,
    foot: number | readonly number[],
    inside: readonly number[] = NONE,
  ) {
    for (const i of turned(q, n))
      to.push(...q[i], typeof foot === 'number' ? q[i][2] - foot : foot[i], tone, inside[i]);
  }
}
const NONE = [-1, -1, -1, -1],
  LEVEL = [0, 0, 0, 0];
/** How far under the land each corner of a floor lies, as told; what lies over it has less than nothing. */
const under = (...d: number[]) => d.map((v) => Math.round(v * 100) / 100);
const ROUND = [0, 1, 2, 0, 2, 3],
  BACK = [0, 2, 1, 0, 3, 2];
function turned([a, b, c, d]: readonly V[], n: V) {
  const [ux, uy, uz] = [c[0] - a[0], c[1] - a[1], c[2] - a[2]],
    [vx, vy, vz] = [d[0] - b[0], d[1] - b[1], d[2] - b[2]];
  return (uy * vz - uz * vy) * n[0] + (uz * vx - ux * vz) * n[1] + (ux * vy - uy * vx) * n[2] < 0 ? BACK : ROUND;
}
/** The opening of a hole from its left foot over its top to the right one: metres to the right of its middle, and above its floor. */
export function opening({ wide, high, kind }: Pick<DugHole, 'wide' | 'high' | 'kind'>): XY[] {
  const half = wide / 2;
  if (!(kind & 8))
    return [
      [-half, 0],
      [-half, high],
      [half, high],
      [half, 0],
    ];
  const round = Math.min(half, high * 0.55),
    n = 8;
  return [
    [-half, 0],
    ...Array.from({ length: n + 1 }, (_, i): XY => {
      const a = Math.PI * (1 - i / n);
      return [Math.cos(a) * half, high - round + Math.sin(a) * round];
    }),
    [half, 0],
  ];
}
/** The height of a line of places from left to right. */
function along(line: readonly XY[], v: number) {
  const i = line.findIndex((p) => p[0] >= v);
  if (i <= 0) return line[i < 0 ? line.length - 1 : 0][1];
  const [a, b] = [line[i - 1], line[i]];
  return mix(a[1], b[1], (v - a[0]) / Math.max(1e-6, b[0] - a[0]));
}

function front(out: Shapes, f: DugFront, [x0, y0]: XY, land: Land) {
  const a = (f.turn * Math.PI) / 180,
    right: XY = [Math.cos(a), Math.sin(a)],
    into: XY = [-right[1], right[0]];
  const at = (v: number, w: number): [number, number] => [
      x0 + right[0] * v + into[0] * w,
      y0 + right[1] * v + into[1] * w,
    ],
    onLand = (v: number, w: number) => land(...at(v, w));
  const holes = f.holes
    .map((h) => {
      const [p, q] = h.line,
        way = unit(q[0] - p[0], q[1] - p[1]),
        share = Math.max(0.4, way[1] * right[0] - way[0] * right[1]);
      return { h, p, way, share, middle: p[0] * right[0] + p[1] * right[1], half: h.wide / 2 / share };
    })
    .sort((p, q) => p.middle - q.middle);
  const behind = [1.5, 3, 5].map((w) => onLand(0, w));
  if (behind.some((z) => !(z! > 0))) return;
  // The top of the wall is where the land behind it is drawn: a dam the land does not have, or only half, would else be left over as two walls
  const own = f.sea + f.top,
    under = holes.every(({ h }) => h.kind & 128),
    move = clamp(Math.max(...(behind as number[])) + 0.4 - own, -DOWN, under ? UP : 0),
    sea = f.sea + move;
  const flat = [
    Math.max(-f.left[0], holes[0].middle - holes[0].half - 0.9),
    Math.min(f.right[0], holes.at(-1)!.middle + holes.at(-1)!.half + 0.9),
  ];
  const brow: XY[] = [
    [flat[0], f.top],
    [flat[1], f.top],
  ];
  if (-f.left[0] < flat[0] - 0.1) brow.unshift([-f.left[0], f.left[1]]);
  if (f.right[0] > flat[1] + 0.1) brow.push([f.right[0], f.right[1]]);
  const floor = Math.min(...holes.map(({ p }) => p[2])) + sea,
    need = holes.map(({ h, p, middle, half }) => ({ middle, half, z: sea + p[2] + h.high + 0.35 }));
  /** Beside its openings the wall reaches a metre over the land at most, and nowhere less than up to it. */
  const top = (v: number) => {
    const [here, back] = [onLand(v, 0) ?? 0, onLand(v, 3) ?? 0];
    return Math.max(
      here + KERB,
      Math.min(sea + along(brow, v), Math.max(here, back) + 1),
      ...need.map((n) => (Math.abs(v - n.middle) < n.half + 0.5 ? n.z : 0)),
    );
  };
  const wall = (v0: number, v1: number, z0: number, z1: number) => {
    const n = Math.max(1, Math.ceil((v1 - v0) / 4));
    for (let i = 0; i < n; i++) {
      const [p, q] = [i / n, (i + 1) / n],
        [a, b] = [mix(v0, v1, p), mix(v0, v1, q)],
        [ta, tb] = [top(a), top(b)];
      const quad = (w: number, za: number, zb: number, ya: number, yb: number): V[] => [
        [...at(a, w), za],
        [...at(b, w), zb],
        [...at(b, w), yb],
        [...at(a, w), ya],
      ];
      out.face(out.solids, quad(0, mix(z0, z1, p), mix(z0, z1, q), ta, tb), [-into[0], -into[1], 0], TONE.wall, floor);
      out.face(out.solids, quad(THICK, ta - 3, tb - 3, ta, tb), [into[0], into[1], 0], TONE.wall, floor);
      out.face(
        out.solids,
        [
          [...at(a, 0), ta],
          [...at(b, 0), tb],
          [...at(b, THICK), tb],
          [...at(a, THICK), ta],
        ],
        [0, 0, 1],
        TONE.wall,
        floor,
      );
    }
  };
  let v = brow[0][0];
  for (const { h, p, share, middle } of holes) {
    const line = opening(h).map(([u, z]): XY => [middle + u / share, sea + p[2] + z]),
      z0 = sea + p[2];
    if (line[0][0] > v + 0.01) wall(v, line[0][0], floor - 0.5, floor - 0.5);
    for (let i = 1; i < line.length; i++) {
      const [a, b] = [line[i - 1], line[i]];
      if (b[0] < a[0] + 0.001) continue;
      wall(a[0], b[0], a[1], b[1]);
      // (one looks into it also where the land before it is lower than its top: that land goes on behind it as a slope)
      out.lid(
        [
          [...at(a[0], 0), z0],
          [...at(b[0], 0), z0],
          [...at(b[0], 0), b[1]],
          [...at(a[0], 0), a[1]],
        ],
        [-into[0], -into[1], 0],
      );
    }
    v = Math.max(v, line.at(-1)![0]);
  }
  if (brow.at(-1)![0] > v + 0.01) wall(v, brow.at(-1)![0], floor - 0.5, floor - 0.5);
  for (const w of f.wings) wing(out, w, [x0, y0], sea, floor, land);
  for (const m of holes) {
    const ramp = wayIn(out, m, [x0, y0], right, into, sea, land);
    if (ramp) out.ramps.push(ramp);
  }
}
const THICK = 0.45;
/** A wall that holds the slope beside the way in. */
function wing(out: Shapes, w: number[], [x0, y0]: XY, sea: number, floor: number, land: Land) {
  const n = Math.max(1, Math.ceil(Math.hypot(w[3] - w[0], w[4] - w[1]) / 3)),
    side = unit(w[4] - w[1], w[0] - w[3]);
  const p = Array.from({ length: n + 1 }, (_, i) => {
    const [x, y] = [x0 + mix(w[0], w[3], i / n), y0 + mix(w[1], w[4], i / n)],
      here = land(x, y) ?? 0;
    return [x, y, Math.max(here + KERB, Math.min(sea + mix(w[2], w[5], i / n), here + 1))] as const;
  });
  for (let i = 0; i < n; i++)
    for (const s of [0, 1]) {
      const [a, b] = [p[i], p[i + 1]].map(
          ([x, y, z]) => [x + side[0] * THICK * s, y + side[1] * THICK * s, z] as const,
        ),
        [c, d] = [p[i + 1], p[i]].map(([x, y, z]) => [x + side[0] * THICK, y + side[1] * THICK, z] as const);
      out.face(
        out.solids,
        [[a[0], a[1], floor - 0.5], [b[0], b[1], floor - 0.5], b, a],
        [side[0], side[1], 0],
        TONE.wall,
        floor,
      );
      if (!s) out.face(out.solids, [a, b, c, d], [0, 0, 1], TONE.wall, floor);
    }
}
type Mouth = { h: DugHole; p: number[]; way: XY; share: number; middle: number; half: number };
/** The way down to a hole, open to the sky, and the tube behind it as far as one sees. */
function wayIn(out: Shapes, m: Mouth, [x0, y0]: XY, right: XY, into: XY, sea: number, land: Land): Ramp | null {
  const { h, p } = m,
    rail = (h.kind & 7) < 2,
    tone = rail ? TONE.bed : TONE.road,
    x = x0 + p[0],
    y = y0 + p[1],
    half = m.half + 0.15,
    z0 = sea + p[2];
  const told = Math.hypot(h.before[0] - p[0], h.before[1] - p[1]),
    way = told > 3 ? unit(h.before[0] - p[0], h.before[1] - p[1]) : ([-m.way[0], -m.way[1]] as const),
    // (never along the wall)
    dir = way[0] * into[0] + way[1] * into[1] < -0.4 ? way : ([-m.way[0], -m.way[1]] as const),
    long = Math.max(told, 4),
    zb = told > 3 ? sea + h.before[2] : z0;
  const over = (s: number, u: number) => land(x + dir[0] * s + right[0] * u, y + dir[1] * s + right[1] * u);
  const s: number[] = [],
    z: number[] = [];
  for (let i = 0, n = Math.ceil(long / STEP); i <= n; i++) s.push((long * i) / n), z.push(mix(z0, zb, i / n));
  // From there on up to the land as it is drawn, no steeper than a street if there is room for that
  const end = over(long, 0);
  if (end === undefined) return null;
  if (end > zb + 0.3)
    for (let far = STEP; far <= RUN_UP; far += STEP) {
      const up = (over(long + far, 0) ?? end) + 0.05;
      if (up - zb > far * STEEP && far < RUN_UP) continue;
      for (let d = STEP; d <= far; d += STEP) s.push(long + d), z.push(mix(zb, up, d / far));
      break;
    }
  const across = Math.max(2, Math.ceil((2 * half) / STEP)),
    rows = s.map((d, i) =>
      Array.from({ length: across + 1 }, (_, k) => {
        const u = mix(-half, half, k / across),
          g = over(d, u) ?? 0,
          [px, py] = [x + dir[0] * d + right[0] * u, y + dir[1] * d + right[1] * u];
        // (where the drawn land is lower than the way it stays as it is, and the way ends in it)
        return { x: px, y: py, land: g, z: Math.min(z[i], g + 0.05), lid: g + KERB };
      }),
    );
  for (let i = 1; i < rows.length; i++) {
    for (let k = 1; k <= across; k++) {
      const q = [rows[i - 1][k - 1], rows[i - 1][k], rows[i][k], rows[i][k - 1]];
      if (q.every((c) => c.land < c.z + 0.02)) continue;
      out.lid(
        q.map((c) => [c.x, c.y, c.lid] as const),
        [0, 0, 1],
      );
      out.face(
        out.solids,
        q.map((c) => [c.x, c.y, c.z] as const),
        [0, 0, 1],
        tone,
        under(...q.map((c) => c.land - c.z)),
      );
    }
    for (const [k, side] of [
      [0, 1],
      [across, -1],
    ]) {
      const [a, b] = [rows[i - 1][k], rows[i][k]];
      if (a.land > a.z + 0.02 || b.land > b.z + 0.02)
        out.face(
          out.solids,
          [
            [a.x, a.y, a.z],
            [b.x, b.y, b.z],
            [b.x, b.y, b.lid],
            [a.x, a.y, a.lid],
          ],
          [right[0] * side, right[1] * side, 0],
          TONE.wall,
          [0, 0, b.lid - b.z, a.lid - a.z],
        );
    }
  }
  const last = rows.at(-1)!;
  if (last.some((c) => c.land > c.z + 0.02))
    for (let k = 1; k <= across; k++) {
      const [a, b] = [last[k - 1], last[k]];
      out.face(
        out.solids,
        [
          [a.x, a.y, a.z],
          [b.x, b.y, b.z],
          [b.x, b.y, b.lid],
          [a.x, a.y, a.lid],
        ],
        [-dir[0], -dir[1], 0],
        tone,
        LEVEL,
      );
    }
  if (rail)
    for (const t of h.tracks.length ? h.tracks : [0])
      for (let i = 1; i < rows.length; i++) {
        const [a, b] = [i - 1, i].map((j) => {
          const u = t / m.share;
          return {
            x: x + dir[0] * s[j] + right[0] * u,
            y: y + dir[1] * s[j] + right[1] * u,
            z: z[j],
            land: over(s[j], u) ?? 0,
          };
        });
        if (a.land > a.z && b.land > b.z) track(out, [a.x, a.y, a.z], [b.x, b.y, b.z], NONE);
      }
  tube(out, m, [x0, y0], right, sea, tone, rail, land);
  // For who drives in it: the floor as it has become, and the tube's
  const inner = h.line.slice(1).map((q) => {
    const at = [x0 + q[0], y0 + q[1]] as const,
      own = sea + q[2];
    return { s: -Math.hypot(q[0] - p[0], q[1] - p[1]), z: Math.min(own, (land(...at) ?? own) - 0.15) };
  });
  return {
    ...{ x, y, out: dir, right, half, rail },
    s: [...inner.map((q) => q.s).reverse(), ...s],
    z: [...inner.map((q) => [q.z, q.z]).reverse(), ...rows.map((r) => r.map((c) => c.z))],
  };
}
/** Two rails. */
function track(out: Shapes, a: V, b: V, inside: readonly number[]) {
  const [dx, dy] = unit(b[1] - a[1], a[0] - b[0]);
  const at = (p: V, side: number): V => [p[0] + dx * side, p[1] + dy * side, p[2] + 0.07];
  for (const m of [-0.75, 0.75])
    out.face(
      out.solids,
      [at(a, m - 0.09), at(b, m - 0.09), at(b, m + 0.09), at(a, m + 0.09)],
      [0, 0, 1],
      TONE.track,
      LEVEL,
      inside,
    );
}
function tube(out: Shapes, m: Mouth, [x0, y0]: XY, right: XY, sea: number, tone: number, rail: boolean, land: Land) {
  const { h } = m,
    shape = opening(h);
  let gone = 0;
  const rings: { at: V; right: XY; low: number; s: number }[] = [
    {
      at: [x0 + m.p[0], y0 + m.p[1], sea + m.p[2]],
      right: [right[0] / m.share, right[1] / m.share],
      low: m.p[3],
      s: 0,
    },
  ];
  for (let i = 1; i < h.line.length && gone < INSIDE; i++) {
    const [a, b] = [h.line[i - 1], h.line[i]],
      long = Math.hypot(b[0] - a[0], b[1] - a[1]),
      t = Math.min(1, (INSIDE - gone) / Math.max(0.01, long)),
      way = unit(b[0] - a[0], b[1] - a[1]);
    gone += long * t;
    rings.push({
      at: [x0 + mix(a[0], b[0], t), y0 + mix(a[1], b[1], t), sea + mix(a[2], b[2], t)],
      right: [way[1], -way[0]],
      low: mix(a[3], b[3], t),
      s: gone,
    });
  }
  // (and nowhere out of the land as it is drawn: behind its front that may be lower than the tube)
  const corner = (r: (typeof rings)[number], [u, z]: XY): V => {
    const [x, y] = [r.at[0] + r.right[0] * u, r.at[1] + r.right[1] * u],
      own = r.at[2] + Math.max(0, z - (z > 0 ? r.low * (z / h.high) : 0));
    return [x, y, r.s ? Math.min(own, (land(x, y) ?? own) - 0.15) : own];
  };
  for (let i = 1; i < rings.length; i++) {
    const [r, q] = [rings[i - 1], rings[i]],
      inside = [r.s, q.s, q.s, r.s],
      middle: V = [(r.at[0] + q.at[0]) / 2, (r.at[1] + q.at[1]) / 2, r.at[2] + h.high * 0.45];
    for (let k = 0; k < shape.length; k++) {
      const [a, b] = [shape[k], shape[(k + 1) % shape.length]],
        isFloor = k === shape.length - 1,
        four = [corner(r, a), corner(q, a), corner(q, b), corner(r, b)],
        c = four.reduce((s, p) => [s[0] + p[0] / 4, s[1] + p[1] / 4, s[2] + p[2] / 4] as V, [0, 0, 0] as V);
      const inwards: V = isFloor ? [0, 0, 1] : [middle[0] - c[0], middle[1] - c[1], middle[2] - c[2]];
      out.face(out.linings, four, inwards, isFloor ? tone : TONE.wall, 9, inside);
    }
    if (rail)
      for (const t of h.tracks.length ? h.tracks : [0]) track(out, corner(r, [t, 0]), corner(q, [t, 0]), inside);
  }
  // Its end, where it is dark
  const end = rings.at(-1)!,
    back: V = [rings.at(-2)!.at[0] - end.at[0], rings.at(-2)!.at[1] - end.at[1], 0];
  for (let k = 1; k + 1 < shape.length; k++) {
    const c = [shape[0], shape[k], shape[k + 1], shape[k + 1]].map((p) => corner(end, p));
    out.face(out.linings, [c[0], c[1], c[2], mid(c[2], c[0])], back, TONE.wall, 9, [60, 60, 60, 60]);
  }
}
const mid = (a: V, b: V): V => [(a[0] + b[0]) / 2, (a[1] + b[1]) / 2, (a[2] + b[2]) / 2];

/** A quay or a retaining wall: its face, the land before it down to its foot, and the land behind it up to its head. */
function wall(out: Shapes, w: DugWall, toXY: ToXY, land: Land) {
  const v = [0, 0, 0, 0, 0, 0],
    given: { x: number; y: number; foot: number; high: number; back: number; fore: number }[] = [];
  for (let i = 0; i < w.p.length; i += 6) {
    for (let k = 0; k < 6; k++) v[k] += w.p[i + k];
    const [x, y] = toXY([v[0] / 1e6, v[1] / 1e6]);
    given.push({ x, y, foot: v[2] / 20, high: v[3] / 20, back: v[4] / 2, fore: v[5] / 2 });
  }
  const some = given.slice(0, 1);
  for (let i = 1; i < given.length; i++) {
    const [a, b] = [given[i - 1], given[i]],
      n = Math.max(1, Math.ceil(Math.hypot(b.x - a.x, b.y - a.y) / 8));
    for (let k = 1; k <= n; k++) {
      const t = k / n,
        of = (key: keyof typeof a) => mix(a[key], b[key], t);
      some.push({ x: of('x'), y: of('y'), foot: of('foot'), high: of('high'), back: of('back'), fore: of('fore') });
    }
  }
  const rows = some.map((p, i) => {
    const [a, b] = [some[Math.max(0, i - 1)], some[Math.min(some.length - 1, i + 1)]],
      [rx, ry] = unit(b.y - a.y, a.x - b.x),
      fore = Math.min(w.dry ? 2.2 : 5, p.fore),
      back = Math.min(5, p.back + 1),
      at = (d: number) => [p.x + rx * d, p.y + ry * d] as const;
    const [here, before, behind] = [0, -fore, back].map((d) => land(...at(d)) ?? 0),
      head = p.foot + p.high;
    return {
      ...{ p, at, fore, back, here, before, behind, r: [rx, ry] as XY },
      top: Math.max(head, here + KERB),
      // (another land than the one it was measured in: better none)
      fits: here > 0 && before > 0 && behind > 0 && here < head + 2 && here > p.foot - 1.5 && behind > p.foot,
    };
  });
  for (let i = 1; i < rows.length; i++) {
    const [a, b] = [rows[i - 1], rows[i]];
    if (!a.fits || !b.fits) continue;
    const quad = (d0: number[], z0: number[], d1: number[], z1: number[]): V[] => [
        [...a.at(d0[0]), z0[0]],
        [...b.at(d0[1]), z0[1]],
        [...b.at(d1[1]), z1[1]],
        [...a.at(d1[0]), z1[0]],
      ],
      none = [0, 0],
      feet = [a.p.foot, b.p.foot],
      tops = [a.top, b.top],
      fore = [-a.fore, -b.fore],
      back = [a.back, b.back];
    out.face(
      out.solids,
      quad(none, [feet[0] - 0.4, feet[1] - 0.4], none, tops),
      [-a.r[0], -a.r[1], 0],
      TONE.wall,
      feet[0],
    );
    if (Math.max(a.here - feet[0], b.here - feet[1], a.before - feet[0], b.before - feet[1]) > 0.15) {
      out.lid(quad(none, [a.here + KERB, b.here + KERB], fore, [a.before + KERB, b.before + KERB]), [0, 0, 1]);
      const outer = [Math.max(feet[0], a.before + KERB), Math.max(feet[1], b.before + KERB)];
      out.face(
        out.solids,
        quad(none, feet, fore, outer),
        [0, 0, 1],
        w.dry ? TONE.ground : TONE.water,
        under(a.here - feet[0], b.here - feet[1], b.before - outer[1], a.before - outer[0]),
      );
    }
    if (Math.max(a.top - a.here, b.top - b.here) > KERB + 0.05)
      out.face(
        out.solids,
        quad(none, tops, back, [a.behind + 0.04, b.behind + 0.04]),
        [0, 0, 1],
        TONE.ground,
        under(a.here - a.top, b.here - b.top, -0.04, -0.04),
      );
  }
}
export function dig(cell: DugCell, toXY: ToXY, land: Land): Dug {
  const work = digging(cell, toXY, land);
  for (;;) {
    const { done, value } = work.next();
    if (done) return value;
  }
}
/** The same a wall or a front at a time, to go on with in the next picture. */
export function* digging(cell: DugCell, toXY: ToXY, land: Land): Generator<void, Dug> {
  const all = new Shapes();
  let misses = false;
  /** One whole, or nothing of it: the land may not be there yet everywhere. */
  const whole = (make: (out: Shapes, land: Land) => void) => {
    const out = new Shapes();
    let gap = false;
    make(out, (x, y) => {
      const z = land(x, y);
      if (z! > 0) return z;
      gap = true;
    });
    gap ? (misses = true) : all.add(out);
  };
  for (const w of cell.walls) yield whole((out, on) => wall(out, w, toXY, on));
  for (const f of cell.fronts) if (f.holes.length) yield whole((out, on) => front(out, f, toXY(f.at), on));
  return {
    lids: new Float32Array(all.lids),
    solids: new Float32Array(all.solids),
    linings: new Float32Array(all.linings),
    ramps: all.ramps,
    misses,
  };
}
/** Metres over which its height goes over into the land's before it, and into the tunnel's own behind it; how far a tunnel may begin beside its front. */
const OUT_M = 4,
  IN_M = 12,
  LOOSE_M = 8;
/** How high the way lies at a place, if what drives there is on one down to a tunnel, and how much of that counts (1: all; less where it ends). `inside`: in a tunnel, as far as one knows. */
export function rampAt(
  ramps: readonly Ramp[],
  x: number,
  y: number,
  inside: boolean,
  by: Drives,
): { z: number; share: number } | undefined {
  let best = Infinity,
    found: { z: number; share: number } | undefined;
  for (const r of ramps) {
    if (!(r.rail ? by.rail : by.road)) continue;
    const [dx, dy] = [x - r.x, y - r.y],
      [first, last] = [r.s[0], r.s.at(-1)!];
    if (Math.abs(dx) + Math.abs(dy) > 1.5 * (last - first + 2 * r.half)) continue;
    const turn = r.out[0] * r.right[1] - r.out[1] * r.right[0],
      s = (dx * r.right[1] - dy * r.right[0]) / turn,
      u = (r.out[0] * dy - r.out[1] * dx) / turn;
    if (Math.abs(u) > r.half + 0.5 || s < first || s > last || (inside ? s > LOOSE_M : s < -LOOSE_M)) continue;
    const along = by.to ? Math.abs(unitDot(by.to, r.out)) : 1;
    if (along < 0.8) continue;
    const off = Math.abs(u) / r.half + 3 * (1 - along);
    if (off >= best) continue;
    best = off;
    const i = Math.max(
        1,
        r.s.findIndex((q) => q >= s),
      ),
      across = (row: number[]) => {
        const k = clamp((u / r.half + 1) / 2, 0, 1) * (row.length - 1),
          j = Math.min(row.length - 2, Math.floor(k));
        return mix(row[j], row[j + 1], k - j);
      };
    found = {
      z: mix(across(r.z[i - 1]), across(r.z[i]), (s - r.s[i - 1]) / Math.max(1e-6, r.s[i] - r.s[i - 1])),
      share: s < 0 ? clamp((s - first) / Math.min(IN_M, -first || 1), 0, 1) : clamp((last - s) / OUT_M, 0, 1),
    };
  }
  return found;
}
const unitDot = (a: XY, b: XY) => (a[0] * b[0] + a[1] * b[1]) / Math.max(1e-9, Math.hypot(...a) * Math.hypot(...b));
