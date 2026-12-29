// App UI tests: trip-reminders, journey-nav, saved-journeys-ui, live-say, journey-copy,
// journey-map rail tunnels, ski-season, categories, trip-ends, pins, location outside CH & search labels.
import fs from 'node:fs';
import { mock } from 'node:test';
import { gzipSync } from 'node:zlib';
import { Mode } from '../src/kante-api.ts';
import { packPlatforms } from '../src/platform-pack.ts';
import { STALL_MS, steadyFetch } from '../src/steady-fetch.ts';
import { fromSwiss } from '../src/swiss-time.ts';
import { viasOf } from '../src/shared-journey.ts';
import {
  APP_URL,
  SRC_URL,
  anyProxy,
  assert,
  defer,
  eq,
  fakeClassList,
  fakeEl,
  finish,
  group,
  nothing,
  stubExports,
  testAsync,
  tick,
  withGlobals,
  withMocks,
  withRules,
  type FakeEl,
  type MockSpec,
  sayer,
} from './test-util.mts';

const fmtHm = (ms: number) => new Date(ms).toISOString().slice(11, 16);
const mkBus = () => {
  const m: Record<string, (() => void)[]> = {};
  return {
    add: (t: string, fn: () => void) => (m[t] ||= []).push(fn),
    emit: (t: string) => (m[t] || []).forEach((f) => f()),
  };
};
const stub = (names: string[], extra?: Record<string, unknown>) => stubExports(names, extra, anyProxy());

withRules();
group('App journey UI');

type RemRide = {
  type: 'ride';
  t0: number;
  t1: number;
  s: {
    type: 'ride';
    line: { category: string; name: string };
    from: { quay: { stationName: string; label: string } };
    to: { quay: { stationName: string; label: string } };
    legs: { tripId: string; serviceDate: string; cancelled: boolean }[];
    live: { trip?: { cancelled?: boolean } }[];
  };
};
const remRide = (line: string, category: string, from: string, label: string, t0: number, tripId: string): RemRide => ({
  type: 'ride',
  t0,
  t1: t0 + 30 * 60_000,
  s: {
    type: 'ride',
    line: { category, name: line },
    from: { quay: { stationName: from, label } },
    to: { quay: { stationName: 'Thun', label: '4' } },
    legs: [{ tripId, serviceDate: '2026-12-10', cancelled: false }],
    live: [{}],
  },
});
const say = await sayer();
/** The engine says of the ride that it is cancelled, or `what`. */
const tell = (r: RemRide, what: Parameters<typeof say>[2] = [{ cancelled: true }]) => say({ parts: [r.s] }, {}, what);
interface KeptSpec {
  clean(saved: unknown): unknown;
  default(): unknown;
  empty(v: unknown): boolean;
}
/** trip-reminders.ts with a phone's alarms, a clock and a store the test holds; load() starts it (again). */
async function withReminders(
  T: number,
  fn: (rig: ReturnType<typeof remRig>, load: () => Promise<Record<string, any>>) => Promise<void>,
) {
  const rig = remRig(T);
  const remind = {
    schedule: (o: (typeof rig.scheduled)[number]) => Promise.resolve(rig.scheduled.push(o)),
    cancel: (o: { id: number }) => Promise.resolve(rig.cancelled.push(o.id)),
    ongoing: () => Promise.resolve(),
    clearOngoing: () => Promise.resolve(),
  };
  await withGlobals(
    {
      window: { Capacitor: { Plugins: { Remind: remind } } },
      document: rig.doc,
      addEventListener: (t: string, f: () => void) => rig.bus.win.add(t, f),
    },
    () =>
      withMocks(
        [
          ['settings.ts', { SETTINGS: { prefs: () => rig.prefs, onChange: nothing } }, SRC_URL],
          ['now.ts', { CLOCK: { offset: () => 0 }, nowMs: () => rig.now }, SRC_URL],
          [
            'store.ts',
            {
              jsonKey: (_n: string, spec: KeptSpec) => ({
                get: () => (rig.kept == null ? spec.default() : (spec.clean(JSON.parse(rig.kept)) ?? spec.default())),
                set: (v: unknown) => {
                  rig.kept = spec.empty(v) ? null : JSON.stringify(v);
                },
              }),
            },
            SRC_URL,
          ],
          ['state.ts', { journey: rig.journey, tracking: rig.tracking }],
          [
            'journey-steps.ts',
            {
              movedOff: (_: object, km: number) => km > 0.1,
              fmtTime: fmtHm,
              journeyEnd: () => T + 3600_000,
              journeyStart: () => T,
              lineLabel: (l: { name: string }) => l.name,
              stopName: (c: { quay?: { stationName?: string } }) => c.quay?.stationName || '',
            },
          ],
          ['line-colors.ts', { categoryMode: (c: string) => (c === 'B' ? 'bus' : 'train') }, SRC_URL],
        ],
        async () =>
          withMocks(
            [['ride-trouble.ts', { ...(await import(new URL(`ride-trouble.ts?t${++remLoads}`, APP_URL).href)) }]],
            () =>
              fn(rig, async () => {
                Object.assign(rig.bus, { doc: mkBus(), win: mkBus() });
                const rem = await import(new URL(`trip-reminders.ts?t${++remLoads}`, APP_URL).href);
                rem.start();
                return rem;
              }),
          ),
      ),
  );
}
let remLoads = 0;
const remRig = (T: number) => {
  const bus = { doc: mkBus(), win: mkBus() },
    classes = new Set(['following']);
  return {
    now: T,
    kept: null as string | null,
    prefs: { tripNotice: true, alightBuzz: false },
    bus,
    classes,
    journey: { conn: { t0: T }, dest: { title: 'Thun' }, steps: [] as (RemRide | { type: 'walk' })[] },
    tracking: {
      fixAt: 0,
      track: null as null | { i: number; kmIn?: number; off?: boolean; arrived?: boolean; missed?: RemRide },
    },
    scheduled: [] as { id: number; at: number; title: string; body: string }[],
    cancelled: [] as number[],
    doc: {
      visibilityState: 'visible',
      body: { classList: { contains: (c: string) => classes.has(c) } },
      getElementById: () => null,
      addEventListener: (t: string, f: () => void) => bus.doc.add(t, f),
    },
    setVis(v: boolean) {
      this.doc.visibilityState = v ? 'visible' : 'hidden';
      bus.doc.emit('visibilitychange');
    },
    poll(rem: Record<string, any>, chg: () => void = nothing) {
      rem.seeRides();
      chg();
      bus.win.emit('app:live-changed');
    },
  };
};

await testAsync('trip-reminders: background platform/cancel notices & Live Update chip', async () => {
  const T = Date.UTC(2026, 11, 10, 5, 0),
    ride = remRide;
  await withReminders(T, async (rig, load) => {
    const { journey, tracking, scheduled, cancelled, prefs, classes } = rig,
      rem = await load();
    const setVis = (v: boolean) => rig.setVis(v),
      live = (chg?: () => void) => rig.poll(rem, chg);
    const last = () => scheduled.at(-1)!;
    const s1 = ride('S1', 'S', 'Bern', '49', T + 10 * 60_000, 'ch:s1'),
      bus = ride('8', 'B', 'Thun', 'B', T + 50 * 60_000, 'ch:b8');
    // The bell's trip is called as in a link, for the native app and a new timetable to know it again
    const from = { quay: { ...s1.s.from.quay, stationId: 'st:b' }, aimedDep: T / 1000 + 600 };
    journey.steps = [{ ...s1, s: { ...s1.s, from } }];
    await rem.toggleLeave();
    eq(JSON.parse(rig.kept!).leave.trip, `Thun|st:b@${T / 1000 + 600}@S1|Bern`);
    assert(rem.leaveSet(), 'bell');
    await rem.toggleLeave();
    assert(!rem.leaveSet(), 'no bell');
    scheduled.length = cancelled.length = 0;
    journey.steps = [{ type: 'walk' }, s1, bus];
    live();
    live(() => (s1.s.from.quay.label = '7'));
    eq(scheduled.length, 0);
    setVis(false);
    live();
    live(() => (s1.s.from.quay.label = ''));
    eq(scheduled.length, 0);
    live(() => (s1.s.from.quay.label = '12'));
    eq(
      [scheduled.length, last().id, last().title, last().body],
      [1, 950, 'Platform changed', 'The S1 at 05:10 from Bern leaves from Platform 12, not 7.'],
    );
    live();
    eq(scheduled.length, 1);
    live(() => tell(bus));
    eq(
      [scheduled.length, last().title, last().body],
      [
        2,
        'Ride cancelled',
        'The S1 at 05:10 from Bern leaves from Platform 12, not 7. The 8 at 05:50 from Thun is cancelled. Open the app for another way.',
      ],
    );
    live(() => (s1.s.from.quay.label = '13'));
    assert(
      scheduled.length === 3 &&
        last().title === 'Ride cancelled' &&
        /Platform 13, not 12\. The 8 at 05:50 from Thun is cancelled/.test(last().body),
    );
    live(() => tell(bus, []));
    eq(
      [scheduled.length, last().title, last().body],
      [4, 'Platform changed', 'The S1 at 05:10 from Bern leaves from Platform 13, not 12.'],
    );
    setVis(true);
    setVis(false);
    live(() => (bus.s.from.quay.label = 'C'));
    eq([scheduled.length, last().body], [5, 'The 8 at 05:50 from Thun leaves from Bay C, not B.']);
    tracking.track = { i: 2 };
    live(() => (s1.s.from.quay.label = '14'));
    eq(scheduled.length, 5);
    tracking.track = null;
    s1.t0 = T - 60_000;
    live(() => tell(s1));
    assert(scheduled.length === 6 && /The S1 at 04:59 from Bern is cancelled/.test(last().body));
    for (const setup of [
      () => Object.assign(s1, { t0: T - 3 * 60_000 }) && tell(s1, []) && (s1.s.from.quay.label = '15'),
      () =>
        Object.assign(s1, { t0: T + 10 * 60_000 }) &&
        Object.assign(prefs, { tripNotice: false }) &&
        (s1.s.from.quay.label = '16'),
      () => Object.assign(prefs, { tripNotice: true }) && (classes.delete('following'), (s1.s.from.quay.label = '17')),
    ]) {
      live(setup);
      eq(scheduled.length, 6);
    }
    classes.add('following');
    setVis(true);
    assert(cancelled.includes(950), 'cleared in sight');
    setVis(false);
    const s2 = ride('S2', 'S', 'Bern', '3', T + 20 * 60_000, 'ch:s2');
    journey.steps = [{ type: 'walk' }, s2];
    live(() => (s2.s.from.quay.label = '5'));
    eq([scheduled.length, last().body], [7, 'The S2 at 05:20 from Bern leaves from Platform 5, not 3.']);
    live(() => tell(s2, [{ board: { leftOut: true } }]));
    eq(
      [scheduled.length, last().title, last().body, rem.chipText(T)],
      [8, 'Stop skipped', 'The S2 at 05:20 from Bern no longer stops at Bern. Open the app for another way.', ''],
      'the stop to get on is left out',
    );
    const taken = cancelled.length;
    live(() => (rig.now = T + 21 * 60_000));
    eq([scheduled.length, cancelled.length], [8, taken], 'its time come, no GPS: the notice stays');
    live(() => Object.assign(tracking, { fixAt: Date.now(), track: { i: 1, kmIn: 1 } }));
    eq(
      [scheduled.length, cancelled.slice(taken), rem.chipText(rig.now)],
      [8, [950], '29 min'],
      'on board: of no matter',
    );
    live(() => ((rig.now = T + 30 * 60_000), tell(s2, [{ alight: { leftOut: true } }])));
    eq(
      [scheduled.length, last().body],
      [9, 'The S2 at 05:20 from Bern no longer stops at Thun. Open the app for another way.'],
      'the stop to get off, while riding',
    );
    live(() => tell(s2, []));
    eq([scheduled.length, cancelled.at(-1)], [9, 950], 'it stops there again');
    rig.now = T;
    live(() => (s2.s.from.quay.label = '9'));
    const n = cancelled.length;
    rem.cancelReminders(false);
    eq([scheduled.length, cancelled.slice(n)], [10, [950]], 'no longer followed: the notice goes');
    assert(!/S1|The 8/.test(last().body), 'new journey');
    setVis(true);
    setVis(false);
    live(() => (s2.s.from.quay.label = '6'));
    const bef = scheduled.length;
    s2.t0 = T - 3 * 60_000;
    const s3 = ride('S3', 'S', 'Bern', '9', T + 30 * 60_000, 'ch:s3');
    journey.steps = [{ type: 'walk' }, s2, s3];
    live();
    live(() => (s3.s.from.quay.label = '10'));
    eq([scheduled.length, last().body], [bef + 1, 'The S3 at 05:30 from Bern leaves from Platform 10, not 9.']);
    const a = ride('S1', 'S', 'Bern', '49', T + 4 * 60_000, 'ch:c1'),
      b = ride('8', 'B', 'Thun', 'B', T + 50 * 60_000, 'ch:c2');
    journey.steps = [{ type: 'walk' }, a, b];
    for (const [dt, want] of [
      [0, '4 min'],
      [250_000, '30 min'],
      [2070_000, '16 min'],
      [2980_000, 'Now'],
      [-4200_000, '05:04'],
      [3630_000, '20 min'],
      [4860_000, ''],
    ] as const)
      eq(rem.chipText(T + dt), want);
    tracking.track = { i: 2, arrived: true };
    eq(rem.chipText(T), '');
    tracking.track = null;
    tell(a);
    eq([rem.chipText(T), rem.chipText(T + 2070_000)], ['', '16 min']);
  });
});

await testAsync("trip-reminders: your stop's alarms follow the live times with the screen off", async () => {
  const T = Date.UTC(2026, 11, 10, 5, 0),
    min = 60_000;
  await withReminders(T, async (rig, load) => {
    const { journey, tracking, scheduled, cancelled } = rig;
    let rem = await load(),
      trips = 0,
      from = [0, 0];
    rig.prefs.alightBuzz = true;
    const live = (chg?: () => void) => rig.poll(rem, chg),
      cancel =
        (r: RemRide, cancelled = true) =>
        () =>
          tell(r, [{ cancelled }]);
    const mark = () => (from = [scheduled.length, cancelled.length]);
    /** The stop alarms set (step, minute) and taken back (step) since the last look. */
    const since = () => {
      const [n, c] = from,
        isStop = (id: number) => id >= 100 && id < 900;
      mark();
      return [
        scheduled
          .slice(n)
          .filter((o) => isStop(o.id))
          .map((o) => [o.id - 100, (o.at - T) / min]),
        cancelled
          .slice(c)
          .filter(isStop)
          .map((id) => id - 100),
      ];
    };
    const states = () =>
      (rig.kept ? JSON.parse(rig.kept).stops : [])
        .map((x: { id: number; state: string }) => `${x.id - 100} ${x.state}`)
        .join();
    /** A trip (the S1 at your stop at minute 40, the bus at 80), then the screen off at T. */
    const screenOff = (a1 = 40) => {
      rig.now = T;
      tracking.track = null;
      rig.setVis(true);
      const a = remRide('S1', 'S', 'Bern', '49', T + 10 * min, `ch:a${++trips}`),
        b = remRide('8', 'B', 'Thun', 'B', T + 50 * min, `ch:b${trips}`);
      a.t1 = T + a1 * min;
      journey.steps = [{ type: 'walk' }, a, b];
      mark();
      rig.setVis(false);
      return { a, b };
    };
    const move = (r: RemRide, m: number) => () => (r.t1 = T + m * min);

    let { a, b } = screenOff();
    eq(
      since(),
      [
        [
          [1, 38],
          [2, 78],
        ],
        [],
      ],
      'one for each ride',
    );
    live();
    eq(since(), [[], []], 'times as they were');
    live(move(a, 46));
    eq(since(), [[[1, 44]], []], '6 min late: moved');
    for (const s of [10, 20, 30]) live(move(a, 46 + s / 60));
    eq(since(), [[], []], '30 s in all: left');
    live(move(a, 47));
    eq(since(), [[[1, 45]], []], 'a minute since it was set: moved');
    live(cancel(b));
    eq([since(), states()], [[[], [2]], '1 set,2 off'], 'the bus cancelled');
    live(cancel(b, false));
    eq([since(), states()], [[[[2, 78]], []], '1 set,2 set'], 'no longer cancelled');
    live(move(a, 1));
    eq(since(), [[[1, 0]], []], 'caught up, under two minutes away: now');
    live(move(a, 40));
    eq(since(), [[], []], 'come already: not again');
    rig.setVis(true);
    eq([since(), rig.kept], [[[], [1, 2]], null], 'in sight: taken back');

    ({ a, b } = screenOff());
    mark();
    live(() => (tell(a, [{ alight: { leftOut: true } }]), tell(b, [{ board: { leftOut: true } }])));
    eq(since(), [[], [1, 2]], 'your stops left out: none');
    rig.now = T + 51 * min;
    mark();
    live(() => (b.t1 = T + 79 * min));
    eq(since(), [[], []], 'its time come, no GPS: none still');
    Object.assign(tracking, { fixAt: Date.now(), track: { i: 2, kmIn: 1 } });
    live(() => (b.t1 = T + 80 * min));
    eq(since(), [[[2, 78]], []], 'on board all the same: set again');

    ({ a } = screenOff());
    rig.now = T + 39 * min;
    mark();
    live(move(a, 45));
    live(cancel(a));
    tracking.track = { i: 2 };
    live();
    eq(since(), [[], []], 'come, then late, cancelled, behind you: left');

    ({ a } = screenOff());
    rig.now = T + 37.5 * min;
    mark();
    live(move(a, 37.4));
    eq(since(), [[[1, 37.5]], []], 'arrival now in the past, never came: now');

    ({ a } = screenOff(1));
    eq([since(), states()], [[[[2, 78]], []], '1 skipped,2 set'], 'within two minutes as the screen went off');
    live(move(a, 10));
    eq(since(), [[], []], 'skipped, then late: still none');

    ({ a } = screenOff());
    live(cancel(a));
    rig.now = T + 39 * min;
    mark();
    live(cancel(a, false));
    eq(since(), [[[1, 39]], []], 'uncancelled within the two minutes: now');

    ({ a } = screenOff());
    rig.now = T + 39 * min; // the S1's has come; the route updated: another ride in its place, the S1 in the bus's
    const x = remRide('IR 15', 'IR', 'Bern', '6', T + 30 * min, 'ch:x1');
    x.t1 = T + 45 * min;
    journey.steps = [{ type: 'walk' }, x, a];
    mark();
    live();
    eq(since(), [[[1, 43]], [2]], "the new ride its own, the bus's taken back, the S1 not said again");
    assert(/IR 15/.test(scheduled.at(-1)!.body), scheduled.at(-1)!.body);
    live();
    live(move(a, 45));
    eq(since(), [[], []], 'nor at the next live times, late or not');

    ({ a } = screenOff());
    tracking.track = { i: 1, missed: a };
    mark();
    live();
    eq(since(), [[], [1]], 'missed: taken back');

    ({ a, b } = screenOff()); // Android starts the app again out of sight: what it had set, and an older app's id alone
    rig.kept = JSON.stringify({
      leave: null,
      stops: [{ id: 101, key: `ch:a${trips}@2026-12-10>Thun`, at: a.t1, fire: a.t1 - 2 * min, state: 'set' }, 102, 102],
    });
    rem = await load();
    eq(states(), '1 set,2 set', 'kept, each once');
    mark();
    live(() => (move(a, 45)(), cancel(b)()));
    eq([since(), states()], [[[[1, 43]], [2]], '1 set'], 'started again: moved, taken back');
  });
});

await testAsync(
  "trip-reminders: in the app's language, names and times as they are, English until the words are there",
  async () => {
    const T = Date.UTC(2026, 11, 10, 5, 0),
      min = 60_000;
    type Lang = { code: string; say: (t: string, cb: (t: string) => void) => void };
    const asked = new Set<string>(),
      late: (() => void)[] = [];
    const own = (code: string) =>
      JSON.parse(fs.readFileSync(new URL(`../../../shared/i18n/${code}.json`, import.meta.url), 'utf8')) as Record<
        string,
        string
      >;
    const speaks = (code: string, words = own(code), wait = false): Lang => ({
      code,
      say: (t, cb) => {
        asked.add(t);
        wait ? late.push(() => cb(words[t])) : cb(words[t]);
      },
    });
    await withReminders(T, async (rig, load) => {
      const win = (globalThis as unknown as { window: { APP_LANG?: Lang } }).window,
        { journey, scheduled } = rig;
      win.APP_LANG = speaks('de', undefined, true);
      const rem = await load(),
        s1 = remRide('S1', 'S', 'Bern', '7', T + 10 * min, 'ch:s1'),
        last = () => [scheduled.at(-1)!.title, scheduled.at(-1)!.body];
      rig.prefs.alightBuzz = true;
      journey.steps = [s1];
      const stopSaid = () => (rig.setVis(true), rig.setVis(false), last());
      eq(stopSaid(), ['Next stop: Thun', 'Get off the S1 at Thun (05:40)'], 'the words still loading: English');
      late.splice(0).forEach((f) => f());
      eq(
        [stopSaid(), rem.chipText(T + 10 * min - 1000)],
        [['Nächster Halt: Thun', 'S1: in Thun aussteigen (05:40)'], 'Jetzt'],
      );
      const moved = (label: string) => (rig.poll(rem), rig.poll(rem, () => (s1.s.from.quay.label = label)), last());
      eq(moved('12'), ['Abfahrtsort geändert', 'S1 um 05:10 ab Bern fährt ab Gleis 12, nicht 7.']);
      win.APP_LANG = speaks('fr');
      eq(
        moved('9'),
        ['Changement de voie ou de quai', 'S1 de 05:10, départ Bern : part de la voie 9, pas 12.'],
        'another language chosen',
      );
      win.APP_LANG = speaks('it');
      rig.poll(rem, () => tell(s1));
      eq(last(), ['Corsa soppressa', 'S1 delle 05:10 da Bern: soppresso. Aprire l’app per un’altra soluzione.']);
      win.APP_LANG = speaks('es', {
        ...Object.fromEntries([...asked].map((t) => [t, t])),
        'Next stop: {1}': 'Parada: {1}',
        'Get off the {1} at {2} ({3})': 'Baje en {2} ({3})',
      });
      tell(s1, []);
      eq(stopSaid(), ['Parada: Thun', 'Get off the S1 at Thun (05:40)'], 'a translation that lost a name: English');
    });
    for (const code of ['de', 'fr', 'it']) {
      const words = own(code),
        marks = (t = '') => [...t.matchAll(/\{\d\}/g)].map(String).sort().join();
      eq(
        [...asked].filter((t) => !words[t] || marks(words[t]) !== marks(t)),
        [],
        `${code}: every text, with its names`,
      );
    }
    assert(asked.size > 15 && ![...asked].some((t) => /Thun|Bern|S1/.test(t)), 'no name is sent to be translated');
  },
);

await testAsync('journey-nav: reload restore, follow expiry, openSaved races & via reload', async () => {
  const marker: { remove(): void; setLngLat(): typeof marker; addTo(): void } = {
    remove: nothing,
    setLngLat: () => marker,
    addTo: nothing,
  };
  const toasts: string[] = [],
    vias: unknown[] = [],
    calls = { showOptions: 0, startFollowing: 0 };
  let shown: object | null = null,
    seq = 0,
    taken = true,
    followed = 0,
    tripEnd = Date.now() + 3600_000,
    options = 2;
  let located: Promise<void> = Promise.resolve();
  const plans: { origin?: { ll: number[] }; restore?: boolean }[] = [],
    { keptOrigin } = await import(new URL('state.ts?kept', APP_URL).href);
  interface FakeLayer {
    open: boolean;
    at: number;
    opens: number;
    reopen?: (p: { d?: unknown }) => boolean;
    part?: { d?: unknown; h?: string };
  }
  const layers: Record<string, FakeLayer> = {};
  const openLayer = (name: string) => {
    const l = (layers[name] ??= { open: false, at: 0, opens: 0 });
    l.opens++;
    if (!l.open) l.at = ++seq;
    l.open = true;
  };
  const top = () =>
    Object.keys(layers)
      .filter((k) => layers[k].open)
      .sort((a, b) => layers[b].at - layers[a].at)[0] ?? null;

  await withMocks(
    [
      [
        'layers.ts',
        {
          LAYERS: {
            top,
            kind: (name: string, spec: { reopen?: (p: { d?: unknown }) => boolean }) => {
              const l: FakeLayer = (layers[name] = { open: false, at: 0, opens: 0, reopen: spec.reopen });
              return {
                open: (p?: { d?: unknown; h?: string }) => {
                  openLayer(name);
                  l.part = p;
                },
                closed: () => {
                  l.open = false;
                },
                close: () => {
                  l.open = false;
                },
                isOpen: () => l.open,
              };
            },
          },
        },
        SRC_URL,
      ],
      ['toast.ts', { showToast: (m: string) => toasts.push(m) }, SRC_URL],
      ['places.ts', { PlaceSearch: {} }, SRC_URL],
      ['engine.ts', { KANTE: {} }, SRC_URL],
      ['engine-journey.ts', { KanteJourney: {}, ridesOf: () => '' }, SRC_URL],
      ['map.ts', { map: { getZoom: () => 13, jumpTo: nothing } }],
      ['search.ts', { destMarker: marker, startMarker: marker, inputs: {} }],
      [
        'location.ts',
        { hereNow: () => null, hereLately: () => null, onceHere: (go: () => void) => go(), whenLocated: () => located },
      ],
      [
        'trip-ends.ts',
        {
          chooseTrip: () => (taken && openLayer('plan'), taken),
          setField: nothing,
          setFollowing: nothing,
          setPlanOpen: nothing,
          setStart: nothing,
          setVia: (v: unknown) => vias.push(v),
          showDestinationJourney: (_to: object, _quiet: boolean, _shared: object, again: (typeof plans)[number]) =>
            plans.push(again),
        },
      ],
      ['routing.ts', { endJourney: nothing }],
      ['journey-steps.ts', { journeyEnd: () => tripEnd }],
      ['sheet.ts', { setDetent: nothing }],
      [
        'journey-actions.ts',
        {
          overview: nothing,
          onboardStart: nothing,
          journeyForAll: (s: object) => s,
          shownJourney: () => shown,
          startFollowing: () => (followed++, calls.startFollowing++),
          copyGone: nothing,
          copyLoaded: nothing,
          reopening: nothing,
        },
      ],
      [
        'sheet-content.ts',
        {
          chosenOnboard: () => null,
          endOnboard: nothing,
          optionCount: () => options,
          showOptions: () => calls.showOptions++,
          showPicked: nothing,
        },
      ],
      ['state.ts', { journey: { options: null }, searchState: {}, ownEnds: () => ({}), keptOrigin }],
    ],
    async () => {
      const nav = await import(new URL('journey-nav.ts?t2', APP_URL).href),
        d = { rides: 'x' };
      assert(layers.trip.reopen!({ d }) === true, 'reopen accepted');
      layers.trip.open = true;
      eq(nav.restoring(), d);
      layers.trip.open = false;
      eq(nav.restoring(), undefined);
      layers.trip.open = layers.follow.open = true;
      layers.trip.reopen!({ d });
      nav.restoreDropped();
      assert(!layers.trip.open && !layers.follow.open && !toasts.length, 'restoreDropped');
      layers.trip.open = true;
      eq(nav.restoring(), undefined);
      layers.follow.open = true;
      nav.restoreDropped();
      assert(layers.trip.open && layers.follow.open, 'no pending leaves open');
      layers.trip.open = layers.follow.open = false;
      layers.follow.reopen!({ d });
      layers.follow.open = true;
      eq(nav.restoring(), d);
      nav.restoreDropped();
      layers.trip.reopen!({ d });
      layers.trip.open = true;
      nav.restored(false);
      assert(toasts.length === 1 && /isn’t offered any more/.test(toasts[0]) && !layers.trip.open);
      nav.restored(false);
      eq(toasts.length, 1);
      layers.follow.reopen!({ d });
      layers.follow.open = true;
      nav.restored(true);
      assert(followed === 1 && layers.follow.open, 'refollow');
      tripEnd = Date.now() - 2 * 3600_000;
      layers.follow.reopen!({ d });
      nav.restored(true);
      assert(followed === 1 && !layers.follow.open, 'expired follow');
      tripEnd = Date.now() + 3600_000;
      calls.startFollowing = 0;
      const saved = {
        from: { title: 'Bern', lngLat: [7.44, 46.95] },
        to: { title: 'Thun', lngLat: [7.63, 46.75] },
        mode: 'dep',
        at: 1e9,
        rides: 'ic|1',
        description: 'x',
      };
      layers.trip.open = true;
      nav.openSaved(saved);
      assert(!layers.trip.open && !!nav.restoring() && nav.restoring()!.rides === 'ic|1', 'openSaved');

      await withGlobals({ location: { href: 'https://example.ch/' } }, async () => {
        nav.planClosed();
        shown = saved;
        const opens = layers.trip.opens;
        nav.restored(true);
        assert(
          nav.restoring() === undefined &&
            !layers.trip.open &&
            layers.trip.opens === opens &&
            !layers.plan.open &&
            !calls.showOptions &&
            !calls.startFollowing,
          'Back cancels openSaved',
        );
        nav.openSaved(saved);
        nav.restored(true);
        assert(layers.trip.open && toasts.length === 1, 'opened over list');
        layers.trip.open = false;
        options = 1;
        nav.openSaved(saved);
        nav.restored(true);
        options = 2;
        assert(!layers.trip.open && toasts.length === 1, 'single option');
        nav.openSaved(saved);
        openLayer('time');
        nav.restored(true);
        assert(!layers.trip.open && top() === 'time', 'layer above kept');
        layers.time.open = layers.trip.open = false;
        shown = null;
        nav.openSaved(saved);
        nav.restored(false);
        assert(toasts.length === 2 && !layers.trip.open, 'saved gone toast');
        taken = false;
        nav.openSaved(saved);
        taken = true;
        nav.restored(false);
        assert(nav.restoring() === undefined && toasts.length === 2, 'refused openSaved');
        const olten = { title: 'Olten', lngLat: [7.9, 47.35], kanteId: 'st:olten', stayS: 600 };
        const ends = { to: { title: 'Thun', lngLat: [7.63, 46.75] }, from: { title: 'Bern', lngLat: [7.44, 46.95] } };
        layers.plan.reopen!({ d: { ...ends, via: olten } });
        await Promise.resolve();
        eq(vias.at(-1), olten);
        layers.plan.reopen!({ d: ends });
        await Promise.resolve();
        eq(vias.at(-1), null);
        located = new Promise(() => {});
        const v = { title: 'Pin', lngLat: [7.5, 47], stayS: 900 };
        const pd = {
          ...ends,
          from: null,
          origin: { ll: [7.44, 46.95], label: 'Your location' },
          via: v,
          query: { mode: 'dep', date: '', time: '' },
        };
        const fd = {
          from: ends.from,
          to: ends.to,
          mode: 'dep',
          at: 1800000000,
          rides: 'st:a|1800000060|st:b|S1',
          via: v,
        };
        layers.plan.open = layers.follow.open = true;
        layers.plan.reopen!({ d: pd });
        layers.follow.reopen!({ d: fd });
        await Promise.resolve();
        nav.viaDropped();
        const p = layers.plan.part as { d?: { via?: unknown }; h?: string },
          f = layers.follow.part as { d?: { via?: unknown }; h?: string };
        assert(
          !!p &&
            !p.d?.via &&
            !p.h &&
            !!f &&
            !f.d?.via &&
            f.h === undefined && // (no link of where you are)
            !(nav.restoring() as { via?: unknown } | undefined)?.via,
          'viaDropped rewrites',
        );
        assert(pd.via === v && p?.d !== pd, 'rewrites copy');
        eq(
          plans.at(-1),
          { query: pd.query, origin: pd.origin, restore: true },
          'followed: from where it began, without waiting for a fix',
        );
        nav.planClosed();
        const planned = plans.length;
        layers.plan.open = true;
        layers.plan.reopen!({ d: pd });
        await Promise.resolve();
        eq(plans.length, planned, 'not followed: a fix first');
        located = Promise.resolve();
        for (const [min, kept] of [
          [14, true],
          [16, false],
        ] as const) {
          nav.planClosed();
          layers.plan.open = true;
          const origin = { ...pd.origin, you: true, at: Date.now() - min * 60_000 };
          layers.plan.reopen!({ d: { ...pd, origin } });
          await tick();
          eq(plans.at(-1)?.origin, kept ? origin : undefined, `no fix came: from where you were ${min} min ago`);
        }
      });
    },
  );
});

await testAsync('saved-places-ui: bookmark saving, removal, cap, expiry, delay extension & via rows', async () => {
  const T0 = Date.UTC(2026, 11, 13, 7),
    MIN = 60_000,
    HOUR = 60 * MIN,
    MAX = 2;
  let now = T0,
    start = T0,
    end = T0 + HOUR,
    shown: Record<string, unknown> | null = null,
    viaAt: { i: number; walk?: string } | null = null;
  type Entry = { id: string; j: { rides: string }; dep: number; arr: number };
  let saved: Entry[] = [];
  const toasts: string[] = [],
    extended: [string, number][] = [],
    rows: { title: string; sub: string }[] = [];
  const BERN = { title: 'Bern', lngLat: [7.44, 46.95] };
  const quay = {
    stationId: 'st:8507000' as string | undefined,
    stationName: 'Bern',
    pos: { lonE7: 74390000, latE7: 469500000 },
  };
  const ride = {
    type: 'ride',
    t0: T0 + 10 * MIN,
    depLL: [7.4391, 46.949] as number[] | undefined,
    s: { from: { quay, planned: T0 + 8 * MIN } },
  };
  const journey = { conn: {}, steps: [{ type: 'walk' }, ride] };
  interface FakeBtn {
    on: boolean;
    removed: boolean;
    tap(): void;
    isConnected: boolean;
    classList: { toggle(c: string, on: boolean): void; contains(c: string): boolean };
    setAttribute(): void;
    remove(): void;
  }
  const text = (xs: ({ textContent?: string } | string)[]) =>
    xs.map((x) => (typeof x === 'string' ? x : x.textContent)).join('');

  await withGlobals({ document: { getElementById: fakeEl } }, () =>
    withMocks(
      [
        [
          'saved-places.ts',
          {
            MAX_FAVS: 10,
            MAX_JOURNEYS: MAX,
            label: () => '',
            SAVED_PLACES: { KEY: { onChange: nothing }, list: () => [], get: () => null },
            SAVED_JOURNEYS: {
              KEY: { onChange: nothing },
              gone: (e: { arr: number }, at: number) => e.arr + 7200 <= at / 1000,
              find: (j: { rides: string }) => saved.find((e) => e.j.rides === j.rides) ?? null,
              add: (j: { rides: string }, dep: number, arr: number) =>
                saved.length < MAX && !!saved.push({ id: j.rides, j, dep, arr }),
              remove: (id: string) => ((saved = saved.filter((e) => e.id !== id)), true),
              extend: (id: string, arr: number) => (
                extended.push([id, arr]), (saved.find((e) => e.id === id)!.arr = arr), true
              ),
              count: () => saved.length,
              list: () => saved,
            },
          },
          SRC_URL,
        ],
        ['toast.ts', { showToast: (m: string) => toasts.push(m) }, SRC_URL],
        ['now.ts', { nowMs: () => now }, SRC_URL],
        ['places.ts', { PlaceSearch: null }, SRC_URL],
        ['settings.ts', { SETTINGS: { prefs: () => ({}) } }, SRC_URL],
        [
          'dom.ts',
          { mk: (_t: string, _c?: string | null, s?: string | null) => ({ textContent: s ?? '', translate: true }) },
          SRC_URL,
        ],
        ['state.ts', { journey, searchState: {} }],
        ['journey-actions.ts', { shownJourney: () => shown, journeyDescription: () => '07:00 · IC 8\nwalk 10 min' }],
        [
          'journey-steps.ts',
          {
            dayLabel: () => 'Today',
            kDur: (s: number) => `${s / 60} min`,
            journeyStart: () => start,
            journeyEnd: () => end,
            viaStep: () => viaAt,
            fmtTime: fmtHm,
            stopName: (c: { quay?: { stationName?: string } }) => c.quay?.stationName || '',
            planMs: (c: { planned: number }, w: string) => (w === 'dep' ? c.planned : null),
          },
        ],
        [
          'sheet.ts',
          {
            kIcon: nothing,
            uncoverSearch: nothing,
            kBtn: (_c: string, _l: string, onClick: () => void): FakeBtn => {
              const b: FakeBtn = {
                on: false,
                removed: false,
                tap: onClick,
                isConnected: true,
                setAttribute: nothing,
                classList: {
                  toggle: (_: string, on: boolean) => {
                    b.on = on;
                  },
                  contains: () => b.on,
                },
                remove: () => {
                  b.removed = true;
                },
              };
              return b;
            },
          },
        ],
        [
          'search.ts',
          { KIND: {}, inputs: {}, isPlaceResult: () => false, list: { append: nothing, classList: { add: nothing } } },
        ],
        ['search-pins.ts', { fillSubtitle: nothing, onTap: nothing, render: nothing }],
        ['pins.ts', { armMapPick: nothing }],
        [
          'trip-ends.ts',
          { choose: nothing, closeSearch: nothing, openPlaceResult: nothing, setField: nothing, startHere: nothing },
        ],
        [
          'search-history-ui.ts',
          {
            head: nothing,
            listRow: (_i: unknown, title: string[], sub: { textContent: string }[]) =>
              rows.push({ title: text(title), sub: text(sub) }),
          },
        ],
        ['journey-nav.ts', { openSaved: nothing }],
      ],
      async () => {
        const ui = await import(new URL('saved-places-ui.ts?t3', APP_URL).href);
        type SavedEntry = Entry & {
          j: {
            from: { title: string; lngLat: number[]; kanteId?: string };
            at: number;
            description: string;
            via?: { title?: string; kanteId?: string };
          };
        };
        const keep = (s: object): SavedEntry => {
          saved = [];
          toasts.length = 0;
          shown = { rides: 'ic|1', to: { title: 'Thun', lngLat: [7.63, 46.755] }, ...s };
          ui.saveButton()!.tap();
          return saved[0] as SavedEntry;
        };
        const AT = T0 / 1000 - 600,
          YOU = { title: 'Your location', lngLat: [7.43, 46.94] };
        let k = keep({ from: YOU, mode: 'dep', at: AT });
        assert(
          k.j.from.title === 'Bern' &&
            k.j.from.lngLat.join() === '7.4391,46.949' &&
            k.j.from.kanteId === 'st:8507000' &&
            k.dep === (T0 + 10 * MIN) / 1000 &&
            k.arr === (T0 + HOUR) / 1000 &&
            k.j.at === (T0 + 8 * MIN) / 1000 - 60 &&
            k.j.description === '07:10 · IC 8\nwalk 10 min',
          'from Your location',
        );
        const via = (kanteId: string) => ({ title: 'V', lngLat: [7, 46], kanteId, stayS: 600 });
        k = keep({ from: YOU, mode: 'dep', at: AT, via: via('st:8507000') });
        assert(
          k.j.from.title === 'Your location' &&
            k.j.from.lngLat.join() === '7.43,46.94' &&
            k.j.via?.kanteId === 'st:8507000' &&
            k.j.at === AT,
          'via at first station',
        );
        eq(
          [
            keep({ from: YOU, mode: 'dep', at: AT, via: via('st:8503000') }).j.via?.kanteId,
            keep({ from: BERN, mode: 'dep', at: AT, via: via('st:8507000') }).j.via?.kanteId,
          ],
          ['st:8503000', 'st:8507000'],
        );
        const pin = { title: 'Dropped pin', lngLat: [7.56, 46.48], stayS: 600 };
        viaAt = { i: 0, walk: 'to' };
        k = keep({ from: YOU, mode: 'dep', at: AT, via: pin });
        assert(k.j.via?.title === 'Dropped pin' && k.j.from.title === 'Your location', 'via pin before ride');
        k = keep({ from: BERN, mode: 'dep', at: AT, via: pin });
        assert(k.j.via?.kanteId === undefined && 'via' in k.j, 'via pin from named start');
        viaAt = { i: 2, walk: 'to' };
        assert('via' in keep({ from: YOU, mode: 'dep', at: AT, via: pin }).j, 'via pin after ride');
        quay.stationId = undefined;
        assert('via' in keep({ from: YOU, mode: 'dep', at: AT, via: pin }).j, 'via pin without station id');
        viaAt = null;
        ride.depLL = undefined;
        quay.stationId = 'ch:1:sloid:7000';
        k = keep({ from: { title: 'Map centre', lngLat: [7.43, 46.94] }, mode: 'arr', at: AT });
        assert(
          k.j.from.title === 'Bern' &&
            k.j.from.lngLat.join() === '7.439,46.95' &&
            !('kanteId' in k.j.from) &&
            k.j.at === AT,
          'from Map centre',
        );
        ride.depLL = [7.4391, 46.949];
        quay.stationId = 'st:8507000';
        k = keep({ from: BERN, mode: 'dep', at: AT });
        assert(
          k.j.from === BERN && k.j.at === AT && k.dep === T0 / 1000 && k.j.description.startsWith('07:00 '),
          'named start',
        );

        saved = [];
        toasts.length = 0;
        let b = ui.saveButton()!;
        assert(!b.on, 'empty');
        b.tap();
        assert(saved.length === 1 && b.on && /^Journey saved/.test(toasts[0]), 'saved');
        b.tap();
        assert(!saved.length && !b.on && toasts.length === 1, 'removed');
        b.tap();
        saved = [];
        b.tap();
        assert(!saved.length && !b.on && toasts.length === 2, 'removed meanwhile');
        saved = [
          { id: 'a', j: { rides: 'a' }, dep: 0, arr: 0 },
          { id: 'b', j: { rides: 'b' }, dep: 0, arr: 0 },
        ];
        b.tap();
        assert(saved.length === MAX && !b.on && /up to 2 journeys/.test(toasts[2]), 'full');
        saved = [];
        now = T0 + 3 * HOUR;
        b.tap();
        assert(b.removed && !saved.length && /is over/.test(toasts[3]), 'over');
        now = T0;
        b = ui.saveButton()!;
        b.tap();
        end += 5 * MIN;
        ui.refreshSave();
        assert(extended.length === 1 && extended[0][1] === (T0 + 65 * MIN) / 1000 && b.on, 'extended');
        ui.refreshSave();
        eq(extended.length, 1);

        await withGlobals({ document: { createElement: () => ({}) } }, async () => {
          const mkJ = (v?: object) => ({
            rides: 'ic|9',
            from: { title: 'Bern', lngLat: [7.44, 46.95] },
            to: { title: 'Thun', lngLat: [7.63, 46.755] },
            description: '07:00 · IC 8\n…',
            ...(v ? { via: v } : {}),
          });
          saved = [
            { id: 'a', j: mkJ({ title: 'Olten', lngLat: [7.9, 47.35], stayS: 300 }), dep: 1, arr: 2 },
            { id: 'b', j: mkJ({ title: 'Pin', lngLat: [7.5, 46.9], stayS: 0 }), dep: 1, arr: 2 },
            { id: 'c', j: mkJ(), dep: 1, arr: 2 },
          ];
          rows.length = 0;
          ui.renderSavedJourneys('to');
          eq(rows, [
            { title: 'Bern → Olten → Thun', sub: 'Today · Stay 5 min · 07:00 · IC 8' },
            { title: 'Bern → Pin → Thun', sub: 'Today · 07:00 · IC 8' },
            { title: 'Bern → Thun', sub: 'Today · 07:00 · IC 8' },
          ]);
        });
      },
    ),
  );
});

await testAsync('live-engine say, journey-actions copy, journey-map rail tunnels & skiSeason', async () => {
  let now = 1_000_000_000_000;
  const said: string[] = [],
    journeyLs = { list: false, steps: [] as object[] },
    doc = { hidden: false };
  interface FakeStop {
    dep: number;
    late: number;
    plat: string;
    name?: string;
    skipped?: boolean;
  }
  interface FakeRide {
    type: 'ride';
    line: { category: string; label: string };
    from: FakeStop;
    to: FakeStop;
    legs: { cancelled?: boolean }[];
    live: object[];
  }
  await withGlobals({ document: doc }, () =>
    withMocks(
      [
        [
          'journey-steps.ts',
          {
            movedOff: (_: object, km: number) => km > 0.1,
            applyLiveTimes: nothing,
            syncEnds: nothing,
            viaStep: () => null,
            isRide: (p: { type: string }) => p.type === 'ride',
            liveMs: (c: FakeStop) => c.dep + c.late * 60000,
            lateMin: (c: FakeStop) => c.late,
            lineLabel: (l: { label: string }) => l.label,
            modeOf: (cat: string) => cat,
            fmtTime: fmtHm,
            stopName: (c: FakeStop) => c.name,
          },
        ],
        ['tracking.ts', { tripLive: () => false }],
        [
          'live-vehicles.ts',
          { platformOf: (c: FakeStop) => c.plat, platformWord: () => 'Platform', vehUpdate: nothing },
        ],
        ['sheet-content.ts', { queueSheet: nothing, renderHead: nothing, renderSheet: nothing }],
        ['pill.ts', { askWithMap: nothing, updatePillTimes: nothing, updateProgress: nothing }],
        ['routing.ts', { refineWalks: nothing }],
        ['state.ts', { journey: journeyLs, tracking: {} }],
        ['engine.ts', { KANTE: {} }, SRC_URL],
        ['live.ts', { KANTE_LIVE: {} }, SRC_URL],
        ['engine-journey.ts', { KanteJourney: {}, walkQuay: nothing }, SRC_URL],
        [
          'announce.ts',
          {
            announce: (t: string | readonly (string | { asIs: string })[]) =>
              said.push(
                [t]
                  .flat()
                  .map((p) => (typeof p === 'string' ? p : p.asIs))
                  .join(' '),
              ),
          },
          SRC_URL,
        ],
        ['now.ts', { nowMs: () => now }, SRC_URL],
        ['trip-reminders.ts', { seeRides: nothing }],
      ],
      async () => {
        const LS = await import(new URL('live-engine.ts?t4', APP_URL).href);
        const r = (category: string, label: string, inMin: number, plat: string): FakeRide => ({
          type: 'ride',
          line: { category, label },
          from: { dep: now + inMin * 60000, late: 0, plat, name: 'Bern' },
          to: { dep: now + (inMin + 20) * 60000, late: 0, plat: '1', name: 'Thun' },
          legs: [{}],
          live: [{}],
        });
        const tram = r('tram', '7', 10, 'B'),
          train = r('train', 'S44', 40, '1'),
          conn = { parts: [{ type: 'walk' }, tram, { type: 'walk' }, train] },
          none = () => false,
          hear = (s: FakeRide, cancelled: boolean | null) =>
            cancelled != null &&
            say({ parts: [s] }, {}, [
              { cancelled, board: { leftOut: !!s.from.skipped }, alight: { leftOut: !!s.to.skipped } },
            ]);
        const poll = (chg: () => void, canc: (s: object) => boolean | null = none) => {
          said.length = 0;
          LS.seeLive(conn);
          chg();
          [tram, train].forEach((s) => hear(s, canc(s)));
          LS.sayLiveChanges(conn);
          return said.join(' ');
        };
        const seq: [() => void, string | RegExp, ((s: object) => boolean | null)?][] = [
          [nothing, ''],
          [() => (tram.from.late = 1), ''],
          [() => (tram.from.late = 3), `Tram 7 is 3 min late, leaves at ${fmtHm(tram.from.dep + 180000)}.`],
          [nothing, ''],
          [() => (tram.from.late = 4), ''],
          [() => (tram.from.late = 6), /Tram 7 is 6 min late/],
          [() => (tram.from.late = 0), /Tram 7 is on time again/],
          [() => (train.from.plat = '3'), 'S44 now leaves from platform 3.'],
          [nothing, ''],
          [nothing, 'S44 is cancelled.', (s) => s === train],
          [nothing, '', (s) => s === train],
          [nothing, '', (s) => (s === train ? null : false)],
          [nothing, '', (s) => s === train],
          [() => LS.seeLive({ parts: [r('bus', '3', 5, 'A')] }), '', (s) => s === train],
          [() => (train.from.plat = '–'), ''],
          [() => (train.from.plat = '3'), ''],
          [() => (train.from.plat = '5'), 'S44 now leaves from platform 5.'],
          [() => (train.from.skipped = true), 'S44 no longer stops at Bern.'],
          [nothing, ''],
          [() => (train.from.skipped = false), ''],
          [() => ((now = tram.from.dep + 15 * 60000), (tram.from.late = 9)), ''],
          [() => (tram.to.skipped = true), 'Tram 7 no longer stops at Thun.'],
          [nothing, ''],
          [() => ((journeyLs.list = true), (train.from.plat = '4')), '', (s) => s === train],
        ];
        for (const [chg, want, canc] of seq) {
          const got = poll(chg, canc);
          if (typeof want === 'string') eq(got, want);
          else assert(want.test(got), `${want} vs ${got}`);
        }
        journeyLs.list = false;
        const oth = { parts: [r('bus', '12', 5, 'C')] };
        said.length = 0;
        LS.seeLive(oth);
        (oth.parts[0] as FakeRide).from.late = 2;
        LS.sayLiveChanges(oth);
        assert(said.join(' ').startsWith('Bus 12 is 2 min late'), 'other journey');
        let trip: { parts: object[] } = { parts: [] };
        const other = { parts: [] }; // the header's urgent line
        for (const [state, key, line, want, c] of [
          ['alight', '1|7|Bellevue', 'Next stop', true],
          ['alight', '1|7|Bellevue', 'Get off', false],
          [null, '', '', false],
          ['alight', '1|7|Bellevue', 'Next stop', false],
          ['alight', '3|S44|Bern', 'S44 next stop', true],
          ['off', 'Off the route', '120 m away', true],
          ['off', 'Off the route', '150 m away', false],
          [null, '', '', false],
          ['off', 'Off the route', '90 m away', true],
          ['off', 'Missed Tram 7', 'Missed Tram 7? It left', true],
          [null, '', '', false],
          ['off', 'Off the route', '80 m away', true],
          ['off', 'Off the route', '80 m away', true, other],
        ] as const) {
          said.length = 0;
          LS.sayTripState(c ?? trip, state, key, [line]);
          eq(said, want ? [line] : [], `${state} ${line}`);
        }
        said.length = 0;
        doc.hidden = true;
        LS.sayTripState(trip, 'off', 'Off the route', ['1 m away']);
        doc.hidden = false;
        eq(said, [], 'a tab out of sight');
        LS.sayTripState(trip, 'off', 'Off the route', ['2 m away']);
        eq(said, ['2 m away'], 'still so on coming back: said then');
        LS.seeLive((trip = { parts: [r('bus', '12', 5, 'C')] })); // one poll: the change broken, by a delay
        said.length = 0;
        LS.sayTripState(trip, 'off', 'Not enough time', ['Not enough time to change']);
        (trip.parts[0] as FakeRide).from.late = 8;
        hear(trip.parts[0] as FakeRide, false);
        LS.sayLiveChanges(trip);
        assert(/^Not enough time to change · Bus 12 is 8 min late/.test(said.at(-1)!), `both said (${said.at(-1)})`);
        said.length = 0;
        LS.sayTripState(trip, 'off', 'Bus 12 is cancelled', ['Bus 12 is cancelled']);
        hear(trip.parts[0] as FakeRide, true);
        LS.sayLiveChanges(trip);
        eq(said, ['Bus 12 is cancelled'], 'a cancellation once');
        LS.seeLive((trip = { parts: [r('bus', '12', 5, 'C')] }));
        said.length = 0;
        LS.sayTripState(trip, 'off', 'Bus 12 no longer stops at', ['Bus 12 no longer stops at', { asIs: 'Thun' }]);
        (trip.parts[0] as FakeRide).to.skipped = true;
        hear(trip.parts[0] as FakeRide, false);
        LS.sayLiveChanges(trip);
        eq(said, ['Bus 12 no longer stops at Thun'], 'a stop left out, once');
      },
    ),
  );

  const T = Date.now();
  let stored: unknown = null;
  const journeyJc = { dest: null as null | { title: string }, conn: null as null | object, steps: [] as object[] };
  const docBus = mkBus(),
    winBus = mkBus(),
    docJc = { visibilityState: 'visible', addEventListener: docBus.add };
  await withGlobals({ document: docJc, addEventListener: winBus.add }, () =>
    withMocks(
      [
        [
          'store.ts',
          {
            jsonKey: () => ({
              get: () => stored,
              set: (v: unknown) => {
                stored = v;
              },
            }),
          },
          SRC_URL,
        ],
        ['now.ts', { nowMs: () => T }, SRC_URL],
        ['line-colors.ts', { categoryMode: () => 'train' }, SRC_URL],
        [
          'live-vehicles.ts',
          { cap: (s: string) => s, platformOf: (c: { plat: string }) => c.plat, platformWord: () => 'Platform' },
        ],
        [
          'journey-steps.ts',
          {
            isOnboard: () => false,
            movedOff: (_: object, km: number) => km > 0.1,
            dayLabel: () => 'Today',
            fmtTime: fmtHm,
            journeyStart: () => T,
            journeyEnd: () => T + 3600_000,
            lineLabel: (l: { name: string }) => l.name,
            stopName: (c: { name: string }) => c.name,
            stopUic: (c: { uic?: string }) => c.uic ?? '',
            isRide: () => false,
            planMs: () => null,
            viaStep: () => null,
          },
        ],
        ['state.ts', { journey: journeyJc, searchState: {}, sheet: {}, tracking: {} }],
        ['map.ts', stub(['map'])],
        ['toast.ts', stub(['showToast']), SRC_URL],
        ['location.ts', stub(['askForCompass', 'gpsOn', 'onPosition', 'onPositionError'])],
        ['trip-ends.ts', stub(['setFollowing'])],
        ['journey-map.ts', stub(['jBody', 'jFoot', 'jHandle', 'jHead', 'journeyEl', 'refreshRouteHighlight'])],
        ['tracking.ts', stub(['journeyProgress'])],
        ['follow-cam.ts', stub(['followCam', 'pauseFollowCam'])],
        ['vehicle-follow.ts', stub(['stopFollowing'])],
        ['sheet.ts', { ...stub(['kIcon', 'setDetent', 'sheetDetent']), h: () => ({ setAttribute: nothing }) }],
        ['sheet-content.ts', stub(['renderSheet', 'walkDirections'])],
        ['pill.ts', stub(['fitCoords', 'fitJourney', 'goToStep', 'mapPadding'])],
        ['geo.ts', stub(['lengthKm']), SRC_URL],
        [
          'shared-journey.ts',
          stub(['chainVias', 'linkPage', 'linkTrip', 'namedForAll', 'senders'], { viasOf }),
          SRC_URL,
        ],
        ['engine.ts', stub(['KANTE']), SRC_URL],
        ['pricing-history.ts', stub(['PRICING_HISTORY']), SRC_URL],
        ['extensions/slots.ts', stub(['SLOTS']), SRC_URL],
        ['engine-journey.ts', stub(['KanteJourney', 'ridesOf']), SRC_URL],
        ['journey-nav.ts', stub(['followOpened', 'stepLayer'])],
        ['announce.ts', stub(['focusOn']), SRC_URL],
      ],
      async () => {
        const JC = await import(new URL('journey-actions.ts?t5', APP_URL).href);
        JC.start();
        const ride = (plat: string) => ({
          type: 'ride',
          t0: T,
          t1: T + 1800_000,
          s: { line: { name: 'S1', category: 'S' }, from: { name: 'Bern', plat }, to: { name: 'Thun', plat: '2' } },
        });
        const setVis = (v: 'visible' | 'hidden') => {
          docJc.visibilityState = v;
          docBus.emit('visibilitychange');
        };
        Object.assign(journeyJc, { dest: { title: 'Thun' }, conn: {}, steps: [ride('49')] });
        setVis('hidden');
        eq((stored as { rides: { fromAt: string }[] }).rides[0].fromAt, 'Platform 49');
        Object.assign(journeyJc, { dest: null, conn: null, steps: [] });
        JC.reopening('Thun');
        winBus.emit('pagehide');
        setVis('hidden');
        assert(!!stored, 'stays on hide');
        journeyJc.dest = { title: 'Thun' };
        eq([JC.copyFor('Thun')?.rides[0].fromAt, JC.copyFor('Bern')], ['Platform 49', null]);
        Object.assign(journeyJc, { conn: {}, steps: [ride('7')] });
        setVis('visible');
        winBus.emit('app:live-changed');
        eq(JC.copyFor('Thun')?.rides[0].fromAt, 'Platform 49');
        setVis('hidden');
        journeyJc.steps = [ride('12')];
        winBus.emit('app:live-changed');
        eq(JC.copyFor('Thun')?.rides[0].fromAt, 'Platform 12');
        JC.copyLoaded();
        eq(JC.copyFor('Thun'), null);
        JC.reopening('Thun');
        JC.copyGone();
        assert(stored === null && JC.copyFor('Thun') === null, 'cleared');
        journeyJc.steps = [ride('3')];
        setVis('hidden');
        assert(!!stored && JC.copyFor('Thun') === null, 'fresh trip not shown');
        // The ticket: a single ride is SBB's first connection from then on; with changes SBB's connections by the same way
        const leg = (from: [string, string], to: [string, string], mode = 1) => ({
          type: 'ride',
          s: {
            legs: [{ line: { mode } }],
            from: { name: from[0], uic: from[1], dep: 1798448000 },
            to: { name: to[0], uic: to[1] },
          },
        });
        const O: [string, string] = ['Oberdiessbach', '8508255'],
          K: [string, string] = ['Konolfingen', '8508202'],
          B: [string, string] = ['Bern', '8507000'];
        const ticket = (...steps: object[]) => (
          (journeyJc.steps = steps),
          decodeURIComponent(
            JC.ticketLink()
              .href.replace('https://www.sbb.ch', '')
              .replace(/&day=.*moment=dep/, ''),
          )
        );
        eq(ticket(leg(O, K)), '/en/offer?stops=Oberdiessbach_I8508255~Konolfingen_I8508202&trip=0_0');
        eq(
          ticket(leg(O, K), leg(K, B)),
          '/en?stops=Oberdiessbach_I8508255~Konolfingen_I8508202~Bern_I8507000&via=true',
        );
        eq(ticket(leg(O, K, 3), leg(K, B)), '/en?stops=Oberdiessbach_I8508255~Bern_I8507000');
      },
    ),
  );

  const edge = (8531 / 16384) * 360 - 180,
    path: LngLat[] = [
      [edge - 0.001, 46.95],
      [edge, 46.95],
      [edge + 0.001, 46.95],
    ];
  const journeyRailParts = new WeakMap<LngLat[], { under: boolean }[]>(),
    feature = { properties: { kind: 'ride' } },
    events = new Map<string, (e?: unknown) => void>();
  let scheduled: (() => void) | undefined,
    writes = 0,
    reads = 0,
    moving = true;
  const rail = (tunnel: boolean, coords: LngLat[]) => ({
    properties: { class: 'rail', brunnel: tunnel ? 'tunnel' : '' },
    geometry: { type: 'LineString', coordinates: coords },
  });
  const tile = (key: string, feats: ReturnType<typeof rail>[], z = 14) => ({
    tileID: { canonical: { key, z, x: (key === 'first' ? 8530 : 8531) >> (14 - z), y: 5766 >> (14 - z) } },
    querySourceFeatures: (out: ReturnType<typeof rail>[]) => (reads++, out.push(...feats)),
  });
  const tiles = [tile('first', [rail(false, path.slice(0, 2))])];
  const map = {
    setMaxBounds: nothing,
    on: (e: string, fn: () => void) => events.set(e, fn),
    getZoom: () => 16,
    isMoving: () => moving,
    style: {
      tileManagers: {
        'base_v1.0.0': { getRenderableIds: () => tiles.map((_, i) => i), getTileByID: (i: number) => tiles[i] },
      },
      projection: {},
    },
    getBounds: () => ({ getWest: () => 7.43, getEast: () => 7.45, getSouth: () => 46.94, getNorth: () => 46.96 }),
    getSource: () => ({ setData: () => writes++ }),
    querySourceFeatures: () =>
      tiles.flatMap((t) => {
        const out: ReturnType<typeof rail>[] = [];
        t.querySourceFeatures(out);
        return out;
      }),
  };
  await withGlobals(
    { document: { getElementById: () => ({}) }, window: { setTimeout: (fn: () => void) => ((scheduled = fn), 1) } },
    () =>
      withMocks(
        [
          ['map.ts', { map, MAP_BOUNDS: [] }],
          [
            'state.ts',
            {
              searchState: {},
              journey: { steps: [{ type: 'ride', path, stops: [], s: { legs: [{ line: { mode: Mode.TRAM } }] } }] },
            },
          ],
          ['journey-steps.ts', { journeyRailParts, stepFeatures: () => [feature] }],
          ['settings.ts', { SETTINGS: { prefs: () => ({ stations3dMap: true }), onChange: () => 0 } }, SRC_URL],
        ],
        async () => {
          const { setRoute } = await import(new URL('journey-map.ts?t6', APP_URL).href);
          const flush = () => {
            const fn = scheduled;
            scheduled = undefined;
            fn?.();
          };
          setRoute([{ type: 'ride', path, stops: [], s: { legs: [{ line: { mode: Mode.TRAM } }] } }]);
          flush();
          eq(writes, 1);
          tiles.push(tile('next', [rail(true, path.slice(1))]));
          events.get('sourcedata')!({ sourceId: 'base_v1.0.0', tile: tiles[1] });
          flush();
          assert(journeyRailParts.get(path)?.some((p) => p.under) && writes === 2, 'tunnel while moving');
          moving = false;
          events.get('moveend')!();
          flush();
          eq([reads, writes], [2, 2]);
          tiles.push(tile('parent', [], 13));
          events.get('sourcedata')!({ sourceId: 'base_v1.0.0', tile: tiles[2] });
          flush();
          eq([reads, writes], [3, 2]);
        },
      ),
  );

  const { skiSeason } = await import(new URL('extensions/sport-core.ts', SRC_URL).href);
  const { askedAt } = await import(new URL('extensions/ski/route.ts', SRC_URL).href);
  for (const [iso, want] of [
    ['2026-11-30T12:00:00Z', false],
    ['2026-12-01T12:00:00Z', true],
    ['2026-04-30T12:00:00Z', true],
    ['2026-05-01T12:00:00Z', false],
    ['2027-01-15T12:00:00Z', true],
    ['2026-08-15T12:00:00Z', false],
    ['2026-11-30T23:30:00Z', true],
    ['2026-04-30T22:30:00Z', false],
  ] as const)
    eq(skiSeason(Date.parse(iso)), want, iso);
  for (const [date, time, dNow, tNow, add, want] of [
    ['', '', '2026-04-30', '23:59', 30_000, true],
    ['2026-04-30', '23:59', '2026-04-30', '10:00', 0, true],
    ['2026-11-30', '23:59', '2026-11-30', '10:00', 0, false],
    ['', '', '2026-11-30', '23:59', 30_000, false],
    ['2026-12-01', '08:00', '2026-11-30', '10:00', 0, true],
    ['2026-04-01', '08:00', '2026-05-02', '10:00', 0, false],
  ] as const)
    eq(skiSeason(askedAt({ date, time }, fromSwiss(dNow, tNow) + add)), want);
});

group('App places, search & location');

await testAsync('live-engine: features asked for at once when back online, vehicles drawn as they arrive', async () => {
  const win = mkBus(),
    asked: (boolean | undefined)[] = [],
    metaFns: (() => void)[] = [],
    journey: { conn: object | null } = { conn: null };
  let known = false,
    drawn = 0;
  await withGlobals(
    {
      addEventListener: win.add,
      document: { hidden: false, body: { classList: { contains: () => false } }, addEventListener: nothing },
    },
    () =>
      withMocks(
        [
          [
            'journey-steps.ts',
            stub([
              'applyLiveTimes',
              'syncEnds',
              'viaStep',
              'movedOff',
              'isRide',
              'liveMs',
              'lateMin',
              'lineLabel',
              'modeOf',
              'fmtTime',
              'stopName',
            ]),
          ],
          ['tracking.ts', { tripLive: () => false }],
          ['live-vehicles.ts', { platformOf: nothing, platformWord: nothing, vehUpdate: () => drawn++ }],
          ['sheet-content.ts', { queueSheet: nothing, renderHead: nothing, renderSheet: nothing }],
          ['pill.ts', { askWithMap: nothing, updatePillTimes: nothing, updateProgress: nothing }],
          ['routing.ts', { refineWalks: nothing }],
          ['state.ts', { journey, tracking: {} }],
          ['live.ts', { KANTE_LIVE: {} }, SRC_URL],
          [
            'engine.ts',
            {
              KANTE: {
                base: 'https://engine.test',
                RETRY_MS: 30000,
                ok: () => known,
                onMeta: (fn: () => void) => metaFns.push(fn),
                ready: async (force?: boolean) => (asked.push(force), force ? {} : null), // (an answer: no retry timer left)
              },
            },
            SRC_URL,
          ],
          ['engine-journey.ts', { KanteJourney: {}, walkQuay: nothing }, SRC_URL],
          ['announce.ts', { announce: nothing }, SRC_URL],
          ['now.ts', { nowMs: () => Date.now() }, SRC_URL],
          ['trip-reminders.ts', { seeRides: nothing }],
        ],
        async () => {
          const LE = await import(new URL('live-engine.ts?meta', APP_URL).href);
          LE.start();
          await tick();
          eq(asked, [null], 'asked as the page starts, offline');
          win.emit('online');
          await tick();
          eq(asked, [null, true], 'back online without a journey: asked again, forced');
          const before = drawn;
          known = true;
          metaFns.forEach((f) => f());
          eq(drawn, before + 1, 'drawn as the features arrive');
          journey.conn = { parts: [] };
          win.emit('online');
          await tick();
          eq(asked.length, 2, 'features known: not asked again');
        },
      ),
  );
});

await testAsync('categories: time-of-day chip ordering & stale load toast isolation', async () => {
  const trip = { req: 0 },
    popup = { req: 0 },
    located: (() => void)[] = [];
  let boards = 0,
    top: string | null = null,
    departures = nothing;
  const list = fakeEl(),
    toast = { textContent: '', shown: false };
  let toastId = 0,
    clock = 0;
  const showToast = (m: string) => (Object.assign(toast, { textContent: m, shown: true }), ++toastId);
  const hideToast = (id: number) => {
    if (id === toastId) toast.shown = false;
  };
  const shows = (m: string | RegExp) =>
    toast.shown && (typeof m === 'string' ? toast.textContent === m : m.test(toast.textContent));
  let online = defer<{ results: unknown[] } | null>(),
    sheet = defer<object | null>();
  const searchState: { category: unknown; results: unknown[]; reqId: number } = {
    category: null,
    results: [],
    reqId: 0,
  };

  await withGlobals({ document: { createElement: () => fakeEl() } }, () =>
    withMocks(
      [
        [
          'map.ts',
          {
            map: {
              getCenter: () => ({ toArray: () => [7.44, 46.95] }),
              getBounds: () => ({
                getWest: () => 0,
                getSouth: () => 0,
                getEast: () => 0,
                getNorth: () => 0,
                contains: () => true,
              }),
            },
          },
        ],
        ['overlays.ts', { refreshOverlays: nothing }],
        ['toast.ts', { showToast, hideToast }, SRC_URL],
        [
          'search.ts',
          { KIND: new Proxy({}, { get: () => ({ color: '', svg: '' }) }), inputs: { to: { value: '' } }, list },
        ],
        [
          'search-places.ts',
          {
            NEAR_PHRASE: /$^/,
            fold: (s: string) => s.toLowerCase(),
            searchOrigin: () => [7.44, 46.95],
            loadPlaces: () => Promise.resolve(),
            searchPlaces: () => ({ kinds: [] }),
            searchPlacesOnline: () => online.p,
          },
        ],
        [
          'search-pins.ts',
          {
            areaChip: {},
            clearPlacePins: nothing,
            loadPlaceSheet: () => sheet.p,
            onTap: (b: FakeEl, run: () => void) => {
              if (b.children[1] === 'Departures') departures = run;
            },
          },
        ],
        ['trip-ends.ts', { closeSearch: nothing, setField: nothing }],
        ['geo.ts', { distKm: () => 0 }, SRC_URL],
        ['routing.ts', { endJourney: nothing }],
        ['search-history-ui.ts', { rememberCategory: nothing }],
        ['state.ts', { journey: trip, popup, searchState }],
        [
          'places.ts',
          { PlaceSearch: { wantsDetails: () => false, matchCategory: () => null }, nearestPool: () => [] },
          SRC_URL,
        ],
        ['settings.ts', { SETTINGS: { prefs: () => ({}) } }, SRC_URL],
        ['extensions/slots.ts', { SLOTS: { list: () => [] } }, SRC_URL],
        ['layers.ts', { LAYERS: { kind: () => ({ open: nothing, closed: nothing }), top: () => top } }, SRC_URL],
        ['platforms.ts', { openNearestBoard: () => (boards++, Promise.resolve(true)) }],
        [
          'location.ts',
          {
            userLngLat: null,
            hereNow: () => null,
            hereLately: () => null,
            onceHere: (go: () => void) => {
              located.push(go);
            },
          },
        ],
        ['now.ts', { nowMs: () => clock }, SRC_URL],
      ],
      async () => {
        const cats = await import(new URL('categories.ts?p1', APP_URL).href);
        const firstChips = (h: number) => {
          clock = Date.UTC(2026, 11, 10, h - 1, 30);
          list.children.length = 0;
          cats.renderCategories();
          return ((list.children[0] as FakeEl).children[1] as FakeEl).children
            .map((b) => (b as FakeEl).children[1])
            .filter((t) => t !== 'Departures')
            .slice(0, 3)
            .join(', ');
        };
        for (const h of [23, 0, 1, 2, 3, 4]) eq(firstChips(h), 'Bars, Restaurants, Hotels');
        eq([firstChips(5), firstChips(12)], ['Cafés, Bakeries, Supermarkets', 'Restaurants, Cafés, Supermarkets']);
        const after = (meanwhile: () => void) => {
          // the boards opened once you are found, 5 s after a tap on Departures
          [boards, top] = [0, 'home'];
          departures();
          meanwhile();
          located.splice(0).forEach((go) => go());
          return boards;
        };
        eq(
          [
            after(nothing),
            after(() => departures()),
            after(() => {
              top = 'settings';
            }),
            after(() => {
              popup.req++;
            }),
            after(() => {
              trip.req++;
            }),
          ],
          [1, 1, 0, 0, 0],
          'Departures: once, and not over what was opened since',
        );
        type Cat = { key: string; label: string; query?: string };
        const A: Cat = { key: 'cafes', label: 'Cafés', query: 'cafe' },
          B: Cat = { key: 'bars', label: 'Bars', query: 'bar' };
        const load = (c: Cat) => {
          searchState.category = c;
          online = defer();
          sheet = defer();
          return { online, sheet, done: cats.loadCategory(c, false) };
        };
        const done = async (
          l: ReturnType<typeof load>,
          mod: object | null = {},
          res: { results: unknown[] } | null = { results: [] },
        ) => {
          l.online.res(res);
          l.sheet.res(mod);
          await l.done;
          await tick();
        };
        let a = load(A);
        const b = load(B);
        assert(shows('Finding the best bars here…'), 'bars loading');
        await done(a);
        assert(shows('Finding the best bars here…'), 'stale preserves newer');
        await done(b);
        a = load(A);
        load(B);
        showToast('Something went wrong.');
        await done(a);
        assert(shows('Something went wrong.'), 'stale preserves error');
        a = load(A);
        const a2 = load(A);
        toast.textContent = 'Suche die besten Cafés hier…';
        await done(a);
        assert(shows('Suche die besten Cafés hier…'), 'translated preserved');
        await done(a2);
        assert(!/Suche/.test(toast.textContent) || !toast.shown, 'current hides translated');
        a = load(A);
        a.online.res(null);
        showToast('The places could not be shown. Check the connection and try again.');
        a.sheet.res(null);
        await a.done;
        await tick();
        assert(shows(/could not be shown/), 'sheet error preserved');
        a = load(A);
        await done(a);
        assert(shows('No cafés found here.'), 'empty toast');
        a = load(A);
        cats.exitCategory();
        await done(a);
        assert(!toast.shown, 'exit clears toast');
      },
    ),
  );
});

await testAsync('trip-ends: Enter opens single place card, Back cancels & ignores superseded requests', async () => {
  const any = anyProxy();
  let submit: ((e: object) => Promise<void>) | null = null,
    sheet!: (mod: object | null) => void;
  const form = {
    addEventListener: (t: string, fn: (e: object) => Promise<void>) => {
      if (t === 'submit') submit = fn;
    },
  };
  const searchState: Record<string, unknown> = { field: 'to', reqId: 0, results: [], last: null, placeCategory: null };
  const place = { title: 'Café Fédéral', origin: 'place' },
    back: Record<string, () => void> = {};

  await withGlobals({ document: any, window: any, HTMLElement: class {}, ResizeObserver: any }, () =>
    withMocks(
      [
        ['map.ts', stub(['map'])],
        ['theme.ts', stub(['root']), SRC_URL],
        ['overlays.ts', stub(['setMenu'])],
        [
          'location.ts',
          {
            userLngLat: null,
            hereNow: () => null,
            hereLately: () => null,
            fixTime: () => 0,
            onceHere: (go: () => void) => go(),
          },
        ],
        [
          'search.ts',
          stub(['clears', 'destMarker', 'list', 'startMarker', 'toks', 'viaMarkers', 'wrap'], {
            FIELDS: ['from', 'via', 'to'],
            form,
            inputs: { from: any, via: any, to: { value: 'cafe federal', blur: nothing, addEventListener: nothing } },
            isPlaceResult: (r: { origin?: string }) => r.origin === 'place',
            searchPage: { held: null, stays: null, rows: null },
          }),
        ],
        ['search-places.ts', stub(['search', 'searchKept', 'typeAhead', 'typeAheadOff'])],
        [
          'search-pins.ts',
          stub(['areaChip', 'clearPlacePins', 'filled', 'pins', 'render', 'showPlacesOnMap'], {
            loadPlaceSheet: () =>
              new Promise((r) => {
                sheet = r;
              }),
          }),
        ],
        ['pins.ts', stub(['armPin', 'pinMenu'])],
        ['platforms.ts', stub(['closeBoard'])],
        ['categories.ts', stub(['enterCategory'], { categoryForText: () => null })],
        ['map-places.ts', stub(['loadPlaces'])],
        ['sheet.ts', stub(['h', 'nameSpan', 'overSearch', 'placeSheet', 'sheetDetent'])],
        ['sheet-content.ts', stub(['renderFoot', 'renderHead', 'renderSheet'])],
        ['pill.ts', stub(['replanVia', 'startJourney'])],
        ['routing.ts', stub(['endJourney'])],
        ['follow-cam.ts', stub(['stopFollowCam'])],
        ['search-history-ui.ts', stub(['rememberChoice', 'rememberTrip'], { pickTypedHistory: () => false })],
        ['saved-places-ui.ts', stub(['endSetting', 'saveChoice'], { settingRole: () => null })],
        ['state.ts', stub(['keptOrigin', 'placeView', 'planOrigin'], { journey: {}, searchState })],
        [
          'shared-journey.ts',
          stub(['sharedQuery', 'chainVias', 'viasKept'], {
            MAX_VIAS: 3,
            viasOf,
            sameEnds: (a?: { kanteId?: string }, b?: { kanteId?: string }) => !!a?.kanteId && a.kanteId === b?.kanteId,
          }),
          SRC_URL,
        ],
        [
          'layers.ts',
          { LAYERS: { kind: (name: string, spec: { close: () => void }) => ((back[name] = spec.close), any) } },
          SRC_URL,
        ],
        ['journey-nav.ts', stub(['followLayer', 'planLayer', 'viaDropped'])],
        ['toast.ts', stub(['showToast']), SRC_URL],
        ['engine.ts', stub(['KANTE']), SRC_URL],
        ['journey-actions.ts', stub(['planChanged'])],
        ['trip-reminders.ts', stub(['cancelReminders', 'startedFollowing'])],
        ['tracking.ts', stub(['viaDone'])],
        ['journey-notes.ts', stub(['kDur'])],
        ['journey-steps.ts', stub(['dayLabel', 'icon'])],
        ['now.ts', stub(['nowMs']), SRC_URL],
        ['store.ts', stub(['defineKey']), SRC_URL],
        ['swiss-time.ts', stub(['fromSwiss', 'swissDate', 'swissHm']), SRC_URL],
        ['settings.ts', stub(['SETTINGS']), SRC_URL],
      ],
      async () => {
        const ends = await import(new URL('trip-ends.ts?p2', APP_URL).href);
        ends.start();
        assert(!!submit, 'submit wired');
        const shown: unknown[] = [],
          mod = { showPlace: (r: unknown) => shown.push(r) };
        const enter = async () => {
          Object.assign(searchState, { results: [place], last: { field: 'to', text: 'cafe federal' } });
          await submit!({ preventDefault: nothing });
        };
        const resolve = async () => {
          sheet(mod);
          await tick();
        };
        await enter();
        await resolve();
        assert(shown.length === 1 && shown[0] === place, 'opens card');
        await enter();
        back['opening-places']();
        await resolve();
        eq(shown.length, 1);
        await enter();
        (searchState.reqId as number)++;
        await resolve();
        eq(shown.length, 1);
        await enter();
        searchState.debounce = setTimeout(() => {
          (searchState.reqId as number)++;
        }, 0);
        await enter();
        await tick(5);
        await resolve();
        eq(shown.length, 2);
      },
    ),
  );
});

await testAsync('pins: long-press menu keeps From/Via/To ahead of add-ons', async () => {
  type Item = { label: string; pin: string; run(): void };
  let addons: ((ll: LngLat) => Item[] | null)[] = [];
  const journey = { dest: null as object | null };
  class Popup {
    remove = () => this;
    setLngLat = () => this;
    setDOMContent = () => this;
    addTo = () => this;
    on = () => this;
    isOpen = () => false;
  }
  let adding = false;
  const put: boolean[] = [];
  await withGlobals({ document: { getElementById: fakeEl, createElement: fakeEl, body: fakeEl() } }, () =>
    withMocks(
      [
        ['maplibre-gl', { Popup }, 'pkg'],
        ['map.ts', { map: {} }],
        ['walk-pace.ts', { WALK_PACE: { drawing: () => false } }, SRC_URL],
        ['overlays.ts', { setMenu: nothing }],
        ['toast.ts', { showToast: nothing }, SRC_URL],
        ['location.ts', { inSwitzerland: () => true }],
        [
          'search.ts',
          {
            PIN_ART: () => '',
            destMarker: {},
            form: fakeEl(),
            inputs: {},
            startMarker: {},
            toks: { from: fakeEl(), via: fakeEl(), to: fakeEl() },
          },
        ],
        ['search-pins.ts', { pins: {} }],
        ['platforms.ts', { platformPopup: new Popup() }],
        ['journey-map.ts', { journeyEl: fakeEl() }],
        [
          'trip-ends.ts',
          stub(
            ['blurSearch', 'closeSearch', 'setField', 'setPlanOpen', 'setStart', 'showDestinationJourney', 'showVias'],
            {
              closeEmptyVia: () => void (adding = false),
              pointOf: () => (adding ? null : (journey as { via?: object }).via),
              putVia: (_v: unknown, more: boolean) => put.push(more),
            },
          ),
        ],
        ['sheet.ts', { setDetent: nothing, sheetDetent: 'mid' }],
        ['sheet-content.ts', { renderSheet: nothing }],
        ['state.ts', { journey, searchState: {} }],
        ['journey-steps.ts', { viasAt: () => [] }],
        ['engine.ts', { KANTE: { has: (f: string) => f === 'via_place' } }, SRC_URL],
        ['places.ts', { PlaceSearch: null }, SRC_URL],
        ['dom.ts', { mk: fakeEl }, SRC_URL],
        ['layers.ts', { LAYERS: { kind: () => ({ open: nothing, closed: nothing }) }, popupLayer: nothing }, SRC_URL],
        [
          'extensions/slots.ts',
          {
            SLOTS: {
              render: (_s: string, call: (fn: (ll: LngLat) => Item[] | null) => Item[] | null) =>
                addons.map(call).filter((x): x is Item[] => !!x),
            },
          },
          SRC_URL,
        ],
        ['announce.ts', { tick: nothing }, SRC_URL],
      ],
      async () => {
        const { pinMenuItems, armPin, pinTap } = await import(new URL('pins.ts?pin', APP_URL).href);
        const labels = () => (pinMenuItems([8.0, 46.01]) as Item[]).map((x) => x.label).join(' · ');
        const ski = () => [
          { label: 'Start here', pin: 'from', run: nothing },
          { label: 'Ski here', pin: 'to', run: nothing },
        ];
        const mtb = () => [
          { label: 'Ride from here', pin: 'from', run: nothing },
          { label: 'Ride here', pin: 'to', run: nothing },
        ];
        journey.dest = { title: 'Hut', lngLat: [8.01, 46.0] };
        eq(labels(), 'From here · Via here · To here');
        for (const [list, want] of [
          [[ski], 'From here · Via here · To here · Start here · Ski here'],
          [[mtb], 'From here · Via here · To here · Ride from here · Ride here'],
          [[ski, mtb], 'From here · Via here · To here · Start here · Ski here · Ride from here · Ride here'],
          [[() => null, () => []], 'From here · Via here · To here'],
        ] as [typeof addons, string][]) {
          addons = list;
          eq(labels(), want);
        }
        const v = { title: 'V', lngLat: [8, 46], stayS: 0 };
        addons = [];
        for (const [next, want] of [
          [undefined, 'From here · Via here · To here'],
          [{ ...v, next: { ...v, next: v } }, 'From here · To here'],
        ] as const) {
          Object.assign(journey, { via: next });
          eq(labels(), want, 'three vias at most');
        }
        Object.assign(journey, { via: v });
        for (adding of [true, false]) {
          armPin('via');
          pinTap([8.0, 46.01]);
        }
        eq(put.join(), 'true,false', 'a tap on the map sets one more via, or moves the only one');
        Object.assign(journey, { via: null });
        journey.dest = null;
        addons = [ski];
        eq(labels(), 'From here · To here · Start here · Ski here');
      },
    ),
  );
});

await testAsync('location outside Switzerland & swisstopo search labels', async () => {
  const toasts: string[] = [];
  class Marker {
    _map: unknown = null;
    setLngLat = () => this;
    addTo = (m: unknown) => ((this._map = m), this);
    getLngLat = () => ({ toArray: () => [0, 0] });
  }
  await withGlobals({ document: { createElement: () => fakeEl(), getElementById: () => fakeEl() } }, async () => {
    await withMocks(
      [
        ['maplibre-gl', { Marker }, 'pkg'],
        [
          'map.ts',
          {
            CH_BOUNDS: [
              [5.9, 45.8],
              [10.5, 47.9],
            ],
            LAST_LOCATION_KEY: { set: nothing },
            map: { getZoom: () => 15, isZooming: () => false, jumpTo: nothing },
          },
        ],
        ['toast.ts', { showToast: (m: string) => toasts.push(m), appSettingsAction: () => null }, SRC_URL],
        ['search.ts', { destMarker: {}, startMarker: {}, inputs: { from: {} } }],
        ['live-line.ts', { scheduleProgress: nothing }],
        ['state.ts', { journey: {}, YOU_MS: 900000 }],
        ['walk-pace.ts', { WALK_PACE: { attach: nothing } }, SRC_URL],
        ['extensions/slots.ts', { SLOTS: { emit: nothing } }, SRC_URL],
      ],
      async () => {
        const loc = await import(new URL('location.ts?p3', APP_URL).href);
        let t = Date.now() - 60000;
        const fix = (lng: number, lat: number, simulated = false) => ({
          coords: { longitude: lng, latitude: lat, accuracy: 10 },
          timestamp: (t += 1000),
          simulated,
        });
        const PARIS = [2.35, 48.86] as const,
          BERN = [7.44, 46.95] as const,
          outside = () => toasts.filter((m) => /outside Switzerland/.test(m)).length;
        let released = false,
          atOnce = false;
        const waited = loc.whenLocated(60000).then(() => {
          released = true;
        });
        loc.onPosition(fix(...PARIS));
        await Promise.race([waited, tick(50)]);
        assert(released && loc.userLngLat === null, 'whenLocated released');
        for (let i = 0; i < 5; i++) loc.onPosition(fix(...PARIS));
        eq(outside(), 1);
        toasts.push('other');
        loc.onPosition(fix(...PARIS));
        eq(toasts.at(-1), 'other');
        loc.whenLocated(60000).then(() => {
          atOnce = true;
        });
        await tick();
        assert(atOnce, 'immediate while outside');
        loc.onPosition(fix(...BERN));
        assert(Array.isArray(loc.userLngLat), 'inside CH');
        loc.onPosition(fix(...PARIS));
        eq(outside(), 2);
        loc.onPosition(fix(...BERN));
        loc.onPosition(fix(...PARIS));
        const s1 = outside();
        loc.onPosition({ ...fix(...BERN), timestamp: t - 30000 });
        loc.onPosition(fix(...PARIS));
        eq(outside(), s1);
        loc.onPosition(fix(...BERN));
        const t1 = t;
        loc.onPosition(fix(...PARIS));
        loc.onPosition(fix(...PARIS));
        const s2 = outside();
        loc.onPosition({ ...fix(...BERN), timestamp: t1 + 500 });
        assert(loc.isOutside(), 'older fix ignored');
        loc.onPosition(fix(...PARIS));
        eq(outside(), s2);
        const bef = outside();
        loc.onPosition(fix(7.45, 46.96, true));
        eq((loc.userLngLat as number[])[0], 7.45);
        loc.onPosition(fix(...PARIS, true));
        loc.onPosition(fix(...PARIS, true));
        eq(outside(), bef + 1);
      },
    );
    await withMocks([['maplibre-gl', { Marker }, 'pkg']], async () => {
      const { parseResult } = await import(new URL('search.ts?p4', APP_URL).href);
      for (const [label, title, subRe, notRe] of [
        ['<i>Quartier</i> <b>Bahnhof - Werft</b> (LU) - Luzern', 'Bahnhof - Werft', /Luzern/, /Werft/],
        ['<i>Fliessgewaesser</i> <b>Aare</b> (BE) - Unterseen,Ringgenberg (BE),Interlaken', null, /Unterseen \+2/],
        ['<i>Ausfahrt</i> <b>St. Gallen-Winkeln</b> (SG) - St. Gallen', 'St. Gallen-Winkeln', /St\. Gallen/],
        [
          '<i>Schul- und Hochschulareal</i> <b>Privatschule SchülerIn & Co.</b> (LU) - Ebikon',
          'Privatschule SchülerIn & Co.',
          /Ebikon/,
        ],
        ['<i>Ort</i> <b>St-Légier-La Chiésaz</b> (VD) - Blonay - Saint-Légier', null, /Blonay - Saint-Légier/],
        ['<i>Region</i> <b>Lavaux</b> (VD) - Blonay - Saint-Légier,Vevey,Montreux', null, /Blonay - Saint-Légier \+2/],
        ['<i>Ort</i> <b>Foo</b> - Bar', null, /Bar/],
      ] as [string, string | null, RegExp, RegExp?][]) {
        const r = parseResult({ label, origin: 'gazetteer' });
        if (title) eq(r.title, title);
        assert(subRe.test(r.subtitle) && (!notRe || !notRe.test(r.subtitle)), label);
      }
    });
  });
});

/** location.ts by itself (`tag`: a copy of its own), with a clock and a phone to ask: `restarts`, and `asked` for one fix each. */
async function withLocation(
  tag: string,
  fn: (rig: {
    // eslint-disable-next-line @typescript-eslint/no-explicit-any
    loc: any;
    restarts: () => number;
    asked: { ok: (p: object) => void; no: (e: object) => void; precise: boolean }[];
    fix: (lng: number, ageS?: number, accuracy?: number) => object;
    pass: (s: number) => void;
  }) => Promise<void>,
) {
  class Marker {
    _map: unknown = null;
    setLngLat = () => this;
    addTo = (m: unknown) => ((this._map = m), this);
    getLngLat = () => ({ toArray: () => [0, 0] });
  }
  let restarts = 0,
    now = Date.now();
  const asked: { ok: (p: object) => void; no: (e: object) => void; precise: boolean }[] = [],
    real = Date.now;
  const EARLY = {
    started: true,
    restart: () => {
      restarts++;
    },
    attach: nothing,
  };
  Date.now = () => now;
  Object.defineProperty(navigator, 'geolocation', {
    configurable: true,
    value: {
      getCurrentPosition: (ok: (p: object) => void, no: (e: object) => void, o: { enableHighAccuracy?: boolean }) => {
        asked.push({ ok, no, precise: !!o.enableHighAccuracy });
      },
    },
  });
  try {
    await withGlobals(
      {
        window: { isSecureContext: true, EARLY_GEO: EARLY },
        EARLY_GEO: EARLY,
        document: { createElement: () => fakeEl(), getElementById: () => fakeEl() },
      },
      () =>
        withMocks(
          [
            ['maplibre-gl', { Marker }, 'pkg'],
            [
              'map.ts',
              {
                CH_BOUNDS: [
                  [5.9, 45.8],
                  [10.5, 47.9],
                ],
                LAST_LOCATION_KEY: { set: nothing },
                map: { on: nothing, getZoom: () => 15, isZooming: () => false, jumpTo: nothing },
              },
            ],
            ['toast.ts', { showToast: nothing, appSettingsAction: () => null }, SRC_URL],
            ['search.ts', { destMarker: {}, startMarker: {}, inputs: { from: {} } }],
            ['live-line.ts', { scheduleProgress: nothing }],
            ['state.ts', { journey: {}, YOU_MS: 900000 }],
            ['walk-pace.ts', { WALK_PACE: { attach: nothing } }, SRC_URL],
            ['extensions/slots.ts', { SLOTS: { emit: nothing } }, SRC_URL],
          ],
          async () =>
            fn({
              loc: await import(new URL(`location.ts?${tag}`, APP_URL).href),
              restarts: () => restarts,
              asked,
              pass: (s) => {
                now += s * 1000;
              },
              fix: (lng, ageS = 0, accuracy = 10) => ({
                coords: { longitude: lng, latitude: 46.95, accuracy },
                timestamp: now - ageS * 1000,
              }),
            }),
        ),
    );
  } finally {
    (Date.now = real), Reflect.deleteProperty(navigator, 'geolocation');
  }
}
await testAsync('a fix allowed after a refusal starts the dead watch again, once', () =>
  withLocation('denied', async ({ loc, restarts, fix, pass }) => {
    loc.onPositionError({ code: 1 });
    loc.onPosition(fix(7.44));
    eq(restarts(), 1, 'refused, then allowed');
    pass(2);
    loc.onPosition(fix(7.44));
    eq(restarts(), 1, 'the watch runs again: left alone');
    loc.onPositionError({ code: 1 });
    pass(2);
    loc.onPosition(fix(7.44));
    eq(restarts(), 2, 'refused later, with a position known');
    loc.onPositionError({ code: 3 });
    pass(2);
    loc.onPosition(fix(7.44));
    eq(restarts(), 2, 'a time-out does not end the watch');
  }),
);

await testAsync(
  '"Your location" is not an old position: a new one is waited for, then a coarse one, then it is as if there were none',
  () =>
    withLocation('old', async ({ loc, asked, fix, pass }) => {
      let there = 0,
        went = 0;
      void loc.whenLocated(60000).then(() => {
        there++;
      });
      loc.onPosition(fix(7.43, 540)); // the browser's cached one, 9 min old
      await tick();
      assert(
        !there && loc.userLngLat && loc.hereNow() === null && loc.fixComing(),
        'a cached fix places the dot, not you',
      );
      loc.onPosition(fix(7.44, 0, 900));
      await tick();
      assert(there === 1 && loc.hereNow()[0] === 7.44 && !loc.gpsOn(), 'a coarse one from now does');
      loc.onceHere(() => {
        went++;
      });
      assert(went === 1 && !asked.length, 'fresh: at once, and nothing asked');

      pass(3600);
      loc.onceHere(() => {
        went++;
      });
      await tick();
      assert(went === 1 && asked.length === 1, 'an hour old: a new one is asked for first');
      loc.onPosition(fix(7.45));
      await tick();
      assert(went === 2 && loc.hereNow()[0] === 7.45, 'from the new one');

      pass(3600);
      loc.onceHere(() => {
        went++;
      });
      asked[1].no({ code: 3 });
      await tick();
      assert(
        went === 2 && asked.length === 3 && asked[1].precise && !asked[2].precise,
        'no precise one (indoors): a coarse one is asked for',
      );
      asked[2].no({ code: 2 });
      await tick();
      assert(went === 3 && loc.hereNow() === null && loc.hereLately() === null && loc.userLngLat, 'none came: none');
      loc.onceHere(() => {
        went++;
      });
      assert(went === 4 && asked.length === 3, 'not waited for twice in one go');
      pass(10);
      loc.onceHere(() => {
        went++;
      });
      assert(went === 4 && asked.length === 4, 'asked again the next time');
      asked[3].no({ code: 3 });
      asked[4].ok(fix(7.47, 0, 2000));
      await tick();
      assert(went === 5 && loc.hereNow()[0] === 7.47, 'from the coarse one');
      pass(3600);
      await loc.whenLocated(5);
      assert(!loc.fixComing(), 'and no longer than asked');
    }),
);
await testAsync(
  'a position some minutes old is still where you are when no new one comes, one over 15 min is not',
  () =>
    withLocation('lately', async ({ loc, asked, fix, pass }) => {
      loc.onPosition(fix(7.44));
      pass(120);
      let from: number[] | null | undefined;
      loc.onceHere(() => {
        from = loc.hereLately();
      });
      assert(from === undefined && loc.hereNow() === null && asked.length === 1, 'a new one is asked for first');
      asked[0].no({ code: 3 });
      asked[1].no({ code: 3 });
      await tick();
      eq(from?.[0], 7.44, '2 min old, indoors');
      pass(12 * 60);
      eq(loc.hereLately()?.[0], 7.44, '14 min');
      pass(2 * 60);
      eq(loc.hereLately(), null, '16 min');
      loc.onPosition(fix(7.45));
      pass(120);
      loc.onPosition(fix(2.35));
      eq(loc.hereLately(), null, 'abroad since');
    }),
);

await testAsync('a fix the GPS filter leaves out does not turn the course', async () => {
  class Marker {
    _map = null;
    setLngLat = () => this;
    addTo = () => this;
  }
  await withGlobals(
    {
      window: {},
      requestAnimationFrame: () => 1,
      document: { createElement: () => fakeEl(), getElementById: () => fakeEl() },
    },
    async () => {
      await withMocks(
        [
          ['maplibre-gl', { Marker }, 'pkg'],
          [
            'map.ts',
            {
              CH_BOUNDS: [
                [5.9, 45.8],
                [10.5, 47.9],
              ],
              LAST_LOCATION_KEY: { set: nothing },
              map: { on: nothing, getZoom: () => 15, isZooming: () => false, jumpTo: nothing },
            },
          ],
          ['toast.ts', { showToast: nothing, appSettingsAction: () => null }, SRC_URL],
          ['search.ts', { destMarker: {}, startMarker: {}, inputs: { from: {} } }],
          ['live-line.ts', { scheduleProgress: nothing }],
          ['state.ts', { journey: {}, YOU_MS: 900000 }],
          ['walk-pace.ts', { WALK_PACE: { attach: nothing } }, SRC_URL],
          ['extensions/slots.ts', { SLOTS: { emit: nothing } }, SRC_URL],
        ],
        async () => {
          const loc = await import(new URL('location.ts?course', APP_URL).href),
            t0 = Date.now() - 24000,
            heard: boolean[] = [];
          loc.startHeading(fakeEl(), () => null);
          loc.onFix((_f: unknown, _r: unknown, taken: boolean) => heard.push(taken));
          const fix = (s: number, east: number, accuracy: number) => {
            loc.onPosition({
              coords: { longitude: 7.4405 + east / 75900, latitude: 46.9485 + (1.4 * s) / 111195, accuracy },
              timestamp: t0 + s * 1000,
            });
            return loc.walkCourse(t0 + s * 1000) as number | null;
          };
          const north = (deg: number | null) => deg != null && Math.min(deg, 360 - deg) < 1;
          for (let s = 0; s <= 20; s++) fix(s, 0, 12);
          assert(north(fix(21, 250, 25)), 'the outlier itself');
          assert(north(fix(22, 0, 12)), 'the good fix after it');
          eq(heard.filter((x) => !x).length, 1); // listeners still get every fix
          eq(heard.length, 23);
        },
      );
    },
  );
});

group('Recovery after a failed load');
/** Every module an app file imports, stubbed, but for the ones in `real`; `given` holds what a stub exports for real. */
function stubsFor(file: string, given: Record<string, Record<string, unknown>>, real: string[] = []): MockSpec[] {
  const from = new URL(file, APP_URL),
    names = new Map<string, Set<string>>();
  for (const m of fs.readFileSync(from, 'utf8').matchAll(/^import\s+(type\s+)?\{([^}]*)\}\s+from\s+'(\.[^']+)'/gm)) {
    const href = new URL(m[3], from).href,
      list = m[2]
        .split(',')
        .map((n) => n.trim())
        .filter((n) => n && !n.startsWith('type '));
    if (!m[1] && !real.some((r) => href.endsWith(r)))
      names.set(href, new Set([...(names.get(href) ?? []), ...list.map((n) => n.split(/\s+as\s+/)[0])]));
  }
  return [...names].map(([href, list]) => [
    href,
    stub([...list], Object.entries(given).find(([f]) => href.endsWith(f))?.[1]),
    SRC_URL,
  ]);
}
const flushAll = async () => {
  for (let i = 0; i < 20; i++) await new Promise<void>((r) => setImmediate(r));
};
const quiet = { ...console, warn: nothing };

await testAsync('steadyFetch: a slow file finishes however long it takes, a stalled one is given up', async () => {
  mock.timers.enable({ apis: ['setTimeout'] });
  try {
    let body!: ReadableStreamDefaultController<Uint8Array>,
      state = 'waiting',
      cancelled = false;
    const ask = () =>
      steadyFetch(
        async () =>
          new Response(
            new ReadableStream({
              start: (c) => {
                body = c;
              },
              cancel: () => {
                cancelled = true;
              },
            }),
          ),
      );
    const slow = ask();
    for (let i = 0; i < 6; i++) {
      await flushAll();
      mock.timers.tick(STALL_MS - 1000);
      body.enqueue(Uint8Array.of(i));
    }
    await flushAll();
    body.close();
    eq([...new Uint8Array(await slow)], [0, 1, 2, 3, 4, 5]);
    ask().then(
      () => {
        state = 'done';
      },
      () => {
        state = 'failed';
      },
    );
    await flushAll();
    body.enqueue(Uint8Array.of(1));
    await flushAll();
    mock.timers.tick(STALL_MS - 1);
    await flushAll();
    eq(state, 'waiting');
    mock.timers.tick(1);
    await flushAll();
    eq([state, cancelled], ['failed', true]);
  } finally {
    mock.timers.reset();
  }
});

await testAsync(
  'platforms: a failed load is tried again on the next call and back online, and said on a tap',
  async () => {
    const win = mkBus(),
      toasts: string[] = [],
      popup = { req: 0, place: null };
    const file = gzipSync(
      packPlatforms({
        date: '2026-12-01',
        stops: { 8507000: ['Bern', 't', [[744000, 4695000, '1']]] },
      } as unknown as PlatformData),
    );
    let asked = 0,
      up = false,
      early = 0;
    const window = { EARLY_PLATFORMS: Promise.reject(new Error('early')) as Promise<Response> | null };
    window.EARLY_PLATFORMS!.catch(() => {
      early++;
    });
    await withGlobals(
      {
        window,
        console: quiet,
        document: { baseURI: 'http://localhost/', createElement: () => fakeEl() },
        addEventListener: win.add,
        fetch: async () => (asked++, up ? new Response(file) : Promise.reject(new Error('offline'))),
      },
      () =>
        withMocks(
          [
            [
              'maplibre-gl',
              {
                Popup: class {
                  on = nothing;
                },
              },
              'pkg',
            ],
            ...stubsFor(
              'platforms.ts',
              {
                'toast.ts': { showToast: (m: string) => toasts.push(m) },
                'state.ts': { popup, placeView: {} },
                'map.ts': { map: { on: nothing, getZoom: () => 10 } },
              },
              ['platform-pack.ts', 'util.ts', 'steady-fetch.ts', 'platform-store.ts'],
            ),
          ],
          async () => {
            const P = await import(new URL('platforms.ts?recover', APP_URL).href);
            const timer = globalThis.setTimeout;
            Object.assign(globalThis, { setTimeout: nothing });
            try {
              P.start();
            } finally {
              Object.assign(globalThis, { setTimeout: timer });
            }
            win.emit('online');
            eq(asked, 0, 'online before any attempt starts none');
            const first = P.startPlatforms();
            assert(first === P.startPlatforms(), 'one attempt at a time');
            await first;
            await P.platformsReady;
            eq([early, asked, P.PLATFORMS.size], [1, 1, 0], 'the early request failed, a fresh one too');
            eq(
              [await P.openBoardById('8507000'), asked, toasts],
              [true, 2, ['Departures could not be loaded.']],
              'a tap tries again',
            );
            const realNow = Date.now,
              t0 = realNow(),
              auto = async (s: number) => ((Date.now = () => t0 + s * 1000), await P.startPlatforms(true), asked);
            try {
              eq(
                [await auto(50), await auto(70), await auto(180), await auto(200)],
                [2, 3, 3, 4],
                'by itself after 1 min, then 2',
              );
              for (let i = 0; i < 6; i++) await P.startPlatforms();
              eq([asked, await auto(790), await auto(810)], [10, 10, 11], 'at most 10 min apart; asked for, at once');
            } finally {
              Date.now = realNow;
            }
            up = true;
            win.emit('online');
            await P.startPlatforms();
            eq([asked, P.PLATFORMS.size, P.PLATFORMS.get('8507000')?.name], [12, 1, 'Bern'], 'back online');
            win.emit('online');
            await P.startPlatforms();
            eq(asked, 12, 'loaded once');
          },
        ),
    );
  },
);

/** Just enough of an element for the home sheet's list. */
class HomeEl {
  kids: (HomeEl | string)[] = [];
  dataset: Record<string, string> = {};
  style = { setProperty: nothing, getPropertyValue: () => '' };
  up: HomeEl | null = null;
  click = nothing;
  tag: string;
  cls: string;
  constructor(tag: string, cls = '') {
    [this.tag, this.cls] = [tag, cls];
  }
  append(...xs: (HomeEl | string | null | undefined)[]) {
    for (const x of xs) if (x) this.kids.push(x), x instanceof HomeEl && (x.up = this);
  }
  prepend() {}
  replaceChildren(...xs: (HomeEl | string)[]) {
    (this.kids = []), this.append(...xs);
  }
  replaceWith(x: HomeEl) {
    (x.up = this.up), this.up!.kids.splice(this.up!.kids.indexOf(this), 1, x);
  }
  remove() {
    this.up!.kids.splice(this.up!.kids.indexOf(this), 1);
  }
  querySelectorAll(sel: string) {
    return this.kids.filter((k): k is HomeEl => k instanceof HomeEl && k.cls === sel.replace(/^.*\./, ''));
  }
  querySelector(sel: string) {
    return this.querySelectorAll(sel)[0] ?? null;
  }
  get firstElementChild() {
    return this.kids[0];
  }
  get textContent(): string {
    return this.kids.map((k) => (typeof k === 'string' ? k : k.textContent)).join('');
  }
  get outerHTML(): string {
    return `<${this.tag} ${this.cls}>${this.kids.map((k) => (typeof k === 'string' ? k : k.outerHTML)).join('')}</>`;
  }
  setAttribute = nothing;
  addEventListener = nothing;
  contains = () => false;
  offsetTop = 0;
  offsetHeight = 0;
}
await testAsync(
  'home sheet: a failed refresh keeps the last departures, without the live mark; failed platforms can be asked again',
  async () => {
    const T = Date.UTC(2026, 11, 10, 9, 0),
      win = mkBus(),
      min = 60_000,
      line = { category: 'B', number: '12' },
      platforms = new Map<string, unknown>();
    let now = T,
      up = true,
      loaded = false,
      asked = 0,
      list!: HomeEl;
    const auto: boolean[] = [];
    const h = (tag: string, cls?: string | null, ...kids: (HomeEl | string | null)[]) => {
      const e = new HomeEl(tag, cls ?? '');
      e.append(...kids);
      if (cls === 'home-list kj') list = e;
      return e;
    };
    const kBtn = (cls: string, _l: string | null, fn: () => void, ...kids: (HomeEl | string | null)[]) =>
      Object.assign(h('button', cls, ...kids), { click: fn });
    const dep = (at: number, to: string) => ({
      time: at,
      live: true,
      cancelled: false,
      shown: line,
      headsign: to,
      label: '',
      tripId: to,
    });
    const { nearbyServices } = await import(new URL('engine-departures.ts', SRC_URL).href);
    await withGlobals(
      {
        window: {},
        innerWidth: 1000,
        innerHeight: 800,
        addEventListener: win.add,
        setInterval: nothing,
        getComputedStyle: () => ({ paddingBottom: '0' }),
        HTMLElement: HomeEl,
        MutationObserver: class {
          observe = nothing;
        },
        ResizeObserver: class {
          observe = nothing;
        },
        document: {
          hidden: false,
          activeElement: null,
          addEventListener: nothing,
          documentElement: { dataset: {} },
          body: { style: new HomeEl('').style, classList: { toggle: nothing }, matches: () => false },
        },
      },
      () =>
        withMocks(
          stubsFor('home.ts', {
            'engine-departures.ts': {
              nearbyServices,
              KANTE_BOARD: {
                recent: () => null,
                load: async () => (
                  asked++,
                  up ? [dep(T + 5 * min, 'Wankdorf'), dep(T + 20 * min, 'Zoo')] : Promise.reject(new Error('down'))
                ),
              },
            },
            'now.ts': { nowMs: () => now },
            'geo.ts': { distM: () => 0 },
            'util.ts': { fmtDist: () => '0 m' },
            'journey-steps.ts': { fmtTime: fmtHm },
            'saved-places.ts': { SAVED_PLACES: { KEY: { onChange: nothing } } },
            'state.ts': { homeView: {} },
            'location.ts': { gpsOn: () => false, userLngLat: null },
            'map.ts': {
              map: {
                isMoving: () => false,
                getCenter: () => ({ toArray: () => [7.44, 46.95] }),
                getPadding: () => ({}),
                setPadding: nothing,
                on: nothing,
              },
            },
            'layers.ts': {
              LAYERS: {
                kind: () => ({ open: nothing, out: nothing, close: nothing }),
                top: () => null,
                onChange: (f: () => void) => win.add('sync', f),
              },
            },
            'platforms.ts': {
              PLATFORMS: platforms,
              nearestStops: () => [...platforms.keys()],
              openBoardById: nothing,
              startPlatforms: async (a: boolean) =>
                void (auto.push(a),
                loaded && platforms.set('8507000', { name: 'Bern', edges: [{ ll: [7.44, 46.95] }] })),
            },
            'sheet.ts': {
              h,
              kBtn,
              kBadge: () => '',
              kIcon: () => '',
              chainIcon: () => '',
              kSaid: (t: string) => t,
              moveSheet: nothing,
              enterSheet: nothing,
              bindSheet: () => ({ dragging: () => false, reset: nothing, remeasure: nothing }),
            },
            'saved-places-ui.ts': { shortcuts: () => '' },
            'search.ts': { wrap: new HomeEl('div') },
            'live-vehicles.ts': { platformWord: () => 'Bay' },
            'trip-ends.ts': { layoutTop: nothing },
          }),
          async () => {
            const online = async () => (win.emit('online'), await flushAll(), list.textContent);
            (await import(new URL('home.ts?recover', APP_URL).href)).start();
            win.emit('sync');
            await flushAll();
            assert(/Departures unavailable.*Try again/.test(list.textContent), `platforms failed: ${list.textContent}`);
            loaded = true;
            list.querySelector('.pill-btn')!.click();
            await flushAll();
            eq(auto, [true, false], 'Try again does not wait');
            assert(/Wankdorf.*Live 5 min/.test(list.textContent), `fresh: ${list.textContent}`);
            up = false;
            now = T + 2 * min;
            const stale = await online();
            assert(
              asked === 2 &&
                /3 min/.test(stale) &&
                !/Live|unavailable/.test(stale) &&
                /Departures as of 09:00.*Try again/.test(stale),
              `kept: ${stale}`,
            );
            now = T + 4 * min;
            assert(
              /1 min/.test(await online()) && /as of 09:00/.test(list.textContent),
              `kept over a rebuild: ${list.textContent}`,
            );
            now = T + 30 * min;
            assert(
              /Departures unavailable/.test(await online()) && !/as of/.test(list.textContent),
              `all left: ${list.textContent}`,
            );
            [up, now] = [true, T];
            assert(
              /Live 5 min/.test(await online()) && !/as of|Try again/.test(list.textContent),
              `fresh again: ${list.textContent}`,
            );
          },
        ),
    );
  },
);

let mapLoads = 0;
/** overlays.ts as the page starts, with the base map's style answers in the test's hands. */
async function withMapStart(early: Promise<unknown>, fn: (r: ReturnType<typeof rigOf>) => Promise<void>) {
  const rig = rigOf(),
    any = anyProxy(),
    style = (name: string) => ({ version: 8, name, sources: {}, layers: [] });
  early.catch(nothing);
  mock.timers.enable({ apis: ['setTimeout'] });
  try {
    await withGlobals(
      {
        window: { EARLY_STYLE: early },
        document: Object.assign(fakeEl(), {
          getElementById: () => any,
          querySelectorAll: () => [],
          body: { classList: fakeClassList() },
        }),
        getComputedStyle: () => ({ getPropertyValue: () => '' }),
        addEventListener: rig.win.add,
        removeEventListener: (t: string, f: () => void) => {
          rig.win.drop(t, f);
        },
      },
      () =>
        withMocks(
          stubsFor('overlays.ts', {
            'map.ts': {
              map: {
                setStyle: (s: { name: string; sources: object }, o: { diff: boolean }) =>
                  rig.drawn.push([s.name, 'route' in s.sources, o.diff]),
                once: (_e: string, f: () => void) => rig.idle.push(f),
                triggerRepaint: nothing,
                getContainer: () => ({ classList: fakeClassList() }),
              },
            },
            'map-style.ts': {
              STYLES: { light: null, dark: null },
              STYLE_URL: 'map',
              SATELLITE_STYLE_URL: 'satellite',
              makeDarkStyle: () => style('dark'),
            },
            'tilejson.ts': {
              fetchStyleWithTiles: (url: string) => {
                const d = defer<unknown>();
                rig.asked.push({ url, ok: () => d.res(style(url)), fail: () => d.rej(new Error('offline')) });
                return d.p;
              },
            },
            'theme.ts': {
              currentTheme: () => rig.theme,
              onThemeChange: nothing,
              root: { dataset: {} },
              themeChoice: nothing,
              themeMeta: fakeEl(),
            },
            'store.ts': {
              defineKey: () => ({ get: () => 'map', set: nothing }),
              flagKey: () => ({ get: () => false, set: nothing }),
            },
            'toast.ts': { showToast: (m: string) => rig.toasts.push(m) },
            'slots.ts': {
              SLOTS: {
                list: () => [],
                render: (_s: string, f: (o: { update(): void }) => void) => (f({ update: () => rig.restored++ }), []),
              },
            },
            'platforms.ts': {
              platformLayers: () => [],
              platformsOnMap: false,
              startPlatforms: nothing,
              startPlatformsIfKept: nothing,
            },
            'journey-map.ts': { ROUTE_FC: {}, routeLayers: () => ({ below: [], above: [] }), transitView: false },
            'terrain.ts': { terrainStyle: nothing },
            'map-layers.ts': { MAP_LAYERS: { GROUPS: [] } },
            'layers.ts': { LAYERS: { kind: () => any } },
            'look.ts': { lookIs13: () => false },
          }),
          async () => {
            rig.O = await import(new URL(`overlays.ts?start${++mapLoads}`, APP_URL).href);
            rig.O.startMapView();
            await flushAll();
            await fn(rig);
          },
        ),
    );
  } finally {
    mock.timers.reset();
  }
}
const rigOf = () => {
  const on: Record<string, Set<() => void>> = {};
  return {
    O: {} as Record<string, any>,
    theme: 'light',
    restored: 0,
    toasts: [] as string[],
    drawn: [] as [string, boolean, boolean][],
    idle: [] as (() => void)[],
    asked: [] as { url: string; ok(): void; fail(): void }[],
    win: {
      add: (t: string, f: () => void) => void (on[t] ??= new Set()).add(f),
      drop: (t: string, f: () => void) => void on[t]?.delete(f),
      emit: (t: string) => [...(on[t] ?? [])].forEach((f) => f()),
    },
    async answer(ok: boolean) {
      ((a) => (ok ? a.ok() : a.fail()))(this.asked.at(-1)!), await flushAll();
    },
    async wait(ms: number) {
      mock.timers.tick(ms), await flushAll();
    },
  };
};
await testAsync(
  'map start: a failed first style is fetched again, then with a backoff and back online, and drawn with the overlays',
  async () => {
    const lost = () => Promise.reject(new Error('early'));
    await withMapStart(lost(), async (r) => {
      eq(r.asked.length, 1, 'the early request failed: a fresh one');
      await r.answer(true);
      eq([r.drawn, r.toasts], [[['map', true, false]], []]);
    });
    await withMapStart(lost(), async (r) => {
      await r.answer(false);
      await r.O.firstView;
      eq([r.drawn, r.toasts, r.asked.length], [[], ['Map could not be loaded'], 1]);
      await r.wait(1999);
      eq(r.asked.length, 1);
      await r.wait(1);
      eq(r.asked.length, 2, 'after 2 s');
      await r.answer(false);
      await r.wait(3999);
      eq(r.asked.length, 2);
      r.theme = 'dark';
      r.win.emit('online');
      eq(r.asked.length, 3, 'back online: at once');
      await r.answer(true);
      eq([r.drawn, r.toasts.length, r.restored], [[['dark', true, false]], 1, 0], 'in the theme of now');
      r.idle.splice(0).forEach((f) => f());
      eq(r.restored, 1, 'overlays restored');
      r.win.emit('online');
      await r.wait(120000);
      eq([r.asked.length, r.drawn.length], [3, 1], 'then left alone');
    });
    await withMapStart(lost(), async (r) => {
      await r.answer(false);
      const picked = r.O.setMapView('satellite'),
        satellite = r.asked.at(-1)!;
      eq(satellite.url, 'satellite');
      await r.wait(2000);
      await r.answer(true);
      eq(r.drawn, [], 'the map does not come before the view picked meanwhile');
      satellite.ok();
      await picked;
      eq(
        r.drawn.map(([name]) => name),
        ['satellite'],
      );
      assert(r.idle.length === 1, 'its overlays restored too');
    });
  },
);

group('The last way home');
await testAsync('warned once, again when it is sooner or gone; asked every minute from the warning on', async () => {
  const at = (hm: string) => fromSwiss(hm < '04' ? '2027-01-14' : '2027-01-13', hm),
    here: [number, number] = [7.44, 46.95];
  // (a 10 min walk to its stop)
  const way = (dep: string) => ({ t0: at(dep) - 600_000, dep: at(dep) / 1000 - 600, ride: at(dep) / 1000 });
  let now = at('23:00'),
    last = way('00:11'),
    asks = 0,
    step = nothing;
  const said: string[] = [],
    line = {
      ...fakeEl(),
      hidden: true,
      text: '',
      replaceChildren: (...x: { text?: string }[]) => {
        line.text = x.at(-1)!.text!;
      },
    };
  await withGlobals(
    {
      document: { hidden: false, body: { classList: fakeClassList() }, addEventListener: nothing },
      setInterval: (fn: () => void) => {
        step = fn;
      },
    },
    () =>
      withMocks(
        [
          [
            'dom.ts',
            { mk: (tag: string, _c: unknown, text?: string) => (tag === 'button' ? line : { text }) },
            SRC_URL,
          ],
          ['engine.ts', { KANTE: { failure: () => 'down' } }, SRC_URL],
          [
            'engine-journey.ts',
            { KanteJourney: { options: () => ({}) }, rideLegs: (j: { ride: number }) => [{ from: { dep: j.ride } }] },
            SRC_URL,
          ],
          [
            'last-connection.ts',
            { eveningOf: () => '2027-01-13', lastConnection: async () => (asks++, { last, walk: null }) },
            SRC_URL,
          ],
          ['now.ts', { nowMs: () => now }, SRC_URL],
          [
            'saved-places.ts',
            { SAVED_PLACES: { get: () => ({ id: 'h', p: { ll: [7.63, 46.75] } }), KEY: { onChange: nothing } } },
            SRC_URL,
          ],
          ['settings.ts', { SETTINGS: { prefs: () => ({ maxWalkMin: 20 }), close: nothing } }, SRC_URL],
          [
            'toast.ts',
            {
              showToast: (t: string) => {
                said.push(t);
              },
            },
            SRC_URL,
          ],
          ['journey-steps.ts', { fmtTime: (ms: number) => fmtHm(ms + 3600_000), journeyEnd: () => 0 }],
          [
            'geo-core.ts',
            { hereLately: () => here, recentFixList: () => [], userLngLat: here, whenLocated: async () => {} },
          ],
          ['kicon.ts', { kIcon: () => ({}) }],
          ['app-bridge.ts', { getAppActions: () => null, runApp: nothing }],
          ['platforms.ts', { closeBoard: nothing }],
          ['sheet.ts', { kIcon: () => ({}) }],
          ['sheet-content.ts', { queueSheet: nothing }],
          ['state.ts', { journey: { dest: null, conn: null } }],
          ['trip-ends.ts', { showDestinationJourney: nothing, startHere: nothing }],
        ],
        async () => {
          const realNow = Date.now;
          Date.now = () => now;
          try {
            (await import(new URL('last-way-home.ts', APP_URL).href)).start();
            const until = async (hm: string) => {
              for (; now < at(hm); now += 10_000) step(), await flushAll();
            };
            await until('23:29');
            eq([line.hidden, line.text, said, asks], [false, 'Leave by 00:01', [], 3], 'every 10 min');
            await until('23:35');
            eq([said, asks], [['Last way home: leave by 00:01'], 8], 'every minute from the warning on');
            last = way('23:56');
            await until('23:37');
            eq(said.slice(1), ['Last way home: leave by 23:46'], 'cancelled: the one before, within a minute or so');
            await until('23:47');
            await until('23:57');
            last = way('00:06');
            await until('23:59');
            eq([said.length, line.text], [2, 'Time to leave'], 'only delayed, known after its old time');
            last = way('23:26');
            await until('00:01');
            eq(
              [line.text, said.slice(2)],
              ['Left at 23:26', ['The last way home has already left, at 23:26']],
              'that one too, on the walk to its stop and after its old time',
            );
            await until('00:05');
            eq([said.length, asks], [3, 33], 'said once');
          } finally {
            Date.now = realNow;
          }
        },
      ),
  );
});

finish('app_journey');
// location.ts keeps its 60s whenLocated() timeout ref'd; exit once all tests finish.
process.exit(process.exitCode || 0);
