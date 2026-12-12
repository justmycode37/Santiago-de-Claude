// ---------- Platforms & stop edges ----------
// Exact position of every platform (Gleis) and bus/tram stop edge (Kante) in Switzerland, from the
// official ATLAS data (platforms.js, built by tools/build_platforms.py; the page loads it packed, as platforms.bin:
// src/platform-pack.ts). Always drawn on the map from zoom 17, and used to put journey boarding/alighting points on
// the right platform.
import * as maplibregl from 'maplibre-gl';
import { map } from './map.ts';
import { pinTap } from './pins.ts';
import { prefetchPlaces } from './map-places.ts';
import { SLOTS } from '../extensions/slots.ts';
import { fmtTime } from './journey-steps.ts';
import { mk, serviceUnavailable } from '../dom.ts';
import { platformKey } from '../util.ts';
import { badge, levelShort, nounOf } from './live-vehicles.ts';
import { popup } from './state.ts';
import { KANTE_BOARD, type BoardDeparture } from '../engine-departures.ts';
import { KANTE } from '../engine.ts';
import { nowMs } from '../now.ts';
import { WALK_PACE } from '../walk-pace.ts';
import { popupLayer } from '../layers.ts';
import { load } from '../lazy.ts';
import { unpackPlatforms, type PlatformPack } from '../platform-pack.ts';
import type { PackedPlatforms, PlatformsAnswer } from './platforms-worker.ts';
import { PlatformIndex } from '../platform-index.ts';

/** The properties of a dot on the map (source 'platforms'): the stop's UIC number, the edge's index and name. */
interface PlatformDotProps { id: string; i: number; ref: string }
/** A dot as the map gives it back for a tap (queryRenderedFeatures). */
type PlatformDotFeature = maplibregl.MapGeoJSONFeature & { properties: PlatformDotProps };
/** What openPlatform() reads of a tapped dot. i null: the stop as a whole (Scan knows the stop, not the edge). */
interface PlatformTap { properties: { id: string; i: number | null } }

export const PLATFORM_FC: GeoJSON.FeatureCollection<GeoJSON.Point, PlatformDotProps> = { type: 'FeatureCollection', features: [] };
export const EMPTY_FC: GeoJSON.FeatureCollection = { type: 'FeatureCollection', features: [] };
// The map gets the dots of the area around the view, not all ~52,000 of them: handing it those took the page's
// thread a moment and occupied a map worker indexing them, which held up the base map tiles. The area is the view and
// twice as much again on each side (the view at most DOT_REACH from its centre, the area twice that), from when the
// map first comes near the zoom where the dots show; a view that moves out of it gets a new one.
export let platformsOnMap = false;
/** The area whose dots the map has: west, south, east, north (degrees × 100 000). */
let dotArea: number[] | null = null;
const DOT_REACH = 25000; // 0.25°, ~20 km
/** The edges by square of DOT_CELL (degrees × 100 000) they are in: their places among all edges (pack.x, pack.y). */
const DOT_CELL = 2000;
/** The platform data, once it has come. */
let dots: PlatformPack | null = null;
/** Per edge its stop (by their places in the data), and the edges by square: made the first time the dots are needed
 *  (not when the data comes, which is when the page is busiest). */
let dotIndex: { stopOf: Uint32Array; cells: Map<number, number[]> } | null = null;
const cellOf = (x: number, y: number) => Math.floor(x / DOT_CELL) * 100000 + Math.floor(y / DOT_CELL);
function dotIndexOf(pack: PlatformPack) {
  if (dotIndex) return dotIndex;
  const stopOf = new Uint32Array(pack.x.length), cells = new Map<number, number[]>();
  for (let s = 0; s < pack.uic.length; s++) stopOf.fill(s, pack.first[s], pack.first[s + 1]);
  for (let e = 0; e < pack.x.length; e++) {
    const cell = cellOf(pack.x[e], pack.y[e]);
    const list = cells.get(cell);
    if (list) list.push(e); else cells.set(cell, [e]);
  }
  return dotIndex = { stopOf, cells };
}
function showPlatformsIfNeeded() {
  if (!dots || map.getZoom() < PLATFORM_MIN_ZOOM - 1.5) return;
  const b = map.getBounds(), c = map.getCenter(), cx = Math.round(c.lng * 1e5), cy = Math.round(c.lat * 1e5);
  // the view, but not further than DOT_REACH from its centre (a tilted map sees to the horizon)
  const view = [Math.max(b.getWest() * 1e5, cx - DOT_REACH), Math.max(b.getSouth() * 1e5, cy - DOT_REACH),
    Math.min(b.getEast() * 1e5, cx + DOT_REACH), Math.min(b.getNorth() * 1e5, cy + DOT_REACH)];
  if (dotArea && view[0] >= dotArea[0] && view[1] >= dotArea[1] && view[2] <= dotArea[2] && view[3] <= dotArea[3]) return;
  const w = view[2] - view[0], h = view[3] - view[1];
  // beyond the view even where the view is cut at DOT_REACH, so the next frame of a tilted map is still inside it
  const area = dotArea = [Math.max(view[0] - 2 * w, cx - 2 * DOT_REACH), Math.max(view[1] - 2 * h, cy - 2 * DOT_REACH),
    Math.min(view[2] + 2 * w, cx + 2 * DOT_REACH), Math.min(view[3] + 2 * h, cy + 2 * DOT_REACH)];
  const pack = dots, { stopOf, cells } = dotIndexOf(pack), inside: number[] = [];
  for (let gx = Math.floor(area[0] / DOT_CELL); gx <= Math.floor(area[2] / DOT_CELL); gx++) {
    for (let gy = Math.floor(area[1] / DOT_CELL); gy <= Math.floor(area[3] / DOT_CELL); gy++) {
      for (const e of cells.get(gx * 100000 + gy) || []) {
        if (pack.x[e] >= area[0] && pack.x[e] <= area[2] && pack.y[e] >= area[1] && pack.y[e] <= area[3]) inside.push(e);
      }
    }
  }
  // in the order of the data, which is the order dots in the same place are drawn in
  PLATFORM_FC.features = inside.sort((p, q) => p - q).map((e) => {
    const s = stopOf[e];
    return { type: 'Feature', properties: { id: String(pack.uic[s]), i: e - pack.first[s], ref: pack.refNames[pack.ref[e]] },
      geometry: { type: 'Point', coordinates: [pack.x[e] / 1e5, pack.y[e] / 1e5] } };
  });
  platformsOnMap = true;
  const src = map.getSource('platforms') as maplibregl.GeoJSONSource | undefined;
  if (src) src.setData(PLATFORM_FC);
}
export const PLATFORMS = new PlatformIndex(); // station id (UIC) → { name, mode, edges: [{ ref, key, bearing, ll }] }

export { platformKey };

/** The small indexes the live canvas needs besides the stops. */
export let platformDetail: Pick<PlatformData, 'sectors' | 'tramMarks'> = {};
function indexPlatforms(pack: PlatformPack) {
  PLATFORMS.load(pack);
  dots = pack;
  showPlatformsIfNeeded();
  platformDetail = pack; // (its sectors and tramMarks: from the worker, read when first asked for)
}

/** platforms.bin as the build publishes it, named by its content (platforms-<hash>.bin, scripts/build.mts). */
declare const __PLATFORMS__: string | undefined;
/** The worker that unzips and reads it (src/app/platforms-worker.ts, dist/platforms-worker-<hash>.js). */
declare const __PLATFORMS_WORKER__: string | undefined;
/**
 * platforms.bin (src/platform-pack.ts), unzipped and read; null when it is missing or of another format. Read in a
 * worker, which is started while the file downloads; where there is none, or it cannot start, here.
 */
async function loadPlatforms(): Promise<PlatformPack | null> {
  let worker: Worker | null = null, answer: Promise<PlatformsAnswer | null> | null = null;
  try {
    if (typeof __PLATFORMS_WORKER__ === 'string' && window.Worker && typeof DecompressionStream === 'function') {
      const w = worker = new Worker(new URL(__PLATFORMS_WORKER__, document.baseURI));
      // listened to from the start: a worker that cannot load says so while the file is still downloading
      answer = new Promise((resolve) => {
        w.onmessage = (e: MessageEvent<PlatformsAnswer>) => resolve(e.data);
        w.onerror = w.onmessageerror = () => resolve(null);
      });
    }
  } catch { worker = null; }
  try {
    const file = typeof __PLATFORMS__ === 'string' ? __PLATFORMS__ : 'platforms.bin';
    // the download the <head> started (src/inline/early.ts), else one of its own
    const early = window.EARLY_PLATFORMS;
    window.EARLY_PLATFORMS = null; // (taken: the <head> starts none now)
    const res = await (early ? early.catch(() => fetch(file)) : fetch(file));
    if (!res.ok || !res.body) return null;
    if (!worker || !answer) return readHere(res.body);
    const zipped = await res.arrayBuffer();
    worker.postMessage(zipped); // a copy: the file is kept for reading here should the worker not answer
    // (a worker the browser stopped without an error event never answers: read here after 10 s)
    let late = 0;
    const a = await Promise.race([answer, new Promise<null>((r) => { late = window.setTimeout(() => r(null), 10000); })]);
    clearTimeout(late);
    // no answer, or the worker could not read it (a quirk or memory of its own): read here, from the copy kept
    if (!a || 'error' in a) {
      if (a) console.warn('platforms worker:', a.error);
      return readHere(new Response(zipped).body!);
    }
    performance.mark('platforms-data'); // what follows until 'platforms-ready' is the page's thread's work
    return a.pack && withDetail(a.pack);
  } finally {
    worker?.terminate();
  }
}
/** The worker's data, its tables (sectors, tramMarks) read from their JSON the first time they are asked for, or once
 *  the page is idle. */
function withDetail({ detail, ...pack }: PackedPlatforms): PlatformPack {
  let tables: Pick<PlatformPack, 'sectors' | 'tramMarks'> | null = null;
  const read = () => tables ||= JSON.parse(detail) as Pick<PlatformPack, 'sectors' | 'tramMarks'>;
  if (typeof requestIdleCallback === 'function') requestIdleCallback(() => read(), { timeout: 5000 }); else setTimeout(read, 1000);
  return Object.defineProperties(pack as PlatformPack, {
    sectors: { get: () => read().sectors, enumerable: true },
    tramMarks: { get: () => read().tramMarks, enumerable: true },
  });
}
/** platforms.bin unzipped and read on the page's thread. */
async function readHere(body: NonNullable<Response['body']>): Promise<PlatformPack | null> {
  const bytes = typeof DecompressionStream === 'function'
    ? new Uint8Array(await new Response(body.pipeThrough(new DecompressionStream('gzip'))).arrayBuffer())
    : (await load(import.meta.url, () => import('../inflate.ts'))).gunzip(new Uint8Array(await new Response(body).arrayBuffer()));
  performance.mark('platforms-data'); // unzipped: what follows until 'platforms-ready' is the page's thread's work
  return unpackPlatforms(bytes);
}

// Loaded after the first map view (~470 kB). startPlatforms() runs on the first map idle, when a journey needs it,
// or after 8 s at the latest; on a later visit whose service worker has the file on the device, while the first view
// draws (startPlatformsIfKept()).
/** Starts the platforms' data now when the file is on the device (the service worker's cache, src/sw/sw.ts): nothing
 *  to download, so its worker reads it while the first view draws instead of after it. Else it waits as above. */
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
    performance.mark('platforms-start'); // the marks: how long the data takes (tools/perf/platforms-bench.mjs)
    loadPlatforms().then((pack) => {
      if (!pack) return resolve(); // journeys fall back to station positions
      indexPlatforms(pack);
      performance.mark('platforms-ready');
      resolve();
      // then, once the page is idle, the places the search looks through (map-places/), so a search has them at once
      prefetchPlaces();
    }, () => resolve());
  };
});

// Neutral white dots that only appear when zoomed in close (street level)
export const PLATFORM_MIN_ZOOM = 17;
const PLATFORM_TEXT_NUDGE = 0.135; // em down: the font sits high in its line box (measured)
export function platformLayers(): maplibregl.LayerSpecification[] {
  const labelled: maplibregl.ExpressionSpecification = ['!=', ['get', 'ref'], ''];
  const fadeIn: maplibregl.ExpressionSpecification = ['interpolate', ['linear'], ['zoom'], PLATFORM_MIN_ZOOM, 0, PLATFORM_MIN_ZOOM + 0.4, 1];
  return [
    { id: 'platform-dot', type: 'circle', source: 'platforms', minzoom: PLATFORM_MIN_ZOOM,
      paint: {
        'circle-color': '#ffffff',
        'circle-radius': ['interpolate', ['linear'], ['zoom'], PLATFORM_MIN_ZOOM, ['case', labelled, 7, 4], 19, ['case', labelled, 11, 6]],
        'circle-opacity': fadeIn,
      } },
    // Platform / edge name inside the dot ("7", "H"); in crowded stations some only appear when zooming in further
    { id: 'platform-ref', type: 'symbol', source: 'platforms', minzoom: PLATFORM_MIN_ZOOM, filter: labelled,
      layout: {
        'text-field': ['get', 'ref'],
        'text-font': ['Frutiger Neue Bold'],
        'text-size': ['interpolate', ['linear'], ['zoom'], PLATFORM_MIN_ZOOM, 10, 19, 14],
        'text-offset': [0, PLATFORM_TEXT_NUDGE], // the font sits a little off-centre in its line box
        'text-padding': 0,
        'text-ignore-placement': true,
      },
      // a halo in the text colour makes the strokes heavier than the font's own bold
      paint: { 'text-color': '#1c1c1e', 'text-halo-color': '#1c1c1e', 'text-halo-width': 0.6, 'text-opacity': fadeIn } },
  ];
}

// Tap a platform: its name and the next departures from exactly that platform / edge (live)
export const platformPopup = new maplibregl.Popup({ closeButton: false, closeOnClick: false, className: 'pf-pop', maxWidth: 'none', offset: 16 });
// (it shows places too: map-places.ts) A layer of the Back stack (src/layers.ts): Back closes it
popupLayer(platformPopup, 'popup');
// A card that opens partly off the screen or under the search card (--top-ui, trip-ends.ts): the map moves it in, once
// (after a camera move still under way, e.g. Scan's flyTo to the stop; never while the map follows you or a vehicle)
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
export async function openPlatform(f: PlatformTap) {
  popup.place = null;
  const st = PLATFORMS.get(String(f.properties.id));
  // i = null: the stop as a whole (e.g. recognised by Scan without knowing which edge), all its departures
  const whole = st && f.properties.i == null;
  const edge = whole
    ? { ref: '', level: null, ll: st.edges.reduce<LngLat>((s, e) => [s[0] + e.ll[0] / st.edges.length, s[1] + e.ll[1] / st.edges.length], [0, 0]) }
    : st && st.edges[f.properties.i!];
  if (!edge) return;
  const req = ++popup.req;
  const word = edge.ref ? nounOf(st!.mode) : 'Stop';
  const dot = mk('span', 'pf-dot', edge.ref);
  const name = mk('div', 'pf-name');
  const kind = (edge.ref ? `${word} ${edge.ref}` : word) + (edge.level ? ` · Level ${levelShort(edge.level)}` : '');
  name.append(mk('b', null, st!.name), mk('small', null, kind));
  const head = mk('div', 'pf-head');
  head.append(dot, name);
  const note = mk('p', 'pf-note', 'Loading departures…');
  const list = mk('ul', 'pf-list');
  const box = mk('div');
  box.append(head, note, list);
  // other ways to see this platform, from the add-ons (in a station with a 3D model: the 3D view)
  const views = { uic: String(f.properties.id), edge: { ll: edge.ll, ref: edge.ref, level: edge.level ?? null } };
  box.append(...SLOTS.render('platform.views', (view) => view(views)));
  platformPopup.setLngLat(edge.ll).setDOMContent(box).addTo(map);
  // The Kante engine knows the edge of every departure (engine-departures.ts: d.edges)
  let drawn = '', last: BoardDeparture[] = [];
  const draw = (board: BoardDeparture[]) => {
    last = board;
    const all = board.filter((d) => d.time >= nowMs()); // (one that has left goes, while the card stays open too)
    const here = whole ? all : all.filter((d) => d.edges.includes(f.properties.i!));
    const rows = (here.length ? here : all).slice(0, 6);
    const text = !all.length ? 'No departures in the next hours.' : here.length ? '' : 'From other platforms:';
    // (the same rows again, as the board asked afresh mostly is: left as they are)
    const sig = text + rows.map((d) => [d.time, JSON.stringify(d.shown), d.headsign || d.towards || '', d.late].join(' ')).join('|');
    if (sig === drawn) return;
    drawn = sig;
    note.textContent = text;
    list.replaceChildren(...rows.map((d) => {
      const li = mk('li');
      li.append(mk('time', null, fmtTime(d.time)), badge(d.shown), mk('span', 'pf-to', d.headsign || d.towards || ''));
      if (d.late > 0) li.append(mk('span', 'j-delay', `+${d.late}′`));
      return li;
    }));
  };
  const load = async () => {
    box.querySelector('.pf-retry')?.remove();
    // the board of this stop as loaded in the last minute: at once, while it is asked afresh
    const recent = KANTE_BOARD!.recent(f.properties.id, st!, f.properties.i);
    drawn = '';
    if (recent) { draw(recent); platformPopup.setLngLat(edge.ll); } // (re-fit to the taller card)
    else {
      note.textContent = 'Loading departures…';
      list.replaceChildren();
    }
    try {
      const all = await KANTE_BOARD!.load(f.properties.id, st!, f.properties.i);
      if (req !== popup.req) return;
      draw(all);
    } catch (e) {
      if (req !== popup.req) return;
      drawn = '';
      list.replaceChildren();
      const why = engineFailure(e);
      note.textContent = why ? engineMessage(why, 'Departures') : 'Departures could not be loaded.';
      if (why !== 'off') {
        const again = mk('button', 'pf-3d pf-retry', 'Try again');
        again.type = 'button';
        again.addEventListener('click', (ev) => { ev.stopPropagation(); load(); });
        note.after(again);
      }
    }
    platformPopup.setLngLat(edge.ll); // re-fit now that the card is taller
  };
  load();
  // while it is open: what has left goes at once, and the board is asked afresh every half minute (delays change)
  let asked = Date.now();
  const tick = setInterval(() => {
    if (req !== popup.req || !platformPopup.isOpen()) { clearInterval(tick); return; }
    if (drawn) draw(last);
    if (Date.now() - asked < REFRESH_MS) return;
    asked = Date.now();
    KANTE_BOARD!.load(f.properties.id, st!, f.properties.i).then((all) => { if (req === popup.req && drawn) draw(all); }, () => {});
  }, 5000);
}
const REFRESH_MS = 30000;
// Why a call to the Kante engine failed: off (the page has none), down (it cannot be reached), or null for anything else
export const engineFailure = (e: unknown): 'off' | 'down' | null => {
  const why = KANTE ? KANTE.failure(e) : 'off';
  return why === 'off' || why === 'down' ? why : null;
};
// What a journey or a board says instead, when the engine cannot answer. Journeys, departures and live data all come
// from it; the map, search, events and places do not need it.
export const engineMessage = (why: 'off' | 'down', what: string) => serviceUnavailable(what, why);

/** What else on the map a tap can open, weighed against the dots and icons by how near it is: the live vehicles
 *  (live-vehicles.ts). Given the tap's point, the nearest one it would open (d: px from its middle, or its middle
 *  line), or null. */
export type MapTap = { d: number; open: () => void };
const mapTaps: ((p: maplibregl.Point) => MapTap | null)[] = [];
/** Returns its remover (an add-on's, switched off). */
export const addMapTap = (fn: (p: maplibregl.Point) => MapTap | null) => {
  mapTaps.push(fn);
  return () => { const i = mapTaps.indexOf(fn); if (i >= 0) mapTaps.splice(i, 1); };
};
// Two dots (or icons) about as near to a tap as each other: it is not clear which one was meant
const TAP_R = 16, UNSURE_PX = 8, SAME_PX = 2;

export function start() {
  map.on('move', showPlatformsIfNeeded);
  setTimeout(startPlatforms, 8000);
  // One handler for every tap on the map, so what is nearest the finger opens: the platform dots and what the add-ons
  // draw that can be tapped (the places' icons) within ~16 px, so small dots are easy to hit on a phone, and the live
  // vehicles (within 16 px of their outline). Where two dots are about as near as each other (a big station, as the
  // dots first show), the map zooms in on them instead of guessing: they move apart and the next tap is clear.
  map.on('click', (e) => {
    if (WALK_PACE.drawing()) return; // the taps draw a path (developer options)
    if (pinTap(e.lngLat.toArray())) return; // placing a pin, or closing the "From here / To here" menu
    const r = TAP_R;
    const overlays = SLOTS.list('map.overlays');
    const layers = ['platform-dot', ...overlays.flatMap((o) => o.tapLayers || [])].filter((id) => map.getLayer(id));
    const found = layers.length
      ? map.queryRenderedFeatures([[e.point.x - r, e.point.y - r], [e.point.x + r, e.point.y + r]], { layers }) : [];
    const hits = found.map((f) => ({ f, d: map.project((f.geometry as GeoJSON.Point).coordinates as LngLat).dist(e.point) }))
      .sort((a, b) => a.d - b.d);
    const other = mapTaps.map((fn) => fn(e.point)).filter((t): t is MapTap => !!t).sort((a, b) => a.d - b.d)[0];
    if (other && (!hits.length || other.d < hits[0].d)) { other.open(); return; }
    if (!hits.length) { popup.req++; popup.place = null; platformPopup.remove(); return; }
    const hit = hits[0].f;
    // the next one that is somewhere else (the same dot from two tiles, or two at one spot, cannot be told apart)
    const at = map.project((hit.geometry as GeoJSON.Point).coordinates as LngLat);
    const next = hits.find((x) => x.d - hits[0].d < UNSURE_PX && map.project((x.f.geometry as GeoJSON.Point).coordinates as LngLat).dist(at) > SAME_PX);
    if (next && map.getZoom() < map.getMaxZoom() - 1) {
      popup.req++;
      popup.place = null;
      platformPopup.remove();
      map.easeTo({ zoom: map.getZoom() + 1, around: e.lngLat, duration: 350 });
      return;
    }
    if (hit.layer.id === 'platform-dot') openPlatform(hit as PlatformDotFeature);
    else overlays.find((o) => (o.tapLayers || []).includes(hit.layer.id))?.onTap?.(hit);
  });
  // an add-on came or went: a platform's card that is open would keep its old buttons, so it closes
  SLOTS.onChange('platform.views', () => { if (!popup.place && platformPopup.isOpen()) { popup.req++; platformPopup.remove(); } });
  map.on('mouseenter', 'platform-dot', () => { map.getCanvas().style.cursor = 'pointer'; });
  map.on('mouseleave', 'platform-dot', () => { map.getCanvas().style.cursor = ''; });
}
