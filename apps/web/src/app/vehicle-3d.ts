import * as maplibregl from 'maplibre-gl';
import { map } from './map.ts';
import * as BD from '../bridge-decks.ts';
import { clamp, EQUATOR_M, lerpLL, mercX, mercY, pointAtKm, segAt } from '../geo.ts';
import { EXAGGERATION } from './terrain.ts';
import { lookIs13 } from '../shell/look.ts';
const look13 = lookIs13();

export const TILTED = 3,
  BRIDGE_ZOOM = 14;
export interface View3D {
  m: ArrayLike<number>;
  ws: number;
  tileZoom: number;
}
export interface Pt3 {
  x: number;
  y: number;
  w: number;
}
export interface Nose {
  len: number;
  tipW: number;
  tipTop: number;
}
export interface CarLook {
  fill: string;
  edge: string;
  glass: string;
  front: Nose | null;
  back: Nose | null;
}
export interface Body {
  c: Pt3[];
  depth: number;
  under: boolean;
  shape: Shape;
  light: Float32Array;
  detail: 0 | 1 | 2;
}
type Fn = (s: number) => number;
type Height = (s: number, zs: number | null) => number | null;
type Profile = { at: number; gen: number; drawn: boolean; lifts: { b: BD.Bridge; l: number }[]; height: Height };
type DeckCache = {
  zA: number;
  zB: number;
  real?: Float64Array | null;
  deck: Fn | null;
  floor: Fn;
  at: Float64Array;
  g: Float64Array;
  full: boolean;
  gen: number;
  tz: number;
};
type Shape = {
  section: [number, number][];
  rings: { front: boolean; off: number; w: number; top: number }[];
  edges: [number, number][];
  top: number;
} & { faces: { idx: number[]; n: [number, number, number]; glass: boolean; edges: number[] }[] };
const LL = new maplibregl.LngLat(0, 0),
  SILL = 0.45,
  WINDOWS = [[], [1, 5], [2, 9]],
  DASH = [4, 3];
const SECTIONS: [number, number][][] = [
  [
    [-0.5, 0],
    [-0.5, 0.8],
    [0, 1],
    [0.5, 0.8],
    [0.5, 0],
  ],
  [
    [-0.47, 0],
    [-0.5, SILL],
    [-0.46, 0.84],
    [-0.28, 0.99],
    [0.28, 0.99],
    [0.46, 0.84],
    [0.5, SILL],
    [0.47, 0],
  ],
  [
    [-0.46, 0],
    [-0.5, 0.12],
    [-0.5, SILL],
    [-0.47, 0.8],
    [-0.41, 0.91],
    [-0.27, 0.98],
    [0, 1],
    [0.27, 0.98],
    [0.41, 0.91],
    [0.47, 0.8],
    [0.5, SILL],
    [0.5, 0.12],
    [0.46, 0],
  ],
];
const LIGHT = [-0.42, -0.5, 0.76].map((v) => v / Math.hypot(-0.42, -0.5, 0.76));
let terrainTiles = 0,
  bridgeGen = 0,
  railBridges: BD.Bridge[] = [],
  roadBridges: BD.Bridge[] = [];
let drawing = { on: () => false, lift: (_b: BD.Bridge) => 0 },
  seen = new Uint8Array(64),
  onEdge = new Uint8Array(256);
const profiles = new WeakMap<object, Map<string, Profile>>(),
  shapes = new Map<string, Shape>(),
  decks = new WeakMap<BD.Bridge, DeckCache>();
const memberDecks = new WeakMap<BD.Bridge, { own: Fn; spine: Fn; spineS: Float64Array; deck: Fn }>();
const setLL = (p: LngLat) => Object.assign(LL, { lng: p[0], lat: p[1] }),
  sillH = (h: number, top: number) => (h <= SILL ? h : SILL + (h - SILL) * top);
export function strokePath(ctx: CanvasRenderingContext2D, style: string, width: number, dash?: number[]) {
  if (dash) ctx.setLineDash(dash);
  Object.assign(ctx, { strokeStyle: style, lineWidth: width }).stroke();
  if (dash) ctx.setLineDash([]);
}
export const fillPath = (ctx: CanvasRenderingContext2D, style: string, rule: CanvasFillRule = 'nonzero') =>
  Object.assign(ctx, { fillStyle: style }).fill(rule);
export function view3D(): View3D | null {
  type Cam = { pixelMatrix3D?: ArrayLike<number>; worldSize?: number; tileZoom?: number };
  const pc =
    map.getPitch() > TILTED && map.terrain
      ? (map as unknown as { _camera?: { projectedCamera?: Cam } })._camera?.projectedCamera
      : null;
  return pc?.pixelMatrix3D && pc.worldSize
    ? { m: pc.pixelMatrix3D, ws: pc.worldSize, tileZoom: pc.tileZoom ?? Math.floor(map.getZoom()) }
    : null;
}
export const groundAt = (view: View3D, p: LngLat): number =>
  map.terrain ? map.terrain.getElevationForLngLat(setLL(p), view.tileZoom) : 0;
export const terrainGen = () => terrainTiles;
export function drawBridgesWith(on: () => boolean, lift: (b: BD.Bridge) => number) {
  drawing = { on, lift };
  map.on('sourcedata', (e) => e.tile && e.source?.type === 'raster-dem' && terrainTiles++);
}
export function setBridges(b: BD.Bridge[]) {
  BD.groupBridges(b);
  [railBridges, roadBridges, bridgeGen] = [
    b.filter((x) => x.cls === 'rail' || x.cls === 'transit'),
    b.filter((x) => x.cls !== 'rail' && x.cls !== 'transit'),
    bridgeGen + 1,
  ];
}
function profileOf(view: View3D, spot: BD.TunnelSpot): Height {
  const runs = profiles.get(spot.pts) ?? profiles.set(spot.pts, new Map()).get(spot.pts)!;
  const key = `${spot.bridge ? 'b' : 't'}${spot.from}:${spot.to}`,
    now = Math.floor(performance.now() / 2000),
    hit = runs.get(key);
  if (
    hit &&
    hit.at === now &&
    hit.gen === bridgeGen &&
    hit.drawn === drawing.on() &&
    hit.lifts.every((x) => drawing.lift(x.b) === x.l)
  )
    return hit.height;
  const { pts, cum, level, from, to, mouthA, mouthB } = spot,
    lifts: Profile['lifts'] = [];
  const save = (height: Height) =>
    runs.set(key, { at: now, gen: bridgeGen, drawn: drawing.on(), lifts, height }).get(key)!.height;
  if (spot.bridge)
    return save(
      BD.bridgeProfile(
        (cum[to] - cum[from]) * 1000,
        mouthA ? groundAt(view, pts[from]) : null,
        mouthB ? groundAt(view, pts[to]) : null,
        mouthA && level[from] === 0,
        mouthB && level[to] === 0,
      ) ?? (() => null),
    );
  const ss: number[] = [],
    zs: (number | null)[] = [],
    k0 = cum[from],
    add = (q: LngLat, s: number, z = groundAt(view, q)) => ss.push(s) && zs.push(z > 0 ? z : null);
  for (let i = from, last = -Infinity; i <= to; i++) {
    const s = (cum[i] - k0) * 1000,
      s0 = i > from ? (cum[i - 1] - k0) * 1000 : s,
      n = i > from ? Math.min(200, Math.floor((s - s0) / 100)) : 0;
    for (let j = 1; j < n; j++) add(lerpLL(pts[i - 1], pts[i], j / n), s0 + ((s - s0) * j) / n);
    if (i === from || i === to || s - last >= 100) add(pts[i], (last = s));
  }
  const deckAt = (i: number) =>
    drawnDeck(
      view,
      pts[i],
      pts[Math.max(0, i - 1)],
      pts[Math.min(pts.length - 1, i + 1)],
      !!spot.road,
      groundAt(view, pts[i]),
      lifts,
    ) ??
    ((b) => (b?.bridge ? profileOf(view, b)((cum[i] - cum[b.from]) * 1000, null) : null))(
      BD.tunnelSpot(pts, cum, level, cum[i], i),
    );
  return save(
    BD.tunnelProfile(
      ss,
      zs,
      mouthA,
      mouthB,
      mouthA && level[from] === 2 ? deckAt(from) : null,
      mouthB && level[to] === 2 ? deckAt(to) : null,
    ),
  );
}
function ownDeck(view: View3D, b: BD.Bridge): Fn | null {
  const n = b.pts.length - 1,
    len = b.along[n],
    zA = groundAt(view, b.pts[0]),
    zB = groundAt(view, b.pts[n]),
    real = b.real,
    d = decks.get(b);
  const k = Math.max(1, Math.ceil(len / 5)),
    at = d?.at ?? Float64Array.from({ length: k + 1 }, (_, i) => (len * i) / k);
  const sample = (g = Float64Array.from(at, (s) => groundAt(view, pointAtKm(b.pts, b.along, s)))) => ({
    g,
    full:
      g.every((v) => v > 0) &&
      at.every((s) => map.terrain?.getDrawnElevationForLngLat(setLL(pointAtKm(b.pts, b.along, s)), true) !== undefined),
  });
  let sg: { g: Float64Array; full: boolean } | undefined;
  if (
    d &&
    d.zA === zA &&
    d.zB === zB &&
    d.real === real &&
    ((d.tz === view.tileZoom && (d.gen === terrainTiles || d.full)) ||
      BD.sameNumbers((sg = sample()).g, Object.assign(d, { gen: terrainTiles, tz: view.tileZoom, full: sg.full }).g))
  )
    return d.deck;
  const oA = real && b.solidA && zA > 0 ? zA - EXAGGERATION * real[0] : 0,
    oB = real && b.solidB && zB > 0 ? zB - EXAGGERATION * real[n] : 0;
  const base = real
    ? (s: number) => EXAGGERATION * BD.interp(b.along, real, s) + oA + (oB - oA) * (len > 0 ? clamp(s / len, 0, 1) : 0)
    : BD.bridgeProfile(len, zA, zB, b.solidA, b.solidB);
  const { g, full } = sg ?? sample(),
    floor = BD.deckFloor(at, g, 0.5),
    deck = base && ((s: number) => Math.max(base(s), floor(s)));
  return decks.set(b, { zA, zB, real, deck, floor, at, g, full, gen: terrainTiles, tz: view.tileZoom }).get(b)!.deck;
}
export function deckOf(view: View3D, b: BD.Bridge): Fn | null {
  const own = ownDeck(view, b),
    spineS = b.spineS,
    spine = own && b.group && b.group.spine !== b && spineS ? ownDeck(view, b.group.spine) : null,
    m = memberDecks.get(b);
  if (!own || !spine || !spineS) return own;
  if (m && m.own === own && m.spine === spine && BD.sameNumbers(m.spineS, spineS)) return m.deck;
  const deck = BD.memberDeck(b.along, spineS, own, spine),
    floor = decks.get(b)!.floor;
  return memberDecks.set(b, { own, spine, spineS, deck: (s) => Math.max(deck(s), floor(s)) }).get(b)!.deck;
}
function drawnDeck(
  view: View3D,
  p: LngLat,
  a: LngLat,
  b: LngLat,
  road: boolean,
  ground: number,
  lifts?: Profile['lifts'],
): number | null {
  const list = drawing.on() ? (road ? roadBridges : railBridges) : [],
    hit = list.length ? BD.nearestBridge(list, p, a, b) : null,
    deck = hit && deckOf(view, hit.bridge);
  if (!deck) return null;
  const z = deck(hit.s),
    l = drawing.lift(hit.bridge);
  if (ground > 0) lifts?.push({ b: hit.bridge, l });
  return ground > 0 ? ground + (z - ground) * l : z;
}
/** How high a way lies where it goes down to a tunnel, or `inside` one behind its front, and how much of that counts (map13-dug.ts, once that is there). `to`: a place further along. */
export let wayDown = (
  _p: LngLat,
  _to: LngLat,
  _inside: boolean,
  _by: { rail: boolean; road: boolean },
): { z: number; share: number } | undefined => undefined;
export const digsWays = (fn: typeof wayDown) => {
  wayDown = fn;
};
export function wayHeight(view: View3D, p: LngLat, spot: BD.TunnelSpot | null | undefined): number {
  const ground = groundAt(view, p),
    i = spot?.bridge ? clamp(segAt(spot.cum, spot.km) - 1, spot.from, spot.to - 1) : 0;
  return !spot
    ? ground
    : ((spot.bridge ? drawnDeck(view, p, spot.pts[i], spot.pts[i + 1], !!spot.road, ground) : null) ??
        profileOf(view, spot)((spot.km - spot.cum[spot.from]) * 1000, ground) ??
        ground);
}
const toScreen = (
  { m }: View3D,
  x: number,
  y: number,
  z: number,
  w = m[3] * x + m[7] * y + m[11] * z + m[15],
): Pt3 | null =>
  w > 1e-6
    ? { x: (m[0] * x + m[4] * y + m[8] * z + m[12]) / w, y: (m[1] * x + m[5] * y + m[9] * z + m[13]) / w, w }
    : null;
export const project3D = (view: View3D, p: LngLat, z: number) =>
  toScreen(view, mercX(p[0]) * view.ws, mercY(p[1]) * view.ws, z);
function shapeOf(detail: 0 | 1 | 2, back: Nose | null, front: Nose | null): Shape {
  const key = `${detail}|${back ? [back.len, back.tipW, back.tipTop] : ''}|${front ? [front.len, front.tipW, front.tipTop] : ''}`;
  if (shapes.has(key)) return shapes.get(key)!;
  const section = SECTIONS[detail],
    windows = WINDOWS[detail],
    S = section.length,
    faces: Shape['faces'] = [],
    edges: [number, number][] = [],
    edgeAt = new Map<number, number>();
  const rings = ([back, front] as const).flatMap((n, f) =>
    ((body, tip) => (!tip ? [body] : f ? [body, tip] : [tip, body]))(
      { front: !!f, off: n?.len ?? 0, w: 1, top: 1 },
      n && { front: !!f, off: 0, w: n.tipW, top: n.tipTop },
    ),
  );
  const edgeId = (a: number, b: number, ek = Math.min(a, b) * 4096 + Math.max(a, b)) =>
    edgeAt.get(ek) ?? edgeAt.set(ek, edges.push([a, b]) - 1).get(ek)!;
  const add = (corners: [number, number][], glass: boolean) => {
    const pts = corners.map(
      ([r, i]) =>
        [
          rings[r].front ? 20 - rings[r].off : rings[r].off,
          section[i][0] * rings[r].w,
          sillH(section[i][1], rings[r].top),
        ] as const,
    );
    let [nx, ny, nz, cx, cy, cz] = pts.reduce(
      (a, [ax, ay, az], k) => {
        const [bx, by, bz] = pts[(k + 1) % pts.length];
        return [
          a[0] + (ay - by) * (az + bz),
          a[1] + (az - bz) * (ax + bx),
          a[2] + (ax - bx) * (ay + by),
          a[3] + ax / pts.length,
          a[4] + ay / pts.length,
          a[5] + az / pts.length,
        ];
      },
      [0, 0, 0, 0, 0, 0],
    );
    let idx = corners.map(([r, i]) => r * S + i);
    if ((corners.length > 4 ? (cx - 10) * nx : cy * ny + (cz - 0.5) * nz) < 0)
      [idx, nx, ny, nz] = [idx.reverse(), -nx, -ny, -nz];
    const len = Math.hypot(nx, ny, nz) || 1;
    faces.push({
      idx,
      n: [nx / len, ny / len, nz / len],
      glass,
      edges: idx.map((a, k) => edgeId(a, idx[(k + 1) % idx.length])),
    });
  };
  for (let r = 0; r + 1 < rings.length; r++)
    for (let i = 0; i + 1 < S; i++)
      add(
        [
          [r, i],
          [r, i + 1],
          [r + 1, i + 1],
          [r + 1, i],
        ],
        windows.includes(i),
      );
  for (const r of [0, rings.length - 1])
    add(
      section.map((_, i) => [r, i]),
      false,
    );
  return shapes
    .set(key, { section, rings, faces, edges, top: Math.floor((rings.length - 1) / 2) * (S - 1) + ((S - 1) >> 1) })
    .get(key)!;
}
export function carBody(
  view: View3D,
  p: LngLat,
  q: LngLat,
  z0: number,
  z1: number,
  widthM: number,
  heightM: number,
  look: CarLook,
  under: boolean,
): Body | null {
  const px = mercX(p[0]) * view.ws,
    py = mercY(p[1]) * view.ws,
    qx = mercX(q[0]) * view.ws,
    qy = mercY(q[1]) * view.ws;
  const k = view.ws / (EQUATOR_M * Math.cos((((p[1] + q[1]) / 2) * Math.PI) / 180)),
    L = Math.hypot(qx - px, qy - py);
  const a = L > 0 ? toScreen(view, px, py, z0 + heightM) : null,
    b = a ? toScreen(view, qx, qy, z1 + heightM) : null;
  if (!a || !b) return null;
  const ux = (qx - px) / L,
    uy = (qy - py) / L,
    lx = -uy,
    ly = ux,
    long = Math.hypot(b.x - a.x, b.y - a.y),
    detail = long < 10 ? 0 : long < 40 ? 1 : 2;
  const nose = (n: Nose | null) => (detail && n ? { ...n, len: Math.min(n.len, L / k / 3) } : null);
  const shape = shapeOf(detail, nose(look.back), nose(look.front)),
    { section, rings } = shape,
    S = section.length;
  const c: Pt3[] = new Array(rings.length * S),
    steps = detail === 2 ? 20 : 8;
  for (let r = 0; r < rings.length; r++) {
    const g = rings[r],
      s = g.front ? L - g.off * k : g.off * k,
      z = z0 + ((z1 - z0) * s) / L,
      cx = px + ux * s,
      cy = py + uy * s,
      gw = g.w * widthM * k;
    for (let i = 0; i < S; i++)
      if (
        !(c[r * S + i] = toScreen(
          view,
          cx + lx * section[i][0] * gw,
          cy + ly * section[i][0] * gw,
          z + sillH(section[i][1], g.top) * heightM,
        )!)
      )
        return null;
  }
  const light = Float32Array.from(detail ? shape.faces : [], (f) => {
    const [sa, nc, nu] = f.n,
      sc = nc / widthM,
      su = nu / heightM,
      l = Math.hypot(sa, sc, su) || 1;
    return (
      Math.round(
        (0.42 +
          0.62 * Math.max(0, ((sa * ux + sc * lx) * LIGHT[0] + (sa * uy + sc * ly) * LIGHT[1] + su * LIGHT[2]) / l)) *
          steps,
      ) / steps
    );
  });
  return { c, depth: (a.w + b.w) / 2, under, shape, light, detail };
}
function area(c: Pt3[], idx: number[]) {
  let s = 0;
  for (let i = 0, p = c[idx[idx.length - 1]]; i < idx.length; p = c[idx[i++]])
    s += p.x * c[idx[i]].y - c[idx[i]].x * p.y;
  return s;
}
/** What is hidden, in the new look: near one of the map's greys, with a fifth of the line's colour, and half seen through (TrafficShader.swift). */
export function hiddenTone(hex: string, dark: boolean): string {
  const n = parseInt(/^#?([0-9a-f]{6})$/i.exec(hex)?.[1] ?? '8C8C8C', 16),
    c = [n >> 16, (n >> 8) & 255, n & 255],
    grey = (0.3 * c[0] + 0.59 * c[1] + 0.11 * c[2]) * 0.25 + 255 * (dark ? 0.54 : 0.55) * 0.75;
  return (
    '#' +
    c
      .map((v) =>
        Math.round(grey + (v - grey) * 0.2)
          .toString(16)
          .padStart(2, '0'),
      )
      .join('')
  );
}
export function drawBodies(
  ctx: CanvasRenderingContext2D,
  bodies: { b: Body; look: CarLook; alpha: number }[],
  shade: (hex: string, f: number) => string,
) {
  bodies.sort((x, y) => y.b.depth - x.b.depth);
  const a0 = ctx.globalAlpha;
  ctx.lineJoin = 'round';
  for (const { b, look, alpha } of bodies) {
    const { c, shape, light } = b,
      { faces, edges } = shape,
      n = faces.length;
    if (seen.length < n) seen = new Uint8Array(n * 2);
    if (onEdge.length < edges.length) onEdge = new Uint8Array(edges.length * 2);
    const sign = Math.sign(area(c, faces[shape.top].idx)) || 1,
      trace = (pts: number[]) => pts.forEach((v, j) => ctx[j ? 'lineTo' : 'moveTo'](c[v].x, c[v].y));
    for (let i = 0; i < n; i++) seen[i] = Math.sign(area(c, faces[i].idx)) === sign ? 1 : 0;
    ctx.globalAlpha = a0 * alpha * (b.under ? 0.5 : 1);
    const drawFaces = (style: string, pick: (i: number) => boolean) => {
      ctx.beginPath();
      let any = false;
      for (let i = 0; i < n; i++)
        if (pick(i) && (any = true)) {
          trace(faces[i].idx);
          ctx.closePath();
        }
      if (any) fillPath(ctx, style, 'nonzero');
    };
    if (!b.detail) drawFaces(look.fill, (i) => !!seen[i]);
    else {
      if (!b.under && b.detail === 2) drawFaces(shade(look.fill, 0.8), (i) => !!seen[i]);
      for (let s = 0; s < n; s++)
        if (seen[s] === 1 && (!faces[s].glass || b.under))
          drawFaces(
            shade(look.fill, light[s]),
            (i) => i >= s && seen[i] === 1 && (!faces[i].glass || b.under) && light[i] === light[s] && !!(seen[i] = 2),
          );
      if (!b.under) drawFaces(look.glass, (i) => !!seen[i] && faces[i].glass);
      onEdge.fill(0, 0, edges.length);
      for (let i = 0; i < n; i++) if (seen[i]) for (const e of faces[i].edges) onEdge[e]++;
      ctx.beginPath();
      for (let e = 0; e < edges.length; e++) if (onEdge[e] === 1) trace(edges[e]);
      strokePath(ctx, look.edge, 1, b.under && !look13 ? DASH : undefined);
    }
  }
  ctx.globalAlpha = a0;
}
export function roofLine(b: Body): [{ x: number; y: number }, { x: number; y: number }, number] {
  const { c, shape } = b,
    S = shape.section.length,
    top = S >> 1,
    last = shape.rings.length - 1,
    r = Math.min(1, last);
  const back = c[top],
    front = c[last * S + top],
    side = c[r * S],
    other = c[r * S + S - 1],
    roof = c[r * S + top];
  return [
    { x: back.x, y: back.y },
    { x: front.x, y: front.y },
    Math.max(Math.hypot(side.x - other.x, side.y - other.y) / 2, Math.hypot(side.x - roof.x, side.y - roof.y)),
  ];
}
