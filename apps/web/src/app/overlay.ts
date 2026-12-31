// MapLibre, on a clear surface between the engine's ground and its signs: only for what is not drawn in Rust yet (bridges, trees, landmarks, vehicles,
// levels). It has the engine's camera and nobody else asks it anything. It goes with the last of them (docs/map-3d-plan.md).
import * as maplibregl from 'maplibre-gl';
import { mk } from '../dom.ts';
import type { MapEngine } from '../map-engine/map-engine.ts';

declare const __CHECK_STYLES__: boolean | undefined;
export const overlayBox = Object.assign(mk('div'), { id: 'mapOverlay' });
overlayBox.setAttribute('aria-hidden', 'true');
overlayBox.style.cssText = 'position:absolute;inset:0;pointer-events:none';
maplibregl.setWorkerCount(Math.min(3, Math.max(1, (navigator.hardwareConcurrency || 4) - 1)));
/** Smooth edges; on a dense screen only where the device has the strength for it. */
const isStrong = ((n: Navigator & { deviceMemory?: number }) =>
  (devicePixelRatio || 1) < 2 || ((n.deviceMemory ?? 8) > 4 && (n.hardwareConcurrency ?? 4) >= 4))(navigator);
export let overlay: maplibregl.Map;
const BASE = 'base_v1.0.0';
/** The tiles that rails and roofs are read from. */
export const overlayStyle = (): maplibregl.StyleSpecification => ({
  version: 8,
  sources: {
    [BASE]: {
      type: 'vector',
      tiles: ['https://vectortiles.geo.admin.ch/tiles/ch.swisstopo.base.vt/v1.0.0/{z}/{x}/{y}.pbf'],
      minzoom: 0,
      maxzoom: 14,
      bounds: [3.57, 44.18, 13.66, 48.88],
    },
  },
  layers: [
    {
      id: 'transport-query',
      type: 'line',
      source: BASE,
      'source-layer': 'transportation',
      paint: { 'line-opacity': 0 },
    },
  ],
});
export const transportSource = (): string | null => (overlay.getSource(BASE) ? BASE : null);

/** Puts it on the map, whose camera it has from then on. (`overlayBox` is in the page) */
export function layOver(map: MapEngine): void {
  overlay = new maplibregl.Map({
    container: overlayBox,
    pixelRatio: Math.min(devicePixelRatio || 1, 2),
    style: { version: 8, sources: {}, layers: [] },
    center: map.center,
    zoom: map.zoom,
    minZoom: 0,
    maxZoom: 22,
    maxPitch: 85,
    interactive: false,
    attributionControl: false,
    zoomLevelsToOverscale: undefined, // the tiles end at zoom 14: cutting them for 15 and on reads the whole tile again for each piece
    canvasContextAttributes: { antialias: isStrong },
    bearingSnap: 0,
    fadeDuration: 120,
    refreshExpiredTiles: false,
    validateStyle: typeof __CHECK_STYLES__ === 'boolean' && __CHECK_STYLES__,
  });
  // (both have the camera turn about the same height, or what stands on the land would swim over it)
  overlay.setCenterClampedToGround(false);
  overlay.setTransformCameraUpdate(() => ({ elevation: map.elevation }));
  let isLed = false;
  const lie = () => {
    const { center, zoom, bearing, pitch, room: padding } = map;
    return { center, zoom, bearing, pitch, padding };
  };
  // One movement from the first finger to the last glide: it hears of one start and one end.
  const follow = () => {
    isLed = true;
    overlay.easeTo({ ...lie(), duration: 1e7, easing: () => 1, easeId: 'engine', essential: true });
    overlay.redraw(); // (now: in its own next frame it would trail the ground)
  };
  const end = () => {
    if (isLed) overlay.stop();
    else overlay.jumpTo(lie());
    isLed = false;
  };
  map.hear('moves', follow);
  map.hear('rests', end);
  map.hear('resized', () => overlay.resize());
  map.once('whole', () => overlay.triggerRepaint());
}
