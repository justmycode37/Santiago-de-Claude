// Tests for joining the base map's bridge pieces into whole bridges and finding the one a point lies on
// (src/bridge-decks.ts). Offline; exit code 1 on any failure.
//
//   node tools/test_bridge_decks.mts
import { bridgeChains, clipToBox, nearestBridge } from '../src/bridge-decks.ts';
import { distM, kxAt, M_PER_DEG } from '../src/geo.ts';

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };
const near = (a: number | null | undefined, b: number, tol = 0.01) => a != null && Math.abs(a - b) < tol;
const same = (p: LngLat, q: LngLat) => p[0] === q[0] && p[1] === q[1];
const ky = 1 / M_PER_DEG, kx = 1 / kxAt(46); // degrees per metre

// an east-west bridge cut at a tile edge (lon 7.001), the second piece the other way round
const A: LngLat = [7, 46], M: LngLat = [7.001, 46], B: LngLat = [7.002, 46];
const cut = [{ cls: 'rail', pts: [A, M] }, { cls: 'rail', pts: [B, M] }];

console.log('joining pieces');
{
  const bs = bridgeChains(cut, [], () => false);
  check(bs.length === 1, `two pieces cut at a tile edge: one bridge (${bs.length})`);
  const [b] = bs;
  check(b.pts.length === 3, `no point twice at the join (${b.pts.length} points)`);
  check((same(b.pts[0], A) && same(b.pts[2], B)) || (same(b.pts[0], B) && same(b.pts[2], A)), 'end to end');
  check(near(b.along[2], distM(A, B)) && near(b.along[1], distM(A, M)) && b.along[0] === 0, 'metres along it');
  check(b.box.join() === [7, 46, 7.002, 46].join(), 'its box');
  check(b.cls === 'rail' && b.solidA && b.solidB, 'both ends on solid ground');
  const apart = bridgeChains([{ cls: 'rail', pts: [A, M] }, { cls: 'rail', pts: [[M[0] + 0.5 * kx, 46], B] }], [], () => false);
  check(apart.length === 1, 'ends 0.5 m apart: joined');
  const far = bridgeChains([{ cls: 'rail', pts: [A, M] }, { cls: 'rail', pts: [[M[0] + 2 * kx, 46], B] }], [], () => false);
  check(far.length === 2, 'ends 2 m apart: not joined');
  // a bridge along a tile's edge: in the tiles on both sides, the other way round in one
  const twice = bridgeChains([{ cls: 'rail', pts: [A, M] }, { cls: 'rail', pts: [M, A] }], [], () => false);
  check(twice.length === 1 && twice[0].pts.length === 2 && twice[0].solidA && twice[0].solidB,
    `a piece in two tiles: one bridge, not there and back, its ends solid (${twice.map((x) => x.pts.length)})`);
  const road = bridgeChains([{ cls: 'rail', pts: [A, M] }, { cls: 'minor', pts: [A, M] }], [], () => false);
  check(road.length === 2, 'a road bridge along a railway\'s: both kept');
}
console.log('its ends');
{
  const [b] = bridgeChains(cut, [[B[0], B[1] + 2 * ky]], () => false);
  const atB = same(b.pts[0], B) ? b.solidA : b.solidB, atA = same(b.pts[0], A) ? b.solidA : b.solidB;
  check(!atB && atA, 'a tunnel\'s end 2 m off one end: that end not solid, the other solid');
  const [c] = bridgeChains(cut, [[B[0], B[1] + 5 * ky]], () => false);
  check(c.solidA && c.solidB, 'a tunnel\'s end 5 m off: both solid');
  const [d] = bridgeChains(cut, [], (p) => p[0] === 7);
  const dA = same(d.pts[0], A) ? d.solidA : d.solidB, dB = same(d.pts[0], B) ? d.solidA : d.solidB;
  check(!dA && dB, 'where the map\'s data stops: not solid');
}
console.log('classes and switches');
{
  const bs = bridgeChains([{ cls: 'rail', pts: [A, M] }, { cls: 'primary', pts: [M, B] }], [], () => false);
  check(bs.length === 2 && bs.some((b) => b.cls === 'rail') && bs.some((b) => b.cls === 'primary'), 'pieces of different classes do not join');
  const C: LngLat = [7.001, 46.001];
  const three = [{ cls: 'rail', pts: [A, M] }, { cls: 'rail', pts: [M, B] }, { cls: 'rail', pts: [M, C] }];
  const ts = bridgeChains(three, [], () => false);
  const len = (pts: LngLat[]) => pts.slice(1).reduce((s, p, i) => s + distM(pts[i], p), 0);
  const total = three.reduce((s, p) => s + len(p.pts), 0);
  check(ts.length === 2, `three pieces meeting at a switch: two bridges (${ts.length})`);
  check(near(ts.reduce((s, b) => s + b.along[b.along.length - 1], 0), total), 'no piece lost or used twice');
  const branch = ts.find((b) => b.pts.length === 2 && (same(b.pts[0], M) || same(b.pts[1], M)))!;
  check(!!branch && (same(branch.pts[0], M) ? !branch.solidA && branch.solidB : !branch.solidB && branch.solidA),
    'the branch: its end at the switch on no solid ground (the valley under the deck), its other end solid');
  const other = bridgeChains([{ cls: 'rail', pts: [A, M] }, { cls: 'minor', pts: [M, B] }], [], () => false);
  check(other.length === 2 && other.every((b) => same(b.pts[0], M) ? !b.solidA : same(b.pts[1], M) ? !b.solidB : false),
    'where a bridge of another class goes on: no solid ground there');
  // a piece shorter than the join: the end nearer is the one joined
  const P: LngLat = [M[0] + 0.6 * kx, M[1]];
  const short = bridgeChains([{ cls: 'rail', pts: [A, M] }, { cls: 'rail', pts: [P, M] }], [], () => false);
  check(short.length === 1 && same(short[0].pts[short[0].pts.length - 1], P), 'a piece shorter than the join: joined at its nearer end');
  check(bridgeChains([{ cls: 'rail', pts: [A, A, M] }], [], () => false)[0].pts.length === 2, 'a point twice in a row: once');
}
console.log('the bridge a point is on');
{
  const ns = bridgeChains([{ cls: 'rail', pts: [[7.0015, 45.999], [7.0015, 46.0005]] }], [], () => false);
  const ew = bridgeChains(cut, [], () => false);
  const all = [...ns, ...ew];
  const ewb = ew[0], fromA = same(ewb.pts[0], A);
  const p: LngLat = [7.0005, 46 + 3 * ky], east = (q: LngLat): LngLat => [q[0] + 10 * kx, q[1]];
  const hit = nearestBridge(all, p, p, east(p));
  const sA = distM(A, [7.0005, 46]);
  check(hit?.bridge === ewb && near(hit.s, fromA ? sA : distM(A, B) - sA, 0.1), `the bridge it runs along, and how far along (${hit?.s.toFixed(1)} m)`);
  check(nearestBridge(all, p, p, [p[0], p[1] + 10 * ky]) === null, 'not one it crosses at 90°');
  check(nearestBridge(all, p, p, p)?.bridge === ewb, 'no way (a = b): the nearest');
  const off: LngLat = [7.0005, 46 + 10 * ky];
  check(nearestBridge(all, off, off, east(off)) === null, 'not one 10 m off');
  check(nearestBridge(all, off, off, east(off), 12)?.bridge === ewb, '…unless within 12 m');
  const past: LngLat = [B[0] + 5 * kx, 46], before: LngLat = [A[0] - 5 * kx, 46];
  const endB = fromA ? distM(A, B) : 0, endA = fromA ? 0 : distM(A, B);
  check(near(nearestBridge(all, past, past, east(past))?.s, endB), 'past one end: at that end');
  check(near(nearestBridge(all, before, before, east(before))?.s, endA), 'past the other: at that one');
  const onNs: LngLat = [7.0015 + 2 * kx, 45.9995];
  check(nearestBridge(all, onNs, onNs, [onNs[0], onNs[1] - 10 * ky])?.bridge === ns[0], 'the other bridge, going the other way along it');
}
console.log('cutting lines to a box');
{
  const str = (parts: LngLat[][]) => JSON.stringify(parts);
  check(str(clipToBox([[-1, 0.5], [2, 0.5]], [0, 0, 1, 1])) === str([[[0, 0.5], [1, 0.5]]]), 'a line through a box: the part inside');
  const out = clipToBox([[0.5, 0.5], [2, 0.5], [2, 0.7], [0.5, 0.7]], [0, 0, 1, 1]);
  check(str(out) === str([[[0.5, 0.5], [1, 0.5]], [[1, 0.7], [0.5, 0.7]]]), 'leaving and coming back: two parts');
  check(clipToBox([[2, 2], [3, 3]], [0, 0, 1, 1]).length === 0, 'all outside: nothing');
  const box: [number, number, number, number] = [7, 46, 7.01, 46.01];
  const geo = clipToBox([[6.99, 46.005], [7.005, 46.005], [7.005, 46.02]], box);
  check(geo.length === 1 && same(geo[0][0], [7, 46.005]) && near(geo[0][2][1], 46.01, 1e-12), `a box of degrees (${str(geo)})`);
  check(str(clipToBox([[100, 100], [200, 100]], [0, 0, 4096, 4096])) === str([[[100, 100], [200, 100]]]), 'inside a tile: as it is');
}

console.log(`\n${passed} passed, ${failed} failed`);
if (failed) process.exit(1);
