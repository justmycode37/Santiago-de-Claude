import { courseOf } from '../compass.ts';
import type { Fix } from '../gps-filter.ts';
import { bearingDeg, cumKm, distM, pointAtKm, projectOnSeg, projectOnto } from '../geo.ts';

export type RideFix = Fix;
export interface RideStop { seq: number; km: number; arr: number | null; dep: number | null }
export interface RideCandidate { key: string; line: string; planned?: boolean; live?: boolean; path: LngLat[]; stops: RideStop[] }
export interface RideMatch { key: string; score: number; boardSeq: number; lastSeq: number; nextSeq: number | null; km: number }
export type RideDecision =
  | { kind: 'still' } | { kind: 'planned'; key: string; score: number }
  | { kind: 'none' } | { kind: 'unsure' } | { kind: 'ride'; cand: RideCandidate; match: RideMatch };
export interface RideSeen { key: string; at: number; n: number }
export type RidePace = 'still' | 'walk' | 'vehicle';
interface RideRanked { cand: RideCandidate; match: RideMatch; score: number; track: boolean; distM: number | null; turn: number | null; toward: boolean | null }
interface RideRanking { ranked: RideRanked[]; sure: boolean; moving: boolean; pace: RidePace }
interface RideNear { match: RideMatch; score: number; d: number; gap: number; distM: number | null; turn: number | null; toward: boolean | null }

export const RIDE = {
  windowMs: 120000, maxAcc: 60, maxGapMs: 30000, minFixes: 4, minSpanMs: 40000, minDispM: 300, minSpeed: 3.5,
  peakSpeed: 6.5, peakMs: 15000, stillMs: 45000, stillM: 40, maxAgeMs: 20000, nearShare: 0.8, forwardShare: 0.7,
  maxBackKm: 0.08, gapLive: [90, 180], gapTimetable: [150, 240], boardSlackS: 90, rivalS: 40, confirmMs: 15000, confirmGapMs: 90000,
};
const ONBOARD = {
  maxAgeMs: 30000, maxAcc: 100, tolMin: 40, tolMax: 100, sPerM: 0.5, headingM: 30, headingAcc: 50, headingMs: 20000,
  maxTurn: 70, rivalS: 40, offer: 8, nearAgeMs: 90000, nearAcc: 400, nearWayM: 800, nearGapS: 420,
  turnS: 150, awayS: 120, aheadKm: 1, aheadM: 50, courseMinV: 1, vehSPerM: 0.05, walkMin: 0.4, walkMax: 2.6, paceMs: 60000,
};

const cumOf = new WeakMap<LngLat[], number[]>();
const wayCum = (cs: LngLat[]) => { let c = cumOf.get(cs); if (!c) cumOf.set(cs, c = cumKm(cs)); return c; };
const turnDeg = (x: number, y: number) => { const d = Math.abs(((x - y) % 360 + 360) % 360); return Math.min(d, 360 - d); };
const median = (xs: number[]) => { const s = [...xs].sort((a, b) => a - b), m = s.length >> 1; return s.length % 2 ? s[m] : (s[m - 1] + s[m]) / 2; };
const headingOf = (win: RideFix[]) => courseOf(win, { withinMs: ONBOARD.headingMs, maxAcc: ONBOARD.headingAcc, minM: ONBOARD.headingM, courseMinV: ONBOARD.courseMinV })?.deg ?? null;
const stopArr = (x: RideStop) => x.arr ?? x.dep!;
const stopDep = (x: RideStop) => x.dep ?? x.arr!;

export function recentFixes(fixes: RideFix[], now: number): RideFix[] {
  let win = fixes.filter((f) => f.t > now - RIDE.windowMs && f.t <= now + 5000 && f.acc <= RIDE.maxAcc).sort((a, b) => a.t - b.t);
  let k = win.length - 1;
  while (k > 0 && win[k].t - win[k - 1].t <= RIDE.maxGapMs) k--;
  win = win.slice(Math.max(0, k)).filter((f, i, a) => !i || f.t > a[i - 1].t);
  for (let z = win.length - 1; z > 0; z--) {
    let j = z;
    while (j > 0 && distM(win[j - 1].ll, win[z].ll) <= RIDE.stillM) j--;
    if (win[z].t - win[j].t >= RIDE.stillMs) return win.slice(z);
  }
  return win;
}

export function motion(win: RideFix[], now: number): { dispM: number; speed: number; spanMs: number } | null {
  if (win.length < RIDE.minFixes) return null;
  const a = win[0], z = win[win.length - 1], spanMs = z.t - a.t;
  if (spanMs < RIDE.minSpanMs || now - z.t > RIDE.maxAgeMs) return null;
  const dispM = distM(a.ll, z.ll), speed = dispM / (spanMs / 1000);
  if (dispM < RIDE.minDispM || speed < RIDE.minSpeed) return null;
  let peak = 0;
  for (let i = 0, j = 0; i < win.length; i++) {
    while (j < win.length && win[j].t - win[i].t < RIDE.peakMs) j++;
    if (j >= win.length) break;
    peak = Math.max(peak, distM(win[i].ll, win[j].ll) / ((win[j].t - win[i].t) / 1000));
  }
  return peak >= RIDE.peakSpeed ? { dispM, speed, spanMs } : null;
}

export function vehicleTimeAt(stops: RideStop[], km: number): [number, number] | null {
  const s = stops.filter((x) => x.arr != null || x.dep != null);
  if (s.length < 2 || km < s[0].km - 0.03 || km > s[s.length - 1].km + 0.03) return null;
  const at = s.find((x) => Math.abs(km - x.km) <= 0.03);
  if (at) return [stopArr(at), stopDep(at)];
  for (let i = 0; i < s.length - 1; i++) {
    const n = s[i + 1];
    if (km < n.km) {
      const f = n.km > s[i].km ? (km - s[i].km) / (n.km - s[i].km) : 0;
      const t = stopDep(s[i]) + (stopArr(n) - stopDep(s[i])) * f;
      return [t, t];
    }
  }
  return null;
}

export function vehicleKmAt(stops: RideStop[], t: number): number | null {
  const s = stops.filter((x) => x.arr != null || x.dep != null);
  if (s.length < 2) return null;
  for (let i = 0; i < s.length - 1; i++) {
    const a = s[i], b = s[i + 1];
    if (t <= stopDep(a)) return a.km;
    if (t < stopArr(b)) return a.km + (b.km - a.km) * (t - stopDep(a)) / Math.max(1, stopArr(b) - stopDep(a));
  }
  return t <= stopArr(s[s.length - 1]) + 120 ? s[s.length - 1].km : null;
}

export function passes(cs: LngLat[], cum: number[], p: LngLat, tol: number): { km: number; d: number }[] {
  const out: { km: number; d: number }[] = [];
  let cur: { km: number; d: number } | null = null;
  for (let j = 0; j < cs.length - 1; j++) {
    const { d, t } = projectOnSeg(p, cs[j], cs[j + 1]);
    if (d <= tol) { if (!cur || d < cur.d) cur = { km: cum[j] + t * (cum[j + 1] - cum[j]), d }; }
    else if (cur) { out.push(cur); cur = null; }
  }
  if (cur) out.push(cur);
  return out;
}

function withVehicle(win: RideFix[], c: RideCandidate, pr: { km: number; d: number }[], tol: (f: RideFix) => number): RideMatch | null {
  const gaps: number[] = [];
  for (let k = 0; k < win.length; k++) {
    if (pr[k].d > tol(win[k])) continue;
    const span = vehicleTimeAt(c.stops, pr[k].km);
    if (!span) return null;
    const t = win[k].t / 1000;
    gaps.push(t < span[0] ? span[0] - t : t > span[1] ? t - span[1] : 0);
  }
  const [medMax, maxMax] = c.live ? RIDE.gapLive : RIDE.gapTimetable, score = median(gaps);
  if (!gaps.length || score > medMax || Math.max(...gaps) > maxMax) return null;
  const km0 = pr[0].km, board = [...c.stops].reverse().find((s) => s.km <= km0 + 0.05) || c.stops[0];
  const left = board.dep ?? board.arr;
  if (left != null && left > win[0].t / 1000 + RIDE.boardSlackS) return null;
  const kz = pr[pr.length - 1].km, next = c.stops.find((s) => s.km > kz + 0.03);
  const last = [...c.stops].reverse().find((s) => s.km <= kz + 0.03) || board;
  return { key: c.key, score, boardSeq: board.seq, lastSeq: last.seq, nextSeq: next ? next.seq : null, km: kz };
}

export function match(all: RideFix[], c: RideCandidate, now: number): RideMatch | null {
  if (c.path.length < 2 || c.stops.length < 2 || all.length < 2) return null;
  const cum = wayCum(c.path), tol = (f: RideFix) => Math.min(90, Math.max(40, f.acc + 30));
  const k0 = all.findIndex((f) => { const q = projectOnto(c.path, cum, f.ll); return !!q && q.d <= tol(f); });
  if (k0 < 0) return null;
  const win = all.slice(k0);
  if (k0 > 0 && !motion(win, now)) return null;
  const dispKm = distM(win[0].ll, win[win.length - 1].ll) / 1000;
  const chain = (first: { km: number; d: number }) => {
    const pr = [first];
    for (const f of win.slice(1)) {
      let q = projectOnto(c.path, cum, f.ll, pr[pr.length - 1].km - RIDE.maxBackKm);
      if (!q || q.d > tol(f)) { const any = projectOnto(c.path, cum, f.ll); if (any && (!q || any.d < q.d)) q = any; }
      if (!q) return null;
      pr.push(q);
    }
    return pr;
  };
  const fits = (pr: { km: number; d: number }[]) => {
    if (pr.filter((q, k) => q.d <= tol(win[k])).length < RIDE.nearShare * win.length || pr[pr.length - 1].d > tol(win[win.length - 1])) return false;
    if (pr[pr.length - 1].km - pr[0].km < RIDE.forwardShare * dispKm) return false;
    let top = -Infinity;
    for (const q of pr) { if (q.km < top - RIDE.maxBackKm) return false; top = Math.max(top, q.km); }
    return true;
  };
  const chains = passes(c.path, cum, win[0].ll, tol(win[0])).map(chain).filter((x): x is { km: number; d: number }[] => !!x && fits(x));
  return chains.map((pr) => withVehicle(win, c, pr, tol)).filter((m): m is RideMatch => !!m).sort((x, y) => x.score - y.score)[0] || null;
}

export function decide(fixes: RideFix[], cands: RideCandidate[], now: number): RideDecision {
  const win = recentFixes(fixes, now);
  if (!motion(win, now)) return { kind: 'still' };
  let fits = cands.map((cand) => ({ cand, match: match(win, cand, now) })).filter((x): x is { cand: RideCandidate; match: RideMatch } => !!x.match);
  const plannedKeys = new Set(fits.filter((x) => x.cand.planned).map((x) => x.cand.key));
  fits = fits.filter((x) => x.cand.planned || !plannedKeys.has(x.cand.key));
  if (!fits.length) return { kind: 'none' };
  fits.sort((a, b) => a.match.score - b.match.score);
  const best = fits[0];
  if (best.cand.planned) return { kind: 'planned', key: best.cand.key, score: best.match.score };
  if (fits.some((x) => x !== best && x.cand.key !== best.cand.key && x.match.score - best.match.score < RIDE.rivalS)) return { kind: 'unsure' };
  return { kind: 'ride', cand: best.cand, match: best.match };
}

export function confirm(seen: RideSeen | null, d: RideDecision, fixAt: number): { seen: RideSeen | null; sure: boolean } {
  if (d.kind !== 'ride') return { seen: null, sure: false };
  const key = d.cand.key;
  if (!seen || seen.key !== key || fixAt - seen.at > RIDE.confirmGapMs) return { seen: { key, at: fixAt, n: 1 }, sure: false };
  if (fixAt - seen.at < RIDE.confirmMs) return { seen, sure: seen.n >= 2 };
  const next = { key, at: fixAt, n: seen.n + 1 };
  return { seen: next, sure: next.n >= 2 };
}

function wayBearing(cs: LngLat[], cum: number[], km: number): number | null {
  const a = pointAtKm(cs, cum, Math.max(0, km - 0.02)), b = pointAtKm(cs, cum, Math.min(cum[cum.length - 1], km + 0.02));
  return distM(a, b) < 5 ? null : bearingDeg(a, b);
}

function towards(cs: LngLat[], cum: number[], km: number, dest: LngLat): boolean | null {
  const here = distM(pointAtKm(cs, cum, km), dest), on = Math.min(cum[cum.length - 1], km + Math.min(ONBOARD.aheadKm, Math.max(0.1, here / 1000)));
  return on - km < 0.1 ? null : distM(pointAtKm(cs, cum, on), dest) < here - Math.min(ONBOARD.aheadM, here / 4);
}

function matchAt(c: RideCandidate, score: number, km: number): RideMatch {
  const next = c.stops.find((s) => s.km > km + 0.03), last = [...c.stops].reverse().find((s) => s.km <= km + 0.03) || c.stops[0];
  return { key: c.key, score, boardSeq: last.seq, lastSeq: last.seq, nextSeq: next ? next.seq : null, km };
}

export function snapshot(fixes: RideFix[], c: RideCandidate, now: number): { match: RideMatch; score: number; d: number; gap: number } | null {
  const z = fixes[fixes.length - 1];
  if (!z || c.path.length < 2 || c.stops.length < 2 || now - z.t > ONBOARD.maxAgeMs || z.acc > ONBOARD.maxAcc) return null;
  const cum = wayCum(c.path), tol = Math.min(ONBOARD.tolMax, Math.max(ONBOARD.tolMin, z.acc + 30)), head = headingOf(fixes);
  let best: { match: RideMatch; score: number; d: number; gap: number } | null = null;
  for (const q of passes(c.path, cum, z.ll, tol)) {
    if (head != null) { const w = wayBearing(c.path, cum, q.km); if (w != null && turnDeg(w, head) > ONBOARD.maxTurn) continue; }
    const span = vehicleTimeAt(c.stops, q.km);
    if (!span) continue;
    const t = z.t / 1000, gap = t < span[0] ? span[0] - t : t > span[1] ? t - span[1] : 0;
    if (gap > (c.live ? RIDE.gapLive : RIDE.gapTimetable)[1]) continue;
    const score = gap + q.d * ONBOARD.sPerM;
    if (!best || score < best.score) best = { match: matchAt(c, score, q.km), score, d: q.d, gap };
  }
  return best;
}

export function nearby(fixes: RideFix[], c: RideCandidate, now: number, dest: LngLat | null = null): RideNear | null {
  const z = fixes[fixes.length - 1];
  if (!z || c.path.length < 2 || c.stops.length < 2 || now - z.t > ONBOARD.nearAgeMs || z.acc > ONBOARD.nearAcc) return null;
  const cum = wayCum(c.path), tol = Math.max(ONBOARD.nearWayM, 2 * z.acc), head = headingOf(fixes), vkm = vehicleKmAt(c.stops, now / 1000);
  if (vkm == null) return null;
  const vehM = Math.round(distM(z.ll, pointAtKm(c.path, cum, vkm)));
  let best: RideNear | null = null;
  for (const q of passes(c.path, cum, z.ll, tol)) {
    const span = vehicleTimeAt(c.stops, q.km);
    if (!span) continue;
    const t = z.t / 1000, gap = t < span[0] ? span[0] - t : t > span[1] ? t - span[1] : 0;
    if (gap > ONBOARD.nearGapS) continue;
    const w = wayBearing(c.path, cum, q.km), turn = head != null && w != null ? turnDeg(w, head) : null;
    const toward = turn == null && dest ? towards(c.path, cum, q.km, dest) : null;
    const away = turn != null ? ONBOARD.turnS * (1 - Math.cos(turn * Math.PI / 180)) : toward === false ? ONBOARD.awayS : 0;
    const score = gap + q.d * ONBOARD.sPerM + vehM * ONBOARD.vehSPerM + away;
    if (!best || score < best.score) best = { match: matchAt(c, score, q.km), score, d: q.d, gap, distM: vehM, turn, toward };
  }
  return best;
}

export function paceOf(win: RideFix[], now: number): RidePace {
  if (motion(win, now)) return 'vehicle';
  const z = win[win.length - 1];
  if (!z || z.acc > ONBOARD.headingAcc || now - z.t > ONBOARD.maxAgeMs) return 'still';
  const a = win.find((f) => f.t >= z.t - ONBOARD.paceMs && f.acc <= ONBOARD.headingAcc);
  if (!a || z.t - a.t < 10000 || distM(a.ll, z.ll) <= a.acc + z.acc) return 'still';
  const v = distM(a.ll, z.ll) / ((z.t - a.t) / 1000);
  return v > ONBOARD.walkMax ? 'vehicle' : v >= ONBOARD.walkMin ? 'walk' : 'still';
}

export function rank(fixes: RideFix[], cands: RideCandidate[], now: number, dest: LngLat | null = null): RideRanking {
  const all = fixes.filter((f) => f.t <= now + 5000).sort((a, b) => a.t - b.t), win = recentFixes(all, now), moving = !!motion(win, now);
  const out: RideRanked[] = [], seen = new Set<string>();
  for (const cand of cands) {
    if (seen.has(cand.key)) continue;
    seen.add(cand.key);
    const m = moving ? match(win, cand, now) : null, n = nearby(all, cand, now, dest);
    const how = { distM: n?.distM ?? null, turn: n?.turn ?? null, toward: n?.toward ?? null };
    if (m) out.push({ cand, match: m, score: m.score, track: true, ...how });
    else if (n) out.push({ cand, match: n.match, score: n.score, track: false, ...how });
  }
  out.sort((a, b) => Number(b.track) - Number(a.track) || a.score - b.score);
  const first = out[0];
  return { ranked: out.slice(0, Math.max(ONBOARD.offer, 1)), sure: !!first && first.track && out.every((x) => x === first || x.score - first.score >= ONBOARD.rivalS), moving, pace: moving ? 'vehicle' : paceOf(win, now) };
}

export const RIDE_DETECT = { recentFixes, motion, match, decide, confirm, vehicleTimeAt, vehicleKmAt, rank, snapshot, nearby, paceOf, headingOf };
