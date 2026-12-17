import { beside, DEFAULT_PREFS, difficultyOf, distM, profile, RIDE_MAX, segmentSeconds, type Difficulty, type LngLat, type MtbArea } from './route.ts';
import { checkJump, ENOUGH_S, HOLD_S, MAX_ACC, MAX_DAYS, MAX_GAP_S, MIN_KMH, pruneDays, TOP_WINDOW_S, windowTopSpeed } from '../ski/track.ts';
import type { Fix } from '../../gps-filter.ts';

export { ENOUGH_S, HOLD_S, MAX_ACC, MAX_DAYS, MAX_GAP_S, MIN_KMH, TOP_WINDOW_S };
export type Kind = 'down' | 'flat' | 'up';
export interface Tally { s: number; m: number; dz: number; top: number }
export type History = Record<string, Record<string, Tally>>;
export interface Stretch extends Tally { k: Kind; d: Difficulty }
export interface Taken { t: number; ll: LngLat; acc: number; area: MtbArea; p: number; along: number; z: number; walked: number; from?: Taken }
export interface Tracker { last: Taken | null; win?: { t: number; along: number }[]; jump?: { t: number; ll: LngLat } }

export const SNAP_M = 25;
export const MAX_KMH = 80;
export const HOLD_ERROR_S = 60;
export const MAX_CLIMB_MH = 1800;
export const FLAT_G = .03;

function onTrail(area: MtbArea, ll: LngLat): { p: number; along: number; z: number } {
  let p = -1, best = { d: SNAP_M, along: 0, i: 1, t: 0 };
  area.trails.forEach((x, i) => { const b = beside(x.c, ll); if (b.d < best.d) { p = i; best = b; } });
  if (p < 0 || area.lifts.some((l) => beside(l.c, ll).d < best.d)) return { p: -1, along: 0, z: 0 };
  const z = profile(area.trails[p]);
  return { p, along: best.along, z: z[best.i - 1] + (z[best.i] - z[best.i - 1]) * best.t };
}

export function trackFix(st: Tracker, area: MtbArea, fix: Fix): Stretch | null {
  if (fix.simulated || !(fix.acc <= MAX_ACC)) return null;
  let prev = st.last?.area === area ? st.last : null;
  const dt = prev ? (fix.t - prev.t) / 1000 : Infinity;
  if (dt <= 0) return null;
  const moved = prev ? distM(prev.ll, fix.ll) : 0;
  const jmp = checkJump(st, fix, dt, moved, MAX_KMH, SNAP_M);
  if (jmp === 'drop') return null;
  const anew = jmp === 'anew';
  if (anew) prev = null;
  const walked = (st.last?.walked ?? 0) + moved;
  const at = onTrail(area, fix.ll);
  const last: Taken = st.last = { t: fix.t, ll: fix.ll, acc: fix.acc, area, ...at, walked, p: anew ? -1 : at.p };
  const win = st.win ||= [];
  const counts = (): Stretch | null | undefined => {
    if (!prev || dt > MAX_GAP_S || at.p < 0 || fix.speed === 0) return null;
    const from = prev.from ?? prev, s = (fix.t - from.t) / 1000;
    if (at.p !== from.p) return null;
    const t = area.trails[at.p], fwd = at.along - from.along, m = Math.abs(fwd), kmh = m / s * 3.6;
    const inError = m <= from.acc + fix.acc;
    if ((inError || kmh < MIN_KMH) && s < (inError ? HOLD_ERROR_S : HOLD_S) && (!t.o || fwd > -SNAP_M)) { last.from = from; return undefined; }
    if (inError || kmh < MIN_KMH || kmh > MAX_KMH || (t.o && fwd < 0) || m > (walked - from.walked) * 1.3 + 5) return null;
    const dz = at.z - from.z, g = dz / m, d = difficultyOf(t), k: Kind = g < -FLAT_G ? 'down' : g > FLAT_G ? 'up' : 'flat';
    if (g > 0 && (g > RIDE_MAX[d] || dz / s * 3600 > MAX_CLIMB_MH)) return null;
    return { k, d, s, m, dz, top: 0 };
  };
  const x = counts();
  if (x === undefined) return null;
  if (!x) { win.length = 0; win.push({ t: fix.t, along: at.along }); return null; }
  x.top = windowTopSpeed(win, fix, at.along, x.m / x.s * 3.6, MAX_KMH, true);
  return x;
}

const bin = (g: number) => (g > 0 ? '+' : '-') + Math.round(Math.abs(g) * 50) * 2;
const r = (v: number, k = 10) => Math.round(v * k) / k;
const add = (sums: Record<string, Tally>, k: string, x: Tally) => {
  const t = (sums[k] ||= { s: 0, m: 0, dz: 0, top: 0 });
  t.s = r(t.s + x.s); t.m = r(t.m + x.m); t.dz = r(t.dz + x.dz, 100); t.top = r(Math.max(t.top, x.top));
};

export function addStretch(h: History, day: string, x: Stretch): void {
  add((h[day] ||= {}), x.k + x.d + ':' + bin(x.dz / x.m), x);
  pruneDays(h);
}

function read(raw: unknown, key: (k: string, t: Tally) => string | null): History {
  const h: History = {};
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) return h;
  const ok = (v: unknown, min: number) => typeof v === 'number' && Number.isFinite(v) && v >= min;
  for (const [day, kinds] of Object.entries(raw)) {
    if (!/^\d{4}-\d{2}-\d{2}$/.test(day) || Number.isNaN(Date.parse(day)) || new Date(day).toISOString().slice(0, 10) !== day) continue;
    if (!kinds || typeof kinds !== 'object') continue;
    for (const [k, t] of Object.entries(kinds as Record<string, Partial<Tally> | null>)) {
      if (!t || !(ok(t.s, 0) && t.s! > 0 && ok(t.m, 0) && t.m! > 0 && ok(t.dz, -Infinity) && ok(t.top, 0))) continue;
      const x = { s: t.s!, m: t.m!, dz: t.dz!, top: t.top! }, to = key(k, x);
      if (to) add((h[day] ||= {}), to, x);
    }
  }
  pruneDays(h);
  return h;
}

export const sanitize = (raw: unknown): History => read(raw, (k) => (/^((down|flat)[0-5]|up[0-3]):[+-]\d+$/.test(k) ? k : null));
export const migrateHistory = (raw: unknown): History =>
  read(raw, (k, t) => (/^((down|flat)[0-5]|up[0-3])(:-?\d+)?$/.test(k) ? k.split(':')[0] + ':' + bin(t.dz / t.m) : null));

type Store = { get(key: string): string | null; set(key: string, value: string): boolean; remove(key: string): void };
export interface Kept { seen2: string | null; unsaved: [string, Stretch][]; deleted?: string | null }

export function readHistory(s: Store, k: Kept): History {
  try {
    const kept = (k.seen2 = s.get('history2'));
    return kept != null ? sanitize(JSON.parse(kept)) : migrateHistory(JSON.parse(s.get('history') || '{}'));
  } catch { return {}; }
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
  if (json && s.set('history2', json)) { k.unsaved = []; k.seen2 = json; }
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

const segments = (h: History, kinds: Kind[]) => Object.entries(tally(h, undefined, true)).flatMap(([k, t]) => {
  const kd = k.split(':')[0];
  return kinds.includes(kd.slice(0, -1) as Kind) ? [{ ...t, d: +kd.slice(-1) as Difficulty }] : [];
});

function solve(time: (x: number) => number, s: number, lo: number, hi: number, step: number): number {
  for (let i = 0; i < 30; i++) { const mid = (lo + hi) / 2; if (time(mid) > s) lo = mid; else hi = mid; }
  return Math.round((lo + hi) / 2 / step) * step;
}

export function measuredKmh(h: History): number | null {
  const segs = segments(h, ['down', 'flat']), s = segs.reduce((a, t) => a + t.s, 0);
  if (s < ENOUGH_S) return null;
  const time = (kmh: number, climb: number) => segs.reduce((a, t) => a + segmentSeconds(t.m, t.dz, t.d, { kmh, climb, max: 5 }), 0);
  let kmh = DEFAULT_PREFS.kmh;
  if (measuredClimb(h, kmh) === null) return solve((v) => time(v, v * 37.5), s, 6, 40, 1);
  for (let i = 0; i < 3; i++) kmh = solve((v) => time(v, measuredClimb(h, kmh)!), s, 6, 40, 1);
  return kmh;
}

export function measuredClimb(h: History, kmh: number): number | null {
  const segs = segments(h, ['up']), s = segs.reduce((a, t) => a + t.s, 0);
  if (s < ENOUGH_S) return null;
  return solve((climb) => segs.reduce((a, t) => a + segmentSeconds(t.m, t.dz, t.d, { kmh, climb, max: 5 }), 0), s, 100, 2000, 10);
}
