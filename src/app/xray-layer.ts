// WebGL2 custom layer rendering mitred 3D screen-space lines for walks and tunnels (docs/map-terrain.md)
import type * as maplibregl from 'maplibre-gl';
import { map } from './map.ts';
import { overDraped, ramp } from './terrain.ts';
import { boxOnScreen, ensureLayer, makeBuf, makeVao, placeAt, program, setUniforms, setVisible, type Program } from './buildings.ts';
import { KIND, KINDS, type LineMesh } from '../xray-geometry.ts';

export type Rgba = [number, number, number, number];
type Drawable = { origin: LngLat; base: () => number; mesh: LineMesh; tint?: [kind: number, color: Rgba][] };
type Held = Drawable & { gpu: { vao: WebGLVertexArrayObject; buffer: WebGLBuffer } | null; matrix: Float32Array };
export const LAYER = 'xray';
const FLAT = 3, FADE_END = 12, SOFT = 0.6, WIDTH = [8, 8, 2.4, 10.5, 1.4], held = new Map<string, Held>();
const COLORS = new Float32Array([255, 211, 75, 255, 255, 225, 153, 255, 20, 22, 26, 255, 20, 22, 26, 191.25, 20, 22, 26, 204].map((v) => v / 255));
const LINE_VS = `#version 300 es
precision highp float;
uniform mat4 u_matrix; uniform vec2 u_half; uniform float u_near, u_fade, u_px;
uniform vec4 u_color[${KINDS}]; uniform float u_width[${KINDS}], u_soft[${KINDS}];
layout(location = 0) in vec2 a_corner; layout(location = 1) in vec3 a_prev; layout(location = 2) in vec3 a_a;
layout(location = 3) in vec3 a_b; layout(location = 4) in vec3 a_next; layout(location = 5) in float a_kind;
out float v_across, v_core; out vec4 v_color;
vec2 screen(vec4 c) { return c.xy / c.w * u_half; }
void main() {
  vec4 ca = u_matrix * vec4(a_a, 1.0), cb = u_matrix * vec4(a_b, 1.0), cp = u_matrix * vec4(a_prev, 1.0), cn = u_matrix * vec4(a_next, 1.0);
  if (ca.w < u_near && cb.w < u_near) { gl_Position = vec4(2.0, 2.0, 2.0, 1.0); return; }
  if (ca.w < u_near) { ca = mix(ca, cb, (u_near - ca.w) / (cb.w - ca.w)); cp = ca; }
  if (cb.w < u_near) { cb = mix(cb, ca, (u_near - cb.w) / (ca.w - cb.w)); cn = cb; }
  if (cp.w < u_near) cp = ca; if (cn.w < u_near) cn = cb;
  vec2 sa = screen(ca), sb = screen(cb), along = sb - sa, dir = length(along) > 1e-4 ? normalize(along) : vec2(1.0, 0.0);
  bool atA = a_corner.x < 0.5;
  vec2 other = atA ? sa - screen(cp) : screen(cn) - sb, tangent = normalize((length(other) > 1e-3 ? normalize(other) : dir) + dir + vec2(1e-6, 0.0));
  vec2 normal = vec2(-tangent.y, tangent.x);
  float mitre = 1.0 / max(dot(normal, vec2(-dir.y, dir.x)), 1e-3);
  if (mitre > 2.0) { normal = vec2(-dir.y, dir.x); mitre = 1.0; }
  int k = int(a_kind + 0.5);
  float half_w = 0.5 * u_width[k] * u_px, total = half_w + u_soft[k] * u_px;
  vec4 c = atA ? ca : cb;
  gl_Position = vec4(c.xy + (normal * a_corner.y * total * mitre) / u_half * c.w, 0.0, c.w);
  v_across = a_corner.y; v_core = half_w / total; v_color = u_color[k]; v_color.a *= u_fade;
}`;
const LINE_FS = `#version 300 es
precision mediump float;
in float v_across, v_core; in vec4 v_color; out vec4 fragColor;
void main() {
  float d = abs(v_across), a = v_color.a * max(1.0 - smoothstep(v_core - 0.08, v_core + 0.08, d), 0.25 * (1.0 - smoothstep(v_core, 1.0, d)));
  fragColor = vec4(v_color.rgb * a, a);
}`;

let gl: WebGL2RenderingContext | null = null, lineProg: Program | null = null, corners: WebGLBuffer | null = null, broken: string | null = null;
const widths = new Float32Array(KINDS), softs = new Float32Array(KINDS), tinted = new Float32Array(KINDS * 4);
const free = (d: Held) => {
  if (gl && d.gpu) {
    gl.deleteVertexArray(d.gpu.vao);
    gl.deleteBuffer(d.gpu.buffer);
  }
  d.gpu = null;
};
const syncShown = () => setVisible(LAYER, !!held.size && !(map.getPitch() <= FLAT && [...held.values()].every((d) => d.gpu)));
export function setDrawable(id: string, d: Drawable | null) {
  const old = held.get(id);
  if (old) free(old);
  if (d) held.set(id, { ...d, gpu: null, matrix: new Float32Array(16) });
  else held.delete(id);
  syncShown();
  map.triggerRepaint();
}
function setup(g: WebGL2RenderingContext): boolean {
  if (lineProg || broken || g.isContextLost()) return !!lineProg;
  try {
    lineProg = program(g, LINE_VS, LINE_FS, ['u_matrix', 'u_near', 'u_color', 'u_fade', 'u_half', 'u_px', 'u_width', 'u_soft']);
    corners = makeBuf(g, new Float32Array([0, -1, 0, 1, 1, -1, 1, 1]));
    return true;
  } catch (e) {
    if (!g.isContextLost()) console.warn('x-ray layer:', (broken = String(e)));
    return false;
  }
}
const upload = (g: WebGL2RenderingContext, d: Held, buffer = makeBuf(g, d.mesh.lines)) => ({
  buffer,
  vao: makeVao(g, [
    [corners!, 0, 2, g.FLOAT, 0, 0],
    ...([[1, 3, 0], [2, 3, 3], [3, 3, 6], [4, 3, 9], [5, 1, 12]] as const).map(([l, s, o]) => [buffer, l, s, g.FLOAT, 52, o * 4, 1] as const),
  ]),
});
const layer: maplibregl.CustomLayerInterface = {
  id: LAYER, type: 'custom', renderingMode: '3d',
  onAdd(_map, g) { gl = g; },
  onRemove() {
    for (const d of held.values()) free(d);
    if (gl && lineProg) gl.deleteProgram(lineProg.p);
    if (gl && corners) gl.deleteBuffer(corners);
    [gl, lineProg, corners] = [null, null, null];
  },
  render(g, args) {
    if (!held.size || !setup(g)) return;
    const prog = lineProg!, u = prog.u;
    let uploaded = false;
    for (const d of held.values()) if (!d.gpu) [d.gpu, uploaded] = [upload(g, d), true];
    if (uploaded) setTimeout(syncShown);
    const fade = ramp(map.getPitch(), FLAT, FADE_END), zoom = map.getZoom();
    if (fade < 0.01) return;
    const scale = (z0: number, w0: number, z1: number, w1: number) => w0 + (w1 - w0) * Math.min(1, Math.max(0, (zoom - z0) / (z1 - z0)));
    widths.set(WIDTH);
    widths[KIND.walk] = widths[KIND.walkUnder] = scale(10, 3.5, 17, 8);
    widths[KIND.walkCasing] = scale(10, 5, 17, 10.5);
    widths[KIND.walkArrow] = WIDTH[KIND.walkArrow] * scale(14.5, 0.6, 17, 1);
    softs.fill(SOFT * (0.55 + 0.45 * ramp(zoom, 15, 16.5)));
    let begun = false;
    for (const d of held.values()) {
      if (!d.mesh.lines.length) continue;
      placeAt(d.matrix, args.defaultProjectionData.mainMatrix, d.origin, d.base());
      const b = d.mesh.box;
      if (!boxOnScreen(d.matrix, b[0], b[1], b[2], b[3], b[4], b[5], 1.1)) continue;
      if (!begun) {
        begun = true;
        for (const cap of [g.DEPTH_TEST, g.CULL_FACE, g.STENCIL_TEST, g.SCISSOR_TEST]) g.disable(cap);
        g.colorMask(true, true, true, true);
        g.enable(g.BLEND);
        g.blendFunc(g.ONE, g.ONE_MINUS_SRC_ALPHA);
        g.useProgram(prog.p);
        setUniforms(g, u, { u_near: args.nearZ, u_fade: fade, u_half: [g.drawingBufferWidth / 2, g.drawingBufferHeight / 2], u_px: map.getPixelRatio() });
        g.uniform1fv(u.u_width, widths);
        g.uniform1fv(u.u_soft, softs);
      }
      g.uniformMatrix4fv(u.u_matrix, false, d.matrix);
      if (d.tint) {
        tinted.set(COLORS);
        for (const [k, [r, gr, bl, a]] of d.tint) tinted.set([r / 255, gr / 255, bl / 255, a], k * 4);
      }
      g.uniform4fv(u.u_color, d.tint ? tinted : COLORS);
      g.bindVertexArray(d.gpu!.vao);
      g.drawArraysInstanced(g.TRIANGLE_STRIP, 0, 4, d.mesh.lines.length / 13);
    }
    g.bindVertexArray(null);
  },
};
const addLayer = () => ensureLayer(LAYER, layer, overDraped(LAYER, 'buildings', 'bridges')) && syncShown();
export function start() {
  map.on('styledata', addLayer);
  map.on('pitch', syncShown);
  addLayer();
}
