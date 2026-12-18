import assert from 'node:assert/strict';
import { create, fromBinary, toBinary } from '@bufbuild/protobuf';
import { Mode } from '../src/kante-api.ts';
import { SharedJourneySchema } from '../src/gen/kante/v1/engine_pb.js';

const { linkPage, makesRides, readSharedJourney, ridesKey, sameEnds, sameRides, shareId, shareRecord, sharedFromRecord, sharedJourneyUrl, sharedQuery, shortShareUrl, valid } =
  await import(new URL('../src/shared-journey.ts', import.meta.url).href);
const day = new Date(Date.UTC(2026, 11, 2, 22, 59, 40)); // 23:59:40 in Zurich (the times below are Swiss, in any zone)
const rides = '1.TA.91-8-B-j26-1.1.H|2026-12-02|3|5 1.TA.31-6-j26-1.12.R|2026-12-02|14|22';
const description = '23:59 – 00:41 · IC 8 → Tram 6\n23:59 Bern → 00:56 Zürich HB · IC 8\n01:02 Zürich HB → 01:10 Kunsthaus · Tram 6';
// A journey as the Share button has it: the rides in full, the description (its places to the API's 10⁷ of a degree)
const full = {
  from: { title: 'Bern, Bahnhof', lngLat: [7.4391346, 46.9488312], kanteId: 'st:8507000' },
  to: { title: 'Café A&B #1 ~ (Nord)', subtitle: 'Entrée · Zürich', lngLat: [8.54021, 47.37806], kanteId: 'st:test' },
  mode: 'dep', at: Math.floor(day.getTime() / 1000), rides, description,
};
const plain = (o: unknown) => JSON.parse(JSON.stringify(o));
// What the engine keeps and gives back (SaveShare, GetShare): the message, through the wire
// eslint-disable-next-line @typescript-eslint/no-explicit-any
const kept = (r: any) => fromBinary(SharedJourneySchema, toBinary(SharedJourneySchema, create(SharedJourneySchema, r)));

// ---- The short link: the engine keeps the journey whole ----
assert.equal(shortShareUrl('https://justmycode37.github.io/Santiago-de-Claude/?x=1#settings', 'https://justmycode37.github.io/Santiago-de-Claude/',
  'https://kante.omniroute.app', 'Ab3dE6fG9h'), 'https://kante.omniroute.app/s/Ab3dE6fG9h');
assert.equal(shortShareUrl('http://localhost:8000/?kante=http://127.0.0.1:8080', 'https://justmycode37.github.io/Santiago-de-Claude/',
  'http://127.0.0.1:8080', 'Ab3dE6fG9h'), 'http://localhost:8000/?kante=http://127.0.0.1:8080#s=Ab3dE6fG9h', 'a copy the engine\'s page does not lead to points at itself');
// A packaged app (https://localhost) shares as the published app (config.js appUrl), whose link the engine's page leads to
const PAGES = 'https://justmycode37.github.io/Santiago-de-Claude/';
assert.equal(shortShareUrl(linkPage('https://localhost/', PAGES), PAGES, 'https://kante.omniroute.app', 'Ab3dE6fG9h'), 'https://kante.omniroute.app/s/Ab3dE6fG9h');
assert.equal(linkPage('http://localhost:8000/?dev', undefined), 'http://localhost:8000/?dev', 'no appUrl: the page itself');
for (const bad of ['', 'javascript:alert(1)', 'not a url', 42]) assert.equal(linkPage('https://localhost/', bad), 'https://localhost/', `appUrl ${bad}`);
assert.ok(sharedJourneyUrl(linkPage('https://localhost/', PAGES), full).startsWith(PAGES + '#'), 'a link without the engine starts with the published app too');
assert.equal(shareId('#s=Ab3dE6fG9h'), 'Ab3dE6fG9h');
for (const h of ['#s=', '#s=Ab3dE6fG9', '#s=Ab3dE6fG9h1', '#s=Ab3dE6fG9/', '#r=Ab3dE6fG9h']) assert.equal(shareId(h), null, h);
// What is sent is what comes back: nothing is lost, nothing else goes
const record = shareRecord({ ...full, from: { ...full.from, photo: 'x.jpg', origin: 'kante' } });
assert.deepEqual(Object.keys(record.from).filter((k) => record.from[k] !== undefined).sort(), ['kanteId', 'pos', 'title']);
assert.deepEqual(plain(sharedFromRecord(kept(record))), full);
assert.equal(shareRecord({ ...full, description: undefined }).description, '');
// The sender's settings go along, for the receiver to find the rides with them when their own do not offer them
const options = { walkSpeed: 1.5, transferMarginS: 0, modes: [Mode.RAIL] };
const back = sharedFromRecord(kept(shareRecord({ ...full, options }))).options;
assert.deepEqual({ walkSpeed: back.walkSpeed, transferMarginS: back.transferMarginS, modes: back.modes, maxTransfers: back.maxTransfers }, { ...options, maxTransfers: undefined });
assert.equal(sharedFromRecord(kept(record)).options, undefined, 'no options: none');
assert.equal(sharedFromRecord(kept(shareRecord({ ...full, core: rides.split(' ')[1] }))).core, rides.split(' ')[1]);
// A journey through a via station: the station and the least stay there go along
const olten = { title: 'Olten', subtitle: 'Train', lngLat: [7.9077161, 47.3519353], kanteId: 'st:Parentch:1:sloid:2000', stayS: 1800 };
const withVia = { ...full, via: olten };
assert.deepEqual(plain(sharedFromRecord(kept(shareRecord(withVia)))), plain(withVia));
assert.equal(sharedFromRecord(kept(record)).via, undefined, 'no via: none');
// …checked as the ends are: a stay of whole seconds up to 12 h
assert.deepEqual(plain(valid(withVia)), plain(withVia));
// any place may be one (an engine with "via_place"): a dropped pin on a ski field, without an id
const pinVia = { title: 'Dropped pin', lngLat: [7.5602, 46.4801], stayS: 3600 };
assert.deepEqual(plain(valid({ ...full, via: pinVia })), plain({ ...full, via: { ...pinVia, kanteId: undefined, subtitle: undefined } }));
assert.equal(valid({ ...full, via: { ...olten, kanteId: 'poi:1' } }).via.kanteId, 'poi:1');
for (const via of [{ ...olten, kanteId: 7 }, { ...olten, stayS: -60 }, { ...olten, stayS: 90.5 },
  { ...olten, stayS: 43260 }, { ...olten, stayS: '600' }, { ...olten, lngLat: [200, 95] }, { ...olten, title: ' ' }, null]) {
  assert.equal(valid({ ...full, via }), null, JSON.stringify(via));
}
// A slower walk to the first stop leaves earlier (arriving by: a slower last walk gets there later): looked for from then
assert.deepEqual(sharedQuery(full, 10), { mode: 'dep', date: '2026-12-02', time: '23:49', at: Date.UTC(2026, 11, 2, 22, 49) });
assert.deepEqual(sharedQuery({ ...full, mode: 'arr' }, 30), { mode: 'arr', date: '2026-12-03', time: '00:30', at: Date.UTC(2026, 11, 2, 23, 30) });
// The second 02:45 of the autumn night (CET, after the clocks went back) stays the second: the moment goes with the
// wall time, and is taken only while date and time still read as it (the time picker sets them without it)
const { fromSwiss } = await import(new URL('../src/swiss-time.ts', import.meta.url).href);
const second = Date.UTC(2026, 9, 25, 1, 45);
for (const mode of ['dep', 'arr']) {
  const q = sharedQuery({ ...full, mode, at: second / 1000 });
  assert.deepEqual([q.date, q.time], ['2026-10-25', '02:45']);
  assert.equal(fromSwiss(q.date, q.time, q.at), second, mode);
  assert.equal(fromSwiss(q.date, q.time), second - 3600e3, 'without it: the first 02:45');
  assert.equal(fromSwiss(q.date, '02:50', q.at), Date.UTC(2026, 9, 25, 0, 50), 'another time: read from the wall clock');
}
assert.equal(sharedFromRecord(null), null);
assert.equal(sharedFromRecord(kept({ ...record, mode: 0 })), null, 'no time mode');
assert.equal(sharedFromRecord(kept({ ...record, to: { title: 'x', pos: { latE7: 950_000_000, lonE7: 2_000_000_000 } } })), null);
assert.equal(sharedFromRecord(kept({ ...record, to: undefined })), null);

// ---- The connection is found by its rides in full, or by their key from a '#r=' link ----
assert.ok(sameRides(rides, rides));
assert.ok(sameRides(rides, ridesKey(rides)));
assert.ok(!sameRides(rides.replace('|14|', '|13|'), rides));
assert.ok(!sameRides(rides.replace('|14|', '|13|'), ridesKey(rides)), 'another boarding stop is another connection');
assert.ok(sameRides('', '') && !sameRides(rides, ''), 'a walk has no rides');
assert.match(ridesKey(rides), /^[0-9a-z]{1,7}$/);
// A bus to the first ride or from the last (the receiver's settings) is still the connection shared; another train is not
assert.ok(makesRides('bus12|2026-12-02|1|9 ' + rides, rides));
assert.ok(makesRides(rides + ' tram6|2026-12-02|2|5', rides));
assert.ok(!makesRides(rides.split(' ')[0], rides), 'all the rides');
assert.ok(!makesRides(rides.split(' ').reverse().join(' '), rides), 'in order');
assert.ok(!makesRides('bus12|2026-12-02|1|9 ' + rides, ridesKey(rides)), 'by key: only the same rides');
assert.ok(makesRides('', '') && !makesRides(rides, ''), 'a walk is a walk');

// ---- Without the engine: the journey in the link, '#r=' ----
// (places to 6 decimals, about 10 cm: with 5, a walk from the place could be routed along another path)
const trip = { ...full, from: { ...full.from, lngLat: [7.439135, 46.948831], kanteId: undefined }, rides: ridesKey(rides), description: undefined };
const url = new URL(sharedJourneyUrl('https://app.test/sub/?engine=off#settings', full));
assert.equal(url.pathname, '/sub/');
assert.equal(url.search, '');
assert.match(url.href, /\d$/, 'the link ends in a digit, which chat apps keep in it');
const opened = readSharedJourney(url.hash);
assert.deepEqual(plain(opened), plain(trip));
assert.equal(sharedJourneyUrl(url.href, opened), url.href);
assert.deepEqual(sharedQuery(opened), { mode: 'dep', date: '2026-12-02', time: '23:59', at: Date.UTC(2026, 11, 2, 22, 59) });
assert.deepEqual(sharedQuery({ ...opened, mode: 'arr' }), { mode: 'arr', date: '2026-12-03', time: '00:00', at: Date.UTC(2026, 11, 2, 23, 0) });
const walkOpened = readSharedJourney(new URL(sharedJourneyUrl(url.href, { ...full, mode: 'arr', rides: '' })).hash);
assert.equal(walkOpened.rides, '');
assert.equal(walkOpened.mode, 'arr');
// How far a place was from the sender's map is nothing to the receiver: the link goes without it (known bugs)
const far = readSharedJourney(new URL(sharedJourneyUrl(url.href, { ...full, from: { ...full.from, subtitle: 'Train · 158.8 km' },
  to: { ...full.to, subtitle: 'Restaurant · 620 m · Spitalgasse 4, Bern' } })).hash);
assert.equal(far.from.subtitle, 'Train');
assert.equal(far.to.subtitle, 'Restaurant · Spitalgasse 4, Bern');
assert.equal(opened.via, undefined, 'a link without a via station (as every link made before them) opens without one');
// a via station: five fields more, the link still ending in a digit
const viaUrl = sharedJourneyUrl(url.href, withVia);
assert.match(viaUrl, /\d$/);
assert.equal(new URL(viaUrl).hash.split('~').length, 16);
const viaOpened = readSharedJourney(new URL(viaUrl).hash);
assert.deepEqual(plain(viaOpened), plain({ ...trip, via: { ...olten, subtitle: undefined, lngLat: [7.907716, 47.351935] } }));
assert.equal(sharedJourneyUrl(url.href, viaOpened), viaUrl);
const badStay = new URL(viaUrl).hash.split('~');
badStay[13] = '-1';
assert.equal(readSharedJourney(badStay.join('~')), null, 'a stay that is not one');
assert.equal(readSharedJourney(new URL(viaUrl).hash.split('~').slice(0, 15).join('~')), null, 'a via station cut short');
// a via place: the same five fields, its id empty (only a station's goes in the link)
const pinUrl = sharedJourneyUrl(url.href, { ...full, via: { ...pinVia, kanteId: 'poi:1' } });
assert.equal(new URL(pinUrl).hash.split('~').length, 16);
assert.equal(new URL(pinUrl).hash.split('~')[12], '');
assert.deepEqual(plain(readSharedJourney(new URL(pinUrl).hash).via), plain({ title: 'Dropped pin', lngLat: [7.5602, 46.4801], stayS: 3600 }));
// two stations 13 m apart (Bern Matte, Bern Münsterplattform), one the start and the other the via, or the destination:
// the start's station id goes along (a field more, after the destination's), else the receiver would take them for one
// place (sameEnds()) and drop the via, or refuse the trip
const matte = { title: 'Bern Matte', lngLat: [7.4512, 46.94643], kanteId: 'st:matte' };
const muenster = { title: 'Bern Münsterplattform', lngLat: [7.45137, 46.94648], kanteId: 'st:muenster' };
assert.ok(!sameEnds(matte, muenster) && sameEnds({ ...matte, kanteId: undefined }, muenster), 'two stations beside each other: told apart by their ids alone');
for (const [j, n] of [[{ ...full, from: matte, via: { ...muenster, stayS: 600 } }, 17], [{ ...full, from: matte, to: muenster }, 12]] as const) {
  const u = sharedJourneyUrl(url.href, j), f = new URL(u).hash.split('~');
  assert.equal(f.length, n);
  assert.equal(f[7], 'st:matte');
  assert.match(u, /\d$/);
  const o = readSharedJourney(new URL(u).hash);
  assert.equal(o.from.kanteId, 'st:matte');
  assert.ok(!sameEnds(o.via ?? o.to, o.from), 'opened, its ends still apart');
  assert.equal(sharedJourneyUrl(url.href, o), u, 'and shared on as it came');
}
// ...only then: a start far from the rest goes without it, as before (readers made before it open the link)
assert.equal(new URL(sharedJourneyUrl(url.href, { ...full, from: matte })).hash.split('~').length, 11);
assert.equal(new URL(sharedJourneyUrl(url.href, { ...withVia, from: matte })).hash.split('~').length, 16);
// told apart by the places as the link writes them (6 decimals), as the receiver reads them: 25.02 m apart as given,
// 24.91 m in the link (each rounded towards the other)
const L = 46.9465;
const a = { ...matte, lngLat: [7.4512, L + 0.000224 + 0.00000049] }, b = { ...muenster, lngLat: [7.4512, L - 0.00000049] };
const ab = sharedJourneyUrl(url.href, { ...full, from: a, to: b });
assert.equal(new URL(ab).hash.split('~').length, 12, 'apart as given, together as written: the start\'s id goes along');
assert.ok(!sameEnds(readSharedJourney(new URL(ab).hash).to, readSharedJourney(new URL(ab).hash).from));
const twelve = new URL(sharedJourneyUrl(url.href, { ...full, from: matte, to: muenster })).hash.split('~');
twelve[7] = 'poi:1';
assert.equal(readSharedJourney(twelve.join('~')), null, 'a twelfth field that is no station');
const before = url.hash.split('~');
before[5] = 'Train+%C2%B7+1.2+km';
assert.equal(readSharedJourney(before.join('~')).to.subtitle, 'Train', 'nor from a link made before');

// ---- The first links keep opening, whole ----
const old = '#journey=' + encodeURIComponent(JSON.stringify({ ...full, from: { ...full.from, photo: 'x.jpg' } }));
assert.deepEqual(plain(readSharedJourney(old)), full);

for (const hash of ['#settings', '#journey=%', '#journey=null', '#journey={}', '#r=', '#r=d1~a', url.hash.slice(0, -12), url.hash.replace(trip.rides, 'X'), url.hash + '~1',
  '#journey=' + encodeURIComponent(JSON.stringify({ ...full, to: { title: 'Invalid pin', lngLat: [200, 95] } })),
  sharedJourneyUrl('https://app.test/', { ...full, to: { title: 'Invalid pin', lngLat: [200, 95] } }).slice('https://app.test/'.length)]) {
  assert.equal(readSharedJourney(hash), null, hash);
}
const short = 'https://kante.omniroute.app/s/Ab3dE6fG9h'.length, compact = sharedJourneyUrl('https://justmycode37.github.io/Santiago-de-Claude/', full).length,
  first = ('https://justmycode37.github.io/Santiago-de-Claude/' + old).length;
console.log(`Shared journeys: ${short} characters kept by the engine, ${compact} without it, ${first} for the first links; all open whole.`);
