import * as Feed from '../feed-wire.ts';
import { STARTUP } from '../startup-policy.ts';
import { platformKey } from '../station-identity.ts';
import * as maplibregl from 'maplibre-gl';
import { Station3D, stationRouter } from '../station3d.ts';
import { clamp, cumKm, distKm, mercX, mercY, metresPerPixel, projectOnto, tileKey, tilesInBox } from '../geo.ts';
import { mk } from '../dom.ts';
import { engine, map, transportSource } from './map.ts';
import { publicMap } from './search-map.ts';
import { PLATFORMS, addMapTap, platformDetail, platformPopup, platformsReady, startPlatforms } from './platforms.ts';
import { lineColor, lineLabel, lineVars, isRide, type LineLike } from './journey-steps.ts';
import { cap, compassWord, levelShort, nounOf, platformOf, platformWord, splitPlatform } from './line-ui.ts';
import { h, kBadge, kBtn, kSeen, nameSpan } from './sheet.ts';
import { journey, popup } from './state.ts';
import { KANTE } from '../engine.ts';
import { loadRules, rulesNow, type Rules } from '../rules.ts';
import {
  LiveState,
  Mode,
  ll,
  type BBox,
  type Line,
  type LiveInfo,
  type StopCall,
  type Vehicle,
  type VehiclesResponse,
} from '../kante-api.ts';
import {
  KANTE_LIVE,
  oneAtATime,
  tramStopMark,
  type KanteJourneyLike,
  type AskedBox,
  type LaidHopWay,
  type LaidOnward,
} from '../live.ts';
import { DrawnLines, layRoad, lineTiles, railTunnels, RAIL_CLASSES, ROAD_CLASSES } from '../live-lines.ts';
import { VehicleFleet, coverBox, lengthOf, makeOf, repaintDue, type Make, type Placed } from '../live.ts';
import { tileLines } from '../live-lines.ts';
import type { LinesAnswer, LinesAsk } from './lines-worker.ts';
import { RAIL_MODES, RailLay } from './rail-lay.ts';
import { RAIL_TILE_Z } from '../rail-tracks.ts';
import { SETTINGS } from '../settings.ts';
import { currentTheme, onThemeChange } from '../theme.ts';
import { BRIDGE_ZOOM, TILTED, groundAt, view3D, wayDown, wayHeight, type View3D } from './vehicle-3d.ts';
import type { TunnelSpot } from '../bridge-decks.ts';
import { popupLayer } from '../layers.ts';
import { engineNow as vehNow, nowMs } from '../now.ts';
import { lookIs13 } from '../shell/look.ts';
import { isCovered, when3dWanted } from './map13-pace.ts';
import { load } from '../lazy.ts';
import { OWN, ownDrawn, ownKey, ownMap, ownOn } from './own-vehicle.ts';
import { OwnRails } from './own-rails.ts';
import { isDear } from './map-keep.ts';
import { hallsInSight, isUnder } from './halls.ts';
import type { Coach, Tunnels } from './traffic.ts';

export interface LiveVehicle extends Omit<Vehicle, 'way' | 'behind' | 'onward'> {
  way?: LaidHopWay;
  behind?: LaidHopWay;
  onward?: LaidOnward;
  laidPoint?: LngLat | null;
  line: Line;
  t: number;
  j: KanteJourneyLike;
  info: LiveInfo | null;
}
type Pt = { x: number; y: number };
type VehFocusSample = { key: string; ll: LngLat; at: number; v: LiveVehicle; drawn: boolean; old: number };
type Laid = { pts: LngLat[] | null; cum: number[]; tunnel: Uint8Array | null; complete: boolean };
declare const __LINES_WORKER__: string | undefined;
declare const __RAILS_DIR__: string | undefined;
const VEH_MIN_ZOOM = 14,
  BODY_MIN_ZOOM = 15,
  VEH_DIM_MS = 45000;
const LINE_CLASSES = new Set([...ROAD_CLASSES, ...RAIL_CLASSES]);
const NO_LINE: Line = { $typeName: 'kante.v1.Line', name: '', category: '', mode: Mode.UNSPECIFIED, operator: '' };
const fleet = new VehicleFleet<LiveVehicle>();
const vehKey = VehicleFleet.key,
  tileState = new Map<string, number>();
const laid = { road: new Map<string, Laid | 'asked'>(), rail: new Map<string, Laid | 'asked'>() };
const modelLines = new WeakMap<StationModel, Map<string, LngLat[][]>>(),
  askedModels = new Set<string>();
let vehList: LiveVehicle[] = [],
  vehBox: AskedBox | null = null,
  vehPollTimer: number | null = null,
  worker: Worker | null = null;
let vehReq = 0,
  vehRaf = 0,
  vehAt = 0,
  vehMode = '',
  tileGen = 0,
  layGen = 0,
  railTilted = false,
  railChanging = false,
  linesFrom = 0,
  cssW = 0,
  cssH = 0,
  paintedAt = 0,
  fastest = 0;
let roads = new DrawnLines(),
  rails = new DrawnLines(),
  lineFilter: { key: string; match: (line: Line) => boolean; box: KanteBbox } | null = null;
let focusKey: string | null = null,
  focusAt: LngLat | null = null,
  focusSample: VehFocusSample | null = null;

let followHandler: ((v: LiveVehicle) => void) | null = null,
  drawnTrips = new Set<string>(),
  bodies = new Set<string>();
let drawnAny = false,
  boardingPointsReady = false,
  mapDrewAt: CSSNumberish | null = null;
let solid: { layer: typeof import('./model-layer.ts'); tunnels: Tunnels } | null = null;
let drove: {
    at: number;
    placed: Placed<LiveVehicle>[];
    heights: [number, number][][];
    away: Map<string, Looked>;
  } | null = null,
  zero: LngLat | null = null;
let tramStops: Map<string, { uic: string; ref: string }> | undefined;
function idler(step: (until: number) => boolean, minMs = 4) {
  let queued = false;
  const sched = (since: number) =>
    (
      window.requestIdleCallback ??
      ((fn: IdleRequestCallback) => setTimeout(() => fn({ didTimeout: false, timeRemaining: () => 4 }), 50))
    )(
      (d) => {
        if (map.isMoving() && performance.now() - since < 1000) return void setTimeout(() => sched(since), 100);
        if (!(queued = false) && step(performance.now() + Math.max(minMs, d.timeRemaining() - 1))) run();
      },
      { timeout: 500 },
    );
  const run = () => !queued && (queued = true) && sched(performance.now());
  return run;
}
const vehIdler = (each: (v: LiveVehicle) => unknown, minMs = 4) =>
  idler((until) => vehList.some((v) => performance.now() > until || !!each(v)), minMs);
const relayLater = idler((until) => KANTE_LIVE.relayLines(until - performance.now()));
const layLater = vehIdler(KANTE_LIVE.layRoads);
try {
  if (typeof __LINES_WORKER__ === 'string' && window.Worker)
    worker = new Worker(new URL(__LINES_WORKER__, document.baseURI));
} catch {
  worker = null;
}
function fromWorker(kind: 'road' | 'rail', path: string) {
  const m = laid[kind],
    x = m.get(path);
  if (x) return x === 'asked' ? ('pending' as const) : x;
  if (m.size > 4000) m.clear();
  m.set(path, 'asked') && worker!.postMessage({ type: 'lay', kind, path, gen: layGen } satisfies LinesAsk);
  return 'pending' as const;
}
function setLaying() {
  KANTE_LIVE.setLineRefiner(
    worker
      ? (_p, path) => ((x) => (x === 'pending' ? x : x.pts ? { ...x, pts: x.pts } : null))(fromWorker('road', path))
      : (pts) => layRoad(pts, roads),
  );
  KANTE_LIVE.setTunneler(
    worker
      ? (_p, path) =>
          ((x) => (x === 'pending' ? x : { ...x, tunnel: x.tunnel || new Uint8Array(x.cum.length) }))(
            fromWorker('rail', path),
          )
      : (pts) => railTunnels(pts, rails),
  );
}
function forgetTiles(keep: string[] = []) {
  for (const [k, v] of tileState) if ((v === Infinity || v === -1) && !keep.includes(k)) tileState.delete(k);
}
setLaying();
const look13 = lookIs13();
/** Trains on their own tracks (rail-lay.ts): in the tilted map of the new look only. What it loads goes by the same rule as the lines. */
const railLay = new RailLay<LiveVehicle>({
  post: (m) => worker?.postMessage(m satisfies LinesAsk),
  on: () =>
    look13 &&
    !!worker &&
    typeof __RAILS_DIR__ === 'string' &&
    !!vehBox &&
    map.getPitch() > TILTED &&
    map.getZoom() >= BRIDGE_ZOOM,
  mayLoad: publicMap,
  tiles: () => {
    const [w, s, e, n] = boundsBox(),
      of = (key: string) => key.split('/').map(Number),
      [cx, cy] = of(tileKey(map.getCenter().toArray() as LngLat, RAIL_TILE_Z)),
      far = (key: string) => (([x, y]) => (x - cx) ** 2 + (y - cy) ** 2)(of(key));
    return tilesInBox([w - 0.02, s - 0.015, e + 0.02, n + 0.015], RAIL_TILE_Z)
      .sort((a, b) => far(a) - far(b))
      .map((key) => key.replace('/', '-'));
  },
  dirUrl: () => new URL(`${__RAILS_DIR__!}/`, document.baseURI).href,
  key: (v) => vehKey(v),
  list: () => vehList,
  set: (list) => {
    vehList = list;
    paintLoop();
    if (isSolid()) map.triggerRepaint();
  },
  now: () => performance.now(),
  later: (ms, fn) => void setTimeout(fn, ms),
});
const railLook = () => railLay.look();
/** The same tracks for the vehicle they sit in, wherever the map is: for the whole country in one file, which says nothing of where they are. */
const ownRails = new OwnRails({
  post: (m) => worker?.postMessage(m satisfies LinesAsk),
  mayLoad: () => !!worker && typeof __RAILS_DIR__ === 'string' && !isDear(),
  dirUrl: () => new URL(`${__RAILS_DIR__!}/`, document.baseURI).href,
  now: () => performance.now(),
  later: (ms, fn) => void setTimeout(fn, ms),
  came: (ver) => OWN.tracksCame(ver),
});
if (worker)
  Object.assign(worker, {
    onmessage: ({ data: m }: MessageEvent<LinesAnswer>) => {
      if (m.type === 'tiles') {
        if (m.gen !== tileGen) return;
        for (const [list, val] of [
          [m.done, Infinity],
          [m.failed, performance.now()],
        ] as const)
          for (const t of list) tileState.set(t, val);
        if (m.done.length) linesCame();
      } else if (m.type !== 'laid') for (const rails of [railLay, ownRails]) rails.answer(m);
      else if (m.gen !== layGen && !m.complete) laid[m.kind].get(m.path) === 'asked' && laid[m.kind].delete(m.path);
      else
        laid[m.kind].set(m.path, {
          pts: m.pts
            ? Array.from({ length: m.pts.length / 2 }, (_, k) => [m.pts![2 * k], m.pts![2 * k + 1]] as LngLat)
            : null,
          cum: Array.from(m.cum),
          tunnel: m.tunnel,
          complete: m.complete,
        }) && relayLater();
    },
    onerror: () =>
      !(worker = null) &&
      [
        forgetTiles,
        () => railLay.reset(),
        () => ownRails.reset(),
        () => Object.values(laid).forEach((m) => m.clear()),
        setLaying,
        linesForView,
      ].forEach((fn) => fn()),
  });
function linesCame() {
  layGen++;
  for (const m of Object.values(laid)) for (const [k, x] of m) if (x === 'asked' || !x.complete) m.delete(k);
  [KANTE_LIVE.linesCame, relayLater].forEach((fn) => fn());
}
const tileUrl = () =>
  (map.getSource('base_v1.0.0') as maplibregl.VectorTileSource | undefined)?.tiles?.[0] ||
  'https://vectortiles.geo.admin.ch/tiles/ch.swisstopo.base.vt/v1.0.0/{z}/{x}/{y}.pbf';
const boundsBox = (b = map.getBounds()): KanteBbox => [b.getWest(), b.getSouth(), b.getEast(), b.getNorth()];
const grown = ([w, s, e, n]: KanteBbox, share: number, x = (e - w) * share, y = (n - s) * share): KanteBbox => [
  w - x,
  s - y,
  e + x,
  n + y,
];
const linesReady = (p: LngLat) => (tileState.get(tileKey(p, 14)) ?? -1) > 0 || performance.now() - linesFrom > 2500;
async function loadTileHere(t: string) {
  const [x, y] = t.split('/').map(Number);
  try {
    const r = await fetch(tileUrl().replace('{z}', '14').replace('{x}', String(x)).replace('{y}', String(y))),
      buf = r.ok ? new Uint8Array(await r.arrayBuffer()) : null;
    if (!buf) throw r.status;
    while (map.isMoving()) await new Promise((done) => setTimeout(done, 200));
    const all = tileLines(buf, 14, x, y, 'transportation', LINE_CLASSES);
    for (const [d, cls] of [
      [roads, ROAD_CLASSES],
      [rails, RAIL_CLASSES],
    ] as const)
      d.add(
        t,
        all.filter((l) => cls.has(l.cls)),
      );
    tileState.set(t, Infinity) && linesCame();
  } catch {
    tileState.set(t, performance.now());
  }
}
function linesForView() {
  if (!vehBox || !publicMap() || map.getZoom() < (map.getPitch() > TILTED ? BRIDGE_ZOOM : BODY_MIN_ZOOM)) return;
  const now = performance.now(),
    { ask, keep } = lineTiles(tilesInBox(grown(boundsBox(), 0.1), 14), map.getCenter().toArray(), tileState, now);
  if (!ask.length) return;
  if (keep) {
    [tileGen, roads, rails] = [tileGen + 1, roads.only(keep), rails.only(keep)];
    forgetTiles(keep);
    worker?.postMessage({ type: 'keep', tiles: keep } satisfies LinesAsk);
  }
  linesFrom = now;
  for (const t of ask) tileState.set(t, -1);
  if (worker) worker.postMessage({ type: 'tiles', url: tileUrl(), tiles: ask, gen: tileGen } satisfies LinesAsk);
  else ask.forEach((t) => void loadTileHere(t));
}
const journeyTrips = () =>
  journey.dest && journey.conn ? new Set(journey.conn.parts.filter(isRide).flatMap((s) => s.legs.map(vehKey))) : null;
/** While a journey is followed the others stay on the map too, where Settings has vehicles on it and it is near enough. */
const showsAll = () => ownOn && document.body.classList.contains('following') && mapWants();
const journeyRides = (t = journeyTrips()) => (t?.size ? t : null),
  fitsBox = (b: KanteBbox, m: number) => distKm([b[0], b[1]], [b[2], b[3]]) * m <= KANTE_LIVE.MAX_BBOX_KM * 0.95;
const smallBox = ([lon, lat]: LngLat): KanteBbox => [lon - 0.05, lat - 0.035, lon + 0.05, lat + 0.035];
const growBox = (b: KanteBbox, p: LngLat): KanteBbox => [
  Math.min(b[0], p[0]),
  Math.min(b[1], p[1]),
  Math.max(b[2], p[0]),
  Math.max(b[3], p[1]),
];
function journeyView(shown: KanteBbox): KanteBbox {
  const rides = journey.conn!.parts.filter(isRide),
    q = rides[0]?.stops[0]?.quay?.pos;
  const all = [
    ...rides.flatMap((r) => r.stops.flatMap((c) => (c.quay?.pos ? [ll(c.quay.pos)] : []))),
    ...(focusAt ? [focusAt] : []),
  ].reduce(growBox, [Infinity, Infinity, -Infinity, -Infinity] as KanteBbox);
  const both = growBox(growBox(all, [shown[0], shown[1]]), [shown[2], shown[3]]);
  if (showsAll() && fitsBox(both, 1.6)) return both;
  return fitsBox(all, 1.6) ? all : fitsBox(shown, 1.35) ? shown : q ? smallBox(ll(q)) : shown;
}
const followView = (
  shown: KanteBbox,
  s = vehFocusNow(),
  at = (s && performance.now() - s.at < 1000 ? s.ll : null) || focusAt,
  all = at ? growBox(shown, at) : shown,
) => (fitsBox(all, 1.35) ? all : smallBox(at || map.getCenter().toArray()));
export const vehLine = (f: { key: string; match: (line: Line) => boolean; box: KanteBbox } | null) =>
  f?.key !== lineFilter?.key && ((lineFilter = f) || true) && vehUpdate();
export const vehShown = (): readonly LiveVehicle[] => vehList,
  vehAnswered = () => vehAt > 0;
export function vehFocus(key: string | null, at: LngLat | null = null) {
  const moved = at?.join() !== focusAt?.join(),
    other = key !== focusKey;
  [focusAt, focusKey, focusSample] = [at, key, other ? null : focusSample];
  if (moved || other) vehUpdate();
}
export const vehFocusNow = (): VehFocusSample | null => (focusSample?.key === focusKey ? focusSample : null);
export const onFollowVehicle = (fn: (v: LiveVehicle) => void) => {
  followHandler = fn;
};
export const vehShowsTrip = (tripId: string, serviceDate: string) =>
  Date.now() - vehAt < VEH_DIM_MS && drawnTrips.has(`${tripId}|${serviceDate}`);
const mapWants = () => map.getZoom() >= VEH_MIN_ZOOM && SETTINGS.prefs().liveVehicles !== false;
const followOnly = () => !!focusKey && !lineFilter && (journey.dest ? !journeyRides() : !mapWants());
const vehWanted = () =>
  !!KANTE?.available() &&
  !document.hidden &&
  (journey.dest ? !!journeyRides() || !!focusKey : !!lineFilter || !!focusKey || mapWants());
const activeFilter = (trips = journeyRides(), line = trips ? null : lineFilter) => ({
  trips,
  line,
  one: !trips && !line && followOnly(),
});
function stopFetch() {
  vehReq++;
  clearTimeout(vehPollTimer);
  vehPollTimer = null;
}
export function vehStop() {
  stopFetch();
  cancelAnimationFrame(vehRaf);
  [vehRaf, vehMode, vehBox, vehList, vehAt] = [0, '', null, [], 0];
  [() => fleet.keep([]), () => vehPopup.remove(), paint].forEach((fn) => fn());
}
/** Which of the engine's vehicles are wanted now. */
const wanted =
  ({ trips, line, one } = activeFilter(), mine = ownKey()) =>
  (v: Pick<Vehicle, 'tripId' | 'serviceDate' | 'line'>) => {
    const k = vehKey(v);
    if (trips) return showsAll() || trips.has(k) || k === focusKey || k === mine;
    return line ? line.match(v.line || NO_LINE) : !one || k === focusKey;
  };
function only(list: LiveVehicle[]) {
  if (list.length === vehList.length) return;
  vehList = list;
  fleet.keep(vehList.map(vehKey));
}
export function vehUpdate() {
  if (!vehWanted()) return void ((vehBox || vehList.length) && vehStop());
  const { trips, line, one } = activeFilter(),
    shown = boundsBox();
  const publicView = !trips && !line && !focusKey && !OWN.status?.isGoing && publicMap();
  const mode = trips
    ? `${showsAll() ? 'all:' : ''}${[...trips].sort().join(',')}`
    : line
      ? `line:${line.key}`
      : one
        ? `trip:${focusKey}`
        : publicView
          ? 'map'
          : 'local';
  const view: KanteBbox = trips
    ? journeyView(shown)
    : line && [0, 1].every((i) => line.box[i] <= shown[i] && line.box[i + 2] >= shown[i + 2])
      ? line.box
      : one
        ? followView(shown)
        : shown;
  if (!rulesNow()) return void loadRules().then(vehUpdate, () => {});
  const box = coverBox(view, mode === vehMode ? vehBox : null);
  if (box?.same) return;
  stopFetch();
  // (those that are wanted either way go on from where they are)
  if (mode !== vehMode) only(vehList.filter(wanted()));
  [vehMode, vehBox] = [mode, box];
  if (!box) return;
  linesForView();
  railLook();
  openFeed(KANTE_LIVE.bboxOf(box.box), publicView);
  paintLoop();
}

function selectFeed(ask: Rules, publicView: boolean, current: Feed.Mode = 'stop') {
  const active = !document.hidden,
    connected = navigator.onLine !== false,
    permitted = publicView && publicMap() && !focusKey && !lineFilter && !journeyRides() && !OWN.status?.isGoing;
  return Feed.select(ask, { publicView: permitted, active, connected, current });
}

// One snapshot at a time. Moving the map or leaving the page invalidates pending replies.
const vehFetchOne = oneAtATime(
  (run: () => Promise<void>) => run(),
  (stamp) => stamp === vehReq,
);
function openFeed(bbox: BBox, publicView: boolean) {
  const id = vehReq;
  let failures = 0;
  const tick = () =>
    void vehFetchOne(async () => {
      if (id !== vehReq) return;
      const ask = rulesNow() ?? (await loadRules().catch(() => null));
      if (id !== vehReq) return;
      if (!ask) {
        vehPollTimer = setTimeout(tick, STARTUP.vehiclePollMs);
        return;
      }
      const { mode } = selectFeed(ask, publicView);
      if (mode === 'stop') return;
      const data = await KANTE.vehicles(bbox, undefined, mode === 'poll').catch(() => null);
      if (id !== vehReq) return;
      if (selectFeed(ask, publicView, mode).cancel) {
        vehPollTimer = setTimeout(tick, 0);
        return;
      }
      if (data) vehSet(data);
      const next = Feed.poll(ask, { failures, ok: !!data, empty: data?.vehicles.length === 0 });
      failures = next.failures;
      if (id === vehReq) vehPollTimer = setTimeout(tick, next.waitMs);
    }, id);
  vehPollTimer = setTimeout(tick, 0);
}
function vehSet(data: VehiclesResponse) {
  const t = data && Number.isFinite(data.t) ? data.t : nowMs() / 1000,
    { trips } = activeFilter();
  vehAt = Date.now();
  if (ownOn)
    OWN.know(
      (data?.vehicles || []).map((v) => ({ ...v, line: v.line || NO_LINE })),
      (v) => ownMap.lengthOf(v as LiveVehicle, ll(v.from)),
      (v) => KANTE_LIVE.isLive(KANTE_LIVE.liveInfoOf(v as unknown as Vehicle)),
    );
  const mine = ownKey(),
    c = map.getCenter().toArray() as LngLat,
    list = (data?.vehicles || []).filter(wanted()).map((v) => ({ ...v, line: v.line || NO_LINE, t })),
    tier = (k: string) => (k === focusKey || k === mine ? 0 : trips?.has(k) ? 1 : 2),
    got = fleet.answer({
      scope: vehMode,
      time: t,
      clock: vehAt / 1000,
      at: c,
      rows: list.map((v) => ({ v, tier: tier(vehKey(v)) })),
      // (the one they sit in goes on by their phone, also where an answer leaves it out)
      hold: mine ? [mine] : [],
    });
  if (!got) return;
  vehList = railLay.dress([
    ...got.show.map((i): LiveVehicle => {
      const v = list[i];
      return {
        ...v,
        j: KANTE_LIVE.journeyLike(v.line, v.headsign),
        info: KANTE_LIVE.liveInfoOf(v),
      };
    }),
    ...vehList.filter((v) => got.keep.includes(vehKey(v))),
  ]);
  railLook();
  for (const fn of [layLater, paintLoop]) fn();
}
function size() {
  const c = map.getCanvas();
  [cssW, cssH] = [c.clientWidth, c.clientHeight];
  return cssW > 0 && cssH > 0;
}
const mapFrame = map as unknown as { _frameRequest?: unknown },
  frameTime = () => document.timeline?.currentTime ?? null;
const paintLoop = () => {
  if (!vehRaf) vehRaf = requestAnimationFrame(loopFrame);
};
function loopFrame(t: number) {
  vehRaf = vehList.length || drawnAny ? requestAnimationFrame(loopFrame) : 0;
  if (!vehRaf || mapFrame._frameRequest != null || (mapDrewAt != null && mapDrewAt === frameTime())) return;
  if (look13 && isCovered(document.documentElement.dataset)) return; // (it goes on with the first frame in which the map is seen again)
  if (isSolid()) return driveOn(t);
  const pxPerS = fastest / metresPerPixel(map.getCenter().lat, map.getZoom());
  if (
    repaintDue(t - paintedAt, { free: !!focusKey || map.isMoving(), pxPerS, tilted: map.getPitch() > TILTED }) &&
    ((paintedAt = t) || true)
  )
    paint();
}
/** Half a point further, or thirty times a second at most: the map is drawn anew for it. */
function driveOn(t: number) {
  const px = (fastest / metresPerPixel(map.getCenter().lat, map.getZoom())) * (map.getPitch() > TILTED ? 2 : 1),
    soon = !!focusKey || railChanging || !!solid?.tunnels.moving;
  if (t - paintedAt >= (soon ? 0 : px <= 0 ? 1000 : clamp(500 / px, 1000 / 30, 250)) - 4)
    (paintedAt = t), map.triggerRepaint();
}
const isSolid = () => !!solid?.layer.canDraw() && map.getZoom() >= BODY_MIN_ZOOM;
function paintWithMap() {
  if (!vehList.length && !drawnAny) return;
  mapDrewAt = frameTime();
  paintedAt = Number(mapDrewAt ?? performance.now());
  paint();
}
fleet.look = (v) => {
  const c = lineColor(v.j),
    state = v.info?.state ?? v.live;
  return {
    label: lineLabel(v.j),
    headsign: v.headsign,
    colors: [c.bg, c.fg, c.line, c.dline].map(rgb),
    extra: !!v.extra,
    live: state !== LiveState.STALE && state !== LiveState.TIMETABLE,
  };
};
/** Moves them on, and says how those in view lie. */
const isCalm = () => matchMedia('(prefers-reduced-motion: reduce)').matches;
function moved(at: number, v3: View3D | null) {
  const mpp = metresPerPixel(map.getCenter().lat, map.getZoom());
  fleet.depths = !!v3;
  KANTE_LIVE.layBudget(4);
  try {
    const got = fleet.frame(
      vehList,
      vehNow(),
      Date.now() / 1000,
      { box: boundsBox(), pad: 60 * mpp, zoom: map.getZoom(), focus: focusKey, hides: isLaying, calm: isCalm() },
      at,
    );
    if (got.gone.length) {
      vehList = vehList.filter((v) => !got.gone.includes(vehKey(v)));
      vehPopup.remove();
    }
    fastest = got.fastest;
    return got.placed;
  } finally {
    if (KANTE_LIVE.layBudget(Infinity)) layLater();
  }
}
/** A bus is not shown before its roads are known, nor a tram before its platforms are. */
function isLaying(v: LiveVehicle, k: string) {
  if (map.getZoom() < BODY_MIN_ZOOM) return false;
  if (
    !boardingPointsReady &&
    v.line.mode === Mode.TRAM &&
    /Basler Verkehrs|Baselland Transport/i.test(v.line.operator)
  ) {
    startPlatforms();
    return true;
  }
  const road = v.line.mode === Mode.BUS || v.line.mode === Mode.ON_DEMAND;
  return road && !((bodies.has(k) || linesReady(ll(v.point ?? v.from))) && KANTE_LIVE.isLaid(v));
}
const geographic = ([a, b]: LngLat): LngLat => [b, a];
const rgb = (s: string) => parseInt(s.replace('#', ''), 16);
function paint() {
  if (!vehList.length && !drawnAny) return;
  const now = performance.now(),
    zoom = map.getZoom();
  drawnTrips = new Set();
  const trips = journeyTrips(),
    anyZoom = !!(trips || lineFilter || focusKey);
  if (!vehList.length || !size() || !Number.isFinite(vehNow()) || (zoom < VEH_MIN_ZOOM && !anyZoom)) {
    drawnAny = false;
    fastest = 0;
    focusSample = null;
    engine.update('vehicles', '{}');
    return;
  }
  fleet.isRidden = (k) => k === ownKey() || !!trips?.has(k);
  const v3 = view3D(),
    terrain = isSolid() && drove ? drove : null,
    placed = terrain?.placed ?? moved(now, v3),
    plane = v3 ? map.getCenterElevation() : 0;
  drawnAny = true;
  const rows = placed.map((P, n) => {
    const { k, row, at, make, cars, tunnel, ends } = P;
    drawnTrips.add(k);
    // (on the land the engine knows them; it has neither bridges nor tunnels)
    const high = (p: LngLat, i: number) => wayHeight(v3!, p, ends?.[i]) - plane,
      heights =
        !v3 || !cars
          ? undefined
          : terrain
            ? terrain.heights[n].map((pair) => pair.map((z) => z - plane))
            : ends && cars.map(([a, b], j) => [high(a, 2 * j), high(b, 2 * j + 1)]);
    return {
      ...row,
      make,
      cars: cars?.map((pair) => pair.map(geographic)),
      seen: undefined,
      tunnel,
      heights: heights ?? undefined,
      z: v3 && !cars && ends ? high(at, 0) : undefined,
      hidden: terrain?.away.get(k)?.gone,
      strength: row.strength * (terrain?.away.get(k)?.badge ?? 1),
      platform: (focusKey ? focusKey === k : trips?.has(k)) ? platformOfVehicle(P) : undefined,
    };
  });
  if (zoom < BODY_MIN_ZOOM) bodies.clear();
  else bodies = drawnTrips;
  engine.update(
    'vehicles',
    JSON.stringify({
      rows,
      focus: focusKey,
      open: openKey,
      carried: ownKey(),
      aside: !!focusKey,
      anyZoom,
      strong: matchMedia('(prefers-contrast: more)').matches,
      reduced: isCalm(),
      terrain: terrain ? 1 : 0,
    }),
  );
  if (!focusKey) return;
  const v = vehList.find((x) => vehKey(x) === focusKey),
    there = placed.find((P) => P.k === focusKey)?.row.at ?? (v && fleet.shown([focusKey])[focusKey]?.at),
    old = Date.now() - vehAt;
  focusSample =
    v && there
      ? {
          key: focusKey,
          ll: geographic(there),
          at: now,
          v,
          drawn: drawnTrips.has(focusKey),
          old: old > VEH_DIM_MS ? old : 0,
        }
      : null;
}
/** Where each of them is in this frame of the map, for the layer that draws it (model-layer.ts); what this canvas draws in the same frame goes by the same places. */
/** What is seen of a vehicle while one looks at a level of a station: which of its parts are not there at all, how much of its badge is, and whether it is on its way from one level to the other. */
export type Looked = { gone: boolean[]; badge: number; isComing: boolean };
/** (levels/vehicles.ts) It changes the vehicle's parts to what is seen of them. */
let lookInto: ((parts: Coach[], zero: LngLat, key: string, isMarked: boolean) => Looked | null) | null = null;
export const looksInto = (fn: typeof lookInto) => void (lookInto = fn);
function drive() {
  drove = null;
  if (!solid || !vehList.length || document.hidden) return null;
  const now = performance.now(),
    zoom = map.getZoom(),
    v3 = view3D(),
    { layer, tunnels } = solid,
    c = map.getCenter().toArray() as LngLat;
  if (zoom < BODY_MIN_ZOOM || !Number.isFinite(vehNow()) || !size()) return null;
  const pxPerM = 1 / metresPerPixel(c[1], zoom),
    dark = currentTheme() === 'dark',
    placed = moved(now, v3);
  // (over a landmark's bridge as high as its way, not as our own bridge would have it there)
  // (and on the ground exactly on the land as it is drawn, or it would sink into it)
  const land = v3 ? layer.drawnLand() : null;
  const high = (view: View3D, v: LiveVehicle, p: LngLat, to: LngLat, spot?: TunnelSpot | null) => {
    if (spot?.bridge) return layer.landmarkDeck(p) ?? wayHeight(view, p, spot);
    const own = (spot ? null : land?.(mercX(p[0]), mercY(p[1]))) ?? wayHeight(view, p, spot),
      mode = v.line.mode,
      rail = RAIL_MODES.has(mode),
      down = wayDown(p, to, !!spot, { rail, road: !rail || mode === Mode.TRAM });
    return down ? own + (down.z - own) * down.share : own;
  };
  const heights = placed.map((P) =>
    v3
      ? (P.cars ?? [[P.at, P.at] as [LngLat, LngLat]]).map(([p, q], j): [number, number] => [
          high(v3, P.v, p, q, P.ends?.[2 * j]),
          high(v3, P.v, q, p, P.ends?.[2 * j + 1]),
        ])
      : [],
  );
  if (!zero || distKm(zero, c) > 2) zero = c;
  tunnels.begin(now, new Set(placed.map((P) => P.k)));
  railChanging = false;
  const halls = hallsInSight(map, transportSource()),
    stood = fleet.coaches(placed, { zero, zoom, scale: pxPerM }, v3 ? heights : null),
    away = new Map<string, Looked>(),
    coaches = placed.flatMap((P, i) => {
      const { v, row, make, k } = P,
        lc = lineColor(v.j),
        aside = !!focusKey && k !== focusKey;
      if (row.change != null) railChanging = true;
      const parts = layer.coachesOf(stood[i], {
        colour: dark ? lc.dline : lc.bg,
        there: (aside ? 0.25 : row.stale ? 0.5 : 1) * row.strength,
        aside,
        shut: tunnels.of(
          k,
          P.cars
            ? make.road || v.line.mode === Mode.TRAM
              ? P.tunnel
              : P.tunnel.map((t, j) => t || isUnder(P.cars![j], halls))
            : [false],
        ),
      });
      const looked = lookInto?.(parts, zero!, k, k === focusKey || k === openKey);
      if (looked) {
        away.set(k, looked);
        if (looked.isComing) railChanging = true;
        if (v3) heights[i] = parts.map((c): [number, number] => [c.az, c.bz]);
      }
      return parts;
    });
  drove = { at: now, placed, heights, away };
  return { zero, coaches, rise: v3 ? Math.max(0.02, layer.riseAt(map.getPitch())) : 0.02 };
}
export const vehicleUnder = (p: Pt) => vehList.length > 0 && vehicleAt(p) != null;
function vehicleAt(p: Pt) {
  const wire = engine.hit('vehicles', p.x, p.y);
  if (!wire) return null;
  const hits = JSON.parse(wire) as { id: string; distance: number }[];
  for (const hit of hits) {
    const i = vehList.findIndex((v) => vehKey(v) === hit.id);
    if (i >= 0) return { i, d: hit.distance };
  }
  return null;
}
const vehPopup = new maplibregl.Popup({ closeButton: false, className: 'pf-pop vh-pop', maxWidth: 'none', offset: 12 });
popupLayer(vehPopup, 'vehicle-popup');
/** The one whose card is open: its badge has room first, and says where it goes. */
let openKey: string | null = null;
vehPopup.on('close', () => {
  openKey = null;
  paint();
});
export const badge = (j: LineLike) => lineVars(mk('span', 'j-badge', lineLabel(j)), j);
export { cap, compassWord, levelShort, nounOf, platformOf, platformWord, splitPlatform };
export function start() {
  const connectionChanged = () => {
    if (!vehBox) return;
    stopFetch();
    vehBox = null;
    vehUpdate();
  };
  window.addEventListener('online', connectionChanged);
  window.addEventListener('offline', connectionChanged);
  if (ownOn) {
    fleet.own = ownDrawn;
    OWN.tracks = (...asked) => ownRails.lay(...asked);
  }
  // (it goes on by the phone, however old the answer is)
  ownMap.lengthOf = (v, at) => lengthOf(fleet.makes(v as LiveVehicle, at));
  ownMap.isDrawn = (key) => drawnTrips.has(key);
  ownMap.shown = () =>
    Object.fromEntries(
      Object.entries(fleet.shown()).map(([k, s]) => [k, [s.seq, s.stands ? 1 : s.f] as [number, number]]),
    );
  if (look13)
    when3dWanted(
      () =>
        void load(import.meta.url, () => import('./model-layer.ts'))
          .then((layer) => {
            solid = { layer, tunnels: new layer.Tunnels() };
            fleet.makes = (v, at) => layer.fleet()?.make(v.line, at, vehKey(v)) ?? makeOf(v.line);
            layer.start(drive);
          })
          .catch((e: unknown) => console.warn(e)),
    );
  platformsReady.then(() => {
    boardingPointsReady = true;
  });
  KANTE_LIVE.setTramMarks((p, line) => tramStopMark(platformDetail.tramMarks, p, line));
  addMapTap((p) => {
    const hit = vehList.length ? vehicleAt(p) : null,
      v = hit && vehList[hit.i],
      s = v ? fleet.shown([vehKey(v)])[vehKey(v)] : undefined;
    const at = s ? geographic(s.at) : v?.from ? ll(v.from) : null;
    return v && at
      ? {
          d: hit!.d,
          open: () => {
            const now = vehNow(),
              old = Date.now() - vehAt > VEH_DIM_MS,
              measured = !old && KANTE_LIVE.vehicleLeftMeasured(v);
            const how = old
              ? {
                  text: `Not updated for ${Math.round((Date.now() - vehAt) / 60000) || 1} min: the live data is not coming through`,
                }
              : KANTE_LIVE.liveText(v.info, {
                  basis: v.basis,
                  from: measured ? 'its last stop' : null,
                  leftS: measured ? Math.max(0, now - v.dep) : null,
                });
            const detail = h('p', 'vh-how', how.text),
              status = old ? 'Live updates paused' : KANTE_LIVE.liveText(v.info, { basis: v.basis }, false).text;
            detail.dataset.devOnly = '';
            popup.req++;
            platformPopup.remove();
            vehPopup
              .setLngLat(at)
              .setDOMContent(
                h(
                  'div',
                  null,
                  h(
                    'div',
                    'pf-head',
                    kBadge(v.j),
                    h(
                      'span',
                      'pf-name',
                      h('b', null, `to ${v.headsign}`),
                      h('small', null, 'Next stop: ', nameSpan(v.nextStop)),
                    ),
                  ),
                  v.extra ? h('p', 'pf-note vh-extra', 'Extra journey, not in the timetable') : null,
                  detail,
                  status ? h('p', 'vh-how rider-only', status) : null,
                  followHandler
                    ? kBtn(
                        'vh-follow',
                        null,
                        () => {
                          vehPopup.remove();
                          followHandler!(v);
                        },
                        kSeen('Follow'),
                        h('span', 'sr-only', `Follow ${lineLabel(v.j)} to `, nameSpan(v.headsign)),
                      )
                    : null,
                ),
              )
              .addTo(map);
            openKey = vehKey(v);
            paint();
          },
        }
      : null;
  });
  for (const [ev, fn] of [
    ['moveend', () => [vehUpdate, linesForView, railLook].forEach((f) => f())],
    [
      'pitch',
      () => {
        const tilted = map.getPitch() > TILTED;
        if (tilted === railTilted) return;
        railTilted = tilted;
        railLook();
      },
    ],
    ['render', paintWithMap],
  ] as const)
    map.on(ev as never, fn as never);
  onThemeChange(paint);
  vehUpdate();
}
const keyOf = (p: LngLat) => `${Math.round(p[0] * 1e5)},${Math.round(p[1] * 1e5)}`;
function stationAt(uic: string) {
  const key = Station3D.has(uic),
    router = stationRouter();
  if (!key || !router) return null;
  const m = window.STATION3D?.[key];
  if (!m && !askedModels.has(key) && publicMap()) {
    askedModels.add(key);
    void Station3D.loadData(key);
  }
  return m ? { m, router } : null;
}
function tramEdge({ k, row }: Placed<LiveVehicle>, key: string) {
  tramStops ??= PLATFORMS.size
    ? new Map(
        Object.keys(window.STATION3D_INDEX || {}).flatMap((uic) =>
          (PLATFORMS.get(uic)?.edges || []).map((e) => [keyOf(e.ll), { uic, ref: e.ref }]),
        ),
      )
    : undefined;
  const edge = tramStops?.get(key),
    st3 = edge && stationAt(edge.uic);
  if (!edge || !st3) return [];
  const { m, router } = st3,
    cache = modelLines.get(m) ?? modelLines.set(m, new Map()).get(m)!;
  const way = [key, row.ride?.behind, row.ride?.now, row.ride?.next].join('|');
  if (cache.has(way)) return cache.get(way)!;
  const stop = m.stops.find(
      (st) => st.mode === 'tram' && st.uic === edge.uic && platformKey(st.ref) === platformKey(edge.ref),
    ),
    body = stop && fleet.line(k, 1, 65);
  if (!body) return [];
  const cum = cumKm(body),
    lines: LngLat[][] = [];
  for (const area of m.areas)
    if (!area.derived && area.level === stop.level && area.kind === 'platform' && area.refs?.includes(edge.ref))
      area.ring
        .map((xy) => router.toLngLat(m, xy))
        .forEach((a, i, ring) => {
          const b = ring[(i + 1) % ring.length],
            p = projectOnto(body, cum, a),
            q = projectOnto(body, cum, b);
          if (p && q && Math.max(p.d, q.d) < 4 && Math.abs(p.km - q.km) > 0.85 * distKm(a, b)) lines.push([a, b]);
        });
  if (cache.size > 150) cache.clear();
  return cache.set(way, lines).get(way)!;
}
function platformOfVehicle(P: Placed<LiveVehicle>) {
  const { mode } = P.v.line,
    to = geographic(P.row.to);
  if ((mode !== Mode.TRAM && mode !== Mode.RAIL) || distKm(P.at, to) > 0.09) return;
  const key = keyOf(to),
    data = platformDetail.sectors?.[key],
    st3 = mode === Mode.RAIL && data ? stationAt(data[0]) : null;
  const lines =
    mode === Mode.TRAM
      ? tramEdge(P, key)
      : st3
        ? (st3.m.sectorSpans || [])
            .filter((sp) => platformKey(sp.ref) === platformKey(data![1]))
            .map((sp) => (sp.line || [sp.a, sp.b]).map((xy) => st3.router.toLngLat(st3.m, xy)))
        : [];
  if (!lines.length && !data) return;
  return {
    to: geographic(to),
    lines: lines.map((line) => line.map(geographic)),
    sectors: mode === Mode.RAIL && data ? data[2].map(([name, x, y]) => [name, [y / 1e5, x / 1e5]]) : [],
  };
}
