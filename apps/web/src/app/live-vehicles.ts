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
  sameCoord,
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
  type KanteShownVehicle,
  type LaidHopWay,
  type LaidOnward,
} from '../live.ts';
import { DrawnLines, layRoad, lineTiles, railTunnels, RAIL_CLASSES, ROAD_CLASSES } from '../live-lines.ts';
import { VehicleLayout, lengthOf, makeOf, mergeAnswer, repaintDue, type Make } from '../live.ts';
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
  missed?: number;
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
let layout = new VehicleLayout<LiveVehicle>();
const vehKey = VehicleLayout.key,
  tileState = new Map<string, number>();
const laid = { road: new Map<string, Laid | 'asked'>(), rail: new Map<string, Laid | 'asked'>() };
const modelLines = new WeakMap<StationModel, Map<string, LngLat[][]>>(),
  askedModels = new Set<string>();
let vehList: LiveVehicle[] = [],
  vehBox: KanteBbox | null = null,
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
  focusSample: VehFocusSample | null = null,
  focusDrawn: LngLat | null = null;
let followHandler: ((v: LiveVehicle) => void) | null = null,
  drawnTrips = new Set<string>(),
  bodies = new Set<string>();
let drawnAny = false,
  boardingPointsReady = false,
  mapDrewAt: CSSNumberish | null = null;
let solid: { layer: typeof import('./model-layer.ts'); tunnels: Tunnels } | null = null;
let drove: {
    at: number;
    placed: ReturnType<typeof layout.place>;
    heights: [number, number][][];
    away: Map<string, boolean[]>;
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
const layLater = vehIdler(
  (v) =>
    (v.line.mode === Mode.BUS || v.line.mode === Mode.ON_DEMAND) &&
    [v.way, v.onward?.way, v.behind].forEach(
      (w) => w?.path && KANTE_LIVE.pointAtShare(w === v.way ? v : { ...v, way: w }, 0.5),
    ),
);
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
      } else if (m.type === 'railMeta' || m.type === 'railTiles' || m.type === 'laidRail') railLay.answer(m);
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
    { ask, keep } = lineTiles(
      tilesInBox(KANTE_LIVE.padBbox(boundsBox(), 0.1), 14),
      map.getCenter().toArray(),
      tileState,
      now,
    );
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
  [() => layout.forget(new Set()), () => vehPopup.remove(), paint].forEach((fn) => fn());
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
    : line && KANTE_LIVE.bboxContains(line.box, shown)
      ? line.box
      : one
        ? followView(shown)
        : shown;
  if (mode === vehMode && vehBox && KANTE_LIVE.bboxContains(vehBox, view)) return;
  (mode !== vehMode ? vehStop : stopFetch)();
  [vehMode, vehBox] = [mode, KANTE_LIVE.padBbox(view, trips || line || one ? 0.3 : 0.35)];
  if (!KANTE_LIVE.bboxOk(vehBox)) return void (vehBox = null);
  linesForView();
  railLook();
  const bbox = KANTE_LIVE.bboxOf(vehBox);
  openFeed(bbox, publicView);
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
    { trips, line, one } = activeFilter(),
    onlyKey = one ? focusKey : null;
  vehAt = Date.now();
  if (ownOn)
    OWN.know(
      (data?.vehicles || []).map((v) => ({ ...v, line: v.line || NO_LINE })),
      (v) => lengthOf(layout.makes(v as LiveVehicle, ll(v.from))),
      (v) => KANTE_LIVE.isLive(KANTE_LIVE.liveInfoOf(v as unknown as Vehicle)),
    );
  const mine = ownKey(),
    had = vehList.find((v) => vehKey(v) === mine),
    all = !!trips && showsAll();
  let list = (data?.vehicles || []).filter((v) =>
    ((k) =>
      trips
        ? all || trips.has(k) || k === focusKey || k === mine
        : line
          ? line.match(v.line || NO_LINE)
          : !onlyKey || k === onlyKey)(vehKey(v)),
  );
  if (list.length > 300) {
    const c = map.getCenter(),
      rows = list.map((v) => {
        const [lon, lat] = ll(v.point || v.from),
          id = vehKey(v);
        return { at: [lat, lon], priority: id === focusKey || (all && trips?.has(id)) || id === mine };
      }),
      rank = { at: [c.lat, c.lng], limit: 300, rows },
      order = rulesNow()?.<number[]>('vehicle-map', { rank });
    if (order) list = order.map((i) => list[i]);
  }
  vehList = mergeAnswer(
    vehList,
    list.map(
      (v): LiveVehicle => ({
        ...v,
        line: v.line || NO_LINE,
        t,
        j: KANTE_LIVE.journeyLike(v.line, v.headsign),
        info: KANTE_LIVE.liveInfoOf(v),
      }),
    ),
  );
  vehList = railLay.dress(vehList);
  // (the one they sit in goes on by their phone, also where an answer leaves it out)
  if (had && !vehList.some((v) => vehKey(v) === mine)) vehList = [...vehList, had];
  railLook();
  for (const fn of [() => layout.forget(new Set(vehList.map(vehKey))), layLater, paintLoop]) fn();
}
const inRect = (q: Pt, mx: number, my = mx) => q.x > -mx && q.y > -my && q.x < cssW + mx && q.y < cssH + my;
function size() {
  const c = map.getCanvas();
  [cssW, cssH] = [c.clientWidth, c.clientHeight];
  return cssW > 0 && cssH > 0;
}
const projector = () => (p: LngLat) => map.project(p);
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
const dropOld = () => {
  if (Date.now() - vehAt > 120000 && vehList.length)
    // (without a network the one they sit in goes on by their phone)
    [
      () => (vehList = vehList.filter((v) => vehKey(v) === ownKey())),
      () => layout.forget(new Set(vehList.map(vehKey))),
      () => vehPopup.remove(),
    ].forEach((fn) => fn());
};
const geographic = ([lon, lat]: LngLat) => [lat, lon];
const rgb = (s: string) => parseInt(s.replace('#', ''), 16);
function paint() {
  if (!vehList.length && !drawnAny) return;
  const now = performance.now(),
    zoom = map.getZoom(),
    tNow = vehNow(),
    drawn = new Set<string>();
  dropOld();
  drawnTrips = drawn;
  fastest = 0;
  const trips = journeyTrips(),
    anyZoom = !!(trips || lineFilter || focusKey);
  if (!vehList.length || !size() || !Number.isFinite(tNow) || (zoom < VEH_MIN_ZOOM && !anyZoom)) {
    drawnAny = false;
    focusSample = null;
    engine.update('vehicles', '{}');
    return;
  }
  const project = projector(),
    v3 = view3D(),
    terrain = isSolid() && drove ? drove : null;
  drawnAny = true;
  focusDrawn = null;
  layout.depths = !!v3;
  const rows: object[] = [];
  const add = (v: LiveVehicle, k: string, s: KanteShownVehicle, u: number, body: object) => {
    const c = lineColor(v.j),
      state = v.info?.state ?? v.live;
    drawn.add(k);
    fastest = Math.max(fastest, u);
    rows.push({
      id: k,
      at: geographic(s.ll),
      mode: v.line.mode,
      label: lineLabel(v.j),
      headsign: v.headsign,
      colors: [c.bg, c.fg, c.line, c.dline].map(rgb),
      extra: !!v.extra,
      live: state !== LiveState.STALE && state !== LiveState.TIMETABLE,
      strength: s.strength,
      platform: (focusKey ? focusKey === k : trips?.has(k)) ? platformOfVehicle(s) : undefined,
      ...body,
    });
  };
  KANTE_LIVE.layBudget(4);
  try {
    if (!terrain) layout.step(vehList, tNow, now, (p) => inRect(project(p), cssW, cssH));
    if (zoom < BODY_MIN_ZOOM) {
      bodies.clear();
      for (const v of vehList) {
        const k = vehKey(v),
          s = layout.shown.get(k);
        if (!s || !inRect(project(s.ll), 180)) continue;
        const spot = v3 && KANTE_LIVE.bodyDepths(s.rec, s.f, 0, s.prev, 0, [0])[0];
        add(v, k, s, s.v ?? 0, { z: v3 && spot ? wayHeight(v3, s.ll, spot) - map.getCenterElevation() : undefined });
      }
    } else {
      const placed =
        terrain?.placed ?? layout.place(vehList, now, inViewOf(project, 1 / metresPerPixel(map.getCenter().lat, zoom)));
      placed.forEach(({ v, k, s, make, cars, tunnel, u, ends }, n) => {
        const pair = cars?.[cars.length >> 1];
        if (k === focusKey && pair) focusDrawn = [(pair[0][0] + pair[1][0]) / 2, (pair[0][1] + pair[1][1]) / 2];
        // (on the land the engine knows them; it has neither bridges nor tunnels)
        const heights =
          v3 && (terrain || ends?.some(Boolean))
            ? (
                terrain?.heights[n] ??
                cars?.map(([a, b], j) => [wayHeight(v3, a, ends?.[2 * j]), wayHeight(v3, b, ends?.[2 * j + 1])])
              )?.map((pair) => pair.map((z) => z - map.getCenterElevation()))
            : undefined;
        add(v, k, s, u, {
          make,
          cars: cars?.map((pair) => pair.map(geographic)),
          tunnel,
          heights,
          hidden: terrain?.away.get(k),
        });
      });
      bodies = drawn;
    }
  } finally {
    if (KANTE_LIVE.layBudget(Infinity)) layLater();
  }
  engine.update(
    'vehicles',
    JSON.stringify({
      rows,
      focus: focusKey,
      carried: ownKey(),
      aside: !!focusKey,
      anyZoom,
      stale: Date.now() - vehAt > VEH_DIM_MS,
      strong: matchMedia('(prefers-contrast: more)').matches,
      reduced: matchMedia('(prefers-reduced-motion: reduce)').matches,
      terrain: terrain ? 1 : 0,
    }),
  );
  if (focusKey)
    focusSample = ((s, v, old) =>
      s && v
        ? {
            key: focusKey!,
            ll: focusDrawn || s.ll,
            at: now,
            v,
            drawn: drawn.has(focusKey!),
            old: old > VEH_DIM_MS ? old : 0,
          }
        : null)(
      layout.shown.get(focusKey),
      vehList.find((x) => vehKey(x) === focusKey),
      Date.now() - vehAt,
    );
}
const inViewOf =
  (project: (p: LngLat) => Pt, pxPerM: number, pad = 60) =>
  (p: LngLat, v: LiveVehicle, make: Make, reachM: number): boolean | 'near' => {
    const needPlats =
      !boardingPointsReady && v.line.mode === Mode.TRAM && /Basler Verkehrs|Baselland Transport/i.test(v.line.operator);
    if (needPlats) startPlatforms();
    if (
      needPlats ||
      (make.road && !((bodies.has(vehKey(v)) || linesReady(p)) && KANTE_LIVE.isLaid(layout.shown.get(vehKey(v))!.rec)))
    )
      return false;
    const q = project(p);
    return inRect(q, pad + reachM * pxPerM) ? true : inRect(q, cssW, cssH) ? 'near' : false;
  };
/** Where each of them is in this frame of the map, for the layer that draws it (model-layer.ts); what this canvas draws in the same frame goes by the same places. */
/** While one looks at a level of a station (levels/vehicles.ts) it changes a vehicle's parts, and says which are not there at all. */
let lookInto: ((parts: Coach[], zero: LngLat) => boolean[] | null) | null = null;
export const looksInto = (fn: typeof lookInto) => void (lookInto = fn);
function drive() {
  drove = null;
  if (!solid || !vehList.length || document.hidden) return null;
  dropOld();
  const now = performance.now(),
    tNow = vehNow(),
    zoom = map.getZoom(),
    v3 = view3D(),
    { layer, tunnels } = solid,
    c = map.getCenter().toArray() as LngLat;
  if (zoom < BODY_MIN_ZOOM || !vehList.length || !Number.isFinite(tNow) || !size()) return null;
  const project = projector(),
    pxPerM = 1 / metresPerPixel(c[1], zoom),
    dark = currentTheme() === 'dark',
    old = Date.now() - vehAt > VEH_DIM_MS;
  layout.depths = !!v3;
  KANTE_LIVE.layBudget(4);
  let placed: ReturnType<typeof layout.place>;
  try {
    layout.step(vehList, tNow, now, (p) => inRect(project(p), cssW, cssH));
    placed = layout.place(vehList, now, inViewOf(project, pxPerM));
  } finally {
    if (KANTE_LIVE.layBudget(Infinity)) layLater();
  }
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
      ? (P.cars ?? [[P.s.ll, P.s.ll] as [LngLat, LngLat]]).map(([p, q], j): [number, number] => [
          high(v3, P.v, p, q, P.ends?.[2 * j]),
          high(v3, P.v, q, p, P.ends?.[2 * j + 1]),
        ])
      : [],
  );
  if (!zero || distKm(zero, c) > 2) zero = c;
  tunnels.begin(now, new Set(placed.map((P) => P.k)));
  railChanging = false;
  const halls = hallsInSight(map, transportSource()),
    place = layer.round(zero),
    away = new Map<string, boolean[]>(),
    coaches = placed.flatMap((P, i) => {
      const { v, s, make, k } = P,
        lc = lineColor(v.j),
        aside = !!focusKey && k !== focusKey;
      if (s.change != null) railChanging = true;
      const parts = layer.coachesOf(
        {
          key: k,
          make,
          cars: P.cars,
          at: s.ll,
          tunnel: P.tunnel,
          heights: heights[i],
          colour: dark ? lc.dline : lc.bg,
          there: (aside ? 0.25 : old ? 0.5 : 1) * (s.strength ?? 1),
          aside,
          tram: v.line.mode === Mode.TRAM,
        },
        place,
        layer.drawnWidth(make, zoom, pxPerM),
        tunnels.of(
          k,
          P.cars
            ? make.road || v.line.mode === Mode.TRAM
              ? P.tunnel
              : P.tunnel.map((t, j) => t || isUnder(P.cars![j], halls))
            : [false],
        ),
      );
      const gone = lookInto?.(parts, zero!);
      if (gone) {
        away.set(k, gone);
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
  if (ownOn) layout.own = ownDrawn;
  // (it goes on by the phone, however old the answer is)
  ownMap.isDrawn = (key) => drawnTrips.has(key);
  ownMap.shown = () =>
    Object.fromEntries(
      vehList.flatMap((v) => {
        const s = layout.shown.get(vehKey(v)),
          stands = s && sameCoord(s.rec.from, s.rec.to);
        return s?.rec.nextSeq != null ? [[vehKey(v), [s.rec.nextSeq, stands ? 1 : s.f] as [number, number]]] : [];
      }),
    );
  if (look13)
    when3dWanted(
      () =>
        void load(import.meta.url, () => import('./model-layer.ts'))
          .then((layer) => {
            solid = { layer, tunnels: new layer.Tunnels() };
            layout = new layer.MeetingLayout(layout);
            if (ownOn) layout.own = ownDrawn;
            layout.makes = (v, at) => layer.fleet()?.make(v.line, at, vehKey(v)) ?? makeOf(v.line);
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
      s = v ? layout.shown.get(vehKey(v)) : undefined;
    const at = s ? s.ll : v?.from ? ll(v.from) : null;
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
function tramEdge(s: KanteShownVehicle, key: string) {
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
  const way = [key, s.rec.way?.path, s.prev?.way?.path, s.rec.onward?.way?.path, s.rec.behind?.path].join('|');
  if (cache.has(way)) return cache.get(way)!;
  const stop = m.stops.find(
      (st) => st.mode === 'tram' && st.uic === edge.uic && platformKey(st.ref) === platformKey(edge.ref),
    ),
    body = stop && KANTE_LIVE.bodyAt(s.rec, 1, 65, s.prev);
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
function platformOfVehicle(s: KanteShownVehicle) {
  const mode = s.rec.line?.mode,
    to = ll(s.rec.to);
  if ((mode !== Mode.TRAM && mode !== Mode.RAIL) || distKm(s.ll, to) > 0.09) return;
  const key = keyOf(to),
    data = platformDetail.sectors?.[key],
    st3 = mode === Mode.RAIL && data ? stationAt(data[0]) : null;
  const lines =
    mode === Mode.TRAM
      ? tramEdge(s, key)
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
