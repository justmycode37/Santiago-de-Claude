// The place search's data layer (src/places.ts) and the opening hours it reads (src/opening-hours.ts), offline.
// Photon, OpenStreetMap's API and the Kante engine (gRPC-Web, its messages from src/gen) are answered by fixtures in
// their documented shapes; what is checked is what the page asks of them, which of them it asks (the engine only for
// the features its meta lists), and what a place card shows. Exit code 1 on any failure.
//
//   node tools/test_places.mts

let passed = 0, failed = 0;
const check = (ok: unknown, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };
const SRC = new URL('../src/', import.meta.url);

// ---- opening hours ----
const { openState, weekLines, parseOpeningHours } = await import(new URL('opening-hours.ts', SRC).href);
const at = (iso: string) => new Date(iso + 'Z'); // the Swiss wall clock in its UTC fields, as swissWallDate() gives it
console.log('opening hours (OpenStreetMap)');
{
  // a phone in New York: Swiss 02:30 on 14 March 2027 is in New York's own DST gap that night, and must stay 02:30
  const { swissWallDate, fromSwiss } = await import(new URL('swiss-time.ts', SRC).href);
  const zone = Intl.DateTimeFormat().resolvedOptions().timeZone; // (deleting TZ again does not bring the zone back)
  process.env.TZ = 'America/New_York';
  const w = swissWallDate(fromSwiss('2027-03-14', '02:30'));
  check(openState('Mo-Su 03:00-23:00', w)?.text === 'Closed · Opens 03:00', `in another zone's DST gap: the Swiss wall clock (${openState('Mo-Su 03:00-23:00', w)?.text})`);
  process.env.TZ = zone;
}
const shop = 'Mo-Fr 08:00-18:30; Sa 09:00-16:00; Su off';
check(openState(shop, at('2026-11-25T10:00'))?.text === 'Open · Closes 18:30', 'Wednesday 10:00: open until 18:30');
check(openState(shop, at('2026-11-25T19:00'))?.text === 'Closed · Opens tomorrow 08:00', 'Wednesday 19:00: opens tomorrow');
check(openState(shop, at('2026-11-28T17:00'))?.text === 'Closed · Opens Mon 08:00', 'Saturday 17:00: opens on Monday');
check(openState(shop, at('2026-11-25T07:00'))?.text === 'Closed · Opens 08:00', 'early: opens today');
check(openState('24/7', at('2026-11-25T03:00'))?.text === 'Open 24 hours', '24/7');
check(openState('Mo-Su 00:00-24:00', at('2026-11-25T03:00'))?.text === 'Open 24 hours', 'every day all day');
check(openState('Fr-Sa 18:00-02:00', at('2026-11-28T01:00'))?.text === 'Open · Closes 02:00', 'past midnight: Friday night on Saturday at 01:00');
check(openState('Mo-Fr 11:30-14:00,18:00-22:00', at('2026-11-25T15:00'))?.text === 'Closed · Opens 18:00', 'lunch break');
// The holidays (the engine's, src/holidays.ts): one area, with the Swiss days these checks meet, each a holiday
// everywhere or in some cantons, and school holidays: the summer's and Christmas's everywhere, the autumn's in some
const { dayNumber, readHolidays, useHolidays } = await import(new URL('holidays.ts', SRC).href);
{
  const span = (iso: string, part: boolean, to = iso) => ({ fromDay: dayNumber(at(iso + 'T00:00')), toDay: dayNumber(at(to + 'T00:00')), part });
  const all = ['2026-05-14', '2026-08-01', '2026-12-25', '2027-01-01'], some = ['2026-04-03', '2026-04-05', '2026-04-06', '2026-04-09', '2026-05-24',
    '2026-05-25', '2026-06-04', '2026-12-08', '2026-12-26', '2026-12-31', '2027-01-02', '2027-01-06'];
  const days = [...all.map((x) => span(x, false)), ...some.map((x) => span(x, true))].sort((a, b) => a.fromDay - b.fromDay);
  useHolidays(readHolidays({ firstDay: dayNumber(at('2026-01-01T00:00')), lastDay: dayNumber(at('2027-12-31T00:00')),
    areas: [{ code: 'CH', name: 'Switzerland', public: days,
      school: [span('2026-07-11', false, '2026-08-15'), span('2026-10-03', true, '2026-10-18'), span('2026-12-24', false, '2027-01-02')] }],
    grid: { west: 5, south: 45, step: 10, cols: 1, rows: 1, runs: [1, 1], sets: [{ areas: [] }, { areas: [0] }] } }));
}
const closedOnHolidays = 'Mo-Fr 08:00-18:00; Sa 09:00-16:00; Su,PH off';
check(openState(closedOnHolidays, at('2026-11-25T10:00'))?.text === 'Open · Closes 18:00', 'public holidays named: an ordinary Wednesday follows the week');
check(openState(closedOnHolidays, at('2026-12-25T10:00'))?.text === 'Closed', 'Christmas Day (a Friday, a holiday everywhere): closed, no promise for the 26th');
check(openState(closedOnHolidays, at('2026-12-24T19:00'))?.text === 'Closed', 'the evening before: closed, and no promise for a day that is a holiday in some cantons (26 December)');
check(openState(closedOnHolidays, at('2026-04-03T10:00')) === null, 'Good Friday (a holiday in some cantons): null, never a guess');
check(openState(closedOnHolidays, at('2026-05-14T10:00'))?.open === false, 'Ascension (everywhere): closed');
check(openState('Mo-Su,PH 08:00-20:00', at('2026-04-03T10:00'))?.text === 'Open · Closes 20:00', 'the same hours on holidays: Good Friday is known');
check(openState('Mo-Sa 18:00-02:00; PH off', at('2026-04-04T01:00')) === null, 'the night after Good Friday: null (open only if it was no holiday)');
check(openState('Mo-Sa 18:00-02:00; PH off', at('2026-04-04T03:00'))?.text === 'Closed · Opens 18:00', 'later that night: closed either way');
check(openState('Su,PH 10:00-17:00', at('2026-08-01T11:00'))?.text === 'Open · Closes 17:00', '1 August (a Saturday): the holiday hours');
check(weekLines(closedOnHolidays).length === 8 && weekLines(closedOnHolidays)[7] === 'Public holidays: Closed', 'the holidays as the line after the week');
check(weekLines(shop).length === 7, 'no line for holidays the place does not name');
const lateThursday = 'Mo-Fr 07:30-19:00, Th 07:30-21:00, Sa 07:30-17:00';
check(openState(lateThursday, at('2026-11-26T10:00'))?.text === 'Open · Closes 21:00' && weekLines(lateThursday)[3] === 'Thursday: 07:30–21:00', 'hours that overlap are one');
check(openState('Mo-Fr 08:00-21:00; Su,PH 10:00-20:00; Sa 08:00-20:00', at('2026-08-01T09:00')) === null, 'a weekday named again after the holidays: 1 August on it is not said');
check(openState('Sa 08:00-20:00; Su,PH 10:00-20:00', at('2026-08-01T09:00'))?.text === 'Closed · Opens 10:00', 'the holidays named last: they count');
check(openState('Mo-Sa 00:00-24:00; Su,PH 10:00-24:00', at('2027-01-01T23:00'))?.text === 'Open', 'open until midnight before a day that may be a holiday: no closing time');
check(openState('Fr 10:00-16:00; PH off', at('2026-12-24T17:00'))?.text === 'Closed', 'closed on 25 December, and the 26th may be a holiday: no promise for the next opening');
check(openState('Tu-Su 10:00-17:00; PH off', at('2026-04-05T11:00')) === null, 'Easter Sunday: a holiday by some cantons\' laws');
const bar = 'Mo-Th 17:00-01:30; Fr-Sa 17:00-02:30; Su off; PH off';
check(openState(bar, at('2026-12-25T00:15')) === null && openState(bar, at('2026-12-24T23:45'))?.text === 'Open'
  && openState(bar, at('2026-12-25T03:00'))?.text === 'Closed', 'hours past midnight into a holiday: open before it without a closing time, not said after it');
check(openState(bar, at('2026-11-26T00:15'))?.text === 'Open · Closes 01:30', 'and on an ordinary night as before');
const lift = 'Mo-Sa 06:00-20:30, Su,PH 07:00-20:30';
check(openState(lift, at('2026-12-25T06:30')) === null && openState(lift, at('2026-11-27T06:30'))?.text === 'Open · Closes 20:30', 'holidays in a rule after a comma: a holiday is not said');
check(openState('Mo-Fr 09:00-12:00; 13:00-16:00; Sa-Su off; PH off', at('2026-11-23T10:00')) === null, 'times without days after another rule: null');
check(openState('Sa 16:00-03:00, Su 01:00-04:00', at('2026-11-28T23:00'))?.text === 'Open · Closes 04:00'
  && openState('Sa 16:00-03:00, Su 01:00-04:00', at('2026-11-29T00:30'))?.text === 'Open · Closes 04:00', 'hours that overlap across midnight run on');
const { todayLine } = await import(new URL('opening-hours.ts', SRC).href);
check(todayLine(weekLines(closedOnHolidays), at('2026-12-25T10:00')) === 7 && todayLine(weekLines(closedOnHolidays), at('2026-11-25T10:00')) === 2
  && todayLine(weekLines(shop), at('2026-12-25T10:00')) === 4, "today's line: the holidays' on Christmas Day, where the place names them");
const club = 'Mo-Sa 17:00-02:00; Su,PH off';
check(openState(club, at('2026-11-28T23:00'))?.text === 'Open · Closes 02:00' && openState(club, at('2026-11-29T00:30'))?.text === 'Open · Closes 02:00',
  'Sundays and holidays in one rule: an ordinary Saturday night runs past midnight');
check(openState('Sa 18:00-05:00; Su 01:00-03:00', at('2026-11-29T01:30'))?.text === 'Open · Closes 05:00', "yesterday's hours past today's: until the later end");
check(openState('Mo-Th 18:00-03:00; Fr 08:00-18:00; PH 00:00-02:00', at('2026-12-25T01:00'))?.text === 'Open', "open by the holiday's hours and by the night before: no closing time");
check(openState('Mo-Su 00:00-24:00; PH off', at('2026-12-21T10:00'))?.text === 'Open · Closes Fri 00:00'
  && openState('Mo-Fr 17:00-07:00; Sa-Su, PH 00:00-24:00', at('2026-11-28T10:00'))?.text === 'Open · Closes Mon 00:00', 'closing a day or more from now: with its day');
check(openState('PH 10:00-16:00; Mo-Fr 08:00-18:00; PH off', at('2026-12-25T10:00'))?.text === 'Closed · Opens Mon 08:00', 'the holidays named again last: they count');
check(todayLine(weekLines(closedOnHolidays), at('2026-04-03T10:00')) === -1 && todayLine(weekLines('Mo-Su,PH 08:00-20:00'), at('2026-04-03T10:00')) === 4,
  "today's line on Good Friday: none, unless the holidays' hours are the weekday's");
check(openState(', Mo-Fr 08:00-18:00', at('2026-11-25T10:00')) === null && openState('Fr 24:00-05:00', at('2026-11-26T10:00')) === null, 'a comma with nothing before it, a start at 24:00: null');
const rules = 'Mo-Fr 11:00-14:00, Sa 17:00-00:30, Mo-Fr 17:00-23:00; Su off';
check(weekLines(rules)[0] === 'Monday: 11:00–14:00, 17:00–23:00' && weekLines(rules)[5] === 'Saturday: 17:00–00:30', 'rules after a comma add to their days');
check(weekLines('Tu-Fr 11:30-14:00, 18:00-23:00; Sa, Su 18:00-23:00')[6] === 'Sunday: 18:00–23:00', 'spaces after commas');
check(openState('Sa 09:00-16:00', at('2026-11-28T17:00'))?.text === 'Closed · Opens Sat 09:00', 'open one day a week, after closing: opens in a week');
check(openState('PH +2 days 08:00-17:00', at('2026-11-25T10:00')) === null && openState('Mo-Fr 16:00+', at('2026-11-25T10:00')) === null
  && openState('Mo-Fr 08:00-12:99', at('2026-11-25T10:00')) === null && openState('Su[1] 10:00-16:00', at('2026-11-25T10:00')) === null, 'two days after a holiday, open ends, bad minutes, the first Sunday: null');
const eve = 'Mo-Fr 08:00-18:30; Sa,PH -1 day 07:30-17:00; Su,PH off';
check(weekLines(eve).length === 9 && weekLines(eve)[5] === 'Saturday: 07:30–17:00' && weekLines(eve)[7] === 'Public holidays: Closed'
  && weekLines(eve)[8] === 'Day before a public holiday: 07:30–17:00', 'the day before a holiday: its own line, not the hours as mapped');
check(openState(eve, at('2026-12-24T10:00'))?.text === 'Open · Closes 17:00' && openState(eve, at('2026-12-23T10:00'))?.text === 'Open · Closes 18:30',
  'Christmas Eve: the hours of the day before a holiday; the day before it: the week');
check(openState(eve, at('2026-07-31T18:00'))?.text === 'Closed · Opens Mon 08:00', '31 July: closed at 17:00, 1 August closed, then Monday');
check(openState(eve, at('2026-04-02T10:00')) === null, 'before Good Friday (a holiday in some cantons): not said');
check(todayLine(weekLines(eve), at('2026-12-24T10:00')) === 8 && todayLine(weekLines(eve), at('2026-12-25T10:00')) === 7
  && todayLine(weekLines(eve), at('2026-04-02T10:00')) === -1 && todayLine(weekLines(eve), at('2026-12-23T10:00')) === 2, "today's line around a holiday");
check(openState('sunrise-sunset', at('2026-11-25T10:00')) === null, 'sunrise: null');
check(parseOpeningHours('') === null, 'empty: null');
check(weekLines(shop)[0] === 'Monday: 08:00–18:30' && weekLines(shop)[6] === 'Sunday: Closed', 'the week written out');
const summer = 'Mo-Fr 08:00-18:00; SH Mo-Fr 09:00-12:00; Su,PH off';
check(openState(summer, at('2026-07-15T10:00'))?.text === 'Open · Closes 12:00' && openState(summer, at('2026-07-15T13:00'))?.text === 'Closed · Opens tomorrow 09:00'
  && openState(summer, at('2026-11-25T10:00'))?.text === 'Open · Closes 18:00', 'school holidays: their hours in them, the week outside them');
check(openState(summer, at('2026-07-18T10:00'))?.text === 'Closed · Opens Mon 09:00', 'a Saturday in them: the week\'s, then Monday\'s in them');
check(openState(summer, at('2026-10-07T10:00')) === null, 'school holidays in some cantons only: not said');
check(openState(summer, at('2026-12-25T10:00')) === null, 'a public holiday in the school holidays, both with their own hours: not said');
check(openState('Mo-Fr 08:00-18:00; SH off', at('2026-07-15T10:00'))?.text === 'Closed', 'closed in the school holidays');
check(weekLines(summer).length === 13 && weekLines(summer)[8] === 'Monday in school holidays: 09:00–12:00' && weekLines(summer)[12] === 'Friday in school holidays: 09:00–12:00',
  'the school holidays\' weekdays: their own lines');
check(todayLine(weekLines(summer), at('2026-07-15T10:00')) === 10 && todayLine(weekLines(summer), at('2026-11-25T10:00')) === 2
  && todayLine(weekLines(summer), at('2026-10-07T10:00')) === -1, "today's line in the school holidays");
check(parseOpeningHours('Mo-Fr 08:00-18:00; SH,PH off') === null, 'school and public holidays in one rule: null');

// ---- the page around places.ts ----
import { create, fromBinary, toBinary, type DescMessage, type MessageInitShape } from '@bufbuild/protobuf';
import { CoordSchema, MetaSchema, PlaceSchema, ReverseRequestSchema, SearchRequestSchema, SearchResponseSchema, type SearchRequest } from '../src/gen/kante/v1/engine_pb.js';
import { PlaceKind } from '../src/gen/kante/v1/engine_api.js';
const store = new Map<string, string>();
interface Call { url: string; method: string }
let calls: Call[] = [];
const g = globalThis as unknown as Record<string, unknown>;
g.window = globalThis;
g.location = { search: '' }; // (src/engine.ts reads the page's address: the hosted engine)
g.localStorage = { getItem: (k: string) => store.get(k) ?? null, setItem: (k: string, v: string) => { store.set(k, v); }, removeItem: (k: string) => { store.delete(k); } };

// Fixtures in the documented shapes (Photon's GeoJSON, the OSM API's elements)
const PHOTON = { features: [
  { geometry: { coordinates: [7.447, 46.948] }, properties: { osm_type: 'N', osm_id: 1, osm_key: 'amenity', osm_value: 'pharmacy', name: 'Apotheke Zytglogge', countrycode: 'CH', street: 'Kramgasse', housenumber: '1', city: 'Bern' } },
] };
// The engine: its features (GetMeta), the places it answers by tag or name, the place under a pin; every request kept
let features: string[] = [];
let engineDown = false;
const searches: SearchRequest[] = [];
const ll7 = (lng: number, lat: number) => create(CoordSchema, { lonE7: Math.round(lng * 1e7), latE7: Math.round(lat * 1e7) });
const pharmacy = (id: number, name: string, lng: number, extra: MessageInitShape<typeof PlaceSchema> = {}) => create(PlaceSchema, {
  id: `poi:${id}`, kind: PlaceKind.POI, name, detail: 'Pharmacy · Marktgasse 2, Bern', pos: ll7(lng, 46.948), icon: 'pharmacy', category: 'Pharmacy',
  tag: 'amenity:pharmacy', prominence: 30, ...extra });
// at 46.948: 0.001° of longitude ≈ 76 m. center [7.4474, 46.948]
let byTag = [
  pharmacy(4, 'Pharmacy', 7.4484, { prominence: 2 }), // unnamed, 76 m
  pharmacy(8, 'Apotheke Bubenberg', 7.4494, { info: { openingHours: 'Mo-Su 08:00-20:00', website: 'bubenberg.ch', image: 'https://commons.wikimedia.org/x.jpg',
    phone: '+41 31 000 00 00', wheelchair: 'yes', wikidata: 'Q1' }, prominence: 54 }), // 152 m
  pharmacy(12, 'Pharmacy (Amavita)', 7.4479, { prominence: 5 }), // unnamed, 38 m
  pharmacy(16, 'Apotheke Weit', 7.4534), // 457 m
];
function engineAnswer(method: string, body: Uint8Array): [DescMessage, object] | null {
  const msg = body.subarray(5);
  if (method === 'GetMeta') return [MetaSchema, create(MetaSchema, { features })];
  if (method === 'Search') {
    const q = fromBinary(SearchRequestSchema, msg);
    searches.push(q);
    if (q.tags.length) return [SearchResponseSchema, create(SearchResponseSchema, { results: byTag })];
    return [SearchResponseSchema, create(SearchResponseSchema, { results: [
      create(PlaceSchema, { id: 'st:1', kind: PlaceKind.STATION, name: 'Bern', pos: ll7(7.439, 46.949) }),
      pharmacy(20, 'Apotheke Zytglogge', 7.447, { detail: 'Pharmacy · Kramgasse 1, Bern', info: { cuisine: '' } }),
    ] })];
  }
  if (method === 'Reverse') {
    const pos = fromBinary(ReverseRequestSchema, msg).pos!;
    // a pin on Kramgasse: an outbuilding of number 12 ("12.1"), 20 m off; elsewhere a place 120 m off
    // (beyond the border, Konstanz: nothing known, "Pinned location" without a distance)
    if (pos.lonE7 === 91750000) return [PlaceSchema, create(PlaceSchema, { id: 'coord:2', kind: PlaceKind.COORD, name: 'Pinned location', pos })];
    // (a place under the pin whose name ends in a number: kept as it is)
    if (pos.lonE7 === 74400000) return [PlaceSchema, create(PlaceSchema, { id: 'coord:3', kind: PlaceKind.COORD, name: 'Studio 2.1', distM: 5, tag: 'amenity:studio', pos })];
    return [PlaceSchema, pos.lonE7 === 74474000 ? create(PlaceSchema, { id: 'coord:1', kind: PlaceKind.COORD, name: 'Kramgasse 12.1', distM: 20, pos })
      : create(PlaceSchema, { id: 'poi:9', kind: PlaceKind.POI, name: 'Bärenpark', distM: 120, pos })];
  }
  return null;
}
const frame = (flag: number, b: Uint8Array) => { const out = new Uint8Array(5 + b.length); out[0] = flag; new DataView(out.buffer).setUint32(1, b.length); out.set(b, 5); return out; };
g.fetch = async (input: string, init: RequestInit = {}) => {
  const url = String(input);
  calls.push({ url, method: init.method || 'GET' });
  const answer = (data: unknown) => ({ ok: true, status: 200, json: async () => data });
  const rpc = /\/kante\.v1\.Engine\/(\w+)$/.exec(url);
  if (rpc) {
    const headers = { 'content-type': 'application/grpc-web+proto' };
    const a = engineDown ? null : engineAnswer(rpc[1], new Uint8Array(init.body as ArrayBuffer));
    if (!a) return new Response(null, { status: 200, headers: { ...headers, 'grpc-status': '14', 'grpc-message': 'down' } });
    const trailer = new TextEncoder().encode('grpc-status: 0\r\n');
    return new Response(new Uint8Array([...frame(0, toBinary(a[0], a[1] as never)), ...frame(0x80, trailer)]), { status: 200, headers });
  }
  if (url.includes('photon.komoot.io')) return answer(PHOTON);
  if (url.includes('api.openstreetmap.org/api/0.6/ways')) return { ok: false, status: 404, json: async () => null };
  if (url.includes('api.openstreetmap.org')) return answer({ elements: [{ type: 'node', id: 1, tags: { opening_hours: 'Mo-Su 08:00-20:00', phone: '+41 31 311 11 11', wheelchair: 'yes' } }] });
  // Wikidata: Q5 has a photo (P18), the others none
  if (url.includes('wikidata.org')) return answer({ entities: { Q5: { claims: { P18: [{ mainsnak: { datavalue: { value: 'Apotheke Weit.jpg' } } }] } } } });
  return answer({});
};

const center: LngLat = [7.4474, 46.948];
const origin: LngLat = [7.44, 46.95];
const { PlaceSearch, splitOpenNow, openFirst } = await import(new URL('places.ts', SRC).href);
const { KANTE } = await import(new URL('engine.ts', SRC).href);
await KANTE.ready();
const engineCalls = () => calls.filter((c) => c.url.includes('/kante.v1.Engine/') && !c.url.endsWith('/GetMeta'));

console.log('search: OpenStreetMap through Photon (an engine without "search-tags")');
calls = [];
let a = await PlaceSearch.search('apotheke', { center, origin });
check(calls.length > 0 && calls.every((c) => c.url.includes('photon.komoot.io')), 'Photon only, not the engine');
check(a.category === 'Pharmacies' && a.results[0]?.id === 'osm:N1' && a.results[0].source === 'osm' && a.results[0].kind === 'health', 'a category word: its places, mapped');
calls = [];
a = await PlaceSearch.search('Zytglogge', { center, origin });
check(calls.length === 1 && calls[0].url.includes('photon.komoot.io/api/?') && a.category === null && a.results.length === 1, 'a name: searched by name');
a = await PlaceSearch.search('pharmacy open now', { center, origin });
check(a.openNow && a.category === 'Pharmacies', '"pharmacy open now": the words left out, open asked');
check(PlaceSearch.attribution === 'Places © OpenStreetMap contributors', 'credited to OpenStreetMap');

console.log('a place card: OpenStreetMap');
calls = [];
const osm = await PlaceSearch.details({ title: 'Apotheke Zytglogge', id: 'osm:N1', lngLat: [7.447, 46.948] });
check(calls.some((c) => c.url.includes('api.openstreetmap.org')), "its tags asked of OpenStreetMap's API");
check(osm.phone === '+41 31 311 11 11' && osm.weekHours[0] === 'Monday: 08:00–20:00' && osm.wheelchair === 'Wheelchair accessible' && osm.open, 'hours, open state, phone, wheelchair from its tags');
const row = await PlaceSearch.details({ title: 'Bar', info: { openingHours: 'Mo-Su 17:00-sunset', website: 'bar.ch' } });
check(row.weekHours.length === 0 && row.hoursText === 'Mo-Su 17:00-sunset' && row.open === null && row.website === 'https://bar.ch',
  'hours it cannot read: shown as mapped, not as open or closed');
const pic = await PlaceSearch.details({ title: 'Kiosk', info: {}, photo: 'https://example.org/logo.png', photoIsLogo: true });
check(pic.photos.length === 1 && pic.photos[0].url === 'https://example.org/logo.png' && pic.photos[0].logo, "the row's photo (or logo) as it is");

calls = [];
await PlaceSearch.enrich([{ title: 'Bahnhof', subtitle: '', category: '', address: '', kind: 'other', lngLat: [7.44, 46.95], origin: 'place', source: 'osm', id: 'osm:W5', distance: null }]);
check(calls.some((c) => c.url.includes('api.openstreetmap.org')) && !calls.some((c) => c.url.includes('overpass')), "OpenStreetMap's API failing: no details, Overpass not asked");
calls = [];
check((await PlaceSearch.reverse([7.4474, 46.948]))?.title !== undefined && calls.every((c) => c.url.includes('photon.komoot.io')), 'a pin: Photon');

console.log('search: the engine (its meta lists "search-tags" and "reverse-poi")');
features = ['search-tags', 'reverse-poi'];
await KANTE.ready(true);
calls = [];
searches.length = 0;
a = await PlaceSearch.search('apotheke', { center, origin: center });
let q = searches[0];
check(!calls.some((c) => /photon|openstreetmap|wikidata/.test(c.url)) && engineCalls().length === 2, 'the engine only: no Photon, OpenStreetMap API or Wikidata');
check(JSON.stringify(q?.tags) === '["amenity:pharmacy","shop:chemist"]' && q.radiusM === 1500 && q.limit === 40 && q.named === 40 && q.q === '' && !q.within,
  "the category's OpenStreetMap tags, within 1.5 km, 40 places and the nearest 40 with a name");
const best = a.results.find((r: { title: string }) => r.title === 'Apotheke Bubenberg');
check(a.category === 'Pharmacies' && best?.id === 'poi:8' && best.kind === 'health' && best.address === 'Marktgasse 2, Bern' && best.category === 'Pharmacy',
  "a place mapped: the engine's id, icon kind, kind and address");
check(best?.hours === 'Mo-Su 08:00-20:00' && best.website === 'https://bubenberg.ch' && best.photo === 'https://commons.wikimedia.org/x.jpg' && best.phone === '+41 31 000 00 00'
  && best.wheelchair === 'yes' && best.score === 5.4 && best.details === true && best.openNow != null, "its details as enrich() would add them, prominence / 10 as the score");
check(JSON.stringify(a.results.map((r: { id: string }) => r.id)) === '["poi:8","poi:12","poi:4","poi:16"]'
  && a.results[1].unnamed && a.results[2].unnamed && !a.results[0].unnamed,
  'nearest first, a place without a name ("Pharmacy (Amavita)") as if 250 m farther: the named one at 152 m before them');
check(searches.length === 2 && searches[1].radiusM === 6000 && searches[1].tags.length === 2, 'fewer than six (four): asked again within 6 km, as Photon was');
byTag = [...byTag, ...[30, 31, 32].map((i) => pharmacy(i, `Apotheke ${i}`, 7.45))];
searches.length = 0;
await PlaceSearch.search('pharmacy', { center: [7.46, 46.95], origin: center });
check(searches.length === 2, 'seven, five of them with a name: widened (those without one are not what Photon counted)');
byTag = [...byTag, pharmacy(33, 'Apotheke 33', 7.45)];
searches.length = 0;
await PlaceSearch.search('pharmacy', { center: [7.48, 46.95], origin: center });
check(searches.length === 1, 'six or more with a name: not widened');
calls = [];
await PlaceSearch.search('apotheke', { center: [7.46, 46.95], origin: center });
check(!engineCalls().length, 'the same search again: its answer kept');
searches.length = 0;
await PlaceSearch.search('apotheke', { center, origin: center, bbox: [7.44, 46.94, 7.46, 46.96] });
q = searches[0];
check(searches.length === 1 && !!q.within && q.radiusM == null && Math.abs(q.within.southWest!.lonE7 - 74400000) < 2, '"Search this area": inside the box, not widened');
searches.length = 0;
a = await PlaceSearch.search('Zytglogge', { center, origin: center });
q = searches[0];
check(q?.q === 'Zytglogge' && q.limit === 30 && !q.tags.length && a.category === null, 'a name: the engine searched by it');
check(a.results.length === 1 && a.results[0].id === 'poi:20', "only its places (its stations are the search bar's own)");
calls = [];
const card = await PlaceSearch.details({ title: 'Migros', id: 'poi:30', info: { wikidata: 'Q2', brandWikidata: 'Q3', logo: 'https://commons.wikimedia.org/logo.svg' } });
check(calls.length === 1 && calls[0].url.includes('wikidata.org') && card.photos.length === 1 && card.photos[0].logo && card.photos[0].url.endsWith('logo.svg'),
  "a card of the engine's without a photo: Wikidata asked for one (the engine lacks \"search-pictures\"), none there: its brand's logo");
calls = [];
check((await PlaceSearch.reverse([7.4474, 46.948]))?.title === 'Kramgasse 12', "a pin: the engine's Reverse, an outbuilding's number (12.1) as its house's");
check((await PlaceSearch.reverse([7.45, 46.95]))?.title === 'Near Bärenpark' && !calls.some((c) => c.url.includes('photon')), '"Near …" beyond 80 m; Photon not asked');
check((await PlaceSearch.reverse([7.45, 46.95], { via: 'photon' }))?.title !== undefined && calls.some((c) => c.url.includes('photon')), "via: 'photon' asks Photon (search-eval's reference)");
calls.length = 0;
check((await PlaceSearch.reverse([9.175, 47.66]))?.title !== 'Pinned location' && calls.some((c) => c.url.includes('photon')), 'a pin the engine knows nothing at (beyond the border): Photon asked');
check((await PlaceSearch.reverse([7.44, 46.95]))?.title === 'Studio 2.1', "a place under the pin keeps a name ending in a number");

console.log("photos: Wikidata for the engine's places it may lack them for");
const { nearestPool } = await import(new URL('places.ts', SRC).href);
const engineRow = (id: string, wikidata: string, photo = '') => ({ title: id, subtitle: '', category: 'Pharmacy', address: '', kind: 'health', lngLat: center,
  origin: 'place', source: 'osm', id, distance: null, details: true, photo, score: 1, info: { wikidata } });
let rows = [engineRow('poi:40', 'Q5'), engineRow('poi:41', 'Q6', 'https://commons.wikimedia.org/y.jpg'), engineRow('poi:42', 'Q7')];
check(PlaceSearch.wantsDetails(rows), 'an engine without "search-pictures": its places with a Wikidata item and no photo want one');
calls = [];
await PlaceSearch.enrich(rows);
const asked = calls.filter((c) => c.url.includes('wikidata.org'));
check(asked.length === 1 && asked[0].url.endsWith('ids=Q5|Q7') && !calls.some((c) => c.url.includes('openstreetmap')),
  'Wikidata asked once, for those two (not the one with a photo); not OpenStreetMap: the engine gave their details');
check(rows[0].photo.includes('Apotheke%20Weit.jpg') && rows[0].score === 3 && rows[2].photo === '' && rows[1].photo.endsWith('y.jpg'),
  "Q5's photo (+2 to its score); Q7 has none; the photo it had kept");
features = ['search-tags', 'reverse-poi', 'search-pictures'];
await KANTE.ready(true);
rows = [engineRow('poi:43', 'Q8')];
calls = [];
check(!PlaceSearch.wantsDetails(rows) && (await PlaceSearch.enrich(rows))[0].photo === '' && !calls.length,
  'an engine with "search-pictures" (every picture its places have): Wikidata not asked');
calls = [];
const card2 = await PlaceSearch.details({ title: 'Coop', id: 'poi:31', info: { wikidata: 'Q9', logo: 'https://commons.wikimedia.org/coop.svg' } });
check(!calls.length && card2.photos[0]?.logo, "and a card of its: its brand's logo, Wikidata not asked");
// an item Wikidata has no picture for (deleted, redirected to one without, neither P18 nor P154): the engine fetched it
// when it was built, so a place naming it has no photo, and none is looked for
calls = [];
const card3 = await PlaceSearch.details({ title: 'Brunnen', id: 'poi:32', info: { wikidata: 'Q10', brandWikidata: 'Q11' } });
rows = [engineRow('poi:44', 'Q10')];
check(!calls.length && !card3.photos.length && !PlaceSearch.wantsDetails(rows) && (await PlaceSearch.enrich(rows))[0].photo === '' && !calls.length,
  'and a place whose item has no picture: none shown, Wikidata not asked');
const pool = nearestPool([
  ...Array.from({ length: 4 }, (_, i) => ({ id: `u${i}`, lngLat: [7.4474 + 0.0001 * i, 46.948] as LngLat, unnamed: true })),
  { id: 'n1', lngLat: [7.4527, 46.948] as LngLat }, { id: 'n2', lngLat: [7.4554, 46.948] as LngLat }], center, 3);
check(JSON.stringify(pool.map((r: { id: string }) => r.id)) === '["u0","u1","u2","n1","n2"]',
  "the pool categories.ts ranks: the 3 nearest (a place without a name counts 250 m farther), and the 3 nearest with a name");
check(PlaceSearch.matchCategory('polizeiposten') === 'Police' && PlaceSearch.matchCategory('gendarmerie') === 'Police', 'a police post: the police');

engineDown = true;
calls = [];
a = await PlaceSearch.search('apotheke', { center: [7.4, 46.9], origin: center });
check(a.results[0]?.id === 'osm:N1' && calls.some((c) => c.url.includes('photon.komoot.io')), 'the engine failing: Photon');
engineDown = false;

console.log('"open now"');
check(JSON.stringify(splitOpenNow('Apotheke jetzt geöffnet')) === '["apotheke",true]', 'German');
check(JSON.stringify(splitOpenNow('pharmacie ouvert')) === '["pharmacie",true]', 'French, at the end');
check(JSON.stringify(splitOpenNow('Open Air Kino')) === '["Open Air Kino",false]', 'a name with "Open" in it is left alone');
check(JSON.stringify(openFirst([{ openNow: false, n: 1 }, { openNow: null, n: 2 }, { openNow: true, n: 3 }]).map((r: { n: number }) => r.n)) === '[3,2]',
  'open first, then unknown; closed left out');

{
  const { fmtDist } = await import(new URL('util.ts', SRC).href);
  const shown = [3, 994, 995, 999, 999.9, 1000, 1049, 1051].map(fmtDist).join(', ');
  check(shown === '10 m, 990 m, 1.0 km, 1.0 km, 1.0 km, 1.0 km, 1.0 km, 1.1 km', `fmtDist at the unit's edge: ${shown}`);
  const card = [945, 949, 950, 951, 1049, 1051, 9949, 9950, 12400].map(PlaceSearch.formatDistance).join(', ');
  check(card === '950 m, 950 m, 1.0 km, 1.0 km, 1.0 km, 1.1 km, 9.9 km, 10 km, 12 km', `a place's distance at the unit's edge: ${card}`);
}

console.log(`
${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
