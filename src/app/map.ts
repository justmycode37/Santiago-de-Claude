// MapLibre map instance, saved starting viewport, rotation gesture guard, and padding helpers.
import * as maplibregl from 'maplibre-gl';
import { root } from '../theme.ts';
import { jsonKey } from '../store.ts';
import { LAST_LOCATION } from '../storage-names.ts';
import { CH_BOUNDS, FALLBACK, FALLBACK_ZOOM, SAVED_ZOOM, cleanLocation } from '../map-style.ts';
import { twistStarts, type FingerVector, type Twist } from '../pinch-twist.ts';
export { CH_BOUNDS };

export const LAST_LOCATION_KEY = jsonKey<LngLat | null>(LAST_LOCATION, { clean: cleanLocation, default: () => null });
const SAVED_LOC = LAST_LOCATION_KEY.get();
export const openedOnFallback = !SAVED_LOC;

const IS_WEBKIT_MOBILE = /iP(hone|ad|od)/.test(navigator.userAgent) || (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1);
if (IS_WEBKIT_MOBILE || /^((?!chrome|chromium|android|edg).)*safari/i.test(navigator.userAgent)) maplibregl.setWorkerCount(3);

declare const __CHECK_STYLES__: boolean | undefined;
export const CHECK_STYLES = typeof __CHECK_STYLES__ === 'boolean' && __CHECK_STYLES__;

export const map = new maplibregl.Map({
  container: 'map',
  pixelRatio: Math.min(window.devicePixelRatio || 1, 2),
  style: { version: 8, sources: {}, layers: [{ id: 'bg', type: 'background', paint: { 'background-color': getComputedStyle(root).getPropertyValue('--page-bg').trim() } }] },
  center: SAVED_LOC || FALLBACK,
  zoom: SAVED_LOC ? SAVED_ZOOM : FALLBACK_ZOOM,
  minZoom: 6,
  maxZoom: 20,
  maxBounds: [[4.5, 44.9], [12.2, 48.6]],
  attributionControl: false,
  dragRotate: false,
  pitchWithRotate: false,
  touchPitch: false,
  maxPitch: 60,
  bearingSnap: 0,
  fadeDuration: 120,
  refreshExpiredTiles: false,
  validateStyle: CHECK_STYLES,
});
map.keyboard.disableRotation();

type RotateHandler = { _startVector?: FingerVector; _isBelowThreshold?: (v: FingerVector) => boolean; _twist?: Twist };
const rotateHandler = (map.touchZoomRotate as unknown as { _touchRotate?: RotateHandler })._touchRotate;
if (rotateHandler && typeof rotateHandler._isBelowThreshold === 'function') {
  rotateHandler._isBelowThreshold = function (this: RotateHandler, v: FingerVector) {
    if (!this._startVector) return true;
    if (!this._twist || this._twist.start !== this._startVector) this._twist = { start: this._startVector, zoomed: false };
    return !twistStarts(this._twist, v);
  };
}

export function setTwoFingerTurn(on: boolean) {
  if (on) map.touchZoomRotate.enableRotation();
  else map.touchZoomRotate.disableRotation();
}

export function dropPadding() {
  const p = map.getPadding();
  if (!p.top && !p.bottom && !p.left && !p.right) return;
  const c = map.getContainer();
  map.jumpTo({ center: map.unproject([c.clientWidth / 2, c.clientHeight / 2]), padding: { top: 0, bottom: 0, left: 0, right: 0 } });
}

export function transportSource(): string | null {
  for (const id of map.getLayersOrder()) {
    const l = map.getLayer(id);
    if (l?.sourceLayer === 'transportation') return l.source;
  }
  return null;
}
