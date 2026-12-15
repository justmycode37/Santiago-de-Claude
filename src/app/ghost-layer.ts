// ---------- The glass layer of the tilted map: train stations (docs/map-terrain.md) ----------
// One WebGL layer draws whatever station-ghost.ts hands it (setDrawable), each a GhostMesh (ghost-geometry.ts) in its
// own metres. In three passes over all of them: what lies under ground, then the frosted ground (the veil) over it, so
// it is seen through the ground, then the rest. Lines are strips of two triangles, as wide on the screen at any
// distance, with a soft edge; the lines of a path are mitred into each other, so a curve is one continuous stroke,
// without a seam or a dot at its points. Faces are glass. Nothing is depth tested: what is under ground shows through
// the ground. Each kind fades in over its own tilt, and each thing with its zoom.
import * as maplibregl from 'maplibre-gl';
import { map } from './map.ts';
import { overDraped, ramp } from './terrain.ts';
import { KIND, KINDS, LINE_ORDER, type GhostMesh } from '../ghost-geometry.ts';
import { currentTheme } from '../theme.ts';

interface Drawable {
  /** Where its metres start (x east, y north). */
  origin: LngLat;
  /** The height (m above sea, as the map draws the ground) its z 0 stands at. */
  base: () => number;
  /** How much it shows at a zoom (0–1). */
  zoomFade: (zoom: number) => number;
  mesh: GhostMesh;
  /** Colours of its own for some kinds (r, g, b 0–255, alpha 0–1): a ride's tunnel in its line's colour. */
  tint?: [kind: number, color: Rgba][];
}
interface Held extends Drawable { gpu: Gpu | null; matrix: Float32Array; alpha: number }
interface Gpu { vaos: WebGLVertexArrayObject[]; buffers: WebGLBuffer[]; lineBuf: WebGLBuffer; pointed: number[] }

export const LAYER = 'ghosts';
const held = new Map<string, Held>();

/** Draws `d` under the name `id` (replacing what had it), or stops drawing it (null). */
export function setDrawable(id: string, d: Drawable | null) {
  const old = held.get(id);
  if (old) { free(old); held.delete(id); }
  if (d) held.set(id, { ...d, gpu: null, matrix: new Float32Array(16), alpha: 0 });
  syncShown();
  map.triggerRepaint();
}

/** Up to this tilt (degrees) no kind shows yet (FADE_IN's earliest start). */
const FLAT = 3;
/** The layer is hidden while it has nothing to do: the map no more tilted than FLAT and everything on the GPU already
 *  (its render() puts there what comes, also while the map is flat). MapLibre then leaves it out of the frame:
 *  MapLibre sets up and resets the GL state for a custom layer every frame, even when it draws nothing (~25 ms a
 *  pan at 4x CPU slowdown, docs/map-terrain.md). */
function syncShown() {
  try {
    if (!map.getLayer(LAYER)) return;
    const idle = map.getPitch() <= FLAT && [...held.values()].every((d) => d.gpu);
    const visibility = idle ? 'none' : 'visible';
    if ((map.getLayoutProperty(LAYER, 'visibility') ?? 'visible') !== visibility) map.setLayoutProperty(LAYER, 'visibility', visibility, { validate: false });
  } catch (e) { /* the style is still on its way: its 'styledata' comes */ }
}

// ---- How each kind looks (KIND in ghost-geometry.ts: shell, floor, wall, roof, plate, ridge, room, link, column,
//      walk, walkUnder, walkArrow, walkCasing, walkTread) ----
// The outside leads: a strong outline, glass faces lit by where they face, finer corners and ridges. The inside is
// quieter and comes later in the tilt: the floors, then what joins them, then the floor plan and the columns.
/** Lines' widths on the screen (CSS px); faces have none. */
const WIDTH = [2.0, 1.1, 0, 0, 0, 1.15, 0.8, 1.6, 0.8, 8, 8, 2.4, 10.5, 1.4];
/** The kinds of the walk: drawn as the flat map draws it (the yellow band in its dark edge, its arrows), with crisp
 *  edges, and as wide as there at each zoom (WALK_WIDTH). */
const WALK_KINDS = [KIND.walk, KIND.walkUnder, KIND.walkCasing, KIND.walkArrow, KIND.walkTread];
/** px of soft edge round a line: the glass's glow; the walk's lines only a pixel's smoothing. */
const SOFT = WIDTH.map((_, k) => (WALK_KINDS.includes(k as never) ? 0.6 : 1.4));
/** The tilts (degrees) over which each kind fades in. */
const FADE_IN: [number, number][] = [[5, 20], [14, 30], [5, 20], [5, 20], [14, 30], [5, 20], [24, 42], [18, 36], [26, 44], [3, 12], [3, 12], [3, 12], [3, 12], [3, 12]];
export type Rgba = [number, number, number, number];
interface Look { above: Rgba[]; under: Rgba[]; veil: Rgba }
const LOOKS: Record<'light' | 'dark', Look> = {
  // on the light map, black ink: near-black outlines, grey glass (lighter where it catches the light); what lies
  // under ground in softer greys, seen through white frosted ground
  light: {
    above: [[16, 16, 20, 0.95], [40, 40, 48, 0.5], [20, 20, 26, 0.12], [20, 20, 26, 0.16], [30, 30, 40, 0.08], [18, 18, 24, 0.78],
      [45, 45, 55, 0.42], [28, 28, 36, 0.62], [40, 40, 50, 0.46], [255, 211, 75, 1], [255, 225, 153, 1], [20, 22, 26, 1], [20, 22, 26, 0.75], [20, 22, 26, 0.8]],
    under: [[70, 70, 84, 0.82], [80, 80, 95, 0.55], [60, 60, 75, 0.1], [60, 60, 75, 0.12], [70, 70, 88, 0.1], [70, 70, 84, 0.5],
      [88, 88, 102, 0.38], [60, 60, 75, 0.55], [80, 80, 95, 0.4], [255, 211, 75, 1], [255, 225, 153, 1], [20, 22, 26, 1], [20, 22, 26, 0.75], [20, 22, 26, 0.8]],
    veil: [255, 255, 255, 0.45],
  },
  dark: {
    above: [[200, 235, 255, 0.92], [150, 195, 255, 0.4], [150, 200, 255, 0.17], [150, 200, 255, 0.2], [150, 190, 255, 0.06], [190, 228, 255, 0.7],
      [160, 195, 240, 0.32], [120, 235, 220, 0.55], [170, 205, 250, 0.32], [255, 211, 75, 1], [255, 225, 153, 1], [20, 22, 26, 1], [20, 22, 26, 0.75], [20, 22, 26, 0.8]],
    under: [[190, 175, 255, 0.85], [170, 155, 255, 0.45], [170, 160, 255, 0.12], [170, 160, 255, 0.14], [170, 155, 255, 0.08], [185, 170, 255, 0.5],
      [170, 160, 250, 0.3], [120, 235, 220, 0.5], [175, 165, 250, 0.3], [255, 211, 75, 1], [255, 225, 153, 1], [20, 22, 26, 1], [20, 22, 26, 0.75], [20, 22, 26, 0.8]],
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
uniform float u_soft[${KINDS}];
layout(location = 0) in vec2 a_corner; // x: 0 at a, 1 at b; y: −1 / +1 across
layout(location = 1) in vec3 a_prev;   // the path's point before a (a itself at its start)
layout(location = 2) in vec3 a_a;
layout(location = 3) in vec3 a_b;
layout(location = 4) in vec3 a_next;   // the point after b (b itself at its end)
layout(location = 5) in float a_kind;
out float v_across;
out float v_core;
out vec4 v_color;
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
  float half_w = 0.5 * u_width[k] * u_px, total = half_w + u_soft[k] * u_px;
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
  // (half the screen's size: the glass is soft, and it is a quarter of the pixels to fill)
  const w = Math.ceil(g.drawingBufferWidth / 2), h = Math.ceil(g.drawingBufferHeight / 2);
  if (glass && glass.w === w && glass.h === h) return glass;
  if (glass) { g.deleteFramebuffer(glass.fbo); g.deleteTexture(glass.tex); }
  const tex = g.createTexture()!;
  g.bindTexture(g.TEXTURE_2D, tex);
  g.texImage2D(g.TEXTURE_2D, 0, g.RGBA, w, h, 0, g.RGBA, g.UNSIGNED_BYTE, null);
  for (const [k, v] of [[g.TEXTURE_MIN_FILTER, g.LINEAR], [g.TEXTURE_MAG_FILTER, g.LINEAR], [g.TEXTURE_WRAP_S, g.CLAMP_TO_EDGE], [g.TEXTURE_WRAP_T, g.CLAMP_TO_EDGE]]) g.texParameteri(g.TEXTURE_2D, k, v);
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

// VAOs of a drawable: [lines under, lines over, fills under, fills over, veil]. The two line VAOs are pointed at the
// first kind that shows each frame (pointLines).
function upload(g: WebGL2RenderingContext, d: Held): Gpu {
  const buf = (data: Float32Array) => {
    const b = g.createBuffer()!;
    g.bindBuffer(g.ARRAY_BUFFER, b);
    g.bufferData(g.ARRAY_BUFFER, data, g.STATIC_DRAW);
    return b;
  };
  const { lines, fills, underFills, veil } = d.mesh;
  const lineBuf = buf(lines), fillBuf = buf(fills), veilBuf = buf(veil);
  const lineVao = () => {
    const vao = g.createVertexArray()!;
    g.bindVertexArray(vao);
    g.bindBuffer(g.ARRAY_BUFFER, corners);
    g.enableVertexAttribArray(0);
    g.vertexAttribPointer(0, 2, g.FLOAT, false, 0, 0);
    for (let loc = 1; loc <= 5; loc++) { g.enableVertexAttribArray(loc); g.vertexAttribDivisor(loc, 1); }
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
  const vaos = [lineVao(), lineVao(), fillVao(0), fillVao(underFills), veilVao];
  g.bindVertexArray(null);
  return { vaos, buffers: [lineBuf, fillBuf, veilBuf], lineBuf, pointed: [-1, -1] };
}
const LINE_ATTRIBS = [[1, 3, 0], [2, 3, 3], [3, 3, 6], [4, 3, 9], [5, 1, 12]] as const;
/** Points a line VAO (bound) at its lines from line `first` on (only when that changed: the VAO keeps it). */
function pointLines(g: WebGL2RenderingContext, gpu: Gpu, part: 0 | 1, first: number) {
  if (gpu.pointed[part] === first) return;
  gpu.pointed[part] = first;
  g.bindBuffer(g.ARRAY_BUFFER, gpu.lineBuf);
  for (const [loc, size, offset] of LINE_ATTRIBS) g.vertexAttribPointer(loc, size, g.FLOAT, false, 13 * 4, (first * 13 + offset) * 4);
}
function free(d: Held) {
  if (gl && d.gpu) {
    for (const v of d.gpu.vaos) gl.deleteVertexArray(v);
    for (const b of d.gpu.buffers) gl.deleteBuffer(b);
  }
  d.gpu = null;
}

/** o = a × b, 4×4 column-major, in double precision (the map's matrix is for the whole world in 0–1: its float32
 *  copy would put things metres off). */
function mul(o: Float32Array, a: ArrayLike<number>, b: ArrayLike<number>) {
  for (let c = 0; c < 4; c++) for (let r = 0; r < 4; r++) {
    o[c * 4 + r] = a[r] * b[c * 4] + a[4 + r] * b[c * 4 + 1] + a[8 + r] * b[c * 4 + 2] + a[12 + r] * b[c * 4 + 3];
  }
}

/** Where a drawable's box lies on the screen, as [x0, y0, x1, y1] in −1…1 (clip space); null: off the screen; 'all':
 *  it reaches behind the camera, so it may be anywhere. */
function onScreen(m: Float32Array, box: number[]): number[] | 'all' | null {
  let x0 = Infinity, y0 = Infinity, x1 = -Infinity, y1 = -Infinity;
  for (let i = 0; i < 8; i++) {
    const x = box[i & 1 ? 3 : 0], y = box[i & 2 ? 4 : 1], z = box[i & 4 ? 5 : 2];
    const w = m[3] * x + m[7] * y + m[11] * z + m[15];
    if (w <= 0) return 'all';
    const cx = (m[0] * x + m[4] * y + m[8] * z + m[12]) / w, cy = (m[1] * x + m[5] * y + m[9] * z + m[13]) / w;
    if (cx < x0) x0 = cx;
    if (cx > x1) x1 = cx;
    if (cy < y0) y0 = cy;
    if (cy > y1) y1 = cy;
  }
  return x1 < -1.1 || x0 > 1.1 || y1 < -1.1 || y0 > 1.1 ? null : [x0, y0, x1, y1];
}

// The kinds too fine to see from further out (rooms and walls, what joins the floors, columns): faded out below
// FINE_ZOOM, where they are not drawn at all.
const FINE = new Set<number>([KIND.room, KIND.link, KIND.column]);
const FINE_ZOOM = 16;
// per frame, kept between frames (no garbage): each kind's strength, the local matrix, the drawables shown, their box
const fades = new Float32Array(KINDS), widths = new Float32Array(KINDS), tinted = new Float32Array(KINDS * 4);
const local = new Float64Array(16);
const shown: Held[] = [];
const area = [-1, -1, 1, 1];

const layer: maplibregl.CustomLayerInterface = {
  id: LAYER,
  type: 'custom',
  renderingMode: '3d',
  onAdd(_map, g) {
    gl = g;
    const common = ['u_matrix', 'u_near', 'u_color', 'u_fade', 'u_alpha'];
    lineProg = program(g, LINE_VS, LINE_FS, [...common, 'u_half', 'u_px', 'u_width', 'u_soft']);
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
    let uploaded = false;
    for (const d of held.values()) if (!d.gpu) { d.gpu = upload(g, d); uploaded = true; }
    if (uploaded) setTimeout(syncShown); // (all there now: flat, the layer can go out of the frames; not mid-frame)
    const pitch = map.getPitch(), zoom = map.getZoom();
    const fine = ramp(zoom, FINE_ZOOM - 0.5, FINE_ZOOM + 0.5);
    // further out, thinner lines: a station is smaller there, and full-width outlines would run into one another
    const thin = 0.55 + 0.45 * ramp(zoom, 15, 16.5);
    // the walk as wide as the flat map draws it at this zoom (its layers' 'line-width' and icon size), and not thinned
    widths.set(WIDTH);
    const walkScale = (z0: number, w0: number, z1: number, w1: number) => (w0 + (w1 - w0) * Math.min(1, Math.max(0, (zoom - z0) / (z1 - z0)))) / thin;
    widths[KIND.walk] = widths[KIND.walkUnder] = walkScale(10, 3.5, 17, 8);
    widths[KIND.walkCasing] = walkScale(10, 5, 17, 10.5);
    widths[KIND.walkArrow] = WIDTH[KIND.walkArrow] * walkScale(14.5, 0.6, 17, 1);
    widths[KIND.walkTread] = WIDTH[KIND.walkTread] / thin;
    let any = 0;
    for (let k = 0; k < KINDS; k++) {
      fades[k] = ramp(pitch, FADE_IN[k][0], FADE_IN[k][1]) * (FINE.has(k) ? fine : 1);
      any = Math.max(any, fades[k]);
    }
    if (any < 0.01) return;
    // which are on the screen, and the box they cover there (the glass is drawn only within it)
    shown.length = 0;
    area[0] = area[1] = Infinity; area[2] = area[3] = -Infinity;
    for (const d of held.values()) {
      d.alpha = d.zoomFade(zoom);
      if (d.alpha < 0.01) continue;
      const at = maplibregl.MercatorCoordinate.fromLngLat(d.origin, d.base());
      const s = at.meterInMercatorCoordinateUnits();
      local.fill(0);
      local[0] = s; local[5] = -s; local[10] = s; local[12] = at.x; local[13] = at.y; local[14] = at.z; local[15] = 1;
      mul(d.matrix, args.defaultProjectionData.mainMatrix, local);
      const where = onScreen(d.matrix, d.mesh.box);
      if (!where) continue;
      const r = where === 'all' ? [-1, -1, 1, 1] : where;
      area[0] = Math.max(-1, Math.min(area[0], r[0])); area[1] = Math.max(-1, Math.min(area[1], r[1]));
      area[2] = Math.min(1, Math.max(area[2], r[2])); area[3] = Math.min(1, Math.max(area[3], r[3]));
      shown.push(d);
    }
    if (!shown.length) return;
    g.disable(g.DEPTH_TEST);
    g.disable(g.CULL_FACE);
    g.disable(g.STENCIL_TEST);
    g.disable(g.SCISSOR_TEST);
    g.colorMask(true, true, true, true);
    g.enable(g.BLEND);
    g.blendFunc(g.ONE, g.ONE_MINUS_SRC_ALPHA);
    const theme = currentTheme(), look = LOOKS[theme];
    const uniforms = (prog: Program, d: Held, colors: number[]) => {
      g.useProgram(prog.p);
      g.uniformMatrix4fv(prog.u.u_matrix, false, d.matrix);
      g.uniform1f(prog.u.u_near, args.nearZ);
      if (d.tint) {
        tinted.set(colors);
        for (const [k, [r, gr, b, a]] of d.tint) tinted.set([r / 255, gr / 255, b / 255, a], k * 4);
        g.uniform4fv(prog.u.u_color, tinted);
      } else g.uniform4fv(prog.u.u_color, colors);
      g.uniform1fv(prog.u.u_fade, fades);
      g.uniform1f(prog.u.u_alpha, d.alpha);
    };
    // the box the drawables cover, in the pixels of a buffer of w × h
    const scissor = (w: number, h: number) => {
      const x = Math.max(0, Math.floor((area[0] + 1) / 2 * w) - 2), y = Math.max(0, Math.floor((area[1] + 1) / 2 * h) - 2);
      g.scissor(x, y, Math.ceil((area[2] + 1) / 2 * w) + 2 - x, Math.ceil((area[3] + 1) / 2 * h) + 2 - y);
    };
    const draw = (under: boolean) => {
      const part = under ? 0 : 1;
      const colors = COLORS[theme][under ? 'under' : 'above'];
      // the glass faces: into the glass buffer (half the screen's size, only within the drawables' box), keeping the
      // strongest face per pixel; then over the map, once
      let faces = false;
      for (const d of shown) if (under ? d.mesh.underFills : d.mesh.fills.length / 5 - d.mesh.underFills) faces = true;
      // onScreen keeps a margin for thick lines. The glass faces can be
      // entirely off-screen there, leaving an inverted scissor rectangle.
      if (faces && area[0] <= area[2] && area[1] <= area[3] && Math.max(fades[KIND.wall], fades[KIND.roof], fades[KIND.plate]) > 0.01) {
        const target = g.getParameter(g.FRAMEBUFFER_BINDING) as WebGLFramebuffer | null;
        const fw = g.drawingBufferWidth, fh = g.drawingBufferHeight;
        const buf = glassBuffer(g);
        g.bindFramebuffer(g.FRAMEBUFFER, buf.fbo);
        g.viewport(0, 0, buf.w, buf.h);
        g.enable(g.SCISSOR_TEST);
        scissor(buf.w, buf.h);
        g.clearColor(0, 0, 0, 0);
        g.clear(g.COLOR_BUFFER_BIT);
        g.blendEquation(g.MAX);
        for (const d of shown) {
          const n = under ? d.mesh.underFills : d.mesh.fills.length / 5 - d.mesh.underFills;
          if (!n) continue;
          uniforms(fillProg!, d, colors);
          g.bindVertexArray(d.gpu!.vaos[under ? 2 : 3]);
          g.drawArrays(g.TRIANGLES, 0, n);
        }
        g.blendEquation(g.FUNC_ADD);
        g.bindFramebuffer(g.FRAMEBUFFER, target);
        g.viewport(0, 0, fw, fh);
        scissor(fw, fh);
        g.useProgram(glassProg!.p);
        g.activeTexture(g.TEXTURE0);
        g.bindTexture(g.TEXTURE_2D, buf.tex);
        g.uniform1i(glassProg!.u.u_glass, 0);
        g.bindVertexArray(null);
        g.drawArrays(g.TRIANGLES, 0, 3);
        g.disable(g.SCISSOR_TEST);
      }
      // the lines over them: from the first kind that shows on (they are kept in the order the kinds fade in)
      let first = 0;
      while (first < LINE_ORDER.length && fades[LINE_ORDER[first]] < 0.01) first++;
      if (first === LINE_ORDER.length) return;
      for (const d of shown) {
        const total = under ? d.mesh.underLines : d.mesh.lines.length / 13 - d.mesh.underLines;
        const from = d.mesh.lineStarts[part * LINE_ORDER.length + first];
        if (total - from <= 0) continue;
        uniforms(lineProg!, d, colors);
        g.uniform2f(lineProg!.u.u_half, g.drawingBufferWidth / 2, g.drawingBufferHeight / 2);
        g.uniform1f(lineProg!.u.u_px, map.getPixelRatio() * thin);
        g.uniform1fv(lineProg!.u.u_width, widths);
        g.uniform1fv(lineProg!.u.u_soft, SOFT);
        g.bindVertexArray(d.gpu!.vaos[part]);
        pointLines(g, d.gpu!, part, (under ? 0 : d.mesh.underLines) + from);
        g.drawArraysInstanced(g.TRIANGLE_STRIP, 0, 4, total - from);
      }
    };
    draw(true);
    if (fades[KIND.shell] > 0.01) {
      g.useProgram(veilProg.p);
      g.uniform1f(veilProg.u.u_near, args.nearZ);
      const v = look.veil;
      for (const d of shown) {
        if (!d.mesh.veil.length) continue;
        g.uniformMatrix4fv(veilProg.u.u_matrix, false, d.matrix);
        g.uniform4f(veilProg.u.u_color, v[0] / 255, v[1] / 255, v[2] / 255, v[3] * d.alpha * fades[KIND.shell]);
        g.bindVertexArray(d.gpu!.vaos[4]);
        g.drawArrays(g.TRIANGLES, 0, d.mesh.veil.length / 4);
      }
    }
    draw(false);
    g.bindVertexArray(null);
  },
};

/** The layer of the buildings in 3D (buildings.ts), which lies just under this one. */
const BUILDINGS_LAYER = 'buildings';

/** The layer over the map and the route's lines, under the names. (Under the route's lines, it would split the layers
 *  the tilted map drapes over the land into two runs, each drawn on its own: terrain.ts oneDrapeRun.) */
function addLayer() {
  try {
    if (!map.getSource('route')) return;
    // just over the last draped layer. A style rebuilt by a diff (theme, view) keeps the layer but not its place among
    // the new layers, so it is put back where it belongs each time
    const order = map.getLayersOrder();
    const before = overDraped(LAYER, BUILDINGS_LAYER); // (the buildings in 3D go just under it: buildings.ts)
    if (!map.getLayer(LAYER)) map.addLayer(layer, before);
    else if (before && order[order.indexOf(before) - 1] !== LAYER) map.moveLayer(LAYER, before);
    syncShown();
  } catch (e) { /* the style is still on its way: its 'styledata' comes */ }
}

/** Puts the layer on the map, and on every new style (theme, view), which comes without it. */
export function start() {
  map.on('styledata', addLayer);
  map.on('pitch', syncShown);
  addLayer();
}
