import * as maplibregl from 'maplibre-gl';
import { map } from './map.ts';
import { bridgeProfile, tunnelProfile, tunnelSpot, type TunnelSpot } from '../tunnel-depth.ts';
import { EQUATOR_M, mercX, mercY, pointAtKm } from '../geo.ts';
import { deckFloor, groupBridges, interp, memberDeck, nearestBridge, sameNumbers, type Bridge } from '../bridge-decks.ts';
import { EXAGGERATION } from './terrain.ts';

export const TILTED = 3;
export const BRIDGE_ZOOM = 14;
export interface View3D { m: ArrayLike<number>; ws: number; tileZoom: number }
export interface Pt3 { x: number; y: number; w: number }
export interface Nose { len: number; tipW: number; tipTop: number }
export interface CarLook { fill: string; edge: string; glass: string; front: Nose | null; back: Nose | null }
export interface Body { c: Pt3[]; depth: number; under: boolean; shape: Shape; light: Float32Array; detail: 0 | 1 | 2 }
type Camera = { pixelMatrix3D?: ArrayLike<number>; worldSize?: number; tileZoom?: number };
type Height = (s: number, zs: number | null) => number | null;
type Profile = { at: number; gen: number; drawn: boolean; lifts: { b: Bridge; l: number }[]; height: Height };

const LL = new maplibregl.LngLat(0, 0), RAIL = new Set(['rail', 'transit']);
const SAMPLE_M = 100, PROFILE_MS = 2000, CLEAR = 0.5, FLOOR_STEP = 5, SILL = 0.45, SMALL = 10, COARSE = 40;
const DASH = [4, 3], NO_DASH: number[] = [];
const SECTIONS: [number, number][][] = [
  [[-0.5, 0], [-0.5, 0.8], [0, 1], [0.5, 0.8], [0.5, 0]],
  [[-0.47, 0], [-0.5, SILL], [-0.46, 0.84], [-0.28, 0.99], [0.28, 0.99], [0.46, 0.84], [0.5, SILL], [0.47, 0]],
  [[-0.46, 0], [-0.5, 0.12], [-0.5, SILL], [-0.47, 0.8], [-0.41, 0.91], [-0.27, 0.98], [0, 1], [0.27, 0.98], [0.41, 0.91], [0.47, 0.8], [0.5, SILL], [0.5, 0.12], [0.46, 0]],
];
const WINDOWS = [[], [1, 5], [2, 9]];
const LIGHT = (() => { const l = Math.hypot(-0.42, -0.5, 0.76); return [-0.42 / l, -0.5 / l, 0.76 / l]; })();

let terrainTiles = 0, bridgeGen = 0, railBridges: Bridge[] = [], roadBridges: Bridge[] = [];
let drawing = { on: () => false, lift: (_b: Bridge) => 0 };
let seen = new Uint8Array(64), onEdge = new Uint8Array(256);
const profiles = new WeakMap<object, Map<string, Profile>>(), shapes = new Map<string, Shape>();
interface DeckCache {
  zA: number; zB: number; real: Float64Array | null | undefined;
  deck: ((s: number) => number) | null; floor: (s: number) => number;
  at: Float64Array; ground: Float64Array; full: boolean; gen: number; tileZoom: number;
}
const decks = new WeakMap<Bridge, DeckCache>();
const memberDecks = new WeakMap<Bridge, { own: (s: number) => number; spine: (s: number) => number; spineS: Float64Array; deck: (s: number) => number }>();

export function view3D(): View3D | null {
  if (map.getPitch() <= TILTED || !map.terrain) return null;
  const pc = (map as unknown as { _camera?: { projectedCamera?: Camera } })._camera?.projectedCamera;
  return pc?.pixelMatrix3D && pc.worldSize ? { m: pc.pixelMatrix3D, ws: pc.worldSize, tileZoom: pc.tileZoom ?? Math.floor(map.getZoom()) } : null;
}
export function groundAt(view: View3D, p: LngLat): number {
  if (!map.terrain) return 0;
  LL.lng = p[0]; LL.lat = p[1];
  return map.terrain.getElevationForLngLat(LL, view.tileZoom);
}
export const terrainGen = () => terrainTiles;
export function drawBridgesWith(on: () => boolean, lift: (b: Bridge) => number) {
  drawing = { on, lift };
  map.on('sourcedata', (e) => { if (e.tile && e.source?.type === 'raster-dem') terrainTiles++; });
}
export function setBridges(b: Bridge[]) {
  groupBridges(b);
  railBridges = b.filter((x) => RAIL.has(x.cls));
  roadBridges = b.filter((x) => !RAIL.has(x.cls));
  bridgeGen++;
}

function profileOf(view: View3D, spot: TunnelSpot): Height {
  const runs = profiles.get(spot.pts) || profiles.set(spot.pts, new Map()).get(spot.pts)!;
  const key = (spot.bridge ? 'b' : 't') + spot.from + ':' + spot.to, now = Math.floor(performance.now() / PROFILE_MS);
  let p = runs.get(key);
  if (!p || p.at !== now || p.gen !== bridgeGen || p.drawn !== drawing.on() || p.lifts.some((x) => drawing.lift(x.b) !== x.l)) {
    const { pts, cum, level, from, to, mouthA, mouthB } = spot, lifts: Profile['lifts'] = [];
    let height: Height;
    if (spot.bridge) {
      const deck = bridgeProfile((cum[to] - cum[from]) * 1000, mouthA ? groundAt(view, pts[from]) : null,
        mouthB ? groundAt(view, pts[to]) : null, mouthA && level[from] === 0, mouthB && level[to] === 0);
      height = deck ? (s) => deck(s) : () => null;
    } else {
      const along: number[] = [], ground: (number | null)[] = [], k0 = cum[from];
      const add = (q: LngLat, s: number) => { along.push(s); const z = groundAt(view, q); ground.push(z > 0 ? z : null); };
      for (let i = from, last = -Infinity; i <= to; i++) {
        const s = (cum[i] - k0) * 1000;
        if (i > from) {
          const a = pts[i - 1], b = pts[i], s0 = (cum[i - 1] - k0) * 1000, n = Math.min(200, Math.floor((s - s0) / SAMPLE_M));
          for (let j = 1; j < n; j++) add([a[0] + ((b[0] - a[0]) * j) / n, a[1] + ((b[1] - a[1]) * j) / n], s0 + ((s - s0) * j) / n);
        }
        if (i === from || i === to || s - last >= SAMPLE_M) { add(pts[i], s); last = s; }
      }
      const deckAt = (i: number) => {
        const drawn = drawnDeck(view, pts[i], pts[Math.max(0, i - 1)], pts[Math.min(pts.length - 1, i + 1)], !!spot.road, groundAt(view, pts[i]), lifts);
        if (drawn != null) return drawn;
        const b = tunnelSpot(pts, cum, level, cum[i], i);
        return b?.bridge ? profileOf(view, b)((cum[i] - cum[b.from]) * 1000, null) : null;
      };
      height = tunnelProfile(along, ground, mouthA, mouthB, mouthA && level[from] === 2 ? deckAt(from) : null, mouthB && level[to] === 2 ? deckAt(to) : null);
    }
    runs.set(key, p = { at: now, gen: bridgeGen, drawn: drawing.on(), lifts, height });
  }
  return p.height;
}

function ownDeck(view: View3D, b: Bridge): ((s: number) => number) | null {
  const n = b.pts.length - 1, zA = groundAt(view, b.pts[0]), zB = groundAt(view, b.pts[n]), real = b.real;
  let d = decks.get(b);
  const at = d?.at ?? (() => { const len = b.along[n], k = Math.max(1, Math.ceil(len / FLOOR_STEP)); return Float64Array.from({ length: k + 1 }, (_, i) => (len * i) / k); })();
  const sample = () => {
    const g = Float64Array.from(at, (s) => groundAt(view, pointAtKm(b.pts, b.along, s)));
    const full = g.every((v) => v > 0) && at.every((s) => { const p = pointAtKm(b.pts, b.along, s); LL.lng = p[0]; LL.lat = p[1]; return map.terrain?.getDrawnElevationForLngLat(LL, true) !== undefined; });
    return { g, full };
  };
  let sg: { g: Float64Array; full: boolean } | undefined;
  if (d && d.zA === zA && d.zB === zB && d.real === real) {
    if (d.tileZoom === view.tileZoom && (d.gen === terrainTiles || d.full)) return d.deck;
    sg = sample(); d.gen = terrainTiles; d.tileZoom = view.tileZoom; d.full = sg.full;
    if (sameNumbers(sg.g, d.ground)) return d.deck;
  }
  const base = real ? (() => {
    const { along } = b, len = along[n], oA = b.solidA && zA > 0 ? zA - EXAGGERATION * real[0] : 0, oB = b.solidB && zB > 0 ? zB - EXAGGERATION * real[n] : 0;
    return (s: number) => EXAGGERATION * interp(along, real, s) + oA + (oB - oA) * (len > 0 ? Math.min(1, Math.max(0, s / len)) : 0);
  })() : bridgeProfile(b.along[n], zA, zB, b.solidA, b.solidB);
  sg ??= sample();
  const floor = deckFloor(at, sg.g, CLEAR), deck = base && ((s: number) => Math.max(base(s), floor(s)));
  decks.set(b, d = { zA, zB, real, deck, floor, at, ground: sg.g, full: sg.full, gen: terrainTiles, tileZoom: view.tileZoom });
  return d.deck;
}

export function deckOf(view: View3D, b: Bridge): ((s: number) => number) | null {
  const own = ownDeck(view, b), g = b.group, spineS = b.spineS;
  if (!own || !g || g.spine === b || !spineS) return own;
  const spine = ownDeck(view, g.spine);
  if (!spine) return own;
  let m = memberDecks.get(b);
  if (!m || m.own !== own || m.spine !== spine || !sameNumbers(m.spineS, spineS)) {
    const deck = memberDeck(b.along, spineS, own, spine), floor = decks.get(b)!.floor;
    memberDecks.set(b, m = { own, spine, spineS, deck: (s) => Math.max(deck(s), floor(s)) });
  }
  return m.deck;
}

function drawnDeck(view: View3D, p: LngLat, a: LngLat, b: LngLat, road: boolean, ground: number, lifts?: Profile['lifts']): number | null {
  if (!drawing.on()) return null;
  const list = road ? roadBridges : railBridges, hit = list.length ? nearestBridge(list, p, a, b) : null, deck = hit && deckOf(view, hit.bridge);
  if (!deck) return null;
  const z = deck(hit.s);
  if (!(ground > 0)) return z;
  const l = drawing.lift(hit.bridge);
  lifts?.push({ b: hit.bridge, l });
  return ground + (z - ground) * l;
}

export function wayHeight(view: View3D, p: LngLat, spot: TunnelSpot | null | undefined): number {
  const ground = groundAt(view, p);
  if (!spot) return ground;
  if (spot.bridge) {
    let i = spot.from;
    while (i + 1 < spot.to && spot.cum[i + 1] < spot.km) i++;
    const z = drawnDeck(view, p, spot.pts[i], spot.pts[i + 1], !!spot.road, ground);
    if (z != null) return z;
  }
  return profileOf(view, spot)((spot.km - spot.cum[spot.from]) * 1000, ground) ?? ground;
}

function toScreen(view: View3D, x: number, y: number, z: number, out: Pt3): boolean {
  const m = view.m, w = m[3] * x + m[7] * y + m[11] * z + m[15];
  if (!(w > 1e-6)) return false;
  out.x = (m[0] * x + m[4] * y + m[8] * z + m[12]) / w;
  out.y = (m[1] * x + m[5] * y + m[9] * z + m[13]) / w;
  out.w = w;
  return true;
}
export function project3D(view: View3D, p: LngLat, z: number): Pt3 | null {
  const out = { x: 0, y: 0, w: 0 };
  return toScreen(view, mercX(p[0]) * view.ws, mercY(p[1]) * view.ws, z, out) ? out : null;
}

interface Shape {
  section: [number, number][]; rings: { front: boolean; off: number; w: number; top: number }[];
  faces: { idx: number[]; n: [number, number, number]; glass: boolean; edges: number[] }[]; edges: [number, number][]; top: number;
}
function shapeOf(detail: 0 | 1 | 2, back: Nose | null, front: Nose | null): Shape {
  const key = `${detail}|${back ? [back.len, back.tipW, back.tipTop] : ''}|${front ? [front.len, front.tipW, front.tipTop] : ''}`;
  let shape = shapes.get(key);
  if (shape) return shape;
  const section = SECTIONS[detail], windows = WINDOWS[detail], S = section.length;
  const rings: Shape['rings'] = [
    ...(back ? [{ front: false, off: 0, w: back.tipW, top: back.tipTop }, { front: false, off: back.len, w: 1, top: 1 }] : [{ front: false, off: 0, w: 1, top: 1 }]),
    ...(front ? [{ front: true, off: front.len, w: 1, top: 1 }, { front: true, off: 0, w: front.tipW, top: front.tipTop }] : [{ front: true, off: 0, w: 1, top: 1 }]),
  ];
  const faces: Shape['faces'] = [], edges: [number, number][] = [], edgeAt = new Map<number, number>();
  const add = (corners: [number, number][], glass: boolean) => {
    const pts = corners.map(([r, i]) => { const g = rings[r], [y, h] = section[i]; return [g.front ? 20 - g.off : g.off, y * g.w, h <= SILL ? h : SILL + (h - SILL) * g.top] as const; });
    let nx = 0, ny = 0, nz = 0, cx = 0, cy = 0, cz = 0;
    for (let k = 0; k < pts.length; k++) {
      const [ax, ay, az] = pts[k], [bx, by, bz] = pts[(k + 1) % pts.length];
      nx += (ay - by) * (az + bz); ny += (az - bz) * (ax + bx); nz += (ax - bx) * (ay + by);
      cx += ax / pts.length; cy += ay / pts.length; cz += az / pts.length;
    }
    let idx = corners.map(([r, i]) => r * S + i);
    if ((corners.length > 4 ? (cx - 10) * nx : cy * ny + (cz - 0.5) * nz) < 0) { idx = idx.reverse(); nx = -nx; ny = -ny; nz = -nz; }
    const len = Math.hypot(nx, ny, nz) || 1, fe: number[] = [];
    for (let k = 0; k < idx.length; k++) {
      const a = idx[k], b = idx[(k + 1) % idx.length], ek = Math.min(a, b) * 4096 + Math.max(a, b);
      let e = edgeAt.get(ek);
      if (e === undefined) { e = edges.length; edges.push([a, b]); edgeAt.set(ek, e); }
      fe.push(e);
    }
    faces.push({ idx, n: [nx / len, ny / len, nz / len], glass, edges: fe });
  };
  for (let r = 0; r + 1 < rings.length; r++) for (let i = 0; i + 1 < S; i++) add([[r, i], [r, i + 1], [r + 1, i + 1], [r + 1, i]], windows.includes(i));
  add(section.map((_, i) => [0, i]), false);
  add(section.map((_, i) => [rings.length - 1, i]), false);
  shapes.set(key, shape = { section, rings, faces, edges, top: Math.floor((rings.length - 1) / 2) * (S - 1) + ((S - 1) >> 1) });
  return shape;
}

export function carBody(view: View3D, p: LngLat, q: LngLat, z0: number, z1: number, widthM: number, heightM: number, look: CarLook, under: boolean): Body | null {
  const px = mercX(p[0]) * view.ws, py = mercY(p[1]) * view.ws, qx = mercX(q[0]) * view.ws, qy = mercY(q[1]) * view.ws;
  const k = view.ws / (EQUATOR_M * Math.cos((((p[1] + q[1]) / 2) * Math.PI) / 180)), L = Math.hypot(qx - px, qy - py);
  if (!(L > 0)) return null;
  const ux = (qx - px) / L, uy = (qy - py) / L, lx = -uy, ly = ux, a = { x: 0, y: 0, w: 0 }, b = { x: 0, y: 0, w: 0 };
  if (!toScreen(view, px, py, z0 + heightM, a) || !toScreen(view, qx, qy, z1 + heightM, b)) return null;
  const long = Math.hypot(b.x - a.x, b.y - a.y), detail = long < SMALL ? 0 : long < COARSE ? 1 : 2;
  const nose = (n: Nose | null) => n && { ...n, len: Math.min(n.len, L / k / 3) };
  const shape = detail ? shapeOf(detail, nose(look.back), nose(look.front)) : shapeOf(0, null, null);
  const { section, rings } = shape, S = section.length, c: Pt3[] = new Array(rings.length * S);
  for (let r = 0; r < rings.length; r++) {
    const g = rings[r], s = g.front ? L - g.off * k : g.off * k, z = z0 + ((z1 - z0) * s) / L, cx = px + ux * s, cy = py + uy * s;
    for (let i = 0; i < S; i++) {
      const [y, h] = section[i], across = y * g.w * widthM * k, up = (h <= SILL ? h : SILL + (h - SILL) * g.top) * heightM;
      const o = { x: 0, y: 0, w: 0 };
      if (!toScreen(view, cx + lx * across, cy + ly * across, z + up, o)) return null;
      c[r * S + i] = o;
    }
  }
  const light = new Float32Array(detail ? shape.faces.length : 0);
  if (detail) {
    const steps = detail === 2 ? 20 : 8;
    shape.faces.forEach((f, i) => {
      const [sa, nc, nu] = f.n, sc = nc / widthM, su = nu / heightM, l = Math.hypot(sa, sc, su) || 1;
      light[i] = Math.round((0.42 + 0.62 * Math.max(0, ((sa * ux + sc * lx) * LIGHT[0] + (sa * uy + sc * ly) * LIGHT[1] + su * LIGHT[2]) / l)) * steps) / steps;
    });
  }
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

export function drawBodies(ctx: CanvasRenderingContext2D, bodies: { b: Body; look: CarLook; alpha: number }[], shade: (hex: string, f: number) => string) {
  bodies.sort((x, y) => y.b.depth - x.b.depth);
  const a0 = ctx.globalAlpha;
  ctx.lineJoin = 'round'; ctx.lineWidth = 1;
  for (const { b, look, alpha } of bodies) {
    const { c, shape, light } = b, faces = shape.faces, n = faces.length;
    if (seen.length < n) seen = new Uint8Array(n * 2);
    if (onEdge.length < shape.edges.length) onEdge = new Uint8Array(shape.edges.length * 2);
    const sign = Math.sign(area(c, faces[shape.top].idx)) || 1;
    for (let i = 0; i < n; i++) seen[i] = Math.sign(area(c, faces[i].idx)) === sign ? 1 : 0;
    ctx.globalAlpha = a0 * alpha * (b.under ? 0.5 : 1);
    const fillAll = (style: string) => { ctx.beginPath(); for (let i = 0; i < n; i++) if (seen[i]) face(ctx, c, faces[i].idx); ctx.fillStyle = style; ctx.fill('nonzero'); };
    if (b.detail === 0) { fillAll(look.fill); continue; }
    if (!b.under && b.detail === 2) fillAll(shade(look.fill, 0.8));
    for (let s = 0; s < n; s++) {
      if (seen[s] !== 1 || (faces[s].glass && !b.under)) continue;
      const f = light[s];
      ctx.beginPath();
      for (let i = s; i < n; i++) if (seen[i] === 1 && !(faces[i].glass && !b.under) && light[i] === f) { face(ctx, c, faces[i].idx); seen[i] = 2; }
      ctx.fillStyle = shade(look.fill, f); ctx.fill();
    }
    if (!b.under) {
      ctx.beginPath();
      let any = false;
      for (let i = 0; i < n; i++) if (seen[i] && faces[i].glass) { face(ctx, c, faces[i].idx); any = true; }
      if (any) { ctx.fillStyle = look.glass; ctx.fill(); }
    }
    onEdge.fill(0, 0, shape.edges.length);
    for (let i = 0; i < n; i++) if (seen[i]) for (const e of faces[i].edges) onEdge[e]++;
    ctx.beginPath();
    for (let e = 0; e < shape.edges.length; e++) if (onEdge[e] === 1) { const [i, j] = shape.edges[e]; ctx.moveTo(c[i].x, c[i].y); ctx.lineTo(c[j].x, c[j].y); }
    ctx.strokeStyle = look.edge;
    if (b.under) ctx.setLineDash(DASH);
    ctx.stroke();
    if (b.under) ctx.setLineDash(NO_DASH);
  }
  ctx.globalAlpha = a0;
}

export function roofLine(b: Body): [{ x: number; y: number }, { x: number; y: number }, number] {
  const { c, shape } = b, S = shape.section.length, top = S >> 1, last = shape.rings.length - 1, r = Math.min(1, last);
  const back = c[top], front = c[last * S + top], side = c[r * S], other = c[r * S + S - 1], roof = c[r * S + top];
  return [{ x: back.x, y: back.y }, { x: front.x, y: front.y }, Math.max(Math.hypot(side.x - other.x, side.y - other.y) / 2, Math.hypot(side.x - roof.x, side.y - roof.y))];
}
