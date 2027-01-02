// What the engine says of a journey by the times known last (docs/journeys.md, "The engine says it"). Whatever shows a ride or a change asks here:
// nobody else works out what is cancelled, left out, tight or missed. Nothing is said of a journey put together here, or of another vehicle than planned, until the engine is asked.
import type { MessageInitShape } from '@bufbuild/protobuf';
import type { Journey, JourneyRide } from './engine-journey.ts';
import type { HeldJourneySchema, HeldLegSchema, JourneySaid, SaidChange, SaidRide, Trip } from './kante-api.ts';

/** The trips whose times this page has worked out by itself, each with the engine's own (app/own-ride.ts). */
const ANSWERED = new WeakMap<Trip, Trip>();
export const workedOut = (trip: Trip, of: Trip) => (ANSWERED.set(trip, of), trip);
/** A trip as the engine answered it. */
export const answered = <T extends Trip | null | undefined>(trip: T): T | Trip =>
  trip ? (ANSWERED.get(trip) ?? trip) : trip;
/** Some of its times are this page's own. */
export const hasWorkedOut = (j: Journey | null | undefined): boolean =>
  !!j && ridesOf(j).some((r) => r.live.some((k) => !!k.trip && ANSWERED.has(k.trip)));

const OF = new WeakMap<object, { of: Journey; rides: JourneyRide[]; n: number }>();
const ridesOf = (j: Journey) => j.parts.filter((p): p is JourneyRide => p.type === 'ride');
/** `j` says this now: from the plan, or brought up to date. */
export function hear(j: Journey, said: JourneySaid | undefined): Journey {
  const rides = ridesOf(j);
  if (said?.leave && said.rides.length === rides.length) {
    j.said = said;
    rides.forEach((r, n) => OF.set(r, { of: j, rides, n }));
  }
  return j;
}
/** They are on another vehicle than planned: what was said of this ride is of the other one, until the engine has been asked again. */
export const unsay = (r: object) => OF.delete(r);
/** So many milliseconds later than planned one leaves for this ride, the first (less than 0: earlier). undefined: not said. */
export const saidLeaveBy = (r: object): number | undefined =>
  ((o) => (o?.of.said ? o.of.said.leave * 1000 - o.of.t0 : undefined))(OF.get(r));
/** All of the journey this ride is in. */
export const saidWith = (r: object | null | undefined): JourneySaid | undefined => (r ? OF.get(r)?.of.said : undefined);
export const saidOf = (r: object): SaidRide | undefined => ((o) => o?.of.said?.rides[o.n])(OF.get(r));
/** The change to this ride from the one before. */
export const saidChange = (r: object): SaidChange | undefined =>
  ((o) => {
    const c = o?.n && OF.has(o.rides[o.n - 1]) ? o.of.said?.changes[o.n - 1] : undefined;
    return c?.level ? c : undefined; // (none: nothing is known of it yet)
  })(OF.get(r));
/** The first ride's delay where it is worth a word in a list, in minutes (less than 0: early), else 0. */
export const saidLate = (r: object | null | undefined): number => saidWith(r)?.lateMin ?? 0;

/** What is said of it by now: what was said of a vehicle planned is not of the one they are on. */
export function saidNow(j: Journey): JourneySaid | undefined {
  const rides = ridesOf(j);
  return !j.said || rides.every((r) => OF.has(r))
    ? j.said
    : { ...j.said, rides: j.said.rides.filter((_, n) => OF.has(rides[n])) };
}
/** `j` as the engine is asked for it again. No place and nothing measured here goes with it: which trips, from which stop to which, and the times it came with. */
export function held(j: Journey): MessageInitShape<typeof HeldJourneySchema> {
  // (the legs as planned, beside those they are on: `rideOn`)
  const rides = ridesOf(j),
    now = rides.flatMap((r) => r.legs.map((leg, n) => ({ leg, known: r.live[n] })));
  let k = 0;
  const legs = j.legs.flatMap(({ kind }): MessageInitShape<typeof HeldLegSchema>[] => {
    if (kind.case === 'walk') {
      const { kind: what, dep, durationS, distanceM, door } = kind.value;
      return [{ kind: { case: 'walk', value: { kind: what, dep, durationS, distanceM, door: !!door } } }];
    }
    if (kind.case !== 'ride') return [];
    const { from, to, stayOnBoard, onboard } = kind.value,
      { leg, known } = now[k++],
      calls = answered(known.trip)?.calls,
      [a, b] = [leg.from!, leg.to!].map((c) => calls?.find(({ seq }) => seq === c.seq) ?? c);
    const value = {
      ...{ tripId: leg.tripId, serviceDate: leg.serviceDate, fromSeq: leg.from!.seq, toSeq: leg.to!.seq },
      ...{ dep: from?.dep, arr: to?.arr, stayOnBoard, onboard, cancelled: known.trip?.cancelled ?? leg.cancelled },
      ...(calls || known.at ? { lastDep: a.dep, lastArr: b.arr, lastAt: Math.floor(known.at / 1000) } : {}),
    };
    return [{ kind: { case: 'ride', value } }];
  });
  return { legs, said: saidNow(j) };
}
