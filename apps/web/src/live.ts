import { rulesNow } from './rules.ts';
import * as LiveWire from './live-wire.ts';
import { enginePosition, isLive, liveArr, liveDep, passings } from './live-position.ts';
import { clamp, cumKm, distKm, distM, pointAtKm, segAt } from './geo.ts';
import { showLine } from './line-colors.ts';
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
  /** How fast trains may go along it: by that the shared rules have them run. */
  limits?: Uint8Array | null;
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
  } & Partial<Pick<Vehicle, 'basis' | 'liveInfo' | 'forecastDep'>>;
export interface KanteRunOrWait {
  text: string;
  level: 'late' | 'tight' | 'ok';
}
type HopLine = {
  pts: LngLat[];
  cum: number[];
  complete?: boolean;
  drawn?: boolean;
  version?: number;
  tunnel?: Uint8Array | null;
  limits?: Uint8Array | null;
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
const MAX_BBOX_KM = 120;
const ROAD_MODES = new Set([Mode.BUS, Mode.ON_DEMAND]);
const hopLines = new Map<string, HopLine>(),
  refinedLines = new Map<string, HopLine>(),
  staleTunnels = new Set<string>();
const railTunnelLines = new Map<string, (WayTunnels & { complete: boolean }) | null>();
const laidHopLines = new WeakMap<LaidWay, HopLine>(),
  beyondHopLines = new WeakMap<LngLat[], HopLine>();
let refiner: LineRefiner | null = null,
  tunneler: Tunneler | null = null,
  stopMark: ((quay: LngLat, name: string) => LngLat | null) | null = null;
let linesVersion = 0,
  layUntil = Infinity,
  layLeft = false;
const liveInfoOf = (x: { liveInfo?: LiveInfo | null } | null | undefined): LiveInfo | null => x?.liveInfo || null;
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
  laidHopLines
    .set(laid, { pts: laid.pts, cum: laid.cum, complete: true, tunnel: laid.tunnel ?? null, limits: laid.limits })
    .get(laid)!;
const beyondLineOf = (pts: LngLat[]): HopLine =>
  beyondHopLines.get(pts) ?? beyondHopLines.set(pts, { pts, cum: cumKm(pts), complete: true }).get(pts)!;
const hopWayLine = (w: LaidHopWay | null | undefined, road: boolean): HopLine | null =>
  !w ? null : !road && w.laid && w.laid.pts.length >= 2 ? laidLineOf(w.laid) : w.path ? hopLine(w.path, road) : null;
const decodePolyline = (s: string) => decodePath(s, HOP_PRECISION);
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
type Coordinate = [number, number];
const place = ([x, y]: LngLat): Coordinate => [y, x];
const geographic = ([lat, lon]: Coordinate): LngLat => [lon, lat];
type Ride = { now: number; behind: number | null; next: number | null; length: number; back: number };
type LineRecord = { line: HopLine; path: string };
const handles = new WeakMap<LngLat[], number>();
const registered = new Map<number, LineRecord>();
let oldest = 1;
function register(line: HopLine, path = '') {
  const hit = handles.get(line.pts);
  if (hit && hit >= oldest) return hit;
  const limits = line.limits && Array.from(line.limits),
    info = rulesNow()?.<number[]>('vehicle-map', { register: { points: line.pts.map(place), cum: line.cum, limits } });
  if (!info) return;
  while (oldest < info[1]) registered.delete(oldest++);
  handles.set(line.pts, info[0]);
  registered.set(info[0], { line, path });
  return info[0];
}
/** Where the cab of a tram of a line halts at a stop. */
export function tramMark(line: Partial<Line> | null | undefined, quay: Coord | null | undefined): number[] | null {
  const at = quay && line?.mode === Mode.TRAM && stopMark?.(ll(quay), line.name ?? '');
  return at ? place(at) : null;
}
/** How the engine found a train's times: by that the shared rules say when it most likely runs. */
export const forecastOf = (v: KanteVehicleHop) =>
  v.line?.mode === Mode.RAIL
    ? {
        category: v.line.category ?? '',
        basis: v.basis ?? 0,
        observedSeq: v.liveInfo?.observedSeq,
        observedKind: v.liveInfo?.observedKind ?? 0,
        dep: v.forecastDep,
        onward: v.onward?.forecastDep,
      }
    : null;
/** A number for a path as the engine sent it, however well that is laid by now. */
const paths = new Map<string, number>();
let pathCount = 0;
function measuredWay(way: LaidHopWay | null | undefined, road: boolean, body: boolean) {
  const line = hopWayLine(way, road);
  if (!way?.path || !line) return;
  if (body) line.drawn = true;
  const id = register(line, way.path);
  if (!id) return;
  const [start, end] = spanOf(way),
    laid = road ? null : way.laid,
    b = laid?.beyond;
  return {
    id,
    start,
    end,
    key: paths.get(way.path) ?? putCapped(paths, way.path, ++pathCount, 9000),
    laid: laid ? [laid.ver ?? 0, laid.shape ?? id] : undefined,
    sides: laid && [laid.sideFrom, laid.sideTo].map((p) => (p ? place(p) : null)),
    ...(b && {
      before: b.before,
      after: b.after,
      tail: b.start?.length ? register(beyondLineOf(b.start)) : undefined,
      lead: b.end?.length ? register(beyondLineOf(b.end)) : undefined,
    }),
  };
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
export const KANTE_LIVE = {
  MAX_BBOX_KM,
  liveInfoOf,
  isLive,
  liveArr,
  liveDep,
  depMeasured,
  nextCall,
  decodePolyline,
  /** Has the roads under a bus's ways looked for, for the frame that will draw it. */
  layRoads: (v: KanteVehicleHop) =>
    onRoad(v) && [v.way, v.onward?.way, v.behind].forEach((w) => w?.path && hopLine(w.path, true)),
  advance(
    pos: Position | null | undefined,
    calls: StopCall[] | null | undefined,
    tNow: number,
  ): KanteAdvancedPosition | null {
    if (!pos || pos.seq == null) return null;
    const ask = rulesNow(),
      moved = ask && LiveWire.advance(ask, { now: tNow, position: enginePosition(pos), calls: passings(calls) });
    return moved ? { ...pos, ...moved, nextSeq: moved.nextSeq ?? undefined } : { ...pos };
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
    const { category, number } = showLine(line);
    return { category, number, operator: line?.operator || '', name: line?.name || '', to: to || '' };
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
function lineRules<T>(lines: object) {
  return rulesNow()?.<T>('search-intent', { lines });
}
export function lineQuery(text: string): LineQuery | null {
  const q = lineRules<LineQuery | null>({ parse: text });
  return q ? { mode: q.mode, cat: q.cat, num: q.num } : null;
}
const lineRow = (line: Line) => ({
  mode: line.mode,
  name: line.name,
  category: line.category,
  operator: line.operator,
});
export function lineMatches(q: LineQuery, line: Line): boolean {
  return lineRules<boolean>({ matches: { q, row: lineRow(line) } }) === true;
}
export const lineKey = (line: Partial<Line>) => showLine(line).key;
export function groupLines<V extends Vehicle>(q: LineQuery, vehicles: V[], from: LngLat): LineGroup<V>[] {
  const rows = vehicles.map((v) =>
    v?.line
      ? {
          ...lineRow(v.line),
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
  /** Metres from the floor of a cabin to its rope. */
  arm?: number;
}
/** Which model a part is (src/app/fleet.ts): `turned`: its rear runs ahead; `joined`: one can walk on into the next. */
export interface Look {
  car: number;
  turned: boolean;
  width: number;
  height: number;
  joined: boolean;
  /** What joins it to the next one: how wide, and from which height to which (m). */
  join?: [number, number, number] | null;
}
export type LayoutVehicle = KanteVehicleHop & { tripId: string; serviceDate: string; line: Partial<Line>; t: number };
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
/** One as the map draws it: a row of the engine's `vehicles` channel (docs/map-engine.md), and how it goes. */
export interface VehicleRow {
  id: string;
  mode: Mode;
  at: Coordinate;
  f: number;
  seq: number;
  from: Coordinate;
  to: Coordinate;
  stands: boolean;
  speed: number;
  change: number | null;
  strength: number;
  stale: boolean;
  ride?: Ride;
  lie?: { rear: number; middle: number; along: [number, number][]; toward: Coordinate };
  cars?: [Coordinate, Coordinate][];
  seen?: [number, number];
}
/** A vehicle where a phone has it. `jumped`: that is suddenly somewhere else; `entry`: because they have only just been found in it. */
export type OwnDrawn<V> = { rec: V; f: number; speed: number; jumped: boolean; entry: boolean };
export type ShownVehicle = Pick<VehicleRow, 'at' | 'f' | 'seq' | 'stands' | 'speed' | 'change' | 'strength'>;
export interface Placed<V extends LayoutVehicle> {
  v: V;
  k: string;
  row: VehicleRow;
  at: LngLat;
  /** Those of its parts that are seen. */
  make: Make;
  cars: [LngLat, LngLat][] | null;
  tunnel: boolean[];
  /** Where there are bridges and tunnels: what each end of a part, or the badge, is on. */
  ends: (TunnelSpot | null)[] | null;
}
type Metres = [number, number, number];
/** A part of one in space (engine/rust/crates/coach): metres round the asked place, to the east, to the north and above the sea. */
export interface StoodCoach {
  part: number;
  rear: Metres;
  front: Metres;
  width: number;
  height: number;
  /** As in app/model-shaders.ts. */
  flags: number;
  /** Its number in the list of cars; -1: a plain shape. */
  car: number;
  /** Metres to the next part it is joined to, 0: none. */
  link: number;
  /** What joins them: from this one's front, and to the next one's rear. */
  joint?: { rear: Metres; front: Metres; width: number; height: number };
}
export interface FleetView<V extends LayoutVehicle = LayoutVehicle> {
  /** West, south, east, north; without it all of them are in it. */
  box?: KanteBbox;
  /** Metres round it in which something of one may be seen. */
  pad?: number;
  zoom: number;
  focus?: string | null;
  /** Not yet, whether in view or not. */
  hides?: (v: V, k: string) => boolean;
  /** Reduced motion: the one they sit in neither fades nor glides. */
  calm?: boolean;
}
type Sent = { v: LayoutVehicle; make: Make; ways: string };
/**
 * The vehicles of a map. Who is on it, where each is and how they lie are the shared fleet's (engine/rust/crates/rules,
 * vehicle_map/fleet.rs); this tells it of the lines the page has laid, and of tunnels.
 */
export class VehicleFleet<V extends LayoutVehicle> {
  depths = false;
  /** How large and of what a vehicle is: the new look has the real ones. */
  makes: (v: V, at: LngLat) => Make = (v) => makeOf(v.line);
  /** What it looks like, for its row. */
  look: (v: V) => object = () => ({});
  /** The one somebody sits in, where their phone has it; null: it goes by its times, as the others do. */
  own: (v: V, ms: number) => OwnDrawn<V> | null = () => null;
  /** One of the journey under way: it goes by its times as they were told, as all that is said of that journey does. */
  isRidden: (k: string) => boolean = () => false;
  private id: number | null = null;
  private sent = new Map<string, Sent>();
  static key(v: { tripId: string; serviceDate: string }) {
    return `${v.tripId}|${v.serviceDate}`;
  }
  private ask<T>(what: object): T | null {
    const ask = rulesNow();
    if (!ask) return null;
    this.id ??= ask<number>('vehicle-map', { fleet: [0, 'open'] });
    return ask<T>('vehicle-map', { fleet: [this.id, what] });
  }
  /** Which of an answer's are on the map, and which of the others stay on it; null: a later one was here before. */
  answer(q: {
    scope: string;
    time: number;
    clock: number;
    at: LngLat;
    rows: { v: LayoutVehicle; tier?: number }[];
    hold?: string[];
  }): { show: number[]; keep: string[] } | null {
    const rows = q.rows.flatMap(({ v, tier }, i) => {
        const p = v.point ?? v.from ?? v.to;
        return p ? [{ i, id: VehicleFleet.key(v), at: place(ll(p)), tier }] : [];
      }),
      got = this.ask<{ show: number[]; keep: string[] }>({ answer: { ...q, at: place(q.at), rows } });
    return got && { ...got, show: got.show.map((n) => rows[n].i) };
  }
  keep(keys: string[]) {
    this.sent = new Map([...this.sent].filter(([k]) => keys.includes(k)));
    this.ask({ keep: keys });
  }
  private told(v: V, make: Make, body: boolean) {
    const road = onRoad(v),
      likely = this.isRidden(VehicleFleet.key(v)) ? null : forecastOf(v),
      at = (q?: Coord) => q && place(ll(q)),
      [way, behind, next] = [v.way, v.behind, v.onward?.way].map((w) => measuredWay(w, road, body)),
      marks = [v.from, v.to, v.onward?.to].map((q) => tramMark(v.line, q));
    return {
      ways: `${way?.id},${behind?.id},${next?.id},${marks},${!likely}`,
      row: () => ({
        id: VehicleFleet.key(v),
        mode: v.line.mode,
        from: at(v.from),
        to: at(v.to),
        point: v.laidPoint ? place(v.laidPoint) : at(v.point),
        seq: v.nextSeq,
        dep: v.dep,
        arr: v.arr,
        anchor: v.frac != null && v.t != null ? [v.t, v.frac] : undefined,
        motion: v.way?.motion,
        likely,
        way,
        behind,
        onward: v.onward?.to && {
          to: at(v.onward.to),
          seq: v.onward.nextSeq,
          dep: v.onward.dep,
          arr: v.onward.arr,
          motion: v.onward.way?.motion,
          way: next,
        },
        goesOn: v.goesOn,
        marks,
        make,
        look: this.look(v),
      }),
    };
  }
  /** Moves them on to `now` (the engine's clock, s); `clock`: this page's. How those in view lie, and who is gone. */
  frame(list: V[], now: number, clock: number, view: FleetView<V>, ms = clock * 1000) {
    const by = new Map<string, V>(),
      news: object[] = [],
      sent = new Map<string, Sent>(),
      sights: Record<string, number> = {};
    let own: object | undefined;
    for (const v of list) {
      const k = VehicleFleet.key(v),
        p = v.point ?? v.from ?? v.to;
      if (!p) continue;
      by.set(k, v);
      const make = this.makes(v, ll(p)),
        { ways, row } = this.told(v, make, view.zoom >= 15),
        had = this.sent.get(k);
      if (had?.v !== v || had.make !== make || had.ways !== ways) news.push(row());
      sent.set(k, { v, make, ways });
      if (view.hides?.(v, k)) sights[k] = 0;
      const on = this.own(v, ms);
      if (on) {
        const { rec, ...how } = on;
        own = { record: this.told(rec, make, true).row(), ...how, reduced: view.calm };
      }
    }
    this.sent = sent;
    if (news.length) this.ask({ put: { rows: news, clock } });
    const box = view.box && [view.box[1], view.box[0], view.box[3], view.box[2]],
      step = { now, clock, view: box, focus: view.focus, own },
      picture = { ...view, view: box, clock, sights, check: true, rides: this.depths };
    type Probe = { id: string; ride: Ride; metres: number };
    type Answer = { checks?: Probe[][]; rows?: VehicleRow[]; fastest?: number; gone?: string[] };
    let got = this.ask<Answer>({ frame: [step, picture] });
    const gone = got?.gone ?? [];
    gone.forEach((k) => sent.delete(k));
    if (got?.checks) {
      const levels = got.checks.map((pair) =>
        pair.map(({ id, ride, metres }) => ({ under: onRide(ride, metres, onRoad(by.get(id)!), false, underground) })),
      );
      got = this.ask<Answer>({ place: { ...picture, levels } });
    }
    const placed = (got?.rows ?? []).flatMap((row): Placed<V>[] => {
      const v = by.get(row.id);
      if (!v) return [];
      const { ride, lie } = row,
        road = onRoad(v),
        full = this.sent.get(row.id)!.make,
        [from, to] = row.seen ?? [0, 0],
        along = lie?.along.slice(from, to) ?? [],
        at = (m: number) => onRide<TunnelSpot | null>(ride!, m, road, null, depth),
        spots = this.depths && ride ? (along.length ? along.flat() : [lie!.middle]).map(at) : null;
      return [
        {
          v,
          k: row.id,
          row,
          at: geographic(row.at),
          make:
            along.length === full.parts.length || !along.length
              ? full
              : {
                  ...full,
                  length: undefined,
                  parts: full.parts.slice(from, to),
                  looks: full.looks?.slice(from, to),
                  doors: undefined,
                },
          cars: along.length
            ? row.cars!.slice(from, to).map(([a, b]): [LngLat, LngLat] => [geographic(a), geographic(b)])
            : null,
          tunnel: ride ? along.map(([a, b]) => onRide(ride, (a + b) / 2, road, false, underground)) : [],
          ends: spots?.some(Boolean) ? spots : null,
        },
      ];
    });
    return { placed, fastest: got?.fastest ?? 0, gone };
  }
  /** The parts of those that were placed last, round `zero`; `scale`: pixels a metre. `heights`: above the sea, of the rear and the front of each part that is seen, or of the mark; without them the map lies flat. */
  coaches(
    placed: Placed<V>[],
    { zero, zoom, scale }: { zero: LngLat; zoom: number; scale: number },
    heights: [number, number][][] | null,
  ): StoodCoach[][] {
    const rows = placed.map(({ k, row, cars }, i) => ({
      id: k,
      seas: heights && [
        ...Array<null>(cars ? row.seen![0] : 0)
          .fill(null)
          .map(() => [null, null]),
        ...heights[i],
      ],
    }));
    const got = this.ask<({ coaches: StoodCoach[] } | null)[]>({ coaches: { zero: place(zero), zoom, scale, rows } });
    return placed.map((_, i) => got?.[i]?.coaches ?? []);
  }
  /** Where some are, or all of them. */
  shown(keys?: string[]): Record<string, ShownVehicle> {
    return this.ask<Record<string, ShownVehicle>>({ shown: keys ?? null }) ?? {};
  }
  /** The line one covers whose middle is at the share `f` of its way. */
  line(k: string, f: number, len: number): LngLat[] | null {
    return this.ask<{ points: Coordinate[] } | null>({ body: { id: k, f, len } })?.points.map(geographic) ?? null;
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
export type AskedBox = { box: KanteBbox; size: number };
/** The box to ask the engine for so that `view` is covered: the last one while that does. null: it is too large. */
export function coverBox(view: KanteBbox, had: AskedBox | null): (AskedBox & { same: boolean }) | null {
  const flip = ([a, b, c, d]: number[]): KanteBbox => [b, a, d, c],
    cover = { view: flip(view), had: had && [flip(had.box), had.size] },
    got = rulesNow()?.<(AskedBox & { same: boolean }) | null>('vehicle-map', { cover });
  return got ? { ...got, box: flip(got.box) } : null;
}
