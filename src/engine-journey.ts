// Journeys from the Kante engine (engine.ts): the app's journeys are the engine's, laid out as the trip is shown.
//
// A Journey (below) is the engine's journey with `parts`: its walk legs as they are, and its
// ride legs as rides. A ride is one leg, or more when you stay seated while the vehicle goes on as another trip;
// its `stops` are the engine's calls, so the sheet, the map and live tracking read the engine's boarding points
// and times directly (`arr` / `dep` expected, `aimedArr` / `aimedDep` as timetabled). Live data from GetTrip is
// written into those calls (applyTrip()).
//
// Walking speed, step-free, extra change time, maximum walk and transport types go in as routing options:
// the engine only offers changes that work with them. Nothing is retimed or filtered afterwards.
//
// plans() gives every journey the engine offers for a trip (and walking all the way when that is near enough),
// with the one to show first. It throws when the engine is off or cannot be reached, so the page can say so.
import { routed, walkParts } from './engine-walk.ts';
import { CODE } from './grpc-web.ts';
import { KANTE, type KanteAsk, type KanteError, type KanteTimeQuery } from './engine.ts';
import {
  AlertKind, Hills, Mode, QuayPrecision, Stairs, WalkKind, coord, ll, lls, pathOf,
  type Journey as ApiJourney, type Leg, type Line, type PlaceRefSchema, type PlanRequestSchema, type PlanResponse,
  type RideLeg, type StopCall, type Trip, type Walk,
} from './kante-api.ts';
import { SETTINGS, type TransportMode } from './settings.ts';
import type { JourneyChangeStep, JourneyStep, JourneyWalkStep } from './app/journey-steps.ts';
import { makesRides, sameRides } from './shared-journey.ts';
import { nowMs, toNow } from './now.ts';
import { fromSwiss, swissParts } from './swiss-time.ts';
import { bearingDeg } from './geo.ts';
import { categoryMode } from './line-colors.ts';
import { loadShelter, outside, pickLessOutside } from './outside.ts';

// ---------------------------------------------------------------- a journey

/** A journey as the app keeps it: the engine's journey (Plan, kante/proto/kante/v1/engine.proto), with its legs
 *  laid out as the trip is shown (`parts`) and the times the app shows for it. KanteJourney.plans()
 *  (src/engine-journey.ts) makes them. */
export interface Journey extends ApiJourney {
  /** The legs as the trip is shown, in order: rides (each one or more of the engine's ride legs) and the engine's
   *  walk legs. A change at the very same boarding point has no walk. */
  parts: JourneyPart[];
  /** When it starts, ms: the engine's `dep`. */
  t0: number;
  /** When it arrives as timetabled, ms: the last ride's arrival plus the walk after it (a later live arrival is the steps'). */
  t1: number;
  /** Planned without the via: the engine took it for an end of the journey (ask()). */
  viaLeftOut?: boolean;
}
export type JourneyPart = JourneyRide | JourneyWalk;
/** A walk of the journey: the engine's walk leg, marked as a walk among the rides. */
/** waitS: a walk after the last ride that leaves after the ride's arrival or the walk before it (as the engine has
 *  it): the stay at the via before it, seconds (from a via station, or on from a via place: WalkKind.FROM_VIA). */
export type JourneyWalk = Walk & { type: 'walk'; waitS?: number };
/** The routing options as the app sends them, from the traveller's settings (KanteJourney.options()): the engine's
 *  PlanOptions with every one the settings decide set. */
export interface RoutingOptions {
  /** m/s */
  walkSpeed: number;
  stairs: Stairs;
  escalators: boolean;
  wheelchair: boolean;
  hills: Hills;
  flatterChanges: boolean;
  transferMarginS: number;
  maxWalkMin: number;
  /** The modes to travel with; left out: all. */
  modes?: Mode[];
  maxTransfers?: number;
}
/** A plan request as the app sends it: always with the traveller's routing options. */
export type PlanBody = KanteAsk<typeof PlanRequestSchema> & { options: RoutingOptions };
/** A ride leg of a journey's legs, or null for a walk. */
export const rideLeg = (l: Leg | null | undefined): RideLeg | null => (l && l.kind.case === 'ride' ? l.kind.value : null);
/** A walk leg of a journey's legs, or null for a ride. */
export const walkLeg = (l: Leg | null | undefined): Walk | null => (l && l.kind.case === 'walk' ? l.kind.value : null);
/** The ride legs of a journey, in order. */
export const rideLegs = (j: { legs: Leg[] }): RideLeg[] => j.legs.map(rideLeg).filter((l): l is RideLeg => !!l);
/** A line as the badges, colours and modes read it (lineLabel(), lineColor(), modeOf()): category "IC", number "8". */
export interface ShownLine {
  name: string; category: string; number: string; operator: string;
  /** Where the ride goes (its headsign): which of an operator's lines of one number it is (lineColor()). */
  to?: string;
}
/** One ride: the trips of the engine you ride (more than one when you stay seated while the vehicle goes on as
 *  another trip; it is shown under the line you board), and every stop it stops at. */
export interface JourneyRide {
  type: 'ride';
  /** The engine's ride legs, in order. */
  legs: RideLeg[];
  /** The first leg's line, as shown. */
  line: ShownLine;
  /** Where it goes (the first leg's headsign). */
  headsign: string;
  /** The engine's calls at every stop it stops at, where you board and where you get off included (stops it skips
   *  today are left out). At a stop where the trip changes there is one, with the arrival of the trip before and
   *  the departure of the next. Live data (applyTrip()) is written into these objects, so they stay the same ones. */
  stops: StopCall[];
  /** stops[0] and the last of them: where you board and where you get off. */
  from: StopCall;
  to: StopCall;
  /** For each leg: its call's seq → the stop's place in `stops`. */
  seqIdx: Map<number, number>[];
  /** For each leg: what the engine said last about its trip (live-engine.ts). */
  live: RideTripLive[];
}
/** What the engine said last about one trip of a ride: GetTrip, asked every 30 s while the trip is on. */
export interface RideTripLive {
  /** The last answer. */
  trip?: Trip;
  /** When it came in (ms; 0 = not yet). */
  at: number;
  /** Polls in a row without an answer. */
  fails: number;
  /** A request is under way. */
  busy?: boolean;
}
// ---------------------------------------------------------------- the journeys to choose from

/** Every way on offer to make the trip (`journeyOptions`), as KanteJourney.plans() answers. */
export interface JourneyOptions {
  /** By public transport, in order of departure. */
  list: Journey[];
  /** On foot all the way, when that is near enough (up to about 3.5 km and 50 minutes); else null. */
  walk: Journey | null;
  /** The one shown first: one of `list`, or `walk`. */
  best: Journey;
  /** The shared connection plans() was asked to look for (it is `best`); null when it is not offered. */
  shared?: Journey | null;
  /** Whether there are earlier and later ones to fetch (KanteJourney.more()). */
  earlier: boolean;
  later: boolean;
  /** What more() asks on with: the request plans() sent, and the engine's pages before and after (null: none left);
   *  `want`: the shared connection plans() looked for, for more() to look for it on its pages too. */
  request: { body: PlanBody; earlier?: string | null; later?: string | null; want?: SharedRides };
}
/** Whether a journey on offer was planned without the via (Journey.viaLeftOut). */
export const viaLeftOut = (o: JourneyOptions | null | undefined) => !!o && [...o.list, o.walk].some((j) => !!j?.viaLeftOut);
// ---------------------------------------------------------------- where a ride stops

/** The platform or stop edge a ride is boarded at, as the engine names it (KanteJourney.at()). */
export interface JourneyEdge {
  /** Its name ("7", "H"); '' when it has none. */
  ref: string;
  /** The floor; null (or 0) at street level, or when it is not known. */
  level: number | null;
  ll: LngLat;
  /** "north side of Bundesgasse", or ''. */
  side: string;
}
/** Where a stop of a ride is (KanteJourney.at()). */
export interface JourneyPlatformAt {
  ll: LngLat;
  /** The engine's boarding point (its quay id). */
  quay?: string;
  /** null: the engine only knows the stop, not the platform or edge. */
  edge: JourneyEdge | null;
  /** The compass direction the vehicle leaves in. */
  travel: number | null;
}
// ---------------------------------------------------------------- KanteJourney (src/engine-journey.ts): journeys

export type { KanteRoutedWalk, KanteStraightWalk, KanteWalkParts } from './engine-walk.ts';

const K = KANTE;

// ---- Settings → routing options (PlanOptions, kante/proto/kante/v1/engine.proto) ----
// The app's transport types (settings.ts) → the engine's modes
const ENGINE_MODES: Record<TransportMode, Mode[]> = { train: [Mode.RAIL, Mode.RACK], tram: [Mode.TRAM, Mode.METRO], bus: [Mode.BUS, Mode.ON_DEMAND, Mode.OTHER],
  ship: [Mode.BOAT], cableway: [Mode.CABLEWAY, Mode.FUNICULAR, Mode.LIFT] };
/** Walking slower than this, or step-free, the engine is asked for CAREFUL_MARGIN_S in hand at every change. */
const NORMAL_KMH = 4.7, CAREFUL_MARGIN_S = 60;
/** The traveller's settings as routing options. */
function options(): RoutingOptions {
  const p = SETTINGS.prefs();
  const o: RoutingOptions = {
    walkSpeed: Math.round((p.walkKmh / 3.6) * 1000) / 1000, // m/s
    stairs: p.stepFree ? Stairs.NEVER : p.fewerStairs ? Stairs.AVOID : Stairs.OK,
    escalators: !p.noEscalators,
    wheelchair: !!p.wheelchair,
    hills: p.avoidHills ? Hills.AVOID : p.ignoreHills ? Hills.IGNORE : Hills.NORMAL,
    flatterChanges: p.flatterChanges,
    // a minute in hand at every change for whom a walk takes longer than planned (slower, step-free: a lift to wait
    // for): without it the engine offers changes that only just fit, "0 s to spare" (known bugs)
    transferMarginS: Math.max(p.extraChangeMin * 60, p.stepFree || p.wheelchair || p.walkKmh < NORMAL_KMH ? CAREFUL_MARGIN_S : 0),
    maxWalkMin: p.maxWalkMin,
  };
  const modes = SETTINGS.transportations();
  if (modes.length) o.modes = modes.flatMap((m) => ENGINE_MODES[m] || []);
  return o;
}

// ---- Lines ----
// The page tells a ride's mode from its category (modeOf) and builds its label from category + number
// (lineLabel). The engine names the mode itself; its line name often repeats the category ("IC61", "S1").
type AppMode = 'train' | 'tram' | 'bus' | 'boat' | 'cable';
const APP_MODE: Partial<Record<Mode, AppMode>> = { [Mode.RAIL]: 'train', [Mode.RACK]: 'train', [Mode.TRAM]: 'tram', [Mode.METRO]: 'tram', [Mode.BOAT]: 'boat',
  [Mode.FUNICULAR]: 'cable', [Mode.CABLEWAY]: 'cable', [Mode.LIFT]: 'cable' };
const PLAIN_CATEGORY = { train: 'R', tram: 'T', bus: 'B', boat: 'BAT', cable: 'FUN' };
export function lineOf(line: Partial<Line> | null | undefined, to: string): ShownLine {
  line = line || {};
  const mode = (line.mode != null && APP_MODE[line.mode]) || 'bus';
  const name = line.name || '';
  let category = (line.category || '').toUpperCase();
  let number = name.toUpperCase().startsWith(category) ? name.slice(category.length).trim() : name;
  // a category the page would take for another mode: a plain one of the right mode, the full name as its number
  if (categoryMode(category) !== mode) { category = PLAIN_CATEGORY[mode]; number = name; }
  return { name: `${category} ${number}`.trim(), category, number, operator: line.operator || '', to };
}

// ---- Rides ----
// A trip's call written into a stop of the ride. At the stop where the trip changes, the stop keeps the arrival of
// the trip before (arr false) or the departure of the next (dep false). The object stays the same one.
const ARR = ['arr', 'aimedArr'] as const, DEP = ['dep', 'aimedDep'] as const;
function writeCall(stop: StopCall, call: StopCall, arr: boolean, dep: boolean) {
  const old: Record<string, unknown> = { ...stop }, s = stop as unknown as Record<string, unknown>;
  for (const k of Object.keys(s)) delete s[k];
  Object.assign(s, call);
  const keep = (keys: readonly string[]) => keys.forEach((k) => { if (old[k] != null) s[k] = old[k]; else delete s[k]; });
  if (!arr) keep(ARR);
  if (!dep) keep(DEP);
}
function rideOf(legs: RideLeg[]): JourneyRide {
  const stops: StopCall[] = [], seqIdx = legs.map(() => new Map<number, number>());
  legs.forEach((leg, n) => {
    const list = callsOf(leg);
    list.forEach((call, k) => {
      if (call.skipped && k > 0 && k < list.length - 1) return; // the vehicle does not stop there today
      if (n > 0 && k === 0) { // the stop where the trip changes: one stop, arriving on one trip, leaving on the next
        const at = stops.length - 1;
        writeCall(stops[at], call, false, true);
        seqIdx[n].set(call.seq, at);
        return;
      }
      seqIdx[n].set(call.seq, stops.length);
      stops.push({ ...call });
    });
  });
  const first = legs[0];
  return { type: 'ride', legs, line: lineOf(first.line, first.headsign), headsign: first.headsign, stops, from: stops[0], to: stops[stops.length - 1],
    seqIdx, live: legs.map(() => ({ at: 0, fails: 0 })) };
}
/** A ride leg's calls, where you board to where you get off. */
const callsOf = (leg: RideLeg): StopCall[] => [leg.from!, ...leg.intermediate, leg.to!];
/** Writes an answer of GetTrip for trip n of the ride (its leg) into the ride's stops. */
function applyTrip(ride: JourneyRide, n: number, trip: Trip) {
  const idx = ride.seqIdx[n], leg = ride.legs[n], last = ride.legs.length - 1;
  if (!idx || !leg) return;
  (trip.calls || []).forEach((c) => {
    const k = idx.get(c.seq);
    if (k == null) return;
    writeCall(ride.stops[k], c, !(n > 0 && c.seq === leg.from!.seq), !(n < last && c.seq === leg.to!.seq));
  });
  keepOrder(ride);
}
// The ride's times one after the other: its trips are asked one by one, so where the vehicle goes on as another trip
// one may have its new answer and the next not (yet). The vehicle leaves no stop before it has got there: a time
// before the one before it is moved up to it (the expected time; the timetable's stays as it is).
function keepOrder(ride: JourneyRide) {
  let prev = -Infinity;
  ride.stops.forEach((s) => {
    (['arr', 'dep'] as const).forEach((t) => {
      const at = s[t];
      if (at == null || s.skipped) return;
      if (at < prev) s[t] = prev;
      else prev = at;
    });
  });
}

// The way the ride's vehicle takes on the rails and roads, as the engine laid each trip onto them, and each stop's
// vertex in it: from the trip's last answer of GetTrip where there is one (a platform changed since the plan moves
// the way onto the new track), else as planned (the legs' `path`). null when a leg has none (an engine without its
// shapes): the line is then drawn through the stops.
/** The way the ride's vehicle takes, from the engine, and each stop's vertex in it; null when not known. */
function ridePath(ride: JourneyRide): { path: LngLat[]; idx: number[] } | null {
  const path: LngLat[] = [], idx: (number | null)[] = ride.stops.map(() => null);
  for (let n = 0; n < ride.legs.length; n++) {
    const leg = ride.legs[n], calls = callsOf(leg), way = legWay(ride, n, calls.length);
    if (!way) return null;
    // a trip the vehicle goes on as starts where the one before ended
    const skip = path.length && same(path[path.length - 1], way.path[0]) ? 1 : 0, base = path.length - skip;
    path.push(...way.path.slice(skip));
    calls.forEach((c, k) => {
      const i = ride.seqIdx[n].get(c.seq);
      if (i != null && idx[i] == null) idx[i] = base + way.at[k];
    });
  }
  return idx.every((i) => i != null) ? { path, idx: idx as number[] } : null;
}
// Leg n's way and each of its calls' vertex: the part of its trip's last answer from its first call to its last, else
// the leg's own
function legWay(ride: JourneyRide, n: number, nCalls: number): { path: LngLat[]; at: number[] } | null {
  const leg = ride.legs[n], trip = ride.live[n] && ride.live[n].trip;
  const tripWay = trip ? lls(trip.path) : [];
  if (trip && tripWay.length > 1 && trip.pathAt.length === trip.calls.length) {
    const ia = trip.calls.findIndex((c) => c.seq === leg.from!.seq), ib = trip.calls.findIndex((c) => c.seq === leg.to!.seq);
    if (ia >= 0 && ib - ia + 1 === nCalls && trip.pathAt[ib] > trip.pathAt[ia]) {
      const base = trip.pathAt[ia];
      return { path: tripWay.slice(base, trip.pathAt[ib] + 1), at: trip.pathAt.slice(ia, ib + 1).map((x) => x - base) };
    }
  }
  const way = lls(leg.path);
  return way.length > 1 && leg.pathAt.length === nCalls ? { path: way, at: leg.pathAt } : null;
}
const same = (a: LngLat, b: LngLat) => a[0] === b[0] && a[1] === b[1];

/** Where stop k of a ride is boarded or left → { ll, edge, travel }: edge is null when the engine only knows the stop,
 *  not the boarding point; travel is the way the vehicle leaves, at the first stop. */
function at(ride: JourneyRide, k: number): JourneyPlatformAt {
  const q = ride.stops[k].quay!;
  const pos = ll(q.pos);
  const exact = q.precision === QuayPrecision.EDGE || (q.precision === QuayPrecision.EDGE_AT_STATION && !!q.label);
  const edge = exact ? { ref: q.label || '', level: q.level == null ? null : q.level, ll: pos, side: q.side ? q.side.text : '' } : null;
  const b = k === 0 ? ride.legs[0].bearing : null;
  return { ll: pos, edge, travel: b == null ? null : b, quay: q.id };
}

// ---- Journeys ----
// A walk shorter than half a minute would round to "0 min" and drop out of the trip; one that has a way
// to go still counts as a walk
/** A walk's time as the trip shows it, seconds: at least half a minute when it has a way to go (10 m or more). */
const shownSecs = (leg: Pick<Walk, 'distanceM' | 'durationS'>) => (leg.distanceM >= 10 ? Math.max(30, leg.durationS) : leg.durationS);
function journeyOf(j: ApiJourney): Journey {
  const groups: (RideLeg[] | JourneyWalk)[] = [];
  let ride: RideLeg[] | null = null;
  j.legs.forEach((l) => {
    const leg = rideLeg(l), walk = walkLeg(l);
    if (leg) {
      if (leg.stayOnBoard && ride) { ride.push(leg); return; }
      ride = [leg];
      groups.push(ride);
      return;
    }
    ride = null;
    if (!walk) return;
    // changing at the very same boarding point in no time: no walk (a lift between two platforms at one point has
    // its time and its directions: kept)
    if (walk.kind === WalkKind.TRANSFER && !(walk.distanceM > 0) && !(walk.durationS > 0) && !(walk.steps && walk.steps.length)) return;
    groups.push({ ...walk, type: 'walk' });
  });
  const parts = groups.map((g): JourneyPart => (Array.isArray(g) ? rideOf(g) : g));
  // the arrival as timetabled (the pill marks a later live arrival): the last ride's, plus the stay at a via walked on
  // from and the seconds of the walks after it, to the nearest minute
  let arrival = j.arr;
  const last = parts.map((p) => p.type === 'ride').lastIndexOf(true);
  if (last >= 0) {
    const end = (parts[last] as JourneyRide).to;
    arrival = end.aimedArr ?? end.arr!;
    let was = end.arr;
    parts.slice(last + 1).forEach((p) => {
      const walk = p as JourneyWalk;
      if (was != null && walk.dep > was) arrival += walk.waitS = walk.dep - was;
      arrival += shownSecs(walk);
      was = walk.arr;
    });
    arrival = Math.round(arrival / 60) * 60;
  }
  return { ...j, parts, t0: j.dep * 1000, t1: arrival * 1000 };
}

// ---- Planning ----
interface Offers { list: ApiJourney[]; walk: ApiJourney | null }
// The engine's journeys worth showing, and walking all the way when the engine offers it (up to about
// 3.5 km and 50 minutes) → { list, walk }. A journey whose change is missed with the current delays is left out
// where another one works. One with a cancelled ride stays, marked as such in the list (the train you meant to take
// is not simply gone from it), but is never the one shown first and never pushes another out (pick(), prune()).
const cancelled = (j: ApiJourney) => j.legs.some((l) => !!rideLeg(l)?.cancelled);
const missed = (j: ApiJourney) => (j.alerts || []).some((a) => a.kind === AlertKind.MISSED_CONNECTION);
function offers(res: PlanResponse, body: PlanBody): Offers {
  const sound = (j: ApiJourney) => !cancelled(j) && !missed(j);
  let list = (res.journeys || []).filter((j) => j.legs && j.legs.length && runsForward(j));
  if (list.some(sound)) list = list.filter((j) => cancelled(j) || !missed(j));
  const only = res.walkOnly && res.walkOnly.legs.length === 1 ? walkLeg(res.walkOnly.legs[0]) : null;
  let walk = only && !body.via?.length ? res.walkOnly! : null; // (walking all the way goes through no via)
  if (walk && only && body.arriveBy && body.time) {
    // the engine starts this walk when its last journey leaves: move it to end at the chosen time
    const dep = body.time - walk.durationS, arr = body.time;
    walk = { ...walk, dep, arr, legs: [{ ...walk.legs[0], kind: { case: 'walk', value: { ...only, dep, arr } } }] };
  }
  return { list, walk };
}
// A journey that goes back in time (a ride reaching a stop before the one before it, a ride or walk starting before
// the ride before it has arrived) is no journey: live data gone wrong (a vehicle logged onto another run). The engine
// leaves such journeys out (keep_forward() in kante/engine/crates/server/src/plan.rs); one from an engine that does
// not is not offered either. A change walk that ends after the next ride has left is no time travel: the engine
// times it so on purpose, with a `missed-connection` alert. (The vehicle's arrival where you board and its departure
// where you get off are not the traveller's; on board, the stop you are at may be the one you get off at.)
function runsForward(j: ApiJourney) {
  let arrived = -Infinity; // when the last ride (or walk to a stop) ended
  return j.dep <= j.arr && j.legs.every((leg) => {
    const l = rideLeg(leg), w = walkLeg(leg);
    if (!l) {
      if (!w) return true;
      if (w.dep < arrived || w.arr < w.dep) return false;
      if (w.kind !== WalkKind.TRANSFER) arrived = Math.max(arrived, w.arr); // a change walk may end after the next ride left (missed)
      return true;
    }
    // (the expected times)
    const times = [l.onboard ? null : l.from?.dep,
      ...l.intermediate.filter((c) => !c.skipped).flatMap((c) => [c.arr, c.dep]),
      l.to?.arr].filter((t): t is number => t != null);
    if (times.some((t, i) => t < (i ? times[i - 1] : arrived))) return false;
    if (times.length) arrived = times[times.length - 1];
    return true;
  });
}
// Which of them to show first. Leaving now or at a set time: the one that gets there first; "arrive by": the
// one that leaves last. One change less is worth three minutes. Walking all the way wins when it is no
// slower and within the maximum walk (or the journey it beats has a walk beyond the maximum itself).
function pick({ list, walk }: Offers, body: PlanBody) {
  const cost = (j: ApiJourney) => (body.arriveBy ? -j.dep : j.arr) + j.transfers * 180;
  // (a cancelled one only when there is nothing else)
  const fine = list.some((j) => !cancelled(j)) ? list.filter((j) => !cancelled(j)) : list;
  const best = fine.reduce<ApiJourney | null>((a, b) => (a && cost(a) <= cost(b) ? a : b), null);
  if (!walk || !best) return best || walk;
  if (cancelled(best)) return walk; // every ride cancelled: walking does run
  const noSlower = body.arriveBy ? walk.dep >= best.dep : walk.arr <= best.arr;
  return noSlower && (walk.durationS <= body.options.maxWalkMin * 60 || longWalks(best).size > 0) ? walk : best;
}
// Journeys that another one beats outright (leaving no earlier, arriving no later, with no more changes) are
// left out: next to its neighbours a page of the engine's answer can hold such leftovers. A journey with a walk
// beyond the maximum walk beats none that keeps to it: it is offered beside them, not in their place. A cancelled one
// neither beats another nor is beaten: it is there to say that it does not run.
// With "Less outside" on, a journey beats another only when it also keeps you outside no longer (outside.ts).
function prune(list: Journey[]) {
  const long = new Map(list.map((j) => [j, longWalks(j).size > 0]));
  const less = SETTINGS.prefs().lessOutside, warmer = (b: Journey, a: Journey) => !less || outside(b).cost <= outside(a).cost + 30;
  return list.filter((a) => cancelled(a) || !list.some((b) => b !== a && !cancelled(b) && !(long.get(b) && !long.get(a)) && b.dep >= a.dep && b.arr <= a.arr && b.transfers <= a.transfers
    && (b.dep > a.dep || b.arr < a.arr || b.transfers < a.transfers) && warmer(b, a)));
}
const byDeparture = (a: Journey, b: Journey) => a.dep - b.dep;
// The rides a journey makes: the same trips on the same service days between the same stops, in order ('' with none)
export const ridesOf = (j: { legs: Leg[] }) => rideLegs(j)
  .map((l) => `${l.tripId}|${l.serviceDate}|${l.from?.seq}|${l.to?.seq}`).join(' ');

// fromLL: [lng, lat]; dest: a search result ({ lngLat, kanteId }); query: the time picker ({ mode: 'dep' | 'arr', date, time }),
// with `at` the moment they were read from (JourneyQuery)
type TimeQuery = KanteTimeQuery & { at?: number };
// A station found by the engine's search goes as its id: the trip then ends at the station, not at a door near its middle.
const placeRef = (p: { lngLat: LngLat; kanteId?: string }): KanteAsk<typeof PlaceRefSchema> =>
  ({ pos: coord(p.lngLat), ...(p.kanteId && p.kanteId.startsWith('st:') ? { id: p.kanteId } : {}) });
// via: a place the journeys go through, and the least stay there (journey.via): any place with the "via_place" feature,
// else a station (an engine without the "via" feature does not know the field, and plans as if it were not there).
type ViaAsk = { lngLat: LngLat; kanteId?: string; stayS: number } | null | undefined;
function request(fromLL: LngLat | null | undefined, dest: { lngLat?: LngLat | null; kanteId?: string } | null | undefined, query?: TimeQuery | null,
  routing?: RoutingOptions, via?: ViaAsk) {
  if (!fromLL || !dest || !dest.lngLat) return null;
  const to = placeRef({ lngLat: dest.lngLat, kanteId: dest.kanteId });
  const body: PlanBody = { start: { case: 'from', value: { pos: coord(fromLL) } }, to, options: routing || options() };
  // (its features not known yet, the meta not answering: as any place, as engines have it now)
  if (via) body.via = [K && (K.has('via_place') || !K.ok()) ? { place: placeRef(via), stayS: via.stayS } : { station: via.kanteId || '', stayS: via.stayS }];
  const { mode, date, time, at } = query || {};
  if (date || time) {
    // the picker's date and time are Swiss, as the timetable is; left out: today, now (by the page's clock)
    const now = swissParts(nowMs());
    const t = fromSwiss(date || now.date, time || now.time, at);
    if (!Number.isFinite(t)) return null;
    body.time = Math.floor(t / 1000);
    if (mode === 'arr') body.arriveBy = true;
  }
  return body;
}
// The engine's answer for a request; null when it found no route (it says no: INVALID_ARGUMENT). Its via taken for an
// end of the journey (the engine is the one judge of that: kante plan.rs) is taken out of `body`, and it is asked
// again without it: `body` has no via afterwards, which its caller says to the rider (pill.ts, tracking.ts
// sayViaLeftOut()); every request goes through here (the plan, its "Less outside" companion, Earlier / Later, from on
// board)
async function ask(body: KanteAsk<typeof PlanRequestSchema>): Promise<PlanResponse | null> {
  if (!K) throw Object.assign(new Error('engine.js not loaded'), { reason: 'off' });
  try {
    return await K.plan(body);
  } catch (e) {
    if (body.via?.length && viaAtEnd(e)) {
      delete body.via;
      const res = await ask(body);
      // (each journey of the answer says so: the one on show, whatever else is on offer)
      for (const j of res ? [...res.journeys, res.walkOnly] : []) if (j) (j as Journey).viaLeftOut = true;
      return res;
    }
    if (K.failure(e) === 'refused' && !noTimetable(e)) return null;
    throw e; // off or down, or a day its timetable does not have: the page says so
  }
}
// The engine refuses a via at an end of the journey (under 10 m of a place, or that very station), in these words
const viaAtEnd = (e: unknown) => /a via station or place is an end of the journey/.test((e as Error | null)?.message || '');
/** The engine has no timetable for the day asked about (OUT_OF_RANGE): its meta's validFrom / validTo say which it has. */
export const noTimetable = (e: unknown) => K.failure(e) === 'refused' && (e as KanteError).code === CODE.OutOfRange;
// Every way to make the trip, for the list to choose from → { list: by departure, walk: walking all the way (or
// null), best: the one to show first, earlier / later: whether more() has any, request: what more() asks with }
/** Every journey the engine offers for the trip, and walking all the way when that is near enough. null: the engine
 *  found none (or the trip has no end yet). Throws a KanteError when the engine is off or cannot be reached.
 *  fromLL: where from; dest: a search result. */
/** A shared connection to look for: its rides (ridesOf(); '' a walk) and their core (coreOf()), when not all of them. */
export interface SharedRides { rides: string; core?: string }
// want: a shared connection to look for (findShared()), with the routing settings to plan with (else the traveller's):
// it is the one shown first when the engine offers it, as `shared`
async function plans(fromLL: LngLat | null | undefined, dest: { lngLat?: LngLat | null; kanteId?: string } | null | undefined, query?: TimeQuery | null,
  want?: SharedRides & { options?: RoutingOptions }, via?: ViaAsk): Promise<JourneyOptions | null> {
  const body = request(fromLL, dest, query, want?.options, via);
  if (!body) return null;
  // "Less outside": the journeys that walk less to and from the stops and leave more time at changes are asked for too
  // (the engine's answer has the quickest ones), and what is over each stop is loaded (outside.ts). A shared journey
  // (a link, a reload, a saved one) is looked for as it was planned: at the sender's pace without the second request,
  // with your settings with it (it may be one of its answers); the journey shown first is that one, and its minutes
  // outside are counted, so the shelter data is loaded for it too.
  const lessOn = !!SETTINGS.prefs().lessOutside, less = !want && lessOn;
  const closer: PlanBody | null = lessOn && !want?.options ? { ...body, options: { ...body.options, maxWalkMin: Math.min(body.options.maxWalkMin, 8),
    transferMarginS: body.options.transferMarginS + 120 } } : null;
  const via0 = body.via;
  const [answer, extra] = await Promise.all([ask(body), closer ? ask(closer).catch(() => null) : null,
    lessOn ? Promise.race([loadShelter(), new Promise((r) => setTimeout(r, 4000))]) : null]);
  if (!answer) return null;
  let res = answer;
  if (extra && extra.journeys.length) {
    const seen = new Set(res.journeys.map(ridesOf));
    res = { ...res, journeys: [...res.journeys, ...extra.journeys.filter((j) => !seen.has(ridesOf(j)))] };
  }
  const o = offers(res, body);
  const first = pick(o, body);
  if (!first) return null;
  const made = new Map<ApiJourney, Journey>(o.list.map((j) => [j, journeyOf(j)]));
  const walk = o.walk ? journeyOf(o.walk) : null;
  const shared = !want ? undefined : want.rides ? findShared([...made.values()], want, body) : walk;
  let best = shared || (first === o.walk ? walk! : made.get(first)!);
  if (less && best !== walk) best = pickLessOutside([...made.values()].filter((j) => !cancelled(j) && !missed(j)), best, !!body.arriveBy);
  const list = prune([...made.values()]);
  if (best !== walk && !list.includes(best)) list.push(best); // the one shown first stays, whatever else there is
  list.sort(byDeparture);
  return { list, walk, best, shared, earlier: !!res.earlier, later: !!res.later,
    // (the via asked for again by every page, each left out on its own: more())
    request: { body: via0 ? { ...body, via: via0 } : body, earlier: res.earlier, later: res.later, want: want && { rides: want.rides, core: want.core } } };
}
// The shared connection among journeys: looked for among all the engine offers (the one another beats, prune(), is
// still the one shared); the same rides first, else the best (as pick() weighs them) that makes them all
// (makesRides()), else the best that makes their core (another bus to the first train)
function findShared(all: Journey[], want: SharedRides, body: PlanBody) {
  const cost = (j: Journey) => (body.arriveBy ? -j.dep : j.arr) + j.transfers * 180;
  const best = (js: Journey[]) => js.reduce<Journey | null>((a, b) => (a && cost(a) <= cost(b) ? a : b), null);
  return best(all.filter((j) => sameRides(ridesOf(j), want.rides))) || best(all.filter((j) => makesRides(ridesOf(j), want.rides)))
    || (want.core ? best(all.filter((j) => makesRides(ridesOf(j), want.core!))) : null);
}
// The rides that make a journey what it is: a bus, tram or metro (or a call bus) to the first of the others or from the
// last is only the way to it, and left out ('' when that leaves out nothing; all of them when all are such rides)
const LOCAL = new Set<Mode>([Mode.BUS, Mode.TRAM, Mode.METRO, Mode.ON_DEMAND]);
function coreOf(j: { legs: Leg[] }) {
  const legs = j.legs.filter((l) => !!rideLeg(l)), mode = (l: Leg) => rideLeg(l)?.line?.mode ?? Mode.UNSPECIFIED;
  let a = 0, b = legs.length;
  while (a < b && LOCAL.has(mode(legs[a]))) a++;
  while (b > a && LOCAL.has(mode(legs[b - 1]))) b--;
  if (a >= b || (a === 0 && b === legs.length)) return '';
  return ridesOf({ legs: legs.slice(a, b) });
}
/** Adds the earlier or later journeys for the same trip to plans()'s answer (`list`, `earlier`, `later`).
 *  → false when there was no page to ask for. Throws when the engine cannot be reached. */
async function more(o: JourneyOptions | null | undefined, dir: 'earlier' | 'later') {
  const r = o && o.request, cursor = r && r[dir];
  if (!cursor) return false;
  // (each page asks for the via, and is asked again without it on its own: ask())
  const page = { ...r.body, page: cursor };
  const res = await ask(page);
  const seen = new Set(o.list.map((c) => c.id));
  const fresh = res ? offers(res, page).list.filter((j) => !seen.has(j.id)).map(journeyOf) : [];
  // a journey that makes the same rides as one in the list (its times moved by a live update since: another id)
  // replaces it, rather than being shown beside it
  const again = new Map(fresh.map((j) => [ridesOf(j), j] as const).filter(([k]) => k));
  const kept = o.list.filter((c) => !again.has(ridesOf(c)));
  if (o.best && again.has(ridesOf(o.best))) o.best = again.get(ridesOf(o.best))!;
  if (o.shared && again.has(ridesOf(o.shared))) o.shared = again.get(ridesOf(o.shared))!;
  // a shared connection not found yet may be on this page
  if (o.shared === null && r.want) {
    const found = findShared(fresh, r.want, r.body);
    if (found) o.shared = o.best = found;
  }
  o.list = prune([...kept, ...fresh]);
  // the one shown first, and a shared one, stay (as in plans()), whatever the new page beats
  for (const keep of [o.best, o.shared]) if (keep && keep !== o.walk && !o.list.includes(keep)) o.list.push(keep);
  o.list.sort(byDeparture);
  r[dir] = (res && res[dir]) || null;
  o[dir] = !!r[dir];
  return true;
}

// ---- On board ----
// The journeys from inside a vehicle (pill.ts checkRide(): you are on another one than planned). The engine plans from the
// trip's next stop: `nextSeq`, the stop ahead of where GPS puts you, while the vehicle's live arrival there is still to
// come (else left out, and the engine takes the first stop whose live arrival is: a stop given that the vehicle has
// passed by its times would start the search back then, onto connections that have left since). A journey that would
// get you off where you have already been, or still go wrong (a cancelled ride, a missed change), is not offered. Its
// first ride is then the trip's own calls and way from `fromSeq` (the stop you passed last) on, so the ride covers
// where you are now and following it by GPS goes on at once; the trip's answer is its first live data.
/** The journey to show from on board `trip` (an answer of GetTrip, taken at `tripAt`, ms) to `dest` (a search
 *  result), as plans() answers (that journey alone, no earlier or later ones); null when the engine finds none worth
 *  taking. fromSeq: the stop you passed last; nextSeq: the one ahead; nowS: now by the engine's clock (unix s); via: the
 *  via, all of its stay (pill.ts: none once you have said you have been there). Throws a KanteError when the engine is off or down. */
async function onboard(trip: Trip, tripAt: number, fromSeq: number, nextSeq: number | null,
  dest: { lngLat?: LngLat | null; kanteId?: string }, nowS = nowMs() / 1000, via?: ViaAsk): Promise<JourneyOptions | null> {
  const base = request(dest.lngLat, dest, null, undefined, via);
  if (!base) return null;
  const calls = trip.calls || [], next = nextSeq == null ? null : calls.find((c) => c.seq === nextSeq);
  const nextArr = next ? next.arr ?? next.dep ?? null : null;
  const ahead = nextArr != null && nextArr >= nowS - 60;
  const body: PlanBody = { to: base.to, options: base.options, ...(base.via ? { via: base.via } : {}),
    start: { case: 'onboard', value: { tripId: trip.tripId, serviceDate: trip.serviceDate, ...(ahead ? { nextSeq: nextSeq! } : {}) } } };
  const res = await ask(body);
  if (!res) return null;
  const sound = (j: ApiJourney) => {
    const first = rideLeg(j.legs[0]);
    return !!first && first.tripId === trip.tripId && first.serviceDate === trip.serviceDate && (first.to?.seq ?? -1) > fromSeq
      && !cancelled(j) && !(j.alerts || []).some((a) => a.kind === AlertKind.MISSED_CONNECTION || a.kind === AlertKind.CANCELLED);
  };
  const first = pick({ list: offers(res, body).list.filter(sound), walk: null }, body);
  if (!first) return null;
  const best = journeyOf(fromStop(first, trip, fromSeq));
  const ride = best.parts[0];
  if (ride && ride.type === 'ride') {
    ride.live[0] = { trip, at: toNow(tripAt), fails: 0 }; // (tripAt: on the phone's clock)
    applyTrip(ride, 0, trip);
  }
  return { list: [best], walk: null, best, earlier: false, later: false, request: { body } };
}
// The journey with its first ride from the trip's stop `fromSeq` on (when that comes before where the engine starts
// it): the trip's calls from there to where you get off (the stops it skips today too, as the engine's legs have them),
// and its way, where the trip has one (else the ride is drawn through its stops and routed as any other: routing.ts)
function fromStop(j: ApiJourney, trip: Trip, fromSeq: number): ApiJourney {
  const leg = rideLeg(j.legs[0]);
  if (!leg || !leg.from || !leg.to || fromSeq >= leg.from.seq) return j;
  const calls = trip.calls || [], ia = calls.findIndex((c) => c.seq === fromSeq), iz = calls.findIndex((c) => c.seq === leg.to!.seq);
  if (ia < 0 || iz <= ia) return j;
  const own = calls.slice(ia, iz + 1);
  const ride: RideLeg = { ...leg, from: own[0], intermediate: own.slice(1, -1), to: own[own.length - 1],
    geometry: '', path: '', pathAt: [], straightHops: [] };
  const line = own.filter((c) => c.quay?.pos).map((c) => ll(c.quay!.pos));
  ride.geometry = pathOf(line);
  // the way it leaves where the ride now starts
  const [a, b] = line;
  if (a && b) ride.bearing = Math.round(bearingDeg(a, b));
  const at = trip.pathAt, way = lls(trip.path);
  if (way.length && at.length === calls.length && at[iz] > at[ia]) {
    ride.path = pathOf(way.slice(at[ia], at[iz] + 1));
    ride.pathAt = at.slice(ia, iz + 1).map((x) => x - at[ia]);
    ride.straightHops = trip.straightHops.filter((h) => h >= ia && h < iz).map((h) => h - ia);
  }
  const f = ride.from!, dep = f.dep ?? f.arr ?? j.dep;
  return { ...j, dep: Math.min(dep, j.dep), durationS: j.arr - Math.min(dep, j.dep), legs: [{ ...j.legs[0], kind: { case: 'ride', value: ride } }, ...j.legs.slice(1)] };
}

// ---- Walks ----
// A walk or change step gets the engine's walk: its time, and its path, directions and floor changes when the
// engine has routed it (its ends perhaps only guessed); an approximate one stays a dashed straight line, with the
// engine's metres and direction
/** Gives a walk or change step the engine's walk: its time, and its path, directions and floor changes when it has one. */
function setWalk(st: JourneyWalkStep | JourneyChangeStep, leg: Walk) {
  st.walkS = leg.durationS; // to the second, for the time to spare at a change
  st.kanteWalk = !leg.approximate && lls(leg.geometry).length > 1;
  if (st.kanteWalk) Object.assign(st, walkParts(leg));
  else if (leg.approximate && st.lines.length === 1) {
    const r = routed(leg);
    if (r) st.walks = [{ ...r, coords: st.lines[0] }]; // (drawn between the platform and the place, as before)
  }
}

// ---- Live ----
/** After live data: moves the rides' ends, and the walks to and from them, to the boarding points now in use.
 *  changed() is called whenever a line on the map has moved; refineWalks() then asks the engine for the moved walks. */
function requay(steps: JourneyStep[], changed: () => void) {
  const same = (a: LngLat | null | undefined, b: LngLat | null | undefined) => !!a && !!b && a[0] === b[0] && a[1] === b[1];
  const lastOf = (st: JourneyStep) => { const l = st.lines && st.lines[st.lines.length - 1]; return l && l[l.length - 1]; };
  const sameEdge = (x: JourneyPlatformAt, y: JourneyPlatformAt | null | undefined) => {
    const e = x.edge, f = y && y.edge;
    return (e ? e.ref : null) === (f ? f.ref : null) && (e ? e.level : null) === (f ? f.level : null) && x.quay === (y && y.quay);
  };
  const rewalk = new Map<JourneyWalkStep | JourneyChangeStep, [LngLat, LngLat]>(); // step → [from, to]
  // the floors a walk's two ends are on: the platforms of the rides before and after it (street level without one)
  const level = (x: JourneyPlatformAt | null | undefined) => (x && x.edge && x.edge.level) || 0;
  const floorsOf = (st: JourneyStep) => {
    const i = steps.indexOf(st), before = steps[i - 1], after = steps[i + 1];
    return [level(before && before.type === 'ride' ? before.arrAt : null), level(after && after.type === 'ride' ? after.depAt : null)];
  };
  let moved = false;
  steps.forEach((st, i) => {
    if (st.type !== 'ride') return;
    // the engine's way as its trip's last answer has it: onto the new track where a platform changed, at the ends or
    // on the way (the ends of the line, at the boarding points, are moved below)
    const way = st.pathIdx ? ridePath(st.s) : null;
    if (way && (way.path.length !== st.path.length - 2 || way.path.some((p, k) => !same(p, st.path[k + 1])))) {
      st.path = [st.path[0], ...way.path, st.path[st.path.length - 1]];
      st.pathIdx = way.idx.map((k) => k + 1);
      moved = true;
    }
    const d = at(st.s, 0), a = at(st.s, st.s.stops.length - 1);
    if (same(d.ll, st.depLL) && same(a.ll, st.arrLL) && sameEdge(d, st.depAt) && sameEdge(a, st.arrAt)) return;
    const prev = steps[i - 1], next = steps[i + 1], final = steps[steps.length - 1];
    moved = true;
    // an end at the same point, another platform (its name or floor): the walks stay, and are routed again to it
    // (refineWalks()); a change without a walk there (one platform beside the other) gets one if the platform is now
    // on another floor, whether or not the ride's other end moves too
    const floorOnly = (w: JourneyStep | undefined) => {
      if (w && w.type === 'change' && !w.lines.length && w.points[0] && w.points[1] && !rewalk.has(w)) rewalk.set(w, [w.points[0], w.points[1]]);
    };
    if (same(d.ll, st.depLL) && !sameEdge(d, st.depAt)) floorOnly(prev);
    if (same(a.ll, st.arrLL) && !sameEdge(a, st.arrAt)) floorOnly(next);
    if (same(d.ll, st.depLL) && same(a.ll, st.arrLL)) {
      Object.assign(st, { depAt: d, arrAt: a });
      return;
    }
    if (!same(d.ll, st.depLL) && prev && (prev.type === 'walk' || prev.type === 'change')) {
      // (a walk rerouted from where you were: from where its way now begins)
      const from = prev.walked ? prev.lines[0] && prev.lines[0][0] : prev.type === 'change' ? prev.points[0] : prev.lines[0] && prev.lines[0][0];
      if (prev.type === 'change') prev.points[1] = d.ll; else prev.board = d.ll;
      if (from) rewalk.set(prev, [(rewalk.get(prev) || [from])[0], d.ll]);
    }
    if (!same(a.ll, st.arrLL)) {
      // the arrival step ends where the last ride now ends, whether a walk follows it or not
      if (final.type === 'arrive' && final.from === st.s) final.end = a.ll;
      if (next && (next.type === 'walk' || next.type === 'change')) {
        const to = next.type === 'change' ? next.points[1] : next.toLL || lastOf(next); // the place, not the door last found
        if (next.type === 'change') next.points[0] = a.ll;
        else next.alight = a.ll;
        // (rerouted from where you were, it starts there still: you have left the platform; nothing to route again)
        if (to && !next.walked) rewalk.set(next, [a.ll, (rewalk.get(next) || [null, to] as [null, LngLat])[1]]);
      }
    }
    const routed = st.path !== st.stops; // the track or road between the stops has been drawn in
    st.stops[0] = d.ll;
    st.stops[st.stops.length - 1] = a.ll;
    st.path = routed ? [d.ll, ...st.path.slice(1, -1), a.ll] : st.stops;
    Object.assign(st, { depAt: d, depLL: d.ll, arrAt: a, arrLL: a.ll });
  });
  rewalk.forEach(([a, b], st) => {
    // straight to the new point at once; refineWalks() then asks the engine for the way there and its time (no walk
    // only when both ends are one point on one floor)
    const [fa, fb] = floorsOf(st);
    const lines = same(a, b) && fa === fb ? [] : [[a, b]];
    Object.assign(st, { lines, walks: undefined, floors: undefined, kanteWalk: false });
    if (!lines.length) { // no walk left: both rides at one point (nothing to estimate)
      st.walkS = 0;
      st.walkEst = false;
      if (st.type === 'change') st.walkMin = 0; else st.min = 0;
    }
  });
  if (moved) changed();
}

// The walks of a journey that are longer than the maximum walk of Settings (to the first stop: 'access', from the
// last: 'egress'). The engine offers such a journey beside those that keep to the maximum where it has half an hour
// on them (arriving sooner, leaving later), or where there is none, and says so (its `long-walk` alerts).
function longWalks(j: ApiJourney): Set<WalkKind> {
  return new Set((j.alerts || []).filter((a) => a.kind === AlertKind.LONG_WALK && a.leg != null).map((a) => walkLeg(j.legs[a.leg!])?.kind)
    .filter((k): k is WalkKind => k != null));
}
export const KanteJourney = { line: lineOf, plans, coreOf, more, onboard, at, ridePath, walkSecs: shownSecs, setWalk, routed, applyTrip, requay, options, longWalks };
