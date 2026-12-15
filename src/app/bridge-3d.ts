// ---------- The base map's bridges in 3D on the tilted map (docs/map-terrain.md) ----------
// Tilted, the map drapes its bridges over the land: a viaduct lies down in the valley it crosses, and a train on it,
// drawn at its deck's height (vehicle-3d.ts), would float over an empty gorge. So from zoom 14 each bridge of the base
// map (swisstopo's `transportation` with `brunnel: bridge`: railways and roads) is drawn standing: a slab at its deck's
// height (the very deck the trains on it are drawn on: vehicle-3d.ts deckOf, from the ground at its ends), and under it,
// where it is high over the ground, piers down to the land. Here they are found and shaped (meshOf: triangles in
// metres round each bridge); bridge-layer.ts draws them in WebGL, as the buildings are drawn. The bridges are found
// again from the tiles the map has whenever new ones came (bridge-decks.ts joins the tiles' pieces into whole bridges).
import type * as maplibregl from 'maplibre-gl';
import { baseSources, map } from './map.ts';
import { bridgeChains, clipToBox, widthOf, type Bridge } from '../bridge-decks.ts';
import { kxAt, M_PER_DEG, tileLat, tileLng } from '../geo.ts';
import { mercatorLngLat, mercatorMetres } from '../building-tiles.ts';
import { ROAD_CLASSES } from '../live-lines.ts';
import { realHeights } from './bridge-heights.ts';
import { BRIDGE_ZOOM, deckOf, groundAt as ground, setBridges, terrainGen, TILTED, view3D, type View3D } from './vehicle-3d.ts';
import type { Structure } from '../bridge-decks.ts';
import { archCurve, archRise, cableZ, nodesOf, towerHeight, towersOf } from '../bridge-shapes.ts';

/** The deck's thickness (m); piers where it is this high (m) over the ground, about every PIER_EVERY m (none on a
 *  bridge shorter than PIER_MIN_LEN), PIER_M long. */
const DECK_M = 1.5, PIER_MIN_H = 4, PIER_EVERY = 20, PIER_MIN_LEN = 12, PIER_M = 2.5;
/** A bridge's end this close (m) to its tile's edge, with no tile the map has beyond it, is where the data stops. */
const EDGE_M = 0.5;

// ---- Finding them: on each settle, from the base map's loaded tiles of zoom 14 (each tile read once) ----

type Box = [number, number, number, number];
type Tile = NonNullable<ReturnType<typeof map.style.tileManagers[string]['getTileByID']>>;
/** The classes of line drawn as bridges (bridge-layer.ts hides the flat map's own bridges of these). */
export const BRIDGE_CLASSES = ['rail', 'transit', ...ROAD_CLASSES];
const FILTER: maplibregl.FilterSpecification = ['all', ['in', ['get', 'brunnel'], ['literal', ['bridge', 'tunnel']]],
  ['in', ['get', 'class'], ['literal', BRIDGE_CLASSES]]];
const byTile = new WeakMap<Tile, { pieces: { cls: string; pts: LngLat[] }[]; ends: LngLat[] }>();
/** A tile's bridges, cut to the tile (so the pieces of neighbouring tiles meet exactly), and its tunnels' ends. */
function tileBridges(tile: Tile, box: Box) {
  let got = byTile.get(tile);
  if (got) return got;
  const features: maplibregl.GeoJSONFeature[] = [];
  tile.querySourceFeatures(features, { sourceLayer: 'transportation', filter: FILTER, worldCoordinateHelper: map.style.projection!.worldCoordinateHelper });
  got = { pieces: [], ends: [] };
  for (const f of features) {
    const g = f.geometry, cls = String(f.properties.class);
    for (const l of g.type === 'LineString' ? [g.coordinates] : g.type === 'MultiLineString' ? g.coordinates : []) {
      const pts = l as LngLat[];
      if (f.properties.brunnel === 'tunnel') { if (pts.length) got.ends.push(pts[0], pts[pts.length - 1]); }
      else for (const part of clipToBox(pts, box)) got.pieces.push({ cls, pts: part });
    }
  }
  byTile.set(tile, got);
  return got;
}

let bridges: Bridge[] = [], builtKeys = '', found = () => {};
function collect() {
  if (map.getZoom() < BRIDGE_ZOOM - 0.5 || !view3D()) return; // (only drawn tilted, rising from half a level before)
  // (swisstopo's roads and rails: baseSources() lists them first)
  const source = baseSources('transportation')[0]?.id, manager = source ? map.style.tileManagers[source] : null;
  if (!manager || !map.style.projection) return;
  const tiles: { tile: Tile; box: Box }[] = [], keys = new Set<string>();
  for (const id of manager.getRenderableIds()) {
    const tile = manager.getTileByID(id);
    if (!tile) continue;
    const { key, x, y, z } = tile.tileID.canonical;
    if (z < BRIDGE_ZOOM || keys.has(key)) continue;
    keys.add(key);
    tiles.push({ tile, box: [tileLng(x, z), tileLat(y + 1, z), tileLng(x + 1, z), tileLat(y, z)] });
  }
  // the same tiles as last time: the same bridges
  const k = source + ' ' + [...keys].sort().join(' ');
  if (k === builtKeys) return;
  builtKeys = k;
  const pieces: { cls: string; pts: LngLat[] }[] = [], ends: LngLat[] = [];
  for (const t of tiles) { const got = tileBridges(t.tile, t.box); pieces.push(...got.pieces); ends.push(...got.ends); }
  const boxes = tiles.map((t) => t.box);
  const inAny = (x: number, y: number) => boxes.some((b) => x >= b[0] && x <= b[2] && y >= b[1] && y <= b[3]);
  // on a tile's edge, with no tile the map has across it: the bridge goes on past what the map has here
  const openAt = (p: LngLat) => {
    const ex = EDGE_M / kxAt(p[1]), ey = EDGE_M / M_PER_DEG;
    return boxes.some(([w, s, e, n]) => p[0] >= w - ex && p[0] <= e + ex && p[1] >= s - ey && p[1] <= n + ey && (
      (Math.abs(p[0] - w) <= ex && !inAny(w - 2 * ex, p[1])) || (Math.abs(p[0] - e) <= ex && !inAny(e + 2 * ex, p[1]))
      || (Math.abs(p[1] - s) <= ey && !inAny(p[0], s - 2 * ey)) || (Math.abs(p[1] - n) <= ey && !inAny(p[0], n + 2 * ey))));
  };
  bridges = bridgeChains(pieces, ends, openAt);
  realHeights(bridges, boxes);
  setBridges(bridges);
  found();
}

let later = 0;
/** Finds the bridges from now on; `onFound` as they are found again. */
export function startBridges(onFound: () => void) {
  found = onFound;
  map.on('idle', collect);
  // and as tiles come in or the camera moves (tilted, zoomed in), a second at most apart: following a vehicle the
  // camera never stops, so the map never idles
  const soon = () => { if (!later) later = window.setTimeout(() => { later = 0; collect(); }, 1000); };
  map.on('sourcedata', (e) => { if (e.tile) soon(); });
  map.on('move', soon);
}
/** The bridges found (each a new object when they are found again). */
export const collected = () => bridges;
/** Whether there are bridges to draw: tilted, from half a zoom level before BRIDGE_ZOOM (they rise from there). */
export const anyBridges = () => bridges.length > 0 && map.getPitch() > TILTED && map.getZoom() >= BRIDGE_ZOOM - 0.5;

// ---- Their shapes: triangles and lines in metres round each bridge's first point (bridge-layer.ts draws them) ----

const structureOf = (b: Bridge): Structure => b.group?.structure ?? b.structure ?? 'beam';
/** By how it is built (bridge-shapes.ts): an arch bridge's arches about PIER_EVERY m apart on piers ARCH_PIER_M long
 *  and as wide as the deck, their crowns CROWN_M under its underside, each curve in ARCH_K pieces; a truss's piers
 *  TRUSS_SPAN_M apart, its panels as long as it is high (rail 5 m, else 4 m); a cable bridge's hangers or stays about
 *  every HANGER_M, its towers a leg LEG_M square on each side of the deck. */
const ARCH_PIER_M = 4, CROWN_M = 1.5, ARCH_K = 8, TRUSS_SPAN_M = 40, HANGER_M = 10, LEG_M = 1.5;
/** At an end on solid ground the deck runs on END_M m into the land, its top down to END_TOP m under the ground there
 *  and its underside to SINK m, so the land hides where it ends; the piers' and towers' feet are sunk SINK m too (as
 *  the buildings' walls), so none floats on a slope. */
const END_M = 8, END_TOP = 3, SINK = 6;

/** A bridge's shape, made again with its deck (deckOf) or how it is built: its vertices, each x, y, z (m round
 *  `origin`: east, north, up from the sea) and the ground's height under it (m: it rises from there), its triangles'
 *  first (`tris` vertices), then its lines' (`lines`: a truss, cables). */
export interface Mesh {
  deck: ((s: number) => number) | null; st: Structure; w: number;
  /** Made while some of the ground under it had not come in: made again as more of the terrain comes (terrainGen). */
  partial: number | null;
  origin: LngLat; data: Float32Array; tris: number; lines: number;
}
const meshes = new WeakMap<Bridge, Mesh>();
/** A bridge's mesh (null: no deck), made again only when its model changes; undefined if it has to be and `build` is
 *  false (left for a later frame). */
export function meshOf(view: View3D, b: Bridge, build: boolean): Mesh | null | undefined {
  const deck = deckOf(view, b), st = structureOf(b), w = widthOf(b.cls) + 2 * (b.widen ?? 0), got = meshes.get(b);
  const now = terrainGen();
  if (got && got.deck === deck && got.st === st && got.w === w && (got.partial == null || got.partial === now)) return deck ? got : null;
  if (!build) return undefined;
  const origin = b.pts[0], m: Mesh = { deck, st, w, partial: null, origin, data: new Float32Array(0), tris: 0, lines: 0 };
  meshes.set(b, m);
  if (!deck) return null;
  const groundAt = (ll: LngLat) => { const g = ground(view, ll); if (!(g > 0)) m.partial = now; return g; };
  const { pts, along } = b, last = pts.length - 1, len = along[last], half = w / 2;
  const XY = pts.map((p) => mercatorMetres(origin, p)), X = XY.map((p) => p[0]), Y = XY.map((p) => p[1]);
  // each piece's way
  const dir = (j: number): [number, number] => { const dx = X[j + 1] - X[j], dy = Y[j + 1] - Y[j], l = Math.hypot(dx, dy) || 1; return [dx / l, dy / l]; };
  /** The piece s m along lies on, and how far along it (0–1); the point there (lng, lat; and in metres). */
  const pieceAt = (s: number): [number, number] => {
    let q = 0;
    while (q + 1 < last && along[q + 1] < s) q++;
    return [q, along[q + 1] > along[q] ? Math.min(1, Math.max(0, (s - along[q]) / (along[q + 1] - along[q]))) : 0];
  };
  const pointAt = (s: number): LngLat => { const [q, t] = pieceAt(s); return [pts[q][0] + (pts[q + 1][0] - pts[q][0]) * t, pts[q][1] + (pts[q + 1][1] - pts[q][1]) * t]; };
  const xyAt = (s: number) => { const [q, t] = pieceAt(s); return [X[q] + (X[q + 1] - X[q]) * t, Y[q] + (Y[q + 1] - Y[q]) * t]; };
  /** The ground s m along, or `z` where it has not come (nothing rises there). */
  const groundOr = (s: number, z: number) => { const g = groundAt(pointAt(s)); return g > 0 ? g : z; };
  const under = (s: number) => deck(s) - DECK_M;
  const cable = st === 'suspension' || st === 'cable-stayed' ? st : null, towers = cable ? towersOf(cable, len) : [];
  const trussH = b.cls === 'rail' ? 5 : 4;
  // its supports (its ends and piers), and the points a truss's panels or a cable bridge's hangers and stays end at
  const supports = cable ? [0, len] : st === 'arch' ? nodesOf([0, len], PIER_EVERY) : st === 'truss' ? nodesOf([0, len], TRUSS_SPAN_M)
    : len >= PIER_MIN_LEN ? nodesOf([0, len], PIER_EVERY, 2) : [];
  const nodes = cable ? nodesOf([0, ...towers, len], HANGER_M) : st === 'truss' ? nodesOf(supports, trussH) : supports;

  const tri: number[] = [], lin: number[] = [];
  type V = number[]; // x, y, z, ground
  const quad = (a: V, b: V, c: V, d: V) => { tri.push(...a, ...b, ...c, ...a, ...c, ...d); };

  // the deck: its cross-section at its own points and between its supports (where they are within half a metre of
  // none of its own), mitred at a bend (at most twice as wide, at a sharp one)
  const marks = [...along];
  for (let i = 1; i < nodes.length; i++) { const s = (nodes[i - 1] + nodes[i]) / 2; if (along.every((a) => Math.abs(a - s) >= 0.5)) marks.push(s); }
  marks.sort((p, q) => p - q);
  type Mark = { x: number; y: number; ox: number; oy: number; top: number; bot: number; g: number };
  const rings: Mark[] = marks.map((s) => {
    const [j, t] = pieceAt(s), [ux, uy] = dir(j);
    let lx = -uy, ly = ux;
    const v = t === 0 ? j : t === 1 ? j + 1 : -1;
    if (v > 0 && v < last) {
      const [ax, ay] = dir(v - 1), [bx, by] = dir(v), mx = -ay - by, my = ax + bx, ml = Math.hypot(mx, my);
      if (ml > 1e-9) { const c = Math.max(0.5, (mx * -ay + my * ax) / ml); lx = mx / ml / c; ly = my / ml / c; }
    }
    const [x, y] = xyAt(s), top = deck(s);
    return { x, y, ox: lx * half, oy: ly * half, top, bot: top - DECK_M, g: groundOr(s, top) };
  });
  // at an end on solid ground, on into the land: its top and underside down under the ground END_M m further
  const into = (end: Mark, ux: number, uy: number): Mark | null => {
    const x = end.x + ux * END_M, y = end.y + uy * END_M, g = groundAt(mercatorLngLat(origin, x, y));
    return g > 0 ? { x, y, ox: end.ox, oy: end.oy, top: Math.min(end.top, g) - END_TOP, bot: Math.min(end.bot, g) - SINK, g } : null;
  };
  const first = b.solidA && into(rings[0], -dir(0)[0], -dir(0)[1]), lastM = b.solidB && into(rings[rings.length - 1], ...dir(last - 1));
  if (first) rings.unshift(first);
  if (lastM) rings.push(lastM);
  const L = (r: Mark, z: number): V => [r.x + r.ox, r.y + r.oy, z, r.g], R = (r: Mark, z: number): V => [r.x - r.ox, r.y - r.oy, z, r.g];
  for (let i = 1; i < rings.length; i++) {
    const a = rings[i - 1], c = rings[i];
    quad(L(a, a.top), R(a, a.top), R(c, c.top), L(c, c.top));
    quad(L(a, a.bot), R(a, a.bot), R(c, c.bot), L(c, c.bot));
    quad(L(a, a.bot), L(a, a.top), L(c, c.top), L(c, c.bot));
    quad(R(a, a.bot), R(a, a.top), R(c, c.top), R(c, c.bot));
  }
  for (const r of [rings[0], rings[rings.length - 1]]) quad(L(r, r.bot), R(r, r.bot), R(r, r.top), L(r, r.top));

  /** A box standing at x, y (m), half `a` m long along (ux, uy) and half `c` m across, from `foot` to `top` (m); its
   *  four sides and its top, rising from the ground `g`. */
  const box = (x: number, y: number, ux: number, uy: number, a: number, c: number, top: number, foot: number, g: number) => {
    const P = (i: number, j: number, z: number): V => [x + ux * a * i - uy * c * j, y + uy * a * i + ux * c * j, z, g];
    for (const [i0, j0, i1, j1] of [[-1, -1, 1, -1], [1, -1, 1, 1], [1, 1, -1, 1], [-1, 1, -1, -1]]) quad(P(i0, j0, foot), P(i1, j1, foot), P(i1, j1, top), P(i0, j0, top));
    quad(P(-1, -1, top), P(1, -1, top), P(1, 1, top), P(-1, 1, top));
  };

  // an arch bridge: each span's arch, by its springing (null: none, on beams there), where the deck is high enough
  const foot = supports.map((s) => groundAt(pointAt(s))), spring: (number | null)[] = [];
  const pierHalf = (p: number) => (p > 0 && p < supports.length - 1 ? ARCH_PIER_M / 2 : 0);
  if (st === 'arch') for (let j = 0; j + 1 < supports.length; j++) {
    const s0 = supports[j], s1 = supports[j + 1], ha = pierHalf(j), hb = pierHalf(j + 1);
    const crown = Math.min(under(s0), under(s1)) - CROWN_M, mid = groundAt(pointAt((s0 + s1) / 2));
    // (room down to the ground under its middle and at its piers)
    const r = mid > 0 && foot[j] > 0 && foot[j + 1] > 0
      ? archRise(s1 - s0 - ha - hb, crown - Math.max(mid, ha ? foot[j] : mid, hb ? foot[j + 1] : mid)) : null;
    // (at the bridge's end it springs from the land: not where that is under it, the arch hanging in the air)
    spring.push(r != null && (ha || foot[j] >= crown - r - 1) && (hb || foot[j + 1] >= crown - r - 1) ? crown - r : null);
  }
  /** A support's top: the higher springing of its arches when it has one on both sides (no hole under the higher one),
   *  else the deck's underside (an arch's side covers the wall's half by it up to there). */
  const topAt = (p: number) => spring[p - 1] != null && spring[p] != null ? Math.max(spring[p - 1]!, spring[p]!) : under(supports[p]);
  // the piers: by an arch a wall as wide as the deck; else where the deck is high over the ground there
  for (let p = 1; p + 1 < supports.length; p++) {
    const s = supports[p], wall = spring[p - 1] != null || spring[p] != null;
    if (!(foot[p] > 0) || (!wall && under(s) + DECK_M - foot[p] <= PIER_MIN_H)) continue;
    const [x, y] = xyAt(s), [ux, uy] = dir(pieceAt(s)[0]);
    box(x, y, ux, uy, (wall ? ARCH_PIER_M : PIER_M) / 2, wall ? half : Math.max(0.5, half - 0.5), topAt(p), foot[p] - SINK, foot[p]);
  }
  for (let j = 0; j < spring.length; j++) {
    const z0 = spring[j];
    if (z0 == null) continue;
    const s0 = supports[j], s1 = supports[j + 1], Ls = s1 - s0, ha = pierHalf(j), hb = pierHalf(j + 1);
    const [ax, ay] = xyAt(s0), [bx, by] = xyAt(s1), l = Math.hypot(bx - ax, by - ay) || 1, ux = (bx - ax) / l, uy = (by - ay) / l;
    const curve = archCurve(Ls - ha - hb, Math.min(under(s0), under(s1)) - CROWN_M - z0, ARCH_K).map(([u, z]) => [ha + u, z0 + z]);
    // its sides: under the deck on top, and below (m along, m up) down its near support to its top, the arch, up
    // its far support (the land hides what goes into it at the bridge's ends)
    const low = [[0, topAt(j)], [ha, topAt(j)], ...curve, [Ls - hb, topAt(j + 1)], [Ls, topAt(j + 1)]];
    const at = (u: number, z: number, side: number, g: number): V => [ax + (bx - ax) * (u / Ls) - uy * half * side, ay + (by - ay) * (u / Ls) + ux * half * side, z, g];
    const gs = low.map(([u]) => groundOr(s0 + u, under(s0 + u)));
    for (const side of [1, -1]) for (let i = 1; i < low.length; i++) {
      const [u0, z0b] = low[i - 1], [u1, z1b] = low[i];
      quad(at(u0, under(s0 + u0), side, gs[i - 1]), at(u1, under(s0 + u1), side, gs[i]), at(u1, z1b, side, gs[i]), at(u0, z0b, side, gs[i - 1]));
    }
    // its underside
    for (let i = 1; i < curve.length; i++) {
      const [u0, z0c] = curve[i - 1], [u1, z1c] = curve[i], g0 = gs[i + 1], g1 = gs[i + 2];
      quad(at(u0, z0c, 1, g0), at(u1, z1c, 1, g1), at(u1, z1c, -1, g1), at(u0, z0c, -1, g0));
    }
  }

  /** A point s m along, on the edge of the deck on its left (side 1) or right (-1), h m over the deck. */
  const edge = (s: number, side: number, h: number): V => {
    const [x, y] = xyAt(s), [ux, uy] = dir(pieceAt(s)[0]);
    return [x - uy * half * side, y + ux * half * side, deck(s) + h, groundOr(s, deck(s))];
  };
  const line = (...ends: V[]) => { for (const e of ends) lin.push(...e); };
  // a cable bridge's towers, a leg beside the deck on each side, from the ground (or the deck's underside) up
  if (cable) {
    const top = towerHeight(cable, len, towers);
    for (const t of towers) {
      const [cx, cy] = xyAt(t), [ux, uy] = dir(pieceAt(t)[0]), g = groundAt(pointAt(t)), a = LEG_M / 2;
      for (const s of [1, -1]) {
        const o = (half + LEG_M / 2) * s, lx = cx - uy * o, ly = cy + ux * o;
        box(lx, ly, ux, uy, a, a, deck(t) + top + 0.5, g > 0 && g < under(t) ? g - SINK : under(t), g > 0 ? g : under(t));
      }
    }
    // a suspension bridge's main cables (a piece between each two hangers, with the first), a cable-stayed one's stays
    // from the nearest tower's top
    for (const s of [1, -1]) for (let i = 0; i < nodes.length; i++) {
      const at = nodes[i];
      if (cable === 'suspension') {
        if (i + 1 === nodes.length) break;
        const h = cableZ(at, len, towers, top);
        line(edge(at, s, h), edge(nodes[i + 1], s, cableZ(nodes[i + 1], len, towers, top)));
        if (h > 0.5 && !towers.includes(at)) line(edge(at, s, 0), edge(at, s, h));
      } else if (!towers.includes(at)) {
        const t = towers.reduce((p, q) => (Math.abs(q - at) < Math.abs(p - at) ? q : p));
        line(edge(t, s, top), edge(at, s, 0));
      }
    }
  }
  // a truss on each side over the deck, span by span: a vertical at each panel's end, its top chord, a diagonal (down
  // towards the span's middle)
  if (st === 'truss') {
    for (const s of [1, -1]) for (let j = 0; j + 1 < supports.length; j++) {
      const s0 = supports[j], s1 = supports[j + 1], ns = nodes.filter((n) => n >= s0 && n <= s1);
      for (let i = 0; i + 1 < ns.length; i++) {
        const a = ns[i], c = ns[i + 1], down = a + c < s0 + s1;
        line(edge(a, s, 0), edge(a, s, trussH), edge(a, s, trussH), edge(c, s, trussH), edge(a, s, down ? trussH : 0), edge(c, s, down ? 0 : trussH));
        if (i + 2 === ns.length) line(edge(c, s, 0), edge(c, s, trussH));
      }
    }
  }
  m.data = new Float32Array(tri.length + lin.length);
  m.data.set(tri);
  m.data.set(lin, tri.length);
  m.tris = tri.length / 4;
  m.lines = lin.length / 4;
  return m;
}
