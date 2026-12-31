// The levels of a station on the map (src/app/levels/): which there are, what is drawn of them, which vehicles are seen, which level a journey is on.
//   node --experimental-test-module-mocks apps/web/tests/test_look_levels.mts
import fs from 'node:fs';
import path from 'node:path';
import { boardingLevel, seaOf, sceneOf, type Scene } from '../src/app/levels/scene.ts';
import { loadRules } from '../src/rules.ts';
import { decodeLayout, stationFile } from '../src/station-layout-decode.ts';
import { fieldsOf } from '../src/app/levels/field.ts';
import { isOff, rimOf } from '../src/app/levels/rim.ts';
import { lookAt, type Look, type Part } from '../src/app/levels/sight.ts';
import { STRIDE, TONES } from '../src/app/levels/tones.ts';
import { placesText } from '../../../tools/stations3d-places.mts';
import { wordsIn } from '../src/app/levels/words.ts';
import { phrases } from '../src/phrases.ts';
import { StationRoute, type StationRouteEndpoint } from '../src/station-route.ts';
import { Guide, walkHere, type WalkHere } from '../src/app/levels/guide.ts';
import { near } from '../src/app/levels/near.ts';
import { matching, type Place } from '../src/app/levels/matching.ts';
import { ROOT, assert, deepEq, eq, finish, group, loadStation, test, withRules } from './test-util.mts';

// (the station router reckons with the shared rules)
withRules();
const rules = await loadRules();
const DATA = path.join(import.meta.dirname, '../../../data/stations3d'),
  text = (f: string) => fs.readFileSync(path.join(DATA, f), 'utf8');
const station = (key: string): { model: StationModel; solid: StationSolid } =>
  key.startsWith('rail-')
    ? decodeLayout(rules, text(`layouts/${key.slice(5, 10)}.json`), key.slice(5))
    : {
        model: stationFile(rules, text(`${key}.js`), key, 'model'),
        solid: stationFile(rules, text(`${key}.solid.js`), key, 'solid'),
      };
const made = new Map<string, Scene>();
/** (the large stations a little coarser: the test is as sharp, and quicker) */
function scene(key: string, cell = 2): Scene {
  if (!made.has(key)) {
    const { model, solid } = station(key);
    made.set(key, sceneOf(model, solid, cell)!);
  }
  return made.get(key)!;
}
const field = (s: Scene, n: number) => fieldsOf(s.grid, s.masks)[n];
/** Which floor trains stop at at this platform. */
const platform = (s: Scene, label: string) => boardingLevel(s, 'train', label, [9000, 0], null)!;
const list = (key: string) =>
  scene(key)
    .floors.map((f) => `${f.tag} ${f.name}`)
    .reverse();

group('Which levels there are');
test('they have the numbers of the signs, and the names one looks for', () => {
  const z = list('zurich');
  assert(z.includes('−4 Platforms 31–34'), z.join(' | '));
  assert(z.includes('−3 Platforms 41–44'), z.join(' | '));
  assert(
    z.some((n) => n.startsWith('0 Platforms 3–18')),
    z.join(' | '),
  );
  deepEq(list('rail-8503016').at(-1)?.startsWith('−'), true);
  assert(list('baden').length >= 2, list('baden').join(' | '));
});
test('the list of places is that of the models', () => eq(text('places.json'), placesText()));

group('What is drawn');
for (const key of ['zurich', 'bern', 'baden', 'rail-8503016'])
  test(`${key}: every corner has a tone, every triangle its corners, every level a floor inside its outline`, () => {
    const s = scene(key),
      count = s.vertices.byteLength / STRIDE,
      bytes = s.vertices;
    let worst = 0;
    for (let k = 0; k < count; k++) worst = Math.max(worst, bytes[k * STRIDE + 6]);
    assert(worst < TONES.length);
    assert(s.indices.every((i) => i < count));
    for (const f of s.floors) {
      assert(f.solid[1] > 0 && f.solid[1] % 3 === 0 && f.glass[1] % 3 === 0, `${f.id}`);
      assert(f.rings.sizes.length > 0 && f.soil < f.z, `${f.id}`);
      assert(
        s.signs
          .filter((x) => s.floors[x.floor] === f && x.kind === 'platform')
          .every((x) => field(s, f.field).holds(...x.xy)),
      ); // prettier-ignore
    }
    assert(s.vertices.byteLength + s.indices.byteLength + s.masks.byteLength < 24 << 20, 'not too much for a phone');
  });
test('the edge of a pit goes up to the land, and is made anew when the land is another', () => {
  const s = scene('baden'),
    f = s.floors.find((x) => x.id < 0)!,
    r = rimOf(f, () => 3),
    z = new Int16Array(r.vertices.slice().buffer);
  let [low, high] = [Infinity, -Infinity];
  for (let k = 2; k < z.length; k += 8) [low, high] = [Math.min(low, z[k] / 32), Math.max(high, z[k] / 32)];
  assert(Math.abs(high - 3.18) < 0.1 && low < f.top, `${low}…${high}`);
  assert(!isOff(r, () => 3.05) && isOff(r, () => 4) && !isOff(r, () => undefined));
});

group('Where it stands');
test('its tracks lie on the land; without them its doors do; a measured street is as it is', () => {
  const s = scene('baden'),
    sea = seaOf(s, () => 385)!;
  assert(sea > 375 && sea < 392, `${sea}`);
  eq(
    seaOf(s, () => undefined),
    null,
  );
  eq(
    seaOf(scene('rail-8503016'), () => undefined),
    430.5,
  );
});

group('Vehicles');
/** The tracks as the rules have them. */
const rails = (s: Scene) =>
  (JSON.parse(s.sight) as { rails: { line: [number, number][]; up: number; floor: number }[] }).rails;
const part = (p: readonly number[], z: number, isUnder = false): Part => ({
  ...{ ax: p[0], ay: p[1], az: z, bx: p[0] + 1, by: p[1], bz: z, isUnder, isBar: false },
});
const SEA = 400,
  NEW = { isMarked: false, on: 0, since: -1 },
  HERE = { k: 1, at: [0, 0] } as const;
const above = (s: Scene, floor: number, share = 1): Look => ({
  ...{ scene: s, levels: [{ floor, share }], isLeaving: false, sea: SEA, eye: [0, 0, 5000] as const },
});
test('Löwenstrasse shows its own trains on its tracks, and those of the hall over it are gone', () => {
  const s = scene('zurich'),
    n = s.floors.findIndex((f) => f.id === platform(s, '31')),
    track = rails(s).find((r) => r.floor === n)!,
    hall = rails(s).find((r) => s.floors[r.floor].id === 0 && field(s, s.floors[n].field).holds(...r.line[0]))!;
  const own = lookAt(above(s, n), HERE, [part(track.line[1], SEA + track.up + 1)], NEW);
  deepEq([own.on, own.badge, own.isComing, own.parts[0].clear, own.parts[0].there], [1, 1, false, [1, 1], 1]);
  assert(Math.abs(own.parts[0].za - SEA - track.up) < 0.01, JSON.stringify(own));
  assert(!!hall, 'a track of the hall over it');
  const other = lookAt(above(s, n), HERE, [part(hall.line[0], SEA + hall.up)], NEW);
  deepEq([other.on, other.parts[0].there], [0, 0]);
  const far = lookAt(above(s, n), HERE, [part([9000, 9000], SEA)], NEW);
  deepEq([far.on, far.badge, far.parts[0].there, far.parts[0].za], [0, 1, 1, SEA]);
});
test('places round another zero, in other metres, are the same places; on the flat map a tunnel tells the level', () => {
  const s = scene('zurich'),
    n = s.floors.findIndex((f) => f.id === platform(s, '31')),
    { line, up } = rails(s).find((r) => r.floor === n)!,
    [x, y] = line[1],
    round = { k: 0.7, at: [120, -50] } as const,
    there = [(x - 120) / 0.7, (y + 50) / 0.7];
  eq(lookAt(above(s, n), round, [part(there, SEA + up)], NEW).on, 1);
  const flat: Look = { ...above(s, n), sea: 0, eye: null };
  eq(lookAt(flat, round, [part(there, 0, true)], NEW).on, 1);
  eq(lookAt(flat, round, [part(there, 0)], NEW).on, 0);
});
test('a vehicle goes over from level to level in a moment, only as far as the level is open; the rules forget a station that was long ago', () => {
  const s = scene('zurich'),
    n = s.floors.findIndex((f) => f.id === platform(s, '31')),
    // (in the middle of the pit: at its rim there is some of it anyhow)
    pit = field(s, s.floors[n].field),
    [deep, up] = rails(s)
      .filter((r) => r.floor === n)
      .map((r) => [[0, 1].map((k) => (r.line[0][k] + r.line[1][k]) / 2), r.up] as const)
      .find(([p]) => pit.at(p[0], p[1]) > 5)!,
    train = [part(deep, SEA + up)],
    half = lookAt(above(s, n), HERE, train, { ...NEW, since: 0.225 });
  assert(
    half.isComing && Math.abs(half.on - 0.5) < 0.001 && Math.abs(half.parts[0].there - 0.5) < 0.001,
    JSON.stringify(half),
  );
  const begun = lookAt(above(s, n, 0.25), HERE, train, { ...NEW, since: 0 });
  assert(begun.on === 0 && Math.abs(begun.parts[0].there - 0.75) < 0.001, JSON.stringify(begun));
  const closes = lookAt({ ...above(s, n), isLeaving: true }, HERE, train, { ...NEW, on: 1, since: 0.045 });
  assert(closes.isComing && Math.abs(closes.on - 0.9) < 0.001, JSON.stringify(closes));
  for (const key of ['baden', 'bern', 'rail-8503016', 'hardbruecke', 'stettbach'])
    lookAt(above(scene(key), 0), HERE, [part([0, 0], SEA)], NEW);
  eq(lookAt(above(s, n), HERE, train, NEW).on, 1);
});

group('Which level a journey is on');
test('its platforms are those of the station', () => {
  const s = scene('zurich'),
    l = platform(s, '41/42');
  eq(s.survey!.levels.find((x) => x.id === l)?.number, -3);
  eq(s.floors.find((f) => f.id === l)?.number, -3);
  eq(boardingLevel(s, 'train', 'nobody knows it', [9000, 0], l), l);
  eq(boardingLevel(s, 'train', 'nobody knows it', [9000, 0], null), null);
  eq(boardingLevel(s, 'tram', '1', [9000, 0], null), 0);
});
const inHall = (s: Scene, p: readonly number[]) =>
  field(s, s.floors.find((x) => x.id === 0)!.field).holds(p[0], p[1]) || Math.hypot(p[0], p[1]) < 30;
const guide = (s: Scene) => new Guide(s.floors.map((f) => f.id));
test('the map goes along at the stairs, back only from some way before them, and leaves what somebody chose until the next step', () => {
  const s = scene('zurich'),
    line = [0, 40, 60, 100].map((x) => [x, 0] as const),
    walk = walkHere(s, [{ line, levels: [0, 0, -3, -3], levelsOf: 'zurich' }], () => true)!,
    g = guide(s),
    at = (metres: number, step = '1') => (g.go({ step, followed: true, walk, metres }), g.shown.level);
  deepEq([at(10), at(44), at(47), at(41), at(33)], [0, 0, -3, -3, 0]);
  g.choose(-1);
  deepEq([g.shown.level, g.shown.byHand, at(50), g.shown.here], [-1, true, -1, -3]);
  g.choose(-3);
  eq(g.shown.byHand, false);
  g.choose(null);
  eq(at(50), null);
  deepEq([at(50, '2'), g.shown.byHand], [-3, false]);
  g.go(null);
  deepEq([g.shown.level, g.shown.here], [null, null]);
});
test('a walk is the station’s from a little before it until a little after it; one that is only looked at shows where it ends', () => {
  const s = scene('zurich'),
    line = [[0, -900] as const, [0, 0] as const, [20, 0] as const],
    walk = walkHere(s, [{ line, levels: [0, 0, -3] }], (p) => inHall(s, p))!,
    shown = (followed: boolean, metres?: number) => {
      const g = guide(s);
      g.go({ step: '1', followed, walk, metres });
      return [g.shown.level, g.shown.here];
    };
  eq(walk.end, platform(s, '41'));
  deepEq(shown(true, 0), [null, null]);
  deepEq(shown(true, walk.span[0] - 20), [0, 0]);
  deepEq(shown(true, walk.span[1] + 20), [null, null]);
  deepEq(shown(false), [platform(s, '41'), null]);
});
test('a walk of our own station router has the model’s levels already; those of others are counted as on the signs', () => {
  const s = scene('zurich'),
    model = loadStation('zurich.js'),
    of = (ref: string) => model.stops.find((x) => x.mode === 'train' && x.ref === ref)!;
  for (const [from, to] of [
    ['3', '41'],
    ['3', '31'],
    ['3', '21'],
    ['43', '33'],
  ]) {
    const way = StationRoute.route(
        model,
        ...([from, to].map((ref) => ({ stop: { uic: of(ref).uic, ref } })) as [
          StationRouteEndpoint,
          StationRouteEndpoint,
        ]),
      )!,
      line = way.points.map((p) => [p[0], p[1]] as const),
      levels = way.points.map((p) => p[2]),
      walk = (own: { levels: number[]; levelsOf?: string }): WalkHere => walkHere(s, [{ line, ...own }], () => true)!;
    eq(walk({ levels, levelsOf: 'zurich' }).end, of(to).level, `${from} to ${to}`);
    // (the same walk, as the engine tells it: by the numbers of the signs)
    const signs = levels.map((l) => s.survey!.levels.find((x) => x.id === l)?.number ?? l);
    eq(walk({ levels: signs }).end, of(to).level, `${from} to ${to}, by the signs`);
    eq(walk({ levels, levelsOf: 'bern' }).end, null);
  }
});
test('what was chosen by hand on one journey is over on the next, at the same step too', () => {
  const g = guide(scene('zurich')),
    play = (of: string) => ({ step: `1 of ${of}`, followed: true, level: -1 });
  g.go(play('A'));
  g.choose(0);
  g.go(play('A'));
  eq(g.shown.level, 0);
  g.go(play('B'));
  deepEq([g.shown.level, g.shown.byHand], [-1, false]);
});
test('a station comes when the map is over it and near the ground, and stays a little longer', () => {
  deepEq(near({ zoom: 15.6 }), { asks: true, stays: false, comes: false });
  deepEq(near({ zoom: 16.5, other: 10 }), { asks: true, stays: false, comes: true });
  deepEq(near({ zoom: 15.8, standing: 100 }), { asks: true, stays: true, comes: false });
  deepEq(near({ zoom: 15.6, standing: 0 }), { asks: true, stays: false, comes: false });
});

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
  for (const [key] of JSON.parse(text('places.json')) as Place[]) {
    const { model, solid } = station(key);
    // (as coarse as can be: only its words count)
    for (const name of new Set(sceneOf(model, solid, 8)!.floors.map((f) => f.name)))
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
test('it finds them without accents, capitals and signs', () => {
  const all = JSON.parse(text('places.json')) as Place[],
    names = (q: string) => matching(all, q).map((p) => p[1]);
  assert(names('zurich hb').includes('Zürich HB') && names('ST GALLEN').includes('St. Gallen'));
  deepEq([names('').length, names('nowhere at all').length], [all.length, 0]);
});
finish();
