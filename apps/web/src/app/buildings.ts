// WebGL2 custom layer streaming swissBUILDINGS3D 3.0 cells with route see-through mask (docs/map-terrain.md)
import { rulesUrl, rulesNow, loadRules } from '../rules.ts';
import * as maplibregl from 'maplibre-gl';
import { CHECK_STYLES, map } from './map.ts';
import { drawnLand, drawnLandVersion, orderButModels, overDraped, ramp } from './terrain.ts';
import { ROUTE_FC, transitView } from './journey-map.ts';
import { uncut } from './journey-steps.ts';
import { followCamOn } from './follow-cam.ts';
import { tripHere } from './tracking.ts';
import { currentTheme } from '../theme.ts';
import { SETTINGS } from '../settings.ts';
import { lookIs13 } from '../shell/look.ts';
import { aim, bindCut, cutVersion, isCutAt, meetsCut, pixelwise, twin } from './levels/cut.ts';
import { HOUSES, is3dWanted, level, onLevel, when3dWanted } from './map13-pace.ts';
import { clamp, distM, metresPerPixel, type LngLat } from '../geo.ts';
import {
  BUILDINGS_BASE,
  EmptyCells,
  FOOT,
  FOOT_POINTS,
  PART_BUILDINGS,
  behindEye,
  boxDistance,
  cellsAround,
  cellsUnder,
  datasetOf,
  datasetTilesets,
  footGround,
  mercatorLngLat,
  mercatorMetres,
  pickCells,
  tileBytes,
  type BuildingTile,
  type Cell,
  type Dataset,
} from '../building-tiles.ts';
import type { BuildingsAbort, BuildingsAnswer, BuildingsAsk, BuildingsDecoderAsk } from './buildings-worker.ts';
declare const __BUILDINGS_WORKER__: string | undefined,
  __DRACO_JS__: string | undefined,
  __DRACO_WASM__: string | undefined,
  __STATION_BUILDINGS__: string | undefined;

export const LAYER = 'buildings',
  RISE_MS = lookIs13() && matchMedia('(prefers-reduced-motion: reduce)').matches ? 1 : 450,
  STATION_MARK = 1e5,
  GONE_MARK = 4e5;
export const ease = (t: number) => t * t * (3 - 2 * t),
  risen = (from = MIN_ZOOM) => ramp(map.getPitch(), FLAT, RISEN) * ramp(map.getZoom(), from - 0.5, from + 0.5);
const XRAY_LAYER = 'xray',
  MIN_ZOOM = 15,
  FLAT = 3,
  RISEN = 16,
  RADIUS = 1100,
  RADIUS_MIN = 420,
  RADIUS_MAX = 1500,
  MAX_CELLS = 64,
  MIN_CELL_PX = 36;
const SAVE_RADIUS = 300,
  SAVE_CELLS = 12,
  MAX_TRIANGLES = 320_000,
  KEEP_CELLS = 140,
  KEEP_BYTES = 28e6,
  PICK_MS = 300,
  PARALLEL = 4,
  UPLOAD_BYTES = 400_000;
const RETRY_MS = 20000,
  TILESET_TIMEOUT = 20000,
  DECODER_TRIES = 3,
  SKIRT = 15,
  GROUND_STEP = 40,
  BASES_MS = 2,
  PLACING_MS = 2000,
  ROUTE_REACH = 1.1 + 1 / 3;
const SEE_THROUGH = 0.7,
  HIDDEN = 0.36,
  MASK_WIDTH = 22;
type PartMeta = {
  centers: Float32Array;
  lowest: Float32Array;
  bases: Float32Array;
  keys: Float64Array;
  /** Those a level of a station reaches under while one looks at it: for which one, and a mark for each. */
  open?: { of: number; marks: Float32Array };
};
type GpuPart = { vao: WebGLVertexArrayObject; vb: WebGLBuffer; ib: WebGLBuffer; count: number };
type RouteSegs = {
  origin: LngLat;
  data: Float32Array;
  features: unknown;
  lines: LngLat[][];
  terrain: number;
  radius: number;
};
type VaoSpec = readonly [
  buf: WebGLBuffer,
  loc: number,
  size: number,
  type: number,
  stride: number,
  off: number,
  div?: number,
];
type DropBag = {
  vao?: WebGLVertexArrayObject[];
  buf?: (WebGLBuffer | null)[];
  prog?: (Program | null)[];
  fbo?: WebGLFramebuffer[];
  tex?: WebGLTexture[];
};
interface Tile {
  cell: Cell;
  state: 'waiting' | 'loading' | 'ready' | 'none' | 'failed';
  data?: BuildingTile;
  gpu?: GpuPart[];
  parts: PartMeta[];
  basesFor: string;
  partial?: boolean;
  placing?: { key: string; begun: number; k: number; b: number; low: number; high: number; partial: boolean };
  low: number;
  high: number;
  top: number;
  triangles: number;
  bytes: number;
  born: number;
  used: number;
  eyeDist: number;
  retryAt?: number;
  ask?: number;
  aborted?: boolean;
  m?: Float32Array;
  lift?: number;
  crossed?: boolean;
  box?: Float64Array;
}
const tiles = new Map<string, Tile>(),
  empty = new EmptyCells(),
  covered = new Set<string>(),
  waiting = new Map<number, (a: BuildingsAnswer) => void>();
const timers: Record<string, number> = {},
  loaders = { ds: { p: null as Promise<void> | null, at: 0 }, st: { p: null as Promise<void> | null, at: 0 } };
const local = new Float64Array(16),
  matrix = new Float32Array(16),
  screenBox = new Float64Array(4);
const centerLL = (): LngLat => ((c) => [c.lng, c.lat])(map.getCenter());
const newTile = (cell: Cell, used: number): Tile => ({
  cell,
  state: 'waiting',
  parts: [],
  basesFor: '',
  low: 0,
  high: 0,
  top: 0,
  triangles: 0,
  bytes: 0,
  born: 0,
  used,
  eyeDist: 0,
});
const S = {
  wanted: [] as Tile[],
  emptyInView: 0,
  datasets: null as Dataset[] | null,
  emptyDb: null as Promise<IDBDatabase | null> | null,
  broken: null as string | null,
  noDecoder: false,
  worker: undefined as Worker | null | undefined,
  nextId: 1,
  workerRetryAt: 0,
  decoderOk: false,
  decoderAsked: false,
  decoderFails: 0,
  decoderRetryAt: 0,
  loading: 0,
  stationKeys: null as Float64Array | null,
  stationsVersion: 0,
  terrainVersion: 0,
  gl: null as WebGL2RenderingContext | null,
  corners: null as WebGLBuffer | null,
  prog: null as Program | null,
  seeProg: null as Program | null,
  maskProg: null as Program | null,
  mask: null as { fbo: WebGLFramebuffer; tex: WebGLTexture; w: number; h: number } | null,
  routeSegs: null as RouteSegs | null,
  route: null as {
    vao: WebGLVertexArrayObject;
    buffer: WebGLBuffer;
    count: number;
    origin: LngLat;
    of: RouteSegs;
  } | null,
  frame: [] as Tile[],
  masked: false,
  sinceUpload: false,
};
const arm = (name: string, ms: number, fn?: () => void, replace = false) => {
  if (ms < 0 || replace) clearTimeout(timers[name]);
  ms < 0
    ? delete timers[name]
    : (!timers[name] || replace) && (timers[name] = window.setTimeout(() => (delete timers[name], fn?.()), ms));
};
async function fetchTimed(url: string): Promise<Response> {
  const stop = new AbortController(),
    timer = setTimeout(
      () => stop.abort(new Error(`${url}: no answer in ${TILESET_TIMEOUT / 1000} s`)),
      TILESET_TIMEOUT,
    );
  const r = await fetch(url, { signal: stop.signal }).finally(() => clearTimeout(timer));
  return r.ok ? r : Promise.reject(new Error(`${url}: ${r.status}`));
}
const fetchJson = (url: string) => fetchTimed(url).then((r) => r.json());
const idbReq = <T>(req: IDBRequest<T>) =>
  new Promise<T | null>((res) => Object.assign(req, { onsuccess: () => res(req.result), onerror: () => res(null) }));
function emptyIdb(put?: string[]): Promise<string[] | null> {
  S.emptyDb ||= Promise.resolve()
    .then(() =>
      ((req) => idbReq(Object.assign(req, { onupgradeneeded: () => req.result.createObjectStore('kept') })))(
        indexedDB.open('santiago-buildings', 1),
      ),
    )
    .catch(() => null);
  return S.emptyDb
    .then(async (d) =>
      ((s) => s && idbReq(put ? s.put(put, 'empty') : s.get('empty')))(
        d?.transaction('kept', put ? 'readwrite' : 'readonly').objectStore('kept'),
      ),
    )
    .then((r) => (!put && Array.isArray(r) ? (r as string[]) : null))
    .catch(() => null);
}
const loadOnce = (
  slot: { p: Promise<void> | null; at: number },
  has: boolean,
  retryMs: number,
  label: string,
  run: () => Promise<void>,
  onErr?: () => void,
) =>
  !has &&
  !slot.p &&
  Date.now() >= slot.at &&
  (slot.p = run()
    .catch((e: unknown) => ((slot.at = Date.now() + retryMs), onErr?.(), console.warn(`Buildings in 3D: ${label}`, e)))
    .finally(() => (slot.p = null)));
const draco = () => ({
  rules: rulesUrl(),
  js: new URL(__DRACO_JS__!, document.baseURI).href,
  wasm: new URL(__DRACO_WASM__!, document.baseURI).href,
});
function resetWorker(crash: boolean) {
  S.worker?.terminate();
  const asked = [...waiting];
  waiting.clear();
  Object.assign(S, {
    worker: undefined,
    decoderOk: false,
    decoderAsked: false,
    ...(crash ? { workerRetryAt: Date.now() + RETRY_MS } : { loading: 0 }),
  });
  if (crash) return asked.forEach(([id, answer]) => answer({ id, error: 'the worker stopped' }));
  tiles.forEach((t) => t.state === 'loading' && (t.state = 'waiting'));
  Object.keys(timers).forEach((k) => arm(k, -1));
  freeAll();
}
function startWorker(): Worker | null {
  if (S.worker !== undefined || Date.now() < S.workerRetryAt) return S.worker ?? null;
  try {
    S.worker =
      typeof __BUILDINGS_WORKER__ === 'string' && typeof __DRACO_JS__ === 'string' && window.Worker
        ? new Worker(new URL(__BUILDINGS_WORKER__, document.baseURI))
        : null;
  } catch {
    S.worker = null;
  }
  const w = S.worker;
  return (
    w &&
    Object.assign(w, {
      onmessage: (e: MessageEvent<BuildingsAnswer>) =>
        ((cb) => (waiting.delete(e.data.id), cb?.(e.data)))(waiting.get(e.data.id)),
      onerror: (e: ErrorEvent) => (e.preventDefault(), S.worker === w && resetWorker(true)),
    })
  );
}
const giveUp = (why: string) => (
  console.warn('Buildings in 3D: off:', (Object.assign(S, { broken: why, wanted: [] }), why)),
  resetWorker(false),
  syncShown()
);
const decoderFailed = (why: string) =>
  ++S.decoderFails >= DECODER_TRIES
    ? ((S.noDecoder = !S.broken), giveUp(`Draco's decoder: ${why}`))
    : arm(
        'decoder',
        (S.decoderRetryAt = Date.now() + RETRY_MS * 2 ** (S.decoderFails - 1)) - Date.now() + 100,
        pump,
        true,
      );
// Given up for the decoder only: tried afresh (shaders that did not build stay off for the visit)
const decoderAgain = () =>
  S.noDecoder && Object.assign(S, { broken: null, noDecoder: false, decoderFails: 0, decoderRetryAt: 0 });
const retryLater = () =>
  ((now) =>
    ((at) => arm('retry', at < Infinity ? at - now + 100 : -1, pump, true))(
      S.wanted.reduce(
        (m, t) => (t.state === 'failed' && (t.retryAt ?? 0) > now ? Math.min(m, t.retryAt!) : m),
        Infinity,
      ),
    ))(Date.now());
const askWorker = (
  w: Worker,
  msg: Omit<BuildingsDecoderAsk, 'id'> | Omit<BuildingsAsk, 'id'>,
  cb: (a: BuildingsAnswer) => void,
) => ((id) => (waiting.set(id, cb), w.postMessage({ ...msg, id }), id))(S.nextId++);
function onTileAnswer(t: Tile, a: BuildingsAnswer) {
  const aborted = t.aborted;
  [S.loading, t.ask, t.aborted] = [S.loading - 1, undefined, false];
  if ('error' in a) {
    if (a.decoder) return decoderFailed((([t.state, S.decoderOk] = ['waiting', false]), a.error));
    aborted
      ? (t.state = 'waiting')
      : (([t.state, t.retryAt] = ['failed', Date.now() + RETRY_MS]),
        retryLater(),
        console.warn('Buildings in 3D:', a.error));
  } else if (!a.tile?.parts.length) {
    t.state = 'none';
    if (empty.add(t.cell.url)) arm('save', 3000, () => void emptyIdb(empty.list()), true);
    if (S.wanted.includes(t)) arm('repick', 50, pick);
  } else ready(t, a.tile);
  return (pump(), map.triggerRepaint());
}
function pump() {
  if (S.broken || !on() || document.hidden || !S.wanted.length) return;
  const pause = Math.max(S.decoderRetryAt, S.workerRetryAt) - Date.now();
  if (pause > 0) return arm('decoder', pause + 100, pump);
  const w = startWorker();
  if (!w) return;
  if (!S.decoderOk)
    return void (
      !S.decoderAsked &&
      ((S.decoderAsked = true),
      askWorker(
        w,
        { type: 'buildings-decoder', draco: draco() },
        (a) => ((S.decoderAsked = false), 'error' in a ? decoderFailed(a.error) : ((S.decoderOk = true), pump())),
      ))
    );
  for (const t of [...S.wanted].sort((a, b) => a.cell.level - b.cell.level)) {
    if (S.loading >= PARALLEL) break;
    if (t.state === 'failed' && Date.now() >= (t.retryAt ?? 0)) t.state = 'waiting';
    if (t.state === 'waiting')
      ([t.state, t.aborted, S.loading] = ['loading', false, S.loading + 1]),
        (t.ask = askWorker(w, { type: 'buildings', url: t.cell.url, origin: t.cell.center, draco: draco() }, (a) =>
          onTileAnswer(t, a),
        ));
  }
  retryLater();
}
function ready(t: Tile, data: BuildingTile) {
  Object.assign(t, {
    state: 'ready',
    data,
    basesFor: '',
    placing: undefined,
    top: data.top,
    triangles: data.triangles,
    bytes: tileBytes(data),
    born: performance.now(),
    parts: data.parts.map((p) => ({
      centers: p.centers,
      lowest: p.lowest,
      keys: p.keys,
      bases: new Float32Array(Math.ceil(p.centers.length / 8) * 4),
    })),
  });
  if (!(S.sinceUpload = true) || !S.datasets) return;
  let more = false;
  for (const key of cellsUnder(
    S.datasets,
    t.cell,
    t.parts.map((p) => p.centers),
  ))
    if (!covered.has(key) && covered.add(key)) {
      if (covered.size > 20000) covered.delete(covered.values().next().value!);
      more ||= S.wanted.some((w) => w.cell.key === key && w.state !== 'ready');
    }
  if (more) arm('repick', 50, pick);
}
const isEmpty = (c: Cell, t = tiles.get(c.key)) =>
  t?.state !== 'ready' && (t?.state === 'none' || empty.has(c.url) || covered.has(c.key));
const lean = () =>
  ((c) =>
    (!!c && (!!c.saveData || /^(slow-2g|2g|3g)$/.test(c.effectiveType ?? ''))) ||
    (stats.ride ?? (followCamOn() && !!tripHere()?.onRide)))(
    (navigator as { connection?: { saveData?: boolean; effectiveType?: string } }).connection,
  );
const on = () => SETTINGS.prefs().buildings3d,
  radius = () => (lean() ? SAVE_RADIUS : clamp(RADIUS * 2 ** (16 - map.getZoom()), RADIUS_MIN, RADIUS_MAX) * share());
/** Less than all of it where the new look's pictures come too slowly (without the switch nothing counts them: always 1). */
const share = () => HOUSES[level()];
/** The map's height in points: asked of the page in every picture it would have it laid out each time. */
let tall = 0;
map.on('resize', () => (tall = 0));
export function eye(): { east: number; north: number; up: number; focal: number } {
  const focal = (tall ||= map.getCanvas().clientHeight) / 2 / Math.tan((map.getVerticalFieldOfView() * Math.PI) / 360);
  const pitch = (map.getPitch() * Math.PI) / 180,
    bearing = (map.getBearing() * Math.PI) / 180;
  const d = focal * metresPerPixel(map.getCenter().lat, map.getZoom()),
    sp = Math.sin(pitch);
  return {
    east: -Math.sin(bearing) * d * sp,
    north: -Math.cos(bearing) * d * sp,
    up: map.getCenterElevation() + d * Math.cos(pitch),
    focal,
  };
}
function pick() {
  if (S.broken || transitView || !on() || map.getPitch() <= FLAT || map.getZoom() < MIN_ZOOM - 0.5)
    return (S.wanted.length && ((S.wanted = []), syncShown()), void (!on() && resetWorker(false)));
  if (document.hidden || !is3dWanted()) return;
  loadOnce(loaders.ds, !!S.datasets, 30000, 'no tilesets', async () => {
    const known = (
      await Promise.all(
        datasetTilesets(await fetchJson(BUILDINGS_BASE + 'tileset.json')).map(async ({ name, url }) =>
          datasetOf(name, url, await fetchJson(url)),
        ),
      )
    ).filter((d): d is Dataset => !!d);
    const saved = await emptyIdb();
    return (saved && empty.load(saved, known), (S.datasets = known), pick());
  });
  loadOnce(
    loaders.st,
    !!S.stationKeys,
    RETRY_MS,
    "the stations' buildings:",
    async () => {
      const url = new URL(
        typeof __STATION_BUILDINGS__ === 'string' ? __STATION_BUILDINGS__ : 'station-buildings.bin',
        document.baseURI,
      ).href;
      [S.stationKeys, S.stationsVersion] = [
        new Float64Array(await (await fetchTimed(url)).arrayBuffer()),
        S.stationsVersion + 1,
      ];
      return (syncBases(true), map.triggerRepaint());
    },
    () => window.setTimeout(pick, RETRY_MS + 50),
  );
  if (!S.datasets) return;
  if (!rulesNow()) {
    void loadRules().then(pick, retryLater);
    return;
  }
  const t0 = performance.now(),
    at = centerLL(),
    r = radius(),
    fetchR = r * (map.isMoving() ? 0.55 : 1),
    cam = eye(),
    save = lean();
  const { clientWidth: w, clientHeight: h } = map.getCanvas(),
    dz = cam.up - map.getCenterElevation(),
    lookLen = Math.hypot(cam.east, cam.north, dz) || 1;
  const look: [number, number, number] = [-cam.east / lookLen, -cam.north / lookLen, -dz / lookLen],
    maybe: Cell[] = [];
  S.emptyInView = 0;
  for (const cell of cellsAround(S.datasets, at, r))
    isEmpty(cell)
      ? S.emptyInView++
      : (fetchR === r ||
          ['ready', 'loading'].includes(tiles.get(cell.key)?.state ?? '') ||
          boxDistance(cell, at) <= fetchR) &&
        maybe.push(cell);
  const picked = pickCells(
    maybe,
    (cell) => {
      const [x0, y0] = mercatorMetres(at, [cell.west, cell.south]),
        [x1, y1] = mercatorMetres(at, [cell.east, cell.north]);
      const off = (x: number, y: number) => Math.hypot(x - clamp(x, x0, x1), y - clamp(y, y0, y1));
      const ground = map.queryTerrainElevation(cell.center) ?? map.getCenterElevation(),
        eyeDist = Math.hypot(off(cam.east, cam.north), ground - cam.up);
      if (behindEye(x0, y0, x1, y1, ground - cell.size / 2, [cam.east, cam.north, cam.up], look))
        return { eyeDist, onScreen: false };
      const rank = save ? off(0, 0) : eyeDist;
      if (x0 <= 0 && x1 >= 0 && y0 <= 0 && y1 >= 0) return { eyeDist, rank, onScreen: true };
      const p = map.project(cell.center),
        margin = (cell.size * cam.focal) / Math.max(1, eyeDist);
      return { eyeDist, rank, onScreen: p.x > -margin && p.x < w + margin && p.y > -margin && p.y < h + margin };
    },
    { focalPx: cam.focal, minPx: MIN_CELL_PX, maxCells: save ? SAVE_CELLS : MAX_CELLS },
  ).sort((a, b) => a.eyeDist - b.eyeDist);
  const now = performance.now(),
    want = new Set(
      (S.wanted = picked.map((cell) =>
        Object.assign(tiles.get(cell.key) ?? tiles.set(cell.key, newTile(cell, now)).get(cell.key)!, {
          used: now,
          eyeDist: cell.eyeDist,
        }),
      )),
    ),
    kept: Tile[] = [];
  for (const t of tiles.values())
    if (!want.has(t))
      t.state !== 'loading'
        ? kept.push(t)
        : t.ask !== undefined &&
          !t.aborted &&
          ((t.aborted = true), S.worker?.postMessage({ type: 'buildings-abort', id: t.ask } satisfies BuildingsAbort));
  let n = S.wanted.length,
    bytes = S.wanted.reduce((s, t) => s + t.bytes, 0);
  for (const t of kept.sort((a, b) => b.used - a.used))
    t.state !== 'ready' || n + 1 > KEEP_CELLS || bytes + t.bytes > KEEP_BYTES
      ? (free(t), tiles.delete(t.cell.key))
      : ([n, bytes] = [n + 1, bytes + t.bytes]);
  pump();
  syncShown();
  if (S.wanted.length) syncRoute(at, r);
  stats.pickMs += performance.now() - t0;
}
function glDrop(g: WebGL2RenderingContext | null, r: DropBag) {
  if (!g || g.isContextLost()) return;
  for (const [m, xs] of [
    ['deleteVertexArray', r.vao],
    ['deleteBuffer', r.buf],
    ['deleteProgram', r.prog?.map((p) => p?.p)],
    ['deleteFramebuffer', r.fbo],
    ['deleteTexture', r.tex],
  ] as const)
    xs?.forEach((x) => x && (g[m] as (o: unknown) => void)(x));
}
const free = (t: Tile) => (
  t.gpu && glDrop(S.gl, { vao: t.gpu.map((p) => p.vao), buf: t.gpu.flatMap((p) => [p.vb, p.ib]) }),
  void (t.gpu = undefined)
);
const freeAll = () => (tiles.forEach(free), tiles.clear(), void (S.frame = []));
const unmarked = (base: number) =>
  ((b) => (b > STATION_MARK / 2 ? b - STATION_MARK : b))(base > GONE_MARK / 2 ? base - GONE_MARK : base);
/** The houses in whose place something else stands (the landmarks: src/app/model-layer.ts), from the next picture on. */
const replaced = new Set<number>();
export function replaceHouses(keys: Iterable<number>, gone: boolean) {
  const now = new Set([...keys].filter((k) => k && replaced.has(k) !== gone));
  if (!now.size) return;
  for (const k of now) gone ? replaced.add(k) : replaced.delete(k);
  for (const t of tiles.values())
    for (const p of t.parts) p.keys.forEach((k, b) => now.has(k) && (p.bases[b] += (gone ? 1 : -1) * GONE_MARK));
}
function isStation(key: number): boolean {
  const k = S.stationKeys;
  for (let lo = 0, hi = (k?.length ?? 0) - 1, mid = 0; key && lo <= hi; k![mid] < key ? (lo = mid + 1) : (hi = mid - 1))
    if (k![(mid = (lo + hi) >> 1)] === key) return true;
  return false;
}
const basesKey = () => `${S.terrainVersion}/${S.stationsVersion}`;
const urgent = (t: Tile) =>
  !t.basesFor ||
  !t.basesFor.endsWith(`/${S.stationsVersion}`) ||
  (!!t.partial && !t.basesFor.startsWith(`${S.terrainVersion}/`));
function placeBases(t: Tile, until: number): string | null {
  if (!map.terrain) return null;
  const c = t.cell,
    land = drawnLand(),
    o = maplibregl.MercatorCoordinate.fromLngLat(c.center, 0),
    s = o.meterInMercatorCoordinateUnits();
  const hx = mercatorMetres(c.center, [c.east, c.center[1]])[0],
    hy = mercatorMetres(c.center, [c.center[0], c.north])[1];
  const nx = Math.ceil((2 * hx) / GROUND_STEP) + 1,
    ny = Math.ceil((2 * hy) / GROUND_STEP) + 1;
  let g: Float64Array | null = null,
    partial = false;
  const sample = (i: number, j: number, at = j * nx + i) =>
    ((v) => (!v && (partial = true), v))(
      Number.isNaN(g![at])
        ? (g![at] =
            map.queryTerrainElevation([
              c.west + ((c.east - c.west) * i) / (nx - 1),
              c.south + ((c.north - c.south) * j) / (ny - 1),
            ]) ?? 0)
        : g![at],
    );
  const bilerp = (
    u: number,
    v: number,
    i = Math.min(nx - 2, Math.floor(u)),
    j = Math.min(ny - 2, Math.floor(v)),
    fu = u - i,
    fv = v - j,
  ) => (
    (g ??= new Float64Array(nx * ny).fill(NaN)),
    (sample(i, j) * (1 - fu) + sample(i + 1, j) * fu) * (1 - fv) +
      (sample(i, j + 1) * (1 - fu) + sample(i + 1, j + 1) * fu) * fv
  );
  const ground = (x: number, y: number, u = ((x / hx + 1) / 2) * (nx - 1), v = ((y / hy + 1) / 2) * (ny - 1)) =>
    ((e) => (!e && (partial = true), e))(
      land?.(o.x + x * s, o.y - y * s) ??
        (u < 0 || v < 0 || u > nx - 1 || v > ny - 1
          ? (map.queryTerrainElevation(mercatorLngLat(c.center, x, y)) ?? 0)
          : bilerp(u, v)),
    );
  const now = performance.now();
  const at = (t.placing =
    t.placing?.key.endsWith(`/${S.stationsVersion}`) && now - t.placing.begun <= PLACING_MS
      ? t.placing
      : { key: basesKey(), begun: now, k: 0, b: 0, low: Infinity, high: -Infinity, partial: false });
  for (let done = 0; at.k < t.parts.length; at.k++, at.b = 0)
    for (const part = t.parts[at.k], n = part.centers.length / 2; at.b < n; at.b++) {
      if (++done % 16 === 0 && performance.now() > until) return ((at.partial ||= partial), null);
      const base = footGround(part.lowest, at.b, ground);
      part.bases[at.b] =
        base + (isStation(part.keys[at.b]) ? STATION_MARK : 0) + (replaced.has(part.keys[at.b]) ? GONE_MARK : 0);
      [at.low, at.high] = [Math.min(at.low, base), Math.max(at.high, base)];
      if (t.basesFor) [t.low, t.high] = [Math.min(t.low, base), Math.max(t.high, base)];
    }
  t.placing = undefined;
  if (at.low > at.high) at.low = at.high = ground(0, 0);
  return (([t.low, t.high, t.partial] = [at.low, at.high, at.partial || partial]), at.key);
}
function syncBases(all: boolean) {
  if (!map.terrain) return;
  const t0 = performance.now(),
    key = basesKey(),
    rank = (t: Tile) => (!t.basesFor ? 0 : urgent(t) ? 1 : 2);
  let changed = false,
    left = false;
  for (const t of S.wanted
    .filter((x) => x.state === 'ready' && x.basesFor !== key && (all || rank(x) < 2))
    .sort((a, b) => rank(a) - rank(b))) {
    const done = performance.now() - t0 > BASES_MS ? null : placeBases(t, t0 + BASES_MS);
    if (done === null && (left = true)) break;
    [t.basesFor, changed] = [done!, true];
  }
  stats.basesMs = Math.max(stats.basesMs, performance.now() - t0);
  if (changed || (left && !all)) map.triggerRepaint();
  if (left && all) arm('bases', 0, () => syncBases(true));
}
/** The route's lines above ground, whole. */
const maskLines = () =>
  ROUTE_FC.features
    .flatMap(({ geometry: g, properties: p }) =>
      g.type !== 'LineString' || (p.kind !== 'ride' && p.kind !== 'walk') || p.under
        ? []
        : [uncut.get(g.coordinates as LngLat[]) ?? (g.coordinates as LngLat[])],
    )
    .filter((l) => l.length);
/** Whether the route is still the one worked out: a redraw for how far you are makes new features of the same lines. */
export function routeKept(s: Omit<RouteSegs, 'origin' | 'data' | 'radius'>): boolean {
  if (s.features === ROUTE_FC.features) return true;
  if (s.terrain !== S.terrainVersion) return false; // (the land came since: its heights are due)
  const lines = maskLines(),
    same = (a: LngLat[], b: LngLat[]) => a === b || (a.length === b.length && a.every((p, i) => p === b[i]));
  if (lines.length !== s.lines.length || !lines.every((l, i) => same(l, s.lines[i]))) return false;
  return ((s.features = ROUTE_FC.features), true);
}
export function syncRoute(at: LngLat, r: number) {
  const s = S.routeSegs,
    far = s ? distM(s.origin, at) : 0;
  if (
    s &&
    routeKept(s) &&
    s.terrain === S.terrainVersion &&
    r <= s.radius * 1.1 &&
    far < Math.min(r, s.radius) / 3 &&
    far + r * 1.1 <= s.radius * ROUTE_REACH
  )
    return;
  const t0 = performance.now(),
    reach = r * ROUTE_REACH,
    out: number[] = [],
    cos0 = Math.cos((at[1] * Math.PI) / 180);
  const dLng = (reach * 1.1) / (111320 * cos0),
    dLat = (reach * 1.1) / 110540,
    [w, e, so, no] = [at[0] - dLng, at[0] + dLng, at[1] - dLat, at[1] + dLat];
  const pt = (p: LngLat) => [
    ...mercatorMetres(at, p),
    ((map.queryTerrainElevation(p) ?? 0) * cos0) / Math.cos((p[1] * Math.PI) / 180),
  ];
  const lines = maskLines();
  for (const line of lines) {
    for (let i = 1; i < line.length; i++) {
      const q = line[i - 1],
        p = line[i];
      if ((q[0] < w && p[0] < w) || (q[0] > e && p[0] > e) || (q[1] < so && p[1] < so) || (q[1] > no && p[1] > no))
        continue;
      const [x0, y0] = mercatorMetres(at, q),
        [x1, y1] = mercatorMetres(at, p),
        dx = x1 - x0,
        dy = y1 - y0,
        len2 = dx * dx + dy * dy;
      const t = len2 ? clamp(-(x0 * dx + y0 * dy) / len2, 0, 1) : 0;
      if (Math.hypot(x0 + dx * t, y0 + dy * t) > reach) continue;
      const n = Math.max(1, Math.ceil(Math.sqrt(len2) / 30)),
        atK = (k: number) => pt([q[0] + ((p[0] - q[0]) * k) / n, q[1] + ((p[1] - q[1]) * k) / n]);
      for (let k = 1, prev: number[] | null = null; k <= n; k++)
        Math.hypot(x0 + (dx * (k - 0.5)) / n, y0 + (dy * (k - 0.5)) / n) > reach + 30
          ? (prev = null)
          : ((b) => (out.push(...(prev ?? atK(k - 1)), ...b), (prev = b)))(atK(k));
    }
  }
  S.routeSegs = {
    origin: at,
    data: new Float32Array(out),
    features: ROUTE_FC.features,
    lines,
    terrain: S.terrainVersion,
    radius: r,
  };
  stats.routeMs = Math.max(stats.routeMs, performance.now() - t0);
}
const VS = `#version 300 es
precision highp float; uniform mat4 u_matrix; uniform vec4 u_base[${PART_BUILDINGS / 4}]; uniform float u_lift, u_skirt;
layout(location = 0) in vec4 a_pos; out vec3 v_pos; out float v_h; flat out float v_station;
void main() { bool foot = a_pos.w >= ${FOOT}.0; int b = int(a_pos.w + 0.5) - (foot ? ${FOOT} : 0);
  float base = u_base[b >> 2][b & 3]; if (base > ${GONE_MARK / 2}.0) { gl_Position = vec4(2.0, 2.0, 2.0, 1.0); return; } v_station = base > ${STATION_MARK / 2}.0 ? 1.0 : 0.0; base -= v_station * ${STATION_MARK}.0; float h = a_pos.z * 0.1 * u_lift;
  v_pos = vec3(a_pos.xy * 0.1, foot ? base - u_skirt : base + h); v_h = foot ? -u_skirt : h; gl_Position = u_matrix * vec4(v_pos, 1.0); }`;
/** As if of clay (?look=13), after the iPhone's BuildingShader, a little softer, as the edges are not softened here afterwards: one calm tone for walls and one for roofs, light from all of the sky and more from the sun's side,
 * darker where a wall meets the ground, and the two tones closer to each other far away, where houses of a few pixels would flicker. */
const CLAY = `uniform vec3 u_eye, u_wall, u_roof; const vec3 SUN = vec3(-0.3807, 0.4568, 0.8037);
vec3 shade(vec3 pos, float h) { vec3 d = cross(dFdx(pos), dFdy(pos)), away = u_eye - pos; float l = length(d); vec3 n = l > 1e-10 ? d / l : vec3(0.0, 0.0, 1.0);
  if (dot(n, away) < 0.0) n = -n; bool dark = u_roof.r < 0.5; float roof = smoothstep(0.2, 0.7, n.z), light = 0.5 + 0.5 * dot(n, SUN);
  float calm = 0.6 * smoothstep(0.5, 2.0, length(away) / 1300.0); roof = mix(roof, 0.6, calm); light = mix(light, 0.5 + 0.5 * SUN.z, calm);
  return mix(u_wall, u_roof, roof) * (1.0 - (dark ? 0.4 : 0.21) * (1.0 - light)) * (1.0 - (dark ? 0.34 : 0.15) * (1.0 - roof) * exp(-max(h, 0.0) / 5.0)); }`;
const look13 = lookIs13();
export const LIT = look13
  ? CLAY
  : `uniform vec3 u_eye, u_wall, u_roof; const vec3 LIGHT = vec3(-0.4472, 0.5367, 0.7155);
vec3 shade(vec3 pos, float h) { vec3 d = cross(dFdx(pos), dFdy(pos)); float l = length(d); vec3 n = l > 1e-10 ? d / l : vec3(0.0, 0.0, 1.0);
  if (dot(n, u_eye - pos) < 0.0) n = -n; float lit = max(dot(n, LIGHT), 0.0);
  return (n.z > 0.5 ? u_roof * (0.88 + 0.16 * lit) : u_wall * (0.74 + 0.34 * lit)) * mix(0.84, 1.0, smoothstep(0.0, 7.0, h)); }`;
const FS = `#version 300 es
precision highp float;
${LIT}
uniform vec3 u_ground; uniform vec2 u_middle, u_screen; uniform vec3 u_behind; uniform float u_radius, u_see, u_station; uniform sampler2D u_mask;
in vec3 v_pos; in float v_h; flat in float v_station; out vec4 fragColor;
float bayer(ivec2 p) { int[16] m = int[16](0,8,2,10,12,4,14,6,3,11,1,9,15,7,13,5); return (float(m[(p.x & 3) + (p.y & 3) * 4]) + 0.5) / 16.0; }
void main() {
#ifdef SEE_THROUGH
  if (texture(u_mask, gl_FragCoord.xy / u_screen).r * u_see > bayer(ivec2(gl_FragCoord.xy))) discard;
#endif
  vec3 c = shade(v_pos, v_h) * mix(1.0, u_station, v_station);
  fragColor = vec4(mix(c, u_ground, 0.65 * smoothstep(0.5, 1.0, length(v_pos.xy - u_middle) / u_radius)), 1.0);
#ifdef FAINTLY
  // What is behind comes on top by as much as it differs from the bare ground: the way, and nothing of the wall is lost
  float a = texture(u_mask, gl_FragCoord.xy / u_screen).r * u_see; fragColor = vec4(fragColor.rgb - a * u_behind, a);
#endif
}`;
const SEE_FS = FS.replace('\n', `\n#define ${look13 ? 'FAINTLY' : 'SEE_THROUGH'}\n`);
const MASK_VS = `#version 300 es
precision highp float; uniform mat4 u_matrix; uniform vec2 u_half; uniform float u_width, u_near;
layout(location = 0) in vec2 a_corner; layout(location = 1) in vec3 a_a; layout(location = 2) in vec3 a_b; out float v_across;
void main() { vec4 ca = u_matrix * vec4(a_a, 1.0), cb = u_matrix * vec4(a_b, 1.0);
  if (ca.w < u_near && cb.w < u_near) { gl_Position = vec4(2.0, 2.0, 2.0, 1.0); return; }
  if (ca.w < u_near) ca = mix(ca, cb, (u_near - ca.w) / (cb.w - ca.w)); if (cb.w < u_near) cb = mix(cb, ca, (u_near - cb.w) / (ca.w - cb.w));
  vec2 d = cb.xy / cb.w * u_half - ca.xy / ca.w * u_half, dir = length(d) > 1e-4 ? normalize(d) : vec2(1.0, 0.0), normal = vec2(-dir.y, dir.x);
  bool atA = a_corner.x < 0.5; vec4 c = atA ? ca : cb; vec2 off = normal * a_corner.y * u_width * 0.5 + dir * (atA ? -1.0 : 1.0) * u_width * 0.5;
  gl_Position = vec4(c.xy + off / u_half * c.w, 0.0, c.w); v_across = a_corner.y; }`;
const MASK_FS = `#version 300 es
precision mediump float; in float v_across; out vec4 fragColor; void main() { fragColor = vec4(1.0 - smoothstep(0.6, 1.0, abs(v_across))); }`;
export type Program = { p: WebGLProgram; u: Record<string, WebGLUniformLocation | null> };
const UNIFORMS = [
  'u_matrix',
  'u_base',
  'u_lift',
  'u_skirt',
  'u_eye',
  'u_wall',
  'u_roof',
  'u_ground',
  'u_middle',
  'u_radius',
  'u_mask',
  'u_screen',
  'u_see',
  'u_station',
  'u_behind',
];
const grey = (hex: number): [number, number, number] => [
  (hex >> 16) / 255,
  ((hex >> 8) & 255) / 255,
  (hex & 255) / 255,
];
const CLAY_LOOKS = {
  light: { wall: grey(0xe5e5e5), roof: grey(0xffffff), ground: grey(0xf8f8f8), station: 0.985 },
  dark: { wall: grey(0x323436), roof: grey(0x4a4c4e), ground: grey(0x151515), station: 1.01 },
};
export const LOOKS = look13
  ? CLAY_LOOKS
  : ({
      light: { wall: [0.925, 0.918, 0.905], roof: [0.83, 0.815, 0.795], ground: [0.95, 0.945, 0.93], station: 0.84 },
      dark: { wall: [0.25, 0.275, 0.335], roof: [0.17, 0.185, 0.225], ground: [0.12, 0.13, 0.16], station: 1.5 },
    } as const);
/** Over the photo in the new look: plaster and roofs of the tone the photos have in the middle of a village, in both themes (the iPhone takes each roof's from the photo itself). */
export const ON_PHOTO = {
  wall: [0.71, 0.7, 0.67],
  roof: [0.63, 0.6, 0.57],
  ground: [0.45, 0.46, 0.41],
  station: 1.05,
} as const;
export const lookNow = () =>
  look13 && document.documentElement.dataset.mapView === 'satellite' ? ON_PHOTO : LOOKS[currentTheme()];
export function program(g: WebGL2RenderingContext, vs: string, fs: string, uniforms: string[]): Program {
  const p = g.createProgram()!;
  let built = false;
  try {
    for (const [type, src] of [
      [g.VERTEX_SHADER, vs],
      [g.FRAGMENT_SHADER, fs],
    ] as const) {
      const s = g.createShader(type)!;
      if (
        (g.attachShader(p, s), g.shaderSource(s, src), g.compileShader(s), !g.getShaderParameter(s, g.COMPILE_STATUS))
      )
        throw new Error(g.getShaderInfoLog(s) || 'shader');
    }
    if ((g.linkProgram(p), !g.getProgramParameter(p, g.LINK_STATUS)))
      throw new Error(g.getProgramInfoLog(p) || 'program');
    built = true;
  } finally {
    (g.getAttachedShaders(p) ?? []).forEach((s) => (g.detachShader(p, s), g.deleteShader(s))),
      !built && g.deleteProgram(p);
  }
  return { p, u: Object.fromEntries(uniforms.map((n) => [n, g.getUniformLocation(p, n)])) };
}
export const mul = (o: Float32Array, a: ArrayLike<number>, b: ArrayLike<number>) => {
  for (let c = 0; c < 4; c++)
    for (let r = 0; r < 4; r++)
      o[c * 4 + r] = a[r] * b[c * 4] + a[4 + r] * b[c * 4 + 1] + a[8 + r] * b[c * 4 + 2] + a[12 + r] * b[c * 4 + 3];
};
export const makeBuf = (
  g: WebGL2RenderingContext,
  data: AllowSharedBufferSource,
  target: number = g.ARRAY_BUFFER,
): WebGLBuffer => ((b) => (g.bindBuffer(target, b), g.bufferData(target, data, g.STATIC_DRAW), b))(g.createBuffer()!);
export function makeVao(
  g: WebGL2RenderingContext,
  specs: readonly VaoSpec[],
  index?: WebGLBuffer,
): WebGLVertexArrayObject {
  const vao = g.createVertexArray()!;
  g.bindVertexArray(vao);
  for (const [b, loc, size, type, stride, off, div] of specs)
    g.bindBuffer(g.ARRAY_BUFFER, b),
      g.enableVertexAttribArray(loc),
      g.vertexAttribPointer(loc, size, type, false, stride, off),
      div && g.vertexAttribDivisor(loc, div);
  if (index) g.bindBuffer(g.ELEMENT_ARRAY_BUFFER, index);
  return (g.bindVertexArray(null), vao);
}
export function placeAt(out: Float32Array, main: ArrayLike<number>, origin: LngLat, z = 0): void {
  const at = maplibregl.MercatorCoordinate.fromLngLat(origin, z),
    s = at.meterInMercatorCoordinateUnits();
  local.set([s, 0, 0, 0, 0, -s, 0, 0, 0, 0, s, 0, at.x, at.y, at.z, 1]);
  mul(out, main, local);
}
export function setUniforms(
  g: WebGL2RenderingContext,
  u: Program['u'],
  vals: Record<string, number | readonly number[] | Float32Array>,
) {
  for (const [k, v] of Object.entries(vals))
    if (u[k])
      typeof v === 'number'
        ? g.uniform1f(u[k], v)
        : v.length === 16
          ? g.uniformMatrix4fv(u[k], false, v)
          : g[v.length === 2 ? 'uniform2fv' : v.length === 3 ? 'uniform3fv' : 'uniform4fv'](u[k], v);
}
export function boxOnScreen(
  m: Float32Array,
  x0: number,
  y0: number,
  z0: number,
  x1: number,
  y1: number,
  z1: number,
  margin = 1,
  screen?: Float64Array,
): boolean {
  let left = 0,
    right = 0,
    below = 0,
    above = 0,
    behind = 0;
  screen?.set([Infinity, Infinity, -Infinity, -Infinity]);
  for (let i = 0; i < 8; i++) {
    const x = i & 1 ? x1 : x0,
      y = i & 2 ? y1 : y0,
      z = i & 4 ? z1 : z0,
      w = m[3] * x + m[7] * y + m[11] * z + m[15];
    if (w <= 0) behind++;
    else {
      const cx = (m[0] * x + m[4] * y + m[8] * z + m[12]) / w,
        cy = (m[1] * x + m[5] * y + m[9] * z + m[13]) / w;
      cx < -margin ? left++ : cx > margin && right++;
      cy < -margin ? below++ : cy > margin && above++;
      screen?.set([Math.min(screen[0], cx), Math.min(screen[1], cy), Math.max(screen[2], cx), Math.max(screen[3], cy)]);
    }
  }
  return behind ? behind < 8 && (screen?.set([-1, -1, 1, 1]), true) : left < 8 && right < 8 && below < 8 && above < 8;
}
export const setVisible = (id: string, visible: boolean) => {
  try {
    const v = visible ? 'visible' : 'none';
    if (map.getLayer(id) && (map.getLayoutProperty(id, 'visibility') ?? 'visible') !== v)
      map.setLayoutProperty(id, 'visibility', v, { validate: false });
  } catch {}
};
export function ensureLayer(
  id: string,
  layerSpec: maplibregl.LayerSpecification | maplibregl.CustomLayerInterface,
  before: string | undefined,
) {
  try {
    if (!map.getSource('route')) return false;
    !map.getLayer(id)
      ? map.addLayer(layerSpec, before)
      : before && ((order) => order[order.indexOf(before) - 1] !== id)(orderButModels(id)) && map.moveLayer(id, before);
    return true;
  } catch {
    return false;
  }
}
const useProg = (
  g: WebGL2RenderingContext,
  p: Program,
  vals: Record<string, number | readonly number[] | Float32Array>,
) => (g.useProgram(p.p), setUniforms(g, p.u, vals));
const glCaps = (g: WebGL2RenderingContext, en: number[], dis: number[]) => (
  en.forEach((c) => g.enable(c)), dis.forEach((c) => g.disable(c))
);
function maskBuffer(g: WebGL2RenderingContext) {
  const w = Math.ceil(g.drawingBufferWidth / 2),
    h = Math.ceil(g.drawingBufferHeight / 2);
  if (S.mask?.w === w && S.mask.h === h) return S.mask;
  if (S.mask) glDrop(g, { fbo: [S.mask.fbo], tex: [S.mask.tex] });
  const tex = g.createTexture()!,
    fbo = g.createFramebuffer()!;
  g.bindTexture(g.TEXTURE_2D, tex);
  g.texImage2D(g.TEXTURE_2D, 0, g.R8, w, h, 0, g.RED, g.UNSIGNED_BYTE, null);
  for (const [k, v] of [
    [g.TEXTURE_MIN_FILTER, g.LINEAR],
    [g.TEXTURE_MAG_FILTER, g.LINEAR],
    [g.TEXTURE_WRAP_S, g.CLAMP_TO_EDGE],
    [g.TEXTURE_WRAP_T, g.CLAMP_TO_EDGE],
  ])
    g.texParameteri(g.TEXTURE_2D, k, v);
  g.bindFramebuffer(g.FRAMEBUFFER, fbo);
  g.framebufferTexture2D(g.FRAMEBUFFER, g.COLOR_ATTACHMENT0, g.TEXTURE_2D, tex, 0);
  return (S.mask = { fbo, tex, w, h });
}
const gpuGone = () => tiles.forEach((t) => (free(t), t.state === 'ready' && !t.data && (t.state = 'waiting')));
const releaseOwn = (g: WebGL2RenderingContext | null) => (
  glDrop(g, {
    prog: [S.prog, S.seeProg, S.maskProg],
    buf: [S.corners, S.route?.buffer ?? null],
    vao: S.route ? [S.route.vao] : [],
    fbo: S.mask ? [S.mask.fbo] : [],
    tex: S.mask ? [S.mask.tex] : [],
  }),
  Object.assign(S, {
    prog: null,
    seeProg: null,
    maskProg: null,
    corners: null,
    mask: null,
    route: null,
    frame: [],
    masked: false,
  })
);
function setup(g: WebGL2RenderingContext): boolean {
  if (S.prog || S.broken || g.isContextLost()) return !!S.prog;
  try {
    // one at a time, so releaseOwn() frees those made before a failing one
    S.prog = program(g, VS, FS, UNIFORMS);
    S.seeProg = program(g, VS, SEE_FS, UNIFORMS);
    S.maskProg = program(g, MASK_VS, MASK_FS, ['u_matrix', 'u_half', 'u_width', 'u_near']);
    S.corners = makeBuf(g, new Float32Array([0, -1, 0, 1, 1, -1, 1, 1]));
    return true;
  } catch (e) {
    releaseOwn(g);
    if (!g.isContextLost()) {
      S.broken = `the shader: ${String(e)}`;
      setTimeout(() => giveUp(S.broken!));
    }
    return false;
  }
}
const timed = (key: 'maskMs' | 'renderMs', fn: () => void) => {
  const t0 = performance.now();
  try {
    fn();
  } finally {
    [stats[key], stats.frames] = [stats[key] + performance.now() - t0, stats.frames + (key === 'renderMs' ? 1 : 0)];
  }
};
const layer: maplibregl.CustomLayerInterface = {
  id: LAYER,
  type: 'custom',
  renderingMode: '3d',
  onAdd: (_map, g) => (
    S.gl === g && !g.isContextLost() ? releaseOwn(g) : (gpuGone(), releaseOwn(S.gl)),
    setup((S.gl = g)),
    void setTimeout(pick)
  ),
  onRemove: () => (gpuGone(), releaseOwn(S.gl), void (S.gl = null)),
  prerender: (g, args) => timed('maskMs', () => (setup(g) ? prepare(g, args) : void (S.frame = []))),
  render: (g) => timed('renderMs', () => draw(g)),
};
function prepare(g: WebGL2RenderingContext, args: maplibregl.CustomRenderMethodInput) {
  [S.frame, S.masked, stats.crossed] = [[], false, 0];
  if (!S.prog || transitView || !S.wanted.length || !map.terrain) return;
  const now = performance.now(),
    lift = risen();
  let budget = UPLOAD_BYTES,
    refetch = false,
    triangles = 0;
  for (const t of S.wanted)
    if (t.state === 'ready' && !t.gpu) {
      if (!t.data) [t.state, refetch] = ['waiting', true];
      else if (budget <= 0) {
        map.triggerRepaint();
        break;
      } else
        [budget, t.gpu, t.data, t.born] = [
          budget - t.bytes,
          t.data.parts.map((part) =>
            ((vb, ib) => ({
              vao: makeVao(g, [[vb, 0, 4, g.SHORT, 8, 0]], ib),
              vb,
              ib,
              count: part.indices.length,
            }))(makeBuf(g, part.positions), makeBuf(g, part.indices, g.ELEMENT_ARRAY_BUFFER)),
          ),
          undefined,
          now,
        ];
    }
  if (refetch) setTimeout(pump);
  if (lift < 0.01) return;
  const middle = centerLL(),
    r = radius(),
    most = MAX_TRIANGLES * share(),
    main = args.defaultProjectionData.mainMatrix;
  for (const t of S.wanted) {
    if (!t.gpu || !t.basesFor) continue;
    placeAt(matrix, main, t.cell.center);
    const half = t.cell.size / 2 + 30,
      sink = 1 - ramp(boxDistance(t.cell, middle), r * 0.85, r * 1.1);
    if (sink < 0.01 || !boxOnScreen(matrix, -half, -half, t.low - SKIRT, half, half, t.high + t.top, 1, screenBox))
      continue;
    if (triangles + t.triangles > most) break;
    triangles += t.triangles;
    (t.m ??= new Float32Array(16)).set(matrix);
    (t.box ??= new Float64Array(4)).set(screenBox);
    [t.lift, t.crossed] = [lift * sink * ease(Math.min(1, (now - t.born) / RISE_MS)), false];
    S.frame.push(t);
  }
  stats.triangles = triangles;
  if (S.frame.length) drawMask(g, args);
}
function crossings(main: ArrayLike<number>, near: number): boolean {
  if (!S.route || !S.routeSegs) return false;
  placeAt(matrix, main, S.route.origin);
  const d = S.routeSegs.data,
    m = matrix,
    pr = map.getPixelRatio();
  const padX = (2 * MASK_WIDTH * pr) / S.gl!.drawingBufferWidth,
    padY = (2 * MASK_WIDTH * pr) / S.gl!.drawingBufferHeight;
  let any = false,
    left = S.frame.length;
  const clip = (o: number): [number, number, number] => [
    m[0] * d[o] + m[4] * d[o + 1] + m[8] * d[o + 2] + m[12],
    m[1] * d[o] + m[5] * d[o + 1] + m[9] * d[o + 2] + m[13],
    m[3] * d[o] + m[7] * d[o + 1] + m[11] * d[o + 2] + m[15],
  ];
  const lerpNear = (a: number[], b: number[], f = (near - a[2]) / (b[2] - a[2])): [number, number, number] => [
    a[0] + (b[0] - a[0]) * f,
    a[1] + (b[1] - a[1]) * f,
    near,
  ];
  for (let i = 0; i < d.length && left; i += 6) {
    let a = clip(i),
      b = clip(i + 3);
    if (a[2] < near && b[2] < near) continue;
    if (a[2] < near) a = lerpNear(a, b);
    if (b[2] < near) b = lerpNear(b, a);
    const [ax, ay, bx, by] = [a[0] / a[2], a[1] / a[2], b[0] / b[2], b[1] / b[2]];
    const [x0, x1, y0, y1] = [
      Math.min(ax, bx) - padX,
      Math.max(ax, bx) + padX,
      Math.min(ay, by) - padY,
      Math.max(ay, by) + padY,
    ];
    if (x1 < -1 || x0 > 1 || y1 < -1 || y0 > 1) continue;
    for (const t of S.frame)
      if (!t.crossed && x1 >= t.box![0] && x0 <= t.box![2] && y1 >= t.box![1] && y0 <= t.box![3])
        [t.crossed, any, left] = [true, true, left - 1];
  }
  return any;
}
function drawMask(g: WebGL2RenderingContext, args: maplibregl.CustomRenderMethodInput) {
  if (!S.maskProg || map.getPitch() <= FLAT) return;
  if (!S.routeSegs || !routeKept(S.routeSegs))
    return arm('route', 0, () => (syncRoute(centerLL(), radius()), map.triggerRepaint()));
  if (S.route?.of !== S.routeSegs) {
    if (S.route) glDrop(g, { vao: [S.route.vao], buf: [S.route.buffer] });
    const d = S.routeSegs.data,
      buffer = d.length ? makeBuf(g, d) : null;
    S.route = buffer
      ? {
          vao: makeVao(g, [
            [S.corners!, 0, 2, g.FLOAT, 0, 0],
            [buffer, 1, 3, g.FLOAT, 24, 0, 1],
            [buffer, 2, 3, g.FLOAT, 24, 12, 1],
          ]),
          buffer,
          count: d.length / 6,
          origin: S.routeSegs.origin,
          of: S.routeSegs,
        }
      : null;
  }
  if (!S.route || !crossings(args.defaultProjectionData.mainMatrix, args.nearZ)) return;
  const buf = maskBuffer(g);
  g.bindFramebuffer(g.FRAMEBUFFER, buf.fbo);
  g.viewport(0, 0, buf.w, buf.h);
  glCaps(g, [g.BLEND], [g.DEPTH_TEST, g.STENCIL_TEST, g.CULL_FACE, g.SCISSOR_TEST]);
  g.colorMask(true, true, true, true);
  g.clearColor(0, 0, 0, 0);
  g.clear(g.COLOR_BUFFER_BIT);
  g.blendEquation(g.MAX);
  placeAt(matrix, args.defaultProjectionData.mainMatrix, S.route.origin);
  useProg(g, S.maskProg, {
    u_matrix: matrix,
    u_half: [buf.w / 2, buf.h / 2],
    u_width: (MASK_WIDTH * map.getPixelRatio()) / 2,
    u_near: args.nearZ,
  });
  g.bindVertexArray(S.route.vao);
  g.drawArraysInstanced(g.TRIANGLE_STRIP, 0, 4, S.route.count);
  g.bindVertexArray(null);
  g.blendEquation(g.FUNC_ADD);
  S.masked = true;
}
function draw(g: WebGL2RenderingContext) {
  if (!S.prog || !S.seeProg || !S.frame.length) return;
  const now = performance.now(),
    look = lookNow(),
    middle = centerLL(),
    r = radius(),
    cam = eye();
  glCaps(g, [g.DEPTH_TEST], [g.BLEND, g.CULL_FACE, g.STENCIL_TEST]);
  g.depthMask(true);
  let rising = false,
    crossed = 0;
  // (the houses before the way come first where it shines through them: only the ground is behind them then)
  for (const see of look13 ? [true, false] : [false, true]) {
    if (see && !(S.masked && S.mask)) continue;
    const own = see ? S.seeProg : S.prog,
      fs = see ? SEE_FS : FS,
      p = twin(g, see ? 'the houses before the way' : 'the houses', own, (cut) =>
        program(g, VS, pixelwise(fs), [...UNIFORMS, ...cut]),
      ),
      { u } = p;
    useProg(g, p, {
      u_skirt: SKIRT,
      u_wall: look.wall,
      u_roof: look.roof,
      u_station: look.station,
      u_ground: look.ground,
      u_radius: r,
      ...(see
        ? {
            u_see: look13 ? HIDDEN : SEE_THROUGH,
            u_behind: look.ground,
            u_screen: [g.drawingBufferWidth, g.drawingBufferHeight],
          }
        : {}),
    });
    if (see) g.activeTexture(g.TEXTURE0), g.bindTexture(g.TEXTURE_2D, S.mask!.tex), g.uniform1i(u.u_mask, 0);
    bindCut(g, p);
    const faintly = see && look13;
    for (const depth of faintly ? [true, false] : [false]) {
      // (their depth alone, then their nearest walls once each)
      if (faintly)
        g.colorMask(!depth, !depth, !depth, !depth),
          depth || (g.enable(g.BLEND), g.blendFuncSeparate(g.ONE, g.SRC_ALPHA, g.ZERO, g.ONE));
      for (const t of S.frame)
        if ((S.masked && !!t.crossed) === see) {
          if (see && !depth) crossed++;
          if (now - t.born < RISE_MS) rising = true;
          const [mx, my] = mercatorMetres(t.cell.center, middle);
          setUniforms(g, u, {
            u_matrix: t.m!,
            u_lift: t.lift!,
            u_middle: [mx, my],
            u_eye: [mx + cam.east, my + cam.north, cam.up],
          });
          aim(g, p, t.cell.center);
          t.gpu!.forEach(
            (part, k) => (
              g.uniform4fv(u.u_base, basesOf(t, t.parts[k])),
              g.bindVertexArray(part.vao),
              g.drawElements(g.TRIANGLES, part.count, g.UNSIGNED_SHORT, 0)
            ),
          );
        }
    }
    if (faintly) g.disable(g.BLEND);
  }
  g.bindVertexArray(null);
  stats.crossed = crossed;
  if (S.masked) stats.maskFrames++;
  if (rising || S.sinceUpload) (S.sinceUpload = false), map.triggerRepaint();
}
const shownBases = new Float32Array(PART_BUILDINGS);
/** A house a level reaches under goes whole, not in slices (the iPhone's `cutWhole`). */
function basesOf(t: Tile, p: PartMeta): Float32Array {
  if (!meetsCut(t.cell.center, t.cell.size)) return p.bases;
  if (p.open?.of !== cutVersion()) {
    const isOver = (x: number, y: number) => isCutAt(mercatorLngLat(t.cell.center, x, y)),
      feet = FOOT_POINTS * 2;
    const marks = p.bases.map((_, b) => {
      if (b * 2 >= p.centers.length) return 0;
      let is = isOver(p.centers[b * 2], p.centers[b * 2 + 1]);
      for (let k = b * feet; !is && k < (b + 1) * feet; k += 2) is = isOver(p.lowest[k], p.lowest[k + 1]);
      return is ? GONE_MARK : 0;
    });
    p.open = { of: cutVersion(), marks };
  }
  const { marks } = p.open;
  for (let b = 0; b < p.bases.length; b++) shownBases[b] = p.bases[b] + marks[b];
  return shownBases.subarray(0, p.bases.length);
}
const partBases = (p: PartMeta) => p.bases.subarray(0, p.centers.length / 2);
export const stats = {
  triangles: 0,
  renderMs: 0,
  maskMs: 0,
  pickMs: 0,
  frames: 0,
  basesMs: 0,
  routeMs: 0,
  crossed: 0,
  maskFrames: 0,
  ride: null as boolean | null,
  cells: () => S.wanted.length,
  worker: () => !!S.worker,
  loading: () => S.loading,
  broken: () => S.broken,
  empty: () => S.emptyInView,
  settled: () => S.wanted.every((t) => t.state === 'none' || t.state === 'failed' || (t.gpu && t.basesFor)),
  ready: () => S.wanted.filter((t) => t.gpu).length,
  gpuBytes: () => [...tiles.values()].reduce((s, t) => s + (t.gpu ? t.bytes : 0), 0),
  feet: () =>
    S.wanted
      .filter((t) => t.gpu && t.basesFor)
      .map((t) => ({
        box: [t.cell.west, t.cell.south, t.cell.east, t.cell.north],
        dataset: t.cell.dataset,
        lowest: t.parts.flatMap((p) =>
          Array.from({ length: p.lowest.length / (FOOT_POINTS * 2) }, (_, b) => {
            let best: LngLat | null = null,
              low = Infinity;
            footGround(p.lowest, b, (x, y) =>
              ((pt) => ((e) => (e < low && ([low, best] = [e, pt]), e))(map.queryTerrainElevation(pt) ?? 0))(
                mercatorLngLat(t.cell.center, x, y),
              ),
            );
            return best!;
          }),
        ),
        middles: t.parts.flatMap((p) =>
          Array.from({ length: p.centers.length / 2 }, (_, b) =>
            mercatorLngLat(t.cell.center, p.centers[b * 2], p.centers[b * 2 + 1]),
          ),
        ),
        bases: t.parts.flatMap((p) => Array.from(partBases(p), unmarked)),
        stations: t.parts.flatMap((p) => Array.from(partBases(p), (b) => b % GONE_MARK > STATION_MARK / 2)),
      })),
  datasets: () =>
    S.wanted.reduce<Record<string, { cells: number; drawn: number }>>(
      (n, t) =>
        ((d) => (([d.cells, d.drawn] = [d.cells + 1, d.drawn + (t.gpu ? 1 : 0)]), n))(
          (n[t.cell.dataset] ??= { cells: 0, drawn: 0 }),
        ),
      {},
    ),
  states: () =>
    S.wanted.reduce<Record<string, number>>(
      (n, t) =>
        ((k) => ((n[k] = (n[k] ?? 0) + 1), n))(
          t.state + (t.gpu ? '+gpu' : '') + (t.state === 'ready' && !t.basesFor ? '-bases' : ''),
        ),
      {},
    ),
};
if (CHECK_STYLES) (window as unknown as { buildings3d?: typeof stats }).buildings3d = stats;
const syncShown = () => setVisible(LAYER, !!S.wanted.length && map.getPitch() > FLAT);
const addLayer = () =>
  ensureLayer(LAYER, layer, map.getLayer(XRAY_LAYER) ? XRAY_LAYER : overDraped(LAYER, 'bridges')) && syncShown();
export function start() {
  let last = 0,
    timer = 0,
    land = 0;
  const runPick = () => ((last = Date.now()), pick()),
    bump = () => (S.terrainVersion++, schedule());
  const schedule = () => (
    clearTimeout(timer),
    ((wait) => (wait <= 0 ? runPick() : void (timer = window.setTimeout(runPick, wait))))(last + PICK_MS - Date.now())
  );
  for (const [ev, fn] of [
    ['styledata', addLayer],
    ['move', schedule],
    ['moveend', schedule],
    ['pitch', syncShown],
    ['terrain', bump],
    ['idle', () => syncBases(true)],
    ['sourcedata', (e: maplibregl.MapSourceDataEvent) => e.sourceId === 'terrain-dem' && e.tile && bump()],
    [
      'render',
      () =>
        S.wanted.length &&
        (((v) => v !== land && ([land, S.terrainVersion] = [v, S.terrainVersion + 1]))(drawnLandVersion()),
        S.wanted.some((t) => t.state === 'ready' && urgent(t)) && syncBases(false)),
    ],
  ] as const)
    map.on(ev as never, fn as never);
  SETTINGS.onChange((patch) => 'buildings3d' in patch && (on() && decoderAgain(), pick(), map.triggerRepaint()));
  onLevel(() => (schedule(), map.triggerRepaint()));
  addEventListener('online', () => decoderAgain() && (pick(), map.triggerRepaint()));
  document.addEventListener('visibilitychange', () => !document.hidden && pick());
  when3dWanted(pick);
  return void addLayer();
}
