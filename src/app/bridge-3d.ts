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
import { area, deckOf, face, groundAt, LIGHT, setBridges, TILTED, toScreen, view3D, type Pt3, type View3D } from './vehicle-3d.ts';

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

/** A bridge in Mercator units (0–1), made again with its deck (deckOf, every PROFILE_MS): its points along the deck
 *  (its own, and between its piers, so each pier stands under the middle of a piece of deck: the far-first order puts
 *  it behind its deck), the deck's height (m) at each, half its width across there (mitred at a bend), and its piers
 *  (x, y, half their length along, half their width across, their top and their foot, m). */
interface Model { deck: ((s: number) => number) | null; x: number[]; y: number[]; z: number[]; ox: number[]; oy: number[]; piers: number[] }
const models = new WeakMap<Bridge, Model>();
function modelOf(view: View3D, b: Bridge): Model | null {
  const deck = deckOf(view, b);
  let m = models.get(b);
  if (m && m.deck === deck) return deck ? m : null;
  m = { deck, x: [], y: [], z: [], ox: [], oy: [], piers: [] };
  models.set(b, m);
  if (!deck) return null;
  const { pts, along } = b, last = pts.length - 1, len = along[last];
  const k = 1 / (EQUATOR_M * Math.cos(((pts[0][1] + pts[last][1]) / 2) * Math.PI / 180)); // Mercator units a metre
  const half = (widthOf(b.cls) / 2) * k;
  const X = pts.map((p) => mercX(p[0])), Y = pts.map((p) => mercY(p[1]));
  // each piece's way, and its left (as the Mercator y runs: south)
  const dir = (j: number) => { const dx = X[j + 1] - X[j], dy = Y[j + 1] - Y[j], l = Math.hypot(dx, dy) || 1; return [dx / l, dy / l]; };
  const n = len >= PIER_MIN_LEN ? Math.max(2, Math.round(len / PIER_EVERY)) : 0;
  // (its own points all kept, the piers' middles only where none of them is within half a metre)
  const marks = [...along];
  for (let j = 0; j < n; j++) { const s = ((j + 0.5) * len) / n; if (along.every((a) => Math.abs(a - s) >= 0.5)) marks.push(s); }
  marks.sort((p, q) => p - q);
  let j = 0;
  for (let i = 0; i < marks.length; i++) {
    const s = marks[i];
    while (j + 1 < last && along[j + 1] < s) j++;
    const t = along[j + 1] > along[j] ? Math.min(1, (s - along[j]) / (along[j + 1] - along[j])) : 0;
    const [ux, uy] = dir(j);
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
  // the piers, where the deck is high over the ground there
  for (let p = 1; p < n; p++) {
    const s = (p * len) / n;
    let q = 0;
    while (q + 1 < last && along[q + 1] < s) q++;
    const t = along[q + 1] > along[q] ? (s - along[q]) / (along[q + 1] - along[q]) : 0;
    const ll: LngLat = [pts[q][0] + (pts[q + 1][0] - pts[q][0]) * t, pts[q][1] + (pts[q + 1][1] - pts[q][1]) * t];
    const top = deck(s) - DECK_M, foot = groundAt(view, ll);
    if (!(foot > 0) || top + DECK_M - foot <= PIER_MIN_H) continue;
    const [ux, uy] = dir(q), a = (PIER_M / 2) * k, c = Math.max(0.5, widthOf(b.cls) / 2 - 0.5) * k;
    m.piers.push(mercX(ll[0]), mercY(ll[1]), ux * a, uy * a, -uy * c, ux * c, top, foot);
  }
  return m;
}

// A piece (of deck, or a pier) is a box: 4 corners at each end (left foot, right foot, right top, left top), 0–3 at its
// first end, 4–7 at its other; its faces each round its outside the same way (so the ones facing the camera turn the
// same way on the screen as any face up seen from above: vehicle-3d.ts area(); a deck high on a valley's side can be
// over the camera, its underside seen), and the edges outlined of each (a deck's only along it, so its pieces read as
// one deck).
const TOP = [3, 2, 6, 7], LEFT = [0, 3, 7, 4], RIGHT = [1, 5, 6, 2], END_A = [0, 1, 2, 3], END_B = [4, 7, 6, 5], BOTTOM = [0, 4, 5, 1];
const ALL = (f: number[]) => f.map((c, i) => [c, f[(i + 1) % 4]]);
const DECK_EDGES = new Map([[TOP, [[2, 6], [7, 3]]], [LEFT, [[3, 7], [0, 4]]], [RIGHT, [[2, 6], [1, 5]]], [END_A, ALL(END_A)], [END_B, ALL(END_B)], [BOTTOM, [[1, 5], [4, 0]]]]);
const PIER_EDGES = new Map([LEFT, RIGHT, END_A, END_B].map((f) => [f, ALL(f)]));
const FACES = [TOP, LEFT, RIGHT, END_A, END_B, BOTTOM], shown = FACES.map(() => false);
interface Piece { a: number; b: number; depth: number; ux: number; uy: number; capA: boolean; capB: boolean; pier: boolean }
// (kept between frames: the screen points and pieces are reused, nothing made per frame once they are there)
const P: Pt3[] = [], pieces: Piece[] = [], order: Piece[] = [], F = [0, 0, 0, 0];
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
function addPiece(a: number, b: number, ux: number, uy: number, capA: boolean, capB: boolean, pier: boolean) {
  const p = pieces[nPieces] ??= { a: 0, b: 0, depth: 0, ux: 0, uy: 0, capA: false, capB: false, pier: false };
  nPieces++;
  const l = Math.hypot(ux, uy) || 1;
  p.a = a; p.b = b; p.ux = ux / l; p.uy = uy / l; p.capA = capA; p.capB = capB; p.pier = pier;
  // (a deck by its top; a pier by all of it, its foot further down and away: behind the deck it stands under, even
  // where a point of the bridge splits the deck over it)
  p.depth = pier ? (P[a].w + P[a + 1].w + P[a + 2].w + P[a + 3].w + P[b].w + P[b + 1].w + P[b + 2].w + P[b + 3].w) / 8
    : (P[a + 2].w + P[a + 3].w + P[b + 2].w + P[b + 3].w) / 4;
}
/** A corner of a piece (0–7): its index in P. */
const at = (p: Piece, c: number) => (c < 4 ? p.a + c : p.b + c - 4);
const corners = (p: Piece, f: number[]) => { for (let i = 0; i < 4; i++) F[i] = at(p, f[i]); return F; };
/** A face's light (as a carriage's, vehicle-3d.ts carBody), by its outward normal (east, south, up). */
const lit = (nx: number, ny: number, nz: number) => Math.round((0.42 + 0.62 * Math.max(0, nx * LIGHT[0] + ny * LIGHT[1] + nz * LIGHT[2])) * 20) / 20;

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
      if (prev >= 0 && r >= 0) addPiece(prev, r, m.x[i] - m.x[i - 1], m.y[i] - m.y[i - 1], i === 1, i === L, false);
      prev = r;
    }
    const q = m.piers;
    for (let i = 0; i < q.length; i += 8) {
      const x = q[i] * ws, y = q[i + 1] * ws, ax = q[i + 2] * ws, ay = q[i + 3] * ws, cx = q[i + 4] * ws, cy = q[i + 5] * ws;
      const a = ring(view, x - ax, y - ay, cx, cy, q[i + 6], q[i + 7]), b = a < 0 ? -1 : ring(view, x + ax, y + ay, cx, cy, q[i + 6], q[i + 7]);
      if (b >= 0) addPiece(a, b, ax, ay, true, true, true);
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
    // its faces that face the camera, each by its light, then the outline of those
    const { ux, uy } = p;
    for (let f = 0; f < FACES.length; f++) {
      const idx = FACES[f];
      shown[f] = (f === 0 || f === 5 ? !p.pier : f < 3 || (f === 3 ? p.capA : p.capB)) && Math.sign(area(P, corners(p, idx))) === sign;
      if (!shown[f]) continue;
      ctx.beginPath(); face(ctx, P, F);
      ctx.fillStyle = shade(base, f === 0 ? lit(0, 0, 1) : f === 1 ? lit(-uy, ux, 0) : f === 2 ? lit(uy, -ux, 0) : f === 3 ? lit(-ux, -uy, 0) : f === 4 ? lit(ux, uy, 0) : lit(0, 0, -1));
      ctx.fill();
    }
    const edges = p.pier ? PIER_EDGES : DECK_EDGES;
    ctx.beginPath();
    for (let f = 0; f < FACES.length; f++) {
      if (!shown[f]) continue;
      for (const [i, j] of edges.get(FACES[f])!) { const c = P[at(p, i)], d = P[at(p, j)]; ctx.moveTo(c.x, c.y); ctx.lineTo(d.x, d.y); }
    }
    ctx.stroke();
  }
  return true;
}
