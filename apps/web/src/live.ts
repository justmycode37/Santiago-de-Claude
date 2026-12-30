import { rulesNow } from './rules.ts';
import { clamp, cumKm, distKm, distM, pointAtKm, segAt } from './geo.ts';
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
  CHANGE_S = 0.6;
const ROAD_MODES = new Set([Mode.BUS, Mode.ON_DEMAND]);
const hopLines = new Map<string, HopLine>(),
  refinedLines = new Map<string, HopLine>(),
  staleTunnels = new Set<string>();
const railTunnelLines = new Map<string, (WayTunnels & { complete: boolean }) | null>();
const laidHopLines = new WeakMap<LaidWay, HopLine>(),
  beyondHopLines = new WeakMap<LngLat[], HopLine>();
const kept = new WeakMap<object, { was: object; v: KanteVehicleHop }>();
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
const decodePolyline = (s: string) => decodePath(s, HOP_PRECISION),
  lineEnd = (line: HopLine) => line.cum[line.cum.length - 1];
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
const schedule = (v: KanteVehicleHop, now: number) => ({
  now,
  dep: v.dep,
  arr: v.arr,
  anchor: v.frac != null && v.t != null ? [v.t, v.frac] : undefined,
  motion: v.way?.motion,
});
const sample = (v: KanteVehicleHop, now: number) => rulesNow()?.<number[]>('vehicle-map', { sample: schedule(v, now) });
const hopFrac = (v: KanteVehicleHop, now: number) => sample(v, now)?.[0] ?? clamp01(v.frac);
function wayShare(motion: Motion | null | undefined, arr: number, f: number): number {
  if (!motion) return clamp01(f);
  return (
    rulesNow()?.<number[]>('vehicle-map', { sample: { now: 0, dep: 0, arr, anchor: [0, clamp01(f)], motion } })[1] ??
    clamp01(f)
  );
}
type Coordinate = [number, number];
const place = ([x, y]: LngLat): Coordinate => [y, x];
const geographic = ([lat, lon]: Coordinate): LngLat => [lon, lat];
type Ride = { now: number; behind: number | null; next: number | null; length: number; back: number };
type Body = {
  points: Coordinate[];
  ride: Ride;
  rear: number;
  cars: [Coordinate, Coordinate][];
  along: [number, number][];
  seen: [number, number];
};
type LineRecord = { line: HopLine; path: string };
const handles = new WeakMap<LngLat[], number>();
const registered = new Map<number, LineRecord>();
let oldest = 1;
function register(line: HopLine, path = '') {
  const hit = handles.get(line.pts);
  if (hit && hit >= oldest) return hit;
  const info = rulesNow()?.<number[]>('vehicle-map', { register: { points: line.pts.map(place), cum: line.cum } });
  if (!info) return;
  while (oldest < info[1]) registered.delete(oldest++);
  handles.set(line.pts, info[0]);
  registered.set(info[0], { line, path });
  return info[0];
}
function measuredWay(way: LaidHopWay | null | undefined, road: boolean, body: boolean) {
  const line = hopWayLine(way, road);
  if (!way || !line) return;
  if (body) line.drawn = true;
  const id = register(line, way.path);
  if (!id) return;
  const [start, end] = spanOf(way),
    b = body && way.laid?.beyond;
  return {
    id,
    start,
    end,
    ...(b && {
      before: b.before,
      after: b.after,
      tail: b.start?.length ? register(beyondLineOf(b.start)) : undefined,
      lead: b.end?.length ? register(beyondLineOf(b.end)) : undefined,
    }),
  };
}
function pointPlan(v: KanteVehicleHop, f: number, body = false) {
  return {
    from: place(ll(v.from ?? v.point ?? v.to)),
    to: place(ll(v.to ?? v.point ?? v.from)),
    point: v.point && place(ll(v.point)),
    f,
    way: measuredWay(v.way, onRoad(v), body),
  };
}
const pointAtShare = (v: KanteVehicleHop, f: number): LngLat => {
  const points = rulesNow()?.<Coordinate[]>('vehicle-map', { points: [pointPlan(v, f)] });
  return points ? geographic(points[0]) : ll(v.point ?? v.from);
};
const hopPointAt = (v: KanteVehicleHop, f: number): LngLat =>
  pointAtShare(v, wayShare(v.way?.motion, v.arr - v.dep, f));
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
function plan(v: KanteVehicleHop, f: number, len: number, prev?: KanteVehicleHop | null, make?: Make) {
  const road = onRoad(v),
    mark = (q?: Coord) => {
      const m = q && v.line?.mode === Mode.TRAM && stopMark && stopMark(ll(q), v.line.name ?? '');
      return m ? place(m) : undefined;
    };
  return {
    ...pointPlan(v, f, true),
    len,
    mode: v.line?.mode,
    goesOn: v.goesOn,
    wayLen: wayLenM(v),
    behind: measuredWay(prev?.way, road, true) ?? measuredWay(v.behind, road, true),
    ahead: measuredWay(v.onward?.way, road, true),
    startMark: mark(v.from),
    endMark: mark(v.to),
    parts: make?.parts,
    gap: make?.gap,
  };
}
function stopInset(v: KanteVehicleHop, f: number, len: number) {
  return rulesNow()?.<number>('vehicle-map', { inset: plan(v, f, len) }) ?? 0;
}
function bodyAt(v: KanteVehicleHop, f: number, len: number, prev?: KanteVehicleHop | null, back = 0, ahead = 0) {
  return (
    rulesNow()?.<(Body | null)[]>('vehicle-map', { bodies: [{ plan: plan(v, f, len, prev), back, ahead }] })[0] ?? null
  );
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
  const body = bodyAt(v, f, lenM, prev, backM);
  return ms.map((m) => (body ? onRide(body.ride, body.rear + m, onRoad(v), none, at) : none));
}
function onRide<R>(
  ride: Ride,
  metres: number,
  road: boolean,
  none: R,
  at: (t: WayTunnels, km: number, road: boolean) => R,
): R {
  const [id, distance] =
    metres < 0 && ride.behind
      ? [ride.behind, ride.back + metres]
      : metres > ride.length && ride.next
        ? [ride.next, metres - ride.length]
        : [ride.now, metres];
  const record = registered.get(id);
  if (!record) return none;
  const { line, path } = record;
  const t =
    !road && line.tunnel ? { cum: line.cum, tunnel: line.tunnel, pts: line.pts } : path ? tunnelsOf(path, road) : null;
  return t ? at(t, distance / 1000, road) : none;
}
const underground = (t: WayTunnels, km: number) => t.tunnel[km <= t.cum[0] ? 0 : segAt(t.cum, km)] === 1;
const depth = (t: WayTunnels, km: number, road: boolean) => {
  const spot = tunnelSpot(t.pts, t.cum, t.tunnel, km);
  return spot && road ? Object.assign(spot, { road: true }) : spot;
};
function hopAt<V extends KanteVehicleHop>(v: V, tNow: number): V {
  return activeHops([v], tNow)[0];
}
function activeHops<V extends KanteVehicleHop>(rows: V[], now: number) {
  const phase = rows.map((v) => ({ standing: standingAt(v), now, arr: v.arr ?? 0, onward: v.onward?.dep }));
  const phases = rulesNow()?.<number[]>('vehicle-map', { phase });
  return phases ? rows.map((v, i) => resolveHop(v, phases[i])) : rows;
}
function resolveHop<V extends KanteVehicleHop>(v: V, phase: number): V {
  const o = v.onward;
  if (!o || !phase) return v;
  const stand = standingAt(v),
    stop = stand ? v.from : v.to,
    behind = v.way?.path || v.way?.laid ? v.way : undefined;
  return phase === 1
    ? {
        ...v,
        from: stop,
        to: stop,
        dep: o.dep,
        point: behind ? coord(pointAtShare(v, 1)) : stop,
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
const sameSidePt = (a: LngLat | null | undefined, b: LngLat | null | undefined) =>
  (!a && !b) || (!!a && !!b && Math.abs(a[0] - b[0]) < 1e-7 && Math.abs(a[1] - b[1]) < 1e-7);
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
function markerPlan(v: KanteVehicleHop, prev: KanteVehicleHop | null | undefined, f: number) {
  const base = pointPlan(v, f);
  if (!standingAt(v)) return base;
  const road = onRoad(v);
  return {
    ...base,
    mode: v.line?.mode,
    point: v.laidPoint ? place(v.laidPoint) : base.point,
    behind: measuredWay(road ? (prev?.way ?? v.behind) : v.behind?.laid ? v.behind : undefined, road, false),
    ahead: measuredWay(road || v.onward?.way?.laid ? v.onward?.way : undefined, road, false),
  };
}
const measured = (v: KanteVehicleHop) => {
  const h = wayLine(v);
  return [...spanOf(v.way), h ? lineEnd(h) * 1000 : 0];
};
function replacement<V extends KanteVehicleHop>(s: KanteShownVehicle<V>, v: V) {
  const a = s.rec.way,
    b = v.way;
  if (a?.path === b?.path && a?.laid === b?.laid) return;
  const old = measured(s.rec),
    next = measured(v),
    same = a?.path === b?.path && old[0] === next[0] && old[1] === next[1],
    force = !a?.laid
      ? !!b?.laid
      : same && (!b?.laid || ((b.laid.ver ?? 0) > (a.laid.ver ?? 0) && b.laid.shape !== a.laid.shape));
  return {
    old,
    new: next,
    force,
    alignment: [place(s.ll), pointPlan(v, s.f)],
    from: !sameSidePt(a?.laid?.sideFrom, b?.laid?.sideFrom),
    to: !sameSidePt(a?.laid?.sideTo, b?.laid?.sideTo),
  };
}
const mapHop = (v: KanteVehicleHop) => ({
  from: place(ll(v.from ?? v.point ?? v.to)),
  to: place(ll(v.to ?? v.point ?? v.from)),
  seq: v.nextSeq ?? 0,
  len: wayLenM(v) || 1,
  duration: v.arr - v.dep,
});
interface DisplayStep {
  source: 'answer' | 'previous' | 'kept' | 'adjacent';
  rear: 'none' | 'keep' | 'arrival';
  f: number;
  speed: number;
  check: number | null;
  jump: boolean;
}
interface FadeStep {
  change: number | null;
  switch: boolean;
  stay: [number, number] | null;
}
type Picture<V extends KanteVehicleHop> = { v: V; s?: KanteShownVehicle<V> | null };
function displayFrame<V extends KanteVehicleHop>({ v, s }: Picture<V>, now: number, ms: number) {
  return {
    hop: mapHop(v),
    time: schedule(v, now),
    dt: s ? (ms - s.at) / 1000 : 0,
    rail: v.line?.mode === Mode.RAIL,
    snap: false,
    previous: s && { f: s.f, speed: s.v ?? 0, hop: v === s.rec ? undefined : mapHop(s.rec) },
    replacement: s && s.rec !== v ? replacement(s, v) : undefined,
  };
}
function showFleet<V extends KanteVehicleHop>(rows: Picture<V>[], now: number, ms: number): KanteShownVehicle<V>[] {
  if (!rows.length) return [];
  const ask = rulesNow();
  if (!ask)
    return rows.map(({ v, s }) => s ?? { rec: v, at: ms, f: clamp01(v.frac), ll: pointAtShare(v, clamp01(v.frac)) });
  const steps = ask<DisplayStep[]>('vehicle-map', { display: rows.map((p) => displayFrame(p, now, ms)) });
  const fades = [],
    indexes: number[] = [];
  const resolved = rows.map(({ v, s }, i) => {
    const { source, rear } = steps[i];
    const rec = source === 'answer' ? v : source === 'previous' ? s!.rec : keepWay(v, s!.rec, source === 'adjacent');
    const prev = rear === 'arrival' ? s?.rec : rear === 'keep' ? s?.prev : null;
    return { rec, prev };
  });
  const points = ask<Coordinate[]>('vehicle-map', {
    points: resolved.map(({ rec, prev }, i) => markerPlan(rec, prev, steps[i].f)),
  });
  const shown: KanteShownVehicle<V>[] = [];
  for (const [i, { rec, prev }] of resolved.entries()) {
    const { f, speed, check, jump } = steps[i],
      { s } = rows[i],
      at = geographic(points[i]);
    shown.push({ rec, f, at: ms, ll: at, prev, v: speed, strength: 1 });
    if (!s || (check == null && s.change == null)) continue;
    const test = check == null ? s.ll : check === f ? at : pointAtShare(rec, check);
    if (s.change == null && test[0] === s.ll[0] && test[1] === s.ll[1]) continue;
    indexes.push(i);
    fades.push({
      was: place(s.ll),
      at: place(test),
      jump,
      change: s.change,
      stay: displayFrame({ v: s.rec, s }, now, ms),
    });
  }
  if (fades.length) {
    const transitions = ask<FadeStep[]>('vehicle-map', { fade: fades });
    for (const [j, i] of indexes.entries()) {
      const { change, stay, switch: switched } = transitions[j],
        s = rows[i].s!;
      if (stay) {
        const [f, v] = stay;
        shown[i] = { ...s, at: ms, f, v, ll: f === s.f ? s.ll : pointAtShare(s.rec, f) };
      } else if (switched) shown[i].prev = null;
      shown[i].change = change;
      shown[i].strength = change == null ? 1 : Math.abs(1 - (2 * change) / CHANGE_S);
    }
  }
  return shown;
}
function showVehicle<V extends KanteVehicleHop>(
  s: KanteShownVehicle<V> | null | undefined,
  answer: V,
  tNow: number,
  ms: number,
): KanteShownVehicle<V> {
  return showFleet([{ v: hopAt(answer, tNow), s }], tNow, ms)[0];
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
    const moving = pos.state === PositionState.BETWEEN;
    const next = (moving ? pos.nextSeq : undefined) ?? nextCall(calls, pos.seq)?.seq;
    const from = calls?.find((c) => c.seq === pos.seq),
      to = calls?.find((c) => c.seq === next);
    const byCalls = moving && (pos.dep == null || pos.arr == null);
    const advance = {
      state: pos.state,
      now: tNow,
      t: pos.t,
      f: Number(pos.frac) || 0,
      next,
      dep: byCalls ? liveDep(from) : (pos.dep ?? liveDep(from)),
      arr: byCalls || !moving ? liveArr(to) : pos.arr,
    };
    return { ...pos, ...rulesNow()?.<Partial<KanteAdvancedPosition>>('vehicle-map', { advance }) };
  },
  rideKm(
    p: KanteAdvancedPosition | null | undefined,
    seqIdx: Map<number, number> | null | undefined,
    kms: (number | null | undefined)[],
    stopIdx: number[],
  ) {
    if (!p) return null;
    const at = (seq: number, k = seqIdx?.get(seq), m = k == null ? -1 : stopIdx.indexOf(k)) =>
      k == null || m < 0 || kms[m] == null ? null : [k, kms[m]];
    const progress = {
      state: p.state,
      from: at(p.seq),
      to: at(p.nextSeq ?? p.seq + 1),
      time: {
        now: 0,
        dep: 0,
        arr: p.dep != null && p.arr != null ? p.arr - p.dep : 0,
        anchor: [0, p.frac ?? 0],
        motion: p.way?.motion,
      },
    };
    type Progress =
      { km: number; at: number; from?: never; to?: never } | { km: number; at?: never; from: number; to: number };
    return rulesNow()?.<Progress | null>('vehicle-map', { progress }) ?? null;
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
    return rulesNow()?.<number>('vehicle-map', { glide: { shown, target, rate, dt, jump } }) ?? target;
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
  vehicleAt: (v: KanteVehicleHop, tNow: number): LngLat => pointAtShare(v, sample(v, tNow)?.[1] ?? clamp01(v.frac)),
  /** `aheadM`: so much of its way past its front as well, as far as that is known. */
  bodyAt: (
    v: KanteVehicleHop,
    f: number,
    lenM: number,
    prev?: KanteVehicleHop | null,
    backM = 0,
    aheadM = 0,
  ): LngLat[] | null => bodyAt(v, f, lenM, prev, backM, aheadM)?.points.map(geographic) ?? null,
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
function lineRules<T>(lines: object) {
  return rulesNow()?.<T>('search-intent', { lines });
}
export function lineQuery(text: string): LineQuery | null {
  const q = lineRules<LineQuery | null>({ parse: text });
  return q ? { mode: q.mode, cat: q.cat, num: q.num } : null;
}
const lineRow = (line: Line) => {
  const { category, number } = KANTE_LIVE.journeyLike(line);
  return { mode: line.mode, name: line.name, category, number };
};
export function lineMatches(q: LineQuery, line: Line): boolean {
  return lineRules<boolean>({ matches: { q, row: lineRow(line) } }) === true;
}
export const lineKey = (line: Partial<Line>) =>
  [line.mode || '', plainStr(line.category), plainStr(line.name), line.operator || ''].join('|');
export function groupLines<V extends Vehicle>(q: LineQuery, vehicles: V[], from: LngLat): LineGroup<V>[] {
  const rows = vehicles.map((v) =>
    v?.line
      ? {
          ...lineRow(v.line),
          key: lineKey(v.line),
          point: ll(v.point || v.from),
          sign: v.headsign,
          trip: v.tripId,
          date: v.serviceDate,
        }
      : {},
  );
  type Group = { indices: number[]; nearestKm: number; headsigns: string[] };
  const groups = lineRules<Group[]>({ groups: { q, from, rows } });
  return (groups ?? []).map(({ indices, nearestKm, headsigns }) => {
    const line = vehicles[indices[0]].line!;
    return { key: lineKey(line), line, vehicles: indices.map((i) => vehicles[i]), nearestKm, headsigns };
  });
}
export function nearestVehicle<V extends Vehicle>(vehicles: V[], you: LngLat, youKnown: boolean) {
  if (!vehicles.length) return null;
  const coord = (p?: Coord) => p && place(ll(p));
  const rows = vehicles.map((v) => [coord(v.point), coord(v.from), coord(v.to), coord(v.onward?.to)]);
  const ranked = rulesNow()?.<{ pick: number | null; coming: boolean; near: { index: number; metres: number }[] }>(
    'vehicle-map',
    { nearby: { at: place(you), known: youKnown, vehicles: rows } },
  );
  return ranked?.pick == null
    ? null
    : {
        v: vehicles[ranked.pick],
        coming: ranked.coming,
        near: ranked.near.slice(0, 3).map(({ index, metres }) => ({ v: vehicles[index], metres })),
      };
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
  const j = idx(p.nextSeq),
    stopped = p.state === PositionState.AT,
    start = pa[i],
    end = stopped ? start : pa[j],
    known = start != null && end != null && end >= start && (stopped || j > i);
  const a = stopped && trip.calls[i] ? quay(i) : pFrom || quay(i),
    b = p.to ? ll(p.to) : quay(j);
  const tripPoint = {
    state: p.state,
    f: Number(p.frac) || 0,
    path: known ? path.slice(start, end + 1).map(place) : [],
    from: a && place(a),
    to: b && place(b),
  };
  const at = rulesNow()?.<Coordinate | null>('vehicle-map', { tripPoint });
  return at ? geographic(at) : null;
}
export const legNow = (starts: (number | null)[], now: number) =>
  starts.reduce<number>((n, s, x) => (x > 0 && s != null && now >= s ? x : n), 0);
// Live vehicle fleet dimensions & spacing layout (folded from live-layout.ts)
export interface Make {
  length?: number;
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
const makes = new Map<string, Make>();
export function makeOf(line: Partial<Line>): Make {
  const key = [line.mode, line.category, line.operator, line.name].join('|');
  const had = makes.get(key);
  if (had) return had;
  const m = rulesNow()?.<Make>('formation', { fleet: { make: { line } } });
  if (!m) return { parts: [12], width: 2.5, cabs: 1, gap: 0, rail: false, road: false };
  return putCapped(makes, key, m, 500);
}
export const lengthOf = (m: Make) => m.length ?? m.parts.reduce((a, x) => a + x, 0) + m.gap * (m.parts.length - 1);
export class VehicleLayout<V extends LayoutVehicle> {
  depths = false;
  /** How large and of what a vehicle is: the new look has the real ones. */
  makes: (v: V, at: LngLat) => Make = (v) => makeOf(v.line);
  readonly shown = new Map<string, KanteShownVehicle<V>>();
  /** The one somebody sits in, where their phone has it; null: it goes by its times, as the others do. */
  own: (v: V, ms: number) => KanteShownVehicle<V> | null = () => null;
  protected ownKey = '';
  private traffic?: string;
  private frame = 0;
  static key(v: { tripId: string; serviceDate: string }) {
    return `${v.tripId}|${v.serviceDate}`;
  }
  forget(keep: Set<string>) {
    for (const k of this.shown.keys()) if (!keep.has(k)) this.shown.delete(k);
    if (!keep.size) this.traffic = undefined;
  }
  step(list: V[], tNow: number, ms: number, near?: (p: LngLat) => boolean) {
    this.ownKey = '';
    const rows: Picture<V>[] = [],
      keys: string[] = [];
    for (let i = 0, f = ++this.frame; i < list.length; i++) {
      const v = list[i],
        k = VehicleLayout.key(v),
        s = this.shown.get(k),
        own = this.own(v, ms);
      if (own) this.shown.set((this.ownKey = k), own);
      else if (!s || !near || !((i + f) % 8) || near(s.ll)) {
        const hop = v;
        // An unlocated answer must not invalidate the rest of the batch.
        const from = hop.from ?? hop.point ?? hop.to,
          to = hop.to ?? hop.point ?? from;
        if (!from || !to) continue;
        keys.push(k);
        rows.push({ v: hop.from && hop.to ? hop : { ...hop, from, to }, s });
      }
    }
    const active = activeHops(
      rows.map((r) => r.v),
      tNow,
    );
    rows.forEach((row, i) => {
      row.v = active[i];
    });
    showFleet(rows, tNow, ms).forEach((s, i) => this.shown.set(keys[i], s));
  }
  place(list: V[], ms: number, drawn: (p: LngLat, v: V, make: Make, reachM: number) => boolean | 'near'): Placed<V>[] {
    const ask = rulesNow();
    if (!ask) return [];
    const candidates = list.flatMap<Base<V>>((v, i) => {
      const k = VehicleLayout.key(v),
        s = this.shown.get(k);
      return s ? [{ i, k, s, v, make: this.makes(v, s.ll) }] : [];
    });
    const reach = ask<number[]>('vehicle-map', {
      reach: candidates.map(({ s, make }) => ({
        len: lengthOf(make),
        mode: s.rec.line?.mode ?? Mode.UNSPECIFIED,
        limits: [s.rec.way, s.rec.behind, s.rec.onward?.way, s.prev?.way].flatMap((w) =>
          w?.laid?.beyond ? [w.laid.beyond.before, w.laid.beyond.after] : [],
        ),
      })),
    });
    const visible: Base<V>[] = [];
    const items = candidates.flatMap((item, n) => {
      const { s, v, k, make } = item,
        seen = drawn(s.ll, v, make, reach[n]);
      if (!seen) return [];
      visible.push(item);
      return [
        {
          id: k,
          at: place(s.ll),
          speed: s.v ?? 0,
          width: make.width,
          plan: plan(s.rec, s.f, lengthOf(make), s.prev, make),
          dep: s.rec.dep,
          onward: s.rec.onward?.dep,
          own: k === this.ownKey,
          near: seen === 'near',
          change: s.change,
        },
      ];
    });
    type Probe = { i: number; ride: Ride; metres: number };
    type Row = { speed: number; change: number | null; body: Body | null };
    type Answer = { checks?: Probe[][]; state: string; rows: Row[] };
    const query = { clock: ms / 1000, items, state: this.traffic, draw: true, check: true };
    let answer = ask<Answer>('vehicle-map', { arrange: query });
    if (answer.checks) {
      const levels = answer.checks.map((pair) =>
        pair.map(({ i, ride, metres }) => ({
          under: onRide(ride, metres, onRoad(visible[i].s.rec), false, underground),
        })),
      );
      answer = ask<Answer>('vehicle-map', { arrange: { ...query, levels } });
    }
    this.traffic = answer.state;
    return visible.flatMap<Placed<V>>((item, n) => {
      if (items[n].near) return [];
      const { make } = item,
        { body, speed: u, change } = answer.rows[n];
      const s =
        change === item.s.change || change == null
          ? item.s
          : { ...item.s, change, strength: Math.abs(1 - (2 * change) / CHANGE_S) };
      if (!body) return [{ ...item, s, u, cars: null, tunnel: [] }];
      const [from, to] = body.seen,
        road = onRoad(s.rec);
      const cars = body.cars.slice(from, to).map(([a, b]): [LngLat, LngLat] => [geographic(a), geographic(b)]);
      const along = body.along.slice(from, to);
      const tunnel = along.map(([a, b]) => onRide(body.ride, (a + b) / 2, road, false, underground));
      const spots = this.depths
        ? along.flat().map((m) => onRide<TunnelSpot | null>(body.ride, m, road, null, depth))
        : null;
      const shown =
        from === 0 && to === make.parts.length
          ? make
          : {
              ...make,
              length: undefined,
              parts: make.parts.slice(from, to),
              looks: make.looks?.slice(from, to),
              doors: undefined,
            };
      return [{ ...item, s, make: shown, cars, tunnel, u, ends: spots?.some(Boolean) ? spots : null }];
    });
  }
}
/** Whether the vehicles are drawn again, `sinceMs` after the last time: a step of a pixel at most needs no more than 4 or 20 frames a second.
 * `pxPerS`: the fastest one in view on the screen, 0 with none. 4 ms early counts, as frames do not come exactly on time. */
export function repaintDue(
  sinceMs: number,
  { free, pxPerS, tilted }: { free: boolean; pxPerS: number; tilted: boolean },
): boolean {
  const repaint = { since: sinceMs / 1000, speed: pxPerS, tilted, free };
  return rulesNow()?.<boolean>('vehicle-map', { repaint }) ?? true;
}
export function mergeAnswer<V extends LayoutVehicle & { missed?: number }>(prev: V[], next: V[], misses = 2): V[] {
  const missed = {
    present: next.map(VehicleLayout.key),
    previous: prev.map((v) => ({ id: VehicleLayout.key(v), missed: v.missed ?? 0 })),
    limit: misses,
  };
  const kept = rulesNow()?.<[number, number][]>('vehicle-map', { missed }) ?? [];
  return next.concat(kept.map(([i, missed]) => ({ ...prev[i], missed })));
}
