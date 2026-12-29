import { courseOf } from '../compass.ts';
import type { Fix } from '../gps-filter.ts';
import { BLOCK, bearingDeg, boxD2, boxesOf, cumOf, distM, kxAt, pointAtKm, projectOnSeg, projectOnto } from '../geo.ts';

export type RideFix = Fix;
export interface RideStop {
  seq: number;
  km: number;
  arr: number | null;
  dep: number | null;
}
export interface RideCandidate {
  key: string;
  line: string;
  planned?: boolean;
  live?: boolean;
  path: LngLat[];
  stops: RideStop[];
}
export interface RideMatch {
  key: string;
  score: number;
  boardSeq: number;
  lastSeq: number;
  nextSeq: number | null;
  km: number;
}
export type RideDecision =
  | { kind: 'still' | 'none' | 'unsure' }
  | { kind: 'planned'; key: string; score: number }
  | { kind: 'ride'; cand: RideCandidate; match: RideMatch };
export interface RideSeen {
  key: string;
  at: number;
  n: number;
}
export type RidePace = 'still' | 'walk' | 'vehicle';
export const RIDE = {
  windowMs: 120000,
  maxAcc: 60,
  maxGapMs: 30000,
  minFixes: 4,
  minSpanMs: 40000,
  minDispM: 300,
  minSpeed: 3.5,
  peakSpeed: 6.5,
  peakMs: 15000,
  stillMs: 45000,
  stillM: 40,
  maxAgeMs: 20000,
  nearShare: 0.8,
  forwardShare: 0.7,
  maxBackKm: 0.08,
  gapLive: [90, 180],
  gapTimetable: [150, 240],
  boardSlackS: 90,
  rivalS: 40,
  confirmMs: 15000,
  confirmGapMs: 90000,
};
const turnDeg = (x: number, y: number, d = Math.abs((((x - y) % 360) + 360) % 360)) => Math.min(d, 360 - d);
const headingOf = (win: RideFix[]) =>
  courseOf(win, { withinMs: 20000, maxAcc: 50, minM: 30, courseMinV: 1 })?.deg ?? null;
const stopArr = (x: RideStop) => x.arr ?? x.dep!,
  stopDep = (x: RideStop) => x.dep ?? x.arr!,
  timedStops = (s: RideStop[]) => s.filter((x) => x.arr != null || x.dep != null);
const gapOf = (span: [number, number], t: number) => (t < span[0] ? span[0] - t : t > span[1] ? t - span[1] : 0);
const median = (xs: number[]) =>
  ((s, m) => (s.length % 2 ? s[m] : (s[m - 1] + s[m]) / 2))(
    [...xs].sort((a, b) => a - b),
    xs.length >> 1,
  );
export function recentFixes(fixes: RideFix[], now: number): RideFix[] {
  let win = fixes
    .filter((f) => f.t > now - RIDE.windowMs && f.t <= now + 5000 && f.acc <= RIDE.maxAcc)
    .sort((a, b) => a.t - b.t);
  win = win
    .slice(
      Math.max(
        0,
        win.findLastIndex((f, i) => i > 0 && f.t - win[i - 1].t > RIDE.maxGapMs),
      ),
    )
    .filter((f, i, a) => !i || f.t > a[i - 1].t);
  const cut = win.findLastIndex(
    (z, i) =>
      i > 0 && z.t - win[win.slice(0, i).findLastIndex((f) => distM(f.ll, z.ll) > RIDE.stillM) + 1].t >= RIDE.stillMs,
  );
  return cut > 0 ? win.slice(cut) : win;
}
export function motion(win: RideFix[], now: number): { dispM: number; speed: number; spanMs: number } | null {
  const a = win[0],
    z = win.at(-1),
    spanMs = z ? z.t - a.t : 0,
    dispM = z ? distM(a.ll, z.ll) : 0,
    speed = spanMs ? dispM / (spanMs / 1000) : 0;
  if (
    win.length < RIDE.minFixes ||
    spanMs < RIDE.minSpanMs ||
    now - z!.t > RIDE.maxAgeMs ||
    dispM < RIDE.minDispM ||
    speed < RIDE.minSpeed
  )
    return null;
  for (let i = 0, j = 0; i < win.length && j < win.length; i++) {
    while (j < win.length && win[j].t - win[i].t < RIDE.peakMs) j++;
    if (j < win.length && distM(win[i].ll, win[j].ll) / ((win[j].t - win[i].t) / 1000) >= RIDE.peakSpeed)
      return { dispM, speed, spanMs };
  }
  return null;
}
export function vehicleTimeAt(stops: RideStop[], km: number): [number, number] | null {
  const s = timedStops(stops);
  if (s.length < 2 || km < s[0].km - 0.03 || km > s.at(-1)!.km + 0.03) return null;
  const at = s.find((x) => Math.abs(km - x.km) <= 0.03);
  if (at) return [stopArr(at), stopDep(at)];
  const i = s.findIndex((x, k) => k > 0 && km < x.km) - 1,
    a = s[i],
    b = s[i + 1];
  const t = i < 0 ? null : stopDep(a) + (stopArr(b) - stopDep(a)) * (b.km > a.km ? (km - a.km) / (b.km - a.km) : 0);
  return t == null ? null : [t, t];
}
export function vehicleKmAt(stops: RideStop[], t: number): number | null {
  const s = timedStops(stops);
  if (s.length < 2) return null;
  const i = s.findIndex((b, k) => k > 0 && (t <= stopDep(s[k - 1]) || t < stopArr(b))) - 1;
  if (i < 0) return t <= stopArr(s.at(-1)!) + 120 ? s.at(-1)!.km : null;
  const a = s[i],
    b = s[i + 1];
  return t <= stopDep(a) ? a.km : a.km + ((b.km - a.km) * (t - stopDep(a))) / Math.max(1, stopArr(b) - stopDep(a));
}
export function passes(cs: LngLat[], cum: number[], p: LngLat, tol: number): { km: number; d: number }[] {
  const out: { km: number; d: number }[] = [];
  let cur: { km: number; d: number } | null = null;
  const boxes = boxesOf(cs),
    kx = kxAt(p[1]),
    far = (tol + 1e-6) ** 2;
  for (let j = 0; j < cs.length - 1; j++) {
    if (j % BLOCK === 0 && boxD2(boxes, 4 + j / 8, p, kx) > far) {
      [cur, j] = [null, j + BLOCK - 1];
      continue;
    }
    const { d, t } = projectOnSeg(p, cs[j], cs[j + 1], kx);
    if (d > tol) cur = null;
    else if (!cur) out.push((cur = { km: cum[j] + t * (cum[j + 1] - cum[j]), d }));
    else if (d < cur.d) Object.assign(cur, { km: cum[j] + t * (cum[j + 1] - cum[j]), d });
  }
  return out;
}
const matchAt = (
  c: RideCandidate,
  score: number,
  km: number,
  board?: RideStop,
  last = c.stops.findLast((s) => s.km <= km + 0.03) || board || c.stops[0],
): RideMatch => ({
  key: c.key,
  score,
  boardSeq: (board || last).seq,
  lastSeq: last.seq,
  nextSeq: c.stops.find((s) => s.km > km + 0.03)?.seq ?? null,
  km,
});
function withVehicle(
  win: RideFix[],
  c: RideCandidate,
  pr: { km: number; d: number }[],
  tol: (f: RideFix) => number,
): RideMatch | null {
  const spans = win.flatMap((f, k) =>
    pr[k].d > tol(f) ? [] : [((s) => (s ? gapOf(s, f.t / 1000) : null))(vehicleTimeAt(c.stops, pr[k].km))],
  );
  if (!spans.length || spans.some((g) => g == null)) return null;
  const gaps = spans as number[],
    [medMax, maxMax] = c.live ? RIDE.gapLive : RIDE.gapTimetable,
    score = median(gaps);
  const board = c.stops.findLast((s) => s.km <= pr[0].km + 0.05) || c.stops[0],
    left = board.dep ?? board.arr;
  return score > medMax || Math.max(...gaps) > maxMax || (left != null && left > win[0].t / 1000 + RIDE.boardSlackS)
    ? null
    : matchAt(c, score, pr.at(-1)!.km, board);
}
export function match(all: RideFix[], c: RideCandidate, now: number): RideMatch | null {
  if (c.path.length < 2 || c.stops.length < 2 || all.length < 2) return null;
  const cum = cumOf(c.path),
    boxes = boxesOf(c.path),
    tol = (f: RideFix) => Math.min(90, Math.max(40, f.acc + 30));
  const k0 = all.findIndex(
      (f) =>
        !(boxD2(boxes, 0, f.ll, kxAt(f.ll[1])) > (tol(f) + 1e-6) ** 2) &&
        (projectOnto(c.path, cum, f.ll, undefined, boxes)?.d ?? Infinity) <= tol(f),
    ),
    win = k0 >= 0 ? all.slice(k0) : [];
  if (k0 < 0 || (k0 > 0 && !motion(win, now))) return null;
  const dispKm = distM(win[0].ll, win.at(-1)!.ll) / 1000;
  const chains = passes(c.path, cum, win[0].ll, tol(win[0]))
    .map((first) => {
      const pr = [first];
      for (const f of win.slice(1)) {
        const fwd = projectOnto(c.path, cum, f.ll, pr.at(-1)!.km - RIDE.maxBackKm, boxes);
        const any = !fwd || fwd.d > tol(f) ? projectOnto(c.path, cum, f.ll, undefined, boxes) : null,
          q = any && (!fwd || any.d < fwd.d) ? any : fwd;
        if (!q) return null;
        pr.push(q);
      }
      let top = -Infinity;
      return pr.filter((q, k) => q.d <= tol(win[k])).length >= RIDE.nearShare * win.length &&
        pr.at(-1)!.d <= tol(win.at(-1)!) &&
        pr.at(-1)!.km - pr[0].km >= RIDE.forwardShare * dispKm &&
        pr.every((q) => q.km >= (top = Math.max(top, q.km)) - RIDE.maxBackKm)
        ? pr
        : null;
    })
    .filter((x): x is { km: number; d: number }[] => !!x);
  return (
    chains
      .map((pr) => withVehicle(win, c, pr, tol))
      .filter((m): m is RideMatch => !!m)
      .sort((x, y) => x.score - y.score)[0] || null
  );
}
type RideFit = { cand: RideCandidate; match: RideMatch };
/** `win`: of `recentFixes()`, and moving like a vehicle. */
const fitsOf = (win: RideFix[], cands: RideCandidate[], now: number) =>
  cands.map((cand) => ({ cand, match: match(win, cand, now) })).filter((x): x is RideFit => !!x.match);
function choose(fits: RideFit[]): RideDecision {
  const planned = new Set(fits.filter((x) => x.cand.planned).map((x) => x.cand.key));
  const best = (fits = fits
    .filter((x) => x.cand.planned || !planned.has(x.cand.key))
    .sort((a, b) => a.match.score - b.match.score))[0];
  if (!best) return { kind: 'none' };
  if (best.cand.planned) return { kind: 'planned', key: best.cand.key, score: best.match.score };
  return fits.some((x) => x !== best && x.cand.key !== best.cand.key && x.match.score - best.match.score < RIDE.rivalS)
    ? { kind: 'unsure' }
    : { kind: 'ride', cand: best.cand, match: best.match };
}
export function decide(fixes: RideFix[], cands: RideCandidate[], now: number): RideDecision {
  const win = recentFixes(fixes, now);
  return motion(win, now) ? choose(fitsOf(win, cands, now)) : { kind: 'still' };
}
export const confirm = (
  seen: RideSeen | null,
  d: RideDecision,
  fixAt: number,
): { seen: RideSeen | null; sure: boolean } =>
  d.kind !== 'ride'
    ? { seen: null, sure: false }
    : ((next) => ({ seen: next, sure: next.n >= 2 }))(
        !seen || seen.key !== d.cand.key || fixAt - seen.at > RIDE.confirmGapMs
          ? { key: d.cand.key, at: fixAt, n: 1 }
          : fixAt - seen.at < RIDE.confirmMs
            ? seen
            : { key: d.cand.key, at: fixAt, n: seen.n + 1 },
      );
const wayBearing = (
  cs: LngLat[],
  cum: number[],
  km: number,
  a = pointAtKm(cs, cum, Math.max(0, km - 0.02)),
  b = pointAtKm(cs, cum, Math.min(cum.at(-1)!, km + 0.02)),
) => (distM(a, b) < 5 ? null : bearingDeg(a, b));
function towards(cs: LngLat[], cum: number[], km: number, dest: LngLat) {
  const here = distM(pointAtKm(cs, cum, km), dest),
    on = Math.min(cum.at(-1)!, km + Math.min(1, Math.max(0.1, here / 1000)));
  return on - km < 0.1 ? null : distM(pointAtKm(cs, cum, on), dest) < here - Math.min(50, here / 4);
}
function scanPasses<T extends { score: number }>(
  fixes: RideFix[],
  c: RideCandidate,
  now: number,
  maxAge: number,
  maxAcc: number,
  tolOf: (z: RideFix) => number,
  maxGap: number,
  evalPass: (q: { km: number; d: number }, gap: number, cum: number[], head: number | null, z: RideFix) => T | null,
): T | null {
  const z = fixes.at(-1);
  if (!z || c.path.length < 2 || c.stops.length < 2 || now - z.t > maxAge || z.acc > maxAcc) return null;
  const cum = cumOf(c.path),
    head = headingOf(fixes);
  return passes(c.path, cum, z.ll, tolOf(z)).reduce<T | null>((best, q) => {
    const span = vehicleTimeAt(c.stops, q.km),
      gap = span ? gapOf(span, z.t / 1000) : Infinity;
    const hit = gap <= maxGap ? evalPass(q, gap, cum, head, z) : null;
    return hit && (!best || hit.score < best.score) ? hit : best;
  }, null);
}
export const snapshot = (fixes: RideFix[], c: RideCandidate, now: number) =>
  scanPasses(
    fixes,
    c,
    now,
    30000,
    100,
    (z) => Math.min(100, Math.max(40, z.acc + 30)),
    (c.live ? RIDE.gapLive : RIDE.gapTimetable)[1],
    (q, gap, cum, head) => {
      const w = head != null ? wayBearing(c.path, cum, q.km) : null,
        score = gap + q.d * 0.5;
      return w != null && turnDeg(w, head!) > 70 ? null : { match: matchAt(c, score, q.km), score, d: q.d, gap };
    },
  );
export const nearby = (fixes: RideFix[], c: RideCandidate, now: number, dest: LngLat | null = null) =>
  ((vkm) =>
    vkm == null
      ? null
      : scanPasses(
          fixes,
          c,
          now,
          90000,
          400,
          (z) => Math.max(800, 2 * z.acc),
          420,
          (q, gap, cum, head, z) => {
            const vehM = Math.round(distM(z.ll, pointAtKm(c.path, cum, vkm))),
              w = wayBearing(c.path, cum, q.km);
            const turn = head != null && w != null ? turnDeg(w, head) : null,
              toward = turn == null && dest ? towards(c.path, cum, q.km, dest) : null;
            const score =
              gap +
              q.d * 0.5 +
              vehM * 0.05 +
              (turn != null ? 150 * (1 - Math.cos((turn * Math.PI) / 180)) : toward === false ? 120 : 0);
            return { match: matchAt(c, score, q.km), score, d: q.d, gap, distM: vehM, turn, toward };
          },
        ))(vehicleKmAt(c.stops, now / 1000));
export function paceOf(win: RideFix[], now: number): RidePace {
  if (motion(win, now)) return 'vehicle';
  const z = win.at(-1),
    a = z && z.acc <= 50 && now - z.t <= 30000 ? win.find((f) => f.t >= z.t - 60000 && f.acc <= 50) : null;
  const d = a && z!.t - a.t >= 10000 ? distM(a.ll, z!.ll) : 0,
    v = a && d > a.acc + z!.acc ? d / ((z!.t - a.t) / 1000) : 0;
  return v > 2.6 ? 'vehicle' : v >= 0.4 ? 'walk' : 'still';
}
export function rank(fixes: RideFix[], cands: RideCandidate[], now: number, dest: LngLat | null = null) {
  const all = fixes.filter((f) => f.t <= now + 5000).sort((a, b) => a.t - b.t),
    win = recentFixes(all, now),
    moving = !!motion(win, now),
    seen = new Set<string>();
  const out = cands
    .flatMap((cand) => {
      if (seen.has(cand.key) || !seen.add(cand.key)) return [];
      const m = moving ? match(win, cand, now) : null,
        n = nearby(all, cand, now, dest),
        hit = m ?? n?.match;
      return hit
        ? [
            {
              cand,
              match: hit,
              score: m ? m.score : n!.score,
              track: !!m,
              distM: n?.distM ?? null,
              turn: n?.turn ?? null,
              toward: n?.toward ?? null,
            },
          ]
        : [];
    })
    .sort((a, b) => Number(b.track) - Number(a.track) || a.score - b.score);
  const first = out[0];
  return {
    ranked: out.slice(0, 8),
    sure: !!first && first.track && out.every((x) => x === first || x.score - first.score >= RIDE.rivalS),
    moving,
    pace: (moving ? 'vehicle' : paceOf(win, now)) as RidePace,
  };
}
export const RIDE_DETECT = {
  recentFixes,
  motion,
  match,
  fitsOf,
  choose,
  decide,
  confirm,
  vehicleTimeAt,
  vehicleKmAt,
  rank,
  snapshot,
  nearby,
  paceOf,
  headingOf,
};
