// Which stations have levels to choose from, and the first look whether the map is at one: only then the rest is loaded (index.ts).
import type { Map as MapLibre } from 'maplibre-gl';
import { distM } from '../../geo.ts';
import { load } from '../../lazy.ts';
import type { Place } from './matching.ts';

/** From which zoom a station's levels are fetched, are there, and are not any more. */
export const ZOOM = { asks: 15.5, comes: 16, goes: 15.7 };
/** Metres beside a station within which it is looked for. */
const ROOM = 120,
  AGAIN_MS = 10_000;
let asked: Promise<Place[]> | null = null,
  known: Place[] = [];
/** By name. */
export function stations(): Promise<Place[]> {
  asked ??= fetch(new URL('stations3d/places.json', document.baseURI))
    .then((r) =>
      r.ok ? (r.json() as Promise<Place[]>) : Promise.reject(new Error(`stations3d/places.json: ${r.status}`)),
    )
    .then((all) => (known = all))
    .catch((e: unknown) => {
      asked = null;
      throw e;
    });
  return asked;
}
/** The one a place is at, of those that are known already. */
export function nearest(p: LngLat): string | null {
  let best: string | null = null,
    least = 1;
  for (const [key, , lng, lat, reach] of known) {
    // (a degree of latitude, before the exact way)
    if (Math.abs(lat - p[1]) > 0.02) continue;
    const d = distM(p, [lng, lat]) / (reach + ROOM);
    if (d < least) [best, least] = [key, d];
  }
  return best;
}
const all = () => load(import.meta.url, () => import('./index.ts'));
/** Waits, once the map has come to rest, for one of them. */
export function start(map: MapLibre) {
  let isAsking = false,
    next = 0;
  const look = async () => {
    if (isAsking || map.getZoom() < ZOOM.asks || Date.now() < next) return;
    isAsking = true;
    try {
      if (!known.length) await stations();
      const c = map.getCenter();
      if (!nearest([c.lng, c.lat])) return;
      const { start } = await all();
      map.off('idle', look);
      start();
    } catch (e) {
      // (without a connection: a little later again)
      next = Date.now() + AGAIN_MS;
      console.warn(e);
    } finally {
      isAsking = false;
    }
  };
  map.on('idle', look);
}
/** Shows a station on the map, with its levels to choose from. */
export const showStation = async (key: string) => {
  const m = await all();
  m.start();
  await m.goTo(key);
};
