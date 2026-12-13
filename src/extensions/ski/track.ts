// How fast the skier skis on each kind of run, measured from their GPS fixes (docs/ski.md), when they have switched
// it on. Two fixes one after the other on the same rated one-way run, going down it, are one stretch skied: its time,
// the metres it moved along the run (the run's own length, as the router counts it, not the turns across it) and the
// top speed. Lifts, coarse fixes, jumps, gaps and standing still are left out. Kept as a sum per day and kind of run,
// no track. No DOM, so tools/test_ski.mts imports it.
import { DIFFICULTIES, distM, PACE, RIDE_DOWN, type Difficulty, type LngLat, type SkiArea } from './route.ts';
import type { Fix } from '../../gps-filter.ts';

/** One kind of run on one day: seconds, metres along the run, top speed (km/h; 0: none measured). */
export interface Tally { s: number; m: number; top: number }
/** By Swiss date ("2026-12-12"), then by the run's difficulty. */
export type History = Record<string, Partial<Record<Difficulty, Tally>>>;
/** A stretch skied between two fixes. */
export interface Stretch extends Tally { d: Difficulty }
/** A fix taken: when, where, on which run (-1: none) and how far along it; `from`, the earlier fix the next stretch is
 *  measured from, when not this one (HOLD_S). */
export interface Taken { t: number; ll: LngLat; area: SkiArea; p: number; along: number; from?: Taken }
/** The last fix taken, for the next one; `win`, the last seconds skied on its run without a break (for the top
 *  speed); `jump`, the last fix left out as a jump from `last`. */
export interface Tracker {
  last: Taken | null;
  win?: { t: number; along: number }[];
  jump?: { t: number; ll: LngLat };
}

/** Fixes coarser than this (m) are left out: a stretch of 1 s is ~10 m, so their error would be the speed. */
export const MAX_ACC = 25;
/** How far from a run's line (its middle) the skier can be on it: half a wide run. */
export const SNAP_M = 40;
/** Faster than this is a jump of the GPS, not skiing. */
export const MAX_KMH = 120;
/** Slower than this is standing, queueing or waiting for friends: left out. */
export const MIN_KMH = 3;
/** A slower stretch shorter than this (s) is not yet a stop: the next one is measured from the same fix, so the fixes'
 *  error along the run is not left out when it is backwards and counted when it is forwards. */
export const HOLD_S = 5;
/** A longer gap between fixes (a tunnel, the phone asleep) is not measured. */
export const MAX_GAP_S = 20;
/** The top speed from positions alone is taken over at least this long: over 1 s their error is most of it. */
export const TOP_WINDOW_S = 5;
/** Days kept: a few seasons for most. */
export const MAX_DAYS = 100;
/** Measured time on runs before the router's speed is offered from it (several runs). */
export const ENOUGH_S = 600;

/** How far `p` is from the line `c` (m), and how far along it (m). */
function beside(c: LngLat[], p: LngLat): { d: number; along: number } {
  const ky = 111_195, kx = Math.cos(p[1] * Math.PI / 180) * ky;
  let d = Infinity, along = 0, run = 0;
  for (let i = 1; i < c.length; i++) {
    const ax = (c[i - 1][0] - p[0]) * kx, ay = (c[i - 1][1] - p[1]) * ky;
    const dx = (c[i][0] - p[0]) * kx - ax, dy = (c[i][1] - p[1]) * ky - ay, len = Math.hypot(dx, dy);
    const t = len ? Math.max(0, Math.min(1, -(ax * dx + ay * dy) / (len * len))) : 0;
    const e = Math.hypot(ax + t * dx, ay + t * dy);
    if (e < d) { d = e; along = run + t * len; }
    run += len;
  }
  return { d, along };
}

/** The rated one-way run `p` the skier is on (-1: none, or a lift riding down is nearer), and how far along it. */
function onRun(area: SkiArea, ll: LngLat): { p: number; along: number } {
  let p = -1, d = SNAP_M, along = 0;
  area.pistes.forEach((x, i) => {
    // (unrated runs would blur the colours; on a two-way run, going up it is not told from skiing it)
    if (!x.d || x.w) return;
    const b = beside(x.c, ll);
    if (b.d < d) { p = i; d = b.d; along = b.along; }
  });
  // riding down a gondola beside or over the run (lifts that only go up are told apart by the direction)
  if (p >= 0 && area.lifts.some((l) => RIDE_DOWN.has(l.k) && beside(l.c, ll).d < d)) p = -1;
  return { p, along };
}

/** Takes a fix: the stretch skied since the last one, if it counts. */
export function trackFix(st: Tracker, area: SkiArea, fix: Fix): Stretch | null {
  if (fix.simulated || !(fix.acc <= MAX_ACC)) return null;
  let prev = st.last?.area === area ? st.last : null;
  const dt = prev ? (fix.t - prev.t) / 1000 : Infinity;
  if (dt <= 0) return null; // the same fix again
  const moved = prev ? distM(prev.ll, fix.ll) : 0;
  // a jump: this fix is left out (one after a gap is taken as it is), unless the one left out just before agrees with
  // it and the jump is more than noise (SNAP_M beyond MAX_KMH: at 5 fixes a second, fast skiing's noise jumps too):
  // then the fix taken before them was the wrong one, and this one is taken instead; neither its stretch nor the next
  // is counted (which side was wrong is not known yet)
  let anew = false;
  if (dt <= MAX_GAP_S && moved / dt * 3.6 > MAX_KMH) {
    const j = st.jump, jdt = j ? (fix.t - j.t) / 1000 : 0;
    st.jump = { t: fix.t, ll: fix.ll };
    if (!j || moved - MAX_KMH / 3.6 * dt < SNAP_M || !(jdt > 0 && jdt <= MAX_GAP_S && distM(j.ll, fix.ll) / jdt * 3.6 <= MAX_KMH)) return null;
    prev = null;
    anew = true;
  }
  st.jump = undefined;
  const at = onRun(area, fix.ll), last: Taken = st.last = { t: fix.t, ll: fix.ll, area, ...at, p: anew ? -1 : at.p };
  const win = st.win ||= [];
  const counts = (): Stretch | null | undefined => {
    if (!prev || dt > MAX_GAP_S || at.p < 0) return null;
    // measured from the fix held, if any (jumps and gaps are told from the last fix)
    const from = prev.from ?? prev, s = (fix.t - from.t) / 1000;
    if (at.p !== from.p) return null;
    // runs are drawn downhill: going back up one is a lift or a walk
    const m = at.along - from.along, kmh = m / s * 3.6;
    if (kmh < MIN_KMH && m > -SNAP_M && s < HOLD_S) { last.from = from; return undefined; }
    if (kmh < MIN_KMH || kmh > MAX_KMH) return null;
    // further along the run than across the ground: snapped onto the run's other leg (a hairpin, a run crossing itself)
    if (m > distM(from.ll, fix.ll) * 1.3 + 5) return null;
    return { d: area.pistes[at.p].d!, s, m, top: 0 };
  };
  const x = counts();
  if (x === undefined) return null; // held: the next stretch is measured from `last.from`
  if (!x) { win.length = 0; win.push({ t: fix.t, along: at.along }); return null; }
  // the top speed: the phone's own (Doppler, steadier than positions) when it fits the stretch, else along the run
  // over TOP_WINDOW_S or more
  const kmh = x.m / x.s * 3.6, phone = fix.speed != null ? fix.speed * 3.6 : NaN;
  win.push({ t: fix.t, along: at.along });
  let from = -1;
  for (let i = 0; i < win.length - 1 && fix.t - win[i].t >= TOP_WINDOW_S * 1000; i++) from = i;
  if (from > 0) win.splice(0, from);
  const w = from >= 0 ? win[0] : null, overWin = w ? (at.along - w.along) / (fix.t - w.t) * 3600 : 0;
  x.top = Number.isFinite(phone) && phone > 0 && phone <= Math.min(MAX_KMH, Math.max(1.5 * kmh, kmh + 15)) ? phone : overWin;
  return x;
}

/** Adds a stretch to the day's sums, and forgets the oldest days beyond MAX_DAYS. */
export function addStretch(h: History, day: string, x: Stretch): void {
  const t = ((h[day] ||= {})[x.d] ||= { s: 0, m: 0, top: 0 });
  t.s += x.s;
  t.m += x.m;
  t.top = Math.max(t.top, x.top);
  for (const k of Object.keys(h).sort().slice(0, -MAX_DAYS)) delete h[k];
}

/** History as kept (localStorage, any version, maybe edited): only well-formed days and sums, the last MAX_DAYS. */
export function sanitize(raw: unknown): History {
  const h: History = {};
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) return h;
  const ok = (v: unknown, min: number) => typeof v === 'number' && Number.isFinite(v) && v >= min;
  for (const [day, kinds] of Object.entries(raw)) {
    if (!/^\d{4}-\d{2}-\d{2}$/.test(day) || !kinds || typeof kinds !== 'object') continue;
    for (const d of DIFFICULTIES) {
      const t = (kinds as Record<string, Partial<Tally> | null>)[d];
      if (t && ok(t.s, 0) && t.s! > 0 && ok(t.m, 0) && ok(t.top, 0)) (h[day] ||= {})[d] = { s: t.s!, m: t.m!, top: t.top! };
    }
  }
  for (const k of Object.keys(h).sort().slice(0, -MAX_DAYS)) delete h[k];
  return h;
}

/** The sums of the given days (all by default), by difficulty. */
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

/** The router's speed on an easy run (route.ts Prefs.kmh, 5–80) that gives the time measured on all runs, or null
 *  before ENOUGH_S of skiing. Measured on the move: the router's speed counts stops, so this is a little quick. */
export function measuredKmh(h: History): number | null {
  let s = 0, easyM = 0;
  for (const [d, t] of Object.entries(tally(h)) as [Difficulty, Tally][]) { s += t.s; easyM += t.m / PACE[d]; }
  return s >= ENOUGH_S ? Math.min(80, Math.max(5, Math.round(easyM / s * 3.6))) : null;
}
