import type { JourneyDest, JourneyVia, SharedJourney } from './shared-journey.ts';

// Only fresh directory results allow sending coordinates. Reading them back does not restore permission.
const points = new WeakSet<LngLat>();
export function publicPoint([lon, lat]: LngLat): LngLat {
  const point: LngLat = [lon, lat];
  points.add(point);
  Object.freeze(point);
  return point;
}
export const publicRoute = (from: LngLat, to: LngLat, via: { lngLat: LngLat }[] = []) =>
  points.has(from) && points.has(to) && via.every((v) => points.has(v.lngLat));

// An incoming link can ask by station ID alone. Even an old link's coordinates stay private.
// Keep this permission on the original route only, out of bookmarks and browser history.
const links = new WeakMap<JourneyDest, SharedJourney>();
export const incomingLink = (trip: SharedJourney) => void links.set(trip.to, trip);
export function linkedStation(from: LngLat, to: JourneyDest, via: JourneyVia | null) {
  const trip = links.get(to);
  if (!trip || trip.from.lngLat !== from || (trip.via ?? null) !== via) return;
  if (!trip.from.kanteId?.startsWith('st:') || !to.kanteId?.startsWith('st:')) return;
  for (let v = via; v; v = v.next ?? null) if (!v.kanteId?.startsWith('st:')) return;
  return trip.from.kanteId;
}
