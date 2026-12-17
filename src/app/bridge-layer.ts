// WebGL2 custom layer for 3D bridges, sharing lighting and rise curves with buildings.ts
import * as maplibregl from 'maplibre-gl';
import { map } from './map.ts';
import { overDraped } from './terrain.ts';
import { LAYER as XRAY_LAYER } from './xray-layer.ts';
import { LAYER as BUILDINGS_LAYER, LIT, LOOKS, RISE_MS, ease, eye, mul, program, risen, type Program } from './buildings.ts';
import { anyBridges, BRIDGE_CLASSES, collected, meshOf, startBridges, type Mesh } from './bridge-3d.ts';
import { BRIDGE_ZOOM, drawBridgesWith, view3D } from './vehicle-3d.ts';
import { currentTheme } from '../theme.ts';
import { EQUATOR_M, mercX, mercY } from '../geo.ts';
import type { Bridge } from '../bridge-decks.ts';

export const LAYER = 'bridges';
const BUILD_MS = 4;

const VS = `#version 300 es
precision highp float;
uniform mat4 u_matrix;
uniform float u_lift;
layout(location = 0) in vec4 a_pos;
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
uniform float u_line;
in vec3 v_pos;
in float v_h;
out vec4 fragColor;
void main() { fragColor = vec4(u_line > 0.5 ? u_wall * 0.65 : shade(v_pos, v_h), 1.0); }`;

const born = new WeakMap<Bridge, number>(), bornAt = new Map<string, number>();
const endKey = (b: Bridge, p: LngLat) => `${b.cls} ${p[0].toFixed(5)} ${p[1].toFixed(5)}`;
const endsOf = (b: Bridge) => [endKey(b, b.pts[0]), endKey(b, b.pts[b.pts.length - 1])].sort();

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

let liftAt: number | null = null;
const liftNow = () => (liftAt ??= (queueMicrotask(() => { liftAt = null; }), performance.now()));
const bridgeLift = (b: Bridge) => {
  const t = bornOf(b);
  return t === undefined ? 0 : risen(BRIDGE_ZOOM) * ease(Math.min(1, (liftNow() - t) / RISE_MS));
};
const bridgesDrawn = () => !broken && risen(BRIDGE_ZOOM) >= 0.01;

interface Gpu { vao: WebGLVertexArrayObject; buf: WebGLBuffer; mesh: Mesh; born: number; ox: number; oy: number; k: number; s: number; ends: string[] }
const gpus = new Map<Bridge, Gpu>(), staleEnds = new Set<string>(), frame: Gpu[] = [];
const local = new Float64Array(16), matrix = new Float32Array(16);
let list: Bridge[] = [], stale: Gpu[] = [];
let gl: WebGL2RenderingContext | null = null, prog: Program | null = null, broken = false;

function upload(g: WebGL2RenderingContext, b: Bridge, mesh: Mesh, gpu: Gpu | undefined): Gpu {
  if (!gpu) {
    const vao = g.createVertexArray()!, buf = g.createBuffer()!, [lng, lat] = mesh.origin;
    g.bindVertexArray(vao);
    g.bindBuffer(g.ARRAY_BUFFER, buf);
    g.enableVertexAttribArray(0);
    g.vertexAttribPointer(0, 4, g.FLOAT, false, 16, 0);
    g.bindVertexArray(null);
    const s = maplibregl.MercatorCoordinate.fromLngLat(mesh.origin, 0).meterInMercatorCoordinateUnits();
    gpu = { vao, buf, mesh, born: bornOf(b, performance.now())!, ox: mercX(lng), oy: mercY(lat), k: EQUATOR_M * Math.cos((lat * Math.PI) / 180), s, ends: endsOf(b) };
  }
  gpu.mesh = mesh;
  g.bindBuffer(g.ARRAY_BUFFER, gpu.buf);
  g.bufferData(g.ARRAY_BUFFER, mesh.data, g.STATIC_DRAW);
  return gpu;
}

const free = (g: WebGL2RenderingContext | null, x: Gpu) => { if (g && !g.isContextLost()) { g.deleteVertexArray(x.vao); g.deleteBuffer(x.buf); } };
function clearStale(g: WebGL2RenderingContext | null) { for (const x of stale) free(g, x); stale = []; staleEnds.clear(); }
function freeAll(g: WebGL2RenderingContext | null) {
  for (const x of gpus.values()) free(g, x);
  clearStale(g);
  if (prog && g && !g.isContextLost()) g.deleteProgram(prog.p);
  gpus.clear();
  frame.length = 0;
  prog = null;
}

function setup(g: WebGL2RenderingContext): boolean {
  if (g.isContextLost()) { freeAll(g); return false; }
  if (prog) return true;
  if (broken) return false;
  try { prog = program(g, VS, FS, ['u_matrix', 'u_lift', 'u_eye', 'u_wall', 'u_roof', 'u_line']); }
  catch (e) {
    if (!g.isContextLost()) { broken = true; console.warn('Bridges in 3D: off for this visit:', e); setTimeout(() => { syncShown(); syncFlat(); }); }
    return false;
  }
  return true;
}

function prepare(g: WebGL2RenderingContext) {
  frame.length = 0;
  const found = collected();
  if (found !== list) {
    const ends = new Set(found.flatMap(endsOf)), old = [...gpus.values(), ...stale];
    gpus.clear(); stale = []; staleEnds.clear(); list = found;
    for (const x of old) {
      if (!x.ends.some((k) => ends.has(k)) || x.ends.some((k) => staleEnds.has(k))) { free(g, x); continue; }
      stale.push(x);
      for (const k of x.ends) staleEnds.add(k);
    }
  }
  const view = view3D();
  if (!view || risen(BRIDGE_ZOOM) < 0.01) { clearStale(g); return; }
  const bounds = map.getBounds(), W = bounds.getWest(), S = bounds.getSouth(), E = bounds.getEast(), N = bounds.getNorth();
  const t0 = performance.now();
  let left = false, built = false;
  for (const b of list) {
    const [w, s, e, n] = b.box;
    if (e < W || w > E || n < S || s > N) continue;
    const mesh = meshOf(view, b, !built || performance.now() - t0 < BUILD_MS);
    let gpu = gpus.get(b);
    if (mesh === undefined) { left = true; if (gpu) frame.push(gpu); continue; }
    if (!mesh) { if (gpu) { free(g, gpu); gpus.delete(b); } continue; }
    if (gpu?.mesh !== mesh) { gpus.set(b, gpu = upload(g, b, mesh, gpu)); built = true; }
    frame.push(gpu);
  }
  if (left) {
    let n = 0;
    for (const x of frame) if (!x.ends.some((k) => staleEnds.has(k))) frame[n++] = x;
    frame.length = n;
    map.triggerRepaint();
  } else if (stale.length) clearStale(g);
}

function draw(g: WebGL2RenderingContext, args: maplibregl.CustomRenderMethodInput) {
  if (!prog || (!frame.length && !stale.length)) return;
  const look = LOOKS[currentTheme()], cam = eye(), c = map.getCenter(), cx = mercX(c.lng), cy = mercY(c.lat);
  const main = args.defaultProjectionData.mainMatrix, lift = risen(BRIDGE_ZOOM), now = performance.now(), u = prog.u;
  g.enable(g.DEPTH_TEST);
  g.depthMask(true);
  for (const cap of [g.BLEND, g.CULL_FACE, g.STENCIL_TEST]) g.disable(cap);
  g.useProgram(prog.p);
  g.uniform3fv(u.u_wall, look.wall);
  g.uniform3fv(u.u_roof, look.roof);
  let rising = false;
  for (let i = 0, n = frame.length + stale.length; i < n; i++) {
    const x = i < frame.length ? frame[i] : stale[i - frame.length], { mesh, s } = x;
    const rise = Math.min(1, (now - x.born) / RISE_MS);
    if (rise < 1) rising = true;
    local.fill(0);
    local[0] = s; local[5] = -s; local[10] = s; local[12] = x.ox; local[13] = x.oy; local[15] = 1;
    mul(matrix, main, local);
    g.uniformMatrix4fv(u.u_matrix, false, matrix);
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
  id: LAYER, type: 'custom', renderingMode: '3d',
  onAdd(_map, g) { if (gl !== g || g.isContextLost()) freeAll(gl); gl = g; },
  onRemove() { freeAll(gl); gl = null; },
  prerender(g) { if (setup(g)) prepare(g); else frame.length = 0; },
  render(g, args) { draw(g, args); },
};

function syncShown() {
  try {
    if (!map.getLayer(LAYER)) return;
    const visibility = anyBridges() && !broken ? 'visible' : 'none';
    if ((map.getLayoutProperty(LAYER, 'visibility') ?? 'visible') !== visibility) map.setLayoutProperty(LAYER, 'visibility', visibility, { validate: false });
  } catch { /* style loading */ }
}

const NOT_BRIDGE = ['any', ['<', ['zoom'], BRIDGE_ZOOM], ['!=', ['get', 'brunnel'], 'bridge'], ['!', ['in', ['get', 'class'], ['literal', BRIDGE_CLASSES]]]];
const OURS = JSON.stringify(NOT_BRIDGE);
let flatHidden: boolean | null = false;

function isExpression(f: unknown): boolean {
  if (typeof f === 'boolean') return true;
  if (!Array.isArray(f) || !f.length) return false;
  const op = f[0];
  if (op === 'has') return f.length >= 2 && f[1] !== '$id' && f[1] !== '$type';
  if (op === 'in') return f.length >= 3 && (typeof f[1] !== 'string' || Array.isArray(f[2]));
  if (op === '!in' || op === '!has' || op === 'none') return false;
  if (['==', '!=', '>', '>=', '<', '<='].includes(op)) return f.length !== 3 || Array.isArray(f[1]) || Array.isArray(f[2]);
  return op === 'any' || op === 'all' ? f.slice(1).every((x) => typeof x === 'boolean' || isExpression(x)) : true;
}

function fromOld(f: unknown): unknown {
  if (!Array.isArray(f)) return f ?? true;
  if (f.length <= 1) return f[0] !== 'any';
  const [op, k, ...v] = f as [string, string, ...unknown[]];
  const cmp = (o: string) => (k === '$type' ? [`filter-type-${o}`, v[0]] : k === '$id' ? [`filter-id-${o}`, v[0]] : [`filter-${o}`, k, v[0]]);
  const has = () => (k === '$type' ? true : k === '$id' ? ['filter-has-id'] : ['filter-has', k]);
  const isIn = () => (!v.length ? false : k === '$type' ? ['filter-type-in', ['literal', v]] : k === '$id' ? ['filter-id-in', ['literal', v]] : ['filter-in-small', k, ['literal', v]]);
  if (op === '==' || op === '<' || op === '>' || op === '<=' || op === '>=') return cmp(op);
  if (op === '!=') return ['!', cmp('==')];
  if (op === 'any' || op === 'all') return [op, ...f.slice(1).map(fromOld)];
  if (op === 'none') return ['all', ...f.slice(1).map((x) => ['!', fromOld(x)])];
  if (op === 'in' || op === '!in') return op === 'in' ? isIn() : ['!', isIn()];
  if (op === 'has' || op === '!has') return op === 'has' ? has() : ['!', has()];
  return true;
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

function syncFlat() {
  try {
    const hide = bridgesDrawn() && !!map.getLayer(LAYER) && !!view3D() && map.getZoom() >= BRIDGE_ZOOM - (flatHidden ? 0.5 : 0);
    if (hide !== flatHidden) hideFlat(hide);
  } catch { /* style loading */ }
}

function addLayer() {
  try {
    if (!map.getSource('route')) return;
    const order = map.getLayersOrder();
    const before = map.getLayer(BUILDINGS_LAYER) ? BUILDINGS_LAYER : map.getLayer(XRAY_LAYER) ? XRAY_LAYER : overDraped(LAYER);
    if (!map.getLayer(LAYER)) map.addLayer(layer, before);
    else if (before && order[order.indexOf(before) - 1] !== LAYER) map.moveLayer(LAYER, before);
    syncShown();
    if (flatHidden) hideFlat(true);
  } catch { /* style loading */ }
}

export function startBridgeLayer() {
  drawBridgesWith(bridgesDrawn, bridgeLift);
  startBridges(() => { syncShown(); map.triggerRepaint(); });
  map.on('styledata', addLayer);
  addLayer();
  for (const ev of ['move', 'idle'] as const) map.on(ev, syncShown);
  for (const ev of ['idle', 'moveend'] as const) map.on(ev, syncFlat);
}
