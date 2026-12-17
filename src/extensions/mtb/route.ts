import {
  addWalkJoins, beside, buildLegs, dedupPoints, dijkstra, distM, inBox, JOIN_M, lengthM, LIFT_MS, makeVertices,
  pickRouteOptions, REACH_M, RIDE_DOWN, sortAreas, type Box, type LngLat,
} from '../sport-core.ts';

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
export const WALK_MS = .9, RIDE_MAX = [.2, .15, .12, .05, 0, 0];
const F = [1, .8, .6, .4, .25, .2], D = [1.8, 1.3, .9, .55, .3, .2], U = [1, .85, .7, .5], MAX_MS = 50 / 3.6;

const pushSeconds = (m: number, dz: number, prefs: Prefs) =>
  (dz > 0 ? Math.hypot(m / WALK_MS, Math.min(dz, .4 * m) / (.6 * prefs.climb / 3600)) : m / WALK_MS);
export function segmentSeconds(m: number, dz: number, d: Difficulty, prefs: Prefs): number {
  if (!(m > 0)) return 0;
  const g = Math.max(-.4, Math.min(.4, dz / m)), v = prefs.kmh / 3.6, c = prefs.climb / 3600;
  if (g <= 0) {
    const a = -g, f = a < .06 ? F[d] + (D[d] - F[d]) * a / .06 : a <= .15 ? D[d] : D[d] * Math.max(.5, 1 - 2.5 * (a - .15));
    return m / Math.min(MAX_MS, Math.max(WALK_MS, v * f));
  }
  return g <= RIDE_MAX[d] ? Math.hypot(m / (v * F[d] * U[d]), g * m / (c * U[d])) : pushSeconds(m, g * m, prefs);
}
export const difficultyOf = (t: Trail): Difficulty => t.d ?? (t.k === 'path' ? 1 : 0);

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
  for (const t of area.trails) {
    const b = beside(t.c, ll);
    if (b.d <= REACH_M) take(b.d, pointAt(t.c, b.i, b.t));
  }
  for (const l of area.lifts) for (const p of [l.c[0], l.c.at(-1)!]) take(distM(p, ll), p);
  return best;
}

export const mtbRoute = (area: MtbArea, from: LngLat, to: LngLat, prefs: Prefs): Route | null => {
  const g = graph(area, from, to, prefs);
  return g && search(area, g, prefs.max);
};
export function mtbRouteOptions(area: MtbArea, from: LngLat, to: LngLat, kmh: number, climb: number, noLiftDown?: boolean): Route[] {
  const g = graph(area, from, to, { kmh, climb, max: 5, noLiftDown });
  return pickRouteOptions([1, 2, 3, 4, 5] as Difficulty[], (max) => (g ? search(area, g, max) : null), (a, b) => a > b);
}

function graph(area: MtbArea, from: LngLat, to: LngLat, prefs: Prefs): Graph | null {
  const { pts, owner, vertex } = makeVertices(), key = (p: readonly number[]) => p[0] + ',' + p[1], nl = area.lifts.length;
  const ends = area.lifts.map((l, f) => (l.c.length < 2 ? null : { a: vertex(l.c[0], f), b: vertex(l.c.at(-1)!, f) }));
  const trailV = area.trails.map((t, j) => t.c.map((p) => vertex(p, nl + j)));
  const n = pts.length, S = n, T = n + 1, FOOT = n + 2, out: Edge[][] = Array.from({ length: 2 * n + 2 }, () => []);
  const extra = () => out.push([]) - 1;
  const ride = (l: Lift) => (l.s && l.s > 0 && Number.isFinite(l.s) ? l.s : lengthM(l.c) / (LIFT_MS[l.k] || 4));
  const chain = (f: number, down: boolean) => {
    const l = area.lifts[f];
    if (down && (!l.j || !RIDE_DOWN.has(l.k))) return [];
    return area.lifts.flatMap((g, i) => (ends[i] && g.n === l.n && g.k === l.k && (down
      ? i !== f && key(g.c.at(-1)!) === key(l.c[0]) : g.j && key(g.c[0]) === key(l.c.at(-1)!)) ? [i] : []));
  };
  const upTo = ends.map((e, f) => (e ? (chain(f, false).length ? extra() : e.b) : -1));
  const downTo = ends.map((e, f) => (e ? (chain(f, true).length ? extra() : e.a) : -1));
  const addLiftDir = (f: number, down: boolean, fromV: number, toV: number, destV: number, coords: LngLat[]) => {
    const l = area.lifts[f];
    out[fromV].push({ to: toV, s: ride(l) + 240, m: lengthM(l.c), dz: 0, f, c: coords });
    if (toV === destV) return;
    out[toV].push({ to: destV, s: 0, m: 0, dz: 0, f, c: [coords.at(-1)!] });
    for (const g of chain(f, down)) {
      const gl = area.lifts[g];
      out[toV].push({ to: down ? downTo[g] : upTo[g], s: ride(gl), m: lengthM(gl.c), dz: 0, f: g, c: down ? [...gl.c].reverse() : gl.c, j: 1 });
    }
  };
  ends.forEach((e, f) => {
    if (!e) return;
    addLiftDir(f, false, e.a, upTo[f], e.b, area.lifts[f].c);
    if (RIDE_DOWN.has(area.lifts[f].k) && !prefs.noLiftDown) addLiftDir(f, true, e.b, downTo[f], e.a, [...area.lifts[f].c].reverse());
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
  const walk = (toV: number, m: number, a: LngLat, b: LngLat, dz: number): Edge => ({ to: toV, s: pushSeconds(m, dz, prefs), m, dz: 0, f: -1, c: [a, b] });
  const within = addWalkJoins(pts, owner, out, n, FOOT, (i, toV, m) => walk(toV, m, pts[i], pts[toV - FOOT], hz[toV - FOOT] - hz[i]));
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
    let best = { d: Infinity, z: NaN };
    const take = (d: number, z: number | undefined) => { if (z !== undefined && d < best.d) best = { d, z }; };
    for (const s of snaps) take(distM(ll, s.P), s.z);
    within(ll, REACH_M, (i, m) => take(m, hz[i]));
    return best.z;
  };
  const zFrom = heightAt(from, starts), zTo = heightAt(to, stops);
  for (const s of starts) {
    out[S].push(walk(s.v, distM(from, s.P), from, s.P, s.z - zFrom));
    for (const e of stops) {
      if (e.j !== s.j || e.i !== s.i || distM(s.P, e.P) < 1) continue;
      if (s.t < e.t) along(nl + s.j, s.v, e.v, s.P, e.P, e.z - s.z);
      else along(nl + s.j, e.v, s.v, e.P, s.P, s.z - e.z);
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

function search(area: MtbArea, { out, S, T, nl, direct }: Graph, max: Difficulty): Route | null {
  const { best, via } = dijkstra(out, S, T, (e) => e.d === undefined || e.d <= max);
  if (best[T] === Infinity) return null;
  let hardest: Difficulty = 0;
  const legs = buildLegs<Edge, Leg>(via, S, T, (e) => {
    const up = Math.max(0, e.dz), down = Math.max(0, -e.dz);
    if (e.f < 0) return { kind: 'walk', name: '', m: e.m, s: e.s, up, down, c: [...e.c] };
    if (e.f < nl) return { kind: 'lift', name: area.lifts[e.f].n || '', what: area.lifts[e.f].k, m: e.m, s: e.s, up, down, c: [...e.c] };
    const t = area.trails[e.f - nl];
    hardest = Math.max(hardest, difficultyOf(t)) as Difficulty;
    return { kind: 'trail', name: t.n || t.r || '', what: t.d?.toString(), m: e.m, s: e.s, up, down, c: [...e.c] };
  }, (leg, e) => Object.assign(leg, { up: leg.up + Math.max(0, e.dz), down: leg.down + Math.max(0, -e.dz) }),
  (p, l) => Object.assign(p, { up: p.up + l.up, down: p.down + l.down }));
  const sum = (k: 'm' | 'up' | 'down') => legs.reduce((a, l) => a + l[k], 0);
  if (direct > REACH_M && !legs.some((l) => l.kind !== 'walk' && l.m > 0)) return null;
  return { s: best[T], m: sum('m'), up: sum('up'), down: sum('down'), legs, hardest };
}

export const bikeStations = (area: MtbArea): LngLat[] =>
  dedupPoints(area.lifts.filter((l) => RIDE_DOWN.has(l.k) && !l.u && l.c.length > 1).map((l) => l.c.at(-1)!), (p) => p);
export const areasAt = <A extends { id: string; b: Box }>(list: A[], loaded: Map<string, MtbArea>, ll: LngLat, m = 0): A[] =>
  sortAreas(list, ll, m, (a) => Math.min(Infinity, ...(loaded.get(a.id) ? [...loaded.get(a.id)!.lifts, ...loaded.get(a.id)!.trails] : []).map((w) => beside(w.c, ll).d)));
