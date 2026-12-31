// Indoor router, rail layout loader, journey walk clipper, and place-word splitter for 3D stations (DOM-free at load).
import { floorNumber, platformKey } from './station-identity.ts';
import { loadRules, rulesNow } from './rules.ts';
import { nowMs } from './now.ts';
import { swissDate } from './swiss-time.ts';
import { stationFrame, type Frame } from './geo.ts';
import { cumLength } from './geom2d.ts';
import { isRailLayout } from './station-layout.ts';
import { askShape, type StationShape } from './station-shape.ts';
import { decodeLayout, stationText } from './station-layout-decode.ts';
import type { TrainLayout, UsualTrain } from './train-layout.ts';
export type StationRouteXY = XY | XYL;
export type StationRouteDate = string | Date;
export interface StationRouteStopRef {
  uic?: string | number | null;
  ref?: string | number | null;
  sector?: string | null;
  at?: XY | null;
}
/** What the timetable knows of a place. The rules find the floor and the bay in the model. */
interface StationRouteEvidence {
  /** The number of the floor on signs, not the model's id. */
  number?: number | null;
  /** Of a bay without a number: its stop, and so far (m) from there it may lie. */
  uic?: string | null;
  tolerance?: number | null;
  /** On the street: an entrance right there is the way in. */
  outside?: boolean;
}
/** `spot`: `ll` is where the train or bus stands at the platform: the way starts or ends right there, not anywhere along the platform. */
export type StationRouteEndpoint = StationRouteEvidence & StationRoutePlace;
type StationRoutePlace =
  | {
      stop: StationRouteStopRef;
      xy?: StationRouteXY;
      ll?: LngLat;
      spot?: boolean;
      level?: number | null;
      node?: undefined;
      entrance?: undefined;
    }
  | { node: number; stop?: undefined; entrance?: undefined; xy?: undefined; ll?: undefined; level?: undefined }
  | { entrance: string; stop?: undefined; node?: undefined; xy?: undefined; ll?: undefined; level?: undefined }
  | {
      xy: StationRouteXY;
      level?: number | null;
      stop?: undefined;
      node?: undefined;
      entrance?: undefined;
      ll?: undefined;
    }
  | { ll: LngLat; level?: number | null; stop?: undefined; node?: undefined; entrance?: undefined; xy?: undefined };
/** A train as an end of a walk, by the doors of each coach in question. `exact`: right at a door, not only in its sector. */
export type StationTrainEnd = {
  stop: StationRouteStopRef;
  doors: { xy: XY; sector?: string | null }[][];
  exact?: boolean;
};
/** The shortest walk between two coaches and the doors it takes. `rank`: how it compares with others. */
export type StationDoorWalk = { from: number; to: number; seconds: number; rank: number };
export interface StationRoutePrefs {
  stepFree?: boolean;
  fewerStairs?: boolean;
  noEscalators?: boolean;
  wheelchair?: boolean;
  walkKmh?: number;
  date?: StationRouteDate | null;
  /** The walk of a journey: only between places the model surely has. */
  timed?: boolean;
}
export type StationRouteStepKind = StationEdgeKind | 'arrive';
export type StationRouteTurn = 'left' | 'right' | 'bear-left' | 'bear-right' | 'straight' | 'around';
export type StationRouteConnectorKind = Exclude<StationEdgeKind, 'walk'>;
export interface StationRouteStep {
  kind: StationRouteStepKind;
  from: number;
  to: number;
  level: number;
  toLevel: number;
  dir: 'up' | 'down' | null;
  len: number;
  seconds: number;
  text: string;
  turn?: StationRouteTurn;
  place?: string;
  warn?: true;
  sector?: string;
}
export type StationRouteRelaxed = 'wheelchair' | 'stepFree' | 'noEscalators';
export interface StationRouteClosure {
  what: 'stop' | 'entrance' | 'edge' | 'connector' | 'area';
  kind?: StationEdgeKind | StationArea['kind'];
  name?: string;
  ref?: string;
  uic?: string;
  mode?: StationMode;
  note?: string;
  from?: string;
  until?: string;
}
export interface StationRouteAssumed {
  sector?: string;
  xy: XY;
  text: string;
}
export interface StationRoutePath {
  points: XYL[];
  dists?: number[];
  steps?: StationRouteStep[];
}
export interface StationRouteResult {
  points: XYL[];
  nodes: number[];
  length: number;
  seconds: number;
  steps: StationRouteStep[];
  dists: number[];
  edges: number[];
  /** `points` are the line somebody walks on the floors, not the graph's. */
  laid?: true;
  fromDist: number;
  toDist: number;
  same?: true;
  relaxed?: StationRouteRelaxed[];
  closed?: StationRouteClosure[];
  incomplete?: true;
  throughClosed?: true;
  blocked?: true;
  fromAssumed?: StationRouteAssumed;
  toAssumed?: StationRouteAssumed;
  notice?: string;
  fromStop?: StationStop;
  toStop?: StationStop;
  fromSectors?: string[];
  toSectors?: string[];
  fromAt?: boolean;
  toAt?: boolean;
}
export interface StationRouteSnap {
  index: number;
  t: number;
  point: XYL;
  dist: number;
  along: number;
  remaining: number;
  step: number;
  progress?: number;
}
export interface StationRouteSnapHint {
  along?: number;
  index?: number;
  t?: number;
  progress?: number;
  level?: number;
}
export interface StationRouteSectorTime {
  name: string;
  seconds: number;
  length: number;
  via: StationRouteConnectorKind | null;
  warn?: true;
}
export interface StationRouteSectorTimes {
  best: string;
  sectors: StationRouteSectorTime[];
  spreadSeconds: number;
}
export type StationRouteWhy =
  'unknown-stop' | 'unknown-entrance' | 'unknown-node' | 'unknown-position' | 'not-connected' | 'closed';
export type StationRouteGraphPlace =
  { node: number; edge?: undefined; s?: undefined } | { edge: number; s: number; node?: undefined };
export interface StationRouteCandidateInfo {
  point: XYL;
  dist: number;
  stop?: StationStop;
  closedStop?: boolean;
  onPlatform?: boolean;
  entrance?: StationEntrance;
  closedEntrance?: boolean;
  sectors?: string[];
  at?: boolean;
}
export type StationRouteCandidate = StationRouteGraphPlace & StationRouteCandidateInfo;
export type StationRouteClosedValue = StationClosure | boolean | null;
type WalkDir = { coords: LngLat[]; text: string; connector?: string };
export interface StationJourneyWalk {
  walks: {
    coords: LngLat[];
    levels?: (number | null)[];
    dirs?: WalkDir[];
    approx?: boolean;
    approxFrom?: number | null;
    approxTo?: number | null;
  }[];
  boarding: boolean;
}

type End = StationRouteGraphPlace & Omit<StationRouteCandidateInfo, 'dist'> & { dist?: number };
type RouteEnd = StationRouteEndpoint | null | undefined;
type Prepared = { id: number };
const pt3 = (p: readonly number[]): XYL => [p[0], p[1], p[2] || 0];
const lerp3 = (a: readonly number[], b: readonly number[], t: number): XYL => [
  a[0] + t * (b[0] - a[0]),
  a[1] + t * (b[1] - a[1]),
  (a[2] || 0) + t * ((b[2] || 0) - (a[2] || 0)),
];
const validDay = (s: unknown): s is string => typeof s === 'string' && /^\d{4}-\d{2}-\d{2}/.test(s);
const dateKey = (d?: StationRouteDate | null): string =>
  d instanceof Date && !isNaN(d.getTime()) ? swissDate(d.getTime()) : validDay(d) ? d.slice(0, 10) : swissDate(nowMs());
const frames = new WeakMap<StationModel, Frame>();
const frameOf = (m: StationModel) =>
  ((f) =>
    f && f.origin[0] === m.origin[0] && f.origin[1] === m.origin[1]
      ? f
      : frames.set(m, stationFrame(m.origin)).get(m)!)(frames.get(m));
const toLocal = (model: StationModel, ll: LngLat): XY => frameOf(model).toXY(ll);
/** Metres over the street of a level, or between two on the stairs. */
export function z({ heights }: Pick<StationModel, 'heights'>, level: number): number {
  const i = Math.max(
      1,
      heights.findIndex((h, i) => i && h[0] >= level),
    ),
    [a, b] = [heights[i - 1], heights[i]];
  return a[1] + ((level - a[0]) * (b[1] - a[1])) / (b[0] - a[0]);
}
// ---------- Prepared model & closures ----------
const opened = new WeakMap<StationModel | StationSolid, Prepared>();
/** Opens a station at the rules: with its floors, to draw it. */
export function openStation(model: StationModel, solid?: StationSolid): Prepared {
  const known = opened.get(solid ?? model);
  if (known) return known;
  const station = rulesNow()!<Prepared>('ways', { load: { model, solid } });
  opened.set(solid ?? model, station);
  return station;
}
/** The station as the rules know it, or nothing if its graph cannot be read. */
export function prepare(model: StationModel): Prepared | null {
  try {
    return openStation(model);
  } catch {
    return null;
  }
}
/** What is closed on a day, as places in the lists of the model, and its notices. */
export interface StationClosures {
  stops: number[];
  entrances: number[];
  areas: number[];
  connectors: number[];
  edges: number[];
  notices: StationNotice[];
}
const closures = (model: StationModel, date?: StationRouteDate | null): StationClosures =>
  ask(model, 'closures', null, null, { date }).closures ?? {
    stops: [],
    entrances: [],
    areas: [],
    connectors: [],
    edges: [],
    notices: [],
  };
/** The model's floors of places whose floors are known by their numbers. */
const floors = (model: StationModel, places: Places): (number | null)[] =>
  ask(model, 'floors', { raw: places }, null).floors ?? places.map(() => null);
/** Where trains, trams and buses stand (train-layout.ts). */
const vehicles = (model: StationModel, what: 'train' | 'vehicle' | 'usual', raw: object): Reply =>
  ask(model, what, { raw }, null);
/** The best doors for a walk to a train, from one, or from train to train: from each coach (or the place) to each. */
function doors(model: StationModel, from: DoorEnd, to: DoorEnd, prefs?: StationRoutePrefs | null) {
  const { walks = [], best } = ask(model, 'doors', from, to, prefs);
  return { walks, best };
}
type Match = Omit<End, 'stop' | 'entrance'> & { stop?: number; entrance?: number };
type Directions = Omit<StationRouteResult, 'fromStop' | 'toStop'> & {
  fromStop: number | null;
  toStop: number | null;
};
type Reply = {
  closures?: StationClosures;
  floors?: (number | null)[];
  route?: { incomplete: boolean; through: boolean };
  directions?: Directions;
  fail?: StationRouteWhy;
  ends?: Match[];
  times?: StationRouteSectorTimes;
  layout?: TrainLayout | null;
  layouts?: UsualTrain[];
  walks?: (StationDoorWalk | null)[][];
  best?: [from: number, to: number] | null;
};
type DoorEnd = RouteEnd | StationTrainEnd;
function queryOf(model: StationModel, from: DoorEnd, to: DoorEnd, prefs?: StationRoutePrefs | null) {
  const endpoint = (e: DoorEnd) => {
    if (!e || 'doors' in e || !e.ll) return e;
    const xy = toLocal(model, e.ll);
    const stop = e.stop && e.spot ? { ...e.stop, at: e.stop.at ?? xy } : e.stop;
    const { level, number, uic, tolerance, outside } = e;
    return { stop, xy: e.xy ?? xy, level, number, uic, tolerance, outside };
  };
  return { from: endpoint(from), to: endpoint(to), prefs: { ...prefs, day: dateKey(prefs?.date) } };
}
type Places = { xy?: XY; number: number }[];
function ask(
  model: StationModel,
  what: string,
  from: DoorEnd | { raw: object },
  to: DoorEnd,
  prefs?: StationRoutePrefs | null,
): Reply {
  const rules = rulesNow();
  if (!rules || !model?.graph) return { fail: 'unknown-position' };
  const station = prepare(model);
  if (!station) return { fail: 'unknown-position' };
  const query = from && 'raw' in from ? { from: from.raw } : queryOf(model, from, to, prefs);
  return rules<Reply>(what === 'steps' ? 'station-steps' : 'ways', { ask: { what, ...query, id: station.id } });
}
const candidate = (m: StationModel, hit: Match) =>
  ({
    ...hit,
    stop: hit.stop == null ? undefined : m.stops[hit.stop],
    entrance: hit.entrance == null ? undefined : m.entrances[hit.entrance],
  }) as StationRouteCandidate;
function resolve(model: StationModel, from: RouteEnd, date?: StationRouteDate | null) {
  return (ask(model, 'resolve', from, null, { date }).ends ?? []).map((c) => candidate(model, c));
}
function sectorTimes(model: StationModel, from: RouteEnd, to: RouteEnd, prefs?: StationRoutePrefs | null) {
  const times = ask(model, 'sectors', from, to, prefs).times;
  if (!times) return null;
  // The Rules door sorts JSON fields. Keep the web API's serialized order for station snapshots.
  times.sectors = times.sectors.map(({ name, seconds, length, via, warn }) => ({
    name,
    seconds,
    length,
    via,
    ...(warn && { warn }),
  }));
  return times;
}
const levelName = (model: StationModel, level: number) =>
  rulesNow()!<string>('station-steps', { level: { levels: model.levels ?? [], at: level } });

// ---------- The line somebody walks ----------
const shapes = new WeakMap<StationModel, Map<string, StationShape>>(),
  coming = new WeakMap<StationModel, Map<string, Promise<boolean>>>(),
  SHAPES = 30;
type Asked = [from: RouteEnd, to: RouteEnd, prefs?: StationRoutePrefs | null];
/** Has the line of a walk worked out beside the page; from then on route() gives it. False: route() stays as it was. */
async function shape(model: StationModel, solid: StationSolid, ...[from, to, prefs]: Asked): Promise<boolean> {
  if (!model.graph) return false;
  const query = queryOf(model, from, to, prefs),
    key = JSON.stringify(query),
    known = shapes.get(model) ?? shapes.set(model, new Map()).get(model)!;
  if (known.has(key)) return false;
  // (who asks again while it is being worked out waits for the same answer)
  const open = coming.get(model) ?? coming.set(model, new Map()).get(model)!,
    before = open.get(key);
  if (before) return before;
  const answer = askShape(model, solid, { what: 'walk', ...query }).then((line) => {
    open.delete(key);
    if (!line) return false;
    if (known.size >= SHAPES) known.delete(known.keys().next().value!);
    known.set(key, line);
    return true;
  });
  open.set(key, answer);
  return answer;
}
/** The line as it is walked in the place of the graph's. Steps, metres and edges keep their parts of it. */
function lay(r: StationRouteResult, { pts, segs, starts, dists }: StationShape) {
  if (
    starts.length !== r.edges.length + 1 ||
    starts.length !== r.dists.length ||
    starts.some((k, i) => dists[k] !== r.dists[i]) ||
    r.steps.some((s) => starts[s.from] === undefined || starts[s.to] === undefined)
  )
    return;
  r.edges = segs.map((s) => r.edges[s]);
  r.points = pts;
  r.dists = dists;
  r.laid = true;
  for (const s of r.steps) [s.from, s.to] = [starts[s.from], starts[s.to]];
}
// ---------- Route, warm, why & sectorTimes ----------
function route(
  model: StationModel,
  from: RouteEnd,
  to: RouteEnd,
  prefs?: StationRoutePrefs | null,
): StationRouteResult | null {
  const r = ask(model, 'steps', from, to, prefs).directions;
  if (!r) return null;
  // Restore the web API's serialized field order after the JSON door.
  const steps = r.steps.map(
    ({ kind, from, to, level, toLevel, dir, len, seconds, text, warn, turn, place, sector }) => ({
      kind,
      from,
      to,
      level,
      toLevel,
      dir,
      len,
      seconds,
      text,
      ...(warn && { warn }),
      ...(turn && { turn }),
      ...(place && { place }),
      ...(sector && { sector }),
    }),
  );
  const assumed = ({ xy, sector, text }: StationRouteAssumed) => ({ xy, ...(sector && { sector }), text });
  const out: StationRouteResult = {
    points: r.points,
    nodes: r.nodes,
    length: r.length,
    seconds: r.seconds,
    steps,
    dists: r.dists,
    edges: r.edges,
    fromDist: r.fromDist,
    toDist: r.toDist,
    ...(r.same && { same: r.same }),
    ...(r.fromStop != null && { fromStop: model.stops[r.fromStop] }),
    ...(r.toStop != null && { toStop: model.stops[r.toStop] }),
    ...(r.fromSectors && { fromSectors: r.fromSectors }),
    ...(r.toSectors && { toSectors: r.toSectors }),
    ...(r.fromAt && { fromAt: true }),
    ...(r.toAt && { toAt: true }),
    ...(r.incomplete && { incomplete: r.incomplete }),
    ...(r.throughClosed && { throughClosed: r.throughClosed }),
    ...(r.blocked ? { blocked: true as const } : {}),
  };
  if (r.fromAssumed) out.fromAssumed = assumed(r.fromAssumed);
  if (r.toAssumed) out.toAssumed = assumed(r.toAssumed);
  if (r.relaxed?.length) out.relaxed = r.relaxed;
  if (r.closed?.length) {
    // As with sector times, retain the field order of the web route.
    out.closed = r.closed.map(({ what, kind, name, ref, uic, mode, note, from, until }) => ({
      what,
      ...(kind && { kind }),
      ...(name && { name }),
      ...(ref != null && { ref }),
      ...(uic && { uic }),
      ...(mode && { mode }),
      ...(note && { note }),
      ...(from && { from }),
      ...(until && { until }),
    }));
  }
  if (r.notice) out.notice = r.notice;
  const line = r.same ? null : shapes.get(model)?.get(JSON.stringify(queryOf(model, from, to, prefs)));
  if (line) lay(out, line);
  return out;
}
// ---------- Snap & pointAt ----------
const dists = (r: StationRoutePath) => (r.dists?.length === r.points.length ? r.dists : cumLength(r.points));
type FollowInput = {
  bbox?: StationModel['bbox'];
  hint?: StationRouteSnapHint | null;
  level?: number | null;
  accuracy?: number | null;
  playing?: boolean;
  manualAgo?: number;
  current?: number;
  candidate?: number;
  seen?: number;
};
type FollowResult = {
  away?: number;
  accuracy: number;
  snap: StationRouteSnap | null;
  onWay: boolean;
  turn: number | null;
  candidate: number;
  seen: number;
};
function follow(r: StationRoutePath | null, xy: StationRouteXY, input: FollowInput) {
  return rulesNow()!<FollowResult>('station-steps', {
    follow: {
      ...input,
      xy: [xy[0], xy[1]],
      points: r?.points,
      dists: r ? dists(r) : undefined,
      steps: r?.steps?.map(({ kind, from, to }) => ({ kind, from, to })),
    },
  });
}
function snap(
  model: StationModel,
  r: StationRoutePath | null | undefined,
  xy: StationRouteXY | { ll: LngLat },
  hint?: number | StationRouteSnapHint | null,
): StationRouteSnap | null {
  if (!r?.points?.length) return null;
  const point = Array.isArray(xy) ? xy : toLocal(model, xy.ll);
  return follow(r, point, typeof hint === 'number' ? { level: hint } : { level: hint?.level, hint }).snap;
}
function markers(model: StationModel, r: StationRouteResult) {
  // (`number`, `toNumber`: the floors as the signs number them)
  type StationMarker = {
    next: number | null;
    changes: boolean;
    levelChange: boolean;
    number: number;
    toNumber: number;
  };
  return rulesNow()!<StationMarker[]>('station-steps', {
    cues: {
      floors: model.levels.map(({ id, number }) => ({ id, number })),
      steps: r.steps.map(({ kind, turn, from, level, toLevel }) => ({ kind, turn, at: r.dists[from], level, toLevel })),
    },
  });
}
/** The number of a floor as it is written: "+1", "0", "−0.5". */
export const numberTag = (n: number) =>
  ((r) => (r > 0 ? '+' : r < 0 ? '−' : '') + Math.abs(r))(Math.round(n * 10) / 10);
/** What the signs in the station call a floor. The survey has ids of its own. */
export const levelTag = (levels: { id: number; number?: number }[], id: number) => numberTag(floorNumber(levels, id));
const beacon = (ahead: number) => rulesNow()!<number | null>('station-steps', { beacon: ahead });
function pointAt(r: StationRoutePath, m: number): XYL | null {
  const pts = r.points,
    D = dists(r);
  if (!pts.length) return null;
  if (!(m > 0)) return pt3(pts[0]);
  if (m >= D.at(-1)!) return pt3(pts.at(-1)!);
  let lo = 0,
    hi = D.length - 1;
  while (hi - lo > 1) {
    const mid = (lo + hi) >> 1;
    if (D[mid] <= m) lo = mid;
    else hi = mid;
  }
  return lerp3(pts[lo], pts[hi], D[hi] > D[lo] ? (m - D[lo]) / (D[hi] - D[lo]) : 0);
}
export const StationRoute = {
  toLocal,
  toLngLat: (model: StationModel, xy: StationRouteXY): LngLat => frameOf(model).toLL(xy[0], xy[1]),
  z,
  route,
  shape,
  snap,
  follow,
  markers,
  beacon,
  pointAt,
  sectorTimes,
  closures,
  floors,
  vehicles,
  doors,
  resolve,
  platformKey,
  levelName,
  warm(model: StationModel, _prefs?: StationRoutePrefs | null) {
    if (model?.graph && rulesNow()) prepare(model);
  },
  why(model: StationModel, from: RouteEnd, to: RouteEnd, prefs?: StationRoutePrefs | null): StationRouteWhy | null {
    const { fail, route } = ask(model, 'route', from, to, prefs);
    return fail ?? (route?.incomplete || route?.through ? 'closed' : null);
  },
};
// ---------- Rail layout loader ----------
declare const __STATION_LAYOUTS__: string | undefined;
const LAYOUTS = typeof __STATION_LAYOUTS__ === 'string' ? __STATION_LAYOUTS__ : 'stations3d/layouts',
  layoutPacks = new Map<string, Promise<string>>();
type StationStore = { STATION3D?: Record<string, StationModel>; STATION3D_SOLID?: Record<string, StationSolid> };
const stationWin = () => ((g) => g.window || g)(globalThis as unknown as StationStore & { window?: StationStore });
export async function loadRailLayout(key: string) {
  if (!isRailLayout(key)) throw new Error('Invalid station layout key');
  const win = stationWin(),
    uic = key.slice(5);
  if (win.STATION3D?.[key] && win.STATION3D_SOLID?.[key]) return;
  const req =
    layoutPacks.get(uic) ||
    layoutPacks
      .set(
        uic,
        stationText(`${LAYOUTS}/${uic}.json`).catch((e) => {
          layoutPacks.delete(uic);
          throw e;
        }),
      )
      .get(uic)!;
  const [rules, text] = await Promise.all([loadRules(), req]);
  const { model, solid } = decodeLayout(rules, text, uic);
  (win.STATION3D ||= {})[key] = model;
  (win.STATION3D_SOLID ||= {})[key] = solid;
}
// ---------- Journey walk clipper ----------
export function stationJourneyRoute(
  model: StationModel,
  walk: StationJourneyWalk,
  fallbackLevel = 0,
): StationRouteResult | null {
  const local = (c: LngLat) => toLocal(model, c);
  return rulesNow()!<StationRouteResult | null>('station-steps', {
    journey: {
      bbox: model.bbox,
      heights: model.heights,
      boarding: walk.boarding,
      fallbackLevel,
      walks: walk.walks.map(({ coords, levels, dirs, approx, approxFrom, approxTo }) => ({
        coords: coords.map(local),
        levels,
        dirs: dirs?.map(({ coords, text, connector }) => ({ coords: coords.map(local), text, connector })),
        approx,
        approxFrom,
        approxTo,
      })),
    },
  });
}
// ---------- Place-word splitter for translation protection ----------
const OUR_WORDS = new Set(
  (
    'underpass overpass footbridge bridge tunnel passage gallery concourse hall forecourt promenade plaza terrace deck island portal ramp stairs steps lift lifts escalator exit' +
    ' entrance doors door path footpath sidewalk crossing access building station stop stops terminal bus tram ferry pier bay bays platform platforms tracks railway parking car' +
    ' cycle foot main central middle lower upper sunken underground provisional harbour lake village town centre tower top end side hillside north south east west north-east' +
    ' north-west south-east south-west northbound southbound to and the from of under along towards across road former eastbound westbound east-bound west-bound zebra wing' +
    ' unnumbered southeast south-bound north-bound skybridge public passages mouth lakeside hub historic gondola elevator edges edge cycleway canopy boats atrium arcade viaduct' +
    ' park breezeway riverbank canopies street streets underpasses'
  ).split(' '),
);
const NAMES_TOO = new Set(['Passage', 'Promenade', 'Plaza', 'Tunnel', 'Terminal', 'Gallery', 'Park']);
const NEUTRAL = /^(?:[A-Z]|[\d/.]+|[A-Z\d]{1,2}[–-][A-Z\d]{1,2})$/;
const isGlue = (t: string) => /^[\s,&/()]+$/.test(t) || NEUTRAL.test(t);
const isOurs = (w: string) => OUR_WORDS.has(w.toLowerCase()) && !NAMES_TOO.has(w);
export function placeWords(text: string): (string | { name: string })[] {
  const out: (string | { name: string })[] = [];
  for (const seg of (text.match(/\([^()]*\)?|[^()]+|\)/g) || []).flatMap((s) =>
    s.startsWith('(') ? [s] : s.split(/(?<= \/ )/),
  )) {
    const toks = seg.split(/([\s,&/()]+)/).filter(Boolean),
      words = toks.filter((t) => !isGlue(t));
    let from = toks.length;
    if (!seg.startsWith('(') && !words.every(isOurs))
      for (let k = toks.length - 1; k >= 0; k--) {
        if (isGlue(toks[k])) continue;
        if (isOurs(toks[k]) && toks[k] === toks[k].toLowerCase()) from = k;
        else break;
      }
    const name =
      seg.startsWith('(') || words.every(isOurs) ? toks.map((t) => !isOurs(t)) : toks.map((_, k) => k < from);
    let prev: boolean | null = null;
    toks.forEach((t, k) => {
      const glue = isGlue(t),
        isN = glue ? (prev ?? name.slice(k).find((_, j) => !isGlue(toks[k + j])) ?? false) : name[k],
        last = out.at(-1);
      if (last != null && (typeof last !== 'string') === isN) {
        if (typeof last === 'string') out[out.length - 1] = last + t;
        else last.name += t;
      } else out.push(isN ? { name: t } : t);
      if (!glue) prev = name[k];
    });
  }
  return out;
}
