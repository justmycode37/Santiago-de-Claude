import {
  addWalkJoins, askedAt, beside, buildLegs, dedupPoints, dijkstra, distM, downAt, inBox, JOIN_M, lengthM,
  LIFT_MS, makeVertices, mergeLegs, pickRouteOptions, REACH_M, RIDE_DOWN, sortAreas, spatialGrid, valleyStop,
  type Box, type LngLat,
} from '../sport-core.ts';

export {
  askedAt, beside, dijkstra, distM, downAt, inBox, JOIN_M, lengthM, mergeLegs, REACH_M, RIDE_DOWN, sortAreas, spatialGrid, valleyStop,
  type Box, type LngLat,
};
export type Difficulty = 'novice' | 'easy' | 'intermediate' | 'advanced' | 'expert' | 'freeride';
export interface Lift { n?: string; k: string; c: LngLat[]; s?: number; j?: 1 }
export interface Piste { n?: string; r?: string; d?: Difficulty; c: LngLat[]; w?: 1 }
export interface Place { n: string; k: string; c: LngLat }
export interface SkiArea { n: string; b: Box; lifts: Lift[]; pistes: Piste[]; places: Place[] }
export interface Prefs { kmh: number; max: Difficulty; waits?: number[]; skisDown?: boolean }
export interface Leg { kind: 'piste' | 'lift' | 'walk'; name: string; what?: string; m: number; s: number; c: LngLat[] }
export interface Route { s: number; m: number; legs: Leg[]; hardest: Difficulty }

export const DIFFICULTIES: Difficulty[] = ['novice', 'easy', 'intermediate', 'advanced', 'expert', 'freeride'];
export const DEFAULT_PREFS: Prefs = { kmh: 25, max: 'advanced' };
export const PACE: Record<Difficulty, number> = { novice: 1, easy: 1, intermediate: .9, advanced: .75, expert: .65, freeride: .6 };
export const takes = (p: Piste, max: Difficulty) => DIFFICULTIES.indexOf(p.d || (p.w ? 'easy' : 'intermediate')) <= DIFFICULTIES.indexOf(max);

interface Edge { to: number; s: number; m: number; f: number; c: LngLat[] }

function graph(area: SkiArea, to: LngLat, prefs: Prefs) {
  const { pts, owner, vertex } = makeVertices(), out: Edge[][] = [], nl = area.lifts.length;
  const vtx = (p: LngLat, f: number) => {
    const i = vertex(p, f);
    while (out.length <= i) out.push([]);
    return i;
  };
  const goneOn = new Set(area.lifts.filter((l) => l.j).map((l) => [l.n, l.k, l.c[0]].join()));
  area.lifts.forEach((l, f) => {
    const wait = prefs.waits?.[f] ?? 120;
    if (l.c.length < 2 || wait === Infinity) return;
    const a = vtx(l.c[0], f), b = vtx(l.c.at(-1)!, f), m = lengthM(l.c), ride = l.s || m / (LIFT_MS[l.k] || 4);
    out[a].push({ to: b, s: ride + (l.j ? 0 : wait), m, f, c: l.c });
    if (RIDE_DOWN.has(l.k) && !prefs.skisDown) {
      out[b].push({ to: a, s: ride + (goneOn.has([l.n, l.k, l.c.at(-1)].join()) ? 0 : wait), m, f, c: [...l.c].reverse() });
    }
  });
  area.pistes.forEach((p, j) => {
    if (!takes(p, prefs.max)) return;
    const f = nl + j, ms = (prefs.kmh / 3.6) * PACE[p.d || (p.w ? 'easy' : 'intermediate')];
    for (let i = 1; i < p.c.length; i++) {
      const a = vtx(p.c[i - 1], f), b = vtx(p.c[i], f), m = distM(p.c[i - 1], p.c[i]);
      out[a].push({ to: b, s: m / ms, m, f, c: [p.c[i - 1], p.c[i]] });
      if (p.w) out[b].push({ to: a, s: m / ms, m, f, c: [p.c[i], p.c[i - 1]] });
    }
  });
  const n = pts.length, S = n, T = n + 1, FOOT = n + 2;
  const within = addWalkJoins(pts, owner, out, n, FOOT, (i, toV, m) => ({ to: toV, s: m, m, f: -1, c: [pts[i], pts[toV - FOOT]] }));
  out.push([], []);
  within(to, REACH_M, (i, m) => out[i].push({ to: T, s: m, m, f: -1, c: [pts[i], to] }));
  for (let i = 0; i < n; i++) out.push(out[i].filter((e) => e.f >= 0 || e.to === T));
  return { pts, out, nl, S, T, within };
}

export function skiRoute(area: SkiArea, from: LngLat, to: LngLat, prefs: Prefs): Route | null {
  const { pts, out, nl, S, T, within } = graph(area, to, prefs), direct = distM(from, to);
  within(from, REACH_M, (i, m) => out[S].push({ to: i, s: m, m, f: -1, c: [from, pts[i]] }));
  if (direct <= REACH_M) out[S].push({ to: T, s: direct, m: direct, f: -1, c: [from, to] });
  if (!out[S].length) return null;
  const { best, via } = dijkstra(out, S, T);
  if (best[T] === Infinity) return null;
  let hardest: Difficulty = 'easy';
  const legs = buildLegs<Edge, Leg>(via, S, T, (e) => {
    if (e.f < 0) return { kind: 'walk', name: '', m: e.m, s: e.s, c: [...e.c] };
    if (e.f < nl) return { kind: 'lift', name: area.lifts[e.f].n || '', what: area.lifts[e.f].k, m: e.m, s: e.s, c: [...e.c] };
    const p = area.pistes[e.f - nl], d = p.d || (p.w ? 'easy' : 'intermediate');
    if (DIFFICULTIES.indexOf(d) > DIFFICULTIES.indexOf(hardest)) hardest = d;
    return { kind: 'piste', name: p.n || p.r || '', what: p.d, m: e.m, s: e.s, c: [...e.c] };
  });
  return { s: best[T], m: legs.reduce((a, l) => a + l.m, 0), legs, hardest };
}

export const skiRouteOptions = (area: SkiArea, from: LngLat, to: LngLat, kmh: number, waits?: number[], skisDown?: boolean): Route[] =>
  pickRouteOptions(['easy', 'intermediate', 'advanced', 'expert', 'freeride'] as Difficulty[],
    (max) => skiRoute(area, from, to, { kmh, max, waits, skisDown }), (a, b) => a !== b);

export function skiTimes(area: SkiArea, froms: LngLat[], to: LngLat, prefs: Prefs): number[] {
  const { out, T, within } = graph(area, to, prefs), back: Edge[][] = out.map(() => []);
  out.forEach((es, v) => es.forEach((e) => back[e.to].push({ ...e, to: v })));
  const { best } = dijkstra(back, T);
  return froms.map((from) => {
    const direct = distM(from, to);
    let s = direct <= REACH_M ? direct : Infinity;
    within(from, REACH_M, (i, m) => { s = Math.min(s, m + best[i]); });
    return s;
  });
}

export function areasAt<A extends { id: string; b: Box }>(list: A[], loaded: Map<string, SkiArea>, ll: LngLat, m = 0): A[] {
  const k = Math.cos(ll[1] * Math.PI / 180);
  return sortAreas(list, ll, m, (a) => {
    const d = loaded.get(a.id);
    let best = Infinity;
    for (const w of d ? [...d.lifts, ...d.pistes] : []) for (const c of w.c) best = Math.min(best, ((c[0] - ll[0]) * k) ** 2 + (c[1] - ll[1]) ** 2);
    return best;
  });
}

export function skiStations(area: SkiArea, to: LngLat, prefs: Prefs, n = 3): { ll: LngLat; s: number }[] {
  const tops = area.lifts.filter((l, f) => RIDE_DOWN.has(l.k) && l.c.length > 1 && prefs.waits?.[f] !== Infinity).map((l) => l.c.at(-1)!);
  const s = skiTimes(area, tops, to, prefs);
  return dedupPoints(tops.map((ll, i) => ({ ll, s: s[i] })).filter((x) => x.s < Infinity).sort((a, b) => a.s - b.s), (x) => x.ll, n);
}
