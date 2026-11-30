// ---------- The glass layer of the tilted map: train stations (docs/map-terrain.md) ----------
// One WebGL layer draws whatever station-ghost.ts hands it (setDrawable), each a GhostMesh (ghost-geometry.ts) in its
// own metres. In three passes over all of them: what lies under ground, then the frosted ground (the veil) over it, so
// it is seen through the ground, then the rest. Lines are strips of two triangles, as wide on the screen at any
// distance, with a soft edge; the lines of a path are mitred into each other, so a curve is one continuous stroke,
// without a seam or a dot at its points. Faces are glass. Nothing is depth tested: what is under ground shows through
// the ground. Each kind fades in over its own tilt, and each thing with its zoom.
import * as maplibregl from 'maplibre-gl';
import { map } from './map.ts';
import { ramp } from './terrain.ts';
import { KINDS, type GhostMesh } from '../ghost-geometry.ts';
import { currentTheme } from '../theme.ts';

export interface Drawable {
  /** Where its metres start (x east, y north). */
  origin: LngLat;
  /** The height (m above sea, as the map draws the ground) its z 0 stands at. */
  base: () => number;
  /** How much it shows at a zoom (0–1). */
  zoomFade: (zoom: number) => number;
  mesh: GhostMesh;
}
interface Held extends Drawable { gpu: Gpu | null }
interface Gpu { vaos: WebGLVertexArrayObject[]; buffers: WebGLBuffer[] }

const LAYER = 'ghosts';
const held = new Map<string, Held>();

/** Draws `d` under the name `id` (replacing what had it), or stops drawing it (null). */
export function setDrawable(id: string, d: Drawable | null) {
  const old = held.get(id);
  if (old) { free(old); held.delete(id); }
  if (d) held.set(id, { ...d, gpu: null });
  map.triggerRepaint();
}

// ---- How each kind looks (KIND in ghost-geometry.ts: shell, floor, wall, roof, plate, ridge, room, link, column,
//      walk, walkUnder, walkArrow) ----
// The outside leads: a strong outline, glass faces lit by where they face, finer corners and ridges. The inside is
// quieter and comes later in the tilt: the floors, then what joins them, then the floor plan and the columns.
/** Lines' widths on the screen (CSS px); faces have none. */
const WIDTH = [2.0, 1.1, 0, 0, 0, 1.15, 0.8, 1.6, 0.8, 5.5, 5.5, 1.7];
/** The tilts (degrees) over which each kind fades in. */
const FADE_IN: [number, number][] = [[5, 20], [14, 30], [5, 20], [5, 20], [14, 30], [5, 20], [24, 42], [18, 36], [26, 44], [3, 12], [3, 12], [3, 12]];
type Rgba = [number, number, number, number];
interface Look { above: Rgba[]; under: Rgba[]; veil: Rgba }
const LOOKS: Record<'light' | 'dark', Look> = {
  // on the light map, black ink: near-black outlines, grey glass (lighter where it catches the light); what lies
  // under ground in softer greys, seen through white frosted ground
  light: {
    above: [[16, 16, 20, 0.95], [40, 40, 48, 0.5], [20, 20, 26, 0.12], [20, 20, 26, 0.16], [30, 30, 40, 0.08], [18, 18, 24, 0.78],
      [45, 45, 55, 0.42], [28, 28, 36, 0.62], [40, 40, 50, 0.46], [255, 205, 50, 1], [235, 150, 20, 1], [20, 22, 26, 1]],
    under: [[70, 70, 84, 0.82], [80, 80, 95, 0.55], [60, 60, 75, 0.1], [60, 60, 75, 0.12], [70, 70, 88, 0.1], [70, 70, 84, 0.5],
      [88, 88, 102, 0.38], [60, 60, 75, 0.55], [80, 80, 95, 0.4], [255, 205, 50, 1], [235, 150, 20, 1], [20, 22, 26, 1]],
    veil: [255, 255, 255, 0.45],
  },
  dark: {
    above: [[200, 235, 255, 0.92], [150, 195, 255, 0.4], [150, 200, 255, 0.17], [150, 200, 255, 0.2], [150, 190, 255, 0.06], [190, 228, 255, 0.7],
      [160, 195, 240, 0.32], [120, 235, 220, 0.55], [170, 205, 250, 0.32], [255, 211, 75, 1], [255, 170, 70, 1], [20, 22, 26, 1]],
    under: [[190, 175, 255, 0.85], [170, 155, 255, 0.45], [170, 160, 255, 0.12], [170, 160, 255, 0.14], [170, 155, 255, 0.08], [185, 170, 255, 0.5],
      [170, 160, 250, 0.3], [120, 235, 220, 0.5], [175, 165, 250, 0.3], [255, 211, 75, 1], [255, 170, 70, 1], [20, 22, 26, 1]],
    veil: [70, 82, 118, 0.42],
  },
};
// the colours as the shader takes them, worked out once per theme
const COLORS = { light: { above: [] as number[], under: [] as number[] }, dark: { above: [] as number[], under: [] as number[] } };
const flat = (c: Rgba[]) => c.flatMap(([r, g, b, a]) => [r / 255, g / 255, b / 255, a]);
for (const t of ['light', 'dark'] as const) { COLORS[t].above = flat(LOOKS[t].above); COLORS[t].under = flat(LOOKS[t].under); }

const COMMON = `#version 300 es
precision highp float;
uniform mat4 u_matrix;     // the thing's metres → clip space
uniform float u_near;      // the camera's near plane, as clip w
uniform vec4 u_color[${KINDS}];
uniform float u_fade[${KINDS}];
uniform float u_alpha;     // the thing's own fade (its zoom)
`;
const LINE_VS = COMMON + `
uniform vec2 u_half;       // half the drawing buffer (px)
uniform float u_px;        // device pixels to a CSS pixel
uniform float u_width[${KINDS}];
layout(location = 0) in vec2 a_corner; // x: 0 at a, 1 at b; y: −1 / +1 across
layout(location = 1) in vec3 a_prev;   // the path's point before a (a itself at its start)
layout(location = 2) in vec3 a_a;
layout(location = 3) in vec3 a_b;
layout(location = 4) in vec3 a_next;   // the point after b (b itself at its end)
layout(location = 5) in float a_kind;
out float v_across;
out float v_core;
out vec4 v_color;
const float GLOW = 1.4; // px of soft edge on each side
vec2 screen(vec4 c) { return c.xy / c.w * u_half; }
void main() {
  vec4 ca = u_matrix * vec4(a_a, 1.0), cb = u_matrix * vec4(a_b, 1.0);
  vec4 cp = u_matrix * vec4(a_prev, 1.0), cn = u_matrix * vec4(a_next, 1.0);
  // a line that passes behind the camera is cut at its near plane
  if (ca.w < u_near && cb.w < u_near) { gl_Position = vec4(2.0, 2.0, 2.0, 1.0); return; }
  if (ca.w < u_near) { ca = mix(ca, cb, (u_near - ca.w) / (cb.w - ca.w)); cp = ca; }
  if (cb.w < u_near) { cb = mix(cb, ca, (u_near - cb.w) / (ca.w - cb.w)); cn = cb; }
  if (cp.w < u_near) cp = ca;
  if (cn.w < u_near) cn = cb;
  vec2 sa = screen(ca), sb = screen(cb), sp = screen(cp), sn = screen(cn);
  vec2 along = sb - sa;
  vec2 dir = length(along) > 1e-4 ? normalize(along) : vec2(1.0, 0.0);
  // the join with the neighbour at this end: offset along the bisector, as far as keeps the width (a mitre), so the
  // two lines meet edge to edge, without a seam or an overlap
  bool atA = a_corner.x < 0.5;
  vec2 other = atA ? sa - sp : sn - sb;
  vec2 dOther = length(other) > 1e-3 ? normalize(other) : dir;
  vec2 tangent = normalize(dOther + dir + vec2(1e-6, 0.0));
  vec2 normal = vec2(-tangent.y, tangent.x);
  float mitre = 1.0 / max(dot(normal, vec2(-dir.y, dir.x)), 1e-3);
  // a join sharper than about 60° would make a long spike: there the lines just meet square
  if (mitre > 2.0) { normal = vec2(-dir.y, dir.x); mitre = 1.0; }
  int k = int(a_kind + 0.5);
  float half_w = 0.5 * u_width[k] * u_px, total = half_w + GLOW * u_px;
  vec4 c = atA ? ca : cb;
  vec2 off = normal * a_corner.y * total * mitre;
  gl_Position = vec4(c.xy + off / u_half * c.w, 0.0, c.w);
  v_across = a_corner.y;
  v_core = half_w / total;
  v_color = u_color[k];
  v_color.a *= u_fade[k] * u_alpha;
}`;
const LINE_FS = `#version 300 es
precision mediump float;
in float v_across;
in float v_core;
in vec4 v_color;
out vec4 fragColor;
void main() {
  float d = abs(v_across);
  float core = 1.0 - smoothstep(v_core - 0.08, v_core + 0.08, d);
  float glow = 0.25 * (1.0 - smoothstep(v_core, 1.0, d));
  float a = v_color.a * max(core, glow);
  fragColor = vec4(v_color.rgb * a, a);
}`;
const FILL_VS = COMMON + `
layout(location = 0) in vec4 a_v; // x, y, z, kind
layout(location = 1) in float a_light; // how much light the face catches (0-1)
out vec4 v_color;
void main() {
  vec4 c = u_matrix * vec4(a_v.xyz, 1.0);
  c.w = max(c.w, u_near);
  gl_Position = vec4(c.xy, 0.0, c.w);
  int k = int(a_v.w + 0.5);
  v_color = u_color[k];
  // sides that face the light brighter and clearer, those turned away darker: the volume reads as a shape
  v_color.rgb = mix(v_color.rgb * 0.55, mix(v_color.rgb, vec3(1.0), 0.35), a_light);
  v_color.a *= u_fade[k] * u_alpha * mix(0.7, 1.4, a_light);
}`;
const FILL_FS = `#version 300 es
precision mediump float;
in vec4 v_color;
out vec4 fragColor;
// (not premultiplied: the faces go into the glass buffer, where the strongest of them wins, see drawGlass)
void main() { fragColor = v_color; }`;
// The glass buffer laid over the map once
const GLASS_VS = `#version 300 es
out vec2 v_uv;
void main() {
  vec2 p = vec2(float((gl_VertexID << 1) & 2), float(gl_VertexID & 2)); // one triangle over the whole screen
  v_uv = p;
  gl_Position = vec4(p * 2.0 - 1.0, 0.0, 1.0);
}`;
const GLASS_FS = `#version 300 es
precision mediump float;
uniform sampler2D u_glass;
in vec2 v_uv;
out vec4 fragColor;
void main() {
  vec4 c = texture(u_glass, v_uv);
  fragColor = vec4(c.rgb * c.a, c.a);
}`;
const VEIL_VS = `#version 300 es
precision highp float;
uniform mat4 u_matrix;
uniform float u_near;
layout(location = 0) in vec4 a_v; // x, y, z and how strong the glass is there
out float v_a;
void main() {
  vec4 c = u_matrix * vec4(a_v.xyz, 1.0);
  c.w = max(c.w, u_near);
  gl_Position = vec4(c.xy, 0.0, c.w);
  v_a = a_v.w;
}`;
const VEIL_FS = `#version 300 es
precision mediump float;
uniform vec4 u_color;
in float v_a;
out vec4 fragColor;
void main() {
  float a = u_color.a * v_a * v_a * (3.0 - 2.0 * v_a);
  fragColor = vec4(u_color.rgb * a, a);
}`;

type Program = { p: WebGLProgram; u: Record<string, WebGLUniformLocation | null> };
let gl: WebGL2RenderingContext | null = null;
let lineProg: Program | null = null, fillProg: Program | null = null, veilProg: Program | null = null, glassProg: Program | null = null;
// The glass faces are drawn into a buffer of their own first, keeping per pixel only the strongest face (blending
// by MAX), and that is laid over the map once: overlapping walls and roofs stay one pane of glass instead of adding up
// to a dark mass.
let glass: { fbo: WebGLFramebuffer; tex: WebGLTexture; w: number; h: number } | null = null;
function glassBuffer(g: WebGL2RenderingContext) {
  const w = g.drawingBufferWidth, h = g.drawingBufferHeight;
  if (glass && glass.w === w && glass.h === h) return glass;
  if (glass) { g.deleteFramebuffer(glass.fbo); g.deleteTexture(glass.tex); }
  const tex = g.createTexture()!;
  g.bindTexture(g.TEXTURE_2D, tex);
  g.texImage2D(g.TEXTURE_2D, 0, g.RGBA, w, h, 0, g.RGBA, g.UNSIGNED_BYTE, null);
  for (const [k, v] of [[g.TEXTURE_MIN_FILTER, g.NEAREST], [g.TEXTURE_MAG_FILTER, g.NEAREST], [g.TEXTURE_WRAP_S, g.CLAMP_TO_EDGE], [g.TEXTURE_WRAP_T, g.CLAMP_TO_EDGE]]) g.texParameteri(g.TEXTURE_2D, k, v);
  const fbo = g.createFramebuffer()!;
  g.bindFramebuffer(g.FRAMEBUFFER, fbo);
  g.framebufferTexture2D(g.FRAMEBUFFER, g.COLOR_ATTACHMENT0, g.TEXTURE_2D, tex, 0);
  glass = { fbo, tex, w, h };
  return glass;
}
let corners: WebGLBuffer | null = null;

function program(g: WebGL2RenderingContext, vs: string, fs: string, uniforms: string[]): Program {
  const p = g.createProgram()!;
  for (const [type, src] of [[g.VERTEX_SHADER, vs], [g.FRAGMENT_SHADER, fs]] as const) {
    const s = g.createShader(type)!;
    g.shaderSource(s, src);
    g.compileShader(s);
    if (!g.getShaderParameter(s, g.COMPILE_STATUS)) throw new Error(g.getShaderInfoLog(s) || 'shader');
    g.attachShader(p, s);
  }
  g.linkProgram(p);
  if (!g.getProgramParameter(p, g.LINK_STATUS)) throw new Error(g.getProgramInfoLog(p) || 'program');
  return { p, u: Object.fromEntries(uniforms.map((n) => [n, g.getUniformLocation(p, n)])) };
}

// VAOs of a drawable: [lines under, lines over, fills under, fills over, veil]
function upload(g: WebGL2RenderingContext, d: Held): Gpu {
  const buf = (data: Float32Array) => {
    const b = g.createBuffer()!;
    g.bindBuffer(g.ARRAY_BUFFER, b);
    g.bufferData(g.ARRAY_BUFFER, data, g.STATIC_DRAW);
    return b;
  };
  const { lines, underLines, fills, underFills, veil } = d.mesh;
  const lineBuf = buf(lines), fillBuf = buf(fills), veilBuf = buf(veil);
  // the lines from `first` on, one instance each, over the four corners of a line's strip
  const lineVao = (first: number) => {
    const vao = g.createVertexArray()!;
    g.bindVertexArray(vao);
    g.bindBuffer(g.ARRAY_BUFFER, corners);
    g.enableVertexAttribArray(0);
    g.vertexAttribPointer(0, 2, g.FLOAT, false, 0, 0);
    g.bindBuffer(g.ARRAY_BUFFER, lineBuf);
    for (const [loc, size, offset] of [[1, 3, 0], [2, 3, 3], [3, 3, 6], [4, 3, 9], [5, 1, 12]] as const) {
      g.enableVertexAttribArray(loc);
      g.vertexAttribPointer(loc, size, g.FLOAT, false, 13 * 4, (first * 13 + offset) * 4);
      g.vertexAttribDivisor(loc, 1);
    }
    return vao;
  };
  // faces: five numbers a corner (x, y, z, kind, light), from corner `first` on
  const fillVao = (first: number) => {
    const vao = g.createVertexArray()!;
    g.bindVertexArray(vao);
    g.bindBuffer(g.ARRAY_BUFFER, fillBuf);
    g.enableVertexAttribArray(0);
    g.vertexAttribPointer(0, 4, g.FLOAT, false, 20, first * 20);
    g.enableVertexAttribArray(1);
    g.vertexAttribPointer(1, 1, g.FLOAT, false, 20, first * 20 + 16);
    return vao;
  };
  // the veil: four numbers a corner (x, y, z, strength)
  const veilVao = g.createVertexArray()!;
  g.bindVertexArray(veilVao);
  g.bindBuffer(g.ARRAY_BUFFER, veilBuf);
  g.enableVertexAttribArray(0);
  g.vertexAttribPointer(0, 4, g.FLOAT, false, 16, 0);
  const vaos = [lineVao(0), lineVao(underLines), fillVao(0), fillVao(underFills), veilVao];
  g.bindVertexArray(null);
  return { vaos, buffers: [lineBuf, fillBuf, veilBuf] };
}
function free(d: Held) {
  if (gl && d.gpu) {
    for (const v of d.gpu.vaos) gl.deleteVertexArray(v);
    for (const b of d.gpu.buffers) gl.deleteBuffer(b);
  }
  d.gpu = null;
}

/** a × b, 4×4 column-major, in double precision (the map's matrix is for the whole world in 0–1: its float32 copy
 *  would put things metres off). */
function mul(a: ArrayLike<number>, b: number[]): Float32Array {
  const o = new Float32Array(16);
  for (let c = 0; c < 4; c++) for (let r = 0; r < 4; r++) {
    o[c * 4 + r] = a[r] * b[c * 4] + a[4 + r] * b[c * 4 + 1] + a[8 + r] * b[c * 4 + 2] + a[12 + r] * b[c * 4 + 3];
  }
  return o;
}

const layer: maplibregl.CustomLayerInterface = {
  id: LAYER,
  type: 'custom',
  renderingMode: '3d',
  onAdd(_map, g) {
    gl = g;
    const common = ['u_matrix', 'u_near', 'u_color', 'u_fade', 'u_alpha'];
    lineProg = program(g, LINE_VS, LINE_FS, [...common, 'u_half', 'u_px', 'u_width']);
    fillProg = program(g, FILL_VS, FILL_FS, common);
    veilProg = program(g, VEIL_VS, VEIL_FS, ['u_matrix', 'u_near', 'u_color']);
    glassProg = program(g, GLASS_VS, GLASS_FS, ['u_glass']);
    corners = g.createBuffer();
    g.bindBuffer(g.ARRAY_BUFFER, corners);
    g.bufferData(g.ARRAY_BUFFER, new Float32Array([0, -1, 0, 1, 1, -1, 1, 1]), g.STATIC_DRAW);
  },
  onRemove() {
    for (const d of held.values()) free(d);
    if (gl) for (const p of [lineProg, fillProg, veilProg, glassProg]) if (p) gl.deleteProgram(p.p);
    if (gl && glass) { gl.deleteFramebuffer(glass.fbo); gl.deleteTexture(glass.tex); }
    glass = null; glassProg = null;
    if (gl) gl.deleteBuffer(corners);
    gl = null; lineProg = fillProg = veilProg = null; corners = null;
  },
  render(g, args) {
    if (!lineProg || !fillProg || !veilProg || !glassProg || !held.size) return;
    // on the GPU as soon as they come, also while the map is flat: a tilt then only draws
    for (const d of held.values()) d.gpu ||= upload(g, d);
    const pitch = map.getPitch(), zoom = map.getZoom();
    const fades = FADE_IN.map(([from, to]) => ramp(pitch, from, to));
    if (Math.max(...fades) < 0.01) return;
    const look = LOOKS[currentTheme()];
    const shown: { d: Held; matrix: Float32Array; alpha: number }[] = [];
    for (const d of held.values()) {
      const alpha = d.zoomFade(zoom);
      if (alpha < 0.01) continue;
      const at = maplibregl.MercatorCoordinate.fromLngLat(d.origin, d.base());
      const s = at.meterInMercatorCoordinateUnits();
      shown.push({ d, alpha, matrix: mul(args.defaultProjectionData.mainMatrix, [s, 0, 0, 0, 0, -s, 0, 0, 0, 0, s, 0, at.x, at.y, at.z, 1]) });
    }
    if (!shown.length) return;
    g.disable(g.DEPTH_TEST);
    g.disable(g.CULL_FACE);
    g.disable(g.STENCIL_TEST);
    g.disable(g.SCISSOR_TEST);
    g.colorMask(true, true, true, true);
    g.enable(g.BLEND);
    g.blendFunc(g.ONE, g.ONE_MINUS_SRC_ALPHA);
    const uniforms = (prog: Program, matrix: Float32Array, alpha: number, colors: number[]) => {
      g.useProgram(prog.p);
      g.uniformMatrix4fv(prog.u.u_matrix, false, matrix);
      g.uniform1f(prog.u.u_near, args.nearZ);
      g.uniform4fv(prog.u.u_color, colors);
      g.uniform1fv(prog.u.u_fade, fades);
      g.uniform1f(prog.u.u_alpha, alpha);
    };
    const draw = (under: boolean) => {
      const colors = COLORS[currentTheme()][under ? 'under' : 'above'];
      // the glass faces: into the glass buffer, the strongest face per pixel; then over the map, once
      const faces = shown.filter(({ d }) => (under ? d.mesh.underFills : d.mesh.fills.length / 5 - d.mesh.underFills) > 0);
      if (faces.length) {
        const target = g.getParameter(g.FRAMEBUFFER_BINDING) as WebGLFramebuffer | null;
        const viewport = g.getParameter(g.VIEWPORT) as Int32Array;
        const buf = glassBuffer(g);
        g.bindFramebuffer(g.FRAMEBUFFER, buf.fbo);
        g.viewport(0, 0, buf.w, buf.h);
        g.clearColor(0, 0, 0, 0);
        g.clear(g.COLOR_BUFFER_BIT);
        g.blendEquation(g.MAX);
        for (const { d, matrix, alpha } of faces) {
          const n = under ? d.mesh.underFills : d.mesh.fills.length / 5 - d.mesh.underFills;
          uniforms(fillProg!, matrix, alpha, colors);
          g.bindVertexArray(d.gpu!.vaos[under ? 2 : 3]);
          g.drawArrays(g.TRIANGLES, 0, n);
        }
        g.blendEquation(g.FUNC_ADD);
        g.bindFramebuffer(g.FRAMEBUFFER, target);
        g.viewport(viewport[0], viewport[1], viewport[2], viewport[3]);
        g.useProgram(glassProg!.p);
        g.activeTexture(g.TEXTURE0);
        g.bindTexture(g.TEXTURE_2D, buf.tex);
        g.uniform1i(glassProg!.u.u_glass, 0);
        g.bindVertexArray(null);
        g.drawArrays(g.TRIANGLES, 0, 3);
      }
      // the lines over them
      for (const { d, matrix, alpha } of shown) {
        const n = under ? d.mesh.underLines : d.mesh.lines.length / 13 - d.mesh.underLines;
        if (!n) continue;
        uniforms(lineProg!, matrix, alpha, colors);
        g.uniform2f(lineProg!.u.u_half, g.drawingBufferWidth / 2, g.drawingBufferHeight / 2);
        g.uniform1f(lineProg!.u.u_px, map.getPixelRatio());
        g.uniform1fv(lineProg!.u.u_width, WIDTH);
        g.bindVertexArray(d.gpu!.vaos[under ? 0 : 1]);
        g.drawArraysInstanced(g.TRIANGLE_STRIP, 0, 4, n);
      }
    };
    draw(true);
    g.useProgram(veilProg.p);
    g.uniform1f(veilProg.u.u_near, args.nearZ);
    for (const { d, matrix, alpha } of shown) {
      if (!d.mesh.veil.length) continue;
      g.uniformMatrix4fv(veilProg.u.u_matrix, false, matrix);
      const v = look.veil;
      g.uniform4f(veilProg.u.u_color, v[0] / 255, v[1] / 255, v[2] / 255, v[3] * alpha * fades[0]);
      g.bindVertexArray(d.gpu!.vaos[4]);
      g.drawArrays(g.TRIANGLES, 0, d.mesh.veil.length / 4);
    }
    draw(false);
    g.bindVertexArray(null);
  },
};

/** The layer under the route and the names: the route stays sharp over the glass, and names over the lines. */
function addLayer() {
  try {
    if (!map.getSource('route')) return;
    // over the base map: just under the route and the first of the names. A style rebuilt by a diff (theme, view)
    // keeps the layer but not its place among the new layers, so it is put back where it belongs each time
    const order = map.getLayersOrder();
    const before = order.find((id) => id !== LAYER && (id.startsWith('route-') || map.getLayer(id)?.type === 'symbol'));
    if (!map.getLayer(LAYER)) map.addLayer(layer, before);
    else if (before && order[order.indexOf(before) - 1] !== LAYER) map.moveLayer(LAYER, before);
  } catch (e) { /* the style is still on its way: its 'styledata' comes */ }
}

/** Puts the layer on the map, and on every new style (theme, view), which comes without it. */
export function start() {
  map.on('styledata', addLayer);
  addLayer();
}
