// The cut through the ground round the place one looks into, after the iPhone's LevelRim.swift: an even wall from the ground of a floor up to the land, and on it a smooth rounded edge that lies a hand's
// breadth over the land. Made anew when finer land has come. Corners are those of mesh.ts.
import { STEP, STRIDE, TONES } from './mesh.ts';
import type { P } from './field.ts';

const RIM = TONES.indexOf('rim'),
  LIP = TONES.indexOf('lip');
/** The edge from the wall outwards: metres from the outline, metres over the land, and how far it is turned up (0: upright, 1.57: flat). */
const EDGE: readonly (readonly [out: number, up: number, turned: number])[] = [
  [-0.15, -0.25, 0],
  [-0.1, -0.02, 0.5],
  [0.05, 0.12, 1.05],
  [0.3, 0.18, 1.57],
  [1.1, 0.18, 1.57],
  [1.4, 0.1, 2.2],
];
/** How far out it goes into the land, and how deep: under it however roughly it is drawn. */
const HEM = { out: 1.75, deep: 0.9, turned: 2.6 },
  /** Metres along it the land is evened over, to either side. */
  EVEN = 7,
  /** How high the cut must be for a wall, and for all of its edge, metres. */
  LEAST = 0.25,
  WHOLE = 1.2,
  ACROSS = EDGE.length + 3;
export interface Ringed {
  id: number;
  top: number;
  rings: readonly { points: readonly P[]; inwards: readonly P[] }[];
}
export interface Rim {
  vertices: ArrayBuffer;
  indices: Uint32Array;
  /** The land along it, to see whether another one makes a difference: x, y, metres over the station's level 0. */
  land: Float32Array;
}
/** Metres over the station's level 0; undefined: nobody knows. */
export type Land = (x: number, y: number) => number | undefined;

export function rimOf(f: Ringed, land: Land): Rim {
  const total = f.rings.reduce((n, r) => n + r.points.length, 0),
    i16 = new Int16Array(total * ACROSS * 8),
    i8 = new Int8Array(i16.buffer),
    indices: number[] = [],
    known: number[] = [];
  const short = (v: number) => Math.max(-32767, Math.min(32767, Math.round(v)));
  let count = 0;
  for (const { points, inwards } of f.rings) {
    const n = points.length,
      at = (i: number, out: number): P => [points[i][0] - inwards[i][0] * out, points[i][1] - inwards[i][1] * out],
      high = (p: P) => land(p[0], p[1]) ?? 0;
    for (let i = 0; i < n; i += 8) ((p) => known.push(p[0], p[1], high(p)))(at(i, 1));
    // (the highest the land is under its edge, then the highest near by, then the mean of those: it lies over the land everywhere, and has no steps)
    const own = points.map((_, i) => Math.max(...[0.1, 1, 1.9].map((o) => high(at(i, o))))),
      k = Math.min(EVEN, (n - 1) >> 1);
    const most = own.map((_, i) => {
      let m = -Infinity;
      for (let d = -k; d <= k; d++) m = Math.max(m, own[(i + d + n) % n]);
      return m;
    });
    const up = most.map((_, i) => {
      let s = 0;
      for (let d = -k; d <= k; d++) s += most[(i + d + n) % n];
      s /= 2 * k + 1;
      // (a place under the street has its edge all round, where the land beside it lies lower too)
      return f.id < 0 ? Math.max(s, f.top + 0.1) : s;
    });
    const foot = f.top - 0.4,
      first = count;
    for (let i = 0; i < n; i++) {
      // (on the street, where the land is as high as the floor, the edge goes into it, softly)
      const t = f.id < 0 ? 1 : Math.min(1, Math.max(0, (up[i] - f.top - LEAST) / (WHOLE - LEAST))),
        sunk = (1 - t * t * (3 - 2 * t)) * 0.9,
        top = Math.max(foot, up[i] - sunk);
      const corner = (out: number, z: number, tone: number, u: number) => {
        const q = at(i, out),
          s = count * 8,
          b = count++ * STRIDE;
        i16[s] = short(q[0] / STEP);
        i16[s + 1] = short(q[1] / STEP);
        i16[s + 2] = short(z / STEP);
        i8[b + 6] = tone;
        i8[b + 8] = Math.round(inwards[i][0] * 127);
        i8[b + 9] = Math.round(inwards[i][1] * 127);
        i16[s + 6] = short(u);
        i16[s + 7] = short((z - f.top) * 32);
      };
      const wall = (top - f.top) * 32;
      corner(EDGE[0][0], foot, RIM, wall);
      corner(EDGE[0][0], Math.max(foot, top + EDGE[0][1]), RIM, wall);
      for (const [out, rise, turned] of EDGE) corner(out, Math.max(foot, top + rise), LIP, turned * 1000);
      corner(HEM.out, Math.min(top, own[i]) - HEM.deep, LIP, HEM.turned * 1000);
    }
    for (let i = 0; i < n; i++) {
      const j = (i + 1) % n;
      if (f.id >= 0 && Math.max(up[i], up[j]) - f.top <= LEAST) continue;
      for (let c = 0; c < ACROSS - 1; c++) {
        if (c === 1) continue;
        const a = first + i * ACROSS + c,
          b = first + j * ACROSS + c;
        indices.push(a, b, b + 1, a, b + 1, a + 1);
      }
    }
  }
  return { vertices: i16.buffer, indices: Uint32Array.from(indices), land: Float32Array.from(known) };
}
/** Whether the land along it is another one now, by more than one sees. */
export function isOff(r: Rim, land: Land): boolean {
  for (let k = 0; k < r.land.length; k += 3) {
    const h = land(r.land[k], r.land[k + 1]);
    if (h !== undefined && Math.abs(h - r.land[k + 2]) > 0.12) return true;
  }
  return false;
}
