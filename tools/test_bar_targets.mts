// Tests for where taps on the progress bar under way land (src/app/bar-targets.ts): every stretch at least 44 px,
// the whole bar covered, narrow changes given to the rides beside them, rides merged only when the bar is too narrow.
// Offline. Exit code 1 on any failure.
//
//   node tools/test_bar_targets.mts
import { barTargets, TARGET, type BarSpan, type BarTarget } from '../src/app/bar-targets.ts';

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };

/** Spans from widths in order, starting at the bar's 6 px padding. */
function spans(...parts: [BarSpan['kind'], number][]): BarSpan[] {
  let x = 6;
  return parts.map(([kind, w]) => ({ kind, x0: x, x1: (x += w) }));
}
/** The bar covered end to end, in order, every stretch at least TARGET wide (when the bar has room for that). */
function sound(t: BarTarget[], W: number) {
  const covered = t[0].lo === 0 && t[t.length - 1].hi === W && t.every((z, i) => i === 0 || Math.abs(z.lo - t[i - 1].hi) < 1e-9);
  const wide = t.every((z) => z.hi - z.lo >= TARGET - 1e-9) || t.length === 1;
  return covered && wide;
}
const rides = (t: BarTarget[]) => t.filter((z) => z.kind === 'ride').map((z) => z.parts.length);

console.log('barTargets');
{ // 3 rides on a 390 px phone (bar 182 px): one stretch each, the changes shared out
  const W = 182, s = spans(['gap', 17], ['ride', 40], ['gap', 16], ['ride', 30], ['gap', 16], ['ride', 34], ['gap', 17]);
  const t = barTargets(s, W);
  check(sound(t, W), '3 rides at 390: the bar covered, every stretch ≥ 44');
  check(t.every((z) => z.kind === 'ride') && t.length === 3, '3 rides at 390: three ride stretches, no narrow changes left');
}
{ // a long walk first: it stays a stretch of its own (that step)
  const W = 182, s = spans(['gap', 80], ['ride', 30], ['gap', 16], ['ride', 33], ['gap', 11]);
  const t = barTargets(s, W);
  check(sound(t, W), 'long first walk: the bar covered, every stretch ≥ 44');
  check(t[0].kind === 'gap' && t.length === 3, 'long first walk: kept as a target, the rides after it one each');
}
{ // 5 rides on a 320 px phone (bar 112 px): rides share stretches, none under 44
  const W = 112, n = 5, s: BarSpan[] = [];
  // (as pill.ts lays them out: the least widths, 17 · 26 · 16 … 17, made smaller alike to fit 100 px)
  const f = 100 / (17 + 26 * n + 16 * (n - 1) + 17), parts: [BarSpan['kind'], number][] = [['gap', 17 * f]];
  for (let k = 0; k < n; k++) parts.push(['ride', 26 * f], ['gap', (k < n - 1 ? 16 : 17) * f]);
  s.push(...spans(...parts));
  const t = barTargets(s, W);
  check(sound(t, W), '5 rides at 320: the bar covered, every stretch ≥ 44');
  check(rides(t).reduce((a, b) => a + b, 0) === n, '5 rides at 320: every ride in some stretch');
  check(t.length === 2, '5 rides at 320: as many stretches as fit (2)');
}
{ // one ride on a bar narrower than a target: the whole bar is it
  const t = barTargets(spans(['ride', 30]), 42);
  check(t.length === 1 && t[0].lo === 0 && t[0].hi === 42, 'one ride, narrow bar: all of it');
}
{ // no rides (a walk only): the whole bar
  const t = barTargets(spans(['gap', 100]), 112);
  check(t.length === 1 && t[0].kind === 'gap' && t[0].lo === 0 && t[0].hi === 112, 'walk only: the whole bar');
}

console.log(`\n${passed} passed, ${failed} failed`);
if (failed) process.exit(1);
