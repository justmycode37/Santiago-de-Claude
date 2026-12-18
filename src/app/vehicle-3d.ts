// ---------- The live vehicles in 3D on the tilted map (docs/map-terrain.md) ----------
// Flat, live-vehicles.ts draws each vehicle as seen from above. Tilted, each carriage is a body standing on the land,
// shaped as it is built (carBody: rounded, with a nose at a cab), as long, wide and high as the vehicle, its floor at
// the ground's height at its back and at its front (so it
// leans with a slope, and a train goes up a hill as the land does), or in a tunnel at the tunnel's depth
// (tunnel-depth.ts), seen through the ground: paler, its edges dashed; on a bridge at the deck's height. Drawn on the same canvas as the flat ones, in
// every frame, with the map's camera of that frame: MapLibre's own matrix from a point (its Mercator x, y and its
// height in metres) to the screen, the one map.project() uses, so they stand exactly where the map draws the land,
// and nothing makes the map draw again. Only the sides that face the camera are drawn, the far carriages first.
import * as maplibregl from 'maplibre-gl';
import { map } from './map.ts';
import { bridgeProfile, tunnelProfile, tunnelSpot, type TunnelSpot } from '../tunnel-depth.ts';
import { EQUATOR_M, mercX, mercY, pointAtKm } from '../geo.ts';
import { deckFloor, groupBridges, interp, memberDeck, nearestBridge, sameNumbers, type Bridge } from '../bridge-decks.ts';
import { EXAGGERATION } from './terrain.ts';

/** From this tilt (degrees) vehicles are drawn in 3D (as the walk is, xray.ts). */
export const TILTED = 3;
/** From this zoom (the map's, and its tiles') the bridges stand in 3D (bridge-3d.ts). */
export const BRIDGE_ZOOM = 14;

/** The camera of a frame: MapLibre's matrix from world pixels and a height (m) to screen pixels, the world's size,
 *  and the zoom its terrain is sampled at. */
export interface View3D { m: ArrayLike<number>; ws: number; tileZoom: number }
type Camera = { pixelMatrix3D?: ArrayLike<number>; worldSize?: number; tileZoom?: number };

/** The camera of this frame, when the map is tilted with its terrain on; else null (drawn flat). */
export function view3D(): View3D | null {
  if (map.getPitch() <= TILTED || !map.terrain) return null;
  const pc = (map as unknown as { _camera?: { projectedCamera?: Camera } })._camera?.projectedCamera;
  if (!pc || !pc.pixelMatrix3D || !pc.worldSize) return null;
  return { m: pc.pixelMatrix3D, ws: pc.worldSize, tileZoom: pc.tileZoom ?? Math.floor(map.getZoom()) };
}

const LL = new maplibregl.LngLat(0, 0);
/** The ground's height (m, as the map draws it, with its exaggeration) at a point: 0 where it has no terrain yet,
 *  as the map draws it there too. */
export function groundAt(view: View3D, p: LngLat): number {
  const t = map.terrain;
  if (!t) return 0;
  LL.lng = p[0]; LL.lat = p[1];
  return t.getElevationForLngLat(LL, view.tileZoom);
}
/** Counts the terrain's tiles as they come in: what was made from the ground where it had not come is made again. */
let terrainTiles = 0;
export const terrainGen = () => terrainTiles;

/** A tunnel's heights along a run of a way's points (tunnel-depth.ts), with a sample of the ground every SAMPLE_M, or
 *  a bridge's deck from the ground at its ends: made again every PROFILE_MS (the terrain the map has changes), kept per
 *  way and run meanwhile. */
const SAMPLE_M = 100;
const PROFILE_MS = 2000;
type Height = (s: number, zs: number | null) => number | null;
/** A profile, made at `at` (PROFILE_MS) from the bridges of `gen`, drawn or not (`drawn`); `lifts`: how far the bridges its
 *  tunnel's mouths are at had risen (made again when that changes: the mouth rises with its bridge). */
type Profile = { at: number; gen: number; drawn: boolean; lifts: { b: Bridge; l: number }[]; height: Height };
const profiles = new WeakMap<object, Map<string, Profile>>();
function profileOf(view: View3D, spot: TunnelSpot): Height {
  let runs = profiles.get(spot.pts);
  if (!runs) profiles.set(spot.pts, runs = new Map());
  const key = (spot.bridge ? 'b' : 't') + spot.from + ':' + spot.to, now = Math.floor(performance.now() / PROFILE_MS);
  let p = runs.get(key);
  // (all made again in the same PROFILE_MS: a tunnel's mouth and the bridge's deck it starts at agree)
  // (and when the bridges change: a tunnel's mouth is at the drawn deck's height)
  if (!p || p.at !== now || p.gen !== bridgeGen || p.drawn !== drawing.on() || p.lifts.some((x) => drawing.lift(x.b) !== x.l)) {
    const { pts, cum, level, from, to, mouthA, mouthB } = spot;
    if (spot.bridge) {
      const deck = bridgeProfile((cum[to] - cum[from]) * 1000, mouthA ? groundAt(view, pts[from]) : null, mouthB ? groundAt(view, pts[to]) : null,
        mouthA && level[from] === 0, mouthB && level[to] === 0);
      p = { at: now, gen: bridgeGen, drawn: drawing.on(), lifts: [], height: deck ? (s) => deck(s) : () => null };
      runs.set(key, p);
      return p.height;
    }
    const along: number[] = [], ground: (number | null)[] = [];
    const add = (q: LngLat, s: number) => { along.push(s); const z = groundAt(view, q); ground.push(z > 0 ? z : null); };
    const k0 = spot.cum[spot.from];
    let last = -Infinity;
    for (let i = spot.from; i <= spot.to; i++) {
      const s = (spot.cum[i] - k0) * 1000;
      if (i > spot.from) {
        const a = spot.pts[i - 1], b = spot.pts[i], s0 = (spot.cum[i - 1] - k0) * 1000, n = Math.min(200, Math.floor((s - s0) / SAMPLE_M));
        for (let j = 1; j < n; j++) add([a[0] + (b[0] - a[0]) * j / n, a[1] + (b[1] - a[1]) * j / n], s0 + (s - s0) * j / n);
      }
      // the ends, and a point every SAMPLE_M between
      if (i === spot.from || i === spot.to || s - last >= SAMPLE_M) { add(spot.pts[i], s); last = s; }
    }
    // a mouth at a bridge: at its deck's height there (the drawn bridge's, else the same deck the train on the bridge
    // is drawn on)
    const lifts: Profile['lifts'] = [];
    const deckAt = (i: number) => {
      const drawn = drawnDeck(view, pts[i], pts[Math.max(0, i - 1)], pts[Math.min(pts.length - 1, i + 1)], !!spot.road, groundAt(view, pts[i]), lifts);
      if (drawn != null) return drawn;
      const b = tunnelSpot(pts, cum, level, cum[i], i);
      return b && b.bridge ? profileOf(view, b)((cum[i] - cum[b.from]) * 1000, null) : null;
    };
    p = { at: now, gen: bridgeGen, drawn: drawing.on(), lifts, height: tunnelProfile(along, ground, mouthA, mouthB, mouthA && level[from] === 2 ? deckAt(from) : null,
      mouthB && level[to] === 2 ? deckAt(to) : null) };
    runs.set(key, p);
  }
  return p.height;
}

/** The base map's bridges, whole (bridge-3d.ts collects them, bridge-layer.ts draws them): the one deck height a train on a bridge, a
 *  tunnel's mouth at a bridge and the drawn bridge all share. */
let railBridges: Bridge[] = [], roadBridges: Bridge[] = [], bridgeGen = 0;
const RAIL = new Set(['rail', 'transit']);
/** Whether the bridges are drawn, and how far one has risen (0–1): bridge-layer.ts tells, once it is loaded with the
 *  tilted map's extras (xray.ts); till then none is. */
let drawing = { on: () => false, lift: (_b: Bridge) => 0 };
export function drawBridgesWith(on: () => boolean, lift: (b: Bridge) => number) {
  drawing = { on, lift };
  map.on('sourcedata', (e) => { if (e.tile && e.source?.type === 'raster-dem') terrainTiles++; });
}
/** The bridges (again when their real heights come in: what was made from their decks is made again), grouped into
 *  the structures they are (groupBridges: side by side on one deck, as high). */
export function setBridges(b: Bridge[]) {
  groupBridges(b);
  railBridges = b.filter((x) => RAIL.has(x.cls));
  roadBridges = b.filter((x) => !RAIL.has(x.cls));
  bridgeGen++;
}
const decks = new WeakMap<Bridge, {
  zA: number; zB: number; real: Float64Array | null | undefined; deck: ((s: number) => number) | null;
  floor: (s: number) => number; at: Float64Array; ground: Float64Array; full: boolean; gen: number; tileZoom: number;
}>();
/** A deck is never drawn under the drawn ground along it (CLEAR m over it at least, the ground looked up every
 *  FLOOR_STEP m): the terrain smooths a quay's wall into a slope reaching out into the river, and a deck at its real
 *  height would sink into that slope short of the shore (the Reuss in Lucerne). */
const CLEAR = 0.5, FLOOR_STEP = 5;
/** Where along a bridge its floor is sampled (m), and the ground there. */
function floorAt(b: Bridge) {
  const len = b.along[b.along.length - 1], k = Math.max(1, Math.ceil(len / FLOOR_STEP));
  return Float64Array.from({ length: k + 1 }, (_, i) => (len * i) / k);
}
const floorGround = (view: View3D, b: Bridge, at: Float64Array) => Float64Array.from(at, (s) => groundAt(view, pointAtKm(b.pts, b.along, s)));
/** Whether the ground at each of `at` is its drawn tile's own (not a coarser tile's in its place till that comes). */
const ownGround = (b: Bridge, at: Float64Array) => at.every((s) => {
  const p = pointAtKm(b.pts, b.along, s);
  LL.lng = p[0]; LL.lat = p[1];
  return map.terrain?.getDrawnElevationForLngLat(LL, true) !== undefined;
});
/** A bridge's real heights (m, about over the sea) as drawn: exaggerated as the terrain, and moved to it by the
 *  difference at its solid ends (any difference between the two models' heights cancels). */
const realOffset = (b: Bridge, z: number, i: number) => z - EXAGGERATION * b.real![i];
/** A drawn bridge's deck height (m) along it; grouped (Bridge.group), the spine's where it runs along the spine
 *  (memberDeck). Its own: its real heights (bridges/) where known, anchored to the ground at its
 *  solid ends (realOffset), the shift fading to none towards an end that is not (a tunnel's mouth, where the data
 *  stops: the real heights are over the sea as the land's are; the land at a quay's wall may lie metres under the
 *  deck, and that shift carried on would sink the bridge into the river); else from the ground
 *  at its ends (bridgeProfile). Never under the drawn ground along it (floorOf). The same as long as the ground there is (two lookups a call: the terrain coming in
 *  shows in the next frame, not PROFILE_MS later). */
export function deckOf(view: View3D, b: Bridge): ((s: number) => number) | null {
  const own = ownDeck(view, b), g = b.group, spineS = b.spineS;
  if (!own || !g || g.spine === b || !spineS) return own;
  // one of a group: the spine's deck where it runs along the spine (made again when either changes)
  const spine = ownDeck(view, g.spine);
  if (!spine) return own;
  let m = memberDecks.get(b);
  // (grouped again as heights come in: the same points along the spine keep what was made)
  if (!m || m.own !== own || m.spine !== spine || !sameNumbers(m.spineS, spineS)) {
    const deck = memberDeck(b.along, spineS, own, spine), floor = decks.get(b)!.floor;
    memberDecks.set(b, m = { own, spine, spineS, deck: (s) => Math.max(deck(s), floor(s)) });
  }
  return m.deck;
}
const memberDecks = new WeakMap<Bridge, { own: (s: number) => number; spine: (s: number) => number; spineS: Float64Array; deck: (s: number) => number }>();
function ownDeck(view: View3D, b: Bridge): ((s: number) => number) | null {
  const n = b.pts.length - 1, zA = groundAt(view, b.pts[0]), zB = groundAt(view, b.pts[n]), real = b.real;
  const okA = b.solidA && zA > 0, okB = b.solidB && zB > 0;
  let d = decks.get(b), ground: Float64Array | undefined, full = false;
  const at = d?.at ?? floorAt(b);
  if (d && d.zA === zA && d.zB === zB && d.real === real) {
    // the ground along it looked up again as terrain comes in where some had not, or at another zoom: the deck made
    // again only if it changed
    if (d.tileZoom === view.tileZoom && (d.gen === terrainTiles || d.full)) return d.deck;
    ground = floorGround(view, b, at);
    full = ground.every((g) => g > 0) && ownGround(b, at);
    d.gen = terrainTiles; d.tileZoom = view.tileZoom; d.full = full;
    if (sameNumbers(ground, d.ground)) return d.deck;
  }
  let base: ((s: number) => number) | null;
  if (real) {
    const { along } = b, len = along[n], oA = okA ? realOffset(b, zA, 0) : 0, oB = okB ? realOffset(b, zB, n) : 0;
    base = (s) => EXAGGERATION * interp(along, real, s) + oA + (oB - oA) * (len > 0 ? Math.min(1, Math.max(0, s / len)) : 0);
  } else base = bridgeProfile(b.along[n], zA, zB, b.solidA, b.solidB);
  if (!ground) { ground = floorGround(view, b, at); full = ground.every((g) => g > 0) && ownGround(b, at); }
  const floor = deckFloor(at, ground, CLEAR), deck = base && ((s: number) => Math.max(base(s), floor(s)));
  decks.set(b, d = { zA, zB, real, deck, floor, at, ground, full, gen: terrainTiles, tileZoom: view.tileZoom });
  return d.deck;
}
/** The deck's height (m) of the drawn bridge at p, on a way running from a to b there (a road's, or a railway's); null
 *  where none is drawn. As high as the bridge has risen from the ground at p (bridge-layer.ts bridgeLift; kept in
 *  `lifts`, if given). */
function drawnDeck(view: View3D, p: LngLat, a: LngLat, b: LngLat, road: boolean, ground: number, lifts?: Profile['lifts']): number | null {
  if (!drawing.on()) return null; // (none drawn: the way's own deck, not the ground under a bridge not there)
  const list = road ? roadBridges : railBridges, hit = list.length ? nearestBridge(list, p, a, b) : null;
  const deck = hit && deckOf(view, hit.bridge);
  if (!deck) return null;
  const z = deck(hit.s);
  if (!(ground > 0)) return z;
  const l = drawing.lift(hit.bridge);
  lifts?.push({ b: hit.bridge, l });
  return ground + (z - ground) * l;
}

/** The height (m) of a point of a vehicle's way: the ground's, or in a tunnel the tunnel's, on a bridge the deck's
 *  (the drawn bridge's where there is one; tunnel-depth.ts). */
export function wayHeight(view: View3D, p: LngLat, spot: TunnelSpot | null | undefined): number {
  const ground = groundAt(view, p);
  if (!spot) return ground;
  if (spot.bridge) {
    // the way's direction here: its piece around the point
    const { pts, cum, km } = spot;
    let i = spot.from;
    while (i + 1 < spot.to && cum[i + 1] < km) i++;
    const z = drawnDeck(view, p, pts[i], pts[i + 1], !!spot.road, ground);
    if (z != null) return z;
  }
  return profileOf(view, spot)((spot.km - spot.cum[spot.from]) * 1000, ground) ?? ground;
}

/** A point on the screen and its depth (the camera's w: larger is further). */
export interface Pt3 { x: number; y: number; w: number }
function toScreen(view: View3D, x: number, y: number, z: number, out: Pt3): boolean {
  const m = view.m;
  const w = m[3] * x + m[7] * y + m[11] * z + m[15];
  if (!(w > 1e-6)) return false; // behind the camera (or at it): not drawn
  out.x = (m[0] * x + m[4] * y + m[8] * z + m[12]) / w;
  out.y = (m[1] * x + m[5] * y + m[9] * z + m[13]) / w;
  out.w = w;
  return true;
}
/** A point (with its height, m) on the screen; null behind the camera. */
export function project3D(view: View3D, p: LngLat, z: number): Pt3 | null {
  const out = { x: 0, y: 0, w: 0 };
  return toScreen(view, mercX(p[0]) * view.ws, mercY(p[1]) * view.ws, z, out) ? out : null;
}

// ---- A carriage's body. Not a box: as a train, a tram or a bus is built, a rounded cross-section (the sides drawn in a
//      little towards the roof, rounded into it, a band of windows along them) carried along its length; at a cab a nose,
//      narrower and lower at its tip, so its windscreen is raked back (a train's long and streamlined, a tram's short, a
//      bus's nearly upright). Lit by where each part of it faces (the light from the north-west, above), outlined only
//      round its shape, not along its panels. Far off a coarser cross-section, and a few pixels long a single shape. ----

/** A cab's nose: how long (m), how wide its tip is (a share of the body) and how high its top (a share of what lies
 *  over the window sill). */
export interface Nose { len: number; tipW: number; tipTop: number }
/** How a carriage looks: its colour, the darker edge, the glass, and its noses (null: a plain end, coupled to the
 *  next carriage). */
export interface CarLook { fill: string; edge: string; glass: string; front: Nose | null; back: Nose | null }

// The cross-sections, around from the bottom of its right side, over the roof, to the bottom of its left: across (a
// share of the width, + to the left), up (a share of the height). WINDOWS: the pieces that are the window band
const SILL = 0.45;
const FINE_SECTION: [number, number][] = [[-0.46, 0], [-0.5, 0.12], [-0.5, SILL], [-0.47, 0.8], [-0.41, 0.91], [-0.27, 0.98], [0, 1],
  [0.27, 0.98], [0.41, 0.91], [0.47, 0.8], [0.5, SILL], [0.5, 0.12], [0.46, 0]];
const FINE_WINDOWS = [2, 9];
const COARSE_SECTION: [number, number][] = [[-0.47, 0], [-0.5, SILL], [-0.46, 0.84], [-0.28, 0.99], [0.28, 0.99], [0.46, 0.84], [0.5, SILL], [0.47, 0]];
const COARSE_WINDOWS = [1, 5];
// a few pixels long: its outline is all that shows
const TINY_SECTION: [number, number][] = [[-0.5, 0], [-0.5, 0.8], [0, 1], [0.5, 0.8], [0.5, 0]];

/** A body's shape for one cross-section and its two ends: its rings (where along it, from which end, how wide and how
 *  high), its faces (corner indices, ring × section point, each round its outside), each face's normal (along,
 *  across, up: in units of its length, width and height), whether it is glass, its edges, and which face is on top. */
interface Shape {
  section: [number, number][];
  rings: { front: boolean; off: number; w: number; top: number }[];
  faces: { idx: number[]; n: [number, number, number]; glass: boolean; edges: number[] }[];
  edges: [number, number][];
  top: number;
}
const shapes = new Map<string, Shape>();
function shapeOf(detail: 0 | 1 | 2, back: Nose | null, front: Nose | null): Shape {
  const key = `${detail}|${back ? [back.len, back.tipW, back.tipTop] : ''}|${front ? [front.len, front.tipW, front.tipTop] : ''}`;
  let shape = shapes.get(key);
  if (shape) return shape;
  const section = detail === 2 ? FINE_SECTION : detail === 1 ? COARSE_SECTION : TINY_SECTION;
  const windows = detail === 2 ? FINE_WINDOWS : detail === 1 ? COARSE_WINDOWS : [], S = section.length;
  const rings: Shape['rings'] = [];
  if (back) rings.push({ front: false, off: 0, w: back.tipW, top: back.tipTop }, { front: false, off: back.len, w: 1, top: 1 });
  else rings.push({ front: false, off: 0, w: 1, top: 1 });
  if (front) rings.push({ front: true, off: front.len, w: 1, top: 1 }, { front: true, off: 0, w: front.tipW, top: front.tipTop });
  else rings.push({ front: true, off: 0, w: 1, top: 1 });
  // where its points are on a body 20 m long, in its own units (along m, across and up as shares): only to know which
  // way round each face goes and where it faces
  const local = (r: number, i: number): [number, number, number] => {
    const g = rings[r], [y, h] = section[i];
    return [g.front ? 20 - g.off : g.off, y * g.w, h <= SILL ? h : SILL + (h - SILL) * g.top];
  };
  const faces: Shape['faces'] = [];
  const add = (corners: [number, number][], glass: boolean) => {
    const pts = corners.map(([r, i]) => local(r, i));
    // its normal (Newell), and outwards: away from the body's axis
    let nx = 0, ny = 0, nz = 0, cx = 0, cy = 0, cz = 0;
    for (let k = 0; k < pts.length; k++) {
      const [ax, ay, az] = pts[k], [bx, by, bz] = pts[(k + 1) % pts.length];
      nx += (ay - by) * (az + bz); ny += (az - bz) * (ax + bx); nz += (ax - bx) * (ay + by);
      cx += ax / pts.length; cy += ay / pts.length; cz += az / pts.length;
    }
    let idx = corners.map(([r, i]) => r * S + i);
    const caps = corners.length > 4;
    const out = caps ? (cx - 10) * nx : cy * ny + (cz - 0.5) * nz;
    if (out < 0) { idx = idx.reverse(); nx = -nx; ny = -ny; nz = -nz; }
    const len = Math.hypot(nx, ny, nz) || 1;
    faces.push({ idx, n: [nx / len, ny / len, nz / len], glass, edges: [] });
  };
  for (let r = 0; r + 1 < rings.length; r++) {
    for (let i = 0; i + 1 < S; i++) add([[r, i], [r, i + 1], [r + 1, i + 1], [r + 1, i]], windows.includes(i));
  }
  add(section.map((_, i) => [0, i] as [number, number]), false);
  add(section.map((_, i) => [rings.length - 1, i] as [number, number]), false);
  // its edges, each once, for the outline round what shows
  const edges: [number, number][] = [], edgeAt = new Map<number, number>();
  for (const f of faces) {
    for (let k = 0; k < f.idx.length; k++) {
      const a = f.idx[k], b = f.idx[(k + 1) % f.idx.length], key = Math.min(a, b) * 4096 + Math.max(a, b);
      let e = edgeAt.get(key);
      if (e === undefined) { e = edges.length; edges.push([a, b]); edgeAt.set(key, e); }
      f.edges.push(e);
    }
  }
  // the face on top, in the middle of its length (always seen from above): it tells which way round faces show
  const mid = Math.floor((rings.length - 1) / 2) * (S - 1), topEdge = Math.floor((S - 1) / 2);
  shape = { section, rings, faces, edges, top: mid + topEdge };
  shapes.set(key, shape);
  return shape;
}

/** A carriage on the screen: its points (by its shape's rings and cross-section), how far it is (its middle's depth),
 *  each face's light (a share: shade()), and how it is drawn (0 one shape, 1 coarse, 2 fine). */
export interface Body { c: Pt3[]; depth: number; under: boolean; shape: Shape; light: Float32Array; detail: 0 | 1 | 2 }
/** On the screen, shorter than this (px) a carriage is drawn as one shape, shorter than COARSE with fewer sides. */
const SMALL = 10, COARSE = 40;
/** Where the light comes from (east, south as the world's pixels run, up): the north-west, above. */
const LIGHT = (() => { const v = [-0.42, -0.5, 0.76], l = Math.hypot(v[0], v[1], v[2]); return v.map((x) => x / l); })();

/** The body of a carriage from `p` (its back) to `q` (its front), its floor at heights z0 and z1 (m), `widthM` wide and
 *  `heightM` high, shaped by `look`; null where any of it is behind the camera. */
export function carBody(view: View3D, p: LngLat, q: LngLat, z0: number, z1: number, widthM: number, heightM: number, look: CarLook, under: boolean): Body | null {
  const px = mercX(p[0]) * view.ws, py = mercY(p[1]) * view.ws, qx = mercX(q[0]) * view.ws, qy = mercY(q[1]) * view.ws;
  // metres to world pixels here
  const k = view.ws / (EQUATOR_M * Math.cos((((p[1] + q[1]) / 2) * Math.PI) / 180));
  const L = Math.hypot(qx - px, qy - py);
  if (!(L > 0)) return null;
  const ux = (qx - px) / L, uy = (qy - py) / L, lx = -uy, ly = ux; // along it, and to its left
  // how long it is on the screen: how finely it is drawn
  const a = { x: 0, y: 0, w: 0 }, b = { x: 0, y: 0, w: 0 };
  if (!toScreen(view, px, py, z0 + heightM, a) || !toScreen(view, qx, qy, z1 + heightM, b)) return null;
  const long = Math.hypot(b.x - a.x, b.y - a.y), detail = long < SMALL ? 0 : long < COARSE ? 1 : 2;
  // a nose no longer than a third of it
  const nose = (n: Nose | null) => n && { ...n, len: Math.min(n.len, (L / k) / 3) };
  const shape = detail ? shapeOf(detail, nose(look.back), nose(look.front)) : shapeOf(0, null, null);
  const { section, rings } = shape, S = section.length, c: Pt3[] = new Array(rings.length * S);
  for (let r = 0; r < rings.length; r++) {
    const g = rings[r], s = g.front ? L - g.off * k : g.off * k, t = s / L, z = z0 + (z1 - z0) * t;
    const cx = px + ux * s, cy = py + uy * s;
    for (let i = 0; i < S; i++) {
      const [y, h] = section[i], across = y * g.w * widthM * k, up = (h <= SILL ? h : SILL + (h - SILL) * g.top) * heightM;
      const o = { x: 0, y: 0, w: 0 };
      if (!toScreen(view, cx + lx * across, cy + ly * across, z + up, o)) return null;
      c[r * S + i] = o;
    }
  }
  // each face's light: its normal in metres (across by the width, up by the height), turned as the carriage lies
  const light = new Float32Array(detail ? shape.faces.length : 0);
  if (detail) shape.faces.forEach((f, i) => {
    const [na, nc, nu] = f.n, sa = na, sc = nc / widthM, su = nu / heightM, l = Math.hypot(sa, sc, su) || 1;
    const ex = (sa * ux + sc * lx) / l, ey = (sa * uy + sc * ly) / l, ez = su / l;
    // (in steps, so faces of one light are one fill: fewer, larger steps for a small one)
    const steps = detail === 2 ? 20 : 8;
    light[i] = Math.round((0.42 + 0.62 * Math.max(0, ex * LIGHT[0] + ey * LIGHT[1] + ez * LIGHT[2])) * steps) / steps;
  });
  return { c, depth: (a.w + b.w) / 2, under, shape, light, detail };
}

const area = (c: Pt3[], idx: number[]) => {
  let s = 0, p = c[idx[idx.length - 1]];
  for (let i = 0; i < idx.length; i++) { const q = c[idx[i]]; s += p.x * q.y - q.x * p.y; p = q; }
  return s;
};
function face(ctx: CanvasRenderingContext2D, c: Pt3[], idx: number[]) {
  ctx.moveTo(c[idx[0]].x, c[idx[0]].y);
  for (let i = 1; i < idx.length; i++) ctx.lineTo(c[idx[i]].x, c[idx[i]].y);
  ctx.closePath();
}
// (kept between frames: no arrays made per carriage, there are hundreds in a frame)
let seen = new Uint8Array(64), onEdge = new Uint8Array(256);
const DASH = [4, 3], NO_DASH: number[] = [];

/** Draws carriages, the furthest first. `shade` darkens (f < 1) or lightens (f > 1) a colour. */
export function drawBodies(ctx: CanvasRenderingContext2D, bodies: { b: Body; look: CarLook; alpha: number }[], shade: (hex: string, f: number) => string) {
  bodies.sort((x, y) => y.b.depth - x.b.depth);
  const a0 = ctx.globalAlpha;
  ctx.lineJoin = 'round';
  ctx.lineWidth = 1;
  for (const { b, look, alpha } of bodies) {
    const { c, shape, light } = b, faces = shape.faces, n = faces.length;
    if (seen.length < n) seen = new Uint8Array(n * 2);
    if (onEdge.length < shape.edges.length) onEdge = new Uint8Array(shape.edges.length * 2);
    // the faces that show: turned as the one on top is (seen from above, always)
    const sign = Math.sign(area(c, faces[shape.top].idx)) || 1;
    for (let i = 0; i < n; i++) seen[i] = Math.sign(area(c, faces[i].idx)) === sign ? 1 : 0;
    ctx.globalAlpha = a0 * alpha * (b.under ? 0.5 : 1);
    if (b.detail === 0) {
      // far off: one shape in its colour
      ctx.beginPath();
      for (let i = 0; i < n; i++) if (seen[i]) face(ctx, c, faces[i].idx);
      ctx.fillStyle = look.fill; ctx.fill('nonzero');
      continue;
    }
    // all of it in its colour first: no light seams between its panels where their edges are smoothed (big enough to
    // see them)
    if (!b.under && b.detail === 2) {
      ctx.beginPath();
      for (let i = 0; i < n; i++) if (seen[i]) face(ctx, c, faces[i].idx);
      ctx.fillStyle = shade(look.fill, 0.8); ctx.fill('nonzero');
    }
    // its faces by their light, one fill for all of a light; the glass apart (not seen through the ground)
    let left = 0;
    for (let i = 0; i < n; i++) if (seen[i] && !(faces[i].glass && !b.under)) left++;
    while (left > 0) {
      let f = -1;
      for (let i = 0; i < n; i++) if (seen[i] === 1 && !(faces[i].glass && !b.under)) { f = light[i]; break; }
      ctx.beginPath();
      for (let i = 0; i < n; i++) {
        if (seen[i] !== 1 || (faces[i].glass && !b.under) || light[i] !== f) continue;
        face(ctx, c, faces[i].idx);
        seen[i] = 2; left--;
      }
      ctx.fillStyle = shade(look.fill, f); ctx.fill();
    }
    if (!b.under) {
      ctx.beginPath();
      let any = false;
      for (let i = 0; i < n; i++) if (seen[i] && faces[i].glass) { face(ctx, c, faces[i].idx); any = true; }
      if (any) { ctx.fillStyle = look.glass; ctx.fill(); }
    }
    // its outline: the edges of what shows that no other face that shows has (its shape, not its panels)
    onEdge.fill(0, 0, shape.edges.length);
    for (let i = 0; i < n; i++) if (seen[i]) for (const e of faces[i].edges) onEdge[e]++;
    ctx.beginPath();
    for (let e = 0; e < shape.edges.length; e++) {
      if (onEdge[e] !== 1) continue;
      const [i, j] = shape.edges[e];
      ctx.moveTo(c[i].x, c[i].y); ctx.lineTo(c[j].x, c[j].y);
    }
    ctx.strokeStyle = look.edge;
    if (b.under) ctx.setLineDash(DASH);
    ctx.stroke();
    if (b.under) ctx.setLineDash(NO_DASH);
  }
  ctx.globalAlpha = a0;
}

/** The middle of a body's roof at its back and at its front, and half its width there (for taps and badges). */
export function roofLine(b: Body): [{ x: number; y: number }, { x: number; y: number }, number] {
  const { c, shape } = b, S = shape.section.length, top = Math.floor(S / 2), last = shape.rings.length - 1;
  const back = c[top], front = c[last * S + top];
  // half its width, and its sides seen below the roof: a tap on them counts too
  const r = Math.min(1, last), side = c[r * S], other = c[r * S + S - 1], roof = c[r * S + top];
  const half = Math.max(Math.hypot(side.x - other.x, side.y - other.y) / 2, Math.hypot(side.x - roof.x, side.y - roof.y));
  return [{ x: back.x, y: back.y }, { x: front.x, y: front.y }, half];
}
