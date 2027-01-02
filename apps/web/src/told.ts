// The engine's messages in the words that the shared rules read and keep (docs/shared-logic.md#following-live).
import type { Journey, RideLeg, Trip, Vehicle, Walk } from './kante-api.ts';
import { load } from './lazy.ts';

let words: typeof import('./trip-words.ts') | undefined;
/** Before the first journey is laid out. The engine's answers need the same files. */
export const loadWords = async () => void (words ??= await load(import.meta.url, () => import('./trip-words.ts')));
export const hasWords = () => !!words;
export const journeyWords = (j: Journey) => words!.journey(j),
  tripWords = (trip: Trip) => words!.trip(trip),
  walkWords = (walk: Walk) => words!.walk(walk),
  rideWords = (ride: RideLeg) => words!.ride(ride),
  readVehicle = (vehicle: string): Vehicle => words!.readVehicle(vehicle),
  readWords = (journey: string): Journey => words!.read(journey),
  readRide = (ride: string): RideLeg => words!.readRide(ride);
