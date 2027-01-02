// What the shared rules are told of a journey to lay out its steps (docs/shared-logic.md#following-live): the engine's own messages, as they came.
import type { Journey, JourneyRide } from './engine-journey.ts';
import type { RideLeg, Walk } from './kante-api.ts';
import { load } from './lazy.ts';
import { saidNow } from './said.ts';
import type { Told } from './follow-wire.ts';

let words: typeof import('./trip-words.ts') | undefined;
/** Before the first journey is laid out. The engine's answers need the same files. */
export const loadWords = async () => void (words ??= await load(import.meta.url, () => import('./trip-words.ts')));
export const hasWords = () => !!words;

const KEPT = new WeakMap<object, string>();
/** Nothing of the engine's changes once it is here, so each is written once. */
function once<T extends object>(message: T, write: (message: T) => string): string {
  if (!KEPT.has(message)) KEPT.set(message, write(message));
  return KEPT.get(message)!;
}
export const walkWords = (walk: Walk) => once(walk, words!.walk);

const JOURNEYS = new WeakMap<Journey, { rides: RideLeg[]; words: string }>();
/** The journey as it was planned, but with the vehicles they are on. */
function journeyWords(j: Journey, legs: RideLeg[]): string {
  const known = JOURNEYS.get(j);
  if (known?.rides.length === legs.length && legs.every((leg, n) => leg === known.rides[n])) return known.words;
  let n = 0;
  const words_ = words!.journey({
    dep: j.dep,
    arr: j.arr,
    legs: j.legs.map((l) => (l.kind.case === 'ride' ? { kind: { case: 'ride' as const, value: legs[n++] } } : l)),
  });
  JOURNEYS.set(j, { rides: legs, words: words_ });
  return words_;
}
export function toldOf(j: Journey): Pick<Told, 'journey' | 'said' | 'heard'> {
  const rides = j.parts.filter((p): p is JourneyRide => p.type === 'ride'),
    said = saidNow(j);
  return {
    journey: journeyWords(
      j,
      rides.flatMap((r) => r.legs),
    ),
    said: said && (said === j.said ? once(said, words!.said) : words!.said(said)),
    heard: rides.flatMap((r) =>
      r.live.flatMap(({ trip, at }, n) => {
        if (!trip && !at) return [];
        const { tripId, serviceDate } = r.legs[n];
        return [{ trip: trip ? once(trip, words!.trip) : words!.trip({ tripId, serviceDate }), at: at / 1000 }];
      }),
    ),
  };
}
