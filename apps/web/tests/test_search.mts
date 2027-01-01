// The website's side of the search (apps/web/src/app/search-session.ts, search-pins.ts): letters go in, Rust's rows are drawn, and a tap or Enter chooses.
// What is looked up and in which order it stands is tested in engine/rust/crates/rules/src/search/tests.rs.
//   node --experimental-test-module-mocks apps/web/tests/test_search.mts
import { create } from '@bufbuild/protobuf';
import * as PB from '../src/gen/kante/v1/engine_pb.js';
import { PlaceKind } from '../src/kante-api.ts';
import { useBackend } from '../src/store.ts';
import { standIns } from './page-mocks.mts';
import { FEl } from './test_translate_sweep.mts';
import {
  SRC_URL,
  deepEq,
  defer,
  eq,
  finish,
  group,
  loadMod,
  memStorage,
  nothing,
  settle,
  testAsync,
  tick,
  withGlobals,
  withMocks,
  withRules,
} from './test-util.mts';

withRules();
const HERE: LngLat = [7.4474, 46.948],
  pos = (lng: number) => ({ lonE7: Math.round(lng * 1e7), latE7: 469480000 });
const KRAM = create(PB.PlaceSchema, { id: 'st:1', name: 'Kramgasse', kind: PlaceKind.STATION, pos: pos(7.449) }),
  BAR = create(PB.PlaceSchema, {
    id: 'poi:3',
    name: 'Kramgasse Bar',
    kind: PlaceKind.POI,
    detail: 'Bar · Kramgasse 4, Bern',
    icon: 'bar',
    pos: pos(7.4492),
    info: { openingHours: '24/7', phone: '+41 31 000 00 00' },
  });

/** (search-pins.ts, without the types of a page) */
interface Pins {
  start(): void;
  refresh(did: object): void;
  typed: { show: { busy: boolean }; step(did: object): unknown };
}
group('The search field');
await testAsync('letters, rows, a tap and Enter; an answer that fails; a message that is refused', async () => {
  const list = new FEl('ul'),
    input = Object.assign(new FEl('input'), { value: '', setSelectionRange: nothing, dispatchEvent: () => typing() });
  const asked: string[] = [],
    chosen: [string, { title: string; kanteId?: string; info?: { phone?: string } }][] = [];
  let down = false;
  const late = defer<void>();
  const search = async ({ q, limit }: { q: string; limit: number }) => {
    asked.push(`${q} ${limit}`);
    if (down) throw new Error('no engine');
    if (q === 'Thun') await late.p;
    return { results: q.toLowerCase().startsWith('kram') ? [KRAM, BAR] : [] };
  };
  const inField = () => true,
    form = { KIND: { station: { color: '', svg: '' }, other: { color: '', svg: '' } }, inputs: { to: input }, list };
  const real = ['rules.ts', 'search-wire.ts', 'saved-places.ts', 'search-history.ts', 'kante-api.ts', 'util.ts'];
  const mocks = standIns(
    ['src/app/search-session.ts', 'src/app/search-pins.ts', 'src/app/search-icons.ts'],
    [...real, 'app/search-session.ts', 'app/search-icons.ts', 'map-layers.ts', 'places.ts'],
    {
      'engine.ts': { KANTE: { available: () => true, search, vehicles: async () => ({ vehicles: [] }) } },
      'app/map.ts': { map: { center: HERE, bounds: [7.43, 46.93, 7.46, 46.96], sees: () => true } },
      'app/map-places.ts': { PLACES: null, loadBox: async () => [], rowsIn: () => [0, 0] },
      'app/location.ts': { gpsOn: () => false, userLngLat: null },
      'app/state.ts': { searchState: { field: 'to', tripStart: null }, journey: { dest: null }, placeView: {} },
      'app/search.ts': { ...form, inField, searchPage: {} },
      'app/search-dom.ts': { ...form },
      'app/saved-places-ui.ts': { settingRole: () => null, starButton: () => null },
      'app/trip-ends.ts': {
        choose: (r: { title: string }) => chosen.push(['choose', r]),
        openPlaceResult: (r: { title: string }) => chosen.push(['card', r]),
      },
      'settings.ts': { SETTINGS: { prefs: () => ({ newcomer: false }) } },
      'extensions/slots.ts': { SLOTS: { list: () => [] } },
      'app/sheet.ts': {
        h: (tag: string, cls: string | null, ...kids: (FEl | string)[]) => {
          const el = new FEl(tag);
          if (cls) el.className = cls;
          el.append(...kids.filter(Boolean));
          return el;
        },
      },
    },
  );
  useBackend(memStorage());
  const document = { activeElement: input, getElementById: () => new FEl('button') };
  const titles = () => list.querySelectorAll('.title').map((t) => t.textContent);
  let typing = nothing;
  const until = async (there: () => boolean) => {
    for (let i = 0; i < 300 && !there(); i++) await tick(10);
  };
  await withGlobals({ document, addEventListener: nothing }, () =>
    withMocks(mocks, async () => {
      const { rulesNow } = await import('../src/rules.ts');
      const pins: Pins = await loadMod('search-pins.ts');
      pins.start();
      typing = () => pins.refresh({ typed: input.value });
      const type = (text: string) => ((input.value = text), typing());
      type('k'); // (the rules are not there yet)
      await until(() => !!rulesNow());
      await settle();
      type('kramg');
      await until(() => titles().length > 1);
      deepEq(titles(), ['Kramgasse', 'Kramgasse Bar'], 'what is asked ahead shows at once');
      await until(() => !pins.typed.show.busy);
      const rows = list.querySelectorAll('[role="option"]');
      rows[0].click();
      deepEq(
        chosen.map(([how, r]) => [how, r.title, r.kanteId]),
        [['choose', 'Kramgasse', 'st:1']],
      );
      rows[1].click();
      deepEq(chosen[1][0], 'card', 'a place opens its card');
      eq(chosen[1][1].info?.phone, '+41 31 000 00 00');

      // the arrow of a row fills its words in
      list.querySelector('.row-fill')!.click();
      eq(input.value, 'Kramgasse ');

      // an answer that comes too late for its text is for nothing
      type('Thun');
      await until(() => asked.includes('Thun 10'));
      type('kram');
      late.res();
      await until(() => !pins.typed.show.busy);
      deepEq(titles(), ['Kramgasse', 'Kramgasse Bar']);
      pins.typed.step({ enter: true });
      eq(chosen.at(-1)![1].title, 'Kramgasse');

      down = true;
      type('Zürich');
      await until(() => !pins.typed.show.busy);
      eq(list.textContent, 'Search unavailable');

      const { step } = await import('../src/search-wire.ts');
      let said = '';
      try {
        step(rulesNow()!, { did: { typed: 5 as never } });
      } catch (e) {
        said = (e as Error).message;
      }
      eq(said, 'the rules do not understand: cannot be read, column 25');
      deepEq(asked.length, new Set(asked).size, 'nothing is looked up twice');
    }),
  );
});
finish();
