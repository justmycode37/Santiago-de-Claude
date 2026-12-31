// What the map gets with the new look (?look=13), loaded beside its style: the ground's colours, the signs, the camera in 3D, the credit that fades.
import * as levelPlaces from './levels/places.ts';
import { map } from './map.ts';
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
  levelPlaces.start(map);
}
