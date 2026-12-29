import * as maplibregl from 'maplibre-gl';
import { Station3D, stationRouter } from '../station3d.ts';
import { clamp, cumKm, distKm, mercX, mercY, metresPerPixel, projectOnto, tileKey, tilesInBox } from '../geo.ts';
import { mk } from '../dom.ts';
import { map } from './map.ts';
import { publicMap } from './search-map.ts';
import { PLATFORMS, addMapTap, platformDetail, platformPopup, platformsReady, startPlatforms } from './platforms.ts';
import { spriteImage, vehicleGlyph } from './overlays.ts';
import { lineColor, lineLabel, lineVars, modeOf, isRide, type LineLike } from './journey-steps.ts';
import { cap, compassWord, levelShort, nounOf, platformOf, platformWord, splitPlatform } from './line-ui.ts';
import { h, kBadge, kBtn, kSeen, nameSpan } from './sheet.ts';
import { journey, popup } from './state.ts';
import { KANTE } from '../engine.ts';
import {
  LiveState,
  Mode,
  ll,
  modeWord,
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
  type LaidWay,
} from '../live.ts';
import { DrawnLines, layRoad, lineTiles, railTunnels, RAIL_CLASSES, ROAD_CLASSES } from '../live-lines.ts';
import { VehicleLayout, makeOf, mergeAnswer, repaintDue, type Make } from '../live.ts';
import { tileLines } from '../live-lines.ts';
import type { LinesAnswer, LinesAsk, RailVehicleAsk, RailWayAnswer, RailWayAsk } from './lines-worker.ts';
import { SETTINGS } from '../settings.ts';
import { currentTheme, onThemeChange } from '../theme.ts';
import {
  BRIDGE_ZOOM,
  carBody,
  drawBodies,
  fillPath,
  hiddenTone,
  project3D,
  roofLine,
  strokePath,
  TILTED,
  groundAt,
  view3D,
  wayHeight,
  type Body,
  type CarLook,
  type View3D,
} from './vehicle-3d.ts';
import type { TunnelSpot } from '../bridge-decks.ts';
import { popupLayer } from '../layers.ts';
import { CLOCK, engineNow as vehNow, nowMs } from '../now.ts';
import { segDist } from '../geom2d.ts';
import { lookIs13 } from '../shell/look.ts';
import { Kept, isCovered, when3dWanted } from './map13-pace.ts';
import { load } from '../lazy.ts';
import type { Rect, Rooms, Sought, Tunnels } from './traffic.ts';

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
type RailApplied = { behind: LaidWay | null; way: LaidWay | null; onward: LaidWay | null; point: LngLat | null };
type Pt = { x: number; y: number };
type VehFocusSample = { key: string; ll: LngLat; at: number; v: LiveVehicle; drawn: boolean; old: number };
type Laid = { pts: LngLat[] | null; cum: number[]; tunnel: Uint8Array | null; complete: boolean };
type LiveVehicleProps = {
  label: string;
  icon: string;
  pill: string;
  iconD: string;
  pillD: string;
  extra: boolean;
  live: boolean;
};
declare const __LINES_WORKER__: string | undefined;
declare const __RAILS_DIR__: string | undefined;
declare const __PLATFORM_TRACKS__: string | undefined;
const VEH_MIN_ZOOM = 14,
  BODY_MIN_ZOOM = 15,
  VEH_DIM_MS = 45000,
  RAIL_TILE_Z = 10,
  RAIL_TILE_KEEP = 6;
const RAIL_LAY_MODES = new Set([Mode.RAIL, Mode.TRAM, Mode.METRO, Mode.RACK, Mode.FUNICULAR]);
const LINE_CLASSES = new Set([...ROAD_CLASSES, ...RAIL_CLASSES]);
const NO_LINE: Line = { $typeName: 'kante.v1.Line', name: '', category: '', mode: Mode.UNSPECIFIED, operator: '' };
const NOSES = {
  train: { len: 2.6, tipW: 0.7, tipTop: 0.45 },
  tram: { len: 1.1, tipW: 0.8, tipTop: 0.72 },
  bus: { len: 0.45, tipW: 0.9, tipTop: 0.9 },
};
let layout = new VehicleLayout<LiveVehicle>();
const vehKey = VehicleLayout.key,
  tileState = new Map<string, number>(),
  railTileState = new Map<string, number>(),
  railLaidCache = new Map<string, { sig: string; ver: number; out: RailApplied }>(),
  shades = new Map<string, string>();
const laid = { road: new Map<string, Laid | 'asked'>(), rail: new Map<string, Laid | 'asked'>() };
const headsigns = new Map<string, { img: HTMLCanvasElement; w: number; h: number }>(),
  vehProps = new WeakMap<LiveVehicle, LiveVehicleProps>();
const modelLines = new WeakMap<StationModel, Map<string, LngLat[][]>>(),
  askedModels = new Set<string>();
let vehList: LiveVehicle[] = [],
  vehBox: KanteBbox | null = null,
  vehStreamAbort: AbortController | null = null,
  vehPollTimer: number | null = null,
  worker: Worker | null = null;
let vehReq = 0,
  vehRaf = 0,
  vehAt = 0,
  vehPollGen = 0,
  vehMode = '',
  tileGen = 0,
  layGen = 0,
  railTileGen = 0,
  railTileVer = 0,
  railLayGen = 0,
  railReady = false,
  railTilted = false,
  railChanging = false,
  linesFrom = 0,
  cssW = 0,
  cssH = 0,
  labelsLeft = 0,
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
  bodies = new Set<string>(),
  vcv: HTMLCanvasElement | null = null,
  vctx: CanvasRenderingContext2D | null = null;
let drawnAny = false,
  sized = false,
  boardingPointsReady = false,
  mapDrewAt: CSSNumberish | null = null,
  vehHits: { i: number; cars: [Pt, Pt, number][] }[] = [];
/** The new look's vehicles as they are (?look=13): from zoom 15 on that layer draws them, and this canvas only their badges and signs. */
let solid: { layer: typeof import('./model-layer.ts'); tunnels: Tunnels; rooms: Rooms } | null = null;
let drove: { at: number; placed: ReturnType<typeof layout.place>; heights: [number, number][][] } | null = null,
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
const badgesLater = vehIdler((v, dark = currentTheme() === 'dark', p = propsOf(v)) => {
  for (const id of dark ? [p.iconD, p.pillD] : [p.icon, p.pill]) spriteImage(id);
  if (map.getZoom() >= BODY_MIN_ZOOM && v.headsign && drawnTrips.has(vehKey(v))) headsignImage(`→ ${v.headsign}`, dark);
}, 2);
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
const unpackPts = (a: Float64Array): LngLat[] =>
  Array.from({ length: a.length / 2 }, (_, k) => [a[2 * k], a[2 * k + 1]] as LngLat);
const unpackRailWay = (w: RailWayAnswer | null): LaidWay | null =>
  w
    ? {
        pts: unpackPts(w.pts),
        cum: Array.from(w.cum),
        tunnel: w.tunnel,
        sideFrom: w.sideFrom,
        sideTo: w.sideTo,
        beyond: w.beyond
          ? {
              start: unpackPts(w.beyond.start),
              end: unpackPts(w.beyond.end),
              before: w.beyond.before,
              after: w.beyond.after,
            }
          : null,
      }
    : null;
const waySig = (w: LaidHopWay | undefined) => (w?.path ? `${w.path}@${w.span?.start ?? 0}:${w.span?.end ?? 1}` : '');
const railSig = (v: LiveVehicle) =>
  `${v.line.mode}|${v.from?.lonE7 ?? ''},${v.from?.latE7 ?? ''}|${v.to?.lonE7 ?? ''},${v.to?.latE7 ?? ''}|${v.point?.lonE7 ?? ''},${v.point?.latE7 ?? ''}|${waySig(v.behind)}|${waySig(v.way)}|${waySig(v.onward?.way)}`;
function applyRail(v: LiveVehicle, out: RailApplied): LiveVehicle {
  if (!out.behind && !out.way && !out.onward && !out.point) return v;
  return {
    ...v,
    behind: out.behind && v.behind ? { ...v.behind, laid: out.behind } : v.behind,
    way: out.way && v.way ? { ...v.way, laid: out.way } : v.way,
    onward: out.onward && v.onward?.way ? { ...v.onward, way: { ...v.onward.way, laid: out.onward } } : v.onward,
    laidPoint: out.point ?? v.laidPoint,
  };
}
const railTilesWanted = () =>
  !!worker &&
  typeof __RAILS_DIR__ === 'string' &&
  !!vehBox &&
  map.getPitch() > TILTED &&
  map.getZoom() >= BRIDGE_ZOOM;
function railTilesForView() {
  if (!railTilesWanted()) return;
  const now = performance.now(),
    [w, s, e, n] = boundsBox(),
    padded: KanteBbox = [w - 0.02, s - 0.015, e + 0.02, n + 0.015];
  const want = tilesInBox(padded, RAIL_TILE_Z).map((t) => t.replace('/', '-')),
    [cx, cy] = tileKey(map.getCenter().toArray() as LngLat, RAIL_TILE_Z).split('/').map(Number);
  const dist = (t: string) => {
    const [x, y] = t.split('-').map(Number);
    return (x - cx) ** 2 + (y - cy) ** 2;
  };
  const all = new Set(want);
  for (const [k, st] of railTileState) if (st === Infinity || st === -1) all.add(k);
  const keep = [...all].sort((a, b) => dist(a) - dist(b)).slice(0, Math.max(want.length, RAIL_TILE_KEEP));
  const keepSet = new Set(keep);
  const ask = want.filter((t) => {
    const st = railTileState.get(t);
    return st == null || (st > 0 && st !== Infinity && now - st > 30000);
  });
  let evicted = false;
  for (const k of railTileState.keys()) {
    if (!keepSet.has(k)) {
      railTileState.delete(k);
      evicted = true;
    }
  }
  if (!ask.length && !evicted) return;
  for (const t of ask) railTileState.set(t, -1);
  worker!.postMessage({
    type: 'railTiles',
    dirUrl: new URL(__RAILS_DIR__!, document.baseURI).href,
    platformsUrl: typeof __PLATFORM_TRACKS__ === 'string' ? new URL(__PLATFORM_TRACKS__, document.baseURI).href : '',
    tiles: ask,
    keep,
    gen: ++railTileGen,
  } satisfies LinesAsk);
}
const toRailWayAsk = (w: LaidHopWay | undefined): RailWayAsk | null =>
  w?.path ? { text: w.path, start: w.span?.start ?? 0, end: w.span?.end ?? 1 } : null;
function layRailNow() {
  if (!worker || !railReady || !vehList.length || map.getPitch() <= TILTED || map.getZoom() < BRIDGE_ZOOM) return;
  const asks: RailVehicleAsk[] = [];
  let need = false;
  for (const v of vehList) {
    if (!RAIL_LAY_MODES.has(v.line.mode)) continue;
    const key = vehKey(v),
      sig = railSig(v),
      hit = railLaidCache.get(key);
    if (!hit || hit.sig !== sig || hit.ver !== railTileVer) need = true;
    asks.push({
      key,
      sig,
      mode: v.line.mode,
      from: ll(v.from),
      to: ll(v.to),
      dep: v.dep,
      arr: v.arr,
      t: v.t ?? null,
      standing: sameCoord(v.from, v.to),
      point: v.point ? ll(v.point) : null,
      behind: toRailWayAsk(v.behind),
      way: toRailWayAsk(v.way),
      onward: v.onward ? { dep: v.onward.dep, way: toRailWayAsk(v.onward.way) } : null,
    });
  }
  if (!need || !asks.length) return;
  worker.postMessage({ type: 'layRail', gen: ++railLayGen, tNow: vehNow(), vehicles: asks } satisfies LinesAsk);
}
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
      } else if (m.type === 'railTiles') {
        for (const [list, val] of [
          [m.done, Infinity],
          [m.failed, performance.now()],
        ] as const)
          for (const t of list) if (railTileState.has(t)) railTileState.set(t, val);
        railReady = m.ready;
        if (m.ready && m.done.length) {
          railTileVer++;
          layRailNow();
        }
      } else if (m.type === 'laidRail') {
        if (m.gen < railLayGen || !m.results.length) return;
        if (railLaidCache.size > 1000) railLaidCache.clear();
        const byKey = new Map<string, { sig: string; out: RailApplied }>();
        for (const r of m.results) {
          const out: RailApplied = {
            behind: unpackRailWay(r.behind),
            way: unpackRailWay(r.way),
            onward: unpackRailWay(r.onward),
            point: r.point,
          };
          railLaidCache.set(r.key, { sig: r.sig, ver: railTileVer, out });
          byKey.set(r.key, { sig: r.sig, out });
        }
        let changed = false;
        vehList = vehList.map((v) => {
          const hit = byKey.get(vehKey(v));
          if (!hit || hit.sig !== railSig(v)) return v;
          changed = true;
          return applyRail(v, hit.out);
        });
        if (changed) {
          paintLoop();
          if (isSolid()) map.triggerRepaint();
        }
      } else if (m.gen !== layGen && !m.complete) laid[m.kind].get(m.path) === 'asked' && laid[m.kind].delete(m.path);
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
        () => railTileState.clear(),
        () => (railReady = false),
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
  !!KANTE?.ok() &&
  !document.hidden &&
  (journey.dest ? !!journeyRides() || !!focusKey : !!lineFilter || !!focusKey || mapWants());
const activeFilter = (trips = journeyRides(), line = trips ? null : lineFilter) => ({
  trips,
  line,
  one: !trips && !line && followOnly(),
});
function stopFetch() {
  vehStreamAbort?.abort();
  clearInterval(vehPollTimer);
  [vehReq, vehStreamAbort, vehPollTimer] = [vehReq + 1, null, null];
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
  const publicView = !trips && !line && !focusKey && publicMap();
  const mode = trips
    ? [...trips].sort().join(',')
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
  railTilesForView();
  const bbox = KANTE_LIVE.bboxOf(vehBox);
  if (!publicView || CLOCK.simulated()) vehPoll(bbox, vehReq, publicView);
  else void vehStream(bbox, vehReq);
  paintLoop();
}
const vehFetchOne = oneAtATime(
  async ({ bbox, publicView }: { bbox: BBox; publicView: boolean }, id: number) => {
    const gen = vehPollGen,
      data = await KANTE!.vehicles(bbox, undefined, publicView).catch(() => null);
    if (data && id === vehReq && gen === vehPollGen) vehSet(data);
  },
  (id) => id === vehReq && vehPollTimer != null && !document.hidden,
);
function vehPoll(bbox: BBox, id: number, publicView: boolean) {
  if (vehPollTimer != null || id !== vehReq) return;
  const tick = () => !document.hidden && void vehFetchOne({ bbox, publicView }, id);
  tick();
  vehPollTimer = setInterval(tick, 15000);
}
async function vehStream(bbox: BBox, id: number) {
  for (let fails = 0; id === vehReq; ) {
    const ctl = (vehStreamAbort = new AbortController());
    let stall = 0,
      stalled = false;
    const watch = () => clearTimeout(stall) ?? (stall = setTimeout(() => ctl.abort((stalled = true)), 40000));
    watch();
    try {
      for await (const data of KANTE!.streamVehicles(bbox, ctl.signal, true)) {
        if (id !== vehReq) return;
        watch();
        clearInterval(vehPollTimer);
        [fails, vehPollGen, vehPollTimer] = [0, vehPollGen + 1, null];
        vehSet(data);
      }
    } catch {
    } finally {
      clearTimeout(stall);
    }
    if (id !== vehReq || (ctl.signal.aborted && !stalled)) return;
    vehPoll(bbox, id, true);
    if (CLOCK.simulated()) return;
    await new Promise((done) => setTimeout(done, Math.min(60000, 2000 * 2 ** Math.min(fails++, 5))));
  }
}
function vehSet(data: VehiclesResponse) {
  const t = data && Number.isFinite(data.t) ? data.t : nowMs() / 1000,
    { trips, line, one } = activeFilter(),
    onlyKey = one ? focusKey : null;
  const c = map.getCenter(),
    kx = Math.cos((c.lat * Math.PI) / 180);
  const near = (v: Vehicle, p = ll(v.point || v.from)) =>
    focusKey === vehKey(v) ? -1 : ((p[0] - c.lng) * kx) ** 2 + (p[1] - c.lat) ** 2;
  vehAt = Date.now();
  let list = (data?.vehicles || []).filter((v) =>
    ((k) =>
      trips ? trips.has(k) || k === focusKey : line ? line.match(v.line || NO_LINE) : !onlyKey || k === onlyKey)(
      vehKey(v),
    ),
  );
  if (list.length > 300)
    list = list
      .map((v) => [near(v), v] as const)
      .sort((a, b) => a[0] - b[0])
      .slice(0, 300)
      .map((x) => x[1]);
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
  if (railReady && map.getPitch() > TILTED && map.getZoom() >= BRIDGE_ZOOM) {
    vehList = vehList.map((v) => {
      if (!RAIL_LAY_MODES.has(v.line.mode)) return v;
      const hit = railLaidCache.get(vehKey(v));
      return hit && hit.sig === railSig(v) ? applyRail(v, hit.out) : v;
    });
  }
  railTilesForView();
  layRailNow();
  for (const fn of [() => layout.forget(new Set(vehList.map(vehKey))), layLater, badgesLater, paintLoop]) fn();
}
const look13 = lookIs13();
function shade(hex: string, f: number) {
  const key = hex + f,
    hit = shades.get(key),
    m = hit ? null : /^#?([0-9a-f]{6})$/i.exec(hex);
  if (hit || !m) return hit || hex;
  const n = parseInt(m[1], 16),
    ch = (x: number) =>
      Math.round(f <= 1 ? x * f : x + (255 - x) * (f - 1))
        .toString(16)
        .padStart(2, '0');
  return shades.set(key, `#${ch(n >> 16)}${ch((n >> 8) & 255)}${ch(n & 255)}`).get(key)!;
}
const ratio = () => Math.min(window.devicePixelRatio || 1, 2),
  midPt = (a: Pt, b: Pt): Pt => ({ x: (a.x + b.x) / 2, y: (a.y + b.y) / 2 });
const inRect = (q: Pt, mx: number, my = mx) => q.x > -mx && q.y > -my && q.x < cssW + mx && q.y < cssH + my;
function canvasReady() {
  if (!vcv) {
    map.getCanvas().after((vcv = Object.assign(document.createElement('canvas'), { className: 'kveh-canvas' })));
    vcv.setAttribute('aria-hidden', 'true');
    vctx =
      Object.assign(vcv.style, { position: 'absolute', left: '0', top: '0', pointerEvents: 'none' }) &&
      vcv.getContext('2d');
  }
  if (!sized) {
    const c = map.getCanvas(),
      dpr = ratio(),
      w = c.clientWidth,
      hh = c.clientHeight,
      rw = Math.round(w * dpr),
      rh = Math.round(hh * dpr);
    [sized, cssW, cssH] = [true, w, hh];
    if (vcv.width !== rw || vcv.height !== rh)
      Object.assign(Object.assign(vcv, { width: rw, height: rh }).style, { width: `${w}px`, height: `${hh}px` });
  }
  return vctx;
}
function projector(): (p: LngLat) => Pt {
  if (map.getPitch() > 0.01) return (p) => map.project(p as maplibregl.LngLatLike);
  const c = map.getCenter(),
    mc = maplibregl.MercatorCoordinate.fromLngLat(c),
    d = 1 / (512 * 2 ** map.getZoom()),
    o = map.project(c);
  const ex = map.project(new maplibregl.MercatorCoordinate(mc.x + d, mc.y).toLngLat()),
    ey = map.project(new maplibregl.MercatorCoordinate(mc.x, mc.y + d).toLngLat());
  const ax = (ex.x - o.x) / d,
    ay = (ex.y - o.y) / d,
    bx = (ey.x - o.x) / d,
    by = (ey.y - o.y) / d;
  return (p, x = mercX(p[0]) - mc.x, y = mercY(p[1]) - mc.y) => ({
    x: o.x + ax * x + bx * y,
    y: o.y + ay * x + by * y,
  });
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
    soon = !!focusKey || railChanging || !!solid?.tunnels.moving || !!solid?.rooms.moving;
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
    [() => (vehList = []), () => layout.forget(new Set()), () => vehPopup.remove()].forEach((fn) => fn());
};
function paint() {
  if (!vehList.length && !drawnAny) return;
  const now = performance.now(),
    ctx = canvasReady();
  if (!ctx || !vcv) return;
  dropOld();
  const zoom = map.getZoom(),
    tNow = vehNow(),
    dpr = ratio(),
    drawn = new Set<string>();
  if (drawnAny)
    [() => ctx.setTransform(1, 0, 0, 1, 0, 0), () => ctx.clearRect(0, 0, vcv!.width, vcv!.height)].forEach((fn) =>
      fn(),
    );
  [drawnAny, vehHits, fastest] = [false, [], 0];
  if (!vehList.length || !Number.isFinite(tNow) || (zoom < VEH_MIN_ZOOM && !journeyTrips() && !lineFilter && !focusKey))
    return void (drawnTrips = drawn);
  ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
  [drawnAny, labelsLeft, focusDrawn, layout.depths] = [true, 3, null, !!view3D()];
  KANTE_LIVE.layBudget(4);
  const project = projector();
  try {
    drawnTrips = drawn;
    if (isSolid()) paintSolid(ctx, zoom, now, project);
    else {
      layout.step(vehList, tNow, now, (p) => inRect(project(p), cssW, cssH));
      paintVehicles(ctx, zoom, now, project);
    }
  } finally {
    if (KANTE_LIVE.layBudget(Infinity)) layLater();
  }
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
/** Under a wide roof a train is seen as in a tunnel, also where the map has only the roof's outline (Bern's station from far away, or its deck, which no house stands for).
 *  Not under the platforms' roofs (`roof`): there one looks in from the side. Asked for each place once, a few in a frame. */
const roofs = new Kept(),
  ROOF_M = 11,
  ROOFS_A_FRAME = 4;
let roofsLeft = 0;
function underRoof([p, q]: [LngLat, LngLat]): boolean {
  const mid: LngLat = [(p[0] + q[0]) / 2, (p[1] + q[1]) / 2],
    key = `${(mid[0] * 7500).toFixed()}/${(mid[1] * 11000).toFixed()}`,
    now = performance.now(),
    known = roofs.get(key, now);
  if (known !== undefined || roofsLeft <= 0 || !map.getLayer('building')) return known ?? false;
  const k = Math.cos((mid[1] * Math.PI) / 180),
    dx = (q[0] - p[0]) * k,
    dy = q[1] - p[1],
    l = Math.hypot(dx, dy),
    by = l ? ROOF_M / 111320 / l : 0;
  const spots = [-1, -0.35, 0.35, 1].map((s) => map.project([mid[0] - (s * dy * by) / k, mid[1] + s * dx * by]));
  if (!spots.every((s) => s.x > 0 && s.y > 0 && s.x < cssW && s.y < cssH)) return false;
  roofsLeft--;
  const is = spots.every((s) =>
    map.queryRenderedFeatures(s, { layers: ['building'] }).some((f) => f.properties.class !== 'roof'),
  );
  return roofs.set(key, is, is || map.areTilesLoaded(), now);
}
/** Where each of them is in this frame of the map, for the layer that draws it (model-layer.ts); what this canvas draws in the same frame goes by the same places. */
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
  if (zoom < BODY_MIN_ZOOM || !vehList.length || !Number.isFinite(tNow) || !canvasReady()) return null;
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
  const high = (view: View3D, p: LngLat, spot?: TunnelSpot | null) =>
    (spot ? (spot.bridge ? layer.landmarkDeck(p) : null) : land?.(mercX(p[0]), mercY(p[1]))) ??
    wayHeight(view, p, spot);
  const heights = placed.map((P) =>
    v3
      ? (P.cars ?? [[P.s.ll, P.s.ll] as [LngLat, LngLat]]).map(([p, q], j): [number, number] => [
          high(v3, p, P.ends?.[2 * j]),
          high(v3, q, P.ends?.[2 * j + 1]),
        ])
      : [],
  );
  if (!zero || distKm(zero, c) > 2) zero = c;
  tunnels.begin(now, new Set(placed.map((P) => P.k)));
  roofsLeft = map.areTilesLoaded() ? ROOFS_A_FRAME : 1;
  const place = layer.round(zero);
  railChanging = false;
  const coaches = placed.flatMap((P, i) => {
    const { v, s, make, k } = P,
      lc = lineColor(v.j),
      aside = !!focusKey && k !== focusKey;
    if (s.change != null) railChanging = true;
    return layer.coachesOf(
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
            : P.tunnel.map((t, j) => t || underRoof(P.cars![j]))
          : [false],
      ),
    );
  });
  drove = { at: now, placed, heights };
  return { zero, coaches, rise: v3 ? Math.max(0.02, layer.riseAt(map.getPitch())) : 0.02 };
}
/** What this canvas has over the vehicles that the map draws: the badges, and where they go. */
function paintSolid(ctx: CanvasRenderingContext2D, zoom: number, now: number, project: (p: LngLat) => Pt) {
  if (!drove) return;
  const { placed, heights } = drove,
    dark = currentTheme() === 'dark',
    v3 = view3D(),
    pxPerM = 1 / metresPerPixel(map.getCenter().lat, zoom),
    old = Date.now() - vehAt > VEH_DIM_MS;
  const journeyKeys = zoom >= 17 ? journeyTrips() : null,
    middle = v3 ? (project3D(v3, map.getCenter().toArray() as LngLat, map.getCenterElevation())?.w ?? 1) : 1,
    { rooms, layer } = solid!;
  const at = (p: LngLat, z: number) => (v3 ? project3D(v3, p, z) : { ...project(p), w: 1 }),
    sought: (Sought & { v: LiveVehicle; up: number })[] = [];
  placed.forEach((P, n) => {
    const { v, s, make, i, k } = P,
      widthM = layer.drawnWidth(make, zoom, pxPerM),
      up = v3 ? (make.looks?.[0].height ?? 3.6) * Math.min(2, widthM / make.width) : 0;
    drawnTrips.add(k);
    fastest = Math.max(fastest, P.u);
    if (zoom >= 17 && (focusKey ? k === focusKey : !!journeyKeys?.has(k)))
      drawVehiclePlatform(ctx, s, project, dark ? '#d4dce0' : '#3b4c53');
    const roofs = (P.cars ?? [[s.ll, s.ll] as [LngLat, LngLat]]).map(
      ([p, q], j) => [at(p, (heights[n][j]?.[0] ?? 0) + up), at(q, (heights[n][j]?.[1] ?? 0) + up)] as const,
    );
    const mids = roofs.map(([a, b]) => (a && b ? { x: (a.x + b.x) / 2, y: (a.y + b.y) / 2 } : null));
    vehHits.push({
      i,
      cars: roofs.flatMap(([a, b]) =>
        a && b ? [[a, b, ((widthM * pxPerM) / 2) * (middle / ((a.w + b.w) / 2)) + 2] as [Pt, Pt, number]] : [],
      ),
    });
    if (k === focusKey) {
      const [p, q] = P.cars?.[P.cars.length >> 1] ?? [s.ll, s.ll];
      focusDrawn = [(p[0] + q[0]) / 2, (p[1] + q[1]) / 2];
    } else if (focusKey) return;
    const spots = mids.filter((m) => !!m),
      inside = spots.filter((m) => inRect(m, 0)),
      img = spriteImage(dark ? propsOf(v).pillD : propsOf(v).pill),
      sc = zoom >= 16 ? 1 : 0.85;
    const t = zoom >= 17 && v.headsign ? headsignImage(`→ ${v.headsign}`, dark, labelsLeft > 0) : null;
    if (img && spots.length)
      sought.push({
        key: k,
        v,
        marked: k === focusKey,
        up: v3 ? 0 : (widthM * pxPerM) / 2,
        sign: t && [t.w, t.h],
        spots: inside.length ? inside : spots,
        size: [(img.img.width / img.ratio - 2 * SIGN_EDGE) * sc, (img.img.height / img.ratio - 2 * SIGN_EDGE) * sc],
      });
  });
  bodies = drawnTrips;
  const names = stationNames.flatMap(({ at: p, wide }): Rect[] => {
    const q = at(p, v3 ? groundAt(v3, p) : 0);
    return q ? [[q.x - 7, q.y - 9, q.x + 12 + wide, q.y + 9]] : [];
  });
  const room = rooms.make(sought, names, now);
  for (const { v, key, up } of sought.reverse()) {
    const r = room.get(key)!;
    const img = r.there > 0 && spriteImage(dark ? propsOf(v).pillD : propsOf(v).pill);
    if (img) drawSign(ctx, v, img, r.x, r.y - up, zoom, dark, r.there, r.signed);
  }
}
/** The railway stations' names in the picture, which badges leave free: asked for whenever the map has come to rest. */
let stationNames: { at: LngLat; wide: number }[] = [];
function askStations() {
  if (!solid || !map.getLayer('stations')) return;
  stationNames = map
    .queryRenderedFeatures(undefined, { layers: ['stations'] })
    .flatMap((f) =>
      f.geometry.type === 'Point'
        ? [{ at: f.geometry.coordinates as LngLat, wide: String(f.properties.name ?? '').length * 7.5 }]
        : [],
    );
}
function paintVehicles(ctx: CanvasRenderingContext2D, zoom: number, now: number, project: (p: LngLat) => Pt) {
  const drawn = drawnTrips,
    old = Date.now() - vehAt > VEH_DIM_MS,
    dark = currentTheme() === 'dark',
    v3 = view3D(),
    pad = 60;
  const aside = (k: string) => !!focusKey && k !== focusKey,
    alphaOf = (k: string, live: boolean, dimA: number) => (aside(k) ? 0.3 : old || !live ? dimA : 1);
  if (zoom < BODY_MIN_ZOOM) {
    const size = look13
      ? clamp(1 - 0.3 * (BODY_MIN_ZOOM - zoom), 0.6, 1)
      : Math.max(0.5, 0.62 + (0.18 * (1.5 ** (zoom - VEH_MIN_ZOOM) - 1)) / 1.25);
    vehList.forEach((v, i) => {
      const k = vehKey(v),
        s = layout.shown.get(k),
        p = propsOf(v),
        img = s && spriteImage(dark ? p.iconD : p.icon),
        q0 = s && img ? project(s.ll) : null;
      const spot =
        s && img && q0 && inRect(q0, 3 * pad) && v3 ? KANTE_LIVE.bodyDepths(s.rec, s.f, 0, s.prev, 0, [0])[0] : null;
      const q =
        s && img && q0 && inRect(q0, 3 * pad) ? (spot && project3D(v3!, s.ll, wayHeight(v3!, s.ll, spot))) || q0 : null;
      if (!s || !img || !q || !inRect(q, pad)) return;
      const w = (img.img.width / img.ratio) * size,
        hh = (img.img.height / img.ratio) * size;
      Object.assign(ctx, { globalAlpha: alphaOf(k, p.live, 0.45) }).drawImage(
        img.img,
        q.x - w / 2,
        q.y - hh / 2,
        w,
        hh,
      );
      fastest = Math.max(fastest, s.v || 0);
      vehHits.push({ i, cars: [[q, q, Math.max(w, hh) / 2 + 4]] });
      if (drawn.add(k) && k === focusKey)
        focusRing(ctx, q, Math.max(w, hh) / 2 + 6, dark ? lineColor(v.j).dline : lineColor(v.j).line);
      if (k === focusKey) focusDrawn = s.ll;
    });
    bodies = new Set();
    return void (ctx.globalAlpha = 1);
  }
  const pxPerM = 1 / metresPerPixel(map.getCenter().lat, zoom),
    journeyKeys = zoom >= 17 ? journeyTrips() : null,
    glass = dark ? '#9fc3ea' : '#1c2a3d';
  const inView = inViewOf(project, pxPerM);
  const labels: { v: LiveVehicle; x: number; y: number; dim: boolean }[] = [],
    boxes: { b: Body; look: CarLook; alpha: number }[] = [],
    rings: [Pt, number, string][] = [];
  ctx.lineJoin = 'round';
  for (const P of layout.place(vehList, now, inView)) {
    const { v, s, make, i, k } = P,
      lc = lineColor(v.j),
      fill = dark ? lc.dline : lc.bg,
      live = propsOf(v).live;
    const W = Math.max(make.width * pxPerM, 5 + clamp((zoom - 15) * 1.5, 0, 3)),
      detail = zoom >= 17 && (focusKey ? k === focusKey : !!journeyKeys?.has(k));
    drawn.add(k);
    fastest = Math.max(fastest, P.u);
    ctx.globalAlpha = alphaOf(k, live, 0.55) * (s.strength ?? 1);
    if (detail) drawVehiclePlatform(ctx, s, project, dark ? '#d4dce0' : '#3b4c53');
    let centre = project(s.ll),
      top = W / 2;
    if (!P.cars) {
      ctx.beginPath();
      ctx.arc(centre.x, centre.y, W * 0.8, 0, Math.PI * 2);
      fillPath(ctx, fill);
      strokePath(ctx, shade(fill, 0.55), 1.2);
      vehHits.push({ i, cars: [[centre, centre, W * 0.8]] });
    } else if (v3) {
      const widthM = Math.max(make.width, W / pxPerM),
        heightM = (make.road ? 3.1 : v.line.mode === Mode.TRAM ? 3.4 : 4.1) * Math.min(2, widthM / make.width);
      const n = P.cars.length,
        alpha = ctx.globalAlpha,
        edge = shade(fill, 0.55),
        nose = NOSES[make.road ? 'bus' : v.line.mode === Mode.TRAM ? 'tram' : 'train'];
      const built = P.cars.flatMap(([p, q], j) => {
        const tone = look13 && P.tunnel[j] ? hiddenTone(fill, dark) : fill,
          look: CarLook = {
            fill: tone,
            edge: tone === fill ? edge : shade(tone, 0.8),
            glass,
            front: j === n - 1 ? nose : null,
            back: j === 0 && make.cabs === 2 ? nose : null,
          };
        const b = carBody(
          v3,
          p,
          q,
          wayHeight(v3, p, P.ends?.[2 * j]),
          wayHeight(v3, q, P.ends?.[2 * j + 1]),
          widthM,
          heightM,
          look,
          !!P.tunnel[j],
        );
        return b ? [{ b, alpha, look, j }] : [];
      });
      if (!built.length) continue;
      boxes.push(...built);
      vehHits.push({ i, cars: built.map((x) => roofLine(x.b)) });
      const [a, b] = roofLine((built.find((x) => x.j === n >> 1) ?? built.at(-1)!).b),
        [p, q] = P.cars[n >> 1];
      [centre, top] = [midPt(a, b), 2];
      if (k === focusKey)
        rings.push([centre, Math.max(16, W * 1.6), fill]) && (focusDrawn = [(p[0] + q[0]) / 2, (p[1] + q[1]) / 2]);
    } else {
      const cars = P.cars.map(([p, q]) => [project(p), project(q)] as [Pt, Pt]),
        j = cars.length >> 1;
      centre = midPt(...(cars.length % 2 ? cars[j] : ([cars[j - 1][1], cars[j][0]] as const)));
      drawVehicle(ctx, cars, W, fill, make, P.tunnel, dark, detail);
      vehHits.push({ i, cars: cars.map(([p, q]) => [p, q, W / 2 + 2]) });
    }
    ctx.globalAlpha = 1;
    if (k === focusKey && !(v3 && P.cars)) focusRing(ctx, centre, Math.max(16, W * 1.6), fill);
    if (k === focusKey && !v3 && P.cars) focusDrawn = map.unproject([centre.x, centre.y]).toArray();
    if (!aside(k)) labels.push({ v, x: centre.x, y: centre.y - top, dim: old || !live });
  }
  bodies = drawn;
  if (boxes.length) drawBodies(ctx, boxes, shade);
  for (const [c, r, color] of rings) focusRing(ctx, c, r, color);
  for (const L of labels) drawBadge(ctx, L.v, L.x, L.y, zoom, dark, L.dim);
}
/** The old look's ring round the vehicle that is followed. The new one has none: the others step back, and the line's badge is enough. */
function focusRing(ctx: CanvasRenderingContext2D, c: Pt, r: number, color: string) {
  if (look13) return;
  const a0 = ctx.globalAlpha;
  ctx.beginPath();
  ctx.arc(c.x, c.y, r, 0, Math.PI * 2);
  fillPath(Object.assign(ctx, { globalAlpha: 0.16 }), color);
  strokePath(Object.assign(ctx, { globalAlpha: 0.9 }), color, 2.5);
  ctx.globalAlpha = a0;
}
function drawVehicle(
  ctx: CanvasRenderingContext2D,
  cars: [Pt, Pt][],
  W: number,
  fill: string,
  make: Make,
  tunnel: boolean[],
  dark: boolean,
  detail: boolean,
) {
  const edge = shade(fill, 0.55),
    roof = shade(fill, 1.22),
    glass = dark ? '#9fc3ea' : '#1c2a3d',
    n = cars.length,
    a0 = ctx.globalAlpha;
  if (n > 1) {
    ctx.beginPath();
    for (let j = 1; j < n; j++)
      [cars[j - 1][1], cars[j][0]].forEach((pt, k) => ctx[k ? 'lineTo' : 'moveTo'](pt.x, pt.y));
    strokePath(Object.assign(ctx, { lineCap: 'butt' }), dark ? '#3a4049' : '#59606b', W * 0.74);
  }
  const corner = W * 0.14,
    nose = W * 0.36,
    ins = Math.max(1, W * 0.2),
    depth = Math.max(1.2, W * 0.2),
    side = Math.max(0.8, W * 0.12);
  const geo = cars.map(([p, q], j) => {
    const L = Math.hypot(q.x - p.x, q.y - p.y),
      backCab = j === 0 && make.cabs === 2,
      front = j === n - 1;
    return {
      p,
      L,
      ux: L ? (q.x - p.x) / L : 1,
      uy: L ? (q.y - p.y) / L : 0,
      rb: backCab ? nose : corner,
      rf: front ? nose : corner,
      front,
      backCab,
      under: tunnel[j],
    };
  });
  const pass = (
    under: boolean,
    draw: (g: (typeof geo)[number]) => void,
    style?: string,
    stroke?: [string, number, number[]?],
    alpha?: number,
  ) => {
    if (alpha != null) ctx.globalAlpha = alpha;
    ctx.beginPath();
    for (const g of geo) if (g.L >= 0.5 && g.under === under) draw(g);
    if (stroke) strokePath(ctx, stroke[0], stroke[1], stroke[2]);
    if (style) fillPath(ctx, style);
  };
  const body = (g: (typeof geo)[number], dy = 0) => carPath(ctx, g.p.x, g.p.y + dy, g.ux, g.uy, g.L, W, g.rb, g.rf);
  ctx.lineJoin = 'round';
  pass(false, (g) => body(g, Math.min(1.5, W * 0.08)), 'rgba(10,14,20,.24)', [
    'rgba(10,14,20,.12)',
    Math.min(3, W * 0.25),
  ]);
  for (const under of [false, true])
    if (geo.some((g) => g.under === under && g.L >= 0.5)) {
      const quiet = under && look13;
      pass(under, body, quiet ? hiddenTone(fill, dark) : fill, undefined, a0 * (under ? 0.5 : 1));
      if (quiet) continue;
      if (W >= 6)
        pass(
          under,
          (g) => {
            const x0 = (g.backCab ? nose : corner) * 0.6 + ins * 0.5,
              x1 = g.L - (g.front ? nose + W * 0.32 : corner * 0.6 + ins * 0.5),
              r = Math.max(0.5, W * 0.08);
            if (x1 > x0) carPath(ctx, g.p.x + g.ux * x0, g.p.y + g.uy * x0, g.ux, g.uy, x1 - x0, W - ins * 2, r, r);
          },
          roof,
        );
      if (W >= 5)
        pass(
          under,
          (g) =>
            [g.front ? g.L - nose * 0.55 - depth : -1, g.backCab ? nose * 0.55 : -1].forEach(
              (x) =>
                x >= 0 &&
                carPath(
                  ctx,
                  g.p.x + g.ux * x,
                  g.p.y + g.uy * x,
                  g.ux,
                  g.uy,
                  depth,
                  W - side * 2,
                  depth * 0.4,
                  depth * 0.4,
                ),
            ),
          glass,
        );
      pass(
        under,
        body,
        undefined,
        [edge, W >= 10 ? 1.3 : 1, under ? [Math.max(3, W * 0.4), Math.max(2, W * 0.3)] : undefined],
        a0,
      );
    }
  if (detail && make.doors) {
    ctx.beginPath();
    for (let i = 0, start = 0; i < geo.length; start += make.parts[i++] + make.gap) {
      const g = geo[i],
        len = make.parts[i],
        half = Math.min(4, (g.L / len) * 0.6),
        x = g.p.x - (g.uy * W) / 2,
        y = g.p.y + (g.ux * W) / 2;
      for (const d of make.doors)
        if (!g.under && d >= start && d <= start + len)
          [-half, half].forEach((o, k) =>
            ctx[k ? 'lineTo' : 'moveTo'](
              x + g.ux * (((d - start) * g.L) / len + o),
              y + g.uy * (((d - start) * g.L) / len + o),
            ),
          );
    }
    strokePath(ctx, dark ? '#d4dbe3' : '#eef0f2', 1.5);
  }
  ctx.globalAlpha = a0;
}
function carPath(
  ctx: CanvasRenderingContext2D,
  px: number,
  py: number,
  ux: number,
  uy: number,
  L: number,
  W: number,
  rb: number,
  rf: number,
) {
  const nx = -uy * (W / 2),
    ny = ux * (W / 2),
    at = (a: number, s: number) => [px + ux * a + nx * s, py + uy * a + ny * s] as const;
  const r0 = Math.min(rb, W / 2, L / 2),
    r1 = Math.min(rf, W / 2, L / 2),
    pts = [at(r0, -1), at(L, -1), at(L, 1), at(0, 1), at(0, -1)];
  ctx.moveTo(pts[0][0], pts[0][1]);
  for (let i = 0; i < 4; i++)
    ctx.arcTo(pts[i + 1][0], pts[i + 1][1], pts[(i + 2) % 5][0], pts[(i + 2) % 5][1], i < 2 ? r1 : r0);
  ctx.closePath();
}
function drawBadge(
  ctx: CanvasRenderingContext2D,
  v: LiveVehicle,
  x: number,
  y: number,
  zoom: number,
  dark: boolean,
  dim: boolean,
) {
  const p = propsOf(v),
    img = spriteImage(look13 || zoom >= 16 ? (dark ? p.pillD : p.pill) : dark ? p.iconD : p.icon),
    a0 = ctx.globalAlpha;
  if (look13 && img) return drawSign(ctx, v, img, x, y, zoom, dark);
  const sc = img ? (zoom >= 18 ? 0.95 : 0.8) / img.ratio : 0,
    w = img ? img.img.width * sc : 0,
    hh = img ? img.img.height * sc : 0,
    bottom = y - 3 - (img ? hh - 2 : 0);
  ctx.globalAlpha = dim ? 0.7 : 1;
  if (img) ctx.drawImage(img.img, x - w / 2, y - 3 - hh, w, hh);
  const t = zoom >= 17 && v.headsign ? headsignImage(`→ ${v.headsign}`, dark, labelsLeft > 0) : null;
  if (t) ctx.drawImage(t.img, x - t.w / 2, bottom - t.h, t.w, t.h);
  ctx.globalAlpha = a0;
}
const SIGN_EDGE = 4;
/** The new look's: 3 px above the roof, and from 17 where it goes above it (VehicleLayer.swift). `EDGE`: the room for the shadow in the picture. */
function drawSign(
  ctx: CanvasRenderingContext2D,
  v: LiveVehicle,
  { img, ratio: r }: { img: HTMLCanvasElement; ratio: number },
  x: number,
  y: number,
  zoom: number,
  dark: boolean,
  there = 1,
  signed = true,
) {
  const EDGE = SIGN_EDGE,
    sc = zoom >= 16 ? 1 : 0.85,
    w = (img.width / r) * sc,
    hh = (img.height / r) * sc,
    top = y - 3 + EDGE * sc - hh,
    a0 = ctx.globalAlpha;
  ctx.globalAlpha = (Date.now() - vehAt > VEH_DIM_MS ? 0.7 : 1) * there;
  ctx.drawImage(img, x - w / 2, top, w, hh);
  const t = signed && zoom >= 17 && v.headsign ? headsignImage(`→ ${v.headsign}`, dark, labelsLeft > 0) : null;
  if (t) ctx.drawImage(t.img, x - t.w / 2, top + EDGE * sc - 1 - t.h, t.w, t.h);
  ctx.globalAlpha = a0;
}
function headsignImage(text: string, dark: boolean, make = true) {
  const key = text + (dark ? '\u0001' : ''),
    hit = headsigns.get(key);
  if (hit || !make) return hit || null;
  const r = ratio(),
    font = `${look13 ? 500 : 600} 11px ` + 'system-ui, -apple-system, "Segoe UI", Roboto, sans-serif',
    c = document.createElement('canvas'),
    g = c.getContext('2d')!,
    hh = 16;
  const w = Math.ceil(Object.assign(g, { font }).measureText(text).width) + 6;
  [labelsLeft, c.width, c.height] = [labelsLeft - 1, w * r, hh * r];
  g.scale(r, r);
  Object.assign(g, {
    font,
    textAlign: 'center',
    textBaseline: 'bottom',
    lineJoin: 'round',
    lineWidth: 3,
    strokeStyle: dark ? 'rgba(12,14,18,.92)' : 'rgba(255,255,255,.95)',
    fillStyle: look13 ? (dark ? '#E5E5E5' : '#444444') : dark ? '#e9ecf1' : '#1d232c',
  });
  for (const m of ['strokeText', 'fillText'] as const) g[m](text, w / 2, hh - 1);
  if (headsigns.size > 400) headsigns.clear();
  return headsigns.set(key, { img: c, w, h: hh }).get(key)!;
}
export const vehicleUnder = (p: Pt) => vehList.length > 0 && vehicleAt(p) != null;
function vehicleAt(p: Pt): { i: number; d: number } | null {
  let best: { i: number; d: number } | null = null,
    bestOut = 16;
  for (const hit of vehHits)
    for (const [a, b, half] of hit.cars) {
      const d = segDist(p.x, p.y, a.x, a.y, b.x, b.y);
      if (d - half < bestOut) [bestOut, best] = [d - half, { i: hit.i, d }];
    }
  return best;
}
function propsOf(v: LiveVehicle): LiveVehicleProps {
  if (vehProps.has(v)) return vehProps.get(v)!;
  const c = lineColor(v.j),
    st = v.info?.state,
    glyph = vehicleGlyph(modeWord(v.line.mode)),
    x = v.extra ? 'x' : '',
    label = lineLabel(v.j);
  const live = st !== LiveState.STALE && st !== LiveState.TIMETABLE,
    open = look13 && !live; // (without live data: outlined, not filled)
  const id = (text: string, theme: string) =>
    [
      open ? 'vo' : 'vh',
      glyph,
      (open ? (theme === 'dark' ? c.dline : c.line) : c.bg).slice(1),
      c.fg.slice(1),
      text,
      x,
      theme,
    ].join('|');
  return vehProps
    .set(v, {
      label,
      extra: !!v.extra,
      live,
      icon: id('', 'light'),
      pill: id(label, 'light'),
      iconD: id('', 'dark'),
      pillD: id(label, 'dark'),
    })
    .get(v)!;
}
const vehPopup = new maplibregl.Popup({ closeButton: false, className: 'pf-pop vh-pop', maxWidth: 'none', offset: 12 });
popupLayer(vehPopup, 'vehicle-popup');
export const badge = (j: LineLike) => lineVars(mk('span', 'j-badge', lineLabel(j)), j);
export { cap, compassWord, levelShort, nounOf, platformOf, platformWord, splitPlatform };
export function start() {
  if (look13)
    when3dWanted(
      () =>
        void load(import.meta.url, () => import('./model-layer.ts'))
          .then((layer) => {
            solid = { layer, tunnels: new layer.Tunnels(), rooms: new layer.Rooms() };
            layout = new layer.MeetingLayout(layout);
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
                        h('span', 'sr-only', `Follow ${propsOf(v).label} to `, nameSpan(v.headsign)),
                      )
                    : null,
                ),
              )
              .addTo(map);
          },
        }
      : null;
  });
  const unsized = () => {
    sized = false;
  };
  for (const [ev, fn] of [
    [
      'moveend',
      () => [vehUpdate, linesForView, railTilesForView, layRailNow, () => vehList.length && badgesLater()].forEach((f) => f()),
    ],
    [
      'pitch',
      () => {
        const tilted = map.getPitch() > TILTED;
        if (tilted === railTilted) return;
        railTilted = tilted;
        if (tilted) {
          railTilesForView();
          layRailNow();
        }
      },
    ],
    ['render', paintWithMap],
    ['resize', unsized],
    ['idle', askStations],
  ] as const)
    map.on(ev as never, fn as never);
  onThemeChange(() => {
    if (vehList.length) badgesLater();
  });
  window.addEventListener('resize', unsized);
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
  const stop = m.stops.find((st) => st.mode === 'tram' && st.uic === edge.uic && st.ref === edge.ref),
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
function drawVehiclePlatform(
  ctx: CanvasRenderingContext2D,
  s: KanteShownVehicle,
  screen: (p: LngLat) => Pt,
  color: string,
) {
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
            .filter((sp) => sp.ref === data![1])
            .map((sp) => (sp.line || [sp.a, sp.b]).map((xy) => st3.router.toLngLat(st3.m, xy)))
        : [];
  if (!lines.length && !data) return;
  ctx.save();
  Object.assign(ctx, { globalAlpha: 0.7 }).beginPath();
  for (const line of lines) line.forEach((pt, i) => ((q) => ctx[i ? 'lineTo' : 'moveTo'](q.x, q.y))(screen(pt)));
  strokePath(ctx, color, 1);
  if (mode === Mode.RAIL && data)
    for (const [name, x, y] of data[2])
      ((q) =>
        Object.assign(ctx, { fillStyle: color, font: '600 11px system-ui', textAlign: 'center' }).fillText(
          name,
          q.x,
          q.y - 3,
        ))(screen([x / 1e5, y / 1e5]));
  ctx.restore();
}
