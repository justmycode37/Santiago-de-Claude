// The levels of a station on the map (src/app/levels/): which there are, what is drawn of them, which vehicles are seen, which level a journey is on.
//   node --experimental-test-module-mocks apps/web/tests/test_look_levels.mts
import fs from 'node:fs';
import path from 'node:path';
import { sceneOf, seaOf, floorOf, levelAt, boardingLevel, platformLevel, type Scene } from '../src/app/levels/scene.ts';
import { decodeLayout } from '../src/station-layout-decode.ts';
import { Field } from '../src/app/levels/field.ts';
import { Rails, Sight, type Sighted } from '../src/app/levels/rails.ts';
import { isOff, rimOf } from '../src/app/levels/rim.ts';
import { STRIDE, TONES } from '../src/app/levels/mesh.ts';
import { placesText } from '../../../tools/stations3d-places.mts';
import { Guide, playOf, walkHere, wayOf } from '../src/app/levels/guide.ts';
import { matching, type Place } from '../src/app/levels/matching.ts';
import { assert, deepEq, eq, finish, group, test } from './test-util.mts';

const DATA = path.join(import.meta.dirname, '../../../data/stations3d'),
  text = (f: string) => fs.readFileSync(path.join(DATA, f), 'utf8'),
  read = <T,>(f: string) =>
    ((t) =>
      JSON.parse(
        t
          .slice(t.indexOf(']') + 1)
          .replace(/^\s*=\s*/, '')
          .replace(/;\s*$/, ''),
      ) as T)(text(f)); // prettier-ignore
const made = new Map<string, Scene>();
/** (the large stations a little coarser: the test is as sharp, and quicker) */
function scene(key: string, cell = 2): Scene {
  if (!made.has(key)) {
    const { model, solid } = key.startsWith('rail-')
      ? decodeLayout(JSON.parse(text(`layouts/${key.slice(5, 10)}.json`)), key.slice(5))
      : { model: read<StationModel>(`${key}.js`), solid: read<StationSolid>(`${key}.solid.js`) };
    made.set(key, sceneOf(model, solid, cell)!);
  }
  return made.get(key)!;
}
const field = (s: Scene, n: number) => {
  const size = s.grid.width * s.grid.height;
  return new Field(s.grid, s.masks.subarray(n * size, (n + 1) * size));
};
const sighted = (s: Scene): Sighted => ({
  rails: new Rails(s.rails, s.onward),
  floors: s.floors.map((f) => {
    const own = field(s, f.field);
    return { ...f, at: (x, y) => own.at(x, y), holds: (x, y) => own.holds(x, y) };
  }),
});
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
      bytes = new Uint8Array(s.vertices);
    let worst = 0;
    for (let k = 0; k < count; k++) worst = Math.max(worst, bytes[k * STRIDE + 6]);
    assert(worst < TONES.length);
    assert(s.indices.every((i) => i < count));
    for (const f of s.floors) {
      assert(f.solid[1] > 0 && f.solid[1] % 3 === 0 && f.glass[1] % 3 === 0, `${f.id}`);
      assert(f.rings.length > 0 && f.soil < f.z, `${f.id}`);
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
    z = new Int16Array(r.vertices);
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
test('Löwenstrasse shows its own trains on its tracks, and those of the hall over it are gone', () => {
  const s = scene('zurich'),
    on = platformLevel(s, '31')!,
    n = floorOf(s, on),
    see = new Sight(sighted(s), n, null),
    track = s.rails.find((r) => r.floor === n)!,
    hall = s.rails.find(
      (r) => s.floors[r.floor].id === 0 && field(s, s.floors[n].field).holds(...(r.line[0] as [number, number])),
    )!; // prettier-ignore
  const part = (p: readonly number[], z: number) => ({ a: [p[0], p[1], z] as const, b: [p[0] + 1, p[1], z] as const });
  const own = see.parts([part(track.line[1], track.up + 1)])!;
  assert(!!own[0]?.clear && Math.abs(own[0].za - track.up) < 0.01, JSON.stringify(own));
  if (hall) deepEq(see.parts([part(hall.line[0], hall.up)]), [null]);
  eq(see.parts([part([9000, 9000], 0)]), null);
});

group('Which level a journey is on');
test('its numbers are those of the signs, its platforms those of the station', () => {
  const s = scene('zurich'),
    l = platformLevel(s, '41/42')!;
  eq(s.levels.find((x) => x.id === l)?.number, -3);
  eq(levelAt(s, -3, [0, 0]), l);
  eq(boardingLevel(s, 'train', '33', [0, 0], null), platformLevel(s, '33'));
  eq(boardingLevel(s, 'tram', '1', [9000, 0], null), 0);
});
test('the map goes along at the stairs, back only from some way before them, and leaves what somebody chose until the next step', () => {
  const way = wayOf(
      [
        [0, 0],
        [40, 0],
        [60, 0],
        [100, 0],
      ],
      [0, 0, -3, -3],
    ),
    g = new Guide(),
    at = (metres: number, step = '1') => (g.go({ step, way, metres }), g.level);
  deepEq([at(10), at(44), at(47), at(41), at(33)], [0, 0, -3, -3, 0]);
  g.choose(-1);
  deepEq([g.level, g.isByHand, at(50), g.own], [-1, true, -1, -3]);
  g.choose(-3);
  eq(g.isByHand, false);
  g.choose(null);
  eq(at(50), null);
  deepEq([at(50, '2'), g.isByHand], [-3, false]);
  g.go(null);
  eq(g.level, null);
});
test('a walk is the station’s from a little before it until a little after it; one that is only looked at shows where it ends', () => {
  const s = scene('zurich'),
    f = field(s, s.floors.find((x) => x.id === 0)!.field),
    at = (p: LngLat) => [p[0], p[1]] as const,
    line: LngLat[] = [
      [0, -900],
      [0, 0],
      [20, 0],
    ],
    w = walkHere(
      s,
      line,
      [0, 0, -3],
      at,
      (p) => f.holds(p[0], p[1]) || Math.hypot(p[0], p[1]) < 30,
      (l) => s.floors[floorOf(s, l)].id,
    )!; // prettier-ignore
  eq(w.end, platformLevel(s, '41'));
  eq(playOf('1', w, 0), null);
  assert(!!playOf('1', w, w.span[0] - 20) && !playOf('1', w, w.span[1] + 20));
  const g = new Guide();
  g.go(playOf('looked at 1', w, null));
  eq(g.level, platformLevel(s, '41'));
});

group('The list of stations');
test('it finds them without accents, capitals and signs', () => {
  const all = JSON.parse(text('places.json')) as Place[],
    names = (q: string) => matching(all, q).map((p) => p[1]);
  assert(names('zurich hb').includes('Zürich HB') && names('ST GALLEN').includes('St. Gallen'));
  deepEq([names('').length, names('nowhere at all').length], [all.length, 0]);
});
finish();
