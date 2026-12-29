// A ride's line in a tunnel, tilted view: cut finely where it turns pale behind a portal, and split where you are.
import { KIND, MeshBuilder, type LineMesh } from './bridge-decks.ts';
import { TUNNEL_RAMP_M } from './live-lines.ts';
import { clamp } from './geo.ts';
const CUT_M = 8;
/** Points in metres, how deep in the tunnel each is (0 at a portal, 1 from 40 m on), and metres from the start. */
export interface TunnelRun {
  pts: number[][];
  deep: number[];
  at: number[];
}
const smooth = (t: number) => t * t * (3 - 2 * t);
const between = (a: number[], b: number[], t: number) => a.map((v, k) => v + (b[k] - v) * t);
/** `fromPortal`, `toPortal`: a portal was found at that end; elsewhere the line stays as pale as deep in the tunnel. */
export function densifyPortals(xyz: number[][], fromPortal: boolean, toPortal: boolean): TunnelRun {
  const along = [0];
  for (let i = 1; i < xyz.length; i++)
    along.push(along[i - 1] + Math.hypot(xyz[i][0] - xyz[i - 1][0], xyz[i][1] - xyz[i - 1][1]));
  const total = along.at(-1)!,
    cuts: number[] = [];
  for (let d = CUT_M; d <= TUNNEL_RAMP_M && d < total; d += CUT_M) {
    if (fromPortal) cuts.push(d);
    if (toPortal) cuts.push(total - d);
  }
  if (fromPortal && toPortal) cuts.push(total / 2); // (a short tunnel is deepest in its middle)
  cuts.sort((a, b) => a - b);
  const pts = [xyz[0]],
    at = [0];
  let c = 0;
  for (let i = 1; i < xyz.length; i++) {
    const a = along[i - 1],
      b = along[i];
    for (; c < cuts.length && cuts[c] < b - 1e-3; c++)
      if (cuts[c] > at.at(-1)! + 1e-3) pts.push(between(xyz[i - 1], xyz[i], (cuts[c] - a) / (b - a))), at.push(cuts[c]);
    pts.push(xyz[i]);
    at.push(b);
  }
  const deep = at.map((d) =>
    smooth(clamp(Math.min(fromPortal ? d : Infinity, toPortal ? total - d : Infinity) / TUNNEL_RAMP_M, 0, 1)),
  );
  return { pts, deep, at };
}
/** What lies behind you and what is still to come, cut at this share of the way. */
export function splitRun(run: TunnelRun, share: number): [done: TunnelRun | null, rest: TunnelRun | null] {
  if (share <= 0) return [null, run];
  if (share >= 1) return [run, null];
  const { pts, deep, at } = run,
    d = at.at(-1)! * share,
    i = Math.max(
      1,
      at.findIndex((v) => v >= d),
    ),
    t = at[i] > at[i - 1] ? (d - at[i - 1]) / (at[i] - at[i - 1]) : 0,
    p = between(pts[i - 1], pts[i], t),
    k = deep[i - 1] + (deep[i] - deep[i - 1]) * t;
  return [
    { pts: [...pts.slice(0, i), p], deep: [...deep.slice(0, i), k], at: [...at.slice(0, i), d] },
    { pts: [p, ...pts.slice(i)], deep: [k, ...deep.slice(i)], at: [d, ...at.slice(i)] },
  ];
}
/** The run's mesh and, for each of its pieces in the same order, how deep it is at both ends. The casing goes only as far as it is seen. */
export function runMesh({ pts, deep }: TunnelRun, casing: boolean): { mesh: LineMesh; depths: Float32Array } {
  const b = new MeshBuilder(),
    depths: number[] = [];
  const path = (from: number, to: number, kind: typeof KIND.walkCasing | typeof KIND.walkUnder) => {
    b.path(pts.slice(from, to + 1), false, kind);
    for (let j = from; j < to; j++) if (pts[j].some((v, k) => v !== pts[j + 1][k])) depths.push(deep[j], deep[j + 1]); // (as path() leaves out a piece without length)
  };
  const seen = (j: number) => deep[j] < 1 || deep[j + 1] < 1;
  for (let a = 0; casing && a + 1 < pts.length; a++) {
    if (!seen(a)) continue;
    let e = a + 1;
    while (e + 1 < pts.length && seen(e)) e++;
    path(a, e, KIND.walkCasing);
    a = e - 1;
  }
  path(0, pts.length - 1, KIND.walkUnder);
  return { mesh: b.build(), depths: new Float32Array(depths) };
}
