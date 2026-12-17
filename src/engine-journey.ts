// Kante engine journey planning, pagination, onboard replanning, and live trip/quay updates.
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

export type { KanteRoutedWalk, KanteStraightWalk, KanteWalkParts } from './engine-walk.ts';

export interface Journey extends ApiJourney { parts: JourneyPart[]; t0: number; t1: number }
export type JourneyPart = JourneyRide | JourneyWalk;
export type JourneyWalk = Walk & { type: 'walk' };
export interface RoutingOptions {
  walkSpeed: number;
  stairs: Stairs;
  escalators: boolean;
  wheelchair: boolean;
  hills: Hills;
  flatterChanges: boolean;
  transferMarginS: number;
  maxWalkMin: number;
  modes?: Mode[];
  maxTransfers?: number;
}
export type PlanBody = KanteAsk<typeof PlanRequestSchema> & { options: RoutingOptions };
export interface ShownLine { name: string; category: string; number: string; operator: string; to?: string }
export interface RideTripLive { trip?: Trip; at: number; fails: number; busy?: boolean }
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
export interface SharedRides { rides: string; core?: string }
export interface JourneyOptions {
  list: Journey[];
  walk: Journey | null;
  best: Journey;
  shared?: Journey | null;
  earlier: boolean;
  later: boolean;
  request: { body: PlanBody; earlier?: string | null; later?: string | null; want?: SharedRides };
}
export interface JourneyEdge { ref: string; level: number | null; ll: LngLat; side: string }
export interface JourneyPlatformAt { ll: LngLat; quay?: string; edge: JourneyEdge | null; travel: number | null }

export const rideLeg = (l: Leg | null | undefined): RideLeg | null => (l?.kind.case === 'ride' ? l.kind.value : null);
export const walkLeg = (l: Leg | null | undefined): Walk | null => (l?.kind.case === 'walk' ? l.kind.value : null);
export const rideLegs = (j: { legs: Leg[] }): RideLeg[] => j.legs.map(rideLeg).filter((l): l is RideLeg => !!l);
export const ridesOf = (j: { legs: Leg[] }) => rideLegs(j).map((l) => `${l.tripId}|${l.serviceDate}|${l.from?.seq}|${l.to?.seq}`).join(' ');
export const noTimetable = (e: unknown) => KANTE.failure(e) === 'refused' && (e as KanteError).code === CODE.OutOfRange;

const ENGINE_MODES: Record<TransportMode, Mode[]> = {
  train: [Mode.RAIL, Mode.RACK], tram: [Mode.TRAM, Mode.METRO],
  bus: [Mode.BUS, Mode.ON_DEMAND, Mode.OTHER], ship: [Mode.BOAT],
  cableway: [Mode.CABLEWAY, Mode.FUNICULAR, Mode.LIFT],
};
const NORMAL_KMH = 4.7;
const CAREFUL_MARGIN_S = 60;

function options(): RoutingOptions {
  const p = SETTINGS.prefs();
  const o: RoutingOptions = {
    walkSpeed: Math.round((p.walkKmh / 3.6) * 1000) / 1000,
    stairs: p.stepFree ? Stairs.NEVER : p.fewerStairs ? Stairs.AVOID : Stairs.OK,
    escalators: !p.noEscalators,
    wheelchair: !!p.wheelchair,
    hills: p.avoidHills ? Hills.AVOID : p.ignoreHills ? Hills.IGNORE : Hills.NORMAL,
    flatterChanges: p.flatterChanges,
    transferMarginS: Math.max(p.extraChangeMin * 60, p.stepFree || p.wheelchair || p.walkKmh < NORMAL_KMH ? CAREFUL_MARGIN_S : 0),
    maxWalkMin: p.maxWalkMin,
  };
  const modes = SETTINGS.transportations();
  if (modes.length) o.modes = modes.flatMap((m) => ENGINE_MODES[m] || []);
  return o;
}

type AppMode = 'train' | 'tram' | 'bus' | 'boat' | 'cable';
const APP_MODE: Partial<Record<Mode, AppMode>> = {
  [Mode.RAIL]: 'train', [Mode.RACK]: 'train', [Mode.TRAM]: 'tram', [Mode.METRO]: 'tram',
  [Mode.BOAT]: 'boat', [Mode.FUNICULAR]: 'cable', [Mode.CABLEWAY]: 'cable', [Mode.LIFT]: 'cable',
};
const PLAIN_CATEGORY = { train: 'R', tram: 'T', bus: 'B', boat: 'BAT', cable: 'FUN' };

export function lineOf(line: Partial<Line> | null | undefined, to: string): ShownLine {
  line ||= {};
  const mode = (line.mode != null && APP_MODE[line.mode]) || 'bus';
  const name = line.name || '';
  let category = (line.category || '').toUpperCase();
  let number = name.toUpperCase().startsWith(category) ? name.slice(category.length).trim() : name;
  if (categoryMode(category) !== mode) { category = PLAIN_CATEGORY[mode]; number = name; }
  return { name: `${category} ${number}`.trim(), category, number, operator: line.operator || '', to };
}

const ARR = ['arr', 'aimedArr'] as const;
const DEP = ['dep', 'aimedDep'] as const;
const callsOf = (leg: RideLeg): StopCall[] => [leg.from!, ...leg.intermediate, leg.to!];
const sameLL = (a: LngLat | null | undefined, b: LngLat | null | undefined) => !!a && !!b && a[0] === b[0] && a[1] === b[1];

function writeCall(stop: StopCall, call: StopCall, arr: boolean, dep: boolean) {
  const old: Record<string, unknown> = { ...stop };
  const s = stop as unknown as Record<string, unknown>;
  for (const k of Object.keys(s)) delete s[k];
  Object.assign(s, call);
  const keep = (keys: readonly string[]) => {
    for (const k of keys) {
      if (old[k] != null) s[k] = old[k];
      else delete s[k];
    }
  };
  if (!arr) keep(ARR);
  if (!dep) keep(DEP);
}

function rideOf(legs: RideLeg[]): JourneyRide {
  const stops: StopCall[] = [];
  const seqIdx = legs.map(() => new Map<number, number>());
  legs.forEach((leg, n) => {
    const list = callsOf(leg);
    list.forEach((call, k) => {
      if (call.skipped && k > 0 && k < list.length - 1) return;
      if (n > 0 && k === 0) {
        const idx = stops.length - 1;
        writeCall(stops[idx], call, false, true);
        seqIdx[n].set(call.seq, idx);
        return;
      }
      seqIdx[n].set(call.seq, stops.length);
      stops.push({ ...call });
    });
  });
  const first = legs[0];
  return {
    type: 'ride', legs, line: lineOf(first.line, first.headsign), headsign: first.headsign,
    stops, from: stops[0], to: stops[stops.length - 1], seqIdx, live: legs.map(() => ({ at: 0, fails: 0 })),
  };
}

function keepOrder(ride: JourneyRide) {
  let prev = -Infinity;
  for (const s of ride.stops) {
    for (const t of ['arr', 'dep'] as const) {
      const val = s[t];
      if (val == null || s.skipped) continue;
      if (val < prev) s[t] = prev;
      else prev = val;
    }
  }
}

function applyTrip(ride: JourneyRide, n: number, trip: Trip) {
  const idx = ride.seqIdx[n];
  const leg = ride.legs[n];
  const last = ride.legs.length - 1;
  if (!idx || !leg) return;
  for (const c of trip.calls || []) {
    const k = idx.get(c.seq);
    if (k == null) continue;
    writeCall(ride.stops[k], c, !(n > 0 && c.seq === leg.from!.seq), !(n < last && c.seq === leg.to!.seq));
  }
  keepOrder(ride);
}

function legWay(ride: JourneyRide, n: number, nCalls: number): { path: LngLat[]; at: number[] } | null {
  const leg = ride.legs[n];
  const trip = ride.live[n]?.trip;
  const tripWay = trip ? lls(trip.path) : [];
  if (trip && tripWay.length > 1 && trip.pathAt.length === trip.calls.length) {
    const ia = trip.calls.findIndex((c) => c.seq === leg.from!.seq);
    const ib = trip.calls.findIndex((c) => c.seq === leg.to!.seq);
    if (ia >= 0 && ib - ia + 1 === nCalls && trip.pathAt[ib] > trip.pathAt[ia]) {
      const base = trip.pathAt[ia];
      return { path: tripWay.slice(base, trip.pathAt[ib] + 1), at: trip.pathAt.slice(ia, ib + 1).map((x) => x - base) };
    }
  }
  const way = lls(leg.path);
  return way.length > 1 && leg.pathAt.length === nCalls ? { path: way, at: leg.pathAt } : null;
}

function ridePath(ride: JourneyRide): { path: LngLat[]; idx: number[] } | null {
  const path: LngLat[] = [];
  const idx: (number | null)[] = ride.stops.map(() => null);
  for (let n = 0; n < ride.legs.length; n++) {
    const leg = ride.legs[n];
    const calls = callsOf(leg);
    const way = legWay(ride, n, calls.length);
    if (!way) return null;
    const skip = path.length && sameLL(path.at(-1), way.path[0]) ? 1 : 0;
    const base = path.length - skip;
    path.push(...way.path.slice(skip));
    calls.forEach((c, k) => {
      const i = ride.seqIdx[n].get(c.seq);
      if (i != null && idx[i] == null) idx[i] = base + way.at[k];
    });
  }
  return idx.every((i) => i != null) ? { path, idx: idx as number[] } : null;
}

function at(ride: JourneyRide, k: number): JourneyPlatformAt {
  const q = ride.stops[k].quay!;
  const pos = ll(q.pos);
  const exact = q.precision === QuayPrecision.EDGE || (q.precision === QuayPrecision.EDGE_AT_STATION && !!q.label);
  const edge = exact ? { ref: q.label || '', level: q.level ?? null, ll: pos, side: q.side ? q.side.text : '' } : null;
  const b = k === 0 ? ride.legs[0].bearing : null;
  return { ll: pos, edge, travel: b ?? null, quay: q.id };
}

const shownSecs = (leg: Pick<Walk, 'distanceM' | 'durationS'>) => (leg.distanceM >= 10 ? Math.max(30, leg.durationS) : leg.durationS);

function journeyOf(j: ApiJourney): Journey {
  const groups: (RideLeg[] | JourneyWalk)[] = [];
  let ride: RideLeg[] | null = null;
  for (const l of j.legs) {
    const leg = rideLeg(l);
    const walk = walkLeg(l);
    if (leg) {
      if (leg.stayOnBoard && ride) ride.push(leg);
      else groups.push((ride = [leg]));
      continue;
    }
    ride = null;
    if (!walk) continue;
    if (walk.kind === WalkKind.TRANSFER && !(walk.distanceM > 0) && !(walk.durationS > 0) && !walk.steps?.length) continue;
    groups.push({ ...walk, type: 'walk' });
  }
  const parts = groups.map((g): JourneyPart => (Array.isArray(g) ? rideOf(g) : g));
  let arrival = j.arr;
  const last = parts.map((p) => p.type === 'ride').lastIndexOf(true);
  if (last >= 0) {
    const end = (parts[last] as JourneyRide).to;
    arrival = end.aimedArr ?? end.arr!;
    for (const p of parts.slice(last + 1)) arrival += shownSecs(p as JourneyWalk);
    arrival = Math.round(arrival / 60) * 60;
  }
  return { ...j, parts, t0: j.dep * 1000, t1: arrival * 1000 };
}

interface Offers { list: ApiJourney[]; walk: ApiJourney | null }
const cancelled = (j: ApiJourney) => j.legs.some((l) => !!rideLeg(l)?.cancelled);
const missed = (j: ApiJourney) => (j.alerts || []).some((a) => a.kind === AlertKind.MISSED_CONNECTION);
const byDeparture = (a: Journey, b: Journey) => a.dep - b.dep;
const planCost = (j: ApiJourney, arriveBy?: boolean) => (arriveBy ? -j.dep : j.arr) + j.transfers * 180;

function runsForward(j: ApiJourney) {
  let arrived = -Infinity;
  return j.dep <= j.arr && j.legs.every((leg) => {
    const l = rideLeg(leg);
    const w = walkLeg(leg);
    if (!l) {
      if (!w) return true;
      if (w.dep < arrived || w.arr < w.dep) return false;
      if (w.kind !== WalkKind.TRANSFER) arrived = Math.max(arrived, w.arr);
      return true;
    }
    const times = [
      l.onboard ? null : l.from?.dep,
      ...l.intermediate.filter((c) => !c.skipped).flatMap((c) => [c.arr, c.dep]),
      l.to?.arr,
    ].filter((t): t is number => t != null);
    if (times.some((t, i) => t < (i ? times[i - 1] : arrived))) return false;
    if (times.length) arrived = times[times.length - 1];
    return true;
  });
}

function offers(res: PlanResponse, body: PlanBody): Offers {
  const sound = (j: ApiJourney) => !cancelled(j) && !missed(j);
  let list = (res.journeys || []).filter((j) => j.legs?.length && runsForward(j));
  if (list.some(sound)) list = list.filter((j) => cancelled(j) || !missed(j));
  const only = res.walkOnly?.legs.length === 1 ? walkLeg(res.walkOnly.legs[0]) : null;
  let walk = only ? res.walkOnly! : null;
  if (walk && only && body.arriveBy && body.time) {
    const dep = body.time - walk.durationS;
    const arr = body.time;
    walk = { ...walk, dep, arr, legs: [{ ...walk.legs[0], kind: { case: 'walk', value: { ...only, dep, arr } } }] };
  }
  return { list, walk };
}

function pick({ list, walk }: Offers, body: PlanBody) {
  const fine = list.some((j) => !cancelled(j)) ? list.filter((j) => !cancelled(j)) : list;
  const best = fine.reduce<ApiJourney | null>((a, b) => (a && planCost(a, body.arriveBy) <= planCost(b, body.arriveBy) ? a : b), null);
  if (!walk || !best) return best || walk;
  if (cancelled(best)) return walk;
  const noSlower = body.arriveBy ? walk.dep >= best.dep : walk.arr <= best.arr;
  return noSlower && (walk.durationS <= body.options.maxWalkMin * 60 || longWalks(best).size > 0) ? walk : best;
}

function prune(list: Journey[]) {
  const long = new Map(list.map((j) => [j, longWalks(j).size > 0]));
  const less = SETTINGS.prefs().lessOutside;
  const warmer = (b: Journey, a: Journey) => !less || outside(b).cost <= outside(a).cost + 30;
  return list.filter((a) => cancelled(a) || !list.some((b) =>
    b !== a && !cancelled(b) && !(long.get(b) && !long.get(a))
    && b.dep >= a.dep && b.arr <= a.arr && b.transfers <= a.transfers
    && (b.dep > a.dep || b.arr < a.arr || b.transfers < a.transfers) && warmer(b, a)));
}

type TimeQuery = KanteTimeQuery & { at?: number };

function request(fromLL: LngLat | null | undefined, dest: { lngLat?: LngLat | null; kanteId?: string } | null | undefined, query?: TimeQuery | null, routing?: RoutingOptions) {
  if (!fromLL || !dest?.lngLat) return null;
  const to: KanteAsk<typeof PlaceRefSchema> = { pos: coord(dest.lngLat), ...(dest.kanteId?.startsWith('st:') ? { id: dest.kanteId } : {}) };
  const body: PlanBody = { start: { case: 'from', value: { pos: coord(fromLL) } }, to, options: routing || options() };
  const { mode, date, time, at: atMs } = query || {};
  if (date || time) {
    const now = swissParts(nowMs());
    const t = fromSwiss(date || now.date, time || now.time, atMs);
    if (!Number.isFinite(t)) return null;
    body.time = Math.floor(t / 1000);
    if (mode === 'arr') body.arriveBy = true;
  }
  return body;
}

async function ask(body: KanteAsk<typeof PlanRequestSchema>) {
  if (!KANTE) throw Object.assign(new Error('engine.js not loaded'), { reason: 'off' });
  try {
    return await KANTE.plan(body);
  } catch (e) {
    if (KANTE.failure(e) === 'refused' && !noTimetable(e)) return null;
    throw e;
  }
}

function findShared(all: Journey[], want: SharedRides, body: PlanBody) {
  const best = (js: Journey[]) => js.reduce<Journey | null>((a, b) => (a && planCost(a, body.arriveBy) <= planCost(b, body.arriveBy) ? a : b), null);
  return best(all.filter((j) => sameRides(ridesOf(j), want.rides)))
    || best(all.filter((j) => makesRides(ridesOf(j), want.rides)))
    || (want.core ? best(all.filter((j) => makesRides(ridesOf(j), want.core!))) : null);
}

const LOCAL = new Set<Mode>([Mode.BUS, Mode.TRAM, Mode.METRO, Mode.ON_DEMAND]);
function coreOf(j: { legs: Leg[] }) {
  const legs = j.legs.filter((l) => !!rideLeg(l));
  const mode = (l: Leg) => rideLeg(l)?.line?.mode ?? Mode.UNSPECIFIED;
  let a = 0;
  let b = legs.length;
  while (a < b && LOCAL.has(mode(legs[a]))) a++;
  while (b > a && LOCAL.has(mode(legs[b - 1]))) b--;
  return a >= b || (a === 0 && b === legs.length) ? '' : ridesOf({ legs: legs.slice(a, b) });
}

async function plans(
  fromLL: LngLat | null | undefined,
  dest: { lngLat?: LngLat | null; kanteId?: string } | null | undefined,
  query?: TimeQuery | null,
  want?: SharedRides & { options?: RoutingOptions },
): Promise<JourneyOptions | null> {
  const body = request(fromLL, dest, query, want?.options);
  if (!body) return null;
  const lessOn = !!SETTINGS.prefs().lessOutside;
  const closer: PlanBody | null = lessOn && !want?.options
    ? { ...body, options: { ...body.options, maxWalkMin: Math.min(body.options.maxWalkMin, 8), transferMarginS: body.options.transferMarginS + 120 } }
    : null;
  const [answer, extra] = await Promise.all([
    ask(body),
    closer ? ask(closer).catch(() => null) : null,
    lessOn ? Promise.race([loadShelter(), new Promise((r) => setTimeout(r, 4000))]) : null,
  ]);
  if (!answer) return null;
  let res = answer;
  if (extra?.journeys.length) {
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
  if (!want && lessOn && best !== walk) best = pickLessOutside([...made.values()].filter((j) => !cancelled(j) && !missed(j)), best, !!body.arriveBy);
  const list = prune([...made.values()]);
  if (best !== walk && !list.includes(best)) list.push(best);
  list.sort(byDeparture);
  return {
    list, walk, best, shared, earlier: !!res.earlier, later: !!res.later,
    request: { body, earlier: res.earlier, later: res.later, want: want && { rides: want.rides, core: want.core } },
  };
}

async function more(o: JourneyOptions | null | undefined, dir: 'earlier' | 'later') {
  const r = o?.request;
  const cursor = r?.[dir];
  if (!o || !r || !cursor) return false;
  const res = await ask({ ...r.body, page: cursor });
  const seen = new Set(o.list.map((c) => c.id));
  const fresh = res ? offers(res, r.body).list.filter((j) => !seen.has(j.id)).map(journeyOf) : [];
  const again = new Map(fresh.map((j) => [ridesOf(j), j] as const).filter(([k]) => k));
  const kept = o.list.filter((c) => !again.has(ridesOf(c)));
  if (o.best && again.has(ridesOf(o.best))) o.best = again.get(ridesOf(o.best))!;
  if (o.shared && again.has(ridesOf(o.shared))) o.shared = again.get(ridesOf(o.shared))!;
  if (o.shared === null && r.want) {
    const found = findShared(fresh, r.want, r.body);
    if (found) o.shared = o.best = found;
  }
  o.list = prune([...kept, ...fresh]);
  for (const keep of [o.best, o.shared]) if (keep && keep !== o.walk && !o.list.includes(keep)) o.list.push(keep);
  o.list.sort(byDeparture);
  r[dir] = res?.[dir] || null;
  o[dir] = !!r[dir];
  return true;
}

function fromStop(j: ApiJourney, trip: Trip, fromSeq: number): ApiJourney {
  const leg = rideLeg(j.legs[0]);
  if (!leg?.from || !leg.to || fromSeq >= leg.from.seq) return j;
  const calls = trip.calls || [];
  const ia = calls.findIndex((c) => c.seq === fromSeq);
  const iz = calls.findIndex((c) => c.seq === leg.to!.seq);
  if (ia < 0 || iz <= ia) return j;
  const own = calls.slice(ia, iz + 1);
  const ride: RideLeg = { ...leg, from: own[0], intermediate: own.slice(1, -1), to: own.at(-1)!, geometry: '', path: '', pathAt: [], straightHops: [] };
  const line = own.filter((c) => c.quay?.pos).map((c) => ll(c.quay!.pos));
  ride.geometry = pathOf(line);
  if (line[0] && line[1]) ride.bearing = Math.round(bearingDeg(line[0], line[1]));
  const way = lls(trip.path);
  if (way.length && trip.pathAt.length === calls.length && trip.pathAt[iz] > trip.pathAt[ia]) {
    ride.path = pathOf(way.slice(trip.pathAt[ia], trip.pathAt[iz] + 1));
    ride.pathAt = trip.pathAt.slice(ia, iz + 1).map((x) => x - trip.pathAt[ia]);
    ride.straightHops = trip.straightHops.filter((h) => h >= ia && h < iz).map((h) => h - ia);
  }
  const dep = Math.min(ride.from!.dep ?? ride.from!.arr ?? j.dep, j.dep);
  return { ...j, dep, durationS: j.arr - dep, legs: [{ ...j.legs[0], kind: { case: 'ride', value: ride } }, ...j.legs.slice(1)] };
}

async function onboard(
  trip: Trip, tripAt: number, fromSeq: number, nextSeq: number | null,
  dest: { lngLat?: LngLat | null; kanteId?: string }, nowS = nowMs() / 1000,
): Promise<JourneyOptions | null> {
  const base = request(dest.lngLat, dest);
  if (!base) return null;
  const next = nextSeq == null ? null : (trip.calls || []).find((c) => c.seq === nextSeq);
  const nextArr = next ? next.arr ?? next.dep ?? null : null;
  const ahead = nextArr != null && nextArr >= nowS - 60;
  const body: PlanBody = {
    to: base.to, options: base.options,
    start: { case: 'onboard', value: { tripId: trip.tripId, serviceDate: trip.serviceDate, ...(ahead ? { nextSeq: nextSeq! } : {}) } },
  };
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
  if (ride?.type === 'ride') {
    ride.live[0] = { trip, at: toNow(tripAt), fails: 0 };
    applyTrip(ride, 0, trip);
  }
  return { list: [best], walk: null, best, earlier: false, later: false, request: { body } };
}

function setWalk(st: JourneyWalkStep | JourneyChangeStep, leg: Walk) {
  st.walkS = leg.durationS;
  st.kanteWalk = !leg.approximate && lls(leg.geometry).length > 1;
  if (st.kanteWalk) Object.assign(st, walkParts(leg));
  else if (leg.approximate && st.lines.length === 1) {
    const r = routed(leg);
    if (r) st.walks = [{ ...r, coords: st.lines[0] }];
  }
}

function requay(steps: JourneyStep[], changed: () => void) {
  const lastOf = (st: JourneyStep) => st.lines?.at(-1)?.at(-1);
  const sameEdge = (x: JourneyPlatformAt, y: JourneyPlatformAt | null | undefined) =>
    (x.edge?.ref ?? null) === (y?.edge?.ref ?? null) && (x.edge?.level ?? null) === (y?.edge?.level ?? null) && x.quay === y?.quay;
  const level = (x: JourneyPlatformAt | null | undefined) => x?.edge?.level || 0;
  const rewalk = new Map<JourneyWalkStep | JourneyChangeStep, [LngLat, LngLat]>();
  const floorsOf = (st: JourneyStep) => {
    const i = steps.indexOf(st);
    const before = steps[i - 1];
    const after = steps[i + 1];
    return [level(before?.type === 'ride' ? before.arrAt : null), level(after?.type === 'ride' ? after.depAt : null)];
  };
  let moved = false;
  steps.forEach((st, i) => {
    if (st.type !== 'ride') return;
    const way = st.pathIdx ? ridePath(st.s) : null;
    if (way && (way.path.length !== st.path.length - 2 || way.path.some((p, k) => !sameLL(p, st.path[k + 1])))) {
      st.path = [st.path[0], ...way.path, st.path[st.path.length - 1]];
      st.pathIdx = way.idx.map((k) => k + 1);
      moved = true;
    }
    const d = at(st.s, 0);
    const a = at(st.s, st.s.stops.length - 1);
    if (sameLL(d.ll, st.depLL) && sameLL(a.ll, st.arrLL) && sameEdge(d, st.depAt) && sameEdge(a, st.arrAt)) return;
    const prev = steps[i - 1];
    const next = steps[i + 1];
    const final = steps.at(-1)!;
    moved = true;
    const floorOnly = (w: JourneyStep | undefined) => {
      if (w?.type === 'change' && !w.lines.length && w.points[0] && w.points[1] && !rewalk.has(w)) rewalk.set(w, [w.points[0], w.points[1]]);
    };
    if (sameLL(d.ll, st.depLL) && !sameEdge(d, st.depAt)) floorOnly(prev);
    if (sameLL(a.ll, st.arrLL) && !sameEdge(a, st.arrAt)) floorOnly(next);
    if (sameLL(d.ll, st.depLL) && sameLL(a.ll, st.arrLL)) { Object.assign(st, { depAt: d, arrAt: a }); return; }
    if (!sameLL(d.ll, st.depLL) && (prev?.type === 'walk' || prev?.type === 'change')) {
      const from = prev.walked ? prev.lines[0]?.[0] : prev.type === 'change' ? prev.points[0] : prev.lines[0]?.[0];
      if (prev.type === 'change') prev.points[1] = d.ll;
      else prev.board = d.ll;
      if (from) rewalk.set(prev, [(rewalk.get(prev) || [from])[0], d.ll]);
    }
    if (!sameLL(a.ll, st.arrLL)) {
      if (final.type === 'arrive' && final.from === st.s) final.end = a.ll;
      if (next?.type === 'walk' || next?.type === 'change') {
        const to = next.type === 'change' ? next.points[1] : next.toLL || lastOf(next);
        if (next.type === 'change') next.points[0] = a.ll;
        else next.alight = a.ll;
        if (to && !next.walked) rewalk.set(next, [a.ll, (rewalk.get(next) || ([null, to] as [null, LngLat]))[1]]);
      }
    }
    const routedPath = st.path !== st.stops;
    st.stops[0] = d.ll;
    st.stops[st.stops.length - 1] = a.ll;
    st.path = routedPath ? [d.ll, ...st.path.slice(1, -1), a.ll] : st.stops;
    Object.assign(st, { depAt: d, depLL: d.ll, arrAt: a, arrLL: a.ll });
  });
  rewalk.forEach(([a, b], st) => {
    const [fa, fb] = floorsOf(st);
    const lines = sameLL(a, b) && fa === fb ? [] : [[a, b]];
    Object.assign(st, { lines, walks: undefined, floors: undefined, kanteWalk: false });
    if (!lines.length) {
      st.walkS = 0;
      st.walkEst = false;
      if (st.type === 'change') st.walkMin = 0;
      else st.min = 0;
    }
  });
  if (moved) changed();
}

function longWalks(j: ApiJourney): Set<WalkKind> {
  return new Set((j.alerts || []).filter((a) => a.kind === AlertKind.LONG_WALK && a.leg != null)
    .map((a) => walkLeg(j.legs[a.leg!])?.kind).filter((k): k is WalkKind => k != null));
}

export const KanteJourney = { line: lineOf, plans, coreOf, more, onboard, at, ridePath, walkSecs: shownSecs, setWalk, routed, applyTrip, requay, options, longWalks };
