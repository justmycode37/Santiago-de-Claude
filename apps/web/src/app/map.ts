// The one map of the app: where it opens, and what a hand may do with it (docs/map-engine.md).
import { currentTheme } from '../theme.ts';
import { FALLBACK, FALLBACK_ZOOM, SAVED_ZOOM } from '../map-style.ts';
import { mk } from '../dom.ts';
import { lookIs13 } from '../shell/look.ts';
import { box, keys } from '../map-engine/hands.ts';
import { MapEngine, NO_ROOM } from '../map-engine/map-engine.ts';
import { CH_BOUNDS, LAST_LOCATION_KEY } from './geo-core.ts';
import { registerMap } from './app-bridge.ts';
import { KANTE } from '../engine.ts';
import { loadWords } from '../told.ts';
export {
  FOLLOWS,
  LIES,
  MOST_ZOOM,
  LEAST_ZOOM,
  NO_ROOM,
  type Point,
  type Room,
  type Said,
  type To,
} from '../map-engine/map-engine.ts';
export { CH_BOUNDS, LAST_LOCATION_KEY };

const SAVED_LOC = LAST_LOCATION_KEY.get(),
  [lon, lat] = SAVED_LOC || FALLBACK;
export const openedOnFallback = !SAVED_LOC;

/** (cards lie beside the face, or a press on one would be the map's) */
export const mapBox = document.getElementById('map')!;
const face = mk('div', 'map-face');
/** The tracks of the country are kept with the build's own files. */
declare const __RAILS_DIR__: string | undefined;
const own = (name: string) =>
  typeof __RAILS_DIR__ === 'string' ? name.replace(/^rails(?=\/)/, __RAILS_DIR__) : name;
face.tabIndex = 0;
face.setAttribute('role', 'region');
face.setAttribute('aria-label', 'Map');
mapBox.prepend(face);
export const map = new MapEngine(face, {
  ...MapEngine.files(),
  style: currentTheme(),
  view: [lon, lat, SAVED_LOC ? SAVED_ZOOM : FALLBACK_ZOOM, 0, 0],
  input: true,
  own,
  // (who reads one of them, for its card, needs the words)
  vehicles: async (question) => (await loadWords(), KANTE.vehiclesOf(question)),
});
keys(map, lookIs13());
box(map);
registerMap(map);
(window as unknown as { map?: MapEngine }).map = map;

export const setTwoFingerTurn = (on: boolean) => map.update('viewport', JSON.stringify([null, on]));
/** Nothing lies over the map any more, and the picture stays where it is. */
export function dropRoom() {
  if (Object.values(map.room).some(Boolean)) map.cover(NO_ROOM);
}
