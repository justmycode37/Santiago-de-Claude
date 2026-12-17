// Tests for what the tilted map's x-ray layer draws (src/xray-geometry.ts): the journey's lines, each path joined
// without a seam and kept in drawing order; where road tunnels begin and end; and the walk's stairs. Offline; exit
// code 1 on any failure.
//
//   node tools/test_xray_geometry.mts
import { KIND, LINE_ORDER, MeshBuilder, sloped, stairTreads, tunnelPortals } from '../src/xray-geometry.ts';

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };

console.log('lines');
{
  const b = new MeshBuilder();
  b.path([[0, 0, 0], [10, 0, 0], [10, 10, -4]], false, KIND.walkArrow);
  b.path([[0, 0, 0], [10, 0, 0], [10, 10, -4], [0, 10, -4]], false, KIND.walk);
  b.path([[0, 0, 0], [10, 0, 0], [10, 10, -4], [0, 10, -4]], false, KIND.walkCasing);
  b.path([[5, 5, 2], [5, 5, 2]], false, KIND.walkTread); // (one point twice: nothing)
  const m = b.build(), n = m.lines.length / 13, kinds = [...Array(n)].map((_, i) => m.lines[i * 13 + 12]);
  check(n === 8, `a line a piece, none for a piece of no length (${n})`);
  check(kinds.every((k, i) => !i || LINE_ORDER.indexOf(k as never) >= LINE_ORDER.indexOf(kinds[i - 1] as never)),
    `kept in drawing order, the edge under the walk, the arrows over it (${kinds.join(', ')})`);
  // a path is one joined line: each piece's point after it is the following piece's far end
  let joined = true;
  for (let i = 0; i + 1 < n; i++) {
    if (m.lines[i * 13 + 12] !== m.lines[(i + 1) * 13 + 12] || m.lines[i * 13 + 6] !== m.lines[(i + 1) * 13 + 3] || m.lines[i * 13 + 7] !== m.lines[(i + 1) * 13 + 4]) continue;
    joined &&= m.lines[i * 13 + 9] === m.lines[(i + 1) * 13 + 6] && m.lines[i * 13 + 10] === m.lines[(i + 1) * 13 + 7];
  }
  check(joined, 'its pieces know their neighbours, so they join without a seam');
  check(m.lines[0] === m.lines[3] && m.lines[1] === m.lines[4] && m.lines[2] === m.lines[5], 'a path’s first piece has itself before it');
  check(m.box.join() === '0,0,-4,10,10,0', `its box holds all of it (${m.box.join(', ')})`);
  check(new MeshBuilder().build().lines.length === 0, 'nothing: no lines');
}

console.log('road tunnels');
{
  // a tunnel cut in two by the map's tiles, an underpass of 30 m, and one that runs out of the view
  const p = tunnelPortals([[[0, 0], [500, 0]], [[499, 0], [1000, 0]], [[0, 100], [30, 100]], [[0, 300], [400, 300]]], (q) => !(q[1] === 300 && q[0] > 300));
  const has = (x: number, y: number) => p.some((q) => Math.hypot(q[0] - x, q[1] - y) < 1e-6);
  check(has(0, 0) && has(1000, 0), 'both ends of the tunnel');
  check(!p.some((q) => q[0] > 400 && q[0] < 600 && q[1] === 0), 'not where its pieces meet');
  check(!p.some((q) => q[1] === 100), 'no icons for an underpass of 30 m');
  check(tunnelPortals([[[0, 0], [120, 0]]], undefined, 150).length === 0 && tunnelPortals([[[0, 0], [200, 0]]], undefined, 150).length === 2, 'a minor road: only a tunnel of 150 m or more');
  check(has(0, 300) && p.length === 3, `where the map's data stops it is only cut (${p.length})`);
}

console.log('the walk’s stairs');
{
  // along x, 0 to 40 m; at 20 m it goes 5 m down (the engine gives one point on each level, a metre apart)
  const pts = sloped([[0, 0], [19.5, 0], [20.5, 0], [40, 0]], [0, 0, -5, -5]);
  const at = (x: number) => { for (let i = 1; i < pts.length; i++) if (pts[i][0] >= x) { const f = (x - pts[i - 1][0]) / ((pts[i][0] - pts[i - 1][0]) || 1); return pts[i - 1][2] + (pts[i][2] - pts[i - 1][2]) * f; } return pts[pts.length - 1][2]; };
  check(Math.abs(at(20) + 2.5) < 1e-6, `one straight slope: half way down in its middle (${at(20).toFixed(2)} m)`);
  check(at(15.8) === 0 && at(24.2) === -5, 'no longer than needed: 8.25 m for 5 m (17 cm on 28 cm), level before and after');
  const grades = pts.slice(1).map((p, i) => (p[2] - pts[i][2]) / Math.hypot(p[0] - pts[i][0], p[1] - pts[i][1])).filter((g) => g);
  check(grades.every((g) => Math.abs(g - grades[0]) < 1e-9), `one clean slope at one gradient, no zig-zag (${grades.map((g) => g.toFixed(2)).join(', ')})`);
  const treads = stairTreads(pts);
  check(treads.length === 6 && treads.every((t, i) => !i || t[2] < treads[i - 1][2]), `its steps drawn across it: 7 steps, 6 edges between (${treads.length})`);
  check(treads.every((t) => Math.abs(t[3] - 1) < 1e-9 && Math.abs(t[4]) < 1e-9), 'each knows the way the walk goes there');
  const lift = sloped([[0, 0], [10, 0], [10, 0], [20, 0]], [0, 0, -8, -8], (i) => i === 2);
  const drop = lift.filter((p, i) => i && p[0] === lift[i - 1][0] && p[1] === lift[i - 1][1] && p[2] !== lift[i - 1][2]);
  check(drop.length === 1 && drop[0][2] === -8 && stairTreads(lift).length === 0, 'a lift: one straight drop, no steps');
  // stairs at the very end of the walk, its two points nearly at one spot: the slope comes before it, not past it
  const end = sloped([[0, 0], [40, 0], [40.02, 0]], [-4, -4, 0]);
  const foot = end.find((p, i) => i && p[2] === -4 && end[i + 1] && end[i + 1][2] > -4)!;
  check(end[end.length - 1][2] === 0 && Math.abs(foot[0] - (40.02 - 6.6)) < 0.01, `stairs at the end: the slope ends there (from ${foot[0].toFixed(2)} m)`);
}

console.log(`\n${passed} passed, ${failed} failed`);
if (failed) process.exit(1);
