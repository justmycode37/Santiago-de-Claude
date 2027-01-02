// The local join rules choose stops and rank ways. The app asks for journeys and combines their legs and live times.
import { KANTE } from './engine.ts';
import {
  ask,
  journeyOf,
  KanteJourney,
  request,
  rideLeg,
  rideLegs,
  show,
  stopAt,
  walkLeg,
  type Journey,
  type JourneyOptions,
  type PlanBody,
} from './engine-journey.ts';
import {
  ChangeLevel,
  WalkKind,
  coord,
  ll,
  type Journey as ApiJourney,
  type JourneySaid,
  type Leg,
  type RideLeg,
  type StopCall,
  type Trip,
  type Walk,
} from './kante-api.ts';
import { distM } from './geo.ts';
import * as JoinWire from './join-wire.ts';
import { nowMs } from './now.ts';
import { loadRules, type Rules } from './rules.ts';
import * as Timeline from './timeline-wire.ts';
import { readRide, rideWords, tripWords } from './told.ts';

export interface Meeting {
  /** Where and when both are on the same vehicle (ms), and until when. */
  stop: string;
  at: number;
  until: number;
  tripId: string;
  seq: number;
  mine: { t0: number; t1: number };
  theirs: { t0: number };
  /** Seconds together, and seconds the trip is longer than going alone. */
  togetherS: number;
  extraS: number;
  offered: boolean;
  /** The engine has said how the trains run now. */
  checked: boolean;
}
interface Found {
  j: Journey;
  checked: boolean;
  meet: StopCall;
  tripId: string;
}
const MAX_ASKS = 6,
  meetings = new WeakMap<Journey, Meeting>();
export const meetingOf = (j: Journey | null | undefined): Meeting | null => (j && meetings.get(j)) || null;
const walkOf = (w: Walk, kind: WalkKind, dep: number): Leg => ({
  $typeName: 'kante.v1.Leg',
  kind: { case: 'walk', value: { ...w, kind, dep, arr: dep + w.durationS } },
});
const secs = (c: StopCall) => c.dep ?? c.arr ?? 0;
type Get = <T>(fn: () => Promise<T>) => Promise<T | null>;
/** Asks the engine `MAX_ASKS` things at a time (null: no answer), and nothing more once as many in a row found it down. `lost()`: why one did. */
function asker(): { get: Get; lost: () => unknown } {
  const waiting: (() => void)[] = [];
  let free = MAX_ASKS,
    failed = 0,
    lost: unknown = null;
  const get: Get = async (fn) => {
    if (free > 0) free--;
    else await new Promise<void>((go) => waiting.push(go));
    try {
      if (failed >= MAX_ASKS) return null;
      const res = await fn();
      failed = 0;
      return res;
    } catch (e) {
      const why = KANTE.failure(e);
      if (why === 'down' || why === 'off') [lost, failed] = [e, failed + 1];
      else failed = 0;
      return null;
    } finally {
      const next = waiting.shift();
      next ? next() : free++;
    }
  };
  return { get, lost: () => lost };
}

interface Way {
  legs: Leg[];
  walkM: number;
  alerts: ApiJourney['alerts'];
  /** Of the journey its rides are from. */
  said?: JourneySaid;
}
/** What was said of the two journeys a way is put together from: `way` up to the friend's trip at their leg `i`, which is `ride` from there on, and theirs after it.
 *  Of the change between the two nothing is known yet. undefined: nothing was said of theirs. */
function saidOfBoth(way: Way, friend: Journey, i: number, ride: RideLeg, leave: number): JourneySaid | undefined {
  const theirs = friend.said,
    n = theirs ? theirs.rides.findIndex((r) => r.firstLeg <= i && r.lastLeg >= i) : -1,
    by = way.legs.length,
    own = (way.said?.rides ?? []).filter((r) => r.lastLeg < by);
  if (!theirs || n < 0 || !own.length === way.legs.some(rideLeg)) return;
  return {
    ...theirs,
    leave,
    beThere: undefined,
    lateMin: way.said?.lateMin,
    first: way.said?.first,
    rides: [
      ...own,
      ...theirs.rides.slice(n).map((r) => ({
        ...r,
        ...(r.firstLeg <= i ? { board: undefined, cancelled: r.cancelled || ride.cancelled } : {}),
        firstLeg: Math.max(0, r.firstLeg - i) + by,
        lastLeg: r.lastLeg - i + by,
      })),
    ],
    changes: [
      ...(own.length
        ? [
            ...way.said!.changes.slice(0, own.length - 1),
            { $typeName: 'kante.v1.SaidChange' as const, level: ChangeLevel.UNSPECIFIED, stayS: 0 },
          ]
        : []),
      ...theirs.changes.slice(n),
    ],
  };
}

/** The ride `leg` of `trip`, boarded at its call `from` instead. */
function rideFrom(rules: Rules, leg: RideLeg, trip: Trip, from: number): RideLeg {
  const ride =
    from === leg.from?.seq ? null : Timeline.board(rules, { ride: rideWords(leg), trip: tripWords(trip), from });
  return ride ? readRide(ride) : leg;
}

/** Legs up to the chosen boarding point, arriving by the deadline from the join rules. */
async function wayTo(
  rules: Rules,
  get: Get,
  from: LngLat,
  c: StopCall,
  stop: JoinWire.Stop,
  options: PlanBody['options'],
): Promise<Way | null> {
  const quay = c.quay!,
    walkTo = (a: LngLat | null, quayId?: string) =>
      get(() =>
        KANTE.walk({
          from: { pos: a ? coord(a) : undefined, ...(quayId ? { quay: quayId } : {}) },
          to: { pos: quay.pos, quay: quay.id },
          options,
          time: secs(c),
        }),
      );
  if (stop.walk) {
    const w = await walkTo(from);
    if (w) {
      const { dep } = JoinWire.access(rules, { by: stop.by, walkS: w.durationS, maxWalkMin: options.maxWalkMin });
      if (dep != null) return { legs: [walkOf(w, WalkKind.ACCESS, dep)], walkM: w.distanceM, alerts: [] };
    }
  }
  for (let by = stop.by, tries = 0; tries < 2; tries++) {
    const time = by,
      res = await get(() =>
        ask({
          start: { case: 'from', value: { pos: coord(from) } },
          to: { id: quay.stationId, pos: quay.pos },
          options,
          time,
          arriveBy: true,
        }),
      );
    if (!res) return null;
    const { index } = JoinWire.best(rules, {
      ways: res.journeys.map((j) => ({
        dep: j.dep,
        transfers: j.transfers,
        rides: rideLegs(j).map(({ cancelled }) => ({ cancelled })),
      })),
    });
    if (index == null) return null;
    const best = res.journeys[index],
      legs = best.legs,
      end = legs.findLastIndex((l) => !!rideLeg(l)),
      last = rideLeg(legs[end])!,
      arr = last.to!.arr ?? last.to!.dep!;
    const kept = legs.slice(0, end + 1),
      alerts = best.alerts.filter((a) => a.leg == null || a.leg <= end);
    if (last.to!.quay?.id === quay.id) return { legs: kept, walkM: best.walkM, alerts, said: best.said };
    const w = await walkTo(ll(last.to!.quay!.pos), last.to!.quay!.id);
    if (!w) return null;
    const change = JoinWire.change(rules, { by: stop.by, arr, walkS: w.durationS });
    if (change.fits)
      return {
        legs: [...kept, walkOf(w, WalkKind.TRANSFER, arr)],
        walkM: best.walkM + w.distanceM,
        alerts,
        said: best.said,
      };
    by = change.by;
  }
  return null;
}
async function ways(
  rules: Rules,
  get: Get,
  from: LngLat,
  friend: Journey,
  options: PlanBody['options'],
): Promise<Found[]> {
  const rides = friend.legs.flatMap((l, i) => {
      const r = rideLeg(l);
      return r ? [{ r, i }] : [];
    }),
    end = rides.at(-1)?.r.to,
    now = nowMs() / 1000;
  if (!end) return [];
  const trips = await Promise.all(rides.map(({ r }) => get(() => KANTE.trip(r.tripId, r.serviceDate))));
  const calls = JoinWire.calls(rules, {
    now,
    marginS: options.transferMarginS,
    rides: rides.map(({ r }, i) => ({
      from: r.from!.seq,
      to: r.to!.seq,
      stay: r.stayOnBoard,
      calls: (trips[i]?.calls ?? []).map(({ seq, dep, skipped, quay }) => ({
        seq,
        dep,
        skipped,
        metres: quay?.pos && distM(from, ll(quay.pos)),
      })),
    })),
  });
  const theirs = rides.map(({ r }) => r.tripId);
  const found = await Promise.all(
    calls.map(async (stop): Promise<Found | null> => {
      const { r, i } = rides[stop.ride],
        trip = trips[stop.ride]!,
        c = trip.calls[stop.call],
        way = await wayTo(rules, get, from, c, stop, options).catch(() => null),
        first = way?.legs[0];
      if (!way || !first) return null;
      const dep = rideLeg(first)?.from?.dep ?? walkLeg(first)?.dep ?? 0,
        meet = stop.own ? c : r.from!,
        mine = rideLegs(way).map((l) => l.tripId);
      if (!JoinWire.keep(rules, { now, dep, at: secs(meet), until: end.arr ?? end.dep ?? friend.arr, theirs, mine }))
        return null;
      const boarded = rideFrom(rules, r, trip, c.seq),
        ride = { ...boarded, cancelled: boarded.cancelled || trip.cancelled },
        rest = friend.legs.slice(i + 1),
        legs = [
          ...way.legs,
          {
            ...friend.legs[i],
            kind: { case: 'ride' as const, value: { ...ride, stayOnBoard: false, onboard: false, otherWays: [] } },
          },
          ...rest,
        ];
      const alerts = [
        ...way.alerts,
        ...friend.alerts
          .filter((a) => a.leg != null && a.leg >= i)
          .map((a) => ({ ...a, leg: a.leg! - i + way.legs.length })),
      ];
      const api: ApiJourney = {
        ...friend,
        id: `join:${r.tripId}:${c.seq}`,
        dep,
        durationS: friend.arr - dep,
        legs,
        alerts,
        outside: undefined,
        said: saidOfBoth(way, friend, i, ride, dep),
        transfers: legs.filter((l) => rideLeg(l) && !rideLeg(l)!.stayOnBoard).length - 1,
        walkM: way.walkM + rest.reduce((m, l) => m + (walkLeg(l)?.distanceM || 0), 0),
      };
      return { j: journeyOf(api), checked: false, meet, tripId: r.tripId };
    }),
  );
  return found.filter((f): f is Found => !!f);
}
/** It can be made, as the engine says; where it says nothing, too. */
const runs = ({ said }: Pick<ApiJourney, 'said'>) =>
  !said ||
  (!said.changes.some((c) => c.level === ChangeLevel.MISSED) &&
    !said.rides.some((r) => r.cancelled || r.board?.leftOut || r.alight?.leftOut));
/** None of their trains can be caught, nor the way alone that arrives with them: the journeys from now. Throws when the engine did not answer for the way alone either. */
export async function joinPlans(
  from: LngLat,
  dest: { lngLat: LngLat; kanteId?: string },
  friend: Journey,
): Promise<JourneyOptions | null> {
  const rules = await loadRules(),
    body = request(from, dest)!,
    options = KanteJourney.options();
  Object.assign(body, { time: friend.arr, arriveBy: true });
  const { get, lost } = asker(),
    [found, alone] = await Promise.all([ways(rules, get, from, friend, options), get(() => ask(body))]);
  if (!found.length && !alone && lost()) throw lost();
  const now = nowMs() / 1000,
    solos = alone?.journeys ?? [],
    journeys = found.map(({ j }) => j.words),
    { requests } = Timeline.ask(rules, { journeys, now, whole: true });
  await Promise.all(
    requests.map(async ({ question, of }) => {
      const answer = await get(() => KANTE.refresh(question)),
        heard = Timeline.hear(rules, { journeys: of.map((i) => journeys[i]), answer, now });
      heard.forEach((news, n) => {
        if (!news) return;
        const way = found[of[n]];
        show(way.j, news.shown);
        way.checked = news.checked;
      });
    }),
  );
  // As they run now: only then is it known which are worth it.
  const times = found.map((way) => {
    const { j, meet, tripId, checked } = way,
      together = j.parts.filter((s) => s.type === 'ride'),
      ride = together.find((s) => s.legs.some((l) => l.tripId === tripId))!,
      k = stopAt(
        ride,
        ride.legs.findIndex((l) => l.tripId === tripId),
        meet.seq,
      ),
      end = together.at(-1)!.to;
    if (k != null) way.meet = ride.stops[k];
    return {
      dep: j.said?.leave ?? j.dep,
      at: secs(way.meet),
      until: end.arr ?? end.dep ?? j.arr,
      transfers: j.transfers,
      walkM: j.walkM,
      checked,
      runs: runs(j),
    };
  });
  const rows = JoinWire.rank(rules, {
    now,
    ways: times,
    alone: solos.map((j) => ({ dep: j.dep, ride: !!rideLegs(j).length, checked: !!j.said, runs: runs(j) })),
  });
  const list = rows.map((row) => {
    if (row.solo != null) return journeyOf(solos[row.solo]);
    const { way, togetherS, extraS, offered } = row,
      { j, tripId, meet, checked } = found[way!],
      at = secs(meet) * 1000;
    meetings.set(j, {
      stop: meet.quay?.stationName || '',
      at,
      until: at + togetherS * 1000,
      tripId,
      seq: meet.seq,
      mine: { t0: j.t0, t1: j.t1 },
      theirs: { t0: friend.t0 },
      togetherS,
      extraS,
      offered,
      checked,
    });
    return j;
  });
  if (!list.length) return KanteJourney.plans(from, dest);
  return { list, walk: null, best: list[0], earlier: false, later: false, request: { body } };
}
