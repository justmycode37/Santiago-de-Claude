import { map } from './map.ts';
import { SATELLITE_STYLE_URL, STYLES, STYLE_URL, makeDarkStyle } from '../map-style.ts';
import { fetchStyleWithTiles } from '../tilejson.ts';
import { currentTheme, onThemeChange, root, setTheme, themeChoice, themeMeta, type Theme } from '../theme.ts';
import { defineKey, flagKey } from '../store.ts';
import { eventsBtn, layoutMenu, menuBtn, setMenu, viewOptions, viewsBtn } from './menu.ts';
import { showBarView } from './map-bar.ts';
import { renderSatellite } from './satellite-reveal.ts';
import { showToast } from '../toast.ts';
import { EMPTY_FC, PLATFORM_FC, PLATFORM_MIN_ZOOM, platformLayers, platformsOnMap, startPlatforms, startPlatformsIfKept } from './platforms.ts';
import { ROUTE_FC, routeLayers } from './journey-map.ts';
import { journey } from './state.ts';
import { SETTINGS } from '../settings.ts';
import { SLOTS, type MapOverlay } from '../extensions/slots.ts';
import { MAP_LAYERS, type MapGroupKey } from '../map-layers.ts';
import { fewerTiles, terrainStyle } from './terrain.ts';

export type MapView = 'map' | 'satellite';
export const OVERLAY_MIN_ZOOM = 12.5;

const VIEW_KEY = defineKey<MapView>('mapView', {
  parse: (raw) => (raw === 'satellite' ? 'satellite' : 'map'),
  serialize: (view) => view,
  default: () => 'map',
});
const ON_KEY = flagKey('eventsOn');
const GROUP_ORDER = MAP_LAYERS.GROUPS.map((g) => g.key);

export let mapView: MapView = VIEW_KEY.get();
let displayView = mapView;
let viewRequest = 0;
let preview: MapView | null = null;
let previewTimer = 0;
let satelliteStyle: maplibregl.StyleSpecification | null = null;
let satelliteLoad: Promise<maplibregl.StyleSpecification> | null = null;
let normalLoad: Promise<void> | null = null;
let satelliteRender: { controller: AbortController; ready: Promise<void> } | null = null;
let shown: { base: maplibregl.StyleSpecification; theme: Theme } | null = null;
let overlaysOn = false;
let syncTopics = () => {};
let drawn!: () => void;

export const firstView = new Promise<void>((resolve) => { drawn = resolve; });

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
  satelliteLoad ||= fetchStyleWithTiles(SATELLITE_STYLE_URL)
    .then((st) => (satelliteStyle = st))
    .catch((e: unknown) => { satelliteLoad = null; throw e; });
  return satelliteLoad;
}

function showView() {
  root.dataset.mapView = mapView;
  showBarView(mapView === 'satellite');
  viewsBtn.classList.toggle('active', mapView === 'satellite');
  viewOptions.forEach((b) => b.setAttribute('aria-pressed', String(b.dataset.view === mapView)));
}

function wanted(): { base: maplibregl.StyleSpecification; theme: Theme } | null {
  const theme = currentTheme();
  const base = displayView === 'satellite' && satelliteStyle ? satelliteStyle : STYLES[theme];
  return base ? { base, theme } : null;
}

function styleNow(): maplibregl.StyleSpecification | null {
  const want = wanted();
  if (!want) return null;
  const { base, theme } = want;
  const style = structuredClone(base);
  style.sources.platforms = { type: 'geojson', data: platformsOnMap ? PLATFORM_FC : EMPTY_FC, maxzoom: PLATFORM_MIN_ZOOM };
  style.sources.route = { type: 'geojson', data: ROUTE_FC };
  for (const o of SLOTS.list('map.overlays')) {
    try { Object.assign(style.sources, o.sources ? o.sources() : {}); } catch (e) { console.error(e); }
  }
  const route = routeLayers(theme);
  const firstSymbol = style.layers.findIndex((l) => l.type === 'symbol');
  style.layers.splice(firstSymbol < 0 ? style.layers.length : firstSymbol, 0, ...route.below);
  style.layers.push(...SLOTS.render('map.overlays', (o) => (o.layers ? o.layers(theme) : null)).flat(), ...platformLayers(), ...route.above);
  terrainStyle(style, theme === 'dark', base === satelliteStyle);
  return style;
}

function applyMapTheme(diff: boolean) {
  const want = wanted();
  const style = styleNow();
  if (!style) return;
  map.setStyle(style, { diff });
  shown = want;
}

function addMissing(): boolean {
  const want = wanted();
  if (!want || !shown || want.base !== shown.base || want.theme !== shown.theme) return false;
  const style = styleNow();
  if (!style) return false;
  let sources = false;
  for (const [id, source] of Object.entries(style.sources)) {
    if (!map.getSource(id)) { map.addSource(id, source); sources = true; }
  }
  if (sources) fewerTiles();
  let above: string | undefined;
  for (const layer of [...style.layers].reverse()) {
    if (!map.getLayer(layer.id)) map.addLayer(layer, above);
    if (map.getLayer(layer.id)) above = layer.id;
  }
  return true;
}

export function restyle(added = false): void {
  if (added) {
    try { if (addMissing()) return; } catch (e) { console.warn(e); }
  }
  applyMapTheme(true);
}

function drawIfChanged(view: MapView) {
  displayView = view;
  const want = wanted();
  if (want && (want.base !== shown?.base || want.theme !== shown.theme)) restyle();
}

function cancelSatellite() {
  satelliteRender?.controller.abort();
  satelliteRender = null;
  map.getContainer().classList.remove('satellite-loading');
}

function revealSatellite() {
  if (satelliteRender) return satelliteRender.ready;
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
    map.getContainer().classList.add('satellite-loading');
    previewTimer = window.setTimeout(() => { revealSatellite().catch(() => {}); }, 1500);
    return;
  }
  previewTimer = window.setTimeout(() => {
    loadNormal().then(() => { if (preview === 'map' && !satelliteRender) drawIfChanged('map'); }).catch(() => {});
  }, 65);
}

export function setMapView(view: MapView): Promise<void> {
  const request = ++viewRequest, before = mapView;
  clearTimeout(previewTimer);
  preview = null;
  mapView = view;
  showView();
  const staged = view === 'satellite' && document.body.classList.contains('map-bar');
  if (!staged) cancelSatellite();
  const ready = staged ? revealSatellite() : view === 'satellite' ? loadSatellite() : loadNormal();
  return ready.then(() => {
    if (request !== viewRequest) return;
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

export function overlayGroups(): MapGroupKey[] {
  if (!overlaysOn || journey.dest) return [];
  const available = [...new Set(SLOTS.list('map.overlays').flatMap((o) => o.groups))];
  return SETTINGS.mapGroups().filter((g) => available.includes(g));
}

export function refreshOverlays(): void {
  SLOTS.render('map.overlays', (o) => o.update());
}

function setOverlaysOn(on: boolean): void {
  overlaysOn = on;
  ON_KEY.set(on);
  eventsBtn.setAttribute('aria-pressed', String(on));
  eventsBtn.classList.toggle('active', on);
  syncTopics();
  refreshOverlays();
}

export function restoreOverlays(): void {
  if (ON_KEY.get() && !overlaysOn) setOverlaysOn(true);
  else refreshOverlays();
}

const rank = (o: MapOverlay) => Math.min(...o.groups.map((g) => GROUP_ORDER.indexOf(g)).filter((i) => i >= 0), GROUP_ORDER.length);

function syncButton() {
  const overlays = SLOTS.list('map.overlays').sort((a, b) => rank(a) - rank(b));
  eventsBtn.hidden = !overlays.length;
  const name = overlays.map((o, i) => (i ? o.label.toLowerCase() : o.label)).join(' and ') || 'Events and places';
  eventsBtn.querySelector('.menu-label')!.textContent = name;
  eventsBtn.setAttribute('aria-label', `Show ${name.toLowerCase()}`);
  syncTopics();
  layoutMenu();
}

function toggleOverlays(on: boolean) {
  setOverlaysOn(on);
  if (!on) return;
  const name = eventsBtn.querySelector('.menu-label')!.textContent!;
  if (journey.dest) { showToast(`${name} come back when you end the journey.`); return; }
  if (!overlayGroups().length) showToast('Nothing is switched on under “Events and places” in Settings.');
  else if (map.getZoom() < OVERLAY_MIN_ZOOM) showToast(`Zoom into a town or neighbourhood to see ${name.toLowerCase()}.`);
}

function startTopics() {
  const list = document.querySelector<HTMLElement>('#mapTopics .topic-list')!;
  const rows: (() => void)[] = [];
  const add = (icon: Element, label: string, change: (on: boolean) => void) => {
    const row = document.createElement('label');
    row.className = 'topic-row';
    const title = document.createElement('span');
    title.id = 'topicLabel' + list.childElementCount;
    title.textContent = label;
    const input = document.createElement('input');
    input.type = 'checkbox';
    input.className = 'switch';
    input.setAttribute('role', 'switch');
    input.setAttribute('aria-labelledby', title.id);
    input.addEventListener('change', () => change(input.checked));
    row.append(icon.cloneNode(true), title, input);
    list.append(row);
    return { row, title, input };
  };
  const master = add(eventsBtn.querySelector('svg')!, '', toggleOverlays);
  const switches = document.querySelectorAll<HTMLInputElement>(
    '#settingsPage :is([data-setting="liveVehicles"], [data-setting="stations3dMap"], [data-setting="buildings3d"], [data-layer])',
  );
  for (const source of switches) {
    const setting = source.closest<HTMLElement>('.set-row')!;
    const { row, input } = add(setting.querySelector('.set-ic')!, setting.querySelector('b')!.textContent!, () => source.click());
    rows.push(() => {
      row.hidden = setting.hidden || (!!source.dataset.layer && !overlaysOn);
      input.checked = source.checked;
    });
  }
  syncTopics = () => {
    master.row.hidden = eventsBtn.hidden;
    master.title.textContent = eventsBtn.querySelector('.menu-label')!.textContent;
    master.input.checked = overlaysOn;
    for (const update of rows) update();
  };
  SETTINGS.onChange(syncTopics);
}

export function startMapView() {
  onThemeChange(() => applyMapTheme(true));
  showView();
  const normal = loadNormal();
  normal.catch(() => {});
  const first = mapView !== 'satellite' ? normal : loadSatellite().then(() => {}, () => {
    if (mapView === 'satellite') {
      mapView = displayView = 'map';
      showView();
      showToast('The satellite view could not be loaded.');
    }
    return loadNormal();
  });
  first.then(() => {
    applyMapTheme(false);
    startPlatformsIfKept();
    map.once('idle', () => { restoreOverlays(); startPlatforms(); drawn(); });
  }).catch(() => { showToast('Map could not be loaded'); startPlatforms(); drawn(); });
  themeMeta.setAttribute('content', getComputedStyle(root).getPropertyValue('--page-bg').trim());
  if (window.matchMedia as typeof matchMedia | undefined) {
    matchMedia('(prefers-color-scheme: dark)').addEventListener('change', (e) => {
      if (!themeChoice()) setTheme(e.matches ? 'dark' : 'light', false);
    });
  }
}

export function start() {
  startTopics();
  syncButton();
  eventsBtn.addEventListener('click', () => {
    toggleOverlays(!overlaysOn);
    setMenu(false);
    menuBtn.focus();
  });
  SETTINGS.onChange(refreshOverlays);
  let styled: MapOverlay[] = [];
  SLOTS.onChange('map.overlays', () => {
    syncButton();
    const now = SLOTS.list('map.overlays').filter((o) => o.sources || o.layers);
    if (now.length !== styled.length || now.some((o, i) => o !== styled[i])) {
      restyle(now.length > styled.length && styled.every((o, i) => o === now[i]));
    }
    styled = now;
    refreshOverlays();
  });
}
