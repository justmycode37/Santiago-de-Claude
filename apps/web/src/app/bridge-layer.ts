// WebGL2 custom layer for 3D bridges, bridge collection/meshing, and zoom-12 measured deck heights.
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
import { EQUATOR_M, M_PER_DEG, kxAt, mercX, mercY, pointAtKm, segAt, tileLat, tileLng, tilesInBox } from '../geo.ts';
import { mercatorLngLat, mercatorMetres } from '../building-tiles.ts';
import { aim, bindCut, pixelwise, twin } from './levels/cut.ts';
import { ROAD_CLASSES } from '../live-lines.ts';
import {
  archCurve,
  archRise,
  bridgeChains,
  cableZ,
  clipToBox,
  decodeBridges,
  matchReal,
  nodesOf,
  towerHeight,
  towersOf,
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
  DECK_M = 1.5,
  PIER_MIN_H = 4,
  PIER_EVERY = 20,
  PIER_MIN_LEN = 12,
  PIER_M = 2.5,
  EDGE_M = 0.5;
const ARCH_PIER_M = 4,
  CROWN_M = 1.5,
  ARCH_K = 8,
  TRUSS_SPAN_M = 40,
  HANGER_M = 10,
  LEG_M = 1.5,
  END_M = 8,
  END_TOP = 3,
  SINK = 6;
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
  lastBridges.forEach((b) => matchReal(b, list));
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
type V = number[];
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
const unit = (dx: number, dy: number, l = Math.hypot(dx, dy) || 1): [number, number] => [dx / l, dy / l];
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
  const origin = b.pts[0],
    m: Mesh = { deck, st, w, partial: null, origin, data: new Float32Array(0), tris: 0, lines: 0 };
  if ((meshes.set(b, m), !deck)) return null;
  const groundAt = (ll: LngLat, g = ground(view, ll)) => (g > 0 || (m.partial = now), g),
    { pts, along } = b,
    last = pts.length - 1,
    len = along[last],
    half = w / 2;
  const XY = pts.map((p) => mercatorMetres(origin, p)),
    dir = (j: number) => unit(XY[j + 1][0] - XY[j][0], XY[j + 1][1] - XY[j][1]);
  const dirAt = (s: number) => dir(segAt(along, s) - 1),
    xyAt = (s: number) => pointAtKm(XY, along, s),
    groundS = (s: number) => groundAt(pointAtKm(pts, along, s));
  const groundOr = (s: number, z: number, g = groundS(s)) => (g > 0 ? g : z),
    under = (s: number) => deck(s) - DECK_M;
  const cable = st === 'suspension' || st === 'cable-stayed' ? st : null,
    towers = cable ? towersOf(cable, len) : [],
    trussH = b.cls === 'rail' ? 5 : 4;
  const supports = cable
    ? [0, len]
    : st === 'beam' && len < PIER_MIN_LEN
      ? []
      : nodesOf([0, len], st === 'truss' ? TRUSS_SPAN_M : PIER_EVERY, st === 'beam' ? 2 : 1);
  const nodes = cable ? nodesOf([0, ...towers, len], HANGER_M) : st === 'truss' ? nodesOf(supports, trussH) : supports;
  const tri: number[] = [],
    lin: number[] = [],
    quad = (a: V, c: V, d: V, e: V) => tri.push(...a, ...c, ...d, ...a, ...d, ...e);
  const strip = (n: number, a: (i: number) => V, c: (i: number) => V) =>
    Array.from({ length: Math.max(0, n - 1) }, (_, i) => quad(a(i), c(i), c(i + 1), a(i + 1)));
  const line = (...ends: V[]) => ends.forEach((e) => lin.push(...e));
  const rings = [
    ...along,
    ...nodes
      .slice(1)
      .map((n, i) => (nodes[i] + n) / 2)
      .filter((s) => along.every((a) => Math.abs(a - s) >= 0.5)),
  ]
    .sort((p, q) => p - q)
    .map((s) => {
      const j = segAt(along, s) - 1,
        [ux, uy] = dir(j),
        v = s === along[j] ? j : s === along[j + 1] ? j + 1 : -1;
      const [ax, ay] = v > 0 && v < last ? dir(v - 1) : [ux, uy],
        [bx, by] = v > 0 && v < last ? dir(v) : [ux, uy];
      const mx = -ay - by,
        my = ax + bx,
        ml = Math.hypot(mx, my),
        c = ml > 1e-9 ? ml * Math.max(0.5, (mx * -ay + my * ax) / ml) : 0;
      const [lx, ly] = c ? [mx / c, my / c] : [-uy, ux],
        [x, y] = xyAt(s),
        top = deck(s);
      return { x, y, ox: lx * half, oy: ly * half, top, bot: top - DECK_M, g: groundOr(s, top) };
    });
  const into = (
    end: (typeof rings)[0],
    [ux, uy]: [number, number],
    x = end.x + ux * END_M,
    y = end.y + uy * END_M,
    g = groundAt(mercatorLngLat(origin, x, y)),
  ) => (g > 0 ? { ...end, x, y, top: Math.min(end.top, g) - END_TOP, bot: Math.min(end.bot, g) - SINK, g } : null);
  const [d0x, d0y] = dir(0),
    rs = [
      b.solidA ? into(rings[0], [-d0x, -d0y]) : null,
      ...rings,
      b.solidB ? into(rings.at(-1)!, dir(last - 1)) : null,
    ].filter((r) => !!r);
  const sidePt = (r: (typeof rings)[0], s: number, z: number): V => [r.x + r.ox * s, r.y + r.oy * s, z, r.g];
  for (const z of ['top', 'bot'] as const)
    strip(
      rs.length,
      (i) => sidePt(rs[i], 1, rs[i][z]),
      (i) => sidePt(rs[i], -1, rs[i][z]),
    );
  for (const s of [1, -1])
    strip(
      rs.length,
      (i) => sidePt(rs[i], s, rs[i].bot),
      (i) => sidePt(rs[i], s, rs[i].top),
    );
  for (const r of [rs[0], rs.at(-1)!])
    quad(sidePt(r, 1, r.bot), sidePt(r, -1, r.bot), sidePt(r, -1, r.top), sidePt(r, 1, r.top));
  const box = (
    x: number,
    y: number,
    ux: number,
    uy: number,
    a: number,
    c: number,
    top: number,
    foot: number,
    g: number,
  ) => {
    const P = (i: number, j: number, z: number): V => [x + ux * a * i - uy * c * j, y + uy * a * i + ux * c * j, z, g];
    for (const [i0, j0, i1, j1] of [
      [-1, -1, 1, -1],
      [1, -1, 1, 1],
      [1, 1, -1, 1],
      [-1, 1, -1, -1],
    ])
      quad(P(i0, j0, foot), P(i1, j1, foot), P(i1, j1, top), P(i0, j0, top));
    quad(P(-1, -1, top), P(1, -1, top), P(1, 1, top), P(-1, 1, top));
  };
  const foot = supports.map(groundS),
    pierHalf = (p: number) => (p > 0 && p < supports.length - 1 ? ARCH_PIER_M / 2 : 0);
  const spring =
    st !== 'arch'
      ? []
      : supports.slice(1).map((s1, j) => {
          const s0 = supports[j],
            ha = pierHalf(j),
            hb = pierHalf(j + 1),
            crown = Math.min(under(s0), under(s1)) - CROWN_M,
            mid = groundS((s0 + s1) / 2);
          const r =
            mid > 0 && foot[j] > 0 && foot[j + 1] > 0
              ? archRise(s1 - s0 - ha - hb, crown - Math.max(mid, ha ? foot[j] : mid, hb ? foot[j + 1] : mid))
              : null;
          return r != null && (ha || foot[j] >= crown - r - 1) && (hb || foot[j + 1] >= crown - r - 1)
            ? crown - r
            : null;
        });
  const topAt = (p: number) =>
    spring[p - 1] != null && spring[p] != null ? Math.max(spring[p - 1]!, spring[p]!) : under(supports[p]);
  for (let p = 1; p + 1 < supports.length; p++) {
    const s = supports[p],
      wall = spring[p - 1] != null || spring[p] != null,
      [x, y] = xyAt(s),
      [ux, uy] = dirAt(s);
    if (foot[p] > 0 && (wall || under(s) + DECK_M - foot[p] > PIER_MIN_H))
      box(
        x,
        y,
        ux,
        uy,
        (wall ? ARCH_PIER_M : PIER_M) / 2,
        wall ? half : Math.max(0.5, half - 0.5),
        topAt(p),
        foot[p] - SINK,
        foot[p],
      );
  }
  spring.forEach((z0, j) => {
    if (z0 == null) return;
    const s0 = supports[j],
      s1 = supports[j + 1],
      Ls = s1 - s0,
      ha = pierHalf(j),
      hb = pierHalf(j + 1),
      [ax, ay] = xyAt(s0),
      [bx, by] = xyAt(s1);
    const [ux, uy] = unit(bx - ax, by - ay),
      curve = archCurve(Ls - ha - hb, Math.min(under(s0), under(s1)) - CROWN_M - z0, ARCH_K).map(([u, z]) => [
        ha + u,
        z0 + z,
      ]);
    const low = [[0, topAt(j)], [ha, topAt(j)], ...curve, [Ls - hb, topAt(j + 1)], [Ls, topAt(j + 1)]],
      gs = low.map(([u]) => groundOr(s0 + u, under(s0 + u)));
    const at = (i: number, z: number, side: number): V => [
      ax + (bx - ax) * (low[i][0] / Ls) - uy * half * side,
      ay + (by - ay) * (low[i][0] / Ls) + ux * half * side,
      z,
      gs[i],
    ];
    for (const side of [1, -1])
      strip(
        low.length,
        (i) => at(i, low[i][1], side),
        (i) => at(i, under(s0 + low[i][0]), side),
      );
    strip(
      curve.length,
      (i) => at(i + 2, low[i + 2][1], -1),
      (i) => at(i + 2, low[i + 2][1], 1),
    );
  });
  const edge = (s: number, side: number, h: number, [x, y] = xyAt(s), [ux, uy] = dirAt(s), z = deck(s)): V => [
    x - uy * half * side,
    y + ux * half * side,
    z + h,
    groundOr(s, z),
  ];
  if (cable) {
    const top = towerHeight(cable, len, towers),
      a = LEG_M / 2,
      zs = cable === 'suspension' ? nodes.map((at) => cableZ(at, len, towers, top)) : [];
    for (const t of towers) {
      const [cx, cy] = xyAt(t),
        [ux, uy] = dirAt(t),
        g = groundS(t),
        u = under(t);
      for (const s of [1, -1])
        box(
          cx - uy * (half + a) * s,
          cy + ux * (half + a) * s,
          ux,
          uy,
          a,
          a,
          deck(t) + top + 0.5,
          g > 0 && g < u ? g - SINK : u,
          g > 0 ? g : u,
        );
    }
    for (const s of [1, -1])
      nodes.forEach((at, i) => {
        if (cable === 'suspension' && i + 1 < nodes.length) line(edge(at, s, zs[i]), edge(nodes[i + 1], s, zs[i + 1]));
        if (!towers.includes(at) && (cable !== 'suspension' || zs[i] > 0.5))
          line(
            edge(
              cable === 'suspension' ? at : towers.reduce((p, q) => (Math.abs(q - at) < Math.abs(p - at) ? q : p)),
              s,
              cable === 'suspension' ? zs[i] : top,
            ),
            edge(at, s, 0),
          );
      });
  }
  if (st === 'truss')
    for (const s of [1, -1])
      for (let j = 0; j + 1 < supports.length; j++) {
        const s0 = supports[j],
          s1 = supports[j + 1],
          ns = nodes.filter((n) => n >= s0 && n <= s1);
        ns.slice(1).forEach((c, i) =>
          line(
            edge(ns[i], s, 0),
            edge(ns[i], s, trussH),
            edge(ns[i], s, trussH),
            edge(c, s, trussH),
            edge(ns[i], s, ns[i] + c < s0 + s1 ? trussH : 0),
            edge(c, s, ns[i] + c < s0 + s1 ? 0 : trussH),
          ),
        );
        if (ns.length > 1) line(edge(ns.at(-1)!, s, 0), edge(ns.at(-1)!, s, trussH));
      }
  const data = new Float32Array(tri.length + lin.length);
  return (
    data.set(tri), data.set(lin, tri.length), Object.assign(m, { data, tris: tri.length / 4, lines: lin.length / 4 })
  );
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
