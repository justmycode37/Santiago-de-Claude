import { loadRules } from '../src/rules.ts';
import { STARTUP } from '../src/startup-policy.ts';
import {
  assert,
  deepEq,
  eq,
  finish,
  group,
  loadStation,
  near,
  test,
  testAsync,
  withGlobals,
  withRules,
} from './test-util.mts';

const { INDOORLOC } = await import(new URL('../src/indoorloc.ts', import.meta.url).href);
const { SIGNLOC } = await import(new URL('../src/signloc.ts', import.meta.url).href);

group('Station signs as indoor position evidence');
const model = new INDOORLOC.Model(loadStation('_fixture.js'));
test('no position is inferred without the rules', () => {
  eq(SIGNLOC.match('Gleis 1', model).strength, 0);
});
withRules();
await loadRules();

test('multilingual spelling, ranges and sector letters', () => {
  eq(SIGNLOC.norm('Zürich HB — G|eis ３!'), 'zurich hb gleis 3');
  deepEq(SIGNLOC.parse('Gleise 3 – 18 →').ranges, [[3, 18]]);
  deepEq(SIGNLOC.parse('Voies 31/32').platforms, ['31', '32']);
  deepEq(SIGNLOC.parse('Settori A-C').sectors, ['A', 'B', 'C']);
  for (const text of ['Gleis 1 Sektor A', 'Voie 1 secteur A', 'Binario 1 settore A', 'Track 1 sector A', '1 A']) {
    const result = SIGNLOC.match(SIGNLOC.parse(text), model);
    eq(result.strength, 0.9);
    eq(result.candidates[0].sigma, 15);
  }
});
test('an unknown sector keeps only the platform evidence', () => {
  const result = SIGNLOC.match('Gleis 1 Sektor H', model);
  eq(result.explain, 'On platform 1');
  eq(result.strength, 0.75);
  eq(result.candidates[0].sigma, 40);
  eq(SIGNLOC.match('Gleis 9', model).strength, 0);
});
test('directions point to the connecting floor and names tolerate OCR errors', () => {
  const directions = SIGNLOC.match('Gleise 1-4 →', model);
  eq(directions.observations[0].kind, 'direction');
  assert(directions.candidates.length > 0);
  eq(directions.candidates[0].sigma, 25);
  const name = SIGNLOC.match('Kiosk', model);
  eq(name.observations[0].kind, 'shop');
  near(name.strength, 0.5, 0.001);
  const exit = SIGNLOC.match('Sortie Statlon square', model);
  eq(exit.observations[0].kind, 'exit');
  eq(exit.candidates.length, 4); // Four sampled points across two places share this name.
  near(exit.strength, (0.3 * (1 - 1 / 14)) / Math.sqrt(2), 0.001);
});
test('every matching departure must name the same known platform', () => {
  const board = (platform: string | number | null) =>
    SIGNLOC.match('IC 8 Brig', model, {
      departures: [
        { platform: '3', line: 'IC 8', to: 'Brig' },
        { platform, line: 'IC 8', to: 'Brig' },
      ],
    });
  eq(board(3).observations[0].kind, 'board');
  for (const different of ['4', '9', null]) eq(board(different).strength, 0);
});
await testAsync('closing a station stops sensors and only reuses unexpired state for the same station', async () => {
  let now = 100_000,
    wall = Date.now(),
    stops = 0,
    next = 0;
  const timers = new Map<number, () => void>();
  await withGlobals(
    {
      window: new EventTarget(),
      document: { getElementById: (id: string) => (id === 'toast' ? {} : null), querySelectorAll: () => [] },
      MutationObserver: class {
        observe() {}
      },
      Date: class extends Date {
        static override now() {
          return wall;
        }
      },
      performance: { now: () => now },
      setTimeout: (f: () => void) => (timers.set(++next, f), next),
      clearTimeout: (id: number) => timers.delete(id),
    },
    async () => {
      const { INDOORNAV: nav, indoor } = await import(new URL('../src/station3d.ts', import.meta.url).href);
      indoor.loc = {
        ...INDOORLOC,
        load: async () => model,
        Sensors: class {
          async start() {}
          stop() {
            stops += 1;
          }
        },
      };
      const open = (key = 'a') => nav.attach({ key, route: null, focus: null });
      await open();
      const first = nav._filter();
      first.prior({ x: 0, y: -14, li: 0 });
      nav.detach();
      eq(stops, 1);
      eq(nav.state().sensors, null);
      const late = timers.get(next)!;
      now += STARTUP.indoorRetentionMs - 1;
      await open();
      assert(nav._filter() === first && first.initialised);
      late();
      assert(nav._filter() === first);
      nav.detach();
      now += STARTUP.indoorRetentionMs;
      await open();
      assert(!first.initialised && nav._filter() !== first);
      const asleep = nav._filter();
      nav.setUser({ ll: model.toLngLat(0, -14), accuracy: 6 });
      assert(nav.state().live);
      nav.detach();
      wall += STARTUP.indoorRetentionMs;
      await open();
      assert(nav._filter() !== asleep && !nav.state().live && !nav._filter().initialised);
      const second = nav._filter();
      nav.detach();
      await open('b');
      assert(nav._filter() !== second);
      nav.detach();
      now -= 1;
      assert(!nav.state().active);
      await open();
      nav.detach();
      timers.get(next)!();
      assert(!nav.state().active);
      eq(timers.size, 0);
    },
  );
});
finish('sign_match');
