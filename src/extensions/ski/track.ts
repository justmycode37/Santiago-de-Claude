import { beside, DIFFICULTIES, distM, PACE, RIDE_DOWN, type Difficulty, type LngLat, type SkiArea } from './route.ts';
import type { Fix } from '../../gps-filter.ts';

export interface Tally { s: number; m: number; top: number }
export type History = Record<string, Partial<Record<Difficulty, Tally>>>;
export interface Stretch extends Tally { d: Difficulty }
export interface Taken { t: number; ll: LngLat; area: SkiArea; p: number; along: number; from?: Taken }
export interface Tracker { last: Taken | null; win?: { t: number; along: number }[]; jump?: { t: number; ll: LngLat } }

export const MAX_ACC = 25;
export const SNAP_M = 40;
export const MAX_KMH = 120;
export const MIN_KMH = 3;
export const HOLD_S = 5;
export const MAX_GAP_S = 20;
export const TOP_WINDOW_S = 5;
export const MAX_DAYS = 100;
export const ENOUGH_S = 600;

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
  const w = from >= 0 ? win[0] : null;
  const delta = w ? (abs ? Math.abs(along - w.along) : along - w.along) : 0;
  const overWin = w ? delta / (fix.t - w.t) * 3600 : 0;
  return Number.isFinite(phone) && phone > 0 && phone <= Math.min(maxKmh, Math.max(1.5 * kmh, kmh + 15)) ? phone : overWin;
}

export const pruneDays = (h: Record<string, unknown>, maxDays = MAX_DAYS) => {
  for (const k of Object.keys(h).sort().slice(0, -maxDays)) delete h[k];
};

function onRun(area: SkiArea, ll: LngLat): { p: number; along: number } {
  let p = -1, d = SNAP_M, along = 0;
  area.pistes.forEach((x, i) => {
    if (!x.d || x.w) return;
    const b = beside(x.c, ll);
    if (b.d < d) { p = i; d = b.d; along = b.along; }
  });
  if (p >= 0 && area.lifts.some((l) => RIDE_DOWN.has(l.k) && beside(l.c, ll).d < d)) p = -1;
  return { p, along };
}

export function trackFix(st: Tracker, area: SkiArea, fix: Fix): Stretch | null {
  if (fix.simulated || !(fix.acc <= MAX_ACC)) return null;
  let prev = st.last?.area === area ? st.last : null;
  const dt = prev ? (fix.t - prev.t) / 1000 : Infinity;
  if (dt <= 0) return null;
  const moved = prev ? distM(prev.ll, fix.ll) : 0;
  const jmp = checkJump(st, fix, dt, moved, MAX_KMH, SNAP_M);
  if (jmp === 'drop') return null;
  const anew = jmp === 'anew';
  if (anew) prev = null;
  const at = onRun(area, fix.ll);
  const last: Taken = st.last = { t: fix.t, ll: fix.ll, area, ...at, p: anew ? -1 : at.p };
  const win = st.win ||= [];
  const counts = (): Stretch | null | undefined => {
    if (!prev || dt > MAX_GAP_S || at.p < 0) return null;
    const from = prev.from ?? prev, s = (fix.t - from.t) / 1000;
    if (at.p !== from.p) return null;
    const m = at.along - from.along, kmh = m / s * 3.6;
    if (kmh < MIN_KMH && m > -SNAP_M && s < HOLD_S) { last.from = from; return undefined; }
    if (kmh < MIN_KMH || kmh > MAX_KMH || m > distM(from.ll, fix.ll) * 1.3 + 5) return null;
    return { d: area.pistes[at.p].d!, s, m, top: 0 };
  };
  const x = counts();
  if (x === undefined) return null;
  if (!x) { win.length = 0; win.push({ t: fix.t, along: at.along }); return null; }
  x.top = windowTopSpeed(win, fix, at.along, x.m / x.s * 3.6, MAX_KMH);
  return x;
}

export function addStretch(h: History, day: string, x: Stretch): void {
  const t = ((h[day] ||= {})[x.d] ||= { s: 0, m: 0, top: 0 });
  t.s += x.s; t.m += x.m; t.top = Math.max(t.top, x.top);
  pruneDays(h);
}

export function sanitize(raw: unknown): History {
  const h: History = {};
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) return h;
  const ok = (v: unknown) => typeof v === 'number' && Number.isFinite(v) && v >= 0;
  for (const [day, kinds] of Object.entries(raw)) {
    if (!/^\d{4}-\d{2}-\d{2}$/.test(day) || !kinds || typeof kinds !== 'object') continue;
    for (const d of DIFFICULTIES) {
      const t = (kinds as Record<string, Partial<Tally> | null>)[d];
      if (t && ok(t.s) && t.s! > 0 && ok(t.m) && ok(t.top)) (h[day] ||= {})[d] = { s: t.s!, m: t.m!, top: t.top! };
    }
  }
  pruneDays(h);
  return h;
}

export function tally(h: History, days = Object.keys(h)): Partial<Record<Difficulty, Tally>> {
  const out: Partial<Record<Difficulty, Tally>> = {};
  for (const day of days) {
    for (const [d, t] of Object.entries(h[day] || {}) as [Difficulty, Tally][]) {
      const o = (out[d] ||= { s: 0, m: 0, top: 0 });
      o.s += t.s; o.m += t.m; o.top = Math.max(o.top, t.top);
    }
  }
  return out;
}

export function measuredKmh(h: History): number | null {
  let s = 0, easyM = 0;
  for (const [d, t] of Object.entries(tally(h)) as [Difficulty, Tally][]) { s += t.s; easyM += t.m / PACE[d]; }
  return s >= ENOUGH_S ? Math.min(80, Math.max(5, Math.round(easyM / s * 3.6))) : null;
}
