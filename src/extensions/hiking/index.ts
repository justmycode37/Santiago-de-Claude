// ---- The hiking add-on: Switzerland's signed hiking routes (SchweizMobil's "Wanderland", through swisstopo's
//      geo.admin.ch API) and hikes imported from GPX files, on a sheet over the map. A hike's card shows its trail on
//      the map with its start and end, its length, climb and walking time and its height profile, and plans the
//      journey to its start. The trail stays on the map through that journey, to walk once you are there.
//      docs/hiking.md ----
import * as maplibregl from 'maplibre-gl';
import { mk } from '../../dom.ts';
import { map } from '../../app/map.ts';
import { mapBarSpace } from '../../app/map-bar.ts';
import { setField, showDestinationJourney, topUiBottom } from '../../app/trip-ends.ts';
import { clears, inputs } from '../../app/search.ts';
import { endJourney } from '../../app/routing.ts';
import { planLayer } from '../../app/journey-nav.ts';
import { journey } from '../../app/state.ts';
import { exitCategory, type SearchCategory } from '../../app/categories.ts';
import { showToast } from '../../toast.ts';
import { cumKm, type LngLat } from '../../geo.ts';
import type { ExtensionContext } from '../api.ts';
import type { Layer } from '../../layers.ts';
import { climb, decodeGpx, formatDuration, hikeKm, hikeMinutes, joinParts, ownHeights, parseGpx, routeSign, splitTitle, thin, thinHike, toLv95, type HikePoint } from './hikes.ts';

const API = 'https://api3.geo.admin.ch/rest/services';
const ROUTES = 'ch.astra.wanderland';
const ATTRIBUTION = 'Routes © FEDRO, cantons, SchweizMobil · heights © swisstopo';
const GLYPH = 'M2.5 19.5l6.5-11 4.5 7 2.5-3.5 5.5 7.5zM9 8.5V3.5l3.5 1.5L9 6.5';
/** Imported hikes are kept on the device with at most this many points (a long GPX track has tens of thousands). */
const KEEP_POINTS = 1500;
/** At most this many characters of imported hikes (~40 of 1,500 points): the device's storage is the app's too, and a
 *  full one keeps no settings, places or history either. */
const KEEP_CHARS = 2e6;

interface Hike {
  /** 's:<featureId>' (a route of swisstopo's layer) or 'g:<random>' (a GPX file). */
  id: string;
  name: string;
  /** "From – To" when the name says so. */
  stretch: string;
  points: HikePoint[];
}
interface RouteRow { id: string; name: string; stretch: string }

// ---------------------------------------------------------------- the routes (geo.admin.ch, CORS *)
async function getJson<T>(url: string, signal: AbortSignal, init?: RequestInit): Promise<T> {
  const r = await fetch(url, { ...init, signal });
  if (!r.ok) throw new Error(`${r.status} ${url}`);
  return r.json() as Promise<T>;
}
const rowOf = (id: string, label: string): RouteRow => ({ id: 's:' + id, ...splitTitle(label.replace(/<[^>]*>/g, '')) });

/** The routes crossing the map's view, by name (a route of several stages is one row a stage). */
async function routesInView(signal: AbortSignal): Promise<RouteRow[]> {
  const b = map.getBounds(), c = map.getCanvas();
  const box = [b.getWest(), b.getSouth(), b.getEast(), b.getNorth()].map((v) => v.toFixed(5)).join(',');
  const q = new URLSearchParams({
    geometry: box, geometryType: 'esriGeometryEnvelope', layers: 'all:' + ROUTES, mapExtent: box,
    imageDisplay: `${c.clientWidth},${c.clientHeight},96`, tolerance: '0', sr: '4326', returnGeometry: 'false', limit: '50', lang: 'en',
  });
  const j = await getJson<{ results: { featureId: string; attributes: { label: string } }[] }>(`${API}/api/MapServer/identify?${q}`, signal);
  return j.results.map((r) => rowOf(String(r.featureId), r.attributes.label));
}
async function searchRoutes(text: string, signal: AbortSignal): Promise<RouteRow[]> {
  const q = new URLSearchParams({ type: 'featuresearch', features: ROUTES, searchText: text, sr: '4326', limit: '30' });
  const j = await getJson<{ results: { attrs: { featureId: string; label: string } }[] }>(`${API}/api/SearchServer?${q}`, signal);
  return j.results.map((r) => rowOf(r.attrs.featureId, r.attrs.label));
}
async function routeHike(featureId: string, signal: AbortSignal): Promise<Hike> {
  const j = await getJson<{ feature: { geometry: GeoJSON.LineString | GeoJSON.MultiLineString; properties: { label: string } } }>(
    `${API}/api/MapServer/${ROUTES}/${encodeURIComponent(featureId)}?geometryFormat=geojson&sr=4326&lang=en`, signal);
  const g = j.feature.geometry;
  const parts = (g.type === 'LineString' ? [g.coordinates] : g.coordinates) as LngLat[][];
  const points = joinParts(parts);
  if (points.length < 2) throw new Error('A route without a line: ' + featureId);
  return { ...rowOf(featureId, j.feature.properties.label), points };
}
/** Heights along the hike from swisstopo's terrain model (its profile takes LV95 only, and ~300 points is plenty). */
async function profileHeights(points: readonly HikePoint[], signal: AbortSignal): Promise<number[]> {
  const line = thin(points, 300).map(([lng, lat]) => toLv95(lng, lat));
  const body = new URLSearchParams({ geom: JSON.stringify({ type: 'LineString', coordinates: line }), sr: '2056', nb_points: '300' }).toString();
  // (a string with its type named: the browser's own type for URLSearchParams adds ";charset=UTF-8", which it refuses)
  const headers = { 'Content-Type': 'application/x-www-form-urlencoded' };
  const j = await getJson<{ alts: { COMB?: number; DTM2?: number; DTM25?: number } }[]>(`${API}/profile.json`, signal, { method: 'POST', body, headers });
  return j.map((p) => p.alts.COMB ?? p.alts.DTM2 ?? p.alts.DTM25 ?? NaN);
}

// ---------------------------------------------------------------- imported hikes (this add-on's storage)
type Storage = ExtensionContext['storage'];
const round = (v: number, d: number) => Math.round(v * 10 ** d) / 10 ** d;
const isPoint = (p: unknown) => Array.isArray(p) && (p.length === 2 || p.length === 3) && p.every(Number.isFinite)
  && Math.abs(p[0]) <= 180 && Math.abs(p[1]) <= 90; // (else the map throws on it)
/** Each kept hike checked on its own: one that is not whole is left out, not the list. */
const isHike = (h: Partial<Hike> | null): h is Hike => !!h && typeof h.id === 'string' && h.id.startsWith('g:') && typeof h.name === 'string'
  && typeof h.stretch === 'string' && Array.isArray(h.points) && h.points.length > 1 && h.points.every(isPoint);
function readMine(storage: Storage): Hike[] {
  try {
    const list = JSON.parse(storage.get('hikes') || '[]');
    return Array.isArray(list) ? list.filter(isHike) : [];
  } catch { return []; }
}
const writeMine = (storage: Storage, list: Hike[]) => storage.set('hikes', JSON.stringify(list));

// ---------------------------------------------------------------- the trail on the map
const SRC = 'hike', NET = 'hike-net';
const LAYERS = ['hike-net', 'hike-casing', 'hike-line', 'hike-ends', 'hike-label'];
const EMPTY: GeoJSON.FeatureCollection = { type: 'FeatureCollection', features: [] };
let trail: GeoJSON.FeatureCollection = EMPTY;
let netShown = false;

function trailData(h: Hike | null): GeoJSON.FeatureCollection {
  if (!h) return EMPTY;
  const pts = h.points.map((p) => [p[0], p[1]]);
  const end = (at: number[], kind: string, label: string): GeoJSON.Feature => ({ type: 'Feature', properties: { kind, label }, geometry: { type: 'Point', coordinates: at } });
  return {
    type: 'FeatureCollection', features: [
      { type: 'Feature', properties: { kind: 'line' }, geometry: { type: 'LineString', coordinates: pts } },
      end(pts[pts.length - 1], 'end', 'End'),
      end(pts[0], 'start', 'Start'),
    ],
  };
}
/** The trail's source and layers, on every style the map gets (a theme or the satellite view comes without them);
 *  under the journey's route, so the walk to the start is drawn over the trail. */
function ensureLayers() {
  try {
    if (!map.getSource('route')) return; // the app's style is not there yet
    if (!map.getSource(NET)) {
      map.addSource(NET, {
        type: 'raster', tileSize: 256, maxzoom: 16, attribution: '© swisstopo, SchweizMobil',
        tiles: [`https://wmts.geo.admin.ch/1.0.0/${ROUTES}/default/current/3857/{z}/{x}/{y}.png`],
      });
    }
    if (!map.getSource(SRC)) map.addSource(SRC, { type: 'geojson', data: trail });
    const before = map.getLayersOrder().find((id) => id.startsWith('route-'));
    const isEnd = ['==', ['get', 'kind'], 'end'] as maplibregl.ExpressionSpecification;
    const specs: maplibregl.LayerSpecification[] = [
      { id: 'hike-net', type: 'raster', source: NET, layout: { visibility: netShown ? 'visible' : 'none' }, paint: { 'raster-opacity': .6 } }, // (a hint of where the routes are, under the map's names)
      { id: 'hike-casing', type: 'line', source: SRC, filter: ['==', ['get', 'kind'], 'line'], layout: { 'line-cap': 'round', 'line-join': 'round' },
        paint: { 'line-color': '#ffffff', 'line-width': ['interpolate', ['linear'], ['zoom'], 9, 5, 16, 10] } },
      { id: 'hike-line', type: 'line', source: SRC, filter: ['==', ['get', 'kind'], 'line'], layout: { 'line-cap': 'round', 'line-join': 'round' },
        paint: { 'line-color': '#C55A82', 'line-width': ['interpolate', ['linear'], ['zoom'], 9, 3, 16, 6] } },
      { id: 'hike-ends', type: 'circle', source: SRC, filter: ['!=', ['get', 'kind'], 'line'],
        paint: { 'circle-radius': 7, 'circle-color': ['case', isEnd, '#C55A82', '#ffffff'], 'circle-stroke-color': ['case', isEnd, '#ffffff', '#C55A82'], 'circle-stroke-width': 3 } },
      { id: 'hike-label', type: 'symbol', source: SRC, filter: ['!=', ['get', 'kind'], 'line'],
        // (at every zoom and over the map's own names: a whole hike in view is far out, and where it starts is the point)
        layout: { 'text-field': ['get', 'label'], 'text-font': ['Frutiger Neue Regular'], 'text-size': 13, 'text-anchor': 'top', 'text-offset': [0, 1], 'text-allow-overlap': true },
        paint: { 'text-color': '#C55A82', 'text-halo-color': '#ffffff', 'text-halo-width': 1.6 } },
    ];
    for (const s of specs) if (!map.getLayer(s.id)) map.addLayer(s, before);
  } catch { /* the style is still on its way: its 'styledata' comes */ }
}
function drawTrail(h: Hike | null) {
  trail = trailData(h);
  (map.getSource(SRC) as maplibregl.GeoJSONSource | undefined)?.setData(trail);
}
function showNetwork(on: boolean) {
  netShown = on;
  if (map.getLayer(NET)) map.setLayoutProperty(NET, 'visibility', on ? 'visible' : 'none');
}
function removeLayers() {
  for (const id of [...LAYERS].reverse()) if (map.getLayer(id)) map.removeLayer(id);
  for (const id of [SRC, NET]) if (map.getSource(id)) map.removeSource(id);
}
/** Room the sheet takes: the bottom of a phone's screen, the left of a wide one. */
function fitHike(h: Hike) {
  const b = h.points.reduce((bb, p) => bb.extend([p[0], p[1]]), new maplibregl.LngLatBounds([h.points[0][0], h.points[0][1]], [h.points[0][0], h.points[0][1]]));
  const wide = window.innerWidth >= 700;
  const padding = wide ? { top: 90, bottom: 40, left: 460, right: 40 } : { top: 110, bottom: (document.getElementById('hikeSheet')?.offsetHeight ?? 0) + 48, left: 36, right: 36 };
  // (a padding another camera move left on the map, a place's card's, would add to this one and leave no room)
  map.setPadding({ top: 0, bottom: 0, left: 0, right: 0 });
  map.fitBounds(b, { padding, maxZoom: 15, bearing: 0, pitch: 0, duration: 700 });
}

// ---------------------------------------------------------------- the sheet
const svg = (inner: string) => `<svg viewBox="0 0 24 24" aria-hidden="true">${inner}</svg>`;
const ICON = {
  back: svg('<path d="M15 5l-7 7 7 7"/>'),
  close: svg('<path d="M6 6l12 12M18 6L6 18"/>'),
  go: svg('<path d="M12 3l8 8-8 8M20 11H4"/>'),
  file: svg('<path d="M14 3H7a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2h10a2 2 0 0 0 2-2V8zM14 3v5h5M12 18v-6M9 15l3 3 3-3"/>'),
  swap: svg('<path d="M7 4v16M4 7l3-3 3 3M17 20V4M14 17l3 3 3-3"/>'),
  trash: svg('<path d="M4 7h16M9 7V4h6v3M6 7l1 13h10l1-13"/>'),
  hike: svg(`<path d="${GLYPH}"/>`),
};
/** A route's sign as on the trail's signposts (the Swiss hiking signage handbook): its number in white on the hiking
 *  green; null for a GPX hike. */
function signFor(id: string, cls = 'hk-sign'): HTMLElement | null {
  const r = routeSign(id);
  if (!r) return null;
  const s = mk('span', cls + (r.n > 99 ? ' d3' : ''), String(r.n));
  s.setAttribute('role', 'img');
  s.setAttribute('aria-label', `${r.kind} route ${r.n}`);
  return s;
}
function button(cls: string, label: string, icon: string, text?: string): HTMLButtonElement {
  const b = mk('button', cls) as HTMLButtonElement;
  b.type = 'button';
  b.innerHTML = icon;
  // (a button with text is named by it, so voice control finds it by what it shows)
  if (text) b.append(mk('span', null, text));
  else b.setAttribute('aria-label', label);
  return b;
}

export function activate(ctx: ExtensionContext): void {
  const { signal, storage } = ctx;
  let mine = readMine(storage);
  /** Imports that found no room on the device: kept here until the app closes, listed with the stored ones. */
  let unsaved: Hike[] = [];
  const isUnsaved = (id: string) => unsaved.some((u) => u.id === id);
  /** The hike whose card is open, or whose trail is kept on the map (a journey to its start). */
  let shown: Hike | null = null;
  // Questions to the API, two at a time at most: the list's (routes in view, by name) and the hike's (its line, its
  // heights). A newer one of the same kind replaces the one before; one kind never cancels the other.
  const channel = () => {
    let n = 0, ac: AbortController | null = null;
    return {
      fresh() { ac?.abort(); ac = new AbortController(); if (signal.aborted) ac.abort(); return { id: ++n, signal: ac.signal }; },
      current: (id: number) => id === n && !signal.aborted,
      drop() { n++; ac?.abort(); },
    };
  };
  const listAsk = channel(), hikeAsk = channel();
  /** A route's line is on its way (the list stays as it is meanwhile). */
  let loading = false;

  // --- the elements
  const sheet = mk('section', 'kj psheet hk-sheet');
  sheet.id = 'hikeSheet';
  sheet.setAttribute('aria-label', 'Hikes');
  const head = mk('div', 'ps-head hk-head');
  const backBtn = button('ps-btn', 'All hikes', ICON.back);
  const titleBox = mk('div', 'ps-title');
  const title = mk('b', null, 'Hikes'), sub = mk('small');
  titleBox.append(title, sub);
  const closeBtn = button('ps-btn', 'Close', ICON.close);
  head.append(backBtn, titleBox, closeBtn);
  const top = mk('div', 'ps-top');
  const handle = mk('button', 'sheet-handle') as HTMLButtonElement;
  handle.type = 'button';
  handle.append(mk('span'));
  top.append(handle, head);
  const body = mk('div', 'ps-body');
  sheet.append(top, body);
  // the map's attribution, on the map just above the sheet (as over the place sheet)
  const mapFoot = document.querySelector('body > .map-foot');
  if (mapFoot) sheet.prepend(mapFoot.cloneNode(true));
  const file = mk('input') as HTMLInputElement;
  file.type = 'file';
  file.accept = '.gpx,application/gpx+xml';
  file.hidden = true;
  sheet.append(file);
  document.getElementById('searchWrap')!.before(sheet);
  ctx.onDispose(() => { sheet.remove(); listAsk.drop(); hikeAsk.drop(); });

  // --- the sheet's height on phones, as the place sheet's: dragged by its top between a peek, what it shows (up to
  // 60 % of the screen) and up to the search card; a tap on the handle goes between the last two
  type Detent = 'peek' | 'mid' | 'full';
  let detent: Detent = 'mid';
  const wide = () => window.innerWidth >= 700;
  const fullPx = () => Math.max(260, window.innerHeight - topUiBottom() - 10);
  const heightOf = (d: Detent) => d === 'peek' ? Math.min(fullPx(), 168 + mapBarSpace())
    : d === 'full' ? fullPx() : Math.min(window.innerHeight * .6, top.offsetHeight + body.scrollHeight + 12 + mapBarSpace());
  function setDetent(d: Detent) {
    detent = d;
    sheet.dataset.detent = d;
    const fixed = !wide() && d !== 'mid'; // (mid: as tall as what it shows, by the style sheet)
    sheet.style.height = fixed ? `${heightOf(d)}px` : '';
    sheet.style.maxHeight = fixed ? 'none' : '';
    // pulled up to the search card, its top is where the map's buttons are: they give way
    document.body.classList.toggle('hikes-full', sheet.classList.contains('open') && d === 'full' && !wide());
    handle.setAttribute('aria-label', d === 'full' ? 'Show more of the map' : 'Show more of the list');
  }
  ctx.listen(handle, 'click', () => setDetent(detent === 'full' ? 'mid' : 'full'));
  ctx.listen(window, 'resize', () => { if (isOpen()) setDetent(detent); });
  let startY = 0, startH = 0, dragging = false;
  ctx.listen(top, 'touchstart', (e) => {
    const t = (e as TouchEvent).touches;
    if (wide() || t.length !== 1) return;
    startY = t[0].clientY;
    startH = sheet.getBoundingClientRect().height;
    dragging = false;
  }, { passive: true });
  ctx.listen(top, 'touchmove', (e) => {
    const t = (e as TouchEvent).touches;
    if (wide() || t.length !== 1) return;
    const dy = t[0].clientY - startY;
    if (!dragging && Math.abs(dy) < 6) return;
    dragging = true;
    if (e.cancelable) e.preventDefault();
    sheet.style.transition = 'none';
    sheet.style.maxHeight = 'none';
    sheet.style.height = `${Math.max(heightOf('peek') - 40, Math.min(fullPx(), startH - dy))}px`;
  }, { passive: false });
  ctx.listen(top, 'touchend', () => {
    if (!dragging) return;
    dragging = false;
    sheet.style.transition = '';
    const h = sheet.getBoundingClientRect().height;
    setDetent((['peek', 'mid', 'full'] as Detent[]).reduce((a, b) => (Math.abs(heightOf(b) - h) < Math.abs(heightOf(a) - h) ? b : a)));
  });

  let typing = 0;
  // --- the list: search, import, your hikes, the routes in view
  const listView = mk('div', 'hk-list');
  const search = mk('input', 'hk-search') as HTMLInputElement;
  search.type = 'search';
  search.placeholder = 'Search hiking routes';
  search.setAttribute('aria-label', 'Search hiking routes');
  search.enterKeyHint = 'search';
  const importRow = mk('div', 'ps-actions');
  const importBtn = button('ps-action', 'Import a GPX file', ICON.file, 'Import GPX');
  importRow.append(importBtn);
  const mineBox = mk('div'), foundBox = mk('div');
  foundBox.setAttribute('aria-live', 'polite');
  listView.append(search, importRow, mineBox, foundBox, mk('p', 'ps-attr', ATTRIBUTION));

  const rowButton = (id: string, name: string, line: string, onClick: () => void) => {
    const li = mk('li', 'ps-row');
    const b = mk('button', 'ps-row-btn') as HTMLButtonElement;
    b.type = 'button';
    let icon = signFor(id);
    if (!icon) { icon = mk('span', 'hk-row-icon'); icon.innerHTML = ICON.hike; }
    const text = mk('span', 'ps-row-text');
    // (names, as the core's sign and place names: never sent to App language's translator, a file's never off the device)
    text.translate = false;
    text.append(mk('b', 'ps-name', name));
    if (line) text.append(mk('span', 'ps-line', line));
    b.append(icon, text);
    b.addEventListener('click', onClick);
    li.append(b);
    return li;
  };
  const section = (heading: string, rows: HTMLElement[], empty?: string) => {
    const box = mk('div', 'hk-section');
    box.append(mk('h2', 'hk-h', heading));
    if (rows.length) { const ul = mk('ul'); ul.setAttribute('role', 'list'); ul.append(...rows); box.append(ul); }
    else if (empty) box.append(mk('p', 'ps-empty', empty));
    return box;
  };
  const kmLine = (h: Hike) => [h.stretch, `${hikeKm(h.points).toFixed(1)} km`].filter(Boolean).join(' · ');
  function drawMine() {
    // (a search shows those of yours it names too)
    const text = search.value.trim().toLowerCase();
    const yours = text ? mine.filter((h) => `${h.name} ${h.stretch}`.toLowerCase().includes(text)) : mine;
    mineBox.replaceChildren(...(yours.length ? [section('Your hikes', yours.map((h) => rowButton(h.id, h.name, kmLine(h), () => openHike(h.id))))] : []));
  }
  function drawFound(heading: string, rows: RouteRow[] | null, empty: string) {
    foundBox.replaceChildren(rows ? section(heading, rows.map((r) => rowButton(r.id, r.name, r.stretch, () => openHike(r.id))), empty)
      : section(heading, [], 'Loading…'));
  }
  async function loadRoutes() {
    clearTimeout(typing);
    if (!isOpen() || shownCard) return;
    const text = search.value.trim();
    drawMine();
    if (!text && map.getZoom() < 9) { listAsk.drop(); drawFound('On the map', [], 'Zoom in to see the hiking routes here, or search for one.'); return; }
    const q = listAsk.fresh();
    drawFound(text ? 'Routes' : 'On the map', null, '');
    try {
      const rows = text ? await searchRoutes(text, q.signal) : await routesInView(q.signal);
      if (!listAsk.current(q.id)) return;
      // (a route of several stages answers once a stage; the same id twice never)
      const seen = new Set<string>();
      drawFound(text ? 'Routes' : 'On the map', rows.filter((r) => !seen.has(r.id) && seen.add(r.id)),
        text ? 'No hiking route by that name.' : 'No signed hiking route here. Move the map, or search for one.');
    } catch (e) {
      if (!listAsk.current(q.id) || (e as Error).name === 'AbortError') return;
      drawFound('On the map', [], 'Could not reach swisstopo. Check the connection and try again.');
    }
  }
  ctx.listen(search, 'input', () => { clearTimeout(typing); typing = window.setTimeout(loadRoutes, 300); });
  ctx.onDispose(() => clearTimeout(typing));
  ctx.listen(search, 'keydown', (e) => { if ((e as KeyboardEvent).key === 'Enter') { clearTimeout(typing); loadRoutes(); search.blur(); } });
  // (not while a route loads, nor under a list of places opened over the sheet)
  const onMove = () => { if (!loading && !search.value.trim() && !document.body.classList.contains('places-open')) loadRoutes(); };
  map.on('moveend', onMove);
  ctx.onDispose(() => map.off('moveend', onMove));

  // --- import
  ctx.listen(importBtn, 'click', () => file.click());
  ctx.listen(file, 'change', async () => {
    const f = file.files?.[0];
    file.value = '';
    if (!f) return;
    if (f.size > 50e6) { showToast('That file is too big for a hike.'); return; }
    // (its own turn, taken now: only the latest import opens, and a hike picked while the file is read is not replaced)
    const my = ++pick;
    let gpx: ReturnType<typeof parseGpx> = null;
    try { gpx = parseGpx(decodeGpx(new Uint8Array(await f.arrayBuffer()))); } catch { /* unreadable: as no track */ }
    // switched off while the file was read: the storage and the sheet are a newer activation's now
    if (signal.aborted) return;
    if (!gpx) { showToast('No track found in that file.'); return; }
    const { name, stretch } = splitTitle(gpx.name || f.name.replace(/\.gpx$/i, ''));
    const kept = thinHike(gpx.points, KEEP_POINTS).map(([lng, lat, ele]): HikePoint => ele == null ? [round(lng, 6), round(lat, 6)] : [round(lng, 6), round(lat, 6), round(ele, 1)]);
    const h: Hike = { id: 'g:' + Date.now().toString(36) + Math.random().toString(36).slice(2, 6), name: name || 'Hike', stretch, points: kept };
    // added to the list as it is stored now, not as it was when the file was picked
    const saved = readMine(storage);
    if (JSON.stringify([h, ...saved]).length > KEEP_CHARS) { showToast('No room for more hikes on this device. Delete one of yours to import another.', 6000); return; }
    if (!writeMine(storage, [h, ...saved])) {
      unsaved = [h, ...unsaved];
      showToast('Not enough room on this device to keep it: it is here until you close the app.');
    }
    mine = [h, ...unsaved, ...saved].filter((m, i, all) => all.findIndex((o) => o.id === m.id) === i);
    drawMine();
    if (my === pick) openHike(h.id);
  });

  // --- a hike's card
  const cardView = mk('div', 'hk-card');
  const stats = mk('div', 'hk-stats');
  const profile = mk('div', 'hk-profile');
  const actions = mk('div', 'ps-actions');
  const goBtn = button('ps-action primary', 'Directions to the start', ICON.go, 'Directions');
  const swapBtn = button('ps-action', 'Walk it the other way', ICON.swap, 'Reverse');
  const deleteBtn = button('ps-action', 'Delete this hike', ICON.trash, 'Delete');
  actions.append(goBtn, swapBtn, deleteBtn);
  const cardNote = mk('p', 'ps-attr');
  const cardHead = mk('div', 'ps-card-head');
  const nameRow = mk('div', 'hk-name-row');
  const cardSign = mk('span');
  const cardName = mk('h2', 'ps-card-title');
  const cardStretch = mk('p', 'ps-summary');
  nameRow.append(cardSign, cardName);
  cardHead.append(nameRow, cardStretch);
  cardView.append(cardHead, stats, profile, actions, cardNote);
  /** The card on screen (null: the list is). */
  let shownCard: Hike | null = null;
  let heights: number[] = [];
  /** Heights: on their way, there, or not to be had (outside Switzerland, no connection). */
  let heightsAre: 'loading' | 'ok' | 'none' = 'loading';

  function stat(value: string, label: string) {
    const s = mk('div', 'hk-stat');
    s.append(mk('b', null, value), mk('small', null, label));
    return s;
  }
  function drawStats(h: Hike) {
    const km = hikeKm(h.points);
    const c = heightsAre === 'ok' ? climb(heights) : null;
    const none = heightsAre === 'loading' ? '…' : '–';
    stats.replaceChildren(
      stat(`${km.toFixed(1)} km`, 'Distance'),
      stat(c ? `${c.up} m` : none, 'Up'),
      stat(c ? `${c.down} m` : none, 'Down'),
      // (without heights, the time on the flat)
      stat(heightsAre === 'loading' ? '…' : formatDuration(hikeMinutes(km, c?.up ?? 0, c?.down ?? 0)), 'Walking time'),
    );
    profile.replaceChildren();
    const hs = heights.filter(Number.isFinite);
    if (hs.length < 2) return;
    // the height profile: an area under the line, the lowest and highest point written beside it
    const lo = Math.min(...hs), hi = Math.max(...hs), span = Math.max(hi - lo, 50), W = 300, H = 64;
    const xy = heights.map((v, i) => Number.isFinite(v) ? `${(i / (heights.length - 1) * W).toFixed(1)},${(H - (v - lo) / span * (H - 6) - 3).toFixed(1)}` : '').filter(Boolean);
    profile.innerHTML = `<svg viewBox="0 0 ${W} ${H}" preserveAspectRatio="none" role="img" aria-label="Height profile from ${Math.round(lo)} m to ${Math.round(hi)} m">`
      + `<path class="hk-area" d="M0,${H} L${xy.join(' L')} L${W},${H} Z"/><path class="hk-curve" d="M${xy.join(' L')}"/></svg>`;
    profile.append(mk('small', 'hk-hi', `${Math.round(hi)} m`), mk('small', 'hk-lo', `${Math.round(lo)} m`));
  }
  const setHeights = (h: Hike, hs: number[]) => {
    heights = hs;
    heightsAre = hs.filter(Number.isFinite).length > 1 ? 'ok' : 'none';
    drawStats(h);
  };
  async function loadHeights(h: Hike) {
    heightsAre = 'loading';
    // the file's own heights, evened out to ~300 like the profile's; also when there is no profile, or one without
    // heights, as outside Switzerland (however few)
    const fileHeights = () => ownHeights(h.points);
    if (h.points.filter((p) => p[2] != null).length > h.points.length * .8) return setHeights(h, fileHeights());
    drawStats(h);
    const q = hikeAsk.fresh();
    try {
      const hs = await profileHeights(h.points, q.signal);
      if (hikeAsk.current(q.id) && shownCard === h) setHeights(h, hs.filter(Number.isFinite).length > 1 ? hs : fileHeights());
    } catch (e) {
      if (hikeAsk.current(q.id) && shownCard === h && (e as Error).name !== 'AbortError') setHeights(h, fileHeights());
    }
  }
  function showCard(h: Hike) {
    shownCard = shown = h;
    heights = [];
    title.textContent = 'Hikes';
    sub.textContent = '';
    backBtn.hidden = false;
    cardSign.replaceChildren(...[signFor(h.id, 'hk-sign big')].filter((e): e is HTMLElement => !!e));
    cardHead.translate = false; // (as rowButton's)
    cardName.textContent = h.name;
    cardStretch.textContent = h.stretch;
    if (detent === 'peek') setDetent('mid');
    deleteBtn.hidden = !h.id.startsWith('g:');
    cardNote.textContent = h.id.startsWith('s:') ? ATTRIBUTION : 'From your GPX file. Heights © swisstopo where the file has none.';
    body.replaceChildren(cardView);
    body.scrollTop = 0;
    clearTimeout(typing);
    listAsk.drop();
    loadHeights(h);
    showNetwork(false);
    drawTrail(h);
    fitHike(h);
  }
  ctx.listen(swapBtn, 'click', () => {
    const h = shownCard;
    if (!h) return;
    const flipped: Hike = { ...h, points: [...h.points].reverse(), stretch: h.stretch.split(' – ').reverse().join(' – ') };
    if (h.id.startsWith('g:')) {
      const next = mine.map((m) => (m.id === h.id ? flipped : m));
      if (!isUnsaved(h.id) && !writeMine(storage, next.filter((m) => !isUnsaved(m.id)))) { showToast('Could not save that on this device.'); return; }
      unsaved = unsaved.map((m) => (m.id === h.id ? flipped : m));
      mine = next;
      drawMine();
    }
    shownCard = shown = flipped;
    cardStretch.textContent = flipped.stretch;
    // heights still on their way are asked again for this way round (the answer for the other is dropped)
    if (heightsAre === 'loading') loadHeights(flipped);
    else setHeights(flipped, heights.slice().reverse());
    drawTrail(flipped);
  });
  ctx.listen(deleteBtn, 'click', () => {
    const h = shownCard;
    if (!h || !confirm(`Delete “${h.name}” from this device?`)) return;
    const next = mine.filter((m) => m.id !== h.id);
    if (!isUnsaved(h.id) && !writeMine(storage, next.filter((m) => !isUnsaved(m.id)))) { showToast('Could not delete it on this device.'); return; }
    unsaved = unsaved.filter((m) => m.id !== h.id);
    mine = next;
    drawMine();
    cardLayer.close();
  });
  ctx.listen(goBtn, 'click', () => {
    const h = shownCard;
    if (!h) return;
    const [lng, lat] = h.points[0];
    // the journey takes the sheet's place; the trail stays on the map to walk once you are there
    // (closed first: the journey's layers open over where the sheet's were). Refused (its start is where the trip
    // starts; it says so): the card comes back.
    hideSheet(true);
    cardLayer.closed();
    listLayer.closed();
    // (an imported hike's name stays out of it: the journey's text is the core's, and App language translates that)
    const where = h.id.startsWith('g:') ? 'Start of hike' : `Start of ${h.name}`;
    if (!showDestinationJourney({ title: where, lngLat: [lng, lat] })) openHikes();
  });

  // --- opening and closing: the list and the card are layers of the page's Back stack ('#hikes', '#hike/<id>')
  const isOpen = () => sheet.classList.contains('open');
  function listHeader() {
    title.textContent = 'Hikes';
    sub.textContent = 'Signed routes in Switzerland and your own';
  }
  function showList() {
    pick++;
    shownCard = null;
    hikeAsk.drop();
    loading = false;
    listHeader();
    backBtn.hidden = true;
    body.replaceChildren(listView);
    drawMine();
    showNetwork(true);
    drawTrail(null);
    shown = null;
    loadRoutes();
  }
  function openSheet() {
    if (!isOpen()) setDetent('mid');
    sheet.classList.add('open');
    document.body.classList.add('hikes-open');
    // the search field names what is on show, as for a category of places; its ✕ closes the sheet
    if (!journey.dest) setField('to', 'Hikes');
  }
  /** keepTrail: a journey to the hike's start takes over, and its trail stays on the map. */
  function hideSheet(keepTrail = false) {
    pick++;
    clearTimeout(typing);
    listAsk.drop();
    hikeAsk.drop();
    loading = false;
    sheet.classList.remove('open');
    document.body.classList.remove('hikes-open', 'hikes-full');
    if (!journey.dest && inputs.to.value === 'Hikes') setField('to', '');
    showNetwork(false);
    if (!keepTrail) { shown = null; drawTrail(null); }
    shownCard = null;
  }
  async function findHike(id: string): Promise<Hike | null> {
    const own = mine.find((h) => h.id === id);
    if (own) { hikeAsk.drop(); loading = false; return own; } // (a route still on its way is not wanted now)
    if (!id.startsWith('s:')) return null;
    const q = hikeAsk.fresh();
    loading = true;
    sub.textContent = 'Loading the route…';
    try {
      const h = await routeHike(id.slice(2), q.signal);
      return hikeAsk.current(q.id) ? h : null;
    } catch (e) {
      if (hikeAsk.current(q.id) && (e as Error).name !== 'AbortError') showToast('Could not load that route from swisstopo.');
      return null;
    } finally {
      if (hikeAsk.current(q.id)) { loading = false; if (!shownCard && isOpen()) listHeader(); }
    }
  }
  const cardPart = (id: string) => ({ d: id, h: 'hike/' + encodeURIComponent(id) });
  /** Goes up with every hike asked for and every close: an answer for an earlier one is dropped. */
  let pick = 0;
  async function openHike(id: string) {
    const my = ++pick;
    const h = await findHike(id);
    if (my !== pick || !h || !listLayer.isOpen()) return;
    showCard(h);
    cardLayer.open(cardPart(id));
  }
  const listLayer: Layer = ctx.layer('hikes', {
    close: () => hideSheet(),
    reopen: () => { openSheet(); showList(); return true; },
  });
  const cardLayer: Layer = ctx.layer('hike', {
    within: ['hikes'], // (closing with the list: the list's close is enough)
    close: () => { if (listLayer.isOpen()) showList(); },
    reopen: (p) => {
      if (typeof p.d !== 'string') return false;
      const id = p.d, my = ++pick;
      openSheet();
      const known = mine.find((h) => h.id === id) || (shown?.id === id ? shown : null);
      if (known) { showCard(known); return true; }
      findHike(id).then((h) => {
        if (my !== pick || !cardLayer.isOpen()) return;
        if (h) showCard(h);
        else { cardLayer.closed(); showList(); }
      });
      return true;
    },
  });
  ctx.readAddress(30, (url) => {
    if (url.hash === '#hikes') return [{ k: 'hikes', part: { h: 'hikes' } }];
    const m = url.hash.match(/^#hike\/(.+)$/);
    let id = '';
    try { id = m ? decodeURIComponent(m[1]) : ''; } catch { /* a link cut short */ }
    return id ? [{ k: 'hikes', part: { h: 'hikes' } }, { k: 'hike', part: cardPart(id) }] : [];
  });
  ctx.listen(backBtn, 'click', () => cardLayer.close());
  ctx.listen(closeBtn, 'click', () => listLayer.close());
  // the search field's ✕ (core's own click has cleared it and opened the search): the sheet goes, as the places' does
  ctx.listen(clears.to, 'click', () => { if (isOpen()) { hideSheet(); cardLayer.closed(); listLayer.closed(); } });


  /** The "Hikes" chip of the empty search: the sheet, on the hike whose trail is still on the map if there is one. */
  function openHikes(kept = shown) {
    openSheet();
    listLayer.open({ h: 'hikes' });
    if (kept) { showCard(kept); cardLayer.open(cardPart(kept.id)); }
    else showList();
  }
  const category: SearchCategory = {
    key: 'hikes', label: 'Hikes', subtitle: 'Hiking routes and your GPX tracks',
    icon: { color: 'var(--sun)', fg: '#344D77', svg: `<path d="${GLYPH}"/>` },
    words: ['hike', 'hikes', 'hiking', 'wandern', 'wanderung', 'wanderweg', 'randonnée', 'escursione', 'trail', 'gpx'],
    enter: () => {
      // the sheet is the category: the search's own trace of it goes (one Back closes the sheet)
      exitCategory();
      // a journey on screen ends, as for any category (its sheet and this one are never shown together); its end
      // drops the kept trail, so the hike is taken first
      const kept = shown;
      if (journey.dest) endJourney(true);
      openHikes(kept);
    },
  };
  ctx.contribute('search.categories', category);
  // a journey started with the sheet open (a place picked in the search): the sheet and its trail go, as the places'
  // sheet does (never shown with the journey's). Before the journey's own layer opens, so it goes in their place.
  // A journey to somewhere other than the kept hike's start (as it is chosen: its planning may yet fail): its trail
  // has had its day
  ctx.contribute('journey.started', (d) => {
    // (not under a journey already on the stack: a history entry from before this restores it over the sheet, and
    // closing the sheet's layers would close the journey's above them)
    if (isOpen()) { if (!planLayer.isOpen()) { hideSheet(); cardLayer.closed(); listLayer.closed(); } return; }
    const h = shown;
    if (!h) return;
    if (Math.abs(d.lngLat[0] - h.points[0][0]) > 1e-6 || Math.abs(d.lngLat[1] - h.points[0][1]) > 1e-6) { shown = null; drawTrail(null); }
  });
  // the journey to its start has ended (Back, its ✕, another sheet): so has the trail's day
  ctx.contribute('journey.ended', () => { if (!isOpen()) { shown = null; drawTrail(null); } });

  // --- the map's part
  ensureLayers();
  map.on('styledata', ensureLayers);
  ctx.onDispose(() => {
    map.off('styledata', ensureLayers);
    trail = EMPTY;
    netShown = false;
    try { removeLayers(); } catch { /* the map is being torn down */ }
  });
}
