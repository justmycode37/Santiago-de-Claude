// MapLibre map instance, saved starting viewport, rotation gesture guard, and padding helpers.
import * as maplibregl from 'maplibre-gl';
import { currentTheme } from '../theme.ts';
import { FALLBACK, FALLBACK_ZOOM, SAVED_ZOOM } from '../map-style.ts';
import { lookIs13 } from '../shell/look.ts';
import { mountGround } from '../map-engine/production.ts';
import { CH_BOUNDS, LAST_LOCATION_KEY } from './geo-core.ts';
import { registerMap } from './app-bridge.ts';
export { CH_BOUNDS, LAST_LOCATION_KEY };

const SAVED_LOC = LAST_LOCATION_KEY.get();
export const openedOnFallback = !SAVED_LOC;
const IS_WEBKIT_MOBILE =
  /iP(hone|ad|od)/.test(navigator.userAgent) || (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1);
// MapLibre reads its tiles in one worker, but for Safari's three; a processor is left for the page
if (IS_WEBKIT_MOBILE || /^((?!chrome|chromium|android|edg).)*safari/i.test(navigator.userAgent))
  maplibregl.setWorkerCount(3);
else maplibregl.setWorkerCount(Math.min(3, Math.max(1, (navigator.hardwareConcurrency || 4) - 1)));
declare const __CHECK_STYLES__: boolean | undefined;
export const CHECK_STYLES = typeof __CHECK_STYLES__ === 'boolean' && __CHECK_STYLES__;
export const MAP_BOUNDS: [LngLat, LngLat] = [
  [4.5, 44.9],
  [12.2, 48.6],
];

/** Smooth edges for the houses and vehicles of the new look; on a dense screen only where the device has the strength for it. */
const smoothEdges = () =>
  ((n: Navigator & { deviceMemory?: number }) =>
    (window.devicePixelRatio || 1) < 2 || ((n.deviceMemory ?? 8) > 4 && (n.hardwareConcurrency ?? 4) >= 4))(navigator);
/** The new look is seen in 3D: two fingers, or the right mouse button, tilt it as well (src/app/map13-camera.ts). */
const look13 = lookIs13();
export const map = new maplibregl.Map({
  container: 'map',
  pixelRatio: Math.min(window.devicePixelRatio || 1, 2),
  style: {
    version: 8,
    sources: {},
    layers: [],
  },
  center: SAVED_LOC || FALLBACK,
  zoom: SAVED_LOC ? SAVED_ZOOM : FALLBACK_ZOOM,
  minZoom: 6,
  maxZoom: 20,
  zoomLevelsToOverscale: undefined, // the tiles end at zoom 14: cutting them for 15 and on reads the whole tile again for each piece
  attributionControl: false,
  dragRotate: false,
  dragPan: false,
  touchPitch: false,
  touchZoomRotate: false,
  scrollZoom: false,
  doubleClickZoom: false,
  maxPitch: 60,
  ...(look13 && { canvasContextAttributes: { antialias: smoothEdges() } }),
  bearingSnap: 0,
  fadeDuration: 120,
  refreshExpiredTiles: false,
  validateStyle: CHECK_STYLES,
});
map.keyboard.disableRotation();
registerMap(map);
(window as unknown as { map?: maplibregl.Map }).map = map;

export const { engine, setTwoFingerTurn, onTilted, onFailed, follow, letGo } = mountGround(map, currentTheme());
(window as unknown as { mapEngine?: typeof engine }).mapEngine = engine;
export function dropPadding() {
  const p = map.getPadding();
  if (!p.top && !p.bottom && !p.left && !p.right) return;
  const c = map.getContainer();
  map.jumpTo({
    center: map.unproject([c.clientWidth / 2, c.clientHeight / 2]),
    padding: { top: 0, bottom: 0, left: 0, right: 0 },
  });
}
export const transportSource = (): string | null =>
  map
    .getLayersOrder()
    .map((id) => map.getLayer(id))
    .find((l) => l?.sourceLayer === 'transportation')?.source ?? null;
