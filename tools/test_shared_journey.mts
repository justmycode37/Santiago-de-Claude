import assert from 'node:assert/strict';

const { readSharedJourney, ridesKey, sharedJourneyUrl, sharedQuery } = await import(new URL('../src/shared-journey.ts', import.meta.url).href);
const day = new Date(2026, 11, 2, 23, 59, 40);
const trip = {
  from: { title: 'Bern, Bahnhof', lngLat: [7.43913, 46.94883] },
  to: { title: 'Café A&B #1 ~ (Nord)', subtitle: 'Entrée · Zürich', lngLat: [8.54021, 47.37806], kanteId: 'st:test' },
  mode: 'dep', at: Math.floor(day.getTime() / 1000), rides: '',
};
const rides = '1.TA.91-8-B-j26-1.1.H|2026-12-02|3|5 1.TA.31-6-j26-1.12.R|2026-12-02|14|22';
trip.rides = ridesKey(rides);
assert.match(trip.rides, /^[0-9a-z]{1,7}$/);
assert.notEqual(ridesKey(rides.replace('|14|', '|13|')), trip.rides, 'another boarding stop is another connection');
assert.equal(ridesKey(''), '', 'a walk has no rides');
const url = new URL(sharedJourneyUrl('https://app.test/sub/?engine=off#settings', trip));
assert.equal(url.pathname, '/sub/');
assert.equal(url.search, '');
assert.match(url.href, /\d$/, 'the link ends in a digit, which chat apps keep in it');
const opened = readSharedJourney(url.hash);
assert.deepEqual(JSON.parse(JSON.stringify(opened)), trip);
assert.equal(sharedJourneyUrl(url.href, opened), url.href);
assert.deepEqual(sharedQuery(opened), { mode: 'dep', date: '2026-12-02', time: '23:59' });
assert.deepEqual(sharedQuery({ ...opened, mode: 'arr' }), { mode: 'arr', date: '2026-12-03', time: '00:00' });

// Coordinates to about a metre; the search result's other fields stay out
const rounded = readSharedJourney(new URL(sharedJourneyUrl(url.href, { ...trip, from: { ...trip.from, lngLat: [7.439134567, 46.948831234], photo: 'x.jpg' } })).hash);
assert.deepEqual(rounded.from.lngLat, [7.43913, 46.94883]);
assert.equal('photo' in rounded.from, false);

const walk = { ...trip, mode: 'arr', rides: '' };
const walkOpened = readSharedJourney(new URL(sharedJourneyUrl(url.href, walk)).hash);
assert.equal(walkOpened.rides, '');
assert.equal(walkOpened.mode, 'arr');

// Links from before keep opening
const old = '#journey=' + encodeURIComponent(JSON.stringify({ ...trip, rides,
  description: '23:59 – 00:41 · IC 8 → Tram 6\n23:59 Bern → 00:56 Zürich HB · IC 8\n01:02 Zürich HB → 01:10 Kunsthaus · Tram 6' }));
assert.deepEqual(JSON.parse(JSON.stringify(readSharedJourney(old))), trip);
const short = sharedJourneyUrl('https://app.test/', trip).length, long = ('https://app.test/' + old).length;
assert.ok(short * 3 < long, `a link of ${short} characters, against ${long} before`);

for (const hash of ['#settings', '#journey=%', '#journey=null', '#journey={}', '#r=', '#r=d1~a', url.hash.slice(0, -12), url.hash.replace(trip.rides, 'X'), url.hash + '~1',
  '#journey=' + encodeURIComponent(JSON.stringify({ ...trip, to: { title: 'Invalid pin', lngLat: [200, 95] } })),
  sharedJourneyUrl('https://app.test/', { ...trip, to: { title: 'Invalid pin', lngLat: [200, 95] } }).slice('https://app.test/'.length)]) {
  assert.equal(readSharedJourney(hash), null, hash);
}
console.log(`Shared journeys round-trip in a link of ${short} characters (${long} before), old links still open.`);
