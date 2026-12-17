// WebGL2 custom layer streaming swissBUILDINGS3D 3.0 cells with route see-through mask (docs/map-terrain.md)
import * as maplibregl from 'maplibre-gl';
import { CHECK_STYLES, map } from './map.ts';
import { drawnLand, drawnLandVersion, overDraped, ramp } from './terrain.ts';
import { ROUTE_FC } from './journey-map.ts';
import { followCamOn } from './follow-cam.ts';
import { tripHere } from './tracking.ts';
import { currentTheme } from '../theme.ts';
import { SETTINGS } from '../settings.ts';
import { distM, metresPerPixel, type LngLat } from '../geo.ts';
import {
  BUILDINGS_BASE, EmptyCells, FOOT, FOOT_POINTS, PART_BUILDINGS, behindEye, boxDistance, cellsAround, cellsUnder,
  datasetOf, datasetTilesets, footGround, mercatorLngLat, mercatorMetres, pickCells, tileBytes,
  type BuildingTile, type Cell, type Dataset,
} from '../building-tiles.ts';
import type { BuildingsAbort, BuildingsAnswer, BuildingsAsk, BuildingsDecoderAsk } from './buildings-worker.ts';

declare const __BUILDINGS_WORKER__: string | undefined;
declare const __DRACO_JS__: string | undefined;
declare const __DRACO_WASM__: string | undefined;
declare const __STATION_BUILDINGS__: string | undefined;

export const LAYER = 'buildings', RISE_MS = 450, STATION_MARK = 1e5;
export const ease = (t: number) => t * t * (3 - 2 * t);

const XRAY_LAYER = 'xray', MIN_ZOOM = 15, FLAT = 3, RISEN = 16;
const RADIUS = 1100, RADIUS_MIN = 420, RADIUS_MAX = 1500, MAX_CELLS = 64, MIN_CELL_PX = 36;
const SAVE_RADIUS = 300, SAVE_CELLS = 12, MAX_TRIANGLES = 320_000, KEEP_CELLS = 140, KEEP_BYTES = 28e6;
const PICK_MS = 300, PARALLEL = 4, UPLOAD_BYTES = 400_000, RETRY_MS = 20000, TILESET_TIMEOUT = 20000, DECODER_TRIES = 3;
const SKIRT = 15, GROUND_STEP = 40, BASES_MS = 2, PLACING_MS = 2000, ROUTE_REACH = 1.1 + 1 / 3, SEE_THROUGH = 0.7, MASK_WIDTH = 22;

interface Gpu { vaos: WebGLVertexArrayObject[]; buffers: WebGLBuffer[]; counts: number[] }
interface Placing { key: string; begun: number; k: number; b: number; low: number; high: number; partial: boolean }
interface Tile {
  cell: Cell; state: 'waiting' | 'loading' | 'ready' | 'none' | 'failed';
  data?: BuildingTile; gpu?: Gpu;
  centers: Float32Array[]; lowest: Float32Array[]; bases: Float32Array[]; keys: Float64Array[];
  basesFor: string; partial?: boolean; placing?: Placing;
  low: number; high: number; top: number; triangles: number; bytes: number;
  born: number; used: number; eyeDist: number; retryAt?: number; ask?: number; aborted?: boolean;
  m?: Float32Array; lift?: number; crossed?: boolean; box?: Float64Array;
}

const tiles = new Map<string, Tile>();
const empty = new EmptyCells(), covered = new Set<string>();
const waiting = new Map<number, (a: BuildingsAnswer) => void>();
const timers: Record<string, number> = {};
let wanted: Tile[] = [], emptyInView = 0;
let datasets: Dataset[] | null = null, datasetsP: Promise<void> | null = null, datasetsRetry = 0;
let emptyDb: Promise<IDBDatabase | null> | null = null, saveTimer = 0;
let broken: string | null = null, worker: Worker | null | undefined, nextId = 1, workerRetryAt = 0;
let decoderOk = false, decoderAsked = false, decoderFails = 0, decoderRetryAt = 0, loading = 0;
let stationKeys: Float64Array | null = null, stationsP: Promise<void> | null = null, stationsRetry = 0, stationsVersion = 0, terrainVersion = 0;

function arm(name: string, ms: number, fn: () => void, replace = false) {
  if (replace) clearTimeout(timers[name]);
  else if (timers[name]) return;
  timers[name] = window.setTimeout(() => { delete timers[name]; fn(); }, ms);
}
function clearTimer(name: string) { clearTimeout(timers[name]); delete timers[name]; }

async function fetchTimed(url: string): Promise<Response> {
  const stop = new AbortController();
  const timer = setTimeout(() => stop.abort(new Error(`${url}: no answer in ${TILESET_TIMEOUT / 1000} s`)), TILESET_TIMEOUT);
  try {
    const r = await fetch(url, { signal: stop.signal });
    if (!r.ok) throw new Error(`${url}: ${r.status}`);
    return r;
  } finally { clearTimeout(timer); }
}

function loadDatasets(): void {
  if (datasets || datasetsP || Date.now() < datasetsRetry) return;
  datasetsP = (async () => {
    const root = await (await fetchTimed(BUILDINGS_BASE + 'tileset.json')).json();
    const found = await Promise.all(datasetTilesets(root).map(async ({ name, url }) => datasetOf(name, url, await (await fetchTimed(url)).json())));
    const known = found.filter((d): d is Dataset => !!d);
    await loadEmpty(known);
    datasets = known;
    pick();
  })().catch((e: unknown) => { datasetsRetry = Date.now() + 30000; console.warn('Buildings in 3D: no tilesets', e); })
    .finally(() => { datasetsP = null; });
}

const emptyStore = (): Promise<IDBDatabase | null> => (emptyDb ||= new Promise((resolve) => {
  try {
    const req = indexedDB.open('santiago-buildings', 1);
    req.onupgradeneeded = () => { req.result.createObjectStore('kept'); };
    req.onsuccess = () => resolve(req.result);
    req.onerror = () => resolve(null);
  } catch { resolve(null); }
}));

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

function saveEmpty() {
  clearTimeout(saveTimer);
  saveTimer = window.setTimeout(async () => {
    const d = await emptyStore();
    try { d?.transaction('kept', 'readwrite').objectStore('kept').put(empty.list(), 'empty'); } catch { /* ignore */ }
  }, 3000);
}

const draco = () => ({ js: new URL(__DRACO_JS__!, document.baseURI).href, wasm: new URL(__DRACO_WASM__!, document.baseURI).href });

function startWorker(): Worker | null {
  if (worker !== undefined) return worker;
  if (Date.now() < workerRetryAt) return null;
  try {
    worker = typeof __BUILDINGS_WORKER__ === 'string' && typeof __DRACO_JS__ === 'string' && window.Worker
      ? new Worker(new URL(__BUILDINGS_WORKER__, document.baseURI)) : null;
  } catch { worker = null; }
  if (worker) {
    const w = worker;
    w.onmessage = (e: MessageEvent<BuildingsAnswer>) => { waiting.get(e.data.id)?.(e.data); waiting.delete(e.data.id); };
    w.onerror = (e) => {
      e.preventDefault();
      if (worker !== w) return;
      w.terminate();
      worker = undefined;
      workerRetryAt = Date.now() + RETRY_MS;
      const asked = [...waiting];
      waiting.clear();
      for (const [id, answer] of asked) answer({ id, error: 'the worker stopped' });
      decoderOk = decoderAsked = false;
    };
  }
  return worker;
}

function stopWorker() {
  if (worker) { worker.terminate(); worker = undefined; }
  waiting.clear();
  loading = 0;
  decoderOk = decoderAsked = false;
  for (const t of tiles.values()) if (t.state === 'loading') t.state = 'waiting';
  for (const k of Object.keys(timers)) clearTimer(k);
}

function giveUp(why: string) {
  broken = why;
  console.warn('Buildings in 3D: off for this visit:', why);
  stopWorker();
  freeAll();
  wanted = [];
  syncShown();
}

function decoderFailed(why: string) {
  if (++decoderFails >= DECODER_TRIES) { giveUp(`Draco's decoder: ${why}`); return; }
  decoderRetryAt = Date.now() + RETRY_MS * 2 ** (decoderFails - 1);
  arm('decoder', decoderRetryAt - Date.now() + 100, pump, true);
}

function retryLater() {
  const now = Date.now();
  let at = Infinity;
  for (const t of wanted) if (t.state === 'failed' && (t.retryAt ?? 0) > now) at = Math.min(at, t.retryAt!);
  if (at < Infinity) arm('retry', at - now + 100, pump, true);
  else clearTimer('retry');
}

function pump() {
  if (broken || !on() || document.hidden || !wanted.length) return;
  const pause = Math.max(decoderRetryAt, workerRetryAt) - Date.now();
  if (pause > 0) { arm('decoder', pause + 100, pump); return; }
  const w = startWorker();
  if (!w) return;
  if (!decoderOk) {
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
    return;
  }
  for (const t of [...wanted].sort((a, b) => a.cell.level - b.cell.level)) {
    if (loading >= PARALLEL) break;
    if (t.state === 'failed' && Date.now() >= (t.retryAt ?? 0)) t.state = 'waiting';
    if (t.state !== 'waiting') continue;
    const id = nextId++;
    t.state = 'loading';
    loading++;
    t.ask = id;
    t.aborted = false;
    waiting.set(id, (a) => {
      loading--;
      const aborted = t.aborted;
      t.ask = undefined;
      t.aborted = false;
      if ('error' in a && a.decoder) { t.state = 'waiting'; decoderOk = false; decoderFailed(a.error); return; }
      if ('error' in a && aborted) t.state = 'waiting';
      else if ('error' in a) { t.state = 'failed'; t.retryAt = Date.now() + RETRY_MS; retryLater(); console.warn('Buildings in 3D:', a.error); }
      else if (!a.tile || !a.tile.parts.length) {
        t.state = 'none';
        if (empty.add(t.cell.url)) saveEmpty();
        if (wanted.includes(t)) arm('repick', 50, pick);
      } else ready(t, a.tile);
      pump();
      map.triggerRepaint();
    });
    w.postMessage({ type: 'buildings', id, url: t.cell.url, origin: t.cell.center, draco: draco() } satisfies BuildingsAsk);
  }
  retryLater();
}

function ready(t: Tile, data: BuildingTile) {
  Object.assign(t, {
    state: 'ready', data, basesFor: '', placing: undefined, top: data.top,
    triangles: data.triangles, bytes: tileBytes(data), born: performance.now(),
    centers: data.parts.map((p) => p.centers), lowest: data.parts.map((p) => p.lowest),
    keys: data.parts.map((p) => p.keys), bases: data.parts.map((p) => new Float32Array(Math.ceil(p.centers.length / 8) * 4)),
  });
  sinceUpload = true;
  if (!datasets) return;
  let more = false;
  for (const key of cellsUnder(datasets, t.cell, t.centers)) {
    if (covered.has(key)) continue;
    covered.add(key);
    if (covered.size > 20000) covered.delete(covered.values().next().value!);
    more ||= wanted.some((w) => w.cell.key === key && w.state !== 'ready');
  }
  if (more) arm('repick', 50, pick);
}

const isEmpty = (c: Cell) => {
  const t = tiles.get(c.key);
  return t?.state !== 'ready' && (t?.state === 'none' || empty.has(c.url) || covered.has(c.key));
};

// ---- Cell selection ----
function saving(): boolean {
  const c = (navigator as { connection?: { saveData?: boolean; effectiveType?: string } }).connection;
  return !!c && (!!c.saveData || /^(slow-2g|2g|3g)$/.test(c.effectiveType ?? ''));
}
const lean = () => saving() || (stats.ride ?? (followCamOn() && !!tripHere()?.onRide));
const on = () => SETTINGS.prefs().buildings3d;
const radius = () => (lean() ? SAVE_RADIUS : Math.min(RADIUS_MAX, Math.max(RADIUS_MIN, RADIUS * 2 ** (16 - map.getZoom()))));

export function eye(): { east: number; north: number; up: number; focal: number } {
  const focal = map.getCanvas().clientHeight / 2 / Math.tan((map.getVerticalFieldOfView() * Math.PI) / 360);
  const pitch = (map.getPitch() * Math.PI) / 180, bearing = (map.getBearing() * Math.PI) / 180;
  const d = focal * metresPerPixel(map.getCenter().lat, map.getZoom());
  return { east: -Math.sin(bearing) * d * Math.sin(pitch), north: -Math.cos(bearing) * d * Math.sin(pitch), up: map.getCenterElevation() + d * Math.cos(pitch), focal };
}

function pick() {
  if (broken || !on() || map.getPitch() <= FLAT || map.getZoom() < MIN_ZOOM - 0.5) {
    if (wanted.length) { wanted = []; syncShown(); }
    if (!on()) { stopWorker(); freeAll(); }
    return;
  }
  if (document.hidden) return;
  loadDatasets();
  loadStations();
  if (!datasets) return;
  const t0 = performance.now();
  const c = map.getCenter(), at: LngLat = [c.lng, c.lat], r = radius(), fetchR = r * (map.isMoving() ? 0.55 : 1);
  const cam = eye(), { clientWidth: w, clientHeight: h } = map.getCanvas(), save = lean();
  const pitch = (map.getPitch() * Math.PI) / 180, bearing = (map.getBearing() * Math.PI) / 180;
  const look: [number, number, number] = [Math.sin(bearing) * Math.sin(pitch), Math.cos(bearing) * Math.sin(pitch), -Math.cos(pitch)];
  const around = cellsAround(datasets, at, r);
  const maybe = around.filter((cell) => {
    const state = tiles.get(cell.key)?.state;
    return !isEmpty(cell) && (fetchR === r || state === 'ready' || state === 'loading' || boxDistance(cell, at) <= fetchR);
  });
  emptyInView = around.filter(isEmpty).length;
  const picked = pickCells(maybe, (cell) => {
    const [x0, y0] = mercatorMetres(at, [cell.west, cell.south]), [x1, y1] = mercatorMetres(at, [cell.east, cell.north]);
    const off = (x: number, y: number) => Math.hypot(x - Math.min(x1, Math.max(x0, x)), y - Math.min(y1, Math.max(y0, y)));
    const ground = map.queryTerrainElevation(cell.center) ?? map.getCenterElevation();
    const eyeDist = Math.hypot(off(cam.east, cam.north), ground - cam.up);
    if (behindEye(x0, y0, x1, y1, ground - cell.size / 2, [cam.east, cam.north, cam.up], look)) return { eyeDist, onScreen: false };
    const rank = save ? off(0, 0) : eyeDist;
    if (x0 <= 0 && x1 >= 0 && y0 <= 0 && y1 >= 0) return { eyeDist, rank, onScreen: true };
    const p = map.project(cell.center), margin = (cell.size * cam.focal) / Math.max(1, eyeDist);
    return { eyeDist, rank, onScreen: p.x > -margin && p.x < w + margin && p.y > -margin && p.y < h + margin };
  }, { focalPx: cam.focal, minPx: MIN_CELL_PX, maxCells: save ? SAVE_CELLS : MAX_CELLS });
  picked.sort((a, b) => a.eyeDist - b.eyeDist);
  const now = performance.now();
  wanted = picked.map((cell) => {
    let t = tiles.get(cell.key);
    if (!t) tiles.set(cell.key, t = { cell, state: 'waiting', centers: [], lowest: [], bases: [], keys: [], basesFor: '', low: 0, high: 0, top: 0, triangles: 0, bytes: 0, born: 0, used: now, eyeDist: 0 });
    t.used = now;
    t.eyeDist = cell.eyeDist;
    return t;
  });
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

function evict() {
  const want = new Set(wanted);
  const kept = [...tiles.values()].filter((t) => !want.has(t)).sort((a, b) => b.used - a.used);
  let n = wanted.length, bytes = wanted.reduce((s, t) => s + t.bytes, 0);
  for (const t of kept) {
    if (t.state === 'loading') continue;
    if (t.state !== 'ready' || n + 1 > KEEP_CELLS || bytes + t.bytes > KEEP_BYTES) { free(t); tiles.delete(t.cell.key); continue; }
    n++;
    bytes += t.bytes;
  }
}
function freeAll() {
  for (const t of tiles.values()) free(t);
  tiles.clear();
  frame = [];
}
function free(t: Tile) {
  if (gl && t.gpu && !gl.isContextLost()) {
    for (const v of t.gpu.vaos) gl.deleteVertexArray(v);
    for (const b of t.gpu.buffers) gl.deleteBuffer(b);
  }
  t.gpu = undefined;
}

// ---- Station building markers & ground placement ----
function loadStations(): void {
  if (stationKeys || stationsP || Date.now() < stationsRetry) return;
  const url = new URL(typeof __STATION_BUILDINGS__ === 'string' ? __STATION_BUILDINGS__ : 'station-buildings.bin', document.baseURI).href;
  stationsP = fetchTimed(url).then((r) => r.arrayBuffer())
    .then((b) => { stationKeys = new Float64Array(b); stationsVersion++; syncBases(true); map.triggerRepaint(); })
    .catch((e) => { stationsRetry = Date.now() + RETRY_MS; window.setTimeout(pick, RETRY_MS + 50); console.warn('Buildings in 3D: the stations\' buildings:', e); })
    .finally(() => { stationsP = null; });
}

const unmarked = (base: number) => (base > STATION_MARK / 2 ? base - STATION_MARK : base);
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

const basesKey = () => `${terrainVersion}/${stationsVersion}`;
const urgent = (t: Tile) => !t.basesFor || !t.basesFor.endsWith(`/${stationsVersion}`)
  || (!!t.partial && !t.basesFor.startsWith(`${terrainVersion}/`));

function placeBases(t: Tile, until: number): string | null {
  if (!map.terrain) return null;
  const c = t.cell, land = drawnLand();
  const o = maplibregl.MercatorCoordinate.fromLngLat(c.center, 0), s = o.meterInMercatorCoordinateUnits();
  const hx = mercatorMetres(c.center, [c.east, c.center[1]])[0], hy = mercatorMetres(c.center, [c.center[0], c.north])[1];
  const nx = Math.ceil((2 * hx) / GROUND_STEP) + 1, ny = Math.ceil((2 * hy) / GROUND_STEP) + 1;
  let g: Float64Array | null = null, partial = false;
  const sample = (i: number, j: number) => {
    const at = j * nx + i;
    if (Number.isNaN(g![at])) g![at] = map.queryTerrainElevation([c.west + ((c.east - c.west) * i) / (nx - 1), c.south + ((c.north - c.south) * j) / (ny - 1)]) ?? 0;
    if (!g![at]) partial = true;
    return g![at];
  };
  const model = (x: number, y: number) => {
    const u = ((x / hx + 1) / 2) * (nx - 1), v = ((y / hy + 1) / 2) * (ny - 1);
    if (u < 0 || v < 0 || u > nx - 1 || v > ny - 1) return map.queryTerrainElevation(mercatorLngLat(c.center, x, y)) ?? 0;
    g ??= new Float64Array(nx * ny).fill(NaN);
    const i = Math.min(nx - 2, Math.floor(u)), j = Math.min(ny - 2, Math.floor(v)), fu = u - i, fv = v - j;
    return (sample(i, j) * (1 - fu) + sample(i + 1, j) * fu) * (1 - fv) + (sample(i, j + 1) * (1 - fu) + sample(i + 1, j + 1) * fu) * fv;
  };
  const ground = (x: number, y: number) => { const e = land?.(o.x + x * s, o.y - y * s) ?? model(x, y); if (!e) partial = true; return e; };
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
      at.low = Math.min(at.low, base);
      at.high = Math.max(at.high, base);
      if (t.basesFor) { t.low = Math.min(t.low, base); t.high = Math.max(t.high, base); }
    }
  }
  t.placing = undefined;
  if (at.low > at.high) at.low = at.high = ground(0, 0);
  t.low = at.low;
  t.high = at.high;
  t.partial = at.partial || partial;
  return at.key;
}

function syncBases(all: boolean) {
  if (!map.terrain) return;
  const t0 = performance.now(), key = basesKey();
  const rank = (t: Tile) => (!t.basesFor ? 0 : urgent(t) ? 1 : 2);
  let changed = false, left = false;
  for (const r of all ? [0, 1, 2] : [0, 1]) {
    for (const t of wanted) {
      if (t.state !== 'ready' || t.basesFor === key || rank(t) !== r) continue;
      if (performance.now() - t0 > BASES_MS) { left = true; break; }
      const done = placeBases(t, t0 + BASES_MS);
      if (done === null) { left = true; break; }
      t.basesFor = done;
      changed = true;
    }
    if (left) break;
  }
  stats.basesMs = Math.max(stats.basesMs, performance.now() - t0);
  if (changed || (left && !all)) map.triggerRepaint();
  if (left && all) arm('bases', 0, () => syncBases(true));
}

// ---- Route see-through mask segments ----
interface RouteSegs { origin: LngLat; data: Float32Array; features: unknown; terrain: number; radius: number }
interface RouteGpu { vao: WebGLVertexArrayObject; buffer: WebGLBuffer; count: number; origin: LngLat; of: RouteSegs }
let routeSegs: RouteSegs | null = null, route: RouteGpu | null = null;

function routeSegments(middle: LngLat, reach: number): Float32Array {
  const lines = ROUTE_FC.features
    .filter((f) => f.geometry.type === 'LineString' && (f.properties.kind === 'ride' || f.properties.kind === 'walk') && !f.properties.under)
    .map((f) => f.geometry.coordinates as LngLat[]).filter((l) => l.length >= 2);
  const out: number[] = [], cos0 = Math.cos((middle[1] * Math.PI) / 180);
  const dLng = (reach * 1.1) / (111320 * cos0), dLat = (reach * 1.1) / 110540;
  const w = middle[0] - dLng, e = middle[0] + dLng, so = middle[1] - dLat, no = middle[1] + dLat;
  const at = (p: LngLat) => [...mercatorMetres(middle, p), ((map.queryTerrainElevation(p) ?? 0) * cos0) / Math.cos((p[1] * Math.PI) / 180)];
  for (const line of lines) {
    for (let i = 1; i < line.length; i++) {
      const q = line[i - 1], p = line[i];
      if ((q[0] < w && p[0] < w) || (q[0] > e && p[0] > e) || (q[1] < so && p[1] < so) || (q[1] > no && p[1] > no)) continue;
      const [x0, y0] = mercatorMetres(middle, q), [x1, y1] = mercatorMetres(middle, p);
      const dx = x1 - x0, dy = y1 - y0, len2 = dx * dx + dy * dy;
      const f = len2 ? Math.min(1, Math.max(0, -(x0 * dx + y0 * dy) / len2)) : 0;
      if (Math.hypot(x0 + dx * f, y0 + dy * f) > reach) continue;
      const n = Math.max(1, Math.ceil(Math.sqrt(len2) / 30));
      let prev: number[] | null = null;
      for (let k = 1; k <= n; k++) {
        if (Math.hypot(x0 + (dx * (k - 0.5)) / n, y0 + (dy * (k - 0.5)) / n) > reach + 30) { prev = null; continue; }
        prev ??= at([q[0] + ((p[0] - q[0]) * (k - 1)) / n, q[1] + ((p[1] - q[1]) * (k - 1)) / n]);
        const b = at([q[0] + ((p[0] - q[0]) * k) / n, q[1] + ((p[1] - q[1]) * k) / n]);
        out.push(...prev, ...b);
        prev = b;
      }
    }
  }
  return new Float32Array(out);
}

function syncRoute(at: LngLat, r: number) {
  const s = routeSegs;
  if (s && s.features === ROUTE_FC.features && s.terrain === terrainVersion && r <= s.radius * 1.1 && distM(s.origin, at) < Math.min(r, s.radius) / 3) return;
  const t0 = performance.now();
  routeSegs = { origin: at, data: routeSegments(at, r * ROUTE_REACH), features: ROUTE_FC.features, terrain: terrainVersion, radius: r };
  stats.routeMs = Math.max(stats.routeMs, performance.now() - t0);
}

// ---- Shaders & WebGL2 rendering ----
const VS = `#version 300 es
precision highp float;
uniform mat4 u_matrix;
uniform vec4 u_base[${PART_BUILDINGS / 4}];
uniform float u_lift, u_skirt;
layout(location = 0) in vec4 a_pos;
out vec3 v_pos;
out float v_h;
flat out float v_station;
void main() {
  bool foot = a_pos.w >= ${FOOT}.0;
  int b = int(a_pos.w + 0.5) - (foot ? ${FOOT} : 0);
  float base = u_base[b >> 2][b & 3];
  v_station = base > ${STATION_MARK / 2}.0 ? 1.0 : 0.0;
  base -= v_station * ${STATION_MARK}.0;
  float h = a_pos.z * 0.1 * u_lift;
  v_pos = vec3(a_pos.xy * 0.1, foot ? base - u_skirt : base + h);
  v_h = foot ? -u_skirt : h;
  gl_Position = u_matrix * vec4(v_pos, 1.0);
}`;

export const LIT = `
uniform vec3 u_eye, u_wall, u_roof;
const vec3 LIGHT = vec3(-0.4472, 0.5367, 0.7155);
vec3 shade(vec3 pos, float h) {
  vec3 d = cross(dFdx(pos), dFdy(pos));
  float l = length(d);
  vec3 n = l > 1e-10 ? d / l : vec3(0.0, 0.0, 1.0);
  if (dot(n, u_eye - pos) < 0.0) n = -n;
  float lit = max(dot(n, LIGHT), 0.0);
  return (n.z > 0.5 ? u_roof * (0.88 + 0.16 * lit) : u_wall * (0.74 + 0.34 * lit)) * mix(0.84, 1.0, smoothstep(0.0, 7.0, h));
}`;

const FS = `#version 300 es
precision highp float;
${LIT}
uniform vec3 u_ground;
uniform vec2 u_middle, u_screen;
uniform float u_radius, u_see, u_station;
uniform sampler2D u_mask;
in vec3 v_pos;
in float v_h;
flat in float v_station;
out vec4 fragColor;
float bayer(ivec2 p) {
  int[16] m = int[16](0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5);
  return (float(m[(p.x & 3) + (p.y & 3) * 4]) + 0.5) / 16.0;
}
void main() {
#ifdef SEE_THROUGH
  if (texture(u_mask, gl_FragCoord.xy / u_screen).r * u_see > bayer(ivec2(gl_FragCoord.xy))) discard;
#endif
  vec3 c = shade(v_pos, v_h) * mix(1.0, u_station, v_station);
  fragColor = vec4(mix(c, u_ground, 0.65 * smoothstep(0.5, 1.0, length(v_pos.xy - u_middle) / u_radius)), 1.0);
}`;

const MASK_VS = `#version 300 es
precision highp float;
uniform mat4 u_matrix;
uniform vec2 u_half;
uniform float u_width, u_near;
layout(location = 0) in vec2 a_corner;
layout(location = 1) in vec3 a_a;
layout(location = 2) in vec3 a_b;
out float v_across;
void main() {
  vec4 ca = u_matrix * vec4(a_a, 1.0), cb = u_matrix * vec4(a_b, 1.0);
  if (ca.w < u_near && cb.w < u_near) { gl_Position = vec4(2.0, 2.0, 2.0, 1.0); return; }
  if (ca.w < u_near) ca = mix(ca, cb, (u_near - ca.w) / (cb.w - ca.w));
  if (cb.w < u_near) cb = mix(cb, ca, (u_near - cb.w) / (ca.w - cb.w));
  vec2 d = cb.xy / cb.w * u_half - ca.xy / ca.w * u_half;
  vec2 dir = length(d) > 1e-4 ? normalize(d) : vec2(1.0, 0.0), normal = vec2(-dir.y, dir.x);
  bool atA = a_corner.x < 0.5;
  vec4 c = atA ? ca : cb;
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
const UNIFORMS = ['u_matrix', 'u_base', 'u_lift', 'u_skirt', 'u_eye', 'u_wall', 'u_roof', 'u_ground', 'u_middle', 'u_radius', 'u_mask', 'u_screen', 'u_see', 'u_station'];
export const LOOKS = {
  light: { wall: [0.925, 0.918, 0.905], roof: [0.83, 0.815, 0.795], ground: [0.95, 0.945, 0.93], station: 0.84 },
  dark: { wall: [0.25, 0.275, 0.335], roof: [0.17, 0.185, 0.225], ground: [0.12, 0.13, 0.16], station: 1.5 },
} as const;

let gl: WebGL2RenderingContext | null = null;
let prog: Program | null = null, seeProg: Program | null = null, maskProg: Program | null = null;
let corners: WebGLBuffer | null = null;
let mask: { fbo: WebGLFramebuffer; tex: WebGLTexture; w: number; h: number } | null = null;
let frame: Tile[] = [], masked = false, sinceUpload = false;
const local = new Float64Array(16), matrix = new Float32Array(16), screenBox = new Float64Array(4);

export function program(g: WebGL2RenderingContext, vs: string, fs: string, uniforms: string[]): Program {
  const p = g.createProgram()!;
  let built = false;
  try {
    for (const [type, src] of [[g.VERTEX_SHADER, vs], [g.FRAGMENT_SHADER, fs]] as const) {
      const s = g.createShader(type)!;
      g.attachShader(p, s);
      g.shaderSource(s, src);
      g.compileShader(s);
      if (!g.getShaderParameter(s, g.COMPILE_STATUS)) throw new Error(g.getShaderInfoLog(s) || 'shader');
    }
    g.linkProgram(p);
    if (!g.getProgramParameter(p, g.LINK_STATUS)) throw new Error(g.getProgramInfoLog(p) || 'program');
    built = true;
  } finally {
    for (const s of g.getAttachedShaders(p) ?? []) { g.detachShader(p, s); g.deleteShader(s); }
    if (!built) g.deleteProgram(p);
  }
  return { p, u: Object.fromEntries(uniforms.map((n) => [n, g.getUniformLocation(p, n)])) };
}

export function mul(o: Float32Array, a: ArrayLike<number>, b: ArrayLike<number>) {
  for (let c = 0; c < 4; c++) {
    for (let r = 0; r < 4; r++) o[c * 4 + r] = a[r] * b[c * 4] + a[4 + r] * b[c * 4 + 1] + a[8 + r] * b[c * 4 + 2] + a[12 + r] * b[c * 4 + 3];
  }
}

function makeBuf(g: WebGL2RenderingContext, data: AllowSharedBufferSource, target: number = g.ARRAY_BUFFER): WebGLBuffer {
  const b = g.createBuffer()!;
  g.bindBuffer(target, b);
  g.bufferData(target, data, g.STATIC_DRAW);
  return b;
}

function attrib(g: WebGL2RenderingContext, loc: number, size: number, type: number, stride: number, offset: number, div = 0) {
  g.enableVertexAttribArray(loc);
  g.vertexAttribPointer(loc, size, type, false, stride, offset);
  if (div) g.vertexAttribDivisor(loc, div);
}

function upload(g: WebGL2RenderingContext, t: Tile) {
  const gpu: Gpu = { vaos: [], buffers: [], counts: [] };
  for (const part of t.data!.parts) {
    const vao = g.createVertexArray()!;
    g.bindVertexArray(vao);
    const vb = makeBuf(g, part.positions);
    attrib(g, 0, 4, g.SHORT, 8, 0);
    const ib = makeBuf(g, part.indices, g.ELEMENT_ARRAY_BUFFER);
    gpu.vaos.push(vao);
    gpu.buffers.push(vb, ib);
    gpu.counts.push(part.indices.length);
  }
  g.bindVertexArray(null);
  t.gpu = gpu;
  t.data = undefined;
}

function maskBuffer(g: WebGL2RenderingContext) {
  const w = Math.ceil(g.drawingBufferWidth / 2), h = Math.ceil(g.drawingBufferHeight / 2);
  if (mask && mask.w === w && mask.h === h) return mask;
  if (mask) { g.deleteFramebuffer(mask.fbo); g.deleteTexture(mask.tex); }
  const tex = g.createTexture()!, fbo = g.createFramebuffer()!;
  g.bindTexture(g.TEXTURE_2D, tex);
  g.texImage2D(g.TEXTURE_2D, 0, g.R8, w, h, 0, g.RED, g.UNSIGNED_BYTE, null);
  for (const [k, v] of [[g.TEXTURE_MIN_FILTER, g.LINEAR], [g.TEXTURE_MAG_FILTER, g.LINEAR], [g.TEXTURE_WRAP_S, g.CLAMP_TO_EDGE], [g.TEXTURE_WRAP_T, g.CLAMP_TO_EDGE]]) {
    g.texParameteri(g.TEXTURE_2D, k, v);
  }
  g.bindFramebuffer(g.FRAMEBUFFER, fbo);
  g.framebufferTexture2D(g.FRAMEBUFFER, g.COLOR_ATTACHMENT0, g.TEXTURE_2D, tex, 0);
  return mask = { fbo, tex, w, h };
}

function place(main: ArrayLike<number>, origin: LngLat): void {
  const at = maplibregl.MercatorCoordinate.fromLngLat(origin, 0), s = at.meterInMercatorCoordinateUnits();
  local.fill(0);
  local[0] = s; local[5] = -s; local[10] = s; local[12] = at.x; local[13] = at.y; local[14] = at.z; local[15] = 1;
  mul(matrix, main, local);
}

function seen(m: Float32Array, x0: number, y0: number, z0: number, x1: number, y1: number, z1: number, screen: Float64Array): boolean {
  let left = 0, right = 0, below = 0, above = 0, behind = 0;
  screen[0] = screen[1] = Infinity;
  screen[2] = screen[3] = -Infinity;
  for (let i = 0; i < 8; i++) {
    const x = i & 1 ? x1 : x0, y = i & 2 ? y1 : y0, z = i & 4 ? z1 : z0;
    const w = m[3] * x + m[7] * y + m[11] * z + m[15];
    if (w <= 0) { behind++; continue; }
    const cx = (m[0] * x + m[4] * y + m[8] * z + m[12]) / w, cy = (m[1] * x + m[5] * y + m[9] * z + m[13]) / w;
    if (cx < -1) left++; else if (cx > 1) right++;
    if (cy < -1) below++; else if (cy > 1) above++;
    screen[0] = Math.min(screen[0], cx); screen[1] = Math.min(screen[1], cy);
    screen[2] = Math.max(screen[2], cx); screen[3] = Math.max(screen[3], cy);
  }
  if (behind === 8) return false;
  if (behind) { screen[0] = screen[1] = -1; screen[2] = screen[3] = 1; return true; }
  return left < 8 && right < 8 && below < 8 && above < 8;
}

function gpuGone() {
  for (const t of tiles.values()) { free(t); if (t.state === 'ready' && !t.data) t.state = 'waiting'; }
}

function releaseOwn(g: WebGL2RenderingContext | null) {
  if (g && !g.isContextLost()) {
    for (const p of [prog, seeProg, maskProg]) if (p) g.deleteProgram(p.p);
    if (mask) { g.deleteFramebuffer(mask.fbo); g.deleteTexture(mask.tex); }
    if (route) { g.deleteVertexArray(route.vao); g.deleteBuffer(route.buffer); }
    if (corners) g.deleteBuffer(corners);
  }
  prog = seeProg = maskProg = null;
  mask = null;
  route = null;
  corners = null;
  frame = [];
  masked = false;
}

function setup(g: WebGL2RenderingContext): boolean {
  if (prog) return true;
  if (broken || g.isContextLost()) return false;
  try {
    prog = program(g, VS, FS, UNIFORMS);
    seeProg = program(g, VS, FS.replace('\n', '\n#define SEE_THROUGH\n'), UNIFORMS);
    maskProg = program(g, MASK_VS, MASK_FS, ['u_matrix', 'u_half', 'u_width', 'u_near']);
  } catch (e) {
    releaseOwn(g);
    if (g.isContextLost()) return false;
    broken = `the shader: ${String(e)}`;
    setTimeout(() => giveUp(broken!));
    return false;
  }
  corners = makeBuf(g, new Float32Array([0, -1, 0, 1, 1, -1, 1, 1]));
  return true;
}

const layer: maplibregl.CustomLayerInterface = {
  id: LAYER, type: 'custom', renderingMode: '3d',
  onAdd(_map, g) {
    if (gl === g && !g.isContextLost()) releaseOwn(g);
    else { gpuGone(); releaseOwn(gl); }
    gl = g;
    setup(g);
    setTimeout(pick);
  },
  onRemove() { gpuGone(); releaseOwn(gl); gl = null; },
  prerender(g, args) {
    const t0 = performance.now();
    try { if (setup(g)) prepare(g, args); else frame = []; } finally { stats.maskMs += performance.now() - t0; }
  },
  render(g) {
    const t0 = performance.now();
    try { draw(g); } finally { stats.renderMs += performance.now() - t0; stats.frames++; }
  },
};

export const risen = (from = MIN_ZOOM) => ramp(map.getPitch(), FLAT, RISEN) * ramp(map.getZoom(), from - 0.5, from + 0.5);

function prepare(g: WebGL2RenderingContext, args: maplibregl.CustomRenderMethodInput) {
  frame = [];
  masked = false;
  stats.crossed = 0;
  if (!prog || !wanted.length || !map.terrain) return;
  const now = performance.now();
  let budget = UPLOAD_BYTES, refetch = false;
  for (const t of wanted) {
    if (t.state !== 'ready' || t.gpu) continue;
    if (!t.data) { t.state = 'waiting'; refetch = true; continue; }
    if (budget <= 0) { map.triggerRepaint(); break; }
    budget -= t.bytes;
    upload(g, t);
    t.born = now;
  }
  if (refetch) setTimeout(pump);
  const lift = risen();
  if (lift < 0.01) return;
  const c = map.getCenter(), middle: LngLat = [c.lng, c.lat], r = radius(), main = args.defaultProjectionData.mainMatrix;
  let triangles = 0;
  for (const t of wanted) {
    if (!t.gpu || !t.basesFor) continue;
    place(main, t.cell.center);
    const half = t.cell.size / 2 + 30;
    if (!seen(matrix, -half, -half, t.low - SKIRT, half, half, t.high + t.top, screenBox)) continue;
    const sink = 1 - ramp(boxDistance(t.cell, middle), r * 0.85, r * 1.1);
    if (sink < 0.01) continue;
    if (triangles + t.triangles > MAX_TRIANGLES) break;
    triangles += t.triangles;
    (t.m ??= new Float32Array(16)).set(matrix);
    t.lift = lift * sink * ease(Math.min(1, (now - t.born) / RISE_MS));
    t.crossed = false;
    (t.box ??= new Float64Array(4)).set(screenBox);
    frame.push(t);
  }
  stats.triangles = triangles;
  if (frame.length) drawMask(g, args);
}

function crossings(main: ArrayLike<number>, near: number): boolean {
  if (!route || !routeSegs) return false;
  place(main, route.origin);
  const d = routeSegs.data, m = matrix, pr = map.getPixelRatio();
  const padX = (2 * MASK_WIDTH * pr) / gl!.drawingBufferWidth, padY = (2 * MASK_WIDTH * pr) / gl!.drawingBufferHeight;
  let any = false, left = frame.length;
  const clip = (o: number): [number, number, number] => [
    m[0] * d[o] + m[4] * d[o + 1] + m[8] * d[o + 2] + m[12],
    m[1] * d[o] + m[5] * d[o + 1] + m[9] * d[o + 2] + m[13],
    m[3] * d[o] + m[7] * d[o + 1] + m[11] * d[o + 2] + m[15],
  ];
  for (let i = 0; i < d.length && left; i += 6) {
    let [ax, ay, aw] = clip(i), [bx, by, bw] = clip(i + 3);
    if (aw < near && bw < near) continue;
    if (aw < near) { const f = (near - aw) / (bw - aw); ax += (bx - ax) * f; ay += (by - ay) * f; aw = near; }
    if (bw < near) { const f = (near - bw) / (aw - bw); bx += (ax - bx) * f; by += (ay - by) * f; bw = near; }
    const x0 = Math.min(ax / aw, bx / bw) - padX, x1 = Math.max(ax / aw, bx / bw) + padX;
    const y0 = Math.min(ay / aw, by / bw) - padY, y1 = Math.max(ay / aw, by / bw) + padY;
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

function drawMask(g: WebGL2RenderingContext, args: maplibregl.CustomRenderMethodInput) {
  if (!maskProg || map.getPitch() <= FLAT) return;
  if (!routeSegs || routeSegs.features !== ROUTE_FC.features) {
    arm('route', 0, () => { const c = map.getCenter(); syncRoute([c.lng, c.lat], radius()); map.triggerRepaint(); });
    return;
  }
  if (route?.of !== routeSegs) {
    if (route) { g.deleteVertexArray(route.vao); g.deleteBuffer(route.buffer); route = null; }
    if (routeSegs.data.length) {
      const vao = g.createVertexArray()!;
      g.bindVertexArray(vao);
      g.bindBuffer(g.ARRAY_BUFFER, corners);
      attrib(g, 0, 2, g.FLOAT, 0, 0);
      const buffer = makeBuf(g, routeSegs.data);
      attrib(g, 1, 3, g.FLOAT, 24, 0, 1);
      attrib(g, 2, 3, g.FLOAT, 24, 12, 1);
      g.bindVertexArray(null);
      route = { vao, buffer, count: routeSegs.data.length / 6, origin: routeSegs.origin, of: routeSegs };
    }
  }
  if (!route || !crossings(args.defaultProjectionData.mainMatrix, args.nearZ)) return;
  const buf = maskBuffer(g);
  g.bindFramebuffer(g.FRAMEBUFFER, buf.fbo);
  g.viewport(0, 0, buf.w, buf.h);
  for (const cap of [g.DEPTH_TEST, g.STENCIL_TEST, g.CULL_FACE, g.SCISSOR_TEST]) g.disable(cap);
  g.colorMask(true, true, true, true);
  g.clearColor(0, 0, 0, 0);
  g.clear(g.COLOR_BUFFER_BIT);
  g.enable(g.BLEND);
  g.blendEquation(g.MAX);
  g.useProgram(maskProg.p);
  place(args.defaultProjectionData.mainMatrix, route.origin);
  g.uniformMatrix4fv(maskProg.u.u_matrix, false, matrix);
  g.uniform2f(maskProg.u.u_half, buf.w / 2, buf.h / 2);
  g.uniform1f(maskProg.u.u_width, (MASK_WIDTH * map.getPixelRatio()) / 2);
  g.uniform1f(maskProg.u.u_near, args.nearZ);
  g.bindVertexArray(route.vao);
  g.drawArraysInstanced(g.TRIANGLE_STRIP, 0, 4, route.count);
  g.bindVertexArray(null);
  g.blendEquation(g.FUNC_ADD);
  masked = true;
}

function draw(g: WebGL2RenderingContext) {
  if (!prog || !seeProg || !frame.length) return;
  const now = performance.now(), look = LOOKS[currentTheme()];
  const c = map.getCenter(), middle: LngLat = [c.lng, c.lat], r = radius(), cam = eye();
  g.enable(g.DEPTH_TEST);
  g.depthMask(true);
  for (const cap of [g.BLEND, g.CULL_FACE, g.STENCIL_TEST]) g.disable(cap);
  let rising = false, crossed = 0;
  for (const see of [false, true]) {
    const p = see ? seeProg : prog;
    if (see && !(masked && mask)) break;
    g.useProgram(p.p);
    const { u } = p;
    g.uniform1f(u.u_skirt, SKIRT);
    g.uniform3fv(u.u_wall, look.wall);
    g.uniform3fv(u.u_roof, look.roof);
    g.uniform1f(u.u_station, look.station);
    g.uniform3fv(u.u_ground, look.ground);
    g.uniform1f(u.u_radius, r);
    if (see) {
      g.uniform1f(u.u_see, SEE_THROUGH);
      g.uniform2f(u.u_screen, g.drawingBufferWidth, g.drawingBufferHeight);
      g.activeTexture(g.TEXTURE0);
      g.bindTexture(g.TEXTURE_2D, mask!.tex);
      g.uniform1i(u.u_mask, 0);
    }
    for (const t of frame) {
      if ((masked && !!t.crossed) !== see) continue;
      if (see) crossed++;
      if (now - t.born < RISE_MS) rising = true;
      const [mx, my] = mercatorMetres(t.cell.center, middle);
      g.uniformMatrix4fv(u.u_matrix, false, t.m!);
      g.uniform1f(u.u_lift, t.lift!);
      g.uniform2f(u.u_middle, mx, my);
      g.uniform3f(u.u_eye, mx + cam.east, my + cam.north, cam.up);
      for (let k = 0; k < t.gpu!.vaos.length; k++) {
        g.uniform4fv(u.u_base, t.bases[k]);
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

export const stats = {
  triangles: 0, renderMs: 0, maskMs: 0, pickMs: 0, frames: 0, basesMs: 0, routeMs: 0, crossed: 0, maskFrames: 0,
  ride: null as boolean | null,
  cells: () => wanted.length, worker: () => !!worker, loading: () => loading, broken: () => broken,
  settled: () => wanted.every((t) => t.state === 'none' || t.state === 'failed' || (t.gpu && t.basesFor)),
  ready: () => wanted.filter((t) => t.gpu).length, empty: () => emptyInView,
  feet: () => wanted.filter((t) => t.gpu && t.basesFor).map((t) => ({
    box: [t.cell.west, t.cell.south, t.cell.east, t.cell.north], dataset: t.cell.dataset,
    lowest: t.lowest.flatMap((l) => Array.from({ length: l.length / (FOOT_POINTS * 2) }, (_, b) => {
      let best: LngLat | null = null, low = Infinity;
      footGround(l, b, (x, y) => { const p = mercatorLngLat(t.cell.center, x, y), e = map.queryTerrainElevation(p) ?? 0; if (e < low) { low = e; best = p; } return e; });
      return best!;
    })),
    middles: t.centers.flatMap((l) => Array.from({ length: l.length / 2 }, (_, b) => mercatorLngLat(t.cell.center, l[b * 2], l[b * 2 + 1]))),
    bases: t.bases.flatMap((l, k) => Array.from(l.subarray(0, t.centers[k].length / 2), unmarked)),
    stations: t.bases.flatMap((l, k) => Array.from(l.subarray(0, t.centers[k].length / 2), (b) => b > STATION_MARK / 2)),
  })),
  datasets: () => wanted.reduce<Record<string, { cells: number; drawn: number }>>((n, t) => {
    const d = n[t.cell.dataset] ??= { cells: 0, drawn: 0 };
    d.cells++;
    if (t.gpu) d.drawn++;
    return n;
  }, {}),
  gpuBytes: () => [...tiles.values()].reduce((s, t) => s + (t.gpu ? t.bytes : 0), 0),
  states: () => wanted.reduce<Record<string, number>>((n, t) => {
    const k = t.state + (t.gpu ? '+gpu' : '') + (t.state === 'ready' && !t.basesFor ? '-bases' : '');
    n[k] = (n[k] ?? 0) + 1;
    return n;
  }, {}),
};
if (CHECK_STYLES) (window as unknown as { buildings3d?: typeof stats }).buildings3d = stats;

function syncShown() {
  try {
    if (!map.getLayer(LAYER)) return;
    const visibility = wanted.length && map.getPitch() > FLAT ? 'visible' : 'none';
    if ((map.getLayoutProperty(LAYER, 'visibility') ?? 'visible') !== visibility) map.setLayoutProperty(LAYER, 'visibility', visibility, { validate: false });
  } catch { /* style loading */ }
}

function addLayer() {
  try {
    if (!map.getSource('route')) return;
    const order = map.getLayersOrder();
    const before = map.getLayer(XRAY_LAYER) ? XRAY_LAYER : overDraped(LAYER, 'bridges');
    if (!map.getLayer(LAYER)) map.addLayer(layer, before);
    else if (before && order[order.indexOf(before) - 1] !== LAYER) map.moveLayer(LAYER, before);
    syncShown();
  } catch { /* style loading */ }
}

export function start() {
  map.on('styledata', addLayer);
  addLayer();
  let last = 0, timer = 0, land = 0;
  const schedule = () => {
    const wait = last + PICK_MS - Date.now();
    clearTimeout(timer);
    if (wait <= 0) { last = Date.now(); pick(); }
    else timer = window.setTimeout(() => { last = Date.now(); pick(); }, wait);
  };
  for (const ev of ['move', 'moveend'] as const) map.on(ev, schedule);
  map.on('pitch', syncShown);
  map.on('sourcedata', (e) => { if (e.sourceId === 'terrain-dem' && e.tile) { terrainVersion++; schedule(); } });
  map.on('terrain', () => { terrainVersion++; schedule(); });
  map.on('idle', () => syncBases(true));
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
