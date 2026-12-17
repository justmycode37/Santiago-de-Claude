// Tests for src/building-tiles.ts (the buildings in 3D: where swisstopo's cells are, which a view draws, a b3dm and its
// glTF read, the transforms into a cell's own frame, and what the map draws of a cell).
//
//   node tools/test_building_tiles.mts
//
// tools/fixtures/swissbuildings3d-sb3_0-11-1320-1630.b3dm is a real cell of swissBUILDINGS3D 3.0 (© swisstopo, open
// data), 10 kB: three buildings in Zürich-Höngg, one of them an open roof without a ground height. Its Draco meshes are
// decoded with the draco3d package, as the page's worker does.
import fs from 'node:fs';
import { createRequire } from 'node:module';
import {
  BUILDINGS_BASE, EmptyCells, FOOT, FOOT_POINTS, PART_BUILDINGS, behindEye, buildingKey, boxDistance, cell, cellAt, cellsAround, cellsUnder, datasetOf, datasetTilesets, dracoPrimitives,
  enuFrame, footGround, mercatorLngLat, mercatorMetres, nodeMatrix, parseB3dm, pickCells, tileBytes, tileMesh, toEcef, type B3dm, type Dataset, type DecodedMesh, type DracoPrimitive,
} from '../src/building-tiles.ts';
import { distM, offset, type LngLat } from '../src/geo.ts';

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };
const near = (a: number, b: number, tol: number) => Math.abs(a - b) <= tol;

// swissBUILDINGS3D 3.0 as swisstopo published it in November 2026: its root tileset (the part read), and the region of
// sb3_0 (its own tileset.json)
const ROOT = { asset: { version: '1.1' }, root: { boundingVolume: {}, children: [
  { content: { uri: '20261116/sb2_0/tileset.json' } }, { content: { uri: '20261116/sb3_0/tileset.json' } }, { content: { uri: 'elsewhere/sb9_9/tileset.json' } }, {},
] } };
const SB3 = { root: { boundingVolume: { region: [0.1124855278350822, 0.7996693598163742, 0.1688218613180878, 0.8342953819889662, 186.5, 3705.0] } } };
// and of sb2_0, the older model, whose region overlaps sb3_0's (Lausanne and Bern lie in both)
const SB2 = { root: { boundingVolume: { region: [0.1040118274090453, 0.8005554534866727, 0.1831240027021035, 0.8241716096914917, 277.6, 4563.2] } } };

console.log('Datasets');
const found = datasetTilesets(ROOT);
check(found.length === 3 && found[1].name === 'sb3_0' && found[1].url === BUILDINGS_BASE + '20261116/sb3_0/tileset.json', 'the root names its datasets, with their addresses');
const ds = datasetOf('sb3_0', found[1].url, SB3)!;
check(!!ds && ds.level === 11 && ds.base === BUILDINGS_BASE + '20261116/sb3_0/', 'sb3_0: leaves at level 11, in the folder of its release');
check(datasetOf('sb9_9', found[2].url, SB3) === null, 'a dataset whose leaves’ level is not known is left out');
check(datasetOf('sb3_0', found[1].url, { root: {} }) === null, 'a dataset without a region is left out');

console.log('Cells');
// Zürich HB: the leaf swisstopo's own tilesets list for it is 11/1329/1610 (read once from tileset17.json)
const hb: LngLat = [8.5402, 47.3782];
const at = cellAt(ds, ...hb);
check(at?.[0] === 1329 && at?.[1] === 1610, `Zürich HB lies in cell 1329/1610 (${at})`);
const c = cell(ds, 1329, 1610);
check(c.url === BUILDINGS_BASE + '20261116/sb3_0/11/1329/1610.b3dm' && c.key === 'sb3_0/1329/1610', 'its address and its name');
check(c.west <= hb[0] && hb[0] < c.east && c.south <= hb[1] && hb[1] < c.north, 'its box holds the point');
// as swisstopo's tileset gives that leaf's region (degrees)
check(near(c.west, 8.539571, 1e-6) && near(c.south, 47.377308, 1e-6) && near(c.east, 8.541147, 1e-6) && near(c.north, 47.378277, 1e-6), 'its box is the region the tileset gives the leaf');
check(near(c.size, 119, 1.5), `about 120 m across (${c.size.toFixed(1)} m)`);
check(cellAt(ds, 5.9, 46) === null && cellAt(ds, 8.5, 48.5) === null, 'outside the region: no cell');
const around = cellsAround([ds], hb, 300);
check(around.some((x) => x.key === c.key), 'the cells round a point include its own');
check(around.every((x) => boxDistance(x, hb) <= 300), 'and only those whose box comes within the radius');
check(around.length > 25 && around.length < 40, `π × 300² m over 120 × 108 m cells, and those at the edge: about 32 (${around.length})`);
check(new Set(around.map((x) => x.key)).size === around.length, 'each once');
check(boxDistance(c, hb) === 0 && near(boxDistance(c, offset([c.east, hb[1]], 100, 0)), 100, 0.5), 'a box’s distance: 0 inside, else to its nearest edge');
{
  const [x, y] = mercatorMetres(hb, [8.5512, 47.3701]), back = mercatorLngLat(hb, x, y);
  check(near(back[0], 8.5512, 1e-9) && near(back[1], 47.3701, 1e-9), 'mercatorLngLat() undoes mercatorMetres()');
}

console.log('Two datasets');
const sb2 = datasetOf('sb2_0', found[0].url, SB2)!;
// Lausanne, the Cité: sb2_0's cell 9/76/247 (685 × 290 m) has its buildings, sb3_0's 11/120/728 answers 403
const cite: LngLat = [6.6355, 46.5235];
const big = cell(sb2, ...cellAt(sb2, ...cite)!);
check(big.key === 'sb2_0/76/247' && big.level === 9 && big.dataset === 'sb2_0' && near(big.size, 678, 10), `the Cité lies in sb2_0/76/247, ${big.size.toFixed(0)} m across`);
check(cellAt(ds, ...cite) !== null, 'and in sb3_0’s region too');
// from a point near the big cell's corner, its middle is further than the radius, its box is not
const corner = offset([big.east, big.north], -20, -20);
check(distM(big.center, corner) > 300, `a point by its corner is ${distM(big.center, corner).toFixed(0)} m from its middle`);
check(cellsAround([sb2], corner, 300).some((x) => x.key === big.key), 'yet the cell under it is among those round it');
check(cellsAround([sb2], corner, 0).map((x) => x.key).join() === big.key, 'even with no radius at all');
// the big cell's buildings lie in sb3_0 cells, which are left out; it is not left out for sb3_0's
const middles = [new Float32Array([0, 0, 150, 60, -300, -100])];
const under = cellsUnder([ds, sb2], big, middles);
const expect = [[0, 0], [150, 60], [-300, -100]].map(([x, y]) => `sb3_0/${cellAt(ds, ...mercatorLngLat(big.center, x, y))!.join('/')}`);
check(under.size === 3 && expect.every((k) => under.has(k)), `the sb3_0 cells under the big cell's buildings (${[...under]})`);
check(cellsUnder([ds, sb2], cell(ds, ...cellAt(ds, ...cite)!), middles).size === 0, 'a finer cell’s buildings leave no coarser one out');

console.log('Behind the camera');
{
  // a camera 800 m south of the map's middle and 600 m up, tilted 60° and looking north
  const pitch = 60 * Math.PI / 180, eye = [0, -800, 600] as const, look = [0, Math.sin(pitch), -Math.cos(pitch)] as const;
  check(!behindEye(-60, -60, 60, 60, 0, eye, look), 'the cell under the middle of the map is in front');
  check(behindEye(-60, -1400, 60, -1280, 0, eye, look), 'one 500 m behind it is behind');
  check(!behindEye(-60, -1400, 60, -1280, -1000, eye, look), 'not if the land there lies 1 km lower (seen down the slope)');
  check(!behindEye(-60, -900, 60, -700, 0, eye, look), 'nor one the camera stands over');
  check(behindEye(-60, -1400, 60, -1280, 0, eye, [0, 0, -1]) === false, 'looking straight down, none on the land is behind');
}

console.log('Cells known to be empty');
{
  const e = new EmptyCells(3);
  const urls = ['sb3_0/11/1/1', 'sb3_0/11/1/2', 'sb3_0/11/1/3', 'sb3_0/11/1/4'].map((k) => ds.base + k.slice(6) + '.b3dm');
  check(e.add(urls[0]) && !e.add(urls[0]) && e.has(urls[0]), 'a cell is learnt once');
  for (const u of urls.slice(1)) e.add(u);
  check(e.size === 3 && !e.has(urls[0]) && e.has(urls[3]), 'at most max, the latest learnt kept');
  const old = BUILDINGS_BASE + '20250101/sb3_0/11/9/9.b3dm';
  const again = new EmptyCells();
  again.load([...e.list(), old], [ds, sb2]);
  check(again.size === 3 && !again.has(old), 'kept across visits, those of an older release left out');
}

console.log('Which cells a view draws');
const cells = [
  { key: 'near', size: 120, d: 300, on: true }, { key: 'far', size: 120, d: 5000, on: true }, { key: 'behind', size: 120, d: 100, on: false },
  { key: 'mid', size: 120, d: 900, on: true }, { key: 'nearest', size: 120, d: 150, on: true },
];
const picked = pickCells(cells, (x) => ({ eyeDist: x.d, onScreen: x.on }), { focalPx: 1000, minPx: 36, maxCells: 10 });
check(picked.map((x) => x.key).join() === 'nearest,near,mid', `the nearest first, none off the screen, none under 36 px (${picked.map((x) => x.key)})`);
check(picked[0].eyeDist === 150, 'each with how far it is from the camera');
check(pickCells(cells, (x) => ({ eyeDist: x.d, onScreen: x.on }), { focalPx: 1000, minPx: 36, maxCells: 2 }).length === 2, 'at most maxCells');
const byRank = pickCells(cells, (x) => ({ eyeDist: x.d, onScreen: x.on, rank: -x.d }), { focalPx: 1000, minPx: 36, maxCells: 2 });
check(byRank.map((x) => x.key).join() === 'mid,near', `or by a rank of their own (${byRank.map((x) => x.key)})`);

console.log('Transforms');
{
  // a point 100 m east, 50 m north of the origin and 10 m up, by way of ECEF, comes back as that in the cell's frame
  const o: LngLat = [8.54, 47.378];
  const p = offset(o, 100, 50);
  const enu = enuFrame(o), out = new Float64Array(3);
  enu(...toEcef(p[0], p[1], 10), out, 0);
  // (in the map's Mercator metres round the origin, which are the sphere's: offset() measures on a sphere too, of
  // 6371 km, so within 0.3 %)
  check(near(out[0], 100, 0.3) && near(out[1], 50, 0.15) && near(out[2], 10, 0.01), `ECEF → east, north, up (${[...out].map((v) => v.toFixed(3))})`);
  const [mx, my] = mercatorMetres(o, p);
  check(near(mx, out[0], 0.005) && near(my, out[1], 0.005), `as the map's Mercator puts it, within 5 mm (${mx.toFixed(3)}, ${my.toFixed(3)})`);
  const m = nodeMatrix({ translation: [1, 2, 3], rotation: [0, 0, Math.SQRT1_2, Math.SQRT1_2], scale: [2, 2, 2] });
  // (90° about z: x → y; then scaled 2 and moved)
  const x = m[0] * 1 + m[12], y = m[1] * 1 + m[13], z = m[2] * 1 + m[14];
  check(near(x, 1, 1e-9) && near(y, 4, 1e-9) && near(z, 3, 1e-9), 'a node’s translation, rotation and scale, in that order');
  check(nodeMatrix({ matrix: [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 5, 6, 7, 1] })[13] === 6, 'or its matrix');
}

console.log('A cell made what the map draws: a box given on both its sides');
{
  // a 10 × 10 × 8 m box (two triangles a face, every face twice: once each way round, as the data has some), its
  // node at the cell's middle, glTF's y up: the tile's frame is z up (x, −z, y)
  const o: LngLat = [8.54, 47.378];
  const [ox, oy, oz] = toEcef(o[0], o[1], 400);
  // the ENU frame at o, as ECEF axes: east, north, up
  const l = o[0] * Math.PI / 180, ph = o[1] * Math.PI / 180;
  const E = [-Math.sin(l), Math.cos(l), 0], N = [-Math.sin(ph) * Math.cos(l), -Math.sin(ph) * Math.sin(l), Math.cos(ph)], U = [Math.cos(ph) * Math.cos(l), Math.cos(ph) * Math.sin(l), Math.sin(ph)];
  const corner = (e: number, n: number, u: number) => [0, 1, 2].map((k) => e * E[k] + n * N[k] + u * U[k]);
  const pts: number[] = [];
  for (const u of [0, 8]) for (const [e, n] of [[-5, -5], [5, -5], [5, 5], [-5, 5]]) {
    const [x, y, z] = corner(e, n, u);
    pts.push(x, z, -y); // (glTF y up: the tile's (x, y, z) is the glTF's (x, −z, y))
  }
  const quads = [[0, 1, 2, 3], [4, 5, 6, 7], [0, 1, 5, 4], [1, 2, 6, 5], [2, 3, 7, 6], [3, 0, 4, 7]];
  const tris: number[] = [];
  for (const [a, b, cc, d] of quads) tris.push(a, b, cc, a, cc, d, a, cc, b, a, d, cc);
  // every face with corners of its own (as the data has them, for its normals)
  const positions = new Float32Array(tris.length * 3);
  tris.forEach((i, k) => positions.set(pts.slice(i * 3, i * 3 + 3), k * 3));
  const decoded: DecodedMesh = { positions, indices: Uint32Array.from(tris.map((_, k) => k)), batchIds: new Float32Array(tris.length) };
  const tile: B3dm = { rtc: [ox, oy, oz], batchLength: 1, batch: { GELAENDEPUNKT: [352], DACH_MAX: [360] }, gltf: {}, bin: new Uint8Array() };
  const prim: DracoPrimitive = { data: new Uint8Array(), position: 0, batchId: 2, matrix: nodeMatrix({}) };
  const mesh = tileMesh(tile, [prim], [decoded], o);
  const part = mesh.parts[0];
  check(mesh.buildings === 1 && mesh.parts.length === 1, 'one building, one part');
  check(mesh.triangles === 12, `a face given on both sides is drawn once: 12 triangles of 24 (${mesh.triangles})`);
  check(part.positions.length / 4 === 8, `its corners welded: 8 of 72 (${part.positions.length / 4})`);
  const xs: number[] = [], zs: number[] = [], feet: boolean[] = [];
  for (let i = 0; i < part.positions.length; i += 4) { xs.push(part.positions[i]); zs.push(part.positions[i + 2]); feet.push(part.positions[i + 3] >= FOOT); }
  check(Math.min(...xs) === -50 && Math.max(...xs) === 50, 'positions in decimetres from the cell’s middle');
  check(Math.min(...zs) === 0 && Math.max(...zs) === 80, 'heights from its foot: 0 to 8 m');
  check(feet.filter(Boolean).length === 4 && feet.every((f, k) => f === (zs[k] === 0)), 'its four lowest corners are its foot (sunk into the ground)');
  check(near(part.centers[0], 0, 0.01) && near(part.centers[1], 0, 0.01) && near(part.heights[0], 8, 0.01) && near(mesh.top, 8, 0.01), 'its middle and its height');
  check(near(Math.abs(part.lowest[0]), 5, 0.01) && near(Math.abs(part.lowest[1]), 5, 0.01), `its lowest corner, one of its foot's (${[...part.lowest.subarray(0, 2)]})`);
  check(part.lowest.length === FOOT_POINTS * 2, `${FOOT_POINTS} points of its foot`);
  check(part.indices.every((i) => i < part.positions.length / 4), 'every triangle’s corners exist');
}

console.log('A flat floor on a slope: its foot on the ground at its downhill corner');
{
  // a house 300 m north-east of the cell's middle, 20 × 12 m, its floor flat (every corner of it at 400 m above the
  // ellipsoid, as the data has a floor): the plane at the cell's middle falls away from the Earth's curve by 7 mm
  // there, which made the corner furthest from the middle its lowest, whichever way the land falls
  const o: LngLat = [6.6355, 46.5235];
  const [cx, cy] = [212, 212];
  const pts: number[] = [];
  for (const u of [400, 409]) for (const [e, n] of [[-10, -6], [10, -6], [10, 6], [-10, 6]]) {
    const [lng, lat] = mercatorLngLat(o, cx + e, cy + n);
    const [x, y, z] = toEcef(lng, lat, u);
    pts.push(x, z, -y);
  }
  const quads = [[0, 1, 2, 3], [4, 5, 6, 7], [0, 1, 5, 4], [1, 2, 6, 5], [2, 3, 7, 6], [3, 0, 4, 7]];
  const tris: number[] = [];
  for (const [a, b, cc, d] of quads) tris.push(a, b, cc, a, cc, d);
  const decoded: DecodedMesh = { positions: new Float32Array(pts), indices: Uint32Array.from(tris), batchIds: new Float32Array(8) };
  // (the corners round the cell's centre in ECEF, as a b3dm has them, so float32 keeps millimetres)
  const [rx, ry, rz] = toEcef(o[0], o[1], 400);
  for (let i = 0; i < 8; i++) { decoded.positions[i * 3] = pts[i * 3] - rx; decoded.positions[i * 3 + 1] = pts[i * 3 + 1] - rz; decoded.positions[i * 3 + 2] = pts[i * 3 + 2] + ry; }
  const tile: B3dm = { rtc: [rx, ry, rz], batchLength: 1, batch: {}, gltf: {}, bin: new Uint8Array() };
  const part = tileMesh(tile, [{ data: new Uint8Array(), position: 0, batchId: 1, matrix: nodeMatrix({}) }], [decoded], o).parts[0];
  const floor = [[-10, -6], [10, -6], [10, 6], [-10, 6]].map(([e, n]) => [cx + e, cy + n]);
  const got = new Set<string>();
  for (let k = 0; k < FOOT_POINTS; k++) got.add(`${Math.round(part.lowest[k * 2])},${Math.round(part.lowest[k * 2 + 1])}`);
  check(floor.every(([x, y]) => got.has(`${x},${y}`)), `every corner of its floor is among its lowest (${[...got].join(' ')})`);
  // the land falling 15 % each of 16 ways: the foot where it is lowest under the floor
  let worst = 0;
  for (let a = 0; a < 16; a++) {
    const dx = Math.cos(a * Math.PI / 8), dy = Math.sin(a * Math.PI / 8), ground = (x: number, y: number) => 500 - 0.15 * (x * dx + y * dy);
    worst = Math.max(worst, footGround(part.lowest, 0, ground) - Math.min(...floor.map(([x, y]) => ground(x, y))));
  }
  check(worst < 0.01, `at its downhill corner, whichever way the land falls (${worst.toFixed(3)} m off at worst; one corner alone: up to 3.5 m)`);
  check(footGround([1, 2, 1, 2, 1, 2, 1, 2, 1, 2, 1, 2, 1, 2, 1, 2], 0, (x, y) => x * 10 + y) === 12, 'a point given again is asked once (the same ground)');
}

console.log("The feet of a building's walls: down to the ground, not only its lowest (wallFeet())");
{
  // a building of boxes (m round the cell's middle, its faces as the data has them: none on the ground), and the
  // corners drawn as feet (sunk into the ground), as "x,y,z" (m, z over the building's lowest)
  type Box = { x: [number, number]; y: [number, number]; z: [number, number]; leave?: string };
  const feetOf = (boxes: Box[], kind?: string, more: number[][][] = [], batch: Record<string, unknown[]> = {}) => {
    const o: LngLat = [8.5476, 47.3763];
    const [rx, ry, rz] = toEcef(o[0], o[1], 400);
    const positions: number[] = [], indices: number[] = [];
    const corner = ([x, y, z]: number[]) => {
      const [lng, lat] = mercatorLngLat(o, x, y), [X, Y, Z] = toEcef(lng, lat, 400 + z);
      positions.push(X - rx, Z - rz, -(Y - ry)); // (glTF y up, round the tile's centre)
      return positions.length / 3 - 1;
    };
    const quad = (q: number[][]) => { const [a, b, c, d] = q.map(corner); indices.push(a, b, c, a, c, d); };
    for (const { x: [x0, x1], y: [y0, y1], z: [z0, z1], leave = '' } of boxes) {
      const faces: Record<string, number[][]> = {
        b: [[x0, y0, z0], [x1, y0, z0], [x1, y1, z0], [x0, y1, z0]], t: [[x0, y0, z1], [x1, y0, z1], [x1, y1, z1], [x0, y1, z1]],
        w: [[x0, y0, z0], [x0, y1, z0], [x0, y1, z1], [x0, y0, z1]], e: [[x1, y0, z0], [x1, y1, z0], [x1, y1, z1], [x1, y0, z1]],
        s: [[x0, y0, z0], [x1, y0, z0], [x1, y0, z1], [x0, y0, z1]], n: [[x0, y1, z0], [x1, y1, z0], [x1, y1, z1], [x0, y1, z1]],
      };
      for (const [f, q] of Object.entries(faces)) if (!leave.includes(f)) quad(q);
    }
    for (const q of more) quad(q);
    const decoded: DecodedMesh = { positions: new Float32Array(positions), indices: Uint32Array.from(indices), batchIds: new Float32Array(positions.length / 3) };
    const tile: B3dm = { rtc: [rx, ry, rz], batchLength: 1, batch: kind ? { ...batch, OBJEKTART: [kind] } : batch, gltf: {}, bin: new Uint8Array() };
    const part = tileMesh(tile, [{ data: new Uint8Array(), position: 0, batchId: 0, matrix: nodeMatrix({}) }], [decoded], o).parts[0];
    const out: string[] = [];
    for (let i = 0; i < part.positions.length; i += 4) {
      if (part.positions[i + 3] >= FOOT) out.push([0, 1, 2].map((k) => Math.round(part.positions[i + k] / 10)).join(','));
    }
    return out.sort();
  };
  const ground = ['-10,-5,0', '-10,5,0', '0,-5,0', '0,5,0'];
  // the ETH's west wings: a block on the street, and a wing on the terrace (12 m up, its floor under it)
  const block: Box = { x: [-10, 0], y: [-5, 5], z: [0, 20], leave: 'b' };
  const wing: Box = { x: [0, 10], y: [-4, 4], z: [12, 20], leave: 'w' };
  const raised = feetOf([block, wing]);
  check(JSON.stringify(raised) === JSON.stringify([...ground, '0,-4,12', '0,4,12', '10,-4,12', '10,4,12'].sort()),
    `a wing on a terrace: the feet of its walls too, over its floor (${raised.filter((c) => !c.endsWith(',0')).join(' ')})`);
  const canopy = feetOf([block, wing], 'Flugdach');
  check(JSON.stringify(canopy) === JSON.stringify(ground), `a canopy's (Flugdach) stay where they are (${canopy.length - 4} more)`);
  check(feetOf([block, wing], 'Verbindungsbrücke').length === 4 && feetOf([block, wing], 'Verbindungsbruecke').length === 4, 'and a bridge between buildings\' (both spellings)');
  // one on pillars, 12 m over its ground (its roof's top less its height over its ground point: feet())
  const pillars = feetOf([{ x: [0, 10], y: [-4, 4], z: [0, 8] }], undefined, [], { DACH_MAX: [520], GELAENDEPUNKT: [500] });
  check(pillars.length === 0, `a building standing clear of its ground stays clear (${pillars.length} feet)`);
  // a court roofed over 5 m up within parts 20 m tall: a roof, the sky over it, not a floor
  const court = feetOf([{ x: [-10, 10], y: [-10, 10], z: [0, 20], leave: 'bt' }, { x: [-3, 3], y: [-3, 3], z: [5, 20], leave: 't' }], undefined, [
    [[-10, 3, 20], [10, 3, 20], [10, 10, 20], [-10, 10, 20]], [[-10, -10, 20], [10, -10, 20], [10, -3, 20], [-10, -3, 20]],
    [[-10, -3, 20], [-3, -3, 20], [-3, 3, 20], [-10, 3, 20]], [[3, -3, 20], [10, -3, 20], [10, 3, 20], [3, 3, 20]],
  ]);
  check(JSON.stringify(court) === JSON.stringify(['-10,-10,0', '-10,10,0', '10,-10,0', '10,10,0']), `a court roofed over low down stays up (${court.length - 4} more)`);
  // an upper floor 5 m over the street (its underside meets the block's wall), and eaves (0.3 m of fascia)
  const over = feetOf([{ x: [-10, 0], y: [-5, 5], z: [0, 10], leave: 'bt' }, { x: [-10, 5], y: [-5, 5], z: [10, 20], leave: 'b' }], undefined,
    [[[0, -5, 10], [5, -5, 10], [5, 5, 10], [0, 5, 10]]]);
  check(JSON.stringify(over) === JSON.stringify(ground), `an upper floor reaching out over the street stays up (${over.length - 4} more)`);
  const eaves = feetOf([{ x: [-10, 0], y: [-5, 5], z: [0, 8], leave: 'bt' }, { x: [-11, 1], y: [-6, 6], z: [8, 8.3] }]);
  check(JSON.stringify(eaves) === JSON.stringify(ground), `eaves stay up (${eaves.length - 4} more)`);
}

console.log("A building's key: the first 48 bits of its swisstopo id");
check(buildingKey('ID_213EE396-847F-4AFA-A409-111BA7555F59') === 0x213EE396847F, 'ID_213EE396-847F-… → 0x213EE396847F');
check(buildingKey('213ee396-847f-4afa') === 0x213EE396847F, 'without the ID_, in small letters');
check(buildingKey('ID_{213EE396-847F-4AFA-A409-111BA7555F59}') === 0x213EE396847F, 'in braces (some of them)');
check(buildingKey(undefined) === 0 && buildingKey('') === 0 && buildingKey(42) === 0 && buildingKey('ID_xyz') === 0, 'none: 0');

console.log('A real cell (swissBUILDINGS3D 3.0, decoded with Draco)');
{
  const raw = fs.readFileSync(new URL('./fixtures/swissbuildings3d-sb3_0-11-1320-1630.b3dm', import.meta.url));
  const tile = parseB3dm(raw.buffer.slice(raw.byteOffset, raw.byteOffset + raw.byteLength) as ArrayBuffer);
  check(tile.batchLength === 3 && tile.rtc.every((v) => Math.abs(v) > 1e5), `a b3dm: 3 buildings round its centre in ECEF (${tile.batchLength})`);
  check(JSON.stringify(tile.batch.OBJEKTART) === '["Offenes Gebaeude","Gebaeude Einzelhaus","Gebaeude Einzelhaus"]', 'its batch table: what each building is');
  const prims = dracoPrimitives(tile);
  check(prims.length >= 1 && prims.every((p) => p.data.length > 0 && p.batchId !== undefined), `its Draco meshes, with their batch ids (${prims.length})`);
  const require = createRequire(import.meta.url);
  type Draco = { Decoder: new () => any; DecoderBuffer: new () => any; Mesh: new () => any; DT_FLOAT32: number; HEAPF32: Float32Array; HEAPU32: Uint32Array; _malloc(n: number): number; _free(p: number): void; destroy(o: unknown): void };
  const d = await (require('draco3d') as { createDecoderModule(o: object): Promise<Draco> }).createDecoderModule({});
  const decode = (p: DracoPrimitive): DecodedMesh => {
    const decoder = new d.Decoder(), buffer = new d.DecoderBuffer(), mesh = new d.Mesh();
    buffer.Init(new Int8Array(p.data.buffer, p.data.byteOffset, p.data.byteLength), p.data.byteLength);
    if (!decoder.DecodeBufferToMesh(buffer, mesh).ok()) throw new Error('Draco');
    const n = mesh.num_points(), f = mesh.num_faces();
    const attribute = (id: number) => {
      const a = decoder.GetAttributeByUniqueId(mesh, id), size = n * a.num_components() * 4, ptr = d._malloc(size);
      decoder.GetAttributeDataArrayForAllPoints(mesh, a, d.DT_FLOAT32, size, ptr);
      const out = new Float32Array(d.HEAPF32.buffer, ptr, size / 4).slice();
      d._free(ptr);
      return out;
    };
    const ptr = d._malloc(f * 12);
    decoder.GetTrianglesUInt32Array(mesh, f * 12, ptr);
    const indices = new Uint32Array(d.HEAPU32.buffer, ptr, f * 3).slice();
    d._free(ptr);
    const out = { positions: attribute(p.position), indices, batchIds: attribute(p.batchId!) };
    d.destroy(mesh); d.destroy(buffer); d.destroy(decoder);
    return out;
  };
  const decoded = prims.map(decode);
  const sourceTris = decoded.reduce((n, m) => n + m.indices.length / 3, 0), sourceCorners = decoded.reduce((n, m) => n + m.positions.length / 3, 0);
  const sb3 = datasetOf('sb3_0', found[1].url, SB3)!;
  const own = cell(sb3, 1320, 1630);
  const mesh = tileMesh(tile, prims, decoded, own.center);
  const part = mesh.parts[0];
  check(mesh.buildings === 3 && mesh.parts.length === 1 && part.centers.length === 6, `three buildings in one part (${mesh.buildings})`);
  check(mesh.triangles > 0 && mesh.triangles <= sourceTris, `${mesh.triangles} triangles of ${sourceTris}`);
  check(part.positions.length / 4 < sourceCorners / 2, `welded: ${part.positions.length / 4} corners of ${sourceCorners}`);
  let inside = true, low = Infinity, feet = 0;
  for (let i = 0; i < part.positions.length; i += 4) {
    if (Math.abs(part.positions[i]) > 900 || Math.abs(part.positions[i + 1]) > 900) inside = false;
    low = Math.min(low, part.positions[i + 2]);
    if (part.positions[i + 3] >= FOOT) feet++;
  }
  check(inside, 'every corner within the cell (and what overhangs it, up to 30 m)');
  check(low >= -5, `no corner far under its building’s foot (lowest ${low / 10} m)`);
  check(feet > 0, `walls have feet, sunk into the ground on the map (${feet} corners)`);
  const ids = tile.batch['gml:id'] as string[];
  check(part.keys.length === 3 && [...part.keys].every((k, b) => k > 0 && k === buildingKey(ids[b])), `each building's key, from its swisstopo id (${ids[0]})`);
  // the houses from their lowest corner (on the slope, 5–6 m under their ground point: swisstopo's Height, the mesh's
  // own, is 24.16 and 20.53 m; GESAMTHOEHE from the ground point 19.2 and 14.59)
  const heights = [...part.heights].map((h) => Math.round(h * 100) / 100);
  check(near(heights[1], 24.16, 0.1) && near(heights[2], 20.53, 0.1), `the houses from their lowest corner (${heights.slice(1)} m; 24.16, 20.53)`);
  // the open roof (a slab of 0.2 m, its top 467.13 m above the sea) has no ground point: the nearest house's (461.26 m,
  // 28 m away) puts its underside 5.67 m over the ground, not on it
  check(near(heights[0], 5.87, 0.15), `the open roof's top 5.9 m over the ground (${heights[0]} m)`);
  // each house is put on the ground where it is lowest under its foot. Both have a flat floor (every corner of it at
  // the same height, to the millimetre): its one lowest corner used to be the one furthest from the cell's middle
  // (by the Earth's curve, under a millimetre), uphill as often as not (house 2, 7.3 m in the air downhill). The land
  // falling 20 % each of the eight ways: the foot at the lowest of the ground under all the corners of its foot.
  for (const b of [1, 2]) {
    const foot: [number, number][] = [];
    for (let i = 0; i < part.positions.length; i += 4) {
      if (part.positions[i + 3] === b + FOOT && part.positions[i + 2] === 0) foot.push([part.positions[i] / 10, part.positions[i + 1] / 10]);
    }
    const points = Array.from({ length: FOOT_POINTS }, (_, k) => [part.lowest[(b * FOOT_POINTS + k) * 2], part.lowest[(b * FOOT_POINTS + k) * 2 + 1]]);
    const onFoot = points.every(([x, y]) => foot.some(([fx, fy]) => Math.abs(fx - x) <= 0.051 && Math.abs(fy - y) <= 0.051));
    let worst = 0;
    for (let a = 0; a < 8; a++) {
      const dx = Math.cos(a * Math.PI / 4), dy = Math.sin(a * Math.PI / 4), ground = (x: number, y: number) => -0.2 * (x * dx + y * dy);
      worst = Math.max(worst, footGround(part.lowest, b, ground) - Math.min(...foot.map(([x, y]) => ground(x, y))));
    }
    const span = Math.max(...foot.map(([x, y]) => Math.hypot(x - foot[0][0], y - foot[0][1])));
    check(onFoot && worst < 0.05, `house ${b}: its foot (${span.toFixed(0)} m across) on the ground where that is lowest, whichever way it falls (${worst.toFixed(2)} m off at worst)`);
  }
  check(part.indices.every((i) => i < part.positions.length / 4), 'every triangle’s corners exist');
  check(tileBytes(mesh) === part.positions.byteLength + part.indices.byteLength && tileBytes(mesh) < raw.length * 4, `${tileBytes(mesh)} bytes on the GPU`);
  check(PART_BUILDINGS % 4 === 0 && FOOT > PART_BUILDINGS, 'a part’s buildings fit the shader’s vec4s, under FOOT');
}

console.log(`\n${passed} passed, ${failed} failed`);
if (failed) process.exit(1);
