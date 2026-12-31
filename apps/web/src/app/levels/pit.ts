// The levels of one station on the map, one of them at a time, after the iPhone's LevelPart.swift (docs/station-levels-web.md): three WebGL layers of the map, with its depth.
// `levels` comes after all that stands on the land. Where one looks into the station it makes room (its depth is as far away as can be), and draws the level there: its floor, walls, stairs and tracks, the ground round
// them, and the cut through the land. `levels-front`, after the vehicles, draws the land before it, through which the floor shines; `levels-land` comes before all that stands on the land, and keeps the land's
// picture for that.
import * as maplibregl from 'maplibre-gl';
import { overlay as map } from '../overlay.ts';
import { mercX, mercY, mercatorLngLat, type LngLat } from '../../geo.ts';
import { currentTheme } from '../../theme.ts';
import { drawnLand, drawnLandVersion, overDraped, ramp } from '../terrain.ts';
import { ease, eye, makeBuf, makeVao, placeAt, program, setUniforms, type Program } from '../gl-layer.ts';
import { EARTH_M, setCut, type Cut } from './cut.ts';
import { fieldsOf, type Field, type P } from './field.ts';
import { isOff, rimOf, type Rim } from './rim.ts';
import { seaOf, type Scene } from './scene.ts';
import * as GL from './shaders.ts';
import type { Open } from './sight.ts';
import { STRIDE, TONES, toneColours } from './tones.ts';

export const LEVELS = 'levels',
  LEVELS_LAND = 'levels-land',
  LEVELS_FRONT = 'levels-front';
/** Milliseconds one level takes to go over into another, and how far all round steps back. */
const TAKES = 450,
  DIM = 0.5,
  /** Metres between two points of the land that makes room. */
  LAND_STEP = 5,
  SUN = [-0.3807, 0.4568, 0.8037],
  LOOK = {
    light: { haze: [0xed / 255, 0xf1 / 255, 0xf3 / 255, 38_000], shade: 0.19, sun: 0.29 },
    dark: { haze: [0x16 / 255, 0x17 / 255, 0x17 / 255, 30_000], shade: 0.4, sun: 0.44 },
  };
const [SOIL, EARTH] = [TONES.indexOf('soil'), TONES.indexOf('earth')];

type Mesh = { vao: WebGLVertexArrayObject; vb: WebGLBuffer; ib: WebGLBuffer; count: number };
type Around = { rim: Rim; edge: Mesh | null; land: Mesh | null; version: string };
/** A station on the graphics chip. */
interface Standing {
  scene: Scene;
  fields: Field[];
  /** The outlines of its floors, as they were asked for. */
  rings: LngLat[][][];
  /** Metres above the sea of its level 0 on the map as it lies now, and for which land that is. */
  sea: number;
  seaFor: string;
  body: Mesh | null;
  masks: WebGLTexture | null;
  around: Map<number, Around>;
}
type Programs = Record<'level' | 'glass' | 'rim' | 'front' | 'plane' | 'land' | 'veil', Program>;
const S = {
  gl: null as WebGL2RenderingContext | null,
  broken: false,
  prog: null as Programs | null,
  wanted: { scene: null as Scene | null, floor: null as number | null },
  standing: null as Standing | null,
  was: null as number | null,
  now: null as number | null,
  share: 1,
  /** How far one has gone into the station, 0…1: all round it steps back by that. */
  depth: 0,
  at: 0,
  picture: null as { tex: WebGLTexture; w: number; h: number } | null,
};
/** What the layers draw in this frame. */
const F = {
  on: false,
  share: 1,
  matrix: new Float32Array(16),
  eye: [0, 0, 0] as [number, number, number],
  rise: 1,
  focal: 1,
};
const calm = () => matchMedia('(prefers-reduced-motion: reduce)').matches,
  told = new Set<() => void>();
export const stats = { ms: 0, frames: 0, triangles: 0, madeMs: 0, bytes: 0 };
(globalThis as { levels3d?: typeof stats }).levels3d = stats;

// What is wanted

/** The station that is near; null: none. */
export function stand(scene: Scene | null) {
  if (scene?.key === S.wanted.scene?.key) return;
  S.wanted = { scene, floor: null };
  if (scene) addLayers();
  map.triggerRepaint();
}
/** One of its floors; null: the station as it is seen from outside. */
export function show(floor: number | null) {
  S.wanted.floor = floor;
  map.triggerRepaint();
}
/** Another level is in the picture, or on its way into it. */
export const onShown = (fn: () => void) => void told.add(fn);
export const isBroken = () => S.broken;
/** The one in the picture, or on its way into it. */
export function shown(): { scene: Scene; floor: number } | null {
  const s = S.standing;
  return s && S.now !== null ? { scene: s.scene, floor: S.now } : null;
}
/** Those that are open or close, that which is looked at first; null: none. `isNew`: it goes over from one to the other. */
export function open() {
  const s = S.standing,
    share = ease(S.share),
    of = (floor: number | null, share: number): Open[] => (floor === null || share <= 0 ? [] : [{ floor, share }]);
  if (!s) return null;
  // (the one that is looked at also before anything of it is open)
  const now = S.now === null ? [] : [{ floor: S.now, share }],
    levels = [...now, ...of(S.was, 1 - share)];
  return levels.length ? { scene: s.scene, sea: s.sea, levels, isLeaving: !now.length, isNew: S.share < 1 } : null;
}
const metre = (s: Scene) => 1 / (EARTH_M * Math.cos((s.origin[1] * Math.PI) / 180));
/** A place in metres round the station. */
export function metresIn(s: Scene, p: readonly [number, number]): [number, number] {
  const k = metre(s);
  return [(mercX(p[0]) - mercX(s.origin[0])) / k, -(mercY(p[1]) - mercY(s.origin[1])) / k];
}
export function placeOf(s: Scene, [x, y]: P): LngLat {
  const k = metre(s);
  return new maplibregl.MercatorCoordinate(mercX(s.origin[0]) + x * k, mercY(s.origin[1]) - y * k).toLngLat().toArray();
}
/** Where the eye is, metres round the station and over its level 0; null: the map lies flat. */
export function eyeIn(s: Scene, sea: number): [number, number, number] | null {
  if (!map.terrain) return null;
  const e = eye(),
    c = map.getCenter(),
    [x, y] = metresIn(s, [c.lng, c.lat]);
  return [x + e.east, y + e.north, e.up - sea];
}
/** The matrix from those metres to the picture, as of the last frame, and how much of its height all has there. */
export const frame = F;

// On the land

const landKey = () => (map.terrain ? `${drawnLandVersion()}` : 'flat');
/** The height of the land there, metres above the sea; undefined: it has not come yet. */
function landOf(s: Scene): (x: number, y: number) => number | undefined {
  if (!map.terrain) return () => 0;
  const land = drawnLand(),
    k = metre(s),
    [x0, y0] = [mercX(s.origin[0]), mercY(s.origin[1])];
  return (x, y) => land?.(x0 + x * k, y0 - y * k) || undefined;
}
/** How high it stands, when other land has come. */
function settle(s: Standing) {
  const key = landKey();
  if (s.seaFor === key) return;
  const sea = map.terrain ? seaOf(s.scene, landOf(s.scene)) : 0;
  if (sea === null) return;
  // (a hand's breadth of finer land moves no station)
  if (Math.abs(sea - s.sea) > 0.15 || !s.seaFor || s.seaFor === 'flat' || key === 'flat') s.sea = sea;
  s.seaFor = key;
}
/** The cut round a floor and the land over it, on the land there is; false: it has not come yet. */
function around(g: WebGL2RenderingContext, s: Standing, n: number): boolean {
  const had = s.around.get(n),
    version = `${s.seaFor}/${s.sea}`;
  if (had?.version === version) return true;
  // (while the map moves the old one does)
  if (had && map.isMoving() && had.version.startsWith('flat') === version.startsWith('flat')) return true;
  if (!s.seaFor) return false;
  const t0 = performance.now(),
    high = landOf(s.scene),
    land = (x: number, y: number) => ((h) => (h === undefined ? h : h - s.sea))(high(x, y)),
    f = s.scene.floors[n];
  if (had && had.version.split('/')[1] === `${s.sea}` && !isOff(had.rim, land)) return !!(had.version = version);
  const rim = rimOf(f, land),
    field = s.fields[f.field],
    { low, cell, width, height } = field.g,
    step = Math.max(1, Math.round(LAND_STEP / cell)),
    [nx, ny] = [Math.ceil((width - 1) / step) + 1, Math.ceil((height - 1) / step) + 1];
  // (only where the place is, or within a step of it)
  const numbers = new Int32Array(nx * ny).fill(-1),
    points: number[] = [],
    faces: number[] = [];
  const number = (i: number, j: number) => {
    const at = j * nx + i;
    if (numbers[at] < 0) {
      const [x, y] = [low[0] + i * step * cell, low[1] + j * step * cell];
      points.push(x, y, land(x, y) ?? 0);
      numbers[at] = points.length / 3 - 1;
    }
    return numbers[at];
  };
  for (let j = 0; j < ny - 1; j++)
    for (let i = 0; i < nx - 1; i++) {
      let is = false;
      for (let y = j * step; !is && y <= Math.min(height - 1, (j + 1) * step); y++)
        for (let x = i * step; !is && x <= Math.min(width - 1, (i + 1) * step); x++)
          is = field.bytes[y * width + x] > 126;
      if (!is) continue;
      const [a, b, c, d] = [number(i, j), number(i + 1, j), number(i, j + 1), number(i + 1, j + 1)];
      faces.push(a, b, d, a, d, c);
    }
  drop(g, had?.edge, had?.land);
  s.around.set(n, {
    ...{ rim, version },
    edge: rim.indices.length ? corners(g, rim.vertices, rim.indices) : null,
    land: meshOf(g, new Float32Array(points), new Uint32Array(faces), (vb) => [[vb, 0, 3, g.FLOAT, 12, 0]]),
  });
  stats.madeMs = performance.now() - t0;
  return true;
}

// On the graphics chip

type Specs = Parameters<typeof makeVao>[1];
function meshOf(
  g: WebGL2RenderingContext,
  data: AllowSharedBufferSource,
  indices: Uint32Array,
  specs: (vb: WebGLBuffer) => Specs,
): Mesh {
  g.bindVertexArray(null);
  const vb = makeBuf(g, data),
    ib = makeBuf(g, indices as Uint32Array<ArrayBuffer>, g.ELEMENT_ARRAY_BUFFER);
  return { vb, ib, vao: makeVao(g, specs(vb), ib), count: indices.length };
}
const corners = (g: WebGL2RenderingContext, data: Uint8Array<ArrayBuffer>, indices: Uint32Array) =>
  meshOf(g, data, indices, (vb) => [
    [vb, 0, 3, g.SHORT, STRIDE, 0],
    [vb, 1, 1, g.UNSIGNED_BYTE, STRIDE, 6],
    [vb, 2, 3, g.BYTE, STRIDE, 8],
    [vb, 3, 2, g.SHORT, STRIDE, 12],
  ]);
function drop(g: WebGL2RenderingContext | null, ...some: (Mesh | null | undefined)[]) {
  if (!g || g.isContextLost()) return;
  for (const m of some) if (m) g.deleteVertexArray(m.vao), g.deleteBuffer(m.vb), g.deleteBuffer(m.ib);
}
function setup(g: WebGL2RenderingContext): boolean {
  if (S.prog || S.broken || g.isContextLost()) return !!S.prog;
  const p = (vs: string, fs: string) => program(g, vs, fs, GL.UNIFORMS);
  S.prog = {
    level: p(GL.LEVEL_VS, GL.LEVEL_FS),
    glass: p(GL.LEVEL_VS, GL.GLASS_FS),
    rim: p(GL.RIM_VS, GL.RIM_FS),
    front: p(GL.FRONT_VS, GL.FRONT_FS),
    plane: p(GL.PLANE_VS, GL.PLANE_FS),
    land: p(GL.LAND_VS, GL.PLANE_FS),
    veil: p(GL.VEIL_VS, GL.VEIL_FS),
  };
  return true;
}
/** Of a station that has come, or of any when the graphics chip has forgotten all. */
function bring(g: WebGL2RenderingContext, s: Standing) {
  const { grid, masks } = s.scene,
    layers = masks.length / (grid.width * grid.height);
  s.body = corners(g, s.scene.vertices, s.scene.indices);
  s.masks = g.createTexture();
  g.activeTexture(g.TEXTURE0);
  g.bindTexture(g.TEXTURE_2D_ARRAY, s.masks);
  g.pixelStorei(g.UNPACK_FLIP_Y_WEBGL, false);
  g.pixelStorei(g.UNPACK_PREMULTIPLY_ALPHA_WEBGL, false);
  g.pixelStorei(g.UNPACK_ALIGNMENT, 1);
  g.texImage3D(g.TEXTURE_2D_ARRAY, 0, g.R8, grid.width, grid.height, layers, 0, g.RED, g.UNSIGNED_BYTE, masks);
  g.pixelStorei(g.UNPACK_ALIGNMENT, 4);
  for (const k of [g.TEXTURE_MIN_FILTER, g.TEXTURE_MAG_FILTER]) g.texParameteri(g.TEXTURE_2D_ARRAY, k, g.LINEAR);
  for (const k of [g.TEXTURE_WRAP_S, g.TEXTURE_WRAP_T]) g.texParameteri(g.TEXTURE_2D_ARRAY, k, g.CLAMP_TO_EDGE);
  g.bindTexture(g.TEXTURE_2D_ARRAY, null);
  stats.bytes = s.scene.vertices.byteLength + s.scene.indices.byteLength + masks.length;
}
const standingOf = (scene: Scene): Standing => ({
  ...{ scene, fields: fieldsOf(scene.grid, scene.masks), rings: [], sea: 0, seaFor: '' },
  ...{ body: null, masks: null, around: new Map() },
});
function forget(g: WebGL2RenderingContext | null, s: Standing) {
  drop(g, s.body, ...[...s.around.values()].flatMap((a) => [a.edge, a.land]));
  if (g && !g.isContextLost()) g.deleteTexture(s.masks);
  [s.body, s.masks] = [null, null];
  s.around.clear();
}

/** Takes what is wanted in hand once what goes on is done. */
function change(g: WebGL2RenderingContext) {
  if (S.share < 1) return;
  const { scene, floor } = S.wanted;
  if (S.standing?.scene.key !== scene?.key) {
    if (S.now !== null) return go(null);
    if (S.standing) forget(g, S.standing);
    S.standing = scene && standingOf(scene);
    // (the numbers of the floors were the last one's)
    Object.assign(S, { was: null, now: null, share: 1, depth: 0 });
    if (S.picture) g.deleteTexture(S.picture.tex), (S.picture = null);
  }
  const s = S.standing;
  if (!s) return;
  settle(s);
  if (floor === S.now || (floor !== null && !around(g, s, floor))) return;
  go(floor);
}
function go(floor: number | null) {
  [S.was, S.now, S.share] = [S.now, floor, calm() ? 1 : 0];
  told.forEach((fn) => fn());
}

/** The outline of a floor as rings of places. */
function ringsOf({ scene, rings }: Standing, floor: number): LngLat[][] {
  return (rings[floor] ??= (() => {
    const { field, rings: outline } = scene.floors[floor];
    if (!field) return [];
    let at = 0;
    return outline.sizes.map((n) =>
      Array.from({ length: n }, () => {
        // (x, y and the way inwards at each)
        const [x, y] = outline.points.subarray(at, (at += 4));
        return mercatorLngLat(scene.origin, x, y, 1 / metre(scene));
      }),
    );
  })());
}

function prepare(g: WebGL2RenderingContext, main: ArrayLike<number>) {
  const t = performance.now(),
    step = Math.min(50, t - S.at) / TAKES;
  S.at = t;
  F.on = false;
  if (!setup(g)) return;
  change(g);
  const s = S.standing;
  if (!s) return setCut(null);
  if (!s.body) bring(g, s);
  if (S.share < 1) S.share = Math.min(1, S.share + step);
  // (gone over: nothing is drawn of it any more, nor kept for it)
  if (S.share >= 1) S.was = null;
  const goal = +(S.now !== null);
  S.depth = calm() ? goal : goal > S.depth ? Math.min(goal, S.depth + step) : Math.max(goal, S.depth - step);
  const isOpen = S.now !== null || (S.was !== null && S.share < 1),
    { floors } = s.scene,
    at = S.now ?? S.was,
    field = s.fields[at === null ? 0 : floors[at].field];
  setCut({
    masks: s.masks!,
    origin: s.scene.origin,
    corner: s.fields[0].corner,
    size: s.fields[0].size,
    was: S.was === null ? 0 : floors[S.was].field,
    now: S.now === null ? 0 : floors[S.now].field,
    share: ease(S.share),
    rings: at === null ? [] : ringsOf(s, at),
    holds: (x, y) => at !== null && field.holds(x, y),
  } satisfies Cut);
  if (S.share < 1 || S.depth !== goal) map.triggerRepaint();
  if (!isOpen) return;
  for (const n of [S.now, S.was]) if (n !== null) around(g, s, n);
  F.on = true;
  F.share = S.share;
  F.rise = map.terrain ? Math.max(0.02, ramp(map.getPitch(), 3, 16)) : 0.02;
  placeAt(F.matrix, main, s.scene.origin, s.sea);
  const e = eye(),
    c = map.getCenter(),
    [x, y] = metresIn(s.scene, [c.lng, c.lat]);
  F.eye = [x + e.east, y + e.north, e.up - s.sea];
  F.focal = (e.focal * g.drawingBufferHeight) / map.getCanvas().clientHeight;
}

/** The land's picture, before anything stands on it: for the side of the cut that is before the level. */
function keepLand(g: WebGL2RenderingContext) {
  const s = S.standing;
  if (!F.on || !s || ![S.now, S.was].some((n) => n !== null && s.scene.floors[n].id < 0)) return;
  const [w, h] = [g.drawingBufferWidth, g.drawingBufferHeight];
  g.activeTexture(g.TEXTURE0);
  if (S.picture?.w !== w || S.picture.h !== h) {
    if (S.picture) g.deleteTexture(S.picture.tex);
    const tex = g.createTexture()!;
    g.bindTexture(g.TEXTURE_2D, tex);
    g.texStorage2D(g.TEXTURE_2D, 1, g.RGBA8, w, h);
    for (const k of [g.TEXTURE_MIN_FILTER, g.TEXTURE_MAG_FILTER]) g.texParameteri(g.TEXTURE_2D, k, g.NEAREST);
    for (const k of [g.TEXTURE_WRAP_S, g.TEXTURE_WRAP_T]) g.texParameteri(g.TEXTURE_2D, k, g.CLAMP_TO_EDGE);
    S.picture = { tex, w, h };
  } else g.bindTexture(g.TEXTURE_2D, S.picture.tex);
  g.copyTexSubImage2D(g.TEXTURE_2D, 0, 0, 0, 0, 0, w, h);
  g.bindTexture(g.TEXTURE_2D, null);
}

/** The land before the level, over the vehicles in it too: they shine through as its floor does. */
let front: (() => void) | null = null;
function drawFront(g: WebGL2RenderingContext) {
  if (!F.on || !front) return;
  front();
  front = null;
  g.bindVertexArray(null);
  g.disable(g.BLEND);
  g.depthMask(true);
}
function draw(g: WebGL2RenderingContext) {
  front = null;
  const s = S.standing,
    p = S.prog;
  if (!F.on || !s?.body || !p) return;
  const t0 = performance.now(),
    { floors } = s.scene,
    [cx, cy] = s.fields[0].corner,
    [w, h] = s.fields[0].size,
    isPhoto = document.documentElement.dataset.mapView === 'satellite',
    isDark = currentTheme() === 'dark',
    // (over the aerial pictures it is the light one: no photo shows what lies under the ground)
    dark = isDark && !isPhoto,
    look = LOOK[dark ? 'dark' : 'light'],
    dim = DIM * ease(S.depth);
  const common = {
      u_matrix: F.matrix,
      u_eye: F.eye,
      u_rise: F.rise,
      u_focal: F.focal,
      u_sun: [...SUN, look.sun],
      u_haze: look.haze,
      u_dark: +dark,
      u_shade: look.shade,
      u_grid: [cx, cy, 1 / w, 1 / h],
      u_share: ease(S.share),
      u_dim: dim,
      u_back: 0,
      u_clear: 0,
    },
    tones = toneColours(dark);
  const use = (q: Program) => {
    g.useProgram(q.p);
    setUniforms(g, q.u, common);
    g.uniform3fv(q.u.u_tones, tones);
    g.uniform1i(q.u.u_masks, 0);
    g.uniform1i(q.u.u_land, 1);
    return q.u;
  };
  const both = (
    [
      [S.was, 0],
      [S.now, 1],
    ] as const
  ).flatMap(
    (
      [n, isNow], // prettier-ignore
    ) => (n === null || (!isNow && S.share >= 1) ? [] : [{ n, isNow, f: floors[n], a: s.around.get(n) }]),
  );
  const run = (m: Mesh, from = 0, count = m.count) => {
    g.bindVertexArray(m.vao);
    g.drawElements(g.TRIANGLES, count, g.UNSIGNED_INT, from * 4);
    stats.triangles += count / 3;
  };
  const begin = () => {
    [g.CULL_FACE, g.STENCIL_TEST, g.SCISSOR_TEST, g.DEPTH_TEST].forEach((c) => g.disable(c));
    g.colorMask(true, true, true, true);
    g.depthMask(false);
    g.depthFunc(g.LEQUAL);
    g.enable(g.BLEND);
    g.blendFuncSeparate(g.ONE, g.ONE_MINUS_SRC_ALPHA, g.ONE, g.ONE_MINUS_SRC_ALPHA);
    g.activeTexture(g.TEXTURE1);
    g.bindTexture(g.TEXTURE_2D, S.picture?.tex ?? null);
    g.activeTexture(g.TEXTURE0);
    g.bindTexture(g.TEXTURE_2D_ARRAY, s.masks);
    g.bindVertexArray(null);
  };
  stats.triangles = 0;
  begin();
  // All round steps back
  g.useProgram(p.veil.p);
  setUniforms(g, p.veil.u, { u_veil: [...look.haze.slice(0, 3), dim * (isPhoto ? 0.6 : 1)] });
  g.drawArrays(g.TRIANGLE_STRIP, 0, 4);
  g.disable(g.BLEND);
  g.enable(g.DEPTH_TEST);
  g.depthMask(true);

  // Room for it: over the ground it is cut open at, as the eye has that, and over the land there
  g.depthFunc(g.ALWAYS);
  const slices = (field: number, room: number, tone: number, edge: number) => [field, room, tone, edge];
  let u = use(p.plane);
  for (const { f, isNow } of both) {
    setUniforms(g, u, { u_now: isNow, u_clear: 1, u_back: 0.45, u_z: f.top, u_slices: slices(f.field, 0, SOIL, 0) });
    g.drawArrays(g.TRIANGLE_STRIP, 0, 4);
  }
  u = use(p.land);
  for (const { f, isNow, a } of both)
    if (a?.land)
      setUniforms(g, u, { u_now: isNow, u_clear: 1, u_back: 0.45, u_slices: slices(f.field, 0, SOIL, 0) }), run(a.land);
  g.depthFunc(g.LEQUAL);

  // The levels, those that lie under another as well
  u = use(p.level);
  for (const { n, f, isNow } of both)
    for (const [k, back] of [...f.under.map((x) => [x, f.id > 0 ? 0.25 : 0.45] as const), [n, 0] as const]) {
      const it = floors[k];
      setUniforms(g, u, { u_now: isNow, u_back: back, u_upto: it.z, u_near: back ? 0 : it.near });
      run(s.body, ...it.solid);
    }
  // The cut round it
  u = use(p.rim);
  for (const { f, isNow, a } of both)
    if (a?.edge)
      setUniforms(g, u, { u_now: isNow, u_upto: f.top, u_field: f.field, u_top: f.top * F.rise - F.eye[2] }),
        run(a.edge);
  // The ground: what goes on beside its floor, cut open, and one under the lowest floor one may look down to
  u = use(p.plane);
  g.bindVertexArray(null);
  for (const { n, f, isNow } of both) {
    // (over the street it is the street's: it lies under all of them)
    const at = f.id <= 0 ? n : floors.findIndex((x) => x.id === 0),
      own = floors[at] ?? f,
      deep = Math.min(own.soil - 1.5, ...(at === n ? f.under.map((k) => floors[k].soil - 0.05) : []));
    setUniforms(g, u, { u_now: isNow, u_back: 0.45, u_z: deep, u_slices: slices(f.field, 0, SOIL, 0) });
    g.drawArrays(g.TRIANGLE_STRIP, 0, 4);
    if (at < 0) continue;
    setUniforms(g, u, {
      ...{ u_now: isNow, u_back: at === n ? 0 : 0.25, u_z: own.top },
      u_slices: slices(f.field, own.room, EARTH, +(f.id < 0)),
    });
    g.drawArrays(g.TRIANGLE_STRIP, 0, 4);
  }
  // What one looks through: the glass, the land before the level comes after the vehicles
  g.enable(g.BLEND);
  g.depthMask(false);
  u = use(p.glass);
  for (const { f, isNow } of both)
    if (f.glass[1]) setUniforms(g, u, { u_now: isNow, u_upto: f.z }), run(s.body, ...f.glass);
  const picture = S.picture;
  if (picture && both.some((x) => x.f.id < 0))
    front = () => {
      begin();
      g.enable(g.DEPTH_TEST);
      const u = use(p.front);
      for (const { f, isNow, a } of both)
        if (f.id < 0 && a?.edge)
          setUniforms(g, u, { u_now: isNow, u_from: [0, 0, 1 / picture.w, 1 / picture.h] }), run(a.edge);
    };
  g.bindVertexArray(null);
  g.disable(g.BLEND);
  g.depthMask(true);
  stats.ms += performance.now() - t0;
  stats.frames++;
}

/** It is drawn within the map's own picture: what goes wrong here would leave the map without that picture and every one after it. So for this visit it is off. */
const safely =
  (fn: (g: WebGL2RenderingContext, main: ArrayLike<number>) => void) =>
  (g: WebGLRenderingContext | WebGL2RenderingContext, args: maplibregl.CustomRenderMethodInput) => {
    if (S.broken) return;
    try {
      fn(g as WebGL2RenderingContext, args.defaultProjectionData.mainMatrix);
    } catch (e) {
      if (g.isContextLost()) return;
      S.broken = true;
      F.on = false;
      console.warn('The levels of a station: off for this visit:', e);
      setCut(null);
      [S.now, S.was] = [null, null];
      told.forEach((f) => f());
      map.triggerRepaint();
    }
  };
const layers: maplibregl.CustomLayerInterface[] = [
  {
    id: LEVELS_LAND,
    type: 'custom',
    renderingMode: '3d',
    onAdd: (_m, g) => {
      const own = g as WebGL2RenderingContext;
      // (the programs are made before all else: when the chip does not know them any more, it has forgotten everything)
      if (S.gl === own && S.prog && own.isProgram(S.prog.level.p)) return;
      Object.assign(S, { gl: own, prog: null, picture: null });
      setCut(null);
      if (S.standing) Object.assign(S.standing, { body: null, masks: null, around: new Map() });
    },
    prerender: safely(prepare),
    render: safely(keepLand),
  },
  { id: LEVELS, type: 'custom', renderingMode: '3d', render: safely(draw) },
  { id: LEVELS_FRONT, type: 'custom', renderingMode: '3d', render: safely(drawFront) },
];
/** The land's picture is taken before anything stands on it; the level comes after all of that, and before the vehicles (model-layer.ts). */
function addLayers() {
  if (S.broken || !S.wanted.scene) return;
  try {
    if (!map.style?._loaded) return;
    const order = map.getLayersOrder(),
      has = (id?: string) => (id && order.includes(id) ? id : undefined),
      first = ['landmarks', 'trees', 'bridges', 'buildings', 'vehicles'].flatMap((id) => {
        const n = order.indexOf(id);
        return n < 0 ? [] : [n];
      });
    const stands = has(order[Math.min(...first)]) ?? overDraped();
    if (!has(LEVELS_LAND)) map.addLayer(layers[0], stands);
    else if (stands && order.indexOf(LEVELS_LAND) > order.indexOf(stands)) map.moveLayer(LEVELS_LAND, stands);
    const next = has('vehicles') ?? overDraped();
    if (!has(LEVELS)) map.addLayer(layers[1], next);
    else {
      const now = order.indexOf(LEVELS),
        last = Math.max(...['landmarks', 'trees', 'bridges', 'buildings'].map((id) => order.indexOf(id)));
      if (now < last || (next && now > order.indexOf(next))) map.moveLayer(LEVELS, next);
    }
    const all = map.getLayersOrder(),
      after = all.indexOf(has('vehicles') ?? LEVELS);
    if (!has(LEVELS_FRONT)) map.addLayer(layers[2], all[after + 1]);
    else if (all.indexOf(LEVELS_FRONT) < after) map.moveLayer(LEVELS_FRONT, all[after + 1]);
  } catch {}
}
let started = false;
export function start() {
  if (started) return;
  started = true;
  map.on('styledata', addLayers);
}
