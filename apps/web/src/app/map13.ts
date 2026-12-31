// What the map gets with the new look (?look=13), loaded beside its style: the ground's colours, the signs, the camera in 3D, the credit that fades.
import { load } from '../lazy.ts';
import * as levelPlaces from './levels/places.ts';
import { map } from './map.ts';
import { overlay } from './overlay.ts';
import * as camera from './map13-camera.ts';
import * as credit from './map13-credit.ts';
import * as pace from './map13-pace.ts';
let started = false;
export function start() {
  if (started) return;
  started = true;
  camera.start();
  credit.start();
  pace.start(map);
  overlay.on('idle', trees);
  levelPlaces.start(map);
}
/** Trees come last, once the map and its first houses stand. */
function trees() {
  if (!overlay.getTerrain() || !overlay.getLayer('buildings')) return;
  overlay.off('idle', trees);
  const start = (m: { start(): void }) => m.start(),
    failed = (e: unknown) => console.warn(e);
  load(import.meta.url, () => import('./map13-dug.ts'))
    .then(start)
    .catch(failed);
  load(import.meta.url, () => import('./map13-trees.ts'))
    .then(start)
    .catch(failed);
}
