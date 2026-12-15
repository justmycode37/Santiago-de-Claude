// ---------- The map's style and its two views: Normal (the plain map) or Satellite (••• › Views) ----------
// Every style the map gets (the theme, a view) is the base map with the app's own sources and layers put in: the
// route, the platforms, and what the add-ons draw on the map (their MapOverlay items, app/overlays.ts).
import { map } from './map.ts';
import { SATELLITE_STYLE_URL, STYLES, STYLE_URL, makeDarkStyle } from '../map-style.ts';
import { fetchStyleWithTiles } from '../tilejson.ts';
import { currentTheme, onThemeChange, root, setTheme, themeChoice, themeMeta, type Theme } from '../theme.ts';
import { defineKey } from '../store.ts';
import { viewOptions, viewsBtn } from './menu.ts';
import { showBarView } from './map-bar.ts';
import { renderSatellite } from './satellite-reveal.ts';
import { showToast } from '../toast.ts';
import { EMPTY_FC, PLATFORM_FC, PLATFORM_MIN_ZOOM, platformLayers, platformsOnMap, startPlatforms, startPlatformsIfKept } from './platforms.ts';
import { ROUTE_FC, routeLayers } from './journey-map.ts';
import { restoreOverlays } from './overlays.ts';
import { SLOTS } from '../extensions/slots.ts';
import { fewerTiles, terrainStyle } from './terrain.ts';

// The view is remembered on this device.
export type MapView = 'map' | 'satellite';
const VIEW_KEY = defineKey<MapView>('mapView', {
  parse: (raw) => (raw === 'satellite' ? 'satellite' : 'map'),
  serialize: (view) => view,
  default: () => 'map',
});
export let mapView: MapView = VIEW_KEY.get();
// The rendered style can differ from the selection during a preview or while loading.
let displayView = mapView;
let viewRequest = 0;
let preview: MapView | null = null;
let previewTimer = 0;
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
  root.dataset.mapView = mapView;
  showBarView(mapView === 'satellite');
  viewsBtn.classList.toggle('active', mapView === 'satellite');
  viewOptions.forEach((b) => b.setAttribute('aria-pressed', String(b.dataset.view === mapView)));
}

// Use the live map (including its route and camera) for a preview. Passing through a tab quickly
// should not rebuild a style. A late network response can only draw while its tab is still under the finger.
function drawIfChanged(view: MapView) {
  displayView = view;
  const want = wanted();
  if (want && (want.base !== shown?.base || want.theme !== shown.theme)) restyle();
}
let satelliteRender: { controller: AbortController; ready: Promise<void> } | null = null;
function cancelSatellite() {
  satelliteRender?.controller.abort();
  satelliteRender = null;
  map.getContainer().classList.remove('satellite-loading');
}
function revealSatellite() {
  if (satelliteRender) return satelliteRender.ready; // a lift during the preview joins its render
  if (displayView === 'satellite' && satelliteStyle && shown?.base === satelliteStyle) return Promise.resolve();
  const controller = new AbortController();
  map.getContainer().classList.add('satellite-loading');
  const ready = renderSatellite(map, loadSatellite, () => drawIfChanged('satellite'), controller.signal)
    .catch((error: unknown) => {
      if (!controller.signal.aborted) drawIfChanged('map');
      throw error;
    }).finally(() => {
      if (satelliteRender?.controller === controller) {
        satelliteRender = null;
        map.getContainer().classList.remove('satellite-loading');
      }
    });
  satelliteRender = { controller, ready };
  return ready;
}
export function previewMapView(view: MapView | null) {
  const next = view === mapView ? null : view;
  if (next === preview) return;
  clearTimeout(previewTimer);
  if (preview === 'satellite') cancelSatellite();
  preview = next;
  if (!next) {
    if (!satelliteRender) drawIfChanged(mapView);
    return;
  }
  if (next === 'satellite') {
    // Do not even request the style for a short pass through the tab. A release skips the delay.
    map.getContainer().classList.add('satellite-loading');
    previewTimer = window.setTimeout(() => { revealSatellite().catch(() => {}); }, 1500);
    return;
  }
  previewTimer = window.setTimeout(() => {
    loadNormal().then(() => {
      if (preview === 'map' && !satelliteRender) drawIfChanged('map');
    }).catch(() => {}); // retry on selection
  }, 65);
}

/** Switches between the plain map and the satellite view and remembers the choice once it is shown. When its
 *  style cannot be loaded, the view stays as it was (and the promise is rejected). */
export function setMapView(view: MapView): Promise<void> {
  const request = ++viewRequest;
  const before = mapView;
  clearTimeout(previewTimer);
  preview = null;
  mapView = view;
  showView();
  const staged = view === 'satellite' && document.body.classList.contains('map-bar');
  if (!staged) cancelSatellite();
  const ready = staged ? revealSatellite() : view === 'satellite' ? loadSatellite() : loadNormal();
  return ready.then(() => {
    if (request !== viewRequest) return; // rapid toggles can share a single in-flight style load
    VIEW_KEY.set(view);
    drawIfChanged(view);
  }, (e: unknown) => {
    if (request !== viewRequest) return;
    mapView = before;
    showView();
    drawIfChanged(before);
    throw e;
  });
}

/** Gives the map its style again (the add-ons' overlays came or went). `added`: only overlays were added after
 *  the others (an add-on started), so their sources and layers are put into the map's style where the whole style
 *  would have them, without setting it again (~75 ms at 4x CPU slowdown, to compare and set every layer and source). */
export function restyle(added = false): void {
  if (added) {
    try { if (addMissing()) return; } catch (e) { console.warn(e); } // (one the map refused: the whole style)
  }
  applyMapTheme(true);
}
/** The base map and theme of the style last set (null before the first): what the map shows, or soon will. */
let shown: { base: maplibregl.StyleSpecification; theme: Theme } | null = null;
/** The base map and theme the style should have now. */
function wanted(): { base: maplibregl.StyleSpecification; theme: Theme } | null {
  const theme = currentTheme();
  const base = displayView === 'satellite' && satelliteStyle ? satelliteStyle : STYLES[theme];
  return base ? { base, theme } : null;
}
/** Adds the sources and layers of the style for now that the map's style lacks (true when it could): only onto the
 *  style last set, when it is of the same base map and theme (not the plain background before the first, say). */
function addMissing(): boolean {
  const want = wanted();
  if (!want || !shown || want.base !== shown.base || want.theme !== shown.theme) return false;
  const style = styleNow();
  if (!style) return false;
  // (a source id two overlays share: the map keeps the one it has, where the whole style would take the last one's)
  let sources = false;
  for (const [id, source] of Object.entries(style.sources)) {
    if (!map.getSource(id)) { map.addSource(id, source); sources = true; }
  }
  if (sources) fewerTiles(); // (as a new style's sources get at its 'style.load', which adding one does not fire)
  // from the top down, each under the one above it in the style
  let above: string | undefined;
  for (const layer of [...style.layers].reverse()) {
    if (!map.getLayer(layer.id)) map.addLayer(layer, above);
    if (map.getLayer(layer.id)) above = layer.id;
  }
  return true;
}
function applyMapTheme(diff: boolean) {
  const want = wanted();
  const style = styleNow();
  if (!style) return;
  map.setStyle(style, { diff });
  shown = want;
}
/** The style for the theme and view of now: the base map with the route, the platforms and the overlays put in. */
function styleNow(): maplibregl.StyleSpecification | null {
  const want = wanted();
  if (!want) return null;
  const { base, theme } = want;
  const style = structuredClone(base);
  // Dots only show from zoom 17, so tiles past 17 are scaled up from 17 instead of being cut again
  style.sources.platforms = { type: 'geojson', data: platformsOnMap ? PLATFORM_FC : EMPTY_FC, maxzoom: PLATFORM_MIN_ZOOM };
  style.sources.route = { type: 'geojson', data: ROUTE_FC };
  const overlays = SLOTS.list('map.overlays');
  for (const o of overlays) {
    try { Object.assign(style.sources, o.sources ? o.sources() : {}); } catch (e) { console.error(e); }
  }
  // Place names compete with the boarding and transfer labels in the
  // overview. Keep the major cities as landmarks, restoring full contrast
  // at street scale. The rest of the map's symbol styling stays intact.
  style.state = { ...style.state, transit: { default: ROUTE_FC.features.some(f => f.properties.kind === 'overview') } };
  for (const layer of style.layers) {
    if (layer.type !== 'symbol' || !['place_city', 'place_country'].includes(layer.id)) continue;
    const original = layer.paint?.['text-opacity'] ?? 1;
    if (typeof original !== 'number') continue;
    layer.paint = { ...layer.paint, 'text-opacity': ['interpolate', ['linear'], ['zoom'],
      11, ['case', ['global-state', 'transit'], .24, original], 13, original] };
  }
  const route = routeLayers(theme);
  const firstSymbol = style.layers.findIndex((l) => l.type === 'symbol');
  style.layers.splice(firstSymbol < 0 ? style.layers.length : firstSymbol, 0, ...route.below);
  // the add-ons' layers above the base map's, below the platforms and the route (one that throws is left out)
  style.layers.push(...route.overview, ...SLOTS.render('map.overlays', (o) => (o.layers ? o.layers(theme) : null)).flat(), ...platformLayers(), ...route.above);
  terrainStyle(style, theme === 'dark', base === satelliteStyle);
  return style;
}

// The first map view has drawn (or could not be): what waits for it (the add-ons, main.ts) starts then
let drawn!: () => void;
/** Resolved once the first map view has drawn (the map's first 'idle' in its style), or the style could not load. */
export const firstView = new Promise<void>((resolve) => { drawn = resolve; });

export function start() {
  onThemeChange(() => applyMapTheme(true)); // a new theme from Settings or the system: the map's style follows
  showView();
  // The normal style, also when the map opens in satellite view (for switching to it later)
  const normal = loadNormal();
  normal.catch(() => {}); // handled below when it is the first view; else tried again when the normal view is picked
  // The map is drawn once, in the saved view: satellite (the normal view if its style cannot be loaded) or normal
  const first = mapView !== 'satellite' ? normal : loadSatellite().then(() => {}, () => {
    if (mapView === 'satellite') { // (unless Normal was picked meanwhile)
      mapView = displayView = 'map';
      showView();
      showToast('The satellite view could not be loaded.');
    }
    return loadNormal();
  });
  first.then(() => {
    applyMapTheme(false);
    // A later visit: when the service worker has the platforms' file on the device, it is read (in its worker) while the
    // first view draws, as nothing has to be downloaded for it (src/app/platforms.ts)
    startPlatformsIfKept();
    // Read the platforms' data (~470 kB; its download may have started from the <head>: src/inline/early.ts) once the
    // first map view has drawn, not while it is still loading
    // and the events and places back on if they were on last time (not before: their data would compete with the map's)
    map.once('idle', () => {
      restoreOverlays();
      startPlatforms();
      drawn();
    });
  }).catch(() => { showToast('Map could not be loaded'); startPlatforms(); drawn(); });
  themeMeta.setAttribute('content', getComputedStyle(root).getPropertyValue('--page-bg').trim());
  // Follow the system setting until the user picks a theme themselves
  if (window.matchMedia as typeof matchMedia | undefined) {
    matchMedia('(prefers-color-scheme: dark)').addEventListener('change', (e) => {
      if (!themeChoice()) setTheme(e.matches ? 'dark' : 'light', false);
    });
  }
}
