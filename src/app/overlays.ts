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
import { mk } from '../dom.ts';

export type MapView = 'map' | 'satellite';
export const OVERLAY_MIN_ZOOM = 12.5;
const VIEW_KEY = defineKey<MapView>('mapView', { parse: (r) => (r === 'satellite' ? 'satellite' : 'map'), serialize: (v) => v, default: () => 'map' });
const ON_KEY = flagKey('eventsOn'), GROUP_ORDER = MAP_LAYERS.GROUPS.map((g) => g.key);

export let mapView: MapView = VIEW_KEY.get();
const S = {
  displayView: mapView, viewRequest: 0, preview: null as MapView | null, previewTimer: 0,
  satStyle: null as maplibregl.StyleSpecification | null, satLoad: null as Promise<maplibregl.StyleSpecification> | null,
  normLoad: null as Promise<void> | null, satRender: null as { controller: AbortController; ready: Promise<void> } | null,
  shown: null as { base: maplibregl.StyleSpecification; theme: Theme } | null, overlaysOn: false, syncTopics: () => {},
};
let drawn!: () => void;
export const firstView = new Promise<void>((resolve) => { drawn = resolve; });
const satClass = (on: boolean) => map.getContainer().classList.toggle('satellite-loading', on);

function loadNormal(): Promise<void> {
  if (STYLES.light) return Promise.resolve();
  const early = window.EARLY_STYLE;
  window.EARLY_STYLE = undefined;
  return (S.normLoad ||= (early || fetchStyleWithTiles(STYLE_URL)).then((style) => {
    STYLES.light = style;
    STYLES.dark = makeDarkStyle(style);
  }).catch((e: unknown) => {
    S.normLoad = null;
    throw e;
  }));
}
const loadSatellite = (): Promise<maplibregl.StyleSpecification> => (S.satLoad ||= fetchStyleWithTiles(SATELLITE_STYLE_URL)
  .then((st) => (S.satStyle = st)).catch((e: unknown) => {
    S.satLoad = null;
    throw e;
  }));

function showView() {
  root.dataset.mapView = mapView;
  showBarView(mapView === 'satellite');
  viewsBtn.classList.toggle('active', mapView === 'satellite');
  viewOptions.forEach((b) => b.setAttribute('aria-pressed', String(b.dataset.view === mapView)));
}
function wanted(): { base: maplibregl.StyleSpecification; theme: Theme } | null {
  const theme = currentTheme(), base = S.displayView === 'satellite' && S.satStyle ? S.satStyle : STYLES[theme];
  return base ? { base, theme } : null;
}
function styleNow(): maplibregl.StyleSpecification | null {
  const want = wanted();
  if (!want) return null;
  const { base, theme } = want, style = structuredClone(base);
  style.sources.platforms = { type: 'geojson', data: platformsOnMap ? PLATFORM_FC : EMPTY_FC, maxzoom: PLATFORM_MIN_ZOOM };
  style.sources.route = { type: 'geojson', data: ROUTE_FC };
  for (const o of SLOTS.list('map.overlays')) {
    try { Object.assign(style.sources, o.sources ? o.sources() : {}); } catch (e) { console.error(e); }
  }
  const route = routeLayers(theme), firstSymbol = style.layers.findIndex((l) => l.type === 'symbol');
  style.layers.splice(firstSymbol < 0 ? style.layers.length : firstSymbol, 0, ...route.below);
  style.layers.push(...SLOTS.render('map.overlays', (o) => (o.layers ? o.layers(theme) : null)).flat(), ...platformLayers(), ...route.above);
  terrainStyle(style, theme === 'dark', base === S.satStyle);
  return style;
}
function applyMapTheme(diff: boolean) {
  const want = wanted(), style = styleNow();
  if (!style) return;
  map.setStyle(style, { diff });
  S.shown = want;
}
function addMissing(): boolean {
  const want = wanted();
  if (!want || !S.shown || want.base !== S.shown.base || want.theme !== S.shown.theme) return false;
  const style = styleNow();
  if (!style) return false;
  let sources = false;
  for (const [id, source] of Object.entries(style.sources)) {
    if (!map.getSource(id)) {
      map.addSource(id, source);
      sources = true;
    }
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
  S.displayView = view;
  const want = wanted();
  if (want && (want.base !== S.shown?.base || want.theme !== S.shown.theme)) restyle();
}
function cancelSatellite() {
  S.satRender?.controller.abort();
  S.satRender = null;
  satClass(false);
}
function revealSatellite() {
  if (S.satRender) return S.satRender.ready;
  if (S.displayView === 'satellite' && S.satStyle && S.shown?.base === S.satStyle) return Promise.resolve();
  const controller = new AbortController();
  satClass(true);
  const ready = renderSatellite(map, loadSatellite, () => drawIfChanged('satellite'), controller.signal).catch((error: unknown) => {
    if (!controller.signal.aborted) drawIfChanged('map');
    throw error;
  }).finally(() => {
    if (S.satRender?.controller !== controller) return;
    S.satRender = null;
    satClass(false);
  });
  S.satRender = { controller, ready };
  return ready;
}

export function previewMapView(view: MapView | null) {
  const next = view === mapView ? null : view;
  if (next === S.preview) return;
  clearTimeout(S.previewTimer);
  if (S.preview === 'satellite') cancelSatellite();
  S.preview = next;
  if (!next) return void (!S.satRender && drawIfChanged(mapView));
  if (next === 'satellite') {
    satClass(true);
    S.previewTimer = window.setTimeout(() => void revealSatellite().catch(() => {}), 1500);
    return;
  }
  S.previewTimer = window.setTimeout(() => void loadNormal().then(() => { if (S.preview === 'map' && !S.satRender) drawIfChanged('map'); }).catch(() => {}), 65);
}
export function setMapView(view: MapView): Promise<void> {
  const request = ++S.viewRequest, before = mapView;
  clearTimeout(S.previewTimer);
  S.preview = null;
  mapView = view;
  showView();
  const staged = view === 'satellite' && document.body.classList.contains('map-bar');
  if (!staged) cancelSatellite();
  const ready = staged ? revealSatellite() : view === 'satellite' ? loadSatellite() : loadNormal();
  return ready.then(() => {
    if (request !== S.viewRequest) return;
    VIEW_KEY.set(view);
    drawIfChanged(view);
  }, (e: unknown) => {
    if (request !== S.viewRequest) return;
    mapView = before;
    showView();
    drawIfChanged(before);
    throw e;
  });
}

export function overlayGroups(): MapGroupKey[] {
  if (!S.overlaysOn || journey.dest) return [];
  const available = new Set(SLOTS.list('map.overlays').flatMap((o) => o.groups));
  return SETTINGS.mapGroups().filter((g) => available.has(g));
}
export const refreshOverlays = (): void => { SLOTS.render('map.overlays', (o) => o.update()); };
function setOverlaysOn(on: boolean): void {
  S.overlaysOn = on;
  ON_KEY.set(on);
  eventsBtn.setAttribute('aria-pressed', String(on));
  eventsBtn.classList.toggle('active', on);
  S.syncTopics();
  refreshOverlays();
}
export const restoreOverlays = (): void => (ON_KEY.get() && !S.overlaysOn ? setOverlaysOn(true) : refreshOverlays());

const rank = (o: MapOverlay) => Math.min(...o.groups.map((g) => GROUP_ORDER.indexOf(g)).filter((i) => i >= 0), GROUP_ORDER.length);
function syncButton() {
  const overlays = SLOTS.list('map.overlays').sort((a, b) => rank(a) - rank(b));
  eventsBtn.hidden = !overlays.length;
  const name = overlays.map((o, i) => (i ? o.label.toLowerCase() : o.label)).join(' and ') || 'Events and places';
  eventsBtn.querySelector('.menu-label')!.textContent = name;
  eventsBtn.setAttribute('aria-label', `Show ${name.toLowerCase()}`);
  S.syncTopics();
  layoutMenu();
}
function toggleOverlays(on: boolean) {
  setOverlaysOn(on);
  if (!on) return;
  const name = eventsBtn.querySelector('.menu-label')!.textContent!;
  if (journey.dest) return void showToast(`${name} come back when you end the journey.`);
  if (!overlayGroups().length) showToast('Nothing is switched on under “Events and places” in Settings.');
  else if (map.getZoom() < OVERLAY_MIN_ZOOM) showToast(`Zoom into a town or neighbourhood to see ${name.toLowerCase()}.`);
}

function startTopics() {
  const list = document.querySelector<HTMLElement>('#mapTopics .topic-list')!, rows: (() => void)[] = [];
  const add = (icon: Element, label: string, change: (on: boolean) => void) => {
    const row = mk('label', 'topic-row'), title = Object.assign(mk('span', null, label), { id: 'topicLabel' + list.childElementCount });
    const input = Object.assign(mk('input', 'switch'), { type: 'checkbox' });
    input.setAttribute('role', 'switch');
    input.setAttribute('aria-labelledby', title.id);
    input.addEventListener('change', () => change(input.checked));
    row.append(icon.cloneNode(true), title, input);
    list.append(row);
    return { row, title, input };
  };
  const master = add(eventsBtn.querySelector('svg')!, '', toggleOverlays);
  const sel = '#settingsPage :is([data-setting="liveVehicles"], [data-setting="stations3dMap"], [data-setting="buildings3d"], [data-layer])';
  for (const source of document.querySelectorAll<HTMLInputElement>(sel)) {
    const setting = source.closest<HTMLElement>('.set-row')!;
    const { row, input } = add(setting.querySelector('.set-ic')!, setting.querySelector('b')!.textContent!, () => source.click());
    rows.push(() => {
      row.hidden = setting.hidden || (!!source.dataset.layer && !S.overlaysOn);
      input.checked = source.checked;
    });
  }
  S.syncTopics = () => {
    master.row.hidden = eventsBtn.hidden;
    master.title.textContent = eventsBtn.querySelector('.menu-label')!.textContent;
    master.input.checked = S.overlaysOn;
    for (const update of rows) update();
  };
  SETTINGS.onChange(S.syncTopics);
}

export function startMapView() {
  onThemeChange(() => applyMapTheme(true));
  showView();
  const normal = loadNormal();
  normal.catch(() => {});
  const done = (ok: boolean) => {
    if (ok) restoreOverlays();
    else showToast('Map could not be loaded');
    startPlatforms();
    drawn();
  };
  const first = mapView !== 'satellite' ? normal : loadSatellite().then(() => {}, () => {
    if (mapView === 'satellite') {
      mapView = S.displayView = 'map';
      showView();
      showToast('The satellite view could not be loaded.');
    }
    return loadNormal();
  });
  first.then(() => {
    applyMapTheme(false);
    startPlatformsIfKept();
    map.once('idle', () => done(true));
  }).catch(() => done(false));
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
    toggleOverlays(!S.overlaysOn);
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
