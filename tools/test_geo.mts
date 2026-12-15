// Tests for src/geo.ts (points on the map: distances, bearings, lines measured along their length, frames, tiles) and
// src/geom2d.ts (flat geometry in metres: rings, segments, lines, the segment grid).
//
//   node tools/test_geo.mts
import {
  bearingDeg, boxAround, cumKm, distKm, distM, kxAt, lengthKm, localFrame, M_PER_DEG, mercY, metresPerPixel, offset, pathBearing, pointAtKm,
  projectOnSeg, projectOnto, segAt, splitAtKm, stationFrame, tileKey, tileLat, tileLng, tileOf, tilesInBox, type LngLat,
} from '../src/geo.ts';
import { cumLength, inRing, lineDist, nearestOnLine, pointAtLength, segDist, SegmentGrid, segT, type XY } from '../src/geom2d.ts';

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };
const near = (a: number, b: number, tol: number) => Math.abs(a - b) <= tol;
const nearLL = (a: readonly number[], b: readonly number[], m = 0.01) => distM(a, b) <= m;

// Bern, Zytglogge, and points metres east / north of it
const O: LngLat = [7.4474, 46.948];
const at = (e: number, n: number) => offset(O, e, n);

console.log('Distances');
check(near(M_PER_DEG, 111194.93, 0.01), `a degree on the 6371 km sphere: ${M_PER_DEG.toFixed(2)} m`);
check(near(distKm([0, 0], [0, 1]) * 1000, M_PER_DEG, 1e-6), 'distKm: a degree of latitude, as M_PER_DEG');
check(near(distKm([7.4474, 46.948], [8.5402, 47.3782]), 95.47, 0.05), `Bern–Zürich ${distKm([7.4474, 46.948], [8.5402, 47.3782]).toFixed(2)} km (great circle)`);
check(near(distM(O, at(300, 400)), 500, 0.01), 'distM: 300 m east, 400 m north → 500 m');
check(near(distM(O, at(800, -600)), distKm(O, at(800, -600)) * 1000, 0.01), 'distM agrees with distKm over a kilometre (within 1 cm)');
check(near(kxAt(60), M_PER_DEG / 2, 1e-6), 'a degree of longitude at 60° is half one at the equator');
const box = boxAround(O, 1000);
check(near(distM([box[0], O[1]], [box[2], O[1]]), 2000, 0.01) && near(distM([O[0], box[1]], [O[0], box[3]]), 2000, 1e-6), 'boxAround: 1 km each way');

console.log('Bearings');
check(near(bearingDeg(O, at(0, 100)), 0, 1e-9) && near(bearingDeg(O, at(100, 0)), 90, 1e-9), 'north 0°, east 90°');
check(near(bearingDeg(O, at(0, -100)), 180, 1e-9) && near(bearingDeg(O, at(-100, 0)), 270, 1e-9), 'south 180°, west 270°');
// a way that leaves east, then turns north 30 m on (as a train out of a station): its first 40 m say east-ish, not north
const bend = [O, at(30, 0), at(30, 500)];
check(near(pathBearing(bend, false)!, bearingDeg(O, at(30, 10)), 0.05), 'pathBearing: to the point 40 m along the way, not the far vertex');
check(near(pathBearing([O, at(10, 0)], false)!, 90, 1e-6), 'pathBearing: a way shorter than 40 m, to its end');
check(near(pathBearing([at(0, -100), O], true)!, 0, 1e-9), 'pathBearing at the end: the way it arrives, north');
check(pathBearing([O], false) === null && pathBearing([], true) === null && pathBearing([O, O], false) === null
  && pathBearing([O, O], false, 0) === null && pathBearing([O, at(0, 40), at(0, 40)], false) === 0, 'pathBearing: null without two distinct points, never NaN');
check(near(bearingDeg(O, at(100, 100)), 45, 0.01), 'north-east 45°');
check(bearingDeg(O, O) === 0, 'the same point: 0°');

console.log('A line measured along its length');
const L: LngLat[] = [at(0, 0), at(100, 0), at(100, 0), at(100, 200)];
const cum = cumKm(L);
check(cum.length === 4 && cum[0] === 0 && near(cum[1], 0.1, 1e-6) && cum[2] === cum[1] && near(cum[3], 0.3, 1e-6), `cumulative km: ${cum.map((k) => k.toFixed(4)).join(', ')}`);
check(near(lengthKm(L), cum[3], 1e-12), 'lengthKm: the last of them');
check(segAt(cum, 0) === 1 && segAt(cum, 0.05) === 1 && segAt(cum, cum[1]) === 1 && segAt(cum, 0.2) === 3 && segAt(cum, 9) === 3 && segAt(cum, -1) === 1,
  'segAt: the first segment that reaches km (a repeated point skipped), the first or last outside');
check(nearLL(pointAtKm(L, cum, 0.05), at(50, 0)) && nearLL(pointAtKm(L, cum, 0.2), at(100, 100)), 'pointAtKm: 50 m along, 200 m along (round the corner)');
check(nearLL(pointAtKm(L, cum, -1), L[0]) && nearLL(pointAtKm(L, cum, 5), L[3]) && nearLL(pointAtKm(L, cum, NaN), L[0]), 'pointAtKm: clamped to the line; NaN at its start');
check(nearLL(pointAtKm([O], [0], 3), O), 'pointAtKm: a line of one point is that point');
const [before, after, cutAt] = splitAtKm(L, cum, 0.15);
check(nearLL(cutAt, at(100, 50)) && before.length === 4 && after.length === 2 && before.at(-1) === cutAt && after[0] === cutAt && nearLL(after[1], L[3]),
  'splitAtKm: the part before ending at the cut, the part after starting there');
const q = projectOnSeg(at(50, 10), L[0], L[1]);
check(near(q.d, 10, 1e-3) && near(q.t, 0.5, 1e-4), `projectOnSeg: 10 m off, halfway (${q.d.toFixed(4)} m, ${q.t.toFixed(4)})`);
const p1 = projectOnto(L, cum, at(110, 150))!;
check(near(p1.d, 10, 1e-3) && near(p1.km, 0.25, 1e-5) && p1.i === 2, `projectOnto: 10 m off the second leg, 250 m along (${p1.d.toFixed(3)} m, ${p1.km.toFixed(4)} km, segment ${p1.i})`);
// a line that comes back past the same place: only from km `from` on
const U: LngLat[] = [at(0, 0), at(100, 0), at(100, 20), at(0, 20)], cu = cumKm(U);
check(projectOnto(U, cu, at(50, 5))!.km < 0.1 && projectOnto(U, cu, at(50, 5), 0.12)!.km > 0.12, 'projectOnto: the first pass, or the one after km `from`');
check(projectOnto([], [], O) === null && near(projectOnto([O], [0], at(3, 4))!.d, 5, 0.001), 'projectOnto: no points → null; one point → its distance');

console.log('Frames');
const f = localFrame(O), [x, y] = f.toXY(at(120, -45));
check(near(x, 120, 1e-6) && near(y, -45, 1e-6), 'localFrame: metres east and north, as offset() put them');
check(nearLL(f.toLL(x, y), at(120, -45), 1e-6), 'and back');
const s = stationFrame([7.4391, 46.9488]), sp = s.toXY([7.4391 + 0.001, 46.9488 + 0.001]);
check(near(sp[0], 111.32 * Math.cos(46.9488 * Math.PI / 180), 1e-9) && near(sp[1], 110.54, 1e-9),
  'stationFrame: SCHEMA.md\'s 111 320 × cos(lat0) east and 110 540 north (the data are in these)');

console.log('Tiles');
check(tileOf([7.4474, 46.948], 14).join('/') === '8530/5766' && tileKey([7.4474, 46.948], 14) === '8530/5766', 'Bern at zoom 14: 8530/5766');
check(near(tileLng(8530, 14), 7.4267578125, 1e-9) && tileLat(5766, 14) > 46.948 && tileLat(5767, 14) < 46.948, 'the tile\'s edges round it');
check(near(mercY(tileLat(5766.5, 14)) * 2 ** 14, 5766.5, 1e-6), 'tileLat and mercY are each other\'s inverse');
check(tileOf([200, 89], 3).join() === '7,0' && tileOf([-200, -89], 3).join() === '0,7', 'tileOf: clamped to the world');
const ts = tilesInBox([7.42, 46.94, 7.46, 46.96], 14);
check(ts.length === 6 && ts[0] === '8529/5765' && ts.includes('8530/5766'), `tilesInBox: ${ts.join(' ')}`);
check(near(metresPerPixel(0, 0), 40075016.686 / 512, 1e-6) && near(metresPerPixel(60, 1), 40075016.686 / 2048, 1e-6), 'metresPerPixel: the equator over 512 px at zoom 0, a quarter at 60°, zoom 1');

console.log('Flat geometry');
const sq: XY[] = [[0, 0], [10, 0], [10, 10], [0, 10]];
check(inRing(5, 5, sq) && !inRing(15, 5, sq) && !inRing(5, -1, sq) && inRing(5, 5, [...sq, sq[0]]), 'inRing: in, out (open or closed ring)');
check(segDist(5, 3, 0, 0, 10, 0) === 3 && segDist(-3, 4, 0, 0, 10, 0) === 5 && segDist(1, 1, 2, 2, 2, 2) === Math.SQRT2, 'segDist: across, past an end, to a point');
check(segT(5, 3, 0, 0, 10, 0) === 0.5 && segT(-5, 3, 0, 0, 10, 0) === 0 && segT(1, 1, 2, 2, 2, 2) === 0, 'segT');
check(lineDist(5, 12, sq) === 2 && lineDist(3, 4, [[0, 0]]) === 5 && lineDist(0, 0, []) === Infinity, 'lineDist: nearest segment; one point; none');
const P = [[0, 0, 0], [10, 0, 1], [10, 10, 2]], pc = cumLength(P);
check(pc.join() === '0,10,20' && pointAtLength(P, pc, 15).join() === '10,5,1.5' && pointAtLength(P, pc, 99).join() === '10,10,2', 'cumLength, pointAtLength (the level interpolated too, clamped)');
const nl = nearestOnLine(P, pc, 12, 4)!;
check(nl.s === 14 && nl.d === 2 && nl.i === 1 && nl.t === 0.4, 'nearestOnLine: s along, d off, the segment and how far along it');

console.log('The segment grid');
const g = new SegmentGrid(5);
g.addLine([[0, 0], [20, 0]], 7);  // one piece over five cells
g.add(0, 30, 20, 30, 8);
let visits = 0;
g.inBox(-1, -1, 21, 1, () => { visits++; });
check(visits === 1, 'a segment over many cells is visited once per query');
check(g.closest(10, 2, 3) === 0 && g.closest(10, 28, 3) === 1 && g.closest(10, 15, 3) === -1, 'closest: within reach, or −1');
check(g.closest(10, 2, 3, 7) === -1 && g.tags[g.closest(10, 28, 3, 7)] === 8, 'closest: skipping a tag');
check(g.near(10, 1, 2, (i) => g.dist(i, 10, 1) < 2) && !g.near(10, 10, 2, (i) => g.dist(i, 10, 10) < 2), 'near(): stops at the first visit that says so');
check(g.seg(1).join() === '0,30,20,30' && g.size === 2, 'seg(), size');

console.log(`\n${passed} passed, ${failed} failed`);
if (failed) process.exit(1);
