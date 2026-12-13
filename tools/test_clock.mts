// Swiss time (src/swiss-time.ts) and the page's clock (src/clock.ts): times shown and taken in Swiss time whatever the
// zone this runs in, the simulated clock (?clock=, developer mode) and the engine's time, from its answers' Date
// headers and `t`.
// Offline; exit code 1 on any failure.
//
//   node tools/test_clock.mts
//   TZ=America/New_York node tools/test_clock.mts      (the same results in any zone)
import { checkSwissRules, fromSwiss, nextDay, swissDate, swissDayLabel, swissHm, swissParts, swissWallDate } from '../src/swiss-time.ts';
import { SKEW_MIN_MS, makeClock, parseClock } from '../src/clock.ts';
import { useBackend } from '../src/store.ts';

let passed = 0, failed = 0;
const check = (ok: unknown, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };
const H = 3600e3, MIN = 60e3;

console.log(`Swiss time (this process runs in ${Intl.DateTimeFormat().resolvedOptions().timeZone})`);
{
  const winter = Date.UTC(2026, 10, 23, 7, 5); // 08:05 in Zurich (UTC+1)
  const summer = Date.UTC(2026, 6, 1, 6, 5); // 08:05 in Zurich (UTC+2)
  check(swissHm(winter) === '08:05' && swissHm(summer) === '08:05', `08:05 in winter and in summer: ${swissHm(winter)}, ${swissHm(summer)}`);
  check(swissDate(Date.UTC(2026, 10, 23, 23, 30)) === '2026-11-24', 'half past midnight in Zurich is already the next day there');
  const p = swissParts(winter);
  check(p.date === '2026-11-23' && p.weekday === 1 && p.hour === 8 && p.minute === 5, `parts: ${JSON.stringify(p)}`);
  check(fromSwiss('2026-11-23', '08:05') === winter && fromSwiss('2026-07-01', '08:05') === summer, 'a Swiss wall time back to its moment, winter and summer');
  check(fromSwiss('2026-11-23', '08:05:30') === winter + 30e3, 'with seconds');
  check(Number.isNaN(fromSwiss('2026-11-23', '')) && Number.isNaN(fromSwiss('23.11.2026', '08:05')) && Number.isNaN(fromSwiss('2026-02-30', '08:00'))
    && Number.isNaN(fromSwiss('2026-11-23', '25:00')), 'not a date or time, or one that does not exist: NaN');
  // the clocks go forward on 29 March 2026 at 02:00 and back on 25 October at 03:00
  check(swissHm(fromSwiss('2026-03-29', '02:30')) === '03:30', 'the hour skipped in spring: on the winter clock (02:30 is 03:30)');
  check(fromSwiss('2026-10-25', '02:30') === Date.UTC(2026, 9, 25, 0, 30), 'the hour that comes twice in autumn: the first of the two');
  for (const [d, t] of [['2026-03-29', '01:59'], ['2026-03-29', '03:00'], ['2026-10-25', '01:00'], ['2026-10-25', '03:30'], ['2026-12-31', '23:59']]) {
    const ms = fromSwiss(d, t);
    check(swissDate(ms) === d && swissHm(ms) === t, `round trip ${d} ${t}`);
  }
  check(nextDay('2026-12-31', 1) === '2027-01-01' && nextDay('2026-03-01', -1) === '2026-02-28', 'the day after and before');
}

console.log('The rules (CET/CEST, swiss-time.ts) give what Intl gives, 1990–2110');
{
  const intl = new Intl.DateTimeFormat('en-CA', { timeZone: 'Europe/Zurich', year: 'numeric', month: '2-digit', day: '2-digit',
    hour: '2-digit', minute: '2-digit', second: '2-digit', weekday: 'short', hourCycle: 'h23' });
  const WD = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'];
  const differs = (ms: number) => {
    const p: Record<string, string> = {};
    for (const x of intl.formatToParts(ms)) p[x.type] = x.value;
    const a = swissParts(ms);
    return a.date !== `${p.year}-${p.month}-${p.day}` || a.time !== `${p.hour}:${p.minute}` || a.year !== +p.year || a.month !== +p.month
      || a.day !== +p.day || a.hour !== +p.hour || a.minute !== +p.minute || a.second !== +p.second || a.weekday !== WD.indexOf(p.weekday);
  };
  let n = 0;
  const bad: number[] = [];
  const at = (ms: number) => { n++; if (differs(ms) && bad.length < 5) bad.push(ms); };
  for (let y = 1990; y <= 2110; y++) {
    // every 6 hours of the year, and every minute (and the seconds next to the hour) round the clock changes and New Year
    for (let ms = Date.UTC(y, 0, 1); ms < Date.UTC(y + 1, 0, 1); ms += 6 * H) at(ms);
    const sundays = [2, 9].map((m) => { const last = Date.UTC(y, m, 31, 1); return last - new Date(last).getUTCDay() * 24 * H; });
    for (const t of [...sundays, Date.UTC(y, 0, 1) - H, Date.UTC(y, 0, 1)]) {
      for (let ms = t - 3 * H; ms <= t + 3 * H; ms += MIN) at(ms);
      for (const d of [-1001, -1000, -1, 0, 1, 999, 1000, 0.5]) at(t + d);
    }
  }
  check(!bad.length, `${n} moments the same as Intl's${bad.length ? `; not: ${bad.map((ms) => new Date(ms).toISOString()).join(', ')}` : ''}`);
  check(checkSwissRules(Date.UTC(2026, 11, 9, 12)) && checkSwissRules(Date.UTC(2098, 5, 1)), 'checkSwissRules: the rules hold');
  let threw = false;
  try { swissParts(NaN); } catch (e) { threw = e instanceof RangeError; }
  check(threw, 'not a moment: a RangeError, as Intl gives');
}

console.log('Today, Tomorrow, by the Swiss day');
{
  const now = fromSwiss('2026-11-23', '23:30');
  check(swissDayLabel(fromSwiss('2026-11-23', '23:55'), now) === 'Today', 'later tonight: Today');
  check(swissDayLabel(fromSwiss('2026-11-24', '00:10'), now) === 'Tomorrow', 'ten past midnight: Tomorrow');
  check(swissDayLabel(fromSwiss('2026-11-22', '18:00'), now) === 'Yesterday', 'yesterday evening: Yesterday');
  check(swissDayLabel(fromSwiss('2026-11-26', '09:00'), now) === 'Thu 26 Nov', `three days on: ${swissDayLabel(fromSwiss('2026-11-26', '09:00'), now)}`);
  check(swissDayLabel(fromSwiss('2020-01-01', '08:00'), now) === 'Wed 1 Jan 2020', `past year includes year: ${swissDayLabel(fromSwiss('2020-01-01', '08:00'), now)}`);
  check(swissDayLabel(fromSwiss('2030-06-15', '23:45'), now) === 'Sat 15 Jun 2030', `future year includes year: ${swissDayLabel(fromSwiss('2030-06-15', '23:45'), now)}`);
  check(swissDayLabel(fromSwiss('2027-01-01', '09:00'), fromSwiss('2026-12-31', '12:00')) === 'Tomorrow', 'year boundary tomorrow stays Tomorrow');
  // 18:30 in New York on 23 November is already the 24th in Switzerland
  check(swissDayLabel(Date.UTC(2026, 10, 24, 0, 30), Date.UTC(2026, 10, 23, 12)) === 'Tomorrow', 'by the Swiss date, not the UTC one or the phone\'s');
  const w = swissWallDate(fromSwiss('2026-11-28', '17:45'));
  check(w.getUTCDay() === 6 && w.getUTCHours() === 17 && w.getUTCMinutes() === 45 && w.getUTCDate() === 28, 'a Date whose UTC fields read the Swiss wall clock (opening hours)');
  // 02:30 in Switzerland on 14 March 2027 is in New York's DST gap: still 02:30 on a phone there
  const gap = swissWallDate(fromSwiss('2027-03-14', '02:30'));
  check(gap.getUTCHours() === 2 && gap.getUTCMinutes() === 30 && gap.getUTCDate() === 14, 'whatever the phone\'s zone, in its DST gap too');
}

console.log('?clock=');
{
  check(parseClock('2026-11-23T08:00', fromSwiss) === fromSwiss('2026-11-23', '08:00'), 'a Swiss time');
  check(parseClock('2026-11-23 08:00', fromSwiss) === fromSwiss('2026-11-23', '08:00'), 'with a space');
  check(parseClock('2026-11-23', fromSwiss) === fromSwiss('2026-11-23', '00:00'), 'a date alone: its midnight');
  check(parseClock('2026-11-23T07:00Z', fromSwiss) === Date.UTC(2026, 10, 23, 7), 'with Z: as written');
  check(parseClock('2026-11-23T02:00-05:00', fromSwiss) === Date.UTC(2026, 10, 23, 7), 'with an offset: as written');
  check(parseClock('off', fromSwiss) === 'off' && parseClock('OFF', fromSwiss) === 'off', 'off');
  check(parseClock('', fromSwiss) === null && parseClock(null, fromSwiss) === null && parseClock('tomorrow', fromSwiss) === null
    && parseClock('2026-13-45T08:00', fromSwiss) === null, 'nothing, or not a time: null');
}

class MemoryStorage {
  data = new Map<string, string>();
  getItem(k: string) { return this.data.has(k) ? this.data.get(k)! : null; }
  setItem(k: string, v: string) { this.data.set(k, String(v)); }
  removeItem(k: string) { this.data.delete(k); }
}

console.log('the simulated clock');
{
  let real = Date.UTC(2026, 11, 6, 15, 0); // the phone's clock
  useBackend(new MemoryStorage(), 'session'); // the tab's sessionStorage
  const env = (param: string | null) => ({ now: () => real, perf: () => real - 1e12, param, fromSwiss });
  const at = fromSwiss('2026-11-23', '08:00');
  const c = makeClock(env('2026-11-23T08:00'));
  check(c.simulated() && c.nowMs() === at && c.simS() === Math.floor(at / 1000), 'starts at the moment asked for');
  real += 90e3;
  check(c.nowMs() === at + 90e3, 'and runs on from there');
  const again = makeClock(env(null));
  check(again.simulated() && again.nowMs() === at + 90e3, 'a reload (no ?clock= any more) goes on with it');
  let changes = 0;
  again.onChange(() => changes++);
  again.noteDate(new Date(real + 10 * MIN).toUTCString(), real - 1e12);
  check(again.nowMs() === at + 90e3 && changes === 0, 'the engine\'s Date header does not move a simulated clock');
  check(Math.abs(again.engineNow() * 1000 - (at + 90e3)) < 1, 'nor its time: before any answer for the simulated time, that time');
  again.noteT((at + 90e3) / 1000 - 0.3, real - 1e12);
  real += 1000;
  check(Math.abs(again.engineNow() - ((at + 90e3) / 1000 + 0.7)) < 1e-6 && again.nowMs() === at + 91e3, 'an answer for the simulated time sets the engine\'s, not now');
  again.stop();
  check(!again.simulated() && again.nowMs() === real && again.simS() === undefined && changes === 1, 'stop: back to the real time, once');
  check(!makeClock(env(null)).simulated(), 'and it stays ended for the tab');
  const started = makeClock(env(null));
  started.start(fromSwiss('2026-12-24', '18:30'));
  check(started.simulated() && swissHm(started.nowMs()) === '18:30' && makeClock(env(null)).simulated(), 'developer mode starts it, for the tab');
  started.start(NaN);
  check(swissHm(started.nowMs()) === '18:30', 'not a time: it stays as it was');
  check(!makeClock(env('off')).simulated() && !makeClock(env(null)).simulated(), '?clock=off ends it');
  useBackend(null, 'session');
  const nothing = makeClock({ now: () => real, perf: () => 0, param: 'garbage', fromSwiss });
  check(!nothing.simulated() && nothing.nowMs() === real, 'an unreadable ?clock= and no storage: the real clock');
  const throwing = { getItem() { throw new Error('blocked'); }, setItem() { throw new Error('blocked'); }, removeItem() { throw new Error('blocked'); } };
  useBackend(throwing, 'session');
  const blocked = makeClock({ now: () => real, perf: () => 0, param: '2026-11-23T08:00', fromSwiss });
  check(blocked.simulated() && blocked.nowMs() === at, 'storage that throws (a private window): for this page only');
  useBackend(null, 'session');
}

console.log("the engine's time");
{
  let perf = 0;
  const c = makeClock({ now: () => Date.UTC(2026, 11, 6, 15, 0) + perf, perf: () => perf, param: null, fromSwiss });
  check(c.engineNow() === c.nowMs() / 1000, 'no answer yet: the page\'s now');
  c.noteT(1000, 500); // the answer for second 1000 came at 0.5 s
  perf = 1000;
  const a = c.engineNow();
  c.noteT(1015, 15900); // a slower answer later: the clock does not step back
  perf = 15950;
  const b = c.engineNow();
  check(Math.abs(a - 1000.5) < 1e-9 && b >= a + 14.9, `set by the soonest answer, never back (${a.toFixed(2)} → ${b.toFixed(2)})`);
  let prev = -Infinity, mono = true;
  for (let k = 0; k < 200; k++) {
    if (k % 15 === 0) c.noteT(1015 + k, 15500 + k * 1000 + (k % 30 ? 900 : 100));
    perf = 15500 + k * 1000;
    const t = c.engineNow(); mono &&= t >= prev; prev = t;
  }
  check(mono, 'answers with varying delays: it only goes on');
  const era = c.era();
  c.start(Date.UTC(2026, 0, 1));
  c.noteT(1300, perf, era);
  check(c.engineNow() * 1000 === c.nowMs(), 'an answer to a request sent before the simulated clock started: not about its time');
  c.noteT(Date.UTC(2026, 0, 1) / 1000, perf);
  perf += 2000;
  check(Math.abs(c.engineNow() - (Date.UTC(2026, 0, 1) / 1000 + 2)) < 1e-6, 'the simulated clock starts the engine\'s time afresh, even back');
}

console.log('a phone clock that is off');
{
  // the phone's own clock, and the page's monotonic one (it goes on when the phone's clock is set)
  const engine = Date.UTC(2026, 11, 6, 15, 0);
  let perf = 1e6, phoneOff = 0;
  const engineAt = () => engine + perf;
  const c = makeClock({ now: () => engineAt() + phoneOff, perf: () => perf, param: null, fromSwiss });
  let changes = 0;
  c.onChange(() => changes++);
  // an answer worked out at the engine's time and come in 200 ms later, its Date header (whole seconds)
  const answer = () => { const at = engineAt(); perf += 200; c.noteDate(new Date(at).toUTCString(), perf); };
  check(c.engineNow() * 1000 === c.nowMs(), 'no answer yet: the phone\'s clock');
  phoneOff = 5000;
  answer();
  check(c.nowMs() === engineAt() + 5000 && changes === 0, `a few seconds (under ${SKEW_MIN_MS / 1000} s): the phone's clock is kept`);
  check(Math.abs(c.engineNow() * 1000 - engineAt()) <= 1200, 'while the engine\'s time is the engine\'s');
  phoneOff = 7 * MIN;
  answer();
  check(Math.abs(c.nowMs() - engineAt()) <= 1200 && changes === 1, 'seven minutes fast: now is the engine\'s');
  check(Math.abs(c.offset() + 7 * MIN) <= 1200, 'and a time measured on the phone is carried over by as much');
  perf += 10000;
  answer();
  check(changes === 1, 'the next answer: no wobble');
  phoneOff = 0;
  answer();
  check(Math.abs(c.nowMs() - engineAt()) <= 1200 && changes === 2, 'the phone set right again: its own clock once more');
  const t = c.engineNow();
  c.noteDate('not a date', perf); c.noteDate(null, perf); c.noteT(NaN, perf);
  check(c.engineNow() >= t && changes === 2, 'no header, a bad one, or no time: nothing');
}

console.log(`\n${passed} passed, ${failed} failed`);
if (failed) process.exit(1);
