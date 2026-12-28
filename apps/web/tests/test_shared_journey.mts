// Shared journey links (#s=, #r=, #journey=), protobuf roundtrip & Swiss time query tests; must pass in any timezone.
//   node apps/web/tests/test_shared_journey.mts
//   TZ=America/New_York node apps/web/tests/test_shared_journey.mts
import SERVER from '../../../shared/server.json' with { type: 'json' };
import { create, fromBinary, toBinary } from '@bufbuild/protobuf';
import { Mode } from '../src/kante-api.ts';
import { SharedJourneySchema } from '../src/gen/kante/v1/engine_pb.js';
import { fromSwiss } from '../src/swiss-time.ts';
import { SRC_URL, assert, deepEq, eq, finish, group, loadMod, testAsync } from './test-util.mts';

group('Shared journeys');
await testAsync('short links, protobuf record, ride matching, compact #r= & legacy #journey=', async () => {
  const {
    linkPage,
    makesRides,
    namedForAll,
    readSharedJourney,
    ridesKey,
    sameEnds,
    sameRides,
    shareId,
    shareRecord,
    sharedFromRecord,
    sharedJourneyUrl,
    sharedQuery,
    shortShareUrl,
    valid,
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
  const kept = (r: any) =>
    fromBinary(SharedJourneySchema, toBinary(SharedJourneySchema, create(SharedJourneySchema, r)));
  const PAGES = 'https://justmycode37.github.io/Santiago-de-Claude/';

  for (const [page, eng, want] of [
    [PAGES + '?x=1#settings', SERVER.engine, SERVER.engine + '/s/Ab3dE6fG9h'],
    [
      'http://localhost:8000/?kante=http://127.0.0.1:8080',
      'http://127.0.0.1:8080',
      'http://localhost:8000/?kante=http://127.0.0.1:8080#s=Ab3dE6fG9h',
    ],
    [linkPage('https://localhost/', PAGES), SERVER.engine, SERVER.engine + '/s/Ab3dE6fG9h'],
  ] as const)
    eq(shortShareUrl(page, PAGES, eng, 'Ab3dE6fG9h'), want);
  eq(linkPage('http://localhost:8000/?dev', undefined), 'http://localhost:8000/?dev');
  for (const bad of ['', 'javascript:alert(1)', 'not a url', 42])
    eq(linkPage('https://localhost/', bad), 'https://localhost/');
  assert(
    sharedJourneyUrl(linkPage('https://localhost/', PAGES), full).startsWith(PAGES + '#'),
    'packaged app fallback URL',
  );
  eq(shareId('#s=Ab3dE6fG9h'), 'Ab3dE6fG9h');
  for (const h of ['#s=', '#s=Ab3dE6fG9', '#s=Ab3dE6fG9h1', '#s=Ab3dE6fG9/', '#r=Ab3dE6fG9h']) eq(shareId(h), null);

  const record = shareRecord({ ...full, from: { ...full.from, photo: 'x.jpg', origin: 'kante' } });
  deepEq(
    Object.keys(record.from)
      .filter((k) => record.from[k] !== undefined)
      .sort(),
    ['kanteId', 'pos', 'title'],
  );
  deepEq(plain(sharedFromRecord(kept(record))), full);
  eq(shareRecord({ ...full, description: undefined }).description, '');
  const options = { walkSpeed: 1.5, transferMarginS: 0, modes: [Mode.RAIL] };
  const back = sharedFromRecord(kept(shareRecord({ ...full, options }))).options;
  deepEq(
    {
      walkSpeed: back.walkSpeed,
      transferMarginS: back.transferMarginS,
      modes: back.modes,
      maxTransfers: back.maxTransfers,
    },
    { ...options, maxTransfers: undefined },
  );
  eq(sharedFromRecord(kept(record)).options, undefined);
  eq(sharedFromRecord(kept(shareRecord({ ...full, core: rides.split(' ')[1] }))).core, rides.split(' ')[1]);

  const olten = {
    title: 'Olten',
    subtitle: 'Train',
    lngLat: [7.9077161, 47.3519353],
    kanteId: 'st:Parentch:1:sloid:2000',
    stayS: 1800,
  };
  const withVia = { ...full, via: olten },
    pinVia = { title: 'Dropped pin', lngLat: [7.5602, 46.4801], stayS: 3600 };
  deepEq(plain(sharedFromRecord(kept(shareRecord(withVia)))), plain(withVia));
  eq(sharedFromRecord(kept(record)).via, undefined);
  deepEq(plain(valid(withVia)), plain(withVia));
  deepEq(
    plain(valid({ ...full, via: pinVia })),
    plain({ ...full, via: { ...pinVia, kanteId: undefined, subtitle: undefined } }),
  );
  eq(valid({ ...full, via: { ...olten, kanteId: 'poi:1' } }).via.kanteId, 'poi:1');
  for (const via of [
    { ...olten, kanteId: 7 },
    { ...olten, stayS: -60 },
    { ...olten, stayS: 90.5 },
    { ...olten, stayS: 43260 },
    { ...olten, stayS: '600' },
    { ...olten, lngLat: [200, 95] },
    { ...olten, title: ' ' },
    null,
  ]) {
    eq(valid({ ...full, via }), null, JSON.stringify(via));
  }

  deepEq(sharedQuery(full, 10), { mode: 'dep', date: '2026-12-02', time: '23:49', at: Date.UTC(2026, 11, 2, 22, 49) });
  deepEq(sharedQuery({ ...full, mode: 'arr' }, 30), {
    mode: 'arr',
    date: '2026-12-03',
    time: '00:30',
    at: Date.UTC(2026, 11, 2, 23, 30),
  });
  const second = Date.UTC(2026, 9, 25, 1, 45);
  for (const mode of ['dep', 'arr']) {
    const q = sharedQuery({ ...full, mode, at: second / 1000 });
    deepEq([q.date, q.time], ['2026-10-25', '02:45']);
    eq(
      [fromSwiss(q.date, q.time, q.at), fromSwiss(q.date, q.time), fromSwiss(q.date, '02:50', q.at)],
      [second, second - 3600e3, Date.UTC(2026, 9, 25, 0, 50)],
    );
  }
  for (const bad of [
    null,
    kept({ ...record, mode: 0 }),
    kept({ ...record, to: { title: 'x', pos: { latE7: 950_000_000, lonE7: 2_000_000_000 } } }),
    kept({ ...record, to: undefined }),
  ])
    eq(sharedFromRecord(bad), null);

  assert(
    sameRides(rides, rides) &&
      sameRides(rides, ridesKey(rides)) &&
      !sameRides(rides.replace('|14|', '|13|'), rides) &&
      !sameRides(rides.replace('|14|', '|13|'), ridesKey(rides)) &&
      sameRides('', '') &&
      !sameRides(rides, '') &&
      /^[0-9a-z]{1,7}$/.test(ridesKey(rides)),
    'sameRides',
  );
  assert(
    makesRides('bus12|2026-12-02|1|9 ' + rides, rides) &&
      makesRides(rides + ' tram6|2026-12-02|2|5', rides) &&
      !makesRides(rides.split(' ')[0], rides) &&
      !makesRides(rides.split(' ').reverse().join(' '), rides) &&
      !makesRides('bus12|2026-12-02|1|9 ' + rides, ridesKey(rides)) &&
      makesRides('', '') &&
      !makesRides(rides, ''),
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
  deepEq(sharedQuery({ ...opened, mode: 'arr' }), {
    mode: 'arr',
    date: '2026-12-03',
    time: '00:00',
    at: Date.UTC(2026, 11, 2, 23, 0),
  });

  const walkOpened = readSharedJourney(new URL(sharedJourneyUrl(url.href, { ...full, mode: 'arr', rides: '' })).hash);
  eq([walkOpened.rides, walkOpened.mode], ['', 'arr']);
  const far = readSharedJourney(
    new URL(
      sharedJourneyUrl(url.href, {
        ...full,
        from: { ...full.from, subtitle: 'Train · 158.8 km' },
        to: { ...full.to, subtitle: 'Restaurant · 620 m · Spitalgasse 4, Bern' },
      }),
    ).hash,
  );
  eq([far.from.subtitle, far.to.subtitle], ['Train', 'Restaurant · Spitalgasse 4, Bern']);
  eq(opened.via, undefined);
  const viaUrl = sharedJourneyUrl(url.href, withVia),
    viaOpened = readSharedJourney(new URL(viaUrl).hash);
  assert(/\d$/.test(viaUrl) && new URL(viaUrl).hash.split('~').length === 16, 'via URL shape');
  deepEq(plain(viaOpened), plain({ ...trip, via: { ...olten, subtitle: undefined, lngLat: [7.907716, 47.351935] } }));
  eq(sharedJourneyUrl(url.href, viaOpened), viaUrl);
  const badStay = new URL(viaUrl).hash.split('~');
  badStay[13] = '-1';
  eq(readSharedJourney(badStay.join('~')), null);
  eq(readSharedJourney(new URL(viaUrl).hash.split('~').slice(0, 15).join('~')), null);
  const pinUrl = sharedJourneyUrl(url.href, { ...full, via: { ...pinVia, kanteId: 'poi:1' } });
  eq([new URL(pinUrl).hash.split('~').length, new URL(pinUrl).hash.split('~')[12]], [16, '']);
  deepEq(
    plain(readSharedJourney(new URL(pinUrl).hash).via),
    plain({ title: 'Dropped pin', lngLat: [7.5602, 46.4801], stayS: 3600 }),
  );

  const three = {
    ...olten,
    subtitle: undefined,
    lngLat: [7.907716, 47.351935],
    next: {
      ...pinVia,
      next: { ...olten, title: 'Luzern', subtitle: undefined, kanteId: 'st:lu', lngLat: [8.31, 47.05], stayS: 0 },
    },
  };
  const two = { ...three, next: pinVia },
    near = { ...full, from: { title: 'Luzern See', lngLat: [8.31, 47.05001], kanteId: 'st:see' } };
  for (const [j, n] of [
    [{ ...full, via: two }, 21],
    [{ ...full, via: three }, 26],
    [{ ...near, via: three }, 27],
  ] as const) {
    const u = sharedJourneyUrl(url.href, j),
      o = readSharedJourney(new URL(u).hash);
    eq([new URL(u).hash.split('~').length, o.from.kanteId], [n, n === 27 ? 'st:see' : undefined]);
    deepEq(plain(o.via), plain(j.via), 'every via, in order, with its stay');
    deepEq(plain(valid(j).via), plain(j.via));
  }
  const four = { ...olten, next: three };
  eq(
    [
      valid({ ...full, via: four }),
      readSharedJourney(new URL(sharedJourneyUrl(url.href, { ...full, via: four })).hash),
    ],
    [null, null],
  );
  for (const next of [{ ...pinVia, stayS: 41401 }, { ...pinVia, title: '' }, 5])
    eq(valid({ ...full, via: { ...olten, next } }), null, JSON.stringify(next));

  const matte = { title: 'Bern Matte', lngLat: [7.4512, 46.94643], kanteId: 'st:matte' };
  const muenster = { title: 'Bern Münsterplattform', lngLat: [7.45137, 46.94648], kanteId: 'st:muenster' };
  assert(!sameEnds(matte, muenster) && sameEnds({ ...matte, kanteId: undefined }, muenster), 'sameEnds by station id');
  for (const [j, n] of [
    [{ ...full, from: matte, via: { ...muenster, stayS: 600 } }, 17],
    [{ ...full, from: matte, to: muenster }, 12],
  ] as const) {
    const u = sharedJourneyUrl(url.href, j),
      f = new URL(u).hash.split('~'),
      o = readSharedJourney(new URL(u).hash);
    assert(
      f.length === n &&
        f[7] === 'st:matte' &&
        /\d$/.test(u) &&
        o.from.kanteId === 'st:matte' &&
        !sameEnds(o.via ?? o.to, o.from) &&
        sharedJourneyUrl(url.href, o) === u,
      `close stations ${n}`,
    );
  }
  eq(
    [
      new URL(sharedJourneyUrl(url.href, { ...full, from: matte })).hash.split('~').length,
      new URL(sharedJourneyUrl(url.href, { ...withVia, from: matte })).hash.split('~').length,
    ],
    [11, 16],
  );
  const L = 46.9465;
  const ab = sharedJourneyUrl(url.href, {
    ...full,
    from: { ...matte, lngLat: [7.4512, L + 0.00022449] },
    to: { ...muenster, lngLat: [7.4512, L - 0.00000049] },
  });
  const abOpen = readSharedJourney(new URL(ab).hash);
  assert(new URL(ab).hash.split('~').length === 12 && !sameEnds(abOpen.to, abOpen.from), 'rounded close stations');
  const twelve = new URL(sharedJourneyUrl(url.href, { ...full, from: matte, to: muenster })).hash.split('~');
  twelve[7] = 'poi:1';
  eq(readSharedJourney(twelve.join('~')), null);
  const before = url.hash.split('~');
  before[5] = 'Train+%C2%B7+1.2+km';
  eq(readSharedJourney(before.join('~')).to.subtitle, 'Train');

  for (const mark of ['%7E', '%7e']) {
    const named = sharedJourneyUrl(url.href, { ...full, to: { ...full.to, title: 'Thun' } }),
      hash = new URL(named).hash;
    deepEq(readSharedJourney(hash.replaceAll('~', mark)), readSharedJourney(hash), '"~" as ' + mark);
  }

  const you = { ...full, from: { ...full.from, title: 'Your location' } },
    swapped = { ...full, to: { ...full.to, title: 'Map centre' } };
  const stop = { title: 'Bern', lngLat: [7.44, 46.95], kanteId: 'st:1' };
  deepEq(namedForAll(you, stop, stop), { ...full, from: stop });
  eq(
    [namedForAll(you).from.title, namedForAll(swapped, undefined, stop).to.title, namedForAll(swapped).to.title],
    ['Shared start', 'Bern', 'Shared destination'],
  );
  deepEq(namedForAll(you).from.lngLat, full.from.lngLat);
  deepEq(namedForAll(full, stop, stop), full);

  deepEq(
    plain(
      readSharedJourney(
        '#journey=' + encodeURIComponent(JSON.stringify({ ...full, from: { ...full.from, photo: 'x.jpg' } })),
      ),
    ),
    full,
  );
  for (const hash of [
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
    sharedJourneyUrl('https://app.test/', { ...full, to: { title: 'Invalid pin', lngLat: [200, 95] } }).slice(
      'https://app.test/'.length,
    ),
  ])
    eq(readSharedJourney(hash), null, hash);
});

finish('shared_journey');
