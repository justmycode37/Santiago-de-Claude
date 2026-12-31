// The new look's trees (?look=13): each one swisstopo's laser scan has found, as tall as it is, a soft figure as if of clay, with a soft shade round its foot; after the
// iPhone's TreePart and TreeShader. Near by only, and less far where pictures come too slowly (map13-pace.ts). See docs/look-13.md.
import type * as maplibregl from 'maplibre-gl';
import { CHECK_STYLES } from './map.ts';
import { overlay as map } from './overlay.ts';
import { drawnLand, drawnLandVersion } from './terrain.ts';
import {
  LOOKS,
  boxOnScreen,
  ensureLayer,
  eye,
  makeBuf,
  makeVao,
  placeAt,
  program,
  risen,
  setUniforms,
  setVisible,
  type Program,
} from './gl-layer.ts';
import { LAYER as HOUSES } from './scenery.ts';
import { boxDistance, clamp, mercatorLngLat, type LngLat } from '../geo.ts';
import { currentTheme, root } from '../theme.ts';
import { SETTINGS } from '../settings.ts';
import { level, onLevel } from './map13-pace.ts';
import { transitView } from './journey-map.ts';
import { aim, bindCut, twin, whole } from './levels/cut.ts';
import {
  FAR,
  FINE,
  LID,
  STRIDE,
  fineAt,
  fitTrees,
  middleOf,
  plotsAround,
  readTrees,
  seenAt,
  standTrees,
  treeMesh,
  type Plot,
} from './map13-tree-file.ts';
export const LAYER = 'trees';
const MIN_ZOOM = 15,
  REACH = [1200, 850, 550, 0],
  MOST = [90_000, 60_000, 30_000, 0],
  SHADE_M = 480,
  KEEP = 90,
  PARALLEL = 3,
  PLACE_MS = 2,
  GROW_MS = 700,
  RETRY_MS = 20_000,
  FLAT = 3;
type Wood = Plot & {
  trees: Float32Array | null;
  asked: boolean;
  retryAt: number;
  used: number;
  land: number;
  born: number;
  count: number;
  low: number;
  high: number;
  buf: WebGLBuffer | null;
  vaos: WebGLVertexArrayObject[];
  m: Float32Array;
};
const woods = new Map<string, Wood>();
let wanted: Wood[] = [],
  loading = 0,
  gl: WebGL2RenderingContext | null = null,
  broken = false,
  forms: Form[] = [],
  frame: { w: Wood; away: number }[] = [],
  fit = { fine: 1, reach: 0 };
let prog: Record<'near' | 'far' | 'shade', Program> | null = null,
  corners: WebGLBuffer | null = null;
type Form = {
  first: number;
  count: number;
  texture: WebGLTexture | null;
  ids: WebGLBuffer;
  index: WebGLBuffer | null;
  each: number;
};
const LAND = `
#ifndef STAYS
#define STAYS(p) 1.0
#endif
uniform mat4 u_matrix; uniform vec3 u_eye; uniform float u_reach, u_shown;
layout(location = 0) in vec3 a_foot; layout(location = 1) in vec4 a_size; layout(location = 2) in float a_seed; out vec3 v_colour, v_up, v_pos; uniform float u_dark;
float grown() { float far = length(a_foot - u_eye) / u_reach, g = clamp((0.3 + 0.7 * a_seed / 255.0 - far) * 10.0, 0.0, 1.0); return g * g * (3.0 - 2.0 * g) * u_shown * STAYS(a_foot.xy); }
float wide(float g) { float far = length(a_foot - u_eye) / u_reach; return a_size.y / 16.0 * g * min(1.4, inversesqrt(max(0.3, 1.0 - max(0.0, far - 0.3) / 0.7))); }
vec3 tone(float z) { vec3 c = (u_dark > 0.5 ? vec3(0.215, 0.235, 0.215) : vec3(0.862, 0.888, 0.848)) * (0.98 + 0.04 * fract(a_size.w * 0.37)); return c * mix(0.94, 1.0, smoothstep(0.0, 0.6, z)); }`;
const NEAR_VS = `#version 300 es
precision highp float; precision highp sampler2D;${LAND} uniform sampler2D u_points; uniform float u_each;
void main() { float g = grown(), h = a_size.x / 4.0 * g, b = wide(g), a = a_size.w / 256.0 * 6.28318, c = cos(a), d = sin(a); if (g <= 0.0) { gl_Position = vec4(2.0, 2.0, 2.0, 1.0); return; }
  ivec2 at = ivec2(gl_VertexID * 2, int(a_size.z)); vec4 p = texelFetch(u_points, at, 0); vec3 up = texelFetch(u_points, at + ivec2(1, 0), 0).xyz;
  v_pos = a_foot + vec3(vec2(p.x * c - p.y * d, p.x * d + p.y * c) * b, p.z * h); v_up = normalize(vec3(vec2(up.x * c - up.y * d, up.x * d + up.y * c) / b, up.z / max(0.01, h)));
  v_colour = tone(p.z) * (p.w > 0.0 ? 0.93 : 1.0); gl_Position = u_matrix * vec4(v_pos, 1.0); }`;
/** Far away: the half of the crown that one sees, a lid that always looks at the eye. */
const FAR_VS = `#version 300 es
precision highp float;${LAND}
void main() { float g = grown(), b = wide(g); if (g <= 0.0) { gl_Position = vec4(2.0, 2.0, 2.0, 1.0); return; } bool bush = a_size.z >= 6.0, fir = a_size.z >= 4.0 && !bush;
  float half_h = a_size.x / 4.0 * g * (bush ? 1.0 : 0.5), from = bush || fir ? 0.0 : 0.08; vec3 size = vec3(b, b, max(0.01, half_h * (1.0 - from))), mid = a_foot + vec3(0.0, 0.0, bush ? 0.0 : half_h * (1.0 + from));
  vec3 look = normalize((u_eye - mid) / size), side = normalize(cross(look, abs(look.z) < 0.9 ? vec3(0.0, 0.0, 1.0) : vec3(1.0, 0.0, 0.0))), top = cross(side, look); float a = float(gl_VertexID) / ${LID}.0 * 6.28318;
  vec3 q = gl_VertexID == 0 ? look : side * cos(a) + top * sin(a); float z = q.z * 0.5 + 0.5; v_up = normalize(q / size); if (fir) q.xy *= mix(1.0, 0.3, smoothstep(0.0, 1.0, z));
  v_pos = mid + q * size; v_colour = tone(z); gl_Position = u_matrix * vec4(v_pos, 1.0); }`;
const FS = `#version 300 es
precision highp float; in vec3 v_colour, v_up, v_pos; uniform float u_dark, u_radius; uniform vec2 u_middle; uniform vec3 u_ground; out vec4 fragColor; const vec3 SUN = vec3(-0.3807, 0.4568, 0.8037);
void main() { vec3 up = normalize(v_up); float sun = dot(up, SUN) * 0.5 + 0.5, light = (u_dark > 0.5 ? 0.72 : 0.79) + (u_dark > 0.5 ? 0.24 : 0.17) * (up.z * 0.5 + 0.5) + 0.08 * sun * sun;
  fragColor = vec4(mix(v_colour * light, u_ground, 0.65 * smoothstep(0.5, 1.0, length(v_pos.xy - u_middle) / u_radius)), 1.0); }`;
/** The soft shade on the ground under a tree: it is what makes it stand. A little towards the eye, or the land it lies on would hide it. */
const SHADE_VS = `#version 300 es
precision highp float;${LAND} out vec2 v_q; out float v_much;
void main() { float g = grown(), away = length(a_foot - u_eye); v_much = g * (u_dark > 0.5 ? 0.42 : 0.24) * (1.0 - smoothstep(0.6, 1.0, away / ${SHADE_M}.0)); if (v_much <= 0.0) { gl_Position = vec4(2.0, 2.0, 2.0, 1.0); return; }
  v_q = vec2(gl_VertexID & 1, gl_VertexID >> 1) * 2.0 - 1.0; vec3 p = a_foot + vec3(v_q * wide(g) * 1.3, 0.25); p = mix(p, u_eye, min(0.05, 0.7 / max(1.0, away))); gl_Position = u_matrix * vec4(p, 1.0); }`;
const SHADE_FS = `#version 300 es
precision mediump float; in vec2 v_q; in float v_much; out vec4 fragColor; void main() { float r = clamp(1.0 - dot(v_q, v_q), 0.0, 1.0); fragColor = vec4(0.0, 0.0, 0.0, v_much * r * r); }`;
const UNIFORMS = [
  'u_matrix',
  'u_eye',
  'u_reach',
  'u_shown',
  'u_dark',
  'u_radius',
  'u_middle',
  'u_ground',
  'u_points',
  'u_each',
];
function setup(g: WebGL2RenderingContext): boolean {
  if (prog || broken || g.isContextLost()) return !!prog;
  try {
    prog = {
      near: program(g, NEAR_VS, FS, UNIFORMS),
      far: program(g, FAR_VS, FS, UNIFORMS),
      shade: program(g, SHADE_VS, SHADE_FS, UNIFORMS),
    };
    corners = makeBuf(g, new Uint8Array(4));
    forms = FINE.map((fine) => {
      const m = treeMesh(fine),
        texture = g.createTexture();
      g.bindTexture(g.TEXTURE_2D, texture);
      g.pixelStorei(g.UNPACK_FLIP_Y_WEBGL, false);
      g.pixelStorei(g.UNPACK_PREMULTIPLY_ALPHA_WEBGL, false);
      g.pixelStorei(g.UNPACK_ALIGNMENT, 4);
      g.texImage2D(g.TEXTURE_2D, 0, g.RGBA32F, m.each * 2, m.points.length / 8 / m.each, 0, g.RGBA, g.FLOAT, m.points);
      for (const k of [g.TEXTURE_MIN_FILTER, g.TEXTURE_MAG_FILTER]) g.texParameteri(g.TEXTURE_2D, k, g.NEAREST);
      for (const k of [g.TEXTURE_WRAP_S, g.TEXTURE_WRAP_T]) g.texParameteri(g.TEXTURE_2D, k, g.CLAMP_TO_EDGE);
      g.bindTexture(g.TEXTURE_2D, null);
      g.bindVertexArray(null);
      return {
        first: 0,
        count: m.triangles.length,
        texture,
        ids: corners!,
        index: makeBuf(g, m.triangles, g.ELEMENT_ARRAY_BUFFER),
        each: m.each,
      };
    });
    forms.push({ first: 0, count: LID + 2, texture: null, ids: corners!, index: null, each: 0 });
  } catch (e) {
    if (!g.isContextLost()) [broken] = [true, console.warn('Trees: off:', e)];
    prog = null;
  }
  return !!prog;
}
const forget = (w: Wood) => {
  if (gl && !gl.isContextLost()) w.vaos.forEach((v) => gl!.deleteVertexArray(v)), gl.deleteBuffer(w.buf);
  [w.vaos, w.buf, w.land] = [[], null, -1];
};
const here = (): LngLat => ((c) => [c.lng, c.lat])(map.getCenter());
const lean = () =>
  ((c) => !!c && (!!c.saveData || /^(slow-2g|2g|3g)$/.test(c.effectiveType ?? '')))(
    (navigator as { connection?: { saveData?: boolean; effectiveType?: string } }).connection,
  );
/** Not over the photo, which has the trees itself. */
const on = () =>
  !broken &&
  !transitView &&
  SETTINGS.prefs().buildings3d &&
  root.dataset.mapView !== 'satellite' &&
  map.getPitch() > FLAT &&
  map.getZoom() >= MIN_ZOOM - 0.5 &&
  REACH[level()] > 0 &&
  !lean();
const reach = () => clamp(REACH[level()] * 2 ** (16 - map.getZoom()), 300, REACH[level()]);
function pick() {
  const now = performance.now();
  if (!on()) wanted = [];
  else {
    const cam = eye(),
      c = here(),
      at = mercatorLngLat(c, cam.east * 0.6, cam.north * 0.6);
    wanted = plotsAround(at, reach())
      .slice(0, KEEP - 20)
      .map((p) => {
        const w = woods.get(p.key) ?? {
          ...p,
          trees: null,
          asked: false,
          retryAt: 0,
          used: 0,
          land: -1,
          born: 0,
          count: 0,
          low: 0,
          high: 0,
          buf: null,
          vaos: [],
          m: new Float32Array(16),
        };
        return (woods.set(p.key, w), (w.used = now), w);
      });
    if (woods.size > KEEP)
      for (const w of [...woods.values()]
        .filter((o) => o.used !== now)
        .sort((a, b) => a.used - b.used)
        .slice(0, woods.size - KEEP))
        forget(w), woods.delete(w.key);
    if (!map.isMoving()) ask();
  }
  setVisible(LAYER, wanted.length > 0);
}
function ask() {
  for (const w of wanted) {
    if (loading >= PARALLEL) return;
    if (w.asked || Date.now() < w.retryAt) continue;
    [w.asked, loading] = [true, loading + 1];
    fetch(w.url, { priority: 'low', credentials: 'omit' } as RequestInit)
      .then(async (r) => {
        // (403, 404: there is no tree on this tile)
        w.trees = r.ok ? readTrees(await r.arrayBuffer(), w.center) : r.status < 500 ? new Float32Array() : null;
        if (!w.trees) throw new Error(`${r.status}`);
      })
      .catch(() => ([w.asked, w.retryAt] = [false, Date.now() + RETRY_MS]))
      .finally(() => (loading--, ask(), map.triggerRepaint()));
  }
}
/** Puts the trees on the land as it is drawn now, a tile or two in each picture; again when the land has become finer. */
function place(g: WebGL2RenderingContext) {
  const version = drawnLandVersion(),
    t0 = performance.now();
  if (!map.terrain || !wanted.some((w) => w.trees?.length && w.land !== version)) return;
  const land = drawnLand(),
    done = () => performance.now() - t0 > PLACE_MS;
  for (const fresh of [true, false])
    for (const w of wanted) {
      if (!w.trees?.length || w.land === version || w.land < 0 !== fresh) continue;
      if (done() || (!fresh && map.isMoving())) return map.triggerRepaint();
      const [ox, oy] = [w.center[0], w.center[1]],
        x0 = (ox + 180) / 360,
        sin = Math.sin((oy * Math.PI) / 180),
        y0 = 0.5 - Math.log((1 + sin) / (1 - sin)) / (4 * Math.PI),
        metre = 1 / (40075016.686 * Math.cos((oy * Math.PI) / 180));
      const stand = standTrees(w.trees, w.x * 1024 + w.y, (x, y) => land?.(x0 + x * metre, y0 - y * metre)),
        born = w.born || performance.now();
      forget(w);
      w.buf = makeBuf(g, new Uint8Array(stand.data));
      w.vaos = forms.map((f) =>
        makeVao(
          g,
          [
            [w.buf!, 0, 3, g.FLOAT, STRIDE, 0, 1],
            [w.buf!, 1, 4, g.UNSIGNED_BYTE, STRIDE, 12, 1],
            [w.buf!, 2, 1, g.UNSIGNED_BYTE, STRIDE, 16, 1],
          ],
          f.index ?? undefined,
        ),
      );
      Object.assign(w, { land: version, count: stand.count, low: stand.low, high: stand.high, born });
    }
}
function prepare(g: WebGL2RenderingContext, args: maplibregl.CustomRenderMethodInput) {
  frame = [];
  if (!setup(g) || !wanted.length || !map.terrain || transitView) return;
  place(g);
  const cam = eye(),
    c = here(),
    far = reach();
  for (const w of wanted) {
    if (!w.vaos.length || !w.count) continue;
    placeAt(w.m, args.defaultProjectionData.mainMatrix, w.center);
    if (boxOnScreen(w.m, -200, -140, w.low - 5, 200, 140, w.high + 2))
      frame.push({
        w,
        away: Math.hypot(boxDistance(w, mercatorLngLat(c, cam.east, cam.north)), Math.max(0, cam.up - w.high)),
      });
  }
  const seen = frame.map(({ w, away }) => ({ count: w.count, away }));
  fit = fitTrees(
    seen,
    [forms[0].count / 3 + 2, forms[1].count / 3 + 2, LID],
    Math.max(far, Math.hypot(cam.east, cam.north, cam.up - map.getCenterElevation()) + far * 0.5),
    MOST[level()],
  );
}
function draw(g: WebGL2RenderingContext) {
  if (!prog || !frame.length) return;
  const cam = eye(),
    c = here(),
    dark = currentTheme() === 'dark' ? 1 : 0,
    now = performance.now(),
    rise = risen(MIN_ZOOM);
  let growing = false;
  stats.triangles = 0;
  g.enable(g.DEPTH_TEST);
  [g.CULL_FACE, g.STENCIL_TEST].forEach((k) => g.disable(k));
  g.enable(g.BLEND);
  g.blendFuncSeparate(g.ZERO, g.ONE_MINUS_SRC_ALPHA, g.ZERO, g.ONE);
  g.depthMask(false);
  const one = (p: Program, w: Wood) => {
    const [mx, my] = middleOf(w.center, c),
      shown = clamp((now - w.born) / GROW_MS, 0, 1);
    growing ||= shown < 1;
    setUniforms(g, p.u, {
      u_matrix: w.m,
      u_eye: [mx + cam.east, my + cam.north, cam.up],
      u_middle: [mx, my],
      u_shown: rise * shown * shown * (3 - 2 * shown),
    });
    aim(g, p, w.center);
  };
  const twins = { near: [NEAR_VS, FS], far: [FAR_VS, FS], shade: [SHADE_VS, SHADE_FS] } as const;
  const use = (name: keyof typeof twins) => {
    const [vs, fs] = twins[name],
      p = twin(g, `the trees (${name})`, prog![name], (cut) => program(g, whole(vs), fs, [...UNIFORMS, ...cut]));
    g.useProgram(p.p);
    bindCut(g, p);
    setUniforms(g, p.u, {
      u_reach: fit.reach,
      u_dark: dark,
      u_radius: fit.reach,
      u_ground: LOOKS[dark ? 'dark' : 'light'].ground,
    });
    return p;
  };
  const shade = use('shade');
  for (const { w, away } of frame)
    if (away < SHADE_M)
      one(shade, w),
        g.bindVertexArray(w.vaos[FAR]),
        g.drawArraysInstanced(g.TRIANGLE_STRIP, 0, 4, seenAt(w.count, away, fit.reach));
  g.disable(g.BLEND);
  g.depthMask(true);
  for (const k of forms.keys()) {
    const these = frame.filter((f) => fineAt(f.away, fit.fine) === k),
      f = forms[k],
      p = these.length ? use(k === FAR ? 'far' : 'near') : null;
    if (!p) continue;
    if (f.texture) g.activeTexture(g.TEXTURE0), g.bindTexture(g.TEXTURE_2D, f.texture), g.uniform1i(p.u.u_points, 0);
    for (const { w, away } of these) {
      const n = seenAt(w.count, away, fit.reach);
      if (!n) continue;
      one(p, w);
      g.bindVertexArray(w.vaos[k]);
      f.index
        ? g.drawElementsInstanced(g.TRIANGLES, f.count, g.UNSIGNED_SHORT, 0, n)
        : g.drawArraysInstanced(g.TRIANGLE_FAN, 0, f.count, n);
      stats.triangles += (n * (f.index ? f.count : LID * 3)) / 3;
    }
  }
  g.bindVertexArray(null);
  if (growing) map.triggerRepaint();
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
  onAdd: (_map, g) =>
    void (gl !== g && ((gl = g), (prog = null), woods.forEach((w) => ([w.vaos, w.buf, w.land] = [[], null, -1])))),
  prerender: (g, args) => timed(() => prepare(g as WebGL2RenderingContext, args)),
  render: (g) => timed(() => draw(g as WebGL2RenderingContext)),
};
export const stats = {
  triangles: 0,
  ms: 0,
  tiles: () => wanted.length,
  ready: () => wanted.filter((w) => w.trees && (!w.trees.length || w.land >= 0)).length,
  trees: () => wanted.reduce((n, w) => n + w.count, 0),
  fit: () => fit,
};
if (CHECK_STYLES) (window as unknown as { trees3d?: typeof stats }).trees3d = stats;
/** Under the bridges and the houses in the list of layers; what hides what is a matter of depth. */
const add = () => map.getLayer(HOUSES) && ensureLayer(LAYER, layer, map.getLayer('bridges') ? 'bridges' : HOUSES);
export function start() {
  let timer = 0;
  const soon = () => {
    timer ||= window.setTimeout(() => ((timer = 0), pick()), 250);
  };
  for (const [ev, fn] of [
    ['styledata', () => (add(), soon())],
    ['move', soon],
    ['moveend', soon],
    ['terrain', soon],
    ['webglcontextrestored', () => ((gl = null), (prog = null))],
  ] as const)
    map.on(ev as never, fn as never);
  SETTINGS.onChange((patch) => 'buildings3d' in patch && pick());
  onLevel(soon);
  add();
  pick();
}
