// How fast the rider rides each kind of trail, down, on the flat and up, measured from their GPS fixes (docs/mtb.md),
// when they have switched it on. Two fixes one after the other on the same trail are one stretch ridden: its time,
// the metres it moved along the trail (as the router counts them), the height it gained or lost (the trail's smoothed
// heights, never the phone's altitude) and the top speed. Lifts, coarse fixes, jumps, gaps, standing still, pushing
// and going against a one-way trail are left out. Kept as a sum per day and kind of stretch, no track. No DOM, so
// tools/test_mtb.mts imports it.
import { DEFAULT_PREFS, difficultyOf, distM, profile, RIDE_MAX, segmentSeconds, type Difficulty, type LngLat, type MtbArea, type Prefs } from './route.ts';
import type { Fix } from '../../gps-filter.ts';

export type Kind = 'down' | 'flat' | 'up';
/** One kind of stretch on one day: seconds, metres along the trail, metres up (+) or down, top speed (km/h; 0: none
 *  measured). */
export interface Tally { s: number; m: number; dz: number; top: number }
/** By Swiss date ("2026-12-12"), then by kind and difficulty ("down2", "up0"). */
export type History = Record<string, Record<string, Tally>>;
/** A stretch ridden between two fixes. */
export interface Stretch extends Tally { k: Kind; d: Difficulty }
/** A fix taken: when, where, on which trail (-1: none), how far along it and at what height of it; `from`, the earlier
 *  fix the next stretch is measured from, when not this one (HOLD_S). */
export interface Taken { t: number; ll: LngLat; area: MtbArea; p: number; along: number; z: number; from?: Taken }
/** The last fix taken, for the next one; `win`, the last seconds ridden on its trail without a break (for the top
 *  speed); `jump`, the last fix left out as a jump from `last`. */
export interface Tracker {
  last: Taken | null;
  win?: { t: number; along: number }[];
  jump?: { t: number; ll: LngLat };
}

/** Fixes coarser than this (m) are left out: a stretch of 1 s is ~5 m, so their error would be the speed. */
export const MAX_ACC = 25;
/** How far from a trail's line the rider can be on it: trails are narrow, and the nearest wins. */
export const SNAP_M = 25;
/** Faster than this is a jump of the GPS, not riding. */
export const MAX_KMH = 80;
/** Slower than this is standing or waiting for friends: left out. */
export const MIN_KMH = 3;
/** A slower stretch shorter than this (s) is not yet a stop: the next one is measured from the same fix, so the fixes'
 *  error along the trail is not left out when it is backwards and counted when it is forwards. */
export const HOLD_S = 5;
/** A longer gap between fixes (a tunnel, the phone asleep) is not measured. */
export const MAX_GAP_S = 20;
/** The top speed from positions alone is taken over at least this long: over 1 s their error is most of it. */
export const TOP_WINDOW_S = 5;
/** Climbing faster than this (m/h) is a lift over a zigzagging trail, not pedalling. */
export const MAX_CLIMB_MH = 1800;
/** Steeper than this either way is descending or climbing, else flat. */
export const FLAT_G = .03;
/** Days kept: a few seasons for most. */
export const MAX_DAYS = 100;
/** Measured time descending and on the flat, or climbing, before the router's speed is offered from it. */
export const ENOUGH_S = 600;

/** How far `p` is from the line `c` (m), how far along it (m), and the edge (i - 1 to i) and the share of it there. */
function beside(c: readonly (readonly number[])[], p: LngLat): { d: number; along: number; i: number; t: number } {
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

/** The trail `p` the rider is on (-1: none, or a lift is nearer: bikes ride lifts up), how far along it, its height. */
function onTrail(area: MtbArea, ll: LngLat): { p: number; along: number; z: number } {
  let p = -1, best = { d: SNAP_M, along: 0, i: 1, t: 0 };
  area.trails.forEach((x, i) => {
    const b = beside(x.c, ll);
    if (b.d < best.d) { p = i; best = b; }
  });
  if (p < 0 || area.lifts.some((l) => beside(l.c, ll).d < best.d)) return { p: -1, along: 0, z: 0 };
  const z = profile(area.trails[p]);
  return { p, along: best.along, z: z[best.i - 1] + (z[best.i] - z[best.i - 1]) * best.t };
}

/** Takes a fix: the stretch ridden since the last one, if it counts. */
export function trackFix(st: Tracker, area: MtbArea, fix: Fix): Stretch | null {
  if (fix.simulated || !(fix.acc <= MAX_ACC)) return null;
  let prev = st.last?.area === area ? st.last : null;
  const dt = prev ? (fix.t - prev.t) / 1000 : Infinity;
  if (dt <= 0) return null; // the same fix again
  const moved = prev ? distM(prev.ll, fix.ll) : 0;
  // a jump: this fix is left out (one after a gap is taken as it is), unless the one left out just before agrees with
  // it and the jump is more than noise (SNAP_M beyond MAX_KMH): then the fix taken before them was the wrong one, and
  // this one is taken instead; neither its stretch nor the next is counted (which side was wrong is not known yet)
  let anew = false;
  if (dt <= MAX_GAP_S && moved / dt * 3.6 > MAX_KMH) {
    const j = st.jump, jdt = j ? (fix.t - j.t) / 1000 : 0;
    st.jump = { t: fix.t, ll: fix.ll };
    if (!j || moved - MAX_KMH / 3.6 * dt < SNAP_M || !(jdt > 0 && jdt <= MAX_GAP_S && distM(j.ll, fix.ll) / jdt * 3.6 <= MAX_KMH)) return null;
    prev = null;
    anew = true;
  }
  st.jump = undefined;
  const at = onTrail(area, fix.ll), last: Taken = st.last = { t: fix.t, ll: fix.ll, area, ...at, p: anew ? -1 : at.p };
  const win = st.win ||= [];
  const counts = (): Stretch | null | undefined => {
    if (!prev || dt > MAX_GAP_S || at.p < 0) return null;
    // measured from the fix held, if any (jumps and gaps are told from the last fix)
    const from = prev.from ?? prev, s = (fix.t - from.t) / 1000;
    if (at.p !== from.p) return null;
    const t = area.trails[at.p], fwd = at.along - from.along, m = Math.abs(fwd), kmh = m / s * 3.6;
    // (on a one-way trail, a little backwards is the fixes' error)
    if (kmh < MIN_KMH && s < HOLD_S && fwd > -SNAP_M) { last.from = from; return undefined; }
    // against the way of a one-way trail: not riding it
    if (kmh < MIN_KMH || kmh > MAX_KMH || (t.o && fwd < 0)) return null;
    // further along the trail than across the ground: snapped onto the trail's other leg (a hairpin)
    if (m > distM(from.ll, fix.ll) * 1.3 + 5) return null;
    const dz = at.z - from.z, g = dz / m, d = difficultyOf(t), k: Kind = g < -FLAT_G ? 'down' : g > FLAT_G ? 'up' : 'flat';
    // up: a lift over a zigzag, or pushing
    if (k === 'up' && (dz / s * 3600 > MAX_CLIMB_MH || g > RIDE_MAX[d])) return null;
    return { k, d, s, m, dz, top: 0 };
  };
  const x = counts();
  if (x === undefined) return null; // held: the next stretch is measured from `last.from`
  if (!x) { win.length = 0; win.push({ t: fix.t, along: at.along }); return null; }
  // the top speed: the phone's own (Doppler, steadier than positions) when it fits the stretch, else along the trail
  // over TOP_WINDOW_S or more
  const kmh = x.m / x.s * 3.6, phone = fix.speed != null ? fix.speed * 3.6 : NaN;
  win.push({ t: fix.t, along: at.along });
  let from = -1;
  for (let i = 0; i < win.length - 1 && fix.t - win[i].t >= TOP_WINDOW_S * 1000; i++) from = i;
  if (from > 0) win.splice(0, from);
  const w = from >= 0 ? win[0] : null, overWin = w ? Math.abs(at.along - w.along) / (fix.t - w.t) * 3600 : 0;
  x.top = Number.isFinite(phone) && phone > 0 && phone <= Math.min(MAX_KMH, Math.max(1.5 * kmh, kmh + 15)) ? phone : overWin;
  return x;
}

/** Adds a stretch to the day's sums, and forgets the oldest days beyond MAX_DAYS. */
export function addStretch(h: History, day: string, x: Stretch): void {
  const t = ((h[day] ||= {})[x.k + x.d] ||= { s: 0, m: 0, dz: 0, top: 0 });
  t.s += x.s;
  t.m += x.m;
  t.dz += x.dz;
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
    for (const [k, t] of Object.entries(kinds as Record<string, Partial<Tally> | null>)) {
      // (no climbs are kept on S4 and S5: always pushed)
      if (!/^((down|flat)[0-5]|up[0-3])$/.test(k)) continue;
      if (t && ok(t.s, 0) && t.s! > 0 && ok(t.m, 0) && ok(t.dz, -Infinity) && ok(t.top, 0)) (h[day] ||= {})[k] = { s: t.s!, m: t.m!, dz: t.dz!, top: t.top! };
    }
  }
  for (const k of Object.keys(h).sort().slice(0, -MAX_DAYS)) delete h[k];
  return h;
}

/** The sums of the given days (all by default), by kind and difficulty. */
export function tally(h: History, days = Object.keys(h)): Record<string, Tally> {
  const out: Record<string, Tally> = {};
  for (const day of days) {
    for (const [k, t] of Object.entries(h[day] || {})) {
      const o = (out[k] ||= { s: 0, m: 0, dz: 0, top: 0 });
      o.s += t.s; o.m += t.m; o.dz += t.dz; o.top = Math.max(o.top, t.top);
    }
  }
  return out;
}

/** Each tally of a kind ("down", "flat", "up") with its difficulty, as one segment of the speed model. */
const segments = (h: History, kinds: Kind[]) => Object.entries(tally(h)).flatMap(([k, t]) => {
  const kind = k.slice(0, -1) as Kind, d = +k.slice(-1) as Difficulty;
  return kinds.includes(kind) ? [{ ...t, d, dz: kind === 'flat' ? Math.min(t.dz, 0) : t.dz }] : [];
});

/** The router's kmh (route.ts Prefs.kmh, 6–40) that gives the time measured descending and on the flat, or null before
 *  ENOUGH_S of it: the model's time there is in proportion to 1 / kmh. Measured on the move, so a little quick. */
export function measuredKmh(h: History): number | null {
  let s = 0, model = 0;
  for (const t of segments(h, ['down', 'flat'])) { s += t.s; model += segmentSeconds(t.m, t.dz, t.d, DEFAULT_PREFS); }
  return s >= ENOUGH_S ? Math.min(40, Math.max(6, Math.round(DEFAULT_PREFS.kmh * model / s))) : null;
}

/** The router's climbing rate (m/h, 100–2000, to 10) that, with `kmh`, gives the time measured climbing, or null before
 *  ENOUGH_S of it. */
export function measuredClimb(h: History, kmh: number): number | null {
  const up = segments(h, ['up']), s = up.reduce((a, t) => a + t.s, 0);
  if (s < ENOUGH_S) return null;
  const time = (climb: number) => up.reduce((a, t) => a + segmentSeconds(t.m, t.dz, t.d, { kmh, climb, max: 5 } satisfies Prefs), 0);
  let lo = 100, hi = 2000;
  for (let i = 0; i < 20; i++) { const mid = (lo + hi) / 2; if (time(mid) > s) lo = mid; else hi = mid; }
  return Math.round((lo + hi) / 20) * 10;
}
