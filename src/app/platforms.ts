import { mapSpace } from './map-space.ts';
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
import { steadyFetch } from '../steady-fetch.ts';
import { showToast } from '../toast.ts';
import { viewChosen } from './location.ts';
import { PlatformIndex, unpackPlatforms, type PlatformMode, type PlatformPack } from '../platform-pack.ts';
import type { PackedPlatforms, PlatformsAnswer } from './platforms-worker.ts';

type PlatformDotProps = { id: string; i: number; ref: string };
type PlatformTap = { properties: { id: string; i: number | null } };
export interface WidgetStop { id: string; station: string; name: string; mode: string; engine: string }
type WidgetRow = { dep: number; aimed: number; live: boolean; cancelled: boolean; line: string; to: string; plat: string; planned: string };
type WidgetBridge = { pinBoard?(o: WidgetStop & { rows?: WidgetRow[] }): Promise<{ pinned?: boolean }>; boardSeen?(o: WidgetStop): Promise<unknown> };
type Child = Node | string | false | null | undefined;
const widgetBridge = () => (window as unknown as { Capacitor?: { Plugins?: { AppBridge?: WidgetBridge } } }).Capacitor?.Plugins?.AppBridge;
const widgetStopOf = (uic: string, st: { name: string; mode: string }): WidgetStop | null =>
  ((station) => (station && KANTE?.base ? { id: uic, station, name: st.name, mode: st.mode, engine: KANTE.base } : null))(KANTE_BOARD.stationId(uic));
const widgetRowOf = (d: BoardDeparture): WidgetRow => ({
  dep: Math.round(d.time / 1000), aimed: d.aimedDep ?? 0, live: !!d.live, cancelled: !!d.cancelled, line: lineLabel(d.shown),
  to: d.headsign || d.towards || '', plat: d.label || '', planned: d.plannedLabel && platformKey(d.plannedLabel) !== platformKey(d.label) ? d.plannedLabel : '',
});
const el = <K extends keyof HTMLElementTagNameMap>(tag: K, cls?: string | null, ...kids: Child[]) => ((n) => (kids.forEach((k) => k && n.append(k)), n))(mk(tag, cls));
const mkBtn = (cls: string, onClick: () => void, html?: string | null, ...kids: Child[]) => {
  const b = Object.assign(mk('button', cls), { type: 'button', ...(html ? { innerHTML: html } : {}) });
  return (kids.forEach((k) => k && b.append(k)), b.addEventListener('click', (e) => (e.stopPropagation(), onClick())), b);
};
const WIDGET_ICON = '<svg viewBox="0 0 24 24" aria-hidden="true"><rect x="3.5" y="3.5" width="7" height="7" rx="1.5"/>'
  + '<rect x="13.5" y="3.5" width="7" height="7" rx="1.5"/><rect x="3.5" y="13.5" width="7" height="7" rx="1.5"/><path d="M17 13.5v7M13.5 17h7"/></svg>';
const GO_SVG = '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M5.5 20v-6.5a4 4 0 0 1 4-4h9" /><path d="M14.5 5.5l4 4-4 4" /></svg>';
const WARN_SVG = '<svg class="pf-pl-ic" viewBox="0 0 24 24" aria-hidden="true"><path d="M12 4l9.3 16H2.7L12 4zM12 10v4.5"/><path d="M12 17.3h.01" stroke-width="2.6"/></svg>';
export function widgetButton(uic: string, st: { name: string; mode: string }, rows?: () => BoardDeparture[]): HTMLElement | null {
  const b = widgetBridge(), byHand = 'Long-press your home screen, then Widgets › Santiago: it shows the stop whose departures you opened last.';
  return !b?.pinBoard ? null : mkBtn('pf-widget', () => {
    const s = widgetStopOf(uic, st);
    if (!s) return showToast('The departures of this stop cannot be put on the home screen.');
    const shown = (rows?.() ?? []).filter((d) => d.time >= Date.now() - 30_000).slice(0, 8).map(widgetRowOf);
    b.pinBoard!({ ...s, rows: shown }).then((r) => !r?.pinned && showToast(byHand, 9000), () => showToast(byHand, 9000));
  }, WIDGET_ICON, el('span', 'sr-only', 'Add the departures of ', Object.assign(mk('span', null, st.name), { translate: false }), ' to your home screen'));
}
export const nearbyBoards = (hash: string) => hash === '#go=departures', boardOf = (hash: string): string | null => /^#go=board&id=(\d{7})$/.exec(hash)?.[1] ?? null;
export const PLATFORM_FC: GeoJSON.FeatureCollection<GeoJSON.Point, PlatformDotProps> = { type: 'FeatureCollection', features: [] };
export const EMPTY_FC: GeoJSON.FeatureCollection = { type: 'FeatureCollection', features: [] };
export let platformsOnMap = false, platformDetail: Pick<PlatformData, 'sectors' | 'tramMarks'> = {};
export const PLATFORMS = new PlatformIndex(), PLATFORM_MIN_ZOOM = 17;
export { platformKey };
const DOT_REACH = 25000, DOT_CELL = 2000, BOARD_ROWS = 6, BOTTOM_ROOM = 30, REFRESH_MS = 30000, NEAREST_M = 1000, OTHERS = 3, BASE_STOP_M = 150, TAP_R = 16;
const UNSURE_PX = 8, SAME_PX = 2, MODE_WORD: Record<PlatformMode, string> = { train: 'Train', tram: 'Tram', bus: 'Bus', boat: 'Boat', cable: 'Cable car' };
let dotArea: number[] | null = null, dots: PlatformPack | null = null, dotIndex: { stopOf: Uint32Array; cells: Map<number, number[]> } | null = null, boardAsks = 0;
declare const __PLATFORMS__: string | undefined, __PLATFORMS_WORKER__: string | undefined;
const edgeCentre = (edges: { ll: LngLat }[]): LngLat => edges.reduce<LngLat>((s, e) => [s[0] + e.ll[0] / edges.length, s[1] + e.ll[1] / edges.length], [0, 0]);
const platformFile = () => (typeof __PLATFORMS__ === 'string' ? __PLATFORMS__ : 'platforms.bin');
function dotIndexOf(pack: PlatformPack) {
  if (dotIndex) return dotIndex;
  const stopOf = new Uint32Array(pack.x.length), cells = new Map<number, number[]>();
  for (let s = 0; s < pack.uic.length; s++) stopOf.fill(s, pack.first[s], pack.first[s + 1]);
  for (let e = 0; e < pack.x.length; e++) ((c) => cells.get(c)?.push(e) ?? cells.set(c, [e]))(Math.floor(pack.x[e] / DOT_CELL) * 100000 + Math.floor(pack.y[e] / DOT_CELL));
  return (dotIndex = { stopOf, cells });
}
const eachCell = (cells: Map<number, number[]>, gx0: number, gy0: number, gx1: number, gy1: number, fn: (e: number) => void) => {
  for (let gx = gx0; gx <= gx1; gx++) for (let gy = gy0; gy <= gy1; gy++) for (const e of cells.get(gx * 100000 + gy) || []) fn(e);
};
function showPlatformsIfNeeded() {
  if (!dots || map.getZoom() < PLATFORM_MIN_ZOOM - 1.5) return;
  const b = map.getBounds(), c = map.getCenter(), cx = Math.round(c.lng * 1e5), cy = Math.round(c.lat * 1e5);
  const v = [Math.max(b.getWest() * 1e5, cx - DOT_REACH), Math.max(b.getSouth() * 1e5, cy - DOT_REACH),
    Math.min(b.getEast() * 1e5, cx + DOT_REACH), Math.min(b.getNorth() * 1e5, cy + DOT_REACH)];
  if (dotArea && v[0] >= dotArea[0] && v[1] >= dotArea[1] && v[2] <= dotArea[2] && v[3] <= dotArea[3]) return;
  const w = v[2] - v[0], h = v[3] - v[1], pack = dots, { stopOf, cells } = dotIndexOf(pack), inside: number[] = [];
  const a = (dotArea = [Math.max(v[0] - 2 * w, cx - 2 * DOT_REACH), Math.max(v[1] - 2 * h, cy - 2 * DOT_REACH),
    Math.min(v[2] + 2 * w, cx + 2 * DOT_REACH), Math.min(v[3] + 2 * h, cy + 2 * DOT_REACH)]);
  eachCell(cells, Math.floor(a[0] / DOT_CELL), Math.floor(a[1] / DOT_CELL), Math.floor(a[2] / DOT_CELL), Math.floor(a[3] / DOT_CELL),
    (e) => pack.x[e] >= a[0] && pack.x[e] <= a[2] && pack.y[e] >= a[1] && pack.y[e] <= a[3] && inside.push(e));
  PLATFORM_FC.features = inside.sort((p, q) => p - q).map((e) => ({ type: 'Feature', geometry: { type: 'Point', coordinates: [pack.x[e] / 1e5, pack.y[e] / 1e5] },
    properties: { id: String(pack.uic[stopOf[e]]), i: e - pack.first[stopOf[e]], ref: pack.refNames[pack.ref[e]] } }));
  platformsOnMap = true;
  (map.getSource('platforms') as maplibregl.GeoJSONSource | undefined)?.setData(PLATFORM_FC);
}
function withDetail({ detail, ...pack }: PackedPlatforms): PlatformPack {
  let tables: Pick<PlatformPack, 'sectors' | 'tramMarks'> | null = null;
  const read = () => (tables ||= JSON.parse(detail) as Pick<PlatformPack, 'sectors' | 'tramMarks'>);
  typeof requestIdleCallback === 'function' ? requestIdleCallback(() => read(), { timeout: 5000 }) : setTimeout(read, 1000);
  return Object.defineProperties(pack as PlatformPack, { sectors: { get: () => read().sectors, enumerable: true }, tramMarks: { get: () => read().tramMarks, enumerable: true } });
}
async function readHere(zipped: ArrayBuffer): Promise<PlatformPack | null> {
  const bytes = typeof DecompressionStream === 'function'
    ? new Uint8Array(await new Response(new Response(zipped).body!.pipeThrough(new DecompressionStream('gzip'))).arrayBuffer())
    : (await load(import.meta.url, () => import('../inflate.ts'))).gunzip(new Uint8Array(zipped));
  return (performance.mark('platforms-data'), unpackPlatforms(bytes));
}
async function loadPlatforms(): Promise<PlatformPack | null> {
  let worker: Worker | null = null, answer: Promise<PlatformsAnswer | null> | null = null, late = 0;
  try {
    if (typeof __PLATFORMS_WORKER__ === 'string' && window.Worker && typeof DecompressionStream === 'function') {
      const w = (worker = new Worker(new URL(__PLATFORMS_WORKER__, document.baseURI)));
      answer = new Promise((r) => Object.assign(w, { onmessage: (e: MessageEvent<PlatformsAnswer>) => r(e.data), onerror: () => r(null), onmessageerror: () => r(null) }));
    }
  } catch { worker = null; }
  try {
    const early = window.EARLY_PLATFORMS, fresh = () => steadyFetch((signal) => fetch(platformFile(), { signal }));
    window.EARLY_PLATFORMS = null;
    const zipped = await (early ? steadyFetch(() => early).catch(fresh) : fresh());
    if (!worker || !answer) return await readHere(zipped);
    worker.postMessage(zipped);
    const a = await Promise.race([answer, new Promise<null>((r) => (late = window.setTimeout(() => r(null), 10000)))]);
    clearTimeout(late);
    if (!a || 'error' in a) return (a && console.warn('platforms worker:', a.error), await readHere(zipped));
    return (performance.mark('platforms-data'), a.pack && withDetail(a.pack));
  } finally { worker?.terminate(); }
}
export const startPlatformsIfKept = (): void => void (navigator.serviceWorker?.controller && typeof caches !== 'undefined'
  && caches.match(new URL(platformFile(), document.baseURI).href).then((kept) => void (kept && startPlatforms()), () => {}));
let attempt: Promise<void> | null = null, failures = 0, retryAt = 0, firstOver!: () => void;
/** The first attempt is over, whether the platforms came or not. */
export const platformsReady = new Promise<void>((resolve) => { firstOver = resolve; });
/** The attempt under way, or the one that loaded them (PLATFORMS.size tells); after a failed one, the next call tries again,
 * one by itself (`auto`) only after 30 s, doubling to 10 min: a file that cannot be read is downloaded whole each time. */
export const startPlatforms = (auto = false): Promise<void> => (!attempt && auto && Date.now() < retryAt ? Promise.resolve() : attempt ??= (performance.mark('platforms-start'), loadPlatforms().then((pack) => {
  if (!pack) throw new Error('not readable');
  (PLATFORMS.load(pack), (dots = platformDetail = pack), showPlatformsIfNeeded(), performance.mark('platforms-ready'));
  prefetchPlaces();
}).catch((e: unknown) => (([attempt, retryAt] = [null, Date.now() + Math.min(30000 * 2 ** failures++, 600000)]), console.warn('platforms:', e))).finally(firstOver)));
export function platformLayers(): maplibregl.LayerSpecification[] {
  const labelled: maplibregl.ExpressionSpecification = ['!=', ['get', 'ref'], ''];
  const fadeIn: maplibregl.ExpressionSpecification = ['interpolate', ['linear'], ['zoom'], PLATFORM_MIN_ZOOM, 0, PLATFORM_MIN_ZOOM + 0.4, 1];
  return [
    { id: 'platform-dot', type: 'circle', source: 'platforms', minzoom: PLATFORM_MIN_ZOOM,
      paint: { 'circle-color': '#ffffff', 'circle-opacity': fadeIn,
        'circle-radius': ['interpolate', ['linear'], ['zoom'], PLATFORM_MIN_ZOOM, ['case', labelled, 7, 4], 19, ['case', labelled, 11, 6]] } },
    { id: 'platform-ref', type: 'symbol', source: 'platforms', minzoom: PLATFORM_MIN_ZOOM, filter: labelled,
      layout: { 'text-field': ['get', 'ref'], 'text-font': ['Frutiger Neue Bold'], 'text-size': ['interpolate', ['linear'], ['zoom'], PLATFORM_MIN_ZOOM, 10, 19, 14],
        'text-offset': [0, 0.135], 'text-padding': 0, 'text-ignore-placement': true },
      paint: { 'text-color': '#1c1c1e', 'text-halo-color': '#1c1c1e', 'text-halo-width': 0.6, 'text-opacity': fadeIn } },
  ];
}
export const platformPopup = new maplibregl.Popup({ closeButton: false, closeOnClick: false, className: 'pf-pop', maxWidth: 'none', offset: 16 });
popupLayer(platformPopup, 'popup');
const topUiPx = () => (parseFloat(getComputedStyle(document.documentElement).getPropertyValue('--top-ui')) || 0) + 8;
const panDelta = (lo: number, hi: number, min: number, max: number) => (lo < min ? lo - min : hi > max ? Math.min(hi - max, lo - min) : 0);
platformPopup.on('open', () => requestAnimationFrame(function fit() {
  if (!platformPopup.isOpen() || document.body.matches('.following, .vehicle-following')) return;
  if (map.isMoving()) return void map.once('moveend', fit);
  const r = platformPopup.getElement()?.getBoundingClientRect();
  if (r) ((dx, dy) => (dx || dy) && map.panBy([dx, dy]))(panDelta(r.left, r.right, mapSpace.side - 40, innerWidth - 8), panDelta(r.top, r.bottom, topUiPx(), innerHeight - 8 - mapSpace.foot));
}));
let under: { req: number; show: (stay: boolean) => void } | null = null;
export const closeBoard = () => (([popup.req, popup.place, under] = [popup.req + 1, null, null]), platformPopup.remove());
const showUnder = (stay = false) => ((u) => ((under = null), u && u.req === popup.req && platformPopup.isOpen() && u.show(stay)))(under);
LAYERS.onChange(() => under && LAYERS.top() === 'popup' && showUnder());
const directionsButton = (id: string, st: { name: string; mode: PlatformMode; edges: { ll: LngLat }[] }) => mkBtn('pf-go', () => ((kanteId) =>
  showDestinationJourney({ title: st.name, subtitle: MODE_WORD[st.mode], lngLat: edgeCentre(st.edges), ...(kanteId ? { kanteId, origin: 'kante' } : {}) }))(
  KANTE?.stationIdOf(id) || undefined), GO_SVG, 'Directions');
const followFromBoard = (d: BoardDeparture) => void load(import.meta.url, () => import('./vehicle-follow.ts'))
  .then((m) => (m.followDeparture(d), LAYERS.top() === 'popup' && showUnder(true)), (e: unknown) => (console.warn(e), showUnder()));
export async function openPlatform(f: PlatformTap) {
  const had = under;
  [popup.place, under] = [null, null];
  if (had && LAYERS.top() !== 'popup') LAYERS.of(LAYERS.top()!).close();
  const uic = String(f.properties.id), st = PLATFORMS.get(uic), whole = !!st && f.properties.i == null;
  const edge = whole ? { ref: '', level: null, ll: edgeCentre(st.edges) } : st?.edges[f.properties.i!];
  if (!st || !edge) return;
  const req = ++popup.req, word = edge.ref ? nounOf(st.mode) : st.mode === 'train' || st.mode === 'cable' ? 'Station' : 'Stop';
  const dot = Object.assign(mk('span', 'pf-dot', edge.ref), edge.ref ? {} : { innerHTML: icon(st.mode) });
  let limit = BOARD_ROWS, last: BoardDeparture[] = [], drawn = '', askedAt = nowMs(), handMoved = false, wide = map.getContainer().clientWidth, turnT = 0;
  const head = el('div', 'pf-head', dot,
    el('div', 'pf-name', mk('b', null, st.name), mk('small', null, (edge.ref ? `${word} ${edge.ref}` : word) + (edge.level ? ` · Level ${levelShort(edge.level)}` : ''))),
    whole && widgetButton(uic, st, () => last));
  const note = mk('p', 'pf-note', 'Loading departures…'), list = mk('ul', 'pf-list'), stale = mk('p', 'pf-note pf-stale');
  const acts = el('div', 'pf-acts', directionsButton(uic, st),
    ...SLOTS.render('platform.views', (v) => v({ uic, edge: { ll: edge.ll, ref: edge.ref, level: edge.level ?? null }, whole })));
  const box = el('div', 'pf-box', head, note, list, stale, acts);
  platformPopup.setLngLat(edge.ll).setDOMContent(box).addTo(map);
  const noun = nounOf(st.mode), edgeKey = platformKey(edge.ref), changed = (d: BoardDeparture) => !!d.plannedLabel && platformKey(d.plannedLabel) !== platformKey(d.label);
  const movedAway = (d: BoardDeparture) => !!edgeKey && changed(d) && platformKey(d.plannedLabel) === edgeKey && !d.edges.includes(f.properties.i!);
  let shown = new Map<string, { li: HTMLElement; sig: string }>();
  const keyOf = (d: BoardDeparture) => (d.tripId ? `${d.tripId} ${d.serviceDate} ${d.seq}` : `${d.time} ${JSON.stringify(d.shown)} ${d.headsign || d.towards || ''}`);
  const alive = () => req === popup.req && platformPopup.isOpen(), anchor = () => platformPopup.setLngLat(edge.ll);
  const resetList = () => ((drawn = ''), list.replaceChildren(), shown.clear()), placeCard = (asked = false) => (anchor(), keepOnScreen(asked));
  const keepUnder = (row: HTMLElement) => {
    const cam = { center: map.getCenter(), zoom: map.getZoom(), bearing: map.getBearing(), pitch: map.getPitch(), padding: map.getPadding() };
    platformPopup.getElement()?.classList.add('pf-under');
    under = { req, show: (stay) => (platformPopup.getElement()?.classList.remove('pf-under'), !stay && (map.easeTo({ ...cam, duration: 600 }), anchor(),
      (row.isConnected ? row : list.querySelector<HTMLElement>('button'))?.focus({ preventScroll: true }), void refresh())) };
  };
  const rowOf = (d: BoardDeparture, place: string) => {
    const isCh = !!place && changed(d), chip = place ? mk('span', isCh ? 'pf-pl changed' : 'pf-pl') : null;
    if (chip) (isCh && Object.assign(chip, { innerHTML: WARN_SVG, title: `${noun} ${place}, not ${d.plannedLabel}` }),
      chip.append(mk('span', 'sr-only', `${noun} `), place, ...(isCh ? [mk('span', 'sr-only', `, not ${d.plannedLabel}`)] : [])));
    const row = mkBtn(d.cancelled ? 'pf-row cancelled' : 'pf-row', () => (keepUnder(row), followFromBoard(d)), null,
      mk('time', null, fmtTime(d.time)), badge(d.shown), mk('span', 'pf-to', d.headsign || d.towards || ''),
      d.cancelled ? mk('span', 'pf-cx', 'Cancelled') : d.late > 0 && lateMark(d.late, 'j-delay'), chip);
    return el('li', null, row);
  };
  const keepOnScreen = (asked: boolean, done?: () => void, again = false) => {
    if (!alive()) return;
    if (map.isMoving()) return void map.once('moveend', () => keepOnScreen(asked, done, again));
    const card = platformPopup.getElement()?.getBoundingClientRect();
    if (!card || (!asked && handMoved) || card.bottom <= 0 || card.top >= window.innerHeight) return done?.();
    const below = card.bottom + BOTTOM_ROOM + mapSpace.foot - window.innerHeight, above = topUiPx() - card.top;
    const want = below > 0 ? below : above > 0 ? above : 0, by = want > 0 ? Math.max(0, Math.min(want, below > 0 ? -above : -below)) : 0;
    if (by > 0) map.panBy([0, below > 0 ? by : -by], { duration: 250 });
    if (want - by > 0) {
      const floor = window.innerHeight < 480 || document.documentElement.hasAttribute('data-big-text') ? 64 : 120;
      list.style.maxHeight = `${Math.max(Math.min(floor, list.clientHeight), list.clientHeight - (want - by))}px`;
      if (!again) return void requestAnimationFrame(() => keepOnScreen(asked, done, true));
    }
    done?.();
  };
  const laterRow = () => el('li', 'pf-later', mkBtn('pf-later-btn', () => {
    const from = limit;
    [limit, drawn] = [limit + BOARD_ROWS, ''];
    draw(last);
    anchor();
    const first = list.querySelectorAll<HTMLElement>('.pf-row')[from];
    first?.focus({ preventScroll: true });
    keepOnScreen(true, () => first?.isConnected && ((lr, rr) => rr.bottom > lr.bottom && (list.scrollTop += rr.top - lr.top))(
      list.getBoundingClientRect(), first.getBoundingClientRect()));
  }, null, 'Later departures'));
  const draw = (board: BoardDeparture[]): boolean => {
    last = board;
    const all = board.filter((d) => d.time >= nowMs()), here = whole ? all : all.filter((d) => d.edges.includes(f.properties.i!) || movedAway(d));
    const pool = here.length ? here : all, rows = pool.slice(0, limit);
    const text = !all.length ? 'No departures in the next hours.' : here.length ? '' : 'From other platforms:';
    const placeOf = (d: BoardDeparture) => (d.label && (whole || !here.length || platformKey(d.label) !== edgeKey || changed(d)) ? d.label : '');
    const sigs = rows.map((d) => [d.time, JSON.stringify(d.shown), d.headsign || d.towards || '', d.late, d.cancelled, placeOf(d), changed(d)].join(' '));
    const sig = text + sigs.join('|') + (pool.length > limit ? '+' : '');
    if (sig === drawn) return false;
    [drawn, note.textContent] = [sig, text];
    const active = list.contains(document.activeElement) ? document.activeElement as HTMLElement : null;
    const buttons = () => [...list.querySelectorAll<HTMLElement>('button')], activeAt = active ? buttons().indexOf(active) : -1;
    const activeKey = active && ([...shown].find(([, r]) => r.li.contains(active))?.[0] ?? (active.closest('.pf-later') ? 'later' : null));
    const next = new Map<string, { li: HTMLElement; sig: string }>(), lis = rows.map((d, i) => {
      let k = keyOf(d);
      while (next.has(k)) k += '+';
      const had = shown.get(k), li = had && had.sig === sigs[i] ? had.li : rowOf(d, placeOf(d));
      return (next.set(k, { li, sig: sigs[i] }), li);
    });
    shown = next;
    if (pool.length > limit) lis.push(list.querySelector<HTMLElement>(':scope > .pf-later') ?? laterRow());
    for (const c of [...list.children]) if (!lis.includes(c as HTMLElement)) c.remove();
    lis.forEach((li, i) => list.children[i] !== li && list.insertBefore(li, list.children[i] ?? null));
    if (active && document.activeElement !== active) {
      const again = activeKey === 'later' ? list.querySelector<HTMLElement>('.pf-later-btn') : activeKey && next.get(activeKey)?.li.querySelector('button'), allBtns = buttons();
      (again || allBtns[Math.min(activeAt, allBtns.length - 1)])?.focus({ preventScroll: true });
    }
    return true;
  };
  const fetchFresh = async (): Promise<boolean | null> => {
    const all = await KANTE_BOARD!.load(uic, st, f.properties.i);
    return !alive() ? null : (([askedAt, stale.textContent] = [nowMs(), '']), draw(all));
  };
  const byHand = (e: { originalEvent?: unknown }) => e.originalEvent && (handMoved = true);
  const onTurn = () => {
    if (!alive()) return void map.off('resize', onTurn);
    const w = map.getContainer().clientWidth;
    if (w !== wide) ((wide = w), clearTimeout(turnT),
      (turnT = window.setTimeout(() => alive() && ((list.style.maxHeight = ''), anchor(), requestAnimationFrame(() => keepOnScreen(true))), 150)));
  };
  const loadBoard = async () => {
    box.querySelector('.pf-retry')?.remove();
    const recent = KANTE_BOARD!.recent(uic, st, f.properties.i);
    recent ? ((drawn = ''), draw(recent), anchor()) : ((note.textContent = 'Loading departures…'), resetList());
    try {
      if ((await fetchFresh()) === null) return;
      const b = whole ? widgetBridge() : null, s = b?.boardSeen ? widgetStopOf(uic, st) : null;
      if (s) void b!.boardSeen!(s).catch(() => {});
    } catch (e) {
      if (!alive()) return;
      resetList();
      const why = engineFailure(e);
      note.textContent = why ? engineMessage(why, 'Departures') : 'Departures could not be loaded.';
      if (why === 'down' && !navigator.onLine) addEventListener('online', () => alive() && loadBoard(), { once: true });
      if (why !== 'off') note.after(mkBtn('pf-3d pf-retry', loadBoard, null, 'Try again'));
    }
    placeCard();
  };
  const refresh = async () => {
    if (!alive()) return stop();
    if (document.hidden || !drawn) return;
    const before = stale.textContent;
    let redrawn: boolean | null = false;
    try {
      if ((redrawn = await fetchFresh()) === null) return;
    } catch {
      if (!alive() || !drawn) return;
      stale.textContent = navigator.onLine === false ? `No connection · departures as of ${fmtTime(askedAt)}` : '';
    }
    if (redrawn || stale.textContent !== before) placeCard();
  };
  const onShow = () => !document.hidden && void refresh();
  const onMap = (ev: 'movestart' | 'resize', fn: (e: never) => void) => (map.on(ev as never, fn), () => map.off(ev as never, fn));
  const onDom = (t: EventTarget, ev: string, fn: () => void) => (t.addEventListener(ev, fn), () => t.removeEventListener(ev, fn));
  const tick = window.setInterval(() => (!alive() ? stop() : !document.hidden && drawn && draw(last) && placeCard()), 5000);
  const timer = window.setInterval(refresh, REFRESH_MS);
  const offs = [() => clearInterval(tick), () => clearInterval(timer), onMap('movestart', byHand), onMap('resize', onTurn),
    onDom(document, 'visibilitychange', onShow), onDom(globalThis, 'online', onShow)];
  const stop = () => offs.forEach((fn) => fn());
  platformPopup.once('close', stop);
  void loadBoard();
}
export function nearestStops(ll: LngLat, n: number, reachM = NEAREST_M): string[] {
  if (!dots) return [];
  const pack = dots, { stopOf, cells } = dotIndexOf(pack), x = ll[0] * 1e5, y = ll[1] * 1e5, kx = Math.cos((ll[1] * Math.PI) / 180);
  const gx = Math.floor(x / DOT_CELL), gy = Math.floor(y / DOT_CELL), near = new Map<number, number>(), reach = (Math.min(reachM, NEAREST_M) / 1.113) ** 2;
  eachCell(cells, gx - 1, gy - 1, gx + 1, gy + 1, (e) => ((d, s) => d < (near.get(s) ?? Infinity) && near.set(s, d))(
    ((pack.x[e] - x) * kx) ** 2 + (pack.y[e] - y) ** 2, stopOf[e]));
  return [...near].filter(([, d]) => d <= reach).sort((a, b) => a[1] - b[1]).slice(0, n).map(([s]) => String(pack.uic[s]));
}
async function openStopBoard(id: string, near: string[]) {
  const st = PLATFORMS.get(id);
  if (!st) return;
  viewChosen();
  const c = map.getContainer(), side = c.clientWidth >= 700 && (document.body.classList.contains('journey-mode') || placeView.side) ? 222 : 0;
  map.flyTo({ center: edgeCentre(st.edges), zoom: Math.max(map.getZoom(), 17), bearing: 0, pitch: 0,
    offset: [side, -Math.round(c.clientHeight * 0.22)], padding: { top: 0, bottom: 0, left: 0, right: 0 }, maxDuration: 2500 });
  const opening = openPlatform({ properties: { id, i: null } }), req = popup.req;
  await opening;
  if (req !== popup.req) return;
  const card = platformPopup.getElement(), head = card?.querySelector('.pf-head'), name = card?.querySelector<HTMLElement>('.pf-name b');
  const others = near.filter((o) => o !== id).flatMap((o) => ((ost) => (ost ? [[o, ost] as const] : []))(PLATFORMS.get(o)));
  if (head && others.length) head.after(el('div', 'pf-near', mk('span', 'pf-near-label', 'Also near:'), ...others.map(([o, ost]) =>
    mkBtn('pf-near-btn', () => void openStopBoard(o, near), null, Object.assign(mk('span', null, ost.name), { translate: false }), mk('small', null, MODE_WORD[ost.mode])))));
  if (name) (Object.assign(name, { tabIndex: -1 }).classList.add('sr-focus'), name.focus({ preventScroll: true }));
}
/** False: no such stop. Platforms that did not load are said here. */
async function openBoardWith(pick: () => { id: string; ll: LngLat } | null): Promise<boolean> {
  const ask = ++boardAsks, req = popup.req;
  await startPlatforms();
  const target = ask === boardAsks && req === popup.req ? pick() : undefined;
  if (target === null) return !PLATFORMS.size && (showToast('Departures could not be loaded.'), true);
  if (target) await openStopBoard(target.id, [target.id, ...nearestStops(target.ll, 1 + OTHERS).filter((o) => o !== target.id)].slice(0, 1 + OTHERS));
  return true;
}
export const openNearestBoard = (ll: LngLat, reachM = NEAREST_M) => openBoardWith(() => ((id) => (id ? { id, ll } : null))(nearestStops(ll, 1, reachM)[0]));
export const openBoardById = (id: string) => openBoardWith(() => ((st) => (st ? { id, ll: edgeCentre(st.edges) } : null))(PLATFORMS.get(id)));
function baseStopAt(p: maplibregl.Point, r: number): { uic: string; ll: LngLat } | null {
  const layers = (map.getStyle()?.layers || []).filter((l) => 'source-layer' in l && l['source-layer'] === 'poi').map((l) => l.id);
  const stops = layers.length ? map.queryRenderedFeatures([[p.x - r, p.y - r], [p.x + r, p.y + r]], { layers })
    .filter((f) => f.geometry.type === 'Point' && Number(f.properties.station_id) > 0) : [];
  if (!stops.length) return null;
  const dist = (f: maplibregl.MapGeoJSONFeature) => map.project((f.geometry as GeoJSON.Point).coordinates as LngLat).dist(p);
  const f = stops.reduce((a, b) => (dist(b) < dist(a) ? b : a));
  return { uic: String(Number(f.properties.station_id)), ll: (f.geometry as GeoJSON.Point).coordinates as LngLat };
}
async function openBaseStop(s: { uic: string; ll: LngLat }) {
  popup.req++;
  if (!(await openBoardById(s.uic)) && !(await openNearestBoard(s.ll, BASE_STOP_M))) showToast('No departures known for this stop.');
}
export const engineFailure = (e: unknown): 'off' | 'down' | null => ((why) => (why === 'off' || why === 'down' ? why : null))(KANTE ? KANTE.failure(e) : 'off');
export const engineMessage = (why: 'off' | 'down', what: string) => serviceUnavailable(what, why);
export type MapTap = { d: number; open: () => void };
const mapTaps: ((p: maplibregl.Point) => MapTap | null)[] = [];
export const addMapTap = (fn: (p: maplibregl.Point) => MapTap | null) => (mapTaps.push(fn), () => ((i) => i >= 0 && mapTaps.splice(i, 1))(mapTaps.indexOf(fn)));
export function start() {
  map.on('move', showPlatformsIfNeeded);
  setTimeout(() => startPlatforms(true), 8000);
  addEventListener('online', () => failures && void startPlatforms());
  map.on('click', (e) => {
    if (WALK_PACE.drawing() || pinTap(e.lngLat.toArray())) return;
    const r = TAP_R, overlays = SLOTS.list('map.overlays'), layers = ['platform-dot', ...overlays.flatMap((o) => o.tapLayers || [])].filter((id) => map.getLayer(id));
    const found = layers.length ? map.queryRenderedFeatures([[e.point.x - r, e.point.y - r], [e.point.x + r, e.point.y + r]], { layers }) : [];
    const ptOf = (f: maplibregl.MapGeoJSONFeature) => map.project((f.geometry as GeoJSON.Point).coordinates as LngLat);
    const hits = found.map((f) => ({ f, d: ptOf(f).dist(e.point) })).sort((a, b) => a.d - b.d);
    const other = mapTaps.map((fn) => fn(e.point)).filter((t): t is MapTap => !!t).sort((a, b) => a.d - b.d)[0];
    if (other && (!hits.length || other.d < hits[0].d)) return other.open();
    if (!hits.length) return ((s) => (s ? void openBaseStop(s) : void (!under && closeBoard())))(vehicleUnder(e.point) ? null : baseStopAt(e.point, r));
    const hit = hits[0].f, at = ptOf(hit);
    if (hits.some((x) => x.d - hits[0].d < UNSURE_PX && ptOf(x.f).dist(at) > SAME_PX) && map.getZoom() < map.getMaxZoom() - 1)
      return (!under && closeBoard(), void map.easeTo({ zoom: map.getZoom() + 1, around: e.lngLat, duration: 350 }));
    if (hit.layer.id === 'platform-dot') openPlatform(hit as unknown as PlatformTap);
    else overlays.find((o) => (o.tapLayers || []).includes(hit.layer.id))?.onTap?.(hit);
  });
  SLOTS.onChange('platform.views', () => !popup.place && platformPopup.isOpen() && (popup.req++, platformPopup.remove()));
  for (const [ev, cur] of [['mouseenter', 'pointer'], ['mouseleave', '']] as const) map.on(ev, 'platform-dot', () => { map.getCanvas().style.cursor = cur; });
}
