// ---- Live vehicles on the map, from zoom 14 when Settings has them on: the engine's stream when it has one, else every
//      15 s. Once a journey's route is chosen, only the vehicles of its rides, at any zoom, whether Settings has them on
//      or not (the one coming to your stop too). Not while the page is hidden.
//      Drawn on a canvas over the map, every frame, in the map's frame when it draws one (paintLoop()): below zoom 15
//      each as a pictogram, from zoom 15 as itself; tilted, in 3D on the land, and under it in a tunnel (vehicle-3d.ts). Where each is: src/live-layout.ts (the same code the replay
//      tools/vehicle_replay.mts measures); buses on the roads the map draws: src/live-lines.ts. ----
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
import { carBody, drawBodies, project3D, roofLine, TILTED, view3D, wayHeight, type Body, type CarLook, type Nose } from './vehicle-3d.ts';
import { anyBridges, BRIDGE_ZOOM, drawBridges, startBridges } from './bridge-3d.ts';
import { popupLayer } from '../layers.ts';
import { CLOCK, engineNow as vehNow, nowMs } from '../now.ts';
import { segDist } from '../geom2d.ts';

// ---------------------------------------------------------------- live vehicles on the map

/** A vehicle of the engine (Vehicles, the live stream) as the map keeps it: with the answer's time, its line (always
 *  one) and that line as a journey, and how live it is. */
export interface LiveVehicle extends Vehicle {
  line: Line;
  t: number;
  j: KanteJourneyLike;
  info: LiveInfo | null;
  /** Answers since that lacked it (it is kept for two: src/live-layout.ts mergeAnswer()). */
  missed?: number;
}
/** What is drawn of a vehicle's kind: sprite ids (sprites.ts), the pictogram alone and with the line number, on the light and on the dark map. */
interface LiveVehicleProps {
  label: string;
  icon: string;
  pill: string;
  iconD: string;
  pillD: string;
  /** Not in the timetable. */
  extra: boolean;
  /** Live (not the timetable alone, not stale). */
  live: boolean;
}
/** A platform as the timetable writes it, taken apart: "7A-D" → num "7", sectors "A–D". */
interface PlatformParts { num: string; sectors: string }

const VEH_MIN_ZOOM = 14;
const BODY_MIN_ZOOM = 15; // from here a vehicle is drawn as its body
const VEH_PILL_ZOOM = 16; // from here the vehicle shows its line number too
const DEST_MIN_ZOOM = 17; // …and where it goes
const VEH_MAX = 300; // enough for a city centre, light enough for a phone (the nearest the view's middle)
let vehList: LiveVehicle[] = [], vehBox: KanteBbox | null = null, vehStreamAbort: AbortController | null = null, vehPollTimer: number | null = null, vehReq = 0;
let vehRaf = 0;
// What is shown of each vehicle, frame by frame
const layout = new VehicleLayout<LiveVehicle>();
const vehKey = (v: LiveVehicle) => VehicleLayout.key(v);
// When the vehicles' data last came in (vehAt, ms of Date.now()): older than VEH_DIM_MS (the stream stalled, polls
// fail) they are drawn faded; older than VEH_DROP_MS they are taken off the map. They are moved on by the engine's
// clock (src/clock.ts engineNow(): as its answers tell it, never going back), so a wrong phone clock doesn't matter.
let vehAt = 0;
const VEH_DIM_MS = 45000, VEH_DROP_MS = 120000;

// ---- The lines the base map draws (swisstopo's base map, layer `transportation`), from its tiles at zoom 14 (the
//      most it has; the same addresses as the map's, so the browser's cache serves them): buses are laid onto its roads
//      (live-lines.ts layRoad), vehicles on rails drawn dashed where their track is in a tunnel (railTunnels). All of it
//      in a worker (lines-worker.ts), off the thread that draws the map: the tiles of the view only, from zoom 15 (where
//      vehicles are drawn as themselves). A bus is drawn once its way is laid; until then it is not (never laid onto the
//      road while one watches). Without a worker, the same here, a tile at a time while the map is still. ----
declare const __LINES_WORKER__: string | undefined;
const BASE_SOURCE = 'base_v1.0.0', BASE_TILES = 'https://vectortiles.geo.admin.ch/tiles/ch.swisstopo.base.vt/v1.0.0/{z}/{x}/{y}.pbf';
const LINE_CLASSES = new Set([...ROAD_CLASSES, ...RAIL_CLASSES]);
const MAX_TILES = 24; // then they start again (a long way off)
// the tiles taken in (or asked for, or that failed: asked for again after a while)
const tilesIn = new Set<string>(), tileBusy = new Set<string>(), tileFailed = new Map<string, number>();
let tileGen = 0; // how often they started again (a worker's answer for tiles asked before that is of no use)
let layGen = 0; // how often more lines came: a way laid before that, not in full, is laid again
let linesFrom = 0; // when the view's tiles were last asked for (performance.now())
type Laid = { pts: LngLat[] | null; cum: number[]; tunnel: Uint8Array | null; complete: boolean };
let worker: Worker | null = null;
try { if (typeof __LINES_WORKER__ === 'string' && window.Worker) worker = new Worker(new URL(__LINES_WORKER__, document.baseURI)); } catch { worker = null; }
// the ways laid in the worker (road: onto the roads; rail: where in tunnels), or asked for there
const laid = { road: new Map<string, Laid | 'asked'>(), rail: new Map<string, Laid | 'asked'>() };
// without a worker: the lines here
let roads = new DrawnLines(), rails = new DrawnLines();
function fromWorker(kind: 'road' | 'rail', path: string) {
  const x = laid[kind].get(path);
  if (x && x !== 'asked') return x;
  if (!x) {
    if (laid[kind].size > 4000) laid[kind].clear();
    laid[kind].set(path, 'asked');
    worker!.postMessage({ type: 'lay', kind, path, gen: layGen } satisfies LinesAsk);
  }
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
  worker.onmessage = (e: MessageEvent<LinesAnswer>) => {
    const m = e.data;
    if (m.type === 'tiles') {
      if (m.gen !== tileGen) return; // asked before starting again: of no use
      for (const t of m.done) { tilesIn.add(t); tileBusy.delete(t); tileFailed.delete(t); }
      for (const t of m.failed) { tileBusy.delete(t); tileFailed.set(t, performance.now()); }
      if (m.done.length) linesCame();
    } else {
      // laid before more lines came (or before starting again) and not in full: asked again
      if (m.gen !== layGen && !m.complete) { if (laid[m.kind].get(m.path) === 'asked') laid[m.kind].delete(m.path); return; }
      const pts: LngLat[] | null = m.pts ? Array.from({ length: m.pts.length / 2 }, (_, k) => [m.pts![2 * k], m.pts![2 * k + 1]] as LngLat) : null;
      laid[m.kind].set(m.path, { pts, cum: Array.from(m.cum), tunnel: m.tunnel, complete: m.complete });
      relayLater(); // a way laid again (more tiles came): in place of the one before, where no vehicle is drawn on it yet
    }
  };
  // the worker failed: the lines here, from the start
  worker.onerror = () => { worker = null; tilesIn.clear(); tileBusy.clear(); laid.road.clear(); laid.rail.clear(); setLaying(); linesForView(); };
}
// more lines came: the ways laid without them are laid again
function linesCame() {
  layGen++;
  for (const m of [laid.road, laid.rail]) for (const [k, x] of m) if (x === 'asked' || !x.complete) m.delete(k);
  KANTE_LIVE.linesCame();
  relayLater();
}
/** The base map's tile address (from its source: getStyle() would copy the whole style for it). */
function tileUrl() {
  const src = map.getSource(BASE_SOURCE) as maplibregl.VectorTileSource | undefined;
  return (src && src.tiles && src.tiles[0]) || BASE_TILES;
}
/** The tiles of the view (and a little round it), from zoom 15 where vehicles are drawn as themselves (tilted from 14,
 *  where the bridges stand: a train's pictogram on one needs its way's tracks): asked for. */
function linesForView() {
  if (!vehBox || map.getZoom() < (map.getPitch() > TILTED ? BRIDGE_ZOOM : BODY_MIN_ZOOM)) return;
  const v = map.getBounds(), now = performance.now();
  const want = tilesInBox(KANTE_LIVE.padBbox([v.getWest(), v.getSouth(), v.getEast(), v.getNorth()], 0.1), 14)
    .filter((t) => !tilesIn.has(t) && !tileBusy.has(t) && !(now - (tileFailed.get(t) || -1e9) < 20000)).slice(0, MAX_TILES);
  if (!want.length) return;
  if (tilesIn.size + want.length > MAX_TILES) {
    tileGen++;
    layGen++;
    tilesIn.clear();
    for (const t of tileBusy) if (!want.includes(t)) tileBusy.delete(t);
    laid.road.clear(); laid.rail.clear();
    if (worker) worker.postMessage({ type: 'reset' } satisfies LinesAsk);
    roads = new DrawnLines(); rails = new DrawnLines();
    setLaying();
  }
  linesFrom = now;
  for (const t of want) tileBusy.add(t);
  if (worker) worker.postMessage({ type: 'tiles', url: tileUrl(), tiles: want, gen: tileGen } satisfies LinesAsk);
  else for (const t of want) tileHere(t);
}
// without a worker: a tile taken in here, while the map is still
function tileHere(t: string) {
  const [x, y] = t.split('/').map(Number);
  fetch(tileUrl().replace('{z}', '14').replace('{x}', String(x)).replace('{y}', String(y)))
    .then((r) => (r.ok ? r.arrayBuffer() : Promise.reject(new Error(String(r.status)))))
    .then((buf) => whenStill(() => {
      const all = tileLines(new Uint8Array(buf), 14, x, y, 'transportation', LINE_CLASSES);
      roads.add(t, all.filter((l) => ROAD_CLASSES.has(l.cls)));
      rails.add(t, all.filter((l) => RAIL_CLASSES.has(l.cls)));
      tilesIn.add(t);
      tileFailed.delete(t);
      linesCame();
    }))
    .catch(() => { tileFailed.set(t, performance.now()); })
    .finally(() => tileBusy.delete(t));
}
/** The ways laid before the tiles around them came: laid again a few at a time when the page has a moment (not in a frame). */
let relayTimer = 0;
function relayLater() {
  if (relayTimer) return;
  relayTimer = 1;
  idle((d) => { relayTimer = 0; if (KANTE_LIVE.relayLines(Math.max(4, d.timeRemaining() - 1))) relayLater(); });
}
// (while the map is being dragged, pinched or zoomed, not before it stops, or a second has gone: such work takes a few
// milliseconds at once, which a frame of the gesture would wait for)
function idle(f: IdleRequestCallback, since = performance.now()) {
  const go: IdleRequestCallback = (d) => {
    if (map.isMoving() && performance.now() - since < 1000) setTimeout(() => idle(f, since), 100);
    else f(d);
  };
  if (window.requestIdleCallback) window.requestIdleCallback(go, { timeout: 500 });
  else setTimeout(() => go({ didTimeout: false, timeRemaining: () => 4 }), 50);
}
/** f once the map is not moving (a tile's lines take a few milliseconds). */
function whenStill(f: () => void): Promise<void> {
  return new Promise((done) => {
    const go = () => (map.isMoving() ? setTimeout(go, 200) : (f(), done()));
    go();
  });
}
/** A road vehicle at p is drawn as its body once the lines of its tile have come (or failed, or after a moment without
 *  them): never laid onto the road while one watches. */
const linesReady = (p: LngLat) => tilesIn.has(tileKey(p, 14)) || tileFailed.has(tileKey(p, 14)) || performance.now() - linesFrom > 2500;

// During a journey: the trips of its rides (`tripId|serviceDate`), and the box around their stops
function journeyTrips(): Set<string> | null {
  if (!journey.dest || !journey.conn) return null;
  return new Set(journey.conn.parts.filter(isRide).flatMap((s) => s.legs.map((l) => l.tripId + '|' + l.serviceDate)));
}
/** The journey's trips, when it has any (a walk, or no connection found, has none: null). */
const journeyRides = () => { const t = journeyTrips(); return t && t.size ? t : null; };
// The box a journey's vehicles are asked for: around all its stops where that is small enough for the engine (it answers
// boxes up to 120 km across, padded); a longer one (Geneva to Zurich): the part the map shows, else around where its
// first ride is boarded (never the middle of the way, where neither end is)
const diagKm = (b: KanteBbox) => distKm([b[0], b[1]], [b[2], b[3]]);
function journeyView(shown: KanteBbox): KanteBbox {
  const all = journeyBox()!;
  if (focusAt) all.splice(0, 4, Math.min(all[0], focusAt[0]), Math.min(all[1], focusAt[1]), Math.max(all[2], focusAt[0]), Math.max(all[3], focusAt[1]));
  if (diagKm(all) * 1.6 <= KANTE_LIVE.MAX_BBOX_KM * 0.95) return all;
  if (diagKm(shown) * 1.35 <= KANTE_LIVE.MAX_BBOX_KM * 0.95) return shown;
  const q = journey.conn!.parts.filter(isRide)[0]?.stops[0]?.quay?.pos;
  if (!q) return shown;
  const [lon, lat] = ll(q);
  return [lon - 0.05, lat - 0.035, lon + 0.05, lat + 0.035];
}
// The box the one vehicle followed is asked for: the map, and where it is (as drawn, while the live layer has it; else
// where its trip's answer says, which may be elsewhere); a box too large for the engine (zoomed far out, or the
// vehicle far off): around where it is, else the map's middle (where the camera keeps it)
function followView(shown: KanteBbox): KanteBbox {
  // (where it was last drawn while that is the last second: a vehicle gone from the answers, once the map moved
  // away, is looked for where the trip says it is, as vehicle-follow.ts follows it then)
  const s = vehFocusNow();
  const at = (s && performance.now() - s.at < 1000 ? s.ll : null) || focusAt;
  const all: KanteBbox = at ? [Math.min(shown[0], at[0]), Math.min(shown[1], at[1]), Math.max(shown[2], at[0]), Math.max(shown[3], at[1])] : shown;
  if (diagKm(all) * 1.35 <= KANTE_LIVE.MAX_BBOX_KM * 0.95) return all;
  const [lon, lat] = at || map.getCenter().toArray();
  return [lon - 0.05, lat - 0.035, lon + 0.05, lat + 0.035];
}
function journeyBox(): KanteBbox | null {
  if (!journey.conn) return null;
  let w = Infinity, s = Infinity, e = -Infinity, n = -Infinity;
  for (const r of journey.conn.parts.filter(isRide)) for (const c of r.stops) {
    if (!c.quay?.pos) continue;
    const [lon, lat] = ll(c.quay.pos);
    w = Math.min(w, lon); e = Math.max(e, lon); s = Math.min(s, lat); n = Math.max(n, lat);
  }
  return Number.isFinite(w) ? [w, s, e, n] : null;
}
// ---- For src/app/vehicle-follow.ts and src/app/search-pins.ts: one line's vehicles only (at any zoom, Settings' live
//      vehicles on or not), and one vehicle followed: drawn with a ring round it (moved on every frame, as
//      they all are), and where it was drawn last. ----
/** One line's vehicles, as search-pins.ts asks for them: its key, which vehicles are of it, the box they were found in. */
interface VehLineFilter { key: string; match: (line: Line) => boolean; box: KanteBbox }
let lineFilter: VehLineFilter | null = null;
/** Only this line's vehicles (null: all of them again, from zoom 14 as Settings has it). */
export function vehLine(f: VehLineFilter | null) {
  if ((f && f.key) === (lineFilter && lineFilter.key)) return;
  lineFilter = f;
  vehUpdate();
}
/** The vehicles the map has now (only a line's while vehLine() has one, only a journey's during a journey). */
export const vehShown = (): readonly LiveVehicle[] => vehList;
/** The engine has answered for what is asked now (a line's vehicles: an empty list then means none). */
export const vehAnswered = () => vehAt > 0;
let focusKey: string | null = null;
/** A place the vehicles of a journey are asked for too (the vehicle followed, still on its way to the journey's stops). */
let focusAt: LngLat | null = null;
/** Where the followed vehicle was drawn (or is, off the screen), as of `at` (performance.now()). */
interface VehFocusSample { key: string; ll: LngLat; at: number; v: LiveVehicle; drawn: boolean; /** ms since the live data last came in, when longer than it should be (0: fresh) */ old: number }
let focusSample: VehFocusSample | null = null;
/** The vehicle followed (`tripId|serviceDate`), or none; `at`: where it is said to be, when it may be outside the box a
 *  journey's vehicles are asked for. */
export function vehFocus(key: string | null, at: LngLat | null = null) {
  const moved = (at && at.join()) !== (focusAt && focusAt.join());
  focusAt = at;
  const other = key !== focusKey;
  if (other) { focusKey = key; focusSample = null; }
  if (moved || other) vehUpdate(); // (a vehicle followed outside a journey is asked for even while the map shows none: below)
}
/** Where the followed vehicle was drawn in the last frame; null while the live layer does not have it. */
export const vehFocusNow = (): VehFocusSample | null => (focusSample && focusSample.key === focusKey ? focusSample : null);
let followHandler: ((v: LiveVehicle) => void) | null = null;
/** A tapped vehicle's card offers "Follow", which calls this. */
export function onFollowVehicle(fn: (v: LiveVehicle) => void) { followHandler = fn; }

// what the vehicles are fetched for: 'map' (all around, from zoom 14, when Settings has them on), a journey's trips,
// one line's, or the one vehicle followed (a departure on a stop's board) while the map shows none: Settings has them
// off by default, and the vehicle followed is drawn all the same
let vehMode = '';
const mapWants = () => map.getZoom() >= VEH_MIN_ZOOM && SETTINGS.prefs().liveVehicles !== false;
/** Only the vehicle followed is asked for: outside a line, while the map shows no vehicles (or during a journey that
 *  has no rides: a walk, no connection found). */
const followOnly = () => !!focusKey && !lineFilter && (journey.dest ? !journeyRides() : !mapWants());
const vehWanted = () => !!KANTE && KANTE.ok() && !document.hidden && (journey.dest
  ? !!journeyRides() || !!focusKey
  : !!lineFilter || !!focusKey || mapWants());
/** The live layer shows this trip's vehicle now (a journey's ride: then its own marker is not needed). */
export function vehShowsTrip(tripId: string, serviceDate: string) {
  return Date.now() - vehAt < VEH_DIM_MS && drawnTrips.has(tripId + '|' + serviceDate);
}
/** The trips drawn in the last frame. */
let drawnTrips = new Set<string>();
export function vehStop() {
  vehReq++;
  if (vehStreamAbort) { vehStreamAbort.abort(); vehStreamAbort = null; }
  clearInterval(vehPollTimer);
  cancelAnimationFrame(vehRaf);
  vehPollTimer = null;
  vehRaf = 0;
  vehMode = '';
  layout.forget(new Set());
  vehBox = null;
  vehList = [];
  vehAt = 0;
  vehPopup.remove();
  paint();
}
export function vehUpdate() {
  if (!vehWanted()) { if (vehBox || vehList.length) vehStop(); return; }
  const trips = journeyRides(), line = trips ? null : lineFilter, one = !trips && !line && followOnly();
  const mode = trips ? [...trips].sort().join(',') : line ? 'line:' + line.key : one ? 'trip:' + focusKey : 'map';
  const b = map.getBounds(), shown: KanteBbox = [b.getWest(), b.getSouth(), b.getEast(), b.getNorth()];
  // a line's: the box it was found in while the map shows a part of it, else the map
  const view: KanteBbox = trips ? journeyView(shown) : line && KANTE_LIVE.bboxContains(line.box, shown) ? line.box : one ? followView(shown) : shown;
  if (mode === vehMode && vehBox && KANTE_LIVE.bboxContains(vehBox, view)) return; // still covered: keep the stream / poll as it is
  if (mode !== vehMode) vehStop();
  else {
    // the map moved on: a stream for the new box, and what is shown stays (gliding on) until its first answer
    vehReq++;
    if (vehStreamAbort) { vehStreamAbort.abort(); vehStreamAbort = null; }
    clearInterval(vehPollTimer);
    vehPollTimer = null;
  }
  vehMode = mode;
  vehBox = KANTE_LIVE.padBbox(view, trips || line || one ? .3 : .35);
  if (!KANTE_LIVE.bboxOk(vehBox)) { vehBox = null; return; }
  linesForView();
  const bbox = KANTE_LIVE.bboxOf(vehBox), id = vehReq;
  if (KANTE!.has('stream')) vehStream(bbox, id);
  else vehPoll(bbox, id);
  paintLoop();
}
// Polled every VEH_POLL_MS (no stream, or while it is down)
const VEH_POLL_MS = 15000;
function vehPoll(bbox: BBox, id: number) {
  if (vehPollTimer != null || id !== vehReq) return;
  vehFetch(bbox, id);
  vehPollTimer = setInterval(() => vehFetch(bbox, id), VEH_POLL_MS);
}
function vehPollStop() { clearInterval(vehPollTimer); vehPollTimer = null; vehPollGen++; }
let vehPollGen = 0; // a poll's answer that comes after the polls were stopped (the stream is back) is dropped
// The live stream (StreamVehicles): an answer every few seconds while it is open. It is opened again whenever it
// ends or breaks (the engine restarting, the network gone, too many streams open on the engine), after a pause that
// grows with each failure in a row (STREAM_RETRY_MS, up to STREAM_RETRY_MAX_MS); meanwhile the vehicles are polled,
// so they keep moving. A stream that is open but brings nothing for VEH_STALL_MS (held back on the way) counts as
// broken. Ended by vehStop() or a new box (vehReq).
const STREAM_RETRY_MS = 2000, STREAM_RETRY_MAX_MS = 60000, VEH_STALL_MS = 40000;
async function vehStream(bbox: BBox, id: number) {
  let fails = 0;
  while (id === vehReq) {
    const ctl = new AbortController();
    vehStreamAbort = ctl;
    let stall = 0, stalled = false;
    const watch = () => { clearTimeout(stall); stall = setTimeout(() => { stalled = true; ctl.abort(); }, VEH_STALL_MS); };
    watch();
    try {
      for await (const data of KANTE!.streamVehicles(bbox, ctl.signal)) {
        if (id !== vehReq) return;
        watch();
        fails = 0;
        vehPollStop(); // (the stream is back)
        vehSet(data);
      }
    } catch (e) {
      // (refused or failed: polled meanwhile, and asked again)
    } finally {
      clearTimeout(stall);
    }
    if (id !== vehReq || (ctl.signal.aborted && !stalled)) return; // ended here: vehStop(), another box
    if (!KANTE!.has('stream')) { vehPoll(bbox, id); return; } // (the engine says it has none now)
    fails++;
    vehPoll(bbox, id); // (stopped again by the stream's first answer)
    await new Promise((done) => setTimeout(done, Math.min(STREAM_RETRY_MAX_MS, STREAM_RETRY_MS * 2 ** Math.min(fails - 1, 5))));
  }
}
// a new box's first fetch while the old box's is on its way: made as soon as that one ends, not 15 s later
const vehFetchOne = oneAtATime(async (bbox: BBox, id: number) => {
  const gen = vehPollGen;
  const data = await KANTE!.vehicles(bbox).catch(() => null);
  if (data && id === vehReq && gen === vehPollGen) vehSet(data);
}, (id) => id === vehReq && vehPollTimer != null && !document.hidden);
function vehFetch(bbox: BBox, id: number) {
  if (!document.hidden) vehFetchOne(bbox, id);
}
/** An empty line, for a vehicle the engine sent without one. */
const NO_LINE: Line = { $typeName: 'kante.v1.Line', name: '', category: '', mode: Mode.UNSPECIFIED, operator: '' };
function vehSet(data: VehiclesResponse) {
  const t = data && Number.isFinite(data.t) ? data.t : nowMs() / 1000;
  vehAt = Date.now();
  // the nearest the view's middle first, as many as a phone draws smoothly
  const trips = journeyRides(), c = map.getCenter(), kx = Math.cos((c.lat * Math.PI) / 180);
  // (a line's only; the one followed is never left out)
  const near = (v: Vehicle) => { const p = ll(v.point || v.from); return focusKey === VehicleLayout.key(v) ? -1 : ((p[0] - c.lng) * kx) ** 2 + (p[1] - c.lat) ** 2; };
  const line = trips ? null : lineFilter, one = !trips && !line && followOnly() ? focusKey : null;
  // (during a journey, a departure followed from a stop's board too)
  let list = ((data && data.vehicles) || []).filter((v) => (trips ? trips.has(v.tripId + '|' + v.serviceDate) || v.tripId + '|' + v.serviceDate === focusKey
    : line ? line.match(v.line || NO_LINE) : !one || v.tripId + '|' + v.serviceDate === one));
  if (list.length > VEH_MAX) list = list.map((v) => [near(v), v] as const).sort((a, b) => a[0] - b[0]).slice(0, VEH_MAX).map((x) => x[1]);
  vehList = mergeAnswer(vehList, list.map((v): LiveVehicle => ({ ...v, line: v.line || NO_LINE, t, j: KANTE_LIVE.journeyLike(v.line, v.headsign), info: KANTE_LIVE.liveInfoOf(v) })));
  layout.forget(new Set(vehList.map(vehKey)));
  layLater();
  badgesLater();
  paintLoop();
}
// Their badges (and from zoom 15 the destinations of those in view) made ahead, when the page has a moment: made in
// the frame that first needs them, all at once as a zoom passes 16 or 17, they held that frame up by tens of ms
let badgeTimer = 0;
function badgesLater() {
  if (badgeTimer) return;
  badgeTimer = 1;
  idle((d) => {
    badgeTimer = 0;
    const until = performance.now() + Math.max(2, d.timeRemaining() - 1), dark = currentTheme() === 'dark';
    const dest = map.getZoom() >= BODY_MIN_ZOOM;
    const over = () => performance.now() > until;
    for (const v of vehList) {
      if (over()) { badgesLater(); return; }
      const p = propsOf(v);
      spriteImage(dark ? p.iconD : p.icon);
      if (over()) { badgesLater(); return; }
      spriteImage(dark ? p.pillD : p.pill);
      if (over()) { badgesLater(); return; }
      if (dest && v.headsign && drawnTrips.has(vehKey(v))) headsignImage('→ ' + v.headsign, dark);
    }
  });
}
// The buses' ways laid onto the roads ahead of drawing them, a few at a time when the page has a moment
let layTimer = 0;
function layLater() {
  if (layTimer) return;
  layTimer = 1;
  idle((d) => {
    layTimer = 0;
    // what the moment allows, at least a few milliseconds (a page that is never idle still gets them laid)
    const until = performance.now() + Math.max(4, d.timeRemaining() - 1);
    for (const v of vehList) {
      if (performance.now() > until) { layLater(); return; }
      if (v.line.mode === Mode.BUS || v.line.mode === Mode.ON_DEMAND) {
        KANTE_LIVE.pointAtShare(v, 0.5);
        for (const w of [v.onward?.way, v.behind]) if (w && w.path) KANTE_LIVE.pointAtShare({ ...v, way: w }, 0.5);
      }
    }
  });
}

// ---- Drawn on a canvas over the map, every frame (in the map's own frame when it draws one), not through the map's
//      data (which redraws a fraction of a second later, so they could only step). From zoom 15 each as its parts seen
//      from above: rigid carriages, each a straight body from where its back is on the way to where its front is,
//      linked at their joints (so they follow the curve as a real train does, not as a snake), as long and wide as
//      such a vehicle (at least a few pixels wide), rounded at the cabs, shaded across the roof, with windows along the
//      sides and a windscreen at the front; in its line's colour (lineColor(): Bern's tram 9 is yellow); dashed and
//      paler in a tunnel. Over it its badge (what it is and its line, as below zoom 15), from zoom 17 where it goes.
//      Below zoom 15: the pictogram of what it is, in its line's colour. ----
// A colour moved towards black (f < 1) or white (f > 1); kept once worked out
const shades = new Map<string, string>();
function shade(hex: string, f: number) {
  const key = hex + f;
  let out = shades.get(key);
  if (out) return out;
  const m = /^#?([0-9a-f]{6})$/i.exec(hex);
  if (!m) return hex;
  const n = parseInt(m[1], 16), ch = (x: number) => Math.round(f <= 1 ? x * f : x + (255 - x) * (f - 1)).toString(16).padStart(2, '0');
  out = '#' + ch(n >> 16) + ch((n >> 8) & 255) + ch(n & 255);
  shades.set(key, out);
  return out;
}

let vcv: HTMLCanvasElement | null = null, vctx: CanvasRenderingContext2D | null = null, drawnAny = false, bridgesDrawn = false;
// The canvas at the map's own pixel ratio (at most 2: a 3× screen is drawn at 2×, as the map is)
const ratio = () => Math.min(window.devicePixelRatio || 1, 2);
/** What was drawn of each vehicle, for taps: its index and its carriages as screen rectangles (back, front, half width). */
type Pt = { x: number; y: number };
let vehHits: { i: number; cars: [Pt, Pt, number][] }[] = [];
let cssW = 0, cssH = 0;
let sized = false; // (reading the page's layout every frame is dear: only on a resize)
function canvasSize() {
  if (!vcv) return;
  if (sized) return;
  sized = true;
  const c = map.getCanvas(), dpr = ratio(), w = c.clientWidth, hh = c.clientHeight;
  cssW = w; cssH = hh;
  if (vcv.width !== Math.round(w * dpr) || vcv.height !== Math.round(hh * dpr)) {
    vcv.width = Math.round(w * dpr);
    vcv.height = Math.round(hh * dpr);
    vcv.style.width = w + 'px';
    vcv.style.height = hh + 'px';
  }
}
function canvasReady() {
  if (vcv) return vctx;
  vcv = document.createElement('canvas');
  vcv.className = 'kveh-canvas';
  vcv.setAttribute('aria-hidden', 'true'); // (a picture: the vehicles are said by their cards and the follow card)
  Object.assign(vcv.style, { position: 'absolute', left: '0', top: '0', pointerEvents: 'none' });
  // over the map, under its markers and popups
  map.getCanvas().after(vcv);
  vctx = vcv.getContext('2d');
  canvasSize();
  return vctx;
}
// From [lon, lat] to the screen, for one frame: a flat map (no tilt) is Mercator scaled, turned and moved, worked out
// from three points; a tilted one (following a ride) through the map itself
type Project = (p: LngLat) => Pt;
function projector(): Project {
  if (map.getPitch() > 0.01) return (p) => map.project(p as maplibregl.LngLatLike);
  const c = map.getCenter(), mc = maplibregl.MercatorCoordinate.fromLngLat(c), d = 1 / (512 * 2 ** map.getZoom());
  const o = map.project(c), ex = map.project(new maplibregl.MercatorCoordinate(mc.x + d, mc.y).toLngLat()), ey = map.project(new maplibregl.MercatorCoordinate(mc.x, mc.y + d).toLngLat());
  const ax = (ex.x - o.x) / d, ay = (ex.y - o.y) / d, bx = (ey.x - o.x) / d, by = (ey.y - o.y) / d;
  return (p) => {
    const x = mercX(p[0]) - mc.x, y = mercY(p[1]) - mc.y;
    return { x: o.x + ax * x + bx * y, y: o.y + ay * x + by * y };
  };
}
// ---- When they are drawn: in every frame, with the map's camera of that frame. A frame the map draws as well, from
//      its 'render' event (start()): the map applies a drag's, a pinch's or a wheel's moves inside its own frame, so
//      drawn before it they would be a frame behind. Any other frame (the map still, a finger resting on it during a
//      gesture, a wheel zoom winding down), from the loop here, which leaves out a frame the map has drawn, or will.
//      The vehicles' own motion goes on in every frame drawn, the map moving or not. ----
// The loop leaves a frame to the map when the map has drawn in it already (the frame's time, as the map's 'render'
// saw it), or has a frame of its own coming: MapLibre keeps that request in `_frameRequest` while it is pending
// (Map.triggerRepaint). Neither is needed for what is shown, only to draw once a frame: without them (an older
// browser, another MapLibre) both draw in such a frame, each with the camera the map has then.
const mapFrame = map as unknown as { _frameRequest?: unknown };
const frameTime = () => (document.timeline ? document.timeline.currentTime : null);
let mapDrewAt: CSSNumberish | null = null;
function paintLoop() {
  if (!vehRaf) vehRaf = requestAnimationFrame(loopFrame);
}
function loopFrame() {
  vehRaf = 0;
  if (!vehList.length && !drawnAny) return; // nothing to draw: started again by the next answer
  vehRaf = requestAnimationFrame(loopFrame);
  if (mapFrame._frameRequest != null || (mapDrewAt != null && mapDrewAt === frameTime())) return;
  paint();
}
/** The map has drawn a frame: the vehicles with it, with the camera it has drawn. */
function paintWithMap() {
  if (!vehList.length && !drawnAny && !bridgesDrawn && !anyBridges()) return;
  mapDrewAt = frameTime();
  paint();
}
function paint() {
  if (!vehList.length && !drawnAny && !bridgesDrawn && !anyBridges()) return; // nothing drawn, nothing to draw
  const now = performance.now();
  const ctx = canvasReady();
  if (!ctx || !vcv) return;
  if (Date.now() - vehAt > VEH_DROP_MS && vehList.length) { vehList = []; layout.forget(new Set()); vehPopup.remove(); }
  const zoom = map.getZoom(), tNow = vehNow();
  if (drawnAny || bridgesDrawn) {
    canvasSize();
    ctx.setTransform(1, 0, 0, 1, 0, 0);
    ctx.clearRect(0, 0, vcv.width, vcv.height);
    drawnAny = bridgesDrawn = false;
  }
  // the bridges in 3D on the tilted map, under the vehicles, with or without them (bridge-3d.ts: static, drawn in the
  // map's own frames; no loop of their own)
  const v3 = anyBridges() ? view3D() : null;
  if (v3) {
    canvasSize();
    ctx.setTransform(ratio(), 0, 0, ratio(), 0, 0);
    bridgesDrawn = drawBridges(ctx, v3, currentTheme() === 'dark', shade);
  }
  vehHits = [];
  const drawn = new Set<string>();

  // a journey's vehicles at any zoom (its route is chosen: the vehicles of its rides, Live vehicles on or not), a line's
  // and the one followed too; the others from zoom 14
  if (!vehList.length || !Number.isFinite(tNow) || (zoom < VEH_MIN_ZOOM && !journeyTrips() && !lineFilter && !focusKey)) {
    drawnTrips = drawn; return;
  }
  canvasSize();
  const dpr = ratio();
  ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
  drawnAny = true;
  // the buses' ways not laid yet: a few milliseconds of laying a frame, the rest in the frames after (and when idle)
  KANTE_LIVE.layBudget(4);
  // (moved on every frame where they can be seen; the others a few times a second)
  labelsLeft = 3;
  const project = projector(), near = (p: LngLat) => { const q = project(p); return q.x > -cssW && q.y > -cssH && q.x < 2 * cssW && q.y < 2 * cssH; };
  focusDrawn = null;
  layout.depths = !!view3D(); // (where each carriage is in a tunnel: only drawn tilted)
  try {
    layout.step(vehList, tNow, now, near);
    drawnTrips = drawn;
    paintVehicles(ctx, zoom, now, project);
  } finally { if (KANTE_LIVE.layBudget(Infinity)) layLater(); }
  if (focusKey) {
    // where it is drawn (its body's middle; held back behind the one in front, that is not where it is shown going)
    const s = layout.shown.get(focusKey), v = s && vehList.find((x) => vehKey(x) === focusKey);
    const old = Date.now() - vehAt;
    focusSample = s && v ? { key: focusKey, ll: focusDrawn || s.ll, at: now, v, drawn: drawn.has(focusKey), old: old > VEH_DIM_MS ? old : 0 } : null;
  }
}
let boardingPointsReady = false;
let focusDrawn: LngLat | null = null; // where the followed vehicle's body was drawn in this frame
function paintVehicles(ctx: CanvasRenderingContext2D, zoom: number, now: number, project: Project) {
  const drawn = drawnTrips;
  const old = Date.now() - vehAt > VEH_DIM_MS, dark = currentTheme() === 'dark';
  // one vehicle followed (vehicle-follow.ts): the others fade back and lose their badges, so it stands out
  const aside = (k: string) => !!focusKey && k !== focusKey;
  const pad = 60;
  if (zoom < BODY_MIN_ZOOM) {
    // the pictograms, as large as the map's symbols were (from 0.62 at zoom 14 to 0.8 at 16, exponentially)
    const size = Math.max(0.5, 0.62 + (0.8 - 0.62) * (1.5 ** (zoom - VEH_MIN_ZOOM) - 1) / (1.5 ** 2 - 1));
    const v3 = view3D();
    vehList.forEach((v, i) => {
      const s = layout.shown.get(vehKey(v));
      if (!s) return;
      let q = project(s.ll);
      const p = propsOf(v), img = spriteImage(dark ? p.iconD : p.icon);
      // (on the land first, with room round the screen: under it, it is drawn a little lower)
      if (!img || q.x < -3 * pad || q.y < -3 * pad || q.x > cssW + 3 * pad || q.y > cssH + 3 * pad) return;
      // tilted, in a tunnel or on a bridge: where it is under the land or up on the deck (as from zoom 15; where the map
      // has its way's tracks), not on top of the land
      if (v3) {
        const spot = KANTE_LIVE.bodyDepths(s.rec, s.f, 0, s.prev, 0, [0])[0];
        const under = spot && project3D(v3, s.ll, wayHeight(v3, s.ll, spot));
        if (under) q = under;
      }
      if (q.x < -pad || q.y < -pad || q.x > cssW + pad || q.y > cssH + pad) return;
      const w = (img.img.width / img.ratio) * size, hh = (img.img.height / img.ratio) * size;
      ctx.globalAlpha = aside(vehKey(v)) ? 0.3 : old || !p.live ? 0.45 : 1;
      ctx.drawImage(img.img, q.x - w / 2, q.y - hh / 2, w, hh);
      vehHits.push({ i, cars: [[q, q, Math.max(w, hh) / 2 + 4]] });
      drawn.add(vehKey(v));
      if (vehKey(v) === focusKey) { focusDrawn = s.ll; focusRing(ctx, q, Math.max(w, hh) / 2 + 6, dark ? lineColor(v.j).dline : lineColor(v.j).line); }
    });
    ctx.globalAlpha = 1;
    return;
  }
  const lat = map.getCenter().lat, pxPerM = 1 / metresPerPixel(lat, zoom);
  // in view as far as its body reaches; a road vehicle once the roads around it have come and its way is laid onto
  // them (never laid while one watches)
  // (and around it, as far again as the screen is large: laid out, not drawn, so they are kept apart before they show)
  const inView = (p: LngLat, v: LiveVehicle, make: Make, reachM: number): boolean | 'near' => {
    // A Basel tram waiting at a stop must use the same reference from its first drawn frame.
    if (!boardingPointsReady && v.line.mode === Mode.TRAM && /Basler Verkehrs|Baselland Transport/i.test(v.line.operator)) {
      startPlatforms(); return false;
    }
    if (make.road && !(linesReady(p) && KANTE_LIVE.isLaid(layout.shown.get(vehKey(v))!.rec))) return false;
    const q = project(p), r = pad + reachM * pxPerM;
    if (q.x > -r && q.y > -r && q.x < cssW + r && q.y < cssH + r) return true;
    return q.x > -cssW && q.y > -cssH && q.x < 2 * cssW && q.y < 2 * cssH ? 'near' : false;
  };
  const labels: { v: LiveVehicle; x: number; y: number; dim: boolean }[] = [];
  ctx.lineJoin = 'round';
  const journeyKeys = zoom >= 17 ? journeyTrips() : null;
  // tilted: the carriages as bodies on the land, all drawn at once after (the furthest first), with the rings round
  // the one followed over them
  const v3 = view3D(), boxes: { b: Body; look: CarLook; alpha: number }[] = [], rings: [Pt, number, string][] = [];
  const glass = dark ? '#9fc3ea' : '#1c2a3d';
  for (const P of layout.place(vehList, now, inView)) {
    const { v, s, make, i, k } = P;
    drawn.add(k);
    const lc = lineColor(v.j), fill = dark ? lc.dline : lc.bg, live = propsOf(v).live; // on the dark map, the shade that stands out there
    const W = Math.max(make.width * pxPerM, 5 + Math.min(3, Math.max(0, zoom - 15) * 1.5));
    ctx.globalAlpha = aside(k) ? 0.3 : old || !live ? 0.55 : 1;
    const detail = zoom >= 17 && (focusKey ? k === focusKey : !!journeyKeys?.has(k));
    if (detail) drawVehiclePlatform(ctx, s, project, dark ? '#d4dce0' : '#3b4c53');
    let centre = project(s.ll);
    let top = W / 2; // how far over its middle its badge goes
    if (!P.cars) {
      // its way not known: a disc where it is
      ctx.beginPath(); ctx.arc(centre.x, centre.y, W * 0.8, 0, Math.PI * 2);
      ctx.fillStyle = fill; ctx.fill(); ctx.lineWidth = 1.2; ctx.strokeStyle = shade(fill, 0.55); ctx.stroke();
      vehHits.push({ i, cars: [[centre, centre, W * 0.8]] });
    } else if (v3) {
      // as long, wide and high as it is (at least W px wide, as flat, and as much higher), its floor on its way
      const widthM = Math.max(make.width, W / pxPerM), heightM = vehicleHeight(v, make) * Math.min(2, widthM / make.width);
      const n = P.cars.length, alpha = ctx.globalAlpha, hits: [Pt, Pt, number][] = [], nose = noseOf(v, make), edge = shade(fill, 0.55);
      let mid: Body | null = null;
      P.cars.forEach(([p, q], j) => {
        const look: CarLook = { fill, edge, glass, front: j === n - 1 ? nose : null, back: j === 0 && make.cabs === 2 ? nose : null };
        const b = carBody(v3, p, q, wayHeight(v3, p, P.ends?.[2 * j]), wayHeight(v3, q, P.ends?.[2 * j + 1]), widthM, heightM, look, !!P.tunnel[j]);
        if (!b) return;
        boxes.push({ b, alpha, look });
        hits.push(roofLine(b));
        if (j === n >> 1) mid = b;
      });
      if (!hits.length) continue;
      vehHits.push({ i, cars: hits });
      const [a, b] = roofLine(mid ?? boxes[boxes.length - 1].b);
      centre = { x: (a.x + b.x) / 2, y: (a.y + b.y) / 2 };
      top = 2;
      if (k === focusKey) {
        rings.push([centre, Math.max(16, W * 1.6), fill]);
        // followed: where its middle carriage is on the map (not where the screen's point lies on the land)
        const [p, q] = P.cars[n >> 1];
        focusDrawn = [(p[0] + q[0]) / 2, (p[1] + q[1]) / 2];
      }
    } else {
      const cars = P.cars.map(([p, q]) => [project(p), project(q)] as [Pt, Pt]);
      const j = cars.length >> 1;
      const [a, b] = cars.length % 2 ? cars[j] : [cars[j - 1][1], cars[j][0]];
      centre = { x: (a.x + b.x) / 2, y: (a.y + b.y) / 2 };
      drawVehicle(ctx, cars, W, fill, make, P.tunnel, dark, detail);
      vehHits.push({ i, cars: cars.map(([p, q]) => [p, q, W / 2 + 2]) });
    }
    ctx.globalAlpha = 1;
    if (k === focusKey && !(v3 && P.cars)) {
      focusRing(ctx, centre, Math.max(16, W * 1.6), fill);
      if (P.cars) { const ll = map.unproject([centre.x, centre.y]); focusDrawn = [ll.lng, ll.lat]; }
    }
    if (!aside(k)) labels.push({ v, x: centre.x, y: centre.y - top, dim: old || !live });
  }
  if (boxes.length) drawBodies(ctx, boxes, shade);
  for (const [c, r, color] of rings) focusRing(ctx, c, r, color);
  // over them all: each one's badge, and where it goes from zoom 17
  for (const L of labels) drawBadge(ctx, L.v, L.x, L.y, zoom, dark, L.dim);
}

/** The nose at a cab: a train's long and streamlined, its windscreen raked well back; a tram's short; a bus's nearly
 *  upright, its corners rounded. */
const NOSES: Record<'train' | 'tram' | 'bus', Nose> = {
  train: { len: 2.6, tipW: 0.7, tipTop: 0.45 },
  tram: { len: 1.1, tipW: 0.8, tipTop: 0.72 },
  bus: { len: 0.45, tipW: 0.9, tipTop: 0.9 },
};
const noseOf = (v: LiveVehicle, make: Make): Nose => NOSES[make.road ? 'bus' : v.line.mode === Mode.TRAM ? 'tram' : 'train'];
/** How high (m) a vehicle is: a bus about 3.1 m, a tram 3.4, a train 4.1 (its coaches; double-deckers are 4.6). */
function vehicleHeight(v: LiveVehicle, make: Make): number {
  return make.road ? 3.1 : v.line.mode === Mode.TRAM ? 3.4 : 4.1;
}

// The vehicle followed: a ring round it in its own colour, over a pale disc (so it is found at a glance)
function focusRing(ctx: CanvasRenderingContext2D, c: Pt, r: number, color: string) {
  const a0 = ctx.globalAlpha;
  ctx.beginPath(); ctx.arc(c.x, c.y, r, 0, Math.PI * 2);
  ctx.globalAlpha = 0.16; ctx.fillStyle = color; ctx.fill();
  ctx.globalAlpha = 0.9; ctx.lineWidth = 2.5; ctx.strokeStyle = color; ctx.stroke();
  ctx.globalAlpha = a0;
}

/** One vehicle seen from above: its carriages (screen back and front points, back to front), W px wide. Each a body
 *  with squared corners and a rounded nose at a cab, painted flat with its roof a shade lighter, a crisp darker
 *  outline, the windscreen across the front behind the nose; grey bellows between the parts; a soft shadow under it.
 *  In a tunnel (per carriage) dashed and paler. */
function drawVehicle(ctx: CanvasRenderingContext2D, cars: [Pt, Pt][], W: number, fill: string,
  make: Make, tunnel: boolean[], dark: boolean, detail: boolean) {
  const edge = shade(fill, 0.55), roof = shade(fill, 1.22), glass = dark ? '#9fc3ea' : '#1c2a3d';
  const n = cars.length, a0 = ctx.globalAlpha;
  // the bellows between the parts, under them
  if (n > 1) {
    ctx.beginPath();
    for (let j = 1; j < n; j++) { const p = cars[j - 1][1], q = cars[j][0]; ctx.moveTo(p.x, p.y); ctx.lineTo(q.x, q.y); }
    ctx.lineCap = 'butt'; ctx.lineWidth = W * 0.74; ctx.strokeStyle = dark ? '#3a4049' : '#59606b'; ctx.stroke();
  }
  // each part of it at once, as a few paths for all its carriages (turned by hand: no saving and turning the canvas
  // for each), those in a tunnel apart (paler, dashed)
  const corner = W * 0.14, nose = W * 0.36, ins = Math.max(1, W * 0.2), depth = Math.max(1.2, W * 0.2), side = Math.max(0.8, W * 0.12);
  const geo = cars.map(([p, q], j) => {
    const L = Math.hypot(q.x - p.x, q.y - p.y);
    return { p, L, ux: L ? (q.x - p.x) / L : 1, uy: L ? (q.y - p.y) / L : 0, r: radii(j, n, make, W), front: j === n - 1, backCab: j === 0 && make.cabs === 2, under: tunnel[j] };
  });
  const each = (under: boolean, f: (g: typeof geo[number]) => void) => { for (const g of geo) if (g.L >= 0.5 && g.under === under) f(g); };
  // the soft shadow under it: its bodies a little lower, in a dark see-through grey with a softer edge round it
  // (a blur is far dearer to draw, on a phone above all; this looks the same at this size)
  const dy = Math.min(1.5, W * 0.08);
  ctx.beginPath();
  each(false, (g) => carPath(ctx, g.p.x, g.p.y + dy, g.ux, g.uy, g.L, W, g.r[0], g.r[1]));
  ctx.lineJoin = 'round';
  ctx.lineWidth = Math.min(3, W * 0.25); ctx.strokeStyle = 'rgba(10,14,20,.12)'; ctx.stroke();
  ctx.fillStyle = 'rgba(10,14,20,.24)'; ctx.fill();
  for (const under of [false, true]) {
    if (!geo.some((g) => g.under === under && g.L >= 0.5)) continue;
    ctx.globalAlpha = a0 * (under ? 0.5 : 1);
    // the bodies
    ctx.beginPath();
    each(under, (g) => carPath(ctx, g.p.x, g.p.y, g.ux, g.uy, g.L, W, g.r[0], g.r[1]));
    ctx.fillStyle = fill; ctx.fill();
    // their roofs, a shade lighter, inset from the sides
    if (W >= 6) {
      ctx.beginPath();
      each(under, (g) => {
        const x0 = (g.backCab ? nose : corner) * 0.6 + ins * 0.5, x1 = g.L - (g.front ? nose + W * 0.32 : corner * 0.6 + ins * 0.5);
        const r = Math.max(0.5, W * 0.08);
        if (x1 > x0) carPath(ctx, g.p.x + g.ux * x0, g.p.y + g.uy * x0, g.ux, g.uy, x1 - x0, W - ins * 2, r, r);
      });
      ctx.fillStyle = roof; ctx.fill();
    }
    // the windscreens across the front (and the back of one that drives both ways), behind the nose
    if (W >= 5) {
      ctx.beginPath();
      each(under, (g) => {
        const r = depth * 0.4;
        if (g.front) { const x = g.L - nose * 0.55 - depth; carPath(ctx, g.p.x + g.ux * x, g.p.y + g.uy * x, g.ux, g.uy, depth, W - side * 2, r, r); }
        if (g.backCab) { const x = nose * 0.55; carPath(ctx, g.p.x + g.ux * x, g.p.y + g.uy * x, g.ux, g.uy, depth, W - side * 2, r, r); }
      });
      ctx.fillStyle = glass; ctx.fill();
    }
    // the outlines: crisp; dashed in a tunnel
    ctx.globalAlpha = a0;
    ctx.beginPath();
    each(under, (g) => carPath(ctx, g.p.x, g.p.y, g.ux, g.uy, g.L, W, g.r[0], g.r[1]));
    ctx.lineWidth = W >= 10 ? 1.3 : 1; ctx.strokeStyle = edge;
    if (under) ctx.setLineDash([Math.max(3, W * 0.4), Math.max(2, W * 0.3)]);
    ctx.stroke();
    if (under) ctx.setLineDash([]);
  }
  if (detail && make.doors) {
    // A small break in the right-hand outline for each published door. Screen y increases downwards.
    let start = 0;
    ctx.beginPath();
    geo.forEach((g, i) => {
      const length = make.parts[i];
      for (const door of make.doors!) {
        if (door < start || door > start + length || g.under) continue;
        const x = g.p.x - g.uy * W / 2, y = g.p.y + g.ux * W / 2;
        const at = (door - start) * g.L / length, half = Math.min(4, g.L / length * 0.6);
        ctx.moveTo(x + g.ux * (at - half), y + g.uy * (at - half));
        ctx.lineTo(x + g.ux * (at + half), y + g.uy * (at + half));
      }
      start += length + make.gap;
    });
    ctx.strokeStyle = dark ? '#d4dbe3' : '#eef0f2'; ctx.lineWidth = 1.5; ctx.stroke();
  }
  ctx.globalAlpha = a0;
}
// The radii of a carriage's back and front corners: a rounded nose at a cab
function radii(j: number, n: number, make: Make, W: number): [number, number] {
  const corner = W * 0.14, nose = W * 0.36;
  return [j === 0 && make.cabs === 2 ? nose : corner, j === n - 1 ? nose : corner];
}
// A carriage's outline from p along (ux, uy), L long, W wide, its back corners rb and front ones rf round
function carPath(ctx: CanvasRenderingContext2D, px: number, py: number, ux: number, uy: number, L: number, W: number, rb: number, rf: number) {
  const nx = -uy * (W / 2), ny = ux * (W / 2);
  rb = Math.min(rb, W / 2, L / 2); rf = Math.min(rf, W / 2, L / 2);
  const at = (a: number, s: number) => [px + ux * a + nx * s, py + uy * a + ny * s] as const;
  const [ax, ay] = at(rb, -1), [bx, by] = at(L, -1), [cx, cy] = at(L, 1), [dx, dy] = at(0, 1), [ex, ey] = at(0, -1);
  ctx.moveTo(ax, ay);
  ctx.arcTo(bx, by, cx, cy, rf);
  ctx.arcTo(cx, cy, dx, dy, rf);
  ctx.arcTo(dx, dy, ex, ey, rb);
  ctx.arcTo(ex, ey, ax, ay, rb);
  ctx.closePath();
}

/** Its badge over it: what it is and its line (as below zoom 15); from zoom 17 where it goes. */
function drawBadge(ctx: CanvasRenderingContext2D, v: LiveVehicle, x: number, y: number, zoom: number, dark: boolean, dim: boolean) {
  const p = propsOf(v), img = spriteImage(zoom >= VEH_PILL_ZOOM ? (dark ? p.pillD : p.pill) : (dark ? p.iconD : p.icon));
  const a0 = ctx.globalAlpha;
  ctx.globalAlpha = dim ? 0.7 : 1;
  let bottom = y - 3;
  if (img) {
    const scale = (zoom >= 18 ? 0.95 : 0.8) / img.ratio, w = img.img.width * scale, hh = img.img.height * scale;
    ctx.drawImage(img.img, x - w / 2, bottom - hh, w, hh);
    bottom -= hh - 2;
  }
  if (zoom >= DEST_MIN_ZOOM && v.headsign) {
    const t = headsignImage('→ ' + v.headsign, dark, labelsLeft > 0);
    if (t) ctx.drawImage(t.img, x - t.w / 2, bottom - t.h, t.w, t.h);
  }
  ctx.globalAlpha = a0;
}
// Where it goes, as text with a halo: drawn once into an image of its own (text outlines are slow to draw every frame).
// Made ahead (badgesLater()); those not made yet a few in a frame (`labelsLeft`, paint() sets it), the others shown in
// the frames after: a zoom straight on to 17 would make them all in one frame
const headsigns = new Map<string, { img: HTMLCanvasElement; w: number; h: number }>();
let labelsLeft = 0;
function headsignImage(text: string, dark: boolean, make = true) {
  const key = text + (dark ? '\u0001' : '');
  let out = headsigns.get(key);
  if (out || !make) return out || null;
  labelsLeft--;
  const r = ratio(), font = '600 11px system-ui, -apple-system, "Segoe UI", Roboto, sans-serif';
  const c = document.createElement('canvas'), m = c.getContext('2d')!;
  m.font = font;
  const w = Math.ceil(m.measureText(text).width) + 6, hh = 16;
  c.width = w * r; c.height = hh * r;
  const g = c.getContext('2d')!;
  g.scale(r, r);
  g.font = font; g.textAlign = 'center'; g.textBaseline = 'bottom'; g.lineJoin = 'round';
  g.lineWidth = 3; g.strokeStyle = dark ? 'rgba(12,14,18,.92)' : 'rgba(255,255,255,.95)'; g.strokeText(text, w / 2, hh - 1);
  g.fillStyle = dark ? '#e9ecf1' : '#1d232c'; g.fillText(text, w / 2, hh - 1);
  out = { img: c, w, h: hh };
  if (headsigns.size > 400) headsigns.clear();
  headsigns.set(key, out);
  return out;
}

/** Whether a tap at p is on a vehicle (its card opens): the stops' taps leave it to that (platforms.ts). */
export const vehicleUnder = (p: Pt) => vehList.length > 0 && vehicleAt(p) != null;
/** The vehicle drawn under a tap at point p (screen pixels), within 16 px of its outline (as the platform dots'), or
 *  null; d: how far the tap is from its middle line (to weigh it against a dot: platforms.ts). */
function vehicleAt(p: Pt): { i: number; d: number } | null {
  let best: { i: number; d: number } | null = null, bestOut = 16;
  for (const hit of vehHits) for (const [a, b, half] of hit.cars) {
    const d = segDist(p.x, p.y, a.x, a.y, b.x, b.y);
    if (d - half < bestOut) { bestOut = d - half; best = { i: hit.i, d }; }
  }
  return best;
}
const vehProps = new WeakMap<LiveVehicle, LiveVehicleProps>();
function propsOf(v: LiveVehicle): LiveVehicleProps {
  let p = vehProps.get(v);
  if (!p) {
    const c = lineColor(v.j), st = v.info && v.info.state;
    const glyph = vehicleGlyph(modeWord(v.line.mode)), x = v.extra ? 'x' : '', label = lineLabel(v.j);
    const id = (bg: string, fg: string, text: string, theme: string) => ['vh', glyph, bg.slice(1), fg.slice(1), text, x, theme].join('|');
    p = { label, extra: !!v.extra, live: st !== LiveState.STALE && st !== LiveState.TIMETABLE,
      icon: id(c.bg, c.fg, '', 'light'), pill: id(c.bg, c.fg, label, 'light'), iconD: id(c.bg, c.fg, '', 'dark'), pillD: id(c.bg, c.fg, label, 'dark') };
    vehProps.set(v, p);
  }
  return p;
}
const vehPopup = new maplibregl.Popup({ closeButton: false, className: 'pf-pop vh-pop', maxWidth: 'none', offset: 12 });
popupLayer(vehPopup, 'vehicle-popup'); // Back closes it (src/layers.ts)

export const badge = (j: LineLike) => lineVars(mk('span', 'j-badge', lineLabel(j)), j);
// Platform (rail, cable cars) · Bay (bus and tram edges, "Kante") · Pier (boats)
export const nounOf = (mode: LineMode) => (mode === 'train' || mode === 'cable' ? 'Platform' : mode === 'boat' ? 'Pier' : 'Bay');
export const platformWord = (j: LineLike) => nounOf(modeOf(j.category));
// The platform a ride stops at today ('7', '7AB'): the boarding point the engine names; '–' at a stop without one
export const platformOf = (stop: StopCall) => ((stop.quay?.label || '') + (stop.quay?.sectors || '')) || '–';

const COMPASS8 = ['north', 'north-east', 'east', 'south-east', 'south', 'south-west', 'west', 'north-west'];
export const compassWord = (deg: number) => COMPASS8[Math.round((((deg % 360) + 360) % 360) / 45) % 8];
export const cap = (s: string) => s.charAt(0).toUpperCase() + s.slice(1);
export const levelShort = (l: number) => (l < 0 ? '−' + -l : String(l));

// "7A-D" → { num: '7', sectors: 'A–D' }; "H" → { num: 'H', sectors: '' }
export function splitPlatform(p: string | null | undefined): PlatformParts {
  const m = /^(\d+)\s*([A-Z](?:\s*-\s*[A-Z])?|[A-Z]{2,})$/i.exec(p || '');
  if (!m) return { num: p || '', sectors: '' };
  let s = m[2].toUpperCase().replace(/\s*-\s*/, '–');
  if (!s.includes('–') && s.length > 1) s = `${s[0]}–${s[s.length - 1]}`;
  return { num: m[1], sectors: s };
}

export function start() {
  platformsReady.then(() => { boardingPointsReady = true; });
  KANTE_LIVE.setTramMarks((ll, line) => tramStopMark(platformDetail.tramMarks, ll, line));
  // a tap on the map: the vehicle under it, unless a platform dot or a place is nearer (platforms.ts)
  addMapTap((p) => {
    if (!vehList.length) return null;
    const hit = vehicleAt(p);
    const v = hit && vehList[hit.i];
    const s: KanteShownVehicle<LiveVehicle> | undefined = v ? layout.shown.get(vehKey(v)) : undefined;
    const at = s ? s.ll : v && v.from ? ll(v.from) : null;
    return v && at ? { d: hit!.d, open: () => openVehicle(v, at) } : null;
  });
  function openVehicle(v: LiveVehicle, at: LngLat) {
    const now = vehNow(), old = Date.now() - vehAt > VEH_DIM_MS;
    // "Left its last stop … (measured)" only when under way after a measured departure from that stop
    const measured = !old && KANTE_LIVE.vehicleLeftMeasured(v);
    const how = old ? { text: `Not updated for ${Math.round((Date.now() - vehAt) / 60000) || 1} min: the live data is not coming through` }
      : KANTE_LIVE.liveText(v.info, { basis: v.basis, from: measured ? 'its last stop' : null, leftS: measured ? Math.max(0, now - v.dep) : null });
    const detail = h('p', 'vh-how', how.text);
    detail.dataset.devOnly = '';
    const status = old ? 'Live updates paused' : KANTE_LIVE.liveText(v.info, { basis: v.basis }, false).text;
    const body = h('div', null,
      h('div', 'pf-head', kBadge(v.j), h('span', 'pf-name', h('b', null, `to ${v.headsign}`), h('small', null, `Next stop: ${v.nextStop}`))),
      v.extra ? h('p', 'pf-note vh-extra', 'Extra journey, not in the timetable') : null,
      detail, status ? h('p', 'vh-how rider-only', status) : null,
      followHandler ? kBtn('vh-follow', `Follow ${propsOf(v).label} to ${v.headsign}`, () => { vehPopup.remove(); followHandler!(v); }, 'Follow') : null);
    popup.req++; // (a stop's card still on its way does not come over this one)
    platformPopup.remove();
    vehPopup.setLngLat(at).setDOMContent(body).addTo(map);
  }
  map.on('moveend', vehUpdate);
  map.on('moveend', linesForView);
  map.on('moveend', () => { if (vehList.length) badgesLater(); });
  onThemeChange(() => { if (vehList.length) badgesLater(); });
  // the canvas: drawn in each frame the map draws, with it (see paintLoop()), sized with it
  map.on('render', paintWithMap);
  startBridges();
  map.on('resize', () => { sized = false; }); // (sized and drawn with the map's next frame)
  window.addEventListener('resize', () => { sized = false; });
}

// ---- The platform edge beside a vehicle coming up to its stop: only a vehicle in focus or on the chosen journey, from
//      zoom 17. Sector letters are ATLAS points; the kerb itself needs a surveyed span or a mapped platform outline. ----
const keyOf = (ll: LngLat) => Math.round(ll[0] * 1e5) + ',' + Math.round(ll[1] * 1e5);
const modelLines = new WeakMap<StationModel, Map<string, LngLat[][]>>();
const models = new Map<string, StationModel | null>();
let tramStops: Map<string, { uic: string; ref: string }> | undefined;

function modelAt(uic: string) {
  const key = Station3D.has(uic);
  if (!key) return null;
  if (!models.has(key)) {
    models.set(key, null);
    Station3D.loadData(key).then(m => models.set(key, m));
  }
  return models.get(key);
}
function tramEdge(s: KanteShownVehicle, key: string) {
  if (!tramStops && PLATFORMS.size) {
    tramStops = new Map();
    for (const uic of Object.keys(window.STATION3D_INDEX || {})) {
      for (const e of PLATFORMS.get(uic)?.edges || []) tramStops.set(keyOf(e.ll), { uic, ref: e.ref });
    }
  }
  const edge = tramStops?.get(key), m = edge && modelAt(edge.uic), router = stationRouter();
  if (!edge || !m || !router) return [];
  let cache = modelLines.get(m);
  if (!cache) { cache = new Map(); modelLines.set(m, cache); }
  const way = [key, s.rec.way?.path, s.prev?.way?.path, s.rec.onward?.way?.path, s.rec.behind?.path].join('|');
  const cached = cache.get(way);
  if (cached) return cached;
  const stop = m.stops.find(st => st.mode === 'tram' && st.uic === edge.uic && st.ref === edge.ref);
  if (!stop) return [];
  // Only the long sides immediately beside this track, on a mapped platform with the same designation.
  const body = KANTE_LIVE.bodyAt(s.rec, 1, 65, s.prev);
  if (!body) return [];
  const cum = cumKm(body), lines: LngLat[][] = [];
  for (const area of m.areas) {
    if (area.derived || area.level !== stop.level || area.kind !== 'platform' || !area.refs?.includes(edge.ref)) continue;
    const ring = area.ring.map(xy => router.toLngLat(m, xy));
    for (let i = 0; i < ring.length; i++) {
      const a = ring[i], b = ring[(i + 1) % ring.length];
      const p = projectOnto(body, cum, a), q = projectOnto(body, cum, b);
      if (p && q && Math.max(p.d, q.d) < 4 && Math.abs(p.km - q.km) * 1000 > 0.85 * distKm(a, b) * 1000) lines.push([a, b]);
    }
  }
  if (cache.size > 150) cache.clear();
  cache.set(way, lines);
  return lines;
}
function drawVehiclePlatform(ctx: CanvasRenderingContext2D, s: KanteShownVehicle,
  screen: (p: LngLat) => Pt, color: string) {
  const mode = s.rec.line?.mode, to = ll(s.rec.to);
  if (mode !== Mode.TRAM && mode !== Mode.RAIL) return;
  if (distKm(s.ll, to) > 0.09) return;
  const key = keyOf(to), data = platformDetail.sectors?.[key];
  let lines: LngLat[][] = [];
  if (mode === Mode.RAIL && data) {
    const [uic, ref] = data, m = modelAt(uic), router = stationRouter();
    if (m && router) lines = (m.sectorSpans || []).filter(sp => sp.ref === ref).map(sp =>
      (sp.line || [sp.a, sp.b]).map(xy => router.toLngLat(m, xy)));
  } else if (mode === Mode.TRAM) lines = tramEdge(s, key);
  if (!lines.length && !data) return;
  ctx.save();
  ctx.globalAlpha = 0.7; ctx.strokeStyle = color; ctx.lineWidth = 1; ctx.beginPath();
  for (const line of lines) line.forEach((ll, i) => {
    const p = screen(ll);
    if (i) ctx.lineTo(p.x, p.y); else ctx.moveTo(p.x, p.y);
  });
  ctx.stroke();
  if (mode === Mode.RAIL && data) {
    ctx.fillStyle = color; ctx.font = '600 11px system-ui'; ctx.textAlign = 'center';
    for (const [name, x, y] of data[2]) { const p = screen([x / 1e5, y / 1e5]); ctx.fillText(name, p.x, p.y - 3); }
  }
  ctx.restore();
}
