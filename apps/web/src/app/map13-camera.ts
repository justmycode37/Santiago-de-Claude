// The new look's camera (?look=13): the map lies tilted wherever it is near enough. For the app's code `pitch: 0` is "how the map lies", as on the iPhone:
// flat with 3D off, else as the engine has it (engine/rust/crates/map/src/touch.rs). Who follows a trip has the camera for itself (follow-cam.ts).
import type { CameraOptions } from 'maplibre-gl';
import { flagKey } from '../store.ts';
import { followCamOn } from './follow-cam.ts';
import { engine, map, onTilted } from './map.ts';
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
  if (map.isMoving() || followCamOn()) return;
  const to = engine.lies(map.getZoom());
  if (Math.abs(map.getPitch() - to) > 1) map.easeTo({ pitch: NaN, duration: ms }, { vehicleFollow: true }); // (who follows a vehicle takes any other movement for somebody else's, and ends)
};
export function set3D(on: boolean) {
  setFlat(!on);
  engine.tilt(on);
  settle(500);
}
export function start() {
  // (NaN: as the engine was told that it lies, at the zoom it goes to; it fits a box to that by itself)
  // (following a vehicle never lets the map rest, so `settle` has no turn: its own movements tilt it as well)
  const own = <T extends CameraOptions>(o: T, data?: { vehicleFollow?: boolean }): T =>
    followCamOn() || !(o?.pitch === 0 || (data?.vehicleFollow && o.pitch === undefined)) ? o : { ...o, pitch: NaN };
  for (const k of ['easeTo', 'flyTo', 'jumpTo'] as const) {
    const go = map[k].bind(map) as (o: CameraOptions, data?: unknown) => typeof map;
    (map as unknown as Record<string, unknown>)[k] = (o: CameraOptions, data?: object) => go(own(o, data), data);
  }
  const fit = map.fitBounds.bind(map);
  map.fitBounds = (bounds, options = {}, data) => fit(bounds, own(options, data), data);
  map.keyboard.enableRotation(); // (Shift and the arrows turn and tilt it, as two fingers do)
  onTilted((on) => !followCamOn() && setFlat(!on));
  engine.tilt(!flat);
  map.on('moveend', () => setTimeout(settle));
  map.jumpTo({ pitch: 0 });
}
