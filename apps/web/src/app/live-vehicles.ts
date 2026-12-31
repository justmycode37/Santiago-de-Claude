import * as Feed from '../feed-wire.ts';
import { STARTUP } from '../startup-policy.ts';
import { platformKey } from '../station-identity.ts';
import * as maplibregl from 'maplibre-gl';
import { Station3D, stationRouter } from '../station3d.ts';
import { cumKm, distKm, metresPerPixel, projectOnto, tileKey, tilesInBox } from '../geo.ts';
import { mk } from '../dom.ts';
import { engine, map } from './map.ts';
import { PLATFORMS, addMapTap, platformDetail, platformPopup, platformsReady, startPlatforms } from './platforms.ts';
import { lineColor, lineLabel, lineVars, isRide, type LineLike } from './journey-steps.ts';
import { cap, compassWord, levelShort, nounOf, platformOf, platformWord, splitPlatform } from './line-ui.ts';
import { h, kBadge, kBtn, kSeen, nameSpan } from './sheet.ts';
import { journey, popup } from './state.ts';
import { KANTE } from '../engine.ts';
import { loadRules, rulesNow, rulesUrl, type Rules } from '../rules.ts';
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
import { DrawnLines, railBridges, RAIL_CLASSES, tileLines } from '../live-lines.ts';
import { VehicleFleet, coverBox, lengthOf, makeOf, repaintDue, type Placed, type StoodCoach } from '../live.ts';
import { RoadsAhead } from '../roads.ts';
import type { LinesAnswer, LinesAsk } from './lines-worker.ts';
import { RAIL_MODES, RailLay } from './rail-lay.ts';
import { RAIL_TILE_Z } from '../rail-tracks.ts';
import { SETTINGS } from '../settings.ts';
import { onThemeChange } from '../theme.ts';
import { BRIDGE_ZOOM, TILTED, view3D, wayDown, wayHeight, type View3D } from './vehicle-3d.ts';
import type { TunnelSpot } from '../bridge-decks.ts';
import { popupLayer } from '../layers.ts';
import { engineNow as vehNow, nowMs } from '../now.ts';
import { lookIs13 } from '../shell/look.ts';
import { is3dWanted, isCovered, when3dWanted } from './map13-pace.ts';
import { load } from '../lazy.ts';
import { OWN, ownDrawn, ownKey, ownMap, ownOn } from './own-vehicle.ts';
import { OwnRails } from './own-rails.ts';
import { isDear } from './map-keep.ts';
import { fleetNow } from './fleet.ts';
import type { landmarkDeck } from './model-layer.ts';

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
type Tunnelled = { cum: number[]; tunnel: Uint8Array; complete: boolean };
declare const __LINES_WORKER__: string | undefined;
declare const __RAILS_DIR__: string | undefined;
const VEH_MIN_ZOOM = 14,
  BODY_MIN_ZOOM = 15,
  VEH_DIM_MS = 45000;
const NO_LINE: Line = { $typeName: 'kante.v1.Line', name: '', category: '', mode: Mode.UNSPECIFIED, operator: '' };
const fleet = new VehicleFleet<LiveVehicle>();
const vehKey = VehicleFleet.key,
  tunnelled = new Map<string, Tunnelled | 'asked'>();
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
  layGen = 0,
  railTilted = false,
  isChanging = false,
  cssW = 0,
  cssH = 0,
  paintedAt = 0,
  fastest = 0;
let rails = new DrawnLines(),
  lineFilter: { key: string; match: (line: Line) => boolean; box: KanteBbox } | null = null;
let focusKey: string | null = null,
  focusAt: LngLat | null = null,
  focusSample: VehFocusSample | null = null;

let followHandler: ((v: LiveVehicle) => void) | null = null,
  drawnTrips = new Set<string>();
let drawnAny = false,
  boardingPointsReady = false,
  mapDrewAt: CSSNumberish | null = null;
/** (once the landmarks are drawn: over a bridge among them a way is as high as its own) */
let deckOver: typeof landmarkDeck = () => null;
let tramStops: Map<string, { uic: string; ref: string }> | undefined;
try {
  if (typeof __LINES_WORKER__ === 'string' && window.Worker)
    worker = new Worker(new URL(__LINES_WORKER__, document.baseURI));
} catch {
  worker = null;
}
function fromWorker(path: string) {
  const x = tunnelled.get(path);
  if (x) return x === 'asked' ? ('pending' as const) : x;
  if (tunnelled.size > 4000) tunnelled.clear();
  tunnelled.set(path, 'asked') && worker!.postMessage({ type: 'lay', path, gen: layGen } satisfies LinesAsk);
  return 'pending' as const;
}
const setBridges = () =>
  KANTE_LIVE.setRailBridges(worker ? (_p, path) => fromWorker(path) : (pts) => railBridges(pts, rails));
setBridges();
/** The roads that buses are laid on: in the tiles of the map, which also say where trains are on a bridge. */
const roads = new RoadsAhead(
  {
    rules: rulesNow,
    rulesUrl,
    now: () => Date.now() / 1000,
    later: (ms, run) => void setTimeout(run, ms),
    post: (m) => !!worker && (worker.postMessage(m satisfies LinesAsk), true),
    view: () =>
      vehBox && {
        zoom: map.getZoom(),
        tilted: map.getPitch() > TILTED,
        box: boundsBox(),
        at: map.getCenter().toArray() as LngLat,
        dear: isDear(),
      },
    laid: () => paintLoop(),
    dropped: (tiles) => (rails = rails.without(tiles.map((t) => t.join('/')))),
  },
  ([x, y], file) => {
    rails.add(`${x}/${y}`, tileLines(file, 14, x, y, 'transportation', RAIL_CLASSES));
    linesCame();
  },
);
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
      if (m.type === 'roadTile' || m.type === 'laidRoads') {
        roads.answer(m);
        if (m.type === 'roadTile' && m.there) linesCame();
      } else if (m.type !== 'laid') for (const rails of [railLay, ownRails]) rails.answer(m);
      else if (m.gen !== layGen && !m.complete) tunnelled.get(m.path) === 'asked' && tunnelled.delete(m.path);
      else
        tunnelled.set(m.path, {
          cum: Array.from(m.cum),
          tunnel: m.tunnel ?? new Uint8Array(m.cum.length),
          complete: m.complete,
        });
    },
    onerror: () => {
      worker = null;
      [
        () => railLay.reset(),
        () => ownRails.reset(),
        () => tunnelled.clear(),
        setBridges,
        () => roads.restart(),
      ].forEach((fn) => fn());
    },
  });
function linesCame() {
  layGen++;
  for (const [k, x] of tunnelled) if (x === 'asked' || !x.complete) tunnelled.delete(k);
  KANTE_LIVE.linesCame();
}
const boundsBox = (b = map.getBounds()): KanteBbox => [b.getWest(), b.getSouth(), b.getEast(), b.getNorth()];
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
  const mode = trips
    ? `${showsAll() ? 'all:' : ''}${[...trips].sort().join(',')}`
    : line
      ? `line:${line.key}`
      : one
        ? `trip:${focusKey}`
        : 'map';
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
  roads.look();
  railLook();
  openFeed(KANTE_LIVE.bboxOf(box.box));
  paintLoop();
}

function selectFeed(ask: Rules, current: Feed.Mode = 'stop') {
  const active = !document.hidden,
    connected = navigator.onLine !== false;
  return Feed.select(ask, { active, connected, current });
}

// One snapshot at a time. Moving the map or leaving the page invalidates pending replies.
const vehFetchOne = oneAtATime(
  (run: () => Promise<void>) => run(),
  (stamp) => stamp === vehReq,
);
function openFeed(bbox: BBox) {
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
      const { mode } = selectFeed(ask);
      if (mode === 'stop') return;
      const data = await KANTE.vehicles(bbox).catch(() => null);
      if (id !== vehReq) return;
      if (selectFeed(ask, mode).cancel) {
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
  roads.look();
  railLook();
  paintLoop();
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
  const pxPerS = fastest / metresPerPixel(map.getCenter().lat, map.getZoom());
  if (
    repaintDue(t - paintedAt, {
      free: !!focusKey || isChanging || map.isMoving(),
      pxPerS,
      tilted: map.getPitch() > TILTED,
    }) &&
    ((paintedAt = t) || true)
  )
    paint();
}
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
  const got = fleet.frame(
    vehList,
    vehNow(),
    Date.now() / 1000,
    {
      box: boundsBox(),
      pad: 60 * mpp,
      zoom: map.getZoom(),
      focus: focusKey,
      hides: isLaying,
      roads: true,
      calm: isCalm(),
    },
    at,
  );
  if (got.gone.length) {
    vehList = vehList.filter((v) => !got.gone.includes(vehKey(v)));
    vehPopup.remove();
  }
  // (first their tiles are asked for)
  if (got.lay) roads.look(), roads.lay();
  fastest = got.fastest;
  return got.placed;
}
/** A tram is not shown before its platforms are known. (Buses wait for their roads by themselves.) */
function isLaying(v: LiveVehicle) {
  if (map.getZoom() < BODY_MIN_ZOOM) return false;
  if (
    !boardingPointsReady &&
    v.line.mode === Mode.TRAM &&
    /Basler Verkehrs|Baselland Transport/i.test(v.line.operator)
  ) {
    startPlatforms();
    return true;
  }
  return false;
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
    placed = moved(now, v3),
    plane = v3 ? map.getCenterElevation() : 0,
    over = (pair: number[]) => pair.map((z) => z - plane),
    heights = placed.map((P) => (v3 ? heightsOf(v3, P) : undefined)),
    looked = lookedInto(placed, heights, v3);
  isChanging = placed.some((P, i) => P.row.change != null || !!looked?.[i]?.isComing);
  drawnAny = true;
  const rows = placed.map((P, n) => {
    const { k, row, at, make, cars, tunnel, ends } = P,
      seen = looked?.[n];
    drawnTrips.add(k);
    return {
      ...row,
      make,
      cars: cars?.map((pair) => pair.map(geographic)),
      seen: undefined,
      tunnel: seen?.tunnel ?? tunnel,
      heights: (seen?.heights ?? heights[n])?.map(over),
      z: v3 && !cars && ends ? wayHeight(v3, at, ends[0]) - plane : undefined,
      hidden: seen?.gone,
      strength: row.strength * (seen?.badge ?? 1),
      platform: (focusKey ? focusKey === k : trips?.has(k)) ? platformOfVehicle(P) : undefined,
    };
  });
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
/** What is seen of a vehicle while one looks at a level of a station: which of its parts are not there at all, how high the others are and which of them lie in the dark, how much of its badge is
 *  there, and whether it is on its way from one level to the other. */
export type Looked = {
  gone: boolean[];
  heights: [number, number][];
  tunnel: boolean[];
  badge: number;
  isComing: boolean;
};
type Look = {
  isOpen: () => boolean;
  into: (parts: StoodCoach[], tunnel: boolean[], zero: LngLat, key: string, isMarked: boolean) => Looked | null;
};
/** (levels/vehicles.ts) */
let look: Look | null = null;
export const looksInto = (how: Look) => void (look = how);
/** How high the ends of its parts are, metres above the sea; undefined: all of it lies on the land, which the engine knows better than this page. */
function heightsOf(view: View3D, { v, cars, ends }: Placed<LiveVehicle>): [number, number][] | undefined {
  const rail = RAIL_MODES.has(v.line.mode),
    by = { rail, road: !rail || v.line.mode === Mode.TRAM };
  let isOff = false;
  const high = (p: LngLat, to: LngLat, spot?: TunnelSpot | null) => {
    const own = (spot?.bridge ? deckOver(p) : null) ?? wayHeight(view, p, spot),
      down = spot?.bridge ? undefined : wayDown(p, to, !!spot, by);
    isOff ||= !!spot || !!down;
    return down ? own + (down.z - own) * down.share : own;
  };
  const all = cars?.map(([p, q], j): [number, number] => [high(p, q, ends?.[2 * j]), high(q, p, ends?.[2 * j + 1])]);
  return isOff ? all : undefined;
}
/** What is seen of them while a level of a station is open; null: none is. */
function lookedInto(placed: Placed<LiveVehicle>[], heights: ([number, number][] | undefined)[], v3: View3D | null) {
  if (!v3 || !look?.isOpen()) return null;
  const zero = map.getCenter().toArray() as LngLat,
    zoom = map.getZoom(),
    onLand = (P: Placed<LiveVehicle>) =>
      (P.cars ?? [[P.at, P.at] as [LngLat, LngLat]]).map((pair) => pair.map((p) => wayHeight(v3, p, null))),
    stood = fleet.coaches(
      placed,
      { zero, zoom, scale: 1 / metresPerPixel(zero[1], zoom) },
      placed.map((P, i) => heights[i] ?? (onLand(P) as [number, number][])),
    );
  return placed.map((P, i) =>
    P.cars ? look!.into(stood[i], P.tunnel, zero, P.k, P.k === focusKey || P.k === openKey) : null,
  );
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
  fleet.makes = (v, at) => (is3dWanted() ? fleetNow() : null)?.make(v.line, at, vehKey(v)) ?? makeOf(v.line);
  if (look13)
    when3dWanted(
      () =>
        void load(import.meta.url, () => import('./model-layer.ts'))
          .then((layer) => {
            deckOver = layer.landmarkDeck;
            layer.start();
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
    ['moveend', () => [vehUpdate, () => roads.look(), railLook].forEach((f) => f())],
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
  if (!m && !askedModels.has(key)) {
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
