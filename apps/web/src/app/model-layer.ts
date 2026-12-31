// The new look's landmarks (?look=13) as a WebGL layer of the map, with its depth: houses, roofs, bridges and land hide them pixel by pixel.
// How they look and when which shape is drawn is the iPhone app's (apps/ios/docs/landmarks.md; LandmarkPart.swift). See docs/models-3d.md.
import type * as maplibregl from 'maplibre-gl';
import { overlay as map } from './overlay.ts';
import type { Bridge } from '../bridge-decks.ts';
import { clamp, EQUATOR_M, mercX, mercY, pointAtKm } from '../geo.ts';
import { MODEL_LAYERS, drawnLand, overDraped, ramp } from './terrain.ts';
import { ON_PHOTO, lookNow, makeBuf, program, setUniforms, type Program } from './gl-layer.ts';
import { LAYER as HOUSES, replaceHouses } from './scenery.ts';
import { LAYER as BRIDGES, bridgesGiveWay } from './bridge-layer.ts';
import { groundAt, view3D } from './vehicle-3d.ts';
import { level } from './map13-pace.ts';
import {
  LANDMARK_CORNER,
  type LandmarkEntry,
  type LandmarkIndex,
  type LandmarkMaterial,
  type LandmarkFile,
  type Shape,
} from './model-format.ts';
import type { Deck, ModelAnswer, ModelAsk } from './models-worker.ts';
import * as GL from './model-shaders.ts';
import { aim, bindCut, cutNow, isCutAt, pixelwise, twin } from './levels/cut.ts';
declare const __MODELS_WORKER__: string | undefined;

export const [LANDMARKS] = MODEL_LAYERS;
const IDLE_MS = 6000,
  AGAIN_MS = 30_000,
  FADE_MS = 250,
  SMALLEST = 12,
  OFF = 0.6;
const SUN = [-0.3807, 0.4568, 0.8037],
  DIR = 'landmarks3d/';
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

type Mesh = { vao: WebGLVertexArrayObject; vb: WebGLBuffer; ib: WebGLBuffer; count: number; bytes: number };
type Standing = {
  entry: LandmarkEntry;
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
  landmark: null as Program | null,
  standing: [] as Standing[],
  materials: [] as LandmarkMaterial[],
  tones: null as { look: Look; values: Float32Array } | null,
  bytes: 0,
  version: 0,
  slow: 1,
};
const waiting = new Map<number, (a: ModelAnswer) => void>(),
  local = new Float64Array(16);
const href = (path: string, hash: string) => new URL(`${path}?v=${hash.slice(0, 8)}`, document.baseURI).href;
export const stats = {
  landmarks: 0,
  bytes: () => S.bytes,
  loading: () => waiting.size,
  slow: () => S.slow,
  prepareMs: 0,
  drawMs: 0,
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
  if (indexP || S.standing.length || performance.now() - triedAt < AGAIN_MS) return;
  triedAt = performance.now();
  indexP = (async () => {
    const land = await json<LandmarkIndex>(DIR + 'index.json', 'no-cache');
    S.materials = land.materials.slice(0, GL.MATERIALS);
    S.standing = land.landmarks.map((entry) => ({
      entry,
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
    .catch((e: unknown) => console.warn('Landmarks in 3D:', e))
    .finally(() => (indexP = null));
}

// ---- The graphics chip ----------------------------------------------------------------------------------------------
const LANDMARK = [
  ...['u_matrix', 'u_sun', 'u_dark', 'u_eye', 'u_middle', 'u_tones', 'u_stretch', 'u_lift', 'u_wall', 'u_roof'],
  ...['u_shown', 'u_bridge'],
];
function setup(g: WebGL2RenderingContext): boolean {
  if (S.landmark || S.broken || g.isContextLost()) return !!S.landmark;
  try {
    S.landmark = program(g, GL.LANDMARK_VS, GL.LANDMARK_FS, LANDMARK);
  } catch (e) {
    if (!g.isContextLost()) (S.broken = true), console.warn('Landmarks in 3D: off for this visit:', e);
    return false;
  }
  return true;
}
function meshOf(g: WebGL2RenderingContext, s: Shape): Mesh {
  const vao = g.createVertexArray()!,
    vb = makeBuf(g, s.corners);
  g.bindVertexArray(vao);
  g.bindBuffer(g.ARRAY_BUFFER, vb);
  LANDMARK_CORNER.attributes.forEach(
    (a, i) => (
      g.enableVertexAttribArray(i),
      g.vertexAttribPointer(i, a.size, g[a.type], a.normalized, LANDMARK_CORNER.stride, a.offset)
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

// ---- What a frame draws ----------------------------------------------------------------------------------------------
type Lens = {
  m: Float64Array;
  matrix: Float32Array;
  eye: [number, number, number];
  w: number;
  perPixel: number;
};
const F = {
  land: [] as { s: Standing; level: number; shown: number; matrix: Float32Array; eye: number[] }[],
  lift: 0,
  moving: false,
};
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
  const k = metreAt(zero[1]);
  local.set([k, 0, 0, 0, 0, -k, 0, 0, 0, 0, k, 0, mercX(zero[0]), mercY(zero[1]), 0, 1]);
  const m = mul(main, local);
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
    eye: [x - Math.sin(turn) * s, y - Math.cos(turn) * s, map.getCenterElevation() + d * Math.cos(pitch)],
    w: Math.hypot(m[3], m[7], m[11]),
    perPixel: focal,
  };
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
  if (s.stands) replaceHouses(s.entry.replaces, false), S.version++;
  s.meshes.forEach(dropMesh);
  Object.assign(s, { stands: false, meshes: [], level: -1, before: -1, head: null, deck: null });
}
function loadLandmark(s: Standing, level: number, now: number) {
  if (s.loading || now < s.retry) return;
  s.loading = ask(
    {
      kind: 'landmark',
      url: href(`${DIR}${s.entry.id}.bin`, s.entry.hash),
      level,
      ways: s.entry.bridge ? S.materials.flatMap((m, i) => (WAYS[m.name] ? [i] : [])) : [],
    },
    (a) => {
      s.loading = false;
      if (a.kind !== 'landmark' || !S.gl || S.gl.isContextLost()) return void (s.retry = performance.now() + AGAIN_MS);
      if (!s.head) Object.assign(s, { head: a.head, meshes: a.head.levels.map(() => null) });
      if (a.deck) s.deck = a.deck;
      if (s.meshes[a.level]) return;
      const m = (s.meshes[a.level] = meshOf(S.gl, a.shape));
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
      W = l.w;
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
    if (!s.stands)
      Object.assign(s, { stands: true, level, before: -1 }), replaceHouses(s.entry.replaces, true), S.version++;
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

// ---- The layer --------------------------------------------------------------------------------------------------
/** Of what there may be at each level of the look's one rule for slow frames (map13-pace.ts). */
const SHARES = [1, 0.7, 0.45, 0.25];
const gone = () => {
  for (const s of S.standing)
    s.stands && replaceHouses(s.entry.replaces, false),
      Object.assign(s, { stands: false, meshes: [], level: -1, before: -1, head: null, deck: null });
  Object.assign(S, { landmark: null, bytes: 0 });
};
type Drawing = (g: WebGL2RenderingContext, main: ArrayLike<number>, now: number) => void;
/** It is drawn within the map's own picture: what goes wrong here would leave the map without that picture and every one after it. So for this visit it is off, and the houses come back. */
const safely =
  (draw: Drawing) => (gl: WebGLRenderingContext | WebGL2RenderingContext, args: maplibregl.CustomRenderMethodInput) => {
    if (S.broken) return;
    try {
      draw(gl as WebGL2RenderingContext, args.defaultProjectionData.mainMatrix, performance.now());
    } catch (e) {
      if (gl.isContextLost()) return;
      S.broken = true;
      console.warn('Landmarks in 3D: off for this visit:', e);
      try {
        gone();
      } catch {}
      S.version++;
      map.triggerRepaint();
    }
  };
const layer: maplibregl.CustomLayerInterface = {
  id: LANDMARKS,
  type: 'custom',
  renderingMode: '3d',
  onAdd: (_m, g) => {
    const p = S.landmark?.p;
    if (S.gl !== g || g.isContextLost() || (p && !g.isProgram(p))) gone();
    S.gl = g as WebGL2RenderingContext;
  },
  prerender: safely((g, main, now) => {
    F.moving = false;
    S.slow = SHARES[level()];
    if (!setup(g)) return;
    readIndex();
    prepareLandmarks(g, main, now);
    stats.prepareMs = performance.now() - now;
  }),
  render: safely((g, _main, now) => {
    drawLandmarks(g);
    stats.drawMs = performance.now() - now;
    if (F.moving) map.triggerRepaint();
  }),
};
/** It comes before the bridges and houses, which move by themselves (scenery.ts, bridge-layer.ts). */
function addLayer() {
  try {
    if (!map.style?._loaded) return;
    const order = map.getLayersOrder(),
      solid = order.find((id) => id === BRIDGES || id === HOUSES) ?? overDraped();
    if (!map.getLayer(LANDMARKS)) map.addLayer(layer, solid);
    else if (solid && order.indexOf(LANDMARKS) > order.indexOf(solid)) map.moveLayer(LANDMARKS, solid);
  } catch {}
}
export function start() {
  bridgesGiveWay(standsFor);
  map.on('styledata', addLayer);
  addLayer();
  readIndex();
  map.triggerRepaint();
}
