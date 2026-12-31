// Which stations have levels to choose from, and the first look whether the map is at one: only then the rest is loaded (index.ts).
import type { Map as MapLibre } from 'maplibre-gl';
import { distM } from '../../geo.ts';
import { load } from '../../lazy.ts';
import { scenePacket } from '../../rules-door.ts';
import type { Place } from './matching.ts';

/** `standing`: metres from the middle of the map to the station whose levels are there, `other`: to one that is ready.
 *  @returns whether the one there is to be made ready, whether the one that is there stays, and whether the other takes its place */
export const near = (at: { zoom: number; standing?: number; other?: number }) =>
  scenePacket<{ asks: boolean; stays: boolean; comes: boolean }>(131, { near: at }).result;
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
    if (isAsking || Date.now() < next || !near({ zoom: map.getZoom() }).asks) return;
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
