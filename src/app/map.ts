import * as maplibregl from 'maplibre-gl';
import { root } from '../theme.ts';
import { jsonKey } from '../store.ts';
import { LAST_LOCATION } from '../storage-names.ts';
import { FALLBACK, FALLBACK_ZOOM, SAVED_ZOOM, cleanLocation } from '../map-start.ts';
import { mapLimits, metaRegions, onRegions, swissOnly } from '../regions.ts';
import { KANTE } from '../engine.ts';
import { dayNumber, holidaysKnown, readHolidays, useHolidays } from '../holidays.ts';
import { nowMs } from '../now.ts';
import { answerBaseTiles, baseRequests } from '../map-tiles.ts';
import { OUTSIDE_SOURCE } from '../map-outside-source.ts';
import { twistStarts, type FingerVector, type Twist } from '../pinch-twist.ts';
// ---------- Map ----------
// Where the user was last time: the map opens there straight away (and loads those tiles) instead of in Bern
// and then jumping once GPS answers. Only kept on this device.
// (app/location.ts keeps it, to about 10 m; the <head> reads it too, for the first tiles: src/map-start.ts)
export const LAST_LOCATION_KEY = jsonKey<LngLat | null>(LAST_LOCATION, {
  clean: cleanLocation,
  default: () => null,
});
const SAVED_LOC = LAST_LOCATION_KEY.get();
/** The map opened on the app's default view (Bern), not where you were last: no place of yours. */
export const openedOnFallback = !SAVED_LOC;

// Performance on phones. Safari reports few cores, so MapLibre would decode every vector tile on a single
// worker thread; swisstopo tiles are large (up to ~220 KB each in cities), so panning waits on that one
// thread. Use three, as MapLibre's own cap for Safari allows.
const IS_WEBKIT_MOBILE = /iP(hone|ad|od)/.test(navigator.userAgent)
  || (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1);
const IS_SAFARI = IS_WEBKIT_MOBILE || /^((?!chrome|chromium|android|edg).)*safari/i.test(navigator.userAgent);
if (IS_SAFARI) maplibregl.setWorkerCount(3);

/** true in a build that is not a release (scripts/build.mts). */
declare const __CHECK_STYLES__: boolean | undefined;
/** MapLibre checks the styles, layers and filters the app gives it against the style spec: only in a build that is not
 *  a release (npm run dev), where a mistake should show. In a release the check only costs time. */
export const CHECK_STYLES = typeof __CHECK_STYLES__ === 'boolean' && __CHECK_STYLES__;
// The base maps' tiles that are asked for through the app (src/map-tiles.ts): before the map asks for any
answerBaseTiles(maplibregl.addProtocol);
const sourcesOf = new Map<string, { id: string; outside: boolean }[]>();
/**
 * The sources of the style the map has now that draw tile layer `kind` ("transportation", "building"): swisstopo's
 * (its name differs between the normal and the satellite style), then the base map's outside Switzerland when the
 * app covers more (src/map-outside.ts). What reads the base map's tiles asks each: at a place only one of them has
 * anything, but for roads and land in the tiles on the border, where the outside source has both sides
 * (src/map-tiles.ts inSwissData() tells which side a place is on).
 */
export function baseSources(kind: string): { id: string; outside: boolean }[] {
  const known = sourcesOf.get(kind);
  if (known) return known;
  if (!sourcesOf.size) map.once('styledata', () => sourcesOf.clear()); // (until the style changes)
  const out: { id: string; outside: boolean }[] = [];
  sourcesOf.set(kind, out);
  // (by the layers, not getStyle(), which copies the whole style)
  for (const id of map.getLayersOrder()) {
    const l = map.getLayer(id);
    if (l?.sourceLayer === kind && !out.some((s) => s.id === l.source)) {
      out.push({ id: l.source, outside: l.source === OUTSIDE_SOURCE });
    }
  }
  return out.sort((a, b) => +a.outside - +b.outside);
}

// The engine's holidays (GetHolidays) for src/holidays.ts: asked once its meta lists them ("holidays"), the days
// from a year ago to two years ahead (some 100 kB); asked again at the next meta when the call failed. Until
// they have come a place's holiday hours are not said (src/holidays.ts).
let holidaysAsked = false;
function loadHolidays() {
  if (holidaysAsked || holidaysKnown() || !KANTE.has('holidays')) return;
  holidaysAsked = true;
  const today = dayNumber(new Date(nowMs()));
  KANTE.holidays(today - 366, today + 731).then((h) => useHolidays(readHolidays(h)), () => { holidaysAsked = false; });
}
// The regions the engine covers are its meta's (src/regions.ts): handed in each time it answers. Until the first
// answer the map opens with those of the last visit (src/regions.ts).
KANTE.onMeta(metaRegions);
KANTE.onMeta(loadHolidays);
const LIMITS = mapLimits();
export const map = new maplibregl.Map({
  container: 'map',
  // iPhones have 3× screens: drawing the map at 2× is about half the pixels per frame and looks the same
  pixelRatio: Math.min(window.devicePixelRatio || 1, 2),
  // Plain background until the swisstopo style (light or dark) is ready
  style: { version: 8, sources: {}, layers: [{ id: 'bg', type: 'background', paint: { 'background-color': getComputedStyle(root).getPropertyValue('--page-bg').trim() } }] },
  center: SAVED_LOC || FALLBACK,
  zoom: SAVED_LOC ? SAVED_ZOOM : FALLBACK_ZOOM,
  minZoom: LIMITS.minZoom,
  maxZoom: 20,
  maxBounds: LIMITS.maxBounds,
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
  validateStyle: CHECK_STYLES,
  // While the app covers more than Switzerland: swisstopo's tiles on the border and beyond go through the app
  // (src/map-tiles.ts); those inside, and everything while it covers Switzerland alone, as they are
  transformRequest: baseRequests(() => !swissOnly()),
});
map.keyboard.disableRotation();
// The engine names its regions after the map is made (a first visit knows only the default): the map's limits follow
onRegions(() => {
  const { maxBounds, minZoom } = mapLimits();
  map.setMaxBounds(maxBounds);
  map.setMinZoom(minZoom);
});
// Two fingers turn the map only on purpose (src/pinch-twist.ts): MapLibre's own test, which a pinch to zoom passes,
// is replaced on its handler (a private part: maplibre-gl is pinned to one version in package.json; should the part
// be gone, MapLibre's own test stays). Settings can switch turning off altogether (setTwoFingerTurn()).
type RotateHandler = { _startVector?: FingerVector; _isBelowThreshold?: (v: FingerVector) => boolean; _twist?: Twist };
const rotateHandler = (map.touchZoomRotate as unknown as { _touchRotate?: RotateHandler })._touchRotate;
if (rotateHandler && typeof rotateHandler._isBelowThreshold === 'function') {
  rotateHandler._isBelowThreshold = function (this: RotateHandler, v: FingerVector) {
    if (!this._startVector) return true;
    if (!this._twist || this._twist.start !== this._startVector) this._twist = { start: this._startVector, zoomed: false }; // a new gesture
    return !twistStarts(this._twist, v);
  };
}
/** Settings › "Turn the map with two fingers". */
export function setTwoFingerTurn(on: boolean) {
  if (on) map.touchZoomRotate.enableRotation();
  else map.touchZoomRotate.disableRotation();
}
/** The map's padding back to none, the view left as it is. A fit or a move with padding leaves it on the map
 *  (docs/development.md): once the journey or the line's vehicles it made room for have gone, moves that place
 *  something by the middle of the whole map (a stop's board, a trip's destination) must not be put off by it. */
export function dropPadding() {
  const p = map.getPadding();
  if (!p.top && !p.bottom && !p.left && !p.right) return;
  const c = map.getContainer();
  // (the place now in the middle of the whole map becomes its centre: nothing moves)
  map.jumpTo({ center: map.unproject([c.clientWidth / 2, c.clientHeight / 2]), padding: { top: 0, bottom: 0, left: 0, right: 0 } });
}
