import * as maplibregl from 'maplibre-gl';
import { Station3D, stationRouter } from '../station3d.ts';
import { cumKm, distKm, mercX, mercY, metresPerPixel, projectOnto, tileKey, tilesInBox } from '../geo.ts';
import { mk } from '../dom.ts';
import { map } from './map.ts';
import { PLATFORMS, addMapTap, platformDetail, platformPopup, platformsReady, startPlatforms } from './platforms.ts';
import { spriteImage, vehicleGlyph } from './sprites.ts';
import { lineColor, lineLabel, lineVars, modeOf, isRide, type LineLike, type LineMode } from './journey-steps.ts';
import { h, kBadge, kBtn } from './sheet.ts';
import { journey, popup } from './state.ts';
import { KANTE } from '../engine.ts';
import { LiveState, Mode, ll, modeWord, type BBox, type Line, type LiveInfo, type StopCall, type Vehicle, type VehiclesResponse } from '../kante-api.ts';
import { KANTE_LIVE, oneAtATime, tramStopMark, type KanteJourneyLike, type KanteShownVehicle } from '../live.ts';
import { DrawnLines, layRoad, railTunnels, RAIL_CLASSES, ROAD_CLASSES } from '../live-lines.ts';
import { VehicleLayout, mergeAnswer, type Make } from '../live-layout.ts';
import { tileLines } from '../vector-lines.ts';
import type { LinesAnswer, LinesAsk } from './lines-worker.ts';
import { SETTINGS } from '../settings.ts';
import { currentTheme, onThemeChange } from '../theme.ts';
import { BRIDGE_ZOOM, carBody, drawBodies, project3D, roofLine, TILTED, view3D, wayHeight, type Body, type CarLook, type Nose } from './vehicle-3d.ts';
import { popupLayer } from '../layers.ts';
import { engineNow as vehNow, nowMs } from '../now.ts';
import { segDist } from '../geom2d.ts';

export interface LiveVehicle extends Vehicle { line: Line; t: number; j: KanteJourneyLike; info: LiveInfo | null; missed?: number }
type Pt = { x: number; y: number };
type VehLineFilter = { key: string; match: (line: Line) => boolean; box: KanteBbox };
type VehFocusSample = { key: string; ll: LngLat; at: number; v: LiveVehicle; drawn: boolean; old: number };
type Laid = { pts: LngLat[] | null; cum: number[]; tunnel: Uint8Array | null; complete: boolean };
type LiveVehicleProps = { label: string; icon: string; pill: string; iconD: string; pillD: string; extra: boolean; live: boolean };

const VEH_MIN_ZOOM = 14, BODY_MIN_ZOOM = 15, VEH_DIM_MS = 45000, MAX_TILES = 24;
const BASE_TILES = 'https://vectortiles.geo.admin.ch/tiles/ch.swisstopo.base.vt/v1.0.0/{z}/{x}/{y}.pbf';
const LINE_CLASSES = new Set([...ROAD_CLASSES, ...RAIL_CLASSES]);
const NO_LINE: Line = { $typeName: 'kante.v1.Line', name: '', category: '', mode: Mode.UNSPECIFIED, operator: '' };
const NOSES: Record<'train' | 'tram' | 'bus', Nose> = {
  train: { len: 2.6, tipW: 0.7, tipTop: 0.45 }, tram: { len: 1.1, tipW: 0.8, tipTop: 0.72 }, bus: { len: 0.45, tipW: 0.9, tipTop: 0.9 },
};
const COMPASS8 = ['north', 'north-east', 'east', 'south-east', 'south', 'south-west', 'west', 'north-west'];
declare const __LINES_WORKER__: string | undefined;

const layout = new VehicleLayout<LiveVehicle>(), vehKey = VehicleLayout.key;
const tilesIn = new Set<string>(), tileBusy = new Set<string>(), tileFailed = new Map<string, number>();
const laid = { road: new Map<string, Laid | 'asked'>(), rail: new Map<string, Laid | 'asked'>() };
const shades = new Map<string, string>(), headsigns = new Map<string, { img: HTMLCanvasElement; w: number; h: number }>(), vehProps = new WeakMap<LiveVehicle, LiveVehicleProps>();
const modelLines = new WeakMap<StationModel, Map<string, LngLat[][]>>(), models = new Map<string, StationModel | null>();
let vehList: LiveVehicle[] = [], vehBox: KanteBbox | null = null, vehStreamAbort: AbortController | null = null, vehPollTimer: number | null = null;
let vehReq = 0, vehRaf = 0, vehAt = 0, vehPollGen = 0, vehMode = '', tileGen = 0, layGen = 0, linesFrom = 0;
let roads = new DrawnLines(), rails = new DrawnLines(), worker: Worker | null = null;
let lineFilter: VehLineFilter | null = null, focusKey: string | null = null, focusAt: LngLat | null = null;
let focusSample: VehFocusSample | null = null, followHandler: ((v: LiveVehicle) => void) | null = null;
let drawnTrips = new Set<string>(), vcv: HTMLCanvasElement | null = null, vctx: CanvasRenderingContext2D | null = null;
let drawnAny = false, vehHits: { i: number; cars: [Pt, Pt, number][] }[] = [], cssW = 0, cssH = 0, sized = false;
let mapDrewAt: CSSNumberish | null = null, boardingPointsReady = false, focusDrawn: LngLat | null = null, labelsLeft = 0;
let tramStops: Map<string, { uic: string; ref: string }> | undefined;

function idler(step: (until: number) => boolean, minMs = 4) {
  let queued = false;
  const sched = (since: number) => {
    const go: IdleRequestCallback = (d) => {
      if (map.isMoving() && performance.now() - since < 1000) { setTimeout(() => sched(since), 100); return; }
      queued = false;
      if (step(performance.now() + Math.max(minMs, d.timeRemaining() - 1))) run();
    };
    if (window.requestIdleCallback) window.requestIdleCallback(go, { timeout: 500 });
    else setTimeout(() => go({ didTimeout: false, timeRemaining: () => 4 }), 50);
  };
  const run = () => { if (!queued) { queued = true; sched(performance.now()); } };
  return run;
}

const relayLater = idler((until) => KANTE_LIVE.relayLines(until - performance.now()));
const badgesLater = idler((until) => {
  const dark = currentTheme() === 'dark', dest = map.getZoom() >= BODY_MIN_ZOOM;
  for (const v of vehList) {
    if (performance.now() > until) return true;
    const p = propsOf(v);
    spriteImage(dark ? p.iconD : p.icon);
    spriteImage(dark ? p.pillD : p.pill);
    if (dest && v.headsign && drawnTrips.has(vehKey(v))) headsignImage('→ ' + v.headsign, dark);
  }
  return false;
}, 2);
const layLater = idler((until) => {
  for (const v of vehList) {
    if (performance.now() > until) return true;
    if (v.line.mode === Mode.BUS || v.line.mode === Mode.ON_DEMAND) {
      KANTE_LIVE.pointAtShare(v, 0.5);
      for (const w of [v.onward?.way, v.behind]) if (w?.path) KANTE_LIVE.pointAtShare({ ...v, way: w }, 0.5);
    }
  }
  return false;
});

try { if (typeof __LINES_WORKER__ === 'string' && window.Worker) worker = new Worker(new URL(__LINES_WORKER__, document.baseURI)); } catch { worker = null; }
function fromWorker(kind: 'road' | 'rail', path: string) {
  const x = laid[kind].get(path);
  if (x && x !== 'asked') return x;
  if (!x) { if (laid[kind].size > 4000) laid[kind].clear(); laid[kind].set(path, 'asked'); worker!.postMessage({ type: 'lay', kind, path, gen: layGen } satisfies LinesAsk); }
  return 'pending' as const;
}
function setLaying() {
  if (worker) {
    KANTE_LIVE.setLineRefiner((_pts, path) => { const x = fromWorker('road', path); return x === 'pending' ? x : x.pts ? { pts: x.pts, cum: x.cum, complete: x.complete, tunnel: x.tunnel } : null; });
    KANTE_LIVE.setTunneler((_pts, path) => { const x = fromWorker('rail', path); return x === 'pending' ? x : { cum: x.cum, tunnel: x.tunnel || new Uint8Array(x.cum.length), complete: x.complete }; });
  } else {
    KANTE_LIVE.setLineRefiner((pts) => layRoad(pts, roads));
    KANTE_LIVE.setTunneler((pts) => railTunnels(pts, rails));
  }
}
setLaying();
if (worker) {
  worker.onmessage = ({ data: m }: MessageEvent<LinesAnswer>) => {
    if (m.type === 'tiles') {
      if (m.gen !== tileGen) return;
      for (const t of m.done) { tilesIn.add(t); tileBusy.delete(t); tileFailed.delete(t); }
      for (const t of m.failed) { tileBusy.delete(t); tileFailed.set(t, performance.now()); }
      if (m.done.length) linesCame();
    } else if (m.gen !== layGen && !m.complete) {
      if (laid[m.kind].get(m.path) === 'asked') laid[m.kind].delete(m.path);
    } else {
      const pts: LngLat[] | null = m.pts ? Array.from({ length: m.pts.length / 2 }, (_, k) => [m.pts![2 * k], m.pts![2 * k + 1]] as LngLat) : null;
      laid[m.kind].set(m.path, { pts, cum: Array.from(m.cum), tunnel: m.tunnel, complete: m.complete });
      relayLater();
    }
  };
  worker.onerror = () => { worker = null; tilesIn.clear(); tileBusy.clear(); laid.road.clear(); laid.rail.clear(); setLaying(); linesForView(); };
}
function linesCame() {
  layGen++;
  for (const m of [laid.road, laid.rail]) for (const [k, x] of m) if (x === 'asked' || !x.complete) m.delete(k);
  KANTE_LIVE.linesCame(); relayLater();
}
const tileUrl = () => (map.getSource('base_v1.0.0') as maplibregl.VectorTileSource | undefined)?.tiles?.[0] || BASE_TILES;
async function loadTileHere(t: string) {
  const [x, y] = t.split('/').map(Number);
  try {
    const r = await fetch(tileUrl().replace('{z}', '14').replace('{x}', String(x)).replace('{y}', String(y)));
    if (!r.ok) throw new Error(String(r.status));
    const buf = await r.arrayBuffer();
    while (map.isMoving()) await new Promise((done) => setTimeout(done, 200));
    const all = tileLines(new Uint8Array(buf), 14, x, y, 'transportation', LINE_CLASSES);
    roads.add(t, all.filter((l) => ROAD_CLASSES.has(l.cls)));
    rails.add(t, all.filter((l) => RAIL_CLASSES.has(l.cls)));
    tilesIn.add(t); tileFailed.delete(t); linesCame();
  } catch { tileFailed.set(t, performance.now()); }
  finally { tileBusy.delete(t); }
}
function linesForView() {
  if (!vehBox || map.getZoom() < (map.getPitch() > TILTED ? BRIDGE_ZOOM : BODY_MIN_ZOOM)) return;
  const v = map.getBounds(), now = performance.now();
  const want = tilesInBox(KANTE_LIVE.padBbox([v.getWest(), v.getSouth(), v.getEast(), v.getNorth()], 0.1), 14)
    .filter((t) => !tilesIn.has(t) && !tileBusy.has(t) && !(now - (tileFailed.get(t) || -1e9) < 20000)).slice(0, MAX_TILES);
  if (!want.length) return;
  if (tilesIn.size + want.length > MAX_TILES) {
    tileGen++; layGen++; tilesIn.clear(); laid.road.clear(); laid.rail.clear();
    for (const t of tileBusy) if (!want.includes(t)) tileBusy.delete(t);
    worker?.postMessage({ type: 'reset' } satisfies LinesAsk);
    roads = new DrawnLines(); rails = new DrawnLines(); setLaying();
  }
  linesFrom = now;
  for (const t of want) tileBusy.add(t);
  if (worker) worker.postMessage({ type: 'tiles', url: tileUrl(), tiles: want, gen: tileGen } satisfies LinesAsk);
  else for (const t of want) void loadTileHere(t);
}
const linesReady = (p: LngLat) => tilesIn.has(tileKey(p, 14)) || tileFailed.has(tileKey(p, 14)) || performance.now() - linesFrom > 2500;

const journeyTrips = () => (journey.dest && journey.conn ? new Set(journey.conn.parts.filter(isRide).flatMap((s) => s.legs.map(vehKey))) : null);
const journeyRides = () => { const t = journeyTrips(); return t?.size ? t : null; };
const diagKm = (b: KanteBbox) => distKm([b[0], b[1]], [b[2], b[3]]);
const smallBox = ([lon, lat]: LngLat): KanteBbox => [lon - 0.05, lat - 0.035, lon + 0.05, lat + 0.035];
const growBox = (b: KanteBbox, p: LngLat): KanteBbox => [Math.min(b[0], p[0]), Math.min(b[1], p[1]), Math.max(b[2], p[0]), Math.max(b[3], p[1])];
function journeyView(shown: KanteBbox): KanteBbox {
  const rides = journey.conn!.parts.filter(isRide);
  let all: KanteBbox = [Infinity, Infinity, -Infinity, -Infinity];
  for (const r of rides) for (const c of r.stops) if (c.quay?.pos) all = growBox(all, ll(c.quay.pos));
  if (focusAt) all = growBox(all, focusAt);
  if (diagKm(all) * 1.6 <= KANTE_LIVE.MAX_BBOX_KM * 0.95) return all;
  if (diagKm(shown) * 1.35 <= KANTE_LIVE.MAX_BBOX_KM * 0.95) return shown;
  const q = rides[0]?.stops[0]?.quay?.pos;
  return q ? smallBox(ll(q)) : shown;
}
function followView(shown: KanteBbox): KanteBbox {
  const s = vehFocusNow(), at = (s && performance.now() - s.at < 1000 ? s.ll : null) || focusAt, all = at ? growBox(shown, at) : shown;
  return diagKm(all) * 1.35 <= KANTE_LIVE.MAX_BBOX_KM * 0.95 ? all : smallBox(at || map.getCenter().toArray());
}

export function vehLine(f: VehLineFilter | null) { if (f?.key !== lineFilter?.key) { lineFilter = f; vehUpdate(); } }
export const vehShown = (): readonly LiveVehicle[] => vehList;
export const vehAnswered = () => vehAt > 0;
export function vehFocus(key: string | null, at: LngLat | null = null) {
  const moved = at?.join() !== focusAt?.join(), other = key !== focusKey;
  focusAt = at;
  if (other) { focusKey = key; focusSample = null; }
  if (moved || other) vehUpdate();
}
export const vehFocusNow = (): VehFocusSample | null => (focusSample?.key === focusKey ? focusSample : null);
export function onFollowVehicle(fn: (v: LiveVehicle) => void) { followHandler = fn; }
export const vehShowsTrip = (tripId: string, serviceDate: string) => Date.now() - vehAt < VEH_DIM_MS && drawnTrips.has(tripId + '|' + serviceDate);

const mapWants = () => map.getZoom() >= VEH_MIN_ZOOM && SETTINGS.prefs().liveVehicles !== false;
const followOnly = () => !!focusKey && !lineFilter && (journey.dest ? !journeyRides() : !mapWants());
const vehWanted = () => !!KANTE?.ok() && !document.hidden && (journey.dest ? !!journeyRides() || !!focusKey : !!lineFilter || !!focusKey || mapWants());
function stopFetch() { vehReq++; vehStreamAbort?.abort(); vehStreamAbort = null; clearInterval(vehPollTimer); vehPollTimer = null; }
export function vehStop() {
  stopFetch(); cancelAnimationFrame(vehRaf); vehRaf = 0; vehMode = '';
  layout.forget(new Set()); vehBox = null; vehList = []; vehAt = 0; vehPopup.remove(); paint();
}
export function vehUpdate() {
  if (!vehWanted()) { if (vehBox || vehList.length) vehStop(); return; }
  const trips = journeyRides(), line = trips ? null : lineFilter, one = !trips && !line && followOnly();
  const mode = trips ? [...trips].sort().join(',') : line ? 'line:' + line.key : one ? 'trip:' + focusKey : 'map';
  const b = map.getBounds(), shown: KanteBbox = [b.getWest(), b.getSouth(), b.getEast(), b.getNorth()];
  const view: KanteBbox = trips ? journeyView(shown) : line && KANTE_LIVE.bboxContains(line.box, shown) ? line.box : one ? followView(shown) : shown;
  if (mode === vehMode && vehBox && KANTE_LIVE.bboxContains(vehBox, view)) return;
  if (mode !== vehMode) vehStop(); else stopFetch();
  vehMode = mode; vehBox = KANTE_LIVE.padBbox(view, trips || line || one ? 0.3 : 0.35);
  if (!KANTE_LIVE.bboxOk(vehBox)) { vehBox = null; return; }
  linesForView();
  const bbox = KANTE_LIVE.bboxOf(vehBox), id = vehReq;
  if (KANTE!.has('stream')) void vehStream(bbox, id); else vehPoll(bbox, id);
  paintLoop();
}

const vehFetchOne = oneAtATime(async (bbox: BBox, id: number) => {
  const gen = vehPollGen, data = await KANTE!.vehicles(bbox).catch(() => null);
  if (data && id === vehReq && gen === vehPollGen) vehSet(data);
}, (id) => id === vehReq && vehPollTimer != null && !document.hidden);
function vehPoll(bbox: BBox, id: number) {
  if (vehPollTimer != null || id !== vehReq) return;
  if (!document.hidden) void vehFetchOne(bbox, id);
  vehPollTimer = setInterval(() => { if (!document.hidden) void vehFetchOne(bbox, id); }, 15000);
}
async function vehStream(bbox: BBox, id: number) {
  let fails = 0;
  while (id === vehReq) {
    const ctl = new AbortController(); vehStreamAbort = ctl;
    let stall = 0, stalled = false;
    const watch = () => { clearTimeout(stall); stall = setTimeout(() => { stalled = true; ctl.abort(); }, 40000); };
    watch();
    try {
      for await (const data of KANTE!.streamVehicles(bbox, ctl.signal)) {
        if (id !== vehReq) return;
        watch(); fails = 0; clearInterval(vehPollTimer); vehPollTimer = null; vehPollGen++; vehSet(data);
      }
    } catch { /* fall back to polling until retry */ } finally { clearTimeout(stall); }
    if (id !== vehReq || (ctl.signal.aborted && !stalled)) return;
    if (!KANTE!.has('stream')) { vehPoll(bbox, id); return; }
    fails++; vehPoll(bbox, id);
    await new Promise((done) => setTimeout(done, Math.min(60000, 2000 * 2 ** Math.min(fails - 1, 5))));
  }
}

function vehSet(data: VehiclesResponse) {
  const t = data && Number.isFinite(data.t) ? data.t : nowMs() / 1000;
  vehAt = Date.now();
  const trips = journeyRides(), c = map.getCenter(), kx = Math.cos((c.lat * Math.PI) / 180);
  const line = trips ? null : lineFilter, one = !trips && !line && followOnly() ? focusKey : null;
  let list = (data?.vehicles || []).filter((v) => {
    const k = vehKey(v);
    return trips ? trips.has(k) || k === focusKey : line ? line.match(v.line || NO_LINE) : !one || k === one;
  });
  if (list.length > 300) {
    const near = (v: Vehicle) => { const p = ll(v.point || v.from); return focusKey === vehKey(v) ? -1 : ((p[0] - c.lng) * kx) ** 2 + (p[1] - c.lat) ** 2; };
    list = list.map((v) => [near(v), v] as const).sort((a, b) => a[0] - b[0]).slice(0, 300).map((x) => x[1]);
  }
  vehList = mergeAnswer(vehList, list.map((v): LiveVehicle => ({ ...v, line: v.line || NO_LINE, t, j: KANTE_LIVE.journeyLike(v.line, v.headsign), info: KANTE_LIVE.liveInfoOf(v) })));
  layout.forget(new Set(vehList.map(vehKey)));
  layLater(); badgesLater(); paintLoop();
}

function shade(hex: string, f: number) {
  const key = hex + f;
  let out = shades.get(key);
  if (out) return out;
  const m = /^#?([0-9a-f]{6})$/i.exec(hex);
  if (!m) return hex;
  const n = parseInt(m[1], 16), ch = (x: number) => Math.round(f <= 1 ? x * f : x + (255 - x) * (f - 1)).toString(16).padStart(2, '0');
  shades.set(key, out = '#' + ch(n >> 16) + ch((n >> 8) & 255) + ch(n & 255));
  return out;
}

const ratio = () => Math.min(window.devicePixelRatio || 1, 2);
function canvasSize() {
  if (!vcv || sized) return;
  sized = true;
  const c = map.getCanvas(), dpr = ratio(), w = c.clientWidth, hh = c.clientHeight;
  cssW = w; cssH = hh;
  if (vcv.width !== Math.round(w * dpr) || vcv.height !== Math.round(hh * dpr)) {
    vcv.width = Math.round(w * dpr); vcv.height = Math.round(hh * dpr);
    vcv.style.width = w + 'px'; vcv.style.height = hh + 'px';
  }
}
function canvasReady() {
  if (vcv) return vctx;
  vcv = document.createElement('canvas'); vcv.className = 'kveh-canvas'; vcv.setAttribute('aria-hidden', 'true');
  Object.assign(vcv.style, { position: 'absolute', left: '0', top: '0', pointerEvents: 'none' });
  map.getCanvas().after(vcv); vctx = vcv.getContext('2d'); canvasSize();
  return vctx;
}
function projector(): (p: LngLat) => Pt {
  if (map.getPitch() > 0.01) return (p) => map.project(p as maplibregl.LngLatLike);
  const c = map.getCenter(), mc = maplibregl.MercatorCoordinate.fromLngLat(c), d = 1 / (512 * 2 ** map.getZoom());
  const o = map.project(c), ex = map.project(new maplibregl.MercatorCoordinate(mc.x + d, mc.y).toLngLat()), ey = map.project(new maplibregl.MercatorCoordinate(mc.x, mc.y + d).toLngLat());
  const ax = (ex.x - o.x) / d, ay = (ex.y - o.y) / d, bx = (ey.x - o.x) / d, by = (ey.y - o.y) / d;
  return (p) => { const x = mercX(p[0]) - mc.x, y = mercY(p[1]) - mc.y; return { x: o.x + ax * x + bx * y, y: o.y + ay * x + by * y }; };
}

const mapFrame = map as unknown as { _frameRequest?: unknown }, frameTime = () => document.timeline?.currentTime ?? null;
const paintLoop = () => { if (!vehRaf) vehRaf = requestAnimationFrame(loopFrame); };
function loopFrame() {
  vehRaf = 0;
  if (!vehList.length && !drawnAny) return;
  vehRaf = requestAnimationFrame(loopFrame);
  if (mapFrame._frameRequest == null && (mapDrewAt == null || mapDrewAt !== frameTime())) paint();
}
function paintWithMap() { if (vehList.length || drawnAny) { mapDrewAt = frameTime(); paint(); } }

function paint() {
  if (!vehList.length && !drawnAny) return;
  const now = performance.now(), ctx = canvasReady();
  if (!ctx || !vcv) return;
  if (Date.now() - vehAt > 120000 && vehList.length) { vehList = []; layout.forget(new Set()); vehPopup.remove(); }
  const zoom = map.getZoom(), tNow = vehNow();
  if (drawnAny) { canvasSize(); ctx.setTransform(1, 0, 0, 1, 0, 0); ctx.clearRect(0, 0, vcv.width, vcv.height); drawnAny = false; }
  vehHits = [];
  const drawn = new Set<string>();
  if (!vehList.length || !Number.isFinite(tNow) || (zoom < VEH_MIN_ZOOM && !journeyTrips() && !lineFilter && !focusKey)) { drawnTrips = drawn; return; }
  canvasSize();
  const dpr = ratio();
  ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
  drawnAny = true; KANTE_LIVE.layBudget(4); labelsLeft = 3; focusDrawn = null;
  const project = projector(), near = (p: LngLat) => { const q = project(p); return q.x > -cssW && q.y > -cssH && q.x < 2 * cssW && q.y < 2 * cssH; };
  layout.depths = !!view3D();
  try { layout.step(vehList, tNow, now, near); drawnTrips = drawn; paintVehicles(ctx, zoom, now, project); }
  finally { if (KANTE_LIVE.layBudget(Infinity)) layLater(); }
  if (focusKey) {
    const s = layout.shown.get(focusKey), v = s && vehList.find((x) => vehKey(x) === focusKey), old = Date.now() - vehAt;
    focusSample = s && v ? { key: focusKey, ll: focusDrawn || s.ll, at: now, v, drawn: drawn.has(focusKey), old: old > VEH_DIM_MS ? old : 0 } : null;
  }
}

function paintVehicles(ctx: CanvasRenderingContext2D, zoom: number, now: number, project: (p: LngLat) => Pt) {
  const drawn = drawnTrips, old = Date.now() - vehAt > VEH_DIM_MS, dark = currentTheme() === 'dark', v3 = view3D(), pad = 60;
  const aside = (k: string) => !!focusKey && k !== focusKey;
  if (zoom < BODY_MIN_ZOOM) {
    const size = Math.max(0.5, 0.62 + (0.18 * (1.5 ** (zoom - VEH_MIN_ZOOM) - 1)) / 1.25);
    vehList.forEach((v, i) => {
      const k = vehKey(v), s = layout.shown.get(k);
      if (!s) return;
      let q = project(s.ll);
      const p = propsOf(v), img = spriteImage(dark ? p.iconD : p.icon);
      if (!img || q.x < -3 * pad || q.y < -3 * pad || q.x > cssW + 3 * pad || q.y > cssH + 3 * pad) return;
      if (v3) {
        const spot = KANTE_LIVE.bodyDepths(s.rec, s.f, 0, s.prev, 0, [0])[0], under = spot && project3D(v3, s.ll, wayHeight(v3, s.ll, spot));
        if (under) q = under;
      }
      if (q.x < -pad || q.y < -pad || q.x > cssW + pad || q.y > cssH + pad) return;
      const w = (img.img.width / img.ratio) * size, hh = (img.img.height / img.ratio) * size;
      ctx.globalAlpha = aside(k) ? 0.3 : old || !p.live ? 0.45 : 1;
      ctx.drawImage(img.img, q.x - w / 2, q.y - hh / 2, w, hh);
      vehHits.push({ i, cars: [[q, q, Math.max(w, hh) / 2 + 4]] }); drawn.add(k);
      if (k === focusKey) { focusDrawn = s.ll; focusRing(ctx, q, Math.max(w, hh) / 2 + 6, dark ? lineColor(v.j).dline : lineColor(v.j).line); }
    });
    ctx.globalAlpha = 1;
    return;
  }
  const pxPerM = 1 / metresPerPixel(map.getCenter().lat, zoom);
  const inView = (p: LngLat, v: LiveVehicle, make: Make, reachM: number): boolean | 'near' => {
    if (!boardingPointsReady && v.line.mode === Mode.TRAM && /Basler Verkehrs|Baselland Transport/i.test(v.line.operator)) { startPlatforms(); return false; }
    if (make.road && !(linesReady(p) && KANTE_LIVE.isLaid(layout.shown.get(vehKey(v))!.rec))) return false;
    const q = project(p), r = pad + reachM * pxPerM;
    return q.x > -r && q.y > -r && q.x < cssW + r && q.y < cssH + r ? true : q.x > -cssW && q.y > -cssH && q.x < 2 * cssW && q.y < 2 * cssH ? 'near' : false;
  };
  const labels: { v: LiveVehicle; x: number; y: number; dim: boolean }[] = [], boxes: { b: Body; look: CarLook; alpha: number }[] = [], rings: [Pt, number, string][] = [];
  const journeyKeys = zoom >= 17 ? journeyTrips() : null, glass = dark ? '#9fc3ea' : '#1c2a3d';
  ctx.lineJoin = 'round';
  for (const P of layout.place(vehList, now, inView)) {
    const { v, s, make, i, k } = P, lc = lineColor(v.j), fill = dark ? lc.dline : lc.bg, live = propsOf(v).live;
    const W = Math.max(make.width * pxPerM, 5 + Math.min(3, Math.max(0, zoom - 15) * 1.5));
    const detail = zoom >= 17 && (focusKey ? k === focusKey : !!journeyKeys?.has(k));
    drawn.add(k); ctx.globalAlpha = aside(k) ? 0.3 : old || !live ? 0.55 : 1;
    if (detail) drawVehiclePlatform(ctx, s, project, dark ? '#d4dce0' : '#3b4c53');
    let centre = project(s.ll), top = W / 2;
    if (!P.cars) {
      ctx.beginPath(); ctx.arc(centre.x, centre.y, W * 0.8, 0, Math.PI * 2);
      ctx.fillStyle = fill; ctx.fill(); ctx.lineWidth = 1.2; ctx.strokeStyle = shade(fill, 0.55); ctx.stroke();
      vehHits.push({ i, cars: [[centre, centre, W * 0.8]] });
    } else if (v3) {
      const widthM = Math.max(make.width, W / pxPerM), heightM = (make.road ? 3.1 : v.line.mode === Mode.TRAM ? 3.4 : 4.1) * Math.min(2, widthM / make.width);
      const n = P.cars.length, alpha = ctx.globalAlpha, hits: [Pt, Pt, number][] = [];
      const nose = NOSES[make.road ? 'bus' : v.line.mode === Mode.TRAM ? 'tram' : 'train'], edge = shade(fill, 0.55);
      let mid: Body | null = null;
      P.cars.forEach(([p, q], j) => {
        const look: CarLook = { fill, edge, glass, front: j === n - 1 ? nose : null, back: j === 0 && make.cabs === 2 ? nose : null };
        const b = carBody(v3, p, q, wayHeight(v3, p, P.ends?.[2 * j]), wayHeight(v3, q, P.ends?.[2 * j + 1]), widthM, heightM, look, !!P.tunnel[j]);
        if (!b) return;
        boxes.push({ b, alpha, look }); hits.push(roofLine(b));
        if (j === n >> 1) mid = b;
      });
      if (!hits.length) continue;
      vehHits.push({ i, cars: hits });
      const [a, b] = roofLine(mid ?? boxes[boxes.length - 1].b);
      centre = { x: (a.x + b.x) / 2, y: (a.y + b.y) / 2 }; top = 2;
      if (k === focusKey) { rings.push([centre, Math.max(16, W * 1.6), fill]); const [p, q] = P.cars[n >> 1]; focusDrawn = [(p[0] + q[0]) / 2, (p[1] + q[1]) / 2]; }
    } else {
      const cars = P.cars.map(([p, q]) => [project(p), project(q)] as [Pt, Pt]), j = cars.length >> 1;
      const [a, b] = cars.length % 2 ? cars[j] : [cars[j - 1][1], cars[j][0]];
      centre = { x: (a.x + b.x) / 2, y: (a.y + b.y) / 2 };
      drawVehicle(ctx, cars, W, fill, make, P.tunnel, dark, detail);
      vehHits.push({ i, cars: cars.map(([p, q]) => [p, q, W / 2 + 2]) });
    }
    ctx.globalAlpha = 1;
    if (k === focusKey && !(v3 && P.cars)) {
      focusRing(ctx, centre, Math.max(16, W * 1.6), fill);
      if (P.cars) { const u = map.unproject([centre.x, centre.y]); focusDrawn = [u.lng, u.lat]; }
    }
    if (!aside(k)) labels.push({ v, x: centre.x, y: centre.y - top, dim: old || !live });
  }
  if (boxes.length) drawBodies(ctx, boxes, shade);
  for (const [c, r, color] of rings) focusRing(ctx, c, r, color);
  for (const L of labels) drawBadge(ctx, L.v, L.x, L.y, zoom, dark, L.dim);
}

function focusRing(ctx: CanvasRenderingContext2D, c: Pt, r: number, color: string) {
  const a0 = ctx.globalAlpha;
  ctx.beginPath(); ctx.arc(c.x, c.y, r, 0, Math.PI * 2);
  ctx.globalAlpha = 0.16; ctx.fillStyle = color; ctx.fill();
  ctx.globalAlpha = 0.9; ctx.lineWidth = 2.5; ctx.strokeStyle = color; ctx.stroke();
  ctx.globalAlpha = a0;
}

function drawVehicle(ctx: CanvasRenderingContext2D, cars: [Pt, Pt][], W: number, fill: string, make: Make, tunnel: boolean[], dark: boolean, detail: boolean) {
  const edge = shade(fill, 0.55), roof = shade(fill, 1.22), glass = dark ? '#9fc3ea' : '#1c2a3d', n = cars.length, a0 = ctx.globalAlpha;
  if (n > 1) {
    ctx.beginPath();
    for (let j = 1; j < n; j++) { ctx.moveTo(cars[j - 1][1].x, cars[j - 1][1].y); ctx.lineTo(cars[j][0].x, cars[j][0].y); }
    ctx.lineCap = 'butt'; ctx.lineWidth = W * 0.74; ctx.strokeStyle = dark ? '#3a4049' : '#59606b'; ctx.stroke();
  }
  const corner = W * 0.14, nose = W * 0.36, ins = Math.max(1, W * 0.2), depth = Math.max(1.2, W * 0.2), side = Math.max(0.8, W * 0.12);
  const geo = cars.map(([p, q], j) => {
    const L = Math.hypot(q.x - p.x, q.y - p.y), backCab = j === 0 && make.cabs === 2, front = j === n - 1;
    return { p, L, ux: L ? (q.x - p.x) / L : 1, uy: L ? (q.y - p.y) / L : 0, rb: backCab ? nose : corner, rf: front ? nose : corner, front, backCab, under: tunnel[j] };
  });
  const batch = (under: boolean, f: (g: (typeof geo)[number]) => void) => { ctx.beginPath(); for (const g of geo) if (g.L >= 0.5 && g.under === under) f(g); };
  const dy = Math.min(1.5, W * 0.08);
  batch(false, (g) => carPath(ctx, g.p.x, g.p.y + dy, g.ux, g.uy, g.L, W, g.rb, g.rf));
  ctx.lineJoin = 'round'; ctx.lineWidth = Math.min(3, W * 0.25); ctx.strokeStyle = 'rgba(10,14,20,.12)'; ctx.stroke();
  ctx.fillStyle = 'rgba(10,14,20,.24)'; ctx.fill();
  for (const under of [false, true]) {
    if (!geo.some((g) => g.under === under && g.L >= 0.5)) continue;
    ctx.globalAlpha = a0 * (under ? 0.5 : 1);
    batch(under, (g) => carPath(ctx, g.p.x, g.p.y, g.ux, g.uy, g.L, W, g.rb, g.rf));
    ctx.fillStyle = fill; ctx.fill();
    if (W >= 6) {
      batch(under, (g) => {
        const x0 = (g.backCab ? nose : corner) * 0.6 + ins * 0.5, x1 = g.L - (g.front ? nose + W * 0.32 : corner * 0.6 + ins * 0.5), r = Math.max(0.5, W * 0.08);
        if (x1 > x0) carPath(ctx, g.p.x + g.ux * x0, g.p.y + g.uy * x0, g.ux, g.uy, x1 - x0, W - ins * 2, r, r);
      });
      ctx.fillStyle = roof; ctx.fill();
    }
    if (W >= 5) {
      batch(under, (g) => {
        const r = depth * 0.4;
        if (g.front) { const x = g.L - nose * 0.55 - depth; carPath(ctx, g.p.x + g.ux * x, g.p.y + g.uy * x, g.ux, g.uy, depth, W - side * 2, r, r); }
        if (g.backCab) { const x = nose * 0.55; carPath(ctx, g.p.x + g.ux * x, g.p.y + g.uy * x, g.ux, g.uy, depth, W - side * 2, r, r); }
      });
      ctx.fillStyle = glass; ctx.fill();
    }
    ctx.globalAlpha = a0;
    batch(under, (g) => carPath(ctx, g.p.x, g.p.y, g.ux, g.uy, g.L, W, g.rb, g.rf));
    ctx.lineWidth = W >= 10 ? 1.3 : 1; ctx.strokeStyle = edge;
    if (under) ctx.setLineDash([Math.max(3, W * 0.4), Math.max(2, W * 0.3)]);
    ctx.stroke();
    if (under) ctx.setLineDash([]);
  }
  if (detail && make.doors) {
    let start = 0;
    ctx.beginPath();
    geo.forEach((g, i) => {
      const len = make.parts[i];
      for (const door of make.doors!) {
        if (door < start || door > start + len || g.under) continue;
        const x = g.p.x - (g.uy * W) / 2, y = g.p.y + (g.ux * W) / 2, at = ((door - start) * g.L) / len, half = Math.min(4, (g.L / len) * 0.6);
        ctx.moveTo(x + g.ux * (at - half), y + g.uy * (at - half)); ctx.lineTo(x + g.ux * (at + half), y + g.uy * (at + half));
      }
      start += len + make.gap;
    });
    ctx.strokeStyle = dark ? '#d4dbe3' : '#eef0f2'; ctx.lineWidth = 1.5; ctx.stroke();
  }
  ctx.globalAlpha = a0;
}

function carPath(ctx: CanvasRenderingContext2D, px: number, py: number, ux: number, uy: number, L: number, W: number, rb: number, rf: number) {
  const nx = -uy * (W / 2), ny = ux * (W / 2);
  rb = Math.min(rb, W / 2, L / 2); rf = Math.min(rf, W / 2, L / 2);
  const at = (a: number, s: number) => [px + ux * a + nx * s, py + uy * a + ny * s] as const;
  const [ax, ay] = at(rb, -1), [bx, by] = at(L, -1), [cx, cy] = at(L, 1), [dx, dy] = at(0, 1), [ex, ey] = at(0, -1);
  ctx.moveTo(ax, ay); ctx.arcTo(bx, by, cx, cy, rf); ctx.arcTo(cx, cy, dx, dy, rf); ctx.arcTo(dx, dy, ex, ey, rb); ctx.arcTo(ex, ey, ax, ay, rb); ctx.closePath();
}

function drawBadge(ctx: CanvasRenderingContext2D, v: LiveVehicle, x: number, y: number, zoom: number, dark: boolean, dim: boolean) {
  const p = propsOf(v), img = spriteImage(zoom >= 16 ? (dark ? p.pillD : p.pill) : (dark ? p.iconD : p.icon)), a0 = ctx.globalAlpha;
  ctx.globalAlpha = dim ? 0.7 : 1;
  let bottom = y - 3;
  if (img) {
    const scale = (zoom >= 18 ? 0.95 : 0.8) / img.ratio, w = img.img.width * scale, hh = img.img.height * scale;
    ctx.drawImage(img.img, x - w / 2, bottom - hh, w, hh); bottom -= hh - 2;
  }
  if (zoom >= 17 && v.headsign) {
    const t = headsignImage('→ ' + v.headsign, dark, labelsLeft > 0);
    if (t) ctx.drawImage(t.img, x - t.w / 2, bottom - t.h, t.w, t.h);
  }
  ctx.globalAlpha = a0;
}

function headsignImage(text: string, dark: boolean, make = true) {
  const key = text + (dark ? '\u0001' : '');
  let out = headsigns.get(key);
  if (out || !make) return out || null;
  labelsLeft--;
  const r = ratio(), font = '600 11px system-ui, -apple-system, "Segoe UI", Roboto, sans-serif';
  const c = document.createElement('canvas'), g = c.getContext('2d')!;
  g.font = font;
  const w = Math.ceil(g.measureText(text).width) + 6, hh = 16;
  c.width = w * r; c.height = hh * r;
  g.scale(r, r); g.font = font; g.textAlign = 'center'; g.textBaseline = 'bottom'; g.lineJoin = 'round';
  g.lineWidth = 3; g.strokeStyle = dark ? 'rgba(12,14,18,.92)' : 'rgba(255,255,255,.95)'; g.strokeText(text, w / 2, hh - 1);
  g.fillStyle = dark ? '#e9ecf1' : '#1d232c'; g.fillText(text, w / 2, hh - 1);
  if (headsigns.size > 400) headsigns.clear();
  headsigns.set(key, out = { img: c, w, h: hh });
  return out;
}

export const vehicleUnder = (p: Pt) => vehList.length > 0 && vehicleAt(p) != null;
function vehicleAt(p: Pt): { i: number; d: number } | null {
  let best: { i: number; d: number } | null = null, bestOut = 16;
  for (const hit of vehHits) for (const [a, b, half] of hit.cars) {
    const d = segDist(p.x, p.y, a.x, a.y, b.x, b.y);
    if (d - half < bestOut) { bestOut = d - half; best = { i: hit.i, d }; }
  }
  return best;
}
function propsOf(v: LiveVehicle): LiveVehicleProps {
  let p = vehProps.get(v);
  if (!p) {
    const c = lineColor(v.j), st = v.info?.state, glyph = vehicleGlyph(modeWord(v.line.mode)), x = v.extra ? 'x' : '', label = lineLabel(v.j);
    const id = (text: string, theme: string) => ['vh', glyph, c.bg.slice(1), c.fg.slice(1), text, x, theme].join('|');
    vehProps.set(v, p = { label, extra: !!v.extra, live: st !== LiveState.STALE && st !== LiveState.TIMETABLE,
      icon: id('', 'light'), pill: id(label, 'light'), iconD: id('', 'dark'), pillD: id(label, 'dark') });
  }
  return p;
}
const vehPopup = new maplibregl.Popup({ closeButton: false, className: 'pf-pop vh-pop', maxWidth: 'none', offset: 12 });
popupLayer(vehPopup, 'vehicle-popup');

export const badge = (j: LineLike) => lineVars(mk('span', 'j-badge', lineLabel(j)), j);
export const nounOf = (mode: LineMode) => (mode === 'train' || mode === 'cable' ? 'Platform' : mode === 'boat' ? 'Pier' : 'Bay');
export const platformWord = (j: LineLike) => nounOf(modeOf(j.category));
export const platformOf = (stop: StopCall) => ((stop.quay?.label || '') + (stop.quay?.sectors || '')) || '–';
export const compassWord = (deg: number) => COMPASS8[Math.round((((deg % 360) + 360) % 360) / 45) % 8];
export const cap = (s: string) => s.charAt(0).toUpperCase() + s.slice(1);
export const levelShort = (l: number) => (l < 0 ? '−' + -l : String(l));
export function splitPlatform(p: string | null | undefined): { num: string; sectors: string } {
  const m = /^(\d+)\s*([A-Z](?:\s*-\s*[A-Z])?|[A-Z]{2,})$/i.exec(p || '');
  if (!m) return { num: p || '', sectors: '' };
  let s = m[2].toUpperCase().replace(/\s*-\s*/, '–');
  if (!s.includes('–') && s.length > 1) s = `${s[0]}–${s[s.length - 1]}`;
  return { num: m[1], sectors: s };
}

export function start() {
  platformsReady.then(() => { boardingPointsReady = true; });
  KANTE_LIVE.setTramMarks((p, line) => tramStopMark(platformDetail.tramMarks, p, line));
  addMapTap((p) => {
    if (!vehList.length) return null;
    const hit = vehicleAt(p), v = hit && vehList[hit.i], s = v ? layout.shown.get(vehKey(v)) : undefined;
    const at = s ? s.ll : v?.from ? ll(v.from) : null;
    return v && at ? { d: hit!.d, open: () => openVehicle(v, at) } : null;
  });
  function openVehicle(v: LiveVehicle, at: LngLat) {
    const now = vehNow(), old = Date.now() - vehAt > VEH_DIM_MS, measured = !old && KANTE_LIVE.vehicleLeftMeasured(v);
    const how = old ? { text: `Not updated for ${Math.round((Date.now() - vehAt) / 60000) || 1} min: the live data is not coming through` }
      : KANTE_LIVE.liveText(v.info, { basis: v.basis, from: measured ? 'its last stop' : null, leftS: measured ? Math.max(0, now - v.dep) : null });
    const detail = h('p', 'vh-how', how.text);
    detail.dataset.devOnly = '';
    const status = old ? 'Live updates paused' : KANTE_LIVE.liveText(v.info, { basis: v.basis }, false).text;
    const body = h('div', null,
      h('div', 'pf-head', kBadge(v.j), h('span', 'pf-name', h('b', null, `to ${v.headsign}`), h('small', null, `Next stop: ${v.nextStop}`))),
      v.extra ? h('p', 'pf-note vh-extra', 'Extra journey, not in the timetable') : null, detail, status ? h('p', 'vh-how rider-only', status) : null,
      followHandler ? kBtn('vh-follow', `Follow ${propsOf(v).label} to ${v.headsign}`, () => { vehPopup.remove(); followHandler!(v); }, 'Follow') : null);
    popup.req++; platformPopup.remove(); vehPopup.setLngLat(at).setDOMContent(body).addTo(map);
  }
  map.on('moveend', () => { vehUpdate(); linesForView(); if (vehList.length) badgesLater(); });
  onThemeChange(() => { if (vehList.length) badgesLater(); });
  map.on('render', paintWithMap);
  map.on('resize', () => { sized = false; });
  window.addEventListener('resize', () => { sized = false; });
}

const keyOf = (p: LngLat) => Math.round(p[0] * 1e5) + ',' + Math.round(p[1] * 1e5);
function stationAt(uic: string) {
  const key = Station3D.has(uic), router = stationRouter();
  if (!key || !router) return null;
  if (!models.has(key)) { models.set(key, null); Station3D.loadData(key).then((m) => models.set(key, m)); }
  const m = models.get(key);
  return m ? { m, router } : null;
}
function tramEdge(s: KanteShownVehicle, key: string) {
  if (!tramStops && PLATFORMS.size) {
    tramStops = new Map();
    for (const uic of Object.keys(window.STATION3D_INDEX || {})) for (const e of PLATFORMS.get(uic)?.edges || []) tramStops.set(keyOf(e.ll), { uic, ref: e.ref });
  }
  const edge = tramStops?.get(key), st3 = edge && stationAt(edge.uic);
  if (!edge || !st3) return [];
  const { m, router } = st3, cache = modelLines.get(m) || modelLines.set(m, new Map()).get(m)!;
  const way = [key, s.rec.way?.path, s.prev?.way?.path, s.rec.onward?.way?.path, s.rec.behind?.path].join('|'), cached = cache.get(way);
  if (cached) return cached;
  const stop = m.stops.find((st) => st.mode === 'tram' && st.uic === edge.uic && st.ref === edge.ref), body = stop && KANTE_LIVE.bodyAt(s.rec, 1, 65, s.prev);
  if (!body) return [];
  const cum = cumKm(body), lines: LngLat[][] = [];
  for (const area of m.areas) {
    if (area.derived || area.level !== stop.level || area.kind !== 'platform' || !area.refs?.includes(edge.ref)) continue;
    const ring = area.ring.map((xy) => router.toLngLat(m, xy));
    for (let i = 0; i < ring.length; i++) {
      const a = ring[i], b = ring[(i + 1) % ring.length], p = projectOnto(body, cum, a), q = projectOnto(body, cum, b);
      if (p && q && Math.max(p.d, q.d) < 4 && Math.abs(p.km - q.km) > 0.85 * distKm(a, b)) lines.push([a, b]);
    }
  }
  if (cache.size > 150) cache.clear();
  cache.set(way, lines);
  return lines;
}
function drawVehiclePlatform(ctx: CanvasRenderingContext2D, s: KanteShownVehicle, screen: (p: LngLat) => Pt, color: string) {
  const mode = s.rec.line?.mode, to = ll(s.rec.to);
  if ((mode !== Mode.TRAM && mode !== Mode.RAIL) || distKm(s.ll, to) > 0.09) return;
  const key = keyOf(to), data = platformDetail.sectors?.[key];
  let lines: LngLat[][] = [];
  if (mode === Mode.RAIL && data) {
    const st3 = stationAt(data[0]);
    if (st3) lines = (st3.m.sectorSpans || []).filter((sp) => sp.ref === data[1]).map((sp) => (sp.line || [sp.a, sp.b]).map((xy) => st3.router.toLngLat(st3.m, xy)));
  } else if (mode === Mode.TRAM) lines = tramEdge(s, key);
  if (!lines.length && !data) return;
  ctx.save(); ctx.globalAlpha = 0.7; ctx.strokeStyle = color; ctx.lineWidth = 1; ctx.beginPath();
  for (const line of lines) line.forEach((p, i) => { const q = screen(p); if (i) ctx.lineTo(q.x, q.y); else ctx.moveTo(q.x, q.y); });
  ctx.stroke();
  if (mode === Mode.RAIL && data) {
    ctx.fillStyle = color; ctx.font = '600 11px system-ui'; ctx.textAlign = 'center';
    for (const [name, x, y] of data[2]) { const q = screen([x / 1e5, y / 1e5]); ctx.fillText(name, q.x, q.y - 3); }
  }
  ctx.restore();
}
