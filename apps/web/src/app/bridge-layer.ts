// WebGL2 custom layer for 3D bridges, bridge collection/meshing, and zoom-12 measured deck heights.
import { sceneBatch, InvalidScene } from '../rules-door.ts';
import { loadRules, rulesNow } from '../rules.ts';
import * as maplibregl from 'maplibre-gl';
import { map, transportSource } from './map.ts';
import { overDraped } from './terrain.ts';
import { LAYER as XRAY_LAYER } from './xray.ts';
import {
  LAYER as BUILDINGS_LAYER,
  LIT,
  RISE_MS,
  ease,
  eye,
  lookNow,
  mul,
  program,
  risen,
  type Program,
} from './buildings.ts';
import {
  BRIDGE_ZOOM,
  TILTED,
  deckOf,
  drawBridgesWith,
  groundAt as ground,
  setBridges,
  terrainGen,
  view3D,
  type View3D,
} from './vehicle-3d.ts';
import { EQUATOR_M, M_PER_DEG, kxAt, mercX, mercY, tileLat, tileLng, tilesInBox } from '../geo.ts';
import { mercatorLngLat, mercatorMetres } from '../building-tiles.ts';
import { aim, bindCut, pixelwise, twin } from './levels/cut.ts';
import { ROAD_CLASSES } from '../live-lines.ts';
import {
  structureCode,
  bridgeChains,
  clipToBox,
  decodeBridges,
  matchSurveys,
  widthOf,
  type Bridge,
  type RealBridge,
  type RealBridgeFile,
  type Structure,
} from '../bridge-decks.ts';

export const LAYER = 'bridges',
  BRIDGE_CLASSES = ['rail', 'transit', ...ROAD_CLASSES];
const Z = 12,
  RETRY_MS = 30000,
  BUILD_MS = 4,
  EDGE_M = 0.5;
const heightTiles = new Map<string, RealBridge[]>(),
  heightStatus = new Map<string, number>();
let heightIndex: Set<string> | null = null,
  lastBridges: Bridge[] = [],
  around: string[] = [],
  heightRetry = 0;
const retrySoon = (key?: string) => (
  key && heightStatus.set(key, Date.now()), (heightRetry ||= window.setTimeout(() => kickHeights(true), RETRY_MS + 100))
);
function loadHeight<T>(key: string, url: string, onOk: (json: T) => void) {
  if (Date.now() - (heightStatus.get(key) ?? -Infinity) < RETRY_MS)
    return heightStatus.get(key)! < Infinity ? retrySoon() : undefined;
  heightStatus.set(key, Infinity);
  fetch(url, { cache: 'no-cache' })
    .then((r) => (r.ok ? (r.json() as Promise<T>) : Promise.reject(r.status)))
    .then(onOk, () => retrySoon(key));
}
function applyHeights(k?: string, file?: RealBridgeFile) {
  if (k && file) heightTiles.set(k, decodeBridges(file));
  const list = [...new Map(around.flatMap((id) => (heightTiles.get(id) ?? []).map((r) => [r.i, r] as const))).values()];
  if (!rulesNow()) {
    void loadRules().then(
      () => {
        applyHeights();
        setBridges(lastBridges);
        map.triggerRepaint();
      },
      () => {},
    );
    return;
  }
  try {
    matchSurveys(lastBridges, list);
  } catch (error) {
    // A malformed survey should leave the currently drawn decks in place.
    if (!(error instanceof InvalidScene)) throw error;
    return;
  }
  if (k) setBridges(lastBridges), map.triggerRepaint();
}
function kickHeights(next?: true | { tiles: string[] }) {
  if (next) next === true ? (heightRetry = 0) : (heightIndex = new Set(next.tiles));
  if (!lastBridges.length) return;
  if (!heightIndex) return loadHeight<{ tiles: string[] }>('index', 'bridges/index.json', kickHeights);
  for (const k of around)
    if (heightIndex.has(k) && !heightTiles.has(k))
      loadHeight<RealBridgeFile>(k, `bridges/${Z}-${k}.json`, (j) => applyHeights(k, j));
}
export function realHeights(bridges: Bridge[], boxes: [number, number, number, number][]) {
  [lastBridges, around] = [
    bridges,
    [
      ...new Set(
        boxes.flatMap((b) =>
          tilesInBox([b[0] + 1e-9, b[1] + 1e-9, b[2] - 1e-9, b[3] - 1e-9], Z).map((k) => k.replace('/', '-')),
        ),
      ),
    ],
  ];
  kickHeights();
  applyHeights();
}
type Box = [number, number, number, number];
type Tile = NonNullable<ReturnType<(typeof map.style.tileManagers)[string]['getTileByID']>>;
type Mesh = {
  deck: ((s: number) => number) | null;
  st: Structure;
  w: number;
  partial: number | null;
  origin: LngLat;
  data: Float32Array;
  tris: number;
  lines: number;
};
type Gpu = {
  vao: WebGLVertexArrayObject;
  buf: WebGLBuffer;
  mesh: Mesh;
  born: number;
  ox: number;
  oy: number;
  k: number;
  s: number;
  ends: string[];
};
const FILTER: maplibregl.FilterSpecification = [
  'all',
  ['in', ['get', 'brunnel'], ['literal', ['bridge', 'tunnel']]],
  ['in', ['get', 'class'], ['literal', BRIDGE_CLASSES]],
];
const byTile = new WeakMap<Tile, { pieces: { cls: string; pts: LngLat[] }[]; ends: LngLat[] }>(),
  meshes = new WeakMap<Bridge, Mesh>();
let bridges: Bridge[] = [],
  builtKeys = '',
  foundCb = () => {},
  collectLater = 0;
function tileBridges(tile: Tile, box: Box) {
  if (byTile.has(tile)) return byTile.get(tile)!;
  const features: maplibregl.GeoJSONFeature[] = [],
    pieces: { cls: string; pts: LngLat[] }[] = [],
    ends: LngLat[] = [];
  tile.querySourceFeatures(features, {
    sourceLayer: 'transportation',
    filter: FILTER,
    worldCoordinateHelper: map.style.projection!.worldCoordinateHelper,
  });
  for (const { geometry: g, properties: p } of features)
    for (const pts of (g.type === 'LineString'
      ? [g.coordinates]
      : g.type === 'MultiLineString'
        ? g.coordinates
        : []) as LngLat[][])
      p.brunnel === 'tunnel'
        ? pts.length && ends.push(pts[0], pts.at(-1)!)
        : clipToBox(pts, box).forEach((part) => pieces.push({ cls: String(p.class), pts: part }));
  return byTile.set(tile, { pieces, ends }).get(tile)!;
}
function collect(fromTimer = false) {
  if (fromTimer) collectLater = 0;
  const source = map.getZoom() >= BRIDGE_ZOOM - 0.5 && view3D() ? transportSource() : null,
    manager = source && map.style.projection ? map.style.tileManagers[source] : null;
  if (!manager) return;
  const keys = new Set<string>(),
    tiles: { tile: Tile; box: Box }[] = [];
  for (const id of manager.getRenderableIds()) {
    const tile = manager.getTileByID(id),
      c = tile?.tileID.canonical;
    if (tile && c && c.z >= BRIDGE_ZOOM && !keys.has(c.key) && keys.add(c.key))
      tiles.push({ tile, box: [tileLng(c.x, c.z), tileLat(c.y + 1, c.z), tileLng(c.x + 1, c.z), tileLat(c.y, c.z)] });
  }
  const k = source + ' ' + [...keys].sort().join(' ');
  if (k === builtKeys) return;
  builtKeys = k;
  const got = tiles.map((t) => tileBridges(t.tile, t.box)),
    boxes = tiles.map((t) => t.box);
  const openAt = ([x, y]: LngLat, ex = EDGE_M / kxAt(y), ey = EDGE_M / M_PER_DEG) =>
    boxes.some(
      ([w, s, e, n]) =>
        x >= w - ex &&
        x <= e + ex &&
        y >= s - ey &&
        y <= n + ey &&
        [
          [x - w, w - 2 * ex, y, ex],
          [x - e, e + 2 * ex, y, ex],
          [y - s, x, s - 2 * ey, ey],
          [y - n, x, n + 2 * ey, ey],
        ].some(
          ([d, nx, ny, tol]) =>
            Math.abs(d) <= tol && !boxes.some(([a, b, c, d2]) => nx >= a && nx <= c && ny >= b && ny <= d2),
        ),
    );
  realHeights(
    (bridges = bridgeChains(
      got.flatMap((g) => g.pieces),
      got.flatMap((g) => g.ends),
      openAt,
    )),
    boxes,
  );
  setBridges(bridges);
  foundCb();
}
const anyBridges = () => bridges.length > 0 && map.getPitch() > TILTED && map.getZoom() >= BRIDGE_ZOOM - 0.5;
function meshOf(view: View3D, b: Bridge, build: boolean): Mesh | null | undefined {
  const deck = deckOf(view, b),
    st: Structure = b.group?.structure ?? b.structure ?? 'beam',
    w = widthOf(b.cls) + 2 * (b.widen ?? 0);
  const got = meshes.get(b),
    now = terrainGen();
  if (got && got.deck === deck && got.st === st && got.w === w && (got.partial == null || got.partial === now))
    return deck ? got : null;
  if (!build) return undefined;
  if (!rulesNow()) {
    void loadRules().then(
      () => map.triggerRepaint(),
      () => {},
    );
    return undefined;
  }
  const origin = b.pts[0],
    m: Mesh = { deck, st, w, partial: null, origin, data: new Float32Array(0), tris: 0, lines: 0 };
  if ((meshes.set(b, m), !deck)) return null;
  const flags = 8 | (b.cls === 'rail' ? 1 : 0) | (b.solidA ? 2 : 0) | (b.solidB ? 4 : 0);
  const path = new Float64Array(4 + b.pts.length * 3);
  path.set([w, 0, 0, 1]);
  b.pts.forEach((p, i) => path.set([b.along[i], ...mercatorMetres(origin, p)], 4 + i * 3));
  const parts = [new Uint32Array([structureCode(st), flags, b.pts.length]), path];
  try {
    const samples = new Float64Array(sceneBatch(8, parts)),
      count = (samples.length - 4) / 3,
      heights = new Float64Array(2 * count + 2);
    const sample = (i: number) => {
      const g = ground(view, mercatorLngLat(origin, samples[i], samples[i + 1]));
      if (g > 0) return g;
      m.partial = now;
      return NaN;
    };
    for (let i = 0; i < count; i++) {
      heights[i * 2] = deck(samples[i * 3]);
      heights[i * 2 + 1] = sample(i * 3 + 1);
    }
    heights[count * 2] = b.solidA ? sample(count * 3) : NaN;
    heights[count * 2 + 1] = b.solidB ? sample(count * 3 + 2) : NaN;
    const bytes = sceneBatch(9, [...parts, heights]),
      [tris, lines] = new Uint32Array(bytes, 0, 2);
    return Object.assign(m, { data: new Float32Array(bytes, 8), tris: tris / 4, lines: lines / 4 });
  } catch (error) {
    if (!(error instanceof InvalidScene)) throw error;
    meshes.delete(b);
    return null;
  }
}
const VS = `#version 300 es
precision highp float; uniform mat4 u_matrix; uniform float u_lift; layout(location = 0) in vec4 a_pos; out vec3 v_pos; out float v_h;
void main() { float z = mix(a_pos.w, a_pos.z, u_lift); v_pos = vec3(a_pos.xy, z); v_h = z - a_pos.w; gl_Position = u_matrix * vec4(v_pos, 1.0); }`;
const FS = `#version 300 es
precision highp float;
${LIT}
uniform float u_line; in vec3 v_pos; in float v_h; out vec4 fragColor;
void main() { fragColor = vec4(u_line > 0.5 ? u_wall * 0.65 : shade(v_pos, v_h), 1.0); }`;
const UNIFORMS = ['u_matrix', 'u_lift', 'u_eye', 'u_wall', 'u_roof', 'u_line'];
const born = new WeakMap<Bridge, number>(),
  bornAt = new Map<string, number>(),
  gpus = new Map<Bridge, Gpu>(),
  staleEnds = new Set<string>();
const frame: Gpu[] = [],
  local = new Float64Array(16),
  matrix = new Float32Array(16);
let liftAt: number | null = null,
  list: Bridge[] = [],
  stale: Gpu[] = [],
  gl: WebGL2RenderingContext | null = null,
  prog: Program | null = null,
  broken = false;
const endKey = (b: Bridge, p: LngLat) => `${b.cls} ${p[0].toFixed(5)} ${p[1].toFixed(5)}`;
const endsOf = (b: Bridge) => [endKey(b, b.pts[0]), endKey(b, b.pts[b.pts.length - 1])].sort();
function bornOf(b: Bridge, now?: number): number | undefined {
  let t = born.get(b);
  if (t !== undefined) return t;
  const [a, z] = endsOf(b);
  if ((t = bornAt.get(a) ?? bornAt.get(z) ?? now) === undefined) return undefined;
  born.set(b, t);
  for (const k of [a, z]) bornAt.delete(k), bornAt.set(k, t);
  while (bornAt.size > 4000) bornAt.delete(bornAt.keys().next().value!);
  return t;
}
const liftNow = () => (liftAt ??= (queueMicrotask(() => (liftAt = null)), performance.now()));
const bridgeLift = (b: Bridge, t = bornOf(b)) =>
  t === undefined ? 0 : risen(BRIDGE_ZOOM) * ease(Math.min(1, (liftNow() - t) / RISE_MS));
const bridgesDrawn = () => !broken && risen(BRIDGE_ZOOM) >= 0.01;
function upload(g: WebGL2RenderingContext, b: Bridge, mesh: Mesh, gpu?: Gpu): Gpu {
  if (!gpu) {
    const vao = g.createVertexArray()!,
      buf = g.createBuffer()!,
      [lng, lat] = mesh.origin;
    g.bindVertexArray(vao);
    g.bindBuffer(g.ARRAY_BUFFER, buf);
    g.enableVertexAttribArray(0);
    g.vertexAttribPointer(0, 4, g.FLOAT, false, 16, 0);
    g.bindVertexArray(null);
    const s = maplibregl.MercatorCoordinate.fromLngLat(mesh.origin, 0).meterInMercatorCoordinateUnits();
    gpu = {
      vao,
      buf,
      mesh,
      born: bornOf(b, performance.now())!,
      ox: mercX(lng),
      oy: mercY(lat),
      k: EQUATOR_M * Math.cos((lat * Math.PI) / 180),
      s,
      ends: endsOf(b),
    };
  }
  gpu.mesh = mesh;
  g.bindBuffer(g.ARRAY_BUFFER, gpu.buf);
  g.bufferData(g.ARRAY_BUFFER, mesh.data, g.STATIC_DRAW);
  return gpu;
}
const drop = (g: WebGL2RenderingContext | null, items: Iterable<Gpu>) =>
  g && !g.isContextLost() && [...items].forEach((x) => (g.deleteVertexArray(x.vao), g.deleteBuffer(x.buf)));
const clearStale = (g: WebGL2RenderingContext | null) => (drop(g, stale), (stale = []), staleEnds.clear());
const freeAll = (g: WebGL2RenderingContext | null) => (
  drop(g, gpus.values()),
  clearStale(g),
  prog && g && !g.isContextLost() && g.deleteProgram(prog.p),
  gpus.clear(),
  void ([frame.length, prog] = [0, null])
);
function setup(g: WebGL2RenderingContext): boolean {
  if (g.isContextLost()) return (freeAll(g), false);
  if (prog || broken) return !!prog;
  try {
    return !!(prog = program(g, VS, FS, UNIFORMS));
  } catch (e) {
    if (!g.isContextLost())
      (broken = true),
        console.warn('Bridges in 3D: off for this visit:', e),
        setTimeout(() => (syncShown(), syncFlat()));
    return false;
  }
}
/** Which of them something else stands for: a landmark that is a bridge (model-layer.ts). */
let standsFor = (_b: Bridge) => false;
export const bridgesGiveWay = (fn: typeof standsFor) => {
  standsFor = fn;
};
function prepare(g: WebGL2RenderingContext) {
  frame.length = 0;
  if (bridges !== list) {
    const ends = new Set(bridges.flatMap(endsOf)),
      old = [...gpus.values(), ...stale];
    gpus.clear();
    staleEnds.clear();
    [stale, list] = [[], bridges];
    for (const x of old)
      !x.ends.some((k) => ends.has(k)) || x.ends.some((k) => staleEnds.has(k))
        ? drop(g, [x])
        : (stale.push(x), x.ends.forEach((k) => staleEnds.add(k)));
  }
  const view = view3D();
  if (!view || risen(BRIDGE_ZOOM) < 0.01) return clearStale(g);
  const bnd = map.getBounds(),
    [W, S, E, N] = [bnd.getWest(), bnd.getSouth(), bnd.getEast(), bnd.getNorth()],
    t0 = performance.now();
  let left = false,
    built = false;
  for (const b of list) {
    const [w, s, e, n] = b.box;
    if (e < W || w > E || n < S || s > N || standsFor(b)) continue;
    const mesh = meshOf(view, b, !built || performance.now() - t0 < BUILD_MS);
    let gpu = gpus.get(b);
    if (mesh === undefined) (left = true), gpu && frame.push(gpu);
    else if (!mesh) gpu && drop(g, [gpu]), gpus.delete(b);
    else gpu?.mesh !== mesh && (gpus.set(b, (gpu = upload(g, b, mesh, gpu))), (built = true)), frame.push(gpu);
  }
  if (left) {
    frame.splice(0, frame.length, ...frame.filter((x) => !x.ends.some((k) => staleEnds.has(k))));
    map.triggerRepaint();
  } else if (stale.length) clearStale(g);
}
function draw(g: WebGL2RenderingContext, args: maplibregl.CustomRenderMethodInput) {
  if (!prog || (!frame.length && !stale.length)) return;
  const look = lookNow(),
    cam = eye(),
    c = map.getCenter(),
    cx = mercX(c.lng),
    cy = mercY(c.lat);
  const main = args.defaultProjectionData.mainMatrix,
    lift = risen(BRIDGE_ZOOM),
    now = performance.now(),
    p = twin(g, 'the bridges', prog, (cut) => program(g, VS, pixelwise(FS), [...UNIFORMS, ...cut])),
    u = p.u;
  g.enable(g.DEPTH_TEST);
  g.depthMask(true);
  [g.BLEND, g.CULL_FACE, g.STENCIL_TEST].forEach((cap) => g.disable(cap));
  g.useProgram(p.p);
  bindCut(g, p);
  g.uniform3fv(u.u_wall, look.wall);
  g.uniform3fv(u.u_roof, look.roof);
  let rising = false;
  for (const group of [frame, stale])
    for (const x of group) {
      const { mesh, s } = x,
        rise = Math.min(1, (now - x.born) / RISE_MS);
      if (rise < 1) rising = true;
      local.set([s, 0, 0, 0, 0, -s, 0, 0, 0, 0, s, 0, x.ox, x.oy, 0, 1]);
      mul(matrix, main, local);
      g.uniformMatrix4fv(u.u_matrix, false, matrix);
      g.uniform1f(u.u_lift, lift * ease(rise));
      g.uniform3f(u.u_eye, (cx - x.ox) * x.k + cam.east, -(cy - x.oy) * x.k + cam.north, cam.up);
      aim(g, p, mesh.origin);
      g.uniform1f(u.u_line, 0);
      g.bindVertexArray(x.vao);
      g.drawArrays(g.TRIANGLES, 0, mesh.tris);
      if (mesh.lines) g.uniform1f(u.u_line, 1), g.drawArrays(g.LINES, mesh.tris, mesh.lines);
    }
  g.bindVertexArray(null);
  if (rising) map.triggerRepaint();
}
const layer: maplibregl.CustomLayerInterface = {
  id: LAYER,
  type: 'custom',
  renderingMode: '3d',
  onAdd: (_m, g) => ((gl !== g || g.isContextLost()) && freeAll(gl), void (gl = g)),
  onRemove: () => (freeAll(gl), void (gl = null)),
  prerender: (g) => (setup(g) ? prepare(g) : (frame.length = 0)),
  render: draw,
};
const NOT_BRIDGE = [
  'any',
  ['<', ['zoom'], BRIDGE_ZOOM],
  ['!=', ['get', 'brunnel'], 'bridge'],
  ['!', ['in', ['get', 'class'], ['literal', BRIDGE_CLASSES]]],
];
const OURS = JSON.stringify(NOT_BRIDGE);
let flatHidden: boolean | null = false;
function isExpression(f: unknown): boolean {
  if (typeof f === 'boolean') return true;
  if (!Array.isArray(f) || !f.length) return false;
  const op = f[0];
  return op === 'has'
    ? f.length >= 2 && f[1] !== '$id' && f[1] !== '$type'
    : op === 'in'
      ? f.length >= 3 && (typeof f[1] !== 'string' || Array.isArray(f[2]))
      : op === '!in' || op === '!has' || op === 'none'
        ? false
        : ['==', '!=', '>', '>=', '<', '<='].includes(op)
          ? f.length !== 3 || Array.isArray(f[1]) || Array.isArray(f[2])
          : op === 'any' || op === 'all'
            ? f.slice(1).every((x) => typeof x === 'boolean' || isExpression(x))
            : true;
}
function fromOld(f: unknown): unknown {
  if (!Array.isArray(f)) return f ?? true;
  if (f.length <= 1) return f[0] !== 'any';
  const [op, k, ...v] = f as [string, string, ...unknown[]];
  if (op === 'any' || op === 'all') return [op, ...f.slice(1).map(fromOld)];
  if (op === 'none') return ['all', ...f.slice(1).map((x) => ['!', fromOld(x)])];
  const p = k === '$type' ? 'type-' : k === '$id' ? 'id-' : '',
    a = p ? [] : [k],
    neg = op[0] === '!',
    base = neg ? op.slice(1) : op;
  const expr =
    base === '='
      ? [`filter-${p}==`, ...a, v[0]]
      : ['==', '<', '>', '<=', '>='].includes(base)
        ? [`filter-${p}${base}`, ...a, v[0]]
        : base === 'in'
          ? v.length
            ? [`filter-${p}${p ? 'in' : 'in-small'}`, ...a, ['literal', v]]
            : false
          : base === 'has'
            ? k === '$type'
              ? true
              : [`filter-has${k === '$id' ? '-id' : ''}`, ...a]
            : true;
  return neg ? ['!', expr] : expr;
}
function hideFlat(hide: boolean) {
  flatHidden = null;
  for (const id of map.getLayersOrder()) {
    const l = map.getLayer(id);
    if (l?.type !== 'line' || l.sourceLayer !== 'transportation') continue;
    const f = map.getFilter(id) as unknown[] | null | undefined,
      ours = Array.isArray(f) && f[0] === 'all' && f.length === 3 && JSON.stringify(f[2]) === OURS;
    if (hide === ours) continue;
    const next = hide
      ? ['all', isExpression(f ?? true) ? (f ?? true) : fromOld(f), NOT_BRIDGE]
      : f![1] === true
        ? null
        : f![1];
    map.setFilter(id, next as maplibregl.FilterSpecification | null, { validate: false });
  }
  flatHidden = hide;
}
const safely = (fn: () => void) => {
  try {
    fn();
  } catch {}
};
const syncShown = () =>
  safely(() =>
    ((v: 'visible' | 'none') =>
      map.getLayer(LAYER) &&
      (map.getLayoutProperty(LAYER, 'visibility') ?? 'visible') !== v &&
      map.setLayoutProperty(LAYER, 'visibility', v, { validate: false }))(anyBridges() && !broken ? 'visible' : 'none'),
  );
const syncFlat = () =>
  safely(() =>
    ((hide) => hide !== flatHidden && hideFlat(hide))(
      bridgesDrawn() && !!map.getLayer(LAYER) && !!view3D() && map.getZoom() >= BRIDGE_ZOOM - (flatHidden ? 0.5 : 0),
    ),
  );
const addLayer = () =>
  safely(() => {
    if (!map.getSource('route')) return;
    const order = map.getLayersOrder(),
      before = map.getLayer(BUILDINGS_LAYER)
        ? BUILDINGS_LAYER
        : map.getLayer(XRAY_LAYER)
          ? XRAY_LAYER
          : overDraped(LAYER);
    !map.getLayer(LAYER)
      ? map.addLayer(layer, before)
      : before && order[order.indexOf(before) - 1] !== LAYER && map.moveLayer(LAYER, before);
    syncShown();
    if (flatHidden) hideFlat(true);
  });
export function startBridgeLayer() {
  drawBridgesWith(bridgesDrawn, bridgeLift);
  const soon = () => (collectLater ||= window.setTimeout(() => collect(true), 1000));
  foundCb = () => (syncShown(), map.triggerRepaint());
  for (const [ev, fn] of [
    ['idle', () => (collect(), syncShown(), syncFlat())],
    ['sourcedata', (e: { tile?: unknown }) => e.tile && soon()],
    ['move', () => (soon(), syncShown())],
    ['styledata', addLayer],
    ['moveend', syncFlat],
  ] as const)
    map.on(ev as never, fn as never);
  addLayer();
}
