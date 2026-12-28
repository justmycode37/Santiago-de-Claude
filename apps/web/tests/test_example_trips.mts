// What the website shows of the example trips (shared/example-trips), which the iPhone and the Android app must show the same way: each has a test that reads
// the same files (apps/ios/SantiagoTests/ExampleTripsTests.swift, android ExampleTripsTest.kt). What to do when it fails: shared/example-trips/README.md.
//   node --experimental-test-module-mocks apps/web/tests/test_example_trips.mts
import fs from 'node:fs';
import path from 'node:path';
import {
  FOLDER,
  differences,
  known,
  knownOnes,
  names,
  read,
  rulesOf,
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
      s.answers.every((a) => !!a.choice !== (x.engine === 'old')),
      `${n}: the engine chooses, but for an old one`,
    );
    assert(!!x.about && !!x.shows && !!x.leave !== !!x.arrive, `${n}: about, shows, and leave or arrive`);
  }
});
test('the known differences are all told of, and all there', () => {
  const told = Object.keys(knownOnes()).sort(),
    used = new Set(all.flatMap((n) => (read(n).differs ?? []).map((d) => d.known)));
  for (const [id, one] of Object.entries(knownOnes())) if (one.always?.length) used.add(id);
  deepEq([...used].sort(), told);
  for (const app of ['web', 'ios', 'android'] as const) {
    const needed = new Set<string>();
    for (const n of all) known(read(n), app, needed);
    deepEq(
      rulesOf(app).filter((r) => !needed.has(r)),
      [],
      `always otherwise in the ${app} app, but in no example`,
    );
  }
});

group('What the website shows');
for (const n of all)
  await testAsync(`${n}: ${read(n).about}`, async () => {
    const x = read(n),
      d = differences(known(x, 'web'), await shown(x, stored(n)));
    assert(
      !d.length,
      `the website shows it otherwise (what it must show | what it shows):\n${d.slice(0, 20).join('\n')}`,
    );
  });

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
