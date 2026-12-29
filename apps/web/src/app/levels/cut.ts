// What stands on the map leaves out while a level of a station is looked at (pit.ts): all that is within the outline of the place one looks into, at any height. Houses, bridges, trees and landmarks draw themselves;
// each has here a twin of its program that asks a picture of the outlines. It is made once such a station is near, and used only while a level is open: nobody else pays for it.
import { mercX, mercY } from '../../geo.ts';
import type { Program } from '../buildings.ts';

export interface Cut {
  /** The outlines (`Scene.masks`), a layer each; the first is empty. */
  masks: WebGLTexture;
  /** The station's origin, and where its picture lies round it, metres: its corner in the south-west, and its size. */
  origin: LngLat;
  corner: readonly [number, number];
  size: readonly [number, number];
  /** Which outline it was and which it is (0: none), and how far it has gone over, 0…1. */
  was: number;
  now: number;
  share: number;
  /** Whether a place, metres round the origin, is in the outline that is or comes; there is none any more: in the one that was. */
  holds(x: number, y: number): boolean;
}
/** A metre as MapLibre's globe has it (`MercatorCoordinate.meterInMercatorCoordinateUnits`), and so everything that is drawn round a place. */
export const EARTH_M = 2 * Math.PI * 6371008.8;
let cut: Cut | null = null,
  version = 0;
export const setCut = (c: Cut | null) => {
  if (c?.now !== cut?.now || c?.origin !== cut?.origin) version++;
  cut = c;
};
/** Goes up by one when another place is open. */
export const cutVersion = () => version;
const isOpen = (c: Cut | null): c is Cut => !!c && (c.now > 0 || (c.was > 0 && c.share < 1));
export const cutNow = () => (isOpen(cut) ? cut : null);

/** 4 by 4 pixels, one after the other: what is half there is there in half of them. */
export const BAYER = `float bayer4(ivec2 p) { int[16] m = int[16](0,8,2,10,12,4,14,6,3,11,1,9,15,7,13,5); return (float(m[(p.x & 3) + (p.y & 3) * 4]) + 0.5) / 16.0; }`;
/** The edge of an outline in its picture. */
export const CUT_EDGE = '0.50196';
const UNIFORMS = ['u_cut', 'u_cut_at', 'u_cut_by'],
  UNIT = 6;
const ASK = `uniform highp sampler2DArray u_cut; uniform vec4 u_cut_at; uniform vec3 u_cut_by;
float inCut(vec2 p, float n) { return n < 0.5 ? 0.0 : step(${CUT_EDGE}, texture(u_cut, vec3(p * u_cut_at.zw + u_cut_at.xy, n)).r); }`;
/** For a fragment shader whose `v_pos` is metres round `aim`'s middle. */
const BY_PIXEL = `${ASK}
${BAYER}
bool cutAway(vec2 p) { return inCut(p, bayer4(ivec2(gl_FragCoord.xy)) < u_cut_by.x ? u_cut_by.z : u_cut_by.y) > 0.5; }`;
const before = (src: string, what: string) => src.replace(/void main\(\) ?\{/, (m) => `${what}\n${m}`),
  first = (src: string, what: string) => src.replace(/void main\(\) ?\{/, (m) => `${m} ${what}`);
export const pixelwise = (fs: string, place = 'v_pos.xy') =>
  first(before(fs, BY_PIXEL), `if (cutAway(${place})) discard;`);
/** For a vertex shader of things that go as one: `STAYS(place)` is how much of it is there. */
export const whole = (vs: string) =>
  vs.replace(
    'precision highp float;',
    `precision highp float; precision highp sampler2DArray; ${ASK}
#define STAYS(p) (1.0 - mix(inCut(p, u_cut_by.y), inCut(p, u_cut_by.z), u_cut_by.x))
`,
  ); // prettier-ignore

type Made = { of: Program; twin: Program | null };
const made = new Map<string, Made>();
/** The program to draw with: `p` itself, or its twin while a level is open. One is made in a frame, ahead of its use. */
let madeAt = -1;
export function twin(g: WebGL2RenderingContext, name: string, p: Program, make: (uniforms: string[]) => Program) {
  if (!cut) return p;
  let m = made.get(name);
  if (m?.of !== p) {
    const now = performance.now();
    if (!isOpen(cut) && now - madeAt < 30) return p;
    madeAt = now;
    let t: Program | null = null;
    try {
      t = make(UNIFORMS);
    } catch (e) {
      if (g.isContextLost()) return p;
      console.warn(`The levels of a station: ${name} stay as they are:`, e);
    }
    made.set(name, (m = { of: p, twin: t }));
  }
  return isOpen(cut) ? (m.twin ?? p) : p;
}
const at = new Float32Array(4),
  by = new Float32Array(3),
  metre = (lat: number, round = EARTH_M) => 1 / (round * Math.cos((lat * Math.PI) / 180));
/** Tells the twin where metres round `middle` are in the picture; `round`: how long the equator is with those metres. */
export function aim(g: WebGL2RenderingContext, p: Program, middle: readonly [number, number], round = EARTH_M) {
  if (!cut || !p.u.u_cut) return;
  const k = metre(cut.origin[1]),
    s = metre(middle[1], round) / k,
    x = (mercX(middle[0]) - mercX(cut.origin[0])) / k,
    y = -(mercY(middle[1]) - mercY(cut.origin[1])) / k;
  at.set([(x - cut.corner[0]) / cut.size[0], (y - cut.corner[1]) / cut.size[1], s / cut.size[0], s / cut.size[1]]);
  g.uniform4fv(p.u.u_cut_at, at);
}
/** Once after its `useProgram`. */
export function bindCut(g: WebGL2RenderingContext, p: Program) {
  if (!cut || !p.u.u_cut) return;
  g.activeTexture(g.TEXTURE0 + UNIT);
  g.bindTexture(g.TEXTURE_2D_ARRAY, cut.masks);
  g.activeTexture(g.TEXTURE0);
  g.uniform1i(p.u.u_cut, UNIT);
  by.set([cut.share, cut.was, cut.now]);
  g.uniform3fv(p.u.u_cut_by, by);
}
/** Whether something as large as that round a place may be touched by it. */
export function meetsCut(middle: readonly [number, number], reach: number): boolean {
  const c = cutNow();
  if (!c) return false;
  const k = metre(c.origin[1]),
    x = (mercX(middle[0]) - mercX(c.origin[0])) / k,
    y = -(mercY(middle[1]) - mercY(c.origin[1])) / k;
  return (
    x + reach > c.corner[0] &&
    y + reach > c.corner[1] &&
    x - reach < c.corner[0] + c.size[0] &&
    y - reach < c.corner[1] + c.size[1]
  );
}
/** Whether a place is open now, or will be, or was a moment ago. */
export function isCutAt(p: readonly [number, number]): boolean {
  const c = cutNow();
  if (!c) return false;
  const k = metre(c.origin[1]);
  return c.holds((mercX(p[0]) - mercX(c.origin[0])) / k, -(mercY(p[1]) - mercY(c.origin[1])) / k);
}
