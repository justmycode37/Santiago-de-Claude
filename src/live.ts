import { cumKm, distKm, pointAtKm } from './geo.ts';
import { HOP_PRECISION, decodePath } from './polyline.ts';
import { tunnelSpot, type TunnelSpot } from './tunnel-depth.ts';
import {
  Basis, LiveState, Mode, ObservedKind, PositionState, coord, ll, sameCoord,
  type BBox, type HopWay, type Line, type LiveInfo, type Motion, type Position, type StopCall, type Vehicle,
} from './kante-api.ts';

export interface KanteAdvancedPosition extends Omit<Position, 'dep' | 'arr'> { dep?: number | null; arr?: number | null; stepped?: boolean }
export interface KanteJourneyLike { category: string; number: string; operator: string; name: string }
export type KanteVehicleHop = Pick<Vehicle, 'dep' | 'arr'> & Partial<Pick<Vehicle, 'from' | 'to' | 'way' | 'point' | 'nextSeq' | 'onward' | 'behind'>>
  & { line?: Partial<Line>; frac?: number | null; t?: number | null; goesOn?: boolean };
export interface KanteRunOrWait { text: string; level: 'late' | 'tight' | 'ok' }
export interface KanteShownVehicle<V extends KanteVehicleHop = KanteVehicleHop> { rec: V; f: number; at: number; ll: LngLat; v?: number; prev?: V | null }
type KanteRideKm = { km: number; at: number; from?: undefined; to?: undefined } | { km: number; at?: undefined; from: number; to: number };
interface KanteLiveContext { basis?: Basis | null; from?: string | null; leftS?: number | null; observedAt?: string | null }
type KanteLiveCarrier = { liveInfo?: LiveInfo | null };
type KanteVehicleSeen = Partial<Pick<Vehicle, 'from' | 'to' | 'nextSeq'>> & KanteLiveCarrier & { info?: LiveInfo | null };
interface HopLine { pts: LngLat[]; cum: number[] }
type LaidLine = HopLine & { complete: boolean; drawn?: boolean; version?: number; tunnel?: Uint8Array | null };
type LineRefiner = (pts: LngLat[], path: string) => { pts: LngLat[]; cum: number[]; complete: boolean; tunnel?: Uint8Array | null } | null | 'pending';
type Tunneler = (pts: LngLat[], path: string) => { cum: ArrayLike<number>; tunnel: Uint8Array; complete: boolean } | null | 'pending';
type WayTunnels = { cum: ArrayLike<number>; tunnel: Uint8Array; pts: ArrayLike<LngLat> };
type TramMark = (quay: LngLat, name: string) => LngLat | null;

const MAX_BBOX_KM = 120, GLIDE_S = 3, JUMP_S = 60, SHOWN_ACCEL = 2, SHOWN_BRAKE = 1.2;
const ROAD_MODES = new Set([Mode.BUS, Mode.ON_DEMAND]), RAIL_MODES = new Set([Mode.RAIL, Mode.TRAM, Mode.METRO, Mode.FUNICULAR, Mode.RACK]);
const hopLines = new Map<string, HopLine>(), refinedLines = new Map<string, LaidLine>();
const railTunnelLines = new Map<string, (WayTunnels & { complete: boolean }) | null>(), staleTunnels = new Set<string>();
const joinedRails = new WeakMap<HopLine, Map<string, HopLine>>(), kept = new WeakMap<object, { was: object; v: KanteVehicleHop }>();
let refiner: LineRefiner | null = null, tunneler: Tunneler | null = null, stopMark: TramMark | null = null;
let linesVersion = 0, layUntil = Infinity, layLeft = false;

const liveInfoOf = (x: KanteLiveCarrier | null | undefined): LiveInfo | null => x?.liveInfo || null;
const isLive = (info: LiveInfo | null | undefined) => !!info && (info.state === LiveState.OBSERVED || info.state === LiveState.PREDICTED);
const liveArr = (c: StopCall | null | undefined) => (c ? c.arr ?? c.dep ?? null : null);
const liveDep = (c: StopCall | null | undefined) => (c ? c.dep ?? c.arr ?? null : null);
const clamp01 = (x: number | null | undefined) => (x == null || !(x > 0) ? 0 : x < 1 ? x : 1);
const depMeasured = (info: LiveInfo | null | undefined, seq: number | null | undefined) => !!info && seq != null && info.observedSeq === seq
  && (info.observedKind === ObservedKind.DEP || info.observedKind === ObservedKind.ARR_AND_DEP);
const nextCall = (calls: StopCall[] | null | undefined, seq: number) => (calls || []).filter((c) => c && c.seq > seq && !c.skipped).sort((x, y) => x.seq - y.seq)[0] || null;
const standingAt = (v: KanteVehicleHop) => sameCoord(v.from, v.to);
const railish = (v: KanteVehicleHop) => v.line?.mode != null && RAIL_MODES.has(v.line.mode);
const onRoad = (v: KanteVehicleHop) => v.line?.mode != null && ROAD_MODES.has(v.line.mode);
const spanOf = (w: HopWay | null | undefined): [number, number] => (w?.span ? [w.span.start, w.span.end] : [0, 1]);
const adjPath = (w: HopWay | null | undefined, end: 0 | 1) => (w?.path && (end ? spanOf(w)[1] >= 1 : spanOf(w)[0] <= 0) ? w.path : '');
const decodePolyline = (s: string) => decodePath(s, HOP_PRECISION);
const lineEnd = (line: HopLine) => line.cum[line.cum.length - 1];

function advance(pos: Position | null | undefined, calls: StopCall[] | null | undefined, tNow: number): KanteAdvancedPosition | null {
  if (!pos || pos.seq == null) return null;
  const span = (d: number | null | undefined, a: number | null | undefined) => (d != null && a != null && a > d ? a - d : null);
  if (pos.state === PositionState.BETWEEN) {
    const nx = pos.nextSeq ?? nextCall(calls, pos.seq)?.seq;
    let d: number | null | undefined = pos.dep, a: number | null | undefined = pos.arr;
    if (d == null || a == null) {
      const by = new Map<number | undefined, StopCall>((calls || []).map((c) => [c.seq, c]));
      d = liveDep(by.get(pos.seq)); a = liveArr(by.get(nx));
    }
    const g = span(d, a);
    return { ...pos, nextSeq: nx, dep: d, arr: a, frac: clamp01((Number(pos.frac) || 0) + (g ? (tNow - (pos.t ?? tNow)) / g : 0)) };
  }
  if (pos.state === PositionState.AT) {
    const leave = pos.dep ?? liveDep((calls || []).find((c) => c.seq === pos.seq)), nc = nextCall(calls, pos.seq), a = liveArr(nc), g = span(leave, a);
    if (nc && g && tNow > leave!) return { ...pos, state: PositionState.BETWEEN, nextSeq: nc.seq, dep: leave, arr: a, frac: clamp01((tNow - leave!) / g), stepped: true };
  }
  return { ...pos };
}

function rideKm(p: KanteAdvancedPosition | null | undefined, seqIdx: Map<number, number> | null | undefined, kms: (number | null | undefined)[], stopIdx: number[]): KanteRideKm | null {
  if (!p || !seqIdx || (p.state !== PositionState.AT && p.state !== PositionState.BETWEEN)) return null;
  const place = (seq: number) => {
    const k = seqIdx.get(seq), m = k == null ? -1 : stopIdx.indexOf(k);
    return k == null || m < 0 || kms[m] == null ? null : { k, km: kms[m]! };
  };
  const a = place(p.seq);
  if (!a) return null;
  if (p.state === PositionState.AT) return { km: a.km, at: a.k };
  const b = place(p.nextSeq ?? p.seq + 1);
  if (!b || b.k <= a.k) return null;
  return { km: a.km + (b.km - a.km) * wayShare(p.way?.motion, p.dep != null && p.arr != null ? p.arr - p.dep : 0, p.frac), from: a.k, to: b.k };
}

function liveText(info: Partial<Pick<LiveInfo, 'state' | 'inaccurate' | 'congestion'>> | null | undefined, ctx?: KanteLiveContext | null, detailed = true) {
  const c = ctx || {}, state = info?.state || LiveState.TIMETABLE;
  const stale = state === LiveState.STALE, timetable = state === LiveState.TIMETABLE, dim = stale || timetable, notes: string[] = [];
  if (!detailed) {
    if (stale) notes.push('Live updates paused');
    else if (c.basis === Basis.TIMETABLE || timetable) notes.push('Timetable only');
    if (info?.inaccurate) notes.push('Times may vary');
    if (info?.congestion) notes.push('Traffic delays');
    return { text: notes.join(' · '), dim };
  }
  const ago = (s: number) => (s < 60 ? 'just now' : `${Math.round(s / 60)} min ago`);
  const head = stale ? 'Live data is out of date: estimated from older times'
    : c.basis === Basis.TIMETABLE || timetable ? 'Timetable only, no live data'
    : state === LiveState.OBSERVED || c.basis === Basis.OBSERVED_STOP
      ? (c.leftS != null && c.from ? `Left ${c.from} ${ago(c.leftS)} (measured)` : c.observedAt ? `Estimated from a time measured at ${c.observedAt}` : 'Estimated from a measured time')
    : 'Estimated from forecasts';
  if (info?.inaccurate) notes.push('the operator says this forecast is unreliable');
  if (info?.congestion) notes.push('in a traffic jam');
  return { text: notes.length ? `${head} · ${notes.join(' · ')}` : head, dim };
}

function runOrWait(leftS: number, walkS: number): KanteRunOrWait {
  const spare = leftS - walkS, m = Math.floor(spare / 60);
  if (spare < 0) return { text: `Hurry: about ${Math.max(1, Math.round(-spare / 60))} min short`, level: 'late' };
  return spare < 180 ? { text: `Hurry: ${m < 1 ? 'less than 1 min' : m + ' min'} to spare`, level: 'tight' } : { text: `${m} min to spare`, level: 'ok' };
}

function journeyLike(line: Partial<Line> | null | undefined, to?: string | null) {
  const l = line || {}, cat = String(l.category || ''), name = String(l.name || '');
  const num = cat && name.toUpperCase().startsWith(cat.toUpperCase()) ? name.slice(cat.length).trim() : name;
  return { category: cat, number: num || name, operator: l.operator || '', name, to: to || '' };
}

function relayLines(budgetMs = Infinity): boolean {
  if (!refiner) return false;
  const t0 = performance.now();
  for (const [k, h] of refinedLines) {
    if (h.complete || h.drawn || (h.version || 0) >= linesVersion) continue;
    if (performance.now() - t0 > budgetMs) return true;
    const laid = refiner(decodePolyline(k), k);
    if (laid === 'pending') continue;
    h.version = linesVersion;
    if (laid) Object.assign(h, { pts: laid.pts, cum: laid.cum, complete: laid.complete, tunnel: laid.tunnel });
    else h.complete = true;
  }
  return false;
}
function hopLine(s: string, refine?: boolean): HopLine | null {
  let cache = refine && refiner ? refinedLines : hopLines, h = cache.get(s);
  if (!h && cache === refinedLines && performance.now() > layUntil) { cache = hopLines; h = cache.get(s); layLeft = true; }
  if (!h) {
    const raw = decodePolyline(s);
    if (raw.length < 2) return null;
    const laid = cache === refinedLines ? refiner!(raw, s) : null;
    if (laid === 'pending') { layLeft = true; return hopLine(s, false); }
    if (cache.size > 3000) cache.clear();
    h = { pts: laid ? laid.pts : raw, cum: laid?.cum || cumKm(raw), complete: laid ? laid.complete : true, version: linesVersion, tunnel: laid?.tunnel } as LaidLine;
    cache.set(s, h);
  }
  return h;
}
function isLaid(v: KanteVehicleHop): boolean {
  if (!onRoad(v) || !refiner) return true;
  const ok = (path: string | undefined) => { const h = path && refinedLines.get(path); return !path || (!!h && (h.complete || !!h.drawn || (h.version || 0) >= linesVersion)); };
  return ok(v.way?.path) && ok(v.onward?.way?.path) && ok(v.behind?.path);
}

function hopFrac(v: KanteVehicleHop, tNow: number): number {
  const span = v.arr - v.dep;
  return clamp01(v.frac != null && v.t != null ? Number(v.frac) + (span > 0 ? (tNow - v.t) / span : 0) : span > 0 ? (tNow - v.dep) / span : tNow >= v.arr ? 1 : 0);
}
function wayShare(m: Motion | null | undefined, t: number, f: number): number {
  f = clamp01(f);
  if (!m || !(m.lenM > 0) || t <= 0 || !(m.accel > 0) || !(m.brake > 0)) return f;
  const { accel, brake, cruise: v, lenM: len } = m, tau = f * t, t1 = v / accel, t3 = v / brake;
  const d = tau < t1 ? 0.5 * accel * tau * tau : tau < t - t3 ? 0.5 * v * t1 + v * (tau - t1) : len - 0.5 * brake * (t - tau) ** 2;
  return clamp01(d / len);
}
function pointAtShare(v: KanteVehicleHop, f: number): LngLat {
  f = clamp01(f);
  const h = v.way?.path ? hopLine(v.way.path, onRoad(v)) : null;
  if (h) { const [a, b] = spanOf(v.way); return pointAtKm(h.pts, h.cum, clamp01(b > a ? (f - a) / (b - a) : 0) * lineEnd(h)); }
  if (v.point && standingAt(v)) return ll(v.point);
  const p = ll(v.from), q = ll(v.to);
  return [p[0] + (q[0] - p[0]) * f, p[1] + (q[1] - p[1]) * f];
}
const hopPointAt = (v: KanteVehicleHop, f: number): LngLat => pointAtShare(v, wayShare(v.way?.motion, v.arr - v.dep, f));

function pointOn(h: HopLine, km: number): LngLat {
  const t = lineEnd(h), n = h.pts.length;
  if (km > 0 && km < t) return pointAtKm(h.pts, h.cum, km);
  const end = km >= t && t > 0, p = h.pts[end ? n - 2 : 0], q = h.pts[end ? n - 1 : 1], base = end ? q : p;
  const s = (end ? km - t : km) / (distKm(p, q) || 1e-9);
  return [base[0] + (q[0] - p[0]) * s, base[1] + (q[1] - p[1]) * s];
}
function after(cum: number[], x: number) {
  let lo = 1, hi = cum.length;
  while (lo < hi) { const m = (lo + hi) >> 1; if (cum[m] > x) hi = m; else lo = m + 1; }
  return lo;
}
function stretch(h: HopLine, a: number, b: number, next: HopLine | null, before: HopLine | null = null): LngLat[] {
  const total = lineEnd(h), out: LngLat[] = [];
  if (b < 0 && before) return stretch(before, lineEnd(before) + a, lineEnd(before) + b, h);
  if (a > total && next) return stretch(next, a - total, b - total, null, h);
  const mid = (line: HopLine, from: number, to: number) => { for (let k = after(line.cum, from); k < line.pts.length - 1 && line.cum[k] < to; k++) out.push(line.pts[k]); };
  if (a < 0 && before) { const s = lineEnd(before) + a; out.push(pointOn(before, s)); mid(before, s, Infinity); out.push(h.pts[0]); }
  else out.push(pointOn(h, a));
  mid(h, a, b);
  if (b <= total || !next) out.push(pointOn(h, b));
  else { out.push(h.pts[h.pts.length - 1]); mid(next, 0, b - total); out.push(pointOn(next, b - total)); }
  return out;
}
const ease = (x: number, half: number) => { const s = half / 3; return s <= 0 ? Math.max(0, x) : x / s > 30 ? x : s * Math.log1p(Math.exp(x / s)); };

export function oneAtATime<T>(run: (arg: T, id: number) => Promise<void>, wanted: (id: number) => boolean) {
  let busy = false, busyId = 0, next: [T, number] | null = null;
  const call = async (arg: T, id: number): Promise<void> => {
    if (busy) { if (id !== busyId) next = [arg, id]; return; }
    busy = true; busyId = id;
    try { await run(arg, id); } finally {
      busy = false;
      const n = next; next = null;
      if (n && wanted(n[1])) void call(n[0], n[1]);
    }
  };
  return call;
}

export function tramStopMark(marks: PlatformData['tramMarks'], p: LngLat, line: string): LngLat | null {
  const m = marks?.[Math.round(p[0] * 1e5) + ',' + Math.round(p[1] * 1e5)]?.[line];
  return m ? [m[0] / 1e5, m[1] / 1e5] : null;
}
function cabMark(v: KanteVehicleHop, quay: LngLat) {
  const m = v.line?.mode === Mode.TRAM && stopMark ? stopMark(quay, v.line.name || '') : null;
  return m && distKm(m, quay) <= 0.005 ? m : null;
}
function stopInset(v: KanteVehicleHop, f: number, lenM: number) {
  if (!lenM || !stopMark || v.line?.mode !== Mode.TRAM) return 0;
  if (standingAt(v)) return cabMark(v, ll(v.to)) ? lenM / 2 : 0;
  const len = wayLenM(v), d0 = f * len, d1 = (1 - f) * len, wt = (d: number) => (1 + Math.cos((Math.PI * d) / 100)) / 2;
  return (lenM / 2) * Math.min(1, (d0 < 100 && cabMark(v, ll(v.from)) ? wt(d0) : 0) + (d1 < 100 && cabMark(v, ll(v.to)) ? wt(d1) : 0));
}

function joinMarks(h: HopLine | null, from?: LngLat | null, to?: LngLat | null) {
  if (!h || (!from && !to)) return h;
  const key = from + '|' + to, variants = joinedRails.get(h) || joinedRails.set(h, new Map()).get(h)!, was = variants.get(key);
  if (was) return was;
  const pts = h.pts.slice();
  if (from && distKm(from, pts[0]) <= 0.005) pts[0] = from;
  if (to && distKm(to, pts[pts.length - 1]) <= 0.005) pts[pts.length - 1] = to;
  const joined = { pts, cum: cumKm(pts) };
  variants.set(key, joined);
  return joined;
}
function bodyPlace(v: KanteVehicleHop, f: number, lenM: number, prev?: KanteVehicleHop | null, backM = 0) {
  backM += stopInset(v, f, lenM);
  const half = lenM / 2000, rail = railish(v), road = onRoad(v);
  const ns = adjPath(v.onward?.way, 0), bs = adjPath(prev?.way?.path ? prev.way : v.behind, 1);
  const start = cabMark(v, ll(v.from)), end = cabMark(v, ll(v.to));
  const next = ns ? joinMarks(hopLine(ns, road), end) : null, behind = bs ? joinMarks(hopLine(bs, road), null, start) : null;
  const place = (h: HopLine, hs: string, km: number, onward: HopLine | null, os: string, prevLine: HopLine | null, ps: string, keepStart = false) => {
    let c = km - backM / 1000;
    if (!rail && !prevLine && !keepStart) c = half + ease(c - half, half);
    if (!rail && !onward && !v.goesOn) { const e = Math.max(half, lineEnd(h) - half); c = e - ease(e - c, half); }
    return { h, hs, c, half, next: onward, ns: os, behind: prevLine, bs: ps };
  };
  for (const x of [next, behind]) if (x) (x as LaidLine).drawn = true;
  if (standingAt(v)) return next ? place(next, ns, 0, null, '', behind, bs) : behind ? place(behind, bs, lineEnd(behind), null, '', null, '', true) : null;
  const [a, b] = spanOf(v.way);
  const h = v.way?.path ? joinMarks(hopLine(v.way.path, road), a === 0 ? start : null, b === 1 ? end : null) : null;
  if (!h) return null;
  (h as LaidLine).drawn = true;
  return place(h, v.way!.path!, (b > a ? (clamp01(f) - a) / (b - a) : 0) * lineEnd(h), b >= 1 ? next : null, b >= 1 ? ns : '', behind, bs);
}

function tunnelsOf(path: string, road: boolean): WayTunnels | null {
  if (road) { const h = refinedLines.get(path); return h?.tunnel ? { cum: h.cum, tunnel: h.tunnel, pts: h.pts } : null; }
  if (!tunneler) return null;
  let t = railTunnelLines.get(path);
  if (t === undefined || staleTunnels.has(path)) {
    const raw = decodePolyline(path), got = raw.length > 1 ? tunneler(raw, path) : null;
    if (got === 'pending') return t || null;
    staleTunnels.delete(path);
    const along = got ? cumKm(raw) : [];
    t = got && { ...got, pts: Array.from(got.cum, (km) => pointAtKm(raw, along, km)) };
    if (railTunnelLines.size > 3000) railTunnelLines.clear();
    railTunnelLines.set(path, t);
  }
  return t;
}
function alongBody<R>(v: KanteVehicleHop, f: number, lenM: number, prev: KanteVehicleHop | null | undefined, backM: number, ms: number[],
  none: R, at: (t: WayTunnels, km: number, road: boolean) => R): R[] {
  const b = bodyPlace(v, f, lenM, prev, backM), road = onRoad(v);
  if (!b) return ms.map(() => none);
  const total = lineEnd(b.h);
  return ms.map((m) => {
    let km = b.c - b.half + m / 1000, path = b.hs;
    if (km < 0 && b.behind) { km += lineEnd(b.behind); path = b.bs; } else if (km > total && b.next) { km -= total; path = b.ns; }
    const t = path ? tunnelsOf(path, road) : null;
    return t ? at(t, km, road) : none;
  });
}

function glide(shown: number | null | undefined, target: number, rate: number, dt: number, jump?: number): number {
  if (shown == null || !Number.isFinite(shown)) return target;
  const err = target - shown, r = Math.max(0, rate);
  if (err > (jump ?? JUMP_S * r)) return target;
  if (dt <= 0) return shown;
  return shown + Math.min(r > 0 ? 2 * r : Math.abs(err) / GLIDE_S, Math.max(0, r + err / GLIDE_S)) * Math.min(dt, 1);
}

function hopAt<V extends KanteVehicleHop>(v: V, tNow: number): V {
  const o = v.onward, standing = standingAt(v);
  if (!o || (!standing && tNow < v.arr)) return v;
  const stop = standing ? v.from : v.to, behind = v.way?.path ? v.way : undefined;
  if (tNow < o.dep) return standing ? v : { ...v, from: stop, to: stop, dep: o.dep, point: behind ? coord(hopPointAt(v, 1)) : stop, frac: null, t: null, way: undefined, behind };
  return { ...v, from: stop, to: o.to, nextSeq: o.nextSeq, dep: o.dep, arr: o.arr, frac: null, t: null, way: o.way, point: undefined, onward: undefined, goesOn: true, behind: standing ? v.behind : behind };
}

const progress = (x: KanteVehicleHop, f: number) => (x.nextSeq ?? 0) - (standingAt(x) ? 0 : 0.5 * (1 - f));
function showVehicle<V extends KanteVehicleHop>(s: KanteShownVehicle<V> | null | undefined, answer: V, tNow: number, ms: number): KanteShownVehicle<V> {
  const dt = s ? Math.min(1, Math.max(0, (ms - s.at) / 1000)) : 0, v = hopAt(answer, tNow);
  const share = (x: V, t: number) => wayShare(x.way?.motion, x.arr - x.dep, hopFrac(x, t));
  const rate = (x: V) => Math.max(0, share(x, tNow + 1) - share(x, tNow));
  const pace = (x: V) => 1 / Math.max(x.arr - x.dep, wayLenM(x) / 25, 1);
  const sameHop = (a: V, b: V) => a.nextSeq === b.nextSeq && sameCoord(a.from, b.from) && sameCoord(a.to, b.to);
  let rec = v, goal = 0, goalRate = 0, from = s ? s.f : 0, speed = s?.v || 0, jumped = !s;
  if (s) {
    if (sameHop(s.rec, v)) {
      if (!standingAt(v)) { goal = share(v, tNow); goalRate = rate(v); }
      if (s.rec.way?.path && v.way?.path !== s.rec.way.path && wayLeft(s.rec, s.f) > 0.4) rec = keepWay(v, s.rec);
    } else if (!standingAt(s.rec) && s.f < 1 && (standingAt(v) ? s.rec.nextSeq === v.nextSeq : sameCoord(s.rec.to, v.from))) { rec = s.rec; goal = 1; }
    else if (!standingAt(v) && (standingAt(s.rec) || s.f >= 1) && sameCoord(s.rec.to, v.from)) { from = 0; goal = share(v, tNow); goalRate = rate(v); }
    else if (standingAt(v) && !standingAt(s.rec) && sameCoord(s.rec.from, v.from)) { rec = s.rec; goal = s.f; }
    else jumped = true;
    if (progress(rec, jumped ? (standingAt(rec) ? 0 : share(rec, tNow)) : goal) < progress(s.rec, s.f) - 1e-9) {
      rec = s.rec; from = s.f; goal = s.f; goalRate = 0; jumped = false;
    }
  }
  let f: number;
  if (standingAt(rec)) { f = 0; speed = 0; } else {
    const len = wayLenM(rec);
    if (jumped) { f = share(rec, tNow); speed = rate(rec) * len; } else {
      const at = from * len, r = goalRate * len, err = goal * len - at;
      if (err > JUMP_S * Math.max(r, pace(rec) * len)) { f = goal; speed = r; } else {
        const cap = Math.max(2 * r, 2 * pace(rec) * len, 1);
        const want = Math.min(err >= 0 ? Math.min(cap, Math.max(r + err / GLIDE_S, Math.sqrt(2 * SHOWN_BRAKE * err))) : Math.max(0, r + err / GLIDE_S), Math.sqrt(2 * SHOWN_BRAKE * Math.max(0, len - at)));
        speed = Math.max(0, speed + Math.max(-SHOWN_ACCEL * dt, Math.min(SHOWN_ACCEL * dt, want - speed)));
        let m = at + speed * dt;
        if (m >= len - 0.02) { m = len; speed = 0; }
        f = len > 0 ? m / len : 1;
      }
    }
  }
  f = clamp01(f);
  const prev = !s ? null : s.rec === rec || sameHop(s.rec, rec) ? s.prev
    : sameCoord(s.rec.to, rec.from) && !standingAt(s.rec) ? s.rec : standingAt(s.rec) && sameCoord(s.rec.from, rec.from) ? s.prev : null;
  return { rec, f, at: ms, ll: standingAt(rec) ? standPoint(rec, prev) : pointAtShare(rec, f), prev, v: speed };
}

function wayLenM(v: KanteVehicleHop): number {
  if (v.way?.motion?.lenM && v.way.motion.lenM > 0) return v.way.motion.lenM;
  const h = v.way?.path ? hopLine(v.way.path, onRoad(v)) : null;
  if (h) { const [a, b] = spanOf(v.way); return (lineEnd(h) * 1000) / Math.max(1e-6, b - a); }
  return Math.max(1, distKm(ll(v.from), ll(v.to)) * 1000);
}
function wayLeft(v: KanteVehicleHop, f: number): number {
  const h = v.way?.path ? hopLine(v.way.path, onRoad(v)) : null;
  if (!h) return 0;
  const [a, b] = spanOf(v.way);
  return f < a ? 0 : b >= 1 ? Infinity : b > a ? ((b - f) / (b - a)) * lineEnd(h) : 0;
}
function keepWay<V extends KanteVehicleHop>(v: V, was: V): V {
  const k = kept.get(v);
  if (k && k.was === was) return k.v as V;
  const out = { ...v, way: v.way && was.way ? { ...v.way, path: was.way.path, span: was.way.span } : was.way };
  kept.set(v, { was, v: out });
  return out;
}
function standPoint(v: KanteVehicleHop, prev: KanteVehicleHop | null | undefined): LngLat {
  if (onRoad(v)) {
    const ns = adjPath(v.onward?.way, 0), next = ns ? hopLine(ns, true) : null;
    if (next) return next.pts[0];
    const bs = adjPath(prev?.way?.path ? prev.way : v.behind, 1), behind = bs ? hopLine(bs, true) : null;
    if (behind) return behind.pts[behind.pts.length - 1];
  }
  return ll(v.point || v.from);
}
function padBbox(b: KanteBbox, share: number): KanteBbox {
  let [w, s, e, n] = b;
  const dx = (e - w) * share, dy = (n - s) * share;
  w -= dx; e += dx; s -= dy; n += dy;
  for (let k = 0; k < 20 && distKm([w, s], [e, n]) > MAX_BBOX_KM * 0.95; k++) {
    const cx = (w + e) / 2, cy = (s + n) / 2;
    w = cx - (cx - w) * 0.8; e = cx + (e - cx) * 0.8; s = cy - (cy - s) * 0.8; n = cy + (n - cy) * 0.8;
  }
  return [w, s, e, n];
}

export const KANTE_LIVE = {
  MAX_BBOX_KM, liveInfoOf, isLive, liveArr, liveDep, depMeasured, nextCall, advance, rideKm, liveText,
  runOrWait, journeyLike, hopFrac, hopPointAt, pointAtShare, stopInset, hopAt, wayShare, glide, showVehicle,
  relayLines, wayLenM, isLaid, decodePolyline, padBbox,
  vehicleAt: (v: KanteVehicleHop, tNow: number): LngLat => hopPointAt(v, hopFrac(v, tNow)),
  bodyAt: (v: KanteVehicleHop, f: number, lenM: number, prev?: KanteVehicleHop | null, backM = 0): LngLat[] | null => {
    const b = bodyPlace(v, f, lenM, prev, backM);
    return b && stretch(b.h, b.c - b.half, b.c + b.half, b.next, b.behind);
  },
  setTramMarks: (find: TramMark | null) => { stopMark = find; },
  setLineRefiner: (f: LineRefiner | null) => { refiner = f; refinedLines.clear(); },
  setTunneler: (f: Tunneler | null) => { tunneler = f; railTunnelLines.clear(); staleTunnels.clear(); },
  linesCame: () => { linesVersion++; for (const [k, t] of railTunnelLines) if (!t) railTunnelLines.delete(k); else if (!t.complete) staleTunnels.add(k); },
  layBudget: (ms: number): boolean => { layUntil = performance.now() + ms; const left = layLeft; layLeft = false; return left; },
  bodyTunnels: (v: KanteVehicleHop, f: number, lenM: number, prev: KanteVehicleHop | null | undefined, backM: number, mids: number[]): boolean[] =>
    alongBody(v, f, lenM, prev, backM, mids, false, (t, km) => {
      let lo = 0, hi = t.cum.length - 1;
      while (lo < hi) { const mid = (lo + hi) >> 1; if (t.cum[mid] < km) lo = mid + 1; else hi = mid; }
      return t.tunnel[lo] === 1;
    }),
  bodyDepths: (v: KanteVehicleHop, f: number, lenM: number, prev: KanteVehicleHop | null | undefined, backM: number, ms: number[]): (TunnelSpot | null)[] =>
    alongBody<TunnelSpot | null>(v, f, lenM, prev, backM, ms, null, (t, km, road) => { const s = tunnelSpot(t.pts, t.cum, t.tunnel, km); if (s && road) s.road = true; return s; }),
  vehicleLeftMeasured: (v: KanteVehicleSeen | null | undefined) => !!v?.from && !!v.to && !sameCoord(v.from, v.to) && v.nextSeq != null && depMeasured(v.info || liveInfoOf(v), v.nextSeq - 1),
  bboxContains: (o: KanteBbox | null | undefined, i: KanteBbox) => !!o && i[0] >= o[0] && i[1] >= o[1] && i[2] <= o[2] && i[3] <= o[3],
  bboxOk: (b: KanteBbox) => distKm([b[0], b[1]], [b[2], b[3]]) <= MAX_BBOX_KM,
  bboxOf: (b: KanteBbox): BBox => ({ $typeName: 'kante.v1.BBox', southWest: coord([b[0], b[1]]), northEast: coord([b[2], b[3]]) }),
};
