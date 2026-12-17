// ---------- The x-ray layer of the tilted map: the journey at its real heights (docs/map-terrain.md) ----------
// One WebGL layer draws whatever xray.ts hands it (setDrawable): the walk where it leaves the street, at its floors'
// heights, and a ride's tunnels under the land, each a LineMesh (xray-geometry.ts) in its own metres. Lines are strips
// of two triangles, as wide on the screen at any distance, with a smoothed edge; the lines of a path are mitred into
// each other, so a curve is one continuous stroke, without a seam or a dot at its points. Nothing is depth tested:
// what is under ground shows through the ground. They fade in with the tilt.
import * as maplibregl from 'maplibre-gl';
import { map } from './map.ts';
import { overDraped, ramp } from './terrain.ts';
import { KIND, KINDS, type LineMesh } from '../xray-geometry.ts';

interface Drawable {
  /** Where its metres start (x east, y north). */
  origin: LngLat;
  /** The height (m above sea, as the map draws the ground) its z 0 stands at. */
  base: () => number;
  mesh: LineMesh;
  /** Colours of its own for some kinds (r, g, b 0–255, alpha 0–1): a ride's tunnel in its line's colour. */
  tint?: [kind: number, color: Rgba][];
}
interface Held extends Drawable { gpu: Gpu | null; matrix: Float32Array }
interface Gpu { vao: WebGLVertexArrayObject; buffer: WebGLBuffer }

export const LAYER = 'xray';
const held = new Map<string, Held>();

/** Draws `d` under the name `id` (replacing what had it), or stops drawing it (null). */
export function setDrawable(id: string, d: Drawable | null) {
  const old = held.get(id);
  if (old) { free(old); held.delete(id); }
  if (d) held.set(id, { ...d, gpu: null, matrix: new Float32Array(16) });
  syncShown();
  map.triggerRepaint();
}

/** Up to this tilt (degrees) nothing shows yet (FADE_IN's start). */
const FLAT = 3;
/** The tilts (degrees) over which the lines fade in. */
const FADE_IN = [FLAT, 12];
/** The layer is hidden while it has nothing to do: nothing to draw, or the map no more tilted than FLAT and everything
 *  on the GPU already (its render() puts there what comes, also while the map is flat). MapLibre then leaves it out of
 *  the frame: MapLibre sets up and resets the GL state for a custom layer every frame, even when it draws nothing
 *  (~25 ms a pan at 4x CPU slowdown, docs/map-terrain.md). */
function syncShown() {
  try {
    if (!map.getLayer(LAYER)) return;
    const idle = !held.size || (map.getPitch() <= FLAT && [...held.values()].every((d) => d.gpu));
    const visibility = idle ? 'none' : 'visible';
    if ((map.getLayoutProperty(LAYER, 'visibility') ?? 'visible') !== visibility) map.setLayoutProperty(LAYER, 'visibility', visibility, { validate: false });
  } catch (e) { /* the style is still on its way: its 'styledata' comes */ }
}

// ---- How each kind looks (KIND in xray-geometry.ts: walk, walkUnder, walkArrow, walkCasing, walkTread): as the flat
//      map draws the walk (the yellow band in its dark edge, its arrows), with crisp edges, and as wide as there at
//      each zoom (render()) ----
/** Lines' widths on the screen (CSS px) where render() does not work them out from the zoom. */
const WIDTH = [8, 8, 2.4, 10.5, 1.4];
/** px of soft edge round a line: a pixel's smoothing, narrower further out (render()). */
const SOFT = 0.6;
export type Rgba = [number, number, number, number];
const LOOK: Rgba[] = [[255, 211, 75, 1], [255, 225, 153, 1], [20, 22, 26, 1], [20, 22, 26, 0.75], [20, 22, 26, 0.8]];
// the colours as the shader takes them
const COLORS = LOOK.flatMap(([r, g, b, a]) => [r / 255, g / 255, b / 255, a]);

const LINE_VS = `#version 300 es
precision highp float;
uniform mat4 u_matrix;     // the thing's metres → clip space
uniform float u_near;      // the camera's near plane, as clip w
uniform vec4 u_color[${KINDS}];
uniform float u_fade;      // how far the lines have faded in (the tilt)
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
  v_color.a *= u_fade;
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

type Program = { p: WebGLProgram; u: Record<string, WebGLUniformLocation | null> };
let gl: WebGL2RenderingContext | null = null;
let lineProg: Program | null = null;
let corners: WebGLBuffer | null = null;
/** Why the program could not be built with the context there (then not tried again for the visit). */
let broken: string | null = null;

/** The program and the quad's corners, built in the first frame that has the context (as buildings.ts and
 *  bridge-layer.ts): built while it is lost (a page in the background), they would fail and leave the layer added
 *  but without them, its onAdd() not called again. */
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

/** A drawable's lines on the GPU: each line one instance of the two triangles over `corners`. */
function upload(g: WebGL2RenderingContext, d: Held): Gpu {
  const buffer = g.createBuffer()!;
  g.bindBuffer(g.ARRAY_BUFFER, buffer);
  g.bufferData(g.ARRAY_BUFFER, d.mesh.lines, g.STATIC_DRAW);
  const vao = g.createVertexArray()!;
  g.bindVertexArray(vao);
  g.bindBuffer(g.ARRAY_BUFFER, corners);
  g.enableVertexAttribArray(0);
  g.vertexAttribPointer(0, 2, g.FLOAT, false, 0, 0);
  g.bindBuffer(g.ARRAY_BUFFER, buffer);
  for (const [loc, size, offset] of [[1, 3, 0], [2, 3, 3], [3, 3, 6], [4, 3, 9], [5, 1, 12]] as const) {
    g.enableVertexAttribArray(loc);
    g.vertexAttribDivisor(loc, 1);
    g.vertexAttribPointer(loc, size, g.FLOAT, false, 13 * 4, offset * 4);
  }
  g.bindVertexArray(null);
  return { vao, buffer };
}
function free(d: Held) {
  if (gl && d.gpu) { gl.deleteVertexArray(d.gpu.vao); gl.deleteBuffer(d.gpu.buffer); }
  d.gpu = null;
}

/** o = a × b, 4×4 column-major, in double precision (the map's matrix is for the whole world in 0–1: its float32
 *  copy would put things metres off). */
function mul(o: Float32Array, a: ArrayLike<number>, b: ArrayLike<number>) {
  for (let c = 0; c < 4; c++) for (let r = 0; r < 4; r++) {
    o[c * 4 + r] = a[r] * b[c * 4] + a[4 + r] * b[c * 4 + 1] + a[8 + r] * b[c * 4 + 2] + a[12 + r] * b[c * 4 + 3];
  }
}

/** Whether a drawable's box may be on the screen (one that reaches behind the camera may be anywhere). */
function onScreen(m: Float32Array, box: number[]): boolean {
  let x0 = Infinity, y0 = Infinity, x1 = -Infinity, y1 = -Infinity;
  for (let i = 0; i < 8; i++) {
    const x = box[i & 1 ? 3 : 0], y = box[i & 2 ? 4 : 1], z = box[i & 4 ? 5 : 2];
    const w = m[3] * x + m[7] * y + m[11] * z + m[15];
    if (w <= 0) return true;
    const cx = (m[0] * x + m[4] * y + m[8] * z + m[12]) / w, cy = (m[1] * x + m[5] * y + m[9] * z + m[13]) / w;
    if (cx < x0) x0 = cx;
    if (cx > x1) x1 = cx;
    if (cy < y0) y0 = cy;
    if (cy > y1) y1 = cy;
  }
  return !(x1 < -1.1 || x0 > 1.1 || y1 < -1.1 || y0 > 1.1);
}

// per frame, kept between frames (no garbage): each kind's width and colours, the local matrix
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
    // on the GPU as soon as they come, also while the map is flat: a tilt then only draws
    let uploaded = false;
    for (const d of held.values()) if (!d.gpu) { d.gpu = upload(g, d); uploaded = true; }
    if (uploaded) setTimeout(syncShown); // (all there now: flat, the layer can go out of the frames; not mid-frame)
    const fade = ramp(map.getPitch(), FADE_IN[0], FADE_IN[1]);
    if (fade < 0.01) return;
    // the walk as wide as the flat map draws it at this zoom (its layers' 'line-width' and icon size)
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
      const at = maplibregl.MercatorCoordinate.fromLngLat(d.origin, d.base());
      const s = at.meterInMercatorCoordinateUnits();
      local.fill(0);
      local[0] = s; local[5] = -s; local[10] = s; local[12] = at.x; local[13] = at.y; local[14] = at.z; local[15] = 1;
      mul(d.matrix, args.defaultProjectionData.mainMatrix, local);
      if (!onScreen(d.matrix, d.mesh.box)) continue;
      if (!begun) {
        begun = true;
        g.disable(g.DEPTH_TEST);
        g.disable(g.CULL_FACE);
        g.disable(g.STENCIL_TEST);
        g.disable(g.SCISSOR_TEST);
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
        for (const [k, [r, gr, b, a]] of d.tint) tinted.set([r / 255, gr / 255, b / 255, a], k * 4);
        g.uniform4fv(prog.u.u_color, tinted);
      } else g.uniform4fv(prog.u.u_color, COLORS);
      g.bindVertexArray(d.gpu!.vao);
      g.drawArraysInstanced(g.TRIANGLE_STRIP, 0, 4, d.mesh.lines.length / 13);
    }
    g.bindVertexArray(null);
  },
};

/** The layers of the buildings and the bridges in 3D (buildings.ts, bridge-layer.ts: they import this), which lie
 *  just under this one. */
const BUILDINGS_LAYER = 'buildings', BRIDGES_LAYER = 'bridges';

/** The layer over the map and the route's lines, under the names. (Under the route's lines, it would split the layers
 *  the tilted map drapes over the land into two runs, each drawn on its own: terrain.ts oneDrapeRun.) */
function addLayer() {
  try {
    if (!map.getSource('route')) return;
    // just over the last draped layer. A style rebuilt by a diff (theme, view) keeps the layer but not its place among
    // the new layers, so it is put back where it belongs each time
    const order = map.getLayersOrder();
    const before = overDraped(LAYER, BUILDINGS_LAYER, BRIDGES_LAYER); // (the buildings and bridges in 3D go just under it)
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
