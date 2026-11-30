// Tests for the ghost stations of the tilted map (src/station-ghost-geometry.ts): which lines a station gets, the
// glass over its floors under ground, and the helpers. Offline; exit code 1 on any failure.
//
//   node tools/test_station_ghost.mts
import { readFileSync } from 'node:fs';
import { GHOST, clipLine, ghostGeometry, overlap, simplifyLine, veilGrid } from '../src/station-ghost-geometry.ts';

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };

const square = (x: number, y: number, s: number): XY[] => [[x, y], [x + s, y], [x + s, y + s], [x, y + s]];
const kinds = (seg: Float32Array) => { const n = new Map<number, number>(); for (let i = 6; i < seg.length; i += 7) n.set(seg[i], (n.get(seg[i]) ?? 0) + 1); return n; };
const station = (over: Partial<StationSolid> = {}): StationSolid => ({
  key: 'test', name: 'Test', origin: [7.44, 46.95], built: '2026-11-30', attribution: [], levels: [],
  slabs: [], walls: [], rooms: [], pins: [], connectors: [], tracks: [], labels: [], shell: [], ...over,
});

console.log('helpers');
{
  check(simplifyLine([[0, 0], [5, 0.1], [10, 0]]).length === 2, 'a wobble under half a metre is straightened');
  check(simplifyLine([[0, 0], [5, 3], [10, 0]]).length === 3, 'a real bend is kept');
  const parts = clipLine([[-10, 5], [20, 5], [20, 30], [5, 30], [5, 8]], [0, 0, 10, 10]);
  check(parts.length === 2, `a line in, out and back in is two pieces (${parts.length})`);
  check(parts[0][0][0] === 0 && parts[0][1][0] === 10, 'the first piece is cut at the box');
  check(overlap(square(0, 0, 10), [square(0, 0, 10)]) === 1, 'a building on the floor overlaps it fully');
  check(overlap(square(100, 0, 10), [square(0, 0, 10)]) === 0, 'a building beside it not at all');
}

console.log('a small station');
{
  const s = station({
    slabs: [
      { level: 0, z: 0, rings: [square(0, 0, 100)] },     // platform: the map has it
      { level: -1, z: -4, rings: [square(40, 0, 10)] },  // underpass
    ],
    shell: [
      { kind: 'building', ring: square(0, -30, 20), base: 0, top: 10, name: 'Station building' },
      { kind: 'building', ring: square(200, 0, 20), base: 0, top: 10, name: 'Neighbour' },
    ],
    connectors: [
      { kind: 'stairs', pts: [[45, 1, -4], [45, 8, 0]], width: 2, levels: [-1, 0] },
      { kind: 'ramp', pts: [[10, 1, 0], [10, 8, 0]], width: 2, levels: [0, 0] },
      { kind: 'elevator', xy: [48, 5], zs: [-4, 0] },
    ],
    tracks: [
      { z: -1.1, line: [[0, 5], [100, 5]] },               // at street level: left out
      { z: -6, line: [[45, -500], [45, 500]] },            // under ground: only near the station
    ],
  });
  const own = ghostGeometry(s, { ownShell: true }), k = kinds(own.segments);
  check((k.get(GHOST.floor) ?? 0) === 4, `only the underpass's outline, not the platform's (${k.get(GHOST.floor)})`);
  check((k.get(GHOST.link) ?? 0) === 2, `the stairs and the lift, not the ramp at street level (${k.get(GHOST.link)})`);
  // a rail layout: every building is the station's; a box is its top ring (4) and its corners (4)
  check((k.get(GHOST.exterior) ?? 0) === 16, `both buildings as boxes when the shell is the station's own (${k.get(GHOST.exterior)})`);
  let far = 0;
  for (let i = 0; i < own.segments.length; i += 7) if (own.segments[i + 6] === GHOST.track) far = Math.max(far, Math.abs(own.segments[i + 1]), Math.abs(own.segments[i + 4]));
  check(far > 0 && far <= 60, `the tunnel is drawn only near the floors under ground (${far} m)`);
  check(own.bottom === -6 && own.top === 10, `its heights: ${own.bottom} to ${own.top}`);
  check(own.veil.length > 0 && own.veil.length % 9 === 0, 'glass over the underpass, as whole triangles');
  const shared = ghostGeometry(s);
  check((kinds(shared.segments).get(GHOST.exterior) ?? 0) === 0, 'a modelled station keeps no building that does not stand on its floors');
  check((kinds(ghostGeometry(s, { floors: [square(0, 0, 100)] }).segments).get(GHOST.exterior) ?? 0) === 0,
    'a building beside the platforms (on a square) is not the station’s');
  const flat = ghostGeometry(station({ slabs: [{ level: 0, z: 0, rings: [square(0, 0, 50)] }] }));
  check(flat.veil.length === 0 && flat.segments.length === 0, 'a station all at street level: no glass, no lines');
}

console.log('the glass');
{
  const v = veilGrid([square(0, 0, 40)]);
  let inside = 0, outside = 0, minX = Infinity, maxX = -Infinity;
  for (let i = 0; i < v.length; i += 3) {
    const [x, y, a] = [v[i], v[i + 1], v[i + 2]];
    minX = Math.min(minX, x); maxX = Math.max(maxX, x);
    if (x < -8 || x > 48) outside = Math.max(outside, a);
  }
  // the triangle over the floor's middle is full at all three corners
  for (let i = 0; i < v.length; i += 9) {
    const xs = [v[i], v[i + 3], v[i + 6]], ys = [v[i + 1], v[i + 4], v[i + 7]];
    if (Math.min(...xs) <= 20 && Math.max(...xs) >= 20 && Math.min(...ys) <= 20 && Math.max(...ys) >= 20) inside = Math.max(inside, Math.min(v[i + 2], v[i + 5], v[i + 8]));
  }
  check(inside === 1, 'full over the floor');
  check(outside < 0.2, `faint 8 m out (${outside.toFixed(2)})`);
  check(minX > -20 && maxX < 60, `it fades out close round the floor (${minX.toFixed(0)}…${maxX.toFixed(0)} m)`);
  check(veilGrid([]).length === 0, 'no floors under ground: no glass');
}

console.log('the modelled stations');
{
  const w = globalThis as unknown as { STATION3D_SOLID?: Record<string, StationSolid>; STATION3D?: Record<string, StationModel>; window: unknown };
  w.window = globalThis;
  for (const key of ['bern', 'zurich', 'bruennen']) {
    new Function(readFileSync(`stations3d/${key}.solid.js`, 'utf8'))();
    new Function(readFileSync(`stations3d/${key}.js`, 'utf8'))();
    const model = w.STATION3D![key];
    const floors = model.areas.filter((a) => a.level >= 0 && (a.kind === 'platform' || a.kind === 'floor')).map((a) => a.ring);
    const g = ghostGeometry(w.STATION3D_SOLID![key], { meshes: model.shellMesh, floors });
    const n = g.segments.length / 7, k = kinds(g.segments);
    check(n > 20 && n < 6000, `${key}: ${n} lines (enough to see, few enough to draw)`);
    check((k.get(GHOST.exterior) ?? 0) + (k.get(GHOST.canopy) ?? 0) > 0, `${key}: has an outside`);
    let order = true;
    for (let i = 0; i < n; i++) order &&= (Math.min(g.segments[i * 7 + 2], g.segments[i * 7 + 5]) < -1.5) === (i < g.under);
    check(order, `${key}: the ${g.under} lines under ground come first (drawn under the glass)`);
    check(g.veil.length < 9 * 40000, `${key}: glass of ${g.veil.length / 9} triangles`);
  }
}

console.log(`\n${passed} passed, ${failed} failed`);
if (failed) process.exit(1);
