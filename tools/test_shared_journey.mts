import assert from 'node:assert/strict';

const { readSharedJourney, sharedJourneyUrl, sharedQuery } = await import(new URL('../src/shared-journey.ts', import.meta.url).href);
const day = new Date(2026, 11, 2, 23, 59, 40);
const trip = {
  from: { title: 'Bern, Bahnhof', lngLat: [7.44, 46.95] },
  to: { title: 'Café A&B #1', subtitle: 'Entrée · Zürich', lngLat: [8.54, 47.38], kanteId: 'st:test' },
  mode: 'dep', at: day.getTime() / 1000, rides: 'IC8|2026-12-02|3|5', description: 'IC 8 → Tram 6\nZürich HB',
};
const url = new URL(sharedJourneyUrl('https://app.test/sub/?engine=off#settings', trip));
assert.equal(url.pathname, '/sub/');
assert.equal(url.search, '');
const opened = readSharedJourney(url.hash);
assert.deepEqual(JSON.parse(JSON.stringify(opened)), trip);
assert.equal(sharedJourneyUrl(url.href, opened), url.href);
assert.deepEqual(sharedQuery(opened), { mode: 'dep', date: '2026-12-02', time: '23:59' });
assert.deepEqual(sharedQuery({ ...opened, mode: 'arr' }), { mode: 'arr', date: '2026-12-03', time: '00:00' });

const walk = { ...trip, rides: '', description: 'On foot' };
assert.equal(readSharedJourney(new URL(sharedJourneyUrl(url.href, walk)).hash).rides, '');
for (const hash of ['#settings', '#journey=%', '#journey=null', '#journey={}',
  '#journey=' + encodeURIComponent(JSON.stringify({ ...trip, to: { title: 'Invalid pin', lngLat: [200, 95] } }))]) {
  assert.equal(readSharedJourney(hash), null);
}
console.log('Shared stops, descriptions, times, walk-only routes and second-generation links round-trip.');
