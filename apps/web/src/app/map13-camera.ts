// The new look's camera (?look=13): the map lies tilted wherever it is near enough. For the app's code `pitch: 0` is "how the map lies", as on the iPhone:
// flat with 3D off, else as map13-tilt.ts has it. Who follows a trip has the camera for itself (follow-cam.ts).
import { LngLat, type CameraOptions } from 'maplibre-gl';
import type { Ll } from '../geo.ts';
import { flagKey } from '../store.ts';
import { followCamOn, onDoubleTap, toggleMapTilt } from './follow-cam.ts';
import { map } from './map.ts';
import * as TURN from './map13-turn.ts';
import { USUAL, asideOf, chosenFrom, pitchAt, roomFor } from './map13-tilt.ts';
const FLAT_KEY = flagKey('look-flat'),
  listeners: (() => void)[] = [];
let flat = FLAT_KEY.get(),
  chosen = USUAL;
export const in3D = () => !flat;
export const on3D = (fn: () => void) => void listeners.push(fn);
const lies = (zoom: number) => (flat ? 0 : pitchAt(zoom, chosen)),
  calm = () => matchMedia('(prefers-reduced-motion: reduce)').matches;
function setFlat(v: boolean) {
  if (flat === v) return;
  flat = v;
  FLAT_KEY.set(v);
  listeners.forEach((fn) => fn());
}
const settle = (ms = 350) => {
  if (map.isMoving() || followCamOn()) return;
  const to = lies(map.getZoom());
  if (Math.abs(map.getPitch() - to) > 1)
    map.easeTo({ pitch: to, duration: calm() ? 0 : ms }, { lies: true, vehicleFollow: true }); // (who follows a vehicle takes any other movement for somebody else's, and ends)
};
export function set3D(on: boolean) {
  chosen = USUAL;
  setFlat(!on);
  settle(500);
}
export function start() {
  // (following a vehicle never lets the map rest, so `settle` has no turn: its own movements tilt it as well)
  const own = (o: CameraOptions, data?: { lies?: boolean; vehicleFollow?: boolean }) =>
    (o?.pitch !== 0 && !(data?.vehicleFollow && o.pitch === undefined)) || followCamOn() || data?.lies
      ? o
      : { ...o, pitch: lies(o.zoom ?? map.getZoom()) };
  for (const k of ['easeTo', 'flyTo', 'jumpTo'] as const) {
    const go = map[k].bind(map) as (o: CameraOptions, data?: unknown) => typeof map;
    (map as unknown as Record<string, unknown>)[k] = (o: CameraOptions, data?: object) => go(own(o, data), data);
  }
  // (all of a box is to be seen on the tilted map too: MapLibre works its zoom out for a flat one)
  const camera = map.cameraForBounds.bind(map);
  map.cameraForBounds = (bounds, options) => {
    const to = camera(bounds, options);
    if (!to?.zoom || flat || (options?.pitch ?? 0) !== 0) return to;
    const { clientWidth: w, clientHeight: h } = map.getContainer(),
      focal = h / 2 / Math.tan((map.getVerticalFieldOfView() * Math.PI) / 360);
    const zoom = Math.max(map.getMinZoom(), to.zoom + roomFor(w * 0.4, h * 0.3, lies(to.zoom), focal)),
      middle = camera(bounds, { ...options, padding: 0, offset: [0, 0] })?.center;
    // (what a sheet or the column covers is so many px: from further off that is more of the land, and the middle has to go as much further aside)
    return {
      ...to,
      zoom,
      ...(middle &&
        to.center && {
          center: asideOf(
            LngLat.convert(middle).toArray() as Ll,
            LngLat.convert(to.center).toArray() as Ll,
            2 ** (to.zoom - zoom),
          ),
        }),
    };
  };
  // (MapLibre's own would ask its inner camera, which knows neither this zoom nor how the map lies)
  map.fitBounds = (bounds, options = {}, data) => {
    const to = map.cameraForBounds(bounds, options),
      { padding: _, absolutePadding: __, maxZoom: ___, offset: ____, ...rest } = options;
    return !to ? map : options.linear ? map.easeTo({ ...rest, ...to }, data) : map.flyTo({ ...rest, ...to }, data);
  };
  map.touchPitch.disable = () => {}; // (following a trip turns it on and off again: here it is always on)
  map.keyboard.enableRotation(); // (Shift and the arrows turn and tilt it, as two fingers do)
  TURN.start(map, calm);
  map.on('pitchend', (e) => {
    if (!(e as { originalEvent?: Event }).originalEvent || followCamOn()) return;
    const left = chosenFrom(map.getPitch(), map.getZoom());
    chosen = left ?? USUAL;
    setFlat(left === null);
  });
  map.on('moveend', () => setTimeout(settle));
  // (from far away the map lies flat in 3D too: there a double tap goes nearer)
  onDoubleTap({
    tilts: () => followCamOn() || pitchAt(map.getZoom(), USUAL) > 1,
    tilt: () => (followCamOn() ? toggleMapTilt() : set3D(flat)),
  });
  map.jumpTo({ pitch: 0 });
}
