// ---------- Train stations as ghosts on the tilted map (terrain.ts loads this; docs/map-terrain.md) ----------
// The tilted map stands no building up except train stations, and those as ghosts: thin glowing outlines of the
// outside (the station buildings, halls and canopies) and of the inside (each floor at its height, its walls and
// rooms, the stairs, escalators and lifts between them, tracks under ground). Not for finding the way (the walk is
// the route's, on the map), but to see at a glance what the station is like, above and below the street. Where part
// of it lies under ground, the ground over it turns to frosted glass, so what is under it shows through.
//
// The outlines are made once per station from the station data the 3D view reads (station-ghost-geometry.ts) and
// drawn by one WebGL layer: each line a strip of two triangles, as wide on the screen at any distance, with a soft
// edge. They fade in with the tilt and the zoom (the camera moves; the data stays on the GPU).
import * as maplibregl from 'maplibre-gl';
import { map } from './map.ts';
import { PLATFORMS } from './platforms.ts';
import { GHOST_ZOOM, ramp, tilted } from './terrain.ts';
import { loadScript, loadSolid } from '../station-solid-data.ts';
import { isRailLayout, loadRailLayout } from '../station-layout.ts';
import { ghostGeometry, type GhostGeometry } from '../station-ghost-geometry.ts';
import { currentTheme } from '../theme.ts';

const LAYER = 'station-ghost';
/** Stations drawn at once: those nearest the middle of the map. */
const SHOWN = 4;
/** Stations kept ready (their lines on the GPU) for when the map comes back to them. */
const KEPT = 10;
/** How far from the middle of the map a station may be to be drawn (m), at most. */
const REACH = 3000;

// ---- Which stations: every train station that has a model or a layout ----
interface Station { key: string; ll: LngLat }
let stations: Station[] | null = null;
function allStations(): Station[] | null {
  if (stations || !PLATFORMS.size) return stations;
  const layouts = new Set(window.STATION_LAYOUT_IDS ?? []);
  const byKey = new Map<string, { x: number; y: number; n: number }>();
  for (const [uic, stop] of PLATFORMS) {
    if (stop.mode !== 'train') continue;
    const key = window.STATION3D_INDEX?.[uic] ?? (layouts.has(uic) ? 'rail-' + uic : null);
    if (!key) continue;
    const at = byKey.get(key) ?? { x: 0, y: 0, n: 0 };
    for (const e of stop.edges) { at.x += e.ll[0]; at.y += e.ll[1]; at.n++; }
    byKey.set(key, at);
  }
  stations = [...byKey].map(([key, { x, y, n }]) => ({ key, ll: [x / n, y / n] as LngLat }));
  return stations;
}

// ---- The stations' ghosts ----
interface Ghost {
  key: string;
  origin: LngLat;
  geo: GhostGeometry;
  /** On the GPU, once drawn (dropped with the layer). */
  gpu: { under: WebGLVertexArrayObject; over: WebGLVertexArrayObject; veil: WebGLVertexArrayObject; buffers: WebGLBuffer[] } | null;
}
const ghosts = new Map<string, Ghost | Promise<void>>();
let shown: Ghost[] = [];

async function make(key: string): Promise<Ghost> {
  if (isRailLayout(key)) {
    await loadRailLayout(key);
    const solid = window.STATION3D_SOLID![key];
    return { key, origin: solid.origin, geo: ghostGeometry(solid, { ownShell: true }), gpu: null };
  }
  const solid = await loadSolid(key);
  // the model itself for its real roofs and walls, where it has them, and for which floors are the station's own
  let model: StationModel | undefined;
  try {
    await loadScript('stations3d/' + key + '.js');
    model = window.STATION3D?.[key];
  } catch (e) { /* the slabs and the outlines of the shell do */ }
  const floors = model?.areas.filter((a) => a.level >= 0 && (a.kind === 'platform' || a.kind === 'floor')).map((a) => a.ring);
  return { key, origin: solid.origin, geo: ghostGeometry(solid, { meshes: model?.shellMesh, floors }), gpu: null };
}

/** Picks the stations to draw for where the map is now, and loads those it does not have yet. */
function update() {
  if (!tilted() || map.getZoom() < GHOST_ZOOM) return;
  const all = allStations();
  if (!all) return;
  const c = map.getCenter(), b = map.getBounds();
  const kx = 111320 * Math.cos(c.lat * Math.PI / 180), ky = 110540;
  const reach = Math.min(REACH, Math.hypot((b.getEast() - b.getWest()) * kx, (b.getNorth() - b.getSouth()) * ky) / 2);
  const near = all
    .map((s) => ({ s, d: Math.hypot((s.ll[0] - c.lng) * kx, (s.ll[1] - c.lat) * ky) }))
    .filter((x) => x.d < reach)
    .sort((x, y) => x.d - y.d)
    .slice(0, SHOWN)
    .map((x) => x.s.key);
  for (const key of near) {
    if (ghosts.has(key)) continue;
    ghosts.set(key, make(key).then((g) => { ghosts.set(key, g); update(); }, (e: unknown) => {
      ghosts.delete(key);
      console.warn('No ghost for ' + key, e);
    }));
  }
  shown = near.map((k) => ghosts.get(k)).filter((g): g is Ghost => !!g && !(g instanceof Promise));
  // the others: forget the furthest once there are too many
  const ready = [...ghosts.values()].filter((g): g is Ghost => !(g instanceof Promise) && !shown.includes(g));
  for (const g of ready.slice(0, Math.max(0, ready.length + shown.length - KEPT))) { free(g); ghosts.delete(g.key); }
  map.triggerRepaint();
}

// ---- Drawing ----
// Per kind of line (GHOST in station-ghost-geometry.ts: exterior, floor, detail, link, track, canopy): its width on
// the screen (CSS px), and its colour and strength above and under ground, light and dark.
const WIDTH = [1.7, 1.0, 0.85, 1.3, 0.9, 1.0];
/** The tilts (degrees) over which each kind fades in: the silhouette first, then the floors, the floor plan last. */
const FADE_IN: [number, number][] = [[6, 24], [16, 34], [24, 44], [10, 30], [14, 34], [10, 28]];
type Rgba = [number, number, number, number];
const COLORS: Record<'light' | 'dark', { above: Rgba[]; below: Rgba[]; veil: Rgba }> = {
  dark: {
    above: [[185, 225, 255, 0.5], [150, 200, 255, 0.36], [120, 200, 205, 0.28], [130, 245, 225, 0.6], [165, 170, 255, 0.25], [185, 225, 255, 0.28]],
    below: [[175, 165, 255, 0.6], [165, 155, 255, 0.62], [160, 150, 255, 0.24], [130, 245, 225, 0.6], [170, 160, 255, 0.3], [175, 165, 255, 0.3]],
    veil: [70, 82, 118, 0.42],
  },
  light: {
    above: [[35, 85, 170, 0.62], [60, 110, 190, 0.38], [70, 150, 160, 0.3], [0, 140, 150, 0.65], [100, 85, 190, 0.25], [35, 85, 170, 0.32]],
    below: [[95, 70, 195, 0.65], [100, 75, 205, 0.65], [100, 85, 200, 0.28], [0, 140, 150, 0.65], [110, 85, 200, 0.3], [95, 70, 195, 0.32]],
    veil: [236, 232, 255, 0.47],
  },
};

const LINE_VS = `#version 300 es
precision highp float;
uniform mat4 u_matrix;     // the station's metres → clip space
uniform vec2 u_half;       // half the drawing buffer (px)
uniform float u_near;      // the camera's near plane, as clip w
uniform float u_px;        // device pixels to a CSS pixel
uniform float u_width[6];
uniform vec4 u_above[6];
uniform vec4 u_below[6];
uniform float u_fade[6]; // each kind's fade-in
layout(location = 0) in vec2 a_corner; // x: 0 at a, 1 at b; y: −1 / +1 across
layout(location = 1) in vec3 a_a;
layout(location = 2) in vec3 a_b;
layout(location = 3) in float a_kind;
out float v_across;
out float v_core;
out vec4 v_color;
const float GLOW = 1.6; // px of soft edge on each side
void main() {
  vec4 ca = u_matrix * vec4(a_a, 1.0), cb = u_matrix * vec4(a_b, 1.0);
  // a line that passes behind the camera is cut at its near plane
  if (ca.w < u_near && cb.w < u_near) { gl_Position = vec4(2.0, 2.0, 2.0, 1.0); return; }
  if (ca.w < u_near) ca = mix(ca, cb, (u_near - ca.w) / (cb.w - ca.w));
  if (cb.w < u_near) cb = mix(cb, ca, (u_near - cb.w) / (ca.w - cb.w));
  vec2 sa = ca.xy / ca.w * u_half, sb = cb.xy / cb.w * u_half;
  vec2 along = sb - sa;
  float len = length(along);
  vec2 dir = len > 1e-4 ? along / len : vec2(1.0, 0.0);
  vec2 across = vec2(-dir.y, dir.x);
  int k = int(a_kind + 0.5);
  // a wall or room edge shorter than a few pixels is only noise
  if (k == 2 && len < 3.0 * u_px) { gl_Position = vec4(2.0, 2.0, 2.0, 1.0); return; }
  float half_w = 0.5 * u_width[k] * u_px, total = half_w + GLOW * u_px;
  vec4 c = a_corner.x < 0.5 ? ca : cb;
  vec2 off = across * a_corner.y * total + dir * (a_corner.x * 2.0 - 1.0) * total;
  // (no depth: a ghost shows through the ground and through itself)
  gl_Position = vec4(c.xy + off / u_half * c.w, 0.0, c.w);
  v_across = a_corner.y;
  v_core = half_w / total;
  float z = mix(a_a.z, a_b.z, a_corner.x);
  vec4 color = z < -1.5 ? u_below[k] : u_above[k];
  color.a *= u_fade[k] * (z < -1.5 ? mix(1.0, 0.6, clamp(-z / 20.0, 0.0, 1.0)) : 1.0);
  v_color = color;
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
  float glow = 0.28 * (1.0 - smoothstep(v_core, 1.0, d));
  float a = v_color.a * max(core, glow);
  fragColor = vec4(v_color.rgb * a, a);
}`;
const VEIL_VS = `#version 300 es
precision highp float;
uniform mat4 u_matrix;
uniform float u_near;
layout(location = 0) in vec3 a_pos; // x, y and how strong the glass is there
out float v_a;
void main() {
  vec4 c = u_matrix * vec4(a_pos.xy, 0.0, 1.0);
  c.w = max(c.w, u_near);
  gl_Position = vec4(c.xy, 0.0, c.w);
  v_a = a_pos.z;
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

let gl: WebGL2RenderingContext | null = null;
let lineProg: { p: WebGLProgram; u: Record<string, WebGLUniformLocation | null> } | null = null;
let veilProg: { p: WebGLProgram; u: Record<string, WebGLUniformLocation | null> } | null = null;
let corners: WebGLBuffer | null = null;

function program(g: WebGL2RenderingContext, vs: string, fs: string, uniforms: string[]) {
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

function upload(g: WebGL2RenderingContext, ghost: Ghost) {
  const buf = (data: Float32Array) => {
    const b = g.createBuffer()!;
    g.bindBuffer(g.ARRAY_BUFFER, b);
    g.bufferData(g.ARRAY_BUFFER, data, g.STATIC_DRAW);
    return b;
  };
  const segs = buf(ghost.geo.segments);
  // the segments from `first` on, one instance each, over the four corners of a line's strip
  const lines = (first: number) => {
    const vao = g.createVertexArray()!;
    g.bindVertexArray(vao);
    g.bindBuffer(g.ARRAY_BUFFER, corners);
    g.enableVertexAttribArray(0);
    g.vertexAttribPointer(0, 2, g.FLOAT, false, 0, 0);
    g.bindBuffer(g.ARRAY_BUFFER, segs);
    for (const [loc, size, offset] of [[1, 3, 0], [2, 3, 3], [3, 1, 6]] as const) {
      g.enableVertexAttribArray(loc);
      g.vertexAttribPointer(loc, size, g.FLOAT, false, 7 * 4, (first * 7 + offset) * 4);
      g.vertexAttribDivisor(loc, 1);
    }
    return vao;
  };
  const under = lines(0), over = lines(ghost.geo.under);
  const veil = g.createVertexArray()!;
  g.bindVertexArray(veil);
  const tris = buf(ghost.geo.veil);
  g.enableVertexAttribArray(0);
  g.vertexAttribPointer(0, 3, g.FLOAT, false, 0, 0);
  g.bindVertexArray(null);
  ghost.gpu = { under, over, veil, buffers: [segs, tris] };
}
function free(ghost: Ghost) {
  if (gl && ghost.gpu) {
    gl.deleteVertexArray(ghost.gpu.under);
    gl.deleteVertexArray(ghost.gpu.over);
    gl.deleteVertexArray(ghost.gpu.veil);
    for (const b of ghost.gpu.buffers) gl.deleteBuffer(b);
  }
  ghost.gpu = null;
}

/** a × b, 4×4 column-major, in double precision (the map's matrix, for the whole world in 0–1: its float32 copy
 *  would put the station metres off). */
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
    lineProg = program(g, LINE_VS, LINE_FS, ['u_matrix', 'u_half', 'u_near', 'u_px', 'u_width', 'u_above', 'u_below', 'u_fade']);
    veilProg = program(g, VEIL_VS, VEIL_FS, ['u_matrix', 'u_near', 'u_color']);
    corners = g.createBuffer();
    g.bindBuffer(g.ARRAY_BUFFER, corners);
    g.bufferData(g.ARRAY_BUFFER, new Float32Array([0, -1, 0, 1, 1, -1, 1, 1]), g.STATIC_DRAW);
  },
  onRemove() {
    for (const g of ghosts.values()) if (!(g instanceof Promise)) free(g);
    if (gl) {
      if (lineProg) gl.deleteProgram(lineProg.p);
      if (veilProg) gl.deleteProgram(veilProg.p);
      gl.deleteBuffer(corners);
    }
    gl = null; lineProg = veilProg = null; corners = null;
  },
  render(g, args) {
    if (!lineProg || !veilProg || !shown.length) return;
    const pitch = map.getPitch(), near = ramp(map.getZoom(), GHOST_ZOOM, GHOST_ZOOM + 1);
    const fades = FADE_IN.map(([from, to]) => ramp(pitch, from, to) * near), fade = fades[0];
    if (fade < 0.01) return;
    const colors = COLORS[currentTheme()];
    g.disable(g.DEPTH_TEST);
    g.disable(g.CULL_FACE);
    g.enable(g.BLEND);
    g.blendFunc(g.ONE, g.ONE_MINUS_SRC_ALPHA);
    for (const ghost of shown) {
      if (!ghost.gpu) upload(g, ghost);
      // the station's level 0 on the ground where it stands (the terrain's height there, as the map draws it)
      const at = maplibregl.MercatorCoordinate.fromLngLat(ghost.origin, map.queryTerrainElevation(ghost.origin) ?? 0);
      const s = at.meterInMercatorCoordinateUnits();
      const matrix = mul(args.defaultProjectionData.mainMatrix, [s, 0, 0, 0, 0, -s, 0, 0, 0, 0, s, 0, at.x, at.y, at.z, 1]);
      g.useProgram(lineProg.p);
      g.uniformMatrix4fv(lineProg.u.u_matrix, false, matrix);
      g.uniform2f(lineProg.u.u_half, g.drawingBufferWidth / 2, g.drawingBufferHeight / 2);
      g.uniform1f(lineProg.u.u_near, args.nearZ);
      g.uniform1f(lineProg.u.u_px, map.getPixelRatio());
      g.uniform1fv(lineProg.u.u_width, WIDTH);
      g.uniform4fv(lineProg.u.u_above, colors.above.flatMap(([r, gr, b, a]) => [r / 255, gr / 255, b / 255, a]));
      g.uniform4fv(lineProg.u.u_below, colors.below.flatMap(([r, gr, b, a]) => [r / 255, gr / 255, b / 255, a]));
      g.uniform1fv(lineProg.u.u_fade, fades);
      const n = ghost.geo.segments.length / 7, under = ghost.geo.under;
      // what lies under ground, then the glass ground over it (so it is seen through the ground), then the rest
      g.bindVertexArray(ghost.gpu!.under);
      if (under) g.drawArraysInstanced(g.TRIANGLE_STRIP, 0, 4, under);
      if (ghost.geo.veil.length) {
        g.useProgram(veilProg.p);
        g.uniformMatrix4fv(veilProg.u.u_matrix, false, matrix);
        g.uniform1f(veilProg.u.u_near, args.nearZ);
        const v = colors.veil;
        g.uniform4f(veilProg.u.u_color, v[0] / 255, v[1] / 255, v[2] / 255, v[3] * fade);
        g.bindVertexArray(ghost.gpu!.veil);
        g.drawArrays(g.TRIANGLES, 0, ghost.geo.veil.length / 3);
        g.useProgram(lineProg.p);
      }
      g.bindVertexArray(ghost.gpu!.over);
      if (n > under) g.drawArraysInstanced(g.TRIANGLE_STRIP, 0, 4, n - under);
    }
    g.bindVertexArray(null);
  },
};

/** The layer under the route and the names: the route stays sharp over the glass, and names over the lines. */
function addLayer() {
  try {
    if (map.getLayer(LAYER) || !map.getSource('route')) return;
    const before = map.getStyle().layers.find((l) => l.id.startsWith('route-') || l.type === 'symbol');
    map.addLayer(layer, before?.id);
  } catch (e) { /* the style is still on its way: its 'styledata' comes */ }
}

/** Called once, when the map is first tilted near enough (terrain.ts). */
export function start() {
  map.on('styledata', addLayer); // a new style (theme, view) comes without it
  map.on('moveend', update);
  addLayer();
  update();
}
