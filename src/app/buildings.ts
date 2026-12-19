// ---------- Buildings in 3D on the tilted map (docs/map-terrain.md) ----------
// Tilted, every building stands up with its real roof: swisstopo's swissBUILDINGS3D 3.0, streamed while the map is
// used from swisstopo's 3D Tiles (building-tiles.ts), a cell of about 120 m at a time. Which cells: those on the
// screen round the middle of the map, the nearest to the camera first, and none so far off that it would be a few
// pixels (pick()). They are fetched and their Draco meshes decoded in a worker of their own (buildings-worker.ts); the
// service worker keeps them (src/sw/sw.ts). Train stations are drawn as these too: their halls, platform roofs and
// station buildings as swisstopo surveyed them. One WebGL layer draws them, under the journey's x-ray (xray-layer.ts)
// and the names:
//
// - matte and quiet, in the map's own tones (light or dark), lit by where each face looks (its normal is found per
//   pixel, from how the surface runs across the screen: the data's normals are not even loaded), darker at the foot;
// - depth tested against the land and each other, each building's foot on the ground as the map draws it (sampled
//   over each cell) and its walls sunk a little into it, so none floats on a slope;
// - rising with the tilt and the zoom, as each cell comes, and sinking into the ground towards the edge of what is
//   loaded, where they also fade into the map's colour;
// - see-through where they would hide the journey's route (the route drawn into a mask first: a building's pixels over
//   it are left out in a fine pattern, so the route shows through, as if behind frosted glass).
//
// Settings › Map and display › Buildings in 3D (buildings3d) switches them off. With the data saver on, on a slow
// connection, or on a ride the follow camera follows, only the cells round the middle of the map are loaded.
import * as maplibregl from 'maplibre-gl';
import { CHECK_STYLES, map } from './map.ts';
import { drawnLand, drawnLandVersion, overDraped, ramp } from './terrain.ts';
import { LAYER as XRAY_LAYER } from './xray-layer.ts';
import { ROUTE_FC, transitView } from './journey-map.ts';
import { followCamOn } from './follow-cam.ts';
import { tripHere } from './tracking.ts';
import { currentTheme } from '../theme.ts';
import { SETTINGS } from '../settings.ts';
import { distM, metresPerPixel, type LngLat } from '../geo.ts';
import { BUILDINGS_BASE, EmptyCells, FOOT, FOOT_POINTS, PART_BUILDINGS, behindEye, boxDistance, cellsAround, cellsUnder, datasetOf, datasetTilesets, footGround, mercatorLngLat,
  mercatorMetres, pickCells, tileBytes, type BuildingTile, type Cell, type Dataset } from '../building-tiles.ts';
import type { BuildingsAbort, BuildingsAnswer, BuildingsAsk, BuildingsDecoderAsk } from './buildings-worker.ts';

declare const __BUILDINGS_WORKER__: string | undefined;
declare const __DRACO_JS__: string | undefined;
declare const __DRACO_WASM__: string | undefined;
declare const __STATION_BUILDINGS__: string | undefined;

export const LAYER = 'buildings';

// ---- How much ----
/** From this zoom buildings rise (fully a zoom level later). */
const MIN_ZOOM = 15;
/** Up to this tilt (degrees) nothing stands up; fully at RISEN. */
const FLAT = 3, RISEN = 16;
/** How far from the middle of the map cells are loaded (m) at zoom 16: twice as far a zoom level out, half a level
 *  in, within RADIUS_MIN … RADIUS_MAX. */
const RADIUS = 1100, RADIUS_MIN = 420, RADIUS_MAX = 1500;
/** Cells loaded and drawn for a view at most, and the smallest a cell may be on the screen (px across) to be. */
const MAX_CELLS = 64, MIN_CELL_PX = 36;
/** With the data saver on (or a slow connection, or on a ride the follow camera follows): only round the middle of
 *  the map. */
const SAVE_RADIUS = 300, SAVE_CELLS = 12;
/** Triangles drawn a frame at most (the nearest cells first). */
const MAX_TRIANGLES = 320_000;
/** Cells kept on the GPU at most (those of the view, and the last ones seen for coming back), and their bytes. */
const KEEP_CELLS = 140, KEEP_BYTES = 28e6;
/** How often (ms) the cells are picked again while the map moves. */
const PICK_MS = 300;
/** Cells fetched at once, and put on the GPU in one frame at most (by their bytes). */
const PARALLEL = 4, UPLOAD_BYTES = 400_000;
/** How long (ms) a cell that could not be fetched (or a worker that did not load) waits to be tried again. */
const RETRY_MS = 20000;
/** Times Draco's decoder may fail to load (waiting RETRY_MS, then twice that) before the buildings stop for the visit. */
const DECODER_TRIES = 3;
/** How long (ms) a cell takes to rise when it comes (a bridge too: bridge-layer.ts), and how: eased in and out. */
export const RISE_MS = 450;
export const ease = (t: number) => t * t * (3 - 2 * t);
/** How deep (m) the foot of a wall is sunk under the building's foot: so far that the walls reach the drawn ground
 *  where it falls away under a building (6 m left 1 corner in 400 of a steep street in Lausanne 2–13 m in the air). */
const SKIRT = 15;
/** Off the drawn land, the terrain model is sampled at most this far apart (m) under a cell (placeBases()). */
const GROUND_STEP = 40;
/** A call working out the buildings' feet takes this long at most (ms): what is left waits for the next frame, or a
 *  moment (syncBases()). */
const BASES_MS = 2;
/** Bases half worked out longer ago than this (ms) are begun again (placeBases()). */
const PLACING_MS = 2000;
/** How far round the middle of the map the route is put into the mask, in loading radii: as far as buildings stand
 *  (1.1), and the third of a radius the middle may move before it is worked out again. */
const ROUTE_REACH = 1.1 + 1 / 3;
/** How much of a building over the route is left out, at most (0–1). */
const SEE_THROUGH = 0.7;
/** The route's band in the mask (CSS px): wider than the route itself, so its edge shows too. */
const MASK_WIDTH = 22;

// ---- The cells ----
interface Gpu { vaos: WebGLVertexArrayObject[]; buffers: WebGLBuffer[]; counts: number[] }
interface Tile {
  cell: Cell;
  state: 'waiting' | 'loading' | 'ready' | 'none' | 'failed';
  /** Decoded, until it is on the GPU. */
  data?: BuildingTile;
  gpu?: Gpu;
  /** Each part's buildings: their middles (m, for the finer dataset's cells under them), their lowest corners (m) for
   *  the ground under them, and the heights their feet stand at (4 a vec4, the shader's u_base). */
  centers: Float32Array[];
  lowest: Float32Array[];
  bases: Float32Array[];
  /** Each part's buildings' keys (buildingKey()), to find the stations' among them. */
  keys: Float64Array[];
  /** What the bases were worked out for: the terrain's version and the stations' ('': not yet). */
  basesFor: string;
  /** They were worked out while some of the land under it had not come (placeBases()). */
  partial?: boolean;
  /** How far the bases being worked out have got, when a call ran out of time in the cell (placeBases()). */
  placing?: Placing;
  /** Its lowest and highest foot, and its tallest building (m). */
  low: number; high: number; top: number;
  triangles: number; bytes: number;
  /** When it came (performance.now()), for its rise; when it was last wanted. */
  born: number; used: number;
  eyeDist: number;
  retryAt?: number;
  /** While it is fetched: the worker's ask, and whether it has been given up (no longer wanted). */
  ask?: number;
  aborted?: boolean;
  /** In the frame being drawn: its matrix, how far it has risen (0–1), and whether the route crosses it on the screen
   *  (it is drawn see-through there). */
  m?: Float32Array;
  lift?: number;
  crossed?: boolean;
  /** Its box on the screen in that frame (clip space: x0, y0, x1, y1). */
  box?: Float64Array;
}
const tiles = new Map<string, Tile>();
/** The cells of this view, the nearest first. */
let wanted: Tile[] = [];
/** How many cells round the middle of the map were left out of it as empty. */
let emptyInView = 0;

let datasets: Dataset[] | null = null;
let datasetsP: Promise<void> | null = null;
let datasetsRetry = 0;
/** How long (ms) a tileset may take to come: one stalled (a train in a tunnel) held the buildings back all visit. */
const TILESET_TIMEOUT = 20000;
/** A tileset's JSON, given up after TILESET_TIMEOUT. */
async function tileset(url: string) {
  const stop = new AbortController(), timer = setTimeout(() => stop.abort(new Error(`${url}: no answer in ${TILESET_TIMEOUT / 1000} s`)), TILESET_TIMEOUT);
  try {
    const r = await fetch(url, { signal: stop.signal });
    if (!r.ok) throw new Error(`${url}: ${r.status}`);
    return await r.json();
  } finally { clearTimeout(timer); }
}
/** The datasets (and the folder of the current release): the root tileset and each dataset's own, about 1.7 kB each. */
function loadDatasets(): void {
  if (datasets || datasetsP || Date.now() < datasetsRetry) return;
  datasetsP = (async () => {
    const root = await tileset(BUILDINGS_BASE + 'tileset.json');
    // (all of them, or none for now: one missing would leave its part of the country without buildings all visit)
    const found = await Promise.all(datasetTilesets(root).map(async ({ name, url }) => datasetOf(name, url, await tileset(url))));
    const known = found.filter((d): d is Dataset => !!d); // (one of a kind this code does not know is left out)
    await loadEmpty(known);
    datasets = known;
    pick();
  })().catch((e: unknown) => { datasetsRetry = Date.now() + 30000; console.warn('Buildings in 3D: no tilesets', e); })
    .finally(() => { datasetsP = null; });
}

// ---- The cells known to be empty ----
// The datasets' regions overlap, but a place has its buildings in one of them only: the other's cells there answer
// 403 (in Lausanne, nine of ten sb3_0 cells round the middle of the map). A view does not count those it knows to be
// empty, so they do not crowd out the cells that have buildings: learnt as each answers, and kept on the device (the
// service worker does not keep a 403) for the release they are of.
const empty = new EmptyCells();
/** The cells of a finer dataset under the buildings a coarser one's cell answered with (cellsUnder()): empty too, and
 *  not asked for (this visit only: kept, a cell where the datasets meet could be left out for good). */
const covered = new Set<string>();
let emptyDb: Promise<IDBDatabase | null> | null = null;
function emptyStore(): Promise<IDBDatabase | null> {
  emptyDb ||= new Promise((resolve) => {
    try {
      const req = indexedDB.open('santiago-buildings', 1);
      req.onupgradeneeded = () => { req.result.createObjectStore('kept'); };
      req.onsuccess = () => resolve(req.result);
      req.onerror = () => resolve(null);
    } catch { resolve(null); }
  });
  return emptyDb;
}
/** The empty cells kept on an earlier visit, of the datasets now published. */
async function loadEmpty(ds: Dataset[]): Promise<void> {
  const d = await emptyStore();
  if (!d) return;
  await new Promise<void>((resolve) => {
    try {
      const req = d.transaction('kept').objectStore('kept').get('empty');
      req.onsuccess = () => { if (Array.isArray(req.result)) empty.load(req.result as string[], ds); resolve(); };
      req.onerror = () => resolve();
    } catch { resolve(); }
  });
}
let saveTimer = 0;
/** Keeps the empty cells, a few seconds after the last one learnt (they come a few at a time). */
function saveEmpty() {
  clearTimeout(saveTimer);
  saveTimer = window.setTimeout(async () => {
    const d = await emptyStore();
    try { d?.transaction('kept', 'readwrite').objectStore('kept').put(empty.list(), 'empty'); } catch { /* learnt again next time */ }
  }, 3000);
}
/** A cell of the view answered that it is empty, or is now known to be: the view is picked again, for another. */
function learnt(t: Tile) {
  if (wanted.includes(t)) repickSoon();
}
let repickTimer = 0;
function repickSoon() {
  if (!repickTimer) repickTimer = window.setTimeout(() => { repickTimer = 0; pick(); }, 50);
}

// ---- The worker that fetches and decodes them (buildings-worker.ts) ----
/** Why the buildings stopped for this visit (Draco's decoder did not load, or the layer's shader did not build). */
let broken: string | null = null;
let worker: Worker | null | undefined;
let nextId = 1;
const waiting = new Map<number, (a: BuildingsAnswer) => void>();
/** After a worker that could not load (offline, its file gone with a new release): when to try another. */
let workerRetryAt = 0;
function startWorker(): Worker | null {
  if (worker !== undefined) return worker;
  if (Date.now() < workerRetryAt) return null;
  try {
    worker = typeof __BUILDINGS_WORKER__ === 'string' && typeof __DRACO_JS__ === 'string' && window.Worker ? new Worker(new URL(__BUILDINGS_WORKER__, document.baseURI)) : null;
  } catch { worker = null; }
  if (worker) {
    const w = worker;
    w.onmessage = (e: MessageEvent<BuildingsAnswer>) => { waiting.get(e.data.id)?.(e.data); waiting.delete(e.data.id); };
    // a worker that did not load answers nothing: its cells are let go (tried again later), and another worker is
    // started on a later pick
    w.onerror = (e) => {
      e.preventDefault();
      if (worker !== w) return;
      w.terminate();
      worker = undefined;
      workerRetryAt = Date.now() + RETRY_MS;
      const asked = [...waiting];
      waiting.clear();
      for (const [id, answer] of asked) answer({ id, error: 'the worker stopped' });
      decoderOk = decoderAsked = false; // (the next worker loads it again)
    };
  }
  return worker;
}
const draco = () => ({ js: new URL(__DRACO_JS__!, document.baseURI).href, wasm: new URL(__DRACO_WASM__!, document.baseURI).href });
/** The worker stopped (the setting off, or the buildings given up): Draco's heap (16 MB) goes with it, and the cells it
 *  was fetching are let go. So are the timers that would fetch again (one firing later started a new worker). */
function stopWorker() {
  if (worker) { worker.terminate(); worker = undefined; }
  waiting.clear();
  loading = 0;
  decoderOk = decoderAsked = false;
  for (const t of tiles.values()) if (t.state === 'loading') t.state = 'waiting';
  for (const id of [retryTimer, decoderTimer, repickTimer, basesTimer, routeTimer]) clearTimeout(id);
  retryTimer = decoderTimer = repickTimer = basesTimer = routeTimer = 0;
}
/** Stops the buildings for this visit. */
function giveUp(why: string) {
  broken = why;
  console.warn('Buildings in 3D: off for this visit:', why);
  stopWorker();
  freeAll();
  wanted = [];
  syncShown();
}

// ---- Draco's decoder: loaded (by the worker) before any cell is fetched ----
/** It has loaded (in this worker), or is being loaded. */
let decoderOk = false, decoderAsked = false;
let decoderFails = 0, decoderRetryAt = 0;
/** Asks the worker to load the decoder; the cells are fetched once it has. */
function loadDecoder(w: Worker) {
  if (decoderAsked) return;
  decoderAsked = true;
  const id = nextId++;
  waiting.set(id, (a) => {
    decoderAsked = false;
    if ('error' in a) { decoderFailed(a.error); return; }
    decoderOk = true;
    pump();
  });
  w.postMessage({ type: 'buildings-decoder', id, draco: draco() } satisfies BuildingsDecoderAsk);
}
/** The decoder did not load: tried again after RETRY_MS, then twice that; the third time, the buildings stop for this
 *  visit (they used to fetch every cell all the same, and ask for the decoder again with each: 39 times a minute). */
function decoderFailed(why: string) {
  if (++decoderFails >= DECODER_TRIES) { giveUp(`Draco's decoder: ${why}`); return; }
  decoderRetryAt = Date.now() + RETRY_MS * 2 ** (decoderFails - 1);
  clearTimeout(decoderTimer);
  decoderTimer = window.setTimeout(() => { decoderTimer = 0; pump(); }, decoderRetryAt - Date.now() + 100);
}
let decoderTimer = 0;

let retryTimer = 0;
/** Tries the failed cells of the view again when the first of them may be, even if the map has not moved since (one
 *  timer for the earliest: those that failed later, while it waited, used to wait for the map to move). Those whose
 *  time has come are tried as a place among the PARALLEL frees (each answer pumps). */
function retryLater() {
  const now = Date.now();
  let at = Infinity;
  for (const t of wanted) if (t.state === 'failed' && (t.retryAt ?? 0) > now) at = Math.min(at, t.retryAt!);
  clearTimeout(retryTimer);
  retryTimer = at < Infinity ? window.setTimeout(() => { retryTimer = 0; pump(); }, at - now + 100) : 0;
}

let loading = 0;
/** Fetches the cells wanted that are not here yet, the nearest first, PARALLEL at a time. Those of a coarser dataset
 *  first: where it has the buildings, the finer one's cells under them are then known to be empty before they are
 *  asked for (ready()); where it has none, its few big cells answer 403 at once, and are remembered. Nothing while the
 *  setting is off (the worker is not started again), or while the page is hidden (fetched again as it shows: a phone
 *  in a pocket used up the decoder's tries offline). In a pause after a decoder or worker that did not load, a timer
 *  ends it: the one armed with the failure went with stopWorker() if the setting was turned off and on meanwhile (the
 *  buildings then stayed away until the map moved). */
function pump() {
  if (broken || !on() || document.hidden || !wanted.length) return;
  const pause = Math.max(decoderRetryAt, workerRetryAt) - Date.now();
  if (pause > 0) {
    if (!decoderTimer) decoderTimer = window.setTimeout(() => { decoderTimer = 0; pump(); }, pause + 100);
    return;
  }
  const w = startWorker();
  if (!w) return;
  if (!decoderOk) { loadDecoder(w); return; }
  for (const t of [...wanted].sort((a, b) => a.cell.level - b.cell.level)) {
    if (loading >= PARALLEL) break;
    if (t.state === 'failed' && Date.now() >= (t.retryAt ?? 0)) t.state = 'waiting';
    if (t.state !== 'waiting') continue;
    t.state = 'loading';
    loading++;
    const id = nextId++;
    t.ask = id;
    t.aborted = false;
    waiting.set(id, (a) => {
      loading--;
      const aborted = t.aborted;
      t.ask = undefined; t.aborted = false;
      if ('error' in a && a.decoder) { t.state = 'waiting'; decoderOk = false; decoderFailed(a.error); return; }
      if ('error' in a && aborted) t.state = 'waiting'; // (given up: no longer wanted)
      else if ('error' in a) { t.state = 'failed'; t.retryAt = Date.now() + RETRY_MS; retryLater(); console.warn('Buildings in 3D:', a.error); }
      else if (!a.tile || !a.tile.parts.length) {
        t.state = 'none';
        if (empty.add(t.cell.url)) saveEmpty();
        learnt(t);
      } else ready(t, a.tile);
      pump();
      map.triggerRepaint();
    });
    w.postMessage({ type: 'buildings', id, url: t.cell.url, origin: t.cell.center, draco: draco() } satisfies BuildingsAsk);
  }
  retryLater();
}
function ready(t: Tile, data: BuildingTile) {
  t.state = 'ready';
  t.data = data;
  t.centers = data.parts.map((p) => p.centers);
  t.lowest = data.parts.map((p) => p.lowest);
  t.keys = data.parts.map((p) => p.keys);
  t.bases = data.parts.map((p) => new Float32Array(Math.ceil(p.centers.length / 8) * 4));
  t.basesFor = '';
  t.placing = undefined;
  t.top = data.top;
  t.triangles = data.triangles;
  t.bytes = tileBytes(data);
  t.born = performance.now();
  sinceUpload = true;
  // the finer dataset's cells under its buildings are empty
  if (!datasets) return;
  let more = false;
  for (const key of cellsUnder(datasets, t.cell, t.centers)) {
    if (covered.has(key)) continue;
    covered.add(key);
    if (covered.size > 20000) covered.delete(covered.values().next().value!);
    more ||= wanted.some((w) => w.cell.key === key && w.state !== 'ready');
  }
  if (more) repickSoon();
}
/** Known to hold no building (and not drawn: one that did answer with buildings is drawn whatever else says). */
function isEmpty(c: Cell): boolean {
  const t = tiles.get(c.key);
  return t?.state !== 'ready' && (t?.state === 'none' || empty.has(c.url) || covered.has(c.key));
}

// ---- Which cells ----
/** The data saver is on, or the connection is slow (as the browser tells: Chrome on Android does). */
function saving(): boolean {
  const c = (navigator as { connection?: { saveData?: boolean; effectiveType?: string } }).connection;
  return !!c && (!!c.saveData || /^(slow-2g|2g|3g)$/.test(c.effectiveType ?? ''));
}
/** The follow camera follows a ride (follow-cam.ts): the map glides on with the train all the time, and the cells of
 *  a whole view would come to some 3 MB a km in a city (300 MB an hour at 100 km/h). Whatever the connection: a
 *  phone on a hotspot or on a train's Wi-Fi says Wi-Fi, and its data costs as much. */
function riding(): boolean {
  return stats.ride ?? (followCamOn() && !!tripHere()?.onRide);
}
/** Only the cells round the middle of the map: saving data, or on a ride. */
const lean = () => saving() || riding();
const on = () => SETTINGS.prefs().buildings3d;

/** Where the camera is, in metres east and north of the map's middle and above the sea (as the map draws heights). */
export function eye(): { east: number; north: number; up: number; focal: number } {
  const h = map.getCanvas().clientHeight, fov = map.getVerticalFieldOfView() * Math.PI / 180;
  const focal = h / 2 / Math.tan(fov / 2);
  const pitch = map.getPitch() * Math.PI / 180, bearing = map.getBearing() * Math.PI / 180;
  const d = focal * metresPerPixel(map.getCenter().lat, map.getZoom());
  return { east: -Math.sin(bearing) * d * Math.sin(pitch), north: -Math.cos(bearing) * d * Math.sin(pitch), up: map.getCenterElevation() + d * Math.cos(pitch), focal };
}
/** How far from the middle of the map cells are loaded now (m). */
function radius(): number {
  return lean() ? SAVE_RADIUS : Math.min(RADIUS_MAX, Math.max(RADIUS_MIN, RADIUS * 2 ** (16 - map.getZoom())));
}

/** Picks the cells for where the map is now, and fetches those it does not have (not while the page is hidden: picked
 *  again as it shows). */
function pick() {
  if (broken || transitView || !on() || map.getPitch() <= FLAT || map.getZoom() < MIN_ZOOM - 0.5) {
    if (wanted.length) { wanted = []; syncShown(); }
    if (!on()) { stopWorker(); freeAll(); }
    return;
  }
  if (document.hidden) return;
  loadDatasets();
  loadStations();
  if (!datasets) return;
  const t0 = performance.now();
  // while the map moves, only the nearer half is fetched: the cells on an animation's way are mostly not those at its
  // end, and the rest come where it stops (on a ride the follow camera glides on all the time: only those). Those
  // further out that are here already stay, so the outer buildings do not go with every gesture.
  const c = map.getCenter(), at: LngLat = [c.lng, c.lat], r = radius(), fetchR = r * (map.isMoving() ? 0.55 : 1);
  const cam = eye(), canvas = map.getCanvas(), w = canvas.clientWidth, h = canvas.clientHeight, save = lean();
  const pitch = map.getPitch() * Math.PI / 180, bearing = map.getBearing() * Math.PI / 180;
  const look: [number, number, number] = [Math.sin(bearing) * Math.sin(pitch), Math.cos(bearing) * Math.sin(pitch), -Math.cos(pitch)];
  // (those known to be empty are not counted: they would crowd out the cells with buildings)
  const around = cellsAround(datasets, at, r), maybe = around.filter((cell) => {
    const state = tiles.get(cell.key)?.state;
    return !isEmpty(cell) && (fetchR === r || state === 'ready' || state === 'loading' || boxDistance(cell, at) <= fetchR);
  });
  emptyInView = around.filter(isEmpty).length;
  const picked = pickCells(maybe, (cell) => {
    // how far from the nearest point of its box (an sb2_0 cell is 685 m wide): from the camera, and from the middle
    const [x0, y0] = mercatorMetres(at, [cell.west, cell.south]), [x1, y1] = mercatorMetres(at, [cell.east, cell.north]);
    const off = (x: number, y: number) => Math.hypot(x - Math.min(x1, Math.max(x0, x)), y - Math.min(y1, Math.max(y0, y)));
    const ground = map.queryTerrainElevation(cell.center) ?? map.getCenterElevation();
    const eyeDist = Math.hypot(off(cam.east, cam.north), ground - cam.up);
    // (one behind the camera is not seen, however near: map.project() puts it on the screen mirrored. Its land may
    // fall away from its middle: taken half its size lower, as on a slope of 45°.)
    if (behindEye(x0, y0, x1, y1, ground - cell.size / 2, [cam.east, cam.north, cam.up], look)) return { eyeDist, onScreen: false };
    // (lean: those round the middle of the map, where you look, not those nearest the camera at the screen's foot)
    const rank = save ? off(0, 0) : eyeDist;
    // the one under the middle of the map is on the screen, however big: its middle may be behind the camera (an sb2_0
    // cell at zoom 18, tilted 60°, looking out from near its edge), and was found off the screen
    if (x0 <= 0 && x1 >= 0 && y0 <= 0 && y1 >= 0) return { eyeDist, rank, onScreen: true };
    // the others: on the screen, or within their own size of it (a cell is big near the camera)
    const p = map.project(cell.center), margin = cell.size * cam.focal / Math.max(1, eyeDist);
    return { eyeDist, rank, onScreen: p.x > -margin && p.x < w + margin && p.y > -margin && p.y < h + margin };
  }, { focalPx: cam.focal, minPx: MIN_CELL_PX, maxCells: save ? SAVE_CELLS : MAX_CELLS });
  // (drawn and fetched the nearest to the camera first, whatever picked them)
  picked.sort((a, b) => a.eyeDist - b.eyeDist);
  const now = performance.now();
  wanted = picked.map((cell) => {
    let t = tiles.get(cell.key);
    if (!t) tiles.set(cell.key, t = { cell, state: 'waiting', centers: [], lowest: [], bases: [], keys: [], basesFor: '', low: 0, high: 0, top: 0, triangles: 0, bytes: 0, born: 0, used: now, eyeDist: 0 });
    t.used = now;
    t.eyeDist = cell.eyeDist;
    return t;
  });
  // the cells on their way that are no longer wanted are given up: their places are for those of this view (a request
  // stalled in a tunnel held one for good)
  const want = new Set(wanted);
  for (const t of tiles.values()) {
    if (t.state !== 'loading' || want.has(t) || t.ask === undefined || t.aborted) continue;
    t.aborted = true;
    worker?.postMessage({ type: 'buildings-abort', id: t.ask } satisfies BuildingsAbort);
  }
  evict();
  pump();
  syncShown();
  if (wanted.length) syncRoute(at, r);
  stats.pickMs += performance.now() - t0;
}

/** Forgets the cells least lately wanted beyond KEEP_CELLS (or KEEP_BYTES) on the GPU, and those that never came. */
function evict() {
  const want = new Set(wanted);
  const kept = [...tiles.values()].filter((t) => !want.has(t)).sort((a, b) => b.used - a.used);
  let n = wanted.length, bytes = wanted.reduce((s, t) => s + t.bytes, 0);
  for (const t of kept) {
    if (t.state === 'loading') continue; // (its answer still comes, and is kept)
    // (an empty one is in `empty`)
    if (t.state !== 'ready' || n + 1 > KEEP_CELLS || bytes + t.bytes > KEEP_BYTES) { free(t); tiles.delete(t.cell.key); continue; }
    n++; bytes += t.bytes;
  }
}
function freeAll() {
  for (const t of tiles.values()) free(t);
  tiles.clear();
  frame = []; // (a frame drawn before the next prerender draws none of them)
}
function free(t: Tile) {
  if (gl && t.gpu && !gl.isContextLost()) { // (a lost context took them with it)
    for (const v of t.gpu.vaos) gl.deleteVertexArray(v);
    for (const b of t.gpu.buffers) gl.deleteBuffer(b);
  }
  t.gpu = undefined;
}

// ---- The stations' buildings ----
/** A station's building is marked by its foot's height raised by this (m; the shader takes it off again): the
 *  layer's uniforms are full (u_base takes 240 of the 256 vectors a vertex shader may have). */
export const STATION_MARK = 1e5;
/** The keys of the stations' buildings, sorted (data/station-buildings.json, made by
 *  tools/build_station_buildings.py: the swisstopo buildings each station's layout or model stands in), once come. */
let stationKeys: Float64Array | null = null;
let stationsP: Promise<void> | null = null, stationsRetry = 0;
/** Raised when they come: the feet are worked out again (syncBases()), now marked. */
let stationsVersion = 0;
/** Fetches them (once the layer is shown: pick()), given up after TILESET_TIMEOUT, and tried again RETRY_MS after
 *  a failure. */
function loadStations(): void {
  if (stationKeys || stationsP || Date.now() < stationsRetry) return;
  const url = new URL(typeof __STATION_BUILDINGS__ === 'string' ? __STATION_BUILDINGS__ : 'station-buildings.bin', document.baseURI).href;
  const stop = new AbortController(), timer = setTimeout(() => stop.abort(new Error(`${url}: no answer in ${TILESET_TIMEOUT / 1000} s`)), TILESET_TIMEOUT);
  stationsP = fetch(url, { signal: stop.signal })
    .then((r) => { if (!r.ok) throw new Error(`${url}: ${r.status}`); return r.arrayBuffer(); })
    .then((b) => { stationKeys = new Float64Array(b); stationsVersion++; syncBases(true); map.triggerRepaint(); })
    .catch((e) => {
      stationsRetry = Date.now() + RETRY_MS;
      window.setTimeout(pick, RETRY_MS + 50);
      console.warn('Buildings in 3D: the stations\' buildings:', e);
    })
    .finally(() => { clearTimeout(timer); stationsP = null; });
}
/** A foot's height without the station's mark. */
const unmarked = (base: number) => base > STATION_MARK / 2 ? base - STATION_MARK : base;
/** Whether a building (its key) is one of a station's. */
function isStation(key: number): boolean {
  const k = stationKeys;
  if (!k || !key) return false;
  let lo = 0, hi = k.length - 1;
  while (lo <= hi) {
    const mid = (lo + hi) >> 1;
    if (k[mid] < key) lo = mid + 1; else if (k[mid] > key) hi = mid - 1; else return true;
  }
  return false;
}

// ---- The ground under each building ----
/** Raised when the land drawn may have changed (its tiles came, a new terrain). */
let terrainVersion = 0;
/** Works out the heights the buildings' feet stand at: the lowest ground as the map draws it under each building's
 *  lowest corners (where its foot meets the ground: on a slope its downhill side; footGround()). The ground is the
 *  terrain's mesh as drawn (drawnLand(): flat triangles between corners 13–50 m apart), not the terrain model it is
 *  drawn from: the model, sampled 40 m apart over the cell and taken as plane between, put a foot 3 m under or 6 m over
 *  the drawn ground (1 building in 12 more than 2 m off by the ETH). Where the cell is off the drawn land (off the
 *  screen) that is still what it stands on, asked of the model only where needed: such a point asked of the map
 *  itself took 4 times as long as the rest of the cell; it is worked out again when the land drawn changes
 *  (drawnLandVersion(), when the map is idle). What they were worked out for (Tile.basesFor); null without the
 *  terrain, or when it is `until` (performance.now(), looked at every 16 buildings done) before the cell is done: the next
 *  call goes on where this one stopped (a big cell took 8 ms on a slow phone), on the land as drawn then, and the cell
 *  counts as worked out for the land it began on (on a ride the land drawn changes every few frames: begun again each
 *  time, the cell might never be done), so it is worked out again if that changed. Where the land's tiles have not
 *  come, the map draws 0 m (no land in Switzerland lies there): the cell is `partial`, and worked out again as soon
 *  as more of them come (syncBases()). */
function placeBases(t: Tile, until: number): string | null {
  if (!map.terrain) return null;
  const c = t.cell, land = drawnLand();
  // the cell's metres in Mercator's world (0–1), as the buildings are drawn (place())
  const o = maplibregl.MercatorCoordinate.fromLngLat(c.center, 0), s = o.meterInMercatorCoordinateUnits();
  // off the drawn land: the model, GROUND_STEP apart, each sample asked of the map when first needed
  const hx = mercatorMetres(c.center, [c.east, c.center[1]])[0], hy = mercatorMetres(c.center, [c.center[0], c.north])[1];
  const nx = Math.ceil(2 * hx / GROUND_STEP) + 1, ny = Math.ceil(2 * hy / GROUND_STEP) + 1;
  let g: Float64Array | null = null, partial = false;
  const sample = (i: number, j: number) => {
    const at = j * nx + i;
    if (Number.isNaN(g![at])) {
      g![at] = map.queryTerrainElevation([c.west + (c.east - c.west) * i / (nx - 1), c.south + (c.north - c.south) * j / (ny - 1)]) ?? 0;
    }
    if (!g![at]) partial = true; // (and so taken between with the samples round it)
    return g![at];
  };
  const model = (x: number, y: number) => {
    const u = (x / hx + 1) / 2 * (nx - 1), v = (y / hy + 1) / 2 * (ny - 1);
    if (u < 0 || v < 0 || u > nx - 1 || v > ny - 1) return map.queryTerrainElevation(mercatorLngLat(c.center, x, y)) ?? 0;
    g ??= new Float64Array(nx * ny).fill(NaN);
    const i = Math.min(nx - 2, Math.floor(u)), j = Math.min(ny - 2, Math.floor(v)), fu = u - i, fv = v - j;
    return (sample(i, j) * (1 - fu) + sample(i + 1, j) * fu) * (1 - fv) + (sample(i, j + 1) * (1 - fu) + sample(i + 1, j + 1) * fu) * fv;
  };
  const ground = (x: number, y: number) => {
    const e = land?.(o.x + x * s, o.y - y * s) ?? model(x, y);
    if (!e) partial = true;
    return e;
  };
  // (begun again if the stations' buildings came meanwhile, or long ago: a cell left and come back to)
  const now = performance.now();
  if (t.placing && (!t.placing.key.endsWith(`/${stationsVersion}`) || now - t.placing.begun > PLACING_MS)) t.placing = undefined;
  const at = t.placing ??= { key: basesKey(), begun: now, k: 0, b: 0, low: Infinity, high: -Infinity, partial: false };
  let done = 0;
  for (; at.k < t.lowest.length; at.k++, at.b = 0) {
    const lowest = t.lowest[at.k], bases = t.bases[at.k], keys = t.keys[at.k], n = t.centers[at.k].length / 2;
    for (; at.b < n; at.b++) {
      if (++done % 16 === 0 && performance.now() > until) { at.partial ||= partial; return null; }
      const base = footGround(lowest, at.b, ground);
      bases[at.b] = base + (isStation(keys[at.b]) ? STATION_MARK : 0);
      at.low = Math.min(at.low, base); at.high = Math.max(at.high, base);
      // (its box, for the cells drawn meanwhile, holds what has been written)
      if (t.basesFor) { t.low = Math.min(t.low, base); t.high = Math.max(t.high, base); }
    }
  }
  t.placing = undefined;
  if (at.low > at.high) at.low = at.high = ground(0, 0);
  t.low = at.low; t.high = at.high; t.partial = at.partial || partial;
  return at.key;
}
/** Bases half worked out (Tile.placing): begun for the terrain's and stations' versions `key` at `begun`, done up to part k's
 *  building b, the lowest and highest of them so far, and whether any stood where the land had not come. */
interface Placing { key: string; begun: number; k: number; b: number; low: number; high: number; partial: boolean }
let basesTimer = 0;
/** What the bases are worked out for (Tile.basesFor). */
const basesKey = () => `${terrainVersion}/${stationsVersion}`;
/** A cell whose feet are to be worked out in the next frame: it has none yet, they were worked out before the
 *  stations' buildings came (unmarked: a cell left and come back to, on the move), or they were worked out where the land
 *  had not come, and more of it has come since (on a ride the follow camera glides on, and the map is never idle: they
 *  stood at 0 m, under the land, till the ride stopped). */
const urgent = (t: Tile) => !t.basesFor || !t.basesFor.endsWith(`/${stationsVersion}`)
  || (!!t.partial && !t.basesFor.startsWith(`${terrainVersion}/`));
/** Works out the feet of the cells wanted that have none (not drawn till then), then of those `urgent`, and, with
 *  `all`, of those the land has changed under: in a handler, not while a frame is drawn, and about BASES_MS a call
 *  (an sb2_0 cell's 171 samples of the land take 1.3 ms on a slow phone, and the whole view used to take 22 ms in one
 *  frame). What is left: in the next frame (the urgent ones), or in a moment (the others). (A cell whose land keeps
 *  coming, worked out again and again, does not keep new ones from being drawn.) */
function syncBases(all: boolean) {
  if (!map.terrain) return;
  const t0 = performance.now(), key = basesKey();
  const rank = (t: Tile) => !t.basesFor ? 0 : urgent(t) ? 1 : 2;
  let changed = false, left = false;
  for (const r of all ? [0, 1, 2] : [0, 1]) {
    for (const t of wanted) {
      if (t.state !== 'ready' || t.basesFor === key || rank(t) !== r) continue;
      if (performance.now() - t0 > BASES_MS) { left = true; break; }
      const done = placeBases(t, t0 + BASES_MS);
      if (done === null) { left = true; break; }
      t.basesFor = done; changed = true;
    }
    if (left) break;
  }
  stats.basesMs = Math.max(stats.basesMs, performance.now() - t0);
  if (changed || (left && !all)) map.triggerRepaint();
  if (left && all && !basesTimer) basesTimer = window.setTimeout(() => { basesTimer = 0; syncBases(true); });
}

// ---- The route, for the mask ----
/** The route's segments round the middle of the map (routeSegments()), and what they were worked out for. */
interface RouteSegs { origin: LngLat; data: Float32Array; features: unknown; terrain: number; radius: number }
let routeSegs: RouteSegs | null = null;
interface RouteGpu { vao: WebGLVertexArrayObject; buffer: WebGLBuffer; count: number; origin: LngLat; of: RouteSegs }
let route: RouteGpu | null = null;
/** The route's lines on the ground (its rides and walks there, not under it) within `reach` m of `middle`, as segments
 *  in metres round it, at the land's height (a point every 30 m at least, so it lies on the land as the draped route
 *  does). Only round the middle of the map: a whole journey's (225 km from Zürich to Lausanne) took 130–230 ms in one
 *  frame at a phone's speed, each time a tile of the land came. A height is in metres at its own latitude, which the
 *  map's Mercator scales by 1 / cos(latitude): it is put in the origin's (61 m off at the end of a long trip north or
 *  south, when the origin was the trip's start). */
function routeSegments(middle: LngLat, reach: number): Float32Array {
  const lines = ROUTE_FC.features.filter((f) => f.geometry.type === 'LineString' && (f.properties.kind === 'ride' || f.properties.kind === 'walk') && !f.properties.under)
    .map((f) => f.geometry.coordinates as LngLat[]).filter((l) => l.length >= 2);
  const out: number[] = [], cos0 = Math.cos(middle[1] * Math.PI / 180);
  // (a box in degrees round the middle, a tenth wider: a stretch outside it is passed by before it is measured)
  const dLng = reach * 1.1 / (111320 * cos0), dLat = reach * 1.1 / 110540;
  const w = middle[0] - dLng, e = middle[0] + dLng, so = middle[1] - dLat, no = middle[1] + dLat;
  const at = (p: LngLat) => {
    const [x, y] = mercatorMetres(middle, p);
    return [x, y, (map.queryTerrainElevation(p) ?? 0) * cos0 / Math.cos(p[1] * Math.PI / 180)];
  };
  for (const line of lines) {
    for (let i = 1; i < line.length; i++) {
      const q = line[i - 1], p = line[i];
      if ((q[0] < w && p[0] < w) || (q[0] > e && p[0] > e) || (q[1] < so && p[1] < so) || (q[1] > no && p[1] > no)) continue;
      const [x0, y0] = mercatorMetres(middle, q), [x1, y1] = mercatorMetres(middle, p);
      // (a stretch that does not come within reach is passed by: the nearest of its points to the middle)
      const dx = x1 - x0, dy = y1 - y0, len2 = dx * dx + dy * dy;
      const f = len2 ? Math.min(1, Math.max(0, -(x0 * dx + y0 * dy) / len2)) : 0;
      if (Math.hypot(x0 + dx * f, y0 + dy * f) > reach) continue;
      const n = Math.max(1, Math.ceil(Math.sqrt(len2) / 30));
      let prev: number[] | null = null;
      for (let k = 1; k <= n; k++) {
        // (and of a long one, the pieces within reach)
        if (Math.hypot(x0 + dx * (k - 0.5) / n, y0 + dy * (k - 0.5) / n) > reach + 30) { prev = null; continue; }
        prev ??= at([q[0] + (p[0] - q[0]) * (k - 1) / n, q[1] + (p[1] - q[1]) * (k - 1) / n]);
        const b = at([q[0] + (p[0] - q[0]) * k / n, q[1] + (p[1] - q[1]) * k / n]);
        out.push(...prev, ...b);
        prev = b;
      }
    }
  }
  return new Float32Array(out);
}
/** The route's segments for where the map is: worked out again (off the frame) when the route or the land has
 *  changed, the middle of the map has moved a third of the radius, or the radius has grown. */
function syncRoute(at: LngLat, r: number) {
  const s = routeSegs;
  if (s && s.features === ROUTE_FC.features && s.terrain === terrainVersion && r <= s.radius * 1.1 && distM(s.origin, at) < Math.min(r, s.radius) / 3) return;
  const t0 = performance.now();
  routeSegs = { origin: at, data: routeSegments(at, r * ROUTE_REACH), features: ROUTE_FC.features, terrain: terrainVersion, radius: r };
  stats.routeMs = Math.max(stats.routeMs, performance.now() - t0);
}
let routeTimer = 0;
/** A new route, seen by a frame: its segments worked out in a moment, then drawn. */
function routeSoon() {
  if (routeTimer) return;
  routeTimer = window.setTimeout(() => {
    routeTimer = 0;
    const c = map.getCenter();
    syncRoute([c.lng, c.lat], radius());
    map.triggerRepaint();
  });
}

// ---- Drawing ----
const VS = `#version 300 es
precision highp float;
uniform mat4 u_matrix;      // the cell's metres → clip space
uniform vec4 u_base[${PART_BUILDINGS / 4}]; // each building's foot: the height (m) it stands at, 4 a vec4
uniform float u_lift;       // how far the buildings have risen (0–1)
uniform float u_skirt;      // how far the foot of a wall is sunk (m)
layout(location = 0) in vec4 a_pos; // x, y, z (dm), the building (+ ${FOOT} at the foot of a wall)
out vec3 v_pos;
out float v_h;
flat out float v_station;
void main() {
  bool foot = a_pos.w >= ${FOOT}.0;
  int b = int(a_pos.w + 0.5) - (foot ? ${FOOT} : 0);
  float base = u_base[b >> 2][b & 3];
  // a station's building: its foot raised by ${STATION_MARK} m (STATION_MARK)
  v_station = base > ${STATION_MARK / 2}.0 ? 1.0 : 0.0;
  base -= v_station * ${STATION_MARK}.0;
  float h = a_pos.z * 0.1 * u_lift;
  // the foot of a wall: at the building's foot, sunk into the ground (whatever its own height: FOOT)
  v_pos = vec3(a_pos.xy * 0.1, foot ? base - u_skirt : base + h);
  v_h = foot ? -u_skirt : h;
  gl_Position = u_matrix * vec4(v_pos, 1.0);
}`;
/** How a surface is lit, shared with the bridges (bridge-layer.ts) so the two look the same: `shade(pos, h)`, the colour
 *  at `pos` (m, the layer's frame: x east, y north, z up), `h` m over its foot. */
export const LIT = `
uniform vec3 u_eye;         // the camera, in the same metres
uniform vec3 u_wall;
uniform vec3 u_roof;
const vec3 LIGHT = vec3(-0.4472, 0.5367, 0.7155); // from the north-west, above
vec3 shade(vec3 pos, float h) {
  // the face's own normal, from how the surface runs across the screen, turned to the camera (one seen edge-on has
  // no area there: up, not NaN)
  vec3 d = cross(dFdx(pos), dFdy(pos));
  float l = length(d);
  vec3 n = l > 1e-10 ? d / l : vec3(0.0, 0.0, 1.0);
  if (dot(n, u_eye - pos) < 0.0) n = -n;
  float lit = max(dot(n, LIGHT), 0.0);
  vec3 c = n.z > 0.5 ? u_roof * (0.88 + 0.16 * lit) : u_wall * (0.74 + 0.34 * lit);
  return c * mix(0.84, 1.0, smoothstep(0.0, 7.0, h));
}`;
const FS = `#version 300 es
precision highp float;
${LIT}
uniform vec3 u_ground;      // the map's colour, which the far ones fade into
uniform vec2 u_middle;      // the map's middle, in the cell's metres
uniform float u_radius;
uniform sampler2D u_mask;   // the route, drawn in screen space
uniform vec2 u_screen;
uniform float u_see;        // how much of a building over the route is left out
uniform float u_station;    // a station's building's colour, as much as the others' (darker or lighter)
in vec3 v_pos;
in float v_h;
flat in float v_station;
out vec4 fragColor;
// a 4 × 4 ordered pattern (0–1): which pixels are left out first
float bayer(ivec2 p) {
  int i = (p.x & 3) + (p.y & 3) * 4;
  int[16] m = int[16](0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5);
  return (float(m[i]) + 0.5) / 16.0;
}
void main() {
#ifdef SEE_THROUGH
  if (texture(u_mask, gl_FragCoord.xy / u_screen).r * u_see > bayer(ivec2(gl_FragCoord.xy))) discard;
#endif
  vec3 c = shade(v_pos, v_h) * mix(1.0, u_station, v_station);
  float far = smoothstep(0.5, 1.0, length(v_pos.xy - u_middle) / u_radius);
  fragColor = vec4(mix(c, u_ground, 0.65 * far), 1.0);
}`;
// The route's mask: its segments as bands of constant screen width, drawn before the frame (prerender)
const MASK_VS = `#version 300 es
precision highp float;
uniform mat4 u_matrix;
uniform vec2 u_half;        // half the mask (px)
uniform float u_width;      // px
uniform float u_near;
layout(location = 0) in vec2 a_corner; // x: 0 at a, 1 at b; y: −1 / +1 across
layout(location = 1) in vec3 a_a;
layout(location = 2) in vec3 a_b;
out float v_across;
void main() {
  vec4 ca = u_matrix * vec4(a_a, 1.0), cb = u_matrix * vec4(a_b, 1.0);
  if (ca.w < u_near && cb.w < u_near) { gl_Position = vec4(2.0, 2.0, 2.0, 1.0); return; }
  if (ca.w < u_near) ca = mix(ca, cb, (u_near - ca.w) / (cb.w - ca.w));
  if (cb.w < u_near) cb = mix(cb, ca, (u_near - cb.w) / (ca.w - cb.w));
  vec2 sa = ca.xy / ca.w * u_half, sb = cb.xy / cb.w * u_half;
  vec2 d = sb - sa;
  vec2 dir = length(d) > 1e-4 ? normalize(d) : vec2(1.0, 0.0);
  vec2 normal = vec2(-dir.y, dir.x);
  bool atA = a_corner.x < 0.5;
  vec4 c = atA ? ca : cb;
  // as wide as u_width, and as long again at each end (the joins round off)
  vec2 off = normal * a_corner.y * u_width * 0.5 + dir * (atA ? -1.0 : 1.0) * u_width * 0.5;
  gl_Position = vec4(c.xy + off / u_half * c.w, 0.0, c.w);
  v_across = a_corner.y;
}`;
const MASK_FS = `#version 300 es
precision mediump float;
in float v_across;
out vec4 fragColor;
void main() { fragColor = vec4(1.0 - smoothstep(0.6, 1.0, abs(v_across))); }`;

export type Program = { p: WebGLProgram; u: Record<string, WebGLUniformLocation | null> };
let gl: WebGL2RenderingContext | null = null;
/** The buildings' program, and the one for those the route crosses on the screen: only that one may leave a pixel
 *  out (discard), which keeps a phone's GPU from testing depth before it shades (early-Z: Mali, Adreno). */
let prog: Program | null = null, seeProg: Program | null = null, maskProg: Program | null = null;
const UNIFORMS = ['u_matrix', 'u_base', 'u_lift', 'u_skirt', 'u_eye', 'u_wall', 'u_roof', 'u_ground', 'u_middle', 'u_radius', 'u_mask', 'u_screen', 'u_see', 'u_station'];
let corners: WebGLBuffer | null = null;
let mask: { fbo: WebGLFramebuffer; tex: WebGLTexture; w: number; h: number } | null = null;
/** The cells this frame draws, the nearest first (worked out before it: prepare()), and whether the route was drawn
 *  into the mask for it. */
let frame: Tile[] = [];
let masked = false;
let sinceUpload = false;

export function program(g: WebGL2RenderingContext, vs: string, fs: string, uniforms: string[]): Program {
  const p = g.createProgram()!;
  let built = false;
  try {
    for (const [type, src] of [[g.VERTEX_SHADER, vs], [g.FRAGMENT_SHADER, fs]] as const) {
      const s = g.createShader(type)!;
      g.attachShader(p, s); // (first: one that does not build is deleted with the others)
      g.shaderSource(s, src);
      g.compileShader(s);
      if (!g.getShaderParameter(s, g.COMPILE_STATUS)) throw new Error(g.getShaderInfoLog(s) || 'shader');
    }
    g.linkProgram(p);
    if (!g.getProgramParameter(p, g.LINK_STATUS)) throw new Error(g.getProgramInfoLog(p) || 'program');
    built = true;
  } finally {
    for (const s of g.getAttachedShaders(p) ?? []) { g.detachShader(p, s); g.deleteShader(s); } // (the program keeps what it needs)
    if (!built) g.deleteProgram(p);
  }
  return { p, u: Object.fromEntries(uniforms.map((n) => [n, g.getUniformLocation(p, n)])) };
}

function upload(g: WebGL2RenderingContext, t: Tile) {
  const gpu: Gpu = { vaos: [], buffers: [], counts: [] };
  for (const part of t.data!.parts) {
    const vao = g.createVertexArray()!;
    g.bindVertexArray(vao);
    const vb = g.createBuffer()!, ib = g.createBuffer()!;
    g.bindBuffer(g.ARRAY_BUFFER, vb);
    g.bufferData(g.ARRAY_BUFFER, part.positions, g.STATIC_DRAW);
    g.enableVertexAttribArray(0);
    g.vertexAttribPointer(0, 4, g.SHORT, false, 8, 0);
    g.bindBuffer(g.ELEMENT_ARRAY_BUFFER, ib);
    g.bufferData(g.ELEMENT_ARRAY_BUFFER, part.indices, g.STATIC_DRAW);
    gpu.vaos.push(vao); gpu.buffers.push(vb, ib); gpu.counts.push(part.indices.length);
  }
  g.bindVertexArray(null);
  t.gpu = gpu;
  t.data = undefined; // (only its buildings' middles are kept: the bases)
}

/** The mask the route is drawn into: half the screen's size (the see-through is soft anyway), one byte a pixel. */
function maskBuffer(g: WebGL2RenderingContext) {
  const w = Math.ceil(g.drawingBufferWidth / 2), h = Math.ceil(g.drawingBufferHeight / 2);
  if (mask && mask.w === w && mask.h === h) return mask;
  if (mask) { g.deleteFramebuffer(mask.fbo); g.deleteTexture(mask.tex); }
  const tex = g.createTexture()!;
  g.bindTexture(g.TEXTURE_2D, tex);
  g.texImage2D(g.TEXTURE_2D, 0, g.R8, w, h, 0, g.RED, g.UNSIGNED_BYTE, null);
  for (const [k, v] of [[g.TEXTURE_MIN_FILTER, g.LINEAR], [g.TEXTURE_MAG_FILTER, g.LINEAR], [g.TEXTURE_WRAP_S, g.CLAMP_TO_EDGE], [g.TEXTURE_WRAP_T, g.CLAMP_TO_EDGE]]) g.texParameteri(g.TEXTURE_2D, k, v);
  const fbo = g.createFramebuffer()!;
  g.bindFramebuffer(g.FRAMEBUFFER, fbo);
  g.framebufferTexture2D(g.FRAMEBUFFER, g.COLOR_ATTACHMENT0, g.TEXTURE_2D, tex, 0);
  mask = { fbo, tex, w, h };
  return mask;
}

/** o = a × b, 4×4 column-major, in double precision (as xray-layer.ts). */
export function mul(o: Float32Array, a: ArrayLike<number>, b: ArrayLike<number>) {
  for (let c = 0; c < 4; c++) for (let r = 0; r < 4; r++) o[c * 4 + r] = a[r] * b[c * 4] + a[4 + r] * b[c * 4 + 1] + a[8 + r] * b[c * 4 + 2] + a[12 + r] * b[c * 4 + 3];
}
const local = new Float64Array(16), matrix = new Float32Array(16);
/** The matrix from metres round `origin` (x east, y north, z up from the sea) to clip space. */
function place(main: ArrayLike<number>, origin: LngLat): void {
  const at = maplibregl.MercatorCoordinate.fromLngLat(origin, 0), s = at.meterInMercatorCoordinateUnits();
  local.fill(0);
  local[0] = s; local[5] = -s; local[10] = s; local[12] = at.x; local[13] = at.y; local[14] = at.z; local[15] = 1;
  mul(matrix, main, local);
}
/** Where a box (metres round the cell's middle) is on the screen, in clip space: `screen` its box there (the whole
 *  screen if it reaches behind the camera). False if it is not on the screen (all of it behind the camera too). */
function seen(m: Float32Array, x0: number, y0: number, z0: number, x1: number, y1: number, z1: number, screen: Float64Array): boolean {
  let left = 0, right = 0, below = 0, above = 0, behind = 0;
  screen[0] = screen[1] = Infinity; screen[2] = screen[3] = -Infinity;
  for (let i = 0; i < 8; i++) {
    const x = i & 1 ? x1 : x0, y = i & 2 ? y1 : y0, z = i & 4 ? z1 : z0;
    const w = m[3] * x + m[7] * y + m[11] * z + m[15];
    if (w <= 0) { behind++; continue; }
    const cx = (m[0] * x + m[4] * y + m[8] * z + m[12]) / w, cy = (m[1] * x + m[5] * y + m[9] * z + m[13]) / w;
    if (cx < -1) left++; else if (cx > 1) right++;
    if (cy < -1) below++; else if (cy > 1) above++;
    screen[0] = Math.min(screen[0], cx); screen[1] = Math.min(screen[1], cy); screen[2] = Math.max(screen[2], cx); screen[3] = Math.max(screen[3], cy);
  }
  if (behind === 8) return false;
  if (behind) { screen[0] = screen[1] = -1; screen[2] = screen[3] = 1; return true; }
  return left < 8 && right < 8 && below < 8 && above < 8;
}

/** The colours by theme: walls, roofs, and the ground the far ones fade into (the base map's, r, g, b 0–1); the
 *  stations' buildings as much as those colours: a darker grey on the light map, a lighter one on the dark map. */
export const LOOKS = {
  light: { wall: [0.925, 0.918, 0.905], roof: [0.83, 0.815, 0.795], ground: [0.95, 0.945, 0.93], station: 0.84 },
  dark: { wall: [0.25, 0.275, 0.335], roof: [0.17, 0.185, 0.225], ground: [0.12, 0.13, 0.16], station: 1.5 },
} as const;

/** The cells' buffers freed, or gone with the context: a cell keeps no copy once it is on the GPU, so each is fetched
 *  again (from the service worker's cache) and decoded anew. */
function gpuGone() {
  for (const t of tiles.values()) {
    free(t);
    if (t.state === 'ready' && !t.data) t.state = 'waiting';
  }
}
/** The layer's own GL objects let go: its programs, the mask, the route and the corners. Deleted only from a context
 *  that has not been lost (`g`): one lost took them with it, and the same context comes back restored, where they no
 *  longer are (the mask kept for the same size, and the route for the same segments, were drawn into and read from
 *  for every frame after). */
function releaseOwn(g: WebGL2RenderingContext | null) {
  if (g && !g.isContextLost()) {
    for (const p of [prog, seeProg, maskProg]) if (p) g.deleteProgram(p.p);
    if (mask) { g.deleteFramebuffer(mask.fbo); g.deleteTexture(mask.tex); }
    if (route) { g.deleteVertexArray(route.vao); g.deleteBuffer(route.buffer); }
    if (corners) g.deleteBuffer(corners);
  }
  prog = seeProg = maskProg = null; mask = null; route = null; corners = null;
  frame = [];
  masked = false;
}
/** Builds the layer's programs and the corners for the mask, if they are not there; false if they cannot be now (the
 *  context lost: tried again in a frame, once it is back; or the shaders did not build: the buildings stop). */
function setup(g: WebGL2RenderingContext): boolean {
  if (prog) return true;
  if (broken || g.isContextLost()) return false;
  try {
    prog = program(g, VS, FS, UNIFORMS);
    seeProg = program(g, VS, FS.replace('\n', '\n#define SEE_THROUGH\n'), UNIFORMS);
    maskProg = program(g, MASK_VS, MASK_FS, ['u_matrix', 'u_half', 'u_width', 'u_near']);
  } catch (e) {
    releaseOwn(g);
    // (lost while they were built: getShaderParameter() then says no. Built again once it is back)
    if (g.isContextLost()) return false;
    // (a GPU whose driver does not build them: nothing is fetched for what could not be drawn. Not in a frame: the
    // layer is taken out of the style)
    broken = `the shader: ${String(e)}`;
    setTimeout(() => giveUp(broken!));
    return false;
  }
  corners = g.createBuffer();
  g.bindBuffer(g.ARRAY_BUFFER, corners);
  g.bufferData(g.ARRAY_BUFFER, new Float32Array([0, -1, 0, 1, 1, -1, 1, 1]), g.STATIC_DRAW);
  return true;
}

const layer: maplibregl.CustomLayerInterface = {
  id: LAYER,
  type: 'custom',
  renderingMode: '3d',
  onAdd(_map, g) {
    if (gl === g && !g.isContextLost()) releaseOwn(g); // (the same context again, a style rebuilt without onRemove: the cells stay)
    else { gpuGone(); releaseOwn(gl); }
    gl = g;
    setup(g);
    // the cells for the view picked again: after a lost context the layer comes back on a new style (MapLibre does
    // not keep custom layers), and those picked meanwhile were picked for a map that drew nothing
    setTimeout(pick);
  },
  // (also as the context is lost: Android takes it from a page in the background)
  onRemove() {
    gpuGone();
    releaseOwn(gl);
    gl = null;
  },
  // the cells of the frame, and the route into the mask, before the frame: switching to another framebuffer in the
  // middle of a frame costs a phone's GPU a copy of the whole screen
  prerender(g, args) {
    const t0 = performance.now();
    try { if (setup(g)) prepare(g, args); else frame = []; } finally { stats.maskMs += performance.now() - t0; }
  },
  render(g, args) {
    const t0 = performance.now();
    try { draw(g); } finally { stats.renderMs += performance.now() - t0; stats.frames++; }
  },
};

/** How far the buildings (or what rises `from` another zoom: the bridges) have risen with the tilt and the zoom (0–1). */
export const risen = (from = MIN_ZOOM) => ramp(map.getPitch(), FLAT, RISEN) * ramp(map.getZoom(), from - 0.5, from + 0.5);
const screenBox = new Float64Array(4);
/** Before the frame (prerender): the cells uploaded as they come (a few at a time), those the frame draws (on the
 *  screen, the nearest first, up to MAX_TRIANGLES), and the route into the mask if it crosses any of them. */
function prepare(g: WebGL2RenderingContext, args: maplibregl.CustomRenderMethodInput) {
  frame = [];
  masked = false;
  stats.crossed = 0;
  if (!prog || transitView || !wanted.length || !map.terrain) return;
  const now = performance.now();
  let budget = UPLOAD_BYTES, refetch = false;
  for (const t of wanted) {
    if (t.state !== 'ready' || t.gpu) continue;
    if (!t.data) { t.state = 'waiting'; refetch = true; continue; } // (its buffers went with a context: fetched again)
    // (those left for the next frame ask for it: one uploaded off the screen does not rise, and did not)
    if (budget <= 0) { map.triggerRepaint(); break; }
    budget -= t.bytes;
    upload(g, t);
    t.born = now;
  }
  if (refetch) setTimeout(pump); // (not in the frame)
  const lift = risen();
  if (lift < 0.01) return;
  const c = map.getCenter(), middle: LngLat = [c.lng, c.lat], r = radius(), main = args.defaultProjectionData.mainMatrix;
  let triangles = 0;
  for (const t of wanted) {
    if (!t.gpu || !t.basesFor) continue;
    place(main, t.cell.center);
    const half = t.cell.size / 2 + 30;
    if (!seen(matrix, -half, -half, t.low - SKIRT, half, half, t.high + t.top, screenBox)) continue;
    // sunk towards the edge of what is loaded (by its box: the one under the middle of the map stands, however big)
    const sink = 1 - ramp(boxDistance(t.cell, middle), r * 0.85, r * 1.1);
    if (sink < 0.01) continue;
    // (counted once it is known to be drawn: one off the screen takes no others' place)
    if (triangles + t.triangles > MAX_TRIANGLES) break;
    triangles += t.triangles;
    const rise = Math.min(1, (now - t.born) / RISE_MS);
    (t.m ??= new Float32Array(16)).set(matrix);
    t.lift = lift * sink * ease(rise);
    t.crossed = false;
    (t.box ??= new Float64Array(4)).set(screenBox);
    frame.push(t);
  }
  stats.triangles = triangles;
  if (frame.length) drawMask(g, args);
}
/** Marks the frame's cells whose box on the screen the route's band crosses; whether any does. */
function crossings(main: ArrayLike<number>, near: number): boolean {
  if (!route || !routeSegs) return false;
  place(main, route.origin);
  const d = routeSegs.data, m = matrix, pr = map.getPixelRatio();
  // (the band's width, and as much again for its ends, in clip space)
  const padX = 2 * MASK_WIDTH * pr / gl!.drawingBufferWidth, padY = 2 * MASK_WIDTH * pr / gl!.drawingBufferHeight;
  let any = false, left = frame.length;
  for (let i = 0; i < d.length && left; i += 6) {
    let ax = m[0] * d[i] + m[4] * d[i + 1] + m[8] * d[i + 2] + m[12], ay = m[1] * d[i] + m[5] * d[i + 1] + m[9] * d[i + 2] + m[13], aw = m[3] * d[i] + m[7] * d[i + 1] + m[11] * d[i + 2] + m[15];
    let bx = m[0] * d[i + 3] + m[4] * d[i + 4] + m[8] * d[i + 5] + m[12], by = m[1] * d[i + 3] + m[5] * d[i + 4] + m[9] * d[i + 5] + m[13], bw = m[3] * d[i + 3] + m[7] * d[i + 4] + m[11] * d[i + 5] + m[15];
    if (aw < near && bw < near) continue;
    // (cut where it passes the camera, as the mask's shader does)
    if (aw < near) { const f = (near - aw) / (bw - aw); ax += (bx - ax) * f; ay += (by - ay) * f; aw = near; }
    if (bw < near) { const f = (near - bw) / (aw - bw); bx += (ax - bx) * f; by += (ay - by) * f; bw = near; }
    const sax = ax / aw, say = ay / aw, sbx = bx / bw, sby = by / bw;
    const x0 = Math.min(sax, sbx) - padX, x1 = Math.max(sax, sbx) + padX, y0 = Math.min(say, sby) - padY, y1 = Math.max(say, sby) + padY;
    if (x1 < -1 || x0 > 1 || y1 < -1 || y0 > 1) continue;
    for (const t of frame) {
      const b = t.box!;
      if (t.crossed || x1 < b[0] || x0 > b[2] || y1 < b[1] || y0 > b[3]) continue;
      t.crossed = any = true;
      left--;
    }
  }
  return any;
}
/** The route into the mask (prerender), if it crosses one of the frame's cells on the screen. */
function drawMask(g: WebGL2RenderingContext, args: maplibregl.CustomRenderMethodInput) {
  if (!maskProg || map.getPitch() <= FLAT) return;
  // (worked out off the frame: pick(), or in a moment for a new route)
  if (!routeSegs || routeSegs.features !== ROUTE_FC.features) { routeSoon(); return; }
  if (route?.of !== routeSegs) {
    if (route) { g.deleteVertexArray(route.vao); g.deleteBuffer(route.buffer); route = null; }
    const segs = routeSegs;
    if (segs.data.length) {
      const vao = g.createVertexArray()!, buffer = g.createBuffer()!;
      g.bindVertexArray(vao);
      g.bindBuffer(g.ARRAY_BUFFER, corners);
      g.enableVertexAttribArray(0);
      g.vertexAttribPointer(0, 2, g.FLOAT, false, 0, 0);
      g.bindBuffer(g.ARRAY_BUFFER, buffer);
      g.bufferData(g.ARRAY_BUFFER, segs.data, g.STATIC_DRAW);
      for (const [loc, offset] of [[1, 0], [2, 12]]) {
        g.enableVertexAttribArray(loc);
        g.vertexAttribPointer(loc, 3, g.FLOAT, false, 24, offset);
        g.vertexAttribDivisor(loc, 1);
      }
      g.bindVertexArray(null);
      route = { vao, buffer, count: segs.data.length / 6, origin: segs.origin, of: segs };
    }
  }
  if (!route || !crossings(args.defaultProjectionData.mainMatrix, args.nearZ)) return;
  const buf = maskBuffer(g);
  g.bindFramebuffer(g.FRAMEBUFFER, buf.fbo);
  g.viewport(0, 0, buf.w, buf.h);
  g.disable(g.DEPTH_TEST); g.disable(g.STENCIL_TEST); g.disable(g.CULL_FACE); g.disable(g.SCISSOR_TEST);
  g.colorMask(true, true, true, true);
  g.clearColor(0, 0, 0, 0);
  g.clear(g.COLOR_BUFFER_BIT);
  g.enable(g.BLEND);
  g.blendEquation(g.MAX);
  g.useProgram(maskProg.p);
  place(args.defaultProjectionData.mainMatrix, route.origin);
  g.uniformMatrix4fv(maskProg.u.u_matrix, false, matrix);
  g.uniform2f(maskProg.u.u_half, buf.w / 2, buf.h / 2);
  g.uniform1f(maskProg.u.u_width, MASK_WIDTH * map.getPixelRatio() / 2);
  g.uniform1f(maskProg.u.u_near, args.nearZ);
  g.bindVertexArray(route.vao);
  g.drawArraysInstanced(g.TRIANGLE_STRIP, 0, 4, route.count);
  g.bindVertexArray(null);
  g.blendEquation(g.FUNC_ADD);
  masked = true;
}

/** The buildings (render): the frame's cells, those the route crosses with the see-through, after the others. */
function draw(g: WebGL2RenderingContext) {
  if (!prog || !seeProg || !frame.length) return;
  const now = performance.now(), look = LOOKS[currentTheme()], bg = look.ground;
  const c = map.getCenter(), middle: LngLat = [c.lng, c.lat], r = radius(), cam = eye();
  g.enable(g.DEPTH_TEST); // (MapLibre's depth range and function for 3D layers, set before this)
  g.depthMask(true);
  g.disable(g.BLEND);
  g.disable(g.CULL_FACE);
  g.disable(g.STENCIL_TEST);
  let rising = false, crossed = 0;
  for (const see of [false, true]) {
    const p = see ? seeProg : prog;
    if (see && !(masked && mask)) break;
    g.useProgram(p.p);
    g.uniform1f(p.u.u_skirt, SKIRT);
    g.uniform3fv(p.u.u_wall, look.wall);
    g.uniform3fv(p.u.u_roof, look.roof);
    g.uniform1f(p.u.u_station, look.station);
    g.uniform3f(p.u.u_ground, bg[0], bg[1], bg[2]);
    g.uniform1f(p.u.u_radius, r);
    if (see) {
      g.uniform1f(p.u.u_see, SEE_THROUGH);
      g.uniform2f(p.u.u_screen, g.drawingBufferWidth, g.drawingBufferHeight);
      g.activeTexture(g.TEXTURE0);
      g.bindTexture(g.TEXTURE_2D, mask!.tex);
      g.uniform1i(p.u.u_mask, 0);
    }
    for (const t of frame) {
      if ((masked && !!t.crossed) !== see) continue;
      if (see) crossed++;
      if (now - t.born < RISE_MS) rising = true;
      const [mx, my] = mercatorMetres(t.cell.center, middle);
      g.uniformMatrix4fv(p.u.u_matrix, false, t.m!);
      g.uniform1f(p.u.u_lift, t.lift!);
      g.uniform2f(p.u.u_middle, mx, my);
      g.uniform3f(p.u.u_eye, mx + cam.east, my + cam.north, cam.up);
      for (let k = 0; k < t.gpu!.vaos.length; k++) {
        g.uniform4fv(p.u.u_base, t.bases[k]);
        g.bindVertexArray(t.gpu!.vaos[k]);
        g.drawElements(g.TRIANGLES, t.gpu!.counts[k], g.UNSIGNED_SHORT, 0);
      }
    }
  }
  g.bindVertexArray(null);
  stats.crossed = crossed;
  if (masked) stats.maskFrames++;
  if (rising || sinceUpload) { sinceUpload = false; map.triggerRepaint(); }
}

/** What the last frame drew, and what is loaded: for the measurements (tools/perf/buildings.mjs), on a local build as
 *  window.buildings3d. */
export const stats = {
  triangles: 0,
  /** Time spent on the page's thread (ms, summed): drawing, before it (the cells' upload and choice, the route's
   *  mask), picking the cells; frames drawn. */
  renderMs: 0, maskMs: 0, pickMs: 0, frames: 0,
  /** The longest call (ms) working out the buildings' feet, and the route's segments. */
  basesMs: 0, routeMs: 0,
  /** The cells the last frame drew see-through (the route crosses them on the screen), and the frames that drew the
   *  route into the mask. */
  crossed: 0, maskFrames: 0,
  /** Set: a ride is followed (true) or not (false) whatever the follow camera does, as the measurements emulate one. */
  ride: null as boolean | null,
  cells: () => wanted.length,
  /** Whether the worker is running, the cells it is fetching, and why the buildings stopped for the visit (null). */
  worker: () => !!worker,
  loading: () => loading,
  broken: () => broken,
  settled: () => wanted.every((t) => t.state === 'none' || t.state === 'failed' || (t.gpu && t.basesFor)),
  ready: () => wanted.filter((t) => t.gpu).length,
  /** The cells round the middle of the map left out of the view as empty. */
  empty: () => emptyInView,
  /** The drawn cells' buildings: each one's lowest corner where the land is lowest (its downhill one) and middle (lng,
   *  lat), and the height its foot is put at, to compare with the land there. */
  feet: () => wanted.filter((t) => t.gpu && t.basesFor).map((t) => ({
    box: [t.cell.west, t.cell.south, t.cell.east, t.cell.north], dataset: t.cell.dataset,
    lowest: t.lowest.flatMap((l) => Array.from({ length: l.length / (FOOT_POINTS * 2) }, (_, b) => {
      let best: LngLat | null = null, low = Infinity;
      footGround(l, b, (x, y) => {
        const p = mercatorLngLat(t.cell.center, x, y), e = map.queryTerrainElevation(p) ?? 0;
        if (e < low) { low = e; best = p; }
        return e;
      });
      return best!;
    })),
    middles: t.centers.flatMap((l) => Array.from({ length: l.length / 2 }, (_, b) => mercatorLngLat(t.cell.center, l[b * 2], l[b * 2 + 1]))),
    bases: t.bases.flatMap((l, k) => Array.from(l.subarray(0, t.centers[k].length / 2), unmarked)),
    /** Which of them are a station's. */
    stations: t.bases.flatMap((l, k) => Array.from(l.subarray(0, t.centers[k].length / 2), (b) => b > STATION_MARK / 2)),
  })),
  /** The cells of the view and those drawn, by dataset. */
  datasets: () => wanted.reduce<Record<string, { cells: number; drawn: number }>>((n, t) => {
    const d = n[t.cell.dataset] ??= { cells: 0, drawn: 0 };
    d.cells++;
    if (t.gpu) d.drawn++;
    return n;
  }, {}),
  gpuBytes: () => [...tiles.values()].reduce((s, t) => s + (t.gpu ? t.bytes : 0), 0),
  /** The cells of the view by what they are doing ("ready+gpu": drawn). */
  states: () => wanted.reduce<Record<string, number>>((n, t) => {
    const k = t.state + (t.gpu ? '+gpu' : '') + (t.state === 'ready' && !t.basesFor ? '-bases' : '');
    n[k] = (n[k] ?? 0) + 1;
    return n;
  }, {}),
};
if (CHECK_STYLES) (window as unknown as { buildings3d?: typeof stats }).buildings3d = stats;

/** The layer is in the frames only while it has something to draw: MapLibre sets up and resets the GL state for a
 *  custom layer every frame, even when it draws nothing (as xray-layer.ts). */
function syncShown() {
  try {
    if (!map.getLayer(LAYER)) return;
    const visibility = wanted.length && map.getPitch() > FLAT ? 'visible' : 'none';
    if ((map.getLayoutProperty(LAYER, 'visibility') ?? 'visible') !== visibility) map.setLayoutProperty(LAYER, 'visibility', visibility, { validate: false });
  } catch (e) { /* the style is still on its way: its 'styledata' comes */ }
}

/** The layer just under the journey's x-ray (its walk and tunnels are seen over the buildings: they are drawn without
 *  depth), over the map and the route's lines, under the names. */
function addLayer() {
  try {
    if (!map.getSource('route')) return;
    const order = map.getLayersOrder();
    const before = map.getLayer(XRAY_LAYER) ? XRAY_LAYER : overDraped(LAYER, 'bridges'); // (bridge-layer.ts goes just under this)
    if (!map.getLayer(LAYER)) map.addLayer(layer, before);
    else if (before && order[order.indexOf(before) - 1] !== LAYER) map.moveLayer(LAYER, before);
    syncShown();
  } catch (e) { /* the style is still on its way: its 'styledata' comes */ }
}

/** Puts the layer on the map (and on every new style), and picks the cells as the map moves. */
export function start() {
  map.on('styledata', addLayer);
  addLayer();
  // the cells picked at most every PICK_MS while the map moves, and where it comes to rest
  let last = 0, timer = 0;
  const schedule = () => {
    const wait = last + PICK_MS - Date.now();
    clearTimeout(timer);
    if (wait <= 0) { last = Date.now(); pick(); } else timer = window.setTimeout(() => { last = Date.now(); pick(); }, wait);
  };
  map.on('move', schedule);
  map.on('moveend', schedule);
  map.on('pitch', syncShown);
  // the land drawn changes as its tiles come: the buildings' feet follow, and the cells are picked again (picked
  // before the land was there, as after a lost context, the nearest were found off the screen)
  map.on('sourcedata', (e) => { if (e.sourceId === 'terrain-dem' && e.tile) { terrainVersion++; schedule(); } });
  map.on('terrain', () => { terrainVersion++; schedule(); });
  map.on('idle', () => syncBases(true));
  // (and as other tiles of it are drawn, or its grid is made finer or coarser: the drawn land changes shape)
  let land = 0;
  map.on('render', () => {
    if (!wanted.length) return;
    const v = drawnLandVersion();
    if (v !== land) { land = v; terrainVersion++; }
    if (wanted.some((t) => t.state === 'ready' && urgent(t))) syncBases(false);
  });
  SETTINGS.onChange((patch) => { if ('buildings3d' in patch) { pick(); map.triggerRepaint(); } });
  document.addEventListener('visibilitychange', () => { if (!document.hidden) pick(); });
  pick();
}
