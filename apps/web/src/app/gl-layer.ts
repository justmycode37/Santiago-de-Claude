// What the layers in 3D share that MapLibre still draws (bridges, trees, landmarks, vehicles, the levels of a station): WebGL's own words, the light,
// and where one stands. It goes with the last of them (docs/map-3d-plan.md).
import * as maplibregl from 'maplibre-gl';
import { overlay as map } from './overlay.ts';
import { orderButModels, ramp } from './terrain.ts';
import { currentTheme } from '../theme.ts';
import { lookIs13 } from '../shell/look.ts';
import { metresPerPixel } from '../geo.ts';

const look13 = lookIs13();
export const RISE_MS = look13 && matchMedia('(prefers-reduced-motion: reduce)').matches ? 1 : 450;
export const ease = (t: number) => t * t * (3 - 2 * t),
  risen = (from = 15) => ramp(map.getPitch(), 3, 16) * ramp(map.getZoom(), from - 0.5, from + 0.5);
type VaoSpec = readonly [
  buf: WebGLBuffer,
  loc: number,
  size: number,
  type: number,
  stride: number,
  off: number,
  div?: number,
];
export type Program = { p: WebGLProgram; u: Record<string, WebGLUniformLocation | null> };
/** The map's height in points: asked of the page in every picture it would have it laid out each time. */
let tall = 0;
map.on('resize', () => (tall = 0));
export function eye(): { east: number; north: number; up: number; focal: number } {
  const focal = (tall ||= map.getCanvas().clientHeight) / 2 / Math.tan((map.getVerticalFieldOfView() * Math.PI) / 360);
  const pitch = (map.getPitch() * Math.PI) / 180,
    bearing = (map.getBearing() * Math.PI) / 180;
  const d = focal * metresPerPixel(map.getCenter().lat, map.getZoom()),
    sp = Math.sin(pitch);
  return {
    east: -Math.sin(bearing) * d * sp,
    north: -Math.cos(bearing) * d * sp,
    up: map.getCenterElevation() + d * Math.cos(pitch),
    focal,
  };
}
/** As if of clay (?look=13), after the iPhone's BuildingShader, a little softer, as the edges are not softened here afterwards: one calm tone for walls and one for roofs, light from all of the sky and more from the sun's side,
 * darker where a wall meets the ground, and the two tones closer to each other far away, where houses of a few pixels would flicker. */
const CLAY = `uniform vec3 u_eye, u_wall, u_roof; const vec3 SUN = vec3(-0.3807, 0.4568, 0.8037);
vec3 shade(vec3 pos, float h) { vec3 d = cross(dFdx(pos), dFdy(pos)), away = u_eye - pos; float l = length(d); vec3 n = l > 1e-10 ? d / l : vec3(0.0, 0.0, 1.0);
  if (dot(n, away) < 0.0) n = -n; bool dark = u_roof.r < 0.5; float roof = smoothstep(0.2, 0.7, n.z), light = 0.5 + 0.5 * dot(n, SUN);
  float calm = 0.6 * smoothstep(0.5, 2.0, length(away) / 1300.0); roof = mix(roof, 0.6, calm); light = mix(light, 0.5 + 0.5 * SUN.z, calm);
  return mix(u_wall, u_roof, roof) * (1.0 - (dark ? 0.4 : 0.21) * (1.0 - light)) * (1.0 - (dark ? 0.34 : 0.15) * (1.0 - roof) * exp(-max(h, 0.0) / 5.0)); }`;
export const LIT = look13
  ? CLAY
  : `uniform vec3 u_eye, u_wall, u_roof; const vec3 LIGHT = vec3(-0.4472, 0.5367, 0.7155);
vec3 shade(vec3 pos, float h) { vec3 d = cross(dFdx(pos), dFdy(pos)); float l = length(d); vec3 n = l > 1e-10 ? d / l : vec3(0.0, 0.0, 1.0);
  if (dot(n, u_eye - pos) < 0.0) n = -n; float lit = max(dot(n, LIGHT), 0.0);
  return (n.z > 0.5 ? u_roof * (0.88 + 0.16 * lit) : u_wall * (0.74 + 0.34 * lit)) * mix(0.84, 1.0, smoothstep(0.0, 7.0, h)); }`;
const grey = (hex: number): [number, number, number] => [
  (hex >> 16) / 255,
  ((hex >> 8) & 255) / 255,
  (hex & 255) / 255,
];
const CLAY_LOOKS = {
  light: { wall: grey(0xe5e5e5), roof: grey(0xffffff), ground: grey(0xf8f8f8) },
  dark: { wall: grey(0x323436), roof: grey(0x4a4c4e), ground: grey(0x151515) },
};
export const LOOKS = look13
  ? CLAY_LOOKS
  : ({
      light: { wall: [0.925, 0.918, 0.905], roof: [0.83, 0.815, 0.795], ground: [0.95, 0.945, 0.93] },
      dark: { wall: [0.25, 0.275, 0.335], roof: [0.17, 0.185, 0.225], ground: [0.12, 0.13, 0.16] },
    } as const);
/** Over the photo in the new look: plaster and roofs of the tone the photos have in the middle of a village, in both themes (the iPhone takes each roof's from the photo itself). */
export const ON_PHOTO = {
  wall: [0.71, 0.7, 0.67],
  roof: [0.63, 0.6, 0.57],
  ground: [0.45, 0.46, 0.41],
} as const;
export const lookNow = () =>
  look13 && document.documentElement.dataset.mapView === 'satellite' ? ON_PHOTO : LOOKS[currentTheme()];
export function program(g: WebGL2RenderingContext, vs: string, fs: string, uniforms: string[]): Program {
  const p = g.createProgram()!;
  let built = false;
  try {
    for (const [type, src] of [
      [g.VERTEX_SHADER, vs],
      [g.FRAGMENT_SHADER, fs],
    ] as const) {
      const s = g.createShader(type)!;
      if (
        (g.attachShader(p, s), g.shaderSource(s, src), g.compileShader(s), !g.getShaderParameter(s, g.COMPILE_STATUS))
      )
        throw new Error(g.getShaderInfoLog(s) || 'shader');
    }
    if ((g.linkProgram(p), !g.getProgramParameter(p, g.LINK_STATUS)))
      throw new Error(g.getProgramInfoLog(p) || 'program');
    built = true;
  } finally {
    (g.getAttachedShaders(p) ?? []).forEach((s) => (g.detachShader(p, s), g.deleteShader(s))),
      !built && g.deleteProgram(p);
  }
  return { p, u: Object.fromEntries(uniforms.map((n) => [n, g.getUniformLocation(p, n)])) };
}
export const mul = (o: Float32Array, a: ArrayLike<number>, b: ArrayLike<number>) => {
  for (let c = 0; c < 4; c++)
    for (let r = 0; r < 4; r++)
      o[c * 4 + r] = a[r] * b[c * 4] + a[4 + r] * b[c * 4 + 1] + a[8 + r] * b[c * 4 + 2] + a[12 + r] * b[c * 4 + 3];
};
export const makeBuf = (
  g: WebGL2RenderingContext,
  data: AllowSharedBufferSource,
  target: number = g.ARRAY_BUFFER,
): WebGLBuffer => ((b) => (g.bindBuffer(target, b), g.bufferData(target, data, g.STATIC_DRAW), b))(g.createBuffer()!);
export function makeVao(
  g: WebGL2RenderingContext,
  specs: readonly VaoSpec[],
  index?: WebGLBuffer,
): WebGLVertexArrayObject {
  const vao = g.createVertexArray()!;
  g.bindVertexArray(vao);
  for (const [b, loc, size, type, stride, off, div] of specs)
    g.bindBuffer(g.ARRAY_BUFFER, b),
      g.enableVertexAttribArray(loc),
      g.vertexAttribPointer(loc, size, type, false, stride, off),
      div && g.vertexAttribDivisor(loc, div);
  if (index) g.bindBuffer(g.ELEMENT_ARRAY_BUFFER, index);
  return (g.bindVertexArray(null), vao);
}
const local = new Float64Array(16);
export function placeAt(out: Float32Array, main: ArrayLike<number>, origin: LngLat, z = 0): void {
  const at = maplibregl.MercatorCoordinate.fromLngLat(origin, z),
    s = at.meterInMercatorCoordinateUnits();
  local.set([s, 0, 0, 0, 0, -s, 0, 0, 0, 0, s, 0, at.x, at.y, at.z, 1]);
  mul(out, main, local);
}
export function setUniforms(
  g: WebGL2RenderingContext,
  u: Program['u'],
  vals: Record<string, number | readonly number[] | Float32Array>,
) {
  for (const [k, v] of Object.entries(vals))
    if (u[k])
      typeof v === 'number'
        ? g.uniform1f(u[k], v)
        : v.length === 16
          ? g.uniformMatrix4fv(u[k], false, v)
          : g[v.length === 2 ? 'uniform2fv' : v.length === 3 ? 'uniform3fv' : 'uniform4fv'](u[k], v);
}
export function boxOnScreen(
  m: Float32Array,
  x0: number,
  y0: number,
  z0: number,
  x1: number,
  y1: number,
  z1: number,
  margin = 1,
  screen?: Float64Array,
): boolean {
  let left = 0,
    right = 0,
    below = 0,
    above = 0,
    behind = 0;
  screen?.set([Infinity, Infinity, -Infinity, -Infinity]);
  for (let i = 0; i < 8; i++) {
    const x = i & 1 ? x1 : x0,
      y = i & 2 ? y1 : y0,
      z = i & 4 ? z1 : z0,
      w = m[3] * x + m[7] * y + m[11] * z + m[15];
    if (w <= 0) behind++;
    else {
      const cx = (m[0] * x + m[4] * y + m[8] * z + m[12]) / w,
        cy = (m[1] * x + m[5] * y + m[9] * z + m[13]) / w;
      cx < -margin ? left++ : cx > margin && right++;
      cy < -margin ? below++ : cy > margin && above++;
      screen?.set([Math.min(screen[0], cx), Math.min(screen[1], cy), Math.max(screen[2], cx), Math.max(screen[3], cy)]);
    }
  }
  return behind ? behind < 8 && (screen?.set([-1, -1, 1, 1]), true) : left < 8 && right < 8 && below < 8 && above < 8;
}
export const setVisible = (id: string, visible: boolean) => {
  try {
    const v = visible ? 'visible' : 'none';
    if (map.getLayer(id) && (map.getLayoutProperty(id, 'visibility') ?? 'visible') !== v)
      map.setLayoutProperty(id, 'visibility', v, { validate: false });
  } catch {}
};
export function ensureLayer(
  id: string,
  layerSpec: maplibregl.LayerSpecification | maplibregl.CustomLayerInterface,
  before: string | undefined,
) {
  try {
    if (!map.style?._loaded) return false;
    !map.getLayer(id)
      ? map.addLayer(layerSpec, before)
      : before && ((order) => order[order.indexOf(before) - 1] !== id)(orderButModels(id)) && map.moveLayer(id, before);
    return true;
  } catch {
    return false;
  }
}
