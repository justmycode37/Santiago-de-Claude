// Where the map opens: where the user was last time (kept by app/location.ts, to about 10 m), else in Bern. For the
// map (src/app/map.ts) and for the <head>'s early script, which fetches that view's first tiles before the map's code
// has downloaded (src/inline/early.ts). Nothing of the page here, so the early script stays small.

/** Switzerland, roughly: a remembered place outside it is not used. */
export const CH_BOUNDS: [LngLat, LngLat] = [[5.7, 45.6], [10.7, 48.0]];
/** Where the map opens without a remembered place (Bern), and at which zoom. */
export const FALLBACK: LngLat = [7.4474, 46.9480];
export const FALLBACK_ZOOM = 13;
/** The zoom the map opens at on a remembered place. */
export const SAVED_ZOOM = 15;

/** A remembered place as it is read back (JSON): a point in Switzerland, or null. */
export function cleanLocation(v: unknown): LngLat | null {
  return Array.isArray(v) && v.length === 2 && v.every(Number.isFinite)
    && v[0] >= CH_BOUNDS[0][0] && v[0] <= CH_BOUNDS[1][0] && v[1] >= CH_BOUNDS[0][1] && v[1] <= CH_BOUNDS[1][1] ? v as LngLat : null;
}
