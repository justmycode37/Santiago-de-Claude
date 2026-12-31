// What the website shows of the example trips (shared/example-trips), which the iPhone and the Android app must show the same way: each has a test that reads
// the same files (apps/ios/SantiagoTests/ExampleTripsTests.swift, android ExampleTripsTest.kt). What to do when it fails: shared/example-trips/README.md.
//   node --experimental-test-module-mocks apps/web/tests/test_example_trips.mts
import fs from 'node:fs';
import path from 'node:path';
import {
  FOLDER,
  MAPPED,
  differences,
  mapFile,
  mapRoute,
  names,
  read,
  shown,
  stored,
} from '../../../tools/example-trips/shown.mts';
import { assert, deepEq, finish, group, test, testAsync } from './test-util.mts';

const all = names(),
  made = JSON.parse(fs.readFileSync(path.join(FOLDER, 'made.json'), 'utf8')) as { examples: string[] };
group('The files');
test('every example is there, and no other', () => deepEq(all, made.examples));
test('each has its question and an answer, or that there is none', () => {
  for (const n of all) {
    const s = stored(n),
      x = read(n);
    assert(s.asked.length && (s.refused ? !s.answers.length : s.answers.length === s.asked.length), n);
    assert(!!x.later === !!s.news.length, `${n}: what is heard later`);
    assert(
      s.asked.every((q) => q.choose),
      `${n}: every app asks the engine to choose`,
    );
    assert(
      s.answers.every((a) => !!a.choice),
      `${n}: the engine chooses`,
    );
    assert(!!x.about && !!x.shows && !!x.leave !== !!x.arrive, `${n}: about, shows, and leave or arrive`);
  }
});
test('every platform reads exactly the same expected output', () => {
  assert(!fs.existsSync(path.join(FOLDER, 'known-differences.json')), 'a per-platform override file was added');
  for (const n of all) {
    const x = read(n);
    assert(!('differs' in x || 'own' in x), `${n}: use the shared shows field for every app`);
  }
});

group('What the website shows');
for (const n of all)
  await testAsync(`${n}: ${read(n).about}`, async () => {
    const x = read(n),
      d = differences(x.shows, await shown(x, stored(n)));
    assert(
      !d.length,
      `the website shows it otherwise (what it must show | what it shows):\n${d.slice(0, 20).join('\n')}`,
    );
  });

await testAsync('a previously displayed row also warns when the platform moves', async () => {
  const name = 'other-platform-at-the-change',
    x = read(name);
  deepEq(differences(x.shows, await shown(x, stored(name), true)), []);
});

group('What the map gets of them');
for (const n of MAPPED)
  await testAsync(`${n}: as the engine is tested with (npm run examples -- accept ${n})`, async () =>
    deepEq(JSON.parse(await mapRoute(n)), JSON.parse(fs.readFileSync(mapFile(n), 'utf8'))),
  );

group('A change is noticed');
await testAsync('a train one minute later, or a change with another word', async () => {
  const x = read('one-change'),
    got = await shown(x, stored('one-change')),
    is = structuredClone(got) as { trips: { leaves: string }[]; opened: { steps: { spare?: string }[] } };
  is.trips[0].leaves = '08:11';
  is.opened.steps[3].spare = '9 min to spare';
  deepEq(differences(got, is), [
    '.trips.0.leaves: "08:10" | "08:11"',
    '.opened.steps.3.spare: "8 min to spare" | "9 min to spare"',
  ]);
});
finish();
