import * as Timeline from './timeline-wire.ts';
import { splitPlatform } from './station-identity.ts';
import { routed } from './engine-walk.ts';
import { KANTE, type KanteAsk, type KanteError, type KanteTimeQuery } from './engine.ts';
import {
  AlertKind,
  CODE,
  Hills,
  QuayPrecision,
  WalkKind,
  coord,
  ll,
  lls,
  type Choice,
  type Journey as ApiJourney,
  type Leg,
  type Line,
  type PlaceRefSchema,
  type PlanRequestSchema,
  type PlanResponse,
  type RideLeg,
  type StopCall,
  type Trip,
  type Walk,
  type WantedChange,
} from './kante-api.ts';
import { loadRules, rulesNow } from './rules.ts';
import { planDecision, PlanFlow, journeyRules as timelineRules } from './plan-flow.ts';
import { rideName } from './ride-name.ts';
import { hear } from './said.ts';
import { hasWords, journeyWords, loadWords, readWords, tripWords } from './told.ts';
import { SETTINGS } from './settings.ts';
import type { RoutingOptions } from './settings-store.ts';
import { viasOf, type JourneyVia } from './shared-journey.ts';
import { nowMs, toNow } from './now.ts';
import { fromSwiss, swissParts } from './swiss-time.ts';
import { bearingDeg } from './geo.ts';
import { showLine } from './line-colors.ts';
import type { ShownLine } from './engine-departures.ts';
export type { ShownLine };
export type { KanteRoutedWalk, KanteStraightWalk, KanteWalkParts } from './engine-walk.ts';
export interface Journey extends ApiJourney {
  /** All of it in the engine's words, as the rules keep it (docs/shared-logic.md#a-journey-and-its-live-times). Everything else is read of it. */
  words: string;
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
  /** Its place in the journey's legs, and where in its own the vehicle goes on as another line or to another place. */
  first: number;
  turns: number[];
  stops: StopCall[];
  from: StopCall;
  to: StopCall;
  /** What was heard of each leg, as the engine said it. The times by now are in the stops. */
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
  /** From on board: what the rules of following are to know of it. */
  onward?: string;
  /** Planned through these: the trip's vias may be fewer by now (those behind you are gone). */
  via?: JourneyVia | null;
  request: { body: PlanBody; earlier?: string | null; later?: string | null; choose?: Choose };
}
export interface JourneyEdge {
  ref: string;
  level: number | null;
  ll: LngLat;
  side: string;
}
export interface JourneyPlatformAt {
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
function options(): RoutingOptions {
  const plan = SETTINGS.routing();
  // A per-trip override may edit the returned options. Never alias the settings cache.
  return plan.modes ? { ...plan, modes: [...plan.modes] } : { ...plan };
}
export function lineOf(line: Partial<Line> | null | undefined, to: string): ShownLine {
  const { name, category, number } = showLine(line);
  return { name, category, number, operator: line?.operator ?? '', to };
}
/** The ride of these legs as it runs now, each with its own stops. Between two of them is one stop: as it is left. */
function rideOf(j: Journey, { first, last, turns }: Timeline.ShownPart): JourneyRide {
  const legs = j.legs.slice(first, last + 1).map((l) => rideLeg(l)!),
    stops = legs.flatMap((leg, n) => (n === legs.length - 1 ? callsOf(leg) : callsOf(leg).slice(0, -1))),
    { line, headsign } = legs[0];
  const live = legs.map(({ tripId, serviceDate }): RideTripLive => {
    const h = j.known?.heard.find(({ trip: t }) => t?.tripId === tripId && t.serviceDate === serviceDate);
    return { trip: h?.trip?.calls.length ? h.trip : undefined, at: (h?.at ?? 0) * 1000, fails: h?.fails ?? 0 };
  });
  return {
    ...{ type: 'ride', first, legs, line: lineOf(line, headsign), headsign, turns, stops, live },
    ...{ from: stops[0], to: stops.at(-1)! },
  };
}
/** Which of the stops of `ride` is the call `seq` of its leg `n`. */
export function stopAt({ legs }: JourneyRide, n: number, seq: number | undefined): number | undefined {
  const k = callsOf(legs[n]).findIndex((c) => c.seq === seq);
  return k < 0 ? undefined : legs.slice(0, n).reduce((sum, leg) => sum + callsOf(leg).length - 1, k);
}
/** `j` is as the rules show it now. Whoever holds it or one of its rides has the new times too. */
export function show(j: Journey, { journey, parts, arrival }: Timeline.Shown): Journey {
  if (journey != null) Object.assign(j, readWords(journey), { words: journey });
  const was = j.parts;
  j.parts = parts.map((part, k) => {
    const walk = walkLeg(j.legs[part.first]);
    return walk
      ? { ...walk, type: 'walk', ...(part.waitS && { waitS: part.waitS }) }
      : Object.assign(was?.[k] ?? {}, rideOf(j, part));
  });
  return hear(Object.assign(j, { t1: arrival * 1000 }));
}
/** A journey in the engine's words, which are to be kept as they are. null: nobody can read it. */
export function journeyIn(words: string, more: Partial<Journey> = {}): Journey | null {
  const shown = Timeline.open(timelineRules(), { journey: words });
  if (!shown) return null;
  // (the rides of another one that it was made of stay as they are)
  const j = { ...more, ...(more.legs ? {} : readWords(words)), words, parts: [] as JourneyPart[] } as Journey;
  j.t0 = j.dep * 1000;
  return show(j, shown);
}
export const journeyOf = (j: ApiJourney): Journey => journeyIn(journeyWords(j), j)!;
function at(ride: JourneyRide, k: number): JourneyPlatformAt {
  const q = ride.stops[k].quay!,
    pos = ll(q.pos);
  const exact = q.precision === QuayPrecision.EDGE || (q.precision === QuayPrecision.EDGE_AT_STATION && !!q.label);
  return {
    ll: pos,
    quay: q.id,
    label: splitPlatform(q.label).num,
    travel: (k === 0 ? ride.legs[0].bearing : null) ?? null,
    edge: exact ? { ref: q.label || '', level: q.level ?? null, ll: pos, side: q.side ? q.side.text : '' } : null,
  };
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
  pos: coord(p.lngLat),
  ...(p.kanteId?.startsWith('st:') ? { id: p.kanteId } : {}),
});
import type { Projected as Point } from './plan-wire.ts';
const project = (ref: Point, ll: LngLat): KanteAsk<typeof PlaceRefSchema> => ({
  ...(ref.positioned && { pos: coord(ll) }),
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
  from: LngLat | null | undefined,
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
  const stops = viasOf(via);
  const prepared = planDecision({
    prepare: {
      from: { positioned: true },
      to: { id: dest.kanteId, positioned: true },
      via: stops.map((v) => ({ id: v.kanteId, positioned: true, stayS: v.stayS })),
      time: seconds,
      arriveBy: mode === 'arr',
    },
  });
  if (!prepared) return null;
  const body: PlanBody = {
    start: { case: 'from', value: project(prepared.from!, from) },
    to: project(prepared.to, dest.lngLat),
    options: routing || options(),
  };
  if (stops.length) body.via = prepared.via.map((v, i) => ({ place: project(v, stops[i].lngLat), stayS: v.stayS }));
  if (prepared.time != null) body.time = prepared.time;
  if (prepared.arriveBy) body.arriveBy = true;
  return body;
}
const flows = new WeakMap<JourneyOptions['request'], PlanFlow>();
export async function ask(body: PlanAsk, current?: () => boolean, signal?: AbortSignal): Promise<PlanResponse | null> {
  if (!KANTE) throw Object.assign(new Error('engine.js not loaded'), { reason: 'off' });
  if (!rulesNow() || !hasWords()) await Promise.all([loadRules(), loadWords()]);
  let query = body;
  while (!current || current()) {
    let res;
    try {
      res = await KANTE.plan(query, signal);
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
  from: LngLat | null | undefined,
  dest: { lngLat?: LngLat | null; kanteId?: string } | null | undefined,
  query?: TimeQuery | null,
  want?: { rides: string },
  via?: ViaAsk,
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
  return (await execute(flow, flow.begin(retry), { body, choose }, via))?.options ?? null;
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
  try {
    const dispatch = page ? choosing(choose ?? {}, page.cursor, true) : choose;
    const res = await ask(
      { ...body, choose: dispatch, ...(page && { page: page.cursor }) },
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
    throw error;
  }
}
function flowFor(request: JourneyOptions['request']) {
  let flow = flows.get(request);
  if (!flow) {
    flow = new PlanFlow();
    flow.restore(request);
    flows.set(request, flow);
  }
  return flow;
}
async function again(o: JourneyOptions, conn: Journey) {
  const r = o.request,
    flow = flowFor(r);
  const choose = choosing({ ...r.choose, wanted: { rides: ridesOf(conn) } }, undefined, true);
  return (await execute(flow, flow.begin(true), { ...r, choose }, o.via, undefined, true))?.options ?? null;
}
async function more(o: JourneyOptions | null | undefined, dir: 'earlier' | 'later', selection?: () => Journey | null) {
  const r = o?.request;
  if (!o || !r) return false;
  const page = planDecision({ page: { ...cursors(r), direction: dir } });
  if (!page) return false;
  const { cursor } = page;
  const flow = flowFor(r),
    ticket = flow.page(dir);
  if (!ticket) return false;
  const result = await execute(flow, ticket, r, o.via, { old: o, cursor, selection });
  return result ? { selected: result.selected, boundary: result.boundary } : false;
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
    { nextSeq: nextCall } = planDecision({
      prepare: { onboard: true, to: { id: dest.kanteId, positioned: true }, nextSeq, nextAt: nextArr, now: nowS },
    })!;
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
  const res = await ask({ ...body, choose: { afterSeq: fromSeq } }),
    first = res?.journeys[0];
  if (!first) return null;
  // (the engine lets its first ride begin at a stop still to come: it is drawn from the one passed last)
  const best = journeyOf(first),
    along = { journey: best.words, trip: tripWords(trip), at: toNow(tripAt) / 1000, from: fromSeq },
    shown = Timeline.aboard(timelineRules(), along);
  if (shown) show(best, shown).t0 = best.dep * 1000;
  return { list: [best], walk: null, best, earlier: false, later: false, onward: res.onward, request: { body } };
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
  routed,
  options,
  longWalks,
};
