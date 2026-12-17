import {
  beside, checkJump, distM, ENOUGH_S, HOLD_S, MAX_ACC, MAX_DAYS, MAX_GAP_S, MIN_KMH, pruneDays,
  readDays, RIDE_DOWN, stepTracker, TOP_WINDOW_S, windowTopSpeed, type LngLat,
} from '../sport-core.ts';
import { DIFFICULTIES, PACE, type Difficulty, type SkiArea } from './route.ts';
import type { Fix } from '../../gps-filter.ts';

export { checkJump, ENOUGH_S, HOLD_S, MAX_ACC, MAX_DAYS, MAX_GAP_S, MIN_KMH, pruneDays, TOP_WINDOW_S, windowTopSpeed };
export interface Tally { s: number; m: number; top: number }
export type History = Record<string, Partial<Record<Difficulty, Tally>>>;
export interface Stretch extends Tally { d: Difficulty }
export interface Taken { t: number; ll: LngLat; area: SkiArea; p: number; along: number; from?: Taken }
export interface Tracker { last: Taken | null; win?: { t: number; along: number }[]; jump?: { t: number; ll: LngLat } }
export const SNAP_M = 40, MAX_KMH = 120;

function onRun(area: SkiArea, ll: LngLat): { p: number; along: number } {
  let best = { p: -1, d: SNAP_M, along: 0 };
  area.pistes.forEach((x, i) => {
    if (!x.d || x.w) return;
    const b = beside(x.c, ll);
    if (b.d < best.d) best = { p: i, d: b.d, along: b.along };
  });
  if (best.p >= 0 && area.lifts.some((l) => RIDE_DOWN.has(l.k) && beside(l.c, ll).d < best.d)) best.p = -1;
  return { p: best.p, along: best.along };
}

export const trackFix = (st: Tracker, area: SkiArea, fix: Fix): Stretch | null => stepTracker<SkiArea, Taken, Stretch>(st, area, fix, {
  maxKmh: MAX_KMH, snapM: SNAP_M,
  take: (_moved, anew) => {
    const at = onRun(area, fix.ll);
    return { t: fix.t, ll: fix.ll, area, ...at, p: anew ? -1 : at.p };
  },
  count(prev, last, dt) {
    if (!prev || dt > MAX_GAP_S || last.p < 0) return null;
    const from = prev.from ?? prev, s = (fix.t - from.t) / 1000;
    if (last.p !== from.p) return null;
    const m = last.along - from.along, kmh = m / s * 3.6;
    if (kmh < MIN_KMH && m > -SNAP_M && s < HOLD_S) {
      last.from = from;
      return undefined;
    }
    return kmh < MIN_KMH || kmh > MAX_KMH || m > distM(from.ll, fix.ll) * 1.3 + 5 ? null : { d: area.pistes[last.p].d!, s, m, top: 0 };
  },
});

const mergeTally = (t: Tally, x: Tally) => Object.assign(t, { s: t.s + x.s, m: t.m + x.m, top: Math.max(t.top, x.top) });
export function addStretch(h: History, day: string, x: Stretch): void {
  mergeTally(((h[day] ||= {})[x.d] ||= { s: 0, m: 0, top: 0 }), x);
  pruneDays(h);
}
export const sanitize = (raw: unknown): History => {
  const ok = (v: unknown) => typeof v === 'number' && Number.isFinite(v) && v >= 0;
  return readDays<Partial<Record<Difficulty, Tally>>>(raw, false, (day, kinds, h) => {
    for (const d of DIFFICULTIES) {
      const t = kinds[d] as Partial<Tally> | null;
      if (t && ok(t.s) && t.s! > 0 && ok(t.m) && ok(t.top)) (h[day] ||= {})[d] = { s: t.s!, m: t.m!, top: t.top! };
    }
  });
};
export function tally(h: History, days = Object.keys(h)): Partial<Record<Difficulty, Tally>> {
  const out: Partial<Record<Difficulty, Tally>> = {};
  for (const day of days) for (const [d, t] of Object.entries(h[day] || {}) as [Difficulty, Tally][]) mergeTally((out[d] ||= { s: 0, m: 0, top: 0 }), t);
  return out;
}
export function measuredKmh(h: History): number | null {
  const [s, easyM] = (Object.entries(tally(h)) as [Difficulty, Tally][]).reduce(([a, b], [d, t]) => [a + t.s, b + t.m / PACE[d]], [0, 0]);
  return s >= ENOUGH_S ? Math.min(80, Math.max(5, Math.round(easyM / s * 3.6))) : null;
}
