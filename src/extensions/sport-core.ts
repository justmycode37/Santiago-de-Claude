import { Bikes, type StopCall } from '../kante-api.ts';
import { categoryMode } from '../line-colors.ts';
import { fromSwiss, swissParts } from '../swiss-time.ts';
import type { Fix } from '../gps-filter.ts';

export type LngLat = [number, number];
export type Box = [number, number, number, number];
export type PlanEnd = { title: string; ll: LngLat; area?: string };
export const RIDE_DOWN = new Set(['gondola', 'cable_car', 'mixed_lift', 'funicular']);
export const LIFT_MS: Record<string, number> = {
  chair_lift: 4, gondola: 5.5, cable_car: 8, mixed_lift: 5, funicular: 6,
  drag_lift: 2.8, 't-bar': 2.8, 'j-bar': 2.8, platter: 2.8, rope_tow: 2, magic_carpet: .6,
};
export const COMMON_LIFT_NAMES: Record<string, string> = {
  chair_lift: 'Chair lift', gondola: 'Gondola', cable_car: 'Cable car', mixed_lift: 'Gondola', funicular: 'Funicular',
};
export const JOIN_M = 40, REACH_M = 300, STATION_M = 100;
export const MAX_ACC = 25, MIN_KMH = 3, HOLD_S = 5, MAX_GAP_S = 20, TOP_WINDOW_S = 5, MAX_DAYS = 100, ENOUGH_S = 600;

export const distM = (a: readonly number[], b: readonly number[]) =>
  Math.hypot((a[0] - b[0]) * Math.cos(((a[1] + b[1]) / 2) * Math.PI / 180), a[1] - b[1]) * 111_195;
export const lengthM = (c: LngLat[]) => c.reduce((s, p, i) => (i ? s + distM(c[i - 1], p) : 0), 0);
export const inBox = (ll: LngLat, b: Box, m = 0) => {
  const mx = m / Math.cos(ll[1] * Math.PI / 180);
  return ll[0] >= b[0] - mx && ll[0] <= b[2] + mx && ll[1] >= b[1] - m && ll[1] <= b[3] + m;
};
export function beside(c: readonly (readonly number[])[], p: LngLat) {
  const ky = 111_195, kx = Math.cos(p[1] * Math.PI / 180) * ky;
  let best = { d: Infinity, along: 0, i: 1, t: 0 }, run = 0;
  for (let i = 1; i < c.length; i++) {
    const ax = (c[i - 1][0] - p[0]) * kx, ay = (c[i - 1][1] - p[1]) * ky;
    const dx = (c[i][0] - p[0]) * kx - ax, dy = (c[i][1] - p[1]) * ky - ay, len = Math.hypot(dx, dy);
    const t = len ? Math.max(0, Math.min(1, -(ax * dx + ay * dy) / (len * len))) : 0, d = Math.hypot(ax + t * dx, ay + t * dy);
    if (d < best.d) best = { d, along: run + t * len, i, t };
    run += len;
  }
  return best;
}
export function spatialGrid(pts: LngLat[], cellM = JOIN_M) {
  const cell = cellM / 111_195, grid = new Map<string, number[]>();
  const key = (p: LngLat, dx = 0, dy = 0) => `${Math.floor(p[0] / cell) + dx}:${Math.floor(p[1] / cell) + dy}`;
  pts.forEach((p, i) => (grid.get(key(p)) ?? grid.set(key(p), []).get(key(p))!).push(i));
  return (p: LngLat, r: number, fn: (i: number, m: number) => void) => {
    const span = Math.ceil(r / cellM / Math.cos(p[1] * Math.PI / 180));
    for (let dx = -span; dx <= span; dx++) for (let dy = -span; dy <= span; dy++) {
      for (const i of grid.get(key(p, dx, dy)) || []) {
        const m = distM(p, pts[i]);
        if (m <= r) fn(i, m);
      }
    }
  };
}
export function makeVertices() {
  const pts: LngLat[] = [], ids = new Map<string, number>(), owner: number[] = [];
  const vertex = (p: readonly number[], f: number) => {
    const k = p[0] + ',' + p[1];
    let i = ids.get(k);
    if (i === undefined) {
      ids.set(k, (i = pts.length));
      pts.push([p[0], p[1]]);
      owner.push(f);
    } else if (owner[i] !== f) owner[i] = -2;
    return i;
  };
  return { pts, owner, vertex };
}
export function addWalkJoins<E>(pts: LngLat[], owner: number[], out: E[][], n: number, foot: number, edge: (i: number, j: number, m: number) => E) {
  const within = spatialGrid(pts);
  for (let i = 0; i < n; i++) within(pts[i], JOIN_M, (j, m) => {
    if (j !== i && (owner[i] !== owner[j] || owner[i] === -2)) out[i].push(edge(i, foot + j, m));
  });
  return within;
}
export function dijkstra<E extends { to: number; s: number }>(out: E[][], src: number, stop = -1, allow?: (e: E) => boolean) {
  const best = new Float64Array(out.length).fill(Infinity), via: (E & { from: number })[] = new Array(out.length), heap: [number, number][] = [[0, src]];
  best[src] = 0;
  while (heap.length) {
    const [s, v] = heap[0], last = heap.pop()!;
    if (heap.length) {
      heap[0] = last;
      for (let i = 0;;) {
        const l = 2 * i + 1, r = l + 1;
        let m = l < heap.length && heap[l][0] < heap[i][0] ? l : i;
        if (r < heap.length && heap[r][0] < heap[m][0]) m = r;
        if (m === i) break;
        [[heap[m], heap[i]], i] = [[heap[i], heap[m]], m];
      }
    }
    if (s > best[v]) continue;
    if (v === stop) break;
    for (const e of out[v]) {
      const t = s + e.s;
      if ((allow && !allow(e)) || t >= best[e.to]) continue;
      [best[e.to], via[e.to]] = [t, { ...e, from: v }];
      heap.push([t, e.to]);
      for (let i = heap.length - 1, p = (i - 1) >> 1; i > 0 && heap[p][0] > heap[i][0]; i = p, p = (i - 1) >> 1) [heap[p], heap[i]] = [heap[i], heap[p]];
    }
  }
  return { best, via };
}
type BaseLegLike = { kind: string; name: string; what?: string; m: number; s: number; c: LngLat[] };
export function mergeLegs<L extends BaseLegLike>(legs: L[], extra?: (prev: L, cur: L) => void): L[] {
  const merged: L[] = [];
  for (const l of legs) {
    const prev = merged.at(-1);
    if (prev && l.kind !== 'walk' && l.kind === prev.kind && l.name && l.name === prev.name && l.what === prev.what) {
      Object.assign(prev, { m: prev.m + l.m, s: prev.s + l.s });
      prev.c.push(...l.c.slice(1));
      extra?.(prev, l);
    } else merged.push(l);
  }
  return merged;
}
export function buildLegs<E extends { m: number; s: number; f: number; c: LngLat[]; j?: 1 }, L extends BaseLegLike>(
  via: (E & { from: number })[], S: number, T: number, make: (e: E) => L, extend?: (leg: L, e: E) => void, onMerge?: (prev: L, cur: L) => void,
): L[] {
  const edges: E[] = [], legs: L[] = [];
  for (let v = T; v !== S; v = via[v].from) edges.unshift(via[v]);
  let lastF = NaN;
  for (const e of edges) {
    const leg = legs.at(-1);
    if (leg && (e.f === lastF || e.j)) {
      Object.assign(leg, { m: leg.m + e.m, s: leg.s + e.s });
      leg.c.push(...e.c.slice(1));
      extend?.(leg, e);
    } else legs.push(make(e));
    lastF = e.f;
  }
  return mergeLegs(legs, onMerge);
}
export function pickRouteOptions<D, R extends { s: number; hardest: D }>(levels: readonly D[], solve: (max: D) => R | null, harder: (a: D, b: D) => boolean): R[] {
  const out: R[] = [];
  for (const max of levels) {
    const r = solve(max), last = out.at(-1);
    if (r && (!last || (r.s < last.s - 60 && harder(r.hardest, last.hardest)))) out.push(r);
  }
  return out;
}
export function dedupPoints<T>(items: T[], llOf: (x: T) => LngLat, max = Infinity): T[] {
  const out: T[] = [];
  for (const x of items) if (out.length < max && !out.some((y) => distM(llOf(y), llOf(x)) < STATION_M)) out.push(x);
  return out;
}
export function sortAreas<A extends { id: string; b: Box }>(list: A[], ll: LngLat, m: number, distOf: (a: A) => number): A[] {
  const near = new Map<A, number>(), size = (a: A) => (a.b[2] - a.b[0]) * (a.b[3] - a.b[1]);
  for (const a of list) if (inBox(ll, a.b, m)) near.set(a, distOf(a));
  return [...near.keys()].sort((x, y) => near.get(x)! - near.get(y)! || +inBox(ll, y.b) - +inBox(ll, x.b) || size(x) - size(y));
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
export const askedAt = (q: { date: string; time: string }, now: number) => {
  const p = swissParts(now), asked = q.date || q.time ? fromSwiss(q.date || p.date, q.time || p.time) : now;
  return Math.max(now, Number.isFinite(asked) ? asked : now);
};
export const downAt = (q: { date: string; time: string }, now: number, s: number) => Math.ceil((askedAt(q, now) + s * 1000) / 60_000) * 60_000;
export const loadedThere = <A>(named: A[], has: (a: A) => boolean, at: A[], tapped?: A) => ({
  near: [tapped, ...at.filter((a) => a !== tapped)].filter((a): a is A => !!a && has(a)), lost: named.filter((a) => !has(a)),
});
export const triedIn = <A extends { b: Box }>(near: A[], start: PlanEnd | null, you: LngLat | null, m: number): A[] => {
  const begin = start?.ll ?? you, holds = (a: A) => !!begin && inBox(begin, a.b, m);
  return start ? near.filter(holds) : [...near.filter(holds), ...near.filter((a) => !holds(a))];
};
export const startOn = (list: { b: Box }[], start: LngLat | null, tripStart: LngLat | null, you: LngLat | null, m: number) => {
  const held = (p: LngLat | null) => !!p && list.some((a) => inBox(p, a.b, m)), from = start ?? tripStart ?? you, outside = !!from && !held(from);
  return { outside, on: !outside && held(start ?? you) };
};
export function pickArea<A extends { b: Box }, R>(
  near: A[], lost: A[], start: PlanEnd | null, you: LngLat | null, m: number, route: (a: A, from: LngLat) => R[],
): { area: A; from: PlanEnd | null; options: R[] } | null {
  const begin = start?.ll ?? you, holds = (a: A) => !!begin && inBox(begin, a.b, m), tries = triedIn(near, start, you, m);
  let best = { area: tries[0] ?? near[0], from: start, options: [] as R[] };
  for (const a of tries) {
    const f = start ?? (you && inBox(you, a.b, m) ? { title: 'your position', ll: you } : null), options = f ? route(a, f.ll) : [];
    if (a === tries[0] || options.length) best = { area: a, from: f, options };
    if (options.length) return best;
  }
  return !near.length || lost.some(holds) ? null : best;
}
type BikeParts = { parts: ({ type: 'walk' } | { type: 'ride'; legs: { bikes: Bikes }[] })[] };
const bikesIn = (c: BikeParts) => c.parts.flatMap((p) => (p.type === 'ride' ? p.legs.map((l) => l.bikes) : []));
export const bikesOk = (c: BikeParts) => !bikesIn(c).includes(Bikes.NONE);
export const bikeReservation = (c: BikeParts) => bikesIn(c).includes(Bikes.RESERVATION);
export function checkJump(
  st: { jump?: { t: number; ll: LngLat } }, fix: Fix, dt: number, moved: number, maxKmh: number, snapM: number,
): 'drop' | 'anew' | 'ok' {
  if (dt <= MAX_GAP_S && moved / dt * 3.6 > maxKmh) {
    const j = st.jump, jdt = j ? (fix.t - j.t) / 1000 : 0;
    st.jump = { t: fix.t, ll: fix.ll };
    if (!j || moved - maxKmh / 3.6 * dt < snapM || !(jdt > 0 && jdt <= MAX_GAP_S && distM(j.ll, fix.ll) / jdt * 3.6 <= maxKmh)) return 'drop';
    st.jump = undefined;
    return 'anew';
  }
  st.jump = undefined;
  return 'ok';
}
export function windowTopSpeed(win: { t: number; along: number }[], fix: Fix, along: number, kmh: number, maxKmh: number, abs = false): number {
  const phone = fix.speed != null ? fix.speed * 3.6 : NaN;
  win.push({ t: fix.t, along });
  let from = -1;
  for (let i = 0; i < win.length - 1 && fix.t - win[i].t >= TOP_WINDOW_S * 1000; i++) from = i;
  if (from > 0) win.splice(0, from);
  const w = from >= 0 ? win[0] : null, overWin = w ? (abs ? Math.abs(along - w.along) : along - w.along) / (fix.t - w.t) * 3600 : 0;
  return Number.isFinite(phone) && phone > 0 && phone <= Math.min(maxKmh, Math.max(1.5 * kmh, kmh + 15)) ? phone : overWin;
}
export const pruneDays = (h: Record<string, unknown>, maxDays = MAX_DAYS) => { for (const k of Object.keys(h).sort().slice(0, -maxDays)) delete h[k]; };
export function readDays<D extends Record<string, unknown>>(
  raw: unknown, strictDate: boolean, parse: (day: string, kinds: Record<string, unknown>, out: Record<string, D>) => void,
): Record<string, D> {
  const h: Record<string, D> = {};
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) return h;
  for (const [day, kinds] of Object.entries(raw)) {
    if (!/^\d{4}-\d{2}-\d{2}$/.test(day) || !kinds || typeof kinds !== 'object') continue;
    if (strictDate && (Number.isNaN(Date.parse(day)) || new Date(day).toISOString().slice(0, 10) !== day)) continue;
    parse(day, kinds as Record<string, unknown>, h);
  }
  pruneDays(h);
  return h;
}
export function stepTracker<A, T extends { t: number; ll: LngLat; area: A; along: number }, X extends { s: number; m: number; top: number }>(
  st: { last: T | null; win?: { t: number; along: number }[]; jump?: { t: number; ll: LngLat } }, area: A, fix: Fix,
  cfg: { maxKmh: number; snapM: number; absTop?: boolean; take: (moved: number, anew: boolean) => T; count: (prev: T | null, last: T, dt: number) => X | null | undefined },
): X | null {
  if (fix.simulated || !(fix.acc <= MAX_ACC)) return null;
  let prev = st.last?.area === area ? st.last : null;
  const dt = prev ? (fix.t - prev.t) / 1000 : Infinity;
  if (dt <= 0) return null;
  const moved = prev ? distM(prev.ll, fix.ll) : 0, jmp = checkJump(st, fix, dt, moved, cfg.maxKmh, cfg.snapM);
  if (jmp === 'drop') return null;
  if (jmp === 'anew') prev = null;
  const last = st.last = cfg.take(moved, jmp === 'anew'), win = st.win ||= [], x = cfg.count(prev, last, dt);
  if (x === undefined) return null;
  if (!x) {
    win.splice(0, win.length, { t: fix.t, along: last.along });
    return null;
  }
  x.top = windowTopSpeed(win, fix, last.along, x.m / x.s * 3.6, cfg.maxKmh, cfg.absTop);
  return x;
}
