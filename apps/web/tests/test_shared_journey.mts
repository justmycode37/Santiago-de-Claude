// Shared journeys: their link (docs/shared-trips.md), what is kept of a journey & Swiss time query tests; must pass in any timezone.
//   node apps/web/tests/test_shared_journey.mts
//   TZ=America/New_York node apps/web/tests/test_shared_journey.mts
import type { LinkTrip } from '../src/shared-journey.ts';
import { fromSwiss } from '../src/swiss-time.ts';
import { SRC_URL, assert, deepEq, eq, finish, group, loadMod, testAsync, withRules } from './test-util.mts';

withRules();
const { isLink, linkOf, linkPage, linkTrip, namedForAll, sameEnds, sharedQuery, valid } = await loadMod(
    'shared-journey.ts',
    SRC_URL,
  ),
  { loadRules } = await loadMod('rules.ts', SRC_URL);
const plain = (o: unknown) => JSON.parse(JSON.stringify(o));
const sloid = (n: number) => `st:Parentch:1:sloid:${n}`,
  stop = (n: number, title: string) => ({ title, lngLat: [7.44, 46.95], kanteId: sloid(n) });
const DEP = 1_798_461_900,
  rides = [
    `${sloid(3000)}|${DEP}|${sloid(218)}|IC8`,
    `${sloid(218)}|${DEP + 2400}|${sloid(7000)}|IC1`,
    `${sloid(7000)}|${DEP + 6000}|${sloid(8590)}|12`,
  ],
  full = { from: stop(3000, 'Zürich HB'), to: stop(218, 'Olten'), mode: 'dep', at: DEP - 60, rides: rides[0] };

group('Shared journeys');
await testAsync('a link: as few characters as the crate has them, the same in every app', async () => {
  eq(linkOf(full), null, 'none before the rules are there');
  const ask = await loadRules(),
    read = (link: string): LinkTrip | null => ask('share', { read: { link, now: DEP - 86_400 } });
  // (crates/share/src/tests.rs)
  for (const [n, to, link] of [
    [1, 218, 'Jsru3aQDnx5'],
    [2, 7000, 'RFZc5nLA2Kx5D4nM'],
    [3, 8590, '1fF1mzIXP0Qw9FW6LhfwYX'],
  ] as const) {
    const trip = { ...full, to: stop(to, 'there'), rides: rides.slice(0, n).join(' ') };
    eq(linkOf(trip), link);
    eq(ask('share', { send: { trip: linkTrip(trip) } }), '/j/' + link);
    assert(isLink(`#${link}`), link);
  }
  const via = { title: 'Pin', lngLat: [7.56, 46.48], stayS: 600, next: { ...stop(7000, 'Bern'), stayS: 0 } },
    t = read(linkOf({ ...full, from: { title: 'Your location', lngLat: [7.5, 47] }, via }))!;
  deepEq([t.from, t.to], [{ lat: 47, lon: 7.5 }, { id: sloid(218) }]);
  deepEq(t.via, [
    { lat: 46.48, lon: 7.56, stay: 600 },
    { id: sloid(7000), stay: 0 },
  ]);
  eq(linkOf({ ...full, from: { title: 'Paris', lngLat: [2.3, 60] } }), null, 'a place no link can say');
  deepEq([read(''), read('settings/x'), read('r=')], [null, null, null]);
  for (const h of ['#settings', '#hikes', '#hike/1', '#go=share', '#', '']) assert(!isLink(h), h);
  assert(isLink('#r=dabc~x') && !isLink('#s=Ab3dE6fG9h'), 'the old long ones too');
  eq(linkPage('http://localhost:8000/?dev', undefined), 'http://localhost:8000/?dev');
  eq(linkPage('https://localhost/', 'https://app.test/sub/'), 'https://app.test/sub/');
  for (const bad of ['', 'javascript:alert(1)', 'not a url', 42])
    eq(linkPage('https://localhost/', bad), 'https://localhost/');
});

await testAsync('what is kept of a journey, its time and its ends', async () => {
  const at = Math.floor(Date.UTC(2026, 11, 2, 22, 59, 40) / 1000),
    kept = { ...full, at, description: '23:59 – 00:41 · IC 8' },
    olten = { ...stop(218, 'Olten'), subtitle: 'Train', stayS: 1800 },
    pin = { title: 'Dropped pin', lngLat: [7.5602, 46.4801], stayS: 3600 };
  deepEq(plain(valid(kept)), plain(kept));
  deepEq(plain(valid({ ...kept, via: { ...olten, next: pin } }).via), plain({ ...olten, next: pin }));
  eq(
    valid({ ...kept, to: { ...kept.to, subtitle: 'Restaurant · 620 m · Spitalgasse 4, Bern' } }).to.subtitle,
    'Restaurant · Spitalgasse 4, Bern',
  );
  for (const via of [
    { ...olten, kanteId: 7 },
    { ...olten, stayS: -60 },
    { ...olten, stayS: 90.5 },
    { ...olten, stayS: 43260 },
    { ...olten, stayS: '600' },
    { ...olten, lngLat: [200, 95] },
    { ...olten, title: ' ' },
    { ...olten, next: { ...pin, stayS: 41401 } },
    { ...olten, next: 5 },
    { ...olten, next: { ...pin, next: { ...pin, next: olten } } },
    null,
  ])
    eq(valid({ ...kept, via }), null, JSON.stringify(via));
  deepEq(sharedQuery(kept), { mode: 'dep', date: '2026-12-02', time: '23:59', at: Date.UTC(2026, 11, 2, 22, 59) });
  deepEq(sharedQuery({ ...kept, mode: 'arr' }), {
    mode: 'arr',
    date: '2026-12-03',
    time: '00:00',
    at: Date.UTC(2026, 11, 2, 23, 0),
  });
  const second = Date.UTC(2026, 9, 25, 1, 45);
  for (const mode of ['dep', 'arr']) {
    const q = sharedQuery({ ...kept, mode, at: second / 1000 });
    deepEq([q.date, q.time], ['2026-10-25', '02:45']);
    eq(
      [fromSwiss(q.date, q.time, q.at), fromSwiss(q.date, q.time), fromSwiss(q.date, '02:50', q.at)],
      [second, second - 3600e3, Date.UTC(2026, 9, 25, 0, 50)],
    );
  }
  const matte = { title: 'Bern Matte', lngLat: [7.4512, 46.94643], kanteId: 'st:matte' },
    muenster = { title: 'Bern Münsterplattform', lngLat: [7.45137, 46.94648], kanteId: 'st:muenster' };
  assert(!sameEnds(matte, muenster) && sameEnds({ ...matte, kanteId: undefined }, muenster), 'sameEnds by station id');
  const you = { ...kept, from: { ...kept.from, title: 'Your location' } },
    swapped = { ...kept, to: { ...kept.to, title: 'Map centre' } };
  deepEq(namedForAll(you, matte, matte), { ...kept, from: matte });
  eq(
    [namedForAll(you).from.title, namedForAll(swapped, undefined, matte).to.title, namedForAll(swapped).to.title],
    ['Shared start', 'Bern Matte', 'Shared destination'],
  );
  deepEq(namedForAll(kept, matte, matte), kept);
});

finish('shared_journey');
