import {
  beside, dijkstra, distM, inBox, JOIN_M, lengthM, mergeLegs, REACH_M, RIDE_DOWN, sortAreas, spatialGrid,
  type Box, type LngLat,
} from '../ski/route.ts';

export { beside, distM, inBox, JOIN_M, REACH_M, RIDE_DOWN, type LngLat };
export type Difficulty = 0 | 1 | 2 | 3 | 4 | 5;
export interface Lift { n?: string; k: string; c: LngLat[]; s?: number; j?: 1; u?: 1 }
export interface Trail { n?: string; r?: string; d?: Difficulty; k: string; o?: 1; c: [number, number, number][] }
export interface Place { n: string; k: string; c: LngLat }
export interface MtbArea { n: string; b: Box; lifts: Lift[]; trails: Trail[]; places: Place[] }
export interface Prefs { kmh: number; climb: number; max: Difficulty; noLiftDown?: boolean }
export interface Leg { kind: 'trail' | 'lift' | 'walk'; name: string; what?: string; m: number; s: number; up: number; down: number; c: LngLat[] }
export interface Route { s: number; m: number; up: number; down: number; legs: Leg[]; hardest: Difficulty }

export const DIFFICULTIES: Difficulty[] = [0, 1, 2, 3, 4, 5];
export const DEFAULT_PREFS: Prefs = { kmh: 16, climb: 600, max: 2 };
export const PRESETS = [
  { name: 'Relaxed', kmh: 12, climb: 400 }, { name: 'Steady', kmh: 16, climb: 600 }, { name: 'Fast', kmh: 22, climb: 900 },
];
const LIFT_MS: Record<string, number> = { chair_lift: 4, gondola: 5.5, cable_car: 8, mixed_lift: 5, funicular: 6 };
const LIFT_WAIT_S = 240;
export const WALK_MS = .9;
const STATION_M = 100;

const F = [1, .8, .6, .4, .25, .2];
const D = [1.8, 1.3, .9, .55, .3, .2];
const U = [1, .85, .7, .5];
export const RIDE_MAX = [.2, .15, .12, .05, 0, 0];
const MAX_MS = 50 / 3.6;

const pushSeconds = (m: number, dz: number, prefs: Prefs) =>
  (dz > 0 ? Math.hypot(m / WALK_MS, Math.min(dz, .4 * m) / (.6 * prefs.climb / 3600)) : m / WALK_MS);

export function segmentSeconds(m: number, dz: number, d: Difficulty, prefs: Prefs): number {
  if (!(m > 0)) return 0;
  const g = Math.max(-.4, Math.min(.4, dz / m)), v = prefs.kmh / 3.6, c = prefs.climb / 3600;
  if (g <= 0) {
    const a = -g;
    const f = a < .06 ? F[d] + (D[d] - F[d]) * a / .06 : a <= .15 ? D[d] : D[d] * Math.max(.5, 1 - 2.5 * (a - .15));
    return m / Math.min(MAX_MS, Math.max(WALK_MS, v * f));
  }
  return g <= RIDE_MAX[d] ? Math.hypot(m / (v * F[d] * U[d]), g * m / (c * U[d])) : pushSeconds(m, g * m, prefs);
}

export const difficultyOf = (t: Trail): Difficulty => t.d ?? (t.k === 'path' ? 1 : 0);

/** Smoothed height at each vertex: mean height over ±50 m along the trail. */
export function profile(t: Trail): number[] {
  const at = [0], z = t.c.map((p) => p[2]), n = z.length;
  for (let i = 1; i < n; i++) at.push(at[i - 1] + distM(t.c[i - 1], t.c[i]));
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

interface Edge { to: number; s: number; m: number; dz: number; f: number; c: LngLat[]; d?: Difficulty; j?: 1 }
interface Graph { out: Edge[][]; S: number; T: number; nl: number; direct: number }

const pointAt = (c: readonly (readonly number[])[], i: number, t: number): LngLat =>
  [c[i - 1][0] + (c[i][0] - c[i - 1][0]) * t, c[i - 1][1] + (c[i][1] - c[i - 1][1]) * t];

export function nearestOn(area: MtbArea, ll: LngLat): { m: number; ll: LngLat } | null {
  let best: { m: number; ll: LngLat } | null = null;
  const take = (m: number, p: LngLat) => { if (m <= REACH_M && (!best || m < best.m)) best = { m, ll: p }; };
  for (const t of area.trails) { const b = beside(t.c, ll); if (b.d <= REACH_M) take(b.d, pointAt(t.c, b.i, b.t)); }
  for (const l of area.lifts) for (const p of [l.c[0], l.c.at(-1)!]) take(distM(p, ll), p);
  return best;
}

export function mtbRoute(area: MtbArea, from: LngLat, to: LngLat, prefs: Prefs): Route | null {
  const g = graph(area, from, to, prefs);
  return g && search(area, g, prefs.max);
}

export function mtbRouteOptions(area: MtbArea, from: LngLat, to: LngLat, kmh: number, climb: number, noLiftDown?: boolean): Route[] {
  const out: Route[] = [], g = graph(area, from, to, { kmh, climb, max: 5, noLiftDown });
  for (const max of [1, 2, 3, 4, 5] as Difficulty[]) {
    const r = g && search(area, g, max), last = out.at(-1);
    if (r && (!last || (r.s < last.s - 60 && r.hardest > last.hardest))) out.push(r);
  }
  return out;
}

function graph(area: MtbArea, from: LngLat, to: LngLat, prefs: Prefs): Graph | null {
  const pts: LngLat[] = [], ids = new Map<string, number>(), owner: number[] = [];
  const key = (p: readonly number[]) => p[0] + ',' + p[1];
  const nl = area.lifts.length;
  const vertex = (p: readonly number[], f: number) => {
    let i = ids.get(key(p));
    if (i === undefined) { ids.set(key(p), (i = pts.length)); pts.push([p[0], p[1]]); owner.push(f); }
    else if (owner[i] !== f) owner[i] = -2;
    return i;
  };
  const ends = area.lifts.map((l, f) => (l.c.length < 2 ? null : { a: vertex(l.c[0], f), b: vertex(l.c.at(-1)!, f) }));
  const trailV = area.trails.map((t, j) => t.c.map((p) => vertex(p, nl + j)));
  const n = pts.length, S = n, T = n + 1, FOOT = n + 2;
  const out: Edge[][] = Array.from({ length: 2 * n + 2 }, () => []);
  const extra = () => out.push([]) - 1;

  const lift = (f: number) => area.lifts[f];
  const same = (x: Lift, y: Lift) => x.n === y.n && x.k === y.k;
  const nextUp = (f: number) => area.lifts.flatMap((g, i) => (ends[i] && g.j && same(g, lift(f)) && key(g.c[0]) === key(lift(f).c.at(-1)!) ? [i] : []));
  const nextDown = (f: number) => (lift(f).j && RIDE_DOWN.has(lift(f).k)
    ? area.lifts.flatMap((g, i) => (ends[i] && i !== f && same(g, lift(f)) && key(g.c.at(-1)!) === key(lift(f).c[0]) ? [i] : [])) : []);
  const upTo: number[] = [], downTo: number[] = [];
  ends.forEach((e, f) => { if (e) { upTo[f] = nextUp(f).length ? extra() : e.b; downTo[f] = nextDown(f).length ? extra() : e.a; } });
  const ride = (l: Lift) => (l.s && l.s > 0 && Number.isFinite(l.s) ? l.s : lengthM(l.c) / (LIFT_MS[l.k] || 4));
  ends.forEach((e, f) => {
    if (!e) return;
    const l = lift(f), m = lengthM(l.c);
    out[e.a].push({ to: upTo[f], s: ride(l) + LIFT_WAIT_S, m, dz: 0, f, c: l.c });
    if (RIDE_DOWN.has(l.k) && !prefs.noLiftDown) out[e.b].push({ to: downTo[f], s: ride(l) + LIFT_WAIT_S, m, dz: 0, f, c: [...l.c].reverse() });
    if (upTo[f] !== e.b) {
      out[upTo[f]].push({ to: e.b, s: 0, m: 0, dz: 0, f, c: [l.c.at(-1)!] });
      for (const g of nextUp(f)) out[upTo[f]].push({ to: upTo[g], s: ride(lift(g)), m: lengthM(lift(g).c), dz: 0, f: g, c: lift(g).c, j: 1 });
    }
    if (downTo[f] !== e.a) {
      out[downTo[f]].push({ to: e.a, s: 0, m: 0, dz: 0, f, c: [l.c[0]] });
      for (const g of nextDown(f)) out[downTo[f]].push({ to: downTo[g], s: ride(lift(g)), m: lengthM(lift(g).c), dz: 0, f: g, c: [...lift(g).c].reverse(), j: 1 });
    }
  });

  const zs = area.trails.map(profile), hz: number[] = [];
  const along = (f: number, a: number, b: number, A: LngLat, B: LngLat, dz: number) => {
    const t = area.trails[f - nl], d = difficultyOf(t), m = distM(A, B);
    if (a === b || !(m > 0)) return;
    out[a].push({ to: b, s: segmentSeconds(m, dz, d, prefs), m, dz, f, c: [A, B], d });
    if (!t.o) out[b].push({ to: a, s: segmentSeconds(m, -dz, d, prefs), m, dz: -dz, f, c: [B, A], d });
  };
  trailV.forEach((v, j) => {
    const z = zs[j];
    v.forEach((p, i) => { hz[p] ??= z?.[i]; });
    if (z) for (let i = 1; i < v.length; i++) along(nl + j, v[i - 1], v[i], pts[v[i - 1]], pts[v[i]], z[i] - z[i - 1]);
  });

  const within = spatialGrid(pts);
  const walk = (to: number, m: number, a: LngLat, b: LngLat, dz: number): Edge => ({ to, s: pushSeconds(m, dz, prefs), m, dz: 0, f: -1, c: [a, b] });
  for (let i = 0; i < n; i++) {
    within(pts[i], JOIN_M, (j, m) => {
      if (j !== i && (owner[i] !== owner[j] || owner[i] === -2)) out[i].push(walk(FOOT + j, m, pts[i], pts[j], hz[j] - hz[i]));
    });
  }
  const snap = (ll: LngLat) => area.trails.flatMap((t, j) => {
    const z = zs[j], b = beside(t.c, ll), len = distM(t.c[b.i - 1], t.c[b.i]);
    if (b.d > REACH_M || b.t * len < 1 || (1 - b.t) * len < 1) return [];
    const v = extra(), i = b.i, a = trailV[j][i - 1], c = trailV[j][i], P = pointAt(t.c, i, b.t), zp = z[i - 1] + (z[i] - z[i - 1]) * b.t;
    along(nl + j, a, v, pts[a], P, zp - z[i - 1]);
    along(nl + j, v, c, P, pts[c], z[i] - zp);
    return [{ v, j, i, t: b.t, P, z: zp }];
  });
  const starts = snap(from), stops = snap(to);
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

function search(area: MtbArea, g: Graph, max: Difficulty): Route | null {
  const { out, S, T, nl, direct } = g;
  const { best, via } = dijkstra(out, S, T, (e) => e.d === undefined || e.d <= max);
  if (best[T] === Infinity) return null;

  const edges: Edge[] = [];
  for (let v = T; v !== S; v = via[v].from) edges.unshift(via[v]);
  const legs: Leg[] = [];
  let lastF = NaN, hardest: Difficulty = 0;
  for (const e of edges) {
    const leg = legs.at(-1), up = Math.max(0, e.dz), down = Math.max(0, -e.dz);
    if (leg && (e.f === lastF || e.j)) {
      lastF = e.f; leg.m += e.m; leg.s += e.s; leg.up += up; leg.down += down; leg.c.push(...e.c.slice(1));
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
  const merged = mergeLegs(legs, (p, l) => { p.up += l.up; p.down += l.down; });
  const sum = (k: 'm' | 'up' | 'down') => merged.reduce((a, l) => a + l[k], 0);
  if (direct > REACH_M && !merged.some((l) => l.kind !== 'walk' && l.m > 0)) return null;
  return { s: best[T], m: sum('m'), up: sum('up'), down: sum('down'), legs: merged, hardest };
}

export function bikeStations(area: MtbArea): LngLat[] {
  const out: LngLat[] = [];
  for (const l of area.lifts) {
    const top = l.c.at(-1)!;
    if (RIDE_DOWN.has(l.k) && !l.u && l.c.length > 1 && !out.some((x) => distM(x, top) < STATION_M)) out.push(top);
  }
  return out;
}

export function areasAt<A extends { id: string; b: Box }>(list: A[], loaded: Map<string, MtbArea>, ll: LngLat, m = 0): A[] {
  return sortAreas(list, ll, m, (a) => {
    const d = loaded.get(a.id);
    return Math.min(Infinity, ...(d ? [...d.lifts, ...d.trails] : []).map((w) => beside(w.c, ll).d));
  });
}
