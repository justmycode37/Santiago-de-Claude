import { rulesNow } from '../../rules.ts';
import {
  beside,
  bikeReservation,
  bikesOk,
  buildLegs,
  sportStations,
  sportPaths,
  type SportPath,
  type SportEdge,
  distM,
  ENOUGH_S,
  HOLD_S,
  inBox,
  JOIN_M,
  loadedThere,
  MAX_ACC,
  MAX_DAYS,
  MAX_GAP_S,
  MIN_KMH,
  nearestWay,
  pickArea,
  pickRouteOptions,
  pruneDays,
  REACH_M,
  readDays,
  RIDE_DOWN,
  sortAreas,
  startOn,
  stepTracker,
  TOP_WINDOW_S,
  triedIn,
  viaPastStop,
  viaToTop,
  type Box,
  type LngLat,
  type PlanEnd,
} from '../sport-core.ts';
import type { Fix } from '../../gps-filter.ts';
export {
  beside,
  bikeReservation,
  bikesOk,
  distM,
  ENOUGH_S,
  HOLD_S,
  inBox,
  JOIN_M,
  loadedThere,
  MAX_ACC,
  MAX_DAYS,
  MAX_GAP_S,
  MIN_KMH,
  pickArea,
  REACH_M,
  RIDE_DOWN,
  startOn,
  TOP_WINDOW_S,
  triedIn,
  viaPastStop,
  viaToTop,
  type LngLat,
  type PlanEnd as End,
};
export type Difficulty = 0 | 1 | 2 | 3 | 4 | 5;
export type Kind = 'down' | 'flat' | 'up';
export interface Lift {
  n?: string;
  k: string;
  c: LngLat[];
  s?: number;
  j?: 1;
  u?: 1;
}
export interface Trail {
  n?: string;
  r?: string;
  d?: Difficulty;
  k: string;
  o?: 1;
  c: [number, number, number][];
}
export interface Place {
  n: string;
  k: string;
  c: LngLat;
}
export interface MtbArea {
  n: string;
  b: Box;
  lifts: Lift[];
  trails: Trail[];
  places: Place[];
}
export interface Prefs {
  kmh: number;
  climb: number;
  max: Difficulty;
  noLiftDown?: boolean;
}
export interface Leg {
  kind: 'trail' | 'lift' | 'walk';
  name: string;
  what?: string;
  m: number;
  s: number;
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
  hardest: Difficulty;
}
export interface Tally {
  s: number;
  m: number;
  dz: number;
  top: number;
}
export type History = Record<string, Record<string, Tally>>;
export interface Stretch extends Tally {
  k: Kind;
  d: Difficulty;
}
export interface Taken {
  t: number;
  ll: LngLat;
  acc: number;
  area: MtbArea;
  p: number;
  along: number;
  z: number;
  walked: number;
  from?: Taken;
}
export interface Tracker {
  last: Taken | null;
  win?: { t: number; along: number }[];
  jump?: { t: number; ll: LngLat };
}
export interface Kept {
  seen2: string | null;
  unsaved: [string, Stretch][];
  deleted?: string | null;
}
export const DIFFICULTIES: Difficulty[] = [0, 1, 2, 3, 4, 5];
export const DEFAULT_PREFS: Prefs = { kmh: 16, climb: 600, max: 2 };
export const PRESETS = [
  { name: 'Relaxed', kmh: 12, climb: 400 },
  { name: 'Steady', kmh: 16, climb: 600 },
  { name: 'Fast', kmh: 22, climb: 900 },
];
export const WALK_MS = 0.9,
  RIDE_MAX = [0.2, 0.15, 0.12, 0.05, 0, 0];
export const SNAP_M = 25,
  MAX_KMH = 80,
  HOLD_ERROR_S = 60,
  MAX_CLIMB_MH = 1800,
  FLAT_G = 0.03;
type Segment = [metres: number, rise: number, grade: number];
function times({ kmh, climb }: Prefs, segments: Segment[]) {
  return rulesNow()!<number[]>('trails', { bike: { kmh, climb, segments } });
}
export function segmentSeconds(m: number, dz: number, d: Difficulty, prefs: Prefs): number {
  return times(prefs, [[m, dz, d]])[0];
}
export const difficultyOf = (t: Trail): Difficulty => t.d ?? (t.k === 'path' ? 1 : 0);
const profiles = (trails: Trail[]) => rulesNow()!<number[][]>('trails', { smooth: trails.map((t) => t.c) });
export const profile = (t: Trail): number[] => profiles([t])[0];
const pointAt = (c: readonly (readonly number[])[], i: number, t: number): LngLat => [
  c[i - 1][0] + (c[i][0] - c[i - 1][0]) * t,
  c[i - 1][1] + (c[i][1] - c[i - 1][1]) * t,
];
export function nearestOn(area: MtbArea, ll: LngLat): { m: number; ll: LngLat } | null {
  const b = nearestWay(area.trails, ll, REACH_M + 1e-9);
  let best = b.p >= 0 ? { m: b.d, ll: pointAt(area.trails[b.p].c, b.i, b.t) } : null;
  for (const l of area.lifts)
    for (const p of [l.c[0], l.c.at(-1)!]) {
      const m = distM(p, ll);
      if (m <= REACH_M && (!best || m < best.m)) best = { m, ll: p };
    }
  return best;
}
export function mtbRoute(area: MtbArea, from: LngLat, to: LngLat, prefs: Prefs): Route | null {
  const [path] = bikePaths(area, from, to, prefs, [prefs.max]);
  return path ? buildRoute(area, path) : null;
}
export function mtbRouteOptions(
  area: MtbArea,
  from: LngLat,
  to: LngLat,
  kmh: number,
  climb: number,
  noLiftDown?: boolean,
): Route[] {
  const paths = bikePaths(area, from, to, { kmh, climb, noLiftDown }, [1, 2, 3, 4, 5]);
  return pickRouteOptions(
    paths.map((path) => buildRoute(area, path)),
    false,
  );
}
function bikePaths(area: MtbArea, from: LngLat, to: LngLat, prefs: Omit<Prefs, 'max'>, levels: number[]) {
  const ways = area.trails.map((t) => ({ line: t.c, grade: t.d ?? -1, two: !t.o, path: t.k === 'path' }));
  return sportPaths({
    lifts: area.lifts,
    ways,
    from,
    to,
    levels,
    kmh: prefs.kmh,
    climb: prefs.climb,
    noDown: prefs.noLiftDown,
  });
}
function buildRoute(area: MtbArea, path: SportPath): Route {
  const nl = area.lifts.length;
  let hardest: Difficulty = 0;
  const legs = buildLegs<SportEdge, Leg>(
    path.edges,
    (e) => {
      const up = Math.max(0, e.dz),
        down = Math.max(0, -e.dz);
      if (e.f < 0) return { kind: 'walk', name: '', m: e.m, s: e.s, up, down, c: [...e.c] };
      if (e.f < nl)
        return {
          kind: 'lift',
          name: area.lifts[e.f].n || '',
          what: area.lifts[e.f].k,
          m: e.m,
          s: e.s,
          up,
          down,
          c: [...e.c],
        };
      const t = area.trails[e.f - nl];
      hardest = Math.max(hardest, difficultyOf(t)) as Difficulty;
      return { kind: 'trail', name: t.n || t.r || '', what: t.d?.toString(), m: e.m, s: e.s, up, down, c: [...e.c] };
    },
    (leg, e) => Object.assign(leg, { up: leg.up + Math.max(0, e.dz), down: leg.down + Math.max(0, -e.dz) }),
    (p, l) => Object.assign(p, { up: p.up + l.up, down: p.down + l.down }),
  );
  const sum = (k: 'm' | 'up' | 'down') => legs.reduce((a, l) => a + l[k], 0);
  return { s: path.seconds, m: sum('m'), up: sum('up'), down: sum('down'), legs, hardest };
}
export const bikeStations = (area: MtbArea): LngLat[] =>
  sportStations({
    lifts: area.lifts,
    ways: [],
    levels: [],
    kmh: DEFAULT_PREFS.kmh,
    climb: DEFAULT_PREFS.climb,
    to: [area.b[0], area.b[1]],
  }).map(({ ll }) => ll);
export const areasAt = <A extends { id: string; b: Box }>(
  list: A[],
  loaded: Map<string, MtbArea>,
  ll: LngLat,
  m = 0,
): A[] =>
  sortAreas(list, ll, m, (a) =>
    Math.min(
      Infinity,
      ...(loaded.get(a.id) ? [...loaded.get(a.id)!.lifts, ...loaded.get(a.id)!.trails] : []).map(
        (w) => beside(w.c, ll).d,
      ),
    ),
  );
const onTrail = (area: MtbArea, ll: LngLat) => {
  const b = nearestWay(area.trails, ll, SNAP_M),
    z = b.p < 0 || area.lifts.some((l) => beside(l.c, ll).d < b.d) ? null : profile(area.trails[b.p]);
  return z ? { p: b.p, along: b.along, z: z[b.i - 1] + (z[b.i] - z[b.i - 1]) * b.t } : { p: -1, along: 0, z: 0 };
};
export const trackFix = (st: Tracker, area: MtbArea, fix: Fix): Stretch | null =>
  stepTracker<MtbArea, Taken, Stretch>(st, area, fix, {
    maxKmh: MAX_KMH,
    snapM: SNAP_M,
    absTop: true,
    take: (moved, anew) =>
      ((at) => ({
        t: fix.t,
        ll: fix.ll,
        acc: fix.acc,
        area,
        ...at,
        walked: (st.last?.walked ?? 0) + moved,
        p: anew ? -1 : at.p,
      }))(onTrail(area, fix.ll)),
    count(prev, last, dt) {
      if (!prev || dt > MAX_GAP_S || last.p < 0 || fix.speed === 0) return null;
      const from = prev.from ?? prev,
        s = (fix.t - from.t) / 1000;
      if (last.p !== from.p) return null;
      const t = area.trails[last.p],
        fwd = last.along - from.along,
        m = Math.abs(fwd),
        kmh = (m / s) * 3.6,
        inError = m <= from.acc + fix.acc;
      if ((inError || kmh < MIN_KMH) && s < (inError ? HOLD_ERROR_S : HOLD_S) && (!t.o || fwd > -SNAP_M))
        return ((last.from = from), undefined);
      if (inError || kmh < MIN_KMH || kmh > MAX_KMH || (t.o && fwd < 0) || m > (last.walked - from.walked) * 1.3 + 5)
        return null;
      const dz = last.z - from.z,
        g = dz / m,
        d = difficultyOf(t),
        k: Kind = g < -FLAT_G ? 'down' : g > FLAT_G ? 'up' : 'flat';
      return g > 0 && (g > RIDE_MAX[d] || (dz / s) * 3600 > MAX_CLIMB_MH) ? null : { k, d, s, m, dz, top: 0 };
    },
  });
const bin = (g: number) => (g > 0 ? '+' : '-') + Math.round(Math.abs(g) * 50) * 2,
  r = (v: number, k = 10) => Math.round(v * k) / k;
const add = (sums: Record<string, Tally>, k: string, x: Tally) =>
  ((t) =>
    Object.assign(t, { s: r(t.s + x.s), m: r(t.m + x.m), dz: r(t.dz + x.dz, 100), top: r(Math.max(t.top, x.top)) }))(
    (sums[k] ||= { s: 0, m: 0, dz: 0, top: 0 }),
  );
export const addStretch = (h: History, day: string, x: Stretch): void => (
  add((h[day] ||= {}), x.k + x.d + ':' + bin(x.dz / x.m), x), pruneDays(h)
);
const read = (raw: unknown, key: (k: string, t: Tally) => string | null): History => {
  const ok = (v: unknown, min: number) => typeof v === 'number' && Number.isFinite(v) && v >= min;
  return readDays<Record<string, Tally>>(raw, true, (day, kinds, h) => {
    for (const [k, t] of Object.entries(kinds as Record<string, Partial<Tally> | null>))
      if (t && ok(t.s, 0) && t.s! > 0 && ok(t.m, 0) && t.m! > 0 && ok(t.dz, -Infinity) && ok(t.top, 0)) {
        const x = { s: t.s!, m: t.m!, dz: t.dz!, top: t.top! },
          to = key(k, x);
        if (to) add((h[day] ||= {}), to, x);
      }
  });
};
export const sanitize = (raw: unknown): History =>
  read(raw, (k) => (/^((down|flat)[0-5]|up[0-3]):[+-]\d+$/.test(k) ? k : null));
export const migrateHistory = (raw: unknown): History =>
  read(raw, (k, t) =>
    /^((down|flat)[0-5]|up[0-3])(:-?\d+)?$/.test(k) ? k.split(':')[0] + ':' + bin(t.dz / t.m) : null,
  );
type Store = { get(key: string): string | null; set(key: string, value: string): boolean; remove(key: string): void };
export function readHistory(s: Store, k: Kept): History {
  try {
    return (k.seen2 = s.get('history2')) != null
      ? sanitize(JSON.parse(k.seen2))
      : migrateHistory(JSON.parse(s.get('history') || '{}'));
  } catch {
    return {};
  }
}
export function hold(s: Store, k: Kept, day: string, x: Stretch): void {
  if (!k.unsaved.length) k.deleted = s.get('deleted');
  k.unsaved.push([day, x]);
}
export function writeHistory(s: Store, k: Kept): History {
  if (k.unsaved.length && s.get('deleted') !== k.deleted) k.unsaved = [];
  const h = readHistory(s, k);
  for (const [day, x] of k.unsaved) addStretch(h, day, x);
  const json = k.unsaved.length ? JSON.stringify(h) : '';
  if (json && s.set('history2', json)) Object.assign(k, { unsaved: [], seen2: json });
  return h;
}
export function deleteHistory(s: Store): void {
  s.remove('history2');
  s.remove('history');
  s.set('deleted', String(Date.now()));
}
export function tally(h: History, days = Object.keys(h), grades = false): Record<string, Tally> {
  const out: Record<string, Tally> = {};
  for (const day of days) for (const [k, t] of Object.entries(h[day] || {})) add(out, grades ? k : k.split(':')[0], t);
  return out;
}
const segments = (h: History, kinds: Kind[]) =>
  Object.entries(tally(h, undefined, true)).flatMap(([k, t]) =>
    ((kd) => (kinds.includes(kd.slice(0, -1) as Kind) ? [{ ...t, d: +kd.slice(-1) as Difficulty }] : []))(
      k.split(':')[0],
    ),
  );
const segTime = (segs: (Tally & { d: Difficulty })[], kmh: number, climb: number) =>
  segs.reduce((a, t) => a + segmentSeconds(t.m, t.dz, t.d, { kmh, climb, max: 5 }), 0);
function solve(time: (x: number) => number, s: number, lo: number, hi: number, step: number): number {
  for (let i = 0; i < 30; i++) ((mid) => (time(mid) > s ? (lo = mid) : (hi = mid)))((lo + hi) / 2);
  return Math.round((lo + hi) / 2 / step) * step;
}
export function measuredKmh(h: History): number | null {
  const segs = segments(h, ['down', 'flat']),
    s = segs.reduce((a, t) => a + t.s, 0);
  if (s < ENOUGH_S) return null;
  let kmh = DEFAULT_PREFS.kmh;
  if (measuredClimb(h, kmh) === null) return solve((v) => segTime(segs, v, v * 37.5), s, 6, 40, 1);
  for (let i = 0; i < 3; i++) kmh = solve((v) => segTime(segs, v, measuredClimb(h, kmh)!), s, 6, 40, 1);
  return kmh;
}
export const measuredClimb = (h: History, kmh: number): number | null =>
  ((segs) =>
    ((s) => (s < ENOUGH_S ? null : solve((climb) => segTime(segs, kmh, climb), s, 100, 2000, 10)))(
      segs.reduce((a, t) => a + t.s, 0),
    ))(segments(h, ['up']));
