import * as maplibregl from 'maplibre-gl';
import { root } from '../theme.ts';
import { jsonKey } from '../store.ts';
import { LAST_LOCATION } from '../storage-names.ts';
// ---------- Map ----------
export const CH_BOUNDS: [LngLat, LngLat] = [[5.7, 45.6], [10.7, 48.0]];
const FALLBACK: LngLat = [7.4474, 46.9480]; // Bern
// Where the user was last time: the map opens there straight away (and loads those tiles) instead of in Bern
// and then jumping once GPS answers. Only kept on this device.
// (app/location.ts keeps it, to about 10 m)
export const LAST_LOCATION_KEY = jsonKey<LngLat | null>(LAST_LOCATION, {
  clean: (v) => (Array.isArray(v) && v.length === 2 && v.every(Number.isFinite)
    && v[0] >= CH_BOUNDS[0][0] && v[0] <= CH_BOUNDS[1][0] && v[1] >= CH_BOUNDS[0][1] && v[1] <= CH_BOUNDS[1][1] ? v as LngLat : null),
  default: () => null,
});
const SAVED_LOC = LAST_LOCATION_KEY.get();

// Performance on phones. Safari reports few cores, so MapLibre would decode every vector tile on a single
// worker thread; swisstopo tiles are large (up to ~220 KB each in cities), so panning waits on that one
// thread. Use three, as MapLibre's own cap for Safari allows.
const IS_WEBKIT_MOBILE = /iP(hone|ad|od)/.test(navigator.userAgent)
  || (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1);
const IS_SAFARI = IS_WEBKIT_MOBILE || /^((?!chrome|chromium|android|edg).)*safari/i.test(navigator.userAgent);
if (IS_SAFARI) maplibregl.setWorkerCount(3);

/** true in a build that is not a release (scripts/build.mts). */
declare const __CHECK_STYLES__: boolean | undefined;
export const map = new maplibregl.Map({
  container: 'map',
  // iPhones have 3× screens: drawing the map at 2× is about half the pixels per frame and looks the same
  pixelRatio: Math.min(window.devicePixelRatio || 1, 2),
  // Plain background until the swisstopo style (light or dark) is ready
  style: { version: 8, sources: {}, layers: [{ id: 'bg', type: 'background', paint: { 'background-color': getComputedStyle(root).getPropertyValue('--page-bg').trim() } }] },
  center: SAVED_LOC || FALLBACK,
  zoom: SAVED_LOC ? 15 : 13,
  minZoom: 6,
  maxZoom: 20,
  maxBounds: [[4.5, 44.9], [12.2, 48.6]],
  attributionControl: false,
  dragRotate: false,
  pitchWithRotate: false,
  touchPitch: false,
  maxPitch: 60,
  bearingSnap: 0, // Keep the chosen heading even when a gesture ends close to north.
  fadeDuration: 120,
  refreshExpiredTiles: false,
  // The styles are swisstopo's with the app's own layers put in (app/map-view.ts), the same at every load: checking
  // each one against the style spec costs ~80 ms of the first view at 4x CPU slowdown and again at every theme switch.
  // (Checked, a style with a mistake would not load at all; unchecked, MapLibre draws what it can of it.) Still
  // checked in a build that is not a release (npm run dev), so a mistake in a layer shows while working on it.
  validateStyle: typeof __CHECK_STYLES__ === 'boolean' && __CHECK_STYLES__,
});
map.keyboard.disableRotation();
