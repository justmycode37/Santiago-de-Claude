// ---------- Buildings in 3D outside Switzerland (docs/map-terrain.md, "Satellite, terrain and buildings") ----------
// swissBUILDINGS3D (buildings.ts) ends at the border of Switzerland and Liechtenstein. Beyond it the base map's own
// buildings stand up on the tilted map (src/map-outside.ts: the outside source's `building` layer), as high as its
// tiles say (OpenMapTiles' render_height: OpenStreetMap's height, else its storeys, else a default): MapLibre's own
// fill-extrusion, so plain blocks with flat tops in the tones of the Swiss buildings, not real roofs. The same switch
// (Settings › Map and display › Buildings in 3D), from the same zoom and tilt; they fade in with the tilt (a block's
// height cannot follow it without its tiles being made again).
//
// A tile on the border has no buildings of the outside source inside Switzerland (src/map-tiles.ts), so no building
// stands twice.
import type * as maplibregl from 'maplibre-gl';
import { map } from './map.ts';
import { overDraped, ramp } from './terrain.ts';
import { LAYER as SWISS_BUILDINGS } from './buildings.ts';
import { OUTSIDE_SOURCE } from '../map-outside-source.ts';
import { currentTheme } from '../theme.ts';
import { SETTINGS } from '../settings.ts';

export const LAYER = 'buildings-outside';
/** As buildings.ts: from this zoom (fully half a level later), not up to FLAT degrees of tilt, fully at RISEN. */
const MIN_ZOOM = 15, FLAT = 3, RISEN = 16;
/** Between the Swiss buildings' walls and roofs (buildings.ts LOOKS): MapLibre lights the faces itself. */
const COLOR = { light: '#ece9e4', dark: '#3b404d' } as const;

const layer = (): maplibregl.FillExtrusionLayerSpecification => ({
  id: LAYER, type: 'fill-extrusion', source: OUTSIDE_SOURCE, 'source-layer': 'building', minzoom: MIN_ZOOM - 0.5,
  // (a building drawn as its parts is in the tiles a second time as its outline: not that one)
  filter: ['!=', ['get', 'hide_3d'], true],
  layout: { visibility: 'none' },
  paint: {
    'fill-extrusion-color': COLOR[currentTheme()],
    'fill-extrusion-height': ['coalesce', ['get', 'render_height'], 0],
    'fill-extrusion-base': ['coalesce', ['get', 'render_min_height'], 0],
    'fill-extrusion-opacity': 0,
    'fill-extrusion-opacity-transition': { duration: 0, delay: 0 },
  },
});

/** How much of them shows: with the tilt and the zoom. */
const risen = () => (SETTINGS.prefs().buildings3d ? ramp(map.getPitch(), FLAT, RISEN) * ramp(map.getZoom(), MIN_ZOOM - 0.5, MIN_ZOOM + 0.5) : 0);
let shown = -1;
/** The layer is in the frames only while it shows (as buildings.ts), and as see-through as the tilt has it. */
function sync() {
  try {
    if (!map.getLayer(LAYER)) return;
    // (in steps: at 1 MapLibre draws them straight to the screen, in between through a picture of them)
    const now = Math.round(risen() * 20) / 20;
    if (now === shown) return;
    shown = now;
    map.setLayoutProperty(LAYER, 'visibility', now > 0 ? 'visible' : 'none', { validate: false });
    if (now > 0) map.setPaintProperty(LAYER, 'fill-extrusion-opacity', now, { validate: false });
  } catch (e) { /* the style is still on its way: its 'styledata' comes */ }
}
/** Under the Swiss buildings' layer (so under the glass stations and the names too), over the map and the route. */
function addLayer() {
  try {
    if (!map.getSource(OUTSIDE_SOURCE) || !map.getSource('route')) return; // (Switzerland alone: no outside source, no layer)
    if (!map.getLayer(LAYER)) {
      map.addLayer(layer(), map.getLayer(SWISS_BUILDINGS) ? SWISS_BUILDINGS : overDraped(LAYER));
      shown = -1;
    }
    sync();
  } catch (e) { /* the style is still on its way: its 'styledata' comes */ }
}

export function start() {
  map.on('styledata', addLayer);
  map.on('pitch', sync);
  map.on('zoom', sync);
  SETTINGS.onChange((patch) => { if ('buildings3d' in patch) sync(); });
  addLayer();
}
