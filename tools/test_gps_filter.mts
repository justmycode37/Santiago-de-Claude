// Tests for steadying coarse GPS fixes (src/gps-filter.ts), on made-up fixes around Bern. Offline; exit code 1 on any
// failure.
//
//   node tools/test_gps_filter.mts
import { GpsFilter, GPS_FILTER } from '../src/gps-filter.ts';

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };

const O: LngLat = [7.4405, 46.9485];
const KX = 111195 * Math.cos(O[1] * Math.PI / 180), KY = 111195;
const at = (e: number, n: number): LngLat => [O[0] + e / KX, O[1] + n / KY];
const en = (p: LngLat): [number, number] => [(p[0] - O[0]) * KX, (p[1] - O[1]) * KY];
const off = (p: LngLat, e: number, n: number) => { const [x, y] = en(p); return Math.hypot(x - e, y - n); };
let seed = 11;
const rnd = () => { seed = (seed * 16807) % 2147483647; return seed / 2147483647 - 0.5; };

console.log('precise fixes: as they are');
{
  const f = new GpsFilter();
  let same = true;
  for (let k = 0; k < 20; k++) {
    const ll = at(k * 1.4 + rnd() * 6, rnd() * 6), r = f.update({ ll, acc: 8, t: k * 1000 });
    same &&= r.raw && r.taken && r.ll === ll && r.acc === 8;
  }
  const jump = f.update({ ll: at(800, 0), acc: 10, t: 20000 });
  check(same, 'each precise fix is where you are, as accurate as it says');
  check(jump.raw && off(jump.ll, 800, 0) < 0.01, 'a precise fix far off is taken too (tracking weighs a jump, as before)');
}

console.log('coarse fixes among precise ones');
{
  const f = new GpsFilter();
  let worst = 0, worstAcc = Infinity;
  for (let k = 0; k < 60; k++) {
    // standing at (0, 0): a 10 m fix every other second, a 150 m one (from the mobile network, 100 m out) between
    const coarse = k % 2 === 1;
    const r = f.update({ ll: coarse ? at(100 * Math.sin(k), 100 * Math.cos(k)) : at(rnd() * 8, rnd() * 8), acc: coarse ? 150 : 10, t: k * 1000 });
    if (coarse) { worst = Math.max(worst, off(r.ll, 0, 0)); worstAcc = Math.min(worstAcc, r.acc); }
  }
  check(worst < 15, `a 150 m fix 100 m out between 10 m ones moves you ${worst.toFixed(1)} m at most`);
  check(worstAcc < 30, `and you stay about as sure as the precise ones made you (${worstAcc.toFixed(1)} m)`);
}

console.log('only coarse fixes, standing');
{
  const f = new GpsFilter();
  const raw: number[] = [], kept: number[] = [];
  let floorOk = true;
  for (let k = 0; k < 90; k++) {
    const ll = at(rnd() * 120, rnd() * 120), r = f.update({ ll, acc: 70, t: k * 1000, speed: 0 });
    if (k > 10) { raw.push(off(ll, 0, 0)); kept.push(off(r.ll, 0, 0)); }
    floorOk &&= r.acc >= GPS_FILTER.MIN_M && r.acc <= 70 + 1e-9;
  }
  const mean = (xs: number[]) => xs.reduce((a, b) => a + b, 0) / xs.length;
  check(mean(kept) < mean(raw) / 2, `70 m fixes scattered ±60 m: you wander ${mean(kept).toFixed(0)} m on average, the fixes ${mean(raw).toFixed(0)} m`);
  check(floorOk, 'how sure: never surer than the floor, never less sure than a fix');
}

console.log('coarse fixes, walking, then a turn');
{
  const f = new GpsFilter();
  let worst = 0;
  // 1.4 m/s east for 60 s, then north for 40 s; 40 m fixes ±25 m off, a fix a second
  for (let k = 0; k <= 100; k++) {
    const [e, n] = k <= 60 ? [1.4 * k, 0] : [84, 1.4 * (k - 60)];
    const r = f.update({ ll: at(e + rnd() * 50, n + rnd() * 50), acc: 40, t: k * 1000, speed: 1.4 });
    if (k > 5) worst = Math.max(worst, off(r.ll, e, n));
  }
  check(worst < 40, `walking with 40 m fixes, round a corner: never more than ${worst.toFixed(0)} m from where you are (fixes up to 35 m out)`);
}

console.log('on a train: coarse fixes keep up');
{
  const f = new GpsFilter();
  let worst = 0;
  for (let k = 0; k <= 120; k++) {
    const e = 30 * k, r = f.update({ ll: at(e + rnd() * 80, rnd() * 80), acc: 60, t: k * 1000, speed: 30 });
    if (k > 10) worst = Math.max(worst, off(r.ll, e, 0));
  }
  check(worst < 55, `at 30 m/s with 60 m fixes, at most ${worst.toFixed(0)} m behind or beside`);
  // without the phone's speed: from the fixes themselves
  const g = new GpsFilter();
  let sum = 0, raw = 0, k0 = 0;
  for (let k = 0; k <= 120; k++) {
    const e = 15 * k, ll = at(e + rnd() * 120, rnd() * 120), r = g.update({ ll, acc: 100, t: k * 1000 });
    if (k > 15) { sum += off(r.ll, e, 0); raw += off(ll, e, 0); k0++; }
  }
  check(sum / k0 < 1.5 * raw / k0, `at 15 m/s with 100 m fixes and no speed from the phone: ${(sum / k0).toFixed(0)} m off on average (the fixes ${(raw / k0).toFixed(0)} m)`);
}

console.log('a coarse fix that cannot be');
{
  const f = new GpsFilter();
  for (let k = 0; k < 10; k++) f.update({ ll: at(rnd() * 6, rnd() * 6), acc: 8, t: k * 1000 });
  const stray = f.update({ ll: at(900, 0), acc: 100, t: 10000 });
  check(!stray.taken && off(stray.ll, 0, 0) < 10, '900 m off, 100 m accurate, a second later: left out, you stay');
  const back = f.update({ ll: at(5, 0), acc: 100, t: 11000 });
  check(back.taken && off(back.ll, 0, 0) < 10, 'the next one where you were: taken');
  f.update({ ll: at(900, 0), acc: 100, t: 12000 });
  const two = f.update({ ll: at(905, 10), acc: 100, t: 14500 });
  check(two.taken && off(two.ll, 905, 10) < 1, 'two that agree, 2.5 s apart: that is where you are (out of a tunnel)');
  const g = new GpsFilter();
  g.update({ ll: at(0, 0), acc: 8, t: 0 });
  g.update({ ll: at(3000, 0), acc: 900, t: 1000 });
  const net = g.update({ ll: at(3010, 0), acc: 900, t: 3500 });
  check(!net.taken, 'two 900 m network fixes that agree: not enough');
  const third = g.update({ ll: at(3020, 0), acc: 900, t: 5000 });
  check(third.taken, 'a third: taken');
  const h = new GpsFilter();
  h.update({ ll: at(0, 0), acc: 8, t: 0 });
  const later = h.update({ ll: at(4000, 0), acc: 100, t: 40000 });
  check(later.taken && later.raw, 'after 40 s without a fix: where the next one says');
  // off a train (30 m/s), 40 s without a fix, then standing: how fast you went does not hold, so a coarse fix 60 m off
  // a precise one is blended halfway, not taken nearly as it is
  const k = new GpsFilter();
  for (let s = 0; s <= 20; s++) k.update({ ll: at(30 * s, 0), acc: 10, t: s * 1000, speed: 30 });
  for (const s of [60, 64, 68, 72]) k.update({ ll: at(1000, 60), acc: 10, t: s * 1000 });
  const half = k.update({ ll: at(1000, -60), acc: 40, t: 85000 });
  check(off(half.ll, 1000, 0) < 25, `standing again after a gap: a 40 m fix 120 m from a 10 m one blended to ${off(half.ll, 1000, 0).toFixed(0)} m from between them`);
}

console.log(`\n${passed} passed, ${failed} failed`);
if (failed) process.exit(1);
