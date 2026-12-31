// The levels of a station on the map (src/app/levels/): the picker's words, the list of stations, and what goes to the engine and comes from it. The rest is Rust's (crates/map/src/levels).
//   node --experimental-test-module-mocks apps/web/tests/test_look_levels.mts
import fs from 'node:fs';
import path from 'node:path';
import { loadRules } from '../src/rules.ts';
import { decodeLayout, stationFile } from '../src/station-layout-decode.ts';
import { placesText } from '../../../tools/stations3d-places.mts';
import { nameOf, wordsIn } from '../src/app/levels/words.ts';
import { phrases } from '../src/phrases.ts';
import { matching, type Place } from '../src/app/levels/matching.ts';
import { fakeMap } from './fake-map.mts';
import {
  ROOT,
  assert,
  deepEq,
  eq,
  fakeModule,
  finish,
  group,
  loadMod,
  nothing,
  test,
  testAsync,
  withRules,
} from './test-util.mts';

withRules();
const rules = await loadRules();
const DATA = path.join(import.meta.dirname, '../../../data/stations3d'),
  text = (f: string) => fs.readFileSync(path.join(DATA, f), 'utf8');
const solid = (key: string): StationSolid =>
  key.startsWith('rail-')
    ? decodeLayout(rules, text(`layouts/${key.slice(5, 10)}.json`), key.slice(5)).solid
    : stationFile(rules, text(`${key}.solid.js`), key, 'solid');

group('The names of the levels');
test('no word of ours stays English, at any of the stations', () => {
  const langs = ['de', 'fr', 'it'].map((l) => {
    const own = new Map(
      Object.entries(
        JSON.parse(fs.readFileSync(path.join(ROOT, `shared/i18n/${l}.json`), 'utf8')) as Record<string, string>,
      ),
    );
    return { l, own, put: phrases(own, l) };
  });
  const english =
      /\b(underpass(es)?|overpass|footbridges?|bridge|level|hall|gallery|passages|car park|deck|terminal|pier|exit|access|side|street|cable|main|lower|upper|north|south|east|west|bus|tram|underground)\b/i,
    lost: string[] = [];
  for (const [key] of JSON.parse(text('places.json')) as [string][]) {
    const { levels, offered } = solid(key);
    // (a floor with platforms goes by their numbers)
    for (const name of new Set(levels.filter((f) => offered.includes(f.id)).map((f) => f.name)))
      if (!/^Platforms\b/.test(name))
        for (const p of wordsIn(name)) {
          if (typeof p !== 'string') english.test(p.name) && lost.push(`${key}: ${name}: "${p.name}" as a name`);
          else if (/\p{L}/u.test(p))
            for (const { l, own, put } of langs) if (!own.has(p) && put(p) === null) lost.push(`${l}: ${name}: "${p}"`);
        }
  }
  deepEq(lost, []);
  const parts = (n: string) =>
    wordsIn(n)
      .map((p) => (typeof p === 'string' ? `[${p}]` : p.name))
      .join('');
  deepEq(
    [
      'Street level & underpass',
      'NW underpass & Velostation',
      'Bahnhofplatz, Hall & Underpasses',
      'Underpass & Bus A/B',
      'Esplanade, Place & Tram/Bus',
      'Seestrasse underpass',
    ].map(parts),
    [
      '[Street level][ & ][underpass]',
      '[NW underpass][ & ]Velostation',
      'Bahnhofplatz[, ][Hall][ & ][Underpasses]',
      '[Underpass][ & ][Bus][ ]A/B',
      'Esplanade[, ]Place[ & ][Tram][/][Bus]',
      'Seestrasse[ ][underpass]',
    ],
  ); // prettier-ignore
});

group('The list of stations');
test('the list of places is that of the models', () => eq(text('places.json'), placesText()));
const PLACES: Place[] = (JSON.parse(text('places.json')) as [string, string, number, number][]).map(
  ([key, name, lng, lat]) => ({ key, name, at: [lng, lat], zoom: 17 }),
);
test('it finds them without accents, capitals and signs', () => {
  const names = (q: string) => matching(PLACES, q).map((p) => p.name);
  assert(names('zurich hb').includes('Zürich HB') && names('ST GALLEN').includes('St. Gallen'));
  deepEq([names('').length, names('nowhere at all').length], [PLACES.length, 0]);
});

group('With the engine');
const FAR = { station: null, level: null, here: null, byHand: false, none: [] as string[], coming: null },
  FLOORS = [
    { id: 0, tag: '0', name: { kind: 'platforms', text: '3–18' } },
    { id: -5, tag: '−4', name: { kind: 'place', text: 'Underpass' } },
  ],
  AT = { ...FAR, station: { key: 'zurich', name: 'Zürich HB', floors: FLOORS } };
let state: object = FAR,
  places: Place[] | null = null;
const said: unknown[] = [],
  toasts: string[] = [],
  opened: (string | null)[] = [],
  journey: Record<string, unknown> = { steps: [], conn: null },
  map = fakeMap({
    hit: (what: string) =>
      ({
        'levels.state': JSON.stringify(state),
        'levels.places': places && JSON.stringify(places),
        levels: '{"stop":"8503000","platform":"31"}',
      })[what] ?? undefined,
  });
let tap: (p: object) => { open(): void } | null = () => null;
const boards: unknown[] = [];
Object.assign(globalThis, {
  document: { body: { classList: { contains: () => false } } },
  setInterval: nothing,
});
fakeModule('map.ts', { map });
fakeModule('../announce.ts', { announce: (words: unknown) => said.push(words) });
fakeModule('../toast.ts', { showToast: (t: string) => toasts.push(t) });
fakeModule('../engine-journey.ts', { rideLegs: () => [] });
fakeModule('follow-cam.ts', { pauseFollowCam: nothing });
fakeModule('vehicle-follow.ts', { stopFollowing: nothing });
fakeModule('journey-steps.ts', { modeOf: () => 'train' });
fakeModule('state.ts', { journey, tracking: {} });
fakeModule('tracking.ts', { aboardNow: () => false, journeyProgress: () => null });
fakeModule('platform-store.ts', { PLATFORMS: new Map([['8503000', { edges: [{ key: '30' }, { key: '31' }] }]]) });
fakeModule('platforms.ts', {
  addMapTap: (fn: typeof tap) => (tap = fn),
  openPlatform: (p: { properties: object }) => boards.push(p.properties),
});
fakeModule('levels/button.ts', { start: nothing, openAt: (k: string | null) => opened.push(k) });
let loads = 0;
fakeModule('../lazy.ts', {
  load: async () => {
    if (++loads < 2) throw new Error('no connection');
    return loadMod('levels/index.ts');
  },
});
const update = (channel: string) =>
  JSON.parse((map.told.findLast(([name, to]) => name === 'update' && to === channel)?.[2] ?? 'null') as string);
await testAsync('the picker comes at the first such station, though it takes two attempts', async () => {
  const warn = console.warn;
  console.warn = nothing;
  const { start } = await loadMod('levels/places.ts');
  start();
  deepEq(update('levels'), { on: true });
  const rest = async () => (map.tell('rests'), new Promise((r) => setTimeout(r, 20)));
  await rest();
  eq(loads, 0);
  state = AT;
  await rest();
  await rest();
  await rest();
  eq(loads, 2);
  console.warn = warn;
});
await testAsync('a level that is chosen, one that comes by the journey, and a sign', async () => {
  const index = await loadMod('levels/index.ts');
  index.start();
  eq(index.levels().station.key, 'zurich');
  for (let n = 0; n < 2; n++) {
    index.choose(-5);
    const { choice } = update('levels.choice') as { choice: { station: string; level: number; n: number } };
    deepEq([choice.station, choice.level, choice.n], ['zurich', -5, n + 1], 'the same one again is another choice');
  }
  state = { ...AT, level: -5, byHand: true };
  map.tell('drawn');
  deepEq(said, [], 'one knows what one has chosen');
  const now = performance.now();
  performance.now = () => now + 5000;
  Object.assign(journey, {
    steps: [{ type: 'walk', lines: [[[8.54, 47.37]]], walks: [{ levels: [0], levelsOf: 'zurich' }] }],
    step: 0,
  });
  state = { ...AT, level: 0 };
  map.tell('drawn');
  deepEq(said, [['Level 0', 'Platforms 3–18']]);
  const { play } = update('levels.play') as { play: { walk: object[]; step: string; followed: boolean } };
  deepEq(play.walk, [{ line: [[8.54, 47.37]], levels: [0], of: 'zurich' }]);
  tap({ x: 1, y: 1 })!.open();
  deepEq(boards, [{ id: '8503000', i: 1 }]);
});
await testAsync(
  'one from the list: its levels are open once it is there; if it does not come, that is said once',
  async () => {
    const { goTo } = await loadMod('levels/index.ts');
    const goes = goTo('basel');
    places = PLACES;
    map.tell('drawn');
    await goes;
    deepEq(map.view.center, PLACES.find((p) => p.key === 'basel')!.at);
    state = { ...FAR, none: ['basel'] };
    map.tell('drawn');
    state = { ...FAR, none: ['basel', 'bern'] };
    map.tell('drawn');
    deepEq([opened, toasts], [['basel', null], ['The levels of this station could not be loaded.']]);
  },
);
finish('look_levels');
