import * as maplibregl from 'maplibre-gl';
import { mk } from '../../dom.ts';
import { h } from '../../app/sheet.ts';
import { map } from '../../app/map.ts';
import { mapBarSpace } from '../../app/map-bar.ts';
import { setField, showDestinationJourney, topUiBottom } from '../../app/trip-ends.ts';
import { clears, inputs } from '../../app/search.ts';
import { endJourney } from '../../app/routing.ts';
import { planLayer } from '../../app/journey-nav.ts';
import { journey } from '../../app/state.ts';
import { exitCategory, type SearchCategory } from '../../app/categories.ts';
import { showToast } from '../../toast.ts';
import type { LngLat } from '../../geo.ts';
import { attrs, type ExtensionContext } from '../host.ts';
import type { Layer } from '../../layers.ts';
import { climb, decodeGpx, formatDuration, hikeKm, hikeMinutes, joinParts, ownHeights, parseGpx, routeSign, splitTitle, thin, thinHike, toLv95, type HikePoint } from './hikes.ts';

const API = 'https://api3.geo.admin.ch/rest/services', ROUTES = 'ch.astra.wanderland';
const ATTRIBUTION = 'Routes © FEDRO, cantons, SchweizMobil · heights © swisstopo';
const GLYPH = 'M2.5 19.5l6.5-11 4.5 7 2.5-3.5 5.5 7.5zM9 8.5V3.5l3.5 1.5L9 6.5';
const KEEP_POINTS = 1500, KEEP_CHARS = 2e6, SRC = 'hike', NET = 'hike-net';
const LAYER_IDS = ['hike-net', 'hike-casing', 'hike-line', 'hike-ends', 'hike-label'];
const EMPTY: GeoJSON.FeatureCollection = { type: 'FeatureCollection', features: [] };

interface Hike { id: string; name: string; stretch: string; points: HikePoint[] }
interface RouteRow { id: string; name: string; stretch: string }

async function getJson<T>(url: string, signal: AbortSignal, init?: RequestInit): Promise<T> {
  const r = await fetch(url, { ...init, signal });
  if (!r.ok) throw new Error(`${r.status} ${url}`);
  return r.json() as Promise<T>;
}
const rowOf = (id: string, label: string): RouteRow => ({ id: 's:' + id, ...splitTitle(label.replace(/<[^>]*>/g, '')) });

async function routesInView(signal: AbortSignal): Promise<RouteRow[]> {
  const b = map.getBounds(), c = map.getCanvas();
  const box = [b.getWest(), b.getSouth(), b.getEast(), b.getNorth()].map((v) => v.toFixed(5)).join(',');
  const q = new URLSearchParams({ geometry: box, geometryType: 'esriGeometryEnvelope', layers: 'all:' + ROUTES, mapExtent: box, imageDisplay: `${c.clientWidth},${c.clientHeight},96`, tolerance: '0', sr: '4326', returnGeometry: 'false', limit: '50', lang: 'en' });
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
  const g = j.feature.geometry, points = joinParts((g.type === 'LineString' ? [g.coordinates] : g.coordinates) as LngLat[][]);
  if (points.length < 2) throw new Error('A route without a line: ' + featureId);
  return { ...rowOf(featureId, j.feature.properties.label), points };
}
async function profileHeights(points: readonly HikePoint[], signal: AbortSignal): Promise<number[]> {
  const body = new URLSearchParams({ geom: JSON.stringify({ type: 'LineString', coordinates: thin(points, 300).map(([lng, lat]) => toLv95(lng, lat)) }), sr: '2056', nb_points: '300' }).toString();
  const j = await getJson<{ alts: { COMB?: number; DTM2?: number; DTM25?: number } }[]>(`${API}/profile.json`, signal, { method: 'POST', body, headers: { 'Content-Type': 'application/x-www-form-urlencoded' } });
  return j.map((p) => p.alts.COMB ?? p.alts.DTM2 ?? p.alts.DTM25 ?? NaN);
}

type Storage = ExtensionContext['storage'];
const round = (v: number, d: number) => Math.round(v * 10 ** d) / 10 ** d;
const isPoint = (p: unknown) => Array.isArray(p) && (p.length === 2 || p.length === 3) && p.every(Number.isFinite) && Math.abs(p[0]) <= 180 && Math.abs(p[1]) <= 90;
const isHike = (x: Partial<Hike> | null): x is Hike => !!x && typeof x.id === 'string' && x.id.startsWith('g:') && typeof x.name === 'string' && typeof x.stretch === 'string' && Array.isArray(x.points) && x.points.length > 1 && x.points.every(isPoint);
const readMine = (s: Storage): Hike[] => { try { const l = JSON.parse(s.get('hikes') || '[]'); return Array.isArray(l) ? l.filter(isHike) : []; } catch { return []; } };
const writeMine = (s: Storage, list: Hike[]) => s.set('hikes', JSON.stringify(list));

let trail: GeoJSON.FeatureCollection = EMPTY, netShown = false;
function trailData(hk: Hike | null): GeoJSON.FeatureCollection {
  if (!hk) return EMPTY;
  const pts = hk.points.map((p) => [p[0], p[1]]);
  const pt = (at: number[], kind: string, label: string): GeoJSON.Feature => ({ type: 'Feature', properties: { kind, label }, geometry: { type: 'Point', coordinates: at } });
  return { type: 'FeatureCollection', features: [{ type: 'Feature', properties: { kind: 'line' }, geometry: { type: 'LineString', coordinates: pts } }, pt(pts.at(-1)!, 'end', 'End'), pt(pts[0], 'start', 'Start')] };
}
function ensureLayers() {
  try {
    if (!map.getSource('route')) return;
    if (!map.getSource(NET)) map.addSource(NET, { type: 'raster', tileSize: 256, maxzoom: 16, attribution: '© swisstopo, SchweizMobil', tiles: [`https://wmts.geo.admin.ch/1.0.0/${ROUTES}/default/current/3857/{z}/{x}/{y}.png`] });
    if (!map.getSource(SRC)) map.addSource(SRC, { type: 'geojson', data: trail });
    const before = map.getLayersOrder().find((id) => id.startsWith('route-')), isEnd = ['==', ['get', 'kind'], 'end'] as maplibregl.ExpressionSpecification;
    const cap = { 'line-cap': 'round', 'line-join': 'round' } as const;
    const specs: maplibregl.LayerSpecification[] = [
      { id: 'hike-net', type: 'raster', source: NET, layout: { visibility: netShown ? 'visible' : 'none' }, paint: { 'raster-opacity': .6 } },
      {
        id: 'hike-casing', type: 'line', source: SRC, filter: ['==', ['get', 'kind'], 'line'], layout: cap,
        paint: { 'line-color': '#ffffff', 'line-width': ['interpolate', ['linear'], ['zoom'], 9, 5, 16, 10] },
      },
      {
        id: 'hike-line', type: 'line', source: SRC, filter: ['==', ['get', 'kind'], 'line'], layout: cap,
        paint: { 'line-color': '#C55A82', 'line-width': ['interpolate', ['linear'], ['zoom'], 9, 3, 16, 6] },
      },
      {
        id: 'hike-ends', type: 'circle', source: SRC, filter: ['!=', ['get', 'kind'], 'line'],
        paint: {
          'circle-radius': 7, 'circle-color': ['case', isEnd, '#C55A82', '#ffffff'],
          'circle-stroke-color': ['case', isEnd, '#ffffff', '#C55A82'], 'circle-stroke-width': 3,
        },
      },
      {
        id: 'hike-label', type: 'symbol', source: SRC, filter: ['!=', ['get', 'kind'], 'line'],
        layout: {
          'text-field': ['get', 'label'], 'text-font': ['Frutiger Neue Regular'],
          'text-size': 13, 'text-anchor': 'top', 'text-offset': [0, 1], 'text-allow-overlap': true,
        },
        paint: { 'text-color': '#C55A82', 'text-halo-color': '#ffffff', 'text-halo-width': 1.6 },
      },
    ];
    for (const s of specs) if (!map.getLayer(s.id)) map.addLayer(s, before);
  } catch { /* style loading */ }
}
const drawTrail = (hk: Hike | null) => { trail = trailData(hk); (map.getSource(SRC) as maplibregl.GeoJSONSource | undefined)?.setData(trail); };
const showNetwork = (on: boolean) => { netShown = on; if (map.getLayer(NET)) map.setLayoutProperty(NET, 'visibility', on ? 'visible' : 'none'); };
function fitHike(hk: Hike) {
  const b = hk.points.reduce((bb, p) => bb.extend([p[0], p[1]]), new maplibregl.LngLatBounds([hk.points[0][0], hk.points[0][1]], [hk.points[0][0], hk.points[0][1]]));
  const padding = window.innerWidth >= 700 ? { top: 90, bottom: 40, left: 460, right: 40 }
    : { top: 110, bottom: (document.getElementById('hikeSheet')?.offsetHeight ?? 0) + 48, left: 36, right: 36 };
  map.setPadding({ top: 0, bottom: 0, left: 0, right: 0 });
  map.fitBounds(b, { padding, maxZoom: 15, bearing: 0, pitch: 0, duration: 700 });
}

const svg = (d: string) => `<svg viewBox="0 0 24 24" aria-hidden="true"><path d="${d}"/></svg>`;
const ICON = {
  back: svg('M15 5l-7 7 7 7'), close: svg('M6 6l12 12M18 6L6 18'), go: svg('M12 3l8 8-8 8M20 11H4'),
  file: svg('M14 3H7a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2h10a2 2 0 0 0 2-2V8zM14 3v5h5M12 18v-6M9 15l3 3 3-3'),
  swap: svg('M7 4v16M4 7l3-3 3 3M17 20V4M14 17l3 3 3-3'), trash: svg('M4 7h16M9 7V4h6v3M6 7l1 13h10l1-13'), hike: svg(GLYPH),
};
const signFor = (id: string, cls = 'hk-sign'): HTMLElement | null => {
  const r = routeSign(id);
  return r ? attrs(mk('span', cls + (r.n > 99 ? ' d3' : ''), String(r.n)), { role: 'img', 'aria-label': `${r.kind} route ${r.n}` }) : null;
};
const btn = (cls: string, label: string, icon: string, text?: string): HTMLButtonElement => {
  const b = Object.assign(mk('button', cls), { type: 'button', innerHTML: icon });
  if (text) b.append(mk('span', null, text)); else b.setAttribute('aria-label', label);
  return b;
};

export function activate(ctx: ExtensionContext): void {
  const { signal, storage } = ctx;
  let mine = readMine(storage), unsaved: Hike[] = [], shown: Hike | null = null, loading = false;
  const isUnsaved = (id: string) => unsaved.some((u) => u.id === id);
  const channel = () => {
    let n = 0, ac: AbortController | null = null;
    return {
      fresh() { ac?.abort(); ac = new AbortController(); if (signal.aborted) ac.abort(); return { id: ++n, signal: ac.signal }; },
      current: (id: number) => id === n && !signal.aborted,
      drop() { n++; ac?.abort(); },
    };
  };
  const listAsk = channel(), hikeAsk = channel();

  const backBtn = btn('ps-btn', 'All hikes', ICON.back), closeBtn = btn('ps-btn', 'Close', ICON.close);
  const title = mk('b', null, 'Hikes'), sub = mk('small'), body = mk('div', 'ps-body');
  const handle = Object.assign(h('button', 'sheet-handle', mk('span')), { type: 'button' });
  const top = h('div', 'ps-top', handle, h('div', 'ps-head hk-head', backBtn, h('div', 'ps-title', title, sub), closeBtn));
  const file = Object.assign(mk('input'), { type: 'file', accept: '.gpx,application/gpx+xml', hidden: true });
  const sheet = attrs(Object.assign(h('section', 'kj psheet hk-sheet', top, body, file), { id: 'hikeSheet' }), { 'aria-label': 'Hikes' });
  const mapFoot = document.querySelector('body > .map-foot');
  if (mapFoot) sheet.prepend(mapFoot.cloneNode(true));
  document.getElementById('searchWrap')!.before(sheet);
  ctx.onDispose(() => { sheet.remove(); listAsk.drop(); hikeAsk.drop(); });

  type Detent = 'peek' | 'mid' | 'full';
  let detent: Detent = 'mid', startY = 0, startH = 0, dragging = false;
  const wide = () => window.innerWidth >= 700, isOpen = () => sheet.classList.contains('open');
  const fullPx = () => Math.max(260, window.innerHeight - topUiBottom() - 10);
  const heightOf = (d: Detent) => d === 'peek' ? Math.min(fullPx(), 168 + mapBarSpace())
    : d === 'full' ? fullPx() : Math.min(window.innerHeight * .6, top.offsetHeight + body.scrollHeight + 12 + mapBarSpace());
  function setDetent(d: Detent) {
    detent = d; sheet.dataset.detent = d;
    const fixed = !wide() && d !== 'mid';
    sheet.style.height = fixed ? `${heightOf(d)}px` : '';
    sheet.style.maxHeight = fixed ? 'none' : '';
    document.body.classList.toggle('hikes-full', isOpen() && d === 'full' && !wide());
    handle.setAttribute('aria-label', d === 'full' ? 'Show more of the map' : 'Show more of the list');
  }
  ctx.listen(handle, 'click', () => setDetent(detent === 'full' ? 'mid' : 'full'));
  ctx.listen(window, 'resize', () => { if (isOpen()) setDetent(detent); });
  ctx.listen(top, 'touchstart', (e) => {
    const t = (e as TouchEvent).touches;
    if (!wide() && t.length === 1) { startY = t[0].clientY; startH = sheet.getBoundingClientRect().height; dragging = false; }
  }, { passive: true });
  ctx.listen(top, 'touchmove', (e) => {
    const t = (e as TouchEvent).touches;
    if (wide() || t.length !== 1) return;
    const dy = t[0].clientY - startY;
    if (!dragging && Math.abs(dy) < 6) return;
    dragging = true;
    if (e.cancelable) e.preventDefault();
    sheet.style.transition = 'none'; sheet.style.maxHeight = 'none';
    sheet.style.height = `${Math.max(heightOf('peek') - 40, Math.min(fullPx(), startH - dy))}px`;
  }, { passive: false });
  ctx.listen(top, 'touchend', () => {
    if (!dragging) return;
    dragging = false; sheet.style.transition = '';
    const ht = sheet.getBoundingClientRect().height;
    setDetent((['peek', 'mid', 'full'] as Detent[]).reduce((a, b) => (Math.abs(heightOf(b) - ht) < Math.abs(heightOf(a) - ht) ? b : a)));
  });

  let typing = 0, pick = 0;
  const search = attrs(Object.assign(mk('input', 'hk-search'), { type: 'search', placeholder: 'Search hiking routes', enterKeyHint: 'search' }), { 'aria-label': 'Search hiking routes' });
  const importBtn = btn('ps-action', 'Import a GPX file', ICON.file, 'Import GPX');
  const mineBox = mk('div'), foundBox = attrs(mk('div'), { 'aria-live': 'polite' });
  const listView = h('div', 'hk-list', search, h('div', 'ps-actions', importBtn), mineBox, foundBox, mk('p', 'ps-attr', ATTRIBUTION));

  const rowButton = (id: string, name: string, line: string, onClick: () => void) => {
    const icon = signFor(id) || Object.assign(mk('span', 'hk-row-icon'), { innerHTML: ICON.hike });
    const text = Object.assign(h('span', 'ps-row-text', mk('b', 'ps-name', name), ...(line ? [mk('span', 'ps-line', line)] : [])), { translate: false });
    const b = Object.assign(h('button', 'ps-row-btn', icon, text), { type: 'button' });
    b.addEventListener('click', onClick);
    return h('li', 'ps-row', b);
  };
  const makeSection = (heading: string, rows: HTMLElement[], empty?: string) =>
    h('div', 'hk-section', mk('h2', 'hk-h', heading), ...(rows.length ? [attrs(h('ul', null, ...rows), { role: 'list' })] : empty ? [mk('p', 'ps-empty', empty)] : []));
  const kmLine = (hk: Hike) => [hk.stretch, `${hikeKm(hk.points).toFixed(1)} km`].filter(Boolean).join(' · ');
  const drawMine = () => {
    const q = search.value.trim().toLowerCase(), yours = q ? mine.filter((hk) => `${hk.name} ${hk.stretch}`.toLowerCase().includes(q)) : mine;
    mineBox.replaceChildren(...(yours.length ? [makeSection('Your hikes', yours.map((hk) => rowButton(hk.id, hk.name, kmLine(hk), () => openHike(hk.id))))] : []));
  };
  const drawFound = (heading: string, rows: RouteRow[] | null, empty: string) =>
    foundBox.replaceChildren(rows ? makeSection(heading, rows.map((r) => rowButton(r.id, r.name, r.stretch, () => openHike(r.id))), empty) : makeSection(heading, [], 'Loading…'));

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
  const onMove = () => { if (!loading && !search.value.trim() && !document.body.classList.contains('places-open')) loadRoutes(); };
  map.on('moveend', onMove); ctx.onDispose(() => map.off('moveend', onMove));

  ctx.listen(importBtn, 'click', () => file.click());
  ctx.listen(file, 'change', async () => {
    const f = file.files?.[0]; file.value = '';
    if (!f) return;
    if (f.size > 50e6) { showToast('That file is too big for a hike.'); return; }
    const my = ++pick;
    let gpx: ReturnType<typeof parseGpx> = null;
    try { gpx = parseGpx(decodeGpx(new Uint8Array(await f.arrayBuffer()))); } catch { /* unreadable */ }
    if (signal.aborted) return;
    if (!gpx) { showToast('No track found in that file.'); return; }
    const { name, stretch } = splitTitle(gpx.name || f.name.replace(/\.gpx$/i, ''));
    const kept = thinHike(gpx.points, KEEP_POINTS).map(([lng, lat, ele]): HikePoint => ele == null ? [round(lng, 6), round(lat, 6)] : [round(lng, 6), round(lat, 6), round(ele, 1)]);
    const hk: Hike = { id: 'g:' + Date.now().toString(36) + Math.random().toString(36).slice(2, 6), name: name || 'Hike', stretch, points: kept };
    const saved = readMine(storage);
    if (JSON.stringify([hk, ...saved]).length > KEEP_CHARS) { showToast('No room for more hikes on this device. Delete one of yours to import another.', 6000); return; }
    if (!writeMine(storage, [hk, ...saved])) { unsaved = [hk, ...unsaved]; showToast('Not enough room on this device to keep it: it is here until you close the app.'); }
    mine = [hk, ...unsaved, ...saved].filter((m, i, all) => all.findIndex((o) => o.id === m.id) === i);
    drawMine();
    if (my === pick) openHike(hk.id);
  });

  const stats = mk('div', 'hk-stats'), profile = mk('div', 'hk-profile'), cardNote = mk('p', 'ps-attr');
  const goBtn = btn('ps-action primary', 'Directions to the start', ICON.go, 'Directions');
  const swapBtn = btn('ps-action', 'Walk it the other way', ICON.swap, 'Reverse');
  const deleteBtn = btn('ps-action', 'Delete this hike', ICON.trash, 'Delete');
  const cardSign = mk('span'), cardName = mk('h2', 'ps-card-title'), cardStretch = mk('p', 'ps-summary');
  const cardView = h('div', 'hk-card', Object.assign(h('div', 'ps-card-head', h('div', 'hk-name-row', cardSign, cardName), cardStretch), { translate: false }),
    stats, profile, h('div', 'ps-actions', goBtn, swapBtn, deleteBtn), cardNote);

  let shownCard: Hike | null = null, heights: number[] = [], heightsAre: 'loading' | 'ok' | 'none' = 'loading';
  const stat = (v: string, l: string) => h('div', 'hk-stat', mk('b', null, v), mk('small', null, l));
  function drawStats(hk: Hike) {
    const km = hikeKm(hk.points), c = heightsAre === 'ok' ? climb(heights) : null, none = heightsAre === 'loading' ? '…' : '–';
    stats.replaceChildren(stat(`${km.toFixed(1)} km`, 'Distance'), stat(c ? `${c.up} m` : none, 'Up'), stat(c ? `${c.down} m` : none, 'Down'),
      stat(heightsAre === 'loading' ? '…' : formatDuration(hikeMinutes(km, c?.up ?? 0, c?.down ?? 0)), 'Walking time'));
    profile.replaceChildren();
    const hs = heights.filter(Number.isFinite);
    if (hs.length < 2) return;
    const lo = Math.min(...hs), hi = Math.max(...hs), span = Math.max(hi - lo, 50), W = 300, H = 64;
    const xy = heights.map((v, i) => Number.isFinite(v) ? `${(i / (heights.length - 1) * W).toFixed(1)},${(H - (v - lo) / span * (H - 6) - 3).toFixed(1)}` : '').filter(Boolean);
    profile.innerHTML = `<svg viewBox="0 0 ${W} ${H}" preserveAspectRatio="none" role="img" aria-label="Height profile from ${Math.round(lo)} m to ${Math.round(hi)} m">`
      + `<path class="hk-area" d="M0,${H} L${xy.join(' L')} L${W},${H} Z"/><path class="hk-curve" d="M${xy.join(' L')}"/></svg>`;
    profile.append(mk('small', 'hk-hi', `${Math.round(hi)} m`), mk('small', 'hk-lo', `${Math.round(lo)} m`));
  }
  const setHeights = (hk: Hike, hs: number[]) => { heights = hs; heightsAre = hs.filter(Number.isFinite).length > 1 ? 'ok' : 'none'; drawStats(hk); };
  async function loadHeights(hk: Hike) {
    heightsAre = 'loading';
    const fileHeights = () => ownHeights(hk.points);
    if (hk.points.filter((p) => p[2] != null).length > hk.points.length * .8) return setHeights(hk, fileHeights());
    drawStats(hk);
    const q = hikeAsk.fresh();
    try {
      const hs = await profileHeights(hk.points, q.signal);
      if (hikeAsk.current(q.id) && shownCard === hk) setHeights(hk, hs.filter(Number.isFinite).length > 1 ? hs : fileHeights());
    } catch (e) {
      if (hikeAsk.current(q.id) && shownCard === hk && (e as Error).name !== 'AbortError') setHeights(hk, fileHeights());
    }
  }
  function showCard(hk: Hike) {
    shownCard = shown = hk; heights = []; title.textContent = 'Hikes'; sub.textContent = ''; backBtn.hidden = false;
    const s = signFor(hk.id, 'hk-sign big');
    cardSign.replaceChildren(...(s ? [s] : []));
    cardName.textContent = hk.name; cardStretch.textContent = hk.stretch;
    if (detent === 'peek') setDetent('mid');
    deleteBtn.hidden = !hk.id.startsWith('g:');
    cardNote.textContent = hk.id.startsWith('s:') ? ATTRIBUTION : 'From your GPX file. Heights © swisstopo where the file has none.';
    body.replaceChildren(cardView); body.scrollTop = 0; clearTimeout(typing); listAsk.drop();
    loadHeights(hk); showNetwork(false); drawTrail(hk); fitHike(hk);
  }
  ctx.listen(swapBtn, 'click', () => {
    const hk = shownCard;
    if (!hk) return;
    const flipped: Hike = { ...hk, points: [...hk.points].reverse(), stretch: hk.stretch.split(' – ').reverse().join(' – ') };
    if (hk.id.startsWith('g:')) {
      const next = mine.map((m) => (m.id === hk.id ? flipped : m));
      if (!isUnsaved(hk.id) && !writeMine(storage, next.filter((m) => !isUnsaved(m.id)))) { showToast('Could not save that on this device.'); return; }
      unsaved = unsaved.map((m) => (m.id === hk.id ? flipped : m)); mine = next; drawMine();
    }
    shownCard = shown = flipped; cardStretch.textContent = flipped.stretch;
    if (heightsAre === 'loading') loadHeights(flipped); else setHeights(flipped, heights.slice().reverse());
    drawTrail(flipped);
  });
  ctx.listen(deleteBtn, 'click', () => {
    const hk = shownCard;
    if (!hk || !confirm(`Delete “${hk.name}” from this device?`)) return;
    const next = mine.filter((m) => m.id !== hk.id);
    if (!isUnsaved(hk.id) && !writeMine(storage, next.filter((m) => !isUnsaved(m.id)))) { showToast('Could not delete it on this device.'); return; }
    unsaved = unsaved.filter((m) => m.id !== hk.id); mine = next; drawMine(); cardLayer.close();
  });
  ctx.listen(goBtn, 'click', () => {
    const hk = shownCard;
    if (!hk) return;
    const [lng, lat] = hk.points[0];
    hideSheet(true); cardLayer.closed(); listLayer.closed();
    if (!showDestinationJourney({ title: hk.id.startsWith('g:') ? 'Start of hike' : `Start of ${hk.name}`, lngLat: [lng, lat] })) openHikes();
  });

  const listHeader = () => { title.textContent = 'Hikes'; sub.textContent = 'Signed routes in Switzerland and your own'; };
  function showList() {
    pick++; shownCard = null; hikeAsk.drop(); loading = false; listHeader(); backBtn.hidden = true;
    body.replaceChildren(listView); drawMine(); showNetwork(true); drawTrail(null); shown = null; loadRoutes();
  }
  function openSheet() {
    if (!isOpen()) setDetent('mid');
    sheet.classList.add('open'); document.body.classList.add('hikes-open');
    if (!journey.dest) setField('to', 'Hikes');
  }
  function hideSheet(keepTrail = false) {
    pick++; clearTimeout(typing); listAsk.drop(); hikeAsk.drop(); loading = false;
    sheet.classList.remove('open'); document.body.classList.remove('hikes-open', 'hikes-full');
    if (!journey.dest && inputs.to.value === 'Hikes') setField('to', '');
    showNetwork(false);
    if (!keepTrail) { shown = null; drawTrail(null); }
    shownCard = null;
  }
  async function findHike(id: string): Promise<Hike | null> {
    const own = mine.find((hk) => hk.id === id);
    if (own) { hikeAsk.drop(); loading = false; return own; }
    if (!id.startsWith('s:')) return null;
    const q = hikeAsk.fresh(); loading = true; sub.textContent = 'Loading the route…';
    try {
      const hk = await routeHike(id.slice(2), q.signal);
      return hikeAsk.current(q.id) ? hk : null;
    } catch (e) {
      if (hikeAsk.current(q.id) && (e as Error).name !== 'AbortError') showToast('Could not load that route from swisstopo.');
      return null;
    } finally {
      if (hikeAsk.current(q.id)) { loading = false; if (!shownCard && isOpen()) listHeader(); }
    }
  }
  const cardPart = (id: string) => ({ d: id, h: 'hike/' + encodeURIComponent(id) });
  async function openHike(id: string) {
    const my = ++pick, hk = await findHike(id);
    if (my !== pick || !hk || !listLayer.isOpen()) return;
    showCard(hk); cardLayer.open(cardPart(id));
  }
  const listLayer: Layer = ctx.layer('hikes', { close: () => hideSheet(), reopen: () => { openSheet(); showList(); return true; } });
  const cardLayer: Layer = ctx.layer('hike', {
    within: ['hikes'], close: () => { if (listLayer.isOpen()) showList(); },
    reopen(p) {
      if (typeof p.d !== 'string') return false;
      const id = p.d, my = ++pick; openSheet();
      const known = mine.find((hk) => hk.id === id) || (shown?.id === id ? shown : null);
      if (known) { showCard(known); return true; }
      findHike(id).then((hk) => { if (my !== pick || !cardLayer.isOpen()) return; if (hk) showCard(hk); else { cardLayer.closed(); showList(); } });
      return true;
    },
  });
  ctx.readAddress(30, (url) => {
    if (url.hash === '#hikes') return [{ k: 'hikes', part: { h: 'hikes' } }];
    const m = url.hash.match(/^#hike\/(.+)$/);
    let id = '';
    try { id = m ? decodeURIComponent(m[1]) : ''; } catch { /* cut short */ }
    return id ? [{ k: 'hikes', part: { h: 'hikes' } }, { k: 'hike', part: cardPart(id) }] : [];
  });
  ctx.listen(backBtn, 'click', () => cardLayer.close());
  ctx.listen(closeBtn, 'click', () => listLayer.close());
  ctx.listen(clears.to, 'click', () => { if (isOpen()) { hideSheet(); cardLayer.closed(); listLayer.closed(); } });

  function openHikes(kept = shown) {
    openSheet(); listLayer.open({ h: 'hikes' });
    if (kept) { showCard(kept); cardLayer.open(cardPart(kept.id)); } else showList();
  }
  const category: SearchCategory = {
    key: 'hikes', label: 'Hikes', subtitle: 'Hiking routes and your GPX tracks',
    icon: { color: 'var(--sun)', fg: '#344D77', svg: `<path d="${GLYPH}"/>` },
    words: ['hike', 'hikes', 'hiking', 'wandern', 'wanderung', 'wanderweg', 'randonnée', 'escursione', 'trail', 'gpx'],
    enter() { exitCategory(); const kept = shown; if (journey.dest) endJourney(true); openHikes(kept); },
  };
  ctx.contribute('search.categories', category);
  ctx.contribute('journey.started', (d) => {
    if (isOpen()) { if (!planLayer.isOpen()) { hideSheet(); cardLayer.closed(); listLayer.closed(); } return; }
    if (shown && (Math.abs(d.lngLat[0] - shown.points[0][0]) > 1e-6 || Math.abs(d.lngLat[1] - shown.points[0][1]) > 1e-6)) { shown = null; drawTrail(null); }
  });
  ctx.contribute('journey.ended', () => { if (!isOpen()) { shown = null; drawTrail(null); } });

  ensureLayers(); map.on('styledata', ensureLayers);
  ctx.onDispose(() => {
    map.off('styledata', ensureLayers); trail = EMPTY; netShown = false;
    try {
      for (const id of [...LAYER_IDS].reverse()) if (map.getLayer(id)) map.removeLayer(id);
      for (const id of [SRC, NET]) if (map.getSource(id)) map.removeSource(id);
    } catch { /* map torn down */ }
  });
}
