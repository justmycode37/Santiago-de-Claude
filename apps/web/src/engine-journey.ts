import * as Timeline from './timeline-wire.ts';
import { splitPlatform } from './station-identity.ts';
import { routed, walkParts } from './engine-walk.ts';
import { KANTE, type KanteAsk, type KanteError, type KanteTimeQuery } from './engine.ts';
import {
  AlertKind,
  CODE,
  Hills,
  QuayPrecision,
  WalkKind,
  ll,
  lls,
  pathOf,
  type Choice,
  type Journey as ApiJourney,
  type Leg,
  type Line,
  type PlaceRefSchema,
  type PlanRequestSchema,
  type PlanResponse,
  type RideLeg,
  type StopCall,
  type RefreshResponse,
  type Trip,
  type Walk,
  type WantedChange,
} from './kante-api.ts';
import { loadRules, rulesNow } from './rules.ts';
import { planDecision, PlanFlow, journeyRules as timelineRules } from './plan-flow.ts';
import { linkStart, routeCoord } from './public-points.ts';
import { rideName } from './ride-name.ts';
import { hear, unsay } from './said.ts';
import { SETTINGS } from './settings.ts';
import type { RoutingOptions } from './settings-store.ts';
import type { JourneyChangeStep, JourneyStep, JourneyWalkStep } from './app/journey-steps.ts';
import { viasOf, type JourneyVia } from './shared-journey.ts';
import { nowMs, toNow } from './now.ts';
import { fromSwiss, swissParts } from './swiss-time.ts';
import { bearingDeg } from './geo.ts';
import { showLine } from './line-colors.ts';
import type { ShownLine } from './engine-departures.ts';
export type { ShownLine };
export type { KanteRoutedWalk, KanteStraightWalk, KanteWalkParts } from './engine-walk.ts';
export interface Journey extends ApiJourney {
  parts: JourneyPart[];
  t0: number;
  t1: number;
  viaLeftOut?: boolean;
}
export type JourneyPart = JourneyRide | JourneyWalk;
export type JourneyWalk = Walk & { type: 'walk'; waitS?: number };
export type { RoutingOptions };
/** How the engine is to choose what to show. */
interface Choose extends Partial<RoutePreferences> {
  strictWalk?: boolean;
  windowS?: number;
  wanted?: { rides: string };
  /** What it chose before, with the next page. */
  shown?: Pick<Choice, 'offers' | 'best' | 'wanted'>;
  afterSeq?: number;
}
type PlanAsk = Omit<KanteAsk<typeof PlanRequestSchema>, '$typeName' | 'choose'> & { choose?: Choose };
export type PlanBody = PlanAsk & { options: RoutingOptions };
export interface RideTripLive {
  trip?: Trip;
  at: number;
  fails: number;
}
export interface JourneyRide {
  type: 'ride';
  legs: RideLeg[];
  line: ShownLine;
  headsign: string;
  stops: StopCall[];
  from: StopCall;
  to: StopCall;
  seqIdx: Map<number, number>[];
  live: RideTripLive[];
}
export interface JourneyOptions {
  list: Journey[];
  walk: Journey | null;
  best: Journey;
  shared?: Journey | null;
  /** What is no longer as it was in the shared one. */
  changes?: WantedChange[];
  earlier: boolean;
  later: boolean;
  /** With live data. Without it, the walks may be guessed (docs/shared-trips.md#without-the-map). */
  realtime?: boolean;
  /** Planned through these: the trip's vias may be fewer by now (those behind you are gone). */
  via?: JourneyVia | null;
  request: { body: PlanBody; earlier?: string | null; later?: string | null; choose?: Choose; publicTrip?: boolean };
}
export interface JourneyEdge {
  ref: string;
  level: number | null;
  ll: LngLat;
  side: string;
}
/** A snapshot for comparing the walk with the next live platform, including sectors. */
export function walkQuay(stop: StopCall) {
  const q = stop.quay;
  if (!q) return;
  const { label, stationId, id, sloid, sectors, level } = q;
  const pos = q.precision === QuayPrecision.EDGE && q.pos ? [q.pos.latE7 / 1e7, q.pos.lonE7 / 1e7] : undefined;
  return { label, stationId, id, sloid, sectors, level, pos };
}
export const timelinePoint = (p: LngLat | null | undefined) => (p ? { lat: p[1], lon: p[0] } : null);
export const timelinePlatform = (e: ReturnType<typeof walkQuay>) => ({
  ...e,
  pos: e?.pos ? { lat: e.pos[0], lon: e.pos[1] } : null,
});
export interface JourneyPlatformAt {
  endpoint: ReturnType<typeof walkQuay>;
  ll: LngLat;
  quay?: string;
  /** The platform's name, where it has one (without its sectors). */
  label: string;
  edge: JourneyEdge | null;
  travel: number | null;
}
export const viaLeftOut = (o: JourneyOptions | null | undefined) =>
  !!o && [...o.list, o.walk].some((j) => !!j?.viaLeftOut);
export const rideLeg = (l: Leg | null | undefined): RideLeg | null => (l?.kind.case === 'ride' ? l.kind.value : null);
export const walkLeg = (l: Leg | null | undefined): Walk | null => (l?.kind.case === 'walk' ? l.kind.value : null);
export const rideLegs = (j: { legs: Leg[] }): RideLeg[] => j.legs.map(rideLeg).filter((l): l is RideLeg => !!l);
/** Its rides, each by its name. */
export const ridesOf = (j: { legs: Leg[] }) => rideLegs(j).map(rideName).join(' ');
export const noTimetable = (e: unknown) => KANTE.failure(e) === 'refused' && (e as KanteError).code === CODE.OutOfRange;
const callsOf = (leg: RideLeg): StopCall[] => [leg.from!, ...leg.intermediate, leg.to!];
const sameLL = (a: LngLat | null | undefined, b: LngLat | null | undefined) =>
  !!a && !!b && a[0] === b[0] && a[1] === b[1];
function options(): RoutingOptions {
  const plan = SETTINGS.routing();
  // A per-trip override may edit the returned options. Never alias the settings cache.
  return plan.modes ? { ...plan, modes: [...plan.modes] } : { ...plan };
}
export function lineOf(line: Partial<Line> | null | undefined, to: string): ShownLine {
  const { name, category, number } = showLine(line);
  return { name, category, number, operator: line?.operator ?? '', to };
}
const evidence = ({ seq, arr, dep, aimedArr, aimedDep, skipped }: StopCall): Timeline.Call => ({
  seq,
  arr,
  dep,
  aimedArr,
  aimedDep,
  skipped,
});
const legInput = (leg: RideLeg): Timeline.Leg => ({
  through: leg.stayOnBoard,
  cancelled: leg.cancelled,
  calls: callsOf(leg).map(evidence),
});
export const stationOf = (s?: StopCall): Timeline.Station => ({ id: s?.quay?.stationId, skipped: s?.skipped });
export const walkInput = (w: Walk): Timeline.Foot => ({
  kind: w.kind,
  distanceM: w.distanceM,
  durationS: w.durationS,
  dep: w.dep,
  arr: w.arr,
  directions: !!w.steps?.length,
  door: !!w.door,
  station: w.to?.quay?.stationId,
  from: w.from?.pos && { lat: w.from.pos.latE7 / 1e7, lon: w.from.pos.lonE7 / 1e7 },
  to: w.to?.pos && { lat: w.to.pos.latE7 / 1e7, lon: w.to.pos.lonE7 / 1e7 },
});
function timed(call: StopCall, row: Timeline.Stop) {
  for (const key of ['arr', 'dep', 'aimedArr', 'aimedDep'] as const) {
    const value = row[key];
    if (value == null) delete call[key];
    else call[key] = value;
  }
  return call;
}
function seqIndex(legs: RideLeg[], indices: Timeline.Index[]) {
  const maps = legs.map(() => new Map<number, number>());
  for (const { leg, seq, stop } of indices) maps[leg].set(seq, stop);
  return maps;
}
function rideOf(
  legs: RideLeg[],
  part = Timeline.assemble(timelineRules(), { legs: legs.map(legInput) }).parts[0],
): JourneyRide {
  const calls = legs.map(callsOf),
    first = legs[0],
    stops = part.stops.map((row) => timed({ ...calls[row.leg][row.call] }, row));
  return {
    type: 'ride',
    legs,
    line: lineOf(first.line, first.headsign),
    headsign: first.headsign,
    stops,
    from: stops[0],
    to: stops.at(-1)!,
    seqIdx: seqIndex(legs, part.indices),
    live: legs.map(() => ({ at: 0, fails: 0 })),
  };
}
/** `stop` is `call` from now on, for whoever holds it too. */
function become(stop: StopCall, call: StopCall) {
  const fields = stop as unknown as Record<string, unknown>;
  for (const key of Object.keys(fields)) delete fields[key];
  return Object.assign(stop, call);
}
function applyTrip(ride: JourneyRide, n: number, trip: Trip) {
  const leg = ride.legs[n];
  if (!leg || !ride.seqIdx[n]) return;
  const result = Timeline.update(timelineRules(), {
    indices: ride.seqIdx.flatMap((map, leg) => Array.from(map, ([seq, stop]) => ({ leg, seq, stop }))),
    stops: ride.stops.map(evidence),
    calls: trip.calls.map(evidence),
    leg: n,
    count: ride.legs.length,
    first: leg.from!.seq,
    last: leg.to!.seq,
  });
  // Keep object identity for views and via markers holding a reference to a stop.
  for (const k of result.inserted) ride.stops.splice(k, 0, {} as StopCall);
  result.stops.forEach((row, k) => {
    if (row.old == null) become(ride.stops[k], trip.calls[row.call]);
    timed(ride.stops[k], row);
  });
  ride.seqIdx = seqIndex(ride.legs, result.indices);
}
/** What the engine answered of the trip of leg `n`, if there is news of it (`Refresh`). */
function take(
  ride: JourneyRide,
  n: number,
  answer: Pick<RefreshResponse, 'trips' | 'realtime'> | null | undefined,
  now: number,
): boolean {
  const { tripId, serviceDate } = ride.legs[n],
    trip = answer?.trips.find((t) => t.tripId === tripId && t.serviceDate === serviceDate),
    k = ride.live[n];
  if (!trip) return false;
  // (without live data an arrival by the timetable says nothing of when it is over)
  Object.assign(k, { trip, at: answer!.realtime ? now : k.at, fails: 0 });
  applyTrip(ride, n, trip);
  return true;
}
/** The leg of `ride` as `trip` makes it, another vehicle of its line that stops at the same stops from where you board to where you get off: with
 *  that one's calls, times and way. null: it is none (or the same one, or you stay seated while it goes on as another trip). */
function legOn(ride: JourneyRide, trip: Trip): RideLeg | null {
  const was = ride.legs[0],
    vehicle = ({ tripId, serviceDate, line }: Pick<Trip, 'tripId' | 'serviceDate' | 'line'>) => ({
      trip: tripId,
      date: serviceDate,
      mode: line?.mode,
      category: line?.category,
      name: line?.name,
    });
  const span = Timeline.swap(timelineRules(), {
    legs: ride.legs.length,
    was: vehicle(was),
    trip: vehicle(trip),
    cancelled: trip.cancelled,
    stops: ride.stops.map(stationOf),
    calls: trip.calls.map(stationOf),
  });
  // (`from`: none, all of the leg is cut out of the trip; the other ways and changes are of the vehicle you are not on)
  return !span
    ? null
    : rideFrom(
        {
          ...was,
          tripId: trip.tripId,
          serviceDate: trip.serviceDate,
          line: trip.line,
          headsign: trip.headsign,
          number: trip.number,
          towards: undefined,
          cancelled: false,
          live: trip.live,
          otherWays: [],
          changeStops: [],
          from: undefined,
          to: trip.calls[span.last],
        },
        trip,
        trip.calls[span.first].seq,
      );
}
/** You are on `trip` in place of the vehicle planned for `ride`, asked for at `tripAt`: the ride is that one's from here on, with its times and
 *  platforms, and it is asked for in place of the other. */
function rideOn(ride: JourneyRide, trip: Trip, tripAt: number) {
  const leg = legOn(ride, trip);
  if (!leg) return;
  const served = ride.stops.filter((c) => !c.skipped),
    next = rideOf([leg]);
  // (it stops at the same ones: a via at one of them stays there, as with `applyTrip`)
  const stops = next.stops.map((c, k) => (served[k] ? become(served[k], c) : c));
  Object.assign(ride, next, { stops, from: stops[0], to: stops.at(-1)! });
  unsay(ride);
  ride.live[0] = { trip, at: toNow(tripAt), fails: 0 };
  applyTrip(ride, 0, trip);
}
/** The way of leg `n` with the place of its calls in it (by `seq`): the live trip's where it has one, else the plan's. */
function legWay(ride: JourneyRide, n: number): { path: LngLat[]; at: Map<number, number> } | null {
  const leg = ride.legs[n],
    trip = ride.live[n]?.trip,
    stops = [...ride.seqIdx[n].keys()];
  const part = (calls: StopCall[], path: string, pathAt: number[]) => {
    const way = lls(path),
      cut = Timeline.cut(timelineRules(), {
        calls: calls.map((c) => c.seq),
        from: leg.from!.seq,
        to: leg.to!.seq,
        pathAt,
        points: way.length,
        stops,
      });
    return cut?.track
      ? {
          path: way.slice(cut.track.first, cut.track.last + 1),
          at: new Map(cut.track.pathAt.map((at, k) => [calls[cut.first + k].seq, at])),
        }
      : null;
  };
  return (trip && part(trip.calls, trip.path, trip.pathAt)) || part(callsOf(leg), leg.path, leg.pathAt);
}
function ridePath(ride: JourneyRide): { path: LngLat[]; idx: number[] } | null {
  const path: LngLat[] = [],
    idx: (number | null)[] = ride.stops.map(() => null);
  for (let n = 0; n < ride.legs.length; n++) {
    const way = legWay(ride, n);
    if (!way) return null;
    const skip = path.length && sameLL(path.at(-1), way.path[0]) ? 1 : 0,
      base = path.length - skip;
    path.push(...way.path.slice(skip));
    for (const [seq, i] of ride.seqIdx[n]) idx[i] ??= base + way.at.get(seq)!;
  }
  return idx.every((i) => i != null) ? { path, idx: idx as number[] } : null;
}
function at(ride: JourneyRide, k: number): JourneyPlatformAt {
  const q = ride.stops[k].quay!,
    pos = ll(q.pos);
  const exact = q.precision === QuayPrecision.EDGE || (q.precision === QuayPrecision.EDGE_AT_STATION && !!q.label);
  return {
    ll: pos,
    quay: q.id,
    label: splitPlatform(q.label).num,
    endpoint: walkQuay(ride.stops[k]),
    travel: (k === 0 ? ride.legs[0].bearing : null) ?? null,
    edge: exact ? { ref: q.label || '', level: q.level ?? null, ll: pos, side: q.side ? q.side.text : '' } : null,
  };
}
const shownSecs = ({ distanceM, durationS }: Pick<Walk, 'distanceM' | 'durationS'>) =>
  Timeline.walkTime(timelineRules(), { distanceM, durationS });
export function journeyOf(j: ApiJourney): Journey {
  const assembled = Timeline.assemble(timelineRules(), {
    arr: j.arr,
    legs: j.legs.map((l) => {
      const r = rideLeg(l),
        w = walkLeg(l);
      return r ? legInput(r) : { walk: w && walkInput(w) };
    }),
  });
  const parts = assembled.parts.map<JourneyPart>((part) =>
    part.ride == null
      ? { ...walkLeg(j.legs[part.first])!, type: 'walk', ...(part.waitS && { waitS: part.waitS }) }
      : rideOf(
          j.legs.slice(part.first, part.last + 1).map((l) => rideLeg(l)!),
          part,
        ),
  );
  return hear({ ...j, parts, t0: j.dep * 1000, t1: assembled.arrival * 1000 }, j.said);
}
const cancelled = (j: ApiJourney) => j.legs.some((l) => !!rideLeg(l)?.cancelled);
const missed = (j: ApiJourney) => (j.alerts || []).some((a) => a.kind === AlertKind.MISSED_CONNECTION);
/** Neither cancelled nor with a connection missed. */
export const runs = (j: ApiJourney) => !cancelled(j) && !missed(j);
export interface RoutePreferences {
  lessWalking: boolean;
  flatter: boolean;
  fewerChanges: boolean;
  lessOutside: boolean;
}
export function routeDefaults(): RoutePreferences {
  const p = SETTINGS.prefs();
  return {
    lessWalking: !!p.lessWalking,
    flatter: !!p.avoidHills,
    fewerChanges: !!p.fewerChanges,
    lessOutside: !!p.lessOutside,
  };
}
type TimeQuery = KanteTimeQuery & {
  at?: number;
  strictWalk?: boolean;
  windowS?: number;
  preferences?: RoutePreferences;
};
type ViaAsk = JourneyVia | null | undefined;
const placeRef = (p: { lngLat: LngLat; kanteId?: string }): KanteAsk<typeof PlaceRefSchema> => ({
  pos: routeCoord(p.lngLat),
  ...(p.kanteId?.startsWith('st:') ? { id: p.kanteId } : {}),
});
import type { Projected as Point } from './plan-wire.ts';
const project = (ref: Point, ll: LngLat): KanteAsk<typeof PlaceRefSchema> => ({
  ...(ref.positioned && { pos: routeCoord(ll) }),
  ...(ref.id && { id: ref.id }),
});
const preferences = (c: Choose = {}) => ({
  windowS: c.windowS,
  strictWalk: c.strictWalk,
  lessWalking: c.lessWalking,
  flatter: c.flatter,
  fewerChanges: c.fewerChanges,
});
function choosing(c: Choose, page?: string, overridePreferences = false): Choose {
  const recipe = planDecision({
    choose: {
      preferences: preferences(c),
      lessOutside: c.lessOutside,
      wanted: c.wanted?.rides,
      overridePreferences,
      page,
      shown: !!c.shown,
    },
  });
  return {
    ...recipe.preferences,
    lessOutside: recipe.lessOutside,
    ...(recipe.wanted != null && { wanted: { rides: recipe.wanted } }),
    ...(recipe.shown && { shown: c.shown }),
  };
}
function refusal(e: unknown, viaCount = 0) {
  return planDecision({
    review: {
      error: (e as Error | null)?.message ?? '',
      viaCount,
      refused: KANTE.failure(e) === 'refused',
      outside: noTimetable(e),
    },
  });
}
export function viaRefusal(e: unknown) {
  if (!rulesNow()) return null;
  switch (refusal(e)) {
    case 'viaAtEnd':
      return 'A via stop is too close to the start or destination. Remove it, or choose one further away.';
    case 'adjacentVias':
      return 'Two via stops in a row are within walking distance of each other. Keep one of them, with a stay long enough for both.';
    default:
      return null;
  }
}
export function request(
  from: LngLat | string | null | undefined,
  dest: { lngLat?: LngLat | null; kanteId?: string } | null | undefined,
  query?: TimeQuery | null,
  routing?: RoutingOptions,
  via?: ViaAsk,
) {
  if (!from || !dest?.lngLat) return null;
  const { mode, date, time, at: atMs } = query || {};
  let seconds: number | undefined;
  if (date || time) {
    const now = swissParts(nowMs()),
      t = fromSwiss(date || now.date, time || now.time, atMs);
    if (!Number.isFinite(t)) return null;
    seconds = Math.floor(t / 1000);
  }
  const stops = viasOf(via),
    linked = typeof from === 'string';
  const prepared = planDecision({
    prepare: {
      from: { id: linked ? from : undefined, positioned: !linked },
      linked,
      to: { id: dest.kanteId, positioned: true },
      via: stops.map((v) => ({ id: v.kanteId, positioned: true, stayS: v.stayS })),
      time: seconds,
      arriveBy: mode === 'arr',
    },
  });
  if (!prepared) return null;
  const start = prepared.from!;
  const body: PlanBody = {
    start: { case: 'from', value: linked ? linkStart(start.id!) : project(start, from) },
    to: project(prepared.to, dest.lngLat),
    options: routing || options(),
  };
  if (stops.length) body.via = prepared.via.map((v, i) => ({ place: project(v, stops[i].lngLat), stayS: v.stayS }));
  if (prepared.time != null) body.time = prepared.time;
  if (prepared.arriveBy) body.arriveBy = true;
  return body;
}
type PlanPermission = { publicTrip?: boolean };
const flows = new WeakMap<PlanPermission, PlanFlow>();
export async function ask(
  body: PlanAsk,
  permission: PlanPermission = {},
  deny?: () => void,
  current?: () => boolean,
  signal?: AbortSignal,
): Promise<PlanResponse | null> {
  if (!KANTE) throw Object.assign(new Error('engine.js not loaded'), { reason: 'off' });
  if (!rulesNow()) await loadRules();
  let query = body;
  while (!current || current()) {
    let res;
    try {
      res = await KANTE.plan(
        query,
        permission.publicTrip,
        () => {
          if (current && !current()) return;
          permission.publicTrip = false;
          deny?.();
        },
        signal,
      );
    } catch (e) {
      switch (refusal(e, query.via?.length)) {
        case 'omitVia': {
          const { via: _, ...bare } = query;
          query = bare;
          continue;
        }
        case 'noRoute':
          return null;
        default:
          throw e;
      }
    }
    if (!res) return null;
    if (
      planDecision({ review: { preferences: preferences(query.choose), ranked: !!res.choice?.ranked } }) ===
      'unsupported'
    )
      throw new Error('This engine does not support flexible journeys yet.');
    if (query !== body) for (const j of [...res.journeys, res.walkOnly]) if (j) (j as Journey).viaLeftOut = true;
    return res;
  }
  return null;
}
const planRow = (j: Journey, walk = false) => ({
  id: j.id,
  rides: ridesOf(j),
  dep: j.dep,
  arr: j.arr,
  transfers: walk ? undefined : j.transfers,
  missed: missed(j),
  cancelled: cancelled(j),
  walk,
});
const cursors = (r?: { earlier?: string | null; later?: string | null } | null) => ({
  earlier: r?.earlier,
  later: r?.later,
});
async function plans(
  from: LngLat | string | null | undefined,
  dest: { lngLat?: LngLat | null; kanteId?: string } | null | undefined,
  query?: TimeQuery | null,
  want?: { rides: string },
  via?: ViaAsk,
  publicTrip = false,
  flow = new PlanFlow(),
  retry = false,
): Promise<JourneyOptions | null> {
  const current = flow.reserve();
  if (!rulesNow()) {
    await loadRules();
    if (!current()) return null;
  }
  const body = request(from, dest, query, undefined, via);
  if (!body) return null;
  const prefs = query?.preferences ?? routeDefaults();
  if (query?.preferences) {
    if (prefs.flatter) body.options.hills = Hills.AVOID;
    else if (body.options.hills === Hills.AVOID) body.options.hills = Hills.NORMAL;
  }
  const choose = choosing(
    {
      ...prefs,
      strictWalk: query?.strictWalk || !!query?.preferences,
      windowS: query?.windowS,
      wanted: want && { rides: want.rides },
    },
    undefined,
    !!query?.preferences,
  );
  return (await execute(flow, flow.begin(publicTrip, retry), { body, choose, publicTrip }, via))?.options ?? null;
}

type Page = { old: JourneyOptions; cursor: string; selection?: () => Journey | null };
type Published = { options: JourneyOptions; selected: Journey | null; boundary: string | null };
async function execute(
  flow: PlanFlow,
  ticket: ReturnType<PlanFlow['begin']>,
  request: JourneyOptions['request'],
  via: ViaAsk,
  page?: Page,
  requireLive = false,
): Promise<Published | null> {
  const { body, choose } = request;
  request.publicTrip = ticket.remote;
  try {
    const dispatch = page ? choosing(choose ?? {}, page.cursor, true) : choose;
    const res = await ask(
      { ...body, choose: dispatch, ...(page && { page: page.cursor }) },
      request,
      () => flow.revoke(ticket),
      () => flow.current(ticket),
      ticket.signal,
    );
    if (!flow.current(ticket)) return null;
    const old = page?.old,
      choice = res?.choice,
      fresh = (res?.journeys ?? []).map(journeyOf),
      walk = res?.walkOnly ? journeyOf(res.walkOnly) : null,
      previous = [...(old?.list ?? []), ...(old?.walk ? [old.walk] : [])],
      incoming = walk ? [...fresh, walk] : fresh;
    const evidence = {
      incoming: incoming.map((j) => planRow(j, j === walk)),
      previous: previous.map((j) => ({ ...planRow(j, j === old?.walk), day: swissParts(j.t0).date })),
      shown: old?.request.choose?.shown?.offers.map((x) => x.id),
      offers: choice?.offers.map((x) => x.id),
      best: choice?.best,
      wanted: choice?.wanted,
      previousBest: old?.best.id,
      previousWanted: old?.shared?.id,
      requireLive,
      realtime: !!res?.realtime,
      arriveBy: !!body.arriveBy,
      cursors: cursors(res),
      previousCursors: cursors(old?.request),
    };
    let selected: Journey | null | undefined;
    const complete = (lookupCoverage: boolean, coverage?: { validFrom?: string; validTo?: string } | null) => {
      selected = page?.selection?.();
      return flow.complete(ticket, {
        ...evidence,
        lookupCoverage,
        selected: selected && planRow(selected, selected === old?.walk),
        validFrom: coverage?.validFrom,
        validTo: coverage?.validTo,
      });
    };
    let rows = complete(!!page?.selection);
    if (rows === 'coverage') rows = complete(false, await KANTE.ready().catch(() => null));
    request.publicTrip &&= flow.publicTrip;
    if (!rows || rows === 'coverage') return null;
    const all = [...previous, ...incoming, selected],
      { sources } = rows,
      of = (i: number | null) => (i == null ? null : all[i]!);
    Object.assign(request, rows.cursors);
    if (rows.useIncomingChoice) request.choose = { ...choose, shown: choice };
    const result = Object.assign(old ?? { changes: choice?.changes, realtime: res?.realtime, via, request }, {
      list: sources.list.map((i) => all[i]!),
      walk: of(sources.walk),
      best: of(sources.best) ?? old!.best,
      shared: choose?.wanted ? of(sources.shared) : undefined,
      earlier: !!request.earlier,
      later: !!request.later,
    });
    flows.set(result.request, flow);
    return { options: result, selected: of(sources.kept), boundary: rows.boundary };
  } catch (error) {
    if (!flow.finish(ticket)) return null;
    request.publicTrip &&= flow.publicTrip;
    throw error;
  }
}
function flowFor(request: JourneyOptions['request']) {
  let flow = flows.get(request);
  if (!flow) {
    flow = new PlanFlow();
    flow.restore(request, false);
    flows.set(request, flow);
  }
  return flow;
}
async function again(o: JourneyOptions, conn: Journey) {
  const r = o.request,
    flow = flowFor(r);
  const choose = choosing({ ...r.choose, wanted: { rides: ridesOf(conn) } }, undefined, true);
  try {
    return (
      (await execute(flow, flow.begin(!!r.publicTrip, true), { ...r, choose }, o.via, undefined, true))?.options ?? null
    );
  } finally {
    r.publicTrip &&= flow.publicTrip;
  }
}
async function more(o: JourneyOptions | null | undefined, dir: 'earlier' | 'later', selection?: () => Journey | null) {
  const r = o?.request;
  if (!o || !r) return false;
  const page = planDecision({ page: { ...cursors(r), direction: dir } });
  if (!page) return false;
  const { cursor } = page;
  const flow = flowFor(r),
    ticket = flow.page(dir, !!r.publicTrip);
  if (!ticket) return false;
  const result = await execute(flow, ticket, r, o.via, { old: o, cursor, selection });
  return result ? { selected: result.selected, boundary: result.boundary } : false;
}
/** The part of `trip` to ask the shared rules for. */
const partOf = (trip: Trip, from: number, to: number) => ({
  calls: trip.calls.map((c) => c.seq),
  from,
  to,
  pathAt: trip.pathAt,
  straightHops: trip.straightHops,
  points: lls(trip.path).length,
  places: trip.calls.map((c) => timelinePoint(c.quay?.pos && ll(c.quay.pos))),
});
/** The ride `leg` along that part of `trip`. */
function rideAlong(leg: RideLeg, trip: Trip, { first, last, track, bearing }: Timeline.Piece): RideLeg {
  const own = trip.calls.slice(first, last + 1);
  return {
    ...leg,
    from: own[0],
    intermediate: own.slice(1, -1),
    to: own.at(-1)!,
    geometry: pathOf(own.filter((c) => c.quay?.pos).map((c) => ll(c.quay!.pos))),
    path: track ? pathOf(lls(trip.path).slice(track.first, track.last + 1)) : '',
    pathAt: track?.pathAt ?? [],
    straightHops: track?.straightHops ?? [],
    bearing: bearing ?? undefined,
  };
}
/** The ride `leg` of `trip`, boarded at its call `fromSeq` instead. */
export function rideFrom(leg: RideLeg, trip: Trip, fromSeq: number): RideLeg {
  if (fromSeq === leg.from?.seq) return leg;
  const cut = Timeline.cut(timelineRules(), partOf(trip, fromSeq, leg.to!.seq));
  return cut ? rideAlong(leg, trip, cut) : leg;
}
/** The plan from on board `trip`, drawn from the call passed last. */
function fromStop(j: ApiJourney, trip: Trip, lastSeq: number): ApiJourney {
  const leg = rideLeg(j.legs[0]);
  if (!leg?.from || !leg.to) return j;
  const under = Timeline.aboard(timelineRules(), {
    trip: partOf(trip, lastSeq, leg.to.seq),
    times: trip.calls.map(({ arr, dep }) => ({ arr, dep })),
    board: leg.from.seq,
    dep: j.dep,
    arr: j.arr,
  });
  if (!under) return j;
  const { ride, dep, durationS } = under;
  return {
    ...j,
    dep,
    durationS,
    said: j.said && { ...j.said, leave: dep },
    legs: [{ ...j.legs[0], kind: { case: 'ride', value: rideAlong(leg, trip, ride) } }, ...j.legs.slice(1)],
  };
}
async function onboard(
  trip: Trip,
  tripAt: number,
  fromSeq: number,
  nextSeq: number | null,
  dest: { lngLat?: LngLat | null; kanteId?: string },
  nowS = nowMs() / 1000,
  via?: ViaAsk,
): Promise<JourneyOptions | null> {
  if (!rulesNow()) await loadRules();
  const base = request(dest.lngLat, dest, null, undefined, via);
  if (!base) return null;
  const next = nextSeq == null ? null : (trip.calls || []).find((c) => c.seq === nextSeq),
    nextArr = next ? (next.arr ?? next.dep ?? null) : null,
    { nextSeq: nextCall } = planDecision({ prepare: { onboard: true, nextSeq, nextAt: nextArr, now: nowS } })!;
  const body: PlanBody = {
    to: base.to,
    options: base.options,
    ...(base.via ? { via: base.via } : {}),
    start: {
      case: 'onboard',
      value: {
        tripId: trip.tripId,
        serviceDate: trip.serviceDate,
        ...(nextCall != null && { nextSeq: nextCall }),
      },
    },
  };
  const first = (await ask({ ...body, choose: { afterSeq: fromSeq } }))?.journeys[0];
  if (!first) return null;
  const best = journeyOf(fromStop(first, trip, fromSeq)),
    ride = best.parts[0];
  if (ride?.type === 'ride') (ride.live[0] = { trip, at: toNow(tripAt), fails: 0 }), applyTrip(ride, 0, trip);
  return { list: [best], walk: null, best, earlier: false, later: false, request: { body } };
}
function setWalk(st: JourneyWalkStep | JourneyChangeStep, leg: Walk) {
  st.walkS = leg.durationS;
  st.kanteWalk = !leg.approximate && lls(leg.geometry).length > 1;
  if (st.kanteWalk) Object.assign(st, walkParts(leg));
  else if (leg.approximate && st.lines.length === 1)
    ((r) => r && (st.walks = [{ ...r, coords: st.lines[0] }]))(routed(leg));
}
/** Rides whose platform has moved get new ends, and the walk to or from it is a straight line until it is routed again. */
function requay(steps: JourneyStep[], changed: () => void) {
  const rules = rulesNow();
  if (!rules) return; // (nothing is taken over: it is looked at again)
  const halt = (
      was: JourneyPlatformAt | null | undefined,
      wasAt: LngLat | null | undefined,
      now: JourneyPlatformAt,
    ) => ({
      was: timelinePlatform(was?.endpoint),
      now: timelinePlatform(now.endpoint),
      wasAt: timelinePoint(wasAt),
      nowAt: timelinePoint(now.ll),
      floor: now.edge?.level || 0,
    }),
    endsOf = (s: JourneyRide) => [at(s, 0), at(s, s.stops.length - 1)] as const;
  const moves = Timeline.moved(rules, {
    steps: steps.map((st) => {
      if (st.type === 'ride') {
        const [d, a] = endsOf(st.s);
        return { kind: st.type, board: halt(st.depAt, st.depLL, d), alight: halt(st.arrAt, st.arrLL, a) };
      }
      if (st.type === 'walk') {
        const line = st.lines.at(-1);
        return {
          kind: st.type,
          from: timelinePoint(st.lines[0]?.[0]),
          to: timelinePoint(st.toLL || line?.at(-1)),
          walked: !!st.walked,
        };
      }
      if (st.type !== 'change') return { kind: st.type };
      return {
        kind: st.type,
        from: timelinePoint(st.walked ? st.lines[0]?.[0] : st.points[0]),
        to: timelinePoint(st.points[1]),
        walked: !!st.walked,
        unknown: !!st.newWay && !!st.walkEst,
      };
    }),
  });
  let moved = moves.rides.length > 0;
  for (const st of steps) {
    if (st.type !== 'ride') continue;
    const way = st.pathIdx ? ridePath(st.s) : null,
      calls = st.s.stops,
      was = st.stops;
    // A stop it makes after all, or one the other vehicle leaves out: each point is of its own stop again. The ends are looked at below.
    const stops = calls.map((_, k) => (k === 0 ? was[0] : k === calls.length - 1 ? was.at(-1)! : at(st.s, k).ll));
    if (stops.length !== was.length || stops.some((p, k) => !sameLL(p, was[k]))) {
      const pathIdx = way?.idx.map((k) => k + 1),
        straight = st.path === was; // (a new line, not the old one changed: `cumOf()` keeps its distances)
      Object.assign(st, { stops, stopIdx: calls.map((_, k) => k), pathIdx, _kmFor: undefined });
      if (straight) st.path = stops;
      moved = true;
    }
    if (way && (way.path.length !== st.path.length - 2 || way.path.some((p, k) => !sameLL(p, st.path[k + 1]))))
      [st.path, st.pathIdx, moved] = [[st.path[0], ...way.path, st.path.at(-1)!], way.idx.map((k) => k + 1), true];
  }
  for (const { step, board, alight } of moves.rides) {
    const st = steps[step] as Extract<JourneyStep, { type: 'ride' }>,
      [d, a] = endsOf(st.s),
      prev = steps[step - 1],
      next = steps[step + 1],
      final = steps.at(-1)!;
    Object.assign(st, { depAt: d, arrAt: a });
    if (!board && !alight) continue;
    if (board && prev?.type === 'change') prev.points[1] = d.ll;
    if (board && prev?.type === 'walk') prev.board = d.ll;
    if (alight && next?.type === 'change') next.points[0] = a.ll;
    if (alight && next?.type === 'walk') next.alight = a.ll;
    if (alight && final.type === 'arrive' && final.from === st.s) final.end = a.ll;
    const straight = st.path === st.stops;
    st.stops = [d.ll, ...st.stops.slice(1, -1), a.ll];
    st.path = straight ? st.stops : [d.ll, ...st.path.slice(1, -1), a.ll];
    Object.assign(st, { depLL: d.ll, arrLL: a.ll });
  }
  for (const { step, from, to, none, platform } of moves.walks) {
    const st = steps[step] as JourneyWalkStep | JourneyChangeStep;
    if (!from || !to) continue;
    const lines: LngLat[][] = none ? [] : [[from, to].map((p): LngLat => [p.lon, p.lat])];
    Object.assign(
      st,
      { lines, walks: undefined, floors: undefined, kanteWalk: false },
      none ? { walkS: 0, walkEst: false, ...(st.type === 'change' ? { walkMin: 0 } : { min: 0 }) } : {},
      // (how long the new way takes is not known until it is worked out, and stays unknown without a network)
      st.type === 'change' && { newWay: platform, ...(!none && { walkEst: true }) },
    );
  }
  if (moved) changed();
}
/** `at`: of the walks to and from a via only these (there may be several vias). */
const longWalks = (j: ApiJourney, at?: readonly Pick<Walk, 'dep'>[]): Set<WalkKind> =>
  new Set(
    (j.alerts || [])
      .filter((a) => a.kind === AlertKind.LONG_WALK && a.leg != null)
      .flatMap((a) =>
        ((w) =>
          w && (!at || (w.kind !== WalkKind.TO_VIA && w.kind !== WalkKind.FROM_VIA) || at.some((x) => x.dep === w.dep))
            ? [w.kind]
            : [])(walkLeg(j.legs[a.leg!])),
      ),
  );
type Likely = { lngLat?: LngLat | null; kanteId?: string };
/** A trip from or to one of these is likely to be asked for next. */
function prepare(from: Likely | null, to: Likely | null) {
  const ref = (p: Likely | null) => (p?.lngLat ? placeRef({ lngLat: p.lngLat, kanteId: p.kanteId }) : undefined),
    start = ref(from);
  KANTE?.prepare({
    ...(start ? { start: { case: 'from' as const, value: start } } : {}),
    to: ref(to),
    options: options(),
  });
}
export const KanteJourney = {
  line: lineOf,
  plans,
  again,
  prepare,
  more,
  onboard,
  at,
  ridePath,
  walkSecs: shownSecs,
  setWalk,
  routed,
  take,
  legOn,
  rideOn,
  requay,
  options,
  longWalks,
};
