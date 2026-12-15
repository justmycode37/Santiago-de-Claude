// ---------- The map's style and its two views: Normal (the plain map) or Satellite (••• › Views) ----------
// Every style the map gets (the theme, a view) is the base map with the app's own sources and layers put in: the
// route, the platforms, and what the add-ons draw on the map (their MapOverlay items, app/overlays.ts).
import { CHECK_STYLES, map } from './map.ts';
import { SATELLITE_STYLE_URL, STYLES, STYLE_URL, makeDarkStyle } from '../map-style.ts';
import { fetchStyleWithTiles } from '../tilejson.ts';
import { OUTSIDE, withOutside } from '../map-outside.ts';
import { allInside, sidesIn } from '../map-border.ts';
import { swissOnly } from '../map-regions.ts';
import { onRegions } from '../regions.ts';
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
// The rendered style can differ from the selection during a preview or while loading: the view drawn is the one
// every style is made for (wanted()), the view selected the one the menu and the bar show and the device keeps.
let displayView = mapView;
let viewRequest = 0;
let preview: MapView | null = null;
let previewTimer = 0;
let satelliteLoad: Promise<maplibregl.StyleSpecification> | null = null;
let normalLoad: Promise<void> | null = null;
// swisstopo's two styles as they came: the plain map (STYLES, src/map-style.ts: light, and the dark one made of it)
// and the satellite view, fetched the first time it is shown (the same in light and dark: photos).
let swissNormal: maplibregl.StyleSpecification | null = null, swissSatellite: maplibregl.StyleSpecification | null = null;

// ---- the map beyond the border (src/map-outside.ts), once the app covers more than Switzerland ----
// It is in the style only from the moment the view comes within reach of the border. Until then the map has
// swisstopo's style as it came, the very one of an app that covers Switzerland alone: a view in Bern pays nothing
// for the map of Berlin (measured: 48 more layers made, sent to the workers and gone through in every frame cost a
// first view in Bern 250–400 ms at 4x CPU slowdown; docs/map-terrain.md, "One style from two tile sets"). From then on it stays in, for the visit:
// it comes into the style in place (the same sources of swisstopo's, so none of its tiles is fetched or laid out again).
/** The view has come within reach of the border in this visit. */
let beyond = false;
/** The styles with the outside map in, made when first wanted (the satellite one with the plain map it was made with). */
const WHOLE: Record<Theme, maplibregl.StyleSpecification | null> = { light: null, dark: null };
const WHOLE_SATELLITE: Record<Theme, { style: maplibregl.StyleSpecification; plain: maplibregl.StyleSpecification | null } | null> = { light: null, dark: null };
const outsideIn = () => beyond && !swissOnly();
/** The plain map's style for a theme. */
function plainStyle(theme: Theme): maplibregl.StyleSpecification | null {
  if (!outsideIn() || !swissNormal) return STYLES[theme];
  WHOLE.light ??= withOutside(swissNormal);
  return theme === 'light' ? WHOLE.light : (WHOLE.dark ??= makeDarkStyle(WHOLE.light));
}
/** The satellite view's style for a theme: beyond the photos the plain map of the theme shows (src/map-outside.ts). */
function satelliteStyle(theme: Theme): maplibregl.StyleSpecification | null {
  if (!swissSatellite || !outsideIn()) return swissSatellite;
  const plain = plainStyle(theme), had = WHOLE_SATELLITE[theme];
  if (had && had.plain === plain) return had.style;
  const style = withOutside(swissSatellite, plain);
  WHOLE_SATELLITE[theme] = { style, plain };
  return style;
}
// ---- whose map it is: the credit line under the map ----
// It names the sources of what the view shows, of those the style has (plainStyle() and satelliteStyle() above):
// swisstopo where the view has a tile of its data (its base map, and in the satellite view its photos, which are
// shown in those same tiles), the outside source where it is in the style and the view has ground beyond that data.
// So a view of Bern names swisstopo, one of Konstanz both, one of Berlin the outside source alone. Both base maps are
// made of OpenStreetMap's data, which is named with either. A view of Switzerland gets the line index.html has.
const SWISS_CREDIT = '© <a translate="no" href="https://www.swisstopo.admin.ch/" target="_blank" rel="noopener noreferrer">swisstopo</a>';
const OSM_CREDIT = '© <a translate="no" href="https://www.openstreetmap.org/copyright" target="_blank" rel="noopener noreferrer">OpenStreetMap</a>';
/** Which of the two base maps the view shows (the style without the outside map: swisstopo's, whatever the view). */
function basesInView(): { swiss: boolean; outside: boolean } {
  if (!outsideIn()) return { swiss: true, outside: false };
  const b = map.getBounds();
  const { inside, beyond: outside } = sidesIn(b.getWest(), b.getSouth(), b.getEast(), b.getNorth());
  return { swiss: inside || !outside, outside };
}
let credited = '', creditedAt = 0;
/** The credit line for the style and the view of now. `now`: looked at whenever asked (else five times a second,
 *  while the map moves). */
function credit(now = true) {
  const t = performance.now();
  if (!now && t - creditedAt < 200) return;
  creditedAt = t;
  const { swiss, outside } = basesInView();
  const text = [swiss ? SWISS_CREDIT : '', OSM_CREDIT, outside ? OUTSIDE.credit : ''].filter(Boolean).join(' · ');
  if (text === credited) return;
  credited = text;
  document.querySelectorAll('.map-attrib').forEach((el) => { if (el.innerHTML !== text) el.innerHTML = text; });
}
/** Whether the view, and half as much again on every side, has a tile in it that is not whole inside swisstopo's data. */
function nearBorder(): boolean {
  const b = map.getBounds(), w = b.getWest(), s = b.getSouth(), e = b.getEast(), n = b.getNorth();
  const dx = (e - w) / 2, dy = (n - s) / 2;
  return !allInside(w - dx, s - dy, e + dx, n + dy, map.getZoom());
}
let reached = 0;
/** The view has moved (or the regions have changed): the outside map comes into the style when it is within reach.
 *  True when that set the map's style. */
function reach(now = false): boolean {
  if (beyond || swissOnly()) return false;
  // (ten times a second while the map moves, and at the end of the move)
  const t = performance.now();
  if (!now && t - reached < 100) return false;
  reached = t;
  if (!nearBorder()) return false;
  beyond = true;
  credit();
  if (!shown) return false;
  join();
  return true;
}
/** The outside map comes into the style that is shown. That style with it is the same style with a source and
 *  layers more (src/map-outside.ts leaves swisstopo's as they are), so they are put in where they belong, as an
 *  add-on's are (addMissing()). Setting the whole style would have MapLibre write out the style it has and compare
 *  the two, every layer and the platforms' data: measured, 410–590 ms of one frame of the pan that brings the border
 *  near, at 4x CPU slowdown (docs/map-terrain.md, "One style from two tile sets"). The whole style all the same when the layers do not end up in its
 *  order, or the map refuses one. */
function join() {
  const want = wanted();
  if (want && shown && want.theme === shown.theme && !styleLoading()) {
    try {
      const style = addMissing(true);
      if (style && sameOrder(style)) { shown = want; return; }
    } catch (e) { console.warn(e); }
  }
  applyMapTheme(true);
  fewerTiles(); // (as addMissing() does, for the source that came)
}
/** Whether the map has the style's layers, in its order (among those that others put on the map themselves: the
 *  buildings, the tilted map's parts, the add-ons' own). */
function sameOrder(style: maplibregl.StyleSpecification): boolean {
  const ids = new Set(style.layers.map((l) => l.id));
  const has = map.getLayersOrder().filter((id) => ids.has(id));
  return has.length === style.layers.length && style.layers.every((l, i) => l.id === has[i]);
}
/** The normal view's style (light, and the dark variant made of it): the first time the one on its way since the
 *  <head> (EARLY_STYLE), else fetched; tried again on the next call when it fails. */
function loadNormal(): Promise<void> {
  if (STYLES.light) return Promise.resolve();
  const early = window.EARLY_STYLE;
  window.EARLY_STYLE = undefined;
  normalLoad ||= (early || fetchStyleWithTiles(STYLE_URL)).then((style) => {
    swissNormal = style;
    STYLES.light = style;
    STYLES.dark = makeDarkStyle(style);
    // (the satellite view was shown first, without the plain map beyond its photos: with it now)
    if (shown?.photos && outsideIn()) applyMapTheme(true);
  }).catch((e: unknown) => { normalLoad = null; throw e; });
  return normalLoad;
}
function loadSatellite(): Promise<maplibregl.StyleSpecification> {
  // the same tile addresses as the normal view's base map (tilejson.ts): switching view reuses its tiles
  satelliteLoad ||= fetchStyleWithTiles(SATELLITE_STYLE_URL)
    .then((st) => { swissSatellite = st; return st; })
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
  if (displayView === 'satellite' && shown?.photos) return Promise.resolve();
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
  if (added && !styleLoading()) {
    try { if (addMissing()) return; } catch (e) { console.warn(e); } // (one the map refused: the whole style)
  }
  applyMapTheme(true);
}
/** Whether the style last set is still to be loaded. MapLibre loads a style that is set whole in the next frame
 *  (its Style.loadJSON waits for one), and a frame can be long while a first view loads or a tilted one draws. Until
 *  then nothing can be added to that style and no style can be compared with it ("Style is not done loading": seen
 *  once in a tilted Konstanz, from addMissing(), as an add-on's overlay came in that frame), so what is wanted then
 *  is set whole in its place, which loads in the same next frame. */
const styleLoading = () => own().style?._loaded === false;
/** MapLibre's map with its style, for what the map's own calls do not pass on (the app pins MapLibre's version). */
type OwnStyle = {
  _loaded?: boolean;
  addSource(id: string, source: maplibregl.SourceSpecification, options?: { validate?: boolean }): void;
  addLayer(layer: maplibregl.LayerSpecification, before?: string, options?: { validate?: boolean }): void;
};
const own = () => map as unknown as { style?: OwnStyle; _update(style?: boolean): void };
/** The base map and theme of the style last set (null before the first): what the map shows, or soon will. */
let shown: Wanted | null = null;
type Wanted = { base: maplibregl.StyleSpecification; theme: Theme; photos: boolean };
/** The base map and theme the style should have now, for the view drawn (`photos`: the base map is the satellite
 *  view's; until its style has come, the plain map), with the outside map in once the view has come near the border. */
function wanted(): Wanted | null {
  const theme = currentTheme();
  const photos = (displayView === 'satellite' && satelliteStyle(theme)) || null;
  const base = photos || plainStyle(theme);
  return base ? { base, theme, photos: !!photos } : null;
}
/** Adds the sources and layers of the style for now that the map's style lacks (the style, when it could): only
 *  onto the style last set, when it is of the same base map and theme (not the plain background before the first,
 *  say); `joining`: or of the base map that is the one shown with the outside map in (join()). */
function addMissing(joining = false): maplibregl.StyleSpecification | null {
  const want = wanted();
  if (!want || !shown || (want.base !== shown.base && !joining) || want.theme !== shown.theme) return null;
  const style = styleNow();
  const m = own(), into = m.style;
  if (!style || !into) return null;
  // Through the style itself: map.addLayer() and map.addSource() check what they get against the style's rules also
  // where the map was told not to (validateStyle, map.ts: a release), 5–7 ms a layer at 4x CPU slowdown.
  const check = { validate: CHECK_STYLES };
  // (a source id two overlays share: the map keeps the one it has, where the whole style would take the last one's)
  let sources = false;
  for (const [id, source] of Object.entries(style.sources)) {
    if (!map.getSource(id)) { into.addSource(id, source, check); sources = true; }
  }
  if (sources) fewerTiles(); // (as a new style's sources get at its 'style.load', which adding one does not fire)
  // from the top down, each under the one above it in the style
  let above: string | undefined;
  for (const layer of [...style.layers].reverse()) {
    if (!map.getLayer(layer.id)) into.addLayer(layer, above, check);
    if (map.getLayer(layer.id)) above = layer.id;
  }
  // The one thing the style with the outside map in changes in a layer the map has: the satellite view's ground,
  // which beyond the photos is the plain map's land, not the grey the photos lie on (src/map-outside.ts).
  const ground = joining && style.layers.find((l) => l.type === 'background');
  if (ground) {
    for (const [name, value] of Object.entries(ground.paint ?? {})) map.setPaintProperty(ground.id, name as Parameters<typeof map.setPaintProperty>[1], value, check);
  }
  m._update(true); // (as map.addLayer() does: the style has changed, a frame is due)
  return style;
}
function applyMapTheme(diff: boolean) {
  const want = wanted();
  const style = styleNow();
  if (!style) return;
  // (nothing to compare with yet: MapLibre would say so in the console and then set it whole itself)
  map.setStyle(style, { diff: diff && !styleLoading() });
  shown = want;
}
/** The style for the theme and view of now: the base map with the route, the platforms and the overlays put in. */
function styleNow(): maplibregl.StyleSpecification | null {
  const want = wanted();
  if (!want) return null;
  const { base, theme, photos } = want;
  const style = structuredClone(base);
  // Dots only show from zoom 17, so tiles past 17 are scaled up from 17 instead of being cut again
  style.sources.platforms = { type: 'geojson', data: platformsOnMap ? PLATFORM_FC : EMPTY_FC, maxzoom: PLATFORM_MIN_ZOOM };
  style.sources.route = { type: 'geojson', data: ROUTE_FC };
  const overlays = SLOTS.list('map.overlays');
  for (const o of overlays) {
    try { Object.assign(style.sources, o.sources ? o.sources() : {}); } catch (e) { console.error(e); }
  }
  const route = routeLayers(theme);
  const firstSymbol = style.layers.findIndex((l) => l.type === 'symbol');
  style.layers.splice(firstSymbol < 0 ? style.layers.length : firstSymbol, 0, ...route.below);
  // the add-ons' layers above the base map's, below the platforms and the route (one that throws is left out)
  style.layers.push(...SLOTS.render('map.overlays', (o) => (o.layers ? o.layers(theme) : null)).flat(), ...platformLayers(), ...route.above);
  terrainStyle(style, theme === 'dark', photos);
  return style;
}

// The first map view has drawn (or could not be): what waits for it (the add-ons, main.ts) starts then
let drawn!: () => void;
/** Resolved once the first map view has drawn (the map's first 'idle' in its style), or the style could not load. */
export const firstView = new Promise<void>((resolve) => { drawn = resolve; });

export function start() {
  onThemeChange(() => applyMapTheme(true)); // a new theme from Settings or the system: the map's style follows
  // the engine names more regions than the page started with (or fewer): the map beyond the border may come where
  // the view is (or goes)
  onRegions(() => { const set = reach(true); credit(); if (shown && !set) applyMapTheme(true); });
  map.on('move', () => { reach(); credit(false); });
  map.on('moveend', () => { reach(true); credit(); });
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
    reach(true); // (a first view at the border or beyond it starts with the outside map in)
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
