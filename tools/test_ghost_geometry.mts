// Tests for what the tilted map draws of train stations (src/ghost-geometry.ts): their glass volumes with outline,
// corners and lit faces, one clean outline a floor, the frosted ground over what lies under it; and where road
// tunnels begin and end. Offline; exit code 1 on any failure.
//
//   node tools/test_ghost_geometry.mts
import { readFileSync } from 'node:fs';
import { KIND, LINE_ORDER, floorShapes, sloped, stairTreads, smoothRing, stationExtras, overlap, simplifyLine, stationGhost, triangulate, tunnelPortals, veilGrid, type GhostMesh } from '../src/ghost-geometry.ts';

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };

const square = (x: number, y: number, s: number): XY[] => [[x, y], [x + s, y], [x + s, y + s], [x, y + s]];
const lineKinds = (m: GhostMesh) => { const n = new Map<number, number>(); for (let i = 12; i < m.lines.length; i += 13) n.set(m.lines[i], (n.get(m.lines[i]) ?? 0) + 1); return n; };
const fillKinds = (m: GhostMesh) => { const n = new Map<number, number>(); for (let i = 3; i < m.fills.length; i += 5) n.set(m.fills[i], (n.get(m.fills[i]) ?? 0) + 1); return n; };
const station = (over: Partial<StationSolid> = {}): StationSolid => ({
  key: 'test', name: 'Test', origin: [7.44, 46.95], built: '2026-11-30', attribution: [], levels: [],
  slabs: [], walls: [], rooms: [], pins: [], connectors: [], tracks: [], labels: [], shell: [], ...over,
});
const triArea = (t: [XY, XY, XY]) => Math.abs((t[1][0] - t[0][0]) * (t[2][1] - t[0][1]) - (t[1][1] - t[0][1]) * (t[2][0] - t[0][0])) / 2;

console.log('helpers');
{
  check(simplifyLine([[0, 0], [5, 0.1], [10, 0]], 0.5).length === 2, 'a wobble is straightened');
  check(overlap(square(0, 0, 10), [square(0, 0, 10)]) === 1 && overlap(square(100, 0, 10), [square(0, 0, 10)]) === 0, 'overlap: on the floor, beside it');
  const L: XY[] = [[0, 0], [20, 0], [20, 10], [10, 10], [10, 20], [0, 20]]; // an L of 300 m²
  const tris = triangulate(L), sum = tris.reduce((a, t) => a + triArea(t), 0);
  check(tris.length === 4 && Math.abs(sum - 300) < 1e-6, `an L-shaped roof in ${tris.length} triangles, ${sum} m²`);
  check(Math.abs(triangulate([...L].reverse()).reduce((a, t) => a + triArea(t), 0) - 300) < 1e-6, 'either winding');
}

console.log('smooth outlines');
{
  const box = smoothRing(square(0, 0, 20));
  check(box.length === 4, `a rectangle keeps its four crisp corners (${box.length} points)`);
  const octagon: XY[] = [...Array(8)].map((_, i) => [30 * Math.cos(i * Math.PI / 4), 30 * Math.sin(i * Math.PI / 4)]);
  const round = smoothRing(octagon);
  let worst = 0;
  for (let i = 0; i < round.length; i++) {
    const [a, b, c] = [round[(i + round.length - 1) % round.length], round[i], round[(i + 1) % round.length]];
    const d = Math.atan2(c[1] - b[1], c[0] - b[0]) - Math.atan2(b[1] - a[1], b[0] - a[0]);
    worst = Math.max(worst, Math.abs(Math.atan2(Math.sin(d), Math.cos(d))));
  }
  check(worst < 10 * Math.PI / 180, `gentle bends become a curve: it turns at most ${(worst * 180 / Math.PI).toFixed(1)}° at a point`);
  // a building's outline is one joined path: each piece's next point is the following piece's far end
  const m = stationGhost(station({ shell: [{ kind: 'building', ring: octagon, base: 0, top: 10 }] }), { ownShell: true }).mesh;
  let joined = true;
  for (let i = 0; i + 13 < m.lines.length; i += 13) {
    if (m.lines[i + 12] !== KIND.shell || m.lines[i + 25] !== KIND.shell || m.lines[i + 5] !== m.lines[i + 18]) continue;
    joined &&= m.lines[i + 9] === m.lines[i + 19] && m.lines[i + 10] === m.lines[i + 20];
  }
  check(joined, 'its pieces know their neighbours, so they join without a seam');
}

console.log('a floor as one shape');
{
  // two pieces 1 m apart, a third 20 m away
  const shapes = floorShapes([square(0, 0, 20), square(21, 0, 20), square(70, 0, 20)]);
  const outer = shapes.filter((s) => !s.hole);
  check(outer.length === 2, `pieces a metre apart are one shape, one far off its own (${outer.length})`);
  const big = outer.reduce((a, s) => Math.max(a, s.ring.length), 0);
  check(big <= 12, `its outline is a few clean points (${big})`);
  const ring = floorShapes([[[0, 0], [60, 0], [60, 60], [0, 60]], square(20, 20, 20)]);
  check(ring.length >= 1, 'a floor round a well');
  check(floorShapes([square(0, 0, 4)]).length === 0, 'a scrap smaller than 40 m² is left out');
}

console.log('a small station');
{
  const s = station({
    slabs: [
      { level: 0, z: 0, rings: [square(0, 0, 100)] },     // platform: the map has it
      { level: -1, z: -4, rings: [square(40, 0, 10), square(40, 10.5, 10)] },  // underpass in two pieces
    ],
    shell: [
      { kind: 'building', ring: square(0, -30, 20), base: 0, top: 10, name: 'Station building' },
      { kind: 'roof', ring: square(0, 20, 30), base: 4, top: 4.4, name: '' },
      { kind: 'building', ring: square(0, -60, 5), base: 0, top: 3, name: 'Kiosk' },
    ],
    connectors: [{ kind: 'stairs', pts: [[45, 1, -4], [45, 8, 0]], width: 2, levels: [-1, 0] }],
    tracks: [{ z: -6, line: [[45, -500], [45, 500]] }],
  });
  const m = stationGhost(s, { ownShell: true }).mesh, lk = lineKinds(m), fk = fillKinds(m);
  const fl = lk.get(KIND.floor) ?? 0;
  check(fl >= 4 && fl <= 6, `the underpass's two pieces are one outline of a few lines, the platform none (${fl})`);
  check((lk.get(KIND.shell) ?? 0) === 12, `the building's top and foot, the canopy's edge, no kiosk (${lk.get(KIND.shell)})`);
  check((lk.get(KIND.ridge) ?? 0) === 4, `the building's four corners (${lk.get(KIND.ridge)})`);
  check((fk.get(KIND.wall) ?? 0) === 4 * 6, `four glass walls (${(fk.get(KIND.wall) ?? 0) / 6})`);
  const light = new Set<number>();
  for (let i = 0; i < m.fills.length; i += 5) if (m.fills[i + 3] === KIND.wall) light.add(Math.round(m.fills[i + 4] * 100));
  check(light.size >= 2, 'walls facing different ways catch different light');
  check((fk.get(KIND.roof) ?? 0) === 2 * 6 && (fk.get(KIND.plate) ?? 0) >= 6, 'a roof each for the building and the canopy, a plate for the underpass');
  check((lk.get(KIND.link) ?? 0) === 1 && lk.size === 4, 'the stairs down as one line; no tracks');
  check(m.underLines === fl + 1 && m.underFills === fk.get(KIND.plate), 'the underpass and its stairs come first (drawn under the glass)');
  check(m.veil.length > 0 && m.veil.length % 12 === 0, 'frosted ground over the underpass');
  check((lineKinds(stationGhost(s, { floors: [square(0, 0, 100)] }).mesh).get(KIND.shell) ?? 0) === 4, 'a modelled station: a building beside its floors is not its own (the canopy over them is)');
  // a gabled roof, as a real roof mesh: two slopes meeting along a ridge 10 m up
  const gable = { kind: 'roof' as const, positions: [0, 0, 6, 20, 0, 6, 20, 5, 10, 0, 5, 10, 20, 10, 6, 0, 10, 6], indices: [0, 1, 2, 0, 2, 3, 3, 2, 4, 3, 4, 5] };
  const roofed = lineKinds(stationGhost(station(), { meshes: [gable] }).mesh);
  check((roofed.get(KIND.ridge) ?? 0) === 1, `a real roof's ridge (${roofed.get(KIND.ridge)})`);
  check((roofed.get(KIND.shell) ?? 0) >= 4, 'and its outline round it');
  // a flat roof 10 m up in two pieces that are not joined: one large triangle against two small ones along its long side
  const split = { kind: 'building' as const, positions: [0, 0, 10, 20, 0, 10, 20, 20, 10, 0, 20, 10, 10, 10, 10],
    indices: [0, 1, 2, 0, 2, 3, 0, 4, 1] };
  const flatRoof = stationGhost(station(), { meshes: [split] }).mesh;
  let diagonal = false;
  for (let i = 0; i < flatRoof.lines.length; i += 13) {
    const [ax, ay, bx, by] = [flatRoof.lines[i + 3], flatRoof.lines[i + 4], flatRoof.lines[i + 6], flatRoof.lines[i + 7]];
    if (Math.abs(ax - ay) < 1e-6 && Math.abs(bx - by) < 1e-6 && ax !== bx) diagonal = true;
  }
  check(!diagonal, 'a seam across a flat roof (its pieces not joined) is not an edge');
  const flat = stationGhost(station({ slabs: [{ level: 0, z: 0, rings: [square(0, 0, 50)] }] })).mesh;
  check(!flat.lines.length && !flat.fills.length && !flat.veil.length, 'a station all at street level, without buildings: nothing');
}

console.log('inside, and real roofs over the rest');
{
  const s = station({
    levels: [{ id: -1, z: -4, name: '' }, { id: 0, z: 0, name: '' }],
    rooms: [{ level: -1, z: -4, ring: square(0, 0, 6), name: 'Kiosk', kind: 'shop', height: 3 }, { level: -1, z: -4, ring: square(20, 0, 2), name: '', kind: 'room', height: 3 }],
    walls: [{ level: -1, z: -4, line: [[0, 10], [30, 10]], kind: 'wall' }],
    connectors: [{ kind: 'elevator', xy: [5, 5], zs: [-4, 0] }],
    av: { walls: [], fills: [], canopies: [], pillars: [{ level: 0, ring: square(50, 50, 0.6), top: 8 }, { level: 0, ring: square(60, 50, 0.6) }] },
    shell: [{ kind: 'building', ring: square(0, 0, 20), base: 0, top: 10, name: 'Hall' }],
  });
  const lk = lineKinds(stationGhost(s, { ownShell: true }).mesh);
  check((lk.get(KIND.room) ?? 0) === 4 + 1, `the kiosk's outline and the wall, not a room of 4 m² (${lk.get(KIND.room)})`);
  check((lk.get(KIND.link) ?? 0) === 1, 'the lift as a line between its floors');
  check((lk.get(KIND.column) ?? 0) === 2, 'a line for each column');
  const roof = { kind: 'building' as const, positions: [0, 0, 12, 20, 0, 12, 20, 20, 12, 0, 20, 12], indices: [0, 1, 2, 0, 2, 3] };
  const both = lineKinds(stationGhost(s, { ownShell: true, meshes: [roof] }).mesh);
  check((both.get(KIND.ridge) ?? 0) === 0, 'under a real roof, the box of the same building is not drawn as well');
}

console.log('the base map’s buildings over a station');
{
  const platforms = [square(0, 0, 100)];
  const m = stationExtras([
    { ring: [[10, 10], [50, 10], [50, 60], [10, 60]], base: 0, top: 18, roof: false }, // a hall, cut in two by the map's tiles
    { ring: [[50, 10], [90, 10], [90, 60], [50, 60]], base: 0, top: 18, roof: false },
    { ring: [[10, 70], [90, 70], [90, 90], [10, 90]], base: 0, top: 6, roof: true },   // a platform roof
    { ring: square(200, 0, 30), base: 0, top: 20, roof: false },                         // a house across the street
    { ring: square(0, -40, 30), base: 0, top: 12, roof: false },                         // beside the platforms
  ], platforms, [square(-5, 65, 10)]);
  const lk = lineKinds(m), fk = fillKinds(m);
  const shells = lk.get(KIND.shell) ?? 0;
  check(shells === 12 && (lk.get(KIND.ridge) ?? 0) === 4, `the hall as one volume with its four corners (top and foot), the roof's edge, nothing else (${shells} lines)`);
  check((fk.get(KIND.wall) ?? 0) === 4 * 6, 'four walls: none where the tiles cut the hall');
  check(stationExtras([{ ring: [[10, 10], [90, 10], [90, 60], [10, 60]], base: 0, top: 18, roof: false }], platforms, [[[0, 0], [100, 0], [100, 70], [0, 70]]]).lines.length === 0, 'not where the station’s data has a building already');
}

console.log('the frosted ground');
{
  const v = veilGrid([square(0, 0, 40)]);
  let inside = 0, outside = 0, minX = Infinity, maxX = -Infinity;
  for (let i = 0; i < v.length; i += 4) {
    const [x, , , a] = [v[i], v[i + 1], v[i + 2], v[i + 3]];
    minX = Math.min(minX, x); maxX = Math.max(maxX, x);
    if (x < -8 || x > 48) outside = Math.max(outside, a);
  }
  for (let i = 0; i < v.length; i += 12) {
    const xs = [v[i], v[i + 4], v[i + 8]], ys = [v[i + 1], v[i + 5], v[i + 9]];
    if (Math.min(...xs) <= 20 && Math.max(...xs) >= 20 && Math.min(...ys) <= 20 && Math.max(...ys) >= 20) inside = Math.max(inside, Math.min(v[i + 3], v[i + 7], v[i + 11]));
  }
  check(inside === 1, 'full over the floor');
  check(outside < 0.2, `faint 8 m out (${outside.toFixed(2)})`);
  check(minX > -20 && maxX < 60, 'gone close round it');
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

console.log('drawing ranges');
{
  const m = stationGhost(station({
    slabs: [{ level: -1, z: -4, rings: [square(0, 0, 30)] }],
    shell: [{ kind: 'building', ring: square(0, -40, 20), base: 0, top: 10, name: '' }],
    rooms: [{ level: -1, z: -4, ring: square(2, 2, 6), name: 'Kiosk', kind: 'shop', height: 3 }],
  }), { ownShell: true }).mesh;
  const K = LINE_ORDER.length, total = m.lines.length / 13;
  const ok = [0, 1].every((part) => {
    const n = part ? total - m.underLines : m.underLines, at = m.lineStarts.slice(part * K, part * K + K);
    return at[0] === 0 && at.every((v, i) => !i || v >= at[i - 1]) && at[K - 1] <= n;
  });
  check(ok, 'each part’s kinds start in order, so a kind that does not show is skipped by drawing from the next on');
  let kindsOk = true;
  for (let i = 0; i < m.underLines; i++) {
    const kind = m.lines[i * 13 + 12], k = LINE_ORDER.indexOf(kind as never);
    kindsOk &&= i >= m.lineStarts[k] && (k === K - 1 || i < m.lineStarts[k + 1]);
  }
  check(kindsOk, 'every line lies in its kind’s range');
  const [x0, y0, z0, x1, y1, z1] = m.box;
  check(x0 <= 0 && y0 <= -40 && z0 <= -4 && x1 >= 30 && y1 >= 30 && z1 >= 10, `its box holds all of it (${m.box.map((v) => v.toFixed(0)).join(', ')})`);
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
    const t = performance.now();
    const m = stationGhost(w.STATION3D_SOLID![key], { meshes: model.shellMesh, floors }).mesh;
    const ms = performance.now() - t, n = m.lines.length / 13, lk = lineKinds(m);
    check(n > 10 && n < 6000, `${key}: ${n} pieces of line (${lk.get(KIND.shell) ?? 0} outline, ${lk.get(KIND.ridge) ?? 0} corners and ridges, ${lk.get(KIND.floor) ?? 0} floors), made in ${ms.toFixed(0)} ms`);
    check((lk.get(KIND.shell) ?? 0) > 0, `${key}: has an outside`);
  }
}

console.log(`\n${passed} passed, ${failed} failed`);
if (failed) process.exit(1);
