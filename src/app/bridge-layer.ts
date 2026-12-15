// ---------- The bridges in 3D, drawn as the buildings are (docs/map-terrain.md) ----------
// bridge-3d.ts finds the base map's bridges and shapes each one (meshOf); this WebGL layer draws them as buildings.ts
// draws the buildings: depth tested against the land (a hill hides a bridge behind it, and a deck's end runs into the
// land), lit by the same shader chunk in the same colours (a deck's top as a roof, its sides and the piers as walls),
// rising with the tilt and the zoom, and each over RISE_MS as it first comes. A bridge's mesh goes to the GPU when it
// is made (a few milliseconds of making a frame at most) and is drawn with one call, and one for its lines.
import * as maplibregl from 'maplibre-gl';
import { map } from './map.ts';
import { overDraped } from './terrain.ts';
import { LAYER as GHOST_LAYER } from './ghost-layer.ts';
import { LAYER as BUILDINGS_LAYER, LIT, LOOKS, RISE_MS, ease, eye, mul, program, risen, type Program } from './buildings.ts';
import { anyBridges, BRIDGE_CLASSES, collected, meshOf, startBridges, type Mesh } from './bridge-3d.ts';
import { BRIDGE_ZOOM, drawBridgesWith, view3D } from './vehicle-3d.ts';
import { currentTheme } from '../theme.ts';
import { EQUATOR_M, mercX, mercY } from '../geo.ts';
import type { Bridge } from '../bridge-decks.ts';

export const LAYER = 'bridges';
/** Making meshes takes this long (ms) a frame at most: what is left is made in the next. */
const BUILD_MS = 4;

const VS = `#version 300 es
precision highp float;
uniform mat4 u_matrix;      // the bridge's metres → clip space
uniform float u_lift;       // how far it has risen (0–1)
layout(location = 0) in vec4 a_pos; // x, y, z (m round the bridge's first point), the ground's height under it (m)
out vec3 v_pos;
out float v_h;
void main() {
  float z = mix(a_pos.w, a_pos.z, u_lift);
  v_pos = vec3(a_pos.xy, z);
  v_h = z - a_pos.w;
  gl_Position = u_matrix * vec4(v_pos, 1.0);
}`;
const FS = `#version 300 es
precision highp float;
${LIT}
uniform float u_line;       // 1: a truss's members, cables (in a darker wall colour)
in vec3 v_pos;
in float v_h;
out vec4 fragColor;
void main() {
  vec3 c = shade(v_pos, v_h);
  fragColor = vec4(u_line > 0.5 ? u_wall * 0.65 : c, 1.0);
}`;

// ---- When each came: rising once, also when the bridges are found again (new objects: known by their ends) ----
const born = new WeakMap<Bridge, number>(), bornAt = new Map<string, number>();
const endKey = (b: Bridge, p: LngLat) => `${b.cls} ${p[0].toFixed(5)} ${p[1].toFixed(5)}`;
/** When a bridge first came (`now` if it has not, and it comes now; else undefined). */
function bornOf(b: Bridge, now?: number): number | undefined {
  let t = born.get(b);
  if (t !== undefined) return t;
  const a = endKey(b, b.pts[0]), z = endKey(b, b.pts[b.pts.length - 1]);
  t = bornAt.get(a) ?? bornAt.get(z) ?? now;
  if (t === undefined) return undefined;
  born.set(b, t);
  for (const k of [a, z]) { bornAt.delete(k); bornAt.set(k, t); }
  while (bornAt.size > 4000) bornAt.delete(bornAt.keys().next().value!);
  return t;
}
/** How far a bridge has risen (0–1): with the tilt and the zoom, and since it came (0: not drawn yet). A train on it
 *  rises with it (vehicle-3d.ts wayHeight). */
function bridgeLift(b: Bridge): number {
  const t = bornOf(b);
  return t === undefined ? 0 : risen(BRIDGE_ZOOM) * ease(Math.min(1, (liftNow() - t) / RISE_MS));
}
/** The time, the same all through one frame's drawing (each carriage asks: a tunnel's profile is not made again for each). */
let liftAt: number | null = null;
function liftNow(): number {
  if (liftAt === null) { liftAt = performance.now(); queueMicrotask(() => { liftAt = null; }); }
  return liftAt;
}

/** Whether the bridges are drawn at all (risen, and the layer works). */
const bridgesDrawn = () => !broken && risen(BRIDGE_ZOOM) >= 0.01;

// ---- On the GPU ----
/** A bridge's mesh on the GPU, with its origin's Mercator x, y and metres a Mercator unit there (for the camera), and
 *  its bridge's ends (endKey; sorted: the bridge found again may run the other way). */
interface Gpu { vao: WebGLVertexArrayObject; buf: WebGLBuffer; mesh: Mesh; born: number; ox: number; oy: number; k: number; s: number; ends: string[] }
const gpus = new Map<Bridge, Gpu>();
/** The bridges `gpus` is of; the meshes of those found before (one a bridge, the newest), drawn until the new ones in
 *  view are all made (no blink), and their ends: a new mesh at one of them waits till then (two decks in one). */
let list: Bridge[] = [], stale: Gpu[] = [];
const staleEnds = new Set<string>();
const endsOf = (b: Bridge) => [endKey(b, b.pts[0]), endKey(b, b.pts[b.pts.length - 1])].sort();
/** The meshes this frame draws (prepare()). */
const frame: Gpu[] = [];
let gl: WebGL2RenderingContext | null = null, prog: Program | null = null, broken = false;

function upload(g: WebGL2RenderingContext, b: Bridge, mesh: Mesh, gpu: Gpu | undefined): Gpu {
  if (!gpu) {
    const vao = g.createVertexArray()!, buf = g.createBuffer()!, [lng, lat] = mesh.origin;
    g.bindVertexArray(vao);
    g.bindBuffer(g.ARRAY_BUFFER, buf);
    g.enableVertexAttribArray(0);
    g.vertexAttribPointer(0, 4, g.FLOAT, false, 16, 0);
    g.bindVertexArray(null);
    // (MapLibre's own metre: its earth is not EQUATOR_M round, and heights of hundreds of metres show the difference)
    const s = maplibregl.MercatorCoordinate.fromLngLat(mesh.origin, 0).meterInMercatorCoordinateUnits();
    gpu = { vao, buf, mesh, born: bornOf(b, performance.now())!, ox: mercX(lng), oy: mercY(lat), k: EQUATOR_M * Math.cos(lat * Math.PI / 180), s, ends: endsOf(b) };
  }
  gpu.mesh = mesh;
  g.bindBuffer(g.ARRAY_BUFFER, gpu.buf);
  g.bufferData(g.ARRAY_BUFFER, mesh.data, g.STATIC_DRAW);
  return gpu;
}
function free(g: WebGL2RenderingContext | null, x: Gpu) {
  if (g && !g.isContextLost()) { g.deleteVertexArray(x.vao); g.deleteBuffer(x.buf); } // (a lost context took them)
}
/** All of it let go (its meshes stay made, and go to the GPU again). */
function freeAll(g: WebGL2RenderingContext | null) {
  for (const x of gpus.values()) free(g, x);
  for (const x of stale) free(g, x);
  if (prog && g && !g.isContextLost()) g.deleteProgram(prog.p);
  gpus.clear(); stale = []; staleEnds.clear(); frame.length = 0; prog = null;
}
function setup(g: WebGL2RenderingContext): boolean {
  if (g.isContextLost()) { freeAll(g); return false; } // (its handles are dead: made again once it is back)
  if (prog) return true;
  if (broken) return false;
  try {
    prog = program(g, VS, FS, ['u_matrix', 'u_lift', 'u_eye', 'u_wall', 'u_roof', 'u_line']);
  } catch (e) {
    // (lost while it was built: built again once it is back; else a driver that does not build it: no bridges)
    if (!g.isContextLost()) { broken = true; console.warn('Bridges in 3D: off for this visit:', e); setTimeout(() => { syncShown(); syncFlat(); }); }
    return false;
  }
  return true;
}

/** Before the frame (prerender): the meshes of the bridges in view, made again where their model changed (BUILD_MS
 *  of it a frame), on the GPU. */
function prepare(g: WebGL2RenderingContext) {
  frame.length = 0;
  const found = collected();
  if (found !== list) {
    // all made so far is old now: kept, the newest of each bridge found again (by an end: it may have grown), the rest
    // let go (found again before the last were all made, as following a vehicle: no more than one a bridge)
    const ends = new Set(found.flatMap(endsOf)), old = [...gpus.values(), ...stale], kept = new Set<string>();
    gpus.clear(); stale = []; staleEnds.clear(); list = found;
    for (const x of old) {
      const id = x.ends.join(' ');
      if (kept.has(id) || !x.ends.some((k) => ends.has(k))) { free(g, x); continue; }
      kept.add(id); stale.push(x);
      for (const k of x.ends) staleEnds.add(k);
    }
  }
  const view = view3D();
  if (!view || risen(BRIDGE_ZOOM) < 0.01) { for (const x of stale) free(g, x); stale = []; staleEnds.clear(); return; }
  const bounds = map.getBounds(), W = bounds.getWest(), S = bounds.getSouth(), E = bounds.getEast(), N = bounds.getNorth();
  const t0 = performance.now();
  let left = false, built = false;
  for (const b of list) {
    const [w, s, e, n] = b.box;
    if (e < W || w > E || n < S || s > N) continue;
    // (one made a frame at least: a slow frame still gets on)
    const mesh = meshOf(view, b, !built || performance.now() - t0 < BUILD_MS);
    let gpu = gpus.get(b);
    if (mesh === undefined) { left = true; if (gpu) frame.push(gpu); continue; }
    if (!mesh) { if (gpu) { free(g, gpu); gpus.delete(b); } continue; }
    if (gpu?.mesh !== mesh) { gpus.set(b, gpu = upload(g, b, mesh, gpu)); built = true; }
    frame.push(gpu);
  }
  // (until all the new are made, a bridge's old mesh is drawn instead of its new one: both would be two decks in one;
  // one with none is drawn new)
  if (left) {
    let n = 0;
    for (const x of frame) if (!x.ends.some((k) => staleEnds.has(k))) frame[n++] = x;
    frame.length = n;
    map.triggerRepaint();
  } else if (stale.length) { for (const x of stale) free(g, x); stale = []; staleEnds.clear(); }
}

const local = new Float64Array(16), matrix = new Float32Array(16);
/** A bridge's metres → clip space (as buildings.ts place(), from its origin's Mercator place made on upload). */
function placeAt(main: ArrayLike<number>, x: Gpu): Float32Array {
  const { s } = x;
  local.fill(0);
  local[0] = s; local[5] = -s; local[10] = s; local[12] = x.ox; local[13] = x.oy; local[15] = 1;
  mul(matrix, main, local);
  return matrix;
}

/** The bridges (render): each with its matrix and how far it has risen, its triangles, then its lines. */
function draw(g: WebGL2RenderingContext, args: maplibregl.CustomRenderMethodInput) {
  if (!prog || (!frame.length && !stale.length)) return;
  const look = LOOKS[currentTheme()], cam = eye(), c = map.getCenter(), cx = mercX(c.lng), cy = mercY(c.lat);
  const main = args.defaultProjectionData.mainMatrix, lift = risen(BRIDGE_ZOOM), now = performance.now(), u = prog.u;
  g.enable(g.DEPTH_TEST); // (as the buildings: MapLibre's depth range and function for 3D layers, set before this)
  g.depthMask(true);
  g.disable(g.BLEND);
  g.disable(g.CULL_FACE);
  g.disable(g.STENCIL_TEST);
  g.useProgram(prog.p);
  g.uniform3fv(u.u_wall, look.wall);
  g.uniform3fv(u.u_roof, look.roof);
  let rising = false;
  for (let i = 0, n = frame.length + stale.length; i < n; i++) {
    const x = i < frame.length ? frame[i] : stale[i - frame.length], { mesh } = x, rise = Math.min(1, (now - x.born) / RISE_MS);
    if (rise < 1) rising = true;
    g.uniformMatrix4fv(u.u_matrix, false, placeAt(main, x));
    g.uniform1f(u.u_lift, lift * ease(rise));
    g.uniform3f(u.u_eye, (cx - x.ox) * x.k + cam.east, -(cy - x.oy) * x.k + cam.north, cam.up);
    g.uniform1f(u.u_line, 0);
    g.bindVertexArray(x.vao);
    g.drawArrays(g.TRIANGLES, 0, mesh.tris);
    if (mesh.lines) { g.uniform1f(u.u_line, 1); g.drawArrays(g.LINES, mesh.tris, mesh.lines); }
  }
  g.bindVertexArray(null);
  if (rising) map.triggerRepaint();
}

const layer: maplibregl.CustomLayerInterface = {
  id: LAYER,
  type: 'custom',
  renderingMode: '3d',
  // (the same context again, a style rebuilt: the meshes on the GPU stay)
  onAdd(_map, g) { if (gl !== g || g.isContextLost()) freeAll(gl); gl = g; },
  // (also as the context is lost)
  onRemove() { freeAll(gl); gl = null; },
  prerender(g) { if (setup(g)) prepare(g); else frame.length = 0; },
  render(g, args) { draw(g, args); },
};

/** The layer is in the frames only while there are bridges to draw (as buildings.ts syncShown()). */
function syncShown() {
  try {
    if (!map.getLayer(LAYER)) return;
    const visibility = anyBridges() && !broken ? 'visible' : 'none';
    if ((map.getLayoutProperty(LAYER, 'visibility') ?? 'visible') !== visibility) map.setLayoutProperty(LAYER, 'visibility', visibility, { validate: false });
  } catch { /* the style is still on its way: its 'styledata' comes */ }
}

// ---- The flat map's bridges, hidden under the 3D ones: each line layer of the base map's roads and railways
// filtered to leave them out of its tiles of BRIDGE_ZOOM and over, the ones the 3D bridges are found in (a tilted
// view's far tiles are coarser: they keep theirs). Its filter wrapped, and unwrapped again; one in the old syntax made
// an expression first, as MapLibre itself does (the two do not mix, and the old one has no zoom). ----
const NOT_BRIDGE = ['any', ['<', ['zoom'], BRIDGE_ZOOM], ['!=', ['get', 'brunnel'], 'bridge'], ['!', ['in', ['get', 'class'], ['literal', BRIDGE_CLASSES]]]];
const OURS = JSON.stringify(NOT_BRIDGE);
/** Whether they are hidden (null: a change failed part-way, made again on the next settle). */
let flatHidden: boolean | null = false;
/** Whether a filter is an expression, not the old syntax (MapLibre's style-spec isExpressionFilter). */
function isExpression(f: unknown): boolean {
  if (f === true || f === false) return true;
  if (!Array.isArray(f) || !f.length) return false;
  switch (f[0]) {
    case 'has': return f.length >= 2 && f[1] !== '$id' && f[1] !== '$type';
    case 'in': return f.length >= 3 && (typeof f[1] !== 'string' || Array.isArray(f[2]));
    case '!in': case '!has': case 'none': return false;
    case '==': case '!=': case '>': case '>=': case '<': case '<=': return f.length !== 3 || Array.isArray(f[1]) || Array.isArray(f[2]);
    case 'any': case 'all': return f.slice(1).every((x) => typeof x === 'boolean' || isExpression(x));
    default: return true;
  }
}
/** An old-syntax filter as the expression MapLibre makes of it (its style-spec's convertFilter). */
function fromOld(f: unknown): unknown {
  if (!Array.isArray(f)) return f ?? true;
  if (f.length <= 1) return f[0] !== 'any';
  const [op, k, ...v] = f as [string, string, ...unknown[]];
  const cmp = (o: string) => (k === '$type' ? [`filter-type-${o}`, v[0]] : k === '$id' ? [`filter-id-${o}`, v[0]] : [`filter-${o}`, k, v[0]]);
  const has = () => (k === '$type' ? true : k === '$id' ? ['filter-has-id'] : ['filter-has', k]);
  const isIn = () => (!v.length ? false : k === '$type' ? ['filter-type-in', ['literal', v]] : k === '$id' ? ['filter-id-in', ['literal', v]] : ['filter-in-small', k, ['literal', v]]);
  switch (op) {
    case '==': return cmp('==');
    case '!=': return ['!', cmp('==')];
    case '<': case '>': case '<=': case '>=': return cmp(op);
    case 'any': case 'all': return [op, ...f.slice(1).map(fromOld)];
    case 'none': return ['all', ...f.slice(1).map((x) => ['!', fromOld(x)])];
    case 'in': return isIn();
    case '!in': return ['!', isIn()];
    case 'has': return has();
    case '!has': return ['!', has()];
    default: return true;
  }
}
function hideFlat(hide: boolean) {
  flatHidden = null;
  for (const id of map.getLayersOrder()) {
    const l = map.getLayer(id);
    if (l?.type !== 'line' || l.sourceLayer !== 'transportation') continue;
    const f = map.getFilter(id) as unknown[] | null | undefined;
    const ours = Array.isArray(f) && f[0] === 'all' && f.length === 3 && JSON.stringify(f[2]) === OURS;
    if (hide === ours) continue;
    const filter = hide ? ['all', isExpression(f ?? true) ? f ?? true : fromOld(f), NOT_BRIDGE] : f![1] === true ? null : f![1];
    map.setFilter(id, filter as maplibregl.FilterSpecification | null, { validate: false });
  }
  flatHidden = hide;
}
/** Hidden while the bridges are drawn: tilted with the terrain on, risen (bridgesDrawn), from BRIDGE_ZOOM (shown again
 *  under half a level less: zooming about there does not flip it to and fro). Each change makes the map read its tiles again, so it is
 *  changed only as the camera stops, not in a gesture.
 *  shortcut: a bridge in those tiles is hidden before it is found (up to a second) or while the ground at its ends has
 *  not come in (no deck yet); hide per bridge (feature-state needs the tiles' feature ids) if that shows. */
function syncFlat() {
  try {
    const hide = bridgesDrawn() && !!map.getLayer(LAYER) && !!view3D() && map.getZoom() >= BRIDGE_ZOOM - (flatHidden ? 0.5 : 0);
    if (hide !== flatHidden) hideFlat(hide);
  } catch { /* the style is still on its way: its 'styledata' comes */ }
}
/** The layer just under the buildings', else just under the glass stations, else over the draped map. All are depth
 *  tested: their order hardly shows. */
function addLayer() {
  try {
    if (!map.getSource('route')) return;
    // just under the buildings (each of the 3D layers puts itself in one place and the others skip it: one asking for a
    // place another takes would move them in turn on every 'styledata', a frame each, never idle)
    const order = map.getLayersOrder();
    const before = map.getLayer(BUILDINGS_LAYER) ? BUILDINGS_LAYER : map.getLayer(GHOST_LAYER) ? GHOST_LAYER : overDraped(LAYER);
    if (!map.getLayer(LAYER)) map.addLayer(layer, before);
    else if (before && order[order.indexOf(before) - 1] !== LAYER) map.moveLayer(LAYER, before);
    syncShown();
    if (flatHidden) hideFlat(true); // (a new style's layers: hidden again; those already are, left)
  } catch { /* the style is still on its way: its 'styledata' comes */ }
}

/** Finds the bridges and puts the layer on the map (and on every new style), shown while there are bridges to draw. */
export function startBridgeLayer() {
  drawBridgesWith(bridgesDrawn, bridgeLift);
  startBridges(() => { syncShown(); map.triggerRepaint(); });
  map.on('styledata', addLayer);
  addLayer();
  map.on('move', syncShown);
  map.on('idle', syncShown);
  map.on('idle', syncFlat);
  map.on('moveend', syncFlat);
}
