// ---------- The map's style and its two views: Normal (the plain map) or Satellite (••• › Views) ----------
// Every style the map gets (the theme, a view) is the base map with the app's own sources and layers put in: the
// route, the platforms, and what the add-ons draw on the map (their MapOverlay items, app/overlays.ts).
import { map } from './map.ts';
import { SATELLITE_STYLE_URL, STYLES, STYLE_URL, makeDarkStyle } from '../map-style.ts';
import { fetchStyleWithTiles } from '../tilejson.ts';
import { currentTheme, onThemeChange, root, setTheme, themeMeta } from '../theme.ts';
import { viewOptions, viewsBtn } from './menu.ts';
import { showToast } from '../toast.ts';
import { EMPTY_FC, PLATFORM_FC, PLATFORM_MIN_ZOOM, platformLayers, platformsOnMap, startPlatforms } from './platforms.ts';
import { stationZoom, stationPitch, stationLayers } from './route-stations.ts';
import { ROUTE_FC, routeLayers } from './journey-map.ts';
import { restoreOverlays } from './overlays.ts';
import { SLOTS } from '../extensions/slots.ts';

// The view is remembered on this device.
export type MapView = 'map' | 'satellite';
const VIEW_KEY = 'mapView';
export let mapView: MapView = (() => {
  try { return localStorage.getItem(VIEW_KEY) === 'satellite' ? 'satellite' : 'map'; } catch (e) { return 'map'; }
})();
// The satellite style is the same in light and dark (photos); fetched the first time it is shown
let satelliteStyle: maplibregl.StyleSpecification | null = null;
let satelliteLoad: Promise<maplibregl.StyleSpecification> | null = null;
let normalLoad: Promise<void> | null = null;
/** The normal view's style (light, and the dark variant made of it): the first time the one on its way since the
 *  <head> (EARLY_STYLE), else fetched; tried again on the next call when it fails. */
function loadNormal(): Promise<void> {
  if (STYLES.light) return Promise.resolve();
  const early = window.EARLY_STYLE;
  window.EARLY_STYLE = undefined;
  normalLoad ||= (early || fetchStyleWithTiles(STYLE_URL)).then((style) => {
    STYLES.light = style;
    STYLES.dark = makeDarkStyle(style);
  }).catch((e: unknown) => { normalLoad = null; throw e; });
  return normalLoad;
}
function loadSatellite(): Promise<maplibregl.StyleSpecification> {
  // the same tile addresses as the normal view's base map (tilejson.ts): switching view reuses its tiles
  satelliteLoad ||= fetchStyleWithTiles(SATELLITE_STYLE_URL)
    .then((st) => (satelliteStyle = st))
    .catch((e: unknown) => { satelliteLoad = null; throw e; }); // try again on the next tap
  return satelliteLoad;
}
function showView() {
  viewsBtn.classList.toggle('active', mapView === 'satellite');
  viewOptions.forEach((b) => b.setAttribute('aria-pressed', String(b.dataset.view === mapView)));
}
/** Switches between the plain map and the satellite view and remembers the choice once it is shown. When its
 *  style cannot be loaded, the view stays as it was (and the promise is rejected). */
export function setMapView(view: MapView): Promise<void> {
  const before = mapView;
  mapView = view;
  showView();
  return (view === 'satellite' ? loadSatellite() : loadNormal()).then(() => {
    if (mapView !== view) return; // another view was picked meanwhile
    try { localStorage.setItem(VIEW_KEY, view); } catch (e) {}
    restyle();
  }, (e: unknown) => {
    if (mapView === view) { mapView = before; showView(); }
    throw e;
  });
}

const stationFilters = new Map<string, { flat: maplibregl.FilterSpecification; tilted: maplibregl.FilterSpecification }>();
let pitched = false;
function updateStationPitch() {
  const next = map.getPitch() >= stationPitch;
  if (next === pitched || !map.getLayer('station-route-ribbon')) return;
  pitched = next;
  for (const [id, filters] of stationFilters) map.setFilter(id, next ? filters.tilted : filters.flat);
  map.setLayoutProperty('station-route-ribbon', 'visibility', next ? 'visible' : 'none');
}

/** Gives the map its style again (the add-ons' overlays came or went). */
export const restyle = (): void => applyMapTheme(true);
function applyMapTheme(diff: boolean) {
  const theme = currentTheme();
  const base = mapView === 'satellite' && satelliteStyle ? satelliteStyle : STYLES[theme];
  if (!base) return;
  const style = structuredClone(base);
  // Dots only show from zoom 17, so tiles past 17 are scaled up from 17 instead of being cut again
  style.sources.platforms = { type: 'geojson', data: platformsOnMap ? PLATFORM_FC : EMPTY_FC, maxzoom: PLATFORM_MIN_ZOOM };
  style.sources.route = { type: 'geojson', data: ROUTE_FC, maxzoom: 19, tolerance: .15 };
  const overlays = SLOTS.list('map.overlays');
  for (const o of overlays) {
    try { Object.assign(style.sources, o.sources ? o.sources() : {}); } catch (e) { console.error(e); }
  }
  const route = routeLayers(theme);
  const station = mapView === 'map' ? stationLayers(theme) : [];
  stationFilters.clear();
  pitched = map.getPitch() >= stationPitch;
  if (station.length) {
    for (const layer of [...route.below, ...route.above]) {
      if (!('filter' in layer) || !layer.filter || !/^route-(walk|depth)/.test(layer.id)) continue;
      const flat = layer.filter;
      const tilted: maplibregl.FilterSpecification = ['all', flat as maplibregl.ExpressionSpecification,
        ['any', ['!', ['has', 'indoorRibbon']], ['<', ['zoom'], stationZoom]]];
      stationFilters.set(layer.id, { flat, tilted });
      layer.filter = pitched ? tilted : flat;
    }
    station[0].layout = { visibility: pitched ? 'visible' : 'none' };
  }
  const firstSymbol = style.layers.findIndex((l) => l.type === 'symbol');
  style.layers.splice(firstSymbol < 0 ? style.layers.length : firstSymbol, 0, ...station, ...route.below);
  // the add-ons' layers above the base map's, below the platforms and the route (one that throws is left out)
  style.layers.push(...SLOTS.render('map.overlays', (o) => (o.layers ? o.layers(theme) : null)).flat(), ...platformLayers(theme), ...route.above);
  map.setStyle(style, { diff });
}


/** What this part of the page does when it starts (main.ts calls it, in the order the parts start). */
export function start() {
  map.on('pitch', updateStationPitch);
  onThemeChange(() => applyMapTheme(true)); // a new theme from Settings or the system: the map's style follows
  showView();
  // The normal style, also when the map opens in satellite view (for switching to it later)
  const normal = loadNormal();
  normal.catch(() => {}); // handled below when it is the first view; else tried again when the normal view is picked
  // The map is drawn once, in the saved view: satellite (the normal view if its style cannot be loaded) or normal
  const first = mapView !== 'satellite' ? normal : loadSatellite().then(() => {}, () => {
    if (mapView === 'satellite') { // (unless Normal was picked meanwhile)
      mapView = 'map';
      showView();
      showToast('The satellite view could not be loaded.');
    }
    return loadNormal();
  });
  first.then(() => {
    applyMapTheme(false);
    // Start the 2 MB platform data once the first map view has drawn, not while it is still loading
    // and the events and places back on if they were on last time (not before: their data would compete with the map's)
    map.once('idle', () => {
      restoreOverlays();
      startPlatforms();
    });
  }).catch(() => { showToast('Map could not be loaded'); startPlatforms(); });
  themeMeta.setAttribute('content', getComputedStyle(root).getPropertyValue('--page-bg').trim());
  // Follow the system setting until the user picks a theme themselves
  if (window.matchMedia as typeof matchMedia | undefined) {
    matchMedia('(prefers-color-scheme: dark)').addEventListener('change', (e) => {
      let saved = null;
      try { saved = localStorage.getItem('theme'); } catch (err) {}
      if (!saved) setTheme(e.matches ? 'dark' : 'light', false);
    });
  }
}
