// Where the map opens: where the user was last time (kept by app/location.ts, to about 10 m; anywhere the app covers:
// someone in Berlin or Vienna starts there), else in Bern. For the
// map (src/app/map.ts) and for the <head>'s early script, which fetches that view's first tiles before the map's code
// has downloaded (src/inline/early.ts). Nothing of the page here, so the early script stays small.
import { inCoverage } from './regions.ts';

/** Where the map opens without a remembered place (Bern), and at which zoom. */
export const FALLBACK: LngLat = [7.4474, 46.9480];
export const FALLBACK_ZOOM = 13;
/** The zoom the map opens at on a remembered place. */
export const SAVED_ZOOM = 15;

/** A remembered place as it is read back (JSON): a point in the area the app covers (src/regions.ts inCoverage()), or null. */
export function cleanLocation(v: unknown): LngLat | null {
  return Array.isArray(v) && v.length === 2 && v.every(Number.isFinite) && inCoverage(v as LngLat) ? v as LngLat : null;
}
