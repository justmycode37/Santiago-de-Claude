// ---------- Platforms & stop edges ----------
// Exact position of every platform (Gleis) and bus/tram stop edge (Kante), from two sources (src/platform-source.ts):
// the Swiss file, from the official ATLAS data (platforms.js, built by tools/build_platforms.py; the page loads it
// packed, as platforms.bin: src/platform-pack.ts, src/platform-file.ts), and, once the engine lists them, the engine's
// own tiles of every country it has (src/platform-tiles.ts), a few around the view. Always drawn on the map from
// zoom 17. With an engine that lists no tiles the file is the only source, as it always was.
import * as maplibregl from 'maplibre-gl';
import { map } from './map.ts';
import { pinTap } from './pins.ts';
import { prefetchPlaces } from './map-places.ts';
import { SLOTS } from '../extensions/slots.ts';
import { fmtTime, icon } from './journey-steps.ts';
import { lateMark, mk, serviceUnavailable } from '../dom.ts';
import { platformKey } from '../util.ts';
import { badge, levelShort, vehicleUnder } from './live-vehicles.ts';
import { kindWord, platformWordOf, type PlatformWord } from '../platform-word.ts';
import { categoryMode } from '../line-colors.ts';
import { placeView, popup } from './state.ts';
import { showDestinationJourney } from './trip-ends.ts';
import { KANTE_BOARD, type BoardDeparture } from '../engine-departures.ts';
import { KANTE } from '../engine.ts';
import { nowMs } from '../now.ts';
import { WALK_PACE } from '../walk-pace.ts';
import { LAYERS, popupLayer } from '../layers.ts';
import { load } from '../lazy.ts';
import { showToast } from '../toast.ts';
import { boardSeen, widgetButton } from './board-widget.ts';
import { viewChosen } from './location.ts';
import { unpackPlatforms, type PlatformPack } from '../platform-pack.ts';
import type { PackedPlatforms, PlatformsAnswer } from './platforms-worker.ts';
import { PlatformIndex, type PlatformMode } from '../platform-index.ts';
import { DOT_CELL, anyEdgeIn, edgesIn, filePlatformSource, packPlaces } from '../platform-file.ts';
import { tilePlatformSource } from '../platform-tiles.ts';
import { dotEdges } from '../platform-tile.ts';
import { platformTiles, sourceFor, type Box, type PlatformSource, type SourceStation, type TileSetInfo } from '../platform-source.ts';
import { isStationId, stopKeyOf, uicOf, type StationId } from '../station-id.ts';
import { SAME_SPOT_M, pickStation, stopSearch, type NamedStop } from '../stop-resolve.ts';
import { OUTSIDE_PREFIX } from '../map-style.ts';
import { inCoverage, regionOfCountry, regionsAt } from '../regions.ts';
import { PlaceKind, coord, ll as llOf } from '../kante-api.ts';
import { distM } from '../geo.ts';

/** The properties of a dot on the map (source 'platforms'): the stop's key (its UIC number; of a station without one
 *  the engine's id: src/station-id.ts stopKeyOf()), the edge's index and name. t: 1 on a dot of the engine's tiles
 *  (its stop is that source's, whose edges are listed differently from the file's); i left out: the station itself,
 *  of which no edge is known. */
interface PlatformDotProps { id: string; i?: number; ref: string; t?: 1 }
type PlatformDot = GeoJSON.Feature<GeoJSON.Point, PlatformDotProps>;
/** A dot as the map gives it back for a tap (queryRenderedFeatures). */
type PlatformDotFeature = maplibregl.MapGeoJSONFeature & { properties: PlatformDotProps };
/** What openPlatform() reads of a tapped dot. i null: the stop as a whole (Scan knows the stop, not the edge). */
interface PlatformTap { properties: { id: string; i?: number | null; t?: unknown } }
/** A stop by its key, and which source's it is (t: not the file's). */
interface StopRef { id: string; t?: 1 }
/** A stop as its card reads it: the file's (PLATFORMS), a station of the engine's tiles, or one the engine's answer
 *  describes (KANTE_BOARD.station()). ll: its own place, which a stop without an edge is shown at. */
interface BoardStop { name: string; mode: PlatformMode; edges: { ref: string; key: string; bearing: number | null; level: number | null; ll: LngLat; id?: string; ids?: string[] }[]; ll?: LngLat }
/** Where a stop is: the middle of its edges; one without an edge, its own place. */
const stopCentre = (st: BoardStop): LngLat => (st.edges.length
  ? st.edges.reduce<LngLat>((s, e) => [s[0] + e.ll[0] / st.edges.length, s[1] + e.ll[1] / st.edges.length], [0, 0]) : st.ll ?? [0, 0]);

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
/** The platform data, once it has come. */
let dots: PlatformPack | null = null;
export const PLATFORMS = new PlatformIndex(); // station id (UIC) → { name, mode, edges: [{ ref, key, bearing, ll }] }

// ---- The two sources (src/platform-source.ts). The file is the source of the Swiss stops it has, as it has always
//      been; the engine's tiles are the source of every other station, from when its meta lists a set of them this
//      app can read (engineMeta()). The file comes first because it has what the tiles of a Swiss station lack
//      (docs/dach/tiles.md): half its bearings (guessed from the road beside the stop), one point per track where the
//      timetable has a track's sector parts, the stops no trip calls at, and it is what the sector signs, the tram
//      marks and the Swiss add-ons go by. ----
/** The set of platform tiles the engine lists; null: none (the file alone, as the app has always been). */
let tileSet: TileSetInfo | null = null;
// For trying and measuring (tools/perf/platform-sources.mjs): ?platforms=file leaves the engine's tiles alone;
// ?platforms=tiles does without the file (every station from the tiles; what only the file has, the sector signs and
// the Swiss add-ons' stops, is then missing).
const ONLY = /[?&]platforms=(file|tiles)(?:&|$)/.exec(location.search)?.[1] ?? '';
if (ONLY === 'tiles') window.EARLY_PLATFORMS = null; // (the <head> starts no download of the file then: src/inline/early.ts)
const TILES = tilePlatformSource({
  engine: () => (KANTE && KANTE.base) || null,
  set: () => tileSet,
  // (a path that is gone: the engine has another build. Its meta says where the tiles are now; engineMeta() takes it)
  refresh: async () => { await KANTE.ready(true).catch(() => null); return tileSet; },
  // (once the file is here, a tile's stations that the file has are not kept: they are never read from a tile)
  take: (st) => !(fileFirst() && dots && FILE.covers(st.id, st.ll)),
});
const FILE = filePlatformSource({ index: PLATFORMS, pack: () => dots, start: () => startPlatforms(), ready: new Promise<void>((ok) => queueMicrotask(() => platformsReady.then(ok))) });
/** The file could not be loaded (it is not asked for again): the engine's tiles, where it lists any, are all there is. */
let fileGone = false;
/** Whether the file is asked before the tiles: always, but for ?platforms=tiles and when the file did not come. */
const fileFirst = () => ONLY !== 'tiles' && !fileGone;
/** Where the platforms come from, the first that covers a station being the one to ask (sourceFor()): the file for a
 *  Swiss stop it has, the engine's tiles for any other station. */
export const platformSources = (): PlatformSource[] => (!tileSet ? [FILE] : fileFirst() ? [FILE, TILES] : [TILES, FILE]);
/** The source to ask for a station, as far as can be said without loading anything (a Swiss number is the file's
 *  until the file has come and has it not). */
export const platformSourceOf = (id: StationId, at: LngLat | null): PlatformSource | null => sourceFor(platformSources(), id, at);
/** The platforms of a station by the engine's id of it and its place, from the source that has them; null: none. A
 *  Swiss number the file turns out not to have (a stop newer than the file) is asked of the tiles then. */
export async function platformsOf(id: StationId, at: LngLat | null, signal?: AbortSignal): Promise<SourceStation | null> {
  for (const s of platformSources()) {
    if (!s.covers(id, at)) continue; // (asked after the source before has answered: the file's covers() is exact once it is here)
    const st = await s.station(id, at, signal);
    if (st) return st;
  }
  return null;
}
/** Whether a station of the engine's tiles is drawn and opened from them: one the file does not cover. (Before the
 *  file has come, a Swiss number waits for it: its dots are the file's or, should the file lack it, drawn then.) */
const ofTiles = (st: SourceStation) => !fileFirst() || !FILE.covers(st.id, st.ll);
/** The platforms of a station as far as they are here now (nothing is asked for): of the first source that covers it
 *  and has it. */
export function platformsNow(id: StationId, at: LngLat | null): SourceStation | null {
  for (const s of platformSources()) {
    const st = s.covers(id, at) ? s.stationNow(id, at) : null;
    if (st) return st;
  }
  return null;
}
/** What the two sources hold and have asked for so far, for measuring (tools/perf/platform-sources.mjs: the page
 *  has it as PLATFORM_STATS). file.bytes: the file's columns as the page holds them. */
export const platformStats = () => ({
  listed: !!tileSet, only: ONLY, dots: PLATFORM_FC.features.length, tiles: TILES.stats(),
  file: dots ? { stops: dots.uic.length, edges: dots.x.length,
    bytes: dots.uic.byteLength + dots.modes.byteLength + dots.nameAt.byteLength + dots.first.byteLength + dots.x.byteLength + dots.y.byteLength + dots.ref.byteLength + dots.bearing.byteLength + dots.names.length } : null,
});
/** Whether the engine's tiles have stations at a place. */
const tilesAt = (lng: number, lat: number) => !!tileSet && (!tileSet.bounds || (lng >= tileSet.bounds[0] && lng <= tileSet.bounds[2] && lat >= tileSet.bounds[1] && lat <= tileSet.bounds[3]));
/** The engine's meta has answered: the tiles it lists now. Another set than before (another build of the engine): what
 *  was loaded of the old one goes, and the tiles' dots are made again (the file's stay as they are: they do not depend
 *  on the set). */
function engineMeta(meta: Parameters<typeof platformTiles>[0]) {
  const next = ONLY === 'file' ? null : platformTiles(meta);
  if ((next?.path ?? '') === (tileSet?.path ?? '')) return;
  TILES.clear();
  tilesSeen = false;
  tileSet = next;
  tileArea = tileAsked = tileHeld = null;
  if (ONLY === 'tiles' && !next) return;
  showPlatformsIfNeeded();
}
/** A station of the engine's tiles as its card reads it: its edges that have a place of their own (one the feed names
 *  but places at the station is said on each departure, and not put on the map as if its place were known), a track
 *  the timetable has in its sector parts as one edge (dotEdges(): `ids`, every boarding point it stands for). */
const tileStops = new WeakMap<SourceStation, BoardStop>();
function tileStop(st: SourceStation): BoardStop {
  let s = tileStops.get(st);
  if (!s) tileStops.set(st, s = { name: st.name, mode: st.mode, ll: st.ll as LngLat, edges: dotEdges(st.edges).map(({ edge: e, ids }) => ({ ref: e.ref, key: e.key, bearing: e.bearing, level: e.level, ll: e.ll as LngLat, id: e.id, ids })) });
  return s;
}
/** Stops the engine's answer described (openBoardById()), by their key: the few opened last. */
const madeStops = new Map<string, BoardStop>();
/** The stop of a key: the file's, or (t) the engine's: a station of the tiles loaded now, else one its answer described. */
function stopOf(ref: StopRef): BoardStop | undefined {
  if (!ref.t) return PLATFORMS.get(ref.id);
  for (const id of KANTE ? KANTE.engineIdsOf(ref.id) : []) {
    const st = TILES.stationNow(id as StationId, null);
    if (st) return tileStop(st);
  }
  return madeStops.get(ref.id);
}

/** The file's dots of the area the map has of them (dotArea), and the tiles' of theirs (tileArea). */
let fileDots: PlatformDot[] = [], tileDots: PlatformDot[] = [];
/** The area whose dots of the engine's tiles the map has; null: to be made (more has loaded, or none yet). */
let tileArea: number[] | null = null;
/** The area whose tiles are asked for and have not all come: while the view stays inside it, a moving map does
 *  nothing more about them (what comes is drawn then: TILES.onLoaded). */
let tileAsked: number[] | null = null;
/** The tiles' dots are asked for this far from the view's centre at most (0.04°, ~4 km: a few tiles, however far a
 *  tilted map sees), and half a view beyond the view. */
const TILE_REACH = 4000;
// Where the file draws the view (a stop of the file is on the screen: Switzerland), the engine's tiles are not asked
// for with the view at all, so that a Swiss view costs what it cost without tiles: nothing fetched, nothing read,
// nothing held (docs/dach/app-identity.md, 3: asked for with the view, a tile shared a slow line with the map and the
// file and the first dot came later; asked for once the map had come to rest, it still left 0.1 MB of the page's heap
// behind). They are asked for there when something asks for a station the file has not (a tap on a stop of the map,
// a board by key, the stops nearest to a place), and what has been loaded is drawn. Where the file has nothing on
// the screen, the tiles are all there is, and are asked for at once.
/** The area whose tiles are not asked for (the file draws there); null: none. */
let tileHeld: number[] | null = null;
/** Whether any tile of the set has been loaded (then a view the file draws shows what the tiles have there too). */
let tilesSeen = false;
/** Whether the tiles of a view (west, south, east, north in degrees × 100 000) are left alone: the file draws there. */
function tilesWait(view: number[]): boolean {
  if (!fileFirst()) return false;
  if (!dots) {
    // the file is still to come: it is waited for where it has its stops, Switzerland's region
    const c = map.getCenter(), home = regionOfCountry('ch');
    return !!home && regionsAt([c.lng, c.lat]).includes(home);
  }
  return anyEdgeIn(dots, view); // (nothing of the file on the screen: abroad, however near)
}
const within = (view: number[], area: number[]) => view[0] >= area[0] && view[1] >= area[1] && view[2] <= area[2] && view[3] <= area[3];
function showPlatformsIfNeeded() {
  const set = tileSet;
  if ((!dots && !set) || map.getZoom() < PLATFORM_MIN_ZOOM - 1.5) return;
  const b = map.getBounds(), c = map.getCenter(), cx = Math.round(c.lng * 1e5), cy = Math.round(c.lat * 1e5);
  let changed = false;
  if (dots) {
    // the view, but not further than DOT_REACH from its centre (a tilted map sees to the horizon)
    const view = [Math.max(b.getWest() * 1e5, cx - DOT_REACH), Math.max(b.getSouth() * 1e5, cy - DOT_REACH),
      Math.min(b.getEast() * 1e5, cx + DOT_REACH), Math.min(b.getNorth() * 1e5, cy + DOT_REACH)];
    if (!(dotArea && within(view, dotArea))) {
      const w = view[2] - view[0], h = view[3] - view[1];
      // beyond the view even where the view is cut at DOT_REACH, so the next frame of a tilted map is still inside it
      const area = dotArea = [Math.max(view[0] - 2 * w, cx - 2 * DOT_REACH), Math.max(view[1] - 2 * h, cy - 2 * DOT_REACH),
        Math.min(view[2] + 2 * w, cx + 2 * DOT_REACH), Math.min(view[3] + 2 * h, cy + 2 * DOT_REACH)];
      const pack = dots, { stopOf } = packPlaces(pack);
      // in the order of the data, which is the order dots in the same place are drawn in
      fileDots = [];
      for (const e of edgesIn(pack, area)) {
        const s = stopOf[e];
        fileDots.push({ type: 'Feature', properties: { id: String(pack.uic[s]), i: e - pack.first[s], ref: pack.refNames[pack.ref[e]] },
          geometry: { type: 'Point', coordinates: [pack.x[e] / 1e5, pack.y[e] / 1e5] } });
      }
      changed = true;
    }
  }
  if (set) {
    const view = [Math.max(b.getWest() * 1e5, cx - TILE_REACH), Math.max(b.getSouth() * 1e5, cy - TILE_REACH),
      Math.min(b.getEast() * 1e5, cx + TILE_REACH), Math.min(b.getNorth() * 1e5, cy + TILE_REACH)];
    if (!(tileArea && within(view, tileArea)) && !(tileAsked && within(view, tileAsked)) && !(tileHeld && within(view, tileHeld))) {
      const w = view[2] - view[0], h = view[3] - view[1];
      const area = [view[0] - w / 2, view[1] - h / 2, view[2] + w / 2, view[3] + h / 2];
      const box: Box = [area[0] / 1e5, area[1] / 1e5, area[2] / 1e5, area[3] / 1e5];
      // a view the file draws, and no tile has been loaded for anything: left alone, as if no tiles were listed
      const held = tilesWait(view);
      if (held && !tilesSeen) { tileHeld = area; if (tileDots.length) { tileDots = []; changed = true; } } // (dots of a set that is gone)
      else {
        const { stations, complete } = TILES.areaNow(box);
        // not all there: asked for (the tiles the map has left are let go), and drawn when they have come (TILES.onLoaded)
        if (complete) { tileArea = area; tileAsked = tileHeld = null; } else if (held) { tileArea = null; tileHeld = area; } else {
          tileArea = null; tileAsked = area; tileHeld = null;
          // (one that did not come, the connection gone: asked again by the next move after a while, not by every frame)
          void TILES.area(box).then(() => { if (tileAsked === area) setTimeout(() => { if (tileAsked === area) tileAsked = null; }, 16000); });
        }
        const next: PlatformDot[] = [];
        for (const st of stations) {
          if (!ofTiles(st)) continue; // (a Swiss stop of the file: its dots are the file's)
          const id = stopKeyOf(st.id), stop = tileStop(st);
          // (a station of which no edge has a place of its own: its own point, the station as a whole)
          if (!stop.edges.length) next.push({ type: 'Feature', properties: { id, ref: '', t: 1 }, geometry: { type: 'Point', coordinates: [st.ll[0], st.ll[1]] } });
          stop.edges.forEach((e, i) => next.push({ type: 'Feature', properties: { id, i, ref: e.ref, t: 1 }, geometry: { type: 'Point', coordinates: e.ll } }));
        }
        // (none before and none now, as in a view the file draws alone: the map is not handed the same dots again)
        if ((next.length || tileDots.length) && (complete || next.length !== tileDots.length)) { tileDots = next; changed = true; }
      }
    }
  } else if (tileDots.length) { tileDots = []; changed = true; }
  if (!changed) return;
  PLATFORM_FC.features = tileDots.length ? [...fileDots, ...tileDots] : fileDots;
  platformsOnMap = true;
  const src = map.getSource('platforms') as maplibregl.GeoJSONSource | undefined;
  if (src) src.setData(PLATFORM_FC);
}

export { platformKey };

/** The small indexes the live canvas needs besides the stops. */
export let platformDetail: Pick<PlatformData, 'sectors' | 'tramMarks'> = {};
function indexPlatforms(pack: PlatformPack) {
  PLATFORMS.load(pack);
  dots = pack;
  dotArea = tileArea = tileHeld = null; // (the tiles' dots too: which of their stations the file has is known now)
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
    if (ONLY === 'tiles') { resolve(); prefetchPlaces(); return; } // (measuring the tiles alone; what follows the file follows all the same)
    performance.mark('platforms-start'); // the marks: how long the data takes (tools/perf/platforms-bench.mjs)
    loadPlatforms().then((pack) => {
      if (!pack) { noFile(); return resolve(); } // journeys fall back to station positions
      indexPlatforms(pack);
      performance.mark('platforms-ready');
      resolve();
      // then, once the page is idle, the places the search looks through (map-places/), so a search has them at once
      prefetchPlaces();
    }, () => { noFile(); resolve(); });
  };
});
/** The file did not come: Swiss stops are drawn from the engine's tiles too, where it lists any. */
function noFile() {
  fileGone = true;
  tileArea = tileAsked = tileHeld = null;
  if (tileSet) showPlatformsIfNeeded();
}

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

/** Departures shown on a stop's card at first, and added by each "Later departures". */
const BOARD_ROWS = 6;
/** Kept free under a stop's card: the map's credits. */
const BOTTOM_ROOM = 30;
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
/** The card closed, and one still loading not opened: a stop's board, a place's card (map-places.ts). */
export function closeBoard() { popup.req++; popup.place = null; under = null; platformPopup.remove(); }
// A departure followed from a board (followFromBoard()): the board stays open under the vehicle's layer, hidden, and is
// shown again where it was as it is on top once more (Back, or the follow card's ✕), as the screen you came from is.
let under: { req: number; show: (stay: boolean) => void } | null = null;
function showUnder(stay = false) {
  const u = under;
  under = null;
  if (u && u.req === popup.req && platformPopup.isOpen()) u.show(stay);
}
LAYERS.onChange(() => { if (under && LAYERS.top() === 'popup') showUnder(); });
export async function openPlatform(f: PlatformTap) {
  popup.place = null;
  // a board hidden under a vehicle followed from it: another stop's board takes its place, and the following ends
  // first, as Back would end it (opened as it is, the board's entry would stay under the following's, and Back end
  // the following with the new board left on show)
  if (under && LAYERS.top() !== 'popup') { under = null; const top = LAYERS.top(); if (top) LAYERS.of(top).close(); }
  under = null;
  const st = stopOf(f.properties.t ? { id: String(f.properties.id), t: 1 } : { id: String(f.properties.id) });
  // i = null: the stop as a whole (e.g. recognised by Scan without knowing which edge; a station of which the engine
  // knows no edge), all its departures
  const whole = st && f.properties.i == null;
  const edge = whole ? { ref: '', level: null, ll: stopCentre(st) } : st && st.edges[f.properties.i!];
  if (!edge) return;
  const req = ++popup.req;
  // (the stop as a whole: a railway's is a station, as its signs say)
  // (a platform by what the stop is, until a departure from it says what the boarding point is: draw() below)
  let word: PlatformWord | 'Station' | 'Stop' = edge.ref ? kindWord(st!.mode) : st!.mode === 'train' || st!.mode === 'cable' ? 'Station' : 'Stop';
  const dot = mk('span', 'pf-dot', edge.ref);
  if (!edge.ref) dot.innerHTML = icon(st!.mode); // (the stop as a whole: what stops there, not an empty disc)
  const name = mk('div', 'pf-name');
  const kindOf = () => (edge.ref ? `${word} ${edge.ref}` : word) + (edge.level ? ` · Level ${levelShort(edge.level)}` : '');
  const kind = mk('small', null, kindOf());
  name.append(mk('b', null, st!.name), kind);
  const head = mk('div', 'pf-head');
  head.append(dot, name);
  // (the Android app: a whole stop's departures as a widget on the home screen, board-widget.ts)
  const widget = whole ? widgetButton(String(f.properties.id), st!, () => last) : null;
  if (widget) head.append(widget);
  const note = mk('p', 'pf-note', 'Loading departures…');
  const list = mk('ul', 'pf-list');
  // (the departures asked again and not answered, with no connection: since when they are)
  const stale = mk('p', 'pf-note pf-stale');
  const box = mk('div', 'pf-box');
  box.append(head, note, list, stale);
  // Directions: a trip to this stop, as a place's card has (map-places.ts); then the other ways to see this platform,
  // from the add-ons (in a station with a 3D model: the 3D view)
  const acts = mk('div', 'pf-acts');
  const views = { uic: String(f.properties.id), edge: { ll: edge.ll, ref: edge.ref, level: edge.level ?? null }, whole: !!whole };
  acts.append(directionsButton(String(f.properties.id), st!), ...SLOTS.render('platform.views', (view) => view(views)));
  box.append(acts);
  platformPopup.setLngLat(edge.ll).setDOMContent(box).addTo(map);
  // The Kante engine knows the edge of every departure (engine-departures.ts: d.edges)
  let drawn = '';
  let askedAt = nowMs(); // (when the departures shown were answered: refresh() below)
  // the word for a departure's boarding point: what the engine says it is, else by its line (src/platform-word.ts)
  const nounOf = (d: BoardDeparture) => platformWordOf(d, categoryMode(d.shown.category));
  // a platform changed today: another number or letter ("12, not 7"), not just other sectors of the same platform
  // (the engine names each sector's quay by its platform alone: 12 A–C → 12 D–F comes as "12", planned "12")
  const changed = (d: BoardDeparture) => !!d.plannedLabel && platformKey(d.plannedLabel) !== platformKey(d.label);
  const edgeKey = platformKey(edge.ref);
  // a departure planned from this edge and moved to another today: listed here too, with where it leaves from now
  const movedAway = (d: BoardDeparture) => !!edgeKey && changed(d) && platformKey(d.plannedLabel) === edgeKey && !d.edges.includes(f.properties.i!);
  // how many rows: 6, and 6 more with each "Later departures" (the board holds the next hour or more)
  let limit = BOARD_ROWS, last: BoardDeparture[] = [];
  const rowOf = (d: BoardDeparture, place: string) => {
    const li = mk('li');
    // a tap on a departure: its vehicle on the map, where it is now (vehicle-follow.ts)
    const row = mk('button', d.cancelled ? 'pf-row cancelled' : 'pf-row');
    row.type = 'button';
    row.append(mk('time', null, fmtTime(d.time)), badge(d.shown), mk('span', 'pf-to', d.headsign || d.towards || ''));
    // (a cancelled one is listed, not left out: the train you were waiting for, gone without a word)
    if (d.cancelled) row.append(mk('span', 'pf-cx', 'Cancelled'));
    else if (d.late > 0) row.append(lateMark(d.late, 'j-delay'));
    if (place) {
      // a platform changed today stands out (icon + colour, not colour alone), and says which it was ("Platform 12, not 7")
      const isChanged = changed(d);
      const chip = mk('span', isChanged ? 'pf-pl changed' : 'pf-pl');
      if (isChanged) {
        chip.innerHTML = '<svg class="pf-pl-ic" viewBox="0 0 24 24" aria-hidden="true"><path d="M12 4l9.3 16H2.7L12 4zM12 10v4.5"/><path d="M12 17.3h.01" stroke-width="2.6"/></svg>';
        chip.title = `${nounOf(d)} ${place}, not ${d.plannedLabel}`;
      }
      chip.append(mk('span', 'sr-only', `${nounOf(d)} `), place);
      if (isChanged) chip.append(mk('span', 'sr-only', `, not ${d.plannedLabel}`));
      row.append(chip);
    }
    row.addEventListener('click', (e) => { e.stopPropagation(); keepUnder(row); followFromBoard(d); });
    li.append(row);
    return li;
  };
  // (the board hidden under the vehicle followed, and how it comes back: the map where it was, the departures asked
  // again, the focus on the departure tapped, or the first row should it have left meanwhile)
  const keepUnder = (row: HTMLElement) => {
    const cam = { center: map.getCenter(), zoom: map.getZoom(), bearing: map.getBearing(), pitch: map.getPitch(), padding: map.getPadding() };
    platformPopup.getElement()?.classList.add('pf-under');
    // stay: the board was not left (a vehicle already followed under it is followed instead): only shown again
    under = { req, show: (stay) => {
      platformPopup.getElement()?.classList.remove('pf-under');
      if (stay) return;
      map.easeTo({ ...cam, duration: 600 });
      platformPopup.setLngLat(edge.ll);
      (row.isConnected ? row : list.querySelector<HTMLElement>('button'))?.focus({ preventScroll: true });
      void refresh();
    } };
  };
  // The rows on show, by departure, and what each one says: the board asked afresh changes only the rows that changed
  // (a departure gone, one more at the end, a delay), and the others stay as they are, focus and all
  let shown = new Map<string, { li: HTMLElement; sig: string }>();
  const keyOf = (d: BoardDeparture) => (d.tripId ? `${d.tripId} ${d.serviceDate} ${d.seq}` : `${d.time} ${JSON.stringify(d.shown)} ${d.headsign || d.towards || ''}`);
  // true: the board has changed (its card may be taller or shorter now)
  const draw = (board: BoardDeparture[]): boolean => {
    last = board;
    const all = board.filter((d) => d.time >= nowMs()); // (one that has left goes, while the card stays open too)
    const here = whole ? all : all.filter((d) => d.edges.includes(f.properties.i!) || movedAway(d));
    const pool = here.length ? here : all, rows = pool.slice(0, limit);
    // the platform tapped is what its departures' boarding point is: an underground's is a platform, a bus's bay at a
    // railway station a bay
    const from = edge.ref ? here.find((d) => d.edges.includes(f.properties.i!)) : null;
    if (from && nounOf(from) !== word) { word = nounOf(from); kind.textContent = kindOf(); }
    const text = !all.length ? 'No departures in the next hours.' : here.length ? '' : 'From other platforms:';
    // each row's platform: on the board of a whole stop or of other platforms, and where it is not the one tapped
    const placeOf = (d: BoardDeparture) => (d.label && (whole || !here.length || platformKey(d.label) !== edgeKey || changed(d)) ? d.label : '');
    // (the same rows again, as the board asked afresh mostly is: left as they are)
    const sigs = rows.map((d) => [d.time, JSON.stringify(d.shown), d.headsign || d.towards || '', d.late, d.cancelled, placeOf(d), changed(d)].join(' '));
    const sig = text + sigs.join('|') + (pool.length > limit ? '+' : '');
    if (sig === drawn) return false;
    drawn = sig;
    note.textContent = text;
    // The focus on a departure, or on Later departures, stays with it; on a departure gone, it goes to the one now in its
    // place: a screen reader is not sent back to the top of the page as the board is drawn again with its answer
    const active = list.contains(document.activeElement) ? document.activeElement as HTMLElement : null;
    const buttons = () => [...list.querySelectorAll<HTMLElement>('button')];
    const activeAt = active ? buttons().indexOf(active) : -1;
    const activeKey = active && ([...shown].find(([, r]) => r.li.contains(active))?.[0] ?? (active.closest('.pf-later') ? 'later' : null));
    const next = new Map<string, { li: HTMLElement; sig: string }>();
    const lis = rows.map((d, i) => {
      let k = keyOf(d);
      while (next.has(k)) k += '+'; // (the same departure twice: each its own row)
      const had = shown.get(k);
      const li = had && had.sig === sigs[i] ? had.li : rowOf(d, placeOf(d));
      next.set(k, { li, sig: sigs[i] });
      return li;
    });
    shown = next;
    if (pool.length > limit) lis.push(list.querySelector<HTMLElement>(':scope > .pf-later') ?? laterRow());
    // (what stays is neither taken out nor put back: taken out, a row would lose the focus)
    for (const c of [...list.children]) if (!lis.includes(c as HTMLElement)) c.remove();
    lis.forEach((li, i) => { if (list.children[i] !== li) list.insertBefore(li, list.children[i] ?? null); });
    if (active && document.activeElement !== active) {
      const again = activeKey === 'later' ? list.querySelector<HTMLElement>('.pf-later-btn') : activeKey && next.get(activeKey)?.li.querySelector('button');
      const all = buttons();
      (again || all[Math.min(activeAt, all.length - 1)])?.focus({ preventScroll: true });
    }
    return true;
  };
  // The taller card ran off the screen: off the bottom (a card under its stop), the map moves it up, as far as the
  // search card lets it; off the top, under the search card (a card over its stop, which grows upwards), down, as far
  // as the bottom lets it. The list is made shorter for what is left (it scrolls). Once the map stands still (a stop
  // flown to from the search or the widget: moved now, its flight would end there); then `done` (Later departures:
  // its first added row scrolled to, in the list as it is then). As the board loads, not once you have moved the map
  // yourself since the card opened (a board that loads late, or again as the connection comes back, does not take
  // the map back to it); nor for a card not on the screen at all.
  let handMoved = false;
  const byHand = (e: { originalEvent?: unknown }) => { if (e.originalEvent) handMoved = true; };
  map.on('movestart', byHand);
  platformPopup.once('close', () => map.off('movestart', byHand));
  const keepOnScreen = (asked: boolean, done?: () => void, again = false) => {
    if (req !== popup.req || !platformPopup.isOpen()) return;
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
    // (shrink the list so Directions stays on screen, even at 200 % text zoom; at least one row stays scrollable)
    if (over > 0) {
      const floor = window.innerHeight < 480 || document.documentElement.hasAttribute('data-big-text') ? 64 : 120;
      list.style.maxHeight = `${Math.max(Math.min(floor, list.clientHeight), list.clientHeight - over)}px`;
      // (a card under its stop keeps its top as its list gets shorter, still off the top of a short screen: once more,
      // to move it down into the room that made)
      if (!again) { requestAnimationFrame(() => keepOnScreen(asked, done, true)); return; }
    }
    done?.();
  };
  // The phone turned (the map's width changed; not the keyboard, which changes only its height): fitted again, the
  // list as tall as it may be now. On the map's own 'resize': it has its new size then, and the card its new place.
  let wide = map.getContainer().clientWidth, turnT = 0;
  const onTurn = () => {
    if (req !== popup.req || !platformPopup.isOpen()) { map.off('resize', onTurn); return; }
    const w = map.getContainer().clientWidth;
    if (w === wide) return;
    wide = w;
    clearTimeout(turnT);
    turnT = window.setTimeout(() => {
      if (req !== popup.req || !platformPopup.isOpen()) return;
      list.style.maxHeight = '';
      platformPopup.setLngLat(edge.ll);
      requestAnimationFrame(() => keepOnScreen(true));
    }, 150);
  };
  map.on('resize', onTurn);
  platformPopup.once('close', () => map.off('resize', onTurn));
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
      platformPopup.setLngLat(edge.ll); // (re-fit to the taller card)
      // (the focus, which was on the button now gone, to the first of the rows added: a screen reader goes on there;
      // in a list made shorter, scrolled to the top of the list's view)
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
  const load = async () => {
    box.querySelector('.pf-retry')?.remove();
    // the board of this stop as loaded in the last minute: at once, while it is asked afresh
    const recent = KANTE_BOARD!.recent(f.properties.id, st!, f.properties.i);
    drawn = '';
    if (recent) { draw(recent); platformPopup.setLngLat(edge.ll); } // (re-fit to the taller card)
    else {
      note.textContent = 'Loading departures…';
      list.replaceChildren();
      shown.clear();
    }
    try {
      const all = await KANTE_BOARD!.load(f.properties.id, st!, f.properties.i);
      if (req !== popup.req || !platformPopup.isOpen()) return; // (closed meanwhile: Back, a departure followed)
      askedAt = nowMs();
      stale.textContent = '';
      draw(all);
      if (whole) boardSeen(String(f.properties.id), st!);
    } catch (e) {
      if (req !== popup.req || !platformPopup.isOpen()) return;
      drawn = '';
      list.replaceChildren();
      shown.clear();
      const why = engineFailure(e);
      note.textContent = why ? engineMessage(why, 'Departures') : 'Departures could not be loaded.';
      if (why === 'down' && !navigator.onLine) addEventListener('online', () => { if (req === popup.req && platformPopup.isOpen()) load(); }, { once: true }); // (by itself once there is a connection)
      if (why !== 'off') {
        const again = mk('button', 'pf-3d pf-retry', 'Try again');
        again.type = 'button';
        again.addEventListener('click', (ev) => { ev.stopPropagation(); load(); });
        note.after(again);
      }
    }
    platformPopup.setLngLat(edge.ll); // re-fit now that the card is taller
    keepOnScreen(false);
  };
  load();
  // Asked again every 30 s while the card is open and the page shown (departures leave, delays change), at once when
  // the page is shown again or the phone is back online; what has left goes every 5 s in between. Quietly: the rows
  // stay as they are until the answer, and stay should it fail (with no connection, the card says since when they are).
  // Not while the card shows no departures (loading, or why they could not be loaded: Try again, and coming online,
  // load it). (a card made taller or shorter by it is fitted again, kept on the screen unless you have moved the map since)
  const refresh = async () => {
    if (req !== popup.req || !platformPopup.isOpen()) { stop(); return; }
    if (document.hidden || !drawn) return;
    const before = stale.textContent;
    let redrawn = false;
    try {
      const all = await KANTE_BOARD!.load(f.properties.id, st!, f.properties.i);
      if (req !== popup.req || !platformPopup.isOpen()) return;
      askedAt = nowMs();
      stale.textContent = '';
      redrawn = draw(all);
    } catch {
      if (req !== popup.req || !platformPopup.isOpen() || !drawn) return;
      stale.textContent = navigator.onLine === false ? `No connection · departures as of ${fmtTime(askedAt)}` : '';
    }
    if (!redrawn && stale.textContent === before) return;
    platformPopup.setLngLat(edge.ll);
    keepOnScreen(false);
  };
  const onShow = () => { if (!document.hidden) void refresh(); };
  const tick = window.setInterval(() => {
    if (req !== popup.req || !platformPopup.isOpen()) { stop(); return; }
    if (!document.hidden && drawn && draw(last)) { platformPopup.setLngLat(edge.ll); keepOnScreen(false); }
  }, 5000);
  const timer = window.setInterval(refresh, REFRESH_MS);
  const stop = () => {
    clearInterval(tick);
    clearInterval(timer);
    document.removeEventListener('visibilitychange', onShow);
    removeEventListener('online', onShow);
  };
  document.addEventListener('visibilitychange', onShow);
  addEventListener('online', onShow);
  platformPopup.once('close', stop);
}
const REFRESH_MS = 30000;
// ---- "Departures" among the categories of the empty search (categories.ts): the board of the stop nearest to you, or
//      to the map's centre without a position, as a tap on its dot opens it. A way to a board without the map (whose
//      dots a screen reader cannot reach), and without zooming in until the dots show. ----
/** How far the nearest stop may be. */
const NEAREST_M = 1000;
/** The stops nearest to `ll` (each by the nearest of its edges), nearest first, by their UIC numbers: at most n, all
 *  within `reachM` (at most NEAREST_M); none while the platform data has not come. */
export const nearestStops = (ll: LngLat, n: number, reachM = NEAREST_M): string[] => fileStopsNear(ll, n, reachM).map((s) => s.id);
/** The same, each with how far it is, in metres. */
function fileStopsNear(ll: LngLat, n: number, reachM: number): { id: string; d: number }[] {
  if (!dots) return [];
  const pack = dots, { stopOf, cells } = packPlaces(pack);
  const x = ll[0] * 1e5, y = ll[1] * 1e5, kx = Math.cos(ll[1] * Math.PI / 180);
  const gx = Math.floor(x / DOT_CELL), gy = Math.floor(y / DOT_CELL);
  const near = new Map<number, number>(); // stop → its nearest edge's distance², in (1e-5°)²
  // (a cell is 2000 units, ~1.5 km across: the cells round the one it is in reach further than NEAREST_M)
  for (let dx = -1; dx <= 1; dx++) for (let dy = -1; dy <= 1; dy++) {
    for (const e of cells.get((gx + dx) * 100000 + gy + dy) || []) {
      const ex = (pack.x[e] - x) * kx, ey = pack.y[e] - y, d = ex * ex + ey * ey, s = stopOf[e];
      if (d < (near.get(s) ?? Infinity)) near.set(s, d);
    }
  }
  const reach = (Math.min(reachM, NEAREST_M) / 1.113) ** 2; // (1e-5° ≈ 1.113 m)
  return [...near].filter(([, d]) => d <= reach).sort((a, b) => a[1] - b[1]).slice(0, n).map(([s, d]) => ({ id: String(pack.uic[s]), d: Math.sqrt(d) * 1.113 }));
}
/** The box that reaches m metres from a place. */
function boxAround(ll: LngLat, m: number): Box {
  const dLat = m / 111_320, dLng = dLat / Math.max(0.2, Math.cos(ll[1] * Math.PI / 180));
  return [ll[0] - dLng, ll[1] - dLat, ll[0] + dLng, ll[1] + dLat];
}
/** What is known of the stops around a place, loaded: the engine's tiles there, where it has any, and the file. The
 *  file is not waited for where the tiles have come and show no Swiss stop near (a place abroad: the file has nothing
 *  to say there). */
async function stopsNear(ll: LngLat) {
  if (tilesAt(ll[0], ll[1])) {
    const box = boxAround(ll, NEAREST_M);
    await TILES.area(box).catch(() => []);
    const now = TILES.areaNow(box);
    if (now.complete && (!fileFirst() || !now.stations.some((st) => uicOf(st.id) !== null))) return;
  }
  startPlatforms();
  await platformsReady;
}
/** The stops nearest to `ll`, as nearestStops(), of both sources as far as they are here (stopsNear()): the file's
 *  stops, and the stations of the engine's tiles that the file has not. */
function nearStops(ll: LngLat, n: number, reachM = NEAREST_M): StopRef[] {
  const reach = Math.min(reachM, NEAREST_M);
  const found: { ref: StopRef; d: number }[] = fileStopsNear(ll, n, reachM).map((s) => ({ ref: { id: s.id }, d: s.d }));
  if (tilesAt(ll[0], ll[1])) {
    for (const st of TILES.areaNow(boxAround(ll, NEAREST_M)).stations) {
      if (!ofTiles(st)) continue;
      const s = tileStop(st), d = s.edges.length ? Math.min(...s.edges.map((e) => distM(ll, e.ll))) : distM(ll, st.ll as LngLat);
      if (d <= reach) found.push({ ref: { id: stopKeyOf(st.id), t: 1 }, d });
    }
  }
  return found.sort((a, b) => a.d - b.d).slice(0, n).map((x) => x.ref);
}
/** How many other stops near you the board offers, to switch to. */
const OTHERS = 3;
/** The board of the stop nearest to `ll`, on the map there, with the other stops near it to switch to; false when there
 *  is none within `reachM`. */
// Boards asked for by number or place, waiting for the platform data: a newer one wins, as does anything that opens or
// closes a card meanwhile (popup.req). Their own counter: asking does not stop a card that is open and still loading.
let boardAsks = 0;
export async function openNearestBoard(ll: LngLat, reachM = NEAREST_M): Promise<boolean> {
  const ask = ++boardAsks, req = popup.req;
  await stopsNear(ll);
  if (ask !== boardAsks || req !== popup.req) return true; // (a trip planned, another stop or the empty map tapped meanwhile: that wins)
  const first = nearStops(ll, 1, reachM)[0];
  if (!first) return false;
  const refs = [first, ...nearStops(ll, 1 + OTHERS).filter((o) => o.id !== first.id)].slice(0, 1 + OTHERS);
  await openStopBoard(refs[0], refs);
  return true;
}
/** A stop's card by its key (its UIC number; of a station without one the engine's id: stopKeyOf()), with the stops
 *  near it to switch to (the Android app's departures widget: '#go=board&id=…', main.ts; a stop found by the search;
 *  one the base map shows). at: where it is, if the caller knows: the engine's tiles go by place. A Swiss number
 *  from the file, as ever; a station the file has not from the engine's tiles; one they have not either (or without
 *  tiles) as the engine's answer for it describes it (one request, which is its board too). False for a stop none of
 *  them has; true too when something newer came first while it loaded (no "not on the map" for it). */
export async function openBoardById(id: string, at?: LngLat | null): Promise<boolean> {
  const ask = ++boardAsks, req = popup.req;
  const lost = () => ask !== boardAsks || req !== popup.req;
  /** From the file, by its number: opened (true), not there (false), or something newer came first (null). */
  const fromFile = async (): Promise<boolean | null> => {
    if (isStationId(id)) return false;
    startPlatforms();
    await platformsReady;
    if (lost()) return null;
    const st = PLATFORMS.get(id);
    if (!st) return false;
    const centre = stopCentre(st);
    // (the stops near it as far as they are here: a Swiss stop's card does not wait for the engine's tiles)
    await openStopBoard({ id }, [{ id }, ...nearStops(centre, 1 + OTHERS).filter((o) => o.id !== id)].slice(0, 1 + OTHERS));
    return true;
  };
  /** From the engine's tiles, where it has any at that place: opened (true), not there (false), or something newer
   *  came first (null). */
  const fromTiles = async (place: LngLat | null | undefined): Promise<boolean | null> => {
    if (!place || !Number.isFinite(place[0]) || !Number.isFinite(place[1])) return false;
    if (!KANTE || !tilesAt(place[0], place[1])) return false;
    let found: SourceStation | null = null;
    for (const eid of KANTE.engineIdsOf(id)) {
      found = await TILES.station(eid as StationId, place).catch(() => null);
      if (found || lost()) break;
    }
    if (lost()) return null;
    if (!found || !ofTiles(found)) return false;
    const ref: StopRef = { id: stopKeyOf(found.id), t: 1 }, centre = stopCentre(tileStop(found));
    await stopsNear(centre);
    if (lost()) return null;
    await openStopBoard(ref, [ref, ...nearStops(centre, 1 + OTHERS).filter((o) => o.id !== ref.id)].slice(0, 1 + OTHERS));
    return true;
  };
  for (const from of fileFirst() ? [fromFile, () => fromTiles(at)] : [() => fromTiles(at), fromFile]) {
    if ((await from()) !== false) return true; // (opened, or something newer came first: as above)
  }
  if (!isStationId(id) && !tileSet) return false; // (the file is all there is)
  // a station the file has not (no Swiss number; a Swiss one of an engine with tiles, by its number alone): what the
  // engine says of it, which is where it is too, for its tile
  if (!KANTE_BOARD) return false;
  const made = await KANTE_BOARD.station(id).catch(() => null);
  if (lost()) return true;
  if (!made) return false;
  const opened = await fromTiles(made.ll);
  if (opened !== false) return true;
  madeStops.delete(id);
  if (madeStops.size >= 8) madeStops.delete(madeStops.keys().next().value!);
  madeStops.set(id, made);
  const ref: StopRef = { id, t: 1 };
  await openStopBoard(ref, [ref]);
  return true;
}
// ---- A stop the base map shows (a station's square, a tram or bus stop's icon, or its name: the 'poi' layers, which
//      give its UIC number as station_id): a tap opens its board, as its dot does once zoomed in so far. ----
/** A stop of the base map: one with its UIC number, or (beyond the border: the outside source, src/map-outside.ts)
 *  one with a name only. */
type BaseStop = { uic: string; ll: LngLat } | (NamedStop & { uic?: undefined; ll: LngLat });
/** What the outside source's `poi` layer calls a stop (OpenMapTiles' class and subclass; src/map-outside.ts
 *  outsideStopLayers(), docs/dach/contracts.md). */
const OUTSIDE_STOPS: Record<string, string[]> = { railway: ['station', 'halt', 'tram_stop', 'subway'], bus: ['bus_stop'] };
const outsideName = (f: maplibregl.MapGeoJSONFeature) => String(f.properties.name ?? f.properties['name:latin'] ?? '').trim();
const outsideStop = (f: maplibregl.MapGeoJSONFeature) => f.layer.id.startsWith(OUTSIDE_PREFIX) && !!outsideName(f)
  && (OUTSIDE_STOPS[String(f.properties.class)] || []).includes(String(f.properties.subclass));
/** The stop the base map shows within r px of p, the nearest: its UIC number and where it is; one of the map beyond
 *  the border, which has no number: its name and where it is. */
function baseStopAt(p: maplibregl.Point, r: number): BaseStop | null {
  const layers = (map.getStyle()?.layers || []).filter((l) => 'source-layer' in l && l['source-layer'] === 'poi').map((l) => l.id);
  if (!layers.length) return null; // (a style without them: the aerial photo's)
  const stops = map.queryRenderedFeatures([[p.x - r, p.y - r], [p.x + r, p.y + r]], { layers })
    .filter((f) => f.geometry.type === 'Point' && (Number(f.properties.station_id) > 0 || outsideStop(f)));
  if (!stops.length) return null;
  const dist = (f: maplibregl.MapGeoJSONFeature) => map.project((f.geometry as GeoJSON.Point).coordinates as LngLat).dist(p);
  const f = stops.reduce((a, b) => (dist(b) < dist(a) ? b : a));
  const ll = (f.geometry as GeoJSON.Point).coordinates as LngLat;
  return Number(f.properties.station_id) > 0 ? { uic: String(Number(f.properties.station_id)), ll } : { name: outsideName(f), cls: String(f.properties.class || ''), sub: String(f.properties.subclass || ''), ll };
}
/** How far from a stop the base map shows its stop in the platform data may be, when their numbers differ. */
const BASE_STOP_M = 150;
/** Its board; a stop the platform data has not by that number: the nearest stop's there, if it is that close. A tap
 *  elsewhere (another stop, the empty map, a vehicle) while the platform data is still coming wins over it. */
async function openBaseStop(s: { uic: string; ll: LngLat }) {
  const req = ++popup.req;
  if (fileFirst() || !tilesAt(s.ll[0], s.ll[1])) {
    startPlatforms();
    await platformsReady;
    if (req !== popup.req) return;
  }
  const ok = (await openBoardById(s.uic, s.ll)) || (await openNearestBoard(s.ll, BASE_STOP_M));
  if (!ok && req === popup.req) showToast('No departures known for this stop.');
}
/** A stop of the map beyond the border, which gives its name and place and no id: the engine's station of that name
 *  nearest to it (src/stop-resolve.ts: one search request, inside a box of a few hundred metres), and its board. A
 *  place the engine's timetable does not reach, as its meta says, is not asked for. No station of that name there:
 *  the stop the platforms have at that very spot, if any. */
async function openOutsideStop(s: NamedStop & { ll: LngLat }) {
  const req = ++popup.req;
  const none = () => { if (req === popup.req) showToast('No departures known for this stop.'); };
  if (!KANTE || !KANTE.base || !inCoverage(s.ll)) { none(); return; }
  const ask = stopSearch(s);
  let hit: { id: string; name: string; ll: LngLat } | null = null;
  try {
    const res = await KANTE.search({ q: ask.q, near: coord(ask.near), limit: ask.limit,
      within: { southWest: coord([ask.box[0], ask.box[1]]), northEast: coord([ask.box[2], ask.box[3]]) } }, { quiet: true });
    hit = pickStation(s, res.results.filter((p) => p.kind === PlaceKind.STATION && p.pos && isStationId(p.id)).map((p) => ({ id: p.id, name: p.name, ll: llOf(p.pos), modes: p.modes })));
  } catch (e) {
    const why = engineFailure(e);
    if (req === popup.req) showToast(why ? engineMessage(why, 'Departures') : 'No departures known for this stop.');
    return;
  }
  if (req !== popup.req) return;
  const ok = hit ? await openBoardById(stopKeyOf(hit.id), hit.ll) : tilesAt(s.ll[0], s.ll[1]) && await openNearestBoard(s.ll, SAME_SPOT_M);
  if (!ok) none();
}
async function openStopBoard(ref: StopRef, near: StopRef[]) {
  const id = ref.id, st = stopOf(ref);
  if (!st) return;
  const centre = stopCentre(st);
  // (the stop in the upper part of the screen, so that its card opens under it: in the middle, the card went over it
  // and its head under the search bar; there it stays as your position first comes, location.ts)
  viewChosen();
  // (on a wide screen with a journey or place panel open, it takes the left 444 px: the stop in the middle of the rest,
  // or its card opened under the panel; a flight of over 2.5 s, from another town, jumps: the card was off the screen
  // for all of it). The offset is from the middle of the whole map, so the padding a previous fit left goes (with
  // it the stop went 222 px further right: its room counted twice)
  const c = map.getContainer();
  const side = c.clientWidth >= 700 && (document.body.classList.contains('journey-mode') || placeView.side) ? 222 : 0;
  map.flyTo({
    center: centre, zoom: Math.max(map.getZoom(), 17), bearing: 0, pitch: 0, offset: [side, -Math.round(c.clientHeight * 0.22)],
    padding: { top: 0, bottom: 0, left: 0, right: 0 }, maxDuration: 2500,
  });
  const opening = openPlatform({ properties: { id, i: null, t: ref.t } });
  const req = popup.req; // (openPlatform() took its number at once)
  await opening;
  if (req !== popup.req) return; // another card meanwhile, or none: its "Also near" is not this one's
  const card = platformPopup.getElement();
  // the other stops near you: "Also near: Bern (Train) · Bern, Bahnhof (Tram)", each opens its board in this one's place
  const others = near.filter((o) => o.id !== id).map((o) => [o, stopOf(o)] as const).filter((o): o is readonly [StopRef, BoardStop] => !!o[1]);
  const head = card?.querySelector('.pf-head');
  if (head && others.length) {
    const row = mk('div', 'pf-near');
    row.append(mk('span', 'pf-near-label', 'Also near:'));
    for (const [o, ost] of others) {
      const b = mk('button', 'pf-near-btn');
      b.type = 'button';
      const name = mk('span', null, ost.name);
      name.translate = false; // (a place's name, as written: not sent to the page's translation)
      b.append(name, mk('small', null, MODE_WORD[ost.mode]));
      b.addEventListener('click', (e) => { e.stopPropagation(); void openStopBoard(o, near); });
      row.append(b);
    }
    head.after(row);
  }
  // (the card has the focus, for a screen reader: the stop's name first. No ring on it: it is not something to press,
  // and coming from the search box, where you typed, Chrome would draw one)
  const name = card?.querySelector<HTMLElement>('.pf-name b');
  if (name) { name.tabIndex = -1; name.classList.add('sr-focus'); name.focus({ preventScroll: true }); }
}
// The turn arrow of the search card's trip button (index.html #tripBtn)
const GO_SVG = '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M5.5 20v-6.5a4 4 0 0 1 4-4h9" /><path d="M14.5 5.5l4 4-4 4" /></svg>';
/** "Directions" on a stop's board: a trip there from where you are (or the start picked), planned to the stop as the
 *  engine's station (KANTE.engineIdsOf: its id), else to its middle. The board closes as the trip opens (trip-ends.ts). */
function directionsButton(id: string, st: BoardStop) {
  const b = mk('button', 'pf-go');
  b.type = 'button';
  b.innerHTML = GO_SVG;
  b.append('Directions');
  b.addEventListener('click', (e) => {
    e.stopPropagation();
    const ll = stopCentre(st);
    const kanteId = (KANTE && KANTE.engineIdsOf(id)[0]) || undefined;
    showDestinationJourney({ title: st.name, subtitle: MODE_WORD[st.mode], lngLat: ll, ...(kanteId ? { kanteId, origin: 'kante' } : {}) });
  });
  return b;
}
/** A departure tapped on a board: the map follows its vehicle, the board hidden under it (keepUnder() in
 *  openPlatform()). (Imported when tapped: the journey's sheet comes with it, which the modules that use the boards do
 *  not need.) Not followed after all: the board at once. */
function followFromBoard(d: BoardDeparture) {
  void load(import.meta.url, () => import('./vehicle-follow.ts'))
    // (still on top: a vehicle followed already, under the board, is followed instead, the board staying where it is)
    .then((m) => { m.followDeparture(d); if (LAYERS.top() === 'popup') showUnder(true); })
    .catch((e: unknown) => { console.warn(e); showUnder(); });
}
/** What runs from a stop, for the stops to switch to. */
const MODE_WORD: Record<PlatformMode, string> = { train: 'Train', tram: 'Tram', bus: 'Bus', boat: 'Boat', cable: 'Cable car' };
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
  // the engine's tiles of platforms, from when its meta lists them (and again when it lists others); what has loaded
  // of them is drawn as it comes
  if (KANTE) {
    KANTE.onMeta(engineMeta);
    if (KANTE.ok()) void KANTE.ready().then((m) => { if (m) engineMeta(m); });
  }
  TILES.onLoaded(() => { tilesSeen = true; tileArea = tileAsked = tileHeld = null; showPlatformsIfNeeded(); });
  window.PLATFORM_STATS = platformStats;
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
    if (!hits.length) {
      const stop = vehicleUnder(e.point) ? null : baseStopAt(e.point, r);
      if (stop) { void (stop.uic !== undefined ? openBaseStop(stop) : openOutsideStop(stop)); return; }
      if (!under) closeBoard(); // (a board hidden under a vehicle followed from it stays, for Back to bring it back)
      return;
    }
    const hit = hits[0].f;
    // the next one that is somewhere else (the same dot from two tiles, or two at one spot, cannot be told apart)
    const at = map.project((hit.geometry as GeoJSON.Point).coordinates as LngLat);
    const next = hits.find((x) => x.d - hits[0].d < UNSURE_PX && map.project((x.f.geometry as GeoJSON.Point).coordinates as LngLat).dist(at) > SAME_PX);
    if (next && map.getZoom() < map.getMaxZoom() - 1) {
      if (!under) closeBoard();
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
