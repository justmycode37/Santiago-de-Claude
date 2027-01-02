import { rulesNow } from './rules.ts';
import * as LiveWire from './live-wire.ts';
import { enginePosition, isLive, liveArr, liveDep, passings } from './live-position.ts';
import { clamp, cumKm, distKm, distM, pointAtKm, segAt } from './geo.ts';
import { showLine } from './line-colors.ts';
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
export interface KanteRunOrWait {
  text: string;
  level: 'late' | 'tight' | 'ok';
}
const liveInfoOf = (x: { liveInfo?: LiveInfo | null } | null | undefined): LiveInfo | null => x?.liveInfo || null;
const depMeasured = (info: LiveInfo | null | undefined, seq: number | null | undefined) =>
  !!info &&
  seq != null &&
  info.observedSeq === seq &&
  (info.observedKind === ObservedKind.DEP || info.observedKind === ObservedKind.ARR_AND_DEP);
const nextCall = (calls: StopCall[] | null | undefined, seq: number) =>
  (calls || []).filter((c) => c && c.seq > seq && !c.skipped).sort((x, y) => x.seq - y.seq)[0] || null;
type Coordinate = [number, number];
const place = ([x, y]: LngLat): Coordinate => [y, x];
const geographic = ([lat, lon]: Coordinate): LngLat => [lon, lat];
const vehicleRule = <T>(question: object) => rulesNow()?.<T>('vehicle-map', question);
export const KANTE_LIVE = {
  liveInfoOf,
  isLive,
  liveArr,
  liveDep,
  depMeasured,
  nextCall,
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
export const legNow = (starts: (number | null)[], now: number) =>
  starts.reduce<number>((n, s, x) => (x > 0 && s != null && now >= s ? x : n), 0);
