// How fast the rider rides each kind of trail, down, on the flat and up, measured from their GPS fixes (docs/mtb.md),
// when they have switched it on. Two fixes one after the other on the same trail are one stretch ridden: its time,
// the metres it moved along the trail (as the router counts them), the height it gained or lost (the trail's smoothed
// heights, never the phone's altitude) and the top speed. Lifts, coarse fixes, jumps, gaps, standing still, pushing
// and going against a one-way trail are left out. Kept as a sum per day and kind of stretch, no track. No DOM, so
// tools/test_mtb.mts imports it.
import { beside, DEFAULT_PREFS, difficultyOf, distM, profile, RIDE_MAX, segmentSeconds, type Difficulty, type LngLat, type MtbArea } from './route.ts';
import type { Fix } from '../../gps-filter.ts';

export type Kind = 'down' | 'flat' | 'up';
/** One kind of stretch on one day: seconds, metres along the trail, metres up (+) or down, top speed (km/h; 0: none
 *  measured). */
export interface Tally { s: number; m: number; dz: number; top: number }
/** By Swiss date ("2026-12-12"), then by kind, difficulty and grade in steps of 2 %, signed ("down2:-8", "flat0:-0",
 *  "flat0:+2", "up0:+6"): the speed model is not linear in the grade, so a sum over several grades is not one grade's.
 *  Kept as `ext:mtb:history2`: a tab still running the first version rewrites `ext:mtb:history` (migrateHistory). */
export type History = Record<string, Record<string, Tally>>;
/** A stretch ridden between two fixes. */
export interface Stretch extends Tally { k: Kind; d: Difficulty }
/** A fix taken: when, where, how accurate, on which trail (-1: none), how far along it and at what height of it, the
 *  metres from fix to fix so far; `from`, the earlier fix the next stretch is measured from, when not this one (held). */
export interface Taken { t: number; ll: LngLat; acc: number; area: MtbArea; p: number; along: number; z: number; walked: number; from?: Taken }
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
/** A stretch no longer than the two fixes' error is held up to this long (s): at 5 km/h and 20 m, 29 s; standing,
 *  the fixes wander a few metres a second but get no further. */
export const HOLD_ERROR_S = 60;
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
  const walked = (st.last?.walked ?? 0) + moved;
  const at = onTrail(area, fix.ll), last: Taken = st.last = { t: fix.t, ll: fix.ll, acc: fix.acc, area, ...at, walked, p: anew ? -1 : at.p };
  const win = st.win ||= [];
  const counts = (): Stretch | null | undefined => {
    // (the phone's speed 0: standing, whatever the positions say)
    if (!prev || dt > MAX_GAP_S || at.p < 0 || fix.speed === 0) return null;
    // measured from the fix held, if any (jumps and gaps are told from the last fix)
    const from = prev.from ?? prev, s = (fix.t - from.t) / 1000;
    if (at.p !== from.p) return null;
    const t = area.trails[at.p], fwd = at.along - from.along, m = Math.abs(fwd), kmh = m / s * 3.6;
    // no further than the two fixes' error: held up to HOLD_ERROR_S; slower than MIN_KMH: up to HOLD_S. (On a one-way
    // trail, a little backwards is the fixes' error; on a two-way one, either way is riding.)
    const inError = m <= from.acc + fix.acc;
    if ((inError || kmh < MIN_KMH) && s < (inError ? HOLD_ERROR_S : HOLD_S) && (!t.o || fwd > -SNAP_M)) { last.from = from; return undefined; }
    // against the way of a one-way trail: not riding it
    if (inError || kmh < MIN_KMH || kmh > MAX_KMH || (t.o && fwd < 0)) return null;
    // further along the trail than the fixes went: snapped onto the trail's other leg (a hairpin). (Fix to fix, not
    // straight: a stretch held for long goes round the hairpins it rides.)
    if (m > (walked - from.walked) * 1.3 + 5) return null;
    const dz = at.z - from.z, g = dz / m, d = difficultyOf(t), k: Kind = g < -FLAT_G ? 'down' : g > FLAT_G ? 'up' : 'flat';
    // rising: pushing (S4 and S5 always), or a lift over a zigzag
    if (g > 0 && (g > RIDE_MAX[d] || dz / s * 3600 > MAX_CLIMB_MH)) return null;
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
  add((h[day] ||= {}), x.k + x.d + ':' + bin(x.dz / x.m), x);
  for (const k of Object.keys(h).sort().slice(0, -MAX_DAYS)) delete h[k];
}

/** The grade's step of 2 %, in %, signed: rising ones apart from level and falling ones ("+0" is under 1 %). */
const bin = (g: number) => (g > 0 ? '+' : '-') + Math.round(Math.abs(g) * 50) * 2;
// (kept to 0.1, height to 0.01: a stretch's dz on the level is a few centimetres, and would be lost)
const r = (v: number, k = 10) => Math.round(v * k) / k;
const add = (sums: Record<string, Tally>, k: string, x: Tally) => {
  const t = (sums[k] ||= { s: 0, m: 0, dz: 0, top: 0 });
  t.s = r(t.s + x.s); t.m = r(t.m + x.m); t.dz = r(t.dz + x.dz, 100); t.top = r(Math.max(t.top, x.top));
};

/** Well-formed days and sums of `raw`, keyed by `key` (null: left out), the last MAX_DAYS. */
function read(raw: unknown, key: (k: string, t: Tally) => string | null): History {
  const h: History = {};
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) return h;
  const ok = (v: unknown, min: number) => typeof v === 'number' && Number.isFinite(v) && v >= min;
  for (const [day, kinds] of Object.entries(raw)) {
    // (a real day: not 2026-99-99)
    if (!/^\d{4}-\d{2}-\d{2}$/.test(day) || Number.isNaN(Date.parse(day)) || new Date(day).toISOString().slice(0, 10) !== day) continue;
    if (!kinds || typeof kinds !== 'object') continue;
    for (const [k, t] of Object.entries(kinds as Record<string, Partial<Tally> | null>)) {
      if (!t || !(ok(t.s, 0) && t.s! > 0 && ok(t.m, 0) && t.m! > 0 && ok(t.dz, -Infinity) && ok(t.top, 0))) continue;
      const x = { s: t.s!, m: t.m!, dz: t.dz!, top: t.top! }, to = key(k, x);
      if (to) add((h[day] ||= {}), to, x);
    }
  }
  for (const k of Object.keys(h).sort().slice(0, -MAX_DAYS)) delete h[k];
  return h;
}

/** History as kept (`ext:mtb:history2`, maybe edited): only well-formed days and sums. (No climbs on S4 and S5: always
 *  pushed.) */
export const sanitize = (raw: unknown): History => read(raw, (k) => (/^((down|flat)[0-5]|up[0-3]):[+-]\d+$/.test(k) ? k : null));

/** History of the first versions (`ext:mtb:history`: "down2", or "down2:-10" with level rises and falls in one "0"), as
 *  kept now: each sum at its mean grade. Read once, when there is no `ext:mtb:history2`; the old key is left as it is. */
export const migrateHistory = (raw: unknown): History =>
  read(raw, (k, t) => (/^((down|flat)[0-5]|up[0-3])(:-?\d+)?$/.test(k) ? k.split(':')[0] + ':' + bin(t.dz / t.m) : null));

/** The add-on's storage (ExtensionContext.storage). */
type Store = { get(key: string): string | null; set(key: string, value: string): boolean; remove(key: string): void };
/** A tab's side of the history: `history2` as it last read or wrote it, the stretches counted and not written yet
 *  (written at most every 30 s, not at every fix), and `deleted` as it was when the first of them was counted. */
export interface Kept { seen2: string | null; unsaved: [string, Stretch][]; deleted?: string | null }

/** The history (`history2`); none yet, the first version's (`history`) as kept now, written as history2 at the next
 *  save. */
export function readHistory(s: Store, k: Kept): History {
  try {
    const kept = (k.seen2 = s.get('history2'));
    return kept != null ? sanitize(JSON.parse(kept)) : migrateHistory(JSON.parse(s.get('history') || '{}'));
  } catch { return {}; }
}

/** Holds a stretch counted till the next save. */
export function hold(s: Store, k: Kept, day: string, x: Stretch): void {
  if (!k.unsaved.length) k.deleted = s.get('deleted');
  k.unsaved.push([day, x]);
}

/** Writes the stretches not written yet onto the history as stored (deleted in another tab: not written back from
 *  this one's copy), and reads it back. Not written (storage full or blocked): kept, and tried again at the next save. */
export function writeHistory(s: Store, k: Kept): History {
  // (deleted in another tab since the first was counted: they go too, though its storage event is not here yet)
  if (k.unsaved.length && s.get('deleted') !== k.deleted) k.unsaved = [];
  const h = readHistory(s, k);
  for (const [day, x] of k.unsaved) addStretch(h, day, x);
  const json = k.unsaved.length ? JSON.stringify(h) : '';
  if (json && s.set('history2', json)) { k.unsaved = []; k.seen2 = json; }
  return h;
}

/** Deletes the history, and marks when (`deleted`: other tabs drop what they counted before, at their next save). */
export function deleteHistory(s: Store): void {
  s.remove('history2');
  s.remove('history'); // (else read again as the first version's)
  s.set('deleted', String(Date.now()));
}

/** The sums of the given days (all by default), by kind and difficulty ("down2"); with `grades`, by grade too. */
export function tally(h: History, days = Object.keys(h), grades = false): Record<string, Tally> {
  const out: Record<string, Tally> = {};
  for (const day of days) for (const [k, t] of Object.entries(h[day] || {})) add(out, grades ? k : k.split(':')[0], t);
  return out;
}

/** Each grade's sum of the given kinds as one segment of the speed model. */
const segments = (h: History, kinds: Kind[]) => Object.entries(tally(h, undefined, true)).flatMap(([k, t]) => {
  const kd = k.split(':')[0];
  return kinds.includes(kd.slice(0, -1) as Kind) ? [{ ...t, d: +kd.slice(-1) as Difficulty }] : [];
});

/** The value in lo..hi (to `step`) where `time`, falling with it, gives `s` seconds (the model is not in proportion:
 *  the walking floor, the top speed). */
function solve(time: (x: number) => number, s: number, lo: number, hi: number, step: number): number {
  for (let i = 0; i < 30; i++) { const mid = (lo + hi) / 2; if (time(mid) > s) lo = mid; else hi = mid; }
  return Math.round((lo + hi) / 2 / step) * step;
}

/** The router's kmh (route.ts Prefs.kmh, 6–40) that gives the time measured descending and on the level, or null before
 *  ENOUGH_S of it. Measured on the move, so a little quick. The level's rises take the climbing rate too: the one
 *  measured with the speed found, found again with it (else the presets' ratio, 37.5 m/h for 1 km/h, at each speed
 *  tried). */
export function measuredKmh(h: History): number | null {
  const segs = segments(h, ['down', 'flat']), s = segs.reduce((a, t) => a + t.s, 0);
  if (s < ENOUGH_S) return null;
  const time = (kmh: number, climb: number) => segs.reduce((a, t) => a + segmentSeconds(t.m, t.dz, t.d, { kmh, climb, max: 5 }), 0);
  let kmh = DEFAULT_PREFS.kmh;
  if (measuredClimb(h, kmh) === null) return solve((v) => time(v, v * 37.5), s, 6, 40, 1);
  for (let i = 0; i < 3; i++) {
    const climb = measuredClimb(h, kmh)!;
    kmh = solve((v) => time(v, climb), s, 6, 40, 1);
  }
  return kmh;
}

/** The router's climbing rate (m/h, 100–2000, to 10) that, with `kmh`, gives the time measured climbing, or null before
 *  ENOUGH_S of it. */
export function measuredClimb(h: History, kmh: number): number | null {
  const segs = segments(h, ['up']), s = segs.reduce((a, t) => a + t.s, 0);
  if (s < ENOUGH_S) return null;
  return solve((climb) => segs.reduce((a, t) => a + segmentSeconds(t.m, t.dz, t.d, { kmh, climb, max: 5 }), 0), s, 100, 2000, 10);
}
