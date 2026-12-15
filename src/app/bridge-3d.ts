// ---------- The base map's bridges in 3D on the tilted map (docs/map-terrain.md) ----------
// Tilted, the map drapes its bridges over the land: a viaduct lies down in the valley it crosses, and a train on it,
// drawn at its deck's height (vehicle-3d.ts), would float over an empty gorge. So from zoom 14 each bridge of the base
// map (swisstopo's `transportation` with `brunnel: bridge`: railways and roads) is drawn standing: a slab at its deck's
// height (the very deck the trains on it are drawn on: vehicle-3d.ts deckOf, from the ground at its ends), and under it,
// where it is high over the ground, piers down to the land. Drawn on the live vehicles' canvas before them, with the
// same camera, lit as they are: only the sides facing the camera, the far pieces first. The bridges are found again
// from the tiles the map has whenever new ones came (bridge-decks.ts joins the tiles' pieces into whole bridges); no
// work per frame but projecting their corners.
import type * as maplibregl from 'maplibre-gl';
import { map, transportSource } from './map.ts';
import { bridgeChains, clipToBox, type Bridge } from '../bridge-decks.ts';
import { EQUATOR_M, kxAt, M_PER_DEG, mercX, mercY, tileLat, tileLng } from '../geo.ts';
import { ROAD_CLASSES, ROAD_HALF } from '../live-lines.ts';
import { realHeights } from './bridge-heights.ts';
import { area, deckOf, face, groundAt as ground, LIGHT, PROFILE_MS, setBridges, TILTED, toScreen, view3D, type Pt3, type View3D } from './vehicle-3d.ts';
import type { Structure } from '../bridge-decks.ts';
import { archCurve, archRise, cableZ, nodesOf, towerHeight, towersOf } from '../bridge-shapes.ts';

/** From this zoom (the map's, and its tiles') bridges are drawn. */
export const BRIDGE_ZOOM = 14;
/** The deck's thickness (m); piers where it is this high (m) over the ground, about every PIER_EVERY m (none on a
 *  bridge shorter than PIER_MIN_LEN), PIER_M long; under this many pixels long on the screen, a bridge is not drawn. */
const DECK_M = 1.5, PIER_MIN_H = 4, PIER_EVERY = 20, PIER_MIN_LEN = 12, PIER_M = 2.5, MIN_PX = 4;
/** A bridge's end this close (m) to its tile's edge, with no tile the map has beyond it, is where the data stops. */
const EDGE_M = 0.5;
const widthOf = (cls: string) => (cls === 'rail' ? 5 : cls === 'transit' ? 4 : 2 * (ROAD_HALF[cls] ?? 2.5) + 1);

// ---- Finding them: on each settle, from the base map's loaded tiles of zoom 14 (each tile read once) ----

type Box = [number, number, number, number];
type Tile = NonNullable<ReturnType<typeof map.style.tileManagers[string]['getTileByID']>>;
const FILTER: maplibregl.FilterSpecification = ['all', ['in', ['get', 'brunnel'], ['literal', ['bridge', 'tunnel']]],
  ['in', ['get', 'class'], ['literal', ['rail', 'transit', ...ROAD_CLASSES]]]];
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

let bridges: Bridge[] = [], builtKeys = '';
function collect() {
  if (map.getZoom() < BRIDGE_ZOOM || !view3D()) return; // (only drawn tilted)
  const source = transportSource(), manager = source ? map.style.tileManagers[source] : null;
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
  map.triggerRepaint();
}

let later = 0;
export function startBridges() {
  map.on('idle', collect);
  // and as tiles come in, a second at most apart: following a vehicle the camera never stops, so the map never idles
  map.on('sourcedata', (e) => {
    if (later || !(e as { tile?: unknown }).tile) return;
    later = window.setTimeout(() => { later = 0; collect(); }, 1000);
  });
}
/** Whether there are bridges to draw (the vehicles' canvas is drawn for them, vehicles or not). */
export const anyBridges = () => bridges.length > 0 && map.getPitch() > TILTED && map.getZoom() >= BRIDGE_ZOOM;

// ---- Drawing them ----

const structureOf = (b: Bridge): Structure => b.structure ?? 'beam';
/** By how it is built (bridge-shapes.ts): an arch bridge's arches about PIER_EVERY m apart on piers ARCH_PIER_M long
 *  and as wide as the deck, their crowns CROWN_M under its underside, each curve in ARCH_K pieces; a truss's piers
 *  TRUSS_SPAN_M apart, its panels as long as it is high (rail 5 m, else 4 m); a cable bridge's hangers or stays about
 *  every HANGER_M, its towers a leg LEG_M square on each side of the deck. */
const ARCH_PIER_M = 4, CROWN_M = 1.5, ARCH_K = 8, TRUSS_SPAN_M = 40, HANGER_M = 10, LEG_M = 1.5;
/** An arch in Model.arches: the light of its sides (left, right) and of each piece of its underside, then its points
 *  (x, y, z) round its left side and round its right, SIDE each. */
const SIDE = ARCH_K + 7, ARCH_REC = 2 + ARCH_K + 6 * SIDE;

/** A bridge in Mercator units (0–1), made again with its deck (deckOf, every PROFILE_MS) or how it is built: its
 *  points along the deck (its own, and between its supports, so each support stands under the middle of a piece of
 *  deck: the far-first order puts it behind its deck), the deck's height (m) at each, half its width across there
 *  (mitred at a bend); its piers and its towers' legs (x, y, half their length along, half their width across, their
 *  top and their foot, m); its arches (ARCH_REC each); and its lines (a truss, cables: a count of points, then their
 *  x, y, z, two by two the ends of a line), `lw` px wide. */
interface Model {
  deck: ((s: number) => number) | null; st: Structure; x: number[]; y: number[]; z: number[]; ox: number[]; oy: number[];
  piers: number[]; legs: number[]; arches: number[]; lines: number[]; lw: number;
  /** Made while some of the ground under it had not come in: made again every PROFILE_MS until it has. */
  partial: number | null;
}
const models = new WeakMap<Bridge, Model>();
function modelOf(view: View3D, b: Bridge): Model | null {
  const deck = deckOf(view, b), st = structureOf(b), got = models.get(b), now = Math.floor(performance.now() / PROFILE_MS);
  if (got && got.deck === deck && got.st === st && (got.partial == null || got.partial === now)) return deck ? got : null;
  const m: Model = { deck, st, x: [], y: [], z: [], ox: [], oy: [], piers: [], legs: [], arches: [], lines: [], lw: 1, partial: null };
  models.set(b, m);
  if (!deck) return null;
  const groundAt = (v: View3D, ll: LngLat) => { const g = ground(v, ll); if (!(g > 0)) m.partial = now; return g; };
  const { pts, along } = b, last = pts.length - 1, len = along[last];
  const k = 1 / (EQUATOR_M * Math.cos(((pts[0][1] + pts[last][1]) / 2) * Math.PI / 180)); // Mercator units a metre
  const halfM = widthOf(b.cls) / 2, half = halfM * k;
  const X = pts.map((p) => mercX(p[0])), Y = pts.map((p) => mercY(p[1]));
  // each piece's way, and its left (as the Mercator y runs: south)
  const dir = (j: number) => { const dx = X[j + 1] - X[j], dy = Y[j + 1] - Y[j], l = Math.hypot(dx, dy) || 1; return [dx / l, dy / l]; };
  /** The piece s m along lies on, and how far along it (0–1); the point there. */
  const pieceAt = (s: number): [number, number] => {
    let q = 0;
    while (q + 1 < last && along[q + 1] < s) q++;
    return [q, along[q + 1] > along[q] ? Math.min(1, Math.max(0, (s - along[q]) / (along[q + 1] - along[q]))) : 0];
  };
  const pointAt = (s: number): LngLat => { const [q, t] = pieceAt(s); return [pts[q][0] + (pts[q + 1][0] - pts[q][0]) * t, pts[q][1] + (pts[q + 1][1] - pts[q][1]) * t]; };
  const under = (s: number) => deck(s) - DECK_M;
  const cable = st === 'suspension' || st === 'cable-stayed' ? st : null, towers = cable ? towersOf(cable, len) : [];
  const trussH = b.cls === 'rail' ? 5 : 4;
  // its supports (its ends and piers), and the points a truss's panels or a cable bridge's hangers and stays end at
  const supports = cable ? [0, len] : st === 'arch' ? nodesOf([0, len], PIER_EVERY) : st === 'truss' ? nodesOf([0, len], TRUSS_SPAN_M)
    : len >= PIER_MIN_LEN ? nodesOf([0, len], PIER_EVERY, 2) : [];
  const nodes = cable ? nodesOf([0, ...towers, len], HANGER_M) : st === 'truss' ? nodesOf(supports, trussH) : supports;
  // (its own points all kept, the middles between those only where none of them is within half a metre)
  const marks = [...along];
  for (let i = 1; i < nodes.length; i++) { const s = (nodes[i - 1] + nodes[i]) / 2; if (along.every((a) => Math.abs(a - s) >= 0.5)) marks.push(s); }
  marks.sort((p, q) => p - q);
  for (const s of marks) {
    const [j, t] = pieceAt(s), [ux, uy] = dir(j);
    let lx = -uy, ly = ux;
    // at one of its own points between two pieces: mitred (at most twice as wide, at a sharp bend)
    const v = t === 0 ? j : t === 1 ? j + 1 : -1;
    if (v > 0 && v < last) {
      const [ax, ay] = dir(v - 1), [bx, by] = dir(v), mx = -ay - by, my = ax + bx, ml = Math.hypot(mx, my);
      if (ml > 1e-9) { const c = Math.max(0.5, (mx * -ay + my * ax) / ml); lx = mx / ml / c; ly = my / ml / c; }
    }
    m.x.push(X[j] + (X[j + 1] - X[j]) * t); m.y.push(Y[j] + (Y[j + 1] - Y[j]) * t);
    m.z.push(deck(s)); m.ox.push(lx * half); m.oy.push(ly * half);
  }

  // an arch bridge: each span's arch, by its springing (null: none, on beams there), where the deck is high enough
  const foot = supports.map((s) => groundAt(view, pointAt(s))), spring: (number | null)[] = [];
  const pierHalf = (p: number) => (p > 0 && p < supports.length - 1 ? ARCH_PIER_M / 2 : 0);
  if (st === 'arch') for (let j = 0; j + 1 < supports.length; j++) {
    const s0 = supports[j], s1 = supports[j + 1], ha = pierHalf(j), hb = pierHalf(j + 1);
    const crown = Math.min(under(s0), under(s1)) - CROWN_M, mid = groundAt(view, pointAt((s0 + s1) / 2));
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
    const ll = pointAt(s), [ux, uy] = dir(pieceAt(s)[0]);
    const a = ((wall ? ARCH_PIER_M : PIER_M) / 2) * k, c = (wall ? halfM : Math.max(0.5, halfM - 0.5)) * k;
    m.piers.push(mercX(ll[0]), mercY(ll[1]), ux * a, uy * a, -uy * c, ux * c, topAt(p), foot[p]);
  }
  for (let j = 0; j < spring.length; j++) {
    const z0 = spring[j];
    if (z0 == null) continue;
    const s0 = supports[j], s1 = supports[j + 1], L = s1 - s0, ha = pierHalf(j), hb = pierHalf(j + 1);
    const A = pointAt(s0), B = pointAt(s1), ax = mercX(A[0]), ay = mercY(A[1]), bx = mercX(B[0]), by = mercY(B[1]);
    const l = Math.hypot(bx - ax, by - ay) || 1, ux = (bx - ax) / l, uy = (by - ay) / l;
    const curve = archCurve(L - ha - hb, Math.min(under(s0), under(s1)) - CROWN_M - z0, ARCH_K).reverse();
    // its side (m along, m up), round the way a box's left side runs: under the deck to its far end, down that
    // support to its top, the arch back, down to the near support's top
    const side: number[][] = [[0, under(s0)], [L, under(s1)], [L, topAt(j + 1)], [L - hb, topAt(j + 1)],
      ...curve.map(([u, z]) => [ha + u, z0 + z]), [ha, topAt(j)], [0, topAt(j)]];
    // (a span at the bridge's end springs from the hillside: its side not drawn into the land)
    if (j === 0 || j + 2 === supports.length) for (const q of side) {
      const g = groundAt(view, pointAt(s0 + q[0]));
      if (g > 0) q[1] = Math.min(under(s0 + q[0]), Math.max(q[1], g));
    }
    m.arches.push(lit(-uy, ux, 0), lit(uy, -ux, 0));
    // its underside's pieces, each lit by the way it faces (into the arch)
    for (let i = 0; i < ARCH_K; i++) {
      const du = curve[i][0] - curve[i + 1][0], dz = curve[i][1] - curve[i + 1][1], dl = Math.hypot(du, dz) || 1;
      m.arches.push(lit((ux * dz) / dl, (uy * dz) / dl, -du / dl));
    }
    for (const s of [1, -1]) for (const [u, z] of side) m.arches.push(ax + (bx - ax) * (u / L) - uy * half * s, ay + (by - ay) * (u / L) + ux * half * s, z);
  }

  // a cable bridge's towers, a leg beside the deck on each side, from the ground (or the deck's underside) up
  /** A point s m along, on the edge of the deck on its left (side 1) or right (-1), h m over the deck. */
  const edge = (s: number, side: number, h: number) => {
    const ll = pointAt(s), [ux, uy] = dir(pieceAt(s)[0]);
    return [mercX(ll[0]) - uy * half * side, mercY(ll[1]) + ux * half * side, deck(s) + h];
  };
  const line = (...ends: number[][]) => { m.lines.push(ends.length, ...ends.flat()); };
  if (cable) {
    const top = towerHeight(cable, len, towers);
    for (const t of towers) {
      const ll = pointAt(t), [ux, uy] = dir(pieceAt(t)[0]), g = groundAt(view, ll), a = (LEG_M / 2) * k;
      for (const s of [1, -1]) {
        const o = (halfM + LEG_M / 2) * k * s;
        // (in two: over and under the deck, each sorted by its own depth against the deck)
        const lx = mercX(ll[0]) - uy * o, ly = mercY(ll[1]) + ux * o;
        m.legs.push(lx, ly, ux * a, uy * a, -uy * a, ux * a, deck(t) + top + 0.5, under(t));
        if (g > 0 && g < under(t)) m.legs.push(lx, ly, ux * a, uy * a, -uy * a, ux * a, under(t), g);
      }
    }
    // a suspension bridge's main cables (a piece between each two hangers, with the first), a cable-stayed one's stays
    // from the nearest tower's top
    for (const s of [1, -1]) for (let i = 0; i < nodes.length; i++) {
      const at = nodes[i];
      if (cable === 'suspension') {
        if (i + 1 === nodes.length) break;
        const h = cableZ(at, len, towers, top), ends = [edge(at, s, h), edge(nodes[i + 1], s, cableZ(nodes[i + 1], len, towers, top))];
        if (h > 0.5 && !towers.includes(at)) ends.push(edge(at, s, 0), edge(at, s, h));
        line(...ends);
      } else if (!towers.includes(at)) {
        const t = towers.reduce((p, q) => (Math.abs(q - at) < Math.abs(p - at) ? q : p));
        line(edge(t, s, top), edge(at, s, 0));
      }
    }
  }
  // a truss on each side over the deck, span by span: a vertical at each panel's end, its top chord, a diagonal (down
  // towards the span's middle)
  if (st === 'truss') {
    m.lw = 1.5;
    for (const s of [1, -1]) for (let j = 0; j + 1 < supports.length; j++) {
      const s0 = supports[j], s1 = supports[j + 1], ns = nodes.filter((n) => n >= s0 && n <= s1);
      for (let i = 0; i + 1 < ns.length; i++) {
        const a = ns[i], c = ns[i + 1], down = a + c < s0 + s1;
        const ends = [edge(a, s, 0), edge(a, s, trussH), edge(a, s, trussH), edge(c, s, trussH), edge(a, s, down ? trussH : 0), edge(c, s, down ? 0 : trussH)];
        if (i + 2 === ns.length) ends.push(edge(c, s, 0), edge(c, s, trussH));
        line(...ends);
      }
    }
  }
  return m;
}

// A box (a piece of deck, a pier, a tower's leg) has 4 corners at each end (left foot, right foot, right top, left
// top), 0–3 at its first end, 4–7 at its other; its faces each round its outside the same way (so the ones facing the
// camera turn the same way on the screen as any face up seen from above: vehicle-3d.ts area(); a deck high on a
// valley's side can be over the camera, its underside seen), and the edges outlined of each (a deck's only along it,
// so its pieces read as one deck). An arch's sides run round the same way as a box's left and right.
const TOP = [3, 2, 6, 7], LEFT = [0, 3, 7, 4], RIGHT = [1, 5, 6, 2], END_A = [0, 1, 2, 3], END_B = [4, 7, 6, 5], BOTTOM = [0, 4, 5, 1];
const ALL = (f: number[]) => f.map((c, i) => [c, f[(i + 1) % 4]]);
const DECK_EDGES = new Map([[TOP, [[2, 6], [7, 3]]], [LEFT, [[3, 7], [0, 4]]], [RIGHT, [[2, 6], [1, 5]]], [END_A, ALL(END_A)], [END_B, ALL(END_B)], [BOTTOM, [[1, 5], [4, 0]]]]);
const PIER_EDGES = new Map([LEFT, RIGHT, END_A, END_B].map((f) => [f, ALL(f)]));
const LEG_EDGES = new Map([TOP, LEFT, RIGHT, END_A, END_B].map((f) => [f, ALL(f)]));
const FACES = [TOP, LEFT, RIGHT, END_A, END_B, BOTTOM], shown = FACES.map(() => false);
/** What a piece is: a box (DECK, PIER, LEG), an ARCH (its points in P from a, SIDE each side) or LINES (b points). */
const DECK = 0, PIER = 1, LEG = 2, ARCH = 3, LINES = 4;
const BOX_EDGES = [DECK_EDGES, PIER_EDGES, LEG_EDGES];
interface Piece { a: number; b: number; depth: number; ux: number; uy: number; capA: boolean; capB: boolean; kind: number; src: number[]; off: number; lw: number }
// (kept between frames: the screen points and pieces are reused, nothing made per frame once they are there)
const P: Pt3[] = [], pieces: Piece[] = [], order: Piece[] = [], F = [0, 0, 0, 0], ROUND: number[] = Array(SIDE).fill(0), NONE: number[] = [];
let used = 0, nPieces = 0;
// a face up (as TOP's corners: left, right at its first end, right, left at its other), for how it turns on the screen
const UP: Pt3[] = [0, 1, 2, 3].map(() => ({ x: 0, y: 0, w: 0 })), UP_IDX = [0, 1, 2, 3];

/** A box's 4 corners at one end (centre x, y and half across ox, oy in world pixels; top and foot, m) on the screen:
 *  the index of the first in P, or -1 where any is behind the camera. */
function ring(view: View3D, x: number, y: number, ox: number, oy: number, top: number, foot: number): number {
  const i = used;
  for (let c = 0; c < 4; c++) {
    const side = c === 0 || c === 3 ? 1 : -1;
    if (!toScreen(view, x + ox * side, y + oy * side, c < 2 ? foot : top, P[used] ??= { x: 0, y: 0, w: 0 })) { used = i; return -1; }
    used++;
  }
  return i;
}
/** n points (x, y in Mercator units, z m) from src[off] on the screen: the index of the first in P, or -1. */
function points(view: View3D, src: number[], off: number, n: number): number {
  const i = used;
  for (let c = 0; c < n; c++, off += 3) {
    if (!toScreen(view, src[off] * view.ws, src[off + 1] * view.ws, src[off + 2], P[used] ??= { x: 0, y: 0, w: 0 })) { used = i; return -1; }
    used++;
  }
  return i;
}
function addPiece(a: number, b: number, ux: number, uy: number, capA: boolean, capB: boolean, kind: number, src = NONE, off = 0, lw = 1) {
  const p = pieces[nPieces] ??= { a: 0, b: 0, depth: 0, ux: 0, uy: 0, capA: false, capB: false, kind: DECK, src: NONE, off: 0, lw: 1 };
  nPieces++;
  const l = Math.hypot(ux, uy) || 1;
  p.a = a; p.b = b; p.ux = ux / l; p.uy = uy / l; p.capA = capA; p.capB = capB; p.kind = kind; p.src = src; p.off = off; p.lw = lw;
  // (a deck by its top; a pier or a leg by all of it, its foot further down and away: behind the deck it stands under,
  // even where a point of the bridge splits the deck over it; an arch or lines by all their points)
  if (kind === DECK) p.depth = (P[a + 2].w + P[a + 3].w + P[b + 2].w + P[b + 3].w) / 4;
  else if (kind === PIER || kind === LEG) p.depth = (P[a].w + P[a + 1].w + P[a + 2].w + P[a + 3].w + P[b].w + P[b + 1].w + P[b + 2].w + P[b + 3].w) / 8;
  else { let s = 0; for (let i = 0; i < b; i++) s += P[a + i].w; p.depth = s / b; }
}
/** Boxes stood along a bridge (piers, legs: 8 numbers each, as Model.piers) as pieces. */
function addBoxes(view: View3D, q: number[], kind: number) {
  const ws = view.ws;
  for (let i = 0; i < q.length; i += 8) {
    const x = q[i] * ws, y = q[i + 1] * ws, ax = q[i + 2] * ws, ay = q[i + 3] * ws, cx = q[i + 4] * ws, cy = q[i + 5] * ws;
    const a = ring(view, x - ax, y - ay, cx, cy, q[i + 6], q[i + 7]), b = a < 0 ? -1 : ring(view, x + ax, y + ay, cx, cy, q[i + 6], q[i + 7]);
    if (b >= 0) addPiece(a, b, ax, ay, true, true, kind);
  }
}
/** A corner of a piece (0–7): its index in P. */
const at = (p: Piece, c: number) => (c < 4 ? p.a + c : p.b + c - 4);
const corners = (p: Piece, f: number[]) => { for (let i = 0; i < 4; i++) F[i] = at(p, f[i]); return F; };
/** A face's light (as a carriage's, vehicle-3d.ts carBody), by its outward normal (east, south, up). */
const lit = (nx: number, ny: number, nz: number) => Math.round((0.42 + 0.62 * Math.max(0, nx * LIGHT[0] + ny * LIGHT[1] + nz * LIGHT[2])) * 20) / 20;

/** An arch's faces turned to the camera: the pieces of its underside (seen through it), then its side, outlined
 *  along the arch. */
function drawArch(ctx: CanvasRenderingContext2D, p: Piece, sign: number, base: string, shade: (hex: string, f: number) => string) {
  const { a, src, off } = p;
  for (let i = 0; i < ARCH_K; i++) {
    F[0] = a + 5 + i; F[1] = a + 4 + i; F[2] = F[1] + SIDE; F[3] = F[0] + SIDE;
    if (Math.sign(area(P, F)) !== sign) continue;
    ctx.beginPath(); face(ctx, P, F);
    ctx.fillStyle = shade(base, src[off + 2 + i]);
    ctx.fill();
  }
  for (let s = 0; s < 2; s++) {
    // (the right side the other way round)
    for (let i = 0; i < SIDE; i++) ROUND[i] = s ? a + 2 * SIDE - 1 - i : a + i;
    if (Math.sign(area(P, ROUND)) !== sign) continue;
    ctx.beginPath(); face(ctx, P, ROUND);
    ctx.fillStyle = shade(base, src[off + s]);
    ctx.fill();
    ctx.beginPath();
    const c = a + s * SIDE + 4;
    ctx.moveTo(P[c].x, P[c].y);
    for (let i = 1; i <= ARCH_K; i++) ctx.lineTo(P[c + i].x, P[c + i].y);
    ctx.stroke();
  }
}

/** Draws the bridges in view, the furthest pieces first, before the vehicles (a train on a deck is drawn over it);
 *  `shade` darkens or lightens a colour (as for drawBodies). Whether any was drawn. */
export function drawBridges(ctx: CanvasRenderingContext2D, view: View3D, dark: boolean, shade: (hex: string, f: number) => string): boolean {
  if (!bridges.length || map.getZoom() < BRIDGE_ZOOM) return false;
  const bounds = map.getBounds(), W = bounds.getWest(), S = bounds.getSouth(), E = bounds.getEast(), N = bounds.getNorth();
  const ws = view.ws, A = { x: 0, y: 0, w: 0 }, B = { x: 0, y: 0, w: 0 };
  used = 0; nPieces = 0;
  for (const br of bridges) {
    const [w, s, e, n] = br.box;
    if (e < W || w > E || n < S || s > N) continue;
    const m = modelOf(view, br);
    if (!m || m.x.length < 2) continue;
    const L = m.x.length - 1;
    // (one end behind the camera: still drawn, the pieces in front of it)
    if (toScreen(view, m.x[0] * ws, m.y[0] * ws, m.z[0], A) && toScreen(view, m.x[L] * ws, m.y[L] * ws, m.z[L], B)
      && Math.hypot(B.x - A.x, B.y - A.y) < MIN_PX) continue;
    // its deck: the corners at each of its points, a piece between each two
    let prev = -1;
    for (let i = 0; i <= L; i++) {
      const r = ring(view, m.x[i] * ws, m.y[i] * ws, m.ox[i] * ws, m.oy[i] * ws, m.z[i], m.z[i] - DECK_M);
      if (prev >= 0 && r >= 0) addPiece(prev, r, m.x[i] - m.x[i - 1], m.y[i] - m.y[i - 1], i === 1, i === L, DECK);
      prev = r;
    }
    addBoxes(view, m.piers, PIER);
    addBoxes(view, m.legs, LEG);
    for (let i = 0; i < m.arches.length; i += ARCH_REC) {
      const a = points(view, m.arches, i + 2 + ARCH_K, 2 * SIDE);
      if (a >= 0) addPiece(a, 2 * SIDE, 0, 0, false, false, ARCH, m.arches, i);
    }
    for (let i = 0; i < m.lines.length; i += 1 + 3 * m.lines[i]) {
      const a = points(view, m.lines, i + 1, m.lines[i]);
      if (a >= 0) addPiece(a, m.lines[i], 0, 0, false, false, LINES, NONE, 0, m.lw);
    }
  }
  if (!nPieces) return false;
  // how a face that faces the camera turns on the screen: as one facing up, at sea level under the view, seen from
  // above (the screen's handedness is the same everywhere)
  const c = map.getCenter(), cx = mercX(c.lng) * ws, cy = mercY(c.lat) * ws;
  for (let k = 0; k < 4; k++) toScreen(view, cx + (k === 2 || k === 3 ? 1 : 0), cy + (k === 0 || k === 3 ? 1 : -1), 0, UP[k]);
  const sign = Math.sign(area(UP, UP_IDX)) || 1;
  order.length = 0;
  for (let i = 0; i < nPieces; i++) order.push(pieces[i]);
  order.sort((x, y) => y.depth - x.depth);
  const base = dark ? '#5a5f6b' : '#c9c4ba', edge = shade(base, dark ? 0.7 : 0.62);
  ctx.lineWidth = 1;
  ctx.lineJoin = 'round';
  ctx.strokeStyle = edge;
  for (const p of order) {
    if (p.kind === ARCH) { drawArch(ctx, p, sign, base, shade); continue; }
    if (p.kind === LINES) {
      // a truss's members, cables: in the outline's colour
      ctx.beginPath();
      for (let i = 0; i < p.b; i += 2) { const c = P[p.a + i], d = P[p.a + i + 1]; ctx.moveTo(c.x, c.y); ctx.lineTo(d.x, d.y); }
      ctx.lineWidth = p.lw; ctx.stroke(); ctx.lineWidth = 1;
      continue;
    }
    // its faces that face the camera, each by its light, then the outline of those
    const { ux, uy, kind } = p;
    for (let f = 0; f < FACES.length; f++) {
      const idx = FACES[f];
      shown[f] = (f === 0 ? kind !== PIER : f === 5 ? kind === DECK : f < 3 || (f === 3 ? p.capA : p.capB)) && Math.sign(area(P, corners(p, idx))) === sign;
      if (!shown[f]) continue;
      ctx.beginPath(); face(ctx, P, F);
      ctx.fillStyle = shade(base, f === 0 ? lit(0, 0, 1) : f === 1 ? lit(-uy, ux, 0) : f === 2 ? lit(uy, -ux, 0) : f === 3 ? lit(-ux, -uy, 0) : f === 4 ? lit(ux, uy, 0) : lit(0, 0, -1));
      ctx.fill();
    }
    const edges = BOX_EDGES[kind];
    ctx.beginPath();
    for (let f = 0; f < FACES.length; f++) {
      if (!shown[f]) continue;
      for (const [i, j] of edges.get(FACES[f])!) { const c = P[at(p, i)], d = P[at(p, j)]; ctx.moveTo(c.x, c.y); ctx.lineTo(d.x, d.y); }
    }
    ctx.stroke();
  }
  return true;
}
