// The new look's camera (?look=13): the map lies tilted wherever it is near enough. For the app's code `pitch: 0` is "how the map lies", as on the iPhone:
// flat with 3D off, else as map13-tilt.ts has it. Who follows a trip has the camera for itself (follow-cam.ts).
import type { CameraOptions } from 'maplibre-gl';
import { flagKey } from '../store.ts';
import { followCamOn } from './follow-cam.ts';
import { map } from './map.ts';
import { USUAL, chosenFrom, pitchAt, roomFor } from './map13-tilt.ts';
const FLAT_KEY = flagKey('look-flat'), listeners: (() => void)[] = [];
let flat = FLAT_KEY.get(), chosen = USUAL;
export const in3D = () => !flat;
export const on3D = (fn: () => void) => void listeners.push(fn);
const lies = (zoom: number) => (flat ? 0 : pitchAt(zoom, chosen)), calm = () => matchMedia('(prefers-reduced-motion: reduce)').matches;
function setFlat(v: boolean) {
  if (flat === v) return;
  flat = v;
  FLAT_KEY.set(v);
  listeners.forEach((fn) => fn());
}
const settle = (ms = 350) => {
  if (map.isMoving() || followCamOn()) return;
  const to = lies(map.getZoom());
  if (Math.abs(map.getPitch() - to) > 1) map.easeTo({ pitch: to, duration: calm() ? 0 : ms }, { lies: true });
};
export function set3D(on: boolean) {
  chosen = USUAL;
  setFlat(!on);
  settle(500);
}
export function start() {
  const own = (o: CameraOptions, data: unknown) => o?.pitch !== 0 || followCamOn() || (data as { lies?: boolean } | undefined)?.lies ? o : { ...o, pitch: lies(o.zoom ?? map.getZoom()) };
  for (const k of ['easeTo', 'flyTo', 'jumpTo'] as const) {
    const go = map[k].bind(map) as (o: CameraOptions, data?: unknown) => typeof map;
    (map as unknown as Record<string, unknown>)[k] = (o: CameraOptions, data?: unknown) => go(own(o, data), data);
  }
  // (all of a box is to be seen on the tilted map too: MapLibre works its zoom out for a flat one)
  const camera = map.cameraForBounds.bind(map);
  map.cameraForBounds = (bounds, options) => {
    const to = camera(bounds, options);
    if (!to?.zoom || flat || (options?.pitch ?? 0) !== 0) return to;
    const { clientWidth: w, clientHeight: h } = map.getContainer(), focal = h / 2 / Math.tan((map.getVerticalFieldOfView() * Math.PI) / 360);
    return { ...to, zoom: Math.max(map.getMinZoom(), to.zoom + roomFor(w * 0.4, h * 0.3, lies(to.zoom), focal)) };
  };
  map.touchPitch.disable = () => {}; // (following a trip turns it on and off again: here it is always on)
  map.on('pitchend', (e) => {
    if (!(e as { originalEvent?: Event }).originalEvent || followCamOn()) return;
    const left = chosenFrom(map.getPitch(), map.getZoom());
    chosen = left ?? USUAL;
    setFlat(left === null);
  });
  map.on('moveend', () => setTimeout(settle));
  map.jumpTo({ pitch: 0 });
}
