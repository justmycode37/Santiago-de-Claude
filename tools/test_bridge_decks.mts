// Tests for joining the base map's bridge pieces into whole bridges and finding the one a point lies on
// (src/bridge-decks.ts), and giving them the real deck heights of bridges/. Offline; exit code 1 on any failure.
//
//   node tools/test_bridge_decks.mts
import { bridgeChains, clipToBox, decodeBridges, deckFloor, groupBridges, matchReal, memberDeck, nearestBridge, widthOf, type RealBridgeFile } from '../src/bridge-decks.ts';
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
console.log('real bridges (bridges/)');
{
  // as tools/build_bridges.py writes them: the first point lon·1e6, lat·1e6, h·10, then differences
  const enc = (pts: [number, number, number][]) => {
    const q = pts.map(([x, y, h]) => [Math.round(x * 1e6), Math.round(y * 1e6), Math.round(h * 10)]);
    return q.flatMap((v, k) => (k ? v.map((c, j) => c - q[k - 1][j]) : v));
  };
  // a curved viaduct: a quarter circle of 200 m radius round (7, 46), rising 10 m from 600 m over the ellipsoid
  const R = 200, arc = (n: number) => Array.from({ length: n + 1 }, (_, k) => {
    const t = (k / n) * Math.PI / 2;
    return [7 + R * Math.cos(t) * kx, 46 + R * Math.sin(t) * ky, 600 + 10 * k / n] as [number, number, number];
  });
  const file: RealBridgeFile = { bridges: [
    { i: 1, c: 'rail', s: 'arch', p: enc(arc(24)) },
    // a road bridge alongside a straight one, 12 m to the north
    { i: 2, c: 'road', s: 'beam', p: enc([[7.01, 46 + 12 * ky, 500], [7.01 + 100 * kx, 46 + 12 * ky, 504]]) },
    { i: 3, c: 'other', p: enc([[7.02, 46, 1]]) },
  ] };
  const reals = decodeBridges(file);
  check(reals.length === 2, `decoded, the one of a single point left out (${reals.length})`);
  const [r] = reals;
  check(r.i === 1 && r.c === 'rail' && r.s === 'arch' && reals[1].s === 'beam', 'its id, class and structure');
  check(near(r.pts[24][0], 7, 1e-6) && near(r.pts[24][1], 46 + R * ky, 1e-6) && near(r.h[0], 600) && near(r.h[24], 610), 'its points and heights');
  check(near(r.along[24], (Math.PI / 2) * R, 0.5) && near(r.box[3], 46 + R * ky, 1e-6), `metres along it (${r.along[24].toFixed(1)}), its box`);

  // the base map's bridge on it: the same arc in 6 points (its chords up to 3 m inside the arc), the other way round
  const chain = (pts: LngLat[], cls = 'minor') => bridgeChains([{ cls, pts }], [], () => false)[0];
  const curved = chain(arc(5).reverse().map(([x, y]) => [x, y]), 'rail');
  matchReal(curved, reals);
  check(!!curved.real && curved.real.length === 6 && near(curved.real[0], 610, 0.05) && near(curved.real[5], 600, 0.05),
    `a curved bridge: its heights at its points (${curved.real && [...curved.real].map((h) => h.toFixed(1)).join(' ')})`);
  check(curved.structure === 'arch', 'its structure');
  // the base map's railway on the road bridge: not its; a tram there: its
  const onRoad = (cls: string) => chain([[7.01, 46 + 12 * ky], [7.01 + 50 * kx, 46 + 12 * ky], [7.01 + 100 * kx, 46 + 12 * ky]], cls);
  const railOn = onRoad('rail'), tramOn = onRoad('transit'), roadOnRail = chain(arc(5).map(([x, y]) => [x, y]), 'minor');
  matchReal(railOn, reals); matchReal(tramOn, reals); matchReal(roadOnRail, reals);
  check(railOn.real === null && !!tramOn.real && roadOnRail.real === null, 'a railway on a road bridge, a road on a railway\'s: not matched; a tram: matched');
  // a railway bridge 12 m off the road bridge: not on it
  const beside = chain([[7.01, 46], [7.01 + 50 * kx, 46], [7.01 + 100 * kx, 46]]);
  matchReal(beside, reals);
  check(beside.real === null && beside.structure === undefined, 'a parallel bridge 12 m off: not matched');
  // …but one 3 m off is
  const close = chain([[7.01, 46 + 9 * ky], [7.01 + 50 * kx, 46 + 9 * ky], [7.01 + 100 * kx, 46 + 9 * ky]]);
  matchReal(close, reals);
  check(!!close.real && near(close.real[1], 502) && close.structure === 'beam', 'one 3 m off: matched, interpolated along the real one');
  // across it: not on it
  const across = chain([[7.01 + 50 * kx, 46 - 50 * ky], [7.01 + 50 * kx, 46 + 12 * ky], [7.01 + 50 * kx, 46 + 60 * ky]]);
  matchReal(across, reals);
  check(across.real === null, 'one crossing it: not matched');
  // partly on it: 4 of 5 points (80 %) on the road bridge, the last 40 m past its end
  const part = chain([0, 25, 50, 100, 140].map((m) => [7.01 + m * kx, 46 + 12 * ky] as LngLat));
  matchReal(part, reals);
  const first = same(part.pts[0], [7.01, 46 + 12 * ky]);
  const h = part.real && (first ? [...part.real] : [...part.real].reverse());
  check(!!h && near(h[0], 500) && near(h[2], 502) && near(h[3], 504) && near(h[4], 504), `a partial match: the point off it at the last height (${h?.map((v) => v.toFixed(1)).join(' ')})`);
  // only 3 of 6 on it: none
  const half = chain([0, 50, 100, 140, 180, 220].map((m) => [7.01 + m * kx, 46 + 12 * ky] as LngLat));
  matchReal(half, reals);
  check(half.real === null, 'half on it: not matched');
  // a gap in the middle filled along the bridge
  const gap = chain([0, 25, 50, 75, 100].map((m, k) => [7.01 + m * kx, 46 + (k === 2 ? 30 : 12) * ky] as LngLat));
  matchReal(gap, reals);
  const gh = gap.real && (same(gap.pts[0], [7.01, 46 + 12 * ky]) ? [...gap.real] : [...gap.real].reverse());
  check(!!gh && near(gh[2], 502, 0.1), `a point off it between two on it: between their heights (${gh?.[2].toFixed(2)})`);
  const kept = close.real;
  matchReal(close, reals);
  check(close.real === kept, 'matched again to the same heights: the same array (its mesh is kept)');
  matchReal(curved, []);
  check(curved.real === null, 'no real bridges: none');
}
console.log('grouping the lines of one structure');
{
  // in metres east (x) and north (y) of (7, 46)
  const at = (x: number, y: number): LngLat => [7 + x * kx, 46 + y * ky];
  const line = (cls: string, ...xy: [number, number][]) => bridgeChains([{ cls, pts: xy.map(([x, y]) => at(x, y)) }], [], () => false)[0];
  check(widthOf('rail') === 5 && widthOf('transit') === 4 && widthOf('secondary') === 7 && widthOf('footway') === 3.4, 'deck widths');
  // two carriageways (each 7 m wide) with 2 m between their decks: centres 9 m apart
  const east = line('secondary', [0, 0], [100, 0], [200, 0]), west = line('secondary', [20, 9], [170, 9]);
  groupBridges([east, west]);
  check(!!east.group && east.group === west.group && east.group.members.length === 2, 'two carriageways side by side: one group');
  check(east.group?.spine === east && near(west.widen, 1, 0.05) && near(east.widen, 1, 0.05), `the longer the spine, each widened by about half the gap (${west.widen?.toFixed(2)} m)`);
  check(!!west.spineS && near(west.spineS[0], 20, 0.1) && near(west.spineS[1], 170, 0.1) && near(east.spineS?.[2], 200, 1e-9), `each point's metres along the spine (${west.spineS && [...west.spineS].map((v) => v.toFixed(1))})`);
  groupBridges([east]);
  check(!east.group && east.widen === undefined && east.spineS === undefined, 'grouped again alone: what was set is cleared');

  const rail = line('rail', [0, 0], [200, 0]), road = line('secondary', [0, 20], [200, 20]);
  groupBridges([rail, road]);
  check(!rail.group && !road.group, 'a road bridge 20 m off a railway\'s: not grouped');
  const across = line('secondary', [100, -100], [100, 100]);
  groupBridges([rail, across]);
  check(!rail.group && !across.group, 'crossing bridges: not grouped');

  const a = line('secondary', [0, 0], [200, 0]), b = line('secondary', [0, 9], [200, 9]);
  a.real = new Float64Array(2).fill(500); b.real = new Float64Array(2).fill(505);
  groupBridges([a, b]);
  check(!a.group && !b.group, 'both measured, 5 m apart in height: not grouped');
  b.real = new Float64Array(2).fill(501);
  groupBridges([a, b]);
  check(!!a.group && a.group === b.group, '…1 m apart: grouped');

  // a slip road alongside for 120 m, then off to the north-east
  const main = line('secondary', [0, 0], [150, 0], [300, 0]), slip = line('secondary', [0, 9], [60, 9], [120, 9], [200, 60]);
  groupBridges([main, slip]);
  const ss = slip.spineS;
  check(!!slip.group && slip.group.spine === main, 'a branch that leaves at one end: grouped');
  check(!!ss && near(ss[1], 60, 0.1) && near(ss[2], 120, 0.1) && Number.isNaN(ss[3]), `its far point off the spine (${ss && [...ss].map((v) => v.toFixed(1))})`);
  // one turning off sharply: the point it turns at is still on the spine
  const main2 = line('secondary', [0, 0], [300, 0]), sharp = line('secondary', [0, 9], [100, 9], [110, 80]);
  groupBridges([main2, sharp]);
  const sh = sharp.spineS;
  check(!!sh && near(sh[0], 0, 0.1) && near(sh[1], 100, 0.1) && Number.isNaN(sh[2]), `a sharp turn off: the turning point along the spine (${sh && [...sh].map((v) => v.toFixed(1))})`);
  // the measured one the spine, though shorter
  const measured = line('secondary', [0, 0], [200, 0]), longer = line('footway', [0, 6], [205, 6]);
  measured.real = new Float64Array(2).fill(500);
  groupBridges([measured, longer]);
  check(measured.group?.spine === measured, 'a measured bridge beside a longer unmeasured one: the measured one is the spine');

  // a road, the tram tracks beside it and a footway beyond: one structure, the footway along the road too
  const r = line('secondary', [0, 0], [200, 0]), tram = line('transit', [0, 6.5], [180, 6.5]), foot = line('footway', [10, 11.2], [190, 11.2]);
  r.structure = 'arch'; tram.structure = 'arch'; foot.structure = 'beam';
  groupBridges([foot, r, tram]);
  check(!!r.group && r.group === tram.group && r.group === foot.group && r.group.spine === r, 'road, tram and footway: one group');
  check(r.group?.structure === 'arch', 'its structure: the one most of them have');
  check(!!foot.spineS && near(foot.spineS[0], 10, 0.1) && near(foot.spineS[1], 190, 0.1), 'the footway, two lines off: along the spine');
  check(near(r.widen, 0.5, 0.05) && near(foot.widen, 0.5, 0.05), `widened by half the gap to the nearest (${r.widen?.toFixed(2)}, ${foot.widen?.toFixed(2)})`);
  check(groupBridges([]) === undefined && (groupBridges([r]), !r.group), 'none, or one: no group');
}
console.log('a grouped bridge\'s deck');
{
  const own = () => 0, spine = (s: number) => s;
  const all = memberDeck([0, 50, 100], Float64Array.of(100, 50, 0), own, spine);
  check(near(all(10), 90) && near(all(100), 0), 'all along the spine: the spine\'s deck where its points lie, the other way round');
  const branch = memberDeck([0, 50, 100], Float64Array.of(0, 50, NaN), own, () => 10);
  check(near(branch(20), 10) && near(branch(40), 10) && near(branch(45), 5) && near(branch(50), 0) && near(branch(75), 0),
    `leaving the spine: back to its own over 10 m (${[20, 40, 45, 48, 50, 75].map((s) => branch(s).toFixed(1))})`);
  const none = memberDeck([0, 50], Float64Array.of(NaN, NaN), own, spine);
  check(none === own, 'nowhere along the spine: its own');
  const ends = memberDeck([0, 50, 100], Float64Array.of(NaN, 50, 100), own, () => 10);
  check(near(ends(-5), 0) && near(ends(55), 5) && near(ends(120), 10), 'before its first point, off the spine: its own; past its last, along it: the spine\'s');
}
console.log('a deck\'s floor over the ground');
{
  const floor = deckFloor([0, 5, 10, 15], [100, 0, 110, 0], 0.5);
  check([0, 2.5, 5, 10, 15].every((s) => Number.isFinite(floor(s))), 'ground not come in at some samples: no NaN');
  check(near(floor(0), 100.5) && near(floor(5), 105.5) && near(floor(15), 110.5), 'those left out: the floor runs on from those beside them');
  check(deckFloor([0, 10], [0, 0], 0.5)(5) === -Infinity, 'no ground at all: no floor');
  check(Math.max(42, deckFloor([0, 10], [0, 0], 0.5)(5)) === 42, '…and the deck as it is');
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
