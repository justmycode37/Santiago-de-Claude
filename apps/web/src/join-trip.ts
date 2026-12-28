// Ways to get on a friend's trains from another start (each stop of their rides, latest way there, their rides from then on).
import { KANTE } from './engine.ts';
import {
  ask,
  journeyOf,
  KanteJourney,
  request,
  rideFrom,
  rideLeg,
  rideLegs,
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
  type Walk,
} from './kante-api.ts';
import { distM } from './geo.ts';
import { nowMs } from './now.ts';
import { hear, held } from './said.ts';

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
  api: ApiJourney;
  dep: number;
  togetherS: number;
  meet: StopCall;
  tripId: string;
}
const SPARE_S = 60,
  WALK_M = 1500,
  MAX_CALLS = 60,
  MAX_ASKS = 6,
  MIN_TOGETHER_S = 300,
  SAME_S = 300,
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

/** The latest way from `from` to the call `c` with `SPARE_S` in hand: legs up to its boarding point. */
async function wayTo(get: Get, from: LngLat, c: StopCall, options: PlanBody['options']): Promise<Way | null> {
  const quay = c.quay,
    dep = secs(c),
    spare = Math.max(SPARE_S, options.transferMarginS);
  if (!quay?.pos) return null;
  const here = ll(quay.pos),
    walkTo = (a: LngLat | null, quayId?: string) =>
      get(() =>
        KANTE.walk({
          from: { pos: a ? coord(a) : undefined, ...(quayId ? { quay: quayId } : {}) },
          to: { pos: quay.pos, quay: quay.id },
          options,
          time: dep,
        }),
      );
  if (distM(from, here) < WALK_M) {
    const w = await walkTo(from);
    if (w && w.durationS <= options.maxWalkMin * 60)
      return { legs: [walkOf(w, WalkKind.ACCESS, dep - spare - w.durationS)], walkM: w.distanceM, alerts: [] };
  }
  for (let by = dep - spare, tries = 0; tries < 2; tries++) {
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
    const best = res?.journeys
      .filter((j) => rideLegs(j).length && !rideLegs(j).some((l) => l.cancelled))
      .reduce<ApiJourney | null>((a, b) => (a && a.dep - a.transfers * 180 >= b.dep - b.transfers * 180 ? a : b), null);
    if (!best) return null;
    const legs = best.legs.slice(),
      end = legs.findLastIndex((l) => !!rideLeg(l)),
      last = rideLeg(legs[end])!,
      arr = last.to!.arr ?? last.to!.dep!;
    const kept = legs.slice(0, end + 1),
      alerts = best.alerts.filter((a) => a.leg == null || a.leg <= end);
    if (last.to!.quay?.id === quay.id) return { legs: kept, walkM: best.walkM, alerts, said: best.said };
    const w = await walkTo(ll(last.to!.quay!.pos), last.to!.quay!.id);
    if (!w) return null;
    if (arr + w.durationS + spare <= dep)
      return {
        legs: [...kept, walkOf(w, WalkKind.TRANSFER, arr)],
        walkM: best.walkM + w.distanceM,
        alerts,
        said: best.said,
      };
    by = dep - w.durationS - spare;
  }
  return null;
}
async function ways(get: Get, from: LngLat, friend: Journey, options: PlanBody['options']): Promise<Found[]> {
  const rides = friend.legs.flatMap((l, i) => ((r) => (r ? [{ r, i }] : []))(rideLeg(l))),
    end = rides.at(-1)!.r.to!,
    now = nowMs() / 1000;
  const calls = (
    await Promise.all(
      rides.map(async ({ r, i }) => {
        const trip = await get(() => KANTE.trip(r.tripId, r.serviceDate));
        return (trip?.calls || [])
          .filter(
            (c) =>
              c.seq < r.to!.seq &&
              c.dep != null &&
              !c.skipped &&
              c.dep > now &&
              (!r.stayOnBoard || c.seq >= r.from!.seq),
          )
          .map((c) => ({ r, i, c, trip: trip! }));
      }),
    )
  ).flat();
  const own = (x: { r: RideLeg; c: StopCall }) => (x.c.seq >= x.r.from!.seq ? 0 : 1);
  const tried = calls.length > MAX_CALLS ? calls.toSorted((a, b) => own(a) - own(b)).slice(0, MAX_CALLS) : calls;
  const found = await Promise.all(
    tried.map(async ({ r, i, c, trip }): Promise<Found | null> => {
      const way = await wayTo(get, from, c, options).catch(() => null),
        first = way && way.legs[0];
      if (!way || !first) return null;
      const theirs = new Set(rides.map((x) => x.r.tripId));
      if (way.legs.some((l) => theirs.has(rideLeg(l)?.tripId || ''))) return null; // on their train already: an earlier stop is that way
      const boarded = rideFrom(r, trip, c.seq),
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
      const dep = rideLeg(first)?.from?.dep ?? walkLeg(first)?.dep ?? 0,
        meet = c.seq >= r.from!.seq ? c : r.from!;
      if (dep < now) return null;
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
      return { api, dep, togetherS: (end.arr ?? end.dep!) - secs(meet), meet, tripId: r.tripId };
    }),
  );
  return found.filter((f): f is Found => !!f && f.togetherS >= MIN_TOGETHER_S);
}
// Leaving up to SAME_S earlier is no loss when it gains time together.
const better = (a: Found, b: Found) =>
  a.togetherS > b.togetherS
    ? a.dep >= b.dep - SAME_S
    : a.togetherS === b.togetherS &&
      (a.dep - b.dep || b.api.transfers - a.api.transfers || b.api.walkM - a.api.walkM) > 0;
/** The ways worth it, last departure first. Offered: the latest, then each that gains at least as much time together as it costs. */
export function rankWays<T extends Found>(all: T[]): { way: T; offered: boolean }[] {
  const kept = all.filter((a) => !all.some((b) => b !== a && better(b, a))).sort((a, b) => b.dep - a.dep);
  let last: T | null = null;
  return kept.map((way) => {
    const offered: boolean = !last || way.togetherS - last.togetherS >= last.dep - way.dep;
    if (offered) last = way;
    return { way, offered };
  });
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
  const body = request(from, dest)!,
    options = KanteJourney.options();
  Object.assign(body, { time: friend.arr, arriveBy: true });
  const { get, lost } = asker(),
    [all, alone] = await Promise.all([ways(get, from, friend, options), get(() => ask(body))]);
  if (!all.length && !alone && lost()) throw lost();
  const now = nowMs() / 1000,
    last = (js: ApiJourney[]) => js.reduce<ApiJourney | null>((a, b) => (a && a.dep >= b.dep ? a : b), null),
    alones = (alone?.journeys || []).filter((j) => rideLegs(j).length && j.dep >= now),
    // (one that runs before one that does not)
    soloRuns = last(alones.filter((j) => j.said && runs(j))),
    solo = soloRuns ?? last(alones);
  const found = all.map((way) => ({ way, j: journeyOf(way.api) })),
    asks: (typeof found)[] = [],
    checked = new Set<Journey>();
  // (one question may be of 100 legs)
  for (const one of found) {
    const legs = (asks.at(-1) ?? []).reduce((n, x) => n + x.j.legs.length, one.j.legs.length);
    if (!asks.length || legs > 100) asks.push([one]);
    else asks.at(-1)!.push(one);
  }
  await Promise.all(
    asks.map(async (some) => {
      const answer = await get(() => KANTE.refresh(some.map(({ j }) => held(j))));
      some.forEach(({ j }, n) => {
        for (const s of j.parts)
          if (s.type === 'ride') s.live.forEach((_, k) => KanteJourney.take(s, k, answer, nowMs()));
        hear(j, answer?.said[n]);
        if (answer?.realtime && answer.said[n]?.leave) checked.add(j);
      });
    }),
  );
  // As they run now: only then is it known which are worth it.
  const running = found
    .filter(({ j }) => runs(j))
    .map(({ way, j }) => {
      const together = j.parts.filter((s) => s.type === 'ride'),
        ride = together.find((s) => s.legs.some((l) => l.tripId === way.tripId))!,
        k = ride.seqIdx[ride.legs.findIndex((l) => l.tripId === way.tripId)].get(way.meet.seq),
        meet = k == null ? way.meet : ride.stops[k],
        end = together.at(-1)!.to;
      return { ...way, j, meet, dep: j.said?.leave ?? way.dep, togetherS: (end.arr ?? end.dep!) - secs(meet) };
    });
  const list: Journey[] = [];
  const add = (sure: boolean) =>
    rankWays(running.filter((x) => checked.has(x.j) === sure)).forEach(({ way, offered }) => {
      const { j, meet, togetherS } = way,
        at = secs(meet) * 1000;
      meetings.set(j, {
        stop: meet.quay?.stationName || '',
        at,
        until: at + togetherS * 1000,
        tripId: way.tripId,
        seq: meet.seq,
        mine: { t0: j.t0, t1: j.t1 },
        theirs: { t0: friend.t0 },
        togetherS,
        extraS: solo ? Math.max(0, solo.dep - way.dep) : 0,
        offered,
        checked: sure,
      });
      list.push(j);
    });
  // What nobody could check neither pushes out what runs nor comes before it.
  for (const sure of [true, false]) {
    add(sure);
    // Going alone is only worth showing when every way together costs time.
    if (solo && sure === !!soloRuns && (!list.length || meetings.get(list[0])!.extraS >= 300))
      list.push(journeyOf(solo));
  }
  if (!list.length) return KanteJourney.plans(from, dest);
  return { list, walk: null, best: list[0], earlier: false, later: false, request: { body } };
}
