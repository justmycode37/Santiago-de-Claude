// The mountain biking add-on's router (docs/mtb.md): the quickest way from one point of a bike area to another, along
// its trails and up its lifts, for the rider's speed and climbing rate and the hardest trails they ride. No DOM, so
// tools/test_mtb.mts imports it.
//
// The graph: every vertex of a trail (both ways unless the data says one way) and the two ends of a lift (no getting
// on or off halfway; gondolas, cable cars and funiculars also ride down). Trails and lifts in OpenStreetMap often do
// not share a node where you go from one to the other, so vertices of different trails and lifts within JOIN_M of each
// other are joined by a short push of the bike. The start and the end are joined to every vertex within REACH_M.

/** [lon, lat] */
export type LngLat = [number, number];
/** mtb:scale S0..S5 (S6 is 5). */
export type Difficulty = 0 | 1 | 2 | 3 | 4 | 5;
/** `j`: it goes on from a piece of the same lift drawn apart (ridden on, no wait); `u`: bikes not confirmed by a tag. */
export interface Lift { n?: string; k: string; c: LngLat[]; s?: number; j?: 1; u?: 1 }
/** `k`: the highway kind; `o`: one way, as drawn; `c`: [lon, lat, terrain height in whole metres]. */
export interface Trail { n?: string; r?: string; d?: Difficulty; k: string; o?: 1; c: [number, number, number][] }
export interface Place { n: string; k: string; c: LngLat }
/** One file of mtb/ (tools/build_mtb.py). */
export interface MtbArea { n: string; b: [number, number, number, number]; lifts: Lift[]; trails: Trail[]; places: Place[] }
export interface Prefs {
  /** The rider's speed on the flat on easy gravel, stops included. */
  kmh: number;
  /** Their climbing rate, m/h up. */
  climb: number;
  /** The hardest trails they ride. */
  max: Difficulty;
}
export interface Leg {
  kind: 'trail' | 'lift' | 'walk';
  /** The lift's or the trail's name, or its route number. */
  name: string;
  /** The trail's difficulty as tagged ("0".."5"); the lift's kind (chair_lift…). */
  what?: string;
  m: number;
  s: number;
  /** Metres up and down on the trail (smoothed heights); none on lifts and walks. */
  up: number;
  down: number;
  c: LngLat[];
}
export interface Route {
  s: number;
  m: number;
  up: number;
  down: number;
  legs: Leg[];
  /** The hardest trail it takes (none: S0). */
  hardest: Difficulty;
}

export const DIFFICULTIES: Difficulty[] = [0, 1, 2, 3, 4, 5];
export const DEFAULT_PREFS: Prefs = { kmh: 16, climb: 600, max: 2 };
/** The speed presets (stops included). */
export const PRESETS: { name: string; kmh: number; climb: number }[] = [
  { name: 'Relaxed', kmh: 12, climb: 400 }, { name: 'Steady', kmh: 16, climb: 600 }, { name: 'Fast', kmh: 22, climb: 900 },
];
/** Line speeds, m/s, where the data has no ride time (aerialway:duration). */
const LIFT_MS: Record<string, number> = { chair_lift: 4, gondola: 5.5, cable_car: 8, mixed_lift: 5, funicular: 6 };
export const RIDE_DOWN = new Set(['gondola', 'cable_car', 'mixed_lift', 'funicular']);
/** Waiting for a lift and loading the bike. */
const LIFT_WAIT_S = 240;
/** Pushing the bike, on joins, to and from the trails and up climbs too steep to ride. */
export const WALK_MS = .9;
export const JOIN_M = 40;
export const REACH_M = 300;

// The speed model (docs/mtb.md), by difficulty S0..S5: flat speed and best descending speed as a share of kmh; the
// share of kmh·F and of climb kept climbing (S0..S3); the steepest climb ridden (steeper is pushed)
const F = [1, .8, .6, .4, .25, .2];
const D = [1.8, 1.3, .9, .55, .3, .2];
const U = [1, .85, .7, .5];
export const RIDE_MAX = [.2, .15, .12, .05, 0, 0];
const MAX_MS = 50 / 3.6;

/** Seconds to ride `m` horizontal metres rising `dz` (smoothed heights) on a trail of difficulty `d`. */
export function segmentSeconds(m: number, dz: number, d: Difficulty, prefs: Prefs): number {
  if (!(m > 0)) return 0;
  const g = Math.max(-.4, Math.min(.4, dz / m)), v = prefs.kmh / 3.6, c = prefs.climb / 3600;
  if (g <= 0) {
    const a = -g;
    // quicker as it tips down, then braking: 75 % at −25 %, 50 % from −35 %
    const f = a < .06 ? F[d] + (D[d] - F[d]) * a / .06 : a <= .15 ? D[d] : D[d] * Math.max(.5, 1 - 2.5 * (a - .15));
    return m / Math.min(MAX_MS, Math.max(WALK_MS, v * f));
  }
  // hypot: flat it is distance over speed, steep it is the climbing rate
  return g <= RIDE_MAX[d] ? Math.hypot(m / (v * F[d] * U[d]), g * m / (c * U[d])) : Math.hypot(m / WALK_MS, g * m / (.6 * c));
}

/** Untagged: tracks, roads and cycleways S0, paths S1. */
export const difficultyOf = (t: Trail): Difficulty => t.d ?? (t.k === 'path' ? 1 : 0);

export function distM(a: readonly number[], b: readonly number[]): number {
  const k = Math.cos(((a[1] + b[1]) / 2) * Math.PI / 180);
  return Math.hypot((a[0] - b[0]) * k, a[1] - b[1]) * 111_195;
}
const lengthM = (c: LngLat[]) => c.reduce((s, p, i) => (i ? s + distM(c[i - 1], p) : 0), 0);

/** Each vertex's height as the mean height of the trail's line within 50 m along it either side (less near its ends,
 *  as much each side): whole metres on 10 m edges are ±10 % of grade, smoothed they are ~0.5 %. (The mean of the
 *  vertices in the window instead is off by the slope times their mean offset: on unevenly spaced vertices, ±3 %.) */
export function profile(t: Trail): number[] {
  const at = [0], z = t.c.map((p) => p[2]), n = z.length;
  for (let i = 1; i < n; i++) at.push(at[i - 1] + distM(t.c[i - 1], t.c[i]));
  // the integral of the height over edge j - 1 → j, within lo..hi
  const piece = (j: number, lo: number, hi: number) => {
    const x0 = Math.max(at[j - 1], lo), x1 = Math.min(at[j], hi);
    if (!(x1 > x0)) return 0;
    const zx = (x: number) => z[j - 1] + (z[j] - z[j - 1]) * (x - at[j - 1]) / (at[j] - at[j - 1]);
    return (x1 - x0) * (zx(x0) + zx(x1)) / 2;
  };
  return at.map((a, i) => {
    const r = Math.min(50, a, at[n - 1] - a), lo = a - r, hi = a + r;
    if (!(r > 0)) return z[i];
    let s = 0;
    for (let j = i; j > 0 && at[j] > lo; j--) s += piece(j, lo, hi);
    for (let j = i + 1; j < n && at[j - 1] < hi; j++) s += piece(j, lo, hi);
    return s / (2 * r);
  });
}

interface Edge { to: number; s: number; m: number; dz: number; f: number; c: LngLat[] }

/** The quickest route from `from` to `to` in `area`, or null when either is not near a trail or a lift, or the
 *  trails the rider takes do not lead there. */
export function mtbRoute(area: MtbArea, from: LngLat, to: LngLat, prefs: Prefs): Route | null {
  const pts: LngLat[] = [];
  const ids = new Map<string, number>();
  const out: Edge[][] = [];
  const vertex = (p: LngLat) => {
    const k = p[0] + ',' + p[1];
    let i = ids.get(k);
    if (i === undefined) { ids.set(k, (i = pts.length)); pts.push(p); out.push([]); }
    return i;
  };
  // features: lifts first, then trails (f indexes both; -1 is a walk)
  const nl = area.lifts.length;
  const owner: number[] = [];
  const own = (i: number, f: number) => { if (owner[i] === undefined) owner[i] = f; else if (owner[i] !== f) owner[i] = -2; };
  // riding down, the wait is where a piece another goes on from is boarded: at its top only when none goes on from it
  const goneOn = new Set(area.lifts.filter((l) => l.j).map((l) => [l.n, l.k, l.c[0]].join()));
  area.lifts.forEach((l, f) => {
    if (l.c.length < 2) return;
    const a = vertex(l.c[0]), b = vertex(l.c[l.c.length - 1]);
    own(a, f); own(b, f);
    const m = lengthM(l.c);
    const ride = l.s || m / (LIFT_MS[l.k] || 4);
    out[a].push({ to: b, s: ride + (l.j ? 0 : LIFT_WAIT_S), m, dz: 0, f, c: l.c });
    if (RIDE_DOWN.has(l.k)) out[b].push({ to: a, s: ride + (goneOn.has([l.n, l.k, l.c.at(-1)].join()) ? 0 : LIFT_WAIT_S), m, dz: 0, f, c: [...l.c].reverse() });
  });
  area.trails.forEach((t, j) => {
    const d = difficultyOf(t);
    if (d > prefs.max) return;
    const f = nl + j, z = profile(t), ll = t.c.map((p): LngLat => [p[0], p[1]]);
    for (let i = 1; i < ll.length; i++) {
      const a = vertex(ll[i - 1]), b = vertex(ll[i]), m = distM(ll[i - 1], ll[i]), dz = z[i] - z[i - 1];
      own(a, f); own(b, f);
      out[a].push({ to: b, s: segmentSeconds(m, dz, d, prefs), m, dz, f, c: [ll[i - 1], ll[i]] });
      if (!t.o) out[b].push({ to: a, s: segmentSeconds(m, -dz, d, prefs), m, dz: -dz, f, c: [ll[i], ll[i - 1]] });
    }
  });
  const n = pts.length;
  // a grid of ~JOIN_M cells over the vertices, for the joins and for reaching the start and the end
  const cell = JOIN_M / 111_195;
  const grid = new Map<string, number[]>();
  const key = (p: LngLat, dx = 0, dy = 0) => (Math.floor(p[0] / cell) + dx) + ':' + (Math.floor(p[1] / cell) + dy);
  pts.forEach((p, i) => { const k = key(p); const g = grid.get(k); if (g) g.push(i); else grid.set(k, [i]); });
  const within = (p: LngLat, r: number, fn: (i: number, m: number) => void) => {
    const span = Math.ceil(r / JOIN_M / Math.cos(p[1] * Math.PI / 180));
    for (let dx = -span; dx <= span; dx++) {
      for (let dy = -span; dy <= span; dy++) {
        for (const i of grid.get(key(p, dx, dy)) || []) {
          const m = distM(p, pts[i]);
          if (m <= r) fn(i, m);
        }
      }
    }
  };
  // a join leads to the vertex's copy n + 2 + j, which has no joins: one walk at a time, so no walking on from
  // vertex to vertex of a trail not taken (stepping stones) or along one
  const S = n, T = n + 1, FOOT = n + 2;
  const walk = (to: number, m: number, a: LngLat, b: LngLat): Edge => ({ to, s: m / WALK_MS, m, dz: 0, f: -1, c: [a, b] });
  for (let i = 0; i < n; i++) {
    within(pts[i], JOIN_M, (j, m) => {
      if (j !== i && (owner[i] !== owner[j] || owner[i] === -2)) out[i].push(walk(FOOT + j, m, pts[i], pts[j]));
    });
  }
  // the start (n) and the end (n + 1)
  out.push([], []);
  within(from, REACH_M, (i, m) => out[S].push(walk(i, m, from, pts[i])));
  within(to, REACH_M, (i, m) => out[i].push(walk(T, m, pts[i], to)));
  const direct = distM(from, to);
  if (direct <= REACH_M) out[S].push(walk(T, direct, from, to));
  if (!out[S].length) return null;
  for (let i = 0; i < n; i++) out.push(out[i].filter((e) => e.f >= 0 || e.to === T));

  // Dijkstra, with a binary heap of [seconds, vertex]
  const best = new Float64Array(out.length).fill(Infinity);
  const via: (Edge & { from: number })[] = new Array(out.length);
  const heap: [number, number][] = [];
  const push = (x: [number, number]) => {
    heap.push(x);
    for (let i = heap.length - 1; i > 0;) {
      const p = (i - 1) >> 1;
      if (heap[p][0] <= heap[i][0]) break;
      [heap[p], heap[i]] = [heap[i], heap[p]]; i = p;
    }
  };
  const pop = () => {
    const top = heap[0], last = heap.pop()!;
    if (heap.length) {
      heap[0] = last;
      for (let i = 0; ;) {
        const l = 2 * i + 1, r = l + 1;
        let m = i;
        if (l < heap.length && heap[l][0] < heap[m][0]) m = l;
        if (r < heap.length && heap[r][0] < heap[m][0]) m = r;
        if (m === i) break;
        [heap[m], heap[i]] = [heap[i], heap[m]]; i = m;
      }
    }
    return top;
  };
  best[S] = 0;
  push([0, S]);
  while (heap.length) {
    const [s, v] = pop();
    if (s > best[v]) continue;
    if (v === T) break;
    for (const e of out[v]) {
      const t = s + e.s;
      if (t < best[e.to]) { best[e.to] = t; via[e.to] = { ...e, from: v }; push([t, e.to]); }
    }
  }
  if (best[T] === Infinity) return null;

  // the edges back from the end, then joined into legs: one a trail, a lift or a walk
  const edges: Edge[] = [];
  for (let v = T; v !== S; v = via[v].from) edges.unshift(via[v]);
  const legs: Leg[] = [];
  let lastF = NaN, hardest: Difficulty = 0;
  for (const e of edges) {
    const leg = legs[legs.length - 1], up = Math.max(0, e.dz), down = Math.max(0, -e.dz);
    if (leg && e.f === lastF) {
      leg.m += e.m; leg.s += e.s; leg.up += up; leg.down += down; leg.c.push(...e.c.slice(1));
      continue;
    }
    lastF = e.f;
    if (e.f < 0) legs.push({ kind: 'walk', name: '', m: e.m, s: e.s, up, down, c: [...e.c] });
    else if (e.f < nl) { const l = area.lifts[e.f]; legs.push({ kind: 'lift', name: l.n || '', what: l.k, m: e.m, s: e.s, up, down, c: [...e.c] }); }
    else {
      const t = area.trails[e.f - nl];
      hardest = Math.max(hardest, difficultyOf(t)) as Difficulty;
      legs.push({ kind: 'trail', name: t.n || t.r || '', what: t.d?.toString(), m: e.m, s: e.s, up, down, c: [...e.c] });
    }
  }
  // a trail's or a lift's name on two in a row (one cut into ways) is one
  const merged: Leg[] = [];
  for (const l of legs) {
    const prev = merged[merged.length - 1];
    if (prev && l.kind !== 'walk' && l.kind === prev.kind && l.name && l.name === prev.name && l.what === prev.what) {
      prev.m += l.m; prev.s += l.s; prev.up += l.up; prev.down += l.down; prev.c.push(...l.c.slice(1));
    } else merged.push(l);
  }
  const sum = (k: 'm' | 'up' | 'down') => merged.reduce((a, l) => a + l[k], 0);
  return { s: best[T], m: sum('m'), up: sum('up'), down: sum('down'), legs: merged, hardest };
}

/** The routes to offer, easiest first: the quickest on S1 and easier, then up to S2, S3, S4, S5, each only when it
 *  is at least a minute quicker than the one before (else the easier one is as good). */
export function mtbRouteOptions(area: MtbArea, from: LngLat, to: LngLat, kmh: number, climb: number): Route[] {
  const out: Route[] = [];
  for (const max of [1, 2, 3, 4, 5] as Difficulty[]) {
    const r = mtbRoute(area, from, to, { kmh, climb, max });
    const last = out[out.length - 1];
    // (one as hard as the one before is quicker only by walking a little more to or from a harder trail)
    if (r && (!last || (r.s < last.s - 60 && r.hardest !== last.hardest))) out.push(r);
  }
  return out;
}

type Box = [number, number, number, number];
/** In box b widened by m, in degrees of latitude (metres / 111 195): east and west, as many metres. */
export const inBox = (ll: LngLat, b: Box, m = 0) => {
  const mx = m / Math.cos(ll[1] * Math.PI / 180);
  return ll[0] >= b[0] - mx && ll[0] <= b[2] + mx && ll[1] >= b[1] - m && ll[1] <= b[3] + m;
};

/** The bike areas whose boxes, widened by m (degrees), have a point, best first: the one whose trails and lifts are
 *  nearest, of those loaded (boxes overlap); then a box that has it without the margin; then the smallest. */
export function areasAt<A extends { id: string; b: Box }>(list: A[], loaded: Map<string, MtbArea>, ll: LngLat, m = 0): A[] {
  const k = Math.cos(ll[1] * Math.PI / 180), near = new Map<A, number>();
  for (const a of list) {
    if (!inBox(ll, a.b, m)) continue;
    const d = loaded.get(a.id);
    let best = Infinity;
    for (const w of d ? [...d.lifts, ...d.trails] : []) {
      for (const c of w.c) best = Math.min(best, ((c[0] - ll[0]) * k) ** 2 + (c[1] - ll[1]) ** 2);
    }
    near.set(a, best);
  }
  const size = (a: A) => (a.b[2] - a.b[0]) * (a.b[3] - a.b[1]);
  return [...near.keys()].sort((x, y) => near.get(x)! - near.get(y)! || +inBox(ll, y.b) - +inBox(ll, x.b) || size(x) - size(y));
}
