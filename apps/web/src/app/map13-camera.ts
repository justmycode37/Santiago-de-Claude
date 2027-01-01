// The new look's camera (?look=13): the map lies tilted wherever it is near enough, flat with 3D off (engine/rust/crates/map/src/touch.rs). Who follows
// a trip has the camera for itself (follow-cam.ts).
import { flagKey } from '../store.ts';
import { followCamOn } from './follow-cam.ts';
import { LIES, SETTLES, map } from './map.ts';
const FLAT_KEY = flagKey('look-flat'),
  listeners: (() => void)[] = [];
let flat = FLAT_KEY.get();
export const in3D = () => !flat;
export const on3D = (fn: () => void) => void listeners.push(fn);
function setFlat(v: boolean) {
  if (flat === v) return;
  flat = v;
  FLAT_KEY.set(v);
  listeners.forEach((fn) => fn());
}
const settle = (ms = 350) => {
  if (map.moves || followCamOn()) return;
  if (Math.abs(map.pitch - map.lies(map.zoom)) > 1) map.go({ pitch: LIES }, ms, SETTLES);
};
export function set3D(on: boolean) {
  setFlat(!on);
  map.tilt(on);
  settle(500);
}
export function start() {
  map.hear('tilted', (on) => !followCamOn() && setFlat(!on));
  map.tilt(!flat);
  map.hear('rests', () => setTimeout(settle));
}
