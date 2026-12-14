// Tests for src/compass.ts: where the phone faces, and how wide the blue dot's beam is (src/app/heading.ts).
//
//   node tools/test_compass.mts
import { CompassFilter, cameraNow, cameraReading, courseOf, onCompass, SPREAD_MIN, angDiff, compassOff, compassReading, declination } from '../src/compass.ts';
import { bearingDeg } from '../src/geo.ts';

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };
const near = (a: number | null | undefined, b: number, tol = 0.5) => a != null && Math.abs(angDiff(a, b)) <= tol;
const w3c = (alpha: number, beta: number, gamma: number, absolute = true) => ({ alpha, beta, gamma, absolute });

console.log('Direction (W3C angles, Android)');
check(near(compassReading(w3c(0, 0, 0))?.deg, 0), 'flat, top to the north → 0°');
check(near(compassReading(w3c(90, 0, 0))?.deg, 270), 'flat, turned a quarter left (α 90) → 270°');
check(near(compassReading(w3c(300, 0, 0))?.deg, 60), 'flat, α 300 → 60°');
check(near(compassReading(w3c(0, 45, 0))?.deg, 0), 'tilted towards you → where its top points');
check(near(compassReading(w3c(0, 90, 0))?.deg, 0), 'upright → where the camera looks (the same way)');
check(near(compassReading(w3c(0, 120, 0))?.deg, 0), 'past upright → still where the camera looks, not behind you');
check(near(compassReading(w3c(0, 0, 0), 90)?.deg, 90), 'flat in landscape (screen turned 90°) → the top of the screen');
check(near(compassReading(w3c(0, 0, 0), 270)?.deg, 270), 'flat in the other landscape → 270°');
check(compassReading(w3c(0, 180, 0)) == null, 'screen down, camera at the sky → none');
check(compassReading(w3c(0, -55, 0)) == null, 'tilted 55° away (top down, screen up): you could be on either side → none');
check(near(compassReading(w3c(0, -10, 0))?.deg, 0), 'nearly flat, top slightly down → still the top');
check(near(compassReading(w3c(0, -90, 0))?.deg, 180), 'upright upside down, screen to the north → you look south');
check(near(compassReading(w3c(0, 0, 90), 270)?.deg, 270), 'upright on its side (landscape), screen to the east → you look west');
// tilting the phone without turning it never flips the direction
let flips = 0, prev: number | null = null;
for (let b = -180; b <= 180; b += 1) {
  const r = compassReading(w3c(30, b, 0));
  if (r && prev != null && Math.abs(angDiff(r.deg, prev)) > 5) flips++;
  prev = r ? r.deg : null;
}
check(flips === 0, `tilting from −180° to 180° (α 30): no jump between neighbouring readings (${flips})`);
check(near(compassReading(w3c(0, -65, 0))?.deg, compassReading(w3c(0, -67, 0))!.deg, 2), 'β −65° and −67° agree');
check(compassReading(w3c(0, 0, 0, false)) == null, 'not relative to north → none');
check(compassReading({ alpha: 0, beta: 0, gamma: 0 }) == null, 'absolute unknown (iOS without a compass heading) → none');
check(near(compassReading(w3c(0, 0, 30))?.deg, 0, 5), 'flat, wrist rolled 30° → within 5° of the top');
check(near(compassReading(w3c(0, 35, 20))?.deg, 0, 8), 'reading tilt with a 20° roll → within 8° of the top');
check(compassReading({ alpha: null, beta: null, gamma: null }) == null, 'no angles → none');

console.log('Direction (iOS)');
const ios = (h: number, acc: number) => ({ alpha: 10, beta: 0, gamma: 0, webkitCompassHeading: h, webkitCompassAccuracy: acc });
check(near(compassReading(ios(100, 15))?.deg, 100) && compassReading(ios(100, 15))!.acc === 15, 'heading and its accuracy as reported');
check(near(compassReading(ios(300, 15), 90)?.deg, 30), 'turned screen corrects it');
check(compassReading({ ...ios(0, -1) }) == null && compassOff(ios(0, -1)), 'accuracy −1 (no compass: heading 0) → none, and off');

console.log('Beam');
const run = (readings: [number, number | null][], dt = 50) => {
  const f = new CompassFilter();
  readings.forEach(([deg, acc], i) => f.update({ deg, acc }, i * dt));
  return f;
};
const steady = run(Array.from({ length: 200 }, () => [80, 8] as [number, number]));
check(near(steady.deg, 80) && Math.abs(steady.spread - SPREAD_MIN) < 0.5, `steady, sure phone → narrowest beam (${steady.spread.toFixed(1)}°)`);
const unsure = run(Array.from({ length: 200 }, () => [80, 45] as [number, number]));
check(Math.abs(unsure.spread - 45) < 1, `reported ±45° → 45° each side (${unsure.spread.toFixed(1)}°)`);
const unknown = run(Array.from({ length: 200 }, () => [80, null] as [number, null]));
check(unknown.spread > 20 && unknown.spread < 25, `Android, steady → ~22° (${unknown.spread.toFixed(1)}°)`);
const noisy = run(Array.from({ length: 200 }, (_, i) => [80 + (i % 2 ? 35 : -35), 8] as [number, number]));
check(noisy.spread > 40, `readings jumping ±35° → wide, whatever is reported (${noisy.spread.toFixed(1)}°)`);
const wrap = run(Array.from({ length: 60 }, (_, i) => [i < 20 ? 350 : 10, 8] as [number, number]));
check(near(wrap.deg, 10, 1), `350° → 10° turns through north (${wrap.deg!.toFixed(1)}°)`);
const mid = run([[350, 8], [10, 8]]);
check(near(mid.deg, 355), `one step 350° → 10° goes a quarter of the way: 355° (${mid.deg!.toFixed(1)}°)`);
const f = run([[0, 8], [0, 8]]);
f.update({ deg: 180, acc: 8 }, 10000);
check(near(f.deg, 180), 'after a pause, starts again from the new reading');

console.log('True north');
const at2026 = Date.UTC(2026, 10, 25);
// NOAA's World Magnetic Model 2025, late 2026 (tools/wmm_declination.py)
check(near(declination(7.44, 46.95, at2026), 3.40, 0.1), `Bern, late 2026: 3.4° (${declination(7.44, 46.95, at2026).toFixed(2)}°)`);
check(near(declination(6.14, 46.2, at2026), 3.08, 0.1), 'Geneva: 3.1°');
check(near(declination(9.37, 47.42, at2026), 3.85, 0.1), 'St. Gallen: 3.8°');
check(near(declination(7.44, 46.95, Date.UTC(2029, 0, 1)), 3.66, 0.1), 'Bern, 2029: 3.7°');
check(near(declination(16.37, 48.21, at2026), 5.39, 0.1), 'Wien: 5.4°');
check(near(declination(13.4, 52.52, at2026), 5.20, 0.1), 'Berlin: 5.2°');
check(near(declination(10.0, 53.55, at2026), 4.34, 0.1), 'Hamburg: 4.3°');
check(near(declination(6.96, 50.94, at2026), 3.37, 0.1), 'Köln: 3.4°');
check(near(declination(9.43, 54.78, at2026), 4.23, 0.1), 'Flensburg: 4.2°');

console.log('Where the camera looks (Scan, AR)');
{
  const cam = (alpha: number, beta: number, gamma: number) => cameraReading({ alpha, beta, gamma, absolute: true });
  check(near(cam(0, 90, 0)?.deg, 0) && near(cam(270, 90, 0)?.deg, 90), 'upright, camera to the north → 0°; turned to the east → 90°');
  check(cam(0, 0, 0) == null, 'lying flat (the camera looks at the ground): none');
  check(cameraReading({ alpha: 10, beta: 90, gamma: 0, absolute: false }) == null, 'not relative to north: none');
  const steep = cam(0, 25, 0);
  check(near(steep?.deg, 0) && steep!.up! < -0.85 && near(cam(0, 90, 0)?.up, 0),
    `looking steeply down: still a direction (AR), and how far down (Scan leaves it out): up ${steep?.up?.toFixed(2)}`);
  const r = compassReading({ alpha: 0, beta: 35, gamma: 20, absolute: true }), c = cam(0, 35, 20);
  check(!!r && !!c && Math.abs(angDiff(r.deg, c.deg)) > 10, `tilted and rolled: the camera's own direction, not the map's blend (${c?.deg.toFixed(0)}° vs ${r?.deg.toFixed(0)}°)`);
  const ios = (beta: number, acc: number) => cameraReading({ alpha: 0, beta, gamma: 0, webkitCompassHeading: 100, webkitCompassAccuracy: acc }, 90);
  check(near(ios(80, 15)?.deg, 190) && ios(80, 15)!.acc === 15 && ios(10, 15)!.acc === 60 && ios(80, -1) == null,
    'iOS: its heading turned with the screen; flat: ±60°; needing calibration: none');
}

console.log('Direction you go (GPS)');
const east = (m: number): [number, number] => [7.44 + m / (111320 * Math.cos(46.95 * Math.PI / 180)), 46.95];
const north = (m: number): [number, number] => [7.44, 46.95 + m / 110540];
check(near(bearingDeg(east(0), east(100)), 90) && near(bearingDeg(north(0), north(100)), 0) && near(bearingDeg(north(100), north(0)), 180), 'bearing: east 90°, north 0°, south 180°');
{
  // the beam's need (src/app/heading.ts): over up to 30 s, fixes within 30 m, 8 m apart; the phone's course from 1 m/s
  const need = { withinMs: 30000, maxAcc: 30, minM: 8, courseMinV: 1 };
  type F = { ll: [number, number]; acc: number; t: number; speed?: number | null; course?: number | null };
  const fix = (ll: [number, number], acc: number, t: number, course: number | null = null, speed: number | null = null): F => ({ ll, acc, t, course, speed });
  const walk = [fix(north(0), 5, 0), fix(north(6), 5, 4000)];
  check(courseOf(walk, need) == null, 'moved 6 m with fixes ±5 m: not yet clearly anywhere → none');
  const k = courseOf([...walk, fix(north(14), 5, 9000)], need);
  check(near(k?.deg, 0) && k!.spread >= 12 && k!.spread <= 45 && k!.at === 9000, `moved 14 m north, no course from the phone → 0° (±${k?.spread.toFixed(0)}°)`);
  const p = courseOf([...walk, fix(north(14), 5, 11000, 270, 1.3)], need);
  check(near(p?.deg, 270) && p!.spread === 25, 'the phone says 270° at 1.3 m/s → 270°');
  check(near(courseOf([fix(north(0), 80, 0, 90, 20)], need)?.deg, 90), 'the phone\'s course counts from a rough fix too (inside a train)');
  check(courseOf([fix(east(0), 40, 0), fix(east(50), 40, 5000)], need) == null, 'fixes ±40 m: too rough → none');
  check(courseOf([fix(east(0), 5, 0), fix(east(20), 5, 60000)], need) == null, 'the earlier fix a minute old → none');
  const o = courseOf([fix(east(0), 80, 0, null, 0), fix(east(0), 5, 2000), fix(east(15), 5, 12000)], need);
  check(near(o?.deg, 90), 'a rough fix indoors is not measured from: 15 m east once outside → 90°');
  const turn = courseOf([fix(east(0), 5, 0), fix(east(40), 5, 20000), fix([east(40)[0], north(15)[1]], 5, 30000)], need);
  check(near(turn?.deg, 0), 'round a corner: from the newest fix clearly behind, not the oldest');
}

console.log('The live compass (a made-up page)');
{
  let fire: (e: object) => void = () => {};
  Object.assign(globalThis, {
    DeviceOrientationEvent: function () {}, document: { hidden: false, addEventListener() {} },
    addEventListener: (type: string, fn: (e: object) => void) => { if (type === 'deviceorientationabsolute') fire = fn; },
    removeEventListener() {},
  });
  const stop = onCompass(() => {});
  const ev = (alpha: number, beta: number) => fire({ type: 'deviceorientationabsolute', alpha, beta, gamma: 0, absolute: true });
  for (let i = 0; i < 5; i++) ev(270, 90); // upright, the camera to the east
  const before = cameraNow(true)!.deg;
  for (let i = 0; i < 5; i++) ev(0, 25); // steeply down, to the north
  check(Math.abs(angDiff(cameraNow(true)!.deg, before)) < 0.01 && Math.abs(angDiff(cameraNow()!.deg, before)) > 20,
    `looking steeply down: AR's camera direction follows it (${cameraNow()!.deg.toFixed(0)}°), Scan's stays (${before.toFixed(0)}°)`);
  stop();
}

console.log(`\n${passed} passed, ${failed} failed`);
if (failed) process.exit(1);
