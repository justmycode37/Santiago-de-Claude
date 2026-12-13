// The mountain biking add-on's router (docs/mtb.md): the quickest way from one point of a bike area to another, along
// its trails and up its lifts, for the rider's speed and climbing rate and the hardest trails they ride. No DOM, so
// tools/test_mtb.mts imports it.
//
// The graph: every vertex of a trail (both ways unless the data says one way) and the two ends of a lift (no getting
// on or off halfway; gondolas, cable cars and funiculars also ride down). Trails and lifts in OpenStreetMap often do
// not share a node where you go from one to the other, so vertices of different trails and lifts within JOIN_M of each
// other are joined by a short push of the bike. The start and the end are joined to every vertex within REACH_M and to
// the nearest point of each trail there.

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
  /** Down by bike only: no lift ridden down (Ride down, index.ts: riding down is what the journeys do already). */
  noLiftDown?: boolean;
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
  return g <= RIDE_MAX[d] ? Math.hypot(m / (v * F[d] * U[d]), g * m / (c * U[d])) : pushSeconds(m, g * m, prefs);
}
/** Seconds to push the bike `m` horizontal metres rising `dz` (none, or not a number: on the flat), at 60 % of the
 *  climbing rate; steeper than 40 % counts as 40 %. */
const pushSeconds = (m: number, dz: number, prefs: Prefs) =>
  (dz > 0 ? Math.hypot(m / WALK_MS, Math.min(dz, .4 * m) / (.6 * prefs.climb / 3600)) : m / WALK_MS);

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

/** `d`: the trail's difficulty (none: a lift or a walk), so one graph serves every option; `j`: on through the next
 *  piece of a lift, no new boarding. */
interface Edge { to: number; s: number; m: number; dz: number; f: number; c: LngLat[]; d?: Difficulty; j?: 1 }
interface Graph { out: Edge[][]; S: number; T: number; nl: number; direct: number }

/** How far `p` is from the line `c` (m), how far along it (m), and the edge (i - 1 to i) and the share of it there. */
export function beside(c: readonly (readonly number[])[], p: LngLat): { d: number; along: number; i: number; t: number } {
  const ky = 111_195, kx = Math.cos(p[1] * Math.PI / 180) * ky;
  let d = Infinity, along = 0, run = 0, at = 1, share = 0;
  for (let i = 1; i < c.length; i++) {
    const ax = (c[i - 1][0] - p[0]) * kx, ay = (c[i - 1][1] - p[1]) * ky;
    const dx = (c[i][0] - p[0]) * kx - ax, dy = (c[i][1] - p[1]) * ky - ay, len = Math.hypot(dx, dy);
    const t = len ? Math.max(0, Math.min(1, -(ax * dx + ay * dy) / (len * len))) : 0;
    const e = Math.hypot(ax + t * dx, ay + t * dy);
    if (e < d) { d = e; along = run + t * len; at = i; share = t; }
    run += len;
  }
  return { d, along, i: at, t: share };
}
const pointAt = (c: readonly (readonly number[])[], i: number, t: number): LngLat =>
  [c[i - 1][0] + (c[i][0] - c[i - 1][0]) * t, c[i - 1][1] + (c[i][1] - c[i - 1][1]) * t];

/** The nearest point to `ll` where a route can start or end: on a trail, or a lift's end, within REACH_M; or null. */
export function nearestOn(area: MtbArea, ll: LngLat): { m: number; ll: LngLat } | null {
  let best: { m: number; ll: LngLat } | null = null;
  const take = (m: number, p: LngLat) => { if (m <= REACH_M && (!best || m < best.m)) best = { m, ll: p }; };
  for (const t of area.trails) { const b = beside(t.c, ll); if (b.d <= REACH_M) take(b.d, pointAt(t.c, b.i, b.t)); }
  for (const l of area.lifts) for (const p of [l.c[0], l.c[l.c.length - 1]]) take(distM(p, ll), p);
  return best;
}

/** The quickest route from `from` to `to` in `area`, or null when either is not near a trail or a lift, or the
 *  trails the rider takes do not lead there. */
export function mtbRoute(area: MtbArea, from: LngLat, to: LngLat, prefs: Prefs): Route | null {
  const g = graph(area, from, to, prefs);
  return g && search(area, g, prefs.max);
}

/** The routes to offer, easiest first: the quickest on S1 and easier, then up to S2, S3, S4, S5, each only when it
 *  is at least a minute quicker than the one before (else the easier one is as good). */
export function mtbRouteOptions(area: MtbArea, from: LngLat, to: LngLat, kmh: number, climb: number, noLiftDown?: boolean): Route[] {
  const out: Route[] = [], g = graph(area, from, to, { kmh, climb, max: 5, noLiftDown });
  for (const max of [1, 2, 3, 4, 5] as Difficulty[]) {
    const r = g && search(area, g, max);
    const last = out[out.length - 1];
    // (each harder and a minute quicker than the one before: else the easier one is as good)
    if (r && (!last || (r.s < last.s - 60 && r.hardest > last.hardest))) out.push(r);
  }
  return out;
}

/** The graph for a route, with every trail (each option takes those up to its difficulty). */
function graph(area: MtbArea, from: LngLat, to: LngLat, prefs: Prefs): Graph | null {
  const pts: LngLat[] = [];
  const ids = new Map<string, number>();
  const key = (p: readonly number[]) => p[0] + ',' + p[1];
  // features: lifts first, then trails (f indexes both; -1 is a walk). Every lift end and trail vertex is a vertex,
  // whatever the max, so the joins are the same for every option
  const nl = area.lifts.length;
  const owner: number[] = [];
  const vertex = (p: readonly number[], f: number) => {
    let i = ids.get(key(p));
    if (i === undefined) { ids.set(key(p), (i = pts.length)); pts.push([p[0], p[1]]); owner.push(f); } else if (owner[i] !== f) owner[i] = -2;
    return i;
  };
  const ends = area.lifts.map((l, f) => (l.c.length < 2 ? null : { a: vertex(l.c[0], f), b: vertex(l.c[l.c.length - 1], f) }));
  const trailV = area.trails.map((t, j) => t.c.map((p) => vertex(p, nl + j)));
  // the start, the end, then each vertex's copy reached on foot (FOOT + i), which has no walks: one walk at a time,
  // so no walking on from vertex to vertex of a trail not taken (stepping stones) or along one; then more vertices
  const n = pts.length, S = n, T = n + 1, FOOT = n + 2;
  const out: Edge[][] = Array.from({ length: 2 * n + 2 }, () => []);
  const extra = () => out.push([]) - 1;

  // A lift drawn in pieces (`j`: going on from the piece below) is ridden on without a wait only from the piece before
  // it, the same way: a piece another goes on from arrives at a copy of its end, with the next piece and 0 s to the
  // station.
  const lift = (f: number) => area.lifts[f];
  const same = (x: Lift, y: Lift) => x.n === y.n && x.k === y.k;
  const nextUp = (f: number) => area.lifts.flatMap((g, i) => (ends[i] && g.j && same(g, lift(f)) && key(g.c[0]) === key(lift(f).c.at(-1)!) ? [i] : []));
  const nextDown = (f: number) => (lift(f).j && RIDE_DOWN.has(lift(f).k)
    ? area.lifts.flatMap((g, i) => (ends[i] && i !== f && same(g, lift(f)) && key(g.c.at(-1)!) === key(lift(f).c[0]) ? [i] : [])) : []);
  const upTo: number[] = [], downTo: number[] = [];
  ends.forEach((e, f) => { if (e) { upTo[f] = nextUp(f).length ? extra() : e.b; downTo[f] = nextDown(f).length ? extra() : e.a; } });
  // (a time that is not a positive number, from bad data, would be a loop that is quicker each time round)
  const ride = (l: Lift) => (l.s && l.s > 0 && Number.isFinite(l.s) ? l.s : lengthM(l.c) / (LIFT_MS[l.k] || 4));
  ends.forEach((e, f) => {
    if (!e) return;
    const l = lift(f), m = lengthM(l.c), down = [...l.c].reverse();
    out[e.a].push({ to: upTo[f], s: ride(l) + LIFT_WAIT_S, m, dz: 0, f, c: l.c });
    if (RIDE_DOWN.has(l.k) && !prefs.noLiftDown) out[e.b].push({ to: downTo[f], s: ride(l) + LIFT_WAIT_S, m, dz: 0, f, c: down });
    if (upTo[f] !== e.b) {
      out[upTo[f]].push({ to: e.b, s: 0, m: 0, dz: 0, f, c: [l.c[l.c.length - 1]] });
      for (const g of nextUp(f)) out[upTo[f]].push({ to: upTo[g], s: ride(lift(g)), m: lengthM(lift(g).c), dz: 0, f: g, c: lift(g).c, j: 1 });
    }
    if (downTo[f] !== e.a) {
      out[downTo[f]].push({ to: e.a, s: 0, m: 0, dz: 0, f, c: [l.c[0]] });
      for (const g of nextDown(f)) out[downTo[f]].push({ to: downTo[g], s: ride(lift(g)), m: lengthM(lift(g).c), dz: 0, f: g, c: [...lift(g).c].reverse(), j: 1 });
    }
  });
  // the trails taken: a to b along trail f, rising dz, and back unless one way
  const zs = area.trails.map(profile);
  const along = (f: number, a: number, b: number, A: LngLat, B: LngLat, dz: number) => {
    const t = area.trails[f - nl], d = difficultyOf(t), m = distM(A, B);
    // (a vertex drawn twice: no edge, or riding nothing would take the walker back on foot)
    if (a === b || !(m > 0)) return;
    out[a].push({ to: b, s: segmentSeconds(m, dz, d, prefs), m, dz, f, c: [A, B], d });
    if (!t.o) out[b].push({ to: a, s: segmentSeconds(m, -dz, d, prefs), m, dz: -dz, f, c: [B, A], d });
  };
  // each trail vertex's height (smoothed), for the walks; lift ends have none
  const hz: number[] = [];
  trailV.forEach((v, j) => {
    const z = zs[j];
    v.forEach((p, i) => { hz[p] ??= z?.[i]; });
    if (z) for (let i = 1; i < v.length; i++) along(nl + j, v[i - 1], v[i], pts[v[i - 1]], pts[v[i]], z[i] - z[i - 1]);
  });

  // a grid of ~JOIN_M cells over the vertices, for the joins and for reaching the start and the end
  const cell = JOIN_M / 111_195;
  const grid = new Map<string, number[]>();
  const gkey = (p: LngLat, dx = 0, dy = 0) => (Math.floor(p[0] / cell) + dx) + ':' + (Math.floor(p[1] / cell) + dy);
  pts.forEach((p, i) => { const k = gkey(p); const g = grid.get(k); if (g) g.push(i); else grid.set(k, [i]); });
  const within = (p: LngLat, r: number, fn: (i: number, m: number) => void) => {
    const span = Math.ceil(r / JOIN_M / Math.cos(p[1] * Math.PI / 180));
    for (let dx = -span; dx <= span; dx++) {
      for (let dy = -span; dy <= span; dy++) {
        for (const i of grid.get(gkey(p, dx, dy)) || []) {
          const m = distM(p, pts[i]);
          if (m <= r) fn(i, m);
        }
      }
    }
  };
  // (pushed up by the heights at both ends, where both have one: else as on the flat)
  const walk = (to: number, m: number, a: LngLat, b: LngLat, dz: number): Edge => ({ to, s: pushSeconds(m, dz, prefs), m, dz: 0, f: -1, c: [a, b] });
  for (let i = 0; i < n; i++) {
    within(pts[i], JOIN_M, (j, m) => {
      if (j !== i && (owner[i] !== owner[j] || owner[i] === -2)) out[i].push(walk(FOOT + j, m, pts[i], pts[j], hz[j] - hz[i]));
    });
  }
  // the start and the end: on foot to and from the vertices within REACH_M, and the nearest point of each trail taken
  // there, a vertex splitting its edge (a long road's vertices can be far apart)
  const snap = (ll: LngLat) => area.trails.flatMap((t, j) => {
    const z = zs[j], b = beside(t.c, ll), len = distM(t.c[b.i - 1], t.c[b.i]);
    // (within 1 m of a vertex: walked to as one)
    if (b.d > REACH_M || b.t * len < 1 || (1 - b.t) * len < 1) return [];
    const v = extra(), i = b.i, a = trailV[j][i - 1], c = trailV[j][i], P = pointAt(t.c, i, b.t), zp = z[i - 1] + (z[i] - z[i - 1]) * b.t;
    along(nl + j, a, v, pts[a], P, zp - z[i - 1]);
    along(nl + j, v, c, P, pts[c], z[i] - zp);
    return [{ v, j, i, t: b.t, P, z: zp }];
  });
  const starts = snap(from), stops = snap(to);
  // shortcut: the start's and the end's heights are the nearest trail point's (the data has no terrain between
  // trails); good while they are picked near a trail, upgrade to a terrain model if walks off trails matter
  const heightAt = (ll: LngLat, snaps: { P: LngLat; z: number }[]) => {
    let d = Infinity, z = NaN;
    const take = (m: number, h: number | undefined) => { if (h !== undefined && m < d) { d = m; z = h; } };
    for (const s of snaps) take(distM(ll, s.P), s.z);
    within(ll, REACH_M, (i, m) => take(m, hz[i]));
    return z;
  };
  const zFrom = heightAt(from, starts), zTo = heightAt(to, stops);
  for (const s of starts) {
    out[S].push(walk(s.v, distM(from, s.P), from, s.P, s.z - zFrom));
    // both on one edge: from one to the other along it (not at one point: walking across the trail is not riding it)
    for (const e of stops) {
      if (e.j !== s.j || e.i !== s.i || distM(s.P, e.P) < 1) continue;
      if (s.t < e.t) along(nl + s.j, s.v, e.v, s.P, e.P, e.z - s.z); else along(nl + s.j, e.v, s.v, e.P, s.P, s.z - e.z);
    }
  }
  for (const e of stops) out[e.v].push(walk(T, distM(e.P, to), e.P, to, zTo - e.z));
  within(from, REACH_M, (i, m) => out[S].push(walk(FOOT + i, m, from, pts[i], hz[i] - zFrom)));
  within(to, REACH_M, (i, m) => out[i].push(walk(T, m, pts[i], to, zTo - hz[i])));
  const direct = distM(from, to);
  if (direct <= REACH_M) out[S].push(walk(T, direct, from, to, zTo - zFrom));
  if (!out[S].length) return null;
  for (let i = 0; i < n; i++) out[FOOT + i] = out[i].filter((e) => e.f >= 0);
  return { out, S, T, nl, direct };
}

/** The quickest route in `g` on trails up to `max`. */
function search(area: MtbArea, g: Graph, max: Difficulty): Route | null {
  const { out, S, T, nl, direct } = g;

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
      if (e.d !== undefined && e.d > max) continue;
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
    // (on through the next piece of a lift: the same ride)
    if (leg && (e.f === lastF || e.j)) {
      lastF = e.f;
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
  // (riding nothing: only a walk of REACH_M at most is a route)
  if (direct > REACH_M && !merged.some((l) => l.kind !== 'walk' && l.m > 0)) return null;
  return { s: best[T], m: sum('m'), up: sum('up'), down: sum('down'), legs: merged, hardest };
}

/** Top stations this close are one (two lifts that meet there): the journeys to either get off at the same stop. */
const STATION_M = 100;
/** Where to leave the journeys to a place in a bike area (Ride there, index.ts): the top stations of the lifts the
 *  timetable runs (those that also ride down: cable cars, gondolas, funiculars; a lift drawn in pieces, each piece's
 *  top too) that carry bikes for sure (not `u`), a station once. */
export function bikeStations(area: MtbArea): LngLat[] {
  const out: LngLat[] = [];
  for (const l of area.lifts) {
    const top = l.c[l.c.length - 1];
    if (RIDE_DOWN.has(l.k) && !l.u && l.c.length > 1 && !out.some((x) => distM(x, top) < STATION_M)) out.push(top);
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
  const near = new Map<A, number>();
  for (const a of list) {
    if (!inBox(ll, a.b, m)) continue;
    const d = loaded.get(a.id);
    // (to the lines, not their vertices: a long road's vertices can be far from a point on it)
    near.set(a, Math.min(Infinity, ...(d ? [...d.lifts, ...d.trails] : []).map((w) => beside(w.c, ll).d)));
  }
  const size = (a: A) => (a.b[2] - a.b[0]) * (a.b[3] - a.b[1]);
  return [...near.keys()].sort((x, y) => near.get(x)! - near.get(y)! || +inBox(ll, y.b) - +inBox(ll, x.b) || size(x) - size(y));
}
