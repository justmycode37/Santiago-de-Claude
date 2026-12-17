import type { StopCall } from '../../kante-api.ts';
import { categoryMode } from '../../line-colors.ts';
import { fromSwiss, swissParts } from '../../swiss-time.ts';

export type LngLat = [number, number];
export type Box = [number, number, number, number];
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
const LIFT_MS: Record<string, number> = {
  chair_lift: 4, gondola: 5.5, cable_car: 8, mixed_lift: 5, funicular: 6,
  drag_lift: 2.8, 't-bar': 2.8, 'j-bar': 2.8, platter: 2.8, rope_tow: 2, magic_carpet: .6,
};
export const RIDE_DOWN = new Set(['gondola', 'cable_car', 'mixed_lift', 'funicular']);
const LIFT_WAIT_S = 120;
const WALK_MS = 1;
export const JOIN_M = 40;
export const REACH_M = 300;
const STATION_M = 100;

export function distM(a: readonly number[], b: readonly number[]): number {
  const k = Math.cos(((a[1] + b[1]) / 2) * Math.PI / 180);
  return Math.hypot((a[0] - b[0]) * k, a[1] - b[1]) * 111_195;
}
export const lengthM = (c: LngLat[]) => c.reduce((s, p, i) => (i ? s + distM(c[i - 1], p) : 0), 0);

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

export function spatialGrid(pts: LngLat[], cellM = JOIN_M) {
  const cell = cellM / 111_195;
  const grid = new Map<string, number[]>();
  const key = (p: LngLat, dx = 0, dy = 0) => `${Math.floor(p[0] / cell) + dx}:${Math.floor(p[1] / cell) + dy}`;
  pts.forEach((p, i) => { const k = key(p), g = grid.get(k); if (g) g.push(i); else grid.set(k, [i]); });
  return (p: LngLat, r: number, fn: (i: number, m: number) => void) => {
    const span = Math.ceil(r / cellM / Math.cos(p[1] * Math.PI / 180));
    for (let dx = -span; dx <= span; dx++) {
      for (let dy = -span; dy <= span; dy++) {
        for (const i of grid.get(key(p, dx, dy)) || []) {
          const m = distM(p, pts[i]);
          if (m <= r) fn(i, m);
        }
      }
    }
  };
}

export function dijkstra<E extends { to: number; s: number }>(out: E[][], src: number, stop = -1, allow?: (e: E) => boolean) {
  const best = new Float64Array(out.length).fill(Infinity);
  const via: (E & { from: number })[] = new Array(out.length);
  const heap: [number, number][] = [[0, src]];
  best[src] = 0;
  const push = (x: [number, number]) => {
    heap.push(x);
    for (let i = heap.length - 1; i > 0;) {
      const p = (i - 1) >> 1;
      if (heap[p][0] <= heap[i][0]) break;
      [heap[p], heap[i]] = [heap[i], heap[p]];
      i = p;
    }
  };
  const pop = () => {
    const top = heap[0], last = heap.pop()!;
    if (heap.length) {
      heap[0] = last;
      for (let i = 0;;) {
        const l = 2 * i + 1, r = l + 1;
        let m = i;
        if (l < heap.length && heap[l][0] < heap[m][0]) m = l;
        if (r < heap.length && heap[r][0] < heap[m][0]) m = r;
        if (m === i) break;
        [heap[m], heap[i]] = [heap[i], heap[m]];
        i = m;
      }
    }
    return top;
  };
  while (heap.length) {
    const [s, v] = pop();
    if (s > best[v]) continue;
    if (v === stop) break;
    for (const e of out[v]) {
      if (allow && !allow(e)) continue;
      const t = s + e.s;
      if (t < best[e.to]) { best[e.to] = t; via[e.to] = { ...e, from: v }; push([t, e.to]); }
    }
  }
  return { best, via };
}

export function mergeLegs<L extends { kind: string; name: string; what?: string; m: number; s: number; c: LngLat[] }>(
  legs: L[], extra?: (prev: L, cur: L) => void,
): L[] {
  const merged: L[] = [];
  for (const l of legs) {
    const prev = merged.at(-1);
    if (prev && l.kind !== 'walk' && l.kind === prev.kind && l.name && l.name === prev.name && l.what === prev.what) {
      prev.m += l.m; prev.s += l.s; prev.c.push(...l.c.slice(1));
      extra?.(prev, l);
    } else merged.push(l);
  }
  return merged;
}

export const takes = (p: Piste, max: Difficulty) =>
  DIFFICULTIES.indexOf(p.d || (p.w ? 'easy' : 'intermediate')) <= DIFFICULTIES.indexOf(max);

interface Edge { to: number; s: number; m: number; f: number; c: LngLat[] }

function graph(area: SkiArea, to: LngLat, prefs: Prefs) {
  const pts: LngLat[] = [], ids = new Map<string, number>(), out: Edge[][] = [], owner: number[] = [];
  const vertex = (p: LngLat, f: number) => {
    const k = p[0] + ',' + p[1];
    let i = ids.get(k);
    if (i === undefined) { ids.set(k, (i = pts.length)); pts.push(p); out.push([]); owner.push(f); }
    else if (owner[i] !== f) owner[i] = -2;
    return i;
  };
  const nl = area.lifts.length;
  const goneOn = new Set(area.lifts.filter((l) => l.j).map((l) => [l.n, l.k, l.c[0]].join()));
  area.lifts.forEach((l, f) => {
    const wait = prefs.waits?.[f] ?? LIFT_WAIT_S;
    if (l.c.length < 2 || wait === Infinity) return;
    const a = vertex(l.c[0], f), b = vertex(l.c[l.c.length - 1], f), m = lengthM(l.c);
    const ride = l.s || m / (LIFT_MS[l.k] || 4);
    out[a].push({ to: b, s: ride + (l.j ? 0 : wait), m, f, c: l.c });
    if (RIDE_DOWN.has(l.k) && !prefs.skisDown) {
      out[b].push({ to: a, s: ride + (goneOn.has([l.n, l.k, l.c.at(-1)].join()) ? 0 : wait), m, f, c: [...l.c].reverse() });
    }
  });
  area.pistes.forEach((p, j) => {
    if (!takes(p, prefs.max)) return;
    const f = nl + j, ms = (prefs.kmh / 3.6) * PACE[p.d || (p.w ? 'easy' : 'intermediate')];
    for (let i = 1; i < p.c.length; i++) {
      const a = vertex(p.c[i - 1], f), b = vertex(p.c[i], f), m = distM(p.c[i - 1], p.c[i]);
      out[a].push({ to: b, s: m / ms, m, f, c: [p.c[i - 1], p.c[i]] });
      if (p.w) out[b].push({ to: a, s: m / ms, m, f, c: [p.c[i], p.c[i - 1]] });
    }
  });
  const n = pts.length, S = n, T = n + 1, FOOT = n + 2, within = spatialGrid(pts);
  for (let i = 0; i < n; i++) {
    within(pts[i], JOIN_M, (j, m) => {
      if (j !== i && (owner[i] !== owner[j] || owner[i] === -2)) out[i].push({ to: FOOT + j, s: m / WALK_MS, m, f: -1, c: [pts[i], pts[j]] });
    });
  }
  out.push([], []);
  within(to, REACH_M, (i, m) => out[i].push({ to: T, s: m / WALK_MS, m, f: -1, c: [pts[i], to] }));
  for (let i = 0; i < n; i++) out.push(out[i].filter((e) => e.f >= 0 || e.to === T));
  return { pts, out, nl, S, T, within };
}

export function skiRoute(area: SkiArea, from: LngLat, to: LngLat, prefs: Prefs): Route | null {
  const { pts, out, nl, S, T, within } = graph(area, to, prefs);
  within(from, REACH_M, (i, m) => out[S].push({ to: i, s: m / WALK_MS, m, f: -1, c: [from, pts[i]] }));
  const direct = distM(from, to);
  if (direct <= REACH_M) out[S].push({ to: T, s: direct / WALK_MS, m: direct, f: -1, c: [from, to] });
  if (!out[S].length) return null;
  const { best, via } = dijkstra(out, S, T);
  if (best[T] === Infinity) return null;

  const edges: Edge[] = [];
  for (let v = T; v !== S; v = via[v].from) edges.unshift(via[v]);
  const legs: Leg[] = [];
  let lastF = NaN, hardest: Difficulty = 'easy';
  for (const e of edges) {
    const leg = legs.at(-1);
    if (leg && e.f === lastF) { leg.m += e.m; leg.s += e.s; leg.c.push(...e.c.slice(1)); continue; }
    lastF = e.f;
    if (e.f < 0) legs.push({ kind: 'walk', name: '', m: e.m, s: e.s, c: [...e.c] });
    else if (e.f < nl) { const l = area.lifts[e.f]; legs.push({ kind: 'lift', name: l.n || '', what: l.k, m: e.m, s: e.s, c: [...e.c] }); }
    else {
      const p = area.pistes[e.f - nl], d = p.d || (p.w ? 'easy' : 'intermediate');
      if (DIFFICULTIES.indexOf(d) > DIFFICULTIES.indexOf(hardest)) hardest = d;
      legs.push({ kind: 'piste', name: p.n || p.r || '', what: p.d, m: e.m, s: e.s, c: [...e.c] });
    }
  }
  const merged = mergeLegs(legs);
  return { s: best[T], m: merged.reduce((a, l) => a + l.m, 0), legs: merged, hardest };
}

export function skiRouteOptions(area: SkiArea, from: LngLat, to: LngLat, kmh: number, waits?: number[], skisDown?: boolean): Route[] {
  const out: Route[] = [];
  for (const max of ['easy', 'intermediate', 'advanced', 'expert', 'freeride'] as Difficulty[]) {
    const r = skiRoute(area, from, to, { kmh, max, waits, skisDown }), last = out.at(-1);
    if (r && (!last || (r.s < last.s - 60 && r.hardest !== last.hardest))) out.push(r);
  }
  return out;
}

export function skiTimes(area: SkiArea, froms: LngLat[], to: LngLat, prefs: Prefs): number[] {
  const { out, T, within } = graph(area, to, prefs);
  const back: Edge[][] = out.map(() => []);
  out.forEach((es, v) => { for (const e of es) back[e.to].push({ ...e, to: v }); });
  const { best } = dijkstra(back, T);
  return froms.map((from) => {
    const direct = distM(from, to);
    let s = direct <= REACH_M ? direct / WALK_MS : Infinity;
    within(from, REACH_M, (i, m) => { s = Math.min(s, m / WALK_MS + best[i]); });
    return s;
  });
}

export const inBox = (ll: LngLat, b: Box, m = 0) => {
  const mx = m / Math.cos(ll[1] * Math.PI / 180);
  return ll[0] >= b[0] - mx && ll[0] <= b[2] + mx && ll[1] >= b[1] - m && ll[1] <= b[3] + m;
};

export function sortAreas<A extends { id: string; b: Box }>(list: A[], ll: LngLat, m: number, distOf: (a: A) => number): A[] {
  const near = new Map<A, number>();
  for (const a of list) if (inBox(ll, a.b, m)) near.set(a, distOf(a));
  const size = (a: A) => (a.b[2] - a.b[0]) * (a.b[3] - a.b[1]);
  return [...near.keys()].sort((x, y) => near.get(x)! - near.get(y)! || +inBox(ll, y.b) - +inBox(ll, x.b) || size(x) - size(y));
}

export function areasAt<A extends { id: string; b: Box }>(list: A[], loaded: Map<string, SkiArea>, ll: LngLat, m = 0): A[] {
  const k = Math.cos(ll[1] * Math.PI / 180);
  return sortAreas(list, ll, m, (a) => {
    const d = loaded.get(a.id);
    let best = Infinity;
    for (const w of d ? [...d.lifts, ...d.pistes] : []) {
      for (const c of w.c) best = Math.min(best, ((c[0] - ll[0]) * k) ** 2 + (c[1] - ll[1]) ** 2);
    }
    return best;
  });
}

type Rides = { parts: ({ type: 'walk' } | { type: 'ride'; line: { category: string }; to: StopCall })[] };
export function valleyStop(o: { best: Rides; list: Rides[] }): StopCall | null {
  for (const j of [o.best, ...o.list]) {
    let down: StopCall | null = null;
    for (const p of j.parts) {
      if (p.type !== 'ride') continue;
      if (categoryMode(p.line.category) !== 'cable') break;
      down = p.to;
    }
    if (down) return down;
  }
  return null;
}

export function skiStations(area: SkiArea, to: LngLat, prefs: Prefs, n = 3): { ll: LngLat; s: number }[] {
  const tops = area.lifts.filter((l, f) => RIDE_DOWN.has(l.k) && l.c.length > 1 && prefs.waits?.[f] !== Infinity).map((l) => l.c.at(-1)!);
  const s = skiTimes(area, tops, to, prefs), out: { ll: LngLat; s: number }[] = [];
  for (const i of tops.map((_, i) => i).sort((a, b) => s[a] - s[b])) {
    if (out.length < n && s[i] < Infinity && !out.some((x) => distM(x.ll, tops[i]) < STATION_M)) out.push({ ll: tops[i], s: s[i] });
  }
  return out;
}

export function askedAt(q: { date: string; time: string }, now: number): number {
  const p = swissParts(now), asked = q.date || q.time ? fromSwiss(q.date || p.date, q.time || p.time) : now;
  return Math.max(now, Number.isFinite(asked) ? asked : now);
}
export const downAt = (q: { date: string; time: string }, now: number, s: number): number =>
  Math.ceil((askedAt(q, now) + s * 1000) / 60_000) * 60_000;
