import { routed, walkParts } from './engine-walk.ts';
import { KANTE, type KanteAsk, type KanteError, type KanteTimeQuery } from './engine.ts';
import {
  AlertKind, CODE, Hills, Mode, QuayPrecision, Stairs, WalkKind, coord, ll, lls, pathOf,
  type Journey as ApiJourney, type Leg, type Line, type PlaceRefSchema, type PlanRequestSchema, type PlanResponse,
  type RideLeg, type StopCall, type Trip, type Walk,
} from './kante-api.ts';
import { SETTINGS, type TransportMode } from './settings.ts';
import type { JourneyChangeStep, JourneyStep, JourneyWalkStep } from './app/journey-steps.ts';
import { makesRides, sameRides, viasOf, type JourneyVia } from './shared-journey.ts';
import { nowMs, toNow } from './now.ts';
import { fromSwiss, swissParts } from './swiss-time.ts';
import { bearingDeg } from './geo.ts';
import { shownCategory } from './line-colors.ts';
import { loadShelter, outside, pickLessOutside } from './outside.ts';
import type { ShownLine } from './engine-departures.ts';
export type { ShownLine };
export type { KanteRoutedWalk, KanteStraightWalk, KanteWalkParts } from './engine-walk.ts';
export interface Journey extends ApiJourney { parts: JourneyPart[]; t0: number; t1: number; viaLeftOut?: boolean }
export type JourneyPart = JourneyRide | JourneyWalk;
export type JourneyWalk = Walk & { type: 'walk'; waitS?: number };
export interface RoutingOptions {
  walkSpeed: number; stairs: Stairs; escalators: boolean; wheelchair: boolean; hills: Hills;
  flatterChanges: boolean; transferMarginS: number; maxWalkMin: number; modes?: Mode[]; maxTransfers?: number;
}
export type PlanBody = KanteAsk<typeof PlanRequestSchema> & { options: RoutingOptions };
export interface RideTripLive { trip?: Trip; at: number; fails: number; busy?: boolean }
export interface JourneyRide {
  type: 'ride'; legs: RideLeg[]; line: ShownLine; headsign: string; stops: StopCall[];
  from: StopCall; to: StopCall; seqIdx: Map<number, number>[]; live: RideTripLive[];
}
export interface SharedRides { rides: string; core?: string }
export interface JourneyOptions {
  list: Journey[]; walk: Journey | null; best: Journey; shared?: Journey | null; earlier: boolean; later: boolean;
  /** Planned through these: the trip's vias may be fewer by now (those behind you are gone). */
  via?: JourneyVia | null;
  request: { body: PlanBody; earlier?: string | null; later?: string | null; want?: SharedRides };
}
export interface JourneyEdge { ref: string; level: number | null; ll: LngLat; side: string }
export interface JourneyPlatformAt { ll: LngLat; quay?: string; edge: JourneyEdge | null; travel: number | null }
export const viaLeftOut = (o: JourneyOptions | null | undefined) => !!o && [...o.list, o.walk].some((j) => !!j?.viaLeftOut);
export const rideLeg = (l: Leg | null | undefined): RideLeg | null => (l?.kind.case === 'ride' ? l.kind.value : null);
export const walkLeg = (l: Leg | null | undefined): Walk | null => (l?.kind.case === 'walk' ? l.kind.value : null);
export const rideLegs = (j: { legs: Leg[] }): RideLeg[] => j.legs.map(rideLeg).filter((l): l is RideLeg => !!l);
export const ridesOf = (j: { legs: Leg[] }) => rideLegs(j).map((l) => `${l.tripId}|${l.serviceDate}|${l.from?.seq}|${l.to?.seq}`).join(' ');
export const noTimetable = (e: unknown) => KANTE.failure(e) === 'refused' && (e as KanteError).code === CODE.OutOfRange;
const ENGINE_MODES: Record<TransportMode, Mode[]> = {
  train: [Mode.RAIL, Mode.RACK], tram: [Mode.TRAM, Mode.METRO], bus: [Mode.BUS, Mode.ON_DEMAND, Mode.OTHER],
  ship: [Mode.BOAT], cableway: [Mode.CABLEWAY, Mode.FUNICULAR, Mode.LIFT],
};
const NORMAL_KMH = 4.7, CAREFUL_MARGIN_S = 60, ARR = ['arr', 'aimedArr'] as const, DEP = ['dep', 'aimedDep'] as const;
const callsOf = (leg: RideLeg): StopCall[] => [leg.from!, ...leg.intermediate, leg.to!];
const sameLL = (a: LngLat | null | undefined, b: LngLat | null | undefined) => !!a && !!b && a[0] === b[0] && a[1] === b[1];
function options(): RoutingOptions {
  const p = SETTINGS.prefs(), modes = SETTINGS.transportations();
  return {
    walkSpeed: Math.round((p.walkKmh / 3.6) * 1000) / 1000, stairs: p.stepFree ? Stairs.NEVER : p.fewerStairs ? Stairs.AVOID : Stairs.OK,
    escalators: !p.noEscalators, wheelchair: !!p.wheelchair, hills: p.avoidHills ? Hills.AVOID : p.ignoreHills ? Hills.IGNORE : Hills.NORMAL,
    flatterChanges: p.flatterChanges, maxWalkMin: p.maxWalkMin,
    transferMarginS: Math.max(p.extraChangeMin * 60, p.stepFree || p.wheelchair || p.walkKmh < NORMAL_KMH ? CAREFUL_MARGIN_S : 0),
    ...(modes.length ? { modes: modes.flatMap((m) => ENGINE_MODES[m] || []) } : {}),
  };
}
export function lineOf(line: Partial<Line> | null | undefined, to: string): ShownLine {
  const l = line || {}, own = (l.category || '').toUpperCase(), category = shownCategory(l.mode, own), name = l.name || '';
  const number = category === own && name.toUpperCase().startsWith(own) ? name.slice(own.length).trim() : name;
  return { name: `${category} ${number}`.trim(), category, number, operator: l.operator || '', to };
}
function writeCall(stop: StopCall, call: StopCall, arr: boolean, dep: boolean) {
  const old = { ...stop } as Record<string, unknown>, s = stop as unknown as Record<string, unknown>;
  Object.keys(s).forEach((k) => delete s[k]);
  Object.assign(s, call);
  for (const [keep, keys] of [[!arr, ARR], [!dep, DEP]] as const) if (keep)
    for (const k of keys) old[k] != null ? (s[k] = old[k]) : delete s[k];
}
function rideOf(legs: RideLeg[]): JourneyRide {
  const stops: StopCall[] = [], seqIdx = legs.map(() => new Map<number, number>()), first = legs[0];
  legs.forEach((leg, n) => callsOf(leg).forEach((call, k, list) => {
    if (call.skipped && k > 0 && k < list.length - 1) return;
    if (n > 0 && k === 0) writeCall(stops[stops.length - 1], call, false, true);
    else stops.push({ ...call });
    seqIdx[n].set(call.seq, stops.length - 1);
  }));
  return {
    type: 'ride', legs, line: lineOf(first.line, first.headsign), headsign: first.headsign,
    stops, from: stops[0], to: stops.at(-1)!, seqIdx, live: legs.map(() => ({ at: 0, fails: 0 })),
  };
}
function applyTrip(ride: JourneyRide, n: number, trip: Trip) {
  const idx = ride.seqIdx[n], leg = ride.legs[n], last = ride.legs.length - 1;
  if (!idx || !leg) return;
  for (const c of trip.calls || []) {
    const k = idx.get(c.seq);
    if (k != null) writeCall(ride.stops[k], c, !(n > 0 && c.seq === leg.from!.seq), !(n < last && c.seq === leg.to!.seq));
  }
  let prev = -Infinity;
  for (const s of ride.stops) if (!s.skipped) for (const t of ['arr', 'dep'] as const) if (s[t] != null) s[t] = prev = Math.max(prev, s[t]!);
}
/** The leg of `ride` as `trip` makes it, another vehicle of its line that stops at the same stops from where you board to where you get off: with
 *  that one's calls, times and way. null: it is none (or the same one, or you stay seated while it goes on as another trip). */
function legOn(ride: JourneyRide, trip: Trip): RideLeg | null {
  const was = ride.legs[0], station = (c: StopCall) => c.quay?.stationId || '', want = ride.stops.filter((c) => !c.skipped).map(station), calls = trip.calls.filter((c) => !c.skipped);
  if (ride.legs.length !== 1 || trip.cancelled || (trip.tripId === was.tripId && trip.serviceDate === was.serviceDate) || want.includes('')
    || (['mode', 'category', 'name'] as const).some((k) => trip.line?.[k] !== was.line?.[k])) return null;
  const a = calls.findIndex((_, i) => i + want.length <= calls.length && want.every((s, k) => station(calls[i + k]) === s));
  // (`from`: none, all of the leg is cut out of the trip; the other ways and changes are of the vehicle you are not on)
  return a < 0 ? null : rideFrom({ ...was, tripId: trip.tripId, serviceDate: trip.serviceDate, line: trip.line, headsign: trip.headsign, number: trip.number, towards: undefined,
    cancelled: false, live: trip.live, otherWays: [], changeStops: [], from: undefined, to: calls[a + want.length - 1] }, trip, calls[a].seq);
}
/** You are on `trip` in place of the vehicle planned for `ride`, asked for at `tripAt`: the ride is that one's from here on, with its times and
 *  platforms, and it is asked for in place of the other. */
function rideOn(ride: JourneyRide, trip: Trip, tripAt: number) {
  const leg = legOn(ride, trip);
  if (!leg) return;
  Object.assign(ride, rideOf([leg]));
  ride.live[0] = { trip, at: toNow(tripAt), fails: 0 };
  applyTrip(ride, 0, trip);
}
function legWay(ride: JourneyRide, n: number, nCalls: number): { path: LngLat[]; at: number[] } | null {
  const leg = ride.legs[n], trip = ride.live[n]?.trip, tripWay = trip ? lls(trip.path) : [];
  if (trip && tripWay.length > 1 && trip.pathAt.length === trip.calls.length) {
    const ia = trip.calls.findIndex((c) => c.seq === leg.from!.seq), ib = trip.calls.findIndex((c) => c.seq === leg.to!.seq), base = trip.pathAt[ia];
    if (ia >= 0 && ib - ia + 1 === nCalls && trip.pathAt[ib] > base)
      return { path: tripWay.slice(base, trip.pathAt[ib] + 1), at: trip.pathAt.slice(ia, ib + 1).map((x) => x - base) };
  }
  const way = lls(leg.path);
  return way.length > 1 && leg.pathAt.length === nCalls ? { path: way, at: leg.pathAt } : null;
}
function ridePath(ride: JourneyRide): { path: LngLat[]; idx: number[] } | null {
  const path: LngLat[] = [], idx: (number | null)[] = ride.stops.map(() => null);
  for (let n = 0; n < ride.legs.length; n++) {
    const calls = callsOf(ride.legs[n]), way = legWay(ride, n, calls.length);
    if (!way) return null;
    const skip = path.length && sameLL(path.at(-1), way.path[0]) ? 1 : 0, base = path.length - skip;
    path.push(...way.path.slice(skip));
    calls.forEach((c, k) => {
      const i = ride.seqIdx[n].get(c.seq);
      if (i != null && idx[i] == null) idx[i] = base + way.at[k];
    });
  }
  return idx.every((i) => i != null) ? { path, idx: idx as number[] } : null;
}
function at(ride: JourneyRide, k: number): JourneyPlatformAt {
  const q = ride.stops[k].quay!, pos = ll(q.pos);
  const exact = q.precision === QuayPrecision.EDGE || (q.precision === QuayPrecision.EDGE_AT_STATION && !!q.label);
  return {
    ll: pos, quay: q.id, travel: (k === 0 ? ride.legs[0].bearing : null) ?? null,
    edge: exact ? { ref: q.label || '', level: q.level ?? null, ll: pos, side: q.side ? q.side.text : '' } : null,
  };
}
const shownSecs = (leg: Pick<Walk, 'distanceM' | 'durationS'>) => (leg.distanceM >= 10 ? Math.max(30, leg.durationS) : leg.durationS);
export function journeyOf(j: ApiJourney): Journey {
  const groups: (RideLeg[] | JourneyWalk)[] = [];
  let ride: RideLeg[] | null = null;
  for (const l of j.legs) {
    const leg = rideLeg(l), walk = walkLeg(l);
    if (leg) leg.stayOnBoard && ride ? ride.push(leg) : groups.push((ride = [leg]));
    else {
      ride = null;
      if (walk && !(walk.kind === WalkKind.TRANSFER && !(walk.distanceM > 0) && !(walk.durationS > 0) && !walk.steps?.length)) groups.push({ ...walk, type: 'walk' });
    }
  }
  const parts = groups.map<JourneyPart>((g) => (Array.isArray(g) ? rideOf(g) : g)), last = parts.findLastIndex((p) => p.type === 'ride');
  let arrival = j.arr;
  if (last >= 0) {
    const end = (parts[last] as JourneyRide).to;
    arrival = end.aimedArr ?? end.arr!;
    for (let i = last + 1, was = end.arr; i < parts.length; i++) {
      const w = parts[i] as JourneyWalk;
      if (was != null && w.dep > was) arrival += w.waitS = w.dep - was;
      arrival += shownSecs(w);
      was = w.arr;
    }
    arrival = Math.round(arrival / 60) * 60;
  }
  return { ...j, parts, t0: j.dep * 1000, t1: arrival * 1000 };
}
interface Offers { list: ApiJourney[]; walk: ApiJourney | null }
const cancelled = (j: ApiJourney) => j.legs.some((l) => !!rideLeg(l)?.cancelled);
const missed = (j: ApiJourney) => (j.alerts || []).some((a) => a.kind === AlertKind.MISSED_CONNECTION);
/** Neither cancelled nor with a connection missed. */
export const runs = (j: ApiJourney) => !cancelled(j) && !missed(j);
const byDeparture = (a: Journey, b: Journey) => a.dep - b.dep;
const planCost = (j: ApiJourney, arriveBy?: boolean) => (arriveBy ? -j.dep : j.arr) + j.transfers * 180;
const cheapest = <T extends ApiJourney>(js: T[], arriveBy?: boolean) =>
  js.reduce<T | null>((a, b) => (a && planCost(a, arriveBy) <= planCost(b, arriveBy) ? a : b), null);
function runsForward(j: ApiJourney) {
  let arrived = -Infinity;
  return j.dep <= j.arr && j.legs.every((leg) => {
    const l = rideLeg(leg), w = walkLeg(leg);
    if (!l) {
      if (!w || w.dep < arrived || w.arr < w.dep) return !w;
      if (w.kind !== WalkKind.TRANSFER) arrived = Math.max(arrived, w.arr);
      return true;
    }
    const ts = [l.onboard ? null : l.from?.dep, ...l.intermediate.filter((c) => !c.skipped).flatMap((c) => [c.arr, c.dep]), l.to?.arr]
      .filter((t): t is number => t != null);
    if (ts.some((t, i) => t < (i ? ts[i - 1] : arrived))) return false;
    if (ts.length) arrived = ts.at(-1)!;
    return true;
  });
}
function offers(res: PlanResponse, body: PlanBody): Offers {
  let list = (res.journeys || []).filter((j) => j.legs?.length && runsForward(j));
  if (list.some((j) => !cancelled(j) && !missed(j))) list = list.filter((j) => cancelled(j) || !missed(j));
  const only = res.walkOnly?.legs.length === 1 ? walkLeg(res.walkOnly.legs[0]) : null;
  let walk = only && !body.via?.length ? res.walkOnly! : null;
  if (walk && only && body.arriveBy && body.time) {
    const dep = body.time - walk.durationS, arr = body.time;
    walk = { ...walk, dep, arr, legs: [{ ...walk.legs[0], kind: { case: 'walk', value: { ...only, dep, arr } } }] };
  }
  return { list, walk };
}
function pick({ list, walk }: Offers, body: PlanBody) {
  const best = cheapest(list.some((j) => !cancelled(j)) ? list.filter((j) => !cancelled(j)) : list, body.arriveBy);
  if (!walk || !best || cancelled(best)) return (best && !cancelled(best)) ? best : walk || best;
  const noSlower = body.arriveBy ? walk.dep >= best.dep : walk.arr <= best.arr;
  return noSlower && (walk.durationS <= body.options.maxWalkMin * 60 || longWalks(best).size > 0) ? walk : best;
}
function prune(list: Journey[]) {
  const long = new Map(list.map((j) => [j, longWalks(j).size > 0])), less = SETTINGS.prefs().lessOutside;
  return list.filter((a) => cancelled(a) || !list.some((b) =>
    b !== a && !cancelled(b) && !(long.get(b) && !long.get(a)) && b.dep >= a.dep && b.arr <= a.arr && b.transfers <= a.transfers
    && (b.dep > a.dep || b.arr < a.arr || b.transfers < a.transfers) && (!less || outside(b).cost <= outside(a).cost + 30)));
}
type TimeQuery = KanteTimeQuery & { at?: number };
type ViaAsk = JourneyVia | null | undefined;
const placeRef = (p: { lngLat: LngLat; kanteId?: string }): KanteAsk<typeof PlaceRefSchema> =>
  ({ pos: coord(p.lngLat), ...(p.kanteId?.startsWith('st:') ? { id: p.kanteId } : {}) });
const viaAtEnd = (e: unknown) => /a via station or place is an end of the journey/.test((e as Error | null)?.message || '');
/** Why the engine plans nothing through several vias, in words. (A single one too close to an end is left out instead, see ask().) */
export const viaRefusal = (e: unknown) => (viaAtEnd(e) ? 'A via stop is too close to the start or destination. Remove it, or choose one further away.'
  : /two via places in a row/.test((e as Error | null)?.message || '') ? 'Two via stops in a row are within walking distance of each other. Keep one of them, with a stay long enough for both.' : null);
export function request(fromLL: LngLat | null | undefined, dest: { lngLat?: LngLat | null; kanteId?: string } | null | undefined,
  query?: TimeQuery | null, routing?: RoutingOptions, via?: ViaAsk) {
  if (!fromLL || !dest?.lngLat) return null;
  const body: PlanBody = { start: { case: 'from', value: { pos: coord(fromLL) } }, to: placeRef({ lngLat: dest.lngLat, kanteId: dest.kanteId }), options: routing || options() };
  if (via) body.via = viasOf(via).map((v) => (KANTE && (KANTE.has('via_place') || !KANTE.ok()) ? { place: placeRef(v), stayS: v.stayS } : { station: v.kanteId || '', stayS: v.stayS }));
  const { mode, date, time, at: atMs } = query || {};
  if (date || time) {
    const now = swissParts(nowMs()), t = fromSwiss(date || now.date, time || now.time, atMs);
    if (!Number.isFinite(t)) return null;
    body.time = Math.floor(t / 1000);
    if (mode === 'arr') body.arriveBy = true;
  }
  return body;
}
export async function ask(body: KanteAsk<typeof PlanRequestSchema>): Promise<PlanResponse | null> {
  if (!KANTE) throw Object.assign(new Error('engine.js not loaded'), { reason: 'off' });
  try { return await KANTE.plan(body); }
  catch (e) {
    if (body.via?.length === 1 && viaAtEnd(e)) {
      delete body.via;
      const res = await ask(body);
      for (const j of res ? [...res.journeys, res.walkOnly] : []) if (j) (j as Journey).viaLeftOut = true;
      return res;
    }
    if (KANTE.failure(e) === 'refused' && !noTimetable(e) && !viaRefusal(e)) return null;
    throw e;
  }
}
const findShared = (all: Journey[], want: SharedRides, body: PlanBody) =>
  cheapest(all.filter((j) => sameRides(ridesOf(j), want.rides)), body.arriveBy)
  || cheapest(all.filter((j) => makesRides(ridesOf(j), want.rides)), body.arriveBy)
  || (want.core ? cheapest(all.filter((j) => makesRides(ridesOf(j), want.core!)), body.arriveBy) : null);
const LOCAL = new Set<Mode>([Mode.BUS, Mode.TRAM, Mode.METRO, Mode.ON_DEMAND]);
function coreOf(j: { legs: Leg[] }) {
  const legs = j.legs.filter((l) => !!rideLeg(l)), mode = (l: Leg) => rideLeg(l)?.line?.mode ?? Mode.UNSPECIFIED;
  let a = 0, b = legs.length;
  while (a < b && LOCAL.has(mode(legs[a]))) a++;
  while (b > a && LOCAL.has(mode(legs[b - 1]))) b--;
  return a >= b || (a === 0 && b === legs.length) ? '' : ridesOf({ legs: legs.slice(a, b) });
}
async function plans(fromLL: LngLat | null | undefined, dest: { lngLat?: LngLat | null; kanteId?: string } | null | undefined,
  query?: TimeQuery | null, want?: SharedRides & { options?: RoutingOptions }, via?: ViaAsk): Promise<JourneyOptions | null> {
  const body = request(fromLL, dest, query, want?.options, via);
  if (!body) return null;
  const lessOn = !!SETTINGS.prefs().lessOutside, via0 = body.via;
  const closer: PlanBody | null = lessOn && !want?.options
    ? { ...body, options: { ...body.options, maxWalkMin: Math.min(body.options.maxWalkMin, 8), transferMarginS: body.options.transferMarginS + 120 } } : null;
  const [answer, extra] = await Promise.all([
    ask(body), closer ? ask(closer).catch(() => null) : null,
    lessOn ? Promise.race([loadShelter(), new Promise((r) => setTimeout(r, 4000))]) : null,
  ]);
  if (!answer) return null;
  const seen = new Set(answer.journeys.map(ridesOf));
  const res = extra?.journeys.length ? { ...answer, journeys: [...answer.journeys, ...extra.journeys.filter((j) => !seen.has(ridesOf(j)))] } : answer;
  const o = offers(res, body), first = pick(o, body);
  if (!first) return null;
  const made = new Map<ApiJourney, Journey>(o.list.map((j) => [j, journeyOf(j)])), all = [...made.values()], walk = o.walk ? journeyOf(o.walk) : null;
  const shared = !want ? undefined : want.rides ? findShared(all, want, body) : walk;
  let best = shared || (first === o.walk ? walk! : made.get(first)!);
  if (!want && lessOn && best !== walk) best = pickLessOutside(all.filter((j) => !cancelled(j) && !missed(j)), best, !!body.arriveBy);
  const list = prune(all);
  if (best !== walk && !list.includes(best)) list.push(best);
  return {
    list: list.sort(byDeparture), walk, best, shared, via, earlier: !!res.earlier, later: !!res.later,
    request: { body: via0 ? { ...body, via: via0 } : body, earlier: res.earlier, later: res.later, want: want && { rides: want.rides, core: want.core } },
  };
}
async function more(o: JourneyOptions | null | undefined, dir: 'earlier' | 'later') {
  const r = o?.request, cursor = r?.[dir];
  if (!o || !r || !cursor) return false;
  const page = { ...r.body, page: cursor }, res = await ask(page), seen = new Set(o.list.map((c) => c.id));
  const fresh = res ? offers(res, page).list.filter((j) => !seen.has(j.id)).map(journeyOf) : [];
  const again = new Map(fresh.map((j) => [ridesOf(j), j] as const).filter(([k]) => k)), kept = o.list.filter((c) => !again.has(ridesOf(c)));
  if (o.best && again.has(ridesOf(o.best))) o.best = again.get(ridesOf(o.best))!;
  if (o.shared && again.has(ridesOf(o.shared))) o.shared = again.get(ridesOf(o.shared))!;
  const found = o.shared === null && r.want ? findShared(fresh, r.want, r.body) : null;
  if (found) o.shared = o.best = found;
  o.list = prune([...kept, ...fresh]);
  for (const keep of [o.best, o.shared]) if (keep && keep !== o.walk && !o.list.includes(keep)) o.list.push(keep);
  o.list.sort(byDeparture);
  o[dir] = !!(r[dir] = res?.[dir] || null);
  return true;
}
/** The ride `leg` of `trip`, boarded at its call `fromSeq` instead. */
export function rideFrom(leg: RideLeg, trip: Trip, fromSeq: number): RideLeg {
  const calls = trip.calls || [], ia = calls.findIndex((c) => c.seq === fromSeq), iz = calls.findIndex((c) => c.seq === leg.to!.seq);
  if (ia < 0 || iz <= ia || fromSeq === leg.from?.seq) return leg;
  const own = calls.slice(ia, iz + 1), line = own.filter((c) => c.quay?.pos).map((c) => ll(c.quay!.pos)), way = lls(trip.path);
  const hasWay = way.length && trip.pathAt.length === calls.length && trip.pathAt[iz] > trip.pathAt[ia];
  return {
    ...leg, from: own[0], intermediate: own.slice(1, -1), to: own.at(-1)!, geometry: pathOf(line),
    path: hasWay ? pathOf(way.slice(trip.pathAt[ia], trip.pathAt[iz] + 1)) : '',
    pathAt: hasWay ? trip.pathAt.slice(ia, iz + 1).map((x) => x - trip.pathAt[ia]) : [],
    straightHops: hasWay ? trip.straightHops.filter((h) => h >= ia && h < iz).map((h) => h - ia) : [],
    ...(line[0] && line[1] ? { bearing: Math.round(bearingDeg(line[0], line[1])) } : {}),
  };
}
function fromStop(j: ApiJourney, trip: Trip, fromSeq: number): ApiJourney {
  const leg = rideLeg(j.legs[0]);
  if (!leg?.from || !leg.to || fromSeq >= leg.from.seq) return j;
  const ride = rideFrom(leg, trip, fromSeq);
  if (ride === leg) return j;
  const dep = Math.min(ride.from!.dep ?? ride.from!.arr ?? j.dep, j.dep);
  return { ...j, dep, durationS: j.arr - dep, legs: [{ ...j.legs[0], kind: { case: 'ride', value: ride } }, ...j.legs.slice(1)] };
}
async function onboard(trip: Trip, tripAt: number, fromSeq: number, nextSeq: number | null,
  dest: { lngLat?: LngLat | null; kanteId?: string }, nowS = nowMs() / 1000, via?: ViaAsk): Promise<JourneyOptions | null> {
  const base = request(dest.lngLat, dest, null, undefined, via);
  if (!base) return null;
  const next = nextSeq == null ? null : (trip.calls || []).find((c) => c.seq === nextSeq), nextArr = next ? next.arr ?? next.dep ?? null : null;
  const body: PlanBody = {
    to: base.to, options: base.options, ...(base.via ? { via: base.via } : {}),
    start: { case: 'onboard', value: { tripId: trip.tripId, serviceDate: trip.serviceDate, ...(nextArr != null && nextArr >= nowS - 60 ? { nextSeq: nextSeq! } : {}) } },
  };
  const res = await ask(body);
  if (!res) return null;
  const first = pick({
    list: offers(res, body).list.filter((j) => {
      const f = rideLeg(j.legs[0]);
      return !!f && f.tripId === trip.tripId && f.serviceDate === trip.serviceDate && (f.to?.seq ?? -1) > fromSeq
        && !cancelled(j) && !(j.alerts || []).some((a) => a.kind === AlertKind.MISSED_CONNECTION || a.kind === AlertKind.CANCELLED);
    }),
    walk: null,
  }, body);
  if (!first) return null;
  const best = journeyOf(fromStop(first, trip, fromSeq)), ride = best.parts[0];
  if (ride?.type === 'ride') ((ride.live[0] = { trip, at: toNow(tripAt), fails: 0 }), applyTrip(ride, 0, trip));
  return { list: [best], walk: null, best, earlier: false, later: false, request: { body } };
}
function setWalk(st: JourneyWalkStep | JourneyChangeStep, leg: Walk) {
  st.walkS = leg.durationS;
  st.kanteWalk = !leg.approximate && lls(leg.geometry).length > 1;
  if (st.kanteWalk) Object.assign(st, walkParts(leg));
  else if (leg.approximate && st.lines.length === 1) ((r) => r && (st.walks = [{ ...r, coords: st.lines[0] }]))(routed(leg));
}
function requay(steps: JourneyStep[], changed: () => void) {
  const sameEdge = (x: JourneyPlatformAt, y: JourneyPlatformAt | null | undefined) =>
    (x.edge?.ref ?? null) === (y?.edge?.ref ?? null) && (x.edge?.level ?? null) === (y?.edge?.level ?? null) && x.quay === y?.quay;
  const level = (x: JourneyPlatformAt | null | undefined) => x?.edge?.level || 0;
  const rewalk = new Map<JourneyWalkStep | JourneyChangeStep, [LngLat, LngLat]>();
  const floorOnly = (w: JourneyStep | undefined) =>
    w?.type === 'change' && !w.lines.length && w.points[0] && w.points[1] && !rewalk.has(w) && rewalk.set(w, [w.points[0], w.points[1]]);
  let moved = false;
  steps.forEach((st, i) => {
    if (st.type !== 'ride') return;
    const way = st.pathIdx ? ridePath(st.s) : null;
    if (way && (way.path.length !== st.path.length - 2 || way.path.some((p, k) => !sameLL(p, st.path[k + 1]))))
      [st.path, st.pathIdx, moved] = [[st.path[0], ...way.path, st.path.at(-1)!], way.idx.map((k) => k + 1), true];
    const d = at(st.s, 0), a = at(st.s, st.s.stops.length - 1), sd = sameLL(d.ll, st.depLL), sa = sameLL(a.ll, st.arrLL);
    if (sd && sa && sameEdge(d, st.depAt) && sameEdge(a, st.arrAt)) return;
    const prev = steps[i - 1], next = steps[i + 1], final = steps.at(-1)!;
    moved = true;
    if (sd && !sameEdge(d, st.depAt)) floorOnly(prev);
    if (sa && !sameEdge(a, st.arrAt)) floorOnly(next);
    if (sd && sa) return void Object.assign(st, { depAt: d, arrAt: a });
    if (!sd && (prev?.type === 'walk' || prev?.type === 'change')) {
      const from = prev.walked ? prev.lines[0]?.[0] : prev.type === 'change' ? prev.points[0] : prev.lines[0]?.[0];
      prev.type === 'change' ? (prev.points[1] = d.ll) : (prev.board = d.ll);
      if (from) rewalk.set(prev, [(rewalk.get(prev) || [from])[0], d.ll]);
    }
    if (!sa) {
      if (final.type === 'arrive' && final.from === st.s) final.end = a.ll;
      if (next?.type === 'walk' || next?.type === 'change') {
        const to = next.type === 'change' ? next.points[1] : next.toLL || next.lines?.at(-1)?.at(-1);
        next.type === 'change' ? (next.points[0] = a.ll) : (next.alight = a.ll);
        if (to && !next.walked) rewalk.set(next, [a.ll, (rewalk.get(next) || ([null, to] as [null, LngLat]))[1]]);
      }
    }
    const straight = st.path === st.stops; // (a new line, not the old one changed: `cumOf()` keeps its distances)
    st.stops = [d.ll, ...st.stops.slice(1, -1), a.ll];
    st.path = straight ? st.stops : [d.ll, ...st.path.slice(1, -1), a.ll];
    Object.assign(st, { depAt: d, depLL: d.ll, arrAt: a, arrLL: a.ll });
  });
  rewalk.forEach(([a, b], st) => {
    const i = steps.indexOf(st), before = steps[i - 1], after = steps[i + 1];
    const lines = sameLL(a, b) && level(before?.type === 'ride' ? before.arrAt : null) === level(after?.type === 'ride' ? after.depAt : null) ? [] : [[a, b]];
    Object.assign(st, { lines, walks: undefined, floors: undefined, kanteWalk: false },
      !lines.length ? { walkS: 0, walkEst: false, ...(st.type === 'change' ? { walkMin: 0 } : { min: 0 }) } : {});
  });
  if (moved) changed();
}
/** `at`: of the walks to and from a via only these (there may be several vias). */
const longWalks = (j: ApiJourney, at?: readonly Pick<Walk, 'dep'>[]): Set<WalkKind> =>
  new Set((j.alerts || []).filter((a) => a.kind === AlertKind.LONG_WALK && a.leg != null)
    .flatMap((a) => ((w) => (w && (!at || (w.kind !== WalkKind.TO_VIA && w.kind !== WalkKind.FROM_VIA) || at.some((x) => x.dep === w.dep)) ? [w.kind] : []))(walkLeg(j.legs[a.leg!]))));
export const KanteJourney = { line: lineOf, plans, coreOf, more, onboard, at, ridePath, walkSecs: shownSecs, setWalk, routed, applyTrip, legOn, rideOn, requay, options, longWalks };
