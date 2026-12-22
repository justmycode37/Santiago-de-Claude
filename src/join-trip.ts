// Ways to get on a friend's trains from another start (each stop of their rides, latest way there, their rides from then on).
import { KANTE } from './engine.ts';
import { ask, journeyOf, KanteJourney, request, rideFrom, rideLeg, rideLegs, walkLeg, type Journey, type JourneyOptions, type PlanBody } from './engine-journey.ts';
import { WalkKind, coord, ll, type Journey as ApiJourney, type Leg, type RideLeg, type StopCall, type Walk } from './kante-api.ts';
import { distM } from './geo.ts';
import { nowMs } from './now.ts';

export interface Meeting {
  /** Where and when both are on the same vehicle (ms), and until when. */
  stop: string; at: number; until: number; tripId: string; seq: number;
  mine: { t0: number; t1: number }; theirs: { t0: number };
  /** Seconds together, and seconds the trip is longer than going alone. */
  togetherS: number; extraS: number; offered: boolean;
}
interface Found { api: ApiJourney; dep: number; togetherS: number; meet: StopCall; tripId: string }
const SPARE_S = 60, WALK_M = 1500, MAX_CALLS = 60, MIN_TOGETHER_S = 300, SAME_S = 300, meetings = new WeakMap<Journey, Meeting>();
export const meetingOf = (j: Journey | null | undefined): Meeting | null => (j && meetings.get(j)) || null;
const walkOf = (w: Walk, kind: WalkKind, dep: number): Leg =>
  ({ $typeName: 'kante.v1.Leg', kind: { case: 'walk', value: { ...w, kind, dep, arr: dep + w.durationS } } });
const secs = (c: StopCall) => c.dep ?? c.arr ?? 0;

/** The latest way from `from` to the call `c` with `SPARE_S` in hand: legs up to its boarding point. */
async function wayTo(from: LngLat, c: StopCall, options: PlanBody['options']): Promise<{ legs: Leg[]; walkM: number; alerts: ApiJourney['alerts'] } | null> {
  const quay = c.quay, dep = secs(c), spare = Math.max(SPARE_S, options.transferMarginS);
  if (!quay?.pos) return null;
  const here = ll(quay.pos), walkTo = (a: LngLat | null, quayId?: string) => KANTE.walk({
    from: { pos: a ? coord(a) : undefined, ...(quayId ? { quay: quayId } : {}) }, to: { pos: quay.pos, quay: quay.id }, options, time: dep,
  }).catch(() => null);
  if (distM(from, here) < WALK_M) {
    const w = await walkTo(from);
    if (w && w.durationS <= options.maxWalkMin * 60) return { legs: [walkOf(w, WalkKind.ACCESS, dep - spare - w.durationS)], walkM: w.distanceM, alerts: [] };
  }
  for (let by = dep - spare, tries = 0; tries < 2; tries++) {
    const res = await ask({ start: { case: 'from', value: { pos: coord(from) } }, to: { id: quay.stationId, pos: quay.pos }, options, time: by, arriveBy: true });
    const best = res?.journeys.filter((j) => rideLegs(j).length && !rideLegs(j).some((l) => l.cancelled))
      .reduce<ApiJourney | null>((a, b) => (a && a.dep - a.transfers * 180 >= b.dep - b.transfers * 180 ? a : b), null);
    if (!best) return null;
    const legs = best.legs.slice(), end = legs.findLastIndex((l) => !!rideLeg(l)), last = rideLeg(legs[end])!, arr = last.to!.arr ?? last.to!.dep!;
    const kept = legs.slice(0, end + 1), alerts = best.alerts.filter((a) => a.leg == null || a.leg <= end);
    if (last.to!.quay?.id === quay.id) return { legs: kept, walkM: best.walkM, alerts };
    const w = await walkTo(ll(last.to!.quay!.pos), last.to!.quay!.id);
    if (!w) return null;
    if (arr + w.durationS + spare <= dep) return { legs: [...kept, walkOf(w, WalkKind.TRANSFER, arr)], walkM: best.walkM + w.distanceM, alerts };
    by = dep - w.durationS - spare;
  }
  return null;
}
async function ways(from: LngLat, friend: Journey, options: PlanBody['options']): Promise<Found[]> {
  const rides = friend.legs.flatMap((l, i) => ((r) => (r ? [{ r, i }] : []))(rideLeg(l))), end = rides.at(-1)!.r.to!, now = nowMs() / 1000;
  const calls = (await Promise.all(rides.map(async ({ r, i }) => {
    const trip = await KANTE.trip(r.tripId, r.serviceDate).catch(() => null);
    return (trip?.calls || []).filter((c) => c.seq < r.to!.seq && c.dep != null && !c.skipped && c.dep > now && (!r.stayOnBoard || c.seq >= r.from!.seq))
      .map((c) => ({ r, i, c, trip: trip! }));
  }))).flat();
  const own = (x: { r: RideLeg; c: StopCall }) => (x.c.seq >= x.r.from!.seq ? 0 : 1);
  const tried = calls.length > MAX_CALLS ? calls.toSorted((a, b) => own(a) - own(b)).slice(0, MAX_CALLS) : calls;
  const found = await Promise.all(tried.map(async ({ r, i, c, trip }): Promise<Found | null> => {
    const way = await wayTo(from, c, options).catch(() => null), first = way && way.legs[0];
    if (!way || !first) return null;
    const theirs = new Set(rides.map((x) => x.r.tripId));
    if (way.legs.some((l) => theirs.has(rideLeg(l)?.tripId || ''))) return null; // on their train already: an earlier stop is that way
    const ride = rideFrom(r, trip, c.seq), rest = friend.legs.slice(i + 1), legs = [...way.legs, { ...friend.legs[i], kind: { case: 'ride' as const, value: { ...ride, stayOnBoard: false, onboard: false } } }, ...rest];
    const dep = rideLeg(first)?.from?.dep ?? walkLeg(first)?.dep ?? 0, meet = c.seq >= r.from!.seq ? c : r.from!;
    if (dep < now) return null;
    const alerts = [...way.alerts, ...friend.alerts.filter((a) => a.leg != null && a.leg >= i).map((a) => ({ ...a, leg: a.leg! - i + way.legs.length }))];
    const api: ApiJourney = {
      ...friend, id: `join:${r.tripId}:${c.seq}`, dep, durationS: friend.arr - dep, legs, alerts,
      transfers: legs.filter((l) => rideLeg(l) && !rideLeg(l)!.stayOnBoard).length - 1,
      walkM: way.walkM + rest.reduce((m, l) => m + (walkLeg(l)?.distanceM || 0), 0),
    };
    return { api, dep, togetherS: (end.arr ?? end.dep!) - secs(meet), meet, tripId: r.tripId };
  }));
  return found.filter((f): f is Found => !!f && f.togetherS >= MIN_TOGETHER_S);
}
// Leaving up to SAME_S earlier is no loss when it gains time together.
const better = (a: Found, b: Found) => (a.togetherS > b.togetherS ? a.dep >= b.dep - SAME_S : a.togetherS === b.togetherS
  && (a.dep - b.dep || b.api.transfers - a.api.transfers || b.api.walkM - a.api.walkM) > 0);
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
export async function joinPlans(from: LngLat, dest: { lngLat: LngLat; kanteId?: string }, friend: Journey): Promise<JourneyOptions | null> {
  const body = request(from, dest)!, options = KanteJourney.options();
  Object.assign(body, { time: friend.arr, arriveBy: true });
  const [all, alone] = await Promise.all([ways(from, friend, options), ask(body).catch(() => null)]);
  const solo = (alone?.journeys || []).filter((j) => rideLegs(j).length).reduce<ApiJourney | null>((a, b) => (a && a.dep >= b.dep ? a : b), null);
  const list = rankWays(all).map(({ way, offered }) => {
    const j = journeyOf(way.api), at = secs(way.meet) * 1000;
    meetings.set(j, {
      stop: way.meet.quay?.stationName || '', at, until: at + way.togetherS * 1000, tripId: way.tripId, seq: way.meet.seq, mine: { t0: j.t0, t1: j.t1 }, theirs: { t0: friend.t0 },
      togetherS: way.togetherS, extraS: solo ? Math.max(0, solo.dep - way.dep) : 0, offered,
    });
    return j;
  });
  const best = list[0];
  // Going alone is only worth showing when every way together costs time.
  if (solo && (!best || meetings.get(best)!.extraS >= 300)) list.push(journeyOf(solo));
  if (!list.length) return null;
  return { list, walk: null, best: list[0], earlier: false, later: false, request: { body } };
}
