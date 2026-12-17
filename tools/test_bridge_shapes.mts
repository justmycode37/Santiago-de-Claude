// Tests for the shapes a bridge is drawn with by how it is built: supports and panels along it, an arch's curve,
// cable bridges' towers and main cable (src/bridge-shapes.ts). Offline; exit code 1 on any failure.
//
//   node tools/test_bridge_shapes.mts
import { archCurve, archRise, CABLE_LOW, cableZ, nodesOf, towerHeight, towersOf } from '../src/bridge-shapes.ts';

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };
const near = (a: number | null | undefined, b: number, tol = 1e-9) => a != null && Math.abs(a - b) < tol;

console.log('points along it');
{
  const n = nodesOf([0, 136], 20);
  check(n.length === 8 && n[0] === 0 && n[7] === 136, `136 m in spans of about 20 m: 7 (${n.length - 1})`);
  check(n.every((s, i) => !i || near(s - n[i - 1], 136 / 7, 1e-9)), 'equal spans');
  check(nodesOf([0, 15], 20, 2).length === 3, 'at least min parts');
  const t = nodesOf([0, 20, 80, 100], 10);
  check(t.includes(20) && t.includes(80) && t.length === 11, `the fixed points kept exactly (${t.join(' ')})`);
  check(nodesOf([], 10).length === 0, 'none: none');
}

console.log('arches');
{
  check(archRise(16, 30) === 8, 'room enough: a half circle');
  check(archRise(16, 5) === 5, 'less room: a segment down to the ground');
  check(archRise(16, 3) === null, 'flatter than a fifth of its span: none');
  check(archRise(6, 1.5) === null, 'under 2 m: none');
  check(archRise(0, 10) === null, 'no span: none');
  const half = archCurve(16, 8, 8);
  check(half.length === 9 && near(half[0][0], 0) && near(half[0][1], 0) && near(half[8][0], 16) && near(half[8][1], 0), 'from springing to springing');
  check(near(half[4][0], 8) && near(half[4][1], 8), 'its crown in the middle, at its rise');
  check(half.every(([u, z]) => near(Math.hypot(u - 8, z), 8, 1e-9)), 'a half circle round the middle of its springing line');
  check(half.every(([u], i) => !i || u > half[i - 1][0]), 'along it in order');
  const flat = archCurve(20, 4, 8), R = (100 + 16) / 8;
  check(near(flat[4][1], 4) && flat.every(([u, z]) => near(Math.hypot(u - 10, z - (4 - R)), R, 1e-9)), 'a segment: on one circle, rising 4 m');
  check(flat.every(([, z]) => z >= -1e-9 && z <= 4 + 1e-9), 'never under its springing nor over its crown');
}

console.log('cable bridges');
{
  check(towersOf('suspension', 200).join() === '40,160', 'a suspension bridge: towers at a fifth and four fifths');
  check(towersOf('cable-stayed', 100).join() === '50', 'a short cable-stayed one: one tower in the middle');
  check(towersOf('cable-stayed', 400).join() === '100,300', 'a long one: two');
  const ts = towersOf('suspension', 200), top = towerHeight('suspension', 200, ts);
  check(near(top, 120 / 8 + CABLE_LOW), `towers' height: an eighth of the main span over the cable's low (${top})`);
  check(near(cableZ(40, 200, ts, top), top) && near(cableZ(160, 200, ts, top), top), 'the cable at the towers\' tops');
  check(near(cableZ(100, 200, ts, top), CABLE_LOW), 'lowest in the middle of the main span');
  check(near(cableZ(0, 200, ts, top), 0) && near(cableZ(200, 200, ts, top), 0), 'down to the deck at the ends');
  check(cableZ(70, 200, ts, top) < cableZ(50, 200, ts, top) && cableZ(130, 200, ts, top) < cableZ(150, 200, ts, top), 'sagging from the towers');
  check(cableZ(20, 200, ts, top) < top / 2, 'a side span sags too');
  check(near(towerHeight('cable-stayed', 100, [50]), 20), 'a cable-stayed tower: 0.4 times its stays\' reach');
  check(towerHeight('cable-stayed', 20, [10]) === 6, 'at least 6 m');
}

console.log(`\n${passed} passed, ${failed} failed`);
if (failed) process.exit(1);
