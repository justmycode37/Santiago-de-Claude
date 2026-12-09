// Two fingers on the map (src/pinch-twist.ts): a pinch zooms without turning the map; a deliberate twist turns it.
// Offline; exit code 1 on any failure.
//
//   node tools/test_pinch_twist.mts
import { TWIST_DEG, ZOOM_LOCK, needDeg, turnDeg, twistStarts, type FingerVector, type Twist } from '../src/pinch-twist.ts';

let passed = 0, failed = 0;
const check = (ok: unknown, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };
/** Fingers `len` px apart at `deg` degrees. */
const v = (len: number, deg: number): FingerVector => ({ x: len * Math.cos(deg * Math.PI / 180), y: len * Math.sin(deg * Math.PI / 180) });
/** A gesture from `from`, through `steps`: the step at which the map starts turning, or -1. */
function run(from: FingerVector, steps: FingerVector[]) {
  const t: Twist = { start: from, zoomed: false };
  return steps.findIndex((s) => twistStarts(t, s));
}
const path = (len0: number, len1: number, deg1: number, n = 20) =>
  Array.from({ length: n }, (_, i) => v(len0 + (len1 - len0) * (i + 1) / n, deg1 * (i + 1) / n));

console.log('the angle');
check(Math.abs(turnDeg(v(100, 0), v(100, 30)) - 30) < 1e-9, '30° one way');
check(Math.abs(turnDeg(v(100, 30), v(100, 0)) + 30) < 1e-9, '30° the other');
check(Math.abs(Math.abs(turnDeg(v(100, 170), v(100, -170))) - 20) < 1e-9, 'across ±180°: 20°');

console.log('pinches that only zoom');
check(run(v(200, 0), path(200, 500, 15)) === -1, 'spread to 2.5×, turning 15° on the way: no turn');
check(run(v(400, 0), path(400, 150, -18)) === -1, 'pinch to 0.4×, turning 18°: no turn');
check(run(v(200, 0), path(200, 600, 40)) === -1, 'a wide spread that turns 40° along the way, but zooms first: no turn');
check(run(v(300, 0), [v(300, 10), v(300, 19.5)]) === -1, `fingers turning ${19.5}° without zooming: not yet`);

console.log('deliberate twists');
check(run(v(300, 0), path(300, 310, 60)) >= 0, 'a 60° twist at the same spread turns');
check(run(v(300, 0), path(300, 310, 60)) === Math.ceil(TWIST_DEG / 3) - 1, `starting at ${TWIST_DEG}°`);
check(run(v(120, 0), path(120, 130, -45)) >= 0, 'fingers close together, a 45° twist the other way');
check(run(v(300, 0), [v(330, 5), v(345, 22)]) === 1, 'a twist with a little zoom (below the lock) still turns');

console.log('fingers close together need more turning (25 px along their circle, as MapLibre)');
check(Math.abs(needDeg(60) - 47.75) < 0.01, '48° for fingers 60 px apart');
check(needDeg(300) === TWIST_DEG, `${TWIST_DEG}° for fingers 300 px apart`);
check(run(v(60, 0), [{ x: 68, y: 26 }]) === -1, 'a zoom-in starting 60 px apart that wobbles 21°: no turn');
check(run(v(60, 0), path(60, 64, 55)) >= 0, 'a real twist 60 px apart (55°) turns');

console.log('a slow twist whose fingers drift apart');
check(run(v(100, 0), [v(114, 10), v(128, 19), v(128, 40), v(128, 60)]) === 2, 'spreading 28 % while already turning 19°: turns at 40°');

console.log('a pinch that zoomed, then twists');
const t: Twist = { start: v(200, 0), zoomed: false };
check(!twistStarts(t, v(200 * 2 ** ZOOM_LOCK + 1, 3)), 'zoomed past the lock');
check(t.zoomed, '…which is remembered');
check(!twistStarts(t, v(260, 90)), 'a 90° twist later in the same gesture: still no turn');

console.log('fingers that touched close together and spread into a twist');
check(run(v(50, 0), [v(55, 12), v(120, 20), v(200, 50)]) === 2, 'touching 50 px apart, spreading to 200 px: a 50° twist turns');
check(Math.abs(needDeg(200) - TWIST_DEG) < 1e-9 && needDeg(10) === 90, 'what the spread now asks, never over 90°');
console.log('a twist that swings back past where it started');
check(run(v(200, 0), [v(220, 15), v(300, 12), v(300, 0), v(300, -60)]) === 3, 'turned 15°, spread, back through 0°, then 60° the other way: turns');

console.log('nothing to measure');
check(!twistStarts({ start: { x: 0, y: 0 }, zoomed: false }, v(100, 45)), 'fingers on the same spot at first');
check(!twistStarts({ start: v(100, 0), zoomed: false }, { x: 0, y: 0 }), 'fingers on the same spot now');

console.log(failed ? `\n${failed} of ${passed + failed} failed` : `\nAll ${passed} passed`);
if (failed) process.exit(1);
