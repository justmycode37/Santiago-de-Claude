// Tests for what the tilted map draws in x-ray (src/ghost-geometry.ts): ghost stations (their glass volumes, one
// clean outline a floor, the frosted ground over what lies under it) and tunnels inside the hill. Offline; exit code
// 1 on any failure.
//
//   node tools/test_ghost_geometry.mts
import { readFileSync } from 'node:fs';
import { KIND, densify, floorShapes, overlap, simplifyLine, stationGhost, triangulate, tunnelGhost, veilGrid, type GhostMesh } from '../src/ghost-geometry.ts';

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };

const square = (x: number, y: number, s: number): XY[] => [[x, y], [x + s, y], [x + s, y + s], [x, y + s]];
const lineKinds = (m: GhostMesh) => { const n = new Map<number, number>(); for (let i = 6; i < m.lines.length; i += 7) n.set(m.lines[i], (n.get(m.lines[i]) ?? 0) + 1); return n; };
const fillKinds = (m: GhostMesh) => { const n = new Map<number, number>(); for (let i = 3; i < m.fills.length; i += 4) n.set(m.fills[i], (n.get(m.fills[i]) ?? 0) + 1); return n; };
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
  check(densify([[0, 0], [100, 0]], 25).length === 5, 'a long step is cut into steps of 25 m');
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
  const m = stationGhost(s, { ownShell: true }), lk = lineKinds(m), fk = fillKinds(m);
  const fl = lk.get(KIND.floor) ?? 0;
  check(fl >= 4 && fl <= 6, `the underpass's two pieces are one outline of a few lines, the platform none (${fl})`);
  check((lk.get(KIND.shell) ?? 0) === 8, `the building's top and the canopy's edge, no kiosk (${lk.get(KIND.shell)})`);
  check((fk.get(KIND.wall) ?? 0) === 4 * 6, `four glass walls (${(fk.get(KIND.wall) ?? 0) / 6})`);
  check((fk.get(KIND.roof) ?? 0) === 2 * 6 && (fk.get(KIND.plate) ?? 0) >= 6, 'a roof each for the building and the canopy, a plate for the underpass');
  check(lk.size === 2, 'no stairs, no tracks, no rooms: only outlines');
  check(m.underLines === fl && m.underFills === fk.get(KIND.plate), 'the underpass comes first (drawn under the glass)');
  check(m.veil.length > 0 && m.veil.length % 12 === 0, 'frosted ground over the underpass');
  check((lineKinds(stationGhost(s, { floors: [square(0, 0, 100)] })).get(KIND.shell) ?? 0) === 4, 'a modelled station: a building beside its floors is not its own (the canopy over them is)');
  const flat = stationGhost(station({ slabs: [{ level: 0, z: 0, rings: [square(0, 0, 50)] }] }));
  check(!flat.lines.length && !flat.fills.length && !flat.veil.length, 'a station all at street level, without buildings: nothing');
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

console.log('tunnels');
{
  // a hill 100 m high between x 0 and 1000 (ground at 500 m outside it), a road tunnel through it, cut in two at x 500
  const ground = (p: XY) => 500 + (p[0] > 0 && p[0] < 1000 ? 100 * Math.sin(Math.PI * p[0] / 1000) : 0);
  const { tunnels: m, portals: arches } = tunnelGhost([
    { line: [[0, 0], [500, 0]], kind: KIND.road },
    { line: [[499, 0], [1000, 0]], kind: KIND.road },
  ], { ground });
  let under = true, deepest = 0, ends = 0;
  for (let i = 0; i < m.underLines * 7; i += 7) {
    for (const [x, z] of [[m.lines[i], m.lines[i + 2]], [m.lines[i + 3], m.lines[i + 5]]]) {
      under &&= z <= ground([x, 0]) + 1e-6;
      deepest = Math.max(deepest, ground([x, 0]) - z);
      if (x === 0 || x === 1000) ends = Math.max(ends, Math.abs(z - 500));
    }
  }
  check(m.underLines > 0 && under, 'the tunnel runs under the ground all the way');
  check(ends < 1e-6, 'from portal to portal at their heights');
  check(deepest > 90, `under the top of the hill it is deep inside (${deepest.toFixed(0)} m)`);
  const portals = (lineKinds(arches).get(KIND.portal) ?? 0) / 11;
  check(portals === 2, `an arch at each portal, none where the pieces meet (${portals})`);
  check(m.veil.length > 0, 'frosted ground over it');
  const hidden = tunnelGhost([{ line: [[0, 0], [500, 0]], kind: KIND.rail }], { ground, portalAt: (p) => p[0] < 100 });
  check((lineKinds(hidden.portals).get(KIND.portal) ?? 0) / 11 === 1, 'no arch where the map’s data stops');
  check(!tunnelGhost([{ line: [[0, 0], [30, 0]], kind: KIND.road }], { ground }).portals.lines.length, 'an underpass of 30 m: no arches');
  check(tunnelGhost([{ line: [[0, 0], [500, 0]], kind: KIND.path }], { ground: () => null }).tunnels.lines.length === 0, 'no ground known yet: nothing');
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
    const m = stationGhost(w.STATION3D_SOLID![key], { meshes: model.shellMesh, floors });
    const ms = performance.now() - t, n = m.lines.length / 7, lk = lineKinds(m);
    check(n > 10 && n < 2500, `${key}: ${n} lines (${lk.get(KIND.shell) ?? 0} outside, ${lk.get(KIND.floor) ?? 0} floors), made in ${ms.toFixed(0)} ms`);
    check((lk.get(KIND.shell) ?? 0) > 0, `${key}: has an outside`);
  }
}

console.log(`\n${passed} passed, ${failed} failed`);
if (failed) process.exit(1);
