// The new look's camera (?look=13): the map lies tilted wherever it is near enough, flat with 3D off (engine/rust/crates/map/src/touch.rs).
import { flagKey } from '../store.ts';
import { FOLLOWS, LIES, map } from './map.ts';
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
  if (map.moves || (map.follows && map.follows !== FOLLOWS.away)) return; // (along with somebody it lies as chosen by itself)
  if (Math.abs(map.pitch - map.lies(map.zoom)) > 1) map.go({ pitch: LIES }, ms);
};
export function set3D(on: boolean) {
  setFlat(!on);
  map.tilt(on);
  settle(500);
}
export function start() {
  map.hear('tilted', (on) => setFlat(!on));
  map.tilt(!flat);
  map.hear('rests', () => setTimeout(settle));
}
