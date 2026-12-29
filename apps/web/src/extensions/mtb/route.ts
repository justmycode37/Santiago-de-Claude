import { liftInput, solveRoutes, sportRule } from '../sport-routing.ts';
import {
  beside,
  bikeReservation,
  bikesOk,
  distM,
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
export const RIDE_MAX = [0.2, 0.15, 0.12, 0.05, 0, 0];
export const SNAP_M = 25,
  MAX_KMH = 80,
  HOLD_ERROR_S = 60,
  MAX_CLIMB_MH = 1800,
  FLAT_G = 0.03;
export const segmentSeconds = (m: number, dz: number, grade: Difficulty, prefs: Prefs) =>
  sportRule<number>('segment', { m, dz, grade, kmh: prefs.kmh, climb: prefs.climb });
export const difficultyOf = (t: Trail): Difficulty => t.d ?? (t.k === 'path' ? 1 : 0);
const wayInput = (t: Trail) => ({
  name: t.n || t.r || '',
  path: t.c.map(([x, y]) => [x, y]),
  heights: t.c.map((p) => p[2]),
  grade: t.d,
  difficulty: difficultyOf(t),
  twoWay: !t.o,
});
export const profile = (t: Trail) => sportRule<number[]>('profile', wayInput(t));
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
function routes(area: MtbArea, from: LngLat, to: LngLat, prefs: Prefs, options: boolean) {
  const input = {
    from,
    to,
    kmh: prefs.kmh,
    climb: prefs.climb,
    limit: prefs.max,
    noLiftDown: !!prefs.noLiftDown,
    lifts: area.lifts.map(liftInput),
    ways: area.trails.map(wayInput),
  };
  return solveRoutes<Route>(options, input, (r) => ({
    ...r,
    hardest: r.hardest as Difficulty,
    legs: r.legs.map(({ f, ...leg }): Leg => {
      if (f == null) return { kind: 'walk', name: '', ...leg };
      const l = area.lifts[f];
      if (l) return { kind: 'lift', name: l.n || '', what: l.k, ...leg };
      const t = area.trails[f - area.lifts.length];
      return { kind: 'trail', name: t.n || t.r || '', what: t.d?.toString(), ...leg };
    }),
  }));
}
export const mtbRoute = (area: MtbArea, from: LngLat, to: LngLat, prefs: Prefs): Route | null =>
  routes(area, from, to, prefs, false)[0] ?? null;
export const mtbRouteOptions = (
  area: MtbArea,
  from: LngLat,
  to: LngLat,
  kmh: number,
  climb: number,
  noLiftDown?: boolean,
): Route[] => routes(area, from, to, { kmh, climb, max: 5, noLiftDown }, true);
export function bikeStations(area: MtbArea): LngLat[] {
  const tops = area.lifts.filter((l) => RIDE_DOWN.has(l.k) && !l.u && l.c.length > 1).map((l) => l.c.at(-1)!);
  return sportRule<number[]>('bikeStations', tops).map((i) => tops[i]);
}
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
export const measuredKmh = (h: History) =>
  sportRule<number | null>('speed', { level: segments(h, ['down', 'flat']), up: segments(h, ['up']) });
export const measuredClimb = (h: History, kmh: number) =>
  sportRule<number | null>('climb', { up: segments(h, ['up']), kmh });
