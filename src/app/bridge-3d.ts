// Collects base-map bridges from loaded tiles and builds their 3D meshes (docs/map-terrain.md)
import type * as maplibregl from 'maplibre-gl';
import { map, transportSource } from './map.ts';
import { bridgeChains, clipToBox, widthOf, type Bridge, type Structure } from '../bridge-decks.ts';
import { kxAt, M_PER_DEG, pointAtKm, segAt, tileLat, tileLng } from '../geo.ts';
import { mercatorLngLat, mercatorMetres } from '../building-tiles.ts';
import { ROAD_CLASSES } from '../live-lines.ts';
import { realHeights } from './bridge-heights.ts';
import { BRIDGE_ZOOM, deckOf, groundAt as ground, setBridges, terrainGen, TILTED, view3D, type View3D } from './vehicle-3d.ts';
import { archCurve, archRise, cableZ, nodesOf, towerHeight, towersOf } from '../bridge-shapes.ts';
const DECK_M = 1.5, PIER_MIN_H = 4, PIER_EVERY = 20, PIER_MIN_LEN = 12, PIER_M = 2.5, EDGE_M = 0.5;
const ARCH_PIER_M = 4, CROWN_M = 1.5, ARCH_K = 8, TRUSS_SPAN_M = 40, HANGER_M = 10, LEG_M = 1.5, END_M = 8, END_TOP = 3, SINK = 6;
type Box = [number, number, number, number];
type V = number[];
type Tile = NonNullable<ReturnType<typeof map.style.tileManagers[string]['getTileByID']>>;
export const BRIDGE_CLASSES = ['rail', 'transit', ...ROAD_CLASSES];
const FILTER: maplibregl.FilterSpecification = ['all', ['in', ['get', 'brunnel'], ['literal', ['bridge', 'tunnel']]], ['in', ['get', 'class'], ['literal', BRIDGE_CLASSES]]];
const byTile = new WeakMap<Tile, { pieces: { cls: string; pts: LngLat[] }[]; ends: LngLat[] }>();
const unit = (dx: number, dy: number, l = Math.hypot(dx, dy) || 1): [number, number] => [dx / l, dy / l];
let bridges: Bridge[] = [], builtKeys = '', found = () => {}, later = 0;
function tileBridges(tile: Tile, box: Box) {
  if (byTile.has(tile)) return byTile.get(tile)!;
  const features: maplibregl.GeoJSONFeature[] = [], pieces: { cls: string; pts: LngLat[] }[] = [], ends: LngLat[] = [];
  tile.querySourceFeatures(features, { sourceLayer: 'transportation', filter: FILTER, worldCoordinateHelper: map.style.projection!.worldCoordinateHelper });
  for (const { geometry: g, properties: p } of features)
    for (const pts of (g.type === 'LineString' ? [g.coordinates] : g.type === 'MultiLineString' ? g.coordinates : []) as LngLat[][])
      if (p.brunnel === 'tunnel' && pts.length) ends.push(pts[0], pts.at(-1)!);
      else if (p.brunnel !== 'tunnel') for (const part of clipToBox(pts, box)) pieces.push({ cls: String(p.class), pts: part });
  return byTile.set(tile, { pieces, ends }).get(tile)!;
}
function collect(fromTimer = false) {
  if (fromTimer) later = 0;
  const source = map.getZoom() >= BRIDGE_ZOOM - 0.5 && view3D() ? transportSource() : null, manager = source && map.style.projection ? map.style.tileManagers[source] : null;
  if (!manager) return;
  const keys = new Set<string>(), tiles: { tile: Tile; box: Box }[] = [];
  for (const id of manager.getRenderableIds()) {
    const tile = manager.getTileByID(id), c = tile?.tileID.canonical;
    if (tile && c && c.z >= BRIDGE_ZOOM && !keys.has(c.key) && keys.add(c.key))
      tiles.push({ tile, box: [tileLng(c.x, c.z), tileLat(c.y + 1, c.z), tileLng(c.x + 1, c.z), tileLat(c.y, c.z)] });
  }
  const k = source + ' ' + [...keys].sort().join(' ');
  if (k === builtKeys) return;
  builtKeys = k;
  const got = tiles.map((t) => tileBridges(t.tile, t.box)), boxes = tiles.map((t) => t.box);
  const openAt = ([x, y]: LngLat, ex = EDGE_M / kxAt(y), ey = EDGE_M / M_PER_DEG) =>
    boxes.some(([w, s, e, n]) => x >= w - ex && x <= e + ex && y >= s - ey && y <= n + ey &&
      [[x - w, w - 2 * ex, y, ex], [x - e, e + 2 * ex, y, ex], [y - s, x, s - 2 * ey, ey], [y - n, x, n + 2 * ey, ey]]
        .some(([d, nx, ny, tol]) => Math.abs(d) <= tol && !boxes.some(([a, b, c, d2]) => nx >= a && nx <= c && ny >= b && ny <= d2)));
  realHeights((bridges = bridgeChains(got.flatMap((g) => g.pieces), got.flatMap((g) => g.ends), openAt)), boxes);
  setBridges(bridges);
  found();
}
export function startBridges(onFound: () => void) {
  const soon = () => (later ||= window.setTimeout(() => collect(true), 1000));
  found = onFound;
  for (const [ev, fn] of [['idle', () => collect()], ['sourcedata', (e: { tile?: unknown }) => e.tile && soon()], ['move', soon]] as const) map.on(ev as never, fn as never);
}
export const collected = () => bridges;
export const anyBridges = () => bridges.length > 0 && map.getPitch() > TILTED && map.getZoom() >= BRIDGE_ZOOM - 0.5;
export interface Mesh { deck: ((s: number) => number) | null; st: Structure; w: number; partial: number | null; origin: LngLat; data: Float32Array; tris: number; lines: number }
const meshes = new WeakMap<Bridge, Mesh>();
export function meshOf(view: View3D, b: Bridge, build: boolean): Mesh | null | undefined {
  const deck = deckOf(view, b), st: Structure = b.group?.structure ?? b.structure ?? 'beam';
  const w = widthOf(b.cls) + 2 * (b.widen ?? 0), got = meshes.get(b), now = terrainGen();
  if (got && got.deck === deck && got.st === st && got.w === w && (got.partial == null || got.partial === now)) return deck ? got : null;
  if (!build) return undefined;
  const origin = b.pts[0], m: Mesh = { deck, st, w, partial: null, origin, data: new Float32Array(0), tris: 0, lines: 0 };
  meshes.set(b, m);
  if (!deck) return null;
  const groundAt = (ll: LngLat, g = ground(view, ll)) => {
    if (!(g > 0)) m.partial = now;
    return g;
  };
  const { pts, along } = b, last = pts.length - 1, len = along[last], half = w / 2, XY = pts.map((p) => mercatorMetres(origin, p));
  const dir = (j: number) => unit(XY[j + 1][0] - XY[j][0], XY[j + 1][1] - XY[j][1]), dirAt = (s: number) => dir(segAt(along, s) - 1);
  const xyAt = (s: number) => pointAtKm(XY, along, s), groundS = (s: number) => groundAt(pointAtKm(pts, along, s));
  const groundOr = (s: number, z: number, g = groundS(s)) => (g > 0 ? g : z), under = (s: number) => deck(s) - DECK_M;
  const cable = st === 'suspension' || st === 'cable-stayed' ? st : null, towers = cable ? towersOf(cable, len) : [], trussH = b.cls === 'rail' ? 5 : 4;
  const supports = cable ? [0, len] : st === 'beam' && len < PIER_MIN_LEN ? [] : nodesOf([0, len], st === 'truss' ? TRUSS_SPAN_M : PIER_EVERY, st === 'beam' ? 2 : 1);
  const nodes = cable ? nodesOf([0, ...towers, len], HANGER_M) : st === 'truss' ? nodesOf(supports, trussH) : supports;
  const tri: number[] = [], lin: number[] = [], quad = (a: V, c: V, d: V, e: V) => tri.push(...a, ...c, ...d, ...a, ...d, ...e);
  const strip = (n: number, a: (i: number) => V, c: (i: number) => V) => Array.from({ length: Math.max(0, n - 1) }, (_, i) => quad(a(i), c(i), c(i + 1), a(i + 1)));
  const line = (...ends: V[]) => ends.forEach((e) => lin.push(...e));
  const rings = [...along, ...nodes.slice(1).map((n, i) => (nodes[i] + n) / 2).filter((s) => along.every((a) => Math.abs(a - s) >= 0.5))]
    .sort((p, q) => p - q).map((s) => {
      const j = segAt(along, s) - 1, [ux, uy] = dir(j), v = s === along[j] ? j : s === along[j + 1] ? j + 1 : -1;
      const [ax, ay] = v > 0 && v < last ? dir(v - 1) : [ux, uy], [bx, by] = v > 0 && v < last ? dir(v) : [ux, uy];
      const mx = -ay - by, my = ax + bx, ml = Math.hypot(mx, my), c = ml > 1e-9 ? ml * Math.max(0.5, (mx * -ay + my * ax) / ml) : 0;
      const [lx, ly] = c ? [mx / c, my / c] : [-uy, ux], [x, y] = xyAt(s), top = deck(s);
      return { x, y, ox: lx * half, oy: ly * half, top, bot: top - DECK_M, g: groundOr(s, top) };
    });
  const into = (end: typeof rings[0], [ux, uy]: [number, number], x = end.x + ux * END_M, y = end.y + uy * END_M, g = groundAt(mercatorLngLat(origin, x, y))) =>
    g > 0 ? { ...end, x, y, top: Math.min(end.top, g) - END_TOP, bot: Math.min(end.bot, g) - SINK, g } : null;
  const [d0x, d0y] = dir(0), rs = [b.solidA ? into(rings[0], [-d0x, -d0y]) : null, ...rings, b.solidB ? into(rings.at(-1)!, dir(last - 1)) : null].filter((r) => !!r);
  const sidePt = (r: typeof rings[0], s: number, z: number): V => [r.x + r.ox * s, r.y + r.oy * s, z, r.g];
  for (const z of ['top', 'bot'] as const) strip(rs.length, (i) => sidePt(rs[i], 1, rs[i][z]), (i) => sidePt(rs[i], -1, rs[i][z]));
  for (const s of [1, -1]) strip(rs.length, (i) => sidePt(rs[i], s, rs[i].bot), (i) => sidePt(rs[i], s, rs[i].top));
  for (const r of [rs[0], rs.at(-1)!]) quad(sidePt(r, 1, r.bot), sidePt(r, -1, r.bot), sidePt(r, -1, r.top), sidePt(r, 1, r.top));
  const box = (x: number, y: number, ux: number, uy: number, a: number, c: number, top: number, foot: number, g: number) => {
    const P = (i: number, j: number, z: number): V => [x + ux * a * i - uy * c * j, y + uy * a * i + ux * c * j, z, g];
    for (const [i0, j0, i1, j1] of [[-1, -1, 1, -1], [1, -1, 1, 1], [1, 1, -1, 1], [-1, 1, -1, -1]]) quad(P(i0, j0, foot), P(i1, j1, foot), P(i1, j1, top), P(i0, j0, top));
    quad(P(-1, -1, top), P(1, -1, top), P(1, 1, top), P(-1, 1, top));
  };
  const foot = supports.map(groundS), pierHalf = (p: number) => (p > 0 && p < supports.length - 1 ? ARCH_PIER_M / 2 : 0);
  const spring = st !== 'arch' ? [] : supports.slice(1).map((s1, j) => {
    const s0 = supports[j], ha = pierHalf(j), hb = pierHalf(j + 1), crown = Math.min(under(s0), under(s1)) - CROWN_M, mid = groundS((s0 + s1) / 2);
    const r = mid > 0 && foot[j] > 0 && foot[j + 1] > 0 ? archRise(s1 - s0 - ha - hb, crown - Math.max(mid, ha ? foot[j] : mid, hb ? foot[j + 1] : mid)) : null;
    return r != null && (ha || foot[j] >= crown - r - 1) && (hb || foot[j + 1] >= crown - r - 1) ? crown - r : null;
  });
  const topAt = (p: number) => (spring[p - 1] != null && spring[p] != null ? Math.max(spring[p - 1]!, spring[p]!) : under(supports[p]));
  for (let p = 1; p + 1 < supports.length; p++) {
    const s = supports[p], wall = spring[p - 1] != null || spring[p] != null, [x, y] = xyAt(s), [ux, uy] = dirAt(s);
    if (foot[p] > 0 && (wall || under(s) + DECK_M - foot[p] > PIER_MIN_H))
      box(x, y, ux, uy, (wall ? ARCH_PIER_M : PIER_M) / 2, wall ? half : Math.max(0.5, half - 0.5), topAt(p), foot[p] - SINK, foot[p]);
  }
  spring.forEach((z0, j) => {
    if (z0 == null) return;
    const s0 = supports[j], s1 = supports[j + 1], Ls = s1 - s0, ha = pierHalf(j), hb = pierHalf(j + 1), [ax, ay] = xyAt(s0), [bx, by] = xyAt(s1);
    const [ux, uy] = unit(bx - ax, by - ay), curve = archCurve(Ls - ha - hb, Math.min(under(s0), under(s1)) - CROWN_M - z0, ARCH_K).map(([u, z]) => [ha + u, z0 + z]);
    const low = [[0, topAt(j)], [ha, topAt(j)], ...curve, [Ls - hb, topAt(j + 1)], [Ls, topAt(j + 1)]], gs = low.map(([u]) => groundOr(s0 + u, under(s0 + u)));
    const at = (i: number, z: number, side: number): V => [ax + (bx - ax) * (low[i][0] / Ls) - uy * half * side, ay + (by - ay) * (low[i][0] / Ls) + ux * half * side, z, gs[i]];
    for (const side of [1, -1]) strip(low.length, (i) => at(i, low[i][1], side), (i) => at(i, under(s0 + low[i][0]), side));
    strip(curve.length, (i) => at(i + 2, low[i + 2][1], -1), (i) => at(i + 2, low[i + 2][1], 1));
  });
  const edge = (s: number, side: number, h: number, [x, y] = xyAt(s), [ux, uy] = dirAt(s), z = deck(s)): V => [x - uy * half * side, y + ux * half * side, z + h, groundOr(s, z)];
  if (cable) {
    const top = towerHeight(cable, len, towers), a = LEG_M / 2, zs = cable === 'suspension' ? nodes.map((at) => cableZ(at, len, towers, top)) : [];
    for (const t of towers) {
      const [cx, cy] = xyAt(t), [ux, uy] = dirAt(t), g = groundS(t), u = under(t);
      for (const s of [1, -1]) box(cx - uy * (half + a) * s, cy + ux * (half + a) * s, ux, uy, a, a, deck(t) + top + 0.5, g > 0 && g < u ? g - SINK : u, g > 0 ? g : u);
    }
    for (const s of [1, -1]) nodes.forEach((at, i) => {
      if (cable === 'suspension' && i + 1 < nodes.length) line(edge(at, s, zs[i]), edge(nodes[i + 1], s, zs[i + 1]));
      if (!towers.includes(at) && (cable !== 'suspension' || zs[i] > 0.5))
        line(edge(cable === 'suspension' ? at : towers.reduce((p, q) => (Math.abs(q - at) < Math.abs(p - at) ? q : p)), s, cable === 'suspension' ? zs[i] : top), edge(at, s, 0));
    });
  }
  if (st === 'truss') for (const s of [1, -1]) for (let j = 0; j + 1 < supports.length; j++) {
    const s0 = supports[j], s1 = supports[j + 1], ns = nodes.filter((n) => n >= s0 && n <= s1);
    ns.slice(1).forEach((c, i) => line(edge(ns[i], s, 0), edge(ns[i], s, trussH), edge(ns[i], s, trussH), edge(c, s, trussH),
      edge(ns[i], s, ns[i] + c < s0 + s1 ? trussH : 0), edge(c, s, ns[i] + c < s0 + s1 ? 0 : trussH)));
    if (ns.length > 1) line(edge(ns.at(-1)!, s, 0), edge(ns.at(-1)!, s, trussH));
  }
  const data = new Float32Array(tri.length + lin.length);
  data.set(tri);
  data.set(lin, tri.length);
  return Object.assign(m, { data, tris: tri.length / 4, lines: lin.length / 4 });
}
