// Swiss time (src/swiss-time.ts) and page clock (src/clock.ts) tests; must pass in any timezone.
//   node tools/test_clock.mts
//   TZ=America/New_York node tools/test_clock.mts
import {
  checkSwissRules, fromSwiss, nextDay, swissDate, swissDayLabel, swissHm, swissParts, swissWallDate,
} from '../src/swiss-time.ts';
import { SKEW_MIN_MS, makeClock, parseClock } from '../src/clock.ts';
import { useBackend } from '../src/store.ts';
import { assert, eq, finish, group, memStorage, near, test } from './test-util.mts';

const H = 3600e3;
const MIN = 60e3;

group(`Swiss time (${Intl.DateTimeFormat().resolvedOptions().timeZone})`);
test('wall time conversion, DST transitions, Intl parity 1990-2110 & day labels', () => {
  const winter = Date.UTC(2026, 10, 23, 7, 5);
  const summer = Date.UTC(2026, 6, 1, 6, 5);
  eq(swissHm(winter), '08:05');
  eq(swissHm(summer), '08:05');
  eq(swissDate(Date.UTC(2026, 10, 23, 23, 30)), '2026-11-24');
  const p = swissParts(winter);
  assert(p.date === '2026-11-23' && p.weekday === 1 && p.hour === 8 && p.minute === 5, 'parts');
  eq(fromSwiss('2026-11-23', '08:05'), winter);
  eq(fromSwiss('2026-07-01', '08:05'), summer);
  eq(fromSwiss('2026-11-23', '08:05:30'), winter + 30e3);
  assert(
    ['', '25:00'].every((t) => Number.isNaN(fromSwiss('2026-11-23', t)))
      && Number.isNaN(fromSwiss('23.11.2026', '08:05'))
      && Number.isNaN(fromSwiss('2026-02-30', '08:00')),
    'invalid NaN',
  );
  eq(swissHm(fromSwiss('2026-03-29', '02:30')), '03:30');
  eq(fromSwiss('2026-10-25', '02:30'), Date.UTC(2026, 9, 25, 0, 30));
  for (const [d, t] of [
    ['2026-03-29', '01:59'],
    ['2026-03-29', '03:00'],
    ['2026-10-25', '01:00'],
    ['2026-10-25', '03:30'],
    ['2026-12-31', '23:59'],
  ]) {
    const ms = fromSwiss(d, t);
    assert(swissDate(ms) === d && swissHm(ms) === t, `roundtrip ${d} ${t}`);
  }
  eq(nextDay('2026-12-31', 1), '2027-01-01');
  eq(nextDay('2026-03-01', -1), '2026-02-28');

  const intl = new Intl.DateTimeFormat('en-CA', {
    timeZone: 'Europe/Zurich',
    year: 'numeric',
    month: '2-digit',
    day: '2-digit',
    hour: '2-digit',
    minute: '2-digit',
    second: '2-digit',
    weekday: 'short',
    hourCycle: 'h23',
  });
  const WD = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'];
  const bad: number[] = [];
  const checkAt = (ms: number) => {
    const pr: Record<string, string> = {};
    for (const x of intl.formatToParts(ms)) pr[x.type] = x.value;
    const a = swissParts(ms);
    if (
      a.date !== `${pr.year}-${pr.month}-${pr.day}` || a.time !== `${pr.hour}:${pr.minute}`
      || a.year !== +pr.year || a.month !== +pr.month || a.day !== +pr.day
      || a.hour !== +pr.hour || a.minute !== +pr.minute || a.second !== +pr.second
      || a.weekday !== WD.indexOf(pr.weekday)
    ) {
      if (bad.length < 5) bad.push(ms);
    }
  };
  for (let y = 1990; y <= 2110; y++) {
    for (let ms = Date.UTC(y, 0, 1); ms < Date.UTC(y + 1, 0, 1); ms += 6 * H) checkAt(ms);
    const sundays = [2, 9].map((m) => {
      const last = Date.UTC(y, m, 31, 1);
      return last - new Date(last).getUTCDay() * 24 * H;
    });
    for (const t of [...sundays, Date.UTC(y, 0, 1) - H, Date.UTC(y, 0, 1)]) {
      for (let ms = t - 3 * H; ms <= t + 3 * H; ms += MIN) checkAt(ms);
      for (const d of [-1001, -1000, -1, 0, 1, 999, 1000, 0.5]) checkAt(t + d);
    }
  }
  assert(!bad.length && checkSwissRules(Date.UTC(2026, 11, 9, 12)) && checkSwissRules(Date.UTC(2098, 5, 1)), 'Intl parity 1990-2110');
  let threw = false;
  try {
    swissParts(NaN);
  } catch (e) {
    threw = e instanceof RangeError;
  }
  assert(threw, 'swissParts(NaN) throws RangeError');

  const now = fromSwiss('2026-11-23', '23:30');
  for (const [ms, ref, want] of [
    [fromSwiss('2026-11-23', '23:55'), now, 'Today'],
    [fromSwiss('2026-11-24', '00:10'), now, 'Tomorrow'],
    [fromSwiss('2026-11-22', '18:00'), now, 'Yesterday'],
    [fromSwiss('2026-11-26', '09:00'), now, 'Thu 26 Nov'],
    [fromSwiss('2020-01-01', '08:00'), now, 'Wed 1 Jan 2020'],
    [fromSwiss('2030-06-15', '23:45'), now, 'Sat 15 Jun 2030'],
    [fromSwiss('2027-01-01', '09:00'), fromSwiss('2026-12-31', '12:00'), 'Tomorrow'],
    [Date.UTC(2026, 10, 24, 0, 30), Date.UTC(2026, 10, 23, 12), 'Tomorrow'],
  ] as const) eq(swissDayLabel(ms, ref), want);

  const w = swissWallDate(fromSwiss('2026-11-28', '17:45'));
  const gap = swissWallDate(fromSwiss('2027-03-14', '02:30'));
  assert(w.getUTCDay() === 6 && w.getUTCHours() === 17 && w.getUTCMinutes() === 45 && w.getUTCDate() === 28, 'swissWallDate');
  assert(gap.getUTCHours() === 2 && gap.getUTCMinutes() === 30 && gap.getUTCDate() === 14, 'swissWallDate in NY DST gap');
});

group('Clock (?clock=, simulated, engine time & phone skew)');
test('parseClock, simulated clock, monotonic engineNow & skew correction', () => {
  eq(parseClock('2026-11-23T08:00', fromSwiss), fromSwiss('2026-11-23', '08:00'));
  eq(parseClock('2026-11-23 08:00', fromSwiss), fromSwiss('2026-11-23', '08:00'));
  eq(parseClock('2026-11-23', fromSwiss), fromSwiss('2026-11-23', '00:00'));
  eq(parseClock('2026-11-23T07:00Z', fromSwiss), Date.UTC(2026, 10, 23, 7));
  eq(parseClock('2026-11-23T02:00-05:00', fromSwiss), Date.UTC(2026, 10, 23, 7));
  assert(parseClock('off', fromSwiss) === 'off' && parseClock('OFF', fromSwiss) === 'off', 'off');
  for (const bad of ['', null, 'tomorrow', '2026-13-45T08:00']) eq(parseClock(bad, fromSwiss), null);

  let real = Date.UTC(2026, 11, 6, 15, 0);
  useBackend(memStorage(), 'session');
  const env = (param: string | null) => ({ now: () => real, perf: () => real - 1e12, param, fromSwiss });
  const at = fromSwiss('2026-11-23', '08:00');
  const c = makeClock(env('2026-11-23T08:00'));
  assert(c.simulated() && c.nowMs() === at && c.simS() === Math.floor(at / 1000), 'sim starts');
  real += 90e3;
  eq(c.nowMs(), at + 90e3);

  const again = makeClock(env(null));
  assert(again.simulated() && again.nowMs() === at + 90e3, 'sim persists in session');
  let changes = 0;
  again.onChange(() => changes++);
  again.noteDate(new Date(real + 10 * MIN).toUTCString(), real - 1e12);
  assert(
    again.nowMs() === at + 90e3 && changes === 0 && Math.abs(again.engineNow() * 1000 - (at + 90e3)) < 1,
    'Date header ignored while sim',
  );
  again.noteT((at + 90e3) / 1000 - 0.3, real - 1e12);
  real += 1000;
  assert(Math.abs(again.engineNow() - ((at + 90e3) / 1000 + 0.7)) < 1e-6 && again.nowMs() === at + 91e3, 'sim noteT');
  again.stop();
  assert(
    !again.simulated() && again.nowMs() === real && again.simS() === undefined
      && changes === 1 && !makeClock(env(null)).simulated(),
    'sim stop',
  );

  const started = makeClock(env(null));
  started.start(fromSwiss('2026-12-24', '18:30'));
  assert(started.simulated() && swissHm(started.nowMs()) === '18:30' && makeClock(env(null)).simulated(), 'dev start');
  started.start(NaN);
  eq(swissHm(started.nowMs()), '18:30');
  assert(!makeClock(env('off')).simulated() && !makeClock(env(null)).simulated(), '?clock=off');

  useBackend(null, 'session');
  const rawC = makeClock({ now: () => real, perf: () => 0, param: 'garbage', fromSwiss });
  assert(!rawC.simulated() && rawC.nowMs() === real, 'garbage param no storage');

  const boom = () => { throw new Error('x'); };
  useBackend({ getItem: boom, setItem: boom, removeItem: boom }, 'session');
  const blk = makeClock({ now: () => real, perf: () => 0, param: '2026-11-23T08:00', fromSwiss });
  assert(blk.simulated() && blk.nowMs() === at, 'throwing session storage');
  useBackend(null, 'session');

  let perf = 0;
  const ce = makeClock({ now: () => Date.UTC(2026, 11, 6, 15, 0) + perf, perf: () => perf, param: null, fromSwiss });
  eq(ce.engineNow(), ce.nowMs() / 1000);
  ce.noteT(1000, 500);
  perf = 1000;
  const a = ce.engineNow();
  ce.noteT(1015, 15900);
  perf = 15950;
  const b = ce.engineNow();
  assert(Math.abs(a - 1000.5) < 1e-9 && b >= a + 14.9, 'monotonic noteT');

  let prev = -Infinity;
  let mono = true;
  for (let k = 0; k < 200; k++) {
    if (k % 15 === 0) ce.noteT(1015 + k, 15500 + k * 1000 + (k % 30 ? 900 : 100));
    perf = 15500 + k * 1000;
    const t = ce.engineNow();
    mono &&= t >= prev;
    prev = t;
  }
  assert(mono, 'varying delays monotonic');

  const era = ce.era();
  ce.start(Date.UTC(2026, 0, 1));
  ce.noteT(1300, perf, era);
  eq(ce.engineNow() * 1000, ce.nowMs());
  ce.noteT(Date.UTC(2026, 0, 1) / 1000, perf);
  perf += 2000;
  near(ce.engineNow(), Date.UTC(2026, 0, 1) / 1000 + 2, 1e-6);

  const engine = Date.UTC(2026, 11, 6, 15, 0);
  let p2 = 1e6;
  let phoneOff = 0;
  let ch2 = 0;
  const engineAt = () => engine + p2;
  const cs = makeClock({ now: () => engineAt() + phoneOff, perf: () => p2, param: null, fromSwiss });
  cs.onChange(() => ch2++);
  const answer = () => {
    const atMs = engineAt();
    p2 += 200;
    cs.noteDate(new Date(atMs).toUTCString(), p2);
  };
  eq(cs.engineNow() * 1000, cs.nowMs());

  phoneOff = 5000;
  answer();
  assert(
    cs.nowMs() === engineAt() + 5000 && ch2 === 0
      && Math.abs(cs.engineNow() * 1000 - engineAt()) <= 1200 && SKEW_MIN_MS > 5000,
    'small skew ignored',
  );
  phoneOff = 7 * MIN;
  answer();
  assert(Math.abs(cs.nowMs() - engineAt()) <= 1200 && ch2 === 1 && Math.abs(cs.offset() + 7 * MIN) <= 1200, '7 min skew corrected');
  p2 += 10000;
  answer();
  eq(ch2, 1);
  phoneOff = 0;
  answer();
  assert(Math.abs(cs.nowMs() - engineAt()) <= 1200 && ch2 === 2, 'skew restored');
  const tLast = cs.engineNow();
  cs.noteDate('not a date', p2);
  cs.noteDate(null, p2);
  cs.noteT(NaN, p2);
  assert(cs.engineNow() >= tLast && ch2 === 2, 'bad headers ignored');
});

finish('clock');
