import * as maplibregl from 'maplibre-gl';
import { map } from './map.ts';
import { pinTap } from './pins.ts';
import { prefetchPlaces } from './map-places.ts';
import { SLOTS } from '../extensions/slots.ts';
import { fmtTime, icon, lineLabel } from './journey-steps.ts';
import { lateMark, mk, serviceUnavailable } from '../dom.ts';
import { platformKey } from '../util.ts';
import { badge, levelShort, nounOf, vehicleUnder } from './live-vehicles.ts';
import { placeView, popup } from './state.ts';
import { showDestinationJourney } from './trip-ends.ts';
import { KANTE_BOARD, type BoardDeparture } from '../engine-departures.ts';
import { KANTE } from '../engine.ts';
import { nowMs } from '../now.ts';
import { WALK_PACE } from '../walk-pace.ts';
import { LAYERS, popupLayer } from '../layers.ts';
import { load } from '../lazy.ts';
import { showToast } from '../toast.ts';
import { viewChosen } from './location.ts';
import { unpackPlatforms, type PlatformPack } from '../platform-pack.ts';
import type { PackedPlatforms, PlatformsAnswer } from './platforms-worker.ts';
import { PlatformIndex, type PlatformMode } from '../platform-index.ts';

interface PlatformDotProps { id: string; i: number; ref: string }
type PlatformDotFeature = maplibregl.MapGeoJSONFeature & { properties: PlatformDotProps };
interface PlatformTap { properties: { id: string; i: number | null } }

export interface WidgetStop { id: string; station: string; name: string; mode: string; engine: string }
interface WidgetRow { dep: number; aimed: number; live: boolean; cancelled: boolean; line: string; to: string; plat: string; planned: string }
interface WidgetBridge {
  pinBoard?(o: WidgetStop & { rows?: WidgetRow[] }): Promise<{ pinned?: boolean }>;
  boardSeen?(o: WidgetStop): Promise<unknown>;
}

const widgetBridge = () => (window as unknown as { Capacitor?: { Plugins?: { AppBridge?: WidgetBridge } } }).Capacitor?.Plugins?.AppBridge;
const widgetStopOf = (uic: string, st: { name: string; mode: string }): WidgetStop | null => {
  const station = KANTE_BOARD.stationId(uic);
  return station && KANTE?.base ? { id: uic, station, name: st.name, mode: st.mode, engine: KANTE.base } : null;
};
const widgetRowOf = (d: BoardDeparture): WidgetRow => ({
  dep: Math.round(d.time / 1000), aimed: d.aimedDep ?? 0, live: !!d.live, cancelled: !!d.cancelled, line: lineLabel(d.shown),
  to: d.headsign || d.towards || '', plat: d.label || '',
  planned: d.plannedLabel && platformKey(d.plannedLabel) !== platformKey(d.label) ? d.plannedLabel : '',
});
const WIDGET_ICON = '<svg viewBox="0 0 24 24" aria-hidden="true"><rect x="3.5" y="3.5" width="7" height="7" rx="1.5"/>'
  + '<rect x="13.5" y="3.5" width="7" height="7" rx="1.5"/><rect x="3.5" y="13.5" width="7" height="7" rx="1.5"/>'
  + '<path d="M17 13.5v7M13.5 17h7"/></svg>';

function widgetButton(uic: string, st: { name: string; mode: string }, rows?: () => BoardDeparture[]): HTMLElement | null {
  const b = widgetBridge();
  if (!b?.pinBoard) return null;
  const btn = mk('button', 'pf-widget') as HTMLButtonElement;
  btn.type = 'button';
  btn.innerHTML = WIDGET_ICON;
  btn.setAttribute('aria-label', `Add the departures of ${st.name} to your home screen`);
  btn.addEventListener('click', (e) => {
    e.stopPropagation();
    const s = widgetStopOf(uic, st);
    if (!s) { showToast('The departures of this stop cannot be put on the home screen.'); return; }
    const byHand = 'Long-press your home screen, then Widgets › Santiago: it shows the stop whose departures you opened last.';
    const now = Date.now() - 30_000;
    const shown = (rows?.() ?? []).filter((d) => d.time >= now).slice(0, 8).map(widgetRowOf);
    b.pinBoard!({ ...s, rows: shown }).then((r) => { if (!r?.pinned) showToast(byHand, 9000); }, () => showToast(byHand, 9000));
  });
  return btn;
}

export const nearbyBoards = (hash: string) => hash === '#go=departures';
export const boardOf = (hash: string): string | null => /^#go=board&id=(\d{7})$/.exec(hash)?.[1] ?? null;

export const PLATFORM_FC: GeoJSON.FeatureCollection<GeoJSON.Point, PlatformDotProps> = { type: 'FeatureCollection', features: [] };
export const EMPTY_FC: GeoJSON.FeatureCollection = { type: 'FeatureCollection', features: [] };
export let platformsOnMap = false;
export const PLATFORMS = new PlatformIndex();
export { platformKey };
export let platformDetail: Pick<PlatformData, 'sectors' | 'tramMarks'> = {};

export const PLATFORM_MIN_ZOOM = 17;
const DOT_REACH = 25000, DOT_CELL = 2000, BOARD_ROWS = 6, BOTTOM_ROOM = 30, REFRESH_MS = 30000;
const NEAREST_M = 1000, OTHERS = 3, BASE_STOP_M = 150, TAP_R = 16, UNSURE_PX = 8, SAME_PX = 2;
const MODE_WORD: Record<PlatformMode, string> = { train: 'Train', tram: 'Tram', bus: 'Bus', boat: 'Boat', cable: 'Cable car' };
const GO_SVG = '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M5.5 20v-6.5a4 4 0 0 1 4-4h9" /><path d="M14.5 5.5l4 4-4 4" /></svg>';
const WARN_SVG = '<svg class="pf-pl-ic" viewBox="0 0 24 24" aria-hidden="true"><path d="M12 4l9.3 16H2.7L12 4zM12 10v4.5"/><path d="M12 17.3h.01" stroke-width="2.6"/></svg>';

let dotArea: number[] | null = null;
let dots: PlatformPack | null = null;
let dotIndex: { stopOf: Uint32Array; cells: Map<number, number[]> } | null = null;

declare const __PLATFORMS__: string | undefined;
declare const __PLATFORMS_WORKER__: string | undefined;

const edgeCentre = (edges: { ll: LngLat }[]): LngLat =>
  edges.reduce<LngLat>((s, e) => [s[0] + e.ll[0] / edges.length, s[1] + e.ll[1] / edges.length], [0, 0]);
const cellOf = (x: number, y: number) => Math.floor(x / DOT_CELL) * 100000 + Math.floor(y / DOT_CELL);

function dotIndexOf(pack: PlatformPack) {
  if (dotIndex) return dotIndex;
  const stopOf = new Uint32Array(pack.x.length), cells = new Map<number, number[]>();
  for (let s = 0; s < pack.uic.length; s++) stopOf.fill(s, pack.first[s], pack.first[s + 1]);
  for (let e = 0; e < pack.x.length; e++) {
    const c = cellOf(pack.x[e], pack.y[e]);
    const list = cells.get(c);
    if (list) list.push(e); else cells.set(c, [e]);
  }
  return dotIndex = { stopOf, cells };
}

function showPlatformsIfNeeded() {
  if (!dots || map.getZoom() < PLATFORM_MIN_ZOOM - 1.5) return;
  const b = map.getBounds(), c = map.getCenter(), cx = Math.round(c.lng * 1e5), cy = Math.round(c.lat * 1e5);
  const view = [
    Math.max(b.getWest() * 1e5, cx - DOT_REACH), Math.max(b.getSouth() * 1e5, cy - DOT_REACH),
    Math.min(b.getEast() * 1e5, cx + DOT_REACH), Math.min(b.getNorth() * 1e5, cy + DOT_REACH),
  ];
  if (dotArea && view[0] >= dotArea[0] && view[1] >= dotArea[1] && view[2] <= dotArea[2] && view[3] <= dotArea[3]) return;
  const w = view[2] - view[0], h = view[3] - view[1];
  const area = dotArea = [
    Math.max(view[0] - 2 * w, cx - 2 * DOT_REACH), Math.max(view[1] - 2 * h, cy - 2 * DOT_REACH),
    Math.min(view[2] + 2 * w, cx + 2 * DOT_REACH), Math.min(view[3] + 2 * h, cy + 2 * DOT_REACH),
  ];
  const pack = dots, { stopOf, cells } = dotIndexOf(pack), inside: number[] = [];
  for (let gx = Math.floor(area[0] / DOT_CELL); gx <= Math.floor(area[2] / DOT_CELL); gx++) {
    for (let gy = Math.floor(area[1] / DOT_CELL); gy <= Math.floor(area[3] / DOT_CELL); gy++) {
      for (const e of cells.get(gx * 100000 + gy) || []) {
        if (pack.x[e] >= area[0] && pack.x[e] <= area[2] && pack.y[e] >= area[1] && pack.y[e] <= area[3]) inside.push(e);
      }
    }
  }
  PLATFORM_FC.features = inside.sort((p, q) => p - q).map((e) => {
    const s = stopOf[e];
    return {
      type: 'Feature',
      properties: { id: String(pack.uic[s]), i: e - pack.first[s], ref: pack.refNames[pack.ref[e]] },
      geometry: { type: 'Point', coordinates: [pack.x[e] / 1e5, pack.y[e] / 1e5] },
    };
  });
  platformsOnMap = true;
  (map.getSource('platforms') as maplibregl.GeoJSONSource | undefined)?.setData(PLATFORM_FC);
}

function withDetail({ detail, ...pack }: PackedPlatforms): PlatformPack {
  let tables: Pick<PlatformPack, 'sectors' | 'tramMarks'> | null = null;
  const read = () => (tables ||= JSON.parse(detail) as Pick<PlatformPack, 'sectors' | 'tramMarks'>);
  if (typeof requestIdleCallback === 'function') requestIdleCallback(() => read(), { timeout: 5000 });
  else setTimeout(read, 1000);
  return Object.defineProperties(pack as PlatformPack, {
    sectors: { get: () => read().sectors, enumerable: true },
    tramMarks: { get: () => read().tramMarks, enumerable: true },
  });
}

async function readHere(body: NonNullable<Response['body']>): Promise<PlatformPack | null> {
  const bytes = typeof DecompressionStream === 'function'
    ? new Uint8Array(await new Response(body.pipeThrough(new DecompressionStream('gzip'))).arrayBuffer())
    : (await load(import.meta.url, () => import('../inflate.ts'))).gunzip(new Uint8Array(await new Response(body).arrayBuffer()));
  performance.mark('platforms-data');
  return unpackPlatforms(bytes);
}

async function loadPlatforms(): Promise<PlatformPack | null> {
  let worker: Worker | null = null, answer: Promise<PlatformsAnswer | null> | null = null;
  try {
    if (typeof __PLATFORMS_WORKER__ === 'string' && window.Worker && typeof DecompressionStream === 'function') {
      const w = worker = new Worker(new URL(__PLATFORMS_WORKER__, document.baseURI));
      answer = new Promise((resolve) => {
        w.onmessage = (e: MessageEvent<PlatformsAnswer>) => resolve(e.data);
        w.onerror = w.onmessageerror = () => resolve(null);
      });
    }
  } catch { worker = null; }
  try {
    const file = typeof __PLATFORMS__ === 'string' ? __PLATFORMS__ : 'platforms.bin';
    const early = window.EARLY_PLATFORMS;
    window.EARLY_PLATFORMS = null;
    const res = await (early ? early.catch(() => fetch(file)) : fetch(file));
    if (!res.ok || !res.body) return null;
    if (!worker || !answer) return readHere(res.body);
    const zipped = await res.arrayBuffer();
    worker.postMessage(zipped);
    let late = 0;
    const a = await Promise.race([answer, new Promise<null>((r) => { late = window.setTimeout(() => r(null), 10000); })]);
    clearTimeout(late);
    if (!a || 'error' in a) {
      if (a) console.warn('platforms worker:', a.error);
      return readHere(new Response(zipped).body!);
    }
    performance.mark('platforms-data');
    return a.pack && withDetail(a.pack);
  } finally {
    worker?.terminate();
  }
}

export function startPlatformsIfKept(): void {
  if (!navigator.serviceWorker?.controller || typeof caches === 'undefined') return;
  const file = new URL(typeof __PLATFORMS__ === 'string' ? __PLATFORMS__ : 'platforms.bin', document.baseURI).href;
  caches.match(file).then((kept) => { if (kept) startPlatforms(); }, () => {});
}

export let startPlatforms!: () => void;
export const platformsReady = new Promise<void>((resolve) => {
  let started = false;
  startPlatforms = () => {
    if (started) return;
    started = true;
    performance.mark('platforms-start');
    loadPlatforms().then((pack) => {
      if (!pack) return resolve();
      PLATFORMS.load(pack);
      dots = pack;
      showPlatformsIfNeeded();
      platformDetail = pack;
      performance.mark('platforms-ready');
      resolve();
      prefetchPlaces();
    }, () => resolve());
  };
});

export function platformLayers(): maplibregl.LayerSpecification[] {
  const labelled: maplibregl.ExpressionSpecification = ['!=', ['get', 'ref'], ''];
  const fadeIn: maplibregl.ExpressionSpecification = ['interpolate', ['linear'], ['zoom'], PLATFORM_MIN_ZOOM, 0, PLATFORM_MIN_ZOOM + 0.4, 1];
  return [
    {
      id: 'platform-dot', type: 'circle', source: 'platforms', minzoom: PLATFORM_MIN_ZOOM,
      paint: {
        'circle-color': '#ffffff',
        'circle-radius': ['interpolate', ['linear'], ['zoom'], PLATFORM_MIN_ZOOM, ['case', labelled, 7, 4], 19, ['case', labelled, 11, 6]],
        'circle-opacity': fadeIn,
      },
    },
    {
      id: 'platform-ref', type: 'symbol', source: 'platforms', minzoom: PLATFORM_MIN_ZOOM, filter: labelled,
      layout: {
        'text-field': ['get', 'ref'], 'text-font': ['Frutiger Neue Bold'],
        'text-size': ['interpolate', ['linear'], ['zoom'], PLATFORM_MIN_ZOOM, 10, 19, 14],
        'text-offset': [0, 0.135], 'text-padding': 0, 'text-ignore-placement': true,
      },
      paint: { 'text-color': '#1c1c1e', 'text-halo-color': '#1c1c1e', 'text-halo-width': 0.6, 'text-opacity': fadeIn },
    },
  ];
}

export const platformPopup = new maplibregl.Popup({ closeButton: false, closeOnClick: false, className: 'pf-pop', maxWidth: 'none', offset: 16 });
popupLayer(platformPopup, 'popup');
platformPopup.on('open', () => requestAnimationFrame(function fit() {
  if (!platformPopup.isOpen() || document.body.matches('.following, .vehicle-following')) return;
  if (map.isMoving()) { map.once('moveend', fit); return; }
  const r = platformPopup.getElement()?.getBoundingClientRect();
  if (!r) return;
  const m = 8, top = (parseFloat(getComputedStyle(document.documentElement).getPropertyValue('--top-ui')) || 0) + m;
  const dx = r.left < m ? r.left - m : r.right > innerWidth - m ? Math.min(r.right - innerWidth + m, r.left - m) : 0;
  const dy = r.top < top ? r.top - top : r.bottom > innerHeight - m ? Math.min(r.bottom - innerHeight + m, r.top - top) : 0;
  if (dx || dy) map.panBy([dx, dy]);
}));

let under: { req: number; show: (stay: boolean) => void } | null = null;
export function closeBoard() { popup.req++; popup.place = null; under = null; platformPopup.remove(); }
function showUnder(stay = false) {
  const u = under;
  under = null;
  if (u && u.req === popup.req && platformPopup.isOpen()) u.show(stay);
}
LAYERS.onChange(() => { if (under && LAYERS.top() === 'popup') showUnder(); });

function directionsButton(id: string, st: { name: string; mode: PlatformMode; edges: { ll: LngLat }[] }) {
  const b = mk('button', 'pf-go');
  b.type = 'button';
  b.innerHTML = GO_SVG;
  b.append('Directions');
  b.addEventListener('click', (e) => {
    e.stopPropagation();
    const kanteId = (KANTE && KANTE.stationIdOf(id)) || undefined;
    showDestinationJourney({ title: st.name, subtitle: MODE_WORD[st.mode], lngLat: edgeCentre(st.edges), ...(kanteId ? { kanteId, origin: 'kante' } : {}) });
  });
  return b;
}

function followFromBoard(d: BoardDeparture) {
  void load(import.meta.url, () => import('./vehicle-follow.ts'))
    .then((m) => { m.followDeparture(d); if (LAYERS.top() === 'popup') showUnder(true); })
    .catch((e: unknown) => { console.warn(e); showUnder(); });
}

export async function openPlatform(f: PlatformTap) {
  popup.place = null;
  if (under && LAYERS.top() !== 'popup') { under = null; const top = LAYERS.top(); if (top) LAYERS.of(top).close(); }
  under = null;
  const uic = String(f.properties.id), st = PLATFORMS.get(uic);
  const whole = !!st && f.properties.i == null;
  const edge = whole ? { ref: '', level: null, ll: edgeCentre(st.edges) } : st?.edges[f.properties.i!];
  if (!st || !edge) return;
  const req = ++popup.req;
  const word = edge.ref ? nounOf(st.mode) : st.mode === 'train' || st.mode === 'cable' ? 'Station' : 'Stop';
  const dot = mk('span', 'pf-dot', edge.ref);
  if (!edge.ref) dot.innerHTML = icon(st.mode);
  const name = mk('div', 'pf-name');
  name.append(mk('b', null, st.name), mk('small', null, (edge.ref ? `${word} ${edge.ref}` : word) + (edge.level ? ` · Level ${levelShort(edge.level)}` : '')));
  const head = mk('div', 'pf-head');
  head.append(dot, name);
  let limit = BOARD_ROWS, last: BoardDeparture[] = [];
  const widget = whole ? widgetButton(uic, st, () => last) : null;
  if (widget) head.append(widget);
  const note = mk('p', 'pf-note', 'Loading departures…'), list = mk('ul', 'pf-list'), stale = mk('p', 'pf-note pf-stale');
  const acts = mk('div', 'pf-acts');
  const views = { uic, edge: { ll: edge.ll, ref: edge.ref, level: edge.level ?? null }, whole };
  acts.append(directionsButton(uic, st), ...SLOTS.render('platform.views', (view) => view(views)));
  const box = mk('div', 'pf-box');
  box.append(head, note, list, stale, acts);
  platformPopup.setLngLat(edge.ll).setDOMContent(box).addTo(map);

  let drawn = '', askedAt = nowMs(), handMoved = false;
  const noun = nounOf(st.mode), edgeKey = platformKey(edge.ref);
  const changed = (d: BoardDeparture) => !!d.plannedLabel && platformKey(d.plannedLabel) !== platformKey(d.label);
  const movedAway = (d: BoardDeparture) => !!edgeKey && changed(d) && platformKey(d.plannedLabel) === edgeKey && !d.edges.includes(f.properties.i!);
  let shown = new Map<string, { li: HTMLElement; sig: string }>();
  const keyOf = (d: BoardDeparture) => (d.tripId ? `${d.tripId} ${d.serviceDate} ${d.seq}` : `${d.time} ${JSON.stringify(d.shown)} ${d.headsign || d.towards || ''}`);
  const alive = () => req === popup.req && platformPopup.isOpen();

  const keepUnder = (row: HTMLElement) => {
    const cam = { center: map.getCenter(), zoom: map.getZoom(), bearing: map.getBearing(), pitch: map.getPitch(), padding: map.getPadding() };
    platformPopup.getElement()?.classList.add('pf-under');
    under = {
      req,
      show: (stay) => {
        platformPopup.getElement()?.classList.remove('pf-under');
        if (stay) return;
        map.easeTo({ ...cam, duration: 600 });
        platformPopup.setLngLat(edge.ll);
        (row.isConnected ? row : list.querySelector<HTMLElement>('button'))?.focus({ preventScroll: true });
        void refresh();
      },
    };
  };

  const rowOf = (d: BoardDeparture, place: string) => {
    const li = mk('li');
    const row = mk('button', d.cancelled ? 'pf-row cancelled' : 'pf-row');
    row.type = 'button';
    row.append(mk('time', null, fmtTime(d.time)), badge(d.shown), mk('span', 'pf-to', d.headsign || d.towards || ''));
    if (d.cancelled) row.append(mk('span', 'pf-cx', 'Cancelled'));
    else if (d.late > 0) row.append(lateMark(d.late, 'j-delay'));
    if (place) {
      const isChanged = changed(d);
      const chip = mk('span', isChanged ? 'pf-pl changed' : 'pf-pl');
      if (isChanged) { chip.innerHTML = WARN_SVG; chip.title = `${noun} ${place}, not ${d.plannedLabel}`; }
      chip.append(mk('span', 'sr-only', `${noun} `), place);
      if (isChanged) chip.append(mk('span', 'sr-only', `, not ${d.plannedLabel}`));
      row.append(chip);
    }
    row.addEventListener('click', (e) => { e.stopPropagation(); keepUnder(row); followFromBoard(d); });
    li.append(row);
    return li;
  };

  const keepOnScreen = (asked: boolean, done?: () => void, again = false) => {
    if (!alive()) return;
    if (map.isMoving()) { map.once('moveend', () => keepOnScreen(asked, done, again)); return; }
    const card = platformPopup.getElement()?.getBoundingClientRect();
    if (!card || (!asked && handMoved) || card.bottom <= 0 || card.top >= window.innerHeight) { done?.(); return; }
    const top = (parseFloat(getComputedStyle(document.documentElement).getPropertyValue('--top-ui')) || 0) + 8;
    const below = card.bottom + BOTTOM_ROOM - window.innerHeight, above = top - card.top;
    let over = 0;
    if (below > 0) {
      const by = Math.max(0, Math.min(below, -above));
      if (by > 0) map.panBy([0, by], { duration: 250 });
      over = below - by;
    } else if (above > 0) {
      const by = Math.max(0, Math.min(above, -below));
      if (by > 0) map.panBy([0, -by], { duration: 250 });
      over = above - by;
    }
    if (over > 0) {
      const floor = window.innerHeight < 480 || document.documentElement.hasAttribute('data-big-text') ? 64 : 120;
      list.style.maxHeight = `${Math.max(Math.min(floor, list.clientHeight), list.clientHeight - over)}px`;
      if (!again) { requestAnimationFrame(() => keepOnScreen(asked, done, true)); return; }
    }
    done?.();
  };

  const laterRow = () => {
    const li = mk('li', 'pf-later');
    const later = mk('button', 'pf-later-btn', 'Later departures');
    later.type = 'button';
    later.addEventListener('click', (e) => {
      e.stopPropagation();
      const from = limit;
      limit += BOARD_ROWS;
      drawn = '';
      draw(last);
      platformPopup.setLngLat(edge.ll);
      const first = list.querySelectorAll<HTMLElement>('.pf-row')[from];
      first?.focus({ preventScroll: true });
      keepOnScreen(true, () => {
        if (!first?.isConnected) return;
        const lr = list.getBoundingClientRect(), rr = first.getBoundingClientRect();
        if (rr.bottom > lr.bottom) list.scrollTop += rr.top - lr.top;
      });
    });
    li.append(later);
    return li;
  };

  const draw = (board: BoardDeparture[]): boolean => {
    last = board;
    const all = board.filter((d) => d.time >= nowMs());
    const here = whole ? all : all.filter((d) => d.edges.includes(f.properties.i!) || movedAway(d));
    const pool = here.length ? here : all, rows = pool.slice(0, limit);
    const text = !all.length ? 'No departures in the next hours.' : here.length ? '' : 'From other platforms:';
    const placeOf = (d: BoardDeparture) => (d.label && (whole || !here.length || platformKey(d.label) !== edgeKey || changed(d)) ? d.label : '');
    const sigs = rows.map((d) => [d.time, JSON.stringify(d.shown), d.headsign || d.towards || '', d.late, d.cancelled, placeOf(d), changed(d)].join(' '));
    const sig = text + sigs.join('|') + (pool.length > limit ? '+' : '');
    if (sig === drawn) return false;
    drawn = sig;
    note.textContent = text;
    const active = list.contains(document.activeElement) ? document.activeElement as HTMLElement : null;
    const buttons = () => [...list.querySelectorAll<HTMLElement>('button')];
    const activeAt = active ? buttons().indexOf(active) : -1;
    const activeKey = active && ([...shown].find(([, r]) => r.li.contains(active))?.[0] ?? (active.closest('.pf-later') ? 'later' : null));
    const next = new Map<string, { li: HTMLElement; sig: string }>();
    const lis = rows.map((d, i) => {
      let k = keyOf(d);
      while (next.has(k)) k += '+';
      const had = shown.get(k);
      const li = had && had.sig === sigs[i] ? had.li : rowOf(d, placeOf(d));
      next.set(k, { li, sig: sigs[i] });
      return li;
    });
    shown = next;
    if (pool.length > limit) lis.push(list.querySelector<HTMLElement>(':scope > .pf-later') ?? laterRow());
    for (const c of [...list.children]) if (!lis.includes(c as HTMLElement)) c.remove();
    lis.forEach((li, i) => { if (list.children[i] !== li) list.insertBefore(li, list.children[i] ?? null); });
    if (active && document.activeElement !== active) {
      const again = activeKey === 'later' ? list.querySelector<HTMLElement>('.pf-later-btn') : activeKey && next.get(activeKey)?.li.querySelector('button');
      const allBtns = buttons();
      (again || allBtns[Math.min(activeAt, allBtns.length - 1)])?.focus({ preventScroll: true });
    }
    return true;
  };

  const byHand = (e: { originalEvent?: unknown }) => { if (e.originalEvent) handMoved = true; };
  map.on('movestart', byHand);
  let wide = map.getContainer().clientWidth, turnT = 0;
  const onTurn = () => {
    if (!alive()) { map.off('resize', onTurn); return; }
    const w = map.getContainer().clientWidth;
    if (w === wide) return;
    wide = w;
    clearTimeout(turnT);
    turnT = window.setTimeout(() => {
      if (!alive()) return;
      list.style.maxHeight = '';
      platformPopup.setLngLat(edge.ll);
      requestAnimationFrame(() => keepOnScreen(true));
    }, 150);
  };
  map.on('resize', onTurn);

  const loadBoard = async () => {
    box.querySelector('.pf-retry')?.remove();
    const recent = KANTE_BOARD!.recent(uic, st, f.properties.i);
    drawn = '';
    if (recent) { draw(recent); platformPopup.setLngLat(edge.ll); }
    else { note.textContent = 'Loading departures…'; list.replaceChildren(); shown.clear(); }
    try {
      const all = await KANTE_BOARD!.load(uic, st, f.properties.i);
      if (!alive()) return;
      askedAt = nowMs();
      stale.textContent = '';
      draw(all);
      if (whole) { const b = widgetBridge(), s = widgetStopOf(uic, st); if (b?.boardSeen && s) void b.boardSeen(s).catch(() => {}); }
    } catch (e) {
      if (!alive()) return;
      drawn = '';
      list.replaceChildren();
      shown.clear();
      const why = engineFailure(e);
      note.textContent = why ? engineMessage(why, 'Departures') : 'Departures could not be loaded.';
      if (why === 'down' && !navigator.onLine) addEventListener('online', () => { if (alive()) loadBoard(); }, { once: true });
      if (why !== 'off') {
        const again = mk('button', 'pf-3d pf-retry', 'Try again');
        again.type = 'button';
        again.addEventListener('click', (ev) => { ev.stopPropagation(); loadBoard(); });
        note.after(again);
      }
    }
    platformPopup.setLngLat(edge.ll);
    keepOnScreen(false);
  };

  const refresh = async () => {
    if (!alive()) { stop(); return; }
    if (document.hidden || !drawn) return;
    const before = stale.textContent;
    let redrawn = false;
    try {
      const all = await KANTE_BOARD!.load(uic, st, f.properties.i);
      if (!alive()) return;
      askedAt = nowMs();
      stale.textContent = '';
      redrawn = draw(all);
    } catch {
      if (!alive() || !drawn) return;
      stale.textContent = navigator.onLine === false ? `No connection · departures as of ${fmtTime(askedAt)}` : '';
    }
    if (!redrawn && stale.textContent === before) return;
    platformPopup.setLngLat(edge.ll);
    keepOnScreen(false);
  };

  const onShow = () => { if (!document.hidden) void refresh(); };
  const tick = window.setInterval(() => {
    if (!alive()) { stop(); return; }
    if (!document.hidden && drawn && draw(last)) { platformPopup.setLngLat(edge.ll); keepOnScreen(false); }
  }, 5000);
  const timer = window.setInterval(refresh, REFRESH_MS);
  const stop = () => {
    clearInterval(tick);
    clearInterval(timer);
    map.off('movestart', byHand);
    map.off('resize', onTurn);
    document.removeEventListener('visibilitychange', onShow);
    removeEventListener('online', onShow);
  };
  document.addEventListener('visibilitychange', onShow);
  addEventListener('online', onShow);
  platformPopup.once('close', stop);
  void loadBoard();
}

export function nearestStops(ll: LngLat, n: number, reachM = NEAREST_M): string[] {
  if (!dots) return [];
  const pack = dots, { stopOf, cells } = dotIndexOf(pack);
  const x = ll[0] * 1e5, y = ll[1] * 1e5, kx = Math.cos(ll[1] * Math.PI / 180);
  const gx = Math.floor(x / DOT_CELL), gy = Math.floor(y / DOT_CELL);
  const near = new Map<number, number>();
  for (let dx = -1; dx <= 1; dx++) {
    for (let dy = -1; dy <= 1; dy++) {
      for (const e of cells.get((gx + dx) * 100000 + gy + dy) || []) {
        const ex = (pack.x[e] - x) * kx, ey = pack.y[e] - y, d = ex * ex + ey * ey, s = stopOf[e];
        if (d < (near.get(s) ?? Infinity)) near.set(s, d);
      }
    }
  }
  const reach = (Math.min(reachM, NEAREST_M) / 1.113) ** 2;
  return [...near].filter(([, d]) => d <= reach).sort((a, b) => a[1] - b[1]).slice(0, n).map(([s]) => String(pack.uic[s]));
}

let boardAsks = 0;
async function openStopBoard(id: string, near: string[]) {
  const st = PLATFORMS.get(id);
  if (!st) return;
  viewChosen();
  const c = map.getContainer();
  const side = c.clientWidth >= 700 && (document.body.classList.contains('journey-mode') || placeView.side) ? 222 : 0;
  map.flyTo({
    center: edgeCentre(st.edges), zoom: Math.max(map.getZoom(), 17), bearing: 0, pitch: 0,
    offset: [side, -Math.round(c.clientHeight * 0.22)],
    padding: { top: 0, bottom: 0, left: 0, right: 0 }, maxDuration: 2500,
  });
  const opening = openPlatform({ properties: { id, i: null } });
  const req = popup.req;
  await opening;
  if (req !== popup.req) return;
  const card = platformPopup.getElement();
  const others = near.filter((o) => o !== id)
    .map((o) => [o, PLATFORMS.get(o)] as const)
    .filter((o): o is readonly [string, NonNullable<ReturnType<typeof PLATFORMS.get>>] => !!o[1]);
  const head = card?.querySelector('.pf-head');
  if (head && others.length) {
    const row = mk('div', 'pf-near');
    row.append(mk('span', 'pf-near-label', 'Also near:'));
    for (const [o, ost] of others) {
      const b = mk('button', 'pf-near-btn');
      b.type = 'button';
      const name = mk('span', null, ost.name);
      name.translate = false;
      b.append(name, mk('small', null, MODE_WORD[ost.mode]));
      b.addEventListener('click', (e) => { e.stopPropagation(); void openStopBoard(o, near); });
      row.append(b);
    }
    head.after(row);
  }
  const name = card?.querySelector<HTMLElement>('.pf-name b');
  if (name) { name.tabIndex = -1; name.classList.add('sr-focus'); name.focus({ preventScroll: true }); }
}

export async function openNearestBoard(ll: LngLat, reachM = NEAREST_M): Promise<boolean> {
  const ask = ++boardAsks, req = popup.req;
  startPlatforms();
  await platformsReady;
  if (ask !== boardAsks || req !== popup.req) return true;
  const first = nearestStops(ll, 1, reachM)[0];
  if (!first) return false;
  await openStopBoard(first, [first, ...nearestStops(ll, 1 + OTHERS).filter((o) => o !== first)].slice(0, 1 + OTHERS));
  return true;
}

export async function openBoardById(id: string): Promise<boolean> {
  const ask = ++boardAsks, req = popup.req;
  startPlatforms();
  await platformsReady;
  if (ask !== boardAsks || req !== popup.req) return true;
  const st = PLATFORMS.get(id);
  if (!st) return false;
  await openStopBoard(id, [id, ...nearestStops(edgeCentre(st.edges), 1 + OTHERS).filter((o) => o !== id)].slice(0, 1 + OTHERS));
  return true;
}

function baseStopAt(p: maplibregl.Point, r: number): { uic: string; ll: LngLat } | null {
  const layers = (map.getStyle()?.layers || []).filter((l) => 'source-layer' in l && l['source-layer'] === 'poi').map((l) => l.id);
  if (!layers.length) return null;
  const stops = map.queryRenderedFeatures([[p.x - r, p.y - r], [p.x + r, p.y + r]], { layers })
    .filter((f) => f.geometry.type === 'Point' && Number(f.properties.station_id) > 0);
  if (!stops.length) return null;
  const dist = (f: maplibregl.MapGeoJSONFeature) => map.project((f.geometry as GeoJSON.Point).coordinates as LngLat).dist(p);
  const f = stops.reduce((a, b) => (dist(b) < dist(a) ? b : a));
  return { uic: String(Number(f.properties.station_id)), ll: (f.geometry as GeoJSON.Point).coordinates as LngLat };
}

async function openBaseStop(s: { uic: string; ll: LngLat }) {
  const req = ++popup.req;
  startPlatforms();
  await platformsReady;
  if (req !== popup.req) return;
  if (!(await openBoardById(s.uic)) && !(await openNearestBoard(s.ll, BASE_STOP_M))) {
    showToast('No departures known for this stop.');
  }
}

export const engineFailure = (e: unknown): 'off' | 'down' | null => {
  const why = KANTE ? KANTE.failure(e) : 'off';
  return why === 'off' || why === 'down' ? why : null;
};
export const engineMessage = (why: 'off' | 'down', what: string) => serviceUnavailable(what, why);

export type MapTap = { d: number; open: () => void };
const mapTaps: ((p: maplibregl.Point) => MapTap | null)[] = [];
export const addMapTap = (fn: (p: maplibregl.Point) => MapTap | null) => {
  mapTaps.push(fn);
  return () => { const i = mapTaps.indexOf(fn); if (i >= 0) mapTaps.splice(i, 1); };
};

export function start() {
  map.on('move', showPlatformsIfNeeded);
  setTimeout(startPlatforms, 8000);
  map.on('click', (e) => {
    if (WALK_PACE.drawing() || pinTap(e.lngLat.toArray())) return;
    const r = TAP_R, overlays = SLOTS.list('map.overlays');
    const layers = ['platform-dot', ...overlays.flatMap((o) => o.tapLayers || [])].filter((id) => map.getLayer(id));
    const found = layers.length ? map.queryRenderedFeatures([[e.point.x - r, e.point.y - r], [e.point.x + r, e.point.y + r]], { layers }) : [];
    const hits = found.map((f) => ({ f, d: map.project((f.geometry as GeoJSON.Point).coordinates as LngLat).dist(e.point) })).sort((a, b) => a.d - b.d);
    const other = mapTaps.map((fn) => fn(e.point)).filter((t): t is MapTap => !!t).sort((a, b) => a.d - b.d)[0];
    if (other && (!hits.length || other.d < hits[0].d)) { other.open(); return; }
    if (!hits.length) {
      const stop = vehicleUnder(e.point) ? null : baseStopAt(e.point, r);
      if (stop) { void openBaseStop(stop); return; }
      if (!under) closeBoard();
      return;
    }
    const hit = hits[0].f, at = map.project((hit.geometry as GeoJSON.Point).coordinates as LngLat);
    const next = hits.find((x) => x.d - hits[0].d < UNSURE_PX && map.project((x.f.geometry as GeoJSON.Point).coordinates as LngLat).dist(at) > SAME_PX);
    if (next && map.getZoom() < map.getMaxZoom() - 1) {
      if (!under) closeBoard();
      map.easeTo({ zoom: map.getZoom() + 1, around: e.lngLat, duration: 350 });
      return;
    }
    if (hit.layer.id === 'platform-dot') openPlatform(hit as PlatformDotFeature);
    else overlays.find((o) => (o.tapLayers || []).includes(hit.layer.id))?.onTap?.(hit);
  });
  SLOTS.onChange('platform.views', () => { if (!popup.place && platformPopup.isOpen()) { popup.req++; platformPopup.remove(); } });
  map.on('mouseenter', 'platform-dot', () => { map.getCanvas().style.cursor = 'pointer'; });
  map.on('mouseleave', 'platform-dot', () => { map.getCanvas().style.cursor = ''; });
}
