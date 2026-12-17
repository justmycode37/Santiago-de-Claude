// WebGL2 custom layer rendering mitred 3D screen-space lines for walks and tunnels (docs/map-terrain.md)
import * as maplibregl from 'maplibre-gl';
import { map } from './map.ts';
import { overDraped, ramp } from './terrain.ts';
import { mul, program, type Program } from './buildings.ts';
import { KIND, KINDS, type LineMesh } from '../xray-geometry.ts';

export type Rgba = [number, number, number, number];
interface Drawable { origin: LngLat; base: () => number; mesh: LineMesh; tint?: [kind: number, color: Rgba][] }
interface Gpu { vao: WebGLVertexArrayObject; buffer: WebGLBuffer }
interface Held extends Drawable { gpu: Gpu | null; matrix: Float32Array }

export const LAYER = 'xray';
const FLAT = 3, FADE_END = 12, SOFT = 0.6;
const WIDTH = [8, 8, 2.4, 10.5, 1.4];
const COLORS = new Float32Array([
  255, 211, 75, 255, 255, 225, 153, 255, 20, 22, 26, 255, 20, 22, 26, 191.25, 20, 22, 26, 204,
].map((v) => v / 255));

const held = new Map<string, Held>();

export function setDrawable(id: string, d: Drawable | null) {
  const old = held.get(id);
  if (old) { free(old); held.delete(id); }
  if (d) held.set(id, { ...d, gpu: null, matrix: new Float32Array(16) });
  syncShown();
  map.triggerRepaint();
}

function syncShown() {
  try {
    if (!map.getLayer(LAYER)) return;
    const idle = !held.size || (map.getPitch() <= FLAT && [...held.values()].every((d) => d.gpu));
    const visibility = idle ? 'none' : 'visible';
    if ((map.getLayoutProperty(LAYER, 'visibility') ?? 'visible') !== visibility) {
      map.setLayoutProperty(LAYER, 'visibility', visibility, { validate: false });
    }
  } catch { /* style loading */ }
}

const LINE_VS = `#version 300 es
precision highp float;
uniform mat4 u_matrix;
uniform vec2 u_half;
uniform float u_near, u_fade, u_px;
uniform vec4 u_color[${KINDS}];
uniform float u_width[${KINDS}], u_soft[${KINDS}];
layout(location = 0) in vec2 a_corner;
layout(location = 1) in vec3 a_prev;
layout(location = 2) in vec3 a_a;
layout(location = 3) in vec3 a_b;
layout(location = 4) in vec3 a_next;
layout(location = 5) in float a_kind;
out float v_across, v_core;
out vec4 v_color;
vec2 screen(vec4 c) { return c.xy / c.w * u_half; }
void main() {
  vec4 ca = u_matrix * vec4(a_a, 1.0), cb = u_matrix * vec4(a_b, 1.0);
  vec4 cp = u_matrix * vec4(a_prev, 1.0), cn = u_matrix * vec4(a_next, 1.0);
  if (ca.w < u_near && cb.w < u_near) { gl_Position = vec4(2.0, 2.0, 2.0, 1.0); return; }
  if (ca.w < u_near) { ca = mix(ca, cb, (u_near - ca.w) / (cb.w - ca.w)); cp = ca; }
  if (cb.w < u_near) { cb = mix(cb, ca, (u_near - cb.w) / (ca.w - cb.w)); cn = cb; }
  if (cp.w < u_near) cp = ca;
  if (cn.w < u_near) cn = cb;
  vec2 sa = screen(ca), sb = screen(cb), along = sb - sa;
  vec2 dir = length(along) > 1e-4 ? normalize(along) : vec2(1.0, 0.0);
  bool atA = a_corner.x < 0.5;
  vec2 other = atA ? sa - screen(cp) : screen(cn) - sb;
  vec2 tangent = normalize((length(other) > 1e-3 ? normalize(other) : dir) + dir + vec2(1e-6, 0.0));
  vec2 normal = vec2(-tangent.y, tangent.x);
  float mitre = 1.0 / max(dot(normal, vec2(-dir.y, dir.x)), 1e-3);
  if (mitre > 2.0) { normal = vec2(-dir.y, dir.x); mitre = 1.0; }
  int k = int(a_kind + 0.5);
  float half_w = 0.5 * u_width[k] * u_px, total = half_w + u_soft[k] * u_px;
  vec4 c = atA ? ca : cb;
  gl_Position = vec4(c.xy + (normal * a_corner.y * total * mitre) / u_half * c.w, 0.0, c.w);
  v_across = a_corner.y;
  v_core = half_w / total;
  v_color = u_color[k];
  v_color.a *= u_fade;
}`;
const LINE_FS = `#version 300 es
precision mediump float;
in float v_across, v_core;
in vec4 v_color;
out vec4 fragColor;
void main() {
  float d = abs(v_across);
  float a = v_color.a * max(1.0 - smoothstep(v_core - 0.08, v_core + 0.08, d), 0.25 * (1.0 - smoothstep(v_core, 1.0, d)));
  fragColor = vec4(v_color.rgb * a, a);
}`;

let gl: WebGL2RenderingContext | null = null, lineProg: Program | null = null, corners: WebGLBuffer | null = null;
let broken: string | null = null;

function setup(g: WebGL2RenderingContext): boolean {
  if (lineProg) return true;
  if (broken || g.isContextLost()) return false;
  try {
    lineProg = program(g, LINE_VS, LINE_FS, ['u_matrix', 'u_near', 'u_color', 'u_fade', 'u_half', 'u_px', 'u_width', 'u_soft']);
  } catch (e) {
    if (!g.isContextLost()) { broken = String(e); console.warn('x-ray layer:', e); }
    return false;
  }
  corners = g.createBuffer();
  g.bindBuffer(g.ARRAY_BUFFER, corners);
  g.bufferData(g.ARRAY_BUFFER, new Float32Array([0, -1, 0, 1, 1, -1, 1, 1]), g.STATIC_DRAW);
  return true;
}

function upload(g: WebGL2RenderingContext, d: Held): Gpu {
  const buffer = g.createBuffer()!, vao = g.createVertexArray()!;
  g.bindVertexArray(vao);
  g.bindBuffer(g.ARRAY_BUFFER, corners);
  g.enableVertexAttribArray(0);
  g.vertexAttribPointer(0, 2, g.FLOAT, false, 0, 0);
  g.bindBuffer(g.ARRAY_BUFFER, buffer);
  g.bufferData(g.ARRAY_BUFFER, d.mesh.lines, g.STATIC_DRAW);
  for (const [loc, size, offset] of [[1, 3, 0], [2, 3, 3], [3, 3, 6], [4, 3, 9], [5, 1, 12]] as const) {
    g.enableVertexAttribArray(loc);
    g.vertexAttribDivisor(loc, 1);
    g.vertexAttribPointer(loc, size, g.FLOAT, false, 52, offset * 4);
  }
  g.bindVertexArray(null);
  return { vao, buffer };
}

function free(d: Held) {
  if (gl && d.gpu) { gl.deleteVertexArray(d.gpu.vao); gl.deleteBuffer(d.gpu.buffer); }
  d.gpu = null;
}

function onScreen(m: Float32Array, box: number[]): boolean {
  let x0 = Infinity, y0 = Infinity, x1 = -Infinity, y1 = -Infinity;
  for (let i = 0; i < 8; i++) {
    const x = box[i & 1 ? 3 : 0], y = box[i & 2 ? 4 : 1], z = box[i & 4 ? 5 : 2];
    const w = m[3] * x + m[7] * y + m[11] * z + m[15];
    if (w <= 0) return true;
    const cx = (m[0] * x + m[4] * y + m[8] * z + m[12]) / w, cy = (m[1] * x + m[5] * y + m[9] * z + m[13]) / w;
    if (cx < x0) x0 = cx; if (cx > x1) x1 = cx;
    if (cy < y0) y0 = cy; if (cy > y1) y1 = cy;
  }
  return !(x1 < -1.1 || x0 > 1.1 || y1 < -1.1 || y0 > 1.1);
}

const widths = new Float32Array(KINDS), softs = new Float32Array(KINDS), tinted = new Float32Array(KINDS * 4);
const local = new Float64Array(16);

const layer: maplibregl.CustomLayerInterface = {
  id: LAYER,
  type: 'custom',
  renderingMode: '3d',
  onAdd(_map, g) { gl = g; },
  onRemove() {
    for (const d of held.values()) free(d);
    if (gl && lineProg) gl.deleteProgram(lineProg.p);
    if (gl) gl.deleteBuffer(corners);
    gl = null; lineProg = null; corners = null;
  },
  render(g, args) {
    if (!held.size || !setup(g)) return;
    const prog = lineProg!;
    let uploaded = false;
    for (const d of held.values()) if (!d.gpu) { d.gpu = upload(g, d); uploaded = true; }
    if (uploaded) setTimeout(syncShown);
    const fade = ramp(map.getPitch(), FLAT, FADE_END);
    if (fade < 0.01) return;
    const zoom = map.getZoom();
    const walkScale = (z0: number, w0: number, z1: number, w1: number) => w0 + (w1 - w0) * Math.min(1, Math.max(0, (zoom - z0) / (z1 - z0)));
    widths.set(WIDTH);
    widths[KIND.walk] = widths[KIND.walkUnder] = walkScale(10, 3.5, 17, 8);
    widths[KIND.walkCasing] = walkScale(10, 5, 17, 10.5);
    widths[KIND.walkArrow] = WIDTH[KIND.walkArrow] * walkScale(14.5, 0.6, 17, 1);
    softs.fill(SOFT * (0.55 + 0.45 * ramp(zoom, 15, 16.5)));
    let begun = false;
    for (const d of held.values()) {
      if (!d.mesh.lines.length) continue;
      const at = maplibregl.MercatorCoordinate.fromLngLat(d.origin, d.base()), s = at.meterInMercatorCoordinateUnits();
      local.fill(0);
      local[0] = s; local[5] = -s; local[10] = s; local[12] = at.x; local[13] = at.y; local[14] = at.z; local[15] = 1;
      mul(d.matrix, args.defaultProjectionData.mainMatrix, local);
      if (!onScreen(d.matrix, d.mesh.box)) continue;
      if (!begun) {
        begun = true;
        for (const cap of [g.DEPTH_TEST, g.CULL_FACE, g.STENCIL_TEST, g.SCISSOR_TEST]) g.disable(cap);
        g.colorMask(true, true, true, true);
        g.enable(g.BLEND);
        g.blendFunc(g.ONE, g.ONE_MINUS_SRC_ALPHA);
        g.useProgram(prog.p);
        g.uniform1f(prog.u.u_near, args.nearZ);
        g.uniform1f(prog.u.u_fade, fade);
        g.uniform2f(prog.u.u_half, g.drawingBufferWidth / 2, g.drawingBufferHeight / 2);
        g.uniform1f(prog.u.u_px, map.getPixelRatio());
        g.uniform1fv(prog.u.u_width, widths);
        g.uniform1fv(prog.u.u_soft, softs);
      }
      g.uniformMatrix4fv(prog.u.u_matrix, false, d.matrix);
      if (d.tint) {
        tinted.set(COLORS);
        for (const [k, [r, gr, b, a]] of d.tint) {
          const o = k * 4;
          tinted[o] = r / 255; tinted[o + 1] = gr / 255; tinted[o + 2] = b / 255; tinted[o + 3] = a;
        }
        g.uniform4fv(prog.u.u_color, tinted);
      } else g.uniform4fv(prog.u.u_color, COLORS);
      g.bindVertexArray(d.gpu!.vao);
      g.drawArraysInstanced(g.TRIANGLE_STRIP, 0, 4, d.mesh.lines.length / 13);
    }
    g.bindVertexArray(null);
  },
};

function addLayer() {
  try {
    if (!map.getSource('route')) return;
    const order = map.getLayersOrder();
    const before = overDraped(LAYER, 'buildings', 'bridges');
    if (!map.getLayer(LAYER)) map.addLayer(layer, before);
    else if (before && order[order.indexOf(before) - 1] !== LAYER) map.moveLayer(LAYER, before);
    syncShown();
  } catch { /* style loading */ }
}

export function start() {
  map.on('styledata', addLayer);
  map.on('pitch', syncShown);
  addLayer();
}
