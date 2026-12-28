// Swiss time (apps/web/src/swiss-time.ts) and page clock (apps/web/src/now.ts) tests; must pass in any timezone.
//   node apps/web/tests/test_clock.mts
//   TZ=America/New_York node apps/web/tests/test_clock.mts
import {
  checkSwissRules,
  fromSwiss,
  nextDay,
  swissDate,
  swissDayLabel,
  swissHm,
  swissParts,
  swissWallDate,
} from '../src/swiss-time.ts';
import { SKEW_MIN_MS, makeClock, parseClock } from '../src/now.ts';
import { useBackend } from '../src/store.ts';
import { assert, eq, finish, group, memStorage, near, test } from './test-util.mts';

const H = 3600e3,
  MIN = 60e3;

group(`Swiss time (${Intl.DateTimeFormat().resolvedOptions().timeZone})`);
test('wall time conversion, DST transitions, Intl parity 1990-2110 & day labels', () => {
  const winter = Date.UTC(2026, 10, 23, 7, 5),
    summer = Date.UTC(2026, 6, 1, 6, 5),
    p = swissParts(winter);
  eq(
    [
      swissHm(winter),
      swissHm(summer),
      swissDate(Date.UTC(2026, 10, 23, 23, 30)),
      p.date,
      p.weekday,
      p.hour,
      p.minute,
      fromSwiss('2026-11-23', '08:05'),
      fromSwiss('2026-07-01', '08:05'),
      fromSwiss('2026-11-23', '08:05:30'),
      swissHm(fromSwiss('2026-03-29', '02:30')),
      fromSwiss('2026-10-25', '02:30'),
      nextDay('2026-12-31', 1),
      nextDay('2026-03-01', -1),
    ],
    [
      '08:05',
      '08:05',
      '2026-11-24',
      '2026-11-23',
      1,
      8,
      5,
      winter,
      summer,
      winter + 30e3,
      '03:30',
      Date.UTC(2026, 9, 25, 0, 30),
      '2027-01-01',
      '2026-02-28',
    ],
  );
  for (const [d, t] of [
    ['2026-11-23', ''],
    ['2026-11-23', '25:00'],
    ['23.11.2026', '08:05'],
    ['2026-02-30', '08:00'],
  ]) {
    assert(Number.isNaN(fromSwiss(d, t)), `NaN ${d} ${t}`);
  }
  for (const [d, t] of [
    ['2026-03-29', '01:59'],
    ['2026-03-29', '03:00'],
    ['2026-10-25', '01:00'],
    ['2026-10-25', '03:30'],
    ['2026-12-31', '23:59'],
  ]) {
    const ms = fromSwiss(d, t);
    eq([swissDate(ms), swissHm(ms)], [d, t], `roundtrip ${d} ${t}`);
  }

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
  const WD = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'],
    bad: number[] = [];
  const checkAt = (ms: number) => {
    const pr = Object.fromEntries(intl.formatToParts(ms).map((x) => [x.type, x.value])),
      a = swissParts(ms);
    if (
      a.date !== `${pr.year}-${pr.month}-${pr.day}` ||
      a.time !== `${pr.hour}:${pr.minute}` ||
      a.year !== +pr.year ||
      a.month !== +pr.month ||
      a.day !== +pr.day ||
      a.hour !== +pr.hour ||
      a.minute !== +pr.minute ||
      a.second !== +pr.second ||
      a.weekday !== WD.indexOf(pr.weekday)
    ) {
      if (bad.length < 5) bad.push(ms);
    }
  };
  for (let y = 1990; y <= 2110; y++) {
    for (let ms = Date.UTC(y, 0, 1); ms < Date.UTC(y + 1, 0, 1); ms += 6 * H) checkAt(ms);
    const sundays = [2, 9].map((m) => Date.UTC(y, m, 31, 1) - new Date(Date.UTC(y, m, 31, 1)).getUTCDay() * 24 * H);
    for (const t of [...sundays, Date.UTC(y, 0, 1) - H, Date.UTC(y, 0, 1)]) {
      for (let ms = t - 3 * H; ms <= t + 3 * H; ms += MIN) checkAt(ms);
      for (const d of [-1001, -1000, -1, 0, 1, 999, 1000, 0.5]) checkAt(t + d);
    }
  }
  let threw = false;
  try {
    swissParts(NaN);
  } catch (e) {
    threw = e instanceof RangeError;
  }
  assert(
    !bad.length && checkSwissRules(Date.UTC(2026, 11, 9, 12)) && checkSwissRules(Date.UTC(2098, 5, 1)) && threw,
    'Intl parity & NaN',
  );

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
  ] as const)
    eq(swissDayLabel(ms, ref), want);

  const w = swissWallDate(fromSwiss('2026-11-28', '17:45')),
    gap = swissWallDate(fromSwiss('2027-03-14', '02:30'));
  eq(
    [
      w.getUTCDay(),
      w.getUTCHours(),
      w.getUTCMinutes(),
      w.getUTCDate(),
      gap.getUTCHours(),
      gap.getUTCMinutes(),
      gap.getUTCDate(),
    ],
    [6, 17, 45, 28, 2, 30, 14],
  );
});

group('Clock (?clock=, simulated, engine time & phone skew)');
test('parseClock, simulated clock, monotonic engineNow & skew correction', () => {
  for (const [s, want] of [
    ['2026-11-23T08:00', fromSwiss('2026-11-23', '08:00')],
    ['2026-11-23 08:00', fromSwiss('2026-11-23', '08:00')],
    ['2026-11-23', fromSwiss('2026-11-23', '00:00')],
    ['2026-11-23T07:00Z', Date.UTC(2026, 10, 23, 7)],
    ['2026-11-23T02:00-05:00', Date.UTC(2026, 10, 23, 7)],
    ['off', 'off'],
    ['OFF', 'off'],
    ['', null],
    [null, null],
    ['tomorrow', null],
    ['2026-13-45T08:00', null],
  ] as const)
    eq(parseClock(s, fromSwiss), want);
  for (const s of [
    '2026-11-23T08:00+01:00',
    '2026-11-23T08:00:00+0100',
    '2026-11-23T08:00:00.000%2B01:00',
    '2026-11-23+08:00+01:00',
    '2026-11-23 07:00Z',
    '2026-11-23+08:00',
  ])
    eq(
      parseClock(new URLSearchParams(`?clock=${s}`).get('clock'), fromSwiss),
      Date.UTC(2026, 10, 23, 7),
      `in an address: ${s}`,
    );

  let real = Date.UTC(2026, 11, 6, 15, 0),
    changes = 0;
  useBackend(memStorage(), 'session');
  const env = (param: string | null) => ({ now: () => real, perf: () => real - 1e12, param, fromSwiss });
  const at = fromSwiss('2026-11-23', '08:00'),
    c = makeClock(env('2026-11-23T08:00'));
  eq([c.simulated(), c.nowMs(), c.simS()], [true, at, Math.floor(at / 1000)]);
  real += 90e3;
  const again = makeClock(env(null));
  eq([c.nowMs(), again.simulated(), again.nowMs()], [at + 90e3, true, at + 90e3]);
  again.onChange(() => changes++);
  again.noteDate(new Date(real + 10 * MIN).toUTCString(), real - 1e12);
  assert(again.nowMs() === at + 90e3 && changes === 0 && Math.abs(again.engineNow() * 1000 - (at + 90e3)) < 1);
  again.noteT((at + 90e3) / 1000 - 0.3, real - 1e12);
  real += 1000;
  assert(Math.abs(again.engineNow() - ((at + 90e3) / 1000 + 0.7)) < 1e-6 && again.nowMs() === at + 91e3);
  again.stop();
  eq(
    [again.simulated(), again.nowMs(), again.simS(), changes, makeClock(env(null)).simulated()],
    [false, real, undefined, 1, false],
  );

  const started = makeClock(env(null));
  started.start(fromSwiss('2026-12-24', '18:30'));
  eq([started.simulated(), swissHm(started.nowMs()), makeClock(env(null)).simulated()], [true, '18:30', true]);
  started.start(NaN);
  eq(
    [swissHm(started.nowMs()), makeClock(env('off')).simulated(), makeClock(env(null)).simulated()],
    ['18:30', false, false],
  );

  const boom = () => {
    throw new Error('x');
  };
  useBackend(null, 'session');
  const rawC = makeClock({ now: () => real, perf: () => 0, param: 'garbage', fromSwiss });
  useBackend({ getItem: boom, setItem: boom, removeItem: boom }, 'session');
  const blk = makeClock({ now: () => real, perf: () => 0, param: '2026-11-23T08:00', fromSwiss });
  useBackend(null, 'session');
  eq([rawC.simulated(), rawC.nowMs(), blk.simulated(), blk.nowMs()], [false, real, true, at]);

  let perf = 0,
    prev = -Infinity,
    mono = true;
  const ce = makeClock({ now: () => Date.UTC(2026, 11, 6, 15, 0) + perf, perf: () => perf, param: null, fromSwiss });
  eq(ce.engineNow(), ce.nowMs() / 1000);
  ce.noteT(1000, 500);
  perf = 1000;
  const a = ce.engineNow();
  ce.noteT(1015, 15900);
  perf = 15950;
  const b = ce.engineNow();
  for (let k = 0; k < 200; k++) {
    if (k % 15 === 0) ce.noteT(1015 + k, 15500 + k * 1000 + (k % 30 ? 900 : 100));
    perf = 15500 + k * 1000;
    const t = ce.engineNow();
    mono &&= t >= prev;
    prev = t;
  }
  assert(Math.abs(a - 1000.5) < 1e-9 && b >= a + 14.9 && mono, 'monotonic noteT');
  const era = ce.era();
  ce.start(Date.UTC(2026, 0, 1));
  ce.noteT(1300, perf, era);
  eq(ce.engineNow() * 1000, ce.nowMs());
  ce.noteT(Date.UTC(2026, 0, 1) / 1000, perf);
  perf += 2000;
  near(ce.engineNow(), Date.UTC(2026, 0, 1) / 1000 + 2, 1e-6);

  const engine = Date.UTC(2026, 11, 6, 15, 0);
  let p2 = 1e6,
    phoneOff = 0,
    ch2 = 0;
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
    cs.nowMs() === engineAt() + 5000 &&
      ch2 === 0 &&
      Math.abs(cs.engineNow() * 1000 - engineAt()) <= 1200 &&
      SKEW_MIN_MS > 5000,
  );
  phoneOff = 7 * MIN;
  answer();
  assert(Math.abs(cs.nowMs() - engineAt()) <= 1200 && ch2 === 1 && Math.abs(cs.offset() + 7 * MIN) <= 1200);
  p2 += 10000;
  answer();
  eq(ch2, 1);
  phoneOff = 0;
  answer();
  const tLast = cs.engineNow();
  cs.noteDate('not a date', p2);
  cs.noteDate(null, p2);
  cs.noteT(NaN, p2);
  assert(
    Math.abs(cs.nowMs() - engineAt()) <= 1200 && cs.engineNow() >= tLast && ch2 === 2,
    'skew recovery & bad headers',
  );
});

test('a phone clock about 20 s off: corrected once, not to and fro', () => {
  const moved = (offS: number) => {
    let perf = 1e6,
      off = offS,
      seed = 1,
      changes = 0;
    const engineAt = () => Date.UTC(2026, 11, 14, 8) + perf,
      rnd = () => (seed = (seed * 16807) % 2147483647) / 2147483647;
    const c = makeClock({ now: () => engineAt() - off * 1000, perf: () => perf, param: null, fromSwiss });
    c.onChange(() => changes++);
    const answers = (n: number) => {
      for (let i = 0; i < n; i++) {
        perf += 15000 + rnd() * 1000;
        const at = engineAt();
        perf += 40 + rnd() * 360;
        c.noteDate(new Date(at).toUTCString(), perf);
      }
      return [changes, Math.round(c.offset() / 5000) * 5];
    };
    return [answers(120), ((off = 5), answers(40))];
  };
  eq([19, 20.2, 30, -20.8].map(moved), [
    [
      [0, 0],
      [0, 0],
    ],
    [
      [1, 20],
      [2, 0],
    ],
    [
      [1, 30],
      [2, 0],
    ],
    [
      [1, -20],
      [2, 0],
    ],
  ]);
});

finish('clock');
