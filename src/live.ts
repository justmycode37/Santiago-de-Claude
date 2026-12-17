import { clamp, cumKm, distKm, lerpLL, pointAtKm, segAt } from './geo.ts';
import { HOP_PRECISION, decodePath } from './polyline.ts';
import { tunnelSpot, type TunnelSpot } from './tunnel-depth.ts';
import { Basis, LiveState, Mode, ObservedKind, PositionState, coord, ll, sameCoord, type BBox, type HopWay, type Line, type LiveInfo, type Motion, type Position,
  type StopCall, type Vehicle } from './kante-api.ts';

export interface KanteAdvancedPosition extends Omit<Position, 'dep' | 'arr'> { dep?: number | null; arr?: number | null; stepped?: boolean }
export interface KanteJourneyLike { category: string; number: string; operator: string; name: string }
export type KanteVehicleHop = Pick<Vehicle, 'dep' | 'arr'> & Partial<Pick<Vehicle, 'from' | 'to' | 'way' | 'point' | 'nextSeq' | 'onward' | 'behind'>>
  & { line?: Partial<Line>; frac?: number | null; t?: number | null; goesOn?: boolean };
export interface KanteRunOrWait { text: string; level: 'late' | 'tight' | 'ok' }
export interface KanteShownVehicle<V extends KanteVehicleHop = KanteVehicleHop> { rec: V; f: number; at: number; ll: LngLat; v?: number; prev?: V | null }
type HopLine = { pts: LngLat[]; cum: number[]; complete?: boolean; drawn?: boolean; version?: number; tunnel?: Uint8Array | null };
type LineRefiner = (pts: LngLat[], path: string) => { pts: LngLat[]; cum: number[]; complete: boolean; tunnel?: Uint8Array | null } | null | 'pending';
type Tunneler = (pts: LngLat[], path: string) => { cum: ArrayLike<number>; tunnel: Uint8Array; complete: boolean } | null | 'pending';
type WayTunnels = { cum: ArrayLike<number>; tunnel: Uint8Array; pts: ArrayLike<LngLat> };
const MAX_BBOX_KM = 120, GLIDE_S = 3, JUMP_S = 60, SHOWN_ACCEL = 2, SHOWN_BRAKE = 1.2;
const ROAD_MODES = new Set([Mode.BUS, Mode.ON_DEMAND]), RAIL_MODES = new Set([Mode.RAIL, Mode.TRAM, Mode.METRO, Mode.FUNICULAR, Mode.RACK]);
const hopLines = new Map<string, HopLine>(), refinedLines = new Map<string, HopLine>(), staleTunnels = new Set<string>();
const railTunnelLines = new Map<string, (WayTunnels & { complete: boolean }) | null>();
const joinedRails = new WeakMap<HopLine, Map<string, HopLine>>(), kept = new WeakMap<object, { was: object; v: KanteVehicleHop }>();
let refiner: LineRefiner | null = null, tunneler: Tunneler | null = null, stopMark: ((quay: LngLat, name: string) => LngLat | null) | null = null;
let linesVersion = 0, layUntil = Infinity, layLeft = false;
const liveInfoOf = (x: { liveInfo?: LiveInfo | null } | null | undefined): LiveInfo | null => x?.liveInfo || null;
const isLive = (info: LiveInfo | null | undefined) => !!info && (info.state === LiveState.OBSERVED || info.state === LiveState.PREDICTED);
const liveArr = (c: StopCall | null | undefined) => (c ? c.arr ?? c.dep ?? null : null), liveDep = (c: StopCall | null | undefined) => (c ? c.dep ?? c.arr ?? null : null);
const clamp01 = (x: number | null | undefined) => (x && x > 0 ? Math.min(1, x) : 0), standingAt = (v: KanteVehicleHop) => sameCoord(v.from, v.to);
const depMeasured = (info: LiveInfo | null | undefined, seq: number | null | undefined) =>
  !!info && seq != null && info.observedSeq === seq && (info.observedKind === ObservedKind.DEP || info.observedKind === ObservedKind.ARR_AND_DEP);
const nextCall = (calls: StopCall[] | null | undefined, seq: number) => (calls || []).filter((c) => c && c.seq > seq && !c.skipped).sort((x, y) => x.seq - y.seq)[0] || null;
const hasMode = (v: KanteVehicleHop, s: Set<Mode>) => v.line?.mode != null && s.has(v.line.mode), onRoad = (v: KanteVehicleHop) => hasMode(v, ROAD_MODES);
const spanOf = (w: HopWay | null | undefined): [number, number] => (w?.span ? [w.span.start, w.span.end] : [0, 1]);
const wayLine = (v: KanteVehicleHop) => (v.way?.path ? hopLine(v.way.path, onRoad(v)) : null);
const adjPaths = (v: KanteVehicleHop, prev?: KanteVehicleHop | null): [string, string] =>
  [v.onward?.way?.path && spanOf(v.onward.way)[0] <= 0 ? v.onward.way.path : '', ((w) => (w?.path && spanOf(w)[1] >= 1 ? w.path : ''))(prev?.way?.path ? prev.way : v.behind)];
const decodePolyline = (s: string) => decodePath(s, HOP_PRECISION), lineEnd = (line: HopLine) => line.cum[line.cum.length - 1];
const ease = (x: number, half: number) => (half <= 0 ? Math.max(0, x) : (3 * x) / half > 30 ? x : (half / 3) * Math.log1p(Math.exp((3 * x) / half)));
function putCapped<K, V>(m: Map<K, V>, k: K, v: V, max = 3000): V {
  if (m.size > max) m.clear();
  return m.set(k, v).get(k)!;
}
function hopLine(s: string, refine?: boolean): HopLine | null {
  const useRef = !!(refine && refiner), cache = useRef ? refinedLines : hopLines;
  if (cache.has(s)) return cache.get(s)!;
  const raw = useRef && performance.now() > layUntil ? null : decodePolyline(s), laid = raw && raw.length >= 2 && useRef ? refiner!(raw, s) : null;
  if (!raw || laid === 'pending') return (layLeft = true) && hopLine(s, false);
  return raw.length < 2 ? null : putCapped(cache, s,
    { pts: laid?.pts || raw, cum: laid?.cum || cumKm(raw), complete: laid ? laid.complete : true, version: linesVersion, tunnel: laid?.tunnel });
}
const hopFrac = (v: KanteVehicleHop, tNow: number, span = v.arr - v.dep) =>
  clamp01(v.frac != null && v.t != null ? Number(v.frac) + (span > 0 ? (tNow - v.t) / span : 0) : span > 0 ? (tNow - v.dep) / span : tNow >= v.arr ? 1 : 0);
function wayShare(m: Motion | null | undefined, t: number, f: number): number {
  const u = clamp01(f), { accel: a = 0, brake: b = 0, cruise: v = 0, lenM: len = 0 } = m || {}, tau = u * t, t1 = v / a, t3 = v / b;
  return !(len > 0) || t <= 0 || !(a > 0) || !(b > 0) ? u
    : clamp01((tau < t1 ? 0.5 * a * tau * tau : tau < t - t3 ? 0.5 * v * t1 + v * (tau - t1) : len - 0.5 * b * (t - tau) ** 2) / len);
}
const pointAtShare = (v: KanteVehicleHop, f: number): LngLat => ((h, [a, b], u) =>
  h ? pointAtKm(h.pts, h.cum, clamp01(b > a ? (u - a) / (b - a) : 0) * lineEnd(h)) : v.point && standingAt(v) ? ll(v.point) : lerpLL(ll(v.from), ll(v.to), u)
)(wayLine(v), spanOf(v.way), clamp01(f));
const hopPointAt = (v: KanteVehicleHop, f: number): LngLat => pointAtShare(v, wayShare(v.way?.motion, v.arr - v.dep, f));
const pointOn = (h: HopLine, km: number, t = lineEnd(h), n = h.pts.length, end = km >= t && t > 0, p = h.pts[end ? n - 2 : 0], q = h.pts[end ? n - 1 : 1]): LngLat =>
  km > 0 && km < t ? pointAtKm(h.pts, h.cum, km) : lerpLL(p, q, (end ? km - t : km) / (distKm(p, q) || 1e-9) + (end ? 1 : 0));
function stretch(h: HopLine, a: number, b: number, next: HopLine | null, before: HopLine | null = null): LngLat[] {
  const total = lineEnd(h), out: LngLat[] = [];
  if (b < 0 && before) return stretch(before, lineEnd(before) + a, lineEnd(before) + b, h);
  if (a > total && next) return stretch(next, a - total, b - total, null, h);
  const span = (line: HopLine, from: number, to: number, end?: LngLat) => {
    for (let k = segAt(line.cum, from); k < line.pts.length - 1 && line.cum[k] < to; k++) if (line.cum[k] > from) out.push(line.pts[k]);
    if (end) out.push(end);
  };
  out.push(a < 0 && before ? pointOn(before, lineEnd(before) + a) : pointOn(h, a));
  if (a < 0 && before) span(before, lineEnd(before) + a, Infinity, h.pts[0]);
  span(h, a, b, b > total && next ? h.pts[h.pts.length - 1] : pointOn(h, b));
  if (b > total && next) span(next, 0, b - total, pointOn(next, b - total));
  return out;
}
export function oneAtATime<T>(run: (arg: T, id: number) => Promise<void>, wanted: (id: number) => boolean) {
  let busy = false, busyId = 0, next: [T, number] | null = null;
  return async function call(arg: T, id: number): Promise<void> {
    if (busy) return void (id !== busyId && (next = [arg, id]));
    [busy, busyId] = [true, id];
    try { await run(arg, id); } finally {
      const n = next;
      [busy, next] = [false, null];
      if (n && wanted(n[1])) void call(n[0], n[1]);
    }
  };
}
export const tramStopMark = (marks: PlatformData['tramMarks'], p: LngLat, line: string): LngLat | null =>
  ((m) => (m ? [m[0] / 1e5, m[1] / 1e5] as LngLat : null))(marks?.[`${Math.round(p[0] * 1e5)},${Math.round(p[1] * 1e5)}`]?.[line]);
const cabMark = (v: KanteVehicleHop, quay: LngLat, m = v.line?.mode === Mode.TRAM && stopMark ? stopMark(quay, v.line.name || '') : null) =>
  (m && distKm(m, quay) <= 0.005 ? m : null);
function stopInset(v: KanteVehicleHop, f: number, lenM: number) {
  if (!lenM || !stopMark || v.line?.mode !== Mode.TRAM) return 0;
  if (standingAt(v)) return cabMark(v, ll(v.to)) ? lenM / 2 : 0;
  const len = wayLenM(v), wt = (d: number, q: LngLat) => (d < 100 && cabMark(v, q) ? (1 + Math.cos((Math.PI * d) / 100)) / 2 : 0);
  return (lenM / 2) * Math.min(1, wt(f * len, ll(v.from)) + wt((1 - f) * len, ll(v.to)));
}
function joinMarks(h: HopLine | null, from?: LngLat | null, to?: LngLat | null) {
  if (!h || (!from && !to)) return h;
  const key = `${from}|${to}`, variants = joinedRails.get(h) ?? joinedRails.set(h, new Map()).get(h)!;
  return variants.get(key) ?? ((pts) => variants.set(key, { pts, cum: cumKm(pts) }).get(key)!)(
    h.pts.map((p, i, a) => (i === 0 && from && distKm(from, p) <= 0.005 ? from : i === a.length - 1 && to && distKm(to, p) <= 0.005 ? to : p)));
}
function bodyPlace(v: KanteVehicleHop, f: number, lenM: number, prev?: KanteVehicleHop | null, backM = 0) {
  const half = lenM / 2000, rail = hasMode(v, RAIL_MODES), road = onRoad(v), [ns, bs] = adjPaths(v, prev);
  const start = cabMark(v, ll(v.from)), end = cabMark(v, ll(v.to)), [a, b] = spanOf(v.way), stand = standingAt(v);
  const next = ns ? joinMarks(hopLine(ns, road), end) : null, behind = bs ? joinMarks(hopLine(bs, road), null, start) : null;
  const h = stand ? (next || behind) : v.way?.path ? joinMarks(hopLine(v.way.path, road), a === 0 ? start : null, b === 1 ? end : null) : null;
  if (!h) return null;
  const useBehind = stand && !next, hs = stand ? (next ? ns : bs) : v.way!.path!, onward = !stand && b >= 1 ? next : null, prevLine = useBehind ? null : behind;
  const km = stand ? (useBehind ? lineEnd(h) : 0) : (b > a ? (clamp01(f) - a) / (b - a) : 0) * lineEnd(h);
  for (const x of [h, next, behind]) if (x) x.drawn = true;
  let c = km - (backM + stopInset(v, f, lenM)) / 1000;
  if (!rail && !prevLine && !useBehind) c = half + ease(c - half, half);
  if (!rail && !onward && !v.goesOn) c = Math.max(half, lineEnd(h) - half) - ease(Math.max(half, lineEnd(h) - half) - c, half);
  return { h, hs, c, half, next: onward, ns: onward ? ns : '', behind: prevLine, bs: prevLine ? bs : '' };
}
function tunnelsOf(path: string, road: boolean): WayTunnels | null {
  if (road) return ((h) => (h?.tunnel ? { cum: h.cum, tunnel: h.tunnel, pts: h.pts } : null))(refinedLines.get(path));
  const t = tunneler ? railTunnelLines.get(path) : null;
  if (!tunneler || (t !== undefined && !staleTunnels.has(path))) return t ?? null;
  const raw = decodePolyline(path), got = raw.length > 1 ? tunneler(raw, path) : null;
  if (got === 'pending') return t || null;
  staleTunnels.delete(path);
  return putCapped(railTunnelLines, path, got && ((along) => ({ ...got, pts: Array.from(got.cum, (km) => pointAtKm(raw, along, km)) }))(cumKm(raw)));
}
function alongBody<R>(v: KanteVehicleHop, f: number, lenM: number, prev: KanteVehicleHop | null | undefined, backM: number, ms: number[],
  none: R, at: (t: WayTunnels, km: number, road: boolean) => R): R[] {
  const b = bodyPlace(v, f, lenM, prev, backM), road = onRoad(v), total = b ? lineEnd(b.h) : 0;
  return !b ? ms.map(() => none) : ms.map((m) => {
    const km0 = b.c - b.half + m / 1000, [km, path] = km0 < 0 && b.behind ? [km0 + lineEnd(b.behind), b.bs] : km0 > total && b.next ? [km0 - total, b.ns] : [km0, b.hs];
    return ((t) => (t ? at(t, km, road) : none))(path ? tunnelsOf(path, road) : null);
  });
}
function hopAt<V extends KanteVehicleHop>(v: V, tNow: number): V {
  const o = v.onward, stand = standingAt(v), stop = stand ? v.from : v.to, behind = v.way?.path ? v.way : undefined;
  if (!o || (!stand && tNow < v.arr)) return v;
  return tNow < o.dep ? (stand ? v : { ...v, from: stop, to: stop, dep: o.dep, point: behind ? coord(hopPointAt(v, 1)) : stop, frac: null, t: null, way: undefined, behind })
    : { ...v, from: stop, to: o.to, nextSeq: o.nextSeq, dep: o.dep, arr: o.arr, frac: null, t: null, way: o.way, point: undefined, onward: undefined, goesOn: true,
      behind: stand ? v.behind : behind };
}
const wayLenM = (v: KanteVehicleHop): number => (v.way?.motion?.lenM && v.way.motion.lenM > 0 ? v.way.motion.lenM
  : ((h, [a, b]) => (h ? (lineEnd(h) * 1000) / Math.max(1e-6, b - a) : Math.max(1, distKm(ll(v.from), ll(v.to)) * 1000)))(wayLine(v), spanOf(v.way)));
const wayLeft = (v: KanteVehicleHop, f: number, h = wayLine(v), [a, b] = spanOf(v.way)) => (!h || f < a ? 0 : b >= 1 ? Infinity : b > a ? ((b - f) / (b - a)) * lineEnd(h) : 0);
const keepWay = <V extends KanteVehicleHop>(v: V, was: V, k = kept.get(v)): V =>
  (k?.was === was ? k.v : kept.set(v, { was, v: { ...v, way: v.way && was.way ? { ...v.way, path: was.way.path, span: was.way.span } : was.way } }).get(v)!.v) as V;
const standPoint = (v: KanteVehicleHop, prev: KanteVehicleHop | null | undefined, [ns, bs] = onRoad(v) ? adjPaths(v, prev) : ['', ''],
  next = ns ? hopLine(ns, true) : null, behind = !next && bs ? hopLine(bs, true) : null): LngLat =>
  next ? next.pts[0] : behind ? behind.pts[behind.pts.length - 1] : ll(v.point || v.from);
const progress = (x: KanteVehicleHop, f: number) => (x.nextSeq ?? 0) - (standingAt(x) ? 0 : 0.5 * (1 - f));
function showVehicle<V extends KanteVehicleHop>(s: KanteShownVehicle<V> | null | undefined, answer: V, tNow: number, ms: number): KanteShownVehicle<V> {
  const dt = s ? clamp((ms - s.at) / 1000, 0, 1) : 0, v = hopAt(answer, tNow);
  const share = (x: V, t: number) => wayShare(x.way?.motion, x.arr - x.dep, hopFrac(x, t)), rate = (x: V) => Math.max(0, share(x, tNow + 1) - share(x, tNow));
  const pace = (x: V) => 1 / Math.max(x.arr - x.dep, wayLenM(x) / 25, 1), sameHop = (a: V, b: V) => a.nextSeq === b.nextSeq && sameCoord(a.from, b.from) && sameCoord(a.to, b.to);
  let rec = v, goal = 0, goalRate = 0, from = s?.f || 0, speed = s?.v || 0, jumped = !s, f = 0;
  if (s) {
    if (sameHop(s.rec, v)) {
      if (!standingAt(v)) [goal, goalRate] = [share(v, tNow), rate(v)];
      if (s.rec.way?.path && v.way?.path !== s.rec.way.path && wayLeft(s.rec, s.f) > 0.4) rec = keepWay(v, s.rec);
    } else if (!standingAt(s.rec) && s.f < 1 && (standingAt(v) ? s.rec.nextSeq === v.nextSeq : sameCoord(s.rec.to, v.from))) [rec, goal] = [s.rec, 1];
    else if (!standingAt(v) && (standingAt(s.rec) || s.f >= 1) && sameCoord(s.rec.to, v.from)) [from, goal, goalRate] = [0, share(v, tNow), rate(v)];
    else if (standingAt(v) && !standingAt(s.rec) && sameCoord(s.rec.from, v.from)) [rec, goal] = [s.rec, s.f];
    else jumped = true;
    if (progress(rec, jumped ? (standingAt(rec) ? 0 : share(rec, tNow)) : goal) < progress(s.rec, s.f) - 1e-9) [rec, from, goal, goalRate, jumped] = [s.rec, s.f, s.f, 0, false];
  }
  if (!standingAt(rec)) {
    const len = wayLenM(rec), at = from * len, r = goalRate * len, err = goal * len - at;
    if (jumped || err > JUMP_S * Math.max(r, pace(rec) * len)) [f, speed] = jumped ? [share(rec, tNow), rate(rec) * len] : [goal, r];
    else {
      const want = Math.min(err >= 0 ? Math.min(Math.max(2 * r, 2 * pace(rec) * len, 1), Math.max(r + err / GLIDE_S, Math.sqrt(2 * SHOWN_BRAKE * err)))
        : Math.max(0, r + err / GLIDE_S), Math.sqrt(2 * SHOWN_BRAKE * Math.max(0, len - at)));
      speed = Math.max(0, speed + clamp(want - speed, -SHOWN_ACCEL * dt, SHOWN_ACCEL * dt));
      const m = at + speed * dt;
      [f, speed] = m >= len - 0.02 ? [1, 0] : [len > 0 ? m / len : 1, speed];
    }
  }
  const prev = !s ? null : s.rec === rec || sameHop(s.rec, rec) ? s.prev
    : sameCoord(s.rec.to, rec.from) && !standingAt(s.rec) ? s.rec : standingAt(s.rec) && sameCoord(s.rec.from, rec.from) ? s.prev : null;
  return { rec, f: f = clamp01(f), at: ms, ll: standingAt(rec) ? standPoint(rec, prev) : pointAtShare(rec, f), prev, v: standingAt(rec) ? 0 : speed };
}
export const KANTE_LIVE = {
  MAX_BBOX_KM, liveInfoOf, isLive, liveArr, liveDep, depMeasured, nextCall, hopFrac, hopPointAt, pointAtShare, stopInset, hopAt, wayShare, showVehicle, wayLenM, decodePolyline,
  advance(pos: Position | null | undefined, calls: StopCall[] | null | undefined, tNow: number): KanteAdvancedPosition | null {
    if (!pos || pos.seq == null) return null;
    const span = (d: number | null | undefined, a: number | null | undefined) => (d != null && a != null && a > d ? a - d : null), cs = calls || [];
    if (pos.state === PositionState.BETWEEN) {
      const nx = pos.nextSeq ?? nextCall(cs, pos.seq)?.seq, by = pos.dep == null || pos.arr == null ? new Map(cs.map((c) => [c.seq, c])) : null;
      const d = by ? liveDep(by.get(pos.seq)) : pos.dep, a = by ? liveArr(by.get(nx!)) : pos.arr, g = span(d, a);
      return { ...pos, nextSeq: nx, dep: d, arr: a, frac: clamp01((Number(pos.frac) || 0) + (g ? (tNow - (pos.t ?? tNow)) / g : 0)) };
    }
    const leave = pos.dep ?? liveDep(cs.find((c) => c.seq === pos.seq)), nc = pos.state === PositionState.AT ? nextCall(cs, pos.seq) : null, a = liveArr(nc), g = span(leave, a);
    return nc && g && tNow > leave! ? { ...pos, state: PositionState.BETWEEN, nextSeq: nc.seq, dep: leave, arr: a, frac: clamp01((tNow - leave!) / g), stepped: true } : { ...pos };
  },
  rideKm(p: KanteAdvancedPosition | null | undefined, seqIdx: Map<number, number> | null | undefined, kms: (number | null | undefined)[], stopIdx: number[]) {
    const place = (seq: number, k = seqIdx?.get(seq), m = k == null ? -1 : stopIdx.indexOf(k)) => (k == null || m < 0 || kms[m] == null ? null : { k, km: kms[m]! });
    const a = p && (p.state === PositionState.AT || p.state === PositionState.BETWEEN) ? place(p.seq) : null;
    const b = a && p!.state === PositionState.BETWEEN ? place(p!.nextSeq ?? p!.seq + 1) : null;
    return !a ? null : p!.state === PositionState.AT ? { km: a.km, at: a.k }
      : !b || b.k <= a.k ? null : { km: a.km + (b.km - a.km) * wayShare(p!.way?.motion, p!.dep != null && p!.arr != null ? p!.arr - p!.dep : 0, p!.frac), from: a.k, to: b.k };
  },
  liveText(info: Partial<Pick<LiveInfo, 'state' | 'inaccurate' | 'congestion'>> | null | undefined,
    ctx?: { basis?: Basis | null; from?: string | null; leftS?: number | null; observedAt?: string | null } | null, detailed = true) {
    const c = ctx || {}, st = info?.state || LiveState.TIMETABLE, stale = st === LiveState.STALE, tt = st === LiveState.TIMETABLE || c.basis === Basis.TIMETABLE;
    const obs = c.leftS != null && c.from ? `Left ${c.from} ${c.leftS < 60 ? 'just now' : `${Math.round(c.leftS / 60)} min ago`} (measured)`
      : c.observedAt ? `Estimated from a time measured at ${c.observedAt}` : 'Estimated from a measured time';
    const main = detailed ? (stale ? 'Live data is out of date: estimated from older times' : tt ? 'Timetable only, no live data'
      : st === LiveState.OBSERVED || c.basis === Basis.OBSERVED_STOP ? obs : 'Estimated from forecasts') : stale ? 'Live updates paused' : tt ? 'Timetable only' : '';
    return { text: [main, info?.inaccurate ? (detailed ? 'the operator says this forecast is unreliable' : 'Times may vary') : '',
      info?.congestion ? (detailed ? 'in a traffic jam' : 'Traffic delays') : ''].filter(Boolean).join(' · '), dim: stale || st === LiveState.TIMETABLE };
  },
  runOrWait: (leftS: number, walkS: number): KanteRunOrWait => ((s, m) => (s < 0 ? { text: `Hurry: about ${Math.max(1, Math.round(-s / 60))} min short`, level: 'late' }
    : s < 180 ? { text: `Hurry: ${m < 1 ? 'less than 1 min' : m + ' min'} to spare`, level: 'tight' }
    : { text: `${m} min to spare`, level: 'ok' }))(leftS - walkS, Math.floor((leftS - walkS) / 60)),
  journeyLike(line: Partial<Line> | null | undefined, to?: string | null) {
    const l = line || {}, cat = String(l.category || ''), name = String(l.name || '');
    const num = cat && name.toUpperCase().startsWith(cat.toUpperCase()) ? name.slice(cat.length).trim() : name;
    return { category: cat, number: num || name, operator: l.operator || '', name, to: to || '' };
  },
  relayLines(budgetMs = Infinity): boolean {
    const t0 = performance.now();
    for (const [k, h] of refiner ? refinedLines : []) {
      if (h.complete || h.drawn || (h.version || 0) >= linesVersion) continue;
      if (performance.now() - t0 > budgetMs) return true;
      const laid = refiner!(decodePolyline(k), k);
      if (laid !== 'pending') Object.assign(h, laid ? { ...laid, version: linesVersion } : { complete: true, version: linesVersion });
    }
    return false;
  },
  isLaid: (v: KanteVehicleHop): boolean => !onRoad(v) || !refiner || [v.way?.path, v.onward?.way?.path, v.behind?.path].every((p) =>
    !p || ((h) => !!h && (h.complete || !!h.drawn || (h.version || 0) >= linesVersion))(refinedLines.get(p))),
  glide(shown: number | null | undefined, target: number, rate: number, dt: number, jump?: number): number {
    const err = shown != null && Number.isFinite(shown) ? target - shown : Infinity, r = Math.max(0, rate);
    return err > (jump ?? JUMP_S * r) ? target : dt <= 0 ? shown! : shown! + Math.min(r > 0 ? 2 * r : Math.abs(err) / GLIDE_S, Math.max(0, r + err / GLIDE_S)) * Math.min(dt, 1);
  },
  padBbox(b: KanteBbox, share: number): KanteBbox {
    let [w, s, e, n] = [b[0] - (b[2] - b[0]) * share, b[1] - (b[3] - b[1]) * share, b[2] + (b[2] - b[0]) * share, b[3] + (b[3] - b[1]) * share];
    for (let k = 0; k < 20 && distKm([w, s], [e, n]) > MAX_BBOX_KM * 0.95; k++)
      [w, s, e, n] = [(w + e) / 2 - (e - w) * 0.4, (s + n) / 2 - (n - s) * 0.4, (w + e) / 2 + (e - w) * 0.4, (s + n) / 2 + (n - s) * 0.4];
    return [w, s, e, n];
  },
  vehicleAt: (v: KanteVehicleHop, tNow: number): LngLat => hopPointAt(v, hopFrac(v, tNow)),
  bodyAt: (v: KanteVehicleHop, f: number, lenM: number, prev?: KanteVehicleHop | null, backM = 0): LngLat[] | null =>
    ((b) => b && stretch(b.h, b.c - b.half, b.c + b.half, b.next, b.behind))(bodyPlace(v, f, lenM, prev, backM)),
  setTramMarks: (find: ((quay: LngLat, name: string) => LngLat | null) | null) => { stopMark = find; },
  setLineRefiner(f: LineRefiner | null) {
    refiner = f;
    refinedLines.clear();
  },
  setTunneler(f: Tunneler | null) {
    tunneler = f;
    for (const s of [railTunnelLines, staleTunnels]) s.clear();
  },
  linesCame() {
    linesVersion++;
    for (const [k, t] of railTunnelLines) t ? !t.complete && staleTunnels.add(k) : railTunnelLines.delete(k);
  },
  layBudget(ms: number): boolean {
    const left = layLeft;
    [layUntil, layLeft] = [performance.now() + ms, false];
    return left;
  },
  bodyTunnels: (v: KanteVehicleHop, f: number, lenM: number, prev: KanteVehicleHop | null | undefined, backM: number, mids: number[]): boolean[] =>
    alongBody(v, f, lenM, prev, backM, mids, false, (t, km) => t.tunnel[km <= t.cum[0] ? 0 : segAt(t.cum, km)] === 1),
  bodyDepths: (v: KanteVehicleHop, f: number, lenM: number, prev: KanteVehicleHop | null | undefined, backM: number, ms: number[]): (TunnelSpot | null)[] =>
    alongBody<TunnelSpot | null>(v, f, lenM, prev, backM, ms, null, (t, km, road) =>
      ((s) => (s && road ? Object.assign(s, { road: true }) : s))(tunnelSpot(t.pts, t.cum, t.tunnel, km))),
  vehicleLeftMeasured: (v: (Partial<Pick<Vehicle, 'from' | 'to' | 'nextSeq'>> & { liveInfo?: LiveInfo | null; info?: LiveInfo | null }) | null | undefined) =>
    !!v?.from && !!v.to && !sameCoord(v.from, v.to) && v.nextSeq != null && depMeasured(v.info || liveInfoOf(v), v.nextSeq - 1),
  bboxContains: (o: KanteBbox | null | undefined, i: KanteBbox) => !!o && i[0] >= o[0] && i[1] >= o[1] && i[2] <= o[2] && i[3] <= o[3],
  bboxOk: (b: KanteBbox) => distKm([b[0], b[1]], [b[2], b[3]]) <= MAX_BBOX_KM,
  bboxOf: (b: KanteBbox): BBox => ({ $typeName: 'kante.v1.BBox', southWest: coord([b[0], b[1]]), northEast: coord([b[2], b[3]]) }),
};
