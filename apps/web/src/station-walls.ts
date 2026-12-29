// The walls of a station's floor and the doorways in them: for the 3D view (station3d-solid.ts) and for the levels on the map (app/levels/).
import { SegmentGrid, type XY } from './geom2d.ts';
/** A way through a floor's height band, and how wide the walls open where it passes. */
export type Crossing = [ax: number, ay: number, bx: number, by: number, gap: number];
export const inSegBox = (
  W: SegmentGrid,
  ax: number,
  ay: number,
  bx: number,
  by: number,
  fn: (i: number) => boolean | void,
) => W.inBox(Math.min(ax, bx), Math.min(ay, by), Math.max(ax, bx), Math.max(ay, by), fn);
/** The lines with a gap wherever a crossing passes. */
export function withDoors(lines: XY[][], cross: Crossing[]): XY[][] {
  const grid = new SegmentGrid(8),
    out: XY[][] = [];
  cross.forEach((c) => grid.add(c[0], c[1], c[2], c[3]));
  for (const line of lines)
    for (let s = 0; s + 1 < line.length; s++) {
      const [ax, ay] = line[s],
        [bx, by] = line[s + 1],
        dx = bx - ax,
        dy = by - ay,
        L = Math.hypot(dx, dy);
      if (L < 0.05) continue;
      const cut: [number, number][] = [];
      inSegBox(grid, ax, ay, bx, by, (i) => {
        const [cx0, cy0, cx1, cy1, gap] = cross[i],
          ex = cx1 - cx0,
          ey = cy1 - cy0,
          den = dx * ey - dy * ex,
          el = Math.hypot(ex, ey);
        if (el < 1e-6) return;
        if (Math.abs(den) / (L * el) < 0.17) {
          if (
            Math.min(Math.abs((cx0 - ax) * dy - (cy0 - ay) * dx), Math.abs((cx1 - ax) * dy - (cy1 - ay) * dx)) / L >
            0.4
          )
            return;
          const s0 = ((cx0 - ax) * dx + (cy0 - ay) * dy) / (L * L),
            s1 = ((cx1 - ax) * dx + (cy1 - ay) * dy) / (L * L);
          if (Math.max(s0, s1) >= -0.02 && Math.min(s0, s1) <= 1.02)
            cut.push([Math.min(s0, s1) - 0.5 / L, Math.max(s0, s1) + 0.5 / L]);
          return;
        }
        const t = ((cx0 - ax) * ey - (cy0 - ay) * ex) / den,
          u = ((cx0 - ax) * dy - (cy0 - ay) * dx) / den;
        if (t < -0.5 / L || t > 1 + 0.5 / L || u < -0.05 || u > 1.05) return;
        const half = Math.min(gap / 2 / Math.max(Math.abs(den) / (L * el), 0.35), 4) / L;
        cut.push([t - half, t + half]);
      });
      cut.sort((p, q) => p[0] - q[0]);
      const openGaps: [number, number][] = [];
      for (const c of cut) {
        const last = openGaps.at(-1);
        if (last && c[0] - last[1] < 1.2 / L) last[1] = Math.max(last[1], c[1]);
        else openGaps.push([c[0], c[1]]);
      }
      let t0 = 0,
        cutBefore = s === 0;
      const piece = (u0: number, u1: number, cutAfter: boolean) => {
        if (u1 - u0 > 0.02 / L && !((u1 - u0) * L < 1.0 && cutBefore && cutAfter && openGaps.length))
          out.push([
            [ax + dx * u0, ay + dy * u0],
            [ax + dx * u1, ay + dy * u1],
          ]);
      };
      for (const [c0, c1] of openGaps) {
        if (t0 >= 1) break;
        if (c0 > t0) piece(t0, Math.min(c0, 1), true);
        [t0, cutBefore] = [Math.max(t0, c1), true];
      }
      if (t0 < 1) piece(t0, 1, s + 2 === line.length);
    }
  return out.filter((l) => Math.hypot(l[1][0] - l[0][0], l[1][1] - l[0][1]) > 0.05);
}
