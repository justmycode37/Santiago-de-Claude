// The new look's real vehicles and landmarks (?look=13) as two WebGL layers of the map, with its depth: houses, roofs, bridges and land hide them pixel by pixel.
// How they look and when which shape is drawn is the iPhone app's (apps/ios/docs/vehicles.md, landmarks.md; TrafficPart.swift, LandmarkPart.swift). See docs/models-3d.md.
import type * as maplibregl from 'maplibre-gl';
import { map } from './map.ts';
import { currentTheme } from '../theme.ts';
import type { Bridge } from '../bridge-decks.ts';
import { clamp, EQUATOR_M, mercX, mercY, pointAtKm } from '../geo.ts';
import { buildingKey } from '../building-tiles.ts';
import { MODEL_LAYERS, drawnLand, overDraped, ramp } from './terrain.ts';
import {
  LAYER as HOUSES,
  ON_PHOTO,
  lookNow,
  makeBuf,
  program,
  replaceHouses,
  setUniforms,
  type Program,
} from './buildings.ts';
import { LAYER as BRIDGES, bridgesGiveWay } from './bridge-layer.ts';
import { LAYER as XRAY_LAYER } from './xray.ts';
import { groundAt, view3D } from './vehicle-3d.ts';
import { MeetingLayout } from './vehicle-meet.ts';
import { level } from './map13-pace.ts';
import { Fleet, type FleetCar, type FleetTable } from './fleet.ts';
import {
  LANDMARK_CORNER,
  VEHICLE_CORNER,
  type LandmarkEntry,
  type LandmarkIndex,
  type LandmarkMaterial,
  type LandmarkFile,
  type Shape,
  type VehicleCar,
  type VehicleIndex,
} from './model-format.ts';
import { Rooms, Tunnels, coachesOf, drawnWidth, round, type Coach, type Traffic } from './traffic.ts';
import type { Deck, ModelAnswer, ModelAsk } from './models-worker.ts';
import * as GL from './model-shaders.ts';
import { Reach, mixture } from './model-levels.ts';
import { aim, bindCut, cutNow, isCutAt, pixelwise, twin } from './levels/cut.ts';
declare const __MODELS_WORKER__: string | undefined;

export const [LANDMARKS, VEHICLES] = MODEL_LAYERS;
/** Pixels a metre from which on a car has its own shape, and all of it; from which on a plain one is rounder. What there may be at most: triangles, those of whole shapes, draws. */
const SHAPED = 4.5,
  WHOLE = 17,
  ROUNDER = 6,
  MOST = { triangles: 100_000, whole: 50_000, draws: 120 };
const IDLE_MS = 6000,
  AGAIN_MS = 30_000,
  COMES_MS = 250,
  FADE_MS = 250,
  SMALLEST = 12,
  OFF = 0.6,
  BEFORE = 1.2,
  HIDDEN = 0.5;
const SUN = [-0.3807, 0.4568, 0.8037],
  DIRS = { vehicles: 'vehicles3d/', landmarks: 'landmarks3d/' };
const isPhone = () => Math.min(window.innerWidth, window.innerHeight) < 700,
  atMost = () => (isPhone() ? 48e6 : 140e6);
/** Of the ways over a bridge (LandmarkIndex.ways), light and dark. */
const WAYS: Record<string, [number, number]> = {
  ballast: [0.78, 0.145],
  rail: [0.64, 0.55],
  road: [1, 0.22],
  'road-edge': [0.808, 0.065],
  motorway: [1, 0.267],
  'motorway-edge': [0.737, 0.065],
  'rail-in-road': [0.68, 0.45],
};

type Range = { at: number; count: number };
type Kind = {
  file: string;
  cars: number[];
  state: 'none' | 'loading' | 'copying' | 'there' | 'broken';
  seen: number;
  tried: number;
  born: number;
  bytes: number;
  coming?: Extract<ModelAnswer, { kind: 'vehicle' }>;
  pages: WebGLTexture[];
  buffers: WebGLBuffer[];
};
/** A car as it is on the graphics chip: what is the same for all of its kind. */
type Car = { kind: Kind; head: VehicleCar | null; vao: WebGLVertexArrayObject[]; levels: Range[] };
type Mesh = { vao: WebGLVertexArrayObject; vb: WebGLBuffer; ib: WebGLBuffer; count: number; bytes: number };
type Standing = {
  entry: LandmarkEntry;
  keys: number[];
  head: Omit<LandmarkFile, 'body'> | null;
  meshes: (Mesh | null)[];
  deck: Deck | null;
  loading: boolean;
  retry: number;
  level: number;
  before: number;
  since: number;
  stands: boolean;
  off: number;
  offFor: string;
  seen: number;
};

const S = {
  gl: null as WebGL2RenderingContext | null,
  broken: false,
  worker: undefined as Worker | null | undefined,
  next: 1,
  model: null as Program | null,
  box: null as Program | null,
  shade: null as Program | null,
  landmark: null as Program | null,
  boxVao: null as WebGLVertexArrayObject | null,
  instances: null as WebGLBuffer | null,
  blank: null as WebGLTexture | null,
  fine: null as EXT_texture_filter_anisotropic | null,
  fleet: null as Fleet | null,
  index: null as VehicleIndex | null,
  kinds: [] as Kind[],
  cars: [] as Car[],
  standing: [] as Standing[],
  materials: [] as LandmarkMaterial[],
  tones: null as { look: Look; values: Float32Array } | null,
  bytes: 0,
  version: 0,
  drive: (() => null) as () => Traffic | null,
  slow: 1,
};
const waiting = new Map<number, (a: ModelAnswer) => void>(),
  local = new Float64Array(16);
const href = (path: string, hash: string) => new URL(`${path}?v=${hash.slice(0, 8)}`, document.baseURI).href;
export const stats = {
  traffic: null as Traffic | null,
  triangles: 0,
  whole: 0,
  simple: 0,
  plain: 0,
  draws: 0,
  landmarks: 0,
  bytes: () => S.bytes,
  loading: () => waiting.size,
  slow: () => S.slow,
  prepareMs: 0,
  drawMs: 0,
  carNames: () => S.fleet?.cars.map((c) => c.id),
  kinds: () => S.kinds.filter((k) => k.state === 'there').map((k) => k.file),
  standing: () => S.standing.filter((s) => s.stands).map((s) => `${s.entry.id}:${s.level}:${s.off.toFixed(2)}`),
};
(globalThis as { models3d?: typeof stats }).models3d = stats;

function worker(): Worker | null {
  if (S.worker !== undefined) return S.worker;
  try {
    S.worker =
      typeof __MODELS_WORKER__ === 'string' && window.Worker
        ? new Worker(new URL(__MODELS_WORKER__, document.baseURI))
        : null;
  } catch {
    S.worker = null;
  }
  if (S.worker)
    Object.assign(S.worker, {
      onmessage: ({ data }: MessageEvent<ModelAnswer>) =>
        ((then) => (waiting.delete(data.id), then?.(data)))(waiting.get(data.id)),
      onerror: (e: ErrorEvent) => (
        e.preventDefault(),
        S.worker?.terminate(),
        (S.worker = null),
        [...waiting].forEach(([id, then]) => then({ id, kind: 'error', error: 'the worker stopped' })),
        waiting.clear()
      ),
    });
  return S.worker;
}
type Unasked<T> = T extends unknown ? Omit<T, 'id'> : never;
function ask(what: Unasked<ModelAsk>, then: (a: ModelAnswer) => void): boolean {
  const w = worker(),
    id = S.next++;
  if (w) waiting.set(id, then), w.postMessage({ ...what, id });
  return !!w;
}
const json = <T>(path: string, cache: RequestCache = 'default') =>
  fetch(new URL(path, document.baseURI), { cache }).then((r) =>
    r.ok ? (r.json() as Promise<T>) : Promise.reject(new Error(`${path}: ${r.status}`)),
  );
let indexP: Promise<void> | null = null,
  triedAt = -Infinity;
function readIndex() {
  if (indexP || S.fleet || performance.now() - triedAt < AGAIN_MS) return;
  triedAt = performance.now();
  indexP = (async () => {
    const [index, land] = await Promise.all([
      json<VehicleIndex>(DIRS.vehicles + 'index.json', 'no-cache'),
      json<LandmarkIndex>(DIRS.landmarks + 'index.json', 'no-cache'),
    ]);
    const [list, table] = await Promise.all([
      json<{ cars: FleetCar[] }>(`${DIRS.vehicles}vehicles.json?v=${index.lists['vehicles.json'].slice(0, 8)}`),
      json<FleetTable>(`${DIRS.vehicles}fleet.json?v=${index.lists['fleet.json'].slice(0, 8)}`),
    ]);
    const by = new Map<string, Kind>();
    list.cars.forEach((c, n) => {
      const file = c.id.split('/')[0],
        kind =
          by.get(file) ??
          by
            .set(file, {
              file,
              cars: [],
              state: 'none',
              seen: -Infinity,
              tried: -Infinity,
              born: 0,
              bytes: 0,
              pages: [],
              buffers: [],
            })
            .get(file)!;
      kind.cars.push(n);
      S.cars.push({ kind, head: null, vao: [], levels: [] });
    });
    [S.index, S.kinds, S.materials, S.fleet] = [
      index,
      [...by.values()],
      land.materials.slice(0, GL.MATERIALS),
      new Fleet(list.cars, table),
    ];
    S.standing = land.landmarks.map((entry) => ({
      entry,
      keys: entry.replaces.map(buildingKey),
      head: null,
      meshes: [],
      deck: null,
      loading: false,
      retry: 0,
      level: -1,
      before: -1,
      since: 0,
      stands: false,
      off: 0,
      offFor: '',
      seen: 0,
    }));
    map.triggerRepaint();
  })()
    .catch((e: unknown) => console.warn('Vehicles and landmarks in 3D:', e))
    .finally(() => (indexP = null));
}
/** Which vehicles run on which line; null: not there yet. */
export const fleet = () => S.fleet;

// ---- The graphics chip ----------------------------------------------------------------------------------------------
const LANDMARK = [
  ...['u_matrix', 'u_sun', 'u_dark', 'u_eye', 'u_middle', 'u_tones', 'u_stretch', 'u_lift', 'u_wall', 'u_roof'],
  ...['u_shown', 'u_bridge'],
];
const FRAME = ['u_matrix', 'u_sun', 'u_dark', 'u_eye', 'u_depth', 'u_rise', 'u_before'];
function setup(g: WebGL2RenderingContext): boolean {
  if (S.box || S.broken || g.isContextLost()) return !!S.box;
  try {
    S.model = program(g, GL.MODEL_VS, GL.MODEL_FS, [...FRAME, 'u_size', 'u_turns', 'u_axle', 'u_page', 'u_fresh']);
    S.shade = program(g, GL.SHADE_VS, GL.SHADE_FS, FRAME);
    S.landmark = program(g, GL.LANDMARK_VS, GL.LANDMARK_FS, LANDMARK);
    S.box = program(g, GL.BOX_VS, GL.BOX_FS, [
      ...FRAME,
      'u_hidden',
      'u_lean',
      'u_round',
      'u_fresh',
      'u_size',
      'u_floor',
      'u_page',
      'u_side',
      'u_left',
      'u_ahead',
      'u_behind',
      'u_roofs',
    ]);
  } catch (e) {
    if (!g.isContextLost()) (S.broken = true), console.warn('Vehicles and landmarks in 3D: off for this visit:', e);
    return false;
  }
  [S.instances, S.boxVao, S.blank, S.fine] = [
    g.createBuffer(),
    g.createVertexArray(),
    g.createTexture(),
    g.getExtension('EXT_texture_filter_anisotropic'),
  ];
  g.bindVertexArray(S.boxVao);
  instanced(g);
  g.bindVertexArray(null);
  g.bindTexture(g.TEXTURE_2D, S.blank);
  g.texImage2D(g.TEXTURE_2D, 0, g.RGBA8, 1, 1, 0, g.RGBA, g.UNSIGNED_BYTE, new Uint8Array([204, 207, 209, 255]));
  g.texParameteri(g.TEXTURE_2D, g.TEXTURE_MIN_FILTER, g.NEAREST);
  return true;
}
/** A coach in the list of a frame: 48 bytes. */
const STRIDE = 48;
let room = new ArrayBuffer(STRIDE * 512),
  floats = new Float32Array(room),
  words = new Uint32Array(room),
  used = 0;
const instanced = (g: WebGL2RenderingContext) => {
  for (let i = 0; i < 5; i++) g.enableVertexAttribArray(i), g.vertexAttribDivisor(i, 1);
};
function point(g: WebGL2RenderingContext, from: number) {
  const at = from * STRIDE;
  g.vertexAttribPointer(0, 4, g.FLOAT, false, STRIDE, at);
  g.vertexAttribPointer(1, 4, g.FLOAT, false, STRIDE, at + 16);
  g.vertexAttribPointer(2, 4, g.UNSIGNED_BYTE, true, STRIDE, at + 32);
  g.vertexAttribIPointer(3, 1, g.UNSIGNED_INT, STRIDE, at + 36);
  g.vertexAttribPointer(4, 2, g.FLOAT, false, STRIDE, at + 40);
}
function put(c: Coach, share: number, there = c.there) {
  if ((used + 1) * STRIDE > room.byteLength) {
    const more = new ArrayBuffer(room.byteLength * 2);
    new Uint8Array(more).set(new Uint8Array(room));
    [room, floats, words] = [more, new Float32Array(more), new Uint32Array(more)];
  }
  const o = used++ * 12,
    a = Math.round(clamp(there, 0, 1) * 255);
  floats[o] = c.ax;
  floats[o + 1] = c.ay;
  floats[o + 2] = c.az;
  floats[o + 3] = c.width;
  floats[o + 4] = c.bx;
  floats[o + 5] = c.by;
  floats[o + 6] = c.bz;
  floats[o + 7] = c.height;
  words[o + 8] = ((c.colour >> 16) & 255) | (c.colour & 0xff00) | ((c.colour & 255) << 16) | (a << 24);
  words[o + 9] = c.flags;
  floats[o + 10] = c.link;
  floats[o + 11] = share;
}
function meshOf(g: WebGL2RenderingContext, s: Shape, corner: typeof LANDMARK_CORNER, first: number): Mesh {
  const vao = g.createVertexArray()!,
    vb = makeBuf(g, s.corners);
  g.bindVertexArray(vao);
  g.bindBuffer(g.ARRAY_BUFFER, vb);
  corner.attributes.forEach(
    (a, i) => (
      g.enableVertexAttribArray(first + i),
      g.vertexAttribPointer(first + i, a.size, g[a.type], a.normalized, corner.stride, a.offset)
    ),
  );
  const ib = makeBuf(g, s.numbers, g.ELEMENT_ARRAY_BUFFER);
  return (
    g.bindVertexArray(null), { vao, vb, ib, count: s.numbers.length, bytes: s.corners.length + s.numbers.byteLength }
  );
}
const dropMesh = (m: Mesh | null) => {
  if (m && S.gl) S.gl.deleteVertexArray(m.vao), S.gl.deleteBuffer(m.vb), S.gl.deleteBuffer(m.ib), (S.bytes -= m.bytes);
};

// ---- The vehicles' models: read when one is in the picture, given back when nobody has seen it for a while -----------
function leave(k: Kind) {
  const g = S.gl;
  for (const n of k.cars)
    S.cars[n].vao.forEach((v) => g?.deleteVertexArray(v)),
      Object.assign(S.cars[n], { head: null, vao: [], levels: [] });
  k.pages.forEach((t) => g?.deleteTexture(t));
  k.buffers.forEach((b) => g?.deleteBuffer(b));
  k.coming?.pages.forEach((p) => p.close());
  S.bytes -= k.bytes;
  Object.assign(k, { state: 'none', pages: [], buffers: [], bytes: 0, coming: undefined, tried: -Infinity });
}
/** Those seen now are read, two at a time; the ones nobody sees go when they are too many. */
function want(seen: Map<Kind, number>, now: number) {
  for (const k of seen.keys()) k.seen = now;
  if (S.bytes > atMost())
    for (const k of S.kinds
      .filter((x) => x.state === 'there' && now - x.seen > IDLE_MS)
      .sort((a, b) => a.seen - b.seen))
      if (S.bytes > atMost()) leave(k);
  let loading = S.kinds.reduce((n, k) => n + (k.state === 'loading' || k.state === 'copying' ? 1 : 0), 0);
  for (const [k] of [...seen].sort((a, b) => b[1] - a[1])) {
    if (loading >= 3) break;
    if ((k.state !== 'none' && !(k.state === 'broken' && now - k.tried > AGAIN_MS)) || S.bytes > atMost() * 1.25)
      continue;
    const note = S.index!.models[k.file],
      fails = () => void Object.assign(k, { state: 'broken', tried: performance.now() });
    if (!note) {
      fails();
      continue;
    }
    Object.assign(k, { state: 'loading', tried: now });
    loading++;
    const sent = ask(
      {
        kind: 'vehicle',
        url: href(`${DIRS.vehicles}${k.file}.bin`, note.hash),
        pages: note.pages.map((p, i) => href(`${DIRS.vehicles}${k.file}-${i}.webp`, p.hash)),
        side: isPhone() ? 512 : 1024,
      },
      (a) => {
        if (a.kind !== 'vehicle') return (fails(), a.kind === 'error' && console.warn('A vehicle in 3D:', a.error));
        Object.assign(k, { state: 'copying', coming: a });
        map.triggerRepaint();
      },
    );
    if (!sent) fails();
  }
}
/** Copies one page, or the shapes, of what has come: not more in one frame. */
function copy(g: WebGL2RenderingContext, now: number): boolean {
  const k = S.kinds.find((x) => x.state === 'copying'),
    c = k?.coming;
  if (!k || !c) return false;
  if (k.pages.length < c.pages.length) {
    const t = g.createTexture()!,
      p = c.pages[k.pages.length];
    g.bindTexture(g.TEXTURE_2D, t);
    g.pixelStorei(g.UNPACK_PREMULTIPLY_ALPHA_WEBGL, false);
    g.pixelStorei(g.UNPACK_FLIP_Y_WEBGL, false);
    g.texImage2D(g.TEXTURE_2D, 0, g.RGBA8, g.RGBA, g.UNSIGNED_BYTE, p);
    g.generateMipmap(g.TEXTURE_2D);
    for (const [name, v] of [
      [g.TEXTURE_MIN_FILTER, g.LINEAR_MIPMAP_LINEAR],
      [g.TEXTURE_MAG_FILTER, g.LINEAR],
      [g.TEXTURE_WRAP_S, g.CLAMP_TO_EDGE],
      [g.TEXTURE_WRAP_T, g.CLAMP_TO_EDGE],
    ] as const)
      g.texParameteri(g.TEXTURE_2D, name, v);
    if (S.fine) g.texParameteri(g.TEXTURE_2D, S.fine.TEXTURE_MAX_ANISOTROPY_EXT, 4);
    const bytes = Math.round((p.width * p.height * 16) / 3);
    [k.bytes, S.bytes] = [k.bytes + bytes, S.bytes + bytes];
    k.pages.push(t);
    p.close();
    return true;
  }
  c.cars.forEach((head, i) => {
    const n = k.cars.find((x) => S.fleet!.cars[x].id === `${k.file}/${head.name}`),
      car = n === undefined ? null : S.cars[n];
    if (!car) return;
    car.head = head;
    for (const s of c.shapes[i]) {
      const m = meshOf(g, s, VEHICLE_CORNER, 5);
      g.bindVertexArray(m.vao);
      instanced(g);
      g.bindVertexArray(null);
      car.vao.push(m.vao);
      car.levels.push({ at: 0, count: m.count });
      k.buffers.push(m.vb, m.ib);
      [k.bytes, S.bytes] = [k.bytes + m.bytes, S.bytes + m.bytes];
    }
  });
  Object.assign(k, { state: 'there', coming: undefined, born: now });
  return true;
}

// ---- What a frame draws ----------------------------------------------------------------------------------------------
type Draw = {
  car: number /** 0: all of its shape, 1: the simpler one, 2: its pictures on a box */;
  level: number;
  from: number;
  count: number;
};
type Lens = {
  m: Float64Array;
  matrix: Float32Array;
  sun: number[];
  dark: boolean;
  eye: [number, number, number];
  depth: number[];
  perPixel: number;
};
const F = {
  lens: null as Lens | null,
  rise: 1,
  draws: [] as Draw[],
  plain: [
    [0, 0],
    [0, 0],
  ] as Range2[],
  hidden: [
    [0, 0],
    [0, 0],
  ] as Range2[],
  shut: [
    [0, 0],
    [0, 0],
  ] as Range2[],
  shades: [0, 0] as Range2,
  land: [] as { s: Standing; level: number; shown: number; matrix: Float32Array; eye: number[] }[],
  lift: 0,
  moving: false,
};
type Range2 = [from: number, count: number];
const reach = { shaped: new Reach(), whole: new Reach() };
function mul(a: ArrayLike<number>, b: ArrayLike<number>): Float64Array {
  const o = new Float64Array(16);
  for (let c = 0; c < 4; c++)
    for (let r = 0; r < 4; r++)
      o[c * 4 + r] = a[r] * b[c * 4] + a[4 + r] * b[c * 4 + 1] + a[8 + r] * b[c * 4 + 2] + a[12 + r] * b[c * 4 + 3];
  return o;
}
const metreAt = (lat: number) => 1 / (EQUATOR_M * Math.cos((lat * Math.PI) / 180));
/** Metres round `zero` to the picture; where the eye is among them, and what a metre is in pixels of the screen at a metre from it. */
function lensAt(zero: LngLat, main: ArrayLike<number>, h: number): Lens {
  const k = metreAt(zero[1]),
    dark = currentTheme() === 'dark';
  local.set([k, 0, 0, 0, 0, -k, 0, 0, 0, 0, k, 0, mercX(zero[0]), mercY(zero[1]), 0, 1]);
  const m = mul(main, local),
    w = Math.hypot(m[3], m[7], m[11]),
    z = (m[2] * m[3] + m[6] * m[7] + m[10] * m[11]) / (w * w);
  const c = map.getCenter(),
    focal = h / 2 / Math.tan((map.getVerticalFieldOfView() * Math.PI) / 360),
    pitch = (map.getPitch() * Math.PI) / 180,
    turn = (map.getBearing() * Math.PI) / 180;
  const metre = metreAt(c.lat) * 512 * 2 ** map.getZoom(),
    d = map.getCanvas().clientHeight / 2 / Math.tan((map.getVerticalFieldOfView() * Math.PI) / 360) / metre,
    s = Math.sin(pitch) * d;
  const x = (mercX(c.lng) - mercX(zero[0])) / k,
    y = -(mercY(c.lat) - mercY(zero[1])) / k;
  return {
    m,
    matrix: new Float32Array(m),
    sun: [...SUN, dark ? 0.44 : 0.29],
    dark,
    eye: [x - Math.sin(turn) * s, y - Math.cos(turn) * s, map.getCenterElevation() + d * Math.cos(pitch)],
    depth: [z, m[14] - z * m[15], w, 0],
    perPixel: focal,
  };
}
const frameValues = (l: Lens, rise: number) => ({
  u_matrix: l.matrix,
  u_sun: l.sun,
  u_dark: +l.dark,
  u_eye: l.eye,
  u_depth: l.depth,
  u_rise: rise,
  u_before: BEFORE,
});
let picks: Int32Array = new Int32Array(0);
function prepareVehicles(g: WebGL2RenderingContext, main: ArrayLike<number>, now: number) {
  F.draws.length = used = 0;
  Object.assign(F, {
    plain: [
      [0, 0],
      [0, 0],
    ],
    hidden: [
      [0, 0],
      [0, 0],
    ],
    shut: [
      [0, 0],
      [0, 0],
    ],
    shades: [0, 0],
    lens: null,
  });
  Object.assign(stats, { whole: 0, simple: 0, plain: 0, triangles: 0 });
  const t = (stats.traffic = S.drive());
  if (!t?.coaches.length) return void want(new Map(), now);
  const lens = (F.lens = lensAt(t.zero, main, g.drawingBufferHeight)),
    m = lens.m,
    all = t.coaches,
    n = all.length;
  F.rise = t.rise;
  // Which are in the picture, and how large a metre of each is there. The nearest first: what is hidden is drawn once in each pixel.
  const seen: { c: Coach; w: number; near: number }[] = [];
  for (let i = 0; i < n; i++) {
    const c = all[i],
      x = (c.ax + c.bx) / 2,
      y = (c.ay + c.by) / 2,
      z = (c.az + c.bz) / 2,
      r = Math.hypot(c.bx - c.ax, c.by - c.ay) / 2 + c.width + c.height;
    const w = (m[3] * x + m[7] * y + m[11] * z + m[15]) / lens.depth[2],
      cx = (m[0] * x + m[4] * y + m[8] * z + m[12]) / lens.depth[2],
      cy = (m[1] * x + m[5] * y + m[9] * z + m[13]) / lens.depth[2];
    const wide = 1 + (lens.perPixel / g.drawingBufferWidth) * 2,
      high = 3.2;
    if (w > -r && Math.abs(cx) < w + r * wide && Math.abs(cy) < w + r * high)
      seen.push({ c, w, near: lens.perPixel / Math.max(1, w - r / 2) });
  }
  if (!seen.length) return void want(new Map(), now);
  seen.sort((a, b) => a.w - b.w);
  const kinds = new Map<Kind, number>(),
    groups = new Map<number, { c: Coach; share: number }[]>(),
    most = MOST.triangles * S.slow,
    draws = Math.round(MOST.draws * S.slow);
  const small = GL.boxTriangles(GL.ROUGH),
    large = GL.boxTriangles(GL.ROUND),
    plain: { c: Coach; share: number }[][] = [[], []];
  let triangles = seen.reduce((s, x) => s + (x.near > ROUNDER ? large : small) + 2, 0),
    shaped = 0,
    whole = 0;
  const left = Math.max(1, most - triangles),
    into = (key: number, c: Coach, share: number) =>
      (groups.get(key) ?? groups.set(key, []).get(key)!).push({ c, share });
  if (picks.length < n) picks = new Int32Array(n * 2);
  picks.fill(-1);
  for (const { c, near } of seen) {
    if (c.shut >= 1) continue;
    const there = c.there * (1 - c.shut),
      rough = near > ROUNDER ? 0 : 1,
      car = c.car >= 0 ? S.cars[c.car] : null;
    // (what is only half there gives its share to each of its two shapes)
    const as = (key: number, share: number) =>
      share !== 0 &&
      (key < 0 ? plain[rough].push({ c, share: Math.sign(share) * Math.abs(share) }) : into(key, c, share));
    if (car) kinds.set(car.kind, Math.max(kinds.get(car.kind) ?? 0, near));
    if (!car?.head) {
      stats.plain++;
      triangles += small;
      as(-1, there);
      continue;
    }
    const fine = reach.shaped.share(near, SHAPED),
      all_ = reach.whole.share(near, WHOLE),
      sizes = car.levels.map((l) => l.count / 3),
      key = c.car * 3;
    const wants = mixture(fine, all_);
    let cost = (wants.near > 0 ? sizes[0] : 0) + (wants.middle > 0 ? sizes[1] : 0) + (wants.box > 0 ? small : 0);
    shaped += wants.near + wants.middle > 0 ? cost : 0;
    if (wants.near > 0) whole += sizes[0];
    if (triangles + cost > most || groups.size >= draws) [wants.near, wants.middle, wants.box, cost] = [0, 0, 1, small];
    triangles += cost;
    if (wants.near > 0) stats.whole++;
    else if (wants.middle > 0) stats.simple++;
    else stats.plain++;
    // Between two shapes each pixel has one of them (`gone` in the shader): the finer one its share, the other what that leaves.
    if (there < 1) as(key + (wants.near >= 0.5 ? 0 : wants.near + wants.middle >= 0.5 ? 1 : 2), there);
    else if (wants.near > 0) as(key, wants.near), wants.middle > 0 && as(key + 1, -wants.near);
    else if (wants.middle > 0) as(key + 1, wants.middle), wants.box > 0 && as(key + 2, -wants.middle);
    else as(key + 2, 1);
  }
  want(kinds, now);
  const run = (list: Iterable<{ c: Coach; share: number; there?: number }>): Range2 => {
    const from = used;
    for (const x of list) put(x.c, x.share, x.there);
    return [from, used - from];
  };
  for (const [key, list] of groups)
    ((r) => F.draws.push({ car: Math.floor(key / 3), level: key % 3, from: r[0], count: r[1] }))(run(list));
  F.plain = [run(plain[0]), run([...plain[1], ...joints(all, seen)])];
  const pale = (x: { c: Coach }) => ({
    c: x.c,
    share: 1,
    there: x.c.flags & GL.ASIDE ? x.c.there : Math.min(1, x.c.there),
  });
  F.hidden = [
    run(seen.filter((x) => x.near > ROUNDER && x.c.shut < 1).map(pale)),
    run(seen.filter((x) => x.near <= ROUNDER && x.c.shut < 1).map(pale)),
  ];
  F.shut = [
    run(
      seen
        .filter((x) => x.near > ROUNDER && x.c.shut > 0)
        .map((x) => ({ c: x.c, share: 1, there: x.c.there * x.c.shut })),
    ),
    run(
      seen
        .filter((x) => x.near <= ROUNDER && x.c.shut > 0)
        .map((x) => ({ c: x.c, share: 1, there: x.c.there * x.c.shut })),
    ),
  ];
  F.shades = run(
    seen
      .filter((x) => x.c.shut < 1 && !(x.c.flags & (GL.JOINT | GL.DISC)))
      .map((x) => ({ c: x.c, share: 1, there: x.c.there * (1 - x.c.shut) })),
  );
  Object.assign(stats, { triangles, draws: groups.size });
  const a = reach.shaped.next(Math.max(shaped / left, groups.size / draws)),
    b = reach.whole.next(whole / (MOST.whole * S.slow));
  if (a || b) F.moving = true;
  g.bindBuffer(g.ARRAY_BUFFER, S.instances);
  g.bufferData(g.ARRAY_BUFFER, new Uint8Array(room, 0, used * STRIDE), g.STREAM_DRAW);
}
/** What joins a car that has its own shape to the next: into both of them, so that nothing opens in a bend. (Boxes go on into the next by themselves.) */
function* joints(all: Coach[], seen: { c: Coach; near: number }[]): Generator<{ c: Coach; share: number }> {
  const near = new Set(seen.filter((x) => x.near > SHAPED && x.c.shut < 1).map((x) => x.c));
  for (let i = 0; i + 1 < all.length; i++) {
    const a = all[i],
      b = all[i + 1];
    if (!(a.link > 0) || !near.has(a) || a.car < 0 || b.car < 0) continue;
    const p = joinOf(a),
      q = joinOf(b);
    if (!p || !q) continue;
    const low = Math.max(p[1], q[1]),
      high = Math.min(p[2], q[2]),
      wide = Math.min(p[0], q[0]),
      dx = b.ax - a.bx,
      dy = b.ay - a.by,
      dz = b.az - a.bz,
      l = Math.hypot(dx, dy, dz);
    if (!(wide > 0) || high <= low || l > 4 || l < 0.05) continue;
    const [ux, uy, uz] = [(dx / l) * 0.3, (dy / l) * 0.3, (dz / l) * 0.3];
    yield {
      share: a.there * (1 - a.shut),
      c: {
        ...a,
        ax: a.bx - ux,
        ay: a.by - uy,
        az: a.bz - uz + low,
        bx: b.ax + ux,
        by: b.ay + uy,
        bz: b.az + uz + low,
        width: wide,
        height: high - low,
        flags: GL.JOINT,
        link: 0,
        car: -1,
      },
    };
  }
}
/** How wide what joins a coach to the next one is, and from which height to which; as much wider and higher as the coach is drawn. */
function joinOf(c: Coach): [number, number, number] | null {
  const h = S.cars[c.car]?.head,
    up = h ? c.height / h.height : 1;
  return !h ? null : [(h.join[0] * c.width) / h.width, h.join[1] * up, h.join[2] * up];
}
function drawVehicles(g: WebGL2RenderingContext) {
  const l = F.lens;
  if (!l || !S.box || !S.model || !S.shade || !used) return;
  const values = frameValues(l, F.rise),
    first = F.hidden[0][1] + F.hidden[1][1] + F.shut[0][1] + F.shut[1][1];
  g.enable(g.DEPTH_TEST);
  g.enable(g.CULL_FACE);
  g.cullFace(g.BACK);
  g.frontFace(g.CCW);
  g.disable(g.SCISSOR_TEST);
  g.colorMask(true, true, true, true);
  g.bindBuffer(g.ARRAY_BUFFER, S.instances);
  g.activeTexture(g.TEXTURE0);
  const boxes = (runs: Range2[]) =>
    runs.forEach(([from, count], i) => {
      if (!count) return;
      const round = i ? GL.ROUGH : GL.ROUND;
      point(g, from);
      g.uniform1i(S.box!.u.u_round, round);
      g.drawArraysInstanced(g.TRIANGLES, 0, 3 * GL.boxTriangles(round), count);
    });
  // First what is hidden, or one train would shine through another; each pixel once, or a train would lie over itself.
  g.bindVertexArray(S.boxVao);
  if (first) {
    g.useProgram(S.box.p);
    setUniforms(g, S.box.u, { ...values, u_hidden: HIDDEN, u_fresh: 1, u_lean: 0, u_size: [1, 1, 1] });
    g.bindTexture(g.TEXTURE_2D, S.blank);
    g.depthMask(false);
    g.enable(g.BLEND);
    g.blendFuncSeparate(g.ONE, g.ONE_MINUS_SRC_ALPHA, g.ONE, g.ONE_MINUS_SRC_ALPHA);
    g.enable(g.STENCIL_TEST);
    g.stencilMask(0xff);
    g.clearStencil(0);
    g.clear(g.STENCIL_BUFFER_BIT);
    g.stencilFunc(g.NOTEQUAL, 1, 0xff);
    g.stencilOp(g.KEEP, g.KEEP, g.REPLACE);
    g.depthFunc(g.GREATER);
    if (F.rise > 0.3) boxes(F.hidden);
    g.depthFunc(g.ALWAYS);
    boxes(F.shut);
    g.disable(g.STENCIL_TEST);
  }
  g.depthFunc(g.LEQUAL);
  if (F.shades[1]) {
    g.disable(g.CULL_FACE);
    g.enable(g.BLEND);
    g.depthMask(false);
    g.blendFuncSeparate(g.SRC_ALPHA, g.ONE_MINUS_SRC_ALPHA, g.ONE, g.ONE_MINUS_SRC_ALPHA);
    g.useProgram(S.shade.p);
    setUniforms(g, S.shade.u, values);
    point(g, F.shades[0]);
    g.drawArraysInstanced(g.TRIANGLE_STRIP, 0, 4, F.shades[1]);
    g.enable(g.CULL_FACE);
  }
  g.disable(g.BLEND);
  g.depthMask(true);
  g.useProgram(S.box.p);
  setUniforms(g, S.box.u, { ...values, u_hidden: 0, u_fresh: 0, u_lean: 0, u_size: [1, 1, 1], u_floor: 0 });
  g.uniform1i(S.box.u.u_page, 0);
  g.bindTexture(g.TEXTURE_2D, S.blank);
  boxes(F.plain);
  const now = performance.now(),
    four = (r?: number[]) => r ?? [0, 0, 0, 0];
  const freshOf = (k: Kind) => ((f) => (f < 1 && (F.moving = true), f))(Math.min(1, (now - k.born) / COMES_MS));
  for (const d of F.draws)
    if (d.level === 2) {
      const { head: h, kind } = S.cars[d.car];
      if (!h) continue;
      g.bindTexture(g.TEXTURE_2D, kind.pages[h.page]);
      setUniforms(g, S.box.u, {
        u_fresh: freshOf(kind),
        u_lean: h.lean,
        u_size: [h.length, h.width, h.height],
        u_floor: h.floor,
        u_side: h.faces.side,
        u_left: h.faces.left ?? h.faces.side,
        u_ahead: four(h.faces.front),
        u_behind: four(h.faces.rear),
        u_roofs: h.faces.roof,
      });
      boxes([
        [0, 0],
        [d.from, d.count],
      ]);
    }
  let begun = false;
  for (const d of F.draws)
    if (d.level < 2) {
      const { head: h, kind, vao, levels } = S.cars[d.car];
      if (!h || !vao[d.level]) continue;
      if (!begun) {
        g.useProgram(S.model.p);
        setUniforms(g, S.model.u, values);
        g.uniform1i(S.model.u.u_page, 0);
        begun = true;
      }
      g.bindTexture(g.TEXTURE_2D, kind.pages[h.page]);
      setUniforms(g, S.model.u, {
        u_fresh: freshOf(kind),
        u_size: [h.length, h.width, h.height],
        u_turns: [...(h.turns?.x ?? []), 0, 0, 0, 0].slice(0, 4),
        u_axle: h.turns?.z ?? 0,
      });
      g.bindVertexArray(vao[d.level]);
      g.bindBuffer(g.ARRAY_BUFFER, S.instances);
      point(g, d.from);
      g.drawElementsInstanced(g.TRIANGLES, levels[d.level].count, g.UNSIGNED_SHORT, 0, d.count);
    }
  g.bindVertexArray(null);
}

// ---- The landmarks ---------------------------------------------------------------------------------------------------
/** The app's `LandmarkFile.stretch`: a true metre there to the map's own. */
function stretch(lat: number): [number, number] {
  const e2 = 0.0066943799901413165,
    w = 1 - e2 * Math.sin((lat * Math.PI) / 180) ** 2;
  return [Math.sqrt(w), (w * Math.sqrt(w)) / (1 - e2)];
}
type Look = ReturnType<typeof lookNow>;
/** Asphalt and ballast as the photo has them, of the light map's. */
const WAY_ON_PHOTO = 0.58;
function tones(look: Look, dark: boolean): Float32Array {
  if (S.tones?.look === look) return S.tones.values;
  const values = new Float32Array(GL.MATERIALS * 4),
    grey = (hex: string) =>
      [0.3, 0.59, 0.11].reduce((s, k, i) => s + (k * parseInt(hex.slice(1 + 2 * i, 3 + 2 * i), 16)) / 255, 0);
  // A landmark is built of what its neighbours are built of: stone and roofs take the houses' two tones, a joint or a frame a little lighter or darker.
  S.materials.forEach((m, i) => {
    const own = WAYS[m.name]?.[+dark],
      way = own && look === ON_PHOTO ? own * WAY_ON_PHOTO : own,
      light = grey(m.light),
      plain = light > 0.86,
      c = way ?? (plain ? Math.min(1.03, 1 + (light - 0.935) * 0.6) : grey(dark ? m.dark : m.light));
    values.set([c, c, c, way !== undefined ? -1 : +plain], i * 4);
  });
  return (S.tones = { look, values }).values;
}
function goes(s: Standing) {
  if (s.stands) replaceHouses(s.keys, false), S.version++;
  s.meshes.forEach(dropMesh);
  Object.assign(s, { stands: false, meshes: [], level: -1, before: -1, head: null, deck: null });
}
function loadLandmark(s: Standing, level: number, now: number) {
  if (s.loading || now < s.retry) return;
  s.loading = ask(
    {
      kind: 'landmark',
      url: href(`${DIRS.landmarks}${s.entry.id}.bin`, s.entry.hash),
      level,
      ways: s.entry.bridge ? S.materials.flatMap((m, i) => (WAYS[m.name] ? [i] : [])) : [],
    },
    (a) => {
      s.loading = false;
      if (a.kind !== 'landmark' || !S.gl || S.gl.isContextLost()) return void (s.retry = performance.now() + AGAIN_MS);
      if (!s.head) Object.assign(s, { head: a.head, meshes: a.head.levels.map(() => null) });
      if (a.deck) s.deck = a.deck;
      if (s.meshes[a.level]) return;
      const m = (s.meshes[a.level] = meshOf(S.gl, a.shape, LANDMARK_CORNER, 0));
      S.bytes += m.bytes;
      map.triggerRepaint();
    },
  );
  if (!s.loading) s.retry = Infinity;
}
/** The land in the browser is not quite as high as the app's: a landmark goes up or down with it, as far as that is a matter of metres; a bridge hangs between two banks and stays. */
function offOf(s: Standing): number {
  const key = `${Math.floor(performance.now() / 1500)}`;
  if (s.offFor === key || !map.terrain) return s.off;
  s.offFor = key;
  const e = s.entry,
    view = view3D(),
    land = view ? (drawnLand()?.(mercX(e.lon), mercY(e.lat)) ?? groundAt(view, [e.lon, e.lat])) : 0;
  return (s.off = e.bridge || !land ? 0 : clamp(land - e.foot, -4, 4));
}
function prepareLandmarks(g: WebGL2RenderingContext, main: ArrayLike<number>, now: number) {
  F.land.length = 0;
  F.lift = map.terrain ? ramp(map.getPitch(), 3, 16) : 0;
  stats.landmarks = 0;
  if (F.lift < 0.01) {
    for (const s of S.standing) if (s.stands) goes(s);
    return;
  }
  const focal = map.getCanvas().clientHeight / 2 / Math.tan((map.getVerticalFieldOfView() * Math.PI) / 360),
    c = map.getCenter();
  for (const s of S.standing) {
    const e = s.entry,
      reachesTo = Math.hypot((e.lon - c.lng) * 76000, (e.lat - c.lat) * 111000);
    // (most of them are in another town)
    if (reachesTo > 30000 && !s.stands) continue;
    const l = lensAt([e.lon, e.lat], main, g.drawingBufferHeight),
      away = Math.max(1, Math.hypot(Math.max(0, Math.hypot(l.eye[0], l.eye[1]) - e.reach), l.eye[2] - e.foot));
    const tall = ((e.top - e.foot) * focal) / away,
      m = l.m,
      z = (e.foot + e.top) / 2,
      r = Math.hypot(e.reach, (e.top - e.foot) / 2),
      W = l.depth[2];
    if (tall < SMALLEST * (s.stands ? 0.85 : 1)) {
      if (s.stands || s.head) goes(s);
      continue;
    }
    const w = (m[11] * z + m[15]) / W,
      seen =
        w > -r &&
        Math.abs((m[8] * z + m[12]) / W) < w + r * (1 + (l.perPixel / g.drawingBufferWidth) * 2) &&
        Math.abs((m[9] * z + m[13]) / W) < w + r * 3.2;
    if (seen) s.seen = now;
    if (!s.head) {
      if (seen) loadLandmark(s, -1, now);
      continue;
    }
    const last = s.head.levels.length - 1;
    let best = 0;
    for (let k = last; k > 0; k--)
      if ((s.head.levels[k].error * focal) / away <= (OFF * (s.level >= k ? 1.1 : 0.9)) / S.slow) {
        best = k;
        break;
      }
    if (seen && !s.meshes[best]) loadLandmark(s, best, now);
    const there = s.meshes.flatMap((x, k) => (x ? [k] : [])),
      level = there.reduce((a, b) => (Math.abs(b - best) < Math.abs(a - best) ? b : a), there[0]);
    if (level === undefined) continue;
    // At once, not in a fade: it takes the plain one's place in this very frame.
    if (!s.stands) Object.assign(s, { stands: true, level, before: -1 }), replaceHouses(s.keys, true), S.version++;
    else if (level !== s.level) Object.assign(s, { before: s.level, level, since: now });
    const t = s.before < 0 ? 1 : Math.min(1, (now - s.since) / FADE_MS);
    if (t >= 1) {
      s.before = -1;
      if (level === best && now - s.seen > IDLE_MS)
        s.meshes.forEach((x, k) => k !== level && k !== last && x && (dropMesh(x), (s.meshes[k] = null)));
    } else F.moving = true;
    if (!seen) continue;
    offOf(s);
    stats.landmarks++;
    const add = (k: number, shown: number) =>
      k >= 0 && s.meshes[k] && F.land.push({ s, level: k, shown, matrix: l.matrix, eye: l.eye });
    // (one that stands over the level that is looked at goes as a whole, not only what of it is over that)
    const cut = !e.bridge && isCutAt([e.lon, e.lat]) ? cutNow() : null;
    if (cut) cut.share < 1 && !(cut.was && cut.now) && add(s.level, cut.now ? -cut.share : cut.share);
    else {
      add(s.level, t);
      if (t < 1) add(s.before, -t);
    }
  }
}
function drawLandmarks(g: WebGL2RenderingContext) {
  if (!F.land.length || !S.landmark) return;
  const look = lookNow(),
    dark = look.roof[0] < 0.5,
    p = twin(g, 'the landmarks', S.landmark, (cut) =>
      program(g, GL.LANDMARK_VS, pixelwise(GL.LANDMARK_FS, 'v_p.xy'), [...LANDMARK, ...cut]),
    ),
    u = p.u; // (over the satellite map they are light in both themes, as the houses are)
  g.enable(g.DEPTH_TEST);
  g.depthFunc(g.LEQUAL);
  g.depthMask(true);
  g.enable(g.CULL_FACE);
  g.cullFace(g.BACK);
  g.frontFace(g.CCW);
  [g.BLEND, g.STENCIL_TEST, g.SCISSOR_TEST].forEach((c) => g.disable(c));
  g.useProgram(p.p);
  bindCut(g, p);
  setUniforms(g, u, { u_sun: [...SUN, dark ? 0.44 : 0.29], u_dark: +dark, u_wall: look.wall, u_roof: look.roof });
  g.uniform4fv(u.u_tones, tones(look, dark));
  for (const { s, level, shown, matrix, eye } of F.land) {
    const h = s.head!,
      m = s.meshes[level]!;
    setUniforms(g, u, {
      u_matrix: matrix,
      u_eye: eye,
      u_middle: [...h.middle, h.step],
      u_stretch: [...stretch(h.lat), s.entry.bridge ? 0.00002 : 0],
      u_lift: [h.foot, F.lift, s.off],
      u_shown: shown,
      u_bridge: +!!s.entry.bridge,
    });
    aim(g, p, [s.entry.lon, s.entry.lat]);
    g.bindVertexArray(m.vao);
    g.drawElements(g.TRIANGLES, m.count, g.UNSIGNED_SHORT, 0);
  }
  g.bindVertexArray(null);
}
/** Goes up by one when a landmark comes or goes: what stands on it, or instead of it, is to be asked anew. */
export const standingVersion = () => S.version;
/** The way over a landmark's bridge at a place, metres above the sea; null: none stands there. */
export function landmarkDeck(p: LngLat): number | null {
  for (const s of S.standing)
    if (s.stands && s.deck) {
      const k = metreAt(s.entry.lat),
        [sx, sy] = stretch(s.entry.lat),
        d = s.deck,
        x = (mercX(p[0]) - mercX(s.entry.lon)) / k / sx,
        y = -(mercY(p[1]) - mercY(s.entry.lat)) / k / sy;
      const i = Math.round((x - d.x) / d.cell),
        j = Math.round((y - d.y) / d.cell),
        z = i < 0 || j < 0 || i >= d.wide || j >= d.high ? NaN : d.z[j * d.wide + i];
      if (z === z) return z;
    }
  return null;
}

const given = new WeakMap<Bridge, { version: number; gone: boolean }>();
/** Whether a landmark stands for this bridge of the map's own: most of its way goes over it. */
function standsFor(b: Bridge): boolean {
  const had = given.get(b);
  if (had?.version === S.version) return had.gone;
  const len = b.along[b.along.length - 1],
    n = Math.max(4, Math.min(24, Math.round(len / 10)));
  let on = 0;
  for (let i = 0; i < n; i++) if (landmarkDeck(pointAtKm(b.pts, b.along, (len * (i + 0.5)) / n)) !== null) on++;
  return (given.set(b, { version: S.version, gone: on > n * 0.5 }), on > n * 0.5);
}

// ---- The two layers --------------------------------------------------------------------------------------------------
/** Of what there may be at each level of the look's one rule for slow frames (map13-pace.ts). */
const SHARES = [1, 0.7, 0.45, 0.25];
const gone = () => {
  for (const k of S.kinds) if (k.state === 'there' || k.state === 'copying') leave(k);
  for (const s of S.standing)
    s.stands && replaceHouses(s.keys, false),
      Object.assign(s, { stands: false, meshes: [], level: -1, before: -1, head: null, deck: null });
  Object.assign(S, {
    model: null,
    box: null,
    shade: null,
    landmark: null,
    boxVao: null,
    instances: null,
    blank: null,
    bytes: 0,
  });
};
type Drawing = (g: WebGL2RenderingContext, main: ArrayLike<number>, now: number) => void;
/** It is drawn within the map's own picture: what goes wrong here would leave the map without that picture and every one after it. So for this visit it is off, the houses come back
 *  and the canvas draws the vehicles (`canDraw`). */
const safely =
  (draw: Drawing) => (gl: WebGLRenderingContext | WebGL2RenderingContext, args: maplibregl.CustomRenderMethodInput) => {
    if (S.broken) return;
    try {
      draw(gl as WebGL2RenderingContext, args.defaultProjectionData.mainMatrix, performance.now());
    } catch (e) {
      if (gl.isContextLost()) return;
      S.broken = true;
      console.warn('Vehicles and landmarks in 3D: off for this visit:', e);
      try {
        gone();
      } catch {}
      S.version++;
      map.triggerRepaint();
    }
  };
const layers: maplibregl.CustomLayerInterface[] = [
  {
    id: LANDMARKS,
    type: 'custom',
    renderingMode: '3d',
    onAdd: (_m, g) => {
      if (S.gl !== g || g.isContextLost() || (S.instances && !(g as WebGL2RenderingContext).isBuffer(S.instances)))
        gone();
      S.gl = g as WebGL2RenderingContext;
    },
    prerender: safely((g, main, now) => {
      F.moving = false;
      S.slow = SHARES[level()];
      if (!setup(g)) return;
      readIndex();
      if (S.fleet && copy(g, now)) F.moving = true;
      prepareLandmarks(g, main, now);
      stats.prepareMs = performance.now() - now;
    }),
    render: safely((g) => drawLandmarks(g)),
  },
  {
    id: VEHICLES,
    type: 'custom',
    renderingMode: '3d',
    prerender: safely((g, main, now) => {
      if (S.box) prepareVehicles(g, main, now);
      stats.prepareMs += performance.now() - now;
    }),
    render: safely((g, _main, now) => {
      drawVehicles(g);
      stats.drawMs = performance.now() - now;
      if (F.moving) map.triggerRepaint();
    }),
  },
];
/** How much of their height vehicles have at this tilt. */
export const riseAt = (pitch: number) => ramp(pitch, 3, 16);
export { drawnLand, MeetingLayout, Rooms, Tunnels, coachesOf, drawnWidth, round };
/** Whether the vehicles are this layer's to draw. */
export const canDraw = () => !S.broken && !!S.box && !!map.getLayer(VEHICLES);
/** Names that lie on the ground (map-style.ts), the lowest ones: vehicles drive over them. */
const GROUND_NAMES = ['tunnel-portals', 'contour_line_pt', 'spot_elevation', 'transportation_label'];
/** The landmarks come before the bridges and houses (which move by themselves: buildings.ts, bridge-layer.ts), the vehicles after all that is solid, and after the lines seen through houses. */
function addLayers() {
  try {
    if (!map.getSource('route')) return;
    const order = map.getLayersOrder(),
      solid = order.find((id) => id === BRIDGES || id === HOUSES) ?? overDraped();
    if (!map.getLayer(LANDMARKS)) map.addLayer(layers[0], solid);
    else if (solid && order.indexOf(LANDMARKS) > order.indexOf(solid)) map.moveLayer(LANDMARKS, solid);
    // (`next`: what is above the houses, the lines seen through them and the names on the ground)
    const last = Math.max(...[XRAY_LAYER, HOUSES, BRIDGES, ...GROUND_NAMES].map((id) => order.indexOf(id))),
      next = last < 0 ? overDraped() : order.slice(last + 1).find((id) => id !== VEHICLES);
    if (!map.getLayer(VEHICLES)) map.addLayer(layers[1], next);
    else if (order.indexOf(VEHICLES) < last || (next && order.indexOf(VEHICLES) > order.indexOf(next)))
      map.moveLayer(VEHICLES, next);
  } catch {}
}
export function start(drive: () => Traffic | null) {
  S.drive = drive;
  bridgesGiveWay(standsFor);
  map.on('styledata', addLayers);
  addLayers();
  readIndex();
  map.triggerRepaint();
}
