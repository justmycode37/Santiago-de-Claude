import { rulesNow } from '../rules.ts';
import { Bikes, WalkKind, ll, type StopCall } from '../kante-api.ts';
import { categoryMode } from '../line-colors.ts';
import { fromSwiss, swissParts } from '../swiss-time.ts';
import { sameEnds } from '../geo.ts';
import type { Fix } from '../gps-filter.ts';
export { swissParts };
export type LngLat = [number, number];
export type Box = [number, number, number, number];
export type PlanEnd = { title: string; ll: LngLat; area?: string };
export type SkiDifficulty = 'novice' | 'easy' | 'intermediate' | 'advanced' | 'expert' | 'freeride';
export interface SkiLift {
  n?: string;
  k: string;
  c: LngLat[];
  s?: number;
  j?: 1;
}
export interface SkiPiste {
  n?: string;
  r?: string;
  d?: SkiDifficulty;
  c: LngLat[];
  w?: 1;
}
export interface SkiPlace {
  n: string;
  k: string;
  c: LngLat;
}
export interface SkiArea {
  n: string;
  b: Box;
  lifts: SkiLift[];
  pistes: SkiPiste[];
  places: SkiPlace[];
}
export interface Tally {
  s: number;
  m: number;
  top: number;
}
export type History = Record<string, Partial<Record<SkiDifficulty, Tally>>>;
export interface Stretch extends Tally {
  d: SkiDifficulty;
}
export interface Taken {
  t: number;
  ll: LngLat;
  area: SkiArea;
  p: number;
  along: number;
  from?: Taken;
}
export interface Tracker {
  last: Taken | null;
  win?: { t: number; along: number }[];
  jump?: { t: number; ll: LngLat };
}
export const SKI_DIFFICULTIES: SkiDifficulty[] = ['novice', 'easy', 'intermediate', 'advanced', 'expert', 'freeride'];
export const RIDE_DOWN = new Set(['gondola', 'cable_car', 'mixed_lift', 'funicular']);
export const COMMON_LIFT_NAMES: Record<string, string> = {
  chair_lift: 'Chair lift',
  gondola: 'Gondola',
  cable_car: 'Cable car',
  mixed_lift: 'Gondola',
  funicular: 'Funicular',
};
export const JOIN_M = 40,
  REACH_M = 300,
  SNAP_M = 40,
  MAX_KMH = 120;
export const MAX_ACC = 25,
  MIN_KMH = 3,
  HOLD_S = 5,
  MAX_GAP_S = 20,
  TOP_WINDOW_S = 5,
  MAX_DAYS = 100;
export const cosLat = (lat: number) => Math.cos((lat * Math.PI) / 180);
export const distM = (a: readonly number[], b: readonly number[]) =>
  Math.hypot((a[0] - b[0]) * cosLat((a[1] + b[1]) / 2), a[1] - b[1]) * 111_195;
export const lengthM = (c: LngLat[]) => c.reduce((s, p, i) => (i ? s + distM(c[i - 1], p) : 0), 0);
export const inBox = (p: LngLat, b: Box, m = 0) =>
  p[0] >= b[0] - m / cosLat(p[1]) && p[0] <= b[2] + m / cosLat(p[1]) && p[1] >= b[1] - m && p[1] <= b[3] + m;
export function beside(c: readonly (readonly number[])[], p: LngLat) {
  const ky = 111_195,
    kx = cosLat(p[1]) * ky;
  let best = { d: Infinity, along: 0, i: 1, t: 0 },
    run = 0;
  for (let i = 1; i < c.length; i++) {
    const ax = (c[i - 1][0] - p[0]) * kx,
      ay = (c[i - 1][1] - p[1]) * ky;
    const dx = (c[i][0] - p[0]) * kx - ax,
      dy = (c[i][1] - p[1]) * ky - ay,
      len = Math.hypot(dx, dy);
    const t = len ? Math.max(0, Math.min(1, -(ax * dx + ay * dy) / (len * len))) : 0,
      d = Math.hypot(ax + t * dx, ay + t * dy);
    if (d < best.d) best = { d, along: run + t * len, i, t };
    run += len;
  }
  return best;
}
export function nearestWay<W extends { c: readonly (readonly number[])[] }>(
  ways: readonly W[],
  p: LngLat,
  maxD: number,
  skip?: (w: W) => boolean,
) {
  let best = { p: -1, d: maxD, along: 0, i: 1, t: 0 };
  ways.forEach((w, idx) => {
    const b = skip?.(w) ? null : beside(w.c, p);
    if (b && b.d < best.d) best = { p: idx, ...b };
  });
  return best;
}
export function sortAreas<A extends { id: string; b: Box }>(
  list: A[],
  p: LngLat,
  m: number,
  distOf: (a: A) => number,
): A[] {
  const near = new Map<A, number>(),
    size = (a: A) => (a.b[2] - a.b[0]) * (a.b[3] - a.b[1]);
  for (const a of list) if (inBox(p, a.b, m)) near.set(a, distOf(a));
  return [...near.keys()].sort(
    (x, y) => near.get(x)! - near.get(y)! || +inBox(p, y.b) - +inBox(p, x.b) || size(x) - size(y),
  );
}
type CablePart =
  { type: 'walk'; kind?: number } | { type: 'ride'; line: { category: string }; to?: StopCall; stops?: StopCall[] };
type CablePlans = { best: { parts: readonly CablePart[] }; list: readonly { parts: readonly CablePart[] }[] };
function firstCable(o: CablePlans): { parts: readonly CablePart[]; end: number } | null {
  for (const j of [o.best, ...o.list]) {
    let end = -1;
    for (const [i, p] of j.parts.entries()) {
      if (p.type !== 'ride') continue;
      if (categoryMode(p.line.category) !== 'cable') break;
      end = i;
    }
    if (end >= 0) return { parts: j.parts, end };
  }
  return null;
}
export const valleyStop = (o: CablePlans): StopCall | null =>
  ((c) => (c ? ((c.parts[c.end] as { to?: StopCall }).to ?? null) : null))(firstCable(o));
export const viaOnLifts = (o: CablePlans, via: { kanteId?: string } | null): boolean => {
  const c = via && firstCable(o);
  return (
    !!c &&
    c.parts
      .slice(0, c.end + 1)
      .some((p, i) =>
        p.type === 'walk'
          ? p.kind === WalkKind.TO_VIA
          : !!via.kanteId &&
            (p.stops || []).slice(0, i === c.end ? -1 : undefined).some((s) => s.quay?.stationId === via.kanteId),
      )
  );
};
export const viaToTop = <V extends { lngLat: LngLat; kanteId?: string; stayS: number }>(
  via: V | null,
  top: LngLat,
): { via: V | null; stayS: number } =>
  via && sameEnds(via, { lngLat: top }) ? { via: null, stayS: via.stayS } : { via, stayS: 0 };
export const viaPastStop = (via: { lngLat: LngLat; kanteId?: string } | null, dropped: boolean, stop: LngLat) =>
  dropped && !!via && !sameEnds(via, { lngLat: stop });
export const upMin = (t: number) => Math.ceil(t / 60_000) * 60_000;
export const lastStop = (c: { parts: readonly ({ type: 'ride'; to: StopCall } | { type: string })[] }) =>
  c.parts.flatMap((p) => (p.type === 'ride' && 'to' in p ? [p.to] : [])).at(-1) ?? null;
export const quayKey = (q: { pos?: Parameters<typeof ll>[0] }) => ll(q.pos).join();
export const skiSeason = (ms: number) => [12, 1, 2, 3, 4].includes(swissParts(ms).month);
/** Whether ski lifts usually run at this time (08:30 to 16:30, Swiss time): their runs are open then too. */
export const liftHours = (ms: number) => ((p) => ((m) => m >= 510 && m <= 990)(p.hour * 60 + p.minute))(swissParts(ms));
export const askedAt = (q: { date: string; time: string }, now: number) =>
  ((p) =>
    ((asked) => Math.max(now, Number.isFinite(asked) ? asked : now))(
      q.date || q.time ? fromSwiss(q.date || p.date, q.time || p.time) : now,
    ))(swissParts(now));
export const downAt = (q: { date: string; time: string }, now: number, s: number) => upMin(askedAt(q, now) + s * 1000);
export const loadedThere = <A>(named: A[], has: (a: A) => boolean, at: A[], tapped?: A) => ({
  near: [tapped, ...at.filter((a) => a !== tapped)].filter((a): a is A => !!a && has(a)),
  lost: named.filter((a) => !has(a)),
});
export const triedIn = <A extends { b: Box }>(near: A[], start: PlanEnd | null, you: LngLat | null, m: number): A[] =>
  ((begin) =>
    ((holds) => (start ? near.filter(holds) : [...near.filter(holds), ...near.filter((a) => !holds(a))]))(
      (a: A) => !!begin && inBox(begin, a.b, m),
    ))(start?.ll ?? you);
export const startOn = (
  list: { b: Box }[],
  start: LngLat | null,
  tripStart: LngLat | null,
  you: LngLat | null,
  m: number,
) =>
  ((held) =>
    ((outside) => ({ outside, on: !outside && held(start ?? you) }))(
      !!(start ?? tripStart ?? you) && !held(start ?? tripStart ?? you),
    ))((p: LngLat | null) => !!p && list.some((a) => inBox(p, a.b, m)));
export function pickArea<A extends { b: Box }, R>(
  near: A[],
  lost: A[],
  start: PlanEnd | null,
  you: LngLat | null,
  m: number,
  route: (a: A, from: LngLat) => R[],
): { area: A; from: PlanEnd | null; options: R[] } | null {
  const begin = start?.ll ?? you,
    tries = triedIn(near, start, you, m);
  let best = { area: tries[0] ?? near[0], from: start, options: [] as R[] };
  for (const a of tries) {
    const f = start ?? (you && inBox(you, a.b, m) ? { title: 'your position', ll: you } : null),
      options = f ? route(a, f.ll) : [];
    if (a === tries[0] || options.length) best = { area: a, from: f, options };
    if (options.length) return best;
  }
  return !near.length || lost.some((a) => !!begin && inBox(begin, a.b, m)) ? null : best;
}
type BikeParts = { parts: ({ type: 'walk' } | { type: 'ride'; legs: { bikes: Bikes }[] })[] };
const bikesIn = (c: BikeParts) => c.parts.flatMap((p) => (p.type === 'ride' ? p.legs.map((l) => l.bikes) : []));
export const bikesOk = (c: BikeParts) => !bikesIn(c).includes(Bikes.NONE),
  bikeReservation = (c: BikeParts) => bikesIn(c).includes(Bikes.RESERVATION);
export function checkJump(
  st: { jump?: { t: number; ll: LngLat } },
  fix: Fix,
  dt: number,
  moved: number,
  maxKmh: number,
  snapM: number,
): 'drop' | 'anew' | 'ok' {
  if (dt <= MAX_GAP_S && (moved / dt) * 3.6 > maxKmh) {
    const j = st.jump,
      jdt = j ? (fix.t - j.t) / 1000 : 0;
    st.jump = { t: fix.t, ll: fix.ll };
    if (
      !j ||
      moved - (maxKmh / 3.6) * dt < snapM ||
      !(jdt > 0 && jdt <= MAX_GAP_S && (distM(j.ll, fix.ll) / jdt) * 3.6 <= maxKmh)
    )
      return 'drop';
    st.jump = undefined;
    return 'anew';
  }
  st.jump = undefined;
  return 'ok';
}
export function windowTopSpeed(
  win: { t: number; along: number }[],
  fix: Fix,
  along: number,
  kmh: number,
  maxKmh: number,
  abs = false,
): number {
  const phone = fix.speed != null ? fix.speed * 3.6 : NaN;
  win.push({ t: fix.t, along });
  let from = -1;
  for (let i = 0; i < win.length - 1 && fix.t - win[i].t >= TOP_WINDOW_S * 1000; i++) from = i;
  if (from > 0) win.splice(0, from);
  const w = from >= 0 ? win[0] : null,
    overWin = w ? ((abs ? Math.abs(along - w.along) : along - w.along) / (fix.t - w.t)) * 3600 : 0;
  return Number.isFinite(phone) && phone > 0 && phone <= Math.min(maxKmh, Math.max(1.5 * kmh, kmh + 15))
    ? phone
    : overWin;
}
export const pruneDays = (h: Record<string, unknown>, maxDays = MAX_DAYS) => {
  for (const k of Object.keys(h).sort().slice(0, -maxDays)) delete h[k];
};
export function readDays<D extends Record<string, unknown>>(
  raw: unknown,
  strictDate: boolean,
  parse: (day: string, kinds: Record<string, unknown>, out: Record<string, D>) => void,
): Record<string, D> {
  const h: Record<string, D> = {};
  if (raw && typeof raw === 'object' && !Array.isArray(raw))
    for (const [day, kinds] of Object.entries(raw)) {
      if (!/^\d{4}-\d{2}-\d{2}$/.test(day) || !kinds || typeof kinds !== 'object') continue;
      if (strictDate && (Number.isNaN(Date.parse(day)) || new Date(day).toISOString().slice(0, 10) !== day)) continue;
      parse(day, kinds as Record<string, unknown>, h);
    }
  pruneDays(h);
  return h;
}
export function stepTracker<
  A,
  T extends { t: number; ll: LngLat; area: A; along: number },
  X extends { s: number; m: number; top: number },
>(
  st: { last: T | null; win?: { t: number; along: number }[]; jump?: { t: number; ll: LngLat } },
  area: A,
  fix: Fix,
  cfg: {
    maxKmh: number;
    snapM: number;
    absTop?: boolean;
    take: (moved: number, anew: boolean) => T;
    count: (prev: T | null, last: T, dt: number) => X | null | undefined;
  },
): X | null {
  if (fix.simulated || !(fix.acc <= MAX_ACC)) return null;
  let prev = st.last?.area === area ? st.last : null;
  const dt = prev ? (fix.t - prev.t) / 1000 : Infinity;
  if (dt <= 0) return null;
  const moved = prev ? distM(prev.ll, fix.ll) : 0,
    jmp = checkJump(st, fix, dt, moved, cfg.maxKmh, cfg.snapM);
  if (jmp === 'drop') return null;
  if (jmp === 'anew') prev = null;
  const last = (st.last = cfg.take(moved, jmp === 'anew')),
    win = (st.win ||= []),
    x = cfg.count(prev, last, dt);
  if (x === undefined) return null;
  if (!x) return (win.splice(0, win.length, { t: fix.t, along: last.along }), null);
  x.top = windowTopSpeed(win, fix, last.along, (x.m / x.s) * 3.6, cfg.maxKmh, cfg.absTop);
  return x;
}
const onRun = (area: SkiArea, p: LngLat) =>
  ((best) => ({
    p: best.p >= 0 && area.lifts.some((l) => RIDE_DOWN.has(l.k) && beside(l.c, p).d < best.d) ? -1 : best.p,
    along: best.along,
  }))(nearestWay(area.pistes, p, SNAP_M, (x) => !x.d || !!x.w));
export const trackFix = (st: Tracker, area: SkiArea, fix: Fix): Stretch | null =>
  stepTracker<SkiArea, Taken, Stretch>(st, area, fix, {
    maxKmh: MAX_KMH,
    snapM: SNAP_M,
    take: (_moved, anew) => ((at) => ({ t: fix.t, ll: fix.ll, area, ...at, p: anew ? -1 : at.p }))(onRun(area, fix.ll)),
    count(prev, last, dt) {
      if (!prev || dt > MAX_GAP_S || last.p < 0) return null;
      const from = prev.from ?? prev,
        s = (fix.t - from.t) / 1000;
      if (last.p !== from.p) return null;
      const m = last.along - from.along,
        kmh = (m / s) * 3.6;
      if (kmh < MIN_KMH && m > -SNAP_M && s < HOLD_S) return ((last.from = from), undefined);
      return kmh < MIN_KMH || kmh > MAX_KMH || m > distM(from.ll, fix.ll) * 1.3 + 5
        ? null
        : { d: area.pistes[last.p].d!, s, m, top: 0 };
    },
  });
const mergeTally = (t: Tally, x: Tally) =>
  Object.assign(t, { s: t.s + x.s, m: t.m + x.m, top: Math.max(t.top, x.top) });
export const addStretch = (h: History, day: string, x: Stretch): void => (
  mergeTally(((h[day] ||= {})[x.d] ||= { s: 0, m: 0, top: 0 }), x), pruneDays(h)
);
export const sanitize = (raw: unknown): History =>
  ((ok) =>
    readDays<Partial<Record<SkiDifficulty, Tally>>>(raw, false, (day, kinds, h) => {
      for (const d of SKI_DIFFICULTIES) {
        const t = kinds[d] as Partial<Tally> | null;
        if (t && ok(t.s) && t.s! > 0 && ok(t.m) && ok(t.top)) (h[day] ||= {})[d] = { s: t.s!, m: t.m!, top: t.top! };
      }
    }))((v: unknown) => typeof v === 'number' && Number.isFinite(v) && v >= 0);
export function tally(h: History, days = Object.keys(h)): Partial<Record<SkiDifficulty, Tally>> {
  const out: Partial<Record<SkiDifficulty, Tally>> = {};
  for (const day of days)
    for (const [d, t] of Object.entries(h[day] || {}) as [SkiDifficulty, Tally][])
      mergeTally((out[d] ||= { s: 0, m: 0, top: 0 }), t);
  return out;
}
export const measuredKmh = (h: History): number | null => {
  const runs = (Object.entries(tally(h)) as [SkiDifficulty, Tally][]).map(([grade, { s, m }]) => ({
    d: SKI_DIFFICULTIES.indexOf(grade),
    s,
    m,
  }));
  return rulesNow()!<number | null>('sport', { skiSpeed: runs });
};
