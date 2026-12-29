// The new look's ground near by (?look=13): underpasses, tunnel mouths, retaining walls and quays (docs/map-terrain.md; their shapes: src/dug.ts).
// MapLibre's land has no holes. First the pieces of it that lie over something dug (`lids`), as far as they are seen, are marked in the stencil;
// then the depth there is set to the farthest; then what lies below is drawn as if there were no land. Three small draws a square, no picture of its own.
import type * as maplibregl from 'maplibre-gl';
import { CHECK_STYLES, map } from './map.ts';
import { drawnLand, drawnLandVersion } from './terrain.ts';
import { digsWays } from './vehicle-3d.ts';
import { transitView } from './journey-map.ts';
import {
  LAYER as HOUSES,
  LIT,
  eye,
  lookNow,
  makeBuf,
  makeVao,
  mul,
  program,
  risen,
  type Program,
} from './buildings.ts';
import { GROUND } from './map13-ground.ts';
import { HOUSES as SHARE, is3dWanted, level, onLevel } from './map13-pace.ts';
import { CELL_Z, CORNER, DUG_Z, digging, rampAt, type Dug, type DugCell, type Ramp } from '../dug.ts';
import { currentTheme } from '../theme.ts';
import { distM, EQUATOR_M, mercX, mercY, tileKey, tileLat, tileLng, tilesInBox } from '../geo.ts';

declare const __DUG_DIR__: string | undefined;
export const LAYER = 'dug';
const FROM_ZOOM = 15.5,
  REACH = 1100,
  RETRY_MS = 30_000,
  KEEP_FILES = 12,
  BUILD_MS = 2,
  FADE_MS = 350,
  /** The one bit of the stencil that is used, and left as it was. */
  BIT = 0x80;
type Gpu = { vaos: WebGLVertexArrayObject[]; bufs: WebGLBuffer[]; counts: number[] };
type Square = {
  key: string;
  center: LngLat;
  ox: number;
  oy: number;
  metre: number;
  data: DugCell;
  land: number;
  gpu: Gpu | null;
  /** Its shapes in the making, and the land they go by. */
  work: { land: number; go: Generator<void, Dug> } | null;
  ramps: Ramp[];
  low: number;
  high: number;
  born: number;
  m: Float32Array;
};
type File = { cells: Map<string, Square> | null; retryAt: number; used: number };
const files = new Map<string, File>(),
  local = new Float64Array(16);
let index: Set<string> | null = null,
  indexAt = 0,
  wanted: Square[] = [],
  gl: WebGL2RenderingContext | null = null,
  progs: { lid: Program; dug: Program } | null = null,
  broken = false;
export const stats = {
  triangles: 0,
  ms: 0,
  buildMs: 0,
  squares: () => wanted.length,
  ready: () => wanted.filter((w) => w.land >= 0).length,
};
if (CHECK_STYLES) (window as unknown as { dug3d?: typeof stats }).dug3d = stats;

const url = (name: string) => new URL(`${__DUG_DIR__}/${name}.json`, document.baseURI).href;
const get = <T>(name: string) =>
  fetch(url(name)).then((r) => (r.ok ? (r.json() as Promise<T>) : Promise.reject(new Error(`${name}: ${r.status}`))));
const later = () => window.setTimeout(pick, RETRY_MS + 100);
function squareOf(key: string, data: DugCell): Square {
  const [x, y] = key.split('/').map(Number),
    center: LngLat = [tileLng(x + 0.5, CELL_Z), tileLat(y + 0.5, CELL_Z)];
  return {
    ...{ key, center, data, land: -1, gpu: null, work: null, ramps: [], low: 0, high: 0, born: 0 },
    ox: mercX(center[0]),
    oy: mercY(center[1]),
    metre: 1 / (EQUATOR_M * Math.cos((center[1] * Math.PI) / 180)),
    m: new Float32Array(16),
  };
}
const seen = () =>
  !broken &&
  typeof __DUG_DIR__ === 'string' &&
  is3dWanted() &&
  !transitView &&
  !!map.terrain &&
  map.getZoom() >= FROM_ZOOM - 0.5;
/** The squares in view, the nearest first, and the files they are in. */
function pick() {
  const now = Date.now();
  if (!seen()) return void (wanted = []);
  if (!index) {
    if (now < indexAt) return;
    indexAt = now + RETRY_MS;
    return void get<string[]>('index').then(
      (list) => ((index = new Set(list)), pick()),
      () => later(),
    );
  }
  const b = map.getBounds(),
    c = map.getCenter().toArray() as LngLat,
    far = REACH * SHARE[level()];
  const near = tilesInBox([b.getWest(), b.getSouth(), b.getEast(), b.getNorth()], CELL_Z)
    .map((key) => {
      const [x, y] = key.split('/').map(Number);
      const at: LngLat = [
        Math.max(tileLng(x, CELL_Z), Math.min(tileLng(x + 1, CELL_Z), c[0])),
        Math.max(tileLat(y + 1, CELL_Z), Math.min(tileLat(y, CELL_Z), c[1])),
      ];
      return { key, away: distM(at, c), file: `${x >> (CELL_Z - DUG_Z)}-${y >> (CELL_Z - DUG_Z)}` };
    })
    .filter((t) => t.away < far && index!.has(t.file))
    .sort((p, q) => p.away - q.away);
  for (const name of new Set(near.map((t) => t.file))) {
    const f = files.get(name) ?? files.set(name, { cells: null, retryAt: 0, used: now }).get(name)!;
    f.used = now;
    if (f.cells || now < f.retryAt) continue;
    f.retryAt = now + RETRY_MS;
    get<Record<string, DugCell>>(name).then(
      (cells) => ((f.cells = new Map(Object.entries(cells).map(([k, d]) => [k, squareOf(k, d)]))), pick()),
      () => later(),
    );
  }
  wanted = near.flatMap((t) => files.get(t.file)?.cells?.get(t.key) ?? []);
  if (files.size > KEEP_FILES)
    for (const [name] of [...files].sort((p, q) => p[1].used - q[1].used).slice(0, files.size - KEEP_FILES)) {
      files.get(name)!.cells?.forEach(free);
      files.delete(name);
    }
  map.triggerRepaint();
}
function free(s: Square) {
  if (s.gpu && gl && !gl.isContextLost())
    s.gpu.vaos.forEach((v) => gl!.deleteVertexArray(v)), s.gpu.bufs.forEach((b) => gl!.deleteBuffer(b));
  [s.gpu, s.land, s.work] = [null, -1, null];
}
const GRAIN = `float grain(ivec2 p) { int[16] m = int[16](0,8,2,10,12,4,14,6,3,11,1,9,15,7,13,5); return (float(m[(p.x & 3) + (p.y & 3) * 4]) + 0.5) / 16.0; }`;
/** Two metres nearer to the eye, so in the same place of the picture: the land as drawn is some decimetres off, and nothing but land is there yet. */
const LID_VS = `#version 300 es
precision highp float; uniform mat4 u_matrix; uniform vec3 u_eye; layout(location = 0) in vec3 a_pos;
void main() { gl_Position = u_matrix * vec4(a_pos + normalize(u_eye - a_pos) * 2.0, 1.0); }`;
const LID_FS = `#version 300 es
precision highp float; uniform float u_far, u_shown; uniform vec3 u_deep; out vec4 fragColor; ${GRAIN}
void main() { if (grain(ivec2(gl_FragCoord.xy)) > u_shown) discard; gl_FragDepth = u_far > 0.5 ? 1.0 : gl_FragCoord.z; fragColor = vec4(u_deep, 1.0); }`;
const DUG_VS = `#version 300 es
precision highp float; uniform mat4 u_matrix; layout(location = 0) in vec3 a_pos; layout(location = 1) in vec3 a_is;
out vec3 v_pos; out float v_h, v_in; flat out int v_tone;
void main() { v_pos = a_pos; v_h = a_is.x; v_tone = int(a_is.y + 0.5); v_in = a_is.z; gl_Position = u_matrix * vec4(a_pos, 1.0); }`;
/** Behind a front it is dusk at once and then night: one of the look's own greys, not black. */
const DUG_FS = `#version 300 es
precision highp float;
${LIT}
uniform vec3 u_tones[5]; uniform vec3 u_night; uniform float u_shown; in vec3 v_pos; in float v_h, v_in; flat in int v_tone; out vec4 fragColor; ${GRAIN}
void main() { if (grain(ivec2(gl_FragCoord.xy)) > u_shown) discard;
  vec3 c = v_tone == 0 ? shade(v_pos, v_h) : u_tones[v_tone - 1] * (1.0 - 0.16 * smoothstep(0.0, 5.0, v_h) * float(v_in < 0.0));
  if (v_in >= 0.0) c = mix(c, u_night, 0.22 + 0.78 * (1.0 - exp(-v_in / 9.0)));
  fragColor = vec4(c, 1.0); }`;
function setup(g: WebGL2RenderingContext) {
  if (progs || broken || g.isContextLost()) return !!progs;
  try {
    progs = {
      lid: program(g, LID_VS, LID_FS, ['u_matrix', 'u_eye', 'u_far', 'u_shown', 'u_deep']),
      dug: program(g, DUG_VS, DUG_FS, ['u_matrix', 'u_eye', 'u_wall', 'u_roof', 'u_tones', 'u_night', 'u_shown']),
    };
  } catch (e) {
    if (!g.isContextLost()) (broken = true), console.warn('What is dug into the ground: off for this visit:', e);
  }
  return !!progs;
}
/** Shapes go by the land as it is drawn: again when that has become finer, a few milliseconds in each picture. */
function build(g: WebGL2RenderingContext) {
  const version = drawnLandVersion(),
    t0 = performance.now();
  if (!wanted.some((w) => w.land !== version)) return;
  let land: ReturnType<typeof drawnLand> = null;
  const spent = () => performance.now() - t0 > BUILD_MS;
  for (const fresh of [true, false])
    for (const w of wanted) {
      if (w.land === version || w.land < 0 !== fresh) continue;
      if (spent() || (!fresh && map.isMoving())) return done(t0);
      if (w.work?.land !== version) {
        const { ox, oy, metre } = w,
          here = (land ??= drawnLand());
        if (!here) return;
        w.work = {
          land: version,
          go: digging(
            w.data,
            (p) => [(mercX(p[0]) - ox) / metre, (oy - mercY(p[1])) / metre],
            (x, y) => here(ox + x * metre, oy - y * metre),
          ),
        };
      }
      let step = w.work.go.next();
      while (!step.done && !spent()) step = w.work.go.next();
      if (!step.done) return done(t0);
      const made = step.value;
      free(w);
      const bufs = [made.lids, made.solids, made.linings].map((d) => makeBuf(g, d));
      [w.low, w.high] = [Infinity, -Infinity];
      for (let i = 2; i < made.solids.length; i += CORNER)
        [w.low, w.high] = [Math.min(w.low, made.solids[i]), Math.max(w.high, made.solids[i])];
      w.gpu = {
        bufs,
        vaos: bufs.map((b, i) =>
          makeVao(
            g,
            i
              ? [
                  [b, 0, 3, g.FLOAT, CORNER * 4, 0],
                  [b, 1, 3, g.FLOAT, CORNER * 4, 12],
                ]
              : [[b, 0, 3, g.FLOAT, 0, 0]],
          ),
        ),
        counts: [made.lids.length / 3, made.solids.length / CORNER, made.linings.length / CORNER],
      };
      Object.assign(w, { ramps: made.ramps, land: version, born: w.born || performance.now() });
    }
  done(t0, false);
}
function done(t0: number, more = true) {
  stats.buildMs = Math.max(stats.buildMs, performance.now() - t0);
  if (more) map.triggerRepaint();
}
const rgb = (hex: string) => [1, 3, 5].map((i) => parseInt(hex.slice(i, i + 2), 16) / 255);
/** As the land has them, where light falls on it (`SUNLIT` in map13-ground.ts): road, bed of the railway, track, water, ground. */
const tones = [GROUND.road, ['#C7C7C7', '#252525'], ['#A3A3A3', '#8C8C8C'], GROUND.water, GROUND.ground],
  TONES = [0, 1].map((dark) => new Float32Array(tones.flatMap((t) => rgb(t[dark]).map((v) => v * 0.97)))),
  PHOTO = new Float32Array([0.6, 0.55, 0.42, 0.3, 0.5].flatMap((v) => [v, v, v * 0.97])),
  NIGHT = [
    [0.33, 0.335, 0.345],
    [0.035, 0.035, 0.035],
  ];
function draw(g: WebGL2RenderingContext, args: maplibregl.CustomRenderMethodInput) {
  stats.triangles = 0;
  if (!progs || !map.terrain || !wanted.length) return;
  const rise = risen(FROM_ZOOM),
    now = performance.now(),
    main = args.defaultProjectionData.mainMatrix,
    c = map.getCenter(),
    [cx, cy] = [mercX(c.lng), mercY(c.lat)],
    cam = eye(),
    look = lookNow(),
    dark = currentTheme() === 'dark' ? 1 : 0,
    photo = document.documentElement.dataset.mapView === 'satellite';
  if (rise < 0.01) return;
  let fading = false;
  const some = wanted.filter((w) => {
    if (!w.gpu?.counts[1]) return false;
    const s = w.metre;
    local.set([s, 0, 0, 0, 0, -s, 0, 0, 0, 0, s, 0, w.ox, w.oy, 0, 1]);
    mul(w.m, main, local);
    return onScreen(w);
  });
  if (!some.length) return;
  const eyeTo = (at: WebGLUniformLocation | null, w: Square) =>
    g.uniform3f(at, (cx - w.ox) / w.metre + cam.east, (w.oy - cy) / w.metre + cam.north, cam.up);
  const shown = (w: Square) => {
    const t = Math.min(1, (now - w.born) / FADE_MS);
    fading ||= t < 1;
    return rise * t;
  };
  const { lid, dug } = progs;
  g.enable(g.DEPTH_TEST);
  g.disable(g.BLEND);
  // Lids are seen from above, openings from before: not from inside or behind
  g.enable(g.CULL_FACE);
  g.cullFace(g.BACK);
  g.enable(g.STENCIL_TEST);
  g.stencilMask(BIT);
  g.useProgram(lid.p);
  g.uniform3fv(lid.u.u_deep, look.wall);
  for (const far of [0, 1]) {
    g.uniform1f(lid.u.u_far, far);
    g.colorMask(!!far, !!far, !!far, !!far);
    g.depthMask(!!far);
    g.depthFunc(far ? g.ALWAYS : g.LEQUAL);
    g.stencilFunc(far ? g.EQUAL : g.ALWAYS, BIT, BIT);
    g.stencilOp(g.KEEP, g.KEEP, far ? g.ZERO : g.REPLACE);
    for (const w of some) {
      g.uniformMatrix4fv(lid.u.u_matrix, false, w.m);
      eyeTo(lid.u.u_eye, w);
      g.uniform1f(lid.u.u_shown, shown(w));
      g.bindVertexArray(w.gpu!.vaos[0]);
      g.drawArrays(g.TRIANGLES, 0, w.gpu!.counts[0]);
    }
  }
  g.disable(g.STENCIL_TEST);
  g.stencilMask(0xff);
  g.depthFunc(g.LEQUAL);
  g.useProgram(dug.p);
  g.uniform3fv(dug.u.u_wall, look.wall);
  g.uniform3fv(dug.u.u_roof, look.roof);
  g.uniform3fv(dug.u.u_tones, photo ? PHOTO : TONES[dark]);
  g.uniform3fv(dug.u.u_night, NIGHT[dark]);
  for (const w of some) {
    g.uniformMatrix4fv(dug.u.u_matrix, false, w.m);
    g.uniform1f(dug.u.u_shown, shown(w));
    eyeTo(dug.u.u_eye, w);
    for (const i of [1, 2]) {
      const n = w.gpu!.counts[i];
      if (!n) continue;
      // (a tube's lining is only there for whoever looks into it)
      i === 2 ? g.enable(g.CULL_FACE) : g.disable(g.CULL_FACE);
      g.bindVertexArray(w.gpu!.vaos[i]);
      g.drawArrays(g.TRIANGLES, 0, n);
      stats.triangles += n / 3;
    }
  }
  g.disable(g.CULL_FACE);
  g.bindVertexArray(null);
  if (fading) map.triggerRepaint();
}
/** Whether a square's box lies in the picture at all. */
function onScreen({ m, low, high, metre }: Square) {
  const r = 0.5 / 2 ** CELL_Z / metre + 60,
    out = [0, 0, 0, 0, 0];
  for (let i = 0; i < 8; i++) {
    const [x, y, z] = [i & 1 ? r : -r, i & 2 ? r : -r, i & 4 ? high : low],
      [px, py, w] = [0, 1, 3].map((k) => m[k] * x + m[4 + k] * y + m[8 + k] * z + m[12 + k]);
    [px < -w, px > w, py < -w, py > w, w <= 0].forEach((is, k) => is && out[k]++);
  }
  return out.every((n) => n < 8);
}
/** How high a way lies at a place where it goes down to a tunnel, or `inside` one behind its front: for what drives on it. */
function wayDown(p: LngLat, inside: boolean): number | undefined {
  if (!wanted.length || map.getZoom() < FROM_ZOOM || broken) return undefined;
  const key = tileKey(p, CELL_Z);
  for (const w of wanted)
    if (w.key === key || w.ramps.length) {
      const at = rampAt(w.ramps, (mercX(p[0]) - w.ox) / w.metre, (w.oy - mercY(p[1])) / w.metre, inside);
      if (at !== undefined) return at;
    }
  return undefined;
}
const timed = (fn: () => void) => {
  const t0 = performance.now();
  fn();
  stats.ms += performance.now() - t0;
};
const layer: maplibregl.CustomLayerInterface = {
  id: LAYER,
  type: 'custom',
  renderingMode: '3d',
  onAdd: (_map, g) => {
    if (gl === g) return;
    gl = g as WebGL2RenderingContext;
    progs = null;
    files.forEach((f) => f.cells?.forEach((s) => ([s.gpu, s.land, s.work] = [null, -1, null])));
  },
  prerender: (g) =>
    timed(
      () => wanted.length && map.terrain && setup(g as WebGL2RenderingContext) && build(g as WebGL2RenderingContext),
    ),
  render: (g, args) => timed(() => draw(g as WebGL2RenderingContext, args)),
};
/** Right over the ground, under all that stands on it: whatever comes later is drawn into what is dug as well. */
function add() {
  const order = map.getLayersOrder(),
    next = order.find((id) => ['trees', 'landmarks', 'bridges', HOUSES].includes(id));
  if (!next || !map.getLayer(HOUSES)) return;
  if (!map.getLayer(LAYER)) map.addLayer(layer, next);
  else if (order.indexOf(LAYER) > order.indexOf(next)) map.moveLayer(LAYER, next);
}
export function start() {
  let timer = 0;
  const soon = () => {
    timer ||= window.setTimeout(() => ((timer = 0), pick()), 200);
  };
  for (const [ev, fn] of [
    ['styledata', () => (add(), soon())],
    ['move', soon],
    ['terrain', soon],
    ['webglcontextrestored', () => ((gl = null), (progs = null))],
  ] as const)
    map.on(ev as never, fn as never);
  onLevel(soon);
  digsWays(wayDown);
  add();
  pick();
}
