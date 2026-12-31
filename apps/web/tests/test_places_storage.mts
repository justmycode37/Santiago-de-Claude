// Places, opening hours, search, shared-place, time outside, store, settings, history, saved-places/journeys, shortcuts & plan-origin tests.
import { create, fromBinary, toBinary, type DescMessage, type MessageInitShape } from '@bufbuild/protobuf';
import { mock } from 'node:test';
import * as PB from '../src/gen/kante/v1/engine_pb.js';
import { PlaceKind } from '../src/gen/kante/v1/engine_api.js';
import { Hills, Mode, Stairs, StopCover } from '../src/kante-api.ts';
import { openState, parseOpeningHours, publicHoliday, todayLine, weekLines } from '../src/opening-hours.ts';
import { swissWallDate, fromSwiss } from '../src/swiss-time.ts';
import { fmtDist } from '../src/util.ts';
import { publicPoint, publicRoute } from '../src/public-points.ts';
import { incomingLink, sharedIn, sharedPlace, withoutShare } from '../src/shared-journey.ts';
import { outside } from '../src/outside.ts';
import {
  changedElsewhere,
  defineKey,
  flagKey,
  jsonKey,
  resetKeys,
  storedList,
  textKey,
  useBackend,
  type Backend,
} from '../src/store.ts';
import { DEFAULTS, resolveSettings, settingsCopy, settingsReset } from '../src/settings-store.ts';
import { STARTUP } from '../src/startup-policy.ts';
import * as H from '../src/search-history.ts';
import type { HistoryItem, HistoryPlace } from '../src/search-history.ts';
import * as S from '../src/saved-places.ts';
import { FEl } from './test_translate_sweep.mts';
import {
  SRC_URL,
  assert,
  deepEq,
  defer,
  settle,
  eq,
  finish,
  group,
  loadMod,
  memStorage,
  near,
  nothing,
  test,
  testAsync,
  withGlobals,
  withMocks,
  withRules,
} from './test-util.mts';

const boom = (m: string) => () => {
  throw new Error(m);
};
const throwingStorage: Backend = {
  getItem: boom('SecurityError'),
  setItem: boom('QuotaExceeded'),
  removeItem: boom('SecurityError'),
};

withRules();
await (await import('../src/rules.ts')).loadRules();
test('stored choices and effective constraints round-trip across all switches and walking paces', () => {
  for (let mask = 0; mask < 128; mask++) {
    const bit = (n: number) => Boolean(mask & (1 << n));
    for (const walkKmh of [...STARTUP.paces, 5.2]) {
      const prefs = {
        ...DEFAULTS,
        walkKmh,
        stepFree: bit(0),
        wheelchair: bit(1),
        fewerStairs: bit(2),
        noEscalators: bit(3),
        avoidHills: bit(4),
        ignoreHills: bit(5),
        flatterChanges: bit(6),
        extraChangeMin: bit(0) ? 4 : 16,
        maxWalkMin: bit(1) ? 30 : 70,
        modes: bit(3) ? (['bus', 'train', 'bus'] as typeof DEFAULTS.modes) : null,
      };
      const resolved = resolveSettings(prefs);
      deepEq(resolveSettings(resolved.saved), resolved, JSON.stringify(prefs));
      eq(resolved.saved.stepFree, prefs.stepFree);
      eq(resolved.effective.stepFree, prefs.stepFree || prefs.wheelchair);
    }
  }
});
test('Rust resolves raw accessibility switches and expands mode selections in plan order', () => {
  const saved = { ...DEFAULTS, wheelchair: true, ignoreHills: true, walkKmh: 5.2, extraChangeMin: 16, maxWalkMin: 70 };
  const plan = resolveSettings({ ...saved, modes: ['bus', 'train', 'bus'] })!;
  deepEq(plan.saved.modes, ['train', 'bus']);
  eq(STARTUP.paces[plan.paceIndex], plan.saved.walkKmh);
  assert(!saved.noEscalators && !saved.stepFree && !saved.fewerStairs && saved.flatterChanges);
  assert(
    plan.effective.noEscalators &&
      plan.effective.stepFree &&
      plan.effective.fewerStairs &&
      !plan.effective.flatterChanges,
  );
  deepEq(plan.options.modes, [Mode.RAIL, Mode.RACK, Mode.BUS, Mode.ON_DEMAND, Mode.OTHER]);
  deepEq(resolveSettings({ ...DEFAULTS, modes: ['cableway', 'ship', 'tram'] })!.options.modes, [
    Mode.TRAM,
    Mode.METRO,
    Mode.BOAT,
    Mode.CABLEWAY,
    Mode.FUNICULAR,
    Mode.LIFT,
  ]);
  deepEq([plan.options.stairs, plan.options.escalators, plan.options.hills], [Stairs.NEVER, false, Hills.IGNORE]);
  const avoid = resolveSettings({ ...DEFAULTS, fewerStairs: true, avoidHills: true })!.options;
  deepEq([avoid.stairs, avoid.hills], [Stairs.AVOID, Hills.AVOID]);
  const normal = resolveSettings(DEFAULTS)!.options;
  deepEq([normal.stairs, normal.hills, normal.escalators], [Stairs.OK, Hills.NORMAL, true]);
  deepEq(
    [plan.saved.walkKmh, plan.options.walkSpeed, plan.options.transferMarginS, plan.options.maxWalkMin],
    [5.5, 1.528, 60, 20],
  );
});
test('live overlay defaults follow Rust and never override an existing switch or grant tracking', () => {
  const db = memStorage();
  useBackend(db);
  try {
    assert(settingsCopy().get().liveVehicles);
    for (const choice of [true, false, 'true', null]) {
      const saved = JSON.stringify({ liveVehicles: choice });
      db.setItem('app-settings', saved);
      const prefs = settingsCopy().get();
      eq(prefs.liveVehicles, choice === true);
      assert(!prefs.autoSpeed && !prefs.fareTracking);
      eq(db.getItem('app-settings'), saved);
    }
  } finally {
    useBackend(undefined);
  }
});
test('failed reads cannot grant consent or replace an opt-out during an unrelated edit', () => {
  const db = memStorage(),
    raw = JSON.stringify({ searchHistory: false, liveVehicles: false, wheelchair: true });
  db.setItem('app-settings', raw);
  useBackend(db);
  try {
    const loaded = settingsCopy();
    useBackend({ ...throwingStorage, setItem: db.setItem.bind(db) });
    const fresh = settingsCopy();
    for (const copy of [loaded, fresh]) {
      eq(copy.pull(), null);
      copy.set({ women: true });
      assert(!copy.get().searchHistory && !copy.get().liveVehicles);
      eq(db.getItem('app-settings'), raw);
    }
    useBackend(db);
    fresh.pull();
    assert(fresh.get().women && fresh.get().wheelchair && !fresh.get().searchHistory);
  } finally {
    useBackend(undefined);
  }
});
test('settings reset keeps opt-outs and drops tracking, filters and display overrides', () => {
  const db = memStorage();
  useBackend(db);
  try {
    db.setItem(
      'app-settings',
      JSON.stringify({
        searchHistory: 'false',
        fareTracking: 'true',
        newcomer: true,
        women: true,
        mapHidden: ['water', 'gone', 'water'],
      }),
    );
    const copy = settingsCopy();
    assert(!copy.get().fareTracking && !copy.get().searchHistory);
    deepEq(copy.get().mapHidden, ['water']);
    deepEq(copy.resolved().eventTags, ['newcomers', 'language', 'women']);
    copy.set({ fareTracking: true, liveVehicles: false });
    copy.set(settingsReset(copy.get()));
    deepEq(settingsCopy().get(), { ...DEFAULTS, searchHistory: false });
    copy.set({ searchHistory: true });
    assert(settingsCopy().get().searchHistory);
  } finally {
    useBackend(undefined);
  }
});

group('Opening hours & place search');
test('opening hours, Swiss holidays, DST gap, weekLines & todayLine', () => {
  const at = (iso: string) => new Date(iso + 'Z'),
    zone = Intl.DateTimeFormat().resolvedOptions().timeZone;
  process.env.TZ = 'America/New_York';
  try {
    eq(openState('Mo-Su 03:00-23:00', swissWallDate(fromSwiss('2027-03-14', '02:30')))?.text, 'Closed · Opens 03:00');
  } finally {
    process.env.TZ = zone;
  }
  const shop = 'Mo-Fr 08:00-18:30; Sa 09:00-16:00; Su off',
    hol = 'Mo-Fr 08:00-18:00; Sa 09:00-16:00; Su,PH off';
  const bar = 'Mo-Th 17:00-01:30; Fr-Sa 17:00-02:30; Su off; PH off',
    lift = 'Mo-Sa 06:00-20:30, Su,PH 07:00-20:30';
  const club = 'Mo-Sa 17:00-02:00; Su,PH off',
    eve = 'Mo-Fr 08:00-18:30; Sa,PH -1 day 07:30-17:00; Su,PH off';
  const late = 'Mo-Su 17:00-01:30',
    H = 'Public holiday · hours may differ';
  const O = 'Open · Closes ',
    C = 'Closed · Opens ',
    W = '2026-11-25T',
    X = '2026-12-25T';
  for (const [spec, iso, want] of [
    [shop, W + '10:00', O + '18:30'],
    [shop, W + '19:00', C + 'tomorrow 08:00'],
    [shop, '2026-11-28T17:00', C + 'Mon 08:00'],
    [shop, W + '07:00', C + '08:00'],
    ['24/7', W + '03:00', 'Open 24 hours'],
    ['Mo-Su 00:00-24:00', W + '03:00', 'Open 24 hours'],
    ['Fr-Sa 18:00-02:00', '2026-11-28T01:00', O + '02:00'],
    ['Mo-Fr 11:30-14:00,18:00-22:00', W + '15:00', C + '18:00'],
    [hol, W + '10:00', O + '18:00'],
    [hol, X + '10:00', 'Closed'],
    [hol, '2026-12-24T19:00', 'Closed'],
    [hol, '2026-04-03T10:00', null],
    ['Mo-Su,PH 08:00-20:00', '2026-04-03T10:00', O + '20:00'],
    ['Mo-Sa 18:00-02:00; PH off', '2026-04-04T01:00', null],
    ['Mo-Sa 18:00-02:00; PH off', '2026-04-04T03:00', C + '18:00'],
    ['Su,PH 10:00-17:00', '2026-08-01T11:00', O + '17:00'],
    ['Mo-Fr 07:30-19:00, Th 07:30-21:00, Sa 07:30-17:00', '2026-11-26T10:00', O + '21:00'],
    ['Mo-Fr 08:00-21:00; Su,PH 10:00-20:00; Sa 08:00-20:00', '2026-08-01T09:00', null],
    ['Sa 08:00-20:00; Su,PH 10:00-20:00', '2026-08-01T09:00', C + '10:00'],
    ['Mo-Sa 00:00-24:00; Su,PH 10:00-24:00', '2027-01-01T23:00', 'Open'],
    ['Fr 10:00-16:00; PH off', '2026-12-24T17:00', 'Closed'],
    ['Tu-Su 10:00-17:00; PH off', '2026-04-05T11:00', null],
    [bar, X + '00:15', null],
    [bar, '2026-12-24T23:45', 'Open'],
    [bar, X + '03:00', 'Closed'],
    [bar, '2026-11-26T00:15', O + '01:30'],
    [lift, X + '06:30', null],
    [lift, '2026-11-27T06:30', O + '20:30'],
    ['Mo-Fr 09:00-12:00; 13:00-16:00; Sa-Su off; PH off', '2026-11-23T10:00', null],
    ['Sa 16:00-03:00, Su 01:00-04:00', '2026-11-28T23:00', O + '04:00'],
    ['Sa 16:00-03:00, Su 01:00-04:00', '2026-11-29T00:30', O + '04:00'],
    [club, '2026-11-28T23:00', O + '02:00'],
    [club, '2026-11-29T00:30', O + '02:00'],
    ['Sa 18:00-05:00; Su 01:00-03:00', '2026-11-29T01:30', O + '05:00'],
    ['Mo-Th 18:00-03:00; Fr 08:00-18:00; PH 00:00-02:00', X + '01:00', 'Open'],
    ['Mo-Su 00:00-24:00; PH off', '2026-12-21T10:00', O + 'Fri 00:00'],
    ['Mo-Fr 17:00-07:00; Sa-Su, PH 00:00-24:00', '2026-11-28T10:00', O + 'Mon 00:00'],
    ['PH 10:00-16:00; Mo-Fr 08:00-18:00; PH off', X + '10:00', C + 'Mon 08:00'],
    [', Mo-Fr 08:00-18:00', W + '10:00', null],
    ['Fr 24:00-05:00', '2026-11-26T10:00', null],
    ['Sa 09:00-16:00', '2026-11-28T17:00', C + 'Sat 09:00'],
    ['PH +2 days 08:00-17:00', W + '10:00', null],
    ['Mo-Fr 16:00+', W + '10:00', null],
    ['Mo-Fr 08:00-12:99', W + '10:00', null],
    ['Su[1] 10:00-16:00', W + '10:00', null],
    [eve, '2026-12-24T10:00', O + '17:00'],
    [eve, '2026-12-23T10:00', O + '18:30'],
    [shop, X + '10:00', H],
    [shop, X + '03:00', H],
    [shop, '2026-12-24T10:00', O + '18:30'],
    [shop, '2026-12-24T19:00', 'Closed'],
    [shop, '2026-12-26T10:00', O + '16:00'],
    ['24/7', X + '10:00', 'Open 24 hours'],
    [late, '2026-12-24T23:45', 'Open'],
    [late, X + '00:15', H],
    [late, '2026-12-26T00:15', null],
    [late, '2026-12-26T03:00', C + '17:00'],
    ['Mo-Fr 08:00 - 17:00', W + '10:00', O + '17:00'],
    ['Mo - Fr 08:00-16:00', W + '10:00', O + '16:00'],
    ['Mo – Fr 08:00–12:00, 13:30 – 18:00; PH off', W + '14:00', O + '18:00'],
    [eve.replaceAll('0-', '0 - '), '2026-12-24T10:00', O + '17:00'],
    ['PH 10:00 - 16:00; Mo-Fr 08:00 -18:00', '2026-11-26T10:00', O + '18:00'],
    [eve, '2026-07-31T18:00', C + 'Mon 08:00'],
    [eve, '2026-04-02T10:00', null],
    ['sunrise-sunset', W + '10:00', null],
  ] as [string, string, string | null][])
    eq(openState(spec, at(iso))?.text ?? null, want, `${spec} @ ${iso}`);
  eq(openState(shop, at(X + '10:00'))?.open, null, 'a holiday without a rule is neither open nor closed');
  for (const [d, want] of [
    ['2026-04-05', 'some'],
    ['2026-04-06', 'some'],
    ['2027-05-06', 'all'],
    ['2026-09-10', 'some'],
    ['2026-09-21', 'some'],
    ['2026-09-20', 'some'],
    ['2026-09-14', ''],
    ['2026-05-25', 'some'],
    ['2026-06-04', 'some'],
    ['2026-05-24', 'some'],
    ['2026-04-02', ''],
    ['2026-04-09', 'some'],
    ['2027-04-01', 'some'],
    ['2027-04-08', ''],
  ] as const)
    eq(publicHoliday(at(d + 'T12:00')), want, d);
  const holW = weekLines(hol),
    shopW = weekLines(shop),
    eveW = weekLines(eve),
    rules = weekLines('Mo-Fr 11:00-14:00, Sa 17:00-00:30, Mo-Fr 17:00-23:00; Su off');
  assert(
    openState(hol, at('2026-05-14T10:00'))?.open === false &&
      parseOpeningHours('') === null &&
      holW.length === 8 &&
      holW[7] === 'Public holidays: Closed' &&
      shopW.length === 7 &&
      weekLines('Mo-Fr 07:30-19:00, Th 07:30-21:00, Sa 07:30-17:00')[3] === 'Thursday: 07:30–21:00' &&
      rules[0] === 'Monday: 11:00–14:00, 17:00–23:00' &&
      rules[5] === 'Saturday: 17:00–00:30' &&
      weekLines('Tu-Fr 11:30-14:00, 18:00-23:00; Sa, Su 18:00-23:00')[6] === 'Sunday: 18:00–23:00' &&
      eveW.length === 9 &&
      eveW[5] === 'Saturday: 07:30–17:00' &&
      eveW[7] === 'Public holidays: Closed' &&
      eveW[8] === 'Day before a public holiday: 07:30–17:00' &&
      shopW[0] === 'Monday: 08:00–18:30' &&
      shopW[6] === 'Sunday: Closed' &&
      todayLine(holW, at(X + '10:00')) === 7 &&
      todayLine(holW, at(W + '10:00')) === 2 &&
      todayLine(shopW, at(X + '10:00')) === -1 &&
      todayLine(weekLines('24/7'), at(X + '10:00')) === 4 &&
      todayLine(holW, at('2026-04-03T10:00')) === -1 &&
      todayLine(weekLines('Mo-Su,PH 08:00-20:00'), at('2026-04-03T10:00')) === 4 &&
      todayLine(eveW, at('2026-12-24T10:00')) === 8 &&
      todayLine(eveW, at(X + '10:00')) === 7 &&
      todayLine(eveW, at('2026-04-02T10:00')) === -1 &&
      todayLine(eveW, at('2026-12-23T10:00')) === 2,
    'weekLines & todayLine',
  );
});

await testAsync('PlaceSearch: local search, legacy cards, open-now and distance', async () => {
  let calls: { url: string; method: string }[] = [],
    engineDown = false;
  let bijouPic: object = { image: 'https://commons.wikimedia.org/b.jpg' };
  const searches: PB.SearchRequest[] = [],
    ll7 = (lng: number, lat: number) =>
      create(PB.CoordSchema, { lonE7: Math.round(lng * 1e7), latE7: Math.round(lat * 1e7) });
  const pharmacy = (id: number, name: string, lng: number, extra: MessageInitShape<typeof PB.PlaceSchema> = {}) =>
    create(PB.PlaceSchema, {
      id: `poi:${id}`,
      kind: PlaceKind.POI,
      name,
      detail: 'Pharmacy · Marktgasse 2, Bern',
      pos: ll7(lng, 46.948),
      icon: 'pharmacy',
      category: 'Pharmacy',
      tag: 'amenity:pharmacy',
      prominence: 30,
      ...extra,
    });
  const byTag = [
    pharmacy(4, 'Pharmacy', 7.4484, { prominence: 2 }),
    pharmacy(8, 'Apotheke Bubenberg', 7.4494, {
      prominence: 54,
      info: {
        openingHours: '24/7',
        website: 'bubenberg.ch',
        image: 'https://commons.wikimedia.org/x.jpg',
        phone: '+41 31 000 00 00',
        wheelchair: 'yes',
        wikidata: 'Q1',
      },
    }),
    pharmacy(12, 'Pharmacy (Amavita)', 7.4479, { prominence: 5 }),
    pharmacy(16, 'Apotheke Weit', 7.4534),
  ];
  const frame = (f: number, b: Uint8Array) =>
    Buffer.concat([
      Buffer.from([f, b.length >>> 24, (b.length >>> 16) & 255, (b.length >>> 8) & 255, b.length & 255]),
      b,
    ]);
  const engineAnswer = (method: string, body: Uint8Array): [DescMessage, object] | null => {
    const msg = body.subarray(5);
    if (method === 'GetMeta') return [PB.MetaSchema, create(PB.MetaSchema)];
    if (method === 'Search') {
      const q = fromBinary(PB.SearchRequestSchema, msg);
      searches.push(q);
      return [
        PB.SearchResponseSchema,
        create(PB.SearchResponseSchema, {
          results: q.tags.length
            ? byTag
            : [
                create(PB.PlaceSchema, { id: 'st:1', kind: PlaceKind.STATION, name: 'Bern', pos: ll7(7.439, 46.949) }),
                pharmacy(20, 'Apotheke Zytglogge', 7.447, {
                  detail: 'Pharmacy · Kramgasse 1, Bern',
                  info: { cuisine: '' },
                }),
                ...(/bijou/i.test(q.q)
                  ? [
                      pharmacy(50, 'Café Bijou', 7.447, {
                        detail: 'Café · Kramgasse 9, Bern',
                        category: 'Café',
                        tag: 'amenity:cafe',
                        info: {
                          openingHours: 'Mo-Su 08:00-20:00',
                          phone: '+41 31 222 22 22',
                          website: 'bijou.ch',
                          ...bijouPic,
                        },
                      }),
                    ]
                  : []),
              ],
        }),
      ];
    }
    if (method !== 'Reverse') return null;
    const pos = fromBinary(PB.ReverseRequestSchema, msg).pos!,
      rev: Record<number, MessageInitShape<typeof PB.PlaceSchema>> = {
        91750000: { id: 'coord:2', kind: PlaceKind.COORD, name: 'Pinned location', pos },
        74400000: { id: 'coord:3', kind: PlaceKind.COORD, name: 'Studio 2.1', distM: 5, tag: 'amenity:studio', pos },
        74474000: { id: 'coord:1', kind: PlaceKind.COORD, name: 'Kramgasse 12.1', distM: 20, pos },
      };
    return [
      PB.PlaceSchema,
      create(
        PB.PlaceSchema,
        rev[pos.lonE7] ?? { id: 'poi:9', kind: PlaceKind.POI, name: 'Bärenpark', distM: 120, pos },
      ),
    ];
  };
  const fakeFetch = async (input: string, init: RequestInit = {}) => {
    const url = String(input),
      rpc = /\/kante\.v1\.Engine\/(\w+)$/.exec(url);
    calls.push({ url, method: init.method || 'GET' });
    if (rpc) {
      const headers = { 'content-type': 'application/grpc-web+proto' },
        a = engineDown ? null : engineAnswer(rpc[1], new Uint8Array(init.body as ArrayBuffer));
      return !a
        ? new Response(null, { status: 200, headers: { ...headers, 'grpc-status': '14', 'grpc-message': 'down' } })
        : new Response(
            new Uint8Array([
              ...frame(0, toBinary(a[0], a[1] as never)),
              ...frame(0x80, new TextEncoder().encode('grpc-status: 0\r\n')),
            ]),
            { status: 200, headers },
          );
    }
    throw Error('Unexpected request ' + url);
  };
  await withGlobals(
    { window: globalThis, location: { search: '' }, localStorage: memStorage(), fetch: fakeFetch },
    async () => {
      const center: LngLat = [7.4474, 46.948],
        origin: LngLat = [7.44, 46.95];
      const [{ PlaceSearch, splitOpenNow, openFirst, nearestPool, firstValue, telHref }, { KANTE }] = await Promise.all(
        [loadMod('places.ts', SRC_URL), loadMod('engine.ts', SRC_URL)],
      );
      await KANTE.ready();
      const engineCalls = () => calls.filter((c) => c.url.includes('/kante.v1.Engine/') && !c.url.endsWith('/GetMeta'));
      const run = (fn: () => Promise<any>) => ((calls = []), (searches.length = 0), fn());
      const srch = (q: string, o: Record<string, unknown> = {}) =>
        run(() => PlaceSearch.search(q, { center, origin: center, publicMap: true, ...o }));
      const det = (o: Record<string, unknown>) => PlaceSearch.details(o),
        rev = (ll: LngLat) => PlaceSearch.reverse(ll);
      // A miss must not disclose the category, search text or viewport to another service.
      const original = KANTE.search;
      KANTE.search = async (req: MessageInitShape<typeof PB.SearchRequestSchema>) => {
        if (engineDown) throw Error('local session unavailable');
        return engineAnswer(
          'Search',
          frame(0, toBinary(PB.SearchRequestSchema, create(PB.SearchRequestSchema, req))),
        )![1];
      };
      engineDown = true;
      for (const q of ['apotheke', 'Zytglogge']) {
        await srch(q, { origin }).then(
          () => assert(false, 'expected local miss'),
          () => {},
        );
        deepEq(calls, []);
      }
      const a3 = await PlaceSearch.search('pharmacy open now', { center, origin });
      assert(
        a3.openNow && a3.category === 'Pharmacies' && PlaceSearch.attribution === 'Places © OpenStreetMap contributors',
      );
      const osm = await run(() =>
        det({
          title: 'Apotheke Zytglogge',
          id: 'osm:N1',
          lngLat: [7.447, 46.948],
          info: { openingHours: 'Mo-Su,PH 08:00-20:00', phone: '+41 31 311 11 11', wheelchair: 'yes' },
        }),
      );
      const row = await det({ title: 'Bar', info: { openingHours: 'Mo-Su 17:00-sunset', website: 'bar.ch' } });
      const pic = await det({ title: 'Kiosk', info: {}, photo: 'https://example.org/logo.png', photoIsLogo: true });
      const osmOk =
        !calls.length &&
        osm.phone === '+41 31 311 11 11' &&
        osm.weekHours[0] === 'Monday: 08:00–20:00' &&
        osm.wheelchair === 'Wheelchair accessible' &&
        osm.open &&
        !row.weekHours.length &&
        row.hoursText === 'Mo-Su 17:00-sunset' &&
        row.open === null &&
        row.website === 'https://bar.ch' &&
        pic.photos.length === 1 &&
        pic.photos[0].url === 'https://example.org/logo.png' &&
        pic.photos[0].logo;
      deepEq(
        [
          '+41 21 803 24 41;+41 78 632 13 89',
          ' https://a.ch ; https://b.ch',
          'a.ch',
          ';+41 31 000 00 00',
          '',
          null,
          undefined,
        ].map(firstValue),
        ['+41 21 803 24 41', 'https://a.ch', 'a.ch', '', '', '', ''],
      );
      deepEq(
        ['+41 21 803 24 41;+41 78 632 13 89', '+41 (0)31 311 11 11', '', null, 'n/a', '+'].map((p) => telHref(p)),
        ['tel:+41218032441', 'tel:+410313111111', '', '', '', ''],
      );
      const contacts = async (o: Record<string, unknown>) => (({ phone, website }) => [phone, website])(await det(o));
      const first = ['+41 21 803 24 41', 'https://a.ch'];
      deepEq(
        [
          await contacts({ title: 'Café', id: 'osm:N2', lngLat: [7.447, 46.948] }),
          await contacts({ title: 'Café', info: { phone: '+41 21 803 24 41;+41 78 632 13 89', website: 'a.ch;b.ch' } }),
        ],
        [['', ''], first],
      );
      const legacy = await det({ title: 'Café', id: 'osm:N2', lngLat: [7.447, 46.948] });
      deepEq([legacy.phone, legacy.website, legacy.photos, calls], ['', '', [], []]);
      const preEng = osmOk && !calls.length && (await run(() => rev(center))) === null && !calls.length;
      engineDown = false;
      await KANTE.ready(true);
      // Still try the engine for a category when only the local release is available.
      const wasTimetableOnly = KANTE.timetableOnly;
      KANTE.timetableOnly = () => true;
      const a = await srch('apotheke').finally(() => {
          KANTE.timetableOnly = wasTimetableOnly;
        }),
        q = searches[0],
        best = a.results.find((r: { title: string }) => r.title === 'Apotheke Bubenberg');
      const eng1 =
        !calls.length &&
        JSON.stringify(q?.tags) === '["amenity:pharmacy","shop:chemist"]' &&
        q.radiusM === 1500 &&
        q.limit === 40 &&
        q.named === 40 &&
        q.q === '' &&
        !q.within &&
        a.category === 'Pharmacies' &&
        best?.id === 'poi:8' &&
        best.kind === 'health' &&
        best.address === 'Marktgasse 2, Bern' &&
        best.category === 'Pharmacy' &&
        best.hours === '24/7' &&
        best.website === 'https://bubenberg.ch' &&
        best.photo === 'https://commons.wikimedia.org/x.jpg' &&
        best.phone === '+41 31 000 00 00' &&
        best.wheelchair === 'yes' &&
        best.score === 5.4 &&
        best.details === true &&
        best.openNow === true &&
        JSON.stringify(a.results.map((r: { id: string }) => r.id)) === '["poi:8","poi:12","poi:4","poi:16"]' &&
        a.results[1].unnamed &&
        a.results[2].unnamed &&
        !a.results[0].unnamed &&
        searches.length === 2 &&
        searches[1].radiusM === 6000 &&
        searches[1].tags.length === 2;
      byTag.push(...[30, 31, 32].map((i) => pharmacy(i, `Apotheke ${i}`, 7.45)));
      const n1 = (await srch('pharmacy', { center: [7.46, 46.95] }), searches.length);
      byTag.push(pharmacy(33, 'Apotheke 33', 7.45));
      const n2 = (await srch('pharmacy', { center: [7.48, 46.95] }), searches.length);
      await srch('apotheke', { center: [7.46, 46.95] });
      eq([n1, n2, engineCalls().length], [2, 1, 0]);
      await srch('apotheke', { bbox: [7.44, 46.94, 7.46, 46.96] });
      const bboxOk =
        searches.length === 1 &&
        !!searches[0].within &&
        searches[0].radiusM == null &&
        Math.abs(searches[0].within!.southWest!.lonE7 - 74400000) < 2;
      const byName = await srch('Zytglogge'),
        qn = searches[0];
      assert(!qn.near && !qn.within);
      const card = await run(() =>
        det({
          title: 'Migros',
          id: 'poi:30',
          info: { wikidata: 'Q2', brandWikidata: 'Q3', logo: 'https://commons.wikimedia.org/logo.svg' },
        }),
      );
      assert((await run(() => rev(center))) === null && !calls.length, 'no worker sends no Reverse');
      const reverse = KANTE.reverse;
      KANTE.reverse = async (pos: PB.Coord) =>
        engineAnswer(
          'Reverse',
          frame(0, toBinary(PB.ReverseRequestSchema, create(PB.ReverseRequestSchema, { pos }))),
        )![1];
      const eng2 =
        bboxOk &&
        qn?.q === 'Zytglogge' &&
        qn.limit === 30 &&
        !qn.tags.length &&
        byName.category === null &&
        byName.results.length === 1 &&
        byName.results[0].id === 'poi:20' &&
        !calls.length &&
        card.photos.length === 1 &&
        card.photos[0].logo &&
        card.photos[0].url.endsWith('logo.svg') &&
        (await run(() => rev(center)))?.title === 'Kramgasse 12' &&
        (await rev([7.45, 46.95]))?.title === 'Near Bärenpark' &&
        !calls.length &&
        (await run(() => rev([9.175, 47.66]))) === null &&
        !calls.length &&
        (await rev([7.44, 46.95]))?.title === 'Studio 2.1';
      KANTE.reverse = reverse;
      const card2 = await det({
        title: 'Coop',
        id: 'poi:31',
        info: { wikidata: 'Q9', logo: 'https://commons.wikimedia.org/coop.svg' },
      });
      const card3 = await det({ title: 'Brunnen', id: 'poi:32', info: { wikidata: 'Q10', brandWikidata: 'Q11' } });
      const poolInput = [
        ...Array.from({ length: 4 }, (_, i) => ({
          id: `u${i}`,
          lngLat: [7.4474 + 0.0001 * i, 46.948] as LngLat,
          unnamed: true,
        })),
        { id: 'n1', lngLat: [7.4527, 46.948] as LngLat },
        { id: 'n2', lngLat: [7.4554, 46.948] as LngLat },
      ];
      assert(
        preEng &&
          eng1 &&
          eng2 &&
          !calls.length &&
          card2.photos[0]?.logo &&
          !card3.photos.length &&
          (engineDown = true) &&
          JSON.stringify(nearestPool(poolInput, center, 3).map((r: { id: string }) => r.id)) ===
            '["u0","u1","u2","n1","n2"]' &&
          PlaceSearch.matchCategory('polizeiposten') === 'Police' &&
          PlaceSearch.matchCategory('gendarmerie') === 'Police' &&
          (await srch('apotheke', { center: [7.4, 46.9] }).catch(() => null)) === null &&
          !calls.length,
        'PlaceSearch suite',
      );
      engineDown = false;
      await KANTE.ready(true);
      const cards: string[] = [];
      await run(() =>
        PlaceSearch.showDetails({ title: 'Private', lngLat: center, kanteId: 'poi:50' }, (d: { phone: string }) =>
          cards.push(d.phone),
        ),
      );
      deepEq([cards, calls], [[''], []]);
      KANTE.search = original;
      const local = await srch('apotheke', { publicMap: false });
      deepEq([local.category, local.results, calls], ['Pharmacies', [], []]);
      deepEq(
        [
          splitOpenNow('Apotheke jetzt geöffnet'),
          splitOpenNow('pharmacie ouvert'),
          splitOpenNow('Open Air Kino'),
          openFirst([
            { openNow: false, n: 1 },
            { openNow: null, n: 2 },
            { openNow: true, n: 3 },
          ]).map((r: { n: number }) => r.n),
        ],
        [
          ['apotheke', true],
          ['pharmacie', true],
          ['Open Air Kino', false],
          [3, 2],
        ],
      );
      eq(
        [
          [3, 994, 995, 999, 999.9, 1000, 1049, 1051].map(fmtDist).join(', '),
          [945, 949, 950, 951, 1049, 1051, 9949, 9950, 12400].map(PlaceSearch.formatDistance).join(', '),
        ],
        [
          '10 m, 990 m, 1.0 km, 1.0 km, 1.0 km, 1.0 km, 1.0 km, 1.1 km',
          '950 m, 950 m, 1.0 km, 1.0 km, 1.0 km, 1.1 km, 9.9 km, 10 km, 12 km',
        ],
      );
    },
  );
});

await testAsync('a place tapped on the map: its hours in words, raw only when they cannot be read', async () => {
  const hours = ['Mo-Fr 08:00-12:00,13:30-18:00; PH off', 'sunrise-sunset <b>', '24/7'],
    shown: FEl[] = [];
  const popupFake = {
    remove: nothing,
    isOpen: () => false,
    setLngLat: () => popupFake,
    setDOMContent: (el: FEl) => (shown.push(el), popupFake),
    addTo: nothing,
  };
  const { tileFile }: typeof import('../src/places.ts') = await loadMod('places.ts', SRC_URL);
  const cats = [['health', 'cross', 2, 'Pharmacy']],
    rows = hours.map((h, i): MapPlaceRow => [7.44, 46.948, 0, `P${i}`, { h }]);
  const files: Record<string, object> = {
    'index.json': { generated: '', version: 'v', sources: ['OSM'], cats, tiles: [['t', 7, 46, 8, 47, 3]] },
    't.c.json': tileFile('v', rows),
  };
  let manual = false;
  const destinations: LngLat[] = [];
  const fetched: string[] = [];
  const taps = {} as { place(hit: { id: string }): void };
  await withMocks(
    [
      ['map.ts', { map: {} }],
      ['transit.ts', { transitTaps: taps }],
      ['search-map.ts', { publicMap: () => manual }],
      ['trip-ends.ts', { showDestinationJourney: (p: { lngLat: LngLat }) => destinations.push(p.lngLat) }],
      ['platforms.ts', { platformPopup: popupFake }],
      ['toast.ts', { showToast: nothing, reloadAction: nothing }, SRC_URL],
    ],
    () =>
      withGlobals(
        {
          document: { createElement: (tag: string) => new FEl(tag) },
          fetch: async (url: string) => {
            fetched.push(url);
            return { ok: true, status: 200, json: async () => files[url.replace('map-places/', '')] };
          },
        },
        async () => {
          const mod = await loadMod('app/map-places.ts', SRC_URL);
          const request = () => mod.loadBox([7.4, 46.9, 7.5, 47]);
          eq(await request(), []);
          eq(fetched, []);
          manual = true;
          eq(await request(), ['t']);
          manual = false;
          eq(await request(), ['t']);
          eq(fetched, ['map-places/index.json', 'map-places/t.c.json']);
          hours.forEach((_, i) => taps.place({ id: String(i) }));
          shown[0].querySelector('.pl-go')!.click();
          assert(publicRoute(publicPoint([8, 47]), destinations[0]), 'the directory POI is public');
          assert(!publicRoute([8, 47], destinations[0]), 'the same destination cannot make a GPS origin public');
        },
      ),
  );
  const [week, raw, always] = shown.map((el) => el.querySelector('.pl-rows')!),
    lines = week.querySelectorAll('.pl-hours li').map((li) => li.textContent);
  deepEq(
    [lines.length, lines[0], lines[7], week.querySelectorAll('.today').length <= 1, week.textContent.includes('Mo-Fr')],
    [8, 'Monday: 08:00–12:00, 13:30–18:00', 'Public holidays: Closed', true, false],
  );
  deepEq(
    [raw.textContent, raw.querySelectorAll('b').length, always.textContent],
    ['Opening hourssunrise-sunset <b>', 0, 'OpenDay and night'],
  );
});

await testAsync('late rules redraw the current search only, without requesting private tiles', async () => {
  const { loadRules } = await import('../src/rules.ts');
  const ask = await loadRules();
  let ready = defer<typeof ask>(),
    available = false;
  const release = async () => {
    available = true;
    ready.res(ask);
    await settle();
  };
  const ll = [7.44, 46.95],
    center = { toArray: () => ll },
    input = { value: 'caf' };
  const events: Record<string, (e: object) => void> = {};
  const map = {
    getCenter: () => center,
    getBounds: () => ({
      contains: () => true,
      getNorthEast: () => center,
      getWest: () => 7.3,
      getEast: () => 7.6,
      getSouth: () => 46.8,
      getNorth: () => 47,
    }),
    on: (name: string, handler: (e: object) => void) => {
      events[name] = handler;
    },
  };
  const pan = (trusted: boolean) => {
    const e = { originalEvent: { isTrusted: trusted } };
    events.movestart(e);
    events.dragstart(e);
    ll[0] += 0.01;
    events.moveend(e);
  };
  const journey = { via: null as object | null };
  const state = {
    field: 'to',
    reqId: 0,
    tripStart: { lngLat: ll } as object | null,
    results: [] as { origin: string }[],
  };
  const frames: string[][] = [],
    downloads: unknown[] = [];
  const load = async (...args: unknown[]) => !!downloads.push(args);
  const PLACES = {
    cats: [
      ['food', 'food', 0, 'Café'],
      ['toilets', 'wc', 1, 'Public toilet'],
    ],
    items: [
      [...ll, 0, 'Cafeteria'],
      [ll[0] + 0.02, ll[1], 1, 'Public toilet'],
    ],
  };
  const row = { title: 'Cafeteria', lngLat: ll, origin: 'online', kind: 'cafe', distance: 10 };
  const keep = { id: 's', p: { title: 'Cafeteria West', kind: 'cafe', ll: [7.45, 46.96] }, role: 'fav' };
  const personal: string[] = [],
    publicMaps: boolean[] = [];
  const cold = defer<{ results: PB.Place[] }>();
  let typed = () => false;
  const render = () => {
    frames.push(state.results.map((r) => r.origin));
    typed();
  };
  await withMocks(
    [
      ['rules.ts', { loadRules: () => ready.p, rulesNow: () => (available ? ask : undefined) }, SRC_URL],
      ['map.ts', { map }],
      ['location.ts', { userLngLat: null, gpsOn: () => false }],
      ['state.ts', { searchState: state, journey }],
      [
        'search.ts',
        {
          KIND: {},
          inputs: { to: input },
          inField: () => true,
          isPlaceResult: () => true,
          list: { classList: { contains: () => true }, appendChild: nothing },
        },
      ],
      ['search-pins.ts', { filled: {}, render, fillButton: nothing, fillSubtitle: nothing, onTap: nothing }],
      ['trip-ends.ts', { choose: nothing, chooseTrip: nothing, openPlaceResult: nothing, startHere: nothing }],
      ['categories.ts', { categoryForText: nothing, categoryFromHistory: nothing, enterCategory: nothing }],
      ['saved-places.ts', { SAVED_PLACES: { list: () => [keep] }, notSaved: () => () => true }, SRC_URL],
      ['history-undo.ts', { clearHistory: nothing }, SRC_URL],
      [
        'saved-places-ui.ts',
        {
          settingRole: nothing,
          typedSavedRows: (_: string, saved: unknown[]) => {
            if (saved[0] === keep) personal.push(input.value);
            return [];
          },
        },
      ],
      [
        'map-places.ts',
        {
          PLACES,
          GROUP_BY_KEY: { food: { label: 'Food' }, toilets: { label: 'Toilets' } },
          PLACES_NEAR_KM: 2,
          loadPlaces: load,
          ensurePlacesNear: load,
        },
      ],
      ['platforms.ts', { PLATFORMS: new Map(), platformKey: nothing }],
      [
        'engine.ts',
        {
          KANTE: {
            available: () => true,
            search: async ({ q }: { q: string }) => (q === 'Bern' || q === 'Thun' ? cold.p : { results: [] }),
          },
        },
        SRC_URL,
      ],
      [
        'places.ts',
        {
          PlaceSearch: {
            search: async (_: string, opts: { publicMap: boolean }) => {
              publicMaps.push(opts.publicMap);
              return { results: [row] };
            },
          },
          onStreet: nothing,
          withPlace: nothing,
          splitOpenNow: (q: string) => [q],
          onceEach: (v: unknown) => v,
          describePlaces: (rows: PB.Place[]) => rows.map(() => ({ place: false })),
        },
        SRC_URL,
      ],
    ],
    async () =>
      withGlobals(
        {
          document: { hasFocus: () => true },
        },
        async () => {
          const { search, searchKept, loadPlaces, searchPlaces, combineResults, searchPlacesOnline } =
            await loadMod('search-places.ts');
          typed = (await loadMod('search-history-ui.ts')).renderTypedHistory;
          eq(searchKept(input.value), false);
          deepEq(searchPlaces(input.value), { kinds: [], names: [], toilets: false });
          deepEq(combineResults(input.value, { results: [row] }, { kinds: [], names: [], toilets: false }), []);
          await search(input.value);
          input.value = 'cafet';
          await search(input.value);
          await loadPlaces([7, 46, 8, 47]);
          eq(downloads, []);
          eq(personal, []);
          eq(frames, []);
          eq(publicMaps, []);
          await release();
          eq(frames, [['place']]);
          eq(personal, ['cafet']);

          // A first letter alone does not make a full search, and still needs the rules.
          ready = defer<typeof ask>();
          available = false;
          input.value = 'c';
          state.results = [];
          state.reqId++;
          typed();
          eq(personal, ['cafet']);
          await release();
          eq(personal, ['cafet', 'c']);
          state.tripStart = null;
          const area = () => Promise.all([loadPlaces([7, 46, 8, 47]), searchPlacesOnline('toilets')]);
          await area(); // Last location restored by the app.
          pan(false);
          await area();
          eq(downloads, []);
          pan(true);
          await area();
          journey.via = {};
          await area();
          journey.via = null;
          events.movestart({}); // easeTo a saved place.
          events.moveend({});
          await area();
          eq(downloads, [[[7, 46, 8, 47]]]);
          eq(publicMaps, [false, false, false, true, false, false]);
          const hit = { ...row, origin: 'kante', title: 'WC', kind: 'toilet', kanteId: 'poi:1' };
          const local = searchPlaces('toilet');
          eq(local.kinds.length, 1);
          eq(
            combineResults('toilet', null, local, [hit]).map((r: { title: string }) => r.title),
            ['WC'],
          );

          // A slow opening may outlast the first paint. Only the latest query may update the screen.
          mock.timers.enable({ apis: ['setTimeout'] });
          try {
            input.value = 'Thun';
            const old = search(input.value);
            input.value = 'Bern';
            const current = search(input.value);
            const flush = () => new Promise((ok) => setImmediate(ok));
            await flush();
            mock.timers.tick(2000);
            await flush();
            const before = frames.length;
            assert(!frames.at(-1)?.includes('kante'));
            cold.res({
              results: [
                create(PB.PlaceSchema, {
                  id: 'st:1',
                  name: 'Bern',
                  kind: PlaceKind.STATION,
                  pos: { lonE7: 74400000, latE7: 469500000 },
                }),
              ],
            });
            await Promise.all([old, current]);
            eq(frames.length, before + 1);
            assert(frames.at(-1)?.includes('kante'));
          } finally {
            mock.timers.reset();
          }
        },
      ),
  );
});

await testAsync('shared search keeps ambiguous platform names, map aliases and fuzzy matches', async () => {
  await (await import('../src/rules.ts')).loadRules();
  const { engineQuery, intent, remoteOf } = await import('../src/search-intent.ts');
  deepEq(engineQuery('Bern 7').asks, ['Bern 7', 'Bern']);
  deepEq(engineQuery('Lausanne voie 70').asks, ['Lausanne']);
  eq(engineQuery('Zytglogge Kante B').platform, 'B');
  eq(remoteOf('nächste Bäckerei'), 'Bäckerei');
  const kinds = [
    ['Public toilet', 'Toilets', 1],
    ['Kiosk', 'Food', 2],
  ];
  deepEq(intent({ map: { text: 'closest WC', kinds } }), { cats: [0], plain: ['wc'], whole: true });
  const narrow = { previous: 'B', text: 'Ber', names: ['Bern', 'Basel', 'Zürich'] };
  deepEq(intent({ narrow }), { fitting: 1, keep: [0, 2] });
});

await testAsync('search ignores repeated text from another generation and waits before selecting', async () => {
  const { beginSearch, response, selection } = await import('../src/search-intent.ts');
  const plan = beginSearch('Bern 7', { available: true })!;
  deepEq(plan.intent.asks, ['Bern 7', 'Bern']);
  eq(plan.ahead, 0);
  eq(response(3, 5, 'toBern', 'toBern')?.accept, false);
  eq(response(5, 5, 'toBern', 'fromBern')?.accept, false);
  eq(response(5, 5, 'toBern', null)?.accept, false);
  eq(response(5, 5, 'toBern', 'toBern', { engine: true, pending: 0 })?.done, true);
  const first = { field: 'to', first: true, place: true, places: 2 };
  eq(selection({ ...first, waiting: true })?.action, 'wait');
  eq(selection(first)?.action, 'map');
  eq(selection({ ...first, tap: true })?.action, 'card');
  eq(selection({ ...first, tap: true, direct: true })?.action, 'choose');
  eq(selection({ ...first, assigning: true })?.action, 'choose');
});

await testAsync('the rules return original search rows with their metadata and actions', async () => {
  await (await import('../src/rules.ts')).loadRules();
  const { ranked, suggestions } = await loadMod('search-rank.ts?metadata', SRC_URL);
  const ll: LngLat = [7.44, 46.95];
  const row = {
    title: 'Café',
    lngLat: ll,
    kind: 'cafe',
    origin: 'kante',
    subtitle: '',
    kanteId: 'poi:7',
    photo: 'x',
  } as const;
  const rows = ranked('cafe', { online: [{ ...row, photo: '' }], engine: [row] }, false, ll, () => true);
  assert(rows.length === 1 && rows[0] === row);
  const p = { title: 'Café', ll, kind: 'cafe', origin: 'kante', sub: '', kanteId: 'poi:7' };
  const saved: S.SavedPlace = { id: 's', p: { ...p, kanteId: 'poi:8' }, role: 'fav', t: 1 };
  const typed = suggestions('cafe', rows, [saved], [{ k: 'p', p, id: 'r', s: 1, t: 1 }]);
  assert(typed?.saved[0] === saved && typed.recent.length === 0);
});

group('Shared places, search-fill, search-rank & plan-origin');
test('published widget and add-on addresses, and one level of shared place links', () => {
  deepEq(incomingLink('#go=board&id=8507000'), { kind: 'board', id: '8507000' });
  deepEq(incomingLink('#go=home', '?text=Bern'), { kind: 'home' });
  deepEq(incomingLink('#event/caf%C3%A9%2F1'), { kind: 'event', id: 'café/1' });
  deepEq(incomingLink('#skiday/area/2027-01-16'), { kind: 'skiDay', id: 'area', day: '2027-01-16' });
  for (const hash of ['#go=recent&id=A-B', '#go=home&x=1', '#event/%FF', '#skiday/area/2027-02-29'])
    eq(incomingLink(hash), null);
  deepEq(sharedPlace({ text: 'https://justmycode37.github.io/Santiago-de-Claude/#go=share&text=geo%3A47.37%2C8.54' }), {
    at: [8.54, 47.37],
  });
  eq(sharedPlace({ text: 'https://example.org/#go=share&text=Bern' }), null);
});
await testAsync('sharedPlace, sharedIn, withoutShare, fillText, planOrigin & ownEnds', async () => {
  const t = (text: string) => ({ text }),
    u = (url: string) => ({ url }),
    KH = 'Kunsthaus Zürich',
    HP = 'Heimplatz 1, 8001 Zürich';
  const GM = 'https://www.google.com/maps/',
    MG = 'https://maps.google.com/?q=',
    OSM = 'https://www.openstreetmap.org/',
    OSMD = 'https://osmand.net/';
  const gPlace =
    GM +
    'place/Kunsthaus+Z%C3%BCrich/@47.3705,8.5450,17z/' +
    'data=!3m1!4b1!4m6!3m5!1s0x47900aa5e2f4e1b5:0x2b0c1e8b8f1d5f36!8m2!3d47.3702!4d8.5486!16s%2Fm%2F02r_3k';
  const aPlace =
    'https://maps.apple.com/place?address=Heimplatz%201,%208001%20Z%C3%BCrich&coordinate=47.370216%2C8.548619&name=Kunsthaus%20Z%C3%BCrich';
  for (const [inp, lng, lat, name] of [
    [t('geo:47.3769,8.5417'), 8.5417, 47.3769],
    [t(`geo:0,0?q=47.3702,8.5486(${KH})`), 8.5486, 47.3702, KH],
    [
      { title: 'Zürich HB', url: `${GM}place/Z%C3%BCrich+HB/@47.3779,8.5402,17z/data=!3m1` },
      8.5402,
      47.3779,
      'Zürich HB',
    ],
    [t(MG + '46.9480,7.4474'), 7.4474, 46.948],
    [u(OSM + '?mlat=46.2044&mlon=6.1432#map=17/46.2044/6.1432'), 6.1432, 46.2044],
    [t('47°22\'36.8"N 8°32\'30.1"E\nhttps://maps.app.goo.gl/x'), 8.541694, 47.376889],
    [t('Meet me here: 47.0502, 8.3093 at 14:30'), 8.3093, 47.0502],
    [u(gPlace), 8.5486, 47.3702, KH],
    [t(GM + 'search/?api=1&query=47.3769%2C%208.5417'), 8.5417, 47.3769],
    [t(MG + '47.3769,+8.5417'), 8.5417, 47.3769],
    [t(MG + 'loc:47.37,8.54'), 8.54, 47.37],
    [t(MG + 'loc:47.3769+8.5417'), 8.5417, 47.3769],
    [u(aPlace), 8.548619, 47.370216, KH],
    [u(OSMD + 'go.html?lat=47.3702&lon=8.5486'), 8.5486, 47.3702],
    [u(OSMD + 'map?pin=47.37,8.54'), 8.54, 47.37],
    [u(OSM + '#map=17.5/47.3702/8.5486'), 8.5486, 47.3702],
    [t('47°22’36.8”N 8°32’30.1”E'), 8.541694, 47.376889],
  ] as [{ text?: string; title?: string; url?: string }, number, number, string?][]) {
    const p = sharedPlace(inp);
    assert(
      p?.at &&
        Math.abs(p.at[0] - lng) < 1e-4 &&
        Math.abs(p.at[1] - lat) < 1e-4 &&
        (name === undefined || p.name === name),
      `${p?.at} != ${lng},${lat}`,
    );
  }
  const B3 = 'Bundesplatz 3 Bern',
    khRes = { q: HP, name: KH };
  for (const row of [
    ['geo:0,0?q=Heimplatz+1,+8001+Z%C3%BCrich', HP],
    ['geo:0,0?z=17&q=Bahnhofstrasse%201%2C%20Z%C3%BCrich', 'Bahnhofstrasse 1, Zürich'],
    [`${KH}\n${HP}, Switzerland\nhttps://maps.app.goo.gl/AbCdEf123`, khRes],
    [GM + 'search/?api=1&query=Bundesplatz+3+Bern', B3],
    'Bern 14.30, 12.50 CHF',
    'Spitalgasse 4, 3011 Bern',
    ['https://maps.app.goo.gl/AbCdEf123', null],
    [{}, null],
    ['Bundesplatz 3, 3005 Bern:https://maps.app.goo.gl/x', 'Bundesplatz 3, 3005 Bern'],
    'Meet @14.30, 1204 Genève',
    ['Treffpunkt @19.30, 15. Mai, Kramgasse 12, 3011 Bern', 'Kramgasse 12, 3011 Bern'],
    ['Bahnhofstrasse 1\n3011 Bern', 'Bahnhofstrasse 1, 3011 Bern'],
    [`${KH}\nHeimplatz 1\n8001 Zürich\nSwitzerland`, khRes],
    [
      'Café Bar 1900\nRue du Rhône 42, 1204 Genève\nhttps://maps.app.goo.gl/xyz',
      { q: 'Rue du Rhône 42, 1204 Genève', name: 'Café Bar 1900' },
    ],
    ['Rue de Carouge 42 bis\n1205 Genève', 'Rue de Carouge 42 bis, 1205 Genève'],
    'Zytglogge',
    ['Seestrasse 12-14\n8002 Zürich', 'Seestrasse 12-14, 8002 Zürich'],
    'Café 3 Könige',
    ['Hauptstrasse 12/14\n4500 Solothurn', 'Hauptstrasse 12/14, 4500 Solothurn'],
    ['geo:0,0', null],
    [
      'Salle communale\n6, Place du Petit-Saconnex\n1209 Genève',
      { q: 'Place du Petit-Saconnex 6, 1209 Genève', name: 'Salle communale' },
    ],
    [`${KH}, ${HP}`, khRes],
    ['geo:47.3702,8.5486?q=Kunsthaus+Z%C3%BCrich', { at: [8.5486, 47.3702], name: KH }],
    [`geo:47.3702,8.5486?q=${KH}`, { at: [8.5486, 47.3702], name: KH }],
    [u('https://maps.apple.com/?address=Bundesplatz%203,%203005%20Bern'), 'Bundesplatz 3, 3005 Bern'],
    ['Location: geo:47.3769,8.5417?z=17', { at: [8.5417, 47.3769] }],
    [`location: ${MG}47.3769,8.5417`, { at: [8.5417, 47.3769] }],
    [{ url: 'https://maps.app.goo.gl/AbCdEf123', text: GM + 'search/?api=1&query=Bundesplatz+3+Bern' }, B3],
  ] as (string | [string | { text?: string; url?: string }, unknown])[]) {
    const [inp, want] = Array.isArray(row) ? row : [row, row];
    deepEq(sharedPlace(typeof inp === 'string' ? { text: inp } : inp), typeof want === 'string' ? { q: want } : want);
  }
  for (const text of ['-'.repeat(100_000) + 'x', ', '.repeat(50_000) + 'Switzerland!']) {
    const t0 = performance.now();
    sharedPlace({ text });
    assert(performance.now() - t0 < 500, 'no ReDoS');
  }
  const [{ fillText, onStreet, onceEach, placeOf, withPlace }, { planOrigin, sameOrigin, ownEnds }] = await Promise.all(
    [loadMod('places.ts', SRC_URL), loadMod('state.ts')],
  );
  const A = 'address',
    BS = 'Bahnhofstrasse ';
  for (const [label, typed, want, kind = A] of [
    ['Kramgasse 12', 'kramg', 'Kramgasse '],
    ['Kramgasse 12a', 'kramg', 'Kramgasse '],
    ['Route de Berne 12bis', 'route de b', 'Route de Berne '],
    ['Via Cantonale 3/5', 'via cant', 'Via Cantonale '],
    ['Bahnhofstrasse 7-9', 'bahnhofs', BS],
    ['Bundesgasse 3.1', 'bundesg', 'Bundesgasse '],
    ['Avenue du 24-Janvier 3', 'avenue du', 'Avenue du 24-Janvier '],
    ['  Kramgasse   12 ', 'k', 'Kramgasse '],
    ['Seestrasse 12/14/16', 'sees', 'Seestrasse '],
    ['Dammweg 29,31', 'dammw', 'Dammweg '],
    ['Bahnhofstrasse 12a-c', 'bahnh', BS],
    ['Seestrasse 12a/b', 'sees', 'Seestrasse '],
    ['Rue de Lyon 12quater', 'rue de l', 'Rue de Lyon '],
    ['Rue de Lyon 12 bis', 'rue de l', 'Rue de Lyon '],
    ['Via S. Gottardo 2b', 'via s', 'Via S. Gottardo '],
    ['D4 5', 'd4', 'D4 '],
    ['Rue du 31-Décembre 5', 'rue du 31', 'Rue du 31-Décembre '],
    ['Rue du 31-Décembre 5', 'rue du 3', 'Rue du 31-Décembre '],
    ['Rue du 31-Décembre 5', 'rue du 31-décembre 3', 'Rue du 31-Décembre 5 '],
    ['Kramgasse 12', 'kramgasse 1', 'Kramgasse 12 '],
    ['Kramgasse 12', '3011 kram', 'Kramgasse 12 '],
    ['Kramgasse', 'kramg', 'Kramgasse '],
    ['Rue du 1 Mai', 'rue du', 'Rue du 1 Mai '],
    ['Route 12 Sud', 'route', 'Route 12 Sud '],
    ['Avenue du 1er', 'avenue', 'Avenue du 1er '],
    ['12', '', '12 '],
    ['Bern Bahnhof', 'bern b', 'Bern Bahnhof ', 'station'],
    ['Migros Marktgasse 3', 'migros', 'Migros Marktgasse 3 ', 'shop'],
    ['Tram 9', 't', 'Tram 9 ', 'other'],
    ['', 'kram', 'kram'],
  ] as [string, string, string, string?][])
    eq(fillText(label, kind, typed), want);
  for (const [val, suf] of [
    [BS + '10', 1],
    ['bahnhofstrasse 10a', 1],
    [BS + '10 b', 1],
    [BS, 0],
    [BS + '10 Bern', 0],
    ['Bahnhofplatz 1', 0],
    ['Bahnhofstrasse10', 1],
    ['Bahnhofstrassen 1', 0],
  ] as const)
    eq(withPlace(val, BS, '8001 Zürich'), suf ? `${val} 8001 Zürich` : val);
  const v = (name: string, detail: string, id: string) => ({ name, detail, id });
  const eng = onceEach([
    v('Engelberg', 'Village · 6390', 'a'),
    v('Engelberg OW', 'Stop', 's'),
    v('Engelberg', 'Village · 6390', 'b'),
  ]);
  const po = (a: unknown, b: unknown, c: unknown) => planOrigin(a, b, c, (): [number, number] => [8.5, 47.4], 5);
  const first = { ll: [7.4, 46.9] as [number, number], label: 'Map centre' },
    start = { title: 'Bern', lngLat: [7.44, 46.95] as [number, number] };
  const were = { ll: [7.1, 46.8] as [number, number], label: 'Your location' },
    hut = { title: 'Hut', lngLat: [7.7, 46.0] as [number, number] };
  const valley = {
    ll: [7.75, 46.02] as [number, number],
    label: 'Zermatt',
    query: { mode: 'dep', date: '', time: '14:25' },
  };
  assert(
    (sharedPlace({ text: 'x'.repeat(500) })?.q ?? '').length <= 120 &&
      [
        'https://www.immoscout24.ch/search?q=3,5-Zimmer+Bern',
        'https://example.ch/?q=12,50+CHF',
        'https://example.ch/?q=3.5,4.5-Zimmer+Bern',
        'https://example.ch/?q=12.50,13.20+CHF',
      ].every((s) => sharedPlace({ text: s })?.at === undefined) &&
      sharedIn('#settings', '?lang=de') === null &&
      sharedIn('#go=shared', '') === null &&
      sharedIn('#go=share2&text=Bern', '') === null &&
      sharedIn('#go=share&text=Z%C3%BCrich', '?text=Bern')?.text === 'Zürich' &&
      withoutShare('?text=Bern') === '' &&
      withoutShare('?title=a&text=b&url=c') === '' &&
      withoutShare('?lang=de&text=b') === '?lang=de' &&
      withoutShare('?debug&a=%20') === '?debug&a=%20' &&
      placeOf(A, '8001 Zürich') === '8001 Zürich' &&
      placeOf(A, ' 3011  Bern ') === '3011 Bern' &&
      placeOf('station', '8001 Zürich') === null &&
      placeOf(A, 'Museum · Zürich') === null &&
      placeOf(A, undefined) === null &&
      onStreet('bahnhofstrasse 1', BS) &&
      !onStreet('Bahnhofstr', BS) &&
      !onStreet('', BS) &&
      eng.map((x: { id: string }) => x.id).join() === 'a,s' &&
      onceEach([
        v('Coop', 'Supermarket · Bahnhofstrasse, Bern', '1'),
        v('Coop', 'Supermarket · Bahnhofstrasse, Bern', '2'),
      ]).length === 2 &&
      onceEach([v('Wil', 'Town · 9500', '1'), v('Wil', 'Village · 8196', '2')]).length === 2 &&
      po(first, null, null) === first &&
      po(were, null, null) === were &&
      sameOrigin(po(first, start, null), po(first, start, null)) &&
      sameOrigin(po(null, null, [7, 46]), po(null, null, [7.2, 46.1])) &&
      !sameOrigin(po(null, start, null), po(null, null, start.lngLat)) &&
      !sameOrigin(po(null, start, null), null) &&
      !sameOrigin(first, were),
    'shared/fill/rank/origin',
  );
  deepEq(
    [
      sharedIn('#go=share&text=geo%3A47.1%2C8.2', ''),
      sharedIn('', '?title=Zytglogge&text=&url=https%3A%2F%2Fexample.ch'),
      po(null, null, null),
      po(first, null, [7, 46]),
      po(first, start, null),
      po(first, start, [7, 46]),
      ownEnds(hut, first),
      ownEnds(hut, { ...valley, own: first }),
      ownEnds(hut, valley),
      ownEnds({ title: 'Top', lngLat: [7.71, 46.01], own: hut }, first),
    ],
    [
      { title: null, text: 'geo:47.1,8.2', url: null },
      { title: 'Zytglogge', text: '', url: 'https://example.ch' },
      { ll: [8.5, 47.4], label: 'Map centre' },
      { ll: [7, 46], label: 'Your location', you: true, at: 5 },
      { ll: start.lngLat, label: 'Bern' },
      { ll: start.lngLat, label: 'Bern' },
      { to: hut, origin: first },
      { to: hut, origin: first },
      { to: hut, origin: null },
      { to: hut, origin: first },
    ],
  );
});

group('Less outside');
test('what the engine says of the time outside', () => {
  const said = create(PB.OutsideSchema, {
    secs: 61,
    waits: [
      { ride: 1, secs: 200, cover: StopCover.UNDERGROUND, refugeS: 40, refuge: true },
      { ride: 2, secs: 5, cover: StopCover.OPEN },
    ],
  });
  const { secs, waits } = outside({ outside: said })!;
  eq(
    [secs, waits.map((x) => [x.ride, x.secs, x.cover, x.refugeS, x.refuge])],
    [
      61,
      [
        [1, 200, 'under', 40, true],
        [2, 5, 'open', null, false],
      ],
    ],
  );
  eq(outside({}), null, 'a trip put together in the app: nothing to say');
});

group('Store, settings, history, saved places & journeys');
test('store keys, watching, blocked storage & two-tab settings merge', () => {
  const mem = () => ((s) => (useBackend(s), s))(memStorage()),
    s = mem(),
    flag = flagKey('t-flag'),
    text = textKey('t-text'),
    rst = textKey('t-reset', { resets: true });
  const json = jsonKey<{ n: number } | null>('t-json', {
    clean: (v) => (v && typeof (v as { n?: unknown }).n === 'number' ? (v as { n: number }) : undefined),
    default: () => null,
    empty: (v) => !v,
  });
  const list = storedList<number>('t-list', (v) => (typeof v === 'number' ? v : null));
  const bad1 = (s.setItem('t-json', '{not json'), json.get()),
    bad2 = (s.setItem('t-json', '{"n":"x"}'), json.get());
  const list1 = (s.setItem('t-list', JSON.stringify({ v: 1, items: [1, 'two', 3] })), list.get().join());
  const kOk =
    !flag.get() &&
    flag.set(true) &&
    s.getItem('t-flag') === '1' &&
    flag.get() &&
    flag.set(false) &&
    s.getItem('t-flag') === null &&
    text.get() === null &&
    text.set('abc') &&
    text.get() === 'abc' &&
    text.remove() &&
    text.get() === null &&
    bad1 === null &&
    bad2 === null &&
    json.set({ n: 2 }) &&
    s.getItem('t-json') === '{"n":2}' &&
    json.get()!.n === 2 &&
    json.set(null) &&
    s.getItem('t-json') === null &&
    list1 === '1,3' &&
    list.set([4]) &&
    s.getItem('t-list') === '{"v":1,"items":[4]}' &&
    list.set([]) &&
    s.getItem('t-list') === null &&
    (rst.set('dark'), text.set('stays'), resetKeys(), rst.get() === null && text.get() === 'stays');
  const nodeSession = Object.getOwnPropertyDescriptor(globalThis, 'sessionStorage');
  delete (globalThis as { sessionStorage?: Storage }).sessionStorage;
  let sessOk = false,
    getterOk = false,
    after = false;
  try {
    const sk = textKey('t-session', { area: 'session' });
    sessOk = !sk.set('x') && sk.get() === null;
  } finally {
    if (nodeSession) Object.defineProperty(globalThis, 'sessionStorage', nodeSession);
  }
  const key = (mem(), textKey('t-watch')),
    other = textKey('t-other'),
    heard: string[] = [];
  const stop = key.onChange((elsewhere) => heard.push(elsewhere ? 'there' : 'here'));
  for (const fn of [
    () => key.set('a'),
    () => other.set('b'),
    () => changedElsewhere('t-watch'),
    () => changedElsewhere('t-other'),
    () => changedElsewhere(null),
    stop,
    () => key.set('c'),
  ])
    fn();
  const broken = key.onChange(boom('boom')),
    fine = key.onChange(() => {
      after = true;
    }),
    prevErr = console.error;
  console.error = nothing;
  try {
    key.set('d');
  } finally {
    [(console.error = prevErr), broken(), fine()];
  }
  for (const b of [null, throwingStorage] as const) {
    useBackend(b);
    const k = defineKey<number>('t-n', { parse: Number, serialize: String, default: () => 7 });
    let n = 0;
    k.onChange(() => n++);
    assert(k.get() === 7 && !k.set(1) && !k.remove() && n === 0, 'blocked backend');
  }
  useBackend(undefined);
  Object.defineProperty(globalThis, 'localStorage', { configurable: true, get: boom('SecurityError') });
  try {
    getterOk = textKey('t-x').get() === null && !textKey('t-x').set('y');
  } finally {
    delete (globalThis as { localStorage?: unknown }).localStorage;
  }
  const s2 = mem(),
    one = settingsCopy(),
    two = settingsCopy(),
    got = (one.pull(), one.set({ walkKmh: 5.5 }), two.pull(), two.set({ wheelchair: true }), one.pull());
  const tabOk =
    settingsCopy().get().walkKmh === 5.5 &&
    settingsCopy().get().wheelchair &&
    got !== null &&
    Object.keys(got.patch).join() === 'wheelchair' &&
    got.before.wheelchair === false &&
    one.get().wheelchair &&
    two.get().walkKmh === 5.5 &&
    one.pull() === null &&
    (one.set({ modes: ['train', 'bus'], mapHidden: [] }), two.pull() !== null) &&
    JSON.stringify(two.get().modes) === '["train","bus"]' &&
    !two.get().mapHidden.length &&
    Object.keys(JSON.parse(s2.getItem('app-settings')!)).length === Object.keys(DEFAULTS).length &&
    (useBackend(throwingStorage),
    two.set({ autoSpeed: true }),
    useBackend(s2),
    one.set({ maxWalkMin: 30 }),
    two.pull() !== null) &&
    two.get().maxWalkMin === 30 &&
    two.get().autoSpeed === true;
  const s3 = mem();
  const bef = (s3.setItem('app-settings', JSON.stringify({ extraChangeMin: 2, walkKmh: 5 })), settingsCopy().get());
  const aft = (settingsCopy().set({ alternativeSettings: true }), settingsCopy().get());
  assert(
    kOk &&
      sessOk &&
      heard.join() === 'here,there,there' &&
      after &&
      getterOk &&
      tabOk &&
      bef.extraChangeMin === 2 &&
      aft.extraChangeMin === 2 &&
      bef.walkKmh === 4.7 &&
      !bef.women &&
      bef.alternativeSettings === false &&
      aft.alternativeSettings &&
      aft.walkKmh === bef.walkKmh,
    'store/settings',
  );
  s3.setItem('app-settings', '{not json');
  deepEq(settingsCopy().get(), { ...DEFAULTS, liveVehicles: false, searchHistory: false });
});

await testAsync('search-history, saved-places, saved-journeys & recent links', async () => {
  const fresh = () => ((s) => (useBackend(s), H.rememberWhen(() => true), s))(memStorage());
  const reload = (key: string, from: Storage) =>
    ((raw, s2) => (s2.setItem(key, raw), useBackend(s2), JSON.parse(raw)))(from.getItem(key)!, memStorage());
  const checkBad = (key: string, items: unknown[], checkItems: () => void, checkCorrupt: () => void) => {
    const s = fresh();
    s.setItem(key, JSON.stringify({ v: 1, items }));
    checkItems();
    s.setItem(key, '{not json');
    checkCorrupt();
  };
  const noStore = (fn: () => unknown) => [null, throwingStorage].every((b) => (useBackend(b), fn()));
  const DAY = 24 * 3600e3,
    MIN = 60e3,
    HOUR = 3600,
    T0 = Date.UTC(2026, 10, 27, 12);
  const BLL: [number, number] = [7.4391, 46.9488],
    ZLL: [number, number] = [8.5402, 47.3782],
    TLL: [number, number] = [7.6296, 46.7548];
  const hp = (t: string, ll: [number, number], x: Partial<HistoryPlace> = {}): HistoryPlace => ({
    title: t,
    sub: '',
    kind: 'station',
    origin: 'kante',
    ll,
    ...x,
  });
  const ap = (t: string, ll: [number, number], x: Partial<HistoryPlace> = {}): HistoryPlace =>
    hp(t, ll, { kind: 'address', origin: 'address', ...x });
  const P = (t: string, ll: [number, number], x: Partial<HistoryPlace> = {}): HistoryItem => ({
    k: 'p',
    p: hp(t, ll, x),
  });
  const titles = (es: H.HistoryEntry[]) => es.map(H.entryTitle).join(', ');
  const recF = (xs: [HistoryItem, number][], keep = false) => (
    !keep && fresh(), xs.forEach(([x, t]) => H.record(x, t))
  );
  recF([
    [P('Bern', BLL, { kanteId: 'st:8507000' }), T0],
    [P('Zürich HB', ZLL, { kanteId: 'st:8503000' }), T0 + MIN],
    [{ k: 'c', key: 'restaurants', label: 'Restaurants' }, T0 + 2 * MIN],
    [P('Bern', BLL, { kanteId: 'st:8507000' }), T0 + 3 * MIN],
  ]);
  const h1 = titles(H.recent(5)) === 'Bern, Restaurants, Zürich HB' && H.count() === 3;
  recF([
    [P('Zürich HB', ZLL, { kanteId: 'st:8503000' }), T0],
    [P('Zürich HB', [8.5403, 47.3783], { origin: 'gazetteer', kind: 'station' }), T0 + DAY],
  ]);
  const h2 = H.count() === 1 && (H.list()[0] as { p: HistoryPlace }).p.kanteId === 'st:8503000';
  recF(
    [
      [P('Zürich HB', [8.6, 47.4]), T0 + 2 * DAY],
      [P('Bahnhof', [7.0, 46.0], { kanteId: 'st:1' }), T0],
      [P('Bahnhof', [7.0, 46.0], { kanteId: 'st:2' }), T0],
      [P('Bahnhofstrasse 1', [8.0, 47.0], { origin: 'address', kind: 'address' }), T0],
      [P('Bahnhofstrasse 1', [8.0005, 47.0], { origin: 'address', kind: 'address' }), T0],
    ],
    true,
  );
  const h3 = H.count() === 6;
  recF([
    [{ k: 'j', from: hp('Bern', BLL, { kanteId: 'st:8507000' }), to: hp('Thun', TLL, { kanteId: 'st:8507100' }) }, T0],
    [
      {
        k: 'j',
        from: hp('Bern', BLL, { origin: 'gazetteer' }),
        to: hp('Thun', [7.6297, 46.7549], { origin: 'gazetteer' }),
      },
      T0 + DAY,
    ],
  ]);
  const tr = H.list()[0] as Extract<H.HistoryEntry, { k: 'j' }>,
    h4 = H.count() === 1 && tr.from.kanteId === 'st:8507000' && tr.to.kanteId === 'st:8507100';
  recF([
    [P('Home', [7.45, 46.95]), T0],
    [P('Home', [7.45, 46.95]), T0 + 5 * MIN],
  ]);
  const h5 = H.frequent(3, [], undefined, T0 + 6 * MIN).length === 0;
  fresh();
  for (let i = 0; i <= 30 * 24 * 6; i++) H.record(P('Busy', [7.5, 47]), T0 + i * 10 * MIN);
  near(H.list()[0].s, 0.5, 0.01);
  recF([
    ...[0, 5 * MIN, DAY].map((dt): [HistoryItem, number] => [P('Home', [7.45, 46.95]), T0 + dt]),
    ...[DAY + MIN, 2 * DAY, 3 * DAY].map((dt): [HistoryItem, number] => [P('Work', [7.43, 46.94]), T0 + dt]),
    [P('Once', [7.4, 46.9]), T0 + 3 * DAY + MIN],
  ]);
  const now = T0 + 3 * DAY + 2 * MIN,
    work = H.list().find((e) => H.entryTitle(e) === 'Work')!;
  eq(
    [
      titles(H.frequent(3, [], undefined, now)),
      titles(H.frequent(3, H.recent(1), undefined, now)),
      titles(H.frequent(3, H.recent(2), undefined, now)),
      titles(H.frequent(3, [], undefined, now + 25 * DAY)),
      H.frequent(3, [], undefined, now + 90 * DAY).length,
      H.score(work, work.t - DAY),
    ],
    ['Work, Home', 'Work, Home', 'Home', 'Work', 0, work.s],
  );
  near(H.score(work, work.t + H.HALF_LIFE_MS), work.s / 2, 1e-9);
  fresh();
  for (let i = 0; i < H.MAX_ENTRIES; i++)
    for (let j = 0; j < 3; j++) H.record(P(`Fav ${i}`, [7 + i / 100, 46]), T0 + j * DAY + i * MIN);
  const cap1 = H.count() === H.MAX_ENTRIES;
  for (let i = 0; i < 5; i++) H.record(P(`New ${i}`, [8 + i / 100, 47]), T0 + 4 * DAY + i * MIN);
  const cap2 =
    H.count() === H.MAX_ENTRIES &&
    titles(H.recent(5)) === 'New 4, New 3, New 2, New 1, New 0' &&
    !H.list().some((e) => H.entryTitle(e) === 'Fav 0');
  recF([
    [P('Zürich HB', ZLL), T0],
    [P('Bern Wankdorf', [7.4648, 46.9681]), T0 + MIN],
    [{ k: 'j', from: hp('Bern', BLL), to: hp('Zürich HB', ZLL) }, T0 + 2 * MIN],
  ]);
  const mat =
    titles(H.matching('zur', 5)) === 'Bern → Zürich HB, Zürich HB' &&
    titles(H.matching('wank bern', 5)) === 'Bern Wankdorf' &&
    !H.matching('xyz', 5).length &&
    !H.matching('  ', 5).length &&
    titles(H.matching('zur', 5, (e) => e.k === 'p')) === 'Zürich HB';
  const hs = fresh();
  H.record(
    P('Café Kramgasse', [7.451234567, 46.947654321], {
      origin: 'place',
      kind: 'cafe',
      sub: 'Café · 120 m · ★ 4.5 · Open · Kramgasse 12',
    }),
    T0,
  );
  const stored = JSON.parse(hs.getItem(H.SEARCH_HISTORY.KEY.name)!),
    sp = stored.items[0].p;
  assert(
    h1 &&
      h2 &&
      h3 &&
      h4 &&
      h5 &&
      cap1 &&
      cap2 &&
      mat &&
      sp.sub === 'Café · Kramgasse 12' &&
      sp.ll[0] === 7.45123 &&
      sp.ll[1] === 46.94765 &&
      Object.keys(stored.items[0]).sort().join() === 'id,k,p,s,t' &&
      Object.keys(sp).sort().join() === 'kind,ll,origin,sub,title' &&
      !H.record(P('Dropped pin', [7, 46], { origin: 'pin' }), T0) &&
      !H.record({ k: 'j', from: hp('Bern', BLL), to: hp('Bern', [7.4392, 46.9488]) }, T0) &&
      H.stableSubtitle('Restaurant, italian · 1.2 km · Closed') === 'Restaurant, italian',
    'H dedup/cap/match/shape',
  );
  checkBad(
    H.SEARCH_HISTORY.KEY.name,
    [
      { id: 'a', t: T0, s: 1, k: 'p', p: { title: 'Good', sub: '', kind: 'cafe', origin: 'place', ll: [7, 46] } },
      { id: 'b', t: T0, s: 1, k: 'p', p: { title: 'Bad', sub: '', kind: '<img src=x>', origin: 'place', ll: [7, 46] } },
      { id: 'c', t: T0, s: 1, k: 'p', p: { title: 'No coords', sub: '', kind: 'cafe', origin: 'place', ll: [7] } },
      { id: 'd', t: T0, s: Infinity, k: 'c', key: 'bars', label: 'Bars' },
      { id: 'e', t: 'x', s: 1, k: 'c', key: 'bars', label: 'Bars' },
      { id: 'f', t: T0, s: 1, k: 'zzz' },
      { id: 'a', t: T0, s: 1, k: 'c', key: 'dup', label: 'Same id' },
      null,
      7,
    ],
    () => assert(H.list().map(H.entryTitle).join() === 'Good' && H.record(P('After', [8, 46]), T0) && H.count() === 2),
    () => assert(!H.list().length && H.record(P('After', [7, 46]), T0) && H.count() === 1, 'corrupt H'),
  );
  for (const key of [H.SEARCH_HISTORY.KEY.name, S.SAVED_PLACES.KEY.name]) {
    const db = fresh();
    const add = () =>
      key === H.SEARCH_HISTORY.KEY.name ? H.record(P('Bern', BLL), T0) : S.addFav(hp('Bern', BLL), T0);
    for (const raw of ['', '{', '{}', '{"items":[]}', '{"v":2,"items":[]}', '{"v":1,"items":[null]}']) {
      db.setItem(key, raw);
      assert(add(), raw);
      eq(JSON.parse(db.getItem(key)!).items.length, 1);
    }
    let writes = 0;
    useBackend({ getItem: boom('SecurityError'), setItem: () => writes++, removeItem: () => writes++ });
    assert(!add());
    eq(writes, 0);
  }
  fresh();
  const KRAMGASSE = ap('Kramgasse 12', [7.4512, 46.9478], { sub: '3011 Bern' }),
    OFFICE = hp('Wankdorf City', [7.4648, 46.9681], { kanteId: 'st:8516161' });
  const CAFE = ap('Café Fédéral', [7.444, 46.9467], {
    kind: 'cafe',
    origin: 'place',
    sub: 'Café · 120 m · ★ 4.5 · Open · Bärenplatz 31',
  });
  const ZURICH = hp('Zürich HB', ZLL, { kanteId: 'st:8503000' }),
    names = () =>
      S.list()
        .map((e) => `${e.role}:${S.label(e)}`)
        .join(', ');
  const typed = (t: string) => S.matching(t, 5).map(S.label).join(', '),
    rec = () => H.recent(5, S.notSaved()).map(H.entryTitle).join(', ');
  assert(
    (fresh(), H.rememberWhen(() => false), !H.record(P('Secret', [7, 46]), T0) && H.count() === 0) &&
      (H.rememberWhen(() => true), H.record(P('Kept', [7, 46]), T0)) &&
      (H.rememberWhen(() => false),
      !H.recent(5).length &&
        !H.frequent(5).length &&
        !H.matching('kept', 5).length &&
        H.count() === 1 &&
        H.clear() &&
        H.count() === 0) &&
      (recF([
        [P('One', [7, 46]), T0],
        [P('Two', [7.1, 46]), T0 + MIN],
      ]),
      ((old) =>
        H.clear() &&
        H.record(P('One', [7, 46]), T0 + 2 * MIN) &&
        H.restore(old) &&
        titles(H.recent(5)) === 'One, Two' &&
        H.clear() &&
        (H.rememberWhen(() => false), !H.restore(old)) &&
        (H.rememberWhen(() => true), H.count() === 0))(H.list())) &&
      (recF([
        [P('One', [7, 46]), T0],
        [P('Two', [7.1, 46]), T0 + MIN],
      ]),
      H.remove(H.recent(5)[1].id) && titles(H.recent(5)) === 'Two') &&
      noStore(
        () =>
          !H.record(P('X', [7, 46]), T0) &&
          !H.recent(5).length &&
          !H.list().length &&
          !H.frequent(3).length &&
          !H.count() &&
          !H.clear(),
      ) &&
      (fresh(),
      S.get('home') === null &&
        S.get('work') === null &&
        S.count() === 0 &&
        S.setRole('home', KRAMGASSE, T0) &&
        S.get('home')?.p.title === 'Kramgasse 12' &&
        S.setRole('work', OFFICE, T0 + MIN) &&
        S.get('work')?.p.kanteId === 'st:8516161' &&
        S.setRole('home', ap('Spitalgasse 4', [7.443, 46.948]), T0 + 2 * MIN) &&
        S.get('home')?.p.title === 'Spitalgasse 4' &&
        S.count() === 2 &&
        S.remove(S.get('home')!.id) &&
        S.get('home') === null &&
        S.get('work') !== null &&
        S.setRole('home', ap('Dropped pin', [7.43, 46.95], { origin: 'pin' }), T0) &&
        !S.setRole('home', ap('', [7, 46])) &&
        !S.setRole('home', ap('Nowhere', [999, 46]))) &&
      (fresh(),
      S.addFav(CAFE, T0) &&
        S.addFav(ZURICH, T0 + MIN) &&
        S.setRole('work', OFFICE, T0 + 2 * MIN) &&
        S.setRole('home', KRAMGASSE, T0 + 3 * MIN) &&
        names() === 'home:Kramgasse 12, work:Wankdorf City, fav:Café Fédéral, fav:Zürich HB') &&
      (fresh(),
      S.addFav(ZURICH, T0) &&
        !S.addFav(hp('Zürich HB', [8.5403, 47.3783], { origin: 'gazetteer' }), T0) &&
        S.count() === 1 &&
        S.setRole('home', ZURICH, T0 + MIN) &&
        names() === 'home:Zürich HB' &&
        !S.addFav(ZURICH, T0 + 2 * MIN) &&
        S.find(ZURICH)?.role === 'home' &&
        S.setRole('work', ZURICH, T0 + 3 * MIN) &&
        names() === 'work:Zürich HB'),
    'H flags & S roles/dedup',
  );
  fresh();
  H.record({ k: 'p', p: ZURICH }, T0);
  const staleUndo = H.forget(ZURICH);
  assert(H.clear() && !staleUndo() && H.count() === 0, 'clearing history invalidates earlier removals');
  H.record({ k: 'p', p: ZURICH }, T0);
  const privateUndo = H.forget(ZURICH);
  H.rememberWhen(() => false);
  assert(!privateUndo() && H.count() === 0, 'opting out prevents history from returning');
  // a star under Home or Work: kept with its name, back once the role moves or goes
  const starred = () => (
    fresh(),
    S.addFav(CAFE, T0),
    S.rename(S.find(CAFE)!.id, 'Anna'),
    S.addFav(ZURICH, T0 + MIN),
    S.setRole('home', CAFE, T0 + 2 * MIN)
  );
  const roles = () =>
    S.list()
      .map((e) => `${e.role}:${e.role === 'fav' ? S.label(e) : e.p.title}`)
      .join(', ');
  deepEq(
    [starred(), roles(), S.setRole('home', KRAMGASSE, T0 + 3 * MIN), roles()],
    [true, 'home:Café Fédéral, fav:Zürich HB', true, 'home:Kramgasse 12, fav:Anna, fav:Zürich HB'],
  );
  const kept = starred() && S.SAVED_PLACES.KEY.get().length;
  deepEq(
    [
      kept,
      S.setRole('home', CAFE, T0 + 3 * MIN) && S.setRole('work', CAFE, T0 + 4 * MIN),
      roles(),
      S.remove(S.get('work')!.id),
      roles(),
      S.remove(S.find(CAFE)!.id),
      roles(),
    ],
    [2, true, 'work:Café Fédéral, fav:Zürich HB', true, 'fav:Anna, fav:Zürich HB', true, 'fav:Zürich HB'],
    'again, Home to Work, then removed twice',
  );
  fresh();
  S.setRole('home', CAFE, T0);
  S.setRole('home', KRAMGASSE, T0 + MIN);
  eq(roles(), 'home:Kramgasse 12', 'never starred: no star');
  fresh();
  for (let i = 0; i < S.MAX_FAVS; i++) S.addFav(ap(`Fav ${i}`, [7 + i / 100, 46]), T0 + i);
  S.setRole('home', S.list()[0].p, T0 + 99);
  deepEq(
    [
      S.addFav(CAFE, T0 + 100),
      S.setRole('home', KRAMGASSE, T0 + 101),
      S.count(),
      S.find(CAFE)?.role,
      S.addFav(OFFICE, T0 + 102),
    ],
    [true, true, S.MAX_FAVS + 2, 'fav', false],
    'not one of the 30 meanwhile; back as one over them, none lost',
  );
  const cafe = (fresh(), S.addFav(CAFE, T0), S.list()[0]);
  const renOk =
    S.rename(cafe.id, '  Coffee   with Anna ') &&
    S.label(S.list()[0]) === 'Coffee with Anna' &&
    S.find(ap('Coffee with Anna', CAFE.ll, { origin: 'place' }))?.id === cafe.id &&
    S.find(CAFE)?.id === cafe.id &&
    S.rename(cafe.id, '') &&
    S.label(S.list()[0]) === 'Café Fédéral' &&
    !('name' in S.list()[0]) &&
    !S.rename('nope', 'x') &&
    S.rename(cafe.id, 'Café Fédéral') &&
    !('name' in S.list()[0]) &&
    (fresh(),
    S.setRole('home', KRAMGASSE, T0) &&
      S.setRole('work', OFFICE, T0) &&
      S.addFav(CAFE, T0) &&
      S.rename(S.find(CAFE)!.id, 'Coffee with Anna') &&
      typed('home') === 'Kramgasse 12' &&
      typed('wo') === 'Wankdorf City' &&
      typed('kram') === 'Kramgasse 12' &&
      typed('anna') === 'Coffee with Anna' &&
      typed('cafe fed') === 'Coffee with Anna' &&
      !S.matching('xyz', 5).length &&
      !S.matching(' ', 5).length);
  // typed text in any script, and Home / Work as the UI names them
  recF([
    [P('Москва', [37.6173, 55.7558]), T0],
    [P('القاهرة', [31.2357, 30.0444]), T0 + MIN],
    [P('東京駅', [139.7671, 35.6812]), T0 + 2 * MIN],
  ]);
  deepEq(
    ['моск', 'МОСКВА', 'القا', '東京', 'zzz'].map((t) => titles(H.matching(t, 5))),
    ['Москва', 'Москва', 'القاهرة', '東京駅', ''],
  );
  recF([
    [P('नमस्ते दिल्ली', [77.2, 28.6]), T0],
    [P('กรุงเทพ', [100.5, 13.75]), T0 + MIN],
    [P('ベルン', [7.44, 46.95]), T0 + 2 * MIN],
  ]); // marks stay in their word
  deepEq(
    ['दिल्', 'ते', 'กรุง', 'เทพ', 'ベル', 'ルン'].map((t) => titles(H.matching(t, 5))),
    ['नमस्ते दिल्ली', '', 'กรุงเทพ', '', 'ベルン', ''],
  );
  fresh();
  S.setRole('home', KRAMGASSE, T0);
  S.setRole('work', OFFICE, T0);
  for (const [p, name] of [
    [CAFE, 'Дом друзей'],
    [ZURICH, 'بيت أمي'],
    [hp('Tokyo Station', [139.7671, 35.6812]), '東京駅'],
  ] as const) {
    S.addFav(p, T0);
    S.rename(S.find(p)!.id, name);
  }
  deepEq(['дом', 'ДОМ д', 'بيت', '東京', 'дом zzz'].map(typed), ['Дом друзей', 'Дом друзей', 'بيت أمي', '東京駅', '']);
  const said: Record<string, string> = { Home: 'Zuhause', Work: 'Arbeit' },
    lang = { code: 'de', say: (t: string, cb: (t: string) => void) => cb(said[t]) };
  await withGlobals({ APP_LANG: lang }, async () => {
    deepEq(['zuhause', 'arb', 'home'].map(typed), ['Kramgasse 12', 'Wankdorf City', 'Kramgasse 12']);
    Object.assign(said, { Home: 'Дом', Work: 'عمل' });
    lang.code = 'ru';
    deepEq(['дом', 'عمل', 'zuhause'].map(typed), ['Kramgasse 12, Дом друзей', 'Wankdorf City', '']);
    const { say } = lang,
      realNow = Date.now,
      t = realNow();
    let asked = 0;
    Object.assign(lang, {
      code: 'uk',
      say: () => {
        asked++;
      },
    }); // no connection: no answer
    try {
      Date.now = () => t;
      deepEq([typed('عمل'), typed('عمل'), asked], ['', '', 2]);
      lang.say = say;
      Date.now = () => t + 11000;
      eq(typed('عمل'), 'Wankdorf City');
    } finally {
      Date.now = realNow;
    }
  });
  eq(typed('дом'), 'Дом друзей');
  recF([
    [{ k: 'p', p: ZURICH }, T0],
    [{ k: 'p', p: CAFE }, T0 + MIN],
    [{ k: 'j', from: KRAMGASSE, to: ZURICH }, T0 + 2 * MIN],
  ]);
  const nsOk =
    S.addFav(hp('Zürich HB', [8.5403, 47.3782], { origin: 'gazetteer' }), T0) &&
    rec() === 'Kramgasse 12 → Zürich HB, Café Fédéral' &&
    S.addFav(CAFE, T0) &&
    S.rename(S.find(CAFE)!.id, 'Coffee with Anna') &&
    rec() === 'Kramgasse 12 → Zürich HB' &&
    S.remove(S.find(CAFE)!.id) &&
    rec() === 'Kramgasse 12 → Zürich HB, Café Fédéral';
  const spStore = fresh(),
    spKeep =
      S.setRole('home', KRAMGASSE, T0) &&
      S.addFav(CAFE, T0 + MIN) &&
      H.record({ k: 'p', p: ZURICH }, T0) &&
      H.clear() &&
      H.count() === 0 &&
      S.count() === 2;
  const parsedSp = reload(S.SAVED_PLACES.KEY.name, spStore),
    favItem = parsedSp.items.find((e: { role: string }) => e.role === 'fav');
  const spRelOk =
    names() === 'home:Kramgasse 12, fav:Café Fédéral' &&
    parsedSp.v === 1 &&
    Object.keys(favItem).sort().join() === 'id,p,role,t' &&
    favItem.p.sub === 'Café · Bärenplatz 31' &&
    (H.rememberWhen(() => false), S.addFav(ZURICH, T0) && S.count() === 3) &&
    S.matching('home', 5).length === 1;
  fresh();
  for (let i = 0; i < S.MAX_FAVS; i++) S.addFav(ap(`Fav ${i}`, [7 + i / 100, 46]), T0 + i);
  const oneMore = ap('One more', [8, 47]);
  assert(
    renOk &&
      nsOk &&
      spKeep &&
      spRelOk &&
      S.count() === S.MAX_FAVS &&
      !S.addFav(oneMore, T0 + 99) &&
      S.setRole('home', oneMore, T0 + 99) &&
      S.count() === S.MAX_FAVS + 1,
    'S rename/reload/MAX_FAVS',
  );
  checkBad(
    S.SAVED_PLACES.KEY.name,
    [
      { id: 'a', role: 'home', t: T0, p: KRAMGASSE },
      { id: 'b', role: 'home', t: T0, p: OFFICE },
      { id: 'c', role: 'fav', t: T0, p: { ...CAFE, kind: '<img src=x>' } },
      { id: 'd', role: 'boss', t: T0, p: CAFE },
      { id: 'e', role: 'fav', t: 'x', p: CAFE },
      { id: 'a', role: 'fav', t: T0, p: ZURICH },
      { id: 'f', role: 'fav', t: T0, p: { ...KRAMGASSE, ll: [7.45121, 46.9478] } },
      { id: 'g', role: 'fav', t: T0, p: CAFE, name: 'x'.repeat(500) },
      null,
      7,
    ],
    () => assert(S.list().length === 1 && S.get('home')?.id === 'a' && S.addFav(CAFE, T0) && S.count() === 2),
    () => assert(!S.list().length && S.addFav(CAFE, T0) && S.count() === 1, 'corrupt S'),
  );
  const J = S.SAVED_JOURNEYS,
    JT0 = Date.UTC(2026, 11, 13, 8),
    JS0 = JT0 / 1000;
  type JEnd = { title: string; lngLat: [number, number]; kanteId?: string };
  const JBERN: JEnd = { title: 'Bern', lngLat: [7.4391, 46.949], kanteId: 'st:8507000' },
    JZUR: JEnd = { title: 'Zürich HB', lngLat: ZLL, kanteId: 'st:8503000' };
  const JBAS: JEnd = { title: 'Basel SBB', lngLat: [7.5895, 47.5476] },
    MID = { title: 'Olten', lngLat: [7.9077, 47.3519] as [number, number], kanteId: 'st:8500218' };
  const jtrip = (rides: string, dep = HOUR, to: JEnd = JZUR) => ({
    from: JBERN,
    to,
    mode: 'dep' as const,
    at: JS0 + dep,
    rides,
    description: `${rides} · IC 8\n…`,
  });
  const jadd = (rides: string, dep = HOUR, to: JEnd = JZUR): boolean =>
    J.add(jtrip(rides, dep, to), JS0 + dep, JS0 + dep + HOUR, JT0);
  const jadd1 = (j: Parameters<typeof J.add>[0], t = JT0) => J.add(j, JS0 + HOUR, JS0 + 2 * HOUR, t),
    jf = (j: Parameters<typeof J.find>[0]) => J.find(j, JT0);
  const jrides = (t = JT0) =>
      J.list(t)
        .map((e) => e.j.rides)
        .join(', '),
    ic1 = jtrip('st:ic|1'),
    ic2 = jtrip('st:ic|2');
  const nearJ = {
    ...ic2,
    from: { ...JBERN, title: 'Your location', lngLat: [7.43912, 46.94902] as [number, number], kanteId: undefined },
  };
  const quay = { ...ic2, from: { ...JBERN, lngLat: [7.4395, 46.9485] as [number, number] } },
    via = (stayS: number) => ({ ...ic2, via: { ...MID, stayS } });
  const atPin = (lng: number) => ({
    ...ic2,
    via: { title: 'Dropped pin', lngLat: [lng, 46.48] as [number, number], stayS: 300 },
  });
  const vPlace = {
    ...ic2,
    via: {
      title: 'Kunsthaus',
      lngLat: [7.5612345678, 46.4812345678] as [number, number],
      kanteId: 'pl:123',
      stayS: 600,
    },
  };
  assert(
    noStore(
      () =>
        !S.setRole('home', KRAMGASSE, T0) &&
        !S.addFav(CAFE, T0) &&
        !S.list().length &&
        S.find(CAFE) === null &&
        !S.matching('home', 3).length,
    ) &&
      (fresh(),
      J.count(JT0) === 0 &&
        jadd('st:ic|1', 3 * HOUR) &&
        jadd('st:ic|2') &&
        jadd('st:ic|3', 2 * HOUR, JBAS) &&
        jrides() === 'st:ic|2, st:ic|3, st:ic|1' &&
        jf(jtrip('st:ic|3', 2 * HOUR, JBAS))?.dep === JS0 + 2 * HOUR &&
        !jf(jtrip('st:ic|3', 2 * HOUR)) &&
        !jadd('st:ic|2') &&
        J.count(JT0) === 3 &&
        jf(nearJ) !== null &&
        jf(quay) !== null &&
        jf({ ...quay, from: { ...quay.from, kanteId: undefined } }) === null) &&
      jf(via(300)) === null &&
      jadd1(via(300)) &&
      jf(via(300)) !== null &&
      jf(via(1800)) === null &&
      jadd1(via(1800)) &&
      jf(ic2)?.j.via === undefined &&
      jf(atPin(7.56)) === null &&
      jadd1(atPin(7.56)) &&
      jf(atPin(7.56)) !== null &&
      jf(atPin(7.57)) === null &&
      jadd1(vPlace) &&
      jf({ ...vPlace, via: { title: 'Kunsthaus', lngLat: [7.561235, 46.481235], stayS: 600 } }) !== null &&
      jf({ ...vPlace, via: { ...vPlace.via, stayS: 300 } }) === null &&
      jf({ ...via(300), via: { title: 'Dropped pin', lngLat: MID.lngLat, stayS: 300 } }) === null &&
      jf({ ...via(300), via: { ...MID, lngLat: [7.9085, 47.3525], stayS: 300 } }) !== null &&
      J.remove(jf(jtrip('st:ic|1', 3 * HOUR))!.id, JT0) &&
      J.remove('nope', JT0) &&
      jf(jtrip('st:ic|1', 3 * HOUR)) === null &&
      (fresh(), jadd1(ic1, JT0 + 0.25) && Number.isSafeInteger(J.list(JT0)[0]?.t) && !J.list(JT0)[0]?.id.includes('.')),
    'S blocked & J CRUD/via',
  );
  const je = J.list(JT0)[0],
    lateArr = JS0 + 2 * HOUR + 600;
  const extOk =
    J.extend(je.id, lateArr, JT0) &&
    J.list(JT0)[0].arr === lateArr &&
    J.extend(je.id, JS0 + HOUR, JT0) &&
    J.list(JT0)[0].arr === lateArr &&
    J.list(JT0 + (2 * HOUR + 600 + S.KEEP_AFTER_S - 60) * 1000).length === 1;
  fresh();
  const [t1, t2] = await Promise.all(
    ['tab1', 'tab2'].map((t) => import(new URL('saved-places.ts?' + t, SRC_URL).href)),
  );
  t1.SAVED_JOURNEYS.add(ic1, JS0 + HOUR, JS0 + 2 * HOUR, JT0);
  t2.SAVED_JOURNEYS.add(jtrip('st:ic|2', 2 * HOUR), JS0 + 2 * HOUR, JS0 + 3 * HOUR, JT0);
  const jids = J.list(JT0).map((e) => e.id);
  const expOk =
    extOk &&
    jids.length === 2 &&
    jids[0] !== jids[1] &&
    (fresh(),
    !jadd('st:ic|0', -3 * HOUR) &&
      jadd('st:ic|1', -HOUR / 2) &&
      jadd('st:ic|2', -2 * HOUR) &&
      jadd('st:ic|3') &&
      jrides() === 'st:ic|2, st:ic|1, st:ic|3' &&
      jrides(JT0 + HOUR * 1000) === 'st:ic|1, st:ic|3' &&
      J.remove(J.list(JT0 + HOUR * 1000)[0].id, JT0 + HOUR * 1000) &&
      jrides(JT0) === 'st:ic|2, st:ic|3' &&
      J.gone({ arr: JS0 - S.KEEP_AFTER_S }, JT0) &&
      !J.gone({ arr: JS0 - S.KEEP_AFTER_S + 60 }, JT0));
  fresh();
  for (let i = 0; i < S.MAX_JOURNEYS; i++) jadd(`st:ic|${i}`, HOUR + i * 60);
  const maxJ = J.count(JT0) === S.MAX_JOURNEYS && !jadd('st:ic|more'),
    js = fresh();
  const keepJ =
    jadd1({ ...ic1 }) && H.record({ k: 'p', p: hp('Bern', JBERN.lngLat) }, JT0) && H.clear() && J.count(JT0) === 1;
  const parsedJ = reload(J.KEY.name, js),
    [readJ] = J.list(JT0);
  assert(
    expOk &&
      maxJ &&
      keepJ &&
      readJ?.j.description === 'st:ic|1 · IC 8\n…' &&
      readJ.arr === JS0 + 2 * HOUR &&
      parsedJ.v === 1 &&
      Object.keys(parsedJ.items[0]).sort().join() === 'arr,dep,id,j,t' &&
      (H.rememberWhen(() => false), jadd('st:ic|2', 2 * HOUR) && J.count(JT0) === 2),
    'J tabs/reload',
  );
  const okJ = { id: 'a', j: ic1, dep: JS0 + HOUR, arr: JS0 + 2 * HOUR, t: JT0 };
  checkBad(
    J.KEY.name,
    [
      okJ,
      { ...okJ, id: 'b' },
      { ...okJ, id: 'c', j: { ...ic2, rides: '' } },
      { ...okJ, id: 'd', j: { ...jtrip('st:ic|3'), description: undefined } },
      { ...okJ, id: 'e', j: { ...jtrip('st:ic|4'), from: { title: 'x', lngLat: [999, 46] } } },
      { ...okJ, id: 'f', j: 'st:ic|5' },
      { ...okJ, id: 'g', j: jtrip('st:ic|6'), arr: JS0 },
      { ...okJ, id: 'h', j: jtrip('st:ic|7'), dep: 'soon' },
      { ...okJ, id: '', j: jtrip('st:ic|8') },
      { ...okJ, id: 'i', j: jtrip('st:ic|9'), arr: 1e16 },
      { ...okJ, id: 'j', j: jtrip('st:ic|10'), dep: JS0 + 0.5 },
      { ...okJ, id: 'k', j: jtrip('st:ic|11'), t: Infinity },
      null,
      7,
    ],
    () => eq(jrides(), 'st:ic|1'),
    () => assert(!J.list(JT0).length && !jadd('st:ic|1') && J.count(JT0) === 0, 'corrupt J stays untouched'),
  );
  const OLTEN = { ...MID, stayS: 600 };
  fresh();
  assert(jadd1({ ...ic1, via: OLTEN }));
  deepEq(J.list(JT0)[0]?.j.via, OLTEN, 'saved journeys keep the entire via');
  assert(
    noStore(() => !jadd('st:ic|1') && !J.list(JT0).length && jf(ic1) === null),
    'unavailable storage',
  );
  assert(
    S.recentOf('#go=recent&id=m1abc00') === 'm1abc00' &&
      S.recentOf('#go=recent&id=') === null &&
      S.recentOf('#go=home') === null &&
      S.recentOf('#go=recent&id=a b') === null &&
      S.recentOf('#go=recent&id=abc&x=1') === null,
    'recent links',
  );
});
finish('places_storage');
