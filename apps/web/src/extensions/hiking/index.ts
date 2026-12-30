import { incomingLink } from '../../incoming.ts';
import * as maplibregl from 'maplibre-gl';
import { mk } from '../../dom.ts';
import { h, kBtn } from '../../app/sheet.ts';
import { map } from '../../app/map.ts';
import { publicMap } from '../../app/search-map.ts';
import { publicPoint } from '../../public-points.ts';
import { mapBarSpace } from '../../app/map-bar.ts';
import { mapSpace } from '../../app/map-space.ts';
import { overDraped } from '../../app/terrain.ts';
import { lookIs13 } from '../../shell/look.ts';
import { setField, showDestinationJourney, topUiBottom } from '../../app/trip-ends.ts';
import { clears, inputs } from '../../app/search.ts';
import { endJourney } from '../../app/routing.ts';
import { planLayer } from '../../app/journey-nav.ts';
import { journey } from '../../app/state.ts';
import { exitCategory } from '../../app/categories.ts';
import { showToast } from '../../toast.ts';
import { lengthKm, type LngLat } from '../../geo.ts';
import { hereNow, takenFix, whenLocated } from '../../app/location.ts';
import { nowMs } from '../../now.ts';
import { SETTINGS } from '../../settings.ts';
import { loadRules, rulesNow } from '../../rules.ts';
import { swissDate, swissHm } from '../../swiss-time.ts';
import { attrs, dropMap, hashId, mapOn, type ExtensionContext } from '../host.ts';
import {
  climb,
  decodeGpx,
  formatDuration,
  hikeKm,
  hikeMinutes,
  joinParts,
  keptGapKm,
  fileProfile,
  ownKms,
  parseGpx,
  PROFILE_POINTS,
  profileKms,
  routeSign,
  splitTitle,
  thin,
  thinHike,
  toLv95,
  type HikePoint,
} from './hikes.ts';
import { follow, trail as hikeTrail, type Heights, type Walk } from './progress.ts';
import { TRIP } from '../../shell/trip-seam.ts';

const API = 'https://api3.geo.admin.ch/rest/services',
  ROUTES = 'ch.astra.wanderland';
const ATTRIBUTION = 'Routes © FEDRO, cantons, SchweizMobil · heights © swisstopo';
const GLYPH = 'M2.5 19.5l6.5-11 4.5 7 2.5-3.5 5.5 7.5zM9 8.5V3.5l3.5 1.5L9 6.5';
const KEEP_POINTS = 1500,
  KEEP_CHARS = 2e6,
  H = 64,
  TICK_MS = 30_000,
  SRC = 'hike',
  NET = 'hike-net';
const LAYER_IDS = ['hike-net', 'hike-casing', 'hike-line', 'hike-ends', 'hike-label'];
const EMPTY: GeoJSON.FeatureCollection = { type: 'FeatureCollection', features: [] };
interface RouteRow {
  id: string;
  name: string;
  stretch: string;
}
interface Hike extends RouteRow {
  points: HikePoint[];
  gapKm?: number;
}
async function getJson<T>(path: string, signal: AbortSignal, init?: RequestInit): Promise<T> {
  const url = `${API}/${path}`,
    r = await fetch(url, { ...init, signal });
  if (!r.ok) throw new Error(`${r.status} ${url}`);
  return r.json() as Promise<T>;
}
const qs = (p: Record<string, string>) => new URLSearchParams(p).toString(),
  isGpx = (id: string) => id.startsWith('g:');
const isAbort = (e: unknown) => (e as Error).name === 'AbortError';
const rowOf = (id: string, label: string): RouteRow => ({
  id: 's:' + id,
  ...splitTitle(label.replace(/<[^>]*>/g, '')),
});
const routesInView = async (signal: AbortSignal): Promise<RouteRow[]> => {
  const b = map.getBounds(),
    c = map.getCanvas(),
    box = [b.getWest(), b.getSouth(), b.getEast(), b.getNorth()].map((v) => v.toFixed(5)).join(',');
  const q = qs({
    geometry: box,
    geometryType: 'esriGeometryEnvelope',
    layers: 'all:' + ROUTES,
    mapExtent: box,
    imageDisplay: `${c.clientWidth},${c.clientHeight},96`,
    tolerance: '0',
    sr: '4326',
    returnGeometry: 'false',
    limit: '50',
    lang: 'en',
  });
  return (
    await getJson<{ results: { featureId: string; attributes: { label: string } }[] }>(
      `api/MapServer/identify?${q}`,
      signal,
    )
  ).results.map((r) => rowOf(String(r.featureId), r.attributes.label));
};
const searchRoutes = async (text: string, signal: AbortSignal): Promise<RouteRow[]> =>
  (
    await getJson<{ results: { attrs: { featureId: string; label: string } }[] }>(
      `api/SearchServer?${qs({ type: 'featuresearch', features: ROUTES, searchText: text, sr: '4326', limit: '30' })}`,
      signal,
    )
  ).results.map((r) => rowOf(r.attrs.featureId, r.attrs.label));
async function routeHike(featureId: string, signal: AbortSignal): Promise<Hike> {
  const j = await getJson<{
    feature: { geometry: GeoJSON.LineString | GeoJSON.MultiLineString; properties: { label: string } };
  }>(`api/MapServer/${ROUTES}/${encodeURIComponent(featureId)}?geometryFormat=geojson&sr=4326&lang=en`, signal);
  await loadRules();
  const g = j.feature.geometry,
    points = joinParts((g.type === 'LineString' ? [g.coordinates] : g.coordinates) as LngLat[][]);
  if (points.length < 2) throw new Error('A route without a line: ' + featureId);
  return { ...rowOf(featureId, j.feature.properties.label), points };
}
const measured = (hs: number[], kms: number[]): Heights =>
  ((ok) => ({ hs: hs.filter(ok), kms: kms.filter((_, i) => ok(hs[i])) }))(Number.isFinite);
async function profileHeights(points: readonly HikePoint[], signal: AbortSignal): Promise<Heights> {
  const geom = JSON.stringify({
    type: 'LineString',
    coordinates: thin(points, PROFILE_POINTS).map(([lng, lat]) => toLv95(lng, lat)),
  });
  const at = await getJson<{ dist: number; alts: { COMB?: number; DTM2?: number; DTM25?: number } }[]>(
    'profile.json',
    signal,
    {
      method: 'POST',
      body: qs({ geom, sr: '2056', nb_points: String(PROFILE_POINTS) }),
      headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    },
  );
  return measured(
    at.map((p) => p.alts.COMB ?? p.alts.DTM2 ?? p.alts.DTM25 ?? NaN),
    profileKms(
      points,
      at.map((p) => p.dist),
    ),
  );
}
type Storage = ExtensionContext['storage'];
const round = (v: number, d: number) => Math.round(v * 10 ** d) / 10 ** d;
const isPoint = (p: unknown) =>
  Array.isArray(p) &&
  (p.length === 2 || p.length === 3) &&
  p.every(Number.isFinite) &&
  Math.abs(p[0]) <= 180 &&
  Math.abs(p[1]) <= 90;
const isHike = (x: Partial<Hike> | null): x is Hike =>
  !!x &&
  typeof x.id === 'string' &&
  isGpx(x.id) &&
  typeof x.name === 'string' &&
  typeof x.stretch === 'string' &&
  Array.isArray(x.points) &&
  x.points.length > 1 &&
  x.points.every(isPoint) &&
  (x.gapKm === undefined || Number.isFinite(x.gapKm));
function readMine(s: Storage): Hike[] {
  try {
    const l = JSON.parse(s.get('hikes') || '[]');
    return Array.isArray(l) ? l.filter(isHike) : [];
  } catch {
    return [];
  }
}
const writeMine = (s: Storage, list: Hike[]) => s.set('hikes', JSON.stringify(list));
let trail: GeoJSON.FeatureCollection = EMPTY,
  netShown = false;
function trailData(hk: Hike | null): GeoJSON.FeatureCollection {
  if (!hk) return EMPTY;
  const pts = hk.points.map((p) => [p[0], p[1]]);
  const pt = (coordinates: number[], kind: string, label: string): GeoJSON.Feature => ({
    type: 'Feature',
    properties: { kind, label },
    geometry: { type: 'Point', coordinates },
  });
  return {
    type: 'FeatureCollection',
    features: [
      { type: 'Feature', properties: { kind: 'line' }, geometry: { type: 'LineString', coordinates: pts } },
      pt(pts.at(-1)!, 'end', 'End'),
      pt(pts[0], 'start', 'Start'),
    ],
  };
}
function ensureLayers() {
  try {
    if (!map.getSource('route')) return;
    if (!map.getSource(NET))
      map.addSource(NET, {
        type: 'raster',
        tileSize: 256,
        maxzoom: 16,
        attribution: '© swisstopo, SchweizMobil',
        tiles: [`https://wmts.geo.admin.ch/1.0.0/${ROUTES}/default/current/3857/{z}/{x}/{y}.png`],
      });
    if (!map.getSource(SRC)) map.addSource(SRC, { type: 'geojson', data: trail });
    const before = map.getLayersOrder().find((id) => id.startsWith('route-')),
      cap = { 'line-cap': 'round', 'line-join': 'round' } as const;
    const isEnd: maplibregl.ExpressionSpecification = ['==', ['get', 'kind'], 'end'];
    const isLine: maplibregl.ExpressionSpecification = ['==', ['get', 'kind'], 'line'],
      notLine: maplibregl.ExpressionSpecification = ['!=', ['get', 'kind'], 'line'];
    const lw = (a: number, b: number): maplibregl.ExpressionSpecification => [
      'interpolate',
      ['linear'],
      ['zoom'],
      9,
      a,
      16,
      b,
    ];
    const specs: maplibregl.LayerSpecification[] = [
      {
        id: 'hike-net',
        type: 'raster',
        source: NET,
        layout: { visibility: netShown ? 'visible' : 'none' },
        paint: { 'raster-opacity': 0.6 },
      },
      {
        id: 'hike-casing',
        type: 'line',
        source: SRC,
        filter: isLine,
        layout: cap,
        paint: { 'line-color': '#ffffff', 'line-width': lw(5, 10) },
      },
      {
        id: 'hike-line',
        type: 'line',
        source: SRC,
        filter: isLine,
        layout: cap,
        paint: { 'line-color': '#C55A82', 'line-width': lw(3, 6) },
      },
      {
        id: 'hike-ends',
        type: 'circle',
        source: SRC,
        filter: notLine,
        paint: {
          'circle-radius': 7,
          'circle-color': ['case', isEnd, '#C55A82', '#ffffff'],
          'circle-stroke-color': ['case', isEnd, '#ffffff', '#C55A82'],
          'circle-stroke-width': 3,
        },
      },
      {
        id: 'hike-label',
        type: 'symbol',
        source: SRC,
        filter: notLine,
        layout: {
          'text-field': ['get', 'label'],
          'text-font': ['Frutiger Neue Regular'],
          'text-size': 13,
          'text-anchor': 'top',
          'text-offset': [0, 1],
          'text-allow-overlap': true,
        },
        paint: { 'text-color': '#C55A82', 'text-halo-color': '#ffffff', 'text-halo-width': 1.6 },
      },
    ];
    // (new look: what is no line stands over all that lies on the land; between two such layers it would have the land drawn twice in every picture)
    for (const s of specs)
      if (!map.getLayer(s.id)) map.addLayer(s, lookIs13() && s.type !== 'line' ? overDraped() : before);
  } catch {
    /* style loading */
  }
}
const drawTrail = (hk: Hike | null) => {
  trail = trailData(hk);
  (map.getSource(SRC) as maplibregl.GeoJSONSource | undefined)?.setData(trail);
};
const showNetwork = (on: boolean) => {
  netShown = on;
  if (map.getLayer(NET)) map.setLayoutProperty(NET, 'visibility', on ? 'visible' : 'none');
};
function fitHike(hk: Hike) {
  const [p0] = hk.points,
    b = hk.points.reduce(
      (bb, p) => bb.extend([p[0], p[1]]),
      new maplibregl.LngLatBounds([p0[0], p0[1]], [p0[0], p0[1]]),
    );
  const padding =
    window.innerWidth >= 700
      ? { top: 90, bottom: 40, left: mapSpace.sheet + 16, right: 40 }
      : { top: 110, bottom: (document.getElementById('hikeSheet')?.offsetHeight ?? 0) + 48, left: 36, right: 36 };
  map.setPadding({ top: 0, bottom: 0, left: 0, right: 0 });
  map.fitBounds(b, { padding, maxZoom: 15, bearing: 0, pitch: 0, duration: 700 });
}
const svg = (d: string) => `<svg viewBox="0 0 24 24" aria-hidden="true"><path d="${d}"/></svg>`;
const ICON = {
  back: svg('M15 5l-7 7 7 7'),
  close: svg('M6 6l12 12M18 6L6 18'),
  go: svg('M12 3l8 8-8 8M20 11H4'),
  file: svg('M14 3H7a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2h10a2 2 0 0 0 2-2V8zM14 3v5h5M12 18v-6M9 15l3 3 3-3'),
  swap: svg('M7 4v16M4 7l3-3 3 3M17 20V4M14 17l3 3 3-3'),
  trash: svg('M4 7h16M9 7V4h6v3M6 7l1 13h10l1-13'),
  hike: svg(GLYPH),
};
const signFor = (id: string, cls = 'hk-sign'): HTMLElement | null => {
  const r = routeSign(id);
  return r
    ? attrs(mk('span', cls + (r.n > 99 ? ' d3' : ''), String(r.n)), {
        role: 'img',
        'aria-label': `${r.kind} route ${r.n}`,
      })
    : null;
};
const btn = (cls: string, label: string, icon: string, text?: string): HTMLButtonElement => {
  const b = Object.assign(mk('button', cls), { type: 'button', innerHTML: icon });
  if (text) b.append(mk('span', null, text));
  else b.setAttribute('aria-label', label);
  return b;
};
export function activate(ctx: ExtensionContext): void {
  const { signal, storage } = ctx;
  let mine = readMine(storage),
    unsaved: Hike[] = [],
    shown: Hike | null = null,
    shownCard: Hike | null = null,
    loading = false;
  let typing = 0,
    pick = 0,
    heights: Heights = { hs: [], kms: [] },
    heightsAre: 'loading' | 'ok' | 'none' = 'loading';
  let trek: { hike: Hike; path: ReturnType<typeof hikeTrail>; walk: Walk | null } | null = null,
    drawn = '';
  const isUnsaved = (id: string) => unsaved.some((u) => u.id === id),
    findMine = (id: string) => mine.find((hk) => hk.id === id);
  const channel = () => {
    let n = 0,
      ac: AbortController | null = null;
    return {
      fresh() {
        ac?.abort();
        ac = new AbortController();
        if (signal.aborted) ac.abort();
        return { id: ++n, signal: ac.signal };
      },
      current: (id: number) => id === n && !signal.aborted,
      drop() {
        n++;
        ac?.abort();
      },
    };
  };
  const listAsk = channel(),
    hikeAsk = channel();
  const stopPending = () => {
    clearTimeout(typing);
    listAsk.drop();
    hikeAsk.drop();
  };
  const clearTrail = () => {
    shown = null;
    drawTrail(null);
  };
  const backBtn = btn('ps-btn', 'All hikes', ICON.back),
    closeBtn = btn('ps-btn', 'Close', ICON.close),
    title = mk('b', null, 'Hikes');
  const sub = mk('small'),
    body = mk('div', 'ps-body'),
    handle = Object.assign(h('button', 'sheet-handle', mk('span')), { type: 'button' });
  const top = h(
    'div',
    'ps-top',
    handle,
    h('div', 'ps-head hk-head', backBtn, h('div', 'ps-title', title, sub), closeBtn),
  );
  const file = Object.assign(mk('input'), { type: 'file', accept: '.gpx,application/gpx+xml', hidden: true });
  const sheet = attrs(Object.assign(h('section', 'kj psheet hk-sheet', top, body, file), { id: 'hikeSheet' }), {
    'aria-label': 'Hikes',
  });
  const mapFoot = document.querySelector('body > .map-foot');
  if (mapFoot) sheet.prepend(mapFoot.cloneNode(true));
  document.getElementById('searchWrap')!.before(sheet);
  type Detent = 'peek' | 'mid' | 'full';
  let detent: Detent = 'mid',
    startY = 0,
    startH = 0,
    dragging = false;
  const wide = () => window.innerWidth >= 700,
    isOpen = () => sheet.classList.contains('open');
  const fullPx = () => Math.max(260, window.innerHeight - topUiBottom() - 10);
  const heightOf = (d: Detent) =>
    d === 'peek'
      ? Math.min(fullPx(), 168 + mapBarSpace())
      : d === 'full'
        ? fullPx()
        : Math.min(window.innerHeight * 0.6, top.offsetHeight + body.scrollHeight + 12 + mapBarSpace());
  function setDetent(d: Detent) {
    const fixed = !wide() && d !== 'mid';
    [detent, sheet.dataset.detent, sheet.style.height, sheet.style.maxHeight] = [
      d,
      d,
      fixed ? `${heightOf(d)}px` : '',
      fixed ? 'none' : '',
    ];
    document.body.classList.toggle('hikes-full', isOpen() && d === 'full' && !wide());
    handle.setAttribute('aria-label', d === 'full' ? 'Show more of the map' : 'Show more of the list');
  }
  const touch1 = (e: Event) =>
    !wide() && (e as TouchEvent).touches.length === 1 ? (e as TouchEvent).touches[0] : null;
  ctx.listen(handle, 'click', () => setDetent(detent === 'full' ? 'mid' : 'full'));
  ctx.listen(window, 'resize', () => {
    if (isOpen()) setDetent(detent);
  });
  ctx.listen(
    top,
    'touchstart',
    (e) => {
      const t = touch1(e);
      if (t) [startY, startH, dragging] = [t.clientY, sheet.getBoundingClientRect().height, false];
    },
    { passive: true },
  );
  ctx.listen(
    top,
    'touchmove',
    (e) => {
      const t = touch1(e);
      if (!t) return;
      const dy = t.clientY - startY;
      if (!dragging && Math.abs(dy) < 6) return;
      dragging = true;
      if (e.cancelable) e.preventDefault();
      Object.assign(sheet.style, {
        transition: 'none',
        maxHeight: 'none',
        height: `${Math.max(heightOf('peek') - 40, Math.min(fullPx(), startH - dy))}px`,
      });
    },
    { passive: false },
  );
  ctx.listen(top, 'touchend', () => {
    if (!dragging) return;
    [dragging, sheet.style.transition] = [false, ''];
    const ht = sheet.getBoundingClientRect().height;
    setDetent(
      (['peek', 'mid', 'full'] as Detent[]).reduce((a, b) =>
        Math.abs(heightOf(b) - ht) < Math.abs(heightOf(a) - ht) ? b : a,
      ),
    );
  });
  const search = attrs(
    Object.assign(mk('input', 'hk-search'), {
      type: 'search',
      placeholder: 'Search hiking routes',
      enterKeyHint: 'search',
    }),
    { 'aria-label': 'Search hiking routes' },
  );
  const importBtn = btn('ps-action', 'Import a GPX file', ICON.file, 'Import GPX'),
    mineBox = mk('div'),
    foundBox = attrs(mk('div'), { 'aria-live': 'polite' });
  const listView = h(
    'div',
    'hk-list',
    search,
    h('div', 'ps-actions', importBtn),
    mineBox,
    foundBox,
    mk('p', 'ps-attr', ATTRIBUTION),
  );
  const rowButton = (id: string, name: string, line: string, onClick: () => void) =>
    h(
      'li',
      'ps-row',
      kBtn(
        'ps-row-btn',
        null,
        onClick,
        signFor(id) || Object.assign(mk('span', 'hk-row-icon'), { innerHTML: ICON.hike }),
        Object.assign(h('span', 'ps-row-text', mk('b', 'ps-name', name), line && mk('span', 'ps-line', line)), {
          translate: false,
        }),
      ),
    );
  const makeSection = (heading: string, rows: HTMLElement[], empty?: string) =>
    h(
      'div',
      'hk-section',
      mk('h2', 'hk-h', heading),
      rows.length ? attrs(h('ul', null, ...rows), { role: 'list' }) : empty ? mk('p', 'ps-empty', empty) : null,
    );
  const drawMine = () => {
    const q = search.value.trim().toLowerCase(),
      yours = q ? mine.filter((hk) => `${hk.name} ${hk.stretch}`.toLowerCase().includes(q)) : mine;
    mineBox.replaceChildren(
      ...(yours.length
        ? [
            makeSection(
              'Your hikes',
              yours.map((hk) =>
                rowButton(
                  hk.id,
                  hk.name,
                  [hk.stretch, `${hikeKm(hk.points, hk.gapKm).toFixed(1)} km`].filter(Boolean).join(' · '),
                  () => openHike(hk.id),
                ),
              ),
            ),
          ]
        : []),
    );
  };
  const drawFound = (heading: string, rows: RouteRow[] | null, empty: string) =>
    foundBox.replaceChildren(
      makeSection(
        heading,
        rows ? rows.map((r) => rowButton(r.id, r.name, r.stretch, () => openHike(r.id))) : [],
        rows ? empty : 'Loading…',
      ),
    );
  async function loadRoutes() {
    clearTimeout(typing);
    if (!isOpen() || shownCard) return;
    const text = search.value.trim();
    drawMine();
    if (!text && !publicMap()) {
      listAsk.drop();
      return drawFound('On the map', [], 'Search hiking routes');
    }
    if (!text && map.getZoom() < 9) {
      listAsk.drop();
      return drawFound('On the map', [], 'Zoom in to see the hiking routes here, or search for one.');
    }
    const q = listAsk.fresh(),
      heading = text ? 'Routes' : 'On the map';
    drawFound(heading, null, '');
    try {
      const rows = text ? await searchRoutes(text, q.signal) : await routesInView(q.signal),
        seen = new Set<string>();
      if (!listAsk.current(q.id)) return;
      drawFound(
        heading,
        rows.filter((r) => !seen.has(r.id) && seen.add(r.id)),
        text ? 'No hiking route by that name.' : 'No signed hiking route here. Move the map, or search for one.',
      );
    } catch (e) {
      if (!listAsk.current(q.id) || isAbort(e)) return;
      drawFound('On the map', [], 'Could not reach swisstopo. Check the connection and try again.');
    }
  }
  ctx.listen(search, 'input', () => {
    clearTimeout(typing);
    typing = window.setTimeout(loadRoutes, 300);
  });
  ctx.listen(search, 'keydown', (e) => {
    if ((e as KeyboardEvent).key !== 'Enter') return;
    loadRoutes();
    search.blur();
  });
  const onMove = () => {
    if (isOpen() && !shownCard) showNetwork(publicMap());
    if (!loading && !search.value.trim() && !document.body.classList.contains('places-open')) loadRoutes();
  };
  ctx.listen(importBtn, 'click', () => file.click());
  ctx.listen(file, 'change', async () => {
    const f = file.files?.[0];
    file.value = '';
    if (!f) return;
    if (f.size > 50e6) return void showToast('That file is too big for a hike.');
    const my = ++pick;
    let gpx: ReturnType<typeof parseGpx> = null;
    try {
      await loadRules();
      gpx = parseGpx(decodeGpx(new Uint8Array(await f.arrayBuffer())));
    } catch {
      /* unreadable */
    }
    if (signal.aborted) return;
    if (!gpx) return void showToast('No track found in that file.');
    const { name, stretch } = splitTitle(gpx.name || f.name.replace(/\.gpx$/i, ''));
    const kept = thinHike(gpx.points, KEEP_POINTS).map(
      ([lng, lat, ele]): HikePoint =>
        ele == null ? [round(lng, 6), round(lat, 6)] : [round(lng, 6), round(lat, 6), round(ele, 1)],
    );
    const gapKm = round(keptGapKm(gpx.points, gpx.gapKm, kept), 3);
    const hk: Hike = {
        id: 'g:' + Date.now().toString(36) + Math.random().toString(36).slice(2, 6),
        name: name || 'Hike',
        stretch,
        points: kept,
        ...(gapKm ? { gapKm } : {}),
      },
      saved = readMine(storage);
    if (JSON.stringify([hk, ...saved]).length > KEEP_CHARS)
      return void showToast('No room for more hikes on this device. Delete one of yours to import another.', 6000);
    if (!writeMine(storage, [hk, ...saved])) {
      unsaved = [hk, ...unsaved];
      showToast('Not enough room on this device to keep it: it is here until you close the app.');
    }
    mine = [hk, ...unsaved, ...saved].filter((m, i, all) => all.findIndex((o) => o.id === m.id) === i);
    drawMine();
    if (my === pick) openHike(hk.id);
  });
  const stats = mk('div', 'hk-stats'),
    nowLine = Object.assign(mk('p', 'hk-now'), { hidden: true }),
    profile = mk('div', 'hk-profile'),
    here = Object.assign(mk('i', 'hk-here'), { hidden: true }),
    cardNote = mk('p', 'ps-attr');
  const goBtn = btn('ps-action primary', 'Directions to the start', ICON.go, 'Directions'),
    swapBtn = btn('ps-action', 'Walk it the other way', ICON.swap, 'Reverse');
  const deleteBtn = btn('ps-action', 'Delete this hike', ICON.trash, 'Delete'),
    cardSign = mk('span'),
    cardName = mk('h2', 'ps-card-title'),
    cardStretch = mk('p', 'ps-summary');
  const cardView = h(
    'div',
    'hk-card',
    Object.assign(h('div', 'ps-card-head', h('div', 'hk-name-row', cardSign, cardName), cardStretch), {
      translate: false,
    }),
    stats,
    nowLine,
    profile,
    h('div', 'ps-actions', goBtn, swapBtn, deleteBtn),
    cardNote,
  );
  const stat = (v: string, l: string) => h('div', 'hk-stat', mk('b', null, v), mk('small', null, l));
  let loadingRules = false,
    retryProfile = false;
  async function prepareRules() {
    loadingRules = true;
    try {
      await loadRules();
    } catch {
      return; // keep the whole hike visible and retry on the next fix
    } finally {
      loadingRules = false;
    }
    if (signal.aborted) return;
    if (retryProfile && shownCard) void loadHeights(shownCard);
    else noteFix();
  }
  ctx.listen(window, 'online', () => {
    if (retryProfile && shownCard && !loadingRules) void prepareRules();
  });
  function updateWalk(hk: Hike) {
    const fix = hereNow() && takenFix(),
      ask = rulesNow();
    if (!ask) {
      if (fix && !loadingRules) void prepareRules();
      return null;
    }
    if (trek?.hike !== hk) {
      if (
        trek?.hike.id === hk.id &&
        trek.hike.gapKm === hk.gapKm &&
        JSON.stringify(trek.hike.points) === JSON.stringify(hk.points)
      )
        trek.hike = hk; // reloaded
      else trek = { hike: hk, path: hikeTrail(hk.points, hk.gapKm), walk: null };
    }
    if (!fix && !trek.walk) return null;
    // GPS timestamps use the device clock, even with a simulated journey clock.
    trek.walk = follow(ask, trek.path, trek.walk, fix, Date.now(), heights, SETTINGS.prefs().walkKmh);
    return trek.walk;
  }
  function noteFix() {
    if (shownCard) drawStats(shownCard);
    else if (shown) updateWalk(shown);
  }
  type Now = { say: string[]; stats?: [string, string][]; fraction?: number; height?: number };
  function nowOn(hk: Hike): Now | null {
    const w = updateWalk(hk);
    if (w?.waiting) return { say: ['Waiting for GPS…'] };
    if (w?.off == null) return null;
    const p = w.progress;
    if (!p) return { say: [w.off ? 'Off the trail' : 'Walk on a little to see how far is left.'] };
    const c = p.climb,
      marker = { fraction: p.fraction, height: c?.height };
    if (p.arrived) return { say: [p.reverse ? 'You have reached the start.' : 'You have reached the end.'], ...marker };
    const min = c?.minutes,
      none = heightsAre === 'loading' ? '…' : '–';
    const now = nowMs(),
      there = min == null ? NaN : Math.ceil((now + min * 60_000) / 300_000) * 300_000;
    const gone = `${p.gone.toFixed(1)} km from the ${p.reverse ? 'end' : 'start'}`;
    return {
      say: [...(w.off ? ['Off the trail'] : []), gone, ...(min == null ? [] : [`${formatDuration(min)} to go`])],
      ...marker,
      stats: [
        [`${p.left.toFixed(1)} km`, 'Still to go'],
        [c ? `${c.up} m` : none, 'Still up'],
        [c ? `${c.down} m` : none, 'Still down'],
        [
          min == null ? none : swissDate(there) === swissDate(now) ? swissHm(there) : '–',
          p.reverse ? 'At the start' : 'Arrival',
        ],
      ],
    };
  }
  const profileY = (v: number) =>
    ((lo, hi) => H - ((v - lo) / Math.max(hi - lo, 50)) * (H - 6) - 3)(
      Math.min(...heights.hs),
      Math.max(...heights.hs),
    );
  function drawStats(hk: Hike) {
    const km = hikeKm(hk.points, hk.gapKm),
      c = heightsAre === 'ok' ? climb(heights.hs) : null,
      none = heightsAre === 'loading' ? '…' : '–',
      now = nowOn(hk);
    const rows = now?.stats ?? [
      [`${km.toFixed(1)} km`, 'Distance'],
      [c ? `${c.up} m` : none, 'Up'],
      [c ? `${c.down} m` : none, 'Down'],
      [heightsAre === 'loading' ? '…' : formatDuration(hikeMinutes(km, c?.up ?? 0, c?.down ?? 0)), 'Walking time'],
    ];
    const text = JSON.stringify([rows, now?.say]);
    if (text !== drawn) {
      stats.replaceChildren(...rows.map(([v, l]) => stat(v, l)));
      nowLine.replaceChildren(...(now?.say ?? []).flatMap((x, i) => [...(i ? [' · '] : []), mk('span', null, x)]));
      [drawn, nowLine.hidden] = [text, !now];
    }
    here.hidden = now?.height == null;
    if (now?.height != null)
      Object.assign(here.style, {
        left: `${now.fraction! * 100}%`,
        top: `${profileY(now.height)}px`,
      });
  }
  function drawProfile(hk: Hike) {
    const { hs, kms } = heights,
      W = 300;
    profile.replaceChildren();
    if (hs.length < 2) return;
    const lo = Math.min(...hs),
      hi = Math.max(...hs),
      whole = lengthKm(hk.points) || 1;
    const xy = hs.map((v, i) => `${((kms[i] / whole) * W).toFixed(1)},${profileY(v).toFixed(1)}`),
      [x0, x1] = [xy[0], xy.at(-1)!].map((p) => p.split(',')[0]);
    profile.innerHTML =
      `<svg viewBox="0 0 ${W} ${H}" preserveAspectRatio="none" role="img" aria-label="Height profile from ${Math.round(lo)} m to ${Math.round(hi)} m">` +
      `<path class="hk-area" d="M${x0},${H} L${xy.join(' L')} L${x1},${H} Z"/><path class="hk-curve" d="M${xy.join(' L')}"/></svg>`;
    profile.append(mk('small', 'hk-hi', `${Math.round(hi)} m`), mk('small', 'hk-lo', `${Math.round(lo)} m`), here);
  }
  const setHeights = (hk: Hike, hs: Heights) => {
    [heights, heightsAre] = [hs, hs.hs.length > 1 ? 'ok' : 'none'];
    drawProfile(hk);
    drawStats(hk);
  };
  async function loadHeights(hk: Hike) {
    retryProfile = false;
    heightsAre = 'loading';
    if (!rulesNow()) {
      drawStats(hk);
      try {
        await loadRules();
      } catch {
        // Keep distance visible and retry the decision locally when rules become available.
        if (!signal.aborted && shownCard === hk) retryProfile = true;
        return;
      }
      if (signal.aborted || shownCard !== hk) return;
    }
    const { hs, measure } = fileProfile(hk.points, isGpx(hk.id));
    const fileHeights = measured(hs, hs.length ? ownKms(hk.points) : []);
    if (!measure) return setHeights(hk, fileHeights);
    drawProfile(hk);
    drawStats(hk);
    const q = hikeAsk.fresh();
    try {
      const hs = await profileHeights(hk.points, q.signal);
      if (hikeAsk.current(q.id) && shownCard === hk) setHeights(hk, hs.hs.length > 1 ? hs : fileHeights);
    } catch (e) {
      if (hikeAsk.current(q.id) && shownCard === hk && !isAbort(e)) setHeights(hk, fileHeights);
    }
  }
  function showCard(hk: Hike) {
    [shownCard, shown, heights, title.textContent, sub.textContent, backBtn.hidden] = [
      hk,
      hk,
      { hs: [], kms: [] },
      'Hikes',
      '',
      false,
    ];
    [cardName.textContent, cardStretch.textContent, deleteBtn.hidden, body.scrollTop] = [
      hk.name,
      hk.stretch,
      !isGpx(hk.id),
      0,
    ];
    cardNote.textContent = isGpx(hk.id) ? 'GPX' : ATTRIBUTION;
    const s = signFor(hk.id, 'hk-sign big');
    cardSign.replaceChildren(...(s ? [s] : []));
    if (detent === 'peek') setDetent('mid');
    body.replaceChildren(cardView);
    clearTimeout(typing);
    listAsk.drop();
    loadHeights(hk);
    showNetwork(false);
    drawTrail(hk);
    fitHike(hk);
  }
  const updateMine = (id: string, mapFn: (list: Hike[]) => Hike[], failMsg: string) => {
    const next = mapFn(mine);
    if (
      !isUnsaved(id) &&
      !writeMine(
        storage,
        next.filter((m) => !isUnsaved(m.id)),
      )
    ) {
      showToast(failMsg);
      return false;
    }
    [unsaved, mine] = [mapFn(unsaved), next];
    drawMine();
    return true;
  };
  ctx.listen(swapBtn, 'click', () => {
    const hk = shownCard;
    if (!hk) return;
    const flipped: Hike = {
      ...hk,
      points: [...hk.points].reverse(),
      stretch: hk.stretch.split(' – ').reverse().join(' – '),
    };
    if (
      isGpx(hk.id) &&
      !updateMine(hk.id, (l) => l.map((m) => (m.id === hk.id ? flipped : m)), 'Could not save that on this device.')
    )
      return;
    trek = null;
    [shownCard, shown, cardStretch.textContent] = [flipped, flipped, flipped.stretch];
    const whole = lengthKm(hk.points);
    if (heightsAre === 'loading') loadHeights(flipped);
    else setHeights(flipped, { hs: heights.hs.slice().reverse(), kms: heights.kms.map((x) => whole - x).reverse() });
    drawTrail(flipped);
  });
  ctx.listen(deleteBtn, 'click', () => {
    const hk = shownCard;
    if (!hk || !confirm(`Delete “${hk.name}” from this device?`)) return;
    if (updateMine(hk.id, (l) => l.filter((m) => m.id !== hk.id), 'Could not delete it on this device.'))
      cardLayer.close();
  });
  ctx.listen(goBtn, 'click', () => {
    const hk = shownCard;
    if (!hk) return;
    closeAll(true);
    const start: LngLat = [hk.points[0][0], hk.points[0][1]];
    if (
      !showDestinationJourney({
        title: isGpx(hk.id) ? 'Start of hike' : `Start of ${hk.name}`,
        lngLat: isGpx(hk.id) ? start : publicPoint(start),
      })
    )
      openHikes();
  });
  const listHeader = () => {
    [title.textContent, sub.textContent] = ['Hikes', 'Signed routes in Switzerland and your own'];
  };
  function showList() {
    [pick, shownCard, shown, loading, backBtn.hidden] = [pick + 1, null, null, false, true];
    hikeAsk.drop();
    listHeader();
    body.replaceChildren(listView);
    drawMine();
    showNetwork(publicMap());
    drawTrail(null);
    loadRoutes();
  }
  function openSheet() {
    if (!isOpen()) setDetent('mid');
    sheet.classList.add('open');
    document.body.classList.add('hikes-open');
    if (!journey.dest) setField('to', 'Hikes');
  }
  function hideSheet(keepTrail = false) {
    [pick, loading, shownCard] = [pick + 1, false, null];
    stopPending();
    sheet.classList.remove('open');
    document.body.classList.remove('hikes-open', 'hikes-full');
    if (!journey.dest && inputs.to.value === 'Hikes') setField('to', '');
    showNetwork(false);
    if (!keepTrail) clearTrail();
  }
  const closeAll = (keepTrail = false) => {
    hideSheet(keepTrail);
    cardLayer.closed();
    listLayer.closed();
  };
  async function findHike(id: string): Promise<Hike | null> {
    const own = findMine(id);
    if (own) {
      hikeAsk.drop();
      loading = false;
      return own;
    }
    if (!id.startsWith('s:')) return null;
    const q = hikeAsk.fresh();
    [loading, sub.textContent] = [true, 'Loading the route…'];
    try {
      const hk = await routeHike(id.slice(2), q.signal);
      return hikeAsk.current(q.id) ? hk : null;
    } catch (e) {
      if (hikeAsk.current(q.id) && !isAbort(e)) showToast('Could not load that route from swisstopo.');
      return null;
    } finally {
      if (hikeAsk.current(q.id)) {
        loading = false;
        if (!shownCard && isOpen()) listHeader();
      }
    }
  }
  const cardPart = (id: string) => ({ d: id, h: 'hike/' + encodeURIComponent(id) });
  const openCard = (hk: Hike) => {
    showCard(hk);
    cardLayer.open(cardPart(hk.id));
  };
  async function openHike(id: string) {
    const my = ++pick,
      hk = await findHike(id);
    if (my === pick && hk && listLayer.isOpen()) openCard(hk);
  }
  const listLayer = ctx.layer('hikes', {
    close: () => hideSheet(),
    reopen: () => {
      openSheet();
      showList();
      return true;
    },
  });
  const cardLayer = ctx.layer('hike', {
    within: ['hikes'],
    close: () => {
      if (listLayer.isOpen()) showList();
    },
    reopen(p) {
      if (typeof p.d !== 'string') return false;
      const id = p.d,
        my = ++pick,
        known = findMine(id) || (shown?.id === id ? shown : null);
      openSheet();
      if (known) {
        showCard(known);
        return true;
      }
      findHike(id).then((hk) => {
        if (my !== pick || !cardLayer.isOpen()) return;
        if (hk) showCard(hk);
        else {
          cardLayer.closed();
          showList();
        }
      });
      return true;
    },
  });
  ctx.readAddress(30, (url) => {
    if (incomingLink(url.hash)?.kind === 'hikes') return [{ k: 'hikes', part: { h: 'hikes' } }];
    const id = hashId(url, '#hike/');
    return id
      ? [
          { k: 'hikes', part: { h: 'hikes' } },
          { k: 'hike', part: cardPart(id) },
        ]
      : [];
  });
  ctx.listen(backBtn, 'click', () => cardLayer.close());
  ctx.listen(closeBtn, 'click', () => listLayer.close());
  ctx.listen(clears.to, 'click', () => {
    if (isOpen()) closeAll();
  });
  function openHikes(kept = shown) {
    openSheet();
    listLayer.open({ h: 'hikes' });
    if (kept) openCard(kept);
    else showList();
  }
  ctx.contribute('search.categories', {
    key: 'hikes',
    label: 'Hikes',
    subtitle: 'Hiking routes and your GPX tracks',
    icon: { color: 'var(--sun)', fg: '#344D77', svg: `<path d="${GLYPH}"/>` },
    words: ['hike', 'hikes', 'hiking', 'wandern', 'wanderung', 'wanderweg', 'randonnée', 'escursione', 'trail', 'gpx'],
    enter() {
      exitCategory();
      const kept = shown;
      if (journey.dest && !TRIP.look?.goesOn()) endJourney(true);
      openHikes(kept);
    },
  });
  ctx.contribute('journey.started', (d) => {
    if (isOpen()) return void (!planLayer.isOpen() && closeAll());
    if (
      shown &&
      (Math.abs(d.lngLat[0] - shown.points[0][0]) > 1e-6 || Math.abs(d.lngLat[1] - shown.points[0][1]) > 1e-6)
    )
      clearTrail();
  });
  // (a listener hears of a fix before it is known whether it is taken)
  ctx.contribute('position', (fix) =>
    queueMicrotask(() => {
      if (!signal.aborted && takenFix()?.t === fix.t) noteFix();
    }),
  );
  /** Without a new fix the time of arrival still moves; and back out of the pocket, a new one is asked for. */
  const tick = () => {
    if (document.hidden || !shownCard || !trek?.walk) return;
    drawStats(shownCard);
    if (trek.walk?.waiting) void whenLocated();
  };
  const ticking = setInterval(tick, TICK_MS);
  ctx.listen(document, 'visibilitychange', tick);
  ctx.contribute('journey.ended', () => {
    if (!isOpen()) clearTrail();
  });
  ensureLayers();
  mapOn(ctx, map, [
    ['movestart', () => netShown && showNetwork(false)],
    ['moveend', onMove],
    ['styledata', ensureLayers],
  ]);
  ctx.onDispose(() => {
    stopPending();
    clearInterval(ticking);
    sheet.remove();
    [trail, netShown] = [EMPTY, false];
    dropMap(map, LAYER_IDS, [SRC, NET]);
  });
}
