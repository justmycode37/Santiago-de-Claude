// Shared journey links (#s=, #r=, #journey=), protobuf roundtrip & Swiss time query tests; must pass in any timezone.
//   node tools/test_shared_journey.mts
//   TZ=America/New_York node tools/test_shared_journey.mts
import { create, fromBinary, toBinary } from '@bufbuild/protobuf';
import { Mode } from '../src/kante-api.ts';
import { SharedJourneySchema } from '../src/gen/kante/v1/engine_pb.js';
import { fromSwiss } from '../src/swiss-time.ts';
import { SRC_URL, assert, deepEq, eq, finish, group, loadMod, testAsync } from './test-util.mts';

group('Shared journeys');
await testAsync('short links, protobuf record, ride matching, compact #r= & legacy #journey=', async () => {
  const {
    linkPage, makesRides, readSharedJourney, ridesKey, sameRides, shareId,
    shareRecord, sharedFromRecord, sharedJourneyUrl, sharedQuery, shortShareUrl,
  } = await loadMod('shared-journey.ts', SRC_URL);
  const day = new Date(Date.UTC(2026, 11, 2, 22, 59, 40));
  const rides = '1.TA.91-8-B-j26-1.1.H|2026-12-02|3|5 1.TA.31-6-j26-1.12.R|2026-12-02|14|22';
  const description =
    '23:59 – 00:41 · IC 8 → Tram 6\n23:59 Bern → 00:56 Zürich HB · IC 8\n01:02 Zürich HB → 01:10 Kunsthaus · Tram 6';
  const full = {
    from: { title: 'Bern, Bahnhof', lngLat: [7.4391346, 46.9488312], kanteId: 'st:8507000' },
    to: { title: 'Café A&B #1 ~ (Nord)', subtitle: 'Entrée · Zürich', lngLat: [8.54021, 47.37806], kanteId: 'st:test' },
    mode: 'dep',
    at: Math.floor(day.getTime() / 1000),
    rides,
    description,
  };
  const plain = (o: unknown) => JSON.parse(JSON.stringify(o));
  // eslint-disable-next-line @typescript-eslint/no-explicit-any
  const kept = (r: any) => fromBinary(SharedJourneySchema, toBinary(SharedJourneySchema, create(SharedJourneySchema, r)));
  const PAGES = 'https://justmycode37.github.io/Santiago-de-Claude/';

  eq(shortShareUrl(PAGES + '?x=1#settings', PAGES, 'https://kante.omniroute.app', 'Ab3dE6fG9h'), 'https://kante.omniroute.app/s/Ab3dE6fG9h');
  eq(
    shortShareUrl('http://localhost:8000/?kante=http://127.0.0.1:8080', PAGES, 'http://127.0.0.1:8080', 'Ab3dE6fG9h'),
    'http://localhost:8000/?kante=http://127.0.0.1:8080#s=Ab3dE6fG9h',
  );
  eq(
    shortShareUrl(linkPage('https://localhost/', PAGES), PAGES, 'https://kante.omniroute.app', 'Ab3dE6fG9h'),
    'https://kante.omniroute.app/s/Ab3dE6fG9h',
  );
  eq(linkPage('http://localhost:8000/?dev', undefined), 'http://localhost:8000/?dev');
  for (const bad of ['', 'javascript:alert(1)', 'not a url', 42]) eq(linkPage('https://localhost/', bad), 'https://localhost/');
  assert(sharedJourneyUrl(linkPage('https://localhost/', PAGES), full).startsWith(PAGES + '#'), 'packaged app fallback URL');
  eq(shareId('#s=Ab3dE6fG9h'), 'Ab3dE6fG9h');
  for (const h of ['#s=', '#s=Ab3dE6fG9', '#s=Ab3dE6fG9h1', '#s=Ab3dE6fG9/', '#r=Ab3dE6fG9h']) eq(shareId(h), null);

  const record = shareRecord({ ...full, from: { ...full.from, photo: 'x.jpg', origin: 'kante' } });
  deepEq(Object.keys(record.from).filter((k) => record.from[k] !== undefined).sort(), ['kanteId', 'pos', 'title']);
  deepEq(plain(sharedFromRecord(kept(record))), full);
  eq(shareRecord({ ...full, description: undefined }).description, '');
  const options = { walkSpeed: 1.5, transferMarginS: 0, modes: [Mode.RAIL] };
  const back = sharedFromRecord(kept(shareRecord({ ...full, options }))).options;
  deepEq(
    { walkSpeed: back.walkSpeed, transferMarginS: back.transferMarginS, modes: back.modes, maxTransfers: back.maxTransfers },
    { ...options, maxTransfers: undefined },
  );
  eq(sharedFromRecord(kept(record)).options, undefined);
  eq(sharedFromRecord(kept(shareRecord({ ...full, core: rides.split(' ')[1] }))).core, rides.split(' ')[1]);

  deepEq(sharedQuery(full, 10), { mode: 'dep', date: '2026-12-02', time: '23:49', at: Date.UTC(2026, 11, 2, 22, 49) });
  deepEq(sharedQuery({ ...full, mode: 'arr' }, 30), { mode: 'arr', date: '2026-12-03', time: '00:30', at: Date.UTC(2026, 11, 2, 23, 30) });
  const second = Date.UTC(2026, 9, 25, 1, 45);
  for (const mode of ['dep', 'arr']) {
    const q = sharedQuery({ ...full, mode, at: second / 1000 });
    deepEq([q.date, q.time], ['2026-10-25', '02:45']);
    eq(fromSwiss(q.date, q.time, q.at), second);
    eq(fromSwiss(q.date, q.time), second - 3600e3);
    eq(fromSwiss(q.date, '02:50', q.at), Date.UTC(2026, 9, 25, 0, 50));
  }
  assert(
    sharedFromRecord(null) === null
      && sharedFromRecord(kept({ ...record, mode: 0 })) === null
      && sharedFromRecord(kept({ ...record, to: { title: 'x', pos: { latE7: 950_000_000, lonE7: 2_000_000_000 } } })) === null
      && sharedFromRecord(kept({ ...record, to: undefined })) === null,
    'invalid records rejected',
  );

  assert(
    sameRides(rides, rides) && sameRides(rides, ridesKey(rides))
      && !sameRides(rides.replace('|14|', '|13|'), rides)
      && !sameRides(rides.replace('|14|', '|13|'), ridesKey(rides))
      && sameRides('', '') && !sameRides(rides, '') && /^[0-9a-z]{1,7}$/.test(ridesKey(rides)),
    'sameRides',
  );
  assert(
    makesRides('bus12|2026-12-02|1|9 ' + rides, rides)
      && makesRides(rides + ' tram6|2026-12-02|2|5', rides)
      && !makesRides(rides.split(' ')[0], rides)
      && !makesRides(rides.split(' ').reverse().join(' '), rides)
      && !makesRides('bus12|2026-12-02|1|9 ' + rides, ridesKey(rides))
      && makesRides('', '') && !makesRides(rides, ''),
    'makesRides',
  );

  const trip = {
    ...full,
    from: { ...full.from, lngLat: [7.439135, 46.948831], kanteId: undefined },
    rides: ridesKey(rides),
    description: undefined,
  };
  const url = new URL(sharedJourneyUrl('https://app.test/sub/?engine=off#settings', full));
  assert(url.pathname === '/sub/' && url.search === '' && /\d$/.test(url.href), 'compact URL shape');
  const opened = readSharedJourney(url.hash);
  deepEq(plain(opened), plain(trip));
  eq(sharedJourneyUrl(url.href, opened), url.href);
  deepEq(sharedQuery(opened), { mode: 'dep', date: '2026-12-02', time: '23:59', at: Date.UTC(2026, 11, 2, 22, 59) });
  deepEq(sharedQuery({ ...opened, mode: 'arr' }), { mode: 'arr', date: '2026-12-03', time: '00:00', at: Date.UTC(2026, 11, 2, 23, 0) });

  const walkOpened = readSharedJourney(new URL(sharedJourneyUrl(url.href, { ...full, mode: 'arr', rides: '' })).hash);
  assert(walkOpened.rides === '' && walkOpened.mode === 'arr', 'walk link');

  const far = readSharedJourney(new URL(sharedJourneyUrl(url.href, {
    ...full,
    from: { ...full.from, subtitle: 'Train · 158.8 km' },
    to: { ...full.to, subtitle: 'Restaurant · 620 m · Spitalgasse 4, Bern' },
  })).hash);
  assert(far.from.subtitle === 'Train' && far.to.subtitle === 'Restaurant · Spitalgasse 4, Bern', 'distance stripped');

  const before = url.hash.split('~');
  before[5] = 'Train+%C2%B7+1.2+km';
  eq(readSharedJourney(before.join('~')).to.subtitle, 'Train');

  const old = '#journey=' + encodeURIComponent(JSON.stringify({ ...full, from: { ...full.from, photo: 'x.jpg' } }));
  deepEq(plain(readSharedJourney(old)), full);
  const badHashes = [
    '#settings',
    '#journey=%',
    '#journey=null',
    '#journey={}',
    '#r=',
    '#r=d1~a',
    url.hash.slice(0, -12),
    url.hash.replace(trip.rides, 'X'),
    url.hash + '~1',
    '#journey=' + encodeURIComponent(JSON.stringify({ ...full, to: { title: 'Invalid pin', lngLat: [200, 95] } })),
    sharedJourneyUrl('https://app.test/', { ...full, to: { title: 'Invalid pin', lngLat: [200, 95] } }).slice('https://app.test/'.length),
  ];
  for (const hash of badHashes) eq(readSharedJourney(hash), null, hash);
});

finish('shared_journey');
