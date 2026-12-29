import { clamp, cumKm, distKm, distM, kxAt, lerpLL, M_PER_DEG, pointAtKm, projectOnto, segAt } from './geo.ts';
import { shownCategory } from './line-colors.ts';
import { tunnelSpot, type TunnelSpot } from './bridge-decks.ts';
import {
  Basis,
  HOP_PRECISION,
  LiveState,
  Mode,
  ObservedKind,
  PositionState,
  coord,
  decodePath,
  ll,
  lls,
  sameCoord,
  type BBox,
  type Coord,
  type HopWay,
  type Line,
  type LiveInfo,
  type Motion,
  type Position,
  type StopCall,
  type Trip,
  type Vehicle,
} from './kante-api.ts';
export interface KanteAdvancedPosition extends Omit<Position, 'dep' | 'arr'> {
  dep?: number | null;
  arr?: number | null;
  stepped?: boolean;
}
export interface KanteJourneyLike {
  category: string;
  number: string;
  operator: string;
  name: string;
}
export interface LaidBeyond {
  start: LngLat[];
  end: LngLat[];
  before: number | null;
  after: number | null;
}
export interface LaidWay {
  pts: LngLat[];
  cum: number[];
  tunnel?: Uint8Array | null;
  sideFrom?: LngLat | null;
  sideTo?: LngLat | null;
  beyond?: LaidBeyond | null;
  /** A number for its places, and which tracks it was laid on: later ones know more. */
  shape?: number;
  ver?: number;
}
export type LaidHopWay = HopWay & { laid?: LaidWay | null };
export type LaidOnward = Omit<NonNullable<Vehicle['onward']>, 'way'> & { way?: LaidHopWay };
export type KanteVehicleHop = Pick<Vehicle, 'dep' | 'arr'> &
  Partial<Pick<Vehicle, 'from' | 'to' | 'point' | 'nextSeq'>> & {
    way?: LaidHopWay;
    behind?: LaidHopWay;
    onward?: LaidOnward;
    laidPoint?: LngLat | null;
    line?: Partial<Line>;
    frac?: number | null;
    t?: number | null;
    goesOn?: boolean;
  };
export interface KanteRunOrWait {
  text: string;
  level: 'late' | 'tight' | 'ok';
}
export interface KanteShownVehicle<V extends KanteVehicleHop = KanteVehicleHop> {
  rec: V;
  f: number;
  at: number;
  ll: LngLat;
  v?: number;
  prev?: V | null;
  change?: number | null;
  strength?: number;
}
type HopLine = {
  pts: LngLat[];
  cum: number[];
  complete?: boolean;
  drawn?: boolean;
  version?: number;
  tunnel?: Uint8Array | null;
};
type LineRefiner = (
  pts: LngLat[],
  path: string,
) => { pts: LngLat[]; cum: number[]; complete: boolean; tunnel?: Uint8Array | null } | null | 'pending';
type Tunneler = (
  pts: LngLat[],
  path: string,
) => { cum: ArrayLike<number>; tunnel: Uint8Array; complete: boolean } | null | 'pending';
type WayTunnels = { cum: ArrayLike<number>; tunnel: Uint8Array; pts: ArrayLike<LngLat> };
const MAX_BBOX_KM = 120,
  GLIDE_S = 3,
  JUMP_S = 60,
  SHOWN_ACCEL = 2,
  SHOWN_BRAKE = 1.2,
  RAIL_FASTEST = 55.6,
  CHANGE_S = 0.6,
  BESIDE_M = 2,
  LEAP_M = 25,
  LONGEST_M = 400,
  RAIL_LED_REACH = 600;
const ROAD_MODES = new Set([Mode.BUS, Mode.ON_DEMAND]),
  RAIL_MODES = new Set([Mode.RAIL, Mode.TRAM, Mode.METRO, Mode.FUNICULAR, Mode.RACK]);
const hopLines = new Map<string, HopLine>(),
  refinedLines = new Map<string, HopLine>(),
  staleTunnels = new Set<string>();
const railTunnelLines = new Map<string, (WayTunnels & { complete: boolean }) | null>();
const laidHopLines = new WeakMap<LaidWay, HopLine>(),
  beyondHopLines = new WeakMap<LngLat[], HopLine>();
const joinedRails = new WeakMap<HopLine, Map<string, HopLine>>(),
  kept = new WeakMap<object, { was: object; v: KanteVehicleHop }>();
let refiner: LineRefiner | null = null,
  tunneler: Tunneler | null = null,
  stopMark: ((quay: LngLat, name: string) => LngLat | null) | null = null;
let linesVersion = 0,
  layUntil = Infinity,
  layLeft = false;
const liveInfoOf = (x: { liveInfo?: LiveInfo | null } | null | undefined): LiveInfo | null => x?.liveInfo || null;
const isLive = (info: LiveInfo | null | undefined) =>
  !!info && (info.state === LiveState.OBSERVED || info.state === LiveState.PREDICTED);
const liveArr = (c: StopCall | null | undefined) => (c ? (c.arr ?? c.dep ?? null) : null),
  liveDep = (c: StopCall | null | undefined) => (c ? (c.dep ?? c.arr ?? null) : null);
const clamp01 = (x: number | null | undefined) => (x && x > 0 ? Math.min(1, x) : 0),
  standingAt = (v: KanteVehicleHop) => sameCoord(v.from, v.to);
const depMeasured = (info: LiveInfo | null | undefined, seq: number | null | undefined) =>
  !!info &&
  seq != null &&
  info.observedSeq === seq &&
  (info.observedKind === ObservedKind.DEP || info.observedKind === ObservedKind.ARR_AND_DEP);
const nextCall = (calls: StopCall[] | null | undefined, seq: number) =>
  (calls || []).filter((c) => c && c.seq > seq && !c.skipped).sort((x, y) => x.seq - y.seq)[0] || null;
const hasMode = (v: KanteVehicleHop, s: Set<Mode>) => v.line?.mode != null && s.has(v.line.mode),
  onRoad = (v: KanteVehicleHop) => hasMode(v, ROAD_MODES);
const spanOf = (w: LaidHopWay | null | undefined): [number, number] => (w?.span ? [w.span.start, w.span.end] : [0, 1]);
const laidLineOf = (laid: LaidWay): HopLine =>
  laidHopLines.get(laid) ??
  laidHopLines.set(laid, { pts: laid.pts, cum: laid.cum, complete: true, tunnel: laid.tunnel ?? null }).get(laid)!;
const beyondLineOf = (pts: LngLat[]): HopLine =>
  beyondHopLines.get(pts) ?? beyondHopLines.set(pts, { pts, cum: cumKm(pts), complete: true }).get(pts)!;
const hopWayLine = (w: LaidHopWay | null | undefined, road: boolean): HopLine | null =>
  !w ? null : !road && w.laid && w.laid.pts.length >= 2 ? laidLineOf(w.laid) : w.path ? hopLine(w.path, road) : null;
const wayLine = (v: KanteVehicleHop) => hopWayLine(v.way, onRoad(v));
const adjWays = (v: KanteVehicleHop, prev?: KanteVehicleHop | null): [LaidHopWay | null, LaidHopWay | null] => [
  v.onward?.way && (v.onward.way.path || v.onward.way.laid) && spanOf(v.onward.way)[0] <= 0 ? v.onward.way : null,
  ((w) => (w && (w.path || w.laid) && spanOf(w)[1] >= 1 ? w : null))(
    prev?.way?.path || prev?.way?.laid ? prev.way : v.behind,
  ),
];
const adjPaths = (v: KanteVehicleHop, prev?: KanteVehicleHop | null): [string, string] => {
  const [n, b] = adjWays(v, prev);
  return [n?.path || '', b?.path || ''];
};
const decodePolyline = (s: string) => decodePath(s, HOP_PRECISION),
  lineEnd = (line: HopLine) => line.cum[line.cum.length - 1];
const ease = (x: number, half: number) =>
  half <= 0 ? Math.max(0, x) : (3 * x) / half > 30 ? x : (half / 3) * Math.log1p(Math.exp((3 * x) / half));
const putCapped = <K, V>(m: Map<K, V>, k: K, v: V, max = 3000): V => (m.size > max && m.clear(), m.set(k, v).get(k)!);
function hopLine(s: string, refine?: boolean): HopLine | null {
  const useRef = !!(refine && refiner),
    cache = useRef ? refinedLines : hopLines;
  if (cache.has(s)) return cache.get(s)!;
  const raw = useRef && performance.now() > layUntil ? null : decodePolyline(s),
    laid = raw && raw.length >= 2 && useRef ? refiner!(raw, s) : null;
  if (!raw || laid === 'pending') return (layLeft = true) && hopLine(s, false);
  return raw.length < 2
    ? null
    : putCapped(cache, s, {
        pts: laid?.pts || raw,
        cum: laid?.cum || cumKm(raw),
        complete: laid ? laid.complete : true,
        version: linesVersion,
        tunnel: laid?.tunnel,
      });
}
const hopFrac = (v: KanteVehicleHop, tNow: number, span = v.arr - v.dep) =>
  clamp01(
    v.frac != null && v.t != null
      ? Number(v.frac) + (span > 0 ? (tNow - v.t) / span : 0)
      : span > 0
        ? (tNow - v.dep) / span
        : tNow >= v.arr
          ? 1
          : 0,
  );
function wayShare(m: Motion | null | undefined, t: number, f: number): number {
  const u = clamp01(f),
    { accel: a = 0, brake: b = 0, cruise: v = 0, lenM: len = 0 } = m || {},
    tau = u * t,
    t1 = v / a,
    t3 = v / b;
  return !(len > 0) || t <= 0 || !(a > 0) || !(b > 0)
    ? u
    : clamp01(
        (tau < t1
          ? 0.5 * a * tau * tau
          : tau < t - t3
            ? 0.5 * v * t1 + v * (tau - t1)
            : len - 0.5 * b * (t - tau) ** 2) / len,
      );
}
const pointAtShare = (v: KanteVehicleHop, f: number): LngLat =>
  ((h, [a, b], u) =>
    h
      ? pointAtKm(h.pts, h.cum, clamp01(b > a ? (u - a) / (b - a) : 0) * lineEnd(h))
      : v.point && standingAt(v)
        ? ll(v.point)
        : lerpLL(ll(v.from), ll(v.to), u))(wayLine(v), spanOf(v.way), clamp01(f));
const hopPointAt = (v: KanteVehicleHop, f: number): LngLat =>
  pointAtShare(v, wayShare(v.way?.motion, v.arr - v.dep, f));
const pointOn = (
  h: HopLine,
  km: number,
  t = lineEnd(h),
  n = h.pts.length,
  end = km >= t && t > 0,
  p = h.pts[end ? n - 2 : 0],
  q = h.pts[end ? n - 1 : 1],
): LngLat =>
  km > 0 && km < t
    ? pointAtKm(h.pts, h.cum, km)
    : lerpLL(p, q, (end ? km - t : km) / (distKm(p, q) || 1e-9) + (end ? 1 : 0));
function stretch(h: HopLine, a: number, b: number, next: HopLine | null, before: HopLine | null = null): LngLat[] {
  const total = lineEnd(h),
    out: LngLat[] = [];
  if (b < 0 && before) return stretch(before, lineEnd(before) + a, lineEnd(before) + b, h);
  if (a > total && next) return stretch(next, a - total, b - total, null, h);
  const span = (line: HopLine, from: number, to: number, end?: LngLat) => {
    for (let k = segAt(line.cum, from); k < line.pts.length - 1 && line.cum[k] < to; k++)
      if (line.cum[k] > from) out.push(line.pts[k]);
    if (end) out.push(end);
  };
  out.push(a < 0 && before ? pointOn(before, lineEnd(before) + a) : pointOn(h, a));
  if (a < 0 && before) span(before, lineEnd(before) + a, Infinity, h.pts[0]);
  span(h, a, b, b > total && next ? h.pts.at(-1)! : pointOn(h, b));
  if (b > total && next) span(next, 0, b - total, pointOn(next, b - total));
  return out;
}
export function oneAtATime<T>(run: (arg: T, id: number) => Promise<void>, wanted: (id: number) => boolean) {
  let busy = false,
    busyId = 0,
    next: [T, number] | null = null;
  return async function call(arg: T, id: number): Promise<void> {
    if (busy) return void (id !== busyId && (next = [arg, id]));
    [busy, busyId] = [true, id];
    try {
      await run(arg, id);
    } finally {
      const n = next;
      [busy, next] = [false, null];
      if (n && wanted(n[1])) void call(n[0], n[1]);
    }
  };
}
export const tramStopMark = (marks: PlatformData['tramMarks'], p: LngLat, line: string): LngLat | null =>
  ((m) => (m ? ([m[0] / 1e5, m[1] / 1e5] as LngLat) : null))(
    marks?.[`${Math.round(p[0] * 1e5)},${Math.round(p[1] * 1e5)}`]?.[line],
  );
const cabMark = (
  v: KanteVehicleHop,
  quay: LngLat,
  m = v.line?.mode === Mode.TRAM && stopMark ? stopMark(quay, v.line.name || '') : null,
) => (m && distKm(m, quay) <= 0.005 ? m : null);
function stopInset(v: KanteVehicleHop, f: number, lenM: number) {
  if (!lenM || !stopMark || v.line?.mode !== Mode.TRAM) return 0;
  if (standingAt(v)) return cabMark(v, ll(v.to)) ? lenM / 2 : 0;
  const len = wayLenM(v),
    wt = (d: number, q: LngLat) => (d < 100 && cabMark(v, q) ? (1 + Math.cos((Math.PI * d) / 100)) / 2 : 0);
  return (lenM / 2) * Math.min(1, wt(f * len, ll(v.from)) + wt((1 - f) * len, ll(v.to)));
}
function joinMarks(h: HopLine | null, from?: LngLat | null, to?: LngLat | null) {
  if (!h || (!from && !to)) return h;
  const key = `${from}|${to}`,
    variants = joinedRails.get(h) ?? joinedRails.set(h, new Map()).get(h)!;
  return (
    variants.get(key) ??
    ((pts) => variants.set(key, { pts, cum: cumKm(pts) }).get(key)!)(
      h.pts.map((p, i, a) =>
        i === 0 && from && distKm(from, p) <= 0.005
          ? from
          : i === a.length - 1 && to && distKm(to, p) <= 0.005
            ? to
            : p,
      ),
    )
  );
}
function turnsBack(a: HopLine, b: HopLine): boolean {
  const lenA = lineEnd(a),
    lenB = lineEnd(b);
  if (lenA <= 0.03 || lenB <= 0.03) return false;
  const p = a.pts[a.pts.length - 1],
    q = pointAtKm(a.pts, a.cum, lenA - 0.03),
    r = pointAtKm(b.pts, b.cum, 0.03),
    b0 = b.pts[0],
    kx = kxAt(p[1]);
  const ux = (p[0] - q[0]) * kx,
    uy = (p[1] - q[1]) * M_PER_DEG,
    vx = (r[0] - b0[0]) * kx,
    vy = (r[1] - b0[1]) * M_PER_DEG;
  return ux * vx + uy * vy < -0.5 * Math.hypot(ux, uy) * Math.hypot(vx, vy);
}
function seamRail(line: HopLine, end: LngLat, isNext: boolean): HopLine | null {
  const own = isNext ? line.pts[0] : line.pts[line.pts.length - 1],
    off = distM(own, end);
  if (off <= 0.5) return line;
  const total = lineEnd(line),
    proj = projectOnto(line.pts, line.cum, end);
  if (
    proj &&
    proj.d < 3 &&
    proj.km > 0.0005 &&
    proj.km < total - 0.0005 &&
    Math.abs((isNext ? proj.km : total - proj.km) * 1000 - off) < 5
  ) {
    const k = segAt(line.cum, proj.km),
      at = pointAtKm(line.pts, line.cum, proj.km);
    const pts = isNext ? [at, ...line.pts.slice(k)] : [...line.pts.slice(0, k), at];
    const cum = isNext ? [0, ...line.cum.slice(k).map((c) => c - proj.km)] : [...line.cum.slice(0, k), proj.km];
    const tunnel = line.tunnel
      ? isNext
        ? Uint8Array.from([line.tunnel[k], ...line.tunnel.subarray(k)])
        : Uint8Array.from([...line.tunnel.subarray(0, k), line.tunnel[k]])
      : null;
    return { pts, cum, complete: true, tunnel };
  }
  return off < 5 ? line : null;
}
const missingTrack = (track: number | null | undefined, halfKm: number) =>
  track != null && halfKm - track / 1000 > 0.0001 ? halfKm - track / 1000 : 0;
function withinBuffer(c: number, total: number, before: number, after: number): number {
  const short = before + after;
  if (!(short > 0)) return c;
  if (short >= total)
    return before > 0 && after > 0 ? (before + total - after) / 2 : before > 0 ? before : total - after;
  const far = Math.min(3, total / short),
    mean = 1 - 1 / far,
    least = 0.75 * mean,
    n = 4 / mean - 4;
  const led = (x: number, s: number) => {
    const xx = Math.max(0, x),
      long = far * s;
    return xx >= long ? xx : s + xx * (least + ((1 - least) * (xx / long) ** n) / (n + 1));
  };
  if (before > 0 && c < far * before) return led(c, before);
  if (after > 0 && total - c < far * after) return total - led(total - c, after);
  return c;
}
function bodyPlace(v: KanteVehicleHop, f: number, lenM: number, prev?: KanteVehicleHop | null, backM = 0) {
  const half = lenM / 2000,
    rail = hasMode(v, RAIL_MODES),
    isTrain = v.line?.mode === Mode.RAIL,
    road = onRoad(v),
    [nw, bw] = adjWays(v, prev),
    ns = nw?.path || '',
    bs = bw?.path || '';
  const start = cabMark(v, ll(v.from)),
    end = cabMark(v, ll(v.to)),
    [a, b] = spanOf(v.way),
    stand = standingAt(v);
  let next = nw ? joinMarks(hopWayLine(nw, road), end) : null,
    behind = bw ? joinMarks(hopWayLine(bw, road), null, start) : null;
  const now = stand
    ? null
    : v.way && (v.way.path || v.way.laid)
      ? joinMarks(hopWayLine(v.way, road), a === 0 ? start : null, b === 1 ? end : null)
      : null;
  if (next && (stand ? behind : now) && turnsBack((stand ? behind : now)!, next)) next = null;
  if (behind && now && (a > 0 || turnsBack(behind, now))) behind = null;
  const h = stand ? next || behind : now;
  if (!h) return null;
  if (isTrain && (nw?.laid || bw?.laid || v.way?.laid)) {
    if (now && b === 1 && next) next = seamRail(next, now.pts[now.pts.length - 1], true);
    if (now && a === 0 && behind) behind = seamRail(behind, now.pts[0], false);
    if (stand && next && behind) behind = seamRail(behind, next.pts[0], false);
  }
  const useBehind = stand && !next,
    hs = stand ? (useBehind ? bs : ns) : v.way?.path || '',
    onWay = stand ? (useBehind ? bw : nw) : v.way;
  let onward = !stand && b >= 1 ? next : null,
    prevLine = useBehind ? null : behind,
    onwardBeyond = false,
    prevBeyond = false;
  if (!onward && onWay?.laid?.beyond?.end && onWay.laid.beyond.end.length >= 2) {
    onward = beyondLineOf(onWay.laid.beyond.end);
    onwardBeyond = true;
  }
  if (!prevLine && onWay?.laid?.beyond?.start && onWay.laid.beyond.start.length >= 2) {
    prevLine = beyondLineOf(onWay.laid.beyond.start);
    prevBeyond = true;
  }
  const total = lineEnd(h),
    km = stand ? (useBehind ? total : 0) : (b > a ? (clamp01(f) - a) / (b - a) : 0) * total;
  for (const x of [h, next, behind]) if (x) x.drawn = true;
  let c = km - (backM + stopInset(v, f, lenM)) / 1000;
  if (!rail && !prevLine && !useBehind) c = half + ease(c - half, half);
  if (!rail && !onward && !v.goesOn) c = Math.max(half, total - half) - ease(Math.max(half, total - half) - c, half);
  if (isTrain && (onWay?.laid?.beyond || bw?.laid?.beyond || nw?.laid?.beyond)) {
    const beyondMissing = (
      own: number | null | undefined,
      way: LaidHopWay | null | undefined,
      line: HopLine | null,
      isOther: boolean,
      further: number | null | undefined,
    ) => {
      if (!isOther || !line) return missingTrack(own, half);
      if (!way) return 0;
      const [wa, wb] = spanOf(way);
      if (wa > 0 || wb < 1) return 0;
      return missingTrack(further != null ? further + lineEnd(line) * 1000 : null, half);
    };
    c = withinBuffer(
      c,
      total,
      beyondMissing(onWay?.laid?.beyond?.before, bw, prevLine, !!prevLine && !prevBeyond, bw?.laid?.beyond?.before),
      beyondMissing(onWay?.laid?.beyond?.after, nw, onward, !!onward && !onwardBeyond, nw?.laid?.beyond?.after),
    );
  }
  return {
    h,
    hs,
    c,
    half,
    next: onward,
    ns: onward && !onwardBeyond ? ns : '',
    behind: prevLine,
    bs: prevLine && !prevBeyond ? bs : '',
  };
}
function tunnelsOf(path: string, road: boolean): WayTunnels | null {
  if (road) return ((h) => (h?.tunnel ? { cum: h.cum, tunnel: h.tunnel, pts: h.pts } : null))(refinedLines.get(path));
  const t = tunneler ? railTunnelLines.get(path) : null;
  if (!tunneler || (t !== undefined && !staleTunnels.has(path))) return t ?? null;
  const raw = decodePolyline(path),
    got = raw.length > 1 ? tunneler(raw, path) : null;
  if (got === 'pending') return t || null;
  staleTunnels.delete(path);
  return putCapped(
    railTunnelLines,
    path,
    got && ((along) => ({ ...got, pts: Array.from(got.cum, (km) => pointAtKm(raw, along, km)) }))(cumKm(raw)),
  );
}
function alongBody<R>(
  v: KanteVehicleHop,
  f: number,
  lenM: number,
  prev: KanteVehicleHop | null | undefined,
  backM: number,
  ms: number[],
  none: R,
  at: (t: WayTunnels, km: number, road: boolean) => R,
): R[] {
  const b = bodyPlace(v, f, lenM, prev, backM),
    road = onRoad(v),
    total = b ? lineEnd(b.h) : 0;
  return !b
    ? ms.map(() => none)
    : ms.map((m) => {
        const km0 = b.c - b.half + m / 1000,
          [km, path, line] =
            km0 < 0 && b.behind
              ? [km0 + lineEnd(b.behind), b.bs, b.behind]
              : km0 > total && b.next
                ? [km0 - total, b.ns, b.next]
                : [km0, b.hs, b.h];
        const t: WayTunnels | null =
          !road && line.tunnel
            ? { cum: line.cum, tunnel: line.tunnel, pts: line.pts }
            : path
              ? tunnelsOf(path, road)
              : null;
        return t ? at(t, km, road) : none;
      });
}
function hopAt<V extends KanteVehicleHop>(v: V, tNow: number): V {
  const o = v.onward,
    stand = standingAt(v),
    stop = stand ? v.from : v.to,
    behind = v.way?.path || v.way?.laid ? v.way : undefined;
  if (!o || (!stand && tNow < v.arr)) return v;
  return tNow < o.dep
    ? stand
      ? v
      : {
          ...v,
          from: stop,
          to: stop,
          dep: o.dep,
          point: behind ? coord(hopPointAt(v, 1)) : stop,
          frac: null,
          t: null,
          way: undefined,
          behind,
        }
    : {
        ...v,
        from: stop,
        to: o.to,
        nextSeq: o.nextSeq,
        dep: o.dep,
        arr: o.arr,
        frac: null,
        t: null,
        way: o.way,
        point: undefined,
        laidPoint: undefined,
        onward: undefined,
        goesOn: true,
        behind: stand ? v.behind : behind,
      };
}
const wayLenM = (v: KanteVehicleHop): number =>
  v.way?.motion?.lenM && v.way.motion.lenM > 0
    ? v.way.motion.lenM
    : ((h, [a, b]) =>
        h ? (lineEnd(h) * 1000) / Math.max(1e-6, b - a) : Math.max(1, distKm(ll(v.from), ll(v.to)) * 1000))(
        wayLine(v),
        spanOf(v.way),
      );
const drawnLenM = (w: LaidHopWay | null | undefined, road: boolean): number | null => {
  const h = hopWayLine(w, road),
    [a, b] = spanOf(w);
  return h && b > a && lineEnd(h) > 0 ? (lineEnd(h) * 1000) / (b - a) : null;
};
const wayLeft = (v: KanteVehicleHop, f: number, h = wayLine(v), [a, b] = spanOf(v.way)) =>
  !h || f < a ? 0 : b >= 1 ? Infinity : b > a ? ((b - f) / (b - a)) * lineEnd(h) : 0;
const sameSidePt = (a: LngLat | null | undefined, b: LngLat | null | undefined) =>
  (!a && !b) || (!!a && !!b && Math.abs(a[0] - b[0]) < 1e-7 && Math.abs(a[1] - b[1]) < 1e-7);
const sameSide = (a: LaidHopWay | null | undefined, b: LaidHopWay | null | undefined) =>
  sameSidePt(a?.laid?.sideFrom, b?.laid?.sideFrom) && sameSidePt(a?.laid?.sideTo, b?.laid?.sideTo);
const ledRange = (start: number, end: number, len: number) => ({
  from: start * len > RAIL_LED_REACH ? 0 : Math.min(RAIL_LED_REACH, len / 2),
  to: (1 - end) * len > RAIL_LED_REACH ? 0 : Math.min(RAIL_LED_REACH, len / 2),
});
function isLedOn<V extends KanteVehicleHop>(s: KanteShownVehicle<V>, v: V): boolean {
  const was = s.rec.way,
    nw = v.way;
  if (!was?.laid || !nw?.laid || sameSide(was, nw)) return false;
  const len = wayLenM(v),
    at = s.f * len,
    [wa, wb] = spanOf(was),
    [na, nb] = spanOf(nw);
  if ((na > wa && at - na * len <= LONGEST_M) || (nb < wb && wayLeft(v, s.f) <= 0.4)) return false;
  const x = ledRange(wa, wb, len),
    y = ledRange(na, nb, len);
  return (
    (sameSidePt(was.laid.sideFrom, nw.laid.sideFrom) || at > Math.max(x.from, y.from) + LONGEST_M / 2) &&
    (sameSidePt(was.laid.sideTo, nw.laid.sideTo) || len - at > Math.max(x.to, y.to) + LONGEST_M / 2)
  );
}
const keepWay = <V extends KanteVehicleHop>(v: V, was: V, keepAdj = false, k = kept.get(v)): V =>
  (k?.was === was && (!keepAdj || (k.v.behind === was.behind && k.v.onward?.way === was.onward?.way))
    ? k.v
    : kept
        .set(v, {
          was,
          v: {
            ...v,
            way: v.way && was.way ? { ...v.way, path: was.way.path, span: was.way.span, laid: was.way.laid } : was.way,
            ...(keepAdj
              ? {
                  behind: was.behind,
                  onward: v.onward ? { ...v.onward, way: was.onward?.way } : v.onward,
                }
              : null),
          },
        })
        .get(v)!.v) as V;
function standPoint(v: KanteVehicleHop, prev: KanteVehicleHop | null | undefined): LngLat {
  if (onRoad(v)) {
    const [ns, bs] = adjPaths(v, prev),
      next = ns ? hopLine(ns, true) : null,
      behind = !next && bs ? hopLine(bs, true) : null;
    return next ? next.pts[0] : behind ? behind.pts.at(-1)! : ll(v.point || v.from);
  }
  const behind = v.behind && spanOf(v.behind)[1] >= 1 ? v.behind.laid : null;
  if (behind && behind.pts.length >= 2) return behind.pts[behind.pts.length - 1];
  const onward = v.onward?.way && spanOf(v.onward.way)[0] <= 0 ? v.onward.way.laid : null;
  if (onward && onward.pts.length >= 2) return onward.pts[0];
  if (v.laidPoint) return v.laidPoint;
  return ll(v.point || v.from);
}
const progress = (x: KanteVehicleHop, f: number) => (x.nextSeq ?? 0) - (standingAt(x) ? 0 : 0.5 * (1 - f));
const isStation = (a: Coord | undefined, b: Coord | undefined) => !!a && !!b && distM(ll(a), ll(b)) < 1000;
const sameHop = (a: KanteVehicleHop, b: KanteVehicleHop) =>
  a.nextSeq === b.nextSeq &&
  standingAt(a) === standingAt(b) &&
  ((sameCoord(a.from, b.from) && sameCoord(a.to, b.to)) ||
    (a.line?.mode === Mode.RAIL && isStation(a.from, b.from) && isStation(a.to, b.to)));
const followsHop = (b: KanteVehicleHop, a: KanteVehicleHop) =>
  sameCoord(a.to, b.from) ||
  (a.line?.mode === Mode.RAIL &&
    (a.nextSeq ?? 0) + (standingAt(b) ? 0 : 1) === (b.nextSeq ?? 0) &&
    isStation(a.to, b.from));
function nextVehicle<V extends KanteVehicleHop>(
  s: KanteShownVehicle<V> | null | undefined,
  answer: V,
  tNow: number,
  ms: number,
  dt: number,
  isWatched: boolean,
  leaps = true,
): { shown: KanteShownVehicle<V>; off: number } {
  const v = hopAt(answer, tNow),
    isRail = v.line?.mode === Mode.RAIL;
  const share = (x: V, t: number) => wayShare(x.way?.motion, x.arr - x.dep, hopFrac(x, t)),
    rate = (x: V) => Math.max(0, share(x, tNow + 1) - share(x, tNow)),
    pace = (x: V) => 1 / Math.max(x.arr - x.dep, wayLenM(x) / 25, 1);
  let rec = v,
    goal = 0,
    goalRate = 0,
    from = s?.f || 0,
    speed = s?.v || 0,
    jumped = !s,
    f = 0;
  if (s) {
    if (sameHop(s.rec, v)) {
      if (!standingAt(v)) [goal, goalRate] = [share(v, tNow), rate(v)];
      const wasW = s.rec.way,
        newW = v.way,
        newlyLaid = !wasW?.laid && !!newW?.laid,
        sameWay =
          !!wasW?.laid &&
          !!newW &&
          wasW.path === newW.path &&
          spanOf(wasW)[0] === spanOf(newW)[0] &&
          spanOf(wasW)[1] === spanOf(newW)[1],
        // the same way, not laid any more (the map is flat again) or laid on tracks that were not there before: at once, not only with the next hop
        relaid =
          sameWay &&
          (!newW.laid || ((newW.laid.ver ?? 0) > (wasW.laid!.ver ?? 0) && newW.laid.shape !== wasW.laid!.shape)),
        sameLaid = sameWay && !relaid && sameSide(wasW, newW);
      if (sameLaid) {
        rec = keepWay(v, s.rec, false);
      } else if (
        !newlyLaid &&
        !relaid &&
        (wasW?.path || wasW?.laid) &&
        (newW?.path !== wasW?.path || newW?.laid !== wasW?.laid) &&
        (s.f < 1 || spanOf(newW)[1] < 1) &&
        wayLeft(s.rec, s.f) > 0.4 &&
        !isLedOn(s, v)
      ) {
        rec = keepWay(v, s.rec, isRail && !sameSide(wasW, newW));
      } else if (isRail && !standingAt(v) && (newW?.path !== wasW?.path || newW?.laid !== wasW?.laid)) {
        const a = drawnLenM(wasW, false),
          b = drawnLenM(newW, false);
        if (a && b && Math.abs(a / b - 1) > 1e-6) {
          const k = a / b,
            cands = [s.f, clamp01(s.f * k), clamp01(1 - (1 - s.f) * k)];
          from = cands.reduce((best, c) =>
            distM(pointAtShare(v, c), s.ll) < distM(pointAtShare(v, best), s.ll) ? c : best,
          );
        }
      }
    } else if (standingAt(v) && !standingAt(s.rec) && s.f >= 1 && s.rec.nextSeq === v.nextSeq) {
      // arrived at stop
    } else if (!standingAt(s.rec) && s.f < 1 && (standingAt(v) ? s.rec.nextSeq === v.nextSeq : followsHop(v, s.rec)))
      [rec, goal] = [s.rec, 1];
    else if (!standingAt(v) && (standingAt(s.rec) || s.f >= 1) && followsHop(v, s.rec))
      [from, goal, goalRate] = [0, share(v, tNow), rate(v)];
    else if (standingAt(v) && !standingAt(s.rec) && followsHop(s.rec, v)) [rec, goal] = [s.rec, s.f];
    else jumped = true;
    if (
      progress(rec, jumped ? (standingAt(rec) ? 0 : share(rec, tNow)) : goal) <
      progress(s.rec, sameHop(s.rec, rec) ? from : s.f) - 1e-9
    )
      [rec, from, goal, goalRate, jumped] = [s.rec, s.f, s.f, 0, false];
  }
  const start = from;
  if (!standingAt(rec)) {
    const len = wayLenM(rec),
      at = from * len,
      r = goalRate * len,
      err = goal * len - at;
    if (jumped) [f, speed] = [share(rec, tNow), rate(rec) * len];
    else if (leaps && err > JUMP_S * Math.max(r, pace(rec) * len)) [f, speed, jumped] = [goal, r, true];
    else {
      const cap = Math.min(Math.max(2 * r, 2 * pace(rec) * len, 1), isRail ? Math.max(r, RAIL_FASTEST) : Infinity);
      const want = Math.min(
        err >= 0
          ? Math.min(cap, Math.max(r + err / GLIDE_S, Math.sqrt(2 * SHOWN_BRAKE * err)))
          : Math.max(0, r + err / GLIDE_S),
        Math.sqrt(2 * SHOWN_BRAKE * Math.max(0, len - at)),
      );
      speed = Math.max(0, speed + clamp(want - speed, -SHOWN_ACCEL * dt, SHOWN_ACCEL * dt));
      const m = at + speed * dt;
      [f, speed] = m >= len - 0.02 ? [1, 0] : [len > 0 ? m / len : 1, speed];
    }
  }
  const prev = !s
    ? null
    : s.rec === rec || sameHop(s.rec, rec)
      ? s.prev
      : followsHop(rec, s.rec)
        ? standingAt(s.rec)
          ? s.prev
          : s.rec
        : null;
  f = clamp01(f);
  const at = standingAt(rec) ? standPoint(rec, prev) : pointAtShare(rec, f);
  let off = 0;
  if (
    s &&
    !jumped &&
    isRail &&
    (standingAt(rec) ||
      standingAt(rec) !== standingAt(s.rec) ||
      rec.way?.path !== s.rec.way?.path ||
      rec.way?.laid !== s.rec.way?.laid)
  ) {
    off = distM(standingAt(rec) ? at : pointAtShare(rec, start), s.ll);
  }
  if (s && jumped && isWatched && (isRail || s.rec.line?.mode === Mode.RAIL)) {
    const gone = distM(at, s.ll);
    if (gone > LEAP_M) off = gone;
  }
  return {
    shown: { rec, f, at: ms, ll: at, prev, v: standingAt(rec) ? 0 : speed, strength: 1 },
    off,
  };
}
function showVehicle<V extends KanteVehicleHop>(
  s: KanteShownVehicle<V> | null | undefined,
  answer: V,
  tNow: number,
  ms: number,
): KanteShownVehicle<V> {
  const rawDt = s ? (ms - s.at) / 1000 : 0,
    dt = s ? clamp(rawDt, 0, 1) : 0;
  const { shown: nw, off } = nextVehicle(s, answer, tNow, ms, dt, rawDt < 2);
  if (!s || (off <= BESIDE_M && s.change == null)) return nw;
  let c = s.change ?? 0;
  if (off <= BESIDE_M) {
    c = Math.max(c, CHANGE_S - c) + dt;
    if (c < CHANGE_S) return { ...nw, change: c, strength: Math.abs(1 - (2 * c) / CHANGE_S) };
    return nw;
  }
  if (c > CHANGE_S / 2) c = CHANGE_S - c;
  if (s.change != null) c += dt;
  if (c >= CHANGE_S / 2) return { ...nw, prev: null, change: CHANGE_S / 2, strength: 0 };
  if (standingAt(s.rec) || s.f >= 1)
    return { ...s, at: ms, v: 0, change: c, strength: Math.abs(1 - (2 * c) / CHANGE_S) };
  const stay = { ...s.rec, onward: undefined } as V,
    on = nextVehicle(s, stay, tNow, ms, dt, true, false).shown;
  return {
    ...on,
    rec: { ...on.rec, onward: s.rec.onward },
    change: c,
    strength: Math.abs(1 - (2 * c) / CHANGE_S),
  };
}
export const KANTE_LIVE = {
  MAX_BBOX_KM,
  liveInfoOf,
  isLive,
  liveArr,
  liveDep,
  depMeasured,
  nextCall,
  hopFrac,
  hopPointAt,
  pointAtShare,
  stopInset,
  hopAt,
  wayShare,
  showVehicle,
  wayLenM,
  decodePolyline,
  advance(
    pos: Position | null | undefined,
    calls: StopCall[] | null | undefined,
    tNow: number,
  ): KanteAdvancedPosition | null {
    if (!pos || pos.seq == null) return null;
    const span = (d: number | null | undefined, a: number | null | undefined) =>
        d != null && a != null && a > d ? a - d : null,
      cs = calls || [];
    if (pos.state === PositionState.BETWEEN) {
      const nx = pos.nextSeq ?? nextCall(cs, pos.seq)?.seq,
        by = pos.dep == null || pos.arr == null ? new Map(cs.map((c) => [c.seq, c])) : null;
      const d = by ? liveDep(by.get(pos.seq)) : pos.dep,
        a = by ? liveArr(by.get(nx!)) : pos.arr,
        g = span(d, a);
      return {
        ...pos,
        nextSeq: nx,
        dep: d,
        arr: a,
        frac: clamp01((Number(pos.frac) || 0) + (g ? (tNow - (pos.t ?? tNow)) / g : 0)),
      };
    }
    const leave = pos.dep ?? liveDep(cs.find((c) => c.seq === pos.seq)),
      nc = pos.state === PositionState.AT ? nextCall(cs, pos.seq) : null,
      a = liveArr(nc),
      g = span(leave, a);
    return nc && g && tNow > leave!
      ? {
          ...pos,
          state: PositionState.BETWEEN,
          nextSeq: nc.seq,
          dep: leave,
          arr: a,
          frac: clamp01((tNow - leave!) / g),
          stepped: true,
        }
      : { ...pos };
  },
  rideKm(
    p: KanteAdvancedPosition | null | undefined,
    seqIdx: Map<number, number> | null | undefined,
    kms: (number | null | undefined)[],
    stopIdx: number[],
  ) {
    const place = (seq: number, k = seqIdx?.get(seq), m = k == null ? -1 : stopIdx.indexOf(k)) =>
      k == null || m < 0 || kms[m] == null ? null : { k, km: kms[m]! };
    const a = p && (p.state === PositionState.AT || p.state === PositionState.BETWEEN) ? place(p.seq) : null;
    const b = a && p!.state === PositionState.BETWEEN ? place(p!.nextSeq ?? p!.seq + 1) : null;
    return !a
      ? null
      : p!.state === PositionState.AT
        ? { km: a.km, at: a.k }
        : !b || b.k <= a.k
          ? null
          : {
              km:
                a.km +
                (b.km - a.km) *
                  wayShare(p!.way?.motion, p!.dep != null && p!.arr != null ? p!.arr - p!.dep : 0, p!.frac),
              from: a.k,
              to: b.k,
            };
  },
  liveText(
    info: Partial<Pick<LiveInfo, 'state' | 'inaccurate' | 'congestion'>> | null | undefined,
    ctx?: { basis?: Basis | null; from?: string | null; leftS?: number | null; observedAt?: string | null } | null,
    detailed = true,
  ) {
    const c = ctx || {},
      st = info?.state || LiveState.TIMETABLE,
      stale = st === LiveState.STALE,
      tt = st === LiveState.TIMETABLE || c.basis === Basis.TIMETABLE;
    const obs =
      c.leftS != null && c.from
        ? `Left ${c.from} ${c.leftS < 60 ? 'just now' : `${Math.round(c.leftS / 60)} min ago`} (measured)`
        : c.observedAt
          ? `Estimated from a time measured at ${c.observedAt}`
          : 'Estimated from a measured time';
    const main = detailed
      ? stale
        ? 'Live data is out of date: estimated from older times'
        : tt
          ? 'Timetable only, no live data'
          : st === LiveState.OBSERVED || c.basis === Basis.OBSERVED_STOP
            ? obs
            : 'Estimated from forecasts'
      : stale
        ? 'Live updates paused'
        : tt
          ? 'Timetable only'
          : '';
    return {
      text: [
        main,
        info?.inaccurate ? (detailed ? 'the operator says this forecast is unreliable' : 'Times may vary') : '',
        info?.congestion ? (detailed ? 'in a traffic jam' : 'Traffic delays') : '',
      ]
        .filter(Boolean)
        .join(' · '),
      dim: stale || st === LiveState.TIMETABLE,
    };
  },
  runOrWait: (leftS: number, walkS: number): KanteRunOrWait =>
    ((s, m) =>
      s < 0
        ? { text: `Hurry: about ${Math.max(1, Math.round(-s / 60))} min short`, level: 'late' }
        : s < 180
          ? { text: `Hurry: ${m < 1 ? 'less than 1 min' : m + ' min'} to spare`, level: 'tight' }
          : { text: `${m} min to spare`, level: 'ok' })(leftS - walkS, Math.floor((leftS - walkS) / 60)),
  journeyLike(line: Partial<Line> | null | undefined, to?: string | null) {
    const l = line || {},
      own = String(l.category || ''),
      cat = shownCategory(l.mode, own),
      name = String(l.name || '');
    const num =
      cat && cat === own && name.toUpperCase().startsWith(cat.toUpperCase()) ? name.slice(cat.length).trim() : name;
    return { category: cat, number: num || name, operator: l.operator || '', name, to: to || '' };
  },
  relayLines(budgetMs = Infinity): boolean {
    const t0 = performance.now();
    for (const [k, h] of refiner ? refinedLines : []) {
      if (h.complete || h.drawn || (h.version || 0) >= linesVersion) continue;
      if (performance.now() - t0 > budgetMs) return true;
      const laid = refiner!(decodePolyline(k), k);
      if (laid !== 'pending')
        Object.assign(h, laid ? { ...laid, version: linesVersion } : { complete: true, version: linesVersion });
    }
    return false;
  },
  isLaid: (v: KanteVehicleHop): boolean =>
    !onRoad(v) ||
    !refiner ||
    [v.way?.path, v.onward?.way?.path, v.behind?.path].every(
      (p) => !p || ((h) => !!h && (h.complete || !!h.drawn || (h.version || 0) >= linesVersion))(refinedLines.get(p)),
    ),
  glide(shown: number | null | undefined, target: number, rate: number, dt: number, jump?: number): number {
    const err = shown != null && Number.isFinite(shown) ? target - shown : Infinity,
      r = Math.max(0, rate);
    return err > (jump ?? JUMP_S * r)
      ? target
      : dt <= 0
        ? shown!
        : shown! + Math.min(r > 0 ? 2 * r : Math.abs(err) / GLIDE_S, Math.max(0, r + err / GLIDE_S)) * Math.min(dt, 1);
  },
  padBbox(b: KanteBbox, share: number): KanteBbox {
    let [w, s, e, n] = [
      b[0] - (b[2] - b[0]) * share,
      b[1] - (b[3] - b[1]) * share,
      b[2] + (b[2] - b[0]) * share,
      b[3] + (b[3] - b[1]) * share,
    ];
    for (let k = 0; k < 20 && distKm([w, s], [e, n]) > MAX_BBOX_KM * 0.95; k++)
      [w, s, e, n] = [
        (w + e) / 2 - (e - w) * 0.4,
        (s + n) / 2 - (n - s) * 0.4,
        (w + e) / 2 + (e - w) * 0.4,
        (s + n) / 2 + (n - s) * 0.4,
      ];
    return [w, s, e, n];
  },
  vehicleAt: (v: KanteVehicleHop, tNow: number): LngLat => hopPointAt(v, hopFrac(v, tNow)),
  /** `aheadM`: so much of its way past its front as well, as far as that is known. */
  bodyAt: (
    v: KanteVehicleHop,
    f: number,
    lenM: number,
    prev?: KanteVehicleHop | null,
    backM = 0,
    aheadM = 0,
  ): LngLat[] | null =>
    ((b) =>
      b &&
      stretch(
        b.h,
        b.c - b.half,
        aheadM
          ? Math.max(
              b.c + b.half,
              Math.min(b.c + b.half + aheadM / 1000, lineEnd(b.h) + (b.next ? lineEnd(b.next) : 0)),
            )
          : b.c + b.half,
        b.next,
        b.behind,
      ))(bodyPlace(v, f, lenM, prev, backM)),
  setTramMarks: (find: ((quay: LngLat, name: string) => LngLat | null) | null) => {
    stopMark = find;
  },
  setLineRefiner: (f: LineRefiner | null) => ((refiner = f), refinedLines.clear()),
  setTunneler: (f: Tunneler | null) => ((tunneler = f), railTunnelLines.clear(), staleTunnels.clear()),
  linesCame: () => {
    linesVersion++;
    for (const [k, t] of railTunnelLines) t ? !t.complete && staleTunnels.add(k) : railTunnelLines.delete(k);
  },
  layBudget: (ms: number): boolean =>
    ((left) => (([layUntil, layLeft] = [performance.now() + ms, false]), left))(layLeft),
  bodyTunnels: (
    v: KanteVehicleHop,
    f: number,
    lenM: number,
    prev: KanteVehicleHop | null | undefined,
    backM: number,
    mids: number[],
  ): boolean[] =>
    alongBody(v, f, lenM, prev, backM, mids, false, (t, km) => t.tunnel[km <= t.cum[0] ? 0 : segAt(t.cum, km)] === 1),
  bodyDepths: (
    v: KanteVehicleHop,
    f: number,
    lenM: number,
    prev: KanteVehicleHop | null | undefined,
    backM: number,
    ms: number[],
  ): (TunnelSpot | null)[] =>
    alongBody<TunnelSpot | null>(v, f, lenM, prev, backM, ms, null, (t, km, road) =>
      ((s) => (s && road ? Object.assign(s, { road: true }) : s))(tunnelSpot(t.pts, t.cum, t.tunnel, km)),
    ),
  vehicleLeftMeasured: (
    v:
      | (Partial<Pick<Vehicle, 'from' | 'to' | 'nextSeq'>> & { liveInfo?: LiveInfo | null; info?: LiveInfo | null })
      | null
      | undefined,
  ) =>
    !!v?.from &&
    !!v.to &&
    !sameCoord(v.from, v.to) &&
    v.nextSeq != null &&
    depMeasured(v.info || liveInfoOf(v), v.nextSeq - 1),
  bboxContains: (o: KanteBbox | null | undefined, i: KanteBbox) =>
    !!o && i[0] >= o[0] && i[1] >= o[1] && i[2] <= o[2] && i[3] <= o[3],
  bboxOk: (b: KanteBbox) => distKm([b[0], b[1]], [b[2], b[3]]) <= MAX_BBOX_KM,
  bboxOf: (b: KanteBbox): BBox => ({
    $typeName: 'kante.v1.BBox',
    southWest: coord([b[0], b[1]]),
    northEast: coord([b[2], b[3]]),
  }),
};
// Vehicle line matching & picking (folded from vehicle-pick.ts)
interface LineQuery {
  mode: 'tram' | 'bus' | 'rail' | 'boat' | null;
  cat: string;
  num: string;
}
export interface LineGroup<V extends Vehicle = Vehicle> {
  key: string;
  line: Line;
  vehicles: V[];
  headsigns: string[];
  nearestKm: number;
}
const foldStr = (s: string) =>
  s
    .toLowerCase()
    .normalize('NFD')
    .replace(/[\u0300-\u036f]/g, '');
const plainStr = (s: string | null | undefined) => foldStr(String(s || '')).replace(/[^a-z0-9]/g, '');
const noZeros = (s: string) => s.replace(/^0+(?=\d)/, '');
const MODE_WORDS: [RegExp, LineQuery['mode']][] = [
  [/^(tram|tramway|strassenbahn|trambahn)$/, 'tram'],
  [/^(bus|autobus|postauto|car|postbus)$/, 'bus'],
  [/^(train|zug|s-?bahn|bahn|treno)$/, 'rail'],
  [/^(boat|ship|schiff|bateau|battello)$/, 'boat'],
  [/^(line|linie|ligne|linea|nr|no|number|nummer)$/, null],
];
const MODE_LETTERS: Record<string, LineQuery['mode']> = { t: 'tram', b: 'bus' };
const PLAIN_CATS = new Set(['', 'b', 't', 'bus', 'tram', 'nfb', 'nft']);
const QUERY_MODE: Partial<Record<Mode, LineQuery['mode']>> = {
  [Mode.TRAM]: 'tram',
  [Mode.METRO]: 'tram',
  [Mode.BUS]: 'bus',
  [Mode.ON_DEMAND]: 'bus',
  [Mode.RAIL]: 'rail',
  [Mode.BOAT]: 'boat',
};
const vehAt = (v: Vehicle): LngLat => ll(v.point || v.from);
export function lineQuery(text: string): LineQuery | null {
  const m = /^(?:([a-z-]+)\.?\s+)?([a-z-]*?)\s*-?\s*(\d{1,4}[a-z]?)$/.exec(foldStr(text).trim().replace(/\s+/g, ' '));
  if (!m) return null;
  const [, pre, rawCat, rawNum] = m,
    w = MODE_WORDS.find(([re]) => re.test(pre || rawCat));
  if (pre && !w && (rawCat || !/^[a-z]{1,4}$/.test(pre))) return null;
  let mode: LineQuery['mode'] = w ? w[1] : null,
    cat = pre && !w ? pre : w && !pre ? '' : rawCat;
  if (cat && !/^[a-z]{1,4}$/.test(cat)) return null;
  if (MODE_LETTERS[cat] && (!mode || mode === MODE_LETTERS[cat])) [mode, cat] = [MODE_LETTERS[cat], ''];
  return !cat && !mode && rawNum.length > 3 ? null : { mode, cat, num: noZeros(rawNum) };
}
export function lineMatches(q: LineQuery, line: Line): boolean {
  if (q.mode && QUERY_MODE[line.mode] !== q.mode) return false;
  const j = KANTE_LIVE.journeyLike(line),
    cat = plainStr(j.category),
    num = noZeros(plainStr(j.number)),
    name = plainStr(j.name);
  return !q.cat
    ? num === q.num && (name === q.num || PLAIN_CATS.has(cat) || !!q.mode)
    : (cat === q.cat && num === q.num) || name === q.cat + q.num;
}
export const lineKey = (line: Partial<Line>) =>
  [line.mode || '', plainStr(line.category), plainStr(line.name), line.operator || ''].join('|');
export function groupLines<V extends Vehicle>(q: LineQuery, vehicles: V[], from: LngLat): LineGroup<V>[] {
  const groups = new Map<string, LineGroup<V>>();
  for (const v of vehicles)
    if (v?.line && lineMatches(q, v.line)) {
      const k = lineKey(v.line);
      (
        groups.get(k) ??
        groups.set(k, { key: k, line: v.line, vehicles: [], headsigns: [], nearestKm: Infinity }).get(k)!
      ).vehicles.push(v);
    }
  return [...groups.values()]
    .map((g) => {
      const scored = g.vehicles.map((v) => [distKm(from, vehAt(v)), v] as const).sort((a, b) => a[0] - b[0]),
        counts = new Map<string, number>();
      for (const [, v] of scored) if (v.headsign) counts.set(v.headsign, (counts.get(v.headsign) || 0) + 1);
      return {
        ...g,
        vehicles: scored.map((x) => x[1]),
        nearestKm: scored[0][0],
        headsigns: [...counts]
          .sort((a, b) => b[1] - a[1])
          .slice(0, 2)
          .map(([h]) => h),
      };
    })
    .sort((a, b) => a.nearestKm - b.nearestKm);
}
export function nearestVehicle<V extends Vehicle>(
  vehicles: V[],
  you: LngLat,
  youKnown: boolean,
): { v: V; coming: boolean } | null {
  if (!vehicles.length) return null;
  const byDist = [...vehicles].sort((a, b) => distKm(you, vehAt(a)) - distKm(you, vehAt(b)));
  const coming =
    youKnown &&
    byDist.find((v) =>
      ((dTo) => dTo < distKm(you, ll(v.from)) - 0.02 && dTo < 2)(
        distKm(you, ll(sameCoord(v.from, v.to) && v.onward ? v.onward.to : v.to)),
      ),
    );
  return coming ? { v: coming, coming: true } : { v: byDist[0], coming: false };
}
let decodedTrip: { path: string; pts: LngLat[] } | null = null;
export function tripPoint(
  trip: Partial<Pick<Trip, 'path' | 'pathAt'>> & Pick<Trip, 'calls'>,
  p: { state: PositionState; seq: number; nextSeq?: number; frac: number; from?: Coord; to?: Coord } | null,
): LngLat | null {
  if (!p || (p.state !== PositionState.AT && p.state !== PositionState.BETWEEN)) return null;
  const path = trip.path
    ? (decodedTrip?.path === trip.path ? decodedTrip : (decodedTrip = { path: trip.path, pts: lls(trip.path) })).pts
    : [];
  const idx = (seq?: number) => (seq == null ? -1 : trip.calls.findIndex((c) => c.seq === seq));
  const quay = (k: number): LngLat | null => (trip.calls[k]?.quay?.pos ? ll(trip.calls[k].quay!.pos) : null);
  const i = idx(p.seq),
    pa = trip.pathAt || [],
    pFrom = p.from ? ll(p.from) : null;
  if (p.state === PositionState.AT)
    return (path[pa[i]] ? ([...path[pa[i]]] as LngLat) : null) || (trip.calls[i] ? quay(i) : pFrom);
  const j = idx(p.nextSeq),
    f = clamp(Number(p.frac) || 0, 0, 1);
  if (path.length && i >= 0 && j > i && pa[i] != null && pa[j] != null && pa[j] > pa[i]) {
    const pts = path.slice(pa[i], pa[j] + 1),
      cum = cumKm(pts);
    return pointAtKm(pts, cum, cum.at(-1)! * f);
  }
  const a = pFrom || quay(i),
    b = (p.to ? ll(p.to) : null) || quay(j);
  return a && b ? lerpLL(a, b, f) : a;
}
export const legNow = (starts: (number | null)[], now: number) =>
  starts.reduce<number>((n, s, x) => (x > 0 && s != null && now >= s ? x : n), 0);
// Live vehicle fleet dimensions & spacing layout (folded from live-layout.ts)
export interface Make {
  parts: number[];
  width: number;
  cabs: 1 | 2;
  gap: number;
  rail: boolean;
  road: boolean;
  doors?: number[];
  looks?: Look[];
  facesUp?: boolean;
  hangs?: boolean;
}
/** Which model a part is (src/app/fleet.ts): `turned`: its rear runs ahead; `joined`: one can walk on into the next. */
export interface Look {
  car: number;
  turned: boolean;
  width: number;
  height: number;
  joined: boolean;
}
export type LayoutVehicle = KanteVehicleHop & { tripId: string; serviceDate: string; line: Partial<Line>; t: number };
type Base<V extends LayoutVehicle> = { i: number; k: string; v: V; s: KanteShownVehicle<V>; make: Make };
export type Placed<V extends LayoutVehicle> = Base<V> & {
  cars: [LngLat, LngLat][] | null;
  tunnel: boolean[];
  u: number;
  ends?: (TunnelSpot | null)[] | null;
};
type Item<V extends LayoutVehicle> = Base<V> & {
  len: number;
  inset: number;
  body: LngLat[] | null;
  dir: [number, number];
  c: LngLat;
  near: boolean;
};
const LONG_DISTANCE = /^(IC|ICE|ICN|IR|IRE|EC|EN|NJ|TGV|RJ|RJX|PE|EXT)$/,
  posKey = (c: Coord | undefined) => ll(c).join();
const mkMake = (
  parts: number[],
  width: number,
  cabs: 1 | 2,
  gap: number,
  rail = true,
  road = false,
  doors?: number[],
): Make => ({ parts, width, cabs, gap, rail, road, doors });
const articulated = (spans: number[], width: number, cabs: 1 | 2, doors?: number[]) =>
  mkMake(
    spans.map((s, i) => s - (i > 0 ? 0.2 : 0) - (i < spans.length - 1 ? 0.2 : 0)),
    width,
    cabs,
    0.4,
    true,
    false,
    doors,
  );
// Fleet dimensions from operator specs:
// https://www.t-l.ch/app/uploads/2023/03/Caracteristiques_essentielles_ligne_m1.pdf
// https://www.vd.ch/fileadmin/user_upload/rag/2005/RAG2005_6_DINF.pdf
// https://www.bvb.ch/wp-content/bvb/Dokumente/Infrastruktur/Projektierungsrichtlinie_Stand_Januar_2026.pdf
// https://www.blt.ch/unternehmen/fahrzeuge/schienenfahrzeuge
// https://www.stadlerrail.com/api/docs/x/8e7747aa94/tramlink_blt_de.pdf
// https://www.tpg.ch/sites/default/files/2023-06/TPG_Directives_techniques_Chapitre_02_2022.pdf
// https://www.bernmobil.ch/de/fahrzeugpark/trams/siemens-combino-tram-xl
// https://www.stadt-zuerich.ch/content/dam/vbz/de/die-vbz/fahrzeuge/trams/2023-flexity-zuerich-fact-sheet-de.pdf
// https://www.sob.ch/services/im-service-zentrum/sob-flotte/spezialfahrzeuge/niederflurtram-sob-cobra
const TRAM_FLEET: [RegExp, RegExp | null, number[], number, 1 | 2, number[]?][] = [
  [
    /basler verkehrs-?betriebe|^BVB$/i,
    /^(15|16)$/,
    [6.89, 6.62, 4.61, 6.62, 6.89],
    2.3,
    1,
    [2.08, 8.49, 11.91, 19.72, 23.14, 29.55],
  ],
  [
    /basler verkehrs-?betriebe|^BVB$/i,
    null,
    [6.89, 6.62, 4.61, 6.62, 4.61, 6.62, 6.89],
    2.3,
    1,
    [2.08, 8.49, 11.91, 19.72, 23.14, 30.95, 34.37, 40.78],
  ],
  [/baselland transport|^BLT$/i, /^19$/, [7.5, 6.74, 4.5, 6.7, 4.5, 6.74, 7.5], 2.4, 2],
  [/baselland transport|^BLT$/i, null, [10.155, 4.5, 7.79, 7.79, 4.5, 10.155], 2.3, 1],
  [/transports publics genevois|^TPG$/i, null, [10.044, 4.278, 7.678, 7.678, 4.278, 10.044], 2.3, 2],
  [/bernmobil|städtische verkehrsbetriebe bern/i, /^6$/, [7.35, 6.82, 4.65, 4.86, 4.7, 6.82, 7.3], 2.3, 2],
  [
    /bernmobil|städtische verkehrsbetriebe bern/i,
    null,
    [6.45, 7.28, 4.14, 5.73, 4.14, 7.28, 6.43],
    2.3,
    1,
    [2.2, 8.5, 11.8, 20.7, 29.0, 33.0, 38.7],
  ],
  [
    /^(verkehrsbetriebe zürich( info\+)?|VBZ)$/i,
    /^(2|4|7|11|13|14|17)$/,
    [7.19, 6.42, 4.61, 6.42, 4.61, 6.42, 7.19],
    2.4,
    1,
    [2.3, 8.8, 11.9, 19.8, 23.1, 30.9, 34.1, 40.6],
  ],
  [/^(verkehrsbetriebe (zürich( info\+)?|glattal)|VBZ|VBG)$/i, null, [8.85, 6.0, 6.35, 5.95, 8.85], 2.4, 1],
];
const MODE_MAKES: Partial<Record<Mode, Make>> = {
  [Mode.TRAM]: mkMake([9.5, 5.5, 9, 5.5, 9.5], 2.4, 2, 0.5),
  [Mode.METRO]: mkMake([20, 20, 20], 2.7, 2, 0.8),
  [Mode.RACK]: mkMake([24, 24], 2.65, 2, 0.8),
  [Mode.FUNICULAR]: mkMake([25], 2.6, 2, 0),
  [Mode.CABLEWAY]: mkMake([8], 3, 2, 0, false),
  [Mode.BOAT]: mkMake([50], 9, 1, 0, false),
};
const makes = new Map<string, Make>();
export function makeOf(line: Partial<Line>): Make {
  const key = `${line.mode}|${line.category || ''}|${line.operator || ''}|${line.name || ''}`;
  if (makes.has(key)) return makes.get(key)!;
  const op = line.operator || '',
    name = (line.name || '').trim().toUpperCase();
  const tram = line.mode === Mode.TRAM ? TRAM_FLEET.find(([o, n]) => o.test(op) && (!n || n.test(name))) : null;
  const m =
    line.mode !== Mode.BUS && /région lausannoise/i.test(op) && (name === 'M1' || name === 'M2')
      ? articulated(name === 'M1' ? [15.5, 15.5] : [15, 15], name === 'M1' ? 2.65 : 2.5, 2)
      : tram
        ? articulated(tram[2], tram[3], tram[4], tram[5])
        : line.mode === Mode.BUS || line.mode === Mode.ON_DEMAND
          ? mkMake(/PostAuto|CarPostal|AutoPostale/i.test(op) ? [12] : [10.5, 7.2], 2.55, 1, 0.6, false, true)
          : line.mode === Mode.RAIL
            ? mkMake(
                Array<number>(LONG_DISTANCE.test((line.category || '').toUpperCase()) ? 12 : 4).fill(25),
                2.9,
                2,
                0.9,
              )
            : (line.mode != null && MODE_MAKES[line.mode]) || mkMake([12], 2.5, 1, 0.6, false, true);
  return putCapped(makes, key, m, 500);
}
export const lengthOf = (m: Make) => m.parts.reduce((a, x) => a + x, 0) + m.gap * (m.parts.length - 1);
const KY = M_PER_DEG,
  LANE_SIDE_M = 1.5,
  SAME_WAY = 0.9,
  ROOM_M = 2,
  MOVE_UP = 6,
  GLIDE_UP_S = 3,
  LOOK_M = 60,
  HOLD_BRAKE = 1.2,
  HOLD_ACCEL = 1.2;
export class VehicleLayout<V extends LayoutVehicle> {
  depths = false;
  /** How large and of what a vehicle is: the new look has the real ones. */
  makes: (v: V, at: LngLat) => Make = (v) => makeOf(v.line);
  readonly shown = new Map<string, KanteShownVehicle<V>>();
  /** The one somebody sits in, where their phone has it; null: it goes by its times, as the others do. */
  own: (v: V, ms: number) => KanteShownVehicle<V> | null = () => null;
  protected ownKey = '';
  private held = new Map<string, { back: number; ll: LngLat; u: number; inset: number }>();
  private order = new Map<string, string>();
  private lastMs = NaN;
  private frame = 0;
  static key(v: { tripId: string; serviceDate: string }) {
    return `${v.tripId}|${v.serviceDate}`;
  }
  forget(keep: Set<string>) {
    for (const m of [this.shown, this.held]) for (const k of m.keys()) if (!keep.has(k)) m.delete(k);
    for (const k of this.order.keys()) if (k.split('\n').some((x) => !keep.has(x))) this.order.delete(k);
  }
  step(list: V[], tNow: number, ms: number, near?: (p: LngLat) => boolean) {
    this.ownKey = '';
    for (let i = 0, f = ++this.frame; i < list.length; i++) {
      const v = list[i],
        k = VehicleLayout.key(v),
        s = this.shown.get(k),
        own = this.own(v, ms);
      if (own) this.shown.set((this.ownKey = k), own);
      else if (!s || !near || !((i + f) % 8) || near(s.ll)) this.shown.set(k, KANTE_LIVE.showVehicle(s, v, tNow, ms));
    }
  }
  place(list: V[], ms: number, drawn: (p: LngLat, v: V, make: Make, reachM: number) => boolean | 'near'): Placed<V>[] {
    const dt = Number.isFinite(this.lastMs) ? clamp((ms - this.lastMs) / 1000, 0, 1) : 0;
    this.lastMs = ms;
    const items = list.flatMap<Item<V>>((v, i) => {
      const k = VehicleLayout.key(v),
        s = this.shown.get(k),
        make = s && this.makes(v, s.ll),
        len = make ? lengthOf(make) : 0;
      const d = s && make && drawn(s.ll, v, make, len / 2 + 10);
      if (!s || !make || !d) return [];
      const body = KANTE_LIVE.bodyAt(s.rec, s.f, len, s.prev, 0),
        p = body && body.length > 1 ? body[0] : null,
        q = p && body![body!.length - 1];
      const dx = q ? (q[0] - p![0]) * kxAt(p![1]) : 0,
        dy = q ? (q[1] - p![1]) * KY : 0,
        l = Math.hypot(dx, dy);
      // (where the phone has it is where it is: nothing holds it back, and at a stop it stands where it stands)
      const inset = k === this.ownKey ? 0 : KANTE_LIVE.stopInset(s.rec, s.f, len),
        c = inset ? KANTE_LIVE.bodyAt(s.rec, s.f, 0, s.prev, inset)?.[0] || s.ll : s.ll;
      return [{ i, k, v, s, make, len, inset, body, dir: l > 0 ? [dx / l, dy / l] : [0, 0], c, near: d === 'near' }];
    });
    const kx = kxAt(items.at(-1)?.s.ll[1] ?? 0),
      cells = new Map<string, number[]>(),
      cellM = Math.min(400, Math.max(50, ...items.map((P) => P.len + ROOM_M + LOOK_M)));
    items.forEach(
      (P, n) =>
        (P.dir[0] || P.dir[1]) &&
        ((k) => (cells.get(k) ?? cells.set(k, []).get(k)!).push(n))(
          `${Math.floor((P.c[0] * kx) / cellM)},${Math.floor((P.c[1] * KY) / cellM)}`,
        ),
    );
    const room = new Map<string, [number, number]>(),
      pairs: { r: string; f: string; raw: number; need: number }[] = [];
    const backOf = (k: string) => this.held.get(k)?.back || 0,
      when = (s: KanteShownVehicle<V>) => (posKey(s.rec.from) === posKey(s.rec.to) ? s.rec.dep : s.rec.arr);
    const recordPair = (A: Item<V>, B: Item<V>, diff: number, need: number) => {
      const pk = A.k < B.k ? `${A.k}\n${B.k}` : `${B.k}\n${A.k}`,
        drawnDiff = diff - backOf(B.k) + backOf(A.k),
        a = when(A.s),
        b = when(B.s);
      let front = this.order.get(pk);
      if (!front || (front === A.k && diff > 2 && drawnDiff > 2) || (front === B.k && diff < -2 && drawnDiff < -2))
        this.order.set(
          pk,
          (front =
            Math.abs(diff) > 0.5 ? (diff > 0 ? B.k : A.k) : a !== b ? (a < b ? A.k : B.k) : A.k < B.k ? A.k : B.k),
        );
      const [F, R] = front === A.k ? [A, B] : [B, A],
        raw = front === B.k ? diff : -diff,
        gap = raw + backOf(R.k) - backOf(F.k);
      pairs.push({ r: R.k, f: F.k, raw, need });
      if (gap - need < (room.get(R.k)?.[0] ?? Infinity)) room.set(R.k, [gap - need, this.held.get(F.k)?.u ?? 0]);
    };
    for (const [key, here] of cells)
      for (const [cx, cy] of [key.split(',').map(Number)])
        for (const a of here)
          for (let x = cx - 1; x <= cx + 1; x++)
            for (let y = cy - 1; y <= cy + 1; y++)
              for (const b of cells.get(`${x},${y}`) || [])
                if (b > a) {
                  const A = items[a],
                    B = items[b];
                  if ((!A.make.rail && !A.make.road) || (!B.make.rail && !B.make.road)) continue;
                  const need = (A.len + B.len) / 2 + ROOM_M,
                    maxSep = need + LOOK_M + backOf(A.k) + backOf(B.k);
                  const dot = A.dir[0] * B.dir[0] + A.dir[1] * B.dir[1],
                    at = dot > 0 ? throughStop(A, B) : null;
                  if (at && Math.abs(at[0] - at[1]) < maxSep) recordPair(A, B, at[1] - at[0], need);
                  else if (dot >= SAME_WAY) {
                    const dx = (B.c[0] - A.c[0]) * kx,
                      dy = (B.c[1] - A.c[1]) * KY,
                      along = dx * A.dir[0] + dy * A.dir[1];
                    if (Math.abs(-dx * A.dir[1] + dy * A.dir[0]) <= LANE_SIDE_M && Math.abs(along) <= maxSep)
                      recordPair(A, B, along, need);
                  }
                }
    const laidOut = new Set(items.map((P) => P.k)),
      fresh = new Map(items.filter((P) => !this.held.has(P.k)).map((P) => [P.k, 0]));
    for (const k of this.held.keys()) if (!laidOut.has(k)) this.held.delete(k);
    for (let it = 0; it < 4 && fresh.size && pairs.length; it++)
      for (const pr of pairs)
        if (fresh.has(pr.r))
          fresh.set(pr.r, Math.max(fresh.get(pr.r)!, pr.need - pr.raw + (fresh.get(pr.f) ?? backOf(pr.f))));
    return items.flatMap<Placed<V>>((P) => {
      const h = this.held.get(P.k),
        [r, ahead] = room.get(P.k) ?? [Infinity, 0];
      let back = fresh.get(P.k) || 0,
        u = P.s.v || 0;
      if (h) {
        const gone = Math.max(0, u * dt + h.inset - P.inset),
          v = dt > 0 ? gone / dt : u;
        const free = !Number.isFinite(r)
          ? Infinity
          : r < 0
            ? 0
            : ahead + Math.sqrt(2 * HOLD_BRAKE * 0.8 * Math.max(0, r - 0.5));
        u = Math.max(
          0,
          h.u +
            clamp(
              Math.min(v + Math.min(MOVE_UP, h.back / GLIDE_UP_S), free) - h.u,
              -HOLD_BRAKE * 2 * dt,
              HOLD_ACCEL * dt,
            ),
        );
        [back, u] = [Math.max(0, h.back + gone - u * dt), h.back + gone - u * dt <= 0 ? v : u];
      }
      if (P.k === this.ownKey) [back, u] = [0, P.s.v || 0];
      this.held.set(P.k, { back, ll: P.c, u, inset: P.inset });
      if (P.near) return [];
      const body = back > 0.01 ? KANTE_LIVE.bodyAt(P.s.rec, P.s.f, P.len, P.s.prev, back) : P.body;
      if (!body || body.length < 2)
        return [{ i: P.i, k: P.k, v: P.v, s: P.s, make: P.make, cars: null, tunnel: [], u }];
      const cum = cumKm(body),
        scale = cum[cum.length - 1] / P.len || 0.001,
        endAt: number[] = [],
        cars: [LngLat, LngLat][] = [];
      for (let at = 0, i = 0; i < P.make.parts.length; at += P.make.parts[i++] + P.make.gap)
        ((end) => (
          cars.push([pointAtKm(body, cum, at * scale), pointAtKm(body, cum, end * scale)]), endAt.push(at, end)
        ))(at + P.make.parts[i]);
      const tunnel = KANTE_LIVE.bodyTunnels(
        P.s.rec,
        P.s.f,
        P.len,
        P.s.prev,
        back,
        cars.map((_, i) => (endAt[2 * i] + endAt[2 * i + 1]) / 2),
      );
      const spots = this.depths ? KANTE_LIVE.bodyDepths(P.s.rec, P.s.f, P.len, P.s.prev, back, endAt) : null;
      return [
        { i: P.i, k: P.k, v: P.v, s: P.s, make: P.make, cars, tunnel, u, ends: spots?.some(Boolean) ? spots : null },
      ];
    });
  }
}
function throughStop(
  A: { s: KanteShownVehicle<LayoutVehicle>; inset: number },
  B: { s: KanteShownVehicle<LayoutVehicle>; inset: number },
): [number, number] | null {
  const along = (P: typeof A, key: string, r = P.s.rec, f = posKey(r.from), t = posKey(r.to)) =>
    f === t
      ? f === key
        ? -P.inset
        : null
      : t === key
        ? -(1 - P.s.f) * KANTE_LIVE.wayLenM(r) - P.inset
        : f === key
          ? P.s.f * KANTE_LIVE.wayLenM(r) - P.inset
          : null;
  const hit = [A.s.rec.to, B.s.rec.to, A.s.rec.from, B.s.rec.from]
    .map((c) => [along(A, posKey(c)), along(B, posKey(c))])
    .find(([a, b]) => a != null && b != null);
  return hit ? (hit as [number, number]) : null;
}
/** Whether the vehicles are drawn again, `sinceMs` after the last time: a step of a pixel at most needs no more than 4 or 20 frames a second.
 * `pxPerS`: the fastest one in view on the screen, 0 with none. 4 ms early counts, as frames do not come exactly on time. */
export function repaintDue(
  sinceMs: number,
  { free, pxPerS, tilted }: { free: boolean; pxPerS: number; tilted: boolean },
): boolean {
  const px = tilted ? pxPerS * 2 : pxPerS; // near the bottom of a tilted map things are larger than at its middle
  return free || sinceMs >= (px <= 4 ? 250 : px <= 20 && !tilted ? 50 : 0) - 4;
}
export function mergeAnswer<V extends LayoutVehicle & { missed?: number }>(prev: V[], next: V[], misses = 2): V[] {
  const keys = new Set(next.map(VehicleLayout.key)),
    kept = prev.filter((v) => !keys.has(VehicleLayout.key(v)) && (v.missed || 0) < misses);
  return kept.length ? next.concat(kept.map((v) => ({ ...v, missed: (v.missed || 0) + 1 }))) : next;
}
