// Places, opening hours, search, shared-place, outside/shelter, store, settings,
// search-history, saved-places, saved-journeys, recent-shortcuts, and plan-origin tests.
//
//   node tools/test_places_storage.mts
import fs from 'node:fs';
import vm from 'node:vm';
import { create, fromBinary, toBinary, type DescMessage, type MessageInitShape } from '@bufbuild/protobuf';
import {
  CoordSchema, FloorSchema, LineSchema, MetaSchema, PlaceSchema, QuaySchema,
  ReverseRequestSchema, RideLegSchema, SearchRequestSchema, SearchResponseSchema,
  StopCallSchema, WalkSchema, type SearchRequest,
} from '../src/gen/kante/v1/engine_pb.js';
import { PlaceKind } from '../src/gen/kante/v1/engine_api.js';
import { CoverKind, Mode, WalkKind, pathOf, type RideLeg, type Walk } from '../src/kante-api.ts';
import { openState, parseOpeningHours, publicHoliday, todayLine, weekLines } from '../src/opening-hours.ts';
import { swissWallDate, fromSwiss } from '../src/swiss-time.ts';
import { fmtDist } from '../src/util.ts';
import { sharedIn, sharedPlace, withoutShare } from '../src/shared-place.ts';
import { outside, outsideOf, pickLessOutside, setShelter, shelterOf } from '../src/outside.ts';
import { fillText, onStreet, placeOf, withPlace } from '../src/app/search-fill.ts';
import { NEAR_PULL, nearPull, nudgeNearYou, onceEach } from '../src/app/search-rank.ts';
import { changedElsewhere, defineKey, flagKey, jsonKey, resetKeys, storedList, textKey, useBackend, type Backend } from '../src/store.ts';
import { DEFAULTS, SETTINGS_KEY, settingsCopy } from '../src/settings-store.ts';
import * as H from '../src/search-history.ts';
import type { HistoryItem, HistoryPlace } from '../src/search-history.ts';
import * as S from '../src/saved-places.ts';
import { RECENT_SHORTCUTS, recentOf, recentShortcuts } from '../src/recent-shortcuts.ts';
import { SRC_URL, assert, deepEq, eq, finish, group, loadMod, memStorage, near, test, testAsync } from './test-util.mts';

const throwingStorage: Backend = {
  getItem() { throw new Error('SecurityError'); },
  setItem() { throw new Error('QuotaExceeded'); },
  removeItem() { throw new Error('SecurityError'); },
};

// ─── Opening hours (src/opening-hours.ts) ───────────────────────────────────
group('Opening hours & place search');
test('opening hours, Swiss holidays, DST gap, weekLines & todayLine', () => {
  const at = (iso: string) => new Date(iso + 'Z');
  const zone = Intl.DateTimeFormat().resolvedOptions().timeZone;
  process.env.TZ = 'America/New_York';
  try {
    eq(openState('Mo-Su 03:00-23:00', swissWallDate(fromSwiss('2027-03-14', '02:30')))?.text, 'Closed · Opens 03:00');
  } finally {
    process.env.TZ = zone;
  }

  const shop = 'Mo-Fr 08:00-18:30; Sa 09:00-16:00; Su off';
  const hol = 'Mo-Fr 08:00-18:00; Sa 09:00-16:00; Su,PH off';
  const bar = 'Mo-Th 17:00-01:30; Fr-Sa 17:00-02:30; Su off; PH off';
  const lift = 'Mo-Sa 06:00-20:30, Su,PH 07:00-20:30';
  const club = 'Mo-Sa 17:00-02:00; Su,PH off';
  const eve = 'Mo-Fr 08:00-18:30; Sa,PH -1 day 07:30-17:00; Su,PH off';
  const cases: [string, string, string | null][] = [
    [shop, '2026-11-25T10:00', 'Open · Closes 18:30'],
    [shop, '2026-11-25T19:00', 'Closed · Opens tomorrow 08:00'],
    [shop, '2026-11-28T17:00', 'Closed · Opens Mon 08:00'],
    [shop, '2026-11-25T07:00', 'Closed · Opens 08:00'],
    ['24/7', '2026-11-25T03:00', 'Open 24 hours'],
    ['Mo-Su 00:00-24:00', '2026-11-25T03:00', 'Open 24 hours'],
    ['Fr-Sa 18:00-02:00', '2026-11-28T01:00', 'Open · Closes 02:00'],
    ['Mo-Fr 11:30-14:00,18:00-22:00', '2026-11-25T15:00', 'Closed · Opens 18:00'],
    [hol, '2026-11-25T10:00', 'Open · Closes 18:00'],
    [hol, '2026-12-25T10:00', 'Closed'],
    [hol, '2026-12-24T19:00', 'Closed'],
    [hol, '2026-04-03T10:00', null],
    ['Mo-Su,PH 08:00-20:00', '2026-04-03T10:00', 'Open · Closes 20:00'],
    ['Mo-Sa 18:00-02:00; PH off', '2026-04-04T01:00', null],
    ['Mo-Sa 18:00-02:00; PH off', '2026-04-04T03:00', 'Closed · Opens 18:00'],
    ['Su,PH 10:00-17:00', '2026-08-01T11:00', 'Open · Closes 17:00'],
    ['Mo-Fr 07:30-19:00, Th 07:30-21:00, Sa 07:30-17:00', '2026-11-26T10:00', 'Open · Closes 21:00'],
    ['Mo-Fr 08:00-21:00; Su,PH 10:00-20:00; Sa 08:00-20:00', '2026-08-01T09:00', null],
    ['Sa 08:00-20:00; Su,PH 10:00-20:00', '2026-08-01T09:00', 'Closed · Opens 10:00'],
    ['Mo-Sa 00:00-24:00; Su,PH 10:00-24:00', '2027-01-01T23:00', 'Open'],
    ['Fr 10:00-16:00; PH off', '2026-12-24T17:00', 'Closed'],
    ['Tu-Su 10:00-17:00; PH off', '2026-04-05T11:00', null],
    [bar, '2026-12-25T00:15', null],
    [bar, '2026-12-24T23:45', 'Open'],
    [bar, '2026-12-25T03:00', 'Closed'],
    [bar, '2026-11-26T00:15', 'Open · Closes 01:30'],
    [lift, '2026-12-25T06:30', null],
    [lift, '2026-11-27T06:30', 'Open · Closes 20:30'],
    ['Mo-Fr 09:00-12:00; 13:00-16:00; Sa-Su off; PH off', '2026-11-23T10:00', null],
    ['Sa 16:00-03:00, Su 01:00-04:00', '2026-11-28T23:00', 'Open · Closes 04:00'],
    ['Sa 16:00-03:00, Su 01:00-04:00', '2026-11-29T00:30', 'Open · Closes 04:00'],
    [club, '2026-11-28T23:00', 'Open · Closes 02:00'],
    [club, '2026-11-29T00:30', 'Open · Closes 02:00'],
    ['Sa 18:00-05:00; Su 01:00-03:00', '2026-11-29T01:30', 'Open · Closes 05:00'],
    ['Mo-Th 18:00-03:00; Fr 08:00-18:00; PH 00:00-02:00', '2026-12-25T01:00', 'Open'],
    ['Mo-Su 00:00-24:00; PH off', '2026-12-21T10:00', 'Open · Closes Fri 00:00'],
    ['Mo-Fr 17:00-07:00; Sa-Su, PH 00:00-24:00', '2026-11-28T10:00', 'Open · Closes Mon 00:00'],
    ['PH 10:00-16:00; Mo-Fr 08:00-18:00; PH off', '2026-12-25T10:00', 'Closed · Opens Mon 08:00'],
    [', Mo-Fr 08:00-18:00', '2026-11-25T10:00', null],
    ['Fr 24:00-05:00', '2026-11-26T10:00', null],
    ['Sa 09:00-16:00', '2026-11-28T17:00', 'Closed · Opens Sat 09:00'],
    ['PH +2 days 08:00-17:00', '2026-11-25T10:00', null],
    ['Mo-Fr 16:00+', '2026-11-25T10:00', null],
    ['Mo-Fr 08:00-12:99', '2026-11-25T10:00', null],
    ['Su[1] 10:00-16:00', '2026-11-25T10:00', null],
    [eve, '2026-12-24T10:00', 'Open · Closes 17:00'],
    [eve, '2026-12-23T10:00', 'Open · Closes 18:30'],
    [eve, '2026-07-31T18:00', 'Closed · Opens Mon 08:00'],
    [eve, '2026-04-02T10:00', null],
    ['sunrise-sunset', '2026-11-25T10:00', null],
  ];
  for (const [spec, iso, want] of cases) eq(openState(spec, at(iso))?.text ?? null, want, `${spec} @ ${iso}`);
  eq(openState(hol, at('2026-05-14T10:00'))?.open, false);
  eq(parseOpeningHours(''), null);

  for (const [iso, want] of [
    ['2026-04-05T12:00', 'some'], ['2026-04-06T12:00', 'some'], ['2027-05-06T12:00', 'all'],
    ['2026-09-10T12:00', 'some'], ['2026-09-21T12:00', 'some'], ['2026-09-20T12:00', 'some'],
    ['2026-09-14T12:00', ''], ['2026-05-25T12:00', 'some'], ['2026-06-04T12:00', 'some'],
    ['2026-05-24T12:00', 'some'], ['2026-04-02T12:00', ''], ['2026-04-09T12:00', 'some'],
    ['2027-04-01T12:00', 'some'], ['2027-04-08T12:00', ''],
  ] as const) eq(publicHoliday(at(iso)), want, iso);

  assert(weekLines(hol).length === 8 && weekLines(hol)[7] === 'Public holidays: Closed' && weekLines(shop).length === 7, 'weekLines holiday row');
  eq(weekLines('Mo-Fr 07:30-19:00, Th 07:30-21:00, Sa 07:30-17:00')[3], 'Thursday: 07:30–21:00');
  const rules = weekLines('Mo-Fr 11:00-14:00, Sa 17:00-00:30, Mo-Fr 17:00-23:00; Su off');
  assert(rules[0] === 'Monday: 11:00–14:00, 17:00–23:00' && rules[5] === 'Saturday: 17:00–00:30', 'comma rules');
  eq(weekLines('Tu-Fr 11:30-14:00, 18:00-23:00; Sa, Su 18:00-23:00')[6], 'Sunday: 18:00–23:00');
  const eveW = weekLines(eve);
  assert(
    eveW.length === 9 && eveW[5] === 'Saturday: 07:30–17:00'
      && eveW[7] === 'Public holidays: Closed' && eveW[8] === 'Day before a public holiday: 07:30–17:00',
    'eve weekLines',
  );
  assert(weekLines(shop)[0] === 'Monday: 08:00–18:30' && weekLines(shop)[6] === 'Sunday: Closed', 'shop weekLines');
  assert(
    todayLine(weekLines(hol), at('2026-12-25T10:00')) === 7 && todayLine(weekLines(hol), at('2026-11-25T10:00')) === 2
      && todayLine(weekLines(shop), at('2026-12-25T10:00')) === 4,
    'todayLine hol',
  );
  assert(
    todayLine(weekLines(hol), at('2026-04-03T10:00')) === -1
      && todayLine(weekLines('Mo-Su,PH 08:00-20:00'), at('2026-04-03T10:00')) === 4,
    'todayLine Good Friday',
  );
  assert(
    todayLine(eveW, at('2026-12-24T10:00')) === 8 && todayLine(eveW, at('2026-12-25T10:00')) === 7
      && todayLine(eveW, at('2026-04-02T10:00')) === -1 && todayLine(eveW, at('2026-12-23T10:00')) === 2,
    'todayLine eve',
  );
});

await testAsync('PlaceSearch: Photon, OSM API, Kante engine, Wikidata photos, open-now & distance', async () => {
  const g = globalThis as unknown as Record<string, unknown>;
  const prevFetch = g.fetch, store = memStorage();
  g.window = globalThis;
  g.location = { search: '' };
  g.localStorage = store;

  let calls: { url: string; method: string }[] = [], features: string[] = [], engineDown = false;
  const searches: SearchRequest[] = [];
  const ll7 = (lng: number, lat: number) => create(CoordSchema, { lonE7: Math.round(lng * 1e7), latE7: Math.round(lat * 1e7) });
  const pharmacy = (id: number, name: string, lng: number, extra: MessageInitShape<typeof PlaceSchema> = {}) => create(PlaceSchema, {
    id: `poi:${id}`, kind: PlaceKind.POI, name, detail: 'Pharmacy · Marktgasse 2, Bern', pos: ll7(lng, 46.948),
    icon: 'pharmacy', category: 'Pharmacy', tag: 'amenity:pharmacy', prominence: 30, ...extra,
  });
  let byTag = [
    pharmacy(4, 'Pharmacy', 7.4484, { prominence: 2 }),
    pharmacy(8, 'Apotheke Bubenberg', 7.4494, {
      info: {
        openingHours: 'Mo-Su 08:00-20:00', website: 'bubenberg.ch', image: 'https://commons.wikimedia.org/x.jpg',
        phone: '+41 31 000 00 00', wheelchair: 'yes', wikidata: 'Q1',
      },
      prominence: 54,
    }),
    pharmacy(12, 'Pharmacy (Amavita)', 7.4479, { prominence: 5 }),
    pharmacy(16, 'Apotheke Weit', 7.4534),
  ];
  const PHOTON = {
    features: [{
      geometry: { coordinates: [7.447, 46.948] },
      properties: {
        osm_type: 'N', osm_id: 1, osm_key: 'amenity', osm_value: 'pharmacy',
        name: 'Apotheke Zytglogge', countrycode: 'CH', street: 'Kramgasse', housenumber: '1', city: 'Bern',
      },
    }],
  };
  const frame = (flag: number, b: Uint8Array) => {
    const out = new Uint8Array(5 + b.length);
    out[0] = flag;
    new DataView(out.buffer).setUint32(1, b.length);
    out.set(b, 5);
    return out;
  };
  const engineAnswer = (method: string, body: Uint8Array): [DescMessage, object] | null => {
    const msg = body.subarray(5);
    if (method === 'GetMeta') return [MetaSchema, create(MetaSchema, { features })];
    if (method === 'Search') {
      const q = fromBinary(SearchRequestSchema, msg);
      searches.push(q);
      return [SearchResponseSchema, create(SearchResponseSchema, {
        results: q.tags.length ? byTag : [
          create(PlaceSchema, { id: 'st:1', kind: PlaceKind.STATION, name: 'Bern', pos: ll7(7.439, 46.949) }),
          pharmacy(20, 'Apotheke Zytglogge', 7.447, { detail: 'Pharmacy · Kramgasse 1, Bern', info: { cuisine: '' } }),
        ],
      })];
    }
    if (method === 'Reverse') {
      const pos = fromBinary(ReverseRequestSchema, msg).pos!;
      if (pos.lonE7 === 91750000) return [PlaceSchema, create(PlaceSchema, { id: 'coord:2', kind: PlaceKind.COORD, name: 'Pinned location', pos })];
      if (pos.lonE7 === 74400000) {
        return [PlaceSchema, create(PlaceSchema, { id: 'coord:3', kind: PlaceKind.COORD, name: 'Studio 2.1', distM: 5, tag: 'amenity:studio', pos })];
      }
      return [PlaceSchema, pos.lonE7 === 74474000
        ? create(PlaceSchema, { id: 'coord:1', kind: PlaceKind.COORD, name: 'Kramgasse 12.1', distM: 20, pos })
        : create(PlaceSchema, { id: 'poi:9', kind: PlaceKind.POI, name: 'Bärenpark', distM: 120, pos })];
    }
    return null;
  };

  g.fetch = async (input: string, init: RequestInit = {}) => {
    const url = String(input);
    calls.push({ url, method: init.method || 'GET' });
    const okJson = (data: unknown) => ({ ok: true, status: 200, json: async () => data });
    const rpc = /\/kante\.v1\.Engine\/(\w+)$/.exec(url);
    if (rpc) {
      const headers = { 'content-type': 'application/grpc-web+proto' };
      const a = engineDown ? null : engineAnswer(rpc[1], new Uint8Array(init.body as ArrayBuffer));
      if (!a) return new Response(null, { status: 200, headers: { ...headers, 'grpc-status': '14', 'grpc-message': 'down' } });
      const body = new Uint8Array([...frame(0, toBinary(a[0], a[1] as never)), ...frame(0x80, new TextEncoder().encode('grpc-status: 0\r\n'))]);
      return new Response(body, { status: 200, headers });
    }
    if (url.includes('photon.komoot.io')) return okJson(PHOTON);
    if (url.includes('api.openstreetmap.org/api/0.6/ways')) return { ok: false, status: 404, json: async () => null };
    if (url.includes('api.openstreetmap.org')) {
      return okJson({ elements: [{ type: 'node', id: 1, tags: { opening_hours: 'Mo-Su 08:00-20:00', phone: '+41 31 311 11 11', wheelchair: 'yes' } }] });
    }
    if (url.includes('wikidata.org')) {
      return okJson({ entities: { Q5: { claims: { P18: [{ mainsnak: { datavalue: { value: 'Apotheke Weit.jpg' } } }] } } } });
    }
    return okJson({});
  };

  try {
    const center: LngLat = [7.4474, 46.948], origin: LngLat = [7.44, 46.95];
    const { PlaceSearch, splitOpenNow, openFirst, nearestPool } = await loadMod('places.ts', SRC_URL);
    const { KANTE } = await loadMod('engine.ts', SRC_URL);
    await KANTE.ready();
    const engineCalls = () => calls.filter((c) => c.url.includes('/kante.v1.Engine/') && !c.url.endsWith('/GetMeta'));

    // Photon path
    calls = [];
    let a = await PlaceSearch.search('apotheke', { center, origin });
    assert(
      calls.length > 0 && calls.every((c) => c.url.includes('photon.komoot.io')) && a.category === 'Pharmacies'
        && a.results[0]?.id === 'osm:N1' && a.results[0].source === 'osm' && a.results[0].kind === 'health',
      'Photon category',
    );
    calls = [];
    a = await PlaceSearch.search('Zytglogge', { center, origin });
    assert(calls.length === 1 && calls[0].url.includes('photon.komoot.io/api/?') && a.category === null && a.results.length === 1, 'Photon name');
    a = await PlaceSearch.search('pharmacy open now', { center, origin });
    assert(a.openNow && a.category === 'Pharmacies' && PlaceSearch.attribution === 'Places © OpenStreetMap contributors', 'openNow & attribution');

    // OSM details & reverse
    calls = [];
    const osm = await PlaceSearch.details({ title: 'Apotheke Zytglogge', id: 'osm:N1', lngLat: [7.447, 46.948] });
    assert(
      calls.some((c) => c.url.includes('api.openstreetmap.org')) && osm.phone === '+41 31 311 11 11'
        && osm.weekHours[0] === 'Monday: 08:00–20:00' && osm.wheelchair === 'Wheelchair accessible' && osm.open,
      'OSM details',
    );
    const row = await PlaceSearch.details({ title: 'Bar', info: { openingHours: 'Mo-Su 17:00-sunset', website: 'bar.ch' } });
    assert(row.weekHours.length === 0 && row.hoursText === 'Mo-Su 17:00-sunset' && row.open === null && row.website === 'https://bar.ch', 'unparseable hours');
    const pic = await PlaceSearch.details({ title: 'Kiosk', info: {}, photo: 'https://example.org/logo.png', photoIsLogo: true });
    assert(pic.photos.length === 1 && pic.photos[0].url === 'https://example.org/logo.png' && pic.photos[0].logo, 'logo photo');
    calls = [];
    await PlaceSearch.enrich([{
      title: 'Bahnhof', subtitle: '', category: '', address: '', kind: 'other',
      lngLat: [7.44, 46.95], origin: 'place', source: 'osm', id: 'osm:W5', distance: null,
    }]);
    assert(calls.some((c) => c.url.includes('api.openstreetmap.org')) && !calls.some((c) => c.url.includes('overpass')), 'no overpass');
    calls = [];
    assert((await PlaceSearch.reverse(center))?.title !== undefined && calls.every((c) => c.url.includes('photon.komoot.io')), 'reverse via Photon');

    // Engine path
    features = ['search-tags', 'reverse-poi'];
    await KANTE.ready(true);
    calls = [];
    searches.length = 0;
    a = await PlaceSearch.search('apotheke', { center, origin: center });
    const q = searches[0];
    assert(!calls.some((c) => /photon|openstreetmap|wikidata/.test(c.url)) && engineCalls().length === 2, 'engine only');
    assert(
      JSON.stringify(q?.tags) === '["amenity:pharmacy","shop:chemist"]' && q.radiusM === 1500
        && q.limit === 40 && q.named === 40 && q.q === '' && !q.within,
      'tag query',
    );
    const best = a.results.find((r: { title: string }) => r.title === 'Apotheke Bubenberg');
    assert(
      a.category === 'Pharmacies' && best?.id === 'poi:8' && best.kind === 'health' && best.address === 'Marktgasse 2, Bern'
        && best.category === 'Pharmacy' && best.hours === 'Mo-Su 08:00-20:00' && best.website === 'https://bubenberg.ch'
        && best.photo === 'https://commons.wikimedia.org/x.jpg' && best.phone === '+41 31 000 00 00'
        && best.wheelchair === 'yes' && best.score === 5.4 && best.details === true && best.openNow != null,
      'engine details',
    );
    assert(
      JSON.stringify(a.results.map((r: { id: string }) => r.id)) === '["poi:8","poi:12","poi:4","poi:16"]'
        && a.results[1].unnamed && a.results[2].unnamed && !a.results[0].unnamed,
      'unnamed penalty',
    );
    assert(searches.length === 2 && searches[1].radiusM === 6000 && searches[1].tags.length === 2, 'widened to 6km');
    byTag = [...byTag, ...[30, 31, 32].map((i) => pharmacy(i, `Apotheke ${i}`, 7.45))];
    searches.length = 0;
    await PlaceSearch.search('pharmacy', { center: [7.46, 46.95], origin: center });
    eq(searches.length, 2);
    byTag = [...byTag, pharmacy(33, 'Apotheke 33', 7.45)];
    searches.length = 0;
    await PlaceSearch.search('pharmacy', { center: [7.48, 46.95], origin: center });
    eq(searches.length, 1);
    calls = [];
    await PlaceSearch.search('apotheke', { center: [7.46, 46.95], origin: center });
    eq(engineCalls().length, 0);
    searches.length = 0;
    await PlaceSearch.search('apotheke', { center, origin: center, bbox: [7.44, 46.94, 7.46, 46.96] });
    assert(
      searches.length === 1 && !!searches[0].within && searches[0].radiusM == null
        && Math.abs(searches[0].within!.southWest!.lonE7 - 74400000) < 2,
      'bbox search',
    );
    searches.length = 0;
    a = await PlaceSearch.search('Zytglogge', { center, origin: center });
    assert(
      searches[0]?.q === 'Zytglogge' && searches[0].limit === 30 && !searches[0].tags.length
        && a.category === null && a.results.length === 1 && a.results[0].id === 'poi:20',
      'name search',
    );
    calls = [];
    const card = await PlaceSearch.details({
      title: 'Migros', id: 'poi:30', info: { wikidata: 'Q2', brandWikidata: 'Q3', logo: 'https://commons.wikimedia.org/logo.svg' },
    });
    assert(
      calls.length === 1 && calls[0].url.includes('wikidata.org') && card.photos.length === 1
        && card.photos[0].logo && card.photos[0].url.endsWith('logo.svg'),
      'wikidata fallback logo',
    );
    calls = [];
    eq((await PlaceSearch.reverse(center))?.title, 'Kramgasse 12');
    assert((await PlaceSearch.reverse([7.45, 46.95]))?.title === 'Near Bärenpark' && !calls.some((c) => c.url.includes('photon')), 'Near Bärenpark');
    assert((await PlaceSearch.reverse([7.45, 46.95], { via: 'photon' }))?.title !== undefined && calls.some((c) => c.url.includes('photon')), 'via photon');
    calls.length = 0;
    assert((await PlaceSearch.reverse([9.175, 47.66]))?.title !== 'Pinned location' && calls.some((c) => c.url.includes('photon')), 'outside border fallback');
    eq((await PlaceSearch.reverse([7.44, 46.95]))?.title, 'Studio 2.1');

    // Wikidata enrich & search-pictures feature
    const engineRow = (id: string, wikidata: string, photo = '') => ({
      title: id, subtitle: '', category: 'Pharmacy', address: '', kind: 'health', lngLat: center,
      origin: 'place', source: 'osm', id, distance: null, details: true, photo, score: 1, info: { wikidata },
    });
    let rows = [engineRow('poi:40', 'Q5'), engineRow('poi:41', 'Q6', 'https://commons.wikimedia.org/y.jpg'), engineRow('poi:42', 'Q7')];
    assert(PlaceSearch.wantsDetails(rows), 'wantsDetails');
    calls = [];
    await PlaceSearch.enrich(rows);
    const asked = calls.filter((c) => c.url.includes('wikidata.org'));
    assert(asked.length === 1 && asked[0].url.endsWith('ids=Q5|Q7') && !calls.some((c) => c.url.includes('openstreetmap')), 'batch wikidata');
    assert(rows[0].photo.includes('Apotheke%20Weit.jpg') && rows[0].score === 3 && rows[2].photo === '' && rows[1].photo.endsWith('y.jpg'), 'photo score');
    features = ['search-tags', 'reverse-poi', 'search-pictures'];
    await KANTE.ready(true);
    rows = [engineRow('poi:43', 'Q8')];
    calls = [];
    assert(!PlaceSearch.wantsDetails(rows) && (await PlaceSearch.enrich(rows))[0].photo === '' && !calls.length, 'search-pictures skips wikidata');
    const card2 = await PlaceSearch.details({ title: 'Coop', id: 'poi:31', info: { wikidata: 'Q9', logo: 'https://commons.wikimedia.org/coop.svg' } });
    assert(!calls.length && card2.photos[0]?.logo, 'card2 logo');
    const card3 = await PlaceSearch.details({ title: 'Brunnen', id: 'poi:32', info: { wikidata: 'Q10', brandWikidata: 'Q11' } });
    rows = [engineRow('poi:44', 'Q10')];
    assert(
      !calls.length && !card3.photos.length && !PlaceSearch.wantsDetails(rows)
        && (await PlaceSearch.enrich(rows))[0].photo === '' && !calls.length,
      'no picture',
    );

    const poolInput = [
      ...Array.from({ length: 4 }, (_, i) => ({ id: `u${i}`, lngLat: [7.4474 + 0.0001 * i, 46.948] as LngLat, unnamed: true })),
      { id: 'n1', lngLat: [7.4527, 46.948] as LngLat }, { id: 'n2', lngLat: [7.4554, 46.948] as LngLat },
    ];
    eq(JSON.stringify(nearestPool(poolInput, center, 3).map((r: { id: string }) => r.id)), '["u0","u1","u2","n1","n2"]');
    assert(PlaceSearch.matchCategory('polizeiposten') === 'Police' && PlaceSearch.matchCategory('gendarmerie') === 'Police', 'Police aliases');
    engineDown = true;
    calls = [];
    a = await PlaceSearch.search('apotheke', { center: [7.4, 46.9], origin: center });
    assert(a.results[0]?.id === 'osm:N1' && calls.some((c) => c.url.includes('photon.komoot.io')), 'engine down -> Photon');
    engineDown = false;

    deepEq(splitOpenNow('Apotheke jetzt geöffnet'), ['apotheke', true]);
    deepEq(splitOpenNow('pharmacie ouvert'), ['pharmacie', true]);
    deepEq(splitOpenNow('Open Air Kino'), ['Open Air Kino', false]);
    deepEq(openFirst([{ openNow: false, n: 1 }, { openNow: null, n: 2 }, { openNow: true, n: 3 }]).map((r: { n: number }) => r.n), [3, 2]);
    eq([3, 994, 995, 999, 999.9, 1000, 1049, 1051].map(fmtDist).join(', '), '10 m, 990 m, 1.0 km, 1.0 km, 1.0 km, 1.0 km, 1.0 km, 1.1 km');
    eq(
      [945, 949, 950, 951, 1049, 1051, 9949, 9950, 12400].map(PlaceSearch.formatDistance).join(', '),
      '950 m, 950 m, 1.0 km, 1.0 km, 1.0 km, 1.1 km, 9.9 km, 10 km, 12 km',
    );
  } finally {
    g.fetch = prevFetch;
    delete g.localStorage;
    delete g.location;
    delete g.window;
  }
});

// ─── Shared place, search-fill, search-rank & plan-origin ───────────────────
group('Shared places, search-fill, search-rank & plan-origin');
await testAsync('sharedPlace, sharedIn, withoutShare, fillText, nudgeNearYou, planOrigin & ownEnds', async () => {
  const nearPt = (a: [number, number] | undefined, lng: number, lat: number) => {
    assert(a && Math.abs(a[0] - lng) < 1e-4 && Math.abs(a[1] - lat) < 1e-4, `${a} != ${lng},${lat}`);
  };
  const gPlace = 'https://www.google.com/maps/place/Kunsthaus+Z%C3%BCrich/@47.3705,8.5450,17z/'
    + 'data=!3m1!4b1!4m6!3m5!1s0x47900aa5e2f4e1b5:0x2b0c1e8b8f1d5f36!8m2!3d47.3702!4d8.5486!16s%2Fm%2F02r_3k';
  const aPlace = 'https://maps.apple.com/place?address=Heimplatz%201,%208001%20Z%C3%BCrich&coordinate=47.370216%2C8.548619&name=Kunsthaus%20Z%C3%BCrich';
  for (const [inp, lng, lat, name] of [
    [{ text: 'geo:47.3769,8.5417' }, 8.5417, 47.3769, undefined],
    [{ text: 'geo:0,0?q=47.3702,8.5486(Kunsthaus Zürich)' }, 8.5486, 47.3702, 'Kunsthaus Zürich'],
    [{ title: 'Zürich HB', url: 'https://www.google.com/maps/place/Z%C3%BCrich+HB/@47.3779,8.5402,17z/data=!3m1' }, 8.5402, 47.3779, 'Zürich HB'],
    [{ text: 'https://maps.google.com/?q=46.9480,7.4474' }, 7.4474, 46.948, undefined],
    [{ url: 'https://www.openstreetmap.org/?mlat=46.2044&mlon=6.1432#map=17/46.2044/6.1432' }, 6.1432, 46.2044, undefined],
    [{ text: '47°22\'36.8"N 8°32\'30.1"E\nhttps://maps.app.goo.gl/x' }, 8.541694, 47.376889, undefined],
    [{ text: 'Meet me here: 47.0502, 8.3093 at 14:30' }, 8.3093, 47.0502, undefined],
    [{ url: gPlace }, 8.5486, 47.3702, 'Kunsthaus Zürich'],
    [{ text: 'https://www.google.com/maps/search/?api=1&query=47.3769%2C%208.5417' }, 8.5417, 47.3769, undefined],
    [{ text: 'https://maps.google.com/?q=47.3769,+8.5417' }, 8.5417, 47.3769, undefined],
    [{ text: 'https://maps.google.com/?q=loc:47.37,8.54' }, 8.54, 47.37, undefined],
    [{ text: 'https://maps.google.com/?q=loc:47.3769+8.5417' }, 8.5417, 47.3769, undefined],
    [{ url: aPlace }, 8.548619, 47.370216, 'Kunsthaus Zürich'],
    [{ url: 'https://osmand.net/go.html?lat=47.3702&lon=8.5486' }, 8.5486, 47.3702, undefined],
    [{ url: 'https://osmand.net/map?pin=47.37,8.54' }, 8.54, 47.37, undefined],
    [{ url: 'https://www.openstreetmap.org/#map=17.5/47.3702/8.5486' }, 8.5486, 47.3702, undefined],
    [{ text: '47°22’36.8”N 8°32’30.1”E' }, 8.541694, 47.376889, undefined],
  ] as [{ text?: string; title?: string; url?: string }, number, number, string | undefined][]) {
    const p = sharedPlace(inp);
    nearPt(p?.at, lng, lat);
    if (name !== undefined) eq(p?.name, name);
  }
  const khMulti = 'Kunsthaus Zürich\nHeimplatz 1, 8001 Zürich, Switzerland\nhttps://maps.app.goo.gl/AbCdEf123';
  for (const [inp, want] of [
    [{ text: 'geo:0,0?q=Heimplatz+1,+8001+Z%C3%BCrich' }, { q: 'Heimplatz 1, 8001 Zürich' }],
    [{ text: 'geo:0,0?z=17&q=Bahnhofstrasse%201%2C%20Z%C3%BCrich' }, { q: 'Bahnhofstrasse 1, Zürich' }],
    [{ text: 'geo:0,0' }, null],
    [{ text: khMulti }, { q: 'Heimplatz 1, 8001 Zürich', name: 'Kunsthaus Zürich' }],
    [{ text: 'https://www.google.com/maps/search/?api=1&query=Bundesplatz+3+Bern' }, { q: 'Bundesplatz 3 Bern' }],
    [{ text: 'Bern 14.30, 12.50 CHF' }, { q: 'Bern 14.30, 12.50 CHF' }],
    [{ text: 'Spitalgasse 4, 3011 Bern' }, { q: 'Spitalgasse 4, 3011 Bern' }],
    [{ text: 'Zytglogge' }, { q: 'Zytglogge' }],
    [{ text: 'Café 3 Könige' }, { q: 'Café 3 Könige' }],
    [{ text: 'Bundesplatz 3, 3005 Bern:https://maps.app.goo.gl/x' }, { q: 'Bundesplatz 3, 3005 Bern' }],
    [{ text: 'https://maps.app.goo.gl/AbCdEf123' }, null],
    [{}, null],
    [{ text: 'Meet @14.30, 1204 Genève' }, { q: 'Meet @14.30, 1204 Genève' }],
    [{ text: 'Treffpunkt @19.30, 15. Mai, Kramgasse 12, 3011 Bern' }, { q: 'Kramgasse 12, 3011 Bern' }],
    [{ text: 'Bahnhofstrasse 1\n3011 Bern' }, { q: 'Bahnhofstrasse 1, 3011 Bern' }],
    [{ text: 'Kunsthaus Zürich\nHeimplatz 1\n8001 Zürich\nSwitzerland' }, { q: 'Heimplatz 1, 8001 Zürich', name: 'Kunsthaus Zürich' }],
    [{ text: 'Café Bar 1900\nRue du Rhône 42, 1204 Genève\nhttps://maps.app.goo.gl/xyz' }, { q: 'Rue du Rhône 42, 1204 Genève', name: 'Café Bar 1900' }],
    [{ text: 'Rue de Carouge 42 bis\n1205 Genève' }, { q: 'Rue de Carouge 42 bis, 1205 Genève' }],
    [{ text: 'Seestrasse 12-14\n8002 Zürich' }, { q: 'Seestrasse 12-14, 8002 Zürich' }],
    [{ text: 'Hauptstrasse 12/14\n4500 Solothurn' }, { q: 'Hauptstrasse 12/14, 4500 Solothurn' }],
    [{ text: 'Salle communale\n6, Place du Petit-Saconnex\n1209 Genève' }, { q: 'Place du Petit-Saconnex 6, 1209 Genève', name: 'Salle communale' }],
    [{ text: 'Kunsthaus Zürich, Heimplatz 1, 8001 Zürich' }, { q: 'Heimplatz 1, 8001 Zürich', name: 'Kunsthaus Zürich' }],
    [{ text: 'geo:47.3702,8.5486?q=Kunsthaus+Z%C3%BCrich' }, { at: [8.5486, 47.3702], name: 'Kunsthaus Zürich' }],
    [{ text: 'geo:47.3702,8.5486?q=Kunsthaus Zürich' }, { at: [8.5486, 47.3702], name: 'Kunsthaus Zürich' }],
    [{ url: 'https://maps.apple.com/?address=Bundesplatz%203,%203005%20Bern' }, { q: 'Bundesplatz 3, 3005 Bern' }],
    [{ text: 'Location: geo:47.3769,8.5417?z=17' }, { at: [8.5417, 47.3769] }],
    [{ text: 'location: https://maps.google.com/?q=47.3769,8.5417' }, { at: [8.5417, 47.3769] }],
    [{ url: 'https://maps.app.goo.gl/AbCdEf123', text: 'https://www.google.com/maps/search/?api=1&query=Bundesplatz+3+Bern' }, { q: 'Bundesplatz 3 Bern' }],
  ] as [{ text?: string; url?: string }, unknown][]) deepEq(sharedPlace(inp), want);
  assert((sharedPlace({ text: 'x'.repeat(500) })?.q ?? '').length <= 120, 'truncated');
  for (const u of [
    'https://www.immoscout24.ch/search?q=3,5-Zimmer+Bern', 'https://example.ch/?q=12,50+CHF',
    'https://example.ch/?q=3.5,4.5-Zimmer+Bern', 'https://example.ch/?q=12.50,13.20+CHF',
  ]) eq(sharedPlace({ text: u })?.at, undefined);
  for (const text of ['-'.repeat(100_000) + 'x', ', '.repeat(50_000) + 'Switzerland!']) {
    const t = performance.now();
    sharedPlace({ text });
    assert(performance.now() - t < 500, 'no ReDoS');
  }
  deepEq(sharedIn('#go=share&text=geo%3A47.1%2C8.2', ''), { title: null, text: 'geo:47.1,8.2', url: null });
  deepEq(sharedIn('', '?title=Zytglogge&text=&url=https%3A%2F%2Fexample.ch'), { title: 'Zytglogge', text: '', url: 'https://example.ch' });
  assert(sharedIn('#settings', '?lang=de') === null && sharedIn('#go=shared', '') === null && sharedIn('#go=share2&text=Bern', '') === null, 'non-shares');
  eq(sharedIn('#go=share&text=Z%C3%BCrich', '?text=Bern')?.text, 'Zürich');
  eq(withoutShare('?text=Bern'), '');
  eq(withoutShare('?title=a&text=b&url=c'), '');
  eq(withoutShare('?lang=de&text=b'), '?lang=de');
  eq(withoutShare('?debug&a=%20'), '?debug&a=%20');

  // search-fill
  for (const [label, kind, typed, want] of [
    ['Kramgasse 12', 'address', 'kramg', 'Kramgasse '], ['Kramgasse 12a', 'address', 'kramg', 'Kramgasse '],
    ['Route de Berne 12bis', 'address', 'route de b', 'Route de Berne '], ['Via Cantonale 3/5', 'address', 'via cant', 'Via Cantonale '],
    ['Bahnhofstrasse 7-9', 'address', 'bahnhofs', 'Bahnhofstrasse '], ['Bundesgasse 3.1', 'address', 'bundesg', 'Bundesgasse '],
    ['Avenue du 24-Janvier 3', 'address', 'avenue du', 'Avenue du 24-Janvier '], ['  Kramgasse   12 ', 'address', 'k', 'Kramgasse '],
    ['Seestrasse 12/14/16', 'address', 'sees', 'Seestrasse '], ['Dammweg 29,31', 'address', 'dammw', 'Dammweg '],
    ['Bahnhofstrasse 12a-c', 'address', 'bahnh', 'Bahnhofstrasse '], ['Seestrasse 12a/b', 'address', 'sees', 'Seestrasse '],
    ['Rue de Lyon 12quater', 'address', 'rue de l', 'Rue de Lyon '], ['Rue de Lyon 12 bis', 'address', 'rue de l', 'Rue de Lyon '],
    ['Via S. Gottardo 2b', 'address', 'via s', 'Via S. Gottardo '], ['D4 5', 'address', 'd4', 'D4 '],
    ['Rue du 31-Décembre 5', 'address', 'rue du 31', 'Rue du 31-Décembre '], ['Rue du 31-Décembre 5', 'address', 'rue du 3', 'Rue du 31-Décembre '],
    ['Rue du 31-Décembre 5', 'address', 'rue du 31-décembre 3', 'Rue du 31-Décembre 5 '],
    ['Kramgasse 12', 'address', 'kramgasse 1', 'Kramgasse 12 '], ['Kramgasse 12', 'address', '3011 kram', 'Kramgasse 12 '],
    ['Kramgasse', 'address', 'kramg', 'Kramgasse '], ['Rue du 1 Mai', 'address', 'rue du', 'Rue du 1 Mai '],
    ['Route 12 Sud', 'address', 'route', 'Route 12 Sud '], ['Avenue du 1er', 'address', 'avenue', 'Avenue du 1er '],
    ['12', 'address', '', '12 '], ['Bern Bahnhof', 'station', 'bern b', 'Bern Bahnhof '],
    ['Migros Marktgasse 3', 'shop', 'migros', 'Migros Marktgasse 3 '], ['Tram 9', 'other', 't', 'Tram 9 '], ['', 'address', 'kram', 'kram'],
  ] as const) eq(fillText(label, kind, typed), want);
  eq(placeOf('address', '8001 Zürich'), '8001 Zürich');
  eq(placeOf('address', ' 3011  Bern '), '3011 Bern');
  assert(
    placeOf('station', '8001 Zürich') === null && placeOf('address', 'Museum · Zürich') === null && placeOf('address', undefined) === null,
    'placeOf null',
  );
  for (const [val, want] of [
    ['Bahnhofstrasse 10', 'Bahnhofstrasse 10 8001 Zürich'], ['bahnhofstrasse 10a', 'bahnhofstrasse 10a 8001 Zürich'],
    ['Bahnhofstrasse 10 b', 'Bahnhofstrasse 10 b 8001 Zürich'], ['Bahnhofstrasse ', 'Bahnhofstrasse '],
    ['Bahnhofstrasse 10 Bern', 'Bahnhofstrasse 10 Bern'], ['Bahnhofplatz 1', 'Bahnhofplatz 1'],
    ['Bahnhofstrasse10', 'Bahnhofstrasse10 8001 Zürich'], ['Bahnhofstrassen 1', 'Bahnhofstrassen 1'],
  ] as const) eq(withPlace(val, 'Bahnhofstrasse ', '8001 Zürich'), want);
  assert(onStreet('bahnhofstrasse 1', 'Bahnhofstrasse ') && !onStreet('Bahnhofstr', 'Bahnhofstrasse ') && !onStreet('', 'Bahnhofstrasse '), 'onStreet');

  // search-rank
  const BERN: LngLat = [7.4391, 46.9488], ZURICH: LngLat = [8.5402, 47.3782], GENEVA: LngLat = [6.1424, 46.2102];
  const nearBern = (km: number): LngLat => [BERN[0], BERN[1] + km / 111.2];
  const inZurich = (km: number): LngLat => [ZURICH[0], ZURICH[1] + km / 111.2];
  const r = (title: string, lngLat: LngLat) => ({ title, lngLat }), ord = (l: { title: string }[]) => l.map((x) => x.title).join(', ');
  assert(
    nearPull(0) === 0 && nearPull(1) < 0.25 && nearPull(10) < 0.75 && nearPull(10) > nearPull(1)
      && nearPull(500) === NEAR_PULL && NEAR_PULL > 1 && NEAR_PULL < 2 && nearPull(25) < 1,
    'nearPull',
  );
  const list = [r('Coop Zürich', ZURICH), r('Coop Bern', nearBern(0.5)), r('Coop Genève', GENEVA), r('Coop Wankdorf', nearBern(1))];
  eq(ord(nudgeNearYou('coop', list, false, null)), ord(list));
  eq(ord(nudgeNearYou('coop', list, true, BERN)), ord(list));
  const got = nudgeNearYou('coop', list, false, BERN);
  assert(ord(got) === 'Coop Bern, Coop Zürich, Coop Wankdorf, Coop Genève' && got.every((x, i) => Math.abs(list.indexOf(x) - i) <= 1), 'nudge Bern');
  eq(ord(nudgeNearYou('zürich hb', [r('Zürich HB', ZURICH), r('Zürich HB Sihlquai', nearBern(0.2))], false, BERN)), 'Zürich HB, Zürich HB Sihlquai');
  const bellevue = [r('Bellevue', GENEVA), r('Zürich, Bellevue', inZurich(1.1)), r('Bellevue', inZurich(1))];
  const bv = nudgeNearYou('Bellevue', bellevue, false, ZURICH);
  assert(ord(bv) === 'Zürich, Bellevue, Bellevue, Bellevue' && bv[1] === bellevue[0], 'Bellevue in Zurich');
  eq(
    ord(nudgeNearYou('Bern', [r('Bern', BERN), r('Bernstrasse', inZurich(0.5)), r('Bern Wankdorf', nearBern(3))], false, ZURICH)),
    'Bern, Bernstrasse, Bern Wankdorf',
  );
  eq(ord(nudgeNearYou('x', [r('A', GENEVA), r('B', ZURICH), r('C', nearBern(1))], false, BERN)), 'A, C, B');
  const v = (name: string, detail: string, id: string) => ({ name, detail, id });
  eq(onceEach([v('Engelberg', 'Village · 6390', 'a'), v('Engelberg OW', 'Stop', 's'), v('Engelberg', 'Village · 6390', 'b')]).map((x) => x.id).join(), 'a,s');
  eq(onceEach([v('Coop', 'Supermarket · Bahnhofstrasse, Bern', '1'), v('Coop', 'Supermarket · Bahnhofstrasse, Bern', '2')]).length, 2);
  eq(onceEach([v('Wil', 'Town · 9500', '1'), v('Wil', 'Village · 8196', '2')]).length, 2);

  // planOrigin & ownEnds
  const { planOrigin, sameOrigin, ownEnds } = await loadMod('state.ts');
  const centre = (): [number, number] => [8.5, 47.4];
  const first = { ll: [7.4, 46.9] as [number, number], label: 'Map centre' };
  const start = { title: 'Bern', lngLat: [7.44, 46.95] as [number, number] };
  const were = { ll: [7.1, 46.8] as [number, number], label: 'Your location' };
  deepEq(planOrigin(null, null, null, centre), { ll: [8.5, 47.4], label: 'Map centre' });
  eq(planOrigin(first, null, null, centre), first);
  deepEq(planOrigin(first, null, [7, 46], centre), { ll: [7, 46], label: 'Your location', you: true });
  deepEq(planOrigin(first, start, null, centre), { ll: start.lngLat, label: 'Bern' });
  deepEq(planOrigin(first, start, [7, 46], centre), { ll: start.lngLat, label: 'Bern' });
  eq(planOrigin(were, null, null, centre), were);
  assert(
    sameOrigin(planOrigin(first, start, null, centre), planOrigin(first, start, null, centre))
      && sameOrigin(planOrigin(null, null, [7, 46], centre), planOrigin(null, null, [7.2, 46.1], centre))
      && !sameOrigin(planOrigin(null, start, null, centre), planOrigin(null, null, start.lngLat, centre))
      && !sameOrigin(planOrigin(null, start, null, centre), null) && !sameOrigin(first, were),
    'sameOrigin',
  );
  const hut = { title: 'Hut', lngLat: [7.7, 46.0] as [number, number] };
  const valley = { ll: [7.75, 46.02] as [number, number], label: 'Zermatt', query: { mode: 'dep', date: '', time: '14:25' } };
  deepEq(ownEnds(hut, first), { to: hut, origin: first });
  deepEq(ownEnds(hut, { ...valley, own: first }), { to: hut, origin: first });
  deepEq(ownEnds(hut, valley), { to: hut, origin: null });
  deepEq(ownEnds({ title: 'Top', lngLat: [7.71, 46.01], own: hut }, first), { to: hut, origin: first });
});

// ─── Less outside & shelter (src/outside.ts) ────────────────────────────────
group('Less outside & shelter');
test('outsideOf walks/waits/refuge/changes, pickLessOutside, shelter.js & cache invalidation', () => {
  const T = 1_800_000_000;
  const coverMap: Record<string, CoverKind> = {
    arcade: CoverKind.ARCADE, passage: CoverKind.PASSAGE, underpass: CoverKind.UNDERPASS, indoors: CoverKind.INDOORS,
  };
  const walk = (dep: number, secs: number, covers: string[], lv?: number[]): Walk & { type: 'walk' } => Object.assign(
    create(WalkSchema, {
      kind: WalkKind.TRANSFER, dep, arr: dep + secs, durationS: secs, distanceM: 75 * covers.length,
      geometry: pathOf(Array.from({ length: covers.length + 1 }, (_, i) => [8.5 + i * 0.001, 47.37])),
      covered: covers.map((c, i) => ({ c, i })).filter((x) => x.c).map((x) => ({ kind: coverMap[x.c], from: x.i, to: x.i + 1 })),
      levels: lv ? lv.map((level) => create(FloorSchema, { level })) : [],
    }),
    { type: 'walk' as const },
  );
  const ride = (quay: string, dep: number, arr: number, mode = Mode.TRAM, vArr?: number) => {
    const from = create(StopCallSchema, {
      quay: create(QuaySchema, { id: `ch:1:sloid:${quay}` }), dep, aimedDep: dep, ...(vArr != null ? { arr: vArr, aimedArr: vArr } : {}),
    });
    const to = create(StopCallSchema, { quay: create(QuaySchema, { id: 'ch:1:sloid:9999:0:1' }), arr, aimedArr: arr });
    const leg: RideLeg = create(RideLegSchema, { from, to, line: create(LineSchema, { mode, category: mode === Mode.TRAM ? 'T' : 'S', name: '4' }) });
    return { type: 'ride' as const, legs: [leg], from, to };
  };
  type P = ReturnType<typeof walk> | ReturnType<typeof ride>;
  const ends = (p: P) => (p.type === 'walk' ? [p.dep, p.arr] : [p.from.dep!, p.to.arr!]);
  const journey = (parts: P[]) => ({ dep: ends(parts[0])[0], arr: ends(parts.at(-1)!)[1], parts });

  setShelter({ '1000:0:1': ['roof', null], '2000:0:1': ['roof', 60], '3000:0:1': ['under', null], '4000:0:1': ['open', null] });
  near(outsideOf(journey([walk(T, 400, ['', '', 'indoors', 'indoors'])])).secs, 200, 1);
  const u = outsideOf(journey([walk(T, 300, ['', '', ''], [0, 0, 0, -1])]));
  near(u.secs, 200, 1);
  near(u.cost, 225, 1);
  const a = outsideOf(journey([walk(T, 200, ['arcade', ''])]));
  near(a.secs, 200, 1);
  near(a.cost, 150, 1);
  assert(a.spans.length === 2 && a.spans[0].cover === 'roof' && a.spans[1].cover === 'open', 'arcade spans');

  const w1 = outsideOf(journey([walk(T, 120, ['']), ride('1000:0:1', T + 300, T + 900)]));
  near(w1.secs, 300, 1);
  assert(w1.waits.length === 1 && w1.waits[0].cover === 'roof' && Math.abs(w1.waits[0].secs - 180) <= 1, 'wait roof');
  near(outsideOf(journey([walk(T, 120, ['']), ride('1000:0:1', T + 300, T + 900, Mode.TRAM, T + 200)])).waits[0].secs, 80, 1);
  const unk = outsideOf(journey([walk(T, 60, ['']), ride('5555:0:1', T + 240, T + 600)]));
  assert(unk.waits[0].cover === 'open' && Math.abs(unk.cost - 240) <= 1, 'unknown stop open');

  const ref = outsideOf(journey([walk(T, 60, ['']), ride('2000:0:1', T + 660, T + 900)]));
  assert(
    ref.waits[0].refuge === true && Math.abs(ref.secs - 240) <= 1
      && ref.spans.some((s) => s.cover === 'indoor' && Math.abs(s.t1 - s.t0 - 420) <= 1),
    'refuge',
  );
  eq(outsideOf(journey([walk(T, 60, ['']), ride('2000:0:1', T + 200, T + 900)])).waits[0].refuge, false);

  const tight = outsideOf(journey([ride('1000:0:1', T, T + 600), walk(T + 600, 60, ['']), ride('4000:0:1', T + 660, T + 1200)]));
  near(tight.riskS, 0.49 * 450, 1);
  near(tight.riskCost, 0.49 * 450, 1);
  const easy = outsideOf(journey([ride('1000:0:1', T, T + 600), walk(T + 600, 60, ['']), ride('3000:0:1', T + 960, T + 1200)]));
  near(easy.riskS, 0.06 * 450, 1);
  near(easy.riskCost, 0.06 * 450 * 0.25, 1);
  const railTight = journey([
    ride('1000:0:1', T, T + 600, Mode.RAIL), walk(T + 600, 60, ['']), ride('4000:0:1', T + 660, T + 1200, Mode.RAIL),
  ]);
  near(outsideOf(railTight).riskS, 0.49 * 900, 1);

  const fastest = journey([walk(T, 600, ['', '']), ride('4000:0:1', T + 600, T + 1200)]);
  const closer = journey([walk(T + 60, 120, ['']), ride('1000:0:1', T + 180, T + 1380)]);
  const late = journey([walk(T + 60, 60, ['']), ride('1000:0:1', T + 120, T + 2000)]);
  eq(pickLessOutside([fastest, closer, late], fastest), closer);
  eq(pickLessOutside([fastest, late], fastest), fastest);
  const risky = journey([walk(T + 60, 60, ['']), ride('1000:0:1', T + 120, T + 600), walk(T + 600, 60, ['']), ride('4000:0:1', T + 660, T + 1300)]);
  const safe = journey([walk(T + 60, 60, ['']), ride('1000:0:1', T + 120, T + 600), walk(T + 600, 60, ['']), ride('3000:0:1', T + 840, T + 1360)]);
  eq(pickLessOutside([fastest, risky, safe], fastest), safe);
  const a1 = journey([walk(T + 300, 600, ['', '']), ride('4000:0:1', T + 900, T + 1500)]);
  const a2 = journey([walk(T + 120, 120, ['']), ride('1000:0:1', T + 240, T + 1500)]);
  eq(pickLessOutside([a1, a2], a1, true), a2);

  const q = shelterOf('10 0:1751r43,i,1:1o42;5 A:1:2u;8500000 r');
  assert(
    q.size === 5 && String(q.get('10:0:1751')) === 'roof,43' && String(q.get('10')) === 'indoor,'
      && String(q.get('10:1:1')) === 'open,42' && String(q.get('15:A:1:2')) === 'under,'
      && String(q.get('8500015')) === 'roof,' && shelterOf('').size === 0
      && String(shelterOf('7 0:1x30,y').get('7:0:1')) === 'open,30' && String(shelterOf('7 y').get('7')) === 'open,',
    'shelterOf parser',
  );
  const page = { window: {} as { SHELTER_DATA?: { s: string } } };
  vm.runInNewContext(fs.readFileSync(new URL('../shelter.js', import.meta.url), 'utf8'), page);
  const all = shelterOf(page.window.SHELTER_DATA!.s);
  const pts = page.window.SHELTER_DATA!.s.split(';').reduce((n, line) => n + line.split(',').length, 0);
  assert(all.size === pts && all.size > 15000, 'shelter.js full parse');

  const j = journey([walk(T, 120, ['']), ride('5000:0:1', T + 3720, T + 4500)]);
  const before = outside(j);
  assert(Math.abs(before.secs - 3720) <= 1 && outside(j) === before, 'cached before shelter');
  setShelter({ '5000:0:1': ['roof', 90] });
  const after = outside(j);
  assert(after !== before && after.secs < 600 && after.waits[0].cover === 'roof' && after.waits[0].refuge, 'recomputed after shelter');
});

// ─── Store, settings, search-history, saved-places, saved-journeys, shortcuts
group('Store, settings, history, saved places & journeys');
test('store keys, watching, blocked storage & two-tab settings merge', () => {
  const s = memStorage();
  useBackend(s);
  const flag = flagKey('t-flag');
  assert(!flag.get() && flag.set(true) && s.getItem('t-flag') === '1' && flag.get() && flag.set(false) && s.getItem('t-flag') === null, 'flagKey');
  const text = textKey('t-text');
  assert(text.get() === null && text.set('abc') && text.get() === 'abc' && text.remove() && text.get() === null, 'textKey');
  const json = jsonKey<{ n: number } | null>('t-json', {
    clean: (v) => (v && typeof (v as { n?: unknown }).n === 'number' ? (v as { n: number }) : undefined),
    default: () => null, empty: (v) => !v,
  });
  s.setItem('t-json', '{not json');
  eq(json.get(), null);
  s.setItem('t-json', '{"n":"x"}');
  eq(json.get(), null);
  assert(json.set({ n: 2 }) && s.getItem('t-json') === '{"n":2}' && json.get()!.n === 2 && json.set(null) && s.getItem('t-json') === null, 'jsonKey');
  const nodeSession = Object.getOwnPropertyDescriptor(globalThis, 'sessionStorage');
  delete (globalThis as { sessionStorage?: Storage }).sessionStorage;
  try {
    const sess = textKey('t-session', { area: 'session' });
    assert(!sess.set('x') && sess.get() === null, 'no sessionStorage');
  } finally {
    if (nodeSession) Object.defineProperty(globalThis, 'sessionStorage', nodeSession);
  }
  const list = storedList<number>('t-list', (v) => (typeof v === 'number' ? v : null));
  s.setItem('t-list', JSON.stringify({ v: 1, items: [1, 'two', 3] }));
  eq(list.get().join(), '1,3');
  assert(list.set([4]) && s.getItem('t-list') === '{"v":1,"items":[4]}' && list.set([]) && s.getItem('t-list') === null, 'storedList');
  const rst = textKey('t-reset', { resets: true });
  rst.set('dark');
  text.set('stays');
  resetKeys();
  assert(rst.get() === null && text.get() === 'stays', 'resetKeys');

  // watching
  useBackend(memStorage());
  const key = textKey('t-watch'), other = textKey('t-other'), heard: string[] = [];
  const stop = key.onChange((elsewhere) => heard.push(elsewhere ? 'there' : 'here'));
  key.set('a');
  other.set('b');
  changedElsewhere('t-watch');
  changedElsewhere('t-other');
  changedElsewhere(null);
  eq(heard.join(), 'here,there,there');
  stop();
  key.set('c');
  eq(heard.length, 3);
  let after = false;
  const broken = key.onChange(() => { throw new Error('boom'); });
  const fine = key.onChange(() => { after = true; });
  const prevErr = console.error;
  console.error = () => {};
  try {
    key.set('d');
  } finally {
    console.error = prevErr;
    broken();
    fine();
  }
  assert(after, 'listener throw isolated');

  // missing / throwing
  for (const b of [null, throwingStorage] as const) {
    useBackend(b);
    const k = defineKey<number>('t-n', { parse: Number, serialize: String, default: () => 7 });
    let n = 0;
    k.onChange(() => n++);
    assert(k.get() === 7 && !k.set(1) && !k.remove() && n === 0, 'blocked backend');
  }
  useBackend(undefined);
  Object.defineProperty(globalThis, 'localStorage', { configurable: true, get() { throw new Error('SecurityError'); } });
  try {
    assert(textKey('t-x').get() === null && !textKey('t-x').set('y'), 'throwing getter');
  } finally {
    delete (globalThis as { localStorage?: unknown }).localStorage;
  }

  // two-tab settings & legacy migration
  const s2 = memStorage();
  useBackend(s2);
  const one = settingsCopy(), two = settingsCopy();
  one.pull();
  one.set({ walkKmh: 5.5 });
  two.pull();
  two.set({ wheelchair: true });
  assert(SETTINGS_KEY.get().walkKmh === 5.5 && SETTINGS_KEY.get().wheelchair, 'both tabs preserved');
  const got = one.pull();
  assert(
    got !== null && Object.keys(got.patch).join() === 'wheelchair' && got.before.wheelchair === false
      && one.get().wheelchair && two.get().walkKmh === 5.5 && one.pull() === null,
    'pull patch',
  );
  one.set({ modes: ['train', 'bus'], mapHidden: [] });
  assert(
    two.pull() !== null && JSON.stringify(two.get().modes) === '["train","bus"]'
      && two.get().mapHidden.length === 0 && JSON.parse(s2.getItem('app-settings')!).walkChanges === true,
    'lists & walkChanges',
  );
  useBackend(throwingStorage);
  two.set({ autoSpeed: true });
  useBackend(s2);
  one.set({ maxWalkMin: 30 });
  assert(two.pull() !== null && two.get().maxWalkMin === 30 && two.get().autoSpeed === true, 'unsaved local survives pull');

  const s3 = memStorage();
  useBackend(s3);
  s3.setItem('event-preferences', JSON.stringify(['women', 'free-food']));
  const old = settingsCopy().get();
  assert(old.women && old.freeFood && !old.newcomer, 'event prefs migration');
  s3.setItem('app-settings', JSON.stringify({ extraChangeMin: 2, walkKmh: 5 }));
  const bef = settingsCopy().get();
  assert(bef.extraChangeMin === 0 && bef.walkKmh === 4.7 && !bef.women && bef.alternativeSettings === false, 'old settings clamp');
  settingsCopy().set({ alternativeSettings: true });
  const aft = settingsCopy().get();
  assert(aft.alternativeSettings && aft.walkKmh === bef.walkKmh, 'alternativeSettings persists');
  s3.setItem('app-settings', '{not json');
  deepEq(settingsCopy().get(), DEFAULTS);
});

await testAsync('search-history, saved-places, saved-journeys & recent-shortcuts', async () => {
  const fresh = () => {
    const s = memStorage();
    useBackend(s);
    H.rememberWhen(() => true);
    return s;
  };
  const DAY = 24 * 3600e3, MIN = 60e3, HOUR = 3600, T0 = Date.UTC(2026, 10, 27, 12);
  const hp = (title: string, ll: [number, number], extra: Partial<HistoryPlace> = {}): HistoryPlace => ({
    title, sub: '', kind: 'station', origin: 'kante', ll, ...extra,
  });
  const P = (title: string, ll: [number, number], extra: Partial<HistoryPlace> = {}): HistoryItem => ({ k: 'p', p: hp(title, ll, extra) });
  const titles = (es: H.HistoryEntry[]) => es.map(H.entryTitle).join(', ');

  // search-history
  fresh();
  H.record(P('Bern', [7.4391, 46.9488], { kanteId: 'st:8507000' }), T0);
  H.record(P('Zürich HB', [8.5402, 47.3782], { kanteId: 'st:8503000' }), T0 + MIN);
  H.record({ k: 'c', key: 'restaurants', label: 'Restaurants' }, T0 + 2 * MIN);
  H.record(P('Bern', [7.4391, 46.9488], { kanteId: 'st:8507000' }), T0 + 3 * MIN);
  assert(titles(H.recent(5)) === 'Bern, Restaurants, Zürich HB' && H.count() === 3, 'recent dedup');

  fresh();
  H.record(P('Zürich HB', [8.5402, 47.3782], { kanteId: 'st:8503000' }), T0);
  H.record(P('Zürich HB', [8.5403, 47.3783], { origin: 'gazetteer', kind: 'station' }), T0 + DAY);
  assert(H.count() === 1 && (H.list()[0] as { p: HistoryPlace }).p.kanteId === 'st:8503000', 'merge cross-source');
  H.record(P('Zürich HB', [8.6, 47.4]), T0 + 2 * DAY);
  eq(H.count(), 2);
  H.record(P('Bahnhof', [7.0, 46.0], { kanteId: 'st:1' }), T0);
  H.record(P('Bahnhof', [7.0, 46.0], { kanteId: 'st:2' }), T0);
  eq(H.count(), 4);
  H.record(P('Bahnhofstrasse 1', [8.0, 47.0], { origin: 'address', kind: 'address' }), T0);
  H.record(P('Bahnhofstrasse 1', [8.0005, 47.0], { origin: 'address', kind: 'address' }), T0);
  eq(H.count(), 6);

  fresh();
  H.record({ k: 'j', from: hp('Bern', [7.4391, 46.9488], { kanteId: 'st:8507000' }), to: hp('Thun', [7.6296, 46.7548], { kanteId: 'st:8507100' }) }, T0);
  H.record({ k: 'j', from: hp('Bern', [7.4391, 46.9488], { origin: 'gazetteer' }), to: hp('Thun', [7.6297, 46.7549], { origin: 'gazetteer' }) }, T0 + DAY);
  const tr = H.list()[0] as Extract<H.HistoryEntry, { k: 'j' }>;
  assert(H.count() === 1 && tr.from.kanteId === 'st:8507000' && tr.to.kanteId === 'st:8507100', 'trip preserves ids');

  fresh();
  H.record(P('Home', [7.45, 46.95]), T0);
  H.record(P('Home', [7.45, 46.95]), T0 + 5 * MIN);
  eq(H.frequent(3, [], undefined, T0 + 6 * MIN).length, 0);
  fresh();
  H.record(P('Busy', [7.5, 47]), T0);
  for (let i = 1; i <= 30 * 24 * 6; i++) H.record(P('Busy', [7.5, 47]), T0 + i * 10 * MIN);
  near(H.list()[0].s, 0.5, 0.01);

  fresh();
  for (const dt of [0, 5 * MIN, DAY]) H.record(P('Home', [7.45, 46.95]), T0 + dt);
  for (const dt of [DAY + MIN, 2 * DAY, 3 * DAY]) H.record(P('Work', [7.43, 46.94]), T0 + dt);
  H.record(P('Once', [7.40, 46.90]), T0 + 3 * DAY + MIN);
  const now = T0 + 3 * DAY + 2 * MIN;
  eq(titles(H.frequent(3, [], undefined, now)), 'Work, Home');
  eq(titles(H.frequent(3, H.recent(1), undefined, now)), 'Work, Home');
  eq(titles(H.frequent(3, H.recent(2), undefined, now)), 'Home');
  eq(titles(H.frequent(3, [], undefined, now + 25 * DAY)), 'Work');
  eq(H.frequent(3, [], undefined, now + 90 * DAY).length, 0);
  const work = H.list().find((e) => H.entryTitle(e) === 'Work')!;
  near(H.score(work, work.t + H.HALF_LIFE_MS), work.s / 2, 1e-9);
  eq(H.score(work, work.t - DAY), work.s);

  fresh();
  for (let i = 0; i < H.MAX_ENTRIES; i++) {
    for (let j = 0; j < 3; j++) H.record(P(`Fav ${i}`, [7 + i / 100, 46]), T0 + j * DAY + i * MIN);
  }
  eq(H.count(), H.MAX_ENTRIES);
  for (let i = 0; i < 5; i++) H.record(P(`New ${i}`, [8 + i / 100, 47]), T0 + 4 * DAY + i * MIN);
  assert(
    H.count() === H.MAX_ENTRIES && titles(H.recent(5)) === 'New 4, New 3, New 2, New 1, New 0'
      && !H.list().some((e) => H.entryTitle(e) === 'Fav 0'),
    'cap',
  );

  fresh();
  H.record(P('Zürich HB', [8.5402, 47.3782]), T0);
  H.record(P('Bern Wankdorf', [7.4648, 46.9681]), T0 + MIN);
  H.record({ k: 'j', from: hp('Bern', [7.4391, 46.9488]), to: hp('Zürich HB', [8.5402, 47.3782]) }, T0 + 2 * MIN);
  assert(
    titles(H.matching('zur', 5)) === 'Bern → Zürich HB, Zürich HB' && titles(H.matching('wank bern', 5)) === 'Bern Wankdorf'
      && H.matching('xyz', 5).length === 0 && H.matching('  ', 5).length === 0 && titles(H.matching('zur', 5, (e) => e.k === 'p')) === 'Zürich HB',
    'matching',
  );

  const hs = fresh();
  H.record(P('Café Kramgasse', [7.451234567, 46.947654321], { origin: 'place', kind: 'cafe', sub: 'Café · 120 m · ★ 4.5 · Open · Kramgasse 12' }), T0);
  const stored = JSON.parse(hs.getItem(H.SEARCH_HISTORY.KEY.name)!), sp = stored.items[0].p;
  assert(
    sp.sub === 'Café · Kramgasse 12' && sp.ll[0] === 7.45123 && sp.ll[1] === 46.94765
      && Object.keys(stored.items[0]).sort().join() === 'id,k,p,s,t' && Object.keys(sp).sort().join() === 'kind,ll,origin,sub,title',
    'stored shape',
  );
  assert(
    !H.record(P('Dropped pin', [7, 46], { origin: 'pin' }), T0)
      && !H.record({ k: 'j', from: hp('Bern', [7.4391, 46.9488]), to: hp('Bern', [7.4392, 46.9488]) }, T0)
      && H.stableSubtitle('Restaurant, italian · 1.2 km · Closed') === 'Restaurant, italian',
    'skip pin/self & subtitle',
  );

  const badH = fresh();
  badH.setItem(H.SEARCH_HISTORY.KEY.name, JSON.stringify({ v: 1, items: [
    { id: 'a', t: T0, s: 1, k: 'p', p: { title: 'Good', sub: '', kind: 'cafe', origin: 'place', ll: [7, 46] } },
    { id: 'b', t: T0, s: 1, k: 'p', p: { title: 'Bad', sub: '', kind: '<img src=x>', origin: 'place', ll: [7, 46] } },
    { id: 'c', t: T0, s: 1, k: 'p', p: { title: 'No coords', sub: '', kind: 'cafe', origin: 'place', ll: [7] } },
    { id: 'd', t: T0, s: Infinity, k: 'c', key: 'bars', label: 'Bars' }, { id: 'e', t: 'x', s: 1, k: 'c', key: 'bars', label: 'Bars' },
    { id: 'f', t: T0, s: 1, k: 'zzz' }, { id: 'a', t: T0, s: 1, k: 'c', key: 'dup', label: 'Same id' }, null, 7,
  ] }));
  eq(titles(H.list()), 'Good');
  badH.setItem(H.SEARCH_HISTORY.KEY.name, '{not json');
  assert(H.list().length === 0 && H.record(P('After', [7, 46]), T0) && H.count() === 1, 'corrupt history');
  fresh();
  H.rememberWhen(() => false);
  assert(!H.record(P('Secret', [7, 46]), T0) && H.count() === 0, 'remember off');
  H.rememberWhen(() => true);
  H.record(P('Kept', [7, 46]), T0);
  H.rememberWhen(() => false);
  assert(
    H.recent(5).length === 0 && H.frequent(5).length === 0 && H.matching('kept', 5).length === 0
      && H.count() === 1 && H.clear() && H.count() === 0,
    'off hides but clears',
  );
  H.rememberWhen(() => true);
  fresh();
  H.record(P('One', [7, 46]), T0);
  H.record(P('Two', [7.1, 46]), T0 + MIN);
  assert(H.remove(H.recent(5)[1].id) && titles(H.recent(5)) === 'Two', 'remove');
  useBackend(null);
  assert(!H.record(P('X', [7, 46]), T0) && H.recent(5).length === 0 && H.count() === 0, 'no backend');
  useBackend(throwingStorage);
  assert(!H.record(P('X', [7, 46]), T0) && H.list().length === 0 && !H.clear() && H.frequent(3).length === 0, 'throwing backend');

  // saved-places
  const ap = (title: string, ll: [number, number], extra: Partial<HistoryPlace> = {}): HistoryPlace => ({
    title, sub: '', kind: 'address', origin: 'address', ll, ...extra,
  });
  const KRAMGASSE = ap('Kramgasse 12', [7.4512, 46.9478], { sub: '3011 Bern' });
  const OFFICE = ap('Wankdorf City', [7.4648, 46.9681], { kind: 'station', origin: 'kante', kanteId: 'st:8516161' });
  const CAFE = ap('Café Fédéral', [7.4440, 46.9467], { kind: 'cafe', origin: 'place', sub: 'Café · 120 m · ★ 4.5 · Open · Bärenplatz 31' });
  const ZURICH = ap('Zürich HB', [8.5402, 47.3782], { kind: 'station', origin: 'kante', kanteId: 'st:8503000' });
  const names = () => S.list().map((e) => `${e.role}:${S.label(e)}`).join(', ');
  fresh();
  assert(S.get('home') === null && S.get('work') === null && S.count() === 0, 'empty saved');
  assert(
    S.setRole('home', KRAMGASSE, T0) && S.get('home')?.p.title === 'Kramgasse 12'
      && S.setRole('work', OFFICE, T0 + MIN) && S.get('work')?.p.kanteId === 'st:8516161',
    'home & work',
  );
  assert(
    S.setRole('home', ap('Spitalgasse 4', [7.443, 46.948]), T0 + 2 * MIN)
      && S.get('home')?.p.title === 'Spitalgasse 4' && S.count() === 2,
    'replace home',
  );
  assert(S.remove(S.get('home')!.id) && S.get('home') === null && S.get('work') !== null, 'remove home');
  assert(
    S.setRole('home', ap('Dropped pin', [7.43, 46.95], { origin: 'pin' }), T0)
      && !S.setRole('home', ap('', [7, 46])) && !S.setRole('home', ap('Nowhere', [999, 46])),
    'pin & invalid',
  );
  fresh();
  S.addFav(CAFE, T0);
  S.addFav(ZURICH, T0 + MIN);
  S.setRole('work', OFFICE, T0 + 2 * MIN);
  S.setRole('home', KRAMGASSE, T0 + 3 * MIN);
  eq(names(), 'home:Kramgasse 12, work:Wankdorf City, fav:Café Fédéral, fav:Zürich HB');
  fresh();
  assert(S.addFav(ZURICH, T0) && !S.addFav(ap('Zürich HB', [8.5403, 47.3783], { kind: 'station', origin: 'gazetteer' }), T0) && S.count() === 1, 'dedup fav');
  assert(
    S.setRole('home', ZURICH, T0 + MIN) && names() === 'home:Zürich HB'
      && !S.addFav(ZURICH, T0 + 2 * MIN) && S.find(ZURICH)?.role === 'home',
    'move fav->home',
  );
  S.setRole('work', ZURICH, T0 + 3 * MIN);
  eq(names(), 'work:Zürich HB');
  fresh();
  S.addFav(CAFE, T0);
  const cafe = S.list()[0];
  assert(
    S.rename(cafe.id, '  Coffee   with Anna ') && S.label(S.list()[0]) === 'Coffee with Anna'
      && S.find(ap('Coffee with Anna', CAFE.ll, { origin: 'place' }))?.id === cafe.id && S.find(CAFE)?.id === cafe.id,
    'rename',
  );
  assert(S.rename(cafe.id, '') && S.label(S.list()[0]) === 'Café Fédéral' && !('name' in S.list()[0]) && !S.rename('nope', 'x'), 'clear rename');
  S.rename(cafe.id, 'Café Fédéral');
  assert(!('name' in S.list()[0]), 'same name not stored');
  fresh();
  S.setRole('home', KRAMGASSE, T0);
  S.setRole('work', OFFICE, T0);
  S.addFav(CAFE, T0);
  S.rename(S.find(CAFE)!.id, 'Coffee with Anna');
  const typed = (t: string) => S.matching(t, 5).map(S.label).join(', ');
  assert(
    typed('home') === 'Kramgasse 12' && typed('wo') === 'Wankdorf City' && typed('kram') === 'Kramgasse 12'
      && typed('anna') === 'Coffee with Anna' && typed('cafe fed') === 'Coffee with Anna'
      && S.matching('xyz', 5).length === 0 && S.matching(' ', 5).length === 0,
    'saved matching',
  );
  fresh();
  H.record({ k: 'p', p: ZURICH }, T0);
  H.record({ k: 'p', p: CAFE }, T0 + MIN);
  H.record({ k: 'j', from: KRAMGASSE, to: ZURICH }, T0 + 2 * MIN);
  S.addFav(ap('Zürich HB', [8.5403, 47.3782], { kind: 'station', origin: 'gazetteer' }), T0);
  const rec = () => H.recent(5, S.notSaved()).map(H.entryTitle).join(', ');
  eq(rec(), 'Kramgasse 12 → Zürich HB, Café Fédéral');
  S.addFav(CAFE, T0);
  S.rename(S.find(CAFE)!.id, 'Coffee with Anna');
  eq(rec(), 'Kramgasse 12 → Zürich HB');
  S.remove(S.find(CAFE)!.id);
  eq(rec(), 'Kramgasse 12 → Zürich HB, Café Fédéral');
  fresh();
  S.setRole('home', KRAMGASSE, T0);
  S.addFav(CAFE, T0);
  H.record({ k: 'p', p: ZURICH }, T0);
  assert(H.clear() && H.count() === 0 && S.count() === 2, 'history clear preserves saved');
  H.rememberWhen(() => false);
  assert(S.addFav(ZURICH, T0) && S.count() === 3 && S.matching('home', 5).length === 1, 'saved ignores remember off');
  H.rememberWhen(() => true);
  const spStore = fresh();
  S.setRole('home', KRAMGASSE, T0);
  S.addFav(CAFE, T0 + MIN);
  const rawSp = spStore.getItem(S.SAVED_PLACES.KEY.name)!, spAgain = memStorage();
  spAgain.setItem(S.SAVED_PLACES.KEY.name, rawSp);
  useBackend(spAgain);
  const parsedSp = JSON.parse(rawSp), favItem = parsedSp.items.find((e: { role: string }) => e.role === 'fav');
  assert(
    names() === 'home:Kramgasse 12, fav:Café Fédéral' && parsedSp.v === 1
      && Object.keys(favItem).sort().join() === 'id,p,role,t' && favItem.p.sub === 'Café · Bärenplatz 31',
    'reload saved',
  );
  fresh();
  for (let i = 0; i < S.MAX_FAVS; i++) S.addFav(ap(`Fav ${i}`, [7 + i / 100, 46]), T0 + i);
  assert(
    S.count() === S.MAX_FAVS && !S.addFav(ap('One more', [8, 47]), T0 + 99)
      && S.setRole('home', ap('One more', [8, 47]), T0 + 99) && S.count() === S.MAX_FAVS + 1,
    'MAX_FAVS',
  );
  const badS = fresh();
  badS.setItem(S.SAVED_PLACES.KEY.name, JSON.stringify({ v: 1, items: [
    { id: 'a', role: 'home', t: T0, p: KRAMGASSE }, { id: 'b', role: 'home', t: T0, p: OFFICE },
    { id: 'c', role: 'fav', t: T0, p: { ...CAFE, kind: '<img src=x>' } }, { id: 'd', role: 'boss', t: T0, p: CAFE },
    { id: 'e', role: 'fav', t: 'x', p: CAFE }, { id: 'a', role: 'fav', t: T0, p: ZURICH },
    { id: 'f', role: 'fav', t: T0, p: { ...KRAMGASSE, ll: [7.45121, 46.9478] } }, { id: 'g', role: 'fav', t: T0, p: CAFE, name: 'x'.repeat(500) }, null, 7,
  ] }));
  eq(names(), 'home:Kramgasse 12, fav:Café Fédéral');
  badS.setItem(S.SAVED_PLACES.KEY.name, '{not json');
  assert(S.list().length === 0 && S.addFav(CAFE, T0) && S.count() === 1, 'corrupt saved');
  useBackend(null);
  assert(!S.setRole('home', KRAMGASSE, T0) && !S.addFav(CAFE, T0) && S.list().length === 0, 'saved no storage');
  useBackend(throwingStorage);
  assert(!S.addFav(CAFE, T0) && S.list().length === 0 && S.find(CAFE) === null && S.matching('home', 3).length === 0, 'saved throwing');

  // saved-journeys
  const J = await loadMod('saved-journeys.ts', SRC_URL);
  const JT0 = Date.UTC(2026, 11, 13, 8), JS0 = JT0 / 1000;
  const JBERN = { title: 'Bern', lngLat: [7.4391, 46.9490] as [number, number], kanteId: 'st:8507000' };
  const JZUR = { title: 'Zürich HB', lngLat: [8.5402, 47.3782], kanteId: 'st:8503000' };
  const JBAS = { title: 'Basel SBB', lngLat: [7.5895, 47.5476] };
  const jtrip = (rides: string, dep: number, to: object = JZUR) => ({
    from: JBERN, to, mode: 'dep', at: JS0 + dep, rides, description: `${rides} · IC 8\n…`,
  });
  const jadd = (rides: string, dep: number, to: object = JZUR): boolean => J.add(jtrip(rides, dep, to), JS0 + dep, JS0 + dep + HOUR, JT0);
  const jrides = (t = JT0) => J.list(t).map((e: { j: { rides: string } }) => e.j.rides).join(', ');
  fresh();
  assert(J.count(JT0) === 0 && jadd('ic|1', 3 * HOUR) && jadd('ic|2', HOUR) && jadd('ic|3', 2 * HOUR, JBAS) && jrides() === 'ic|2, ic|3, ic|1', 'save & sort');
  assert(
    J.find(jtrip('ic|3', 2 * HOUR, JBAS), JT0)?.dep === JS0 + 2 * HOUR
      && !J.find(jtrip('ic|3', 2 * HOUR), JT0) && !jadd('ic|2', HOUR) && J.count(JT0) === 3,
    'find & dedup',
  );
  const nearJ = { ...jtrip('ic|2', HOUR), from: { ...JBERN, title: 'Your location', lngLat: [7.43912, 46.94902], kanteId: undefined } };
  assert(J.find(nearJ, JT0) !== null, 'close coords');
  const quay = { ...jtrip('ic|2', HOUR), from: { ...JBERN, lngLat: [7.4395, 46.9485] } };
  assert(J.find(quay, JT0) !== null && J.find({ ...quay, from: { ...quay.from, kanteId: undefined } }, JT0) === null, 'same station vs no id');
  fresh();
  assert(
    J.add(jtrip('ic|1', HOUR), JS0 + HOUR, JS0 + 2 * HOUR, JT0 + 0.25)
      && Number.isSafeInteger(J.list(JT0)[0]?.t) && !J.list(JT0)[0]?.id.includes('.'),
    'fractional ms',
  );
  const je = J.list(JT0)[0], lateArr = JS0 + 2 * HOUR + 600;
  assert(
    J.extend(je.id, lateArr, JT0) && J.list(JT0)[0].arr === lateArr && J.extend(je.id, JS0 + HOUR, JT0) && J.list(JT0)[0].arr === lateArr
      && J.list(JT0 + (2 * HOUR + 600 + J.KEEP_AFTER_S - 60) * 1000).length === 1,
    'extend delay',
  );
  fresh();
  (await import(new URL('saved-journeys.ts?tab1', SRC_URL).href)).add(jtrip('ic|1', HOUR), JS0 + HOUR, JS0 + 2 * HOUR, JT0);
  (await import(new URL('saved-journeys.ts?tab2', SRC_URL).href)).add(jtrip('ic|2', 2 * HOUR), JS0 + 2 * HOUR, JS0 + 3 * HOUR, JT0);
  const jids = J.list(JT0).map((e: { id: string }) => e.id);
  assert(jids.length === 2 && jids[0] !== jids[1], 'two tabs same ms');
  fresh();
  jadd('ic|1', 3 * HOUR);
  jadd('ic|2', HOUR);
  jadd('ic|3', 2 * HOUR, JBAS);
  assert(J.remove(J.find(jtrip('ic|1', 3 * HOUR), JT0)!.id, JT0) && jrides() === 'ic|2, ic|3' && J.remove('nope', JT0) && J.count(JT0) === 2, 'remove journey');
  fresh();
  assert(!jadd('ic|0', -3 * HOUR), 'expired rejected');
  jadd('ic|1', -HOUR / 2);
  jadd('ic|2', -2 * HOUR);
  jadd('ic|3', HOUR);
  assert(
    jrides() === 'ic|2, ic|1, ic|3' && jrides(JT0 + HOUR * 1000) === 'ic|1, ic|3'
      && J.gone({ arr: JS0 - J.KEEP_AFTER_S }, JT0) && !J.gone({ arr: JS0 - J.KEEP_AFTER_S + 60 }, JT0),
    'expiry',
  );
  fresh();
  for (let i = 0; i < J.MAX_JOURNEYS; i++) jadd(`ic|${i}`, HOUR + i * 60);
  assert(J.count(JT0) === J.MAX_JOURNEYS && !jadd('ic|more', HOUR), 'MAX_JOURNEYS');
  fresh();
  jadd('ic|1', HOUR);
  H.record({ k: 'p', p: hp('Bern', JBERN.lngLat) }, JT0);
  assert(H.clear() && J.count(JT0) === 1, 'history clear keeps journeys');
  H.rememberWhen(() => false);
  assert(jadd('ic|2', 2 * HOUR) && J.count(JT0) === 2, 'saved journey ignores remember off');
  H.rememberWhen(() => true);
  const js = fresh();
  J.add({ ...jtrip('ic|1', HOUR), options: { walkSpeed: 1.2 }, core: 'ic|1' }, JS0 + HOUR, JS0 + 2 * HOUR, JT0);
  const rawJ = js.getItem(J.SAVED_JOURNEYS.KEY.name)!, jsAgain = memStorage();
  jsAgain.setItem(J.SAVED_JOURNEYS.KEY.name, rawJ);
  useBackend(jsAgain);
  const [readJ] = J.list(JT0), parsedJ = JSON.parse(rawJ);
  assert(
    readJ?.j.description === 'ic|1 · IC 8\n…' && readJ.j.options?.walkSpeed === 1.2 && readJ.arr === JS0 + 2 * HOUR
      && parsedJ.v === 1 && Object.keys(parsedJ.items[0]).sort().join() === 'arr,dep,id,j,t',
    'reload journey',
  );
  const badJ = fresh(), okJ = { id: 'a', j: jtrip('ic|1', HOUR), dep: JS0 + HOUR, arr: JS0 + 2 * HOUR, t: JT0 };
  badJ.setItem(J.SAVED_JOURNEYS.KEY.name, JSON.stringify({ v: 1, items: [
    okJ, { ...okJ, id: 'b' }, { ...okJ, id: 'c', j: { ...jtrip('ic|2', HOUR), rides: '' } },
    { ...okJ, id: 'd', j: { ...jtrip('ic|3', HOUR), description: undefined } },
    { ...okJ, id: 'e', j: { ...jtrip('ic|4', HOUR), from: { title: 'x', lngLat: [999, 46] } } },
    { ...okJ, id: 'f', j: 'ic|5' }, { ...okJ, id: 'g', j: jtrip('ic|6', HOUR), arr: JS0 },
    { ...okJ, id: 'h', j: jtrip('ic|7', HOUR), dep: 'soon' }, { ...okJ, id: '', j: jtrip('ic|8', HOUR) },
    { ...okJ, id: 'i', j: jtrip('ic|9', HOUR), arr: 1e16 }, { ...okJ, id: 'j', j: jtrip('ic|10', HOUR), dep: JS0 + 0.5 },
    { ...okJ, id: 'k', j: jtrip('ic|11', HOUR), t: Infinity }, null, 7,
  ] }));
  eq(jrides(), 'ic|1');
  badJ.setItem(J.SAVED_JOURNEYS.KEY.name, '{not json');
  assert(J.list(JT0).length === 0 && jadd('ic|1', HOUR) && J.count(JT0) === 1, 'corrupt journey');
  useBackend(null);
  assert(!jadd('ic|1', HOUR) && J.list(JT0).length === 0, 'journey no storage');
  useBackend(throwingStorage);
  assert(!jadd('ic|1', HOUR) && J.list(JT0).length === 0 && J.find(jtrip('ic|1', HOUR), JT0) === null, 'journey throwing');

  // recent-shortcuts
  fresh();
  const RT0 = Date.now() - 60 * MIN;
  const THUN = hp('Thun', [7.6296, 46.7548], { kanteId: 'st:8507100' }), BERN = hp('Bern', [7.4391, 46.9490], { kanteId: 'st:8507000' });
  const labels = () => recentShortcuts().map((x) => x.label).join(', ');
  eq(recentShortcuts().length, 0);
  H.record({ k: 'p', p: THUN }, RT0);
  H.record({ k: 'p', p: ZURICH }, RT0 + MIN);
  H.record({ k: 'c', key: 'restaurant', label: 'Restaurants' }, RT0 + 2 * MIN);
  eq(labels(), 'Zürich HB, Thun');
  H.record({ k: 'j', from: BERN, to: THUN }, RT0 + 3 * MIN);
  assert(labels() === 'Bern → Thun, Zürich HB' && RECENT_SHORTCUTS === 2, 'shortcuts cap');
  S.setRole('home', ZURICH, RT0 + 4 * MIN);
  eq(labels(), 'Bern → Thun, Thun');
  H.record({ k: 'p', p: CAFE }, RT0 + 5 * MIN);
  eq(labels(), 'Café Fédéral, Bern → Thun');
  const firstSc = recentShortcuts()[0];
  assert(
    firstSc.link === `#go=recent&id=${firstSc.id}` && recentOf(firstSc.link) === firstSc.id
      && recentOf('#go=recent&id=') === null && recentOf('#go=home') === null
      && recentOf('#go=recent&id=a b') === null && recentOf('#go=recent&id=abc&x=1') === null,
    'shortcut links',
  );
  H.rememberWhen(() => false);
  eq(recentShortcuts().length, 0);
  H.rememberWhen(() => true);
  H.clear();
  eq(recentShortcuts().length, 0);
});

finish('places_storage');
