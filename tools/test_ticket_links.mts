// Tests for src/ticket-links.ts and src/stop-region.ts: the ticket is bought from the shop of the country the
// journey starts in, with the formats seen in a real browser (docs/regions.md, "Ticket shops"); what the data has at a stop
// follows its country's region (src/regions.ts). Offline.
//
//   node tools/test_ticket_links.mts
import assert from 'node:assert/strict';
import { shopFor, ticketLinkFor } from '../src/ticket-links.ts';
import { countryOfCall, coveredCountries, hasAtStop } from '../src/stop-region.ts';
import { uicNumberOf } from '../src/station-id.ts';
import { SWITZERLAND, feedHas, setRegions, type Region } from '../src/regions.ts';

let n = 0;
const test = (name: string, fn: () => void) => { fn(); n++; console.log(`  ok    ${name}`); };
// Sunday 20 December 2026, 10:00 in Berlin, Vienna and Zürich (CET, UTC+1)
const at10 = Date.UTC(2026, 11, 20, 9, 0);

test('the country of a stop call', () => {
  assert.equal(countryOfCall({ quay: { stationId: 'st:Parentch:1:sloid:7000' } }), 'ch');
  assert.equal(countryOfCall({ quay: { stationId: 'de:09162:6' } }), 'de');
  assert.equal(countryOfCall({ quay: { stationId: 'x', sloid: 'at:49:1349:0:1' } }), 'at', 'else its boarding point');
  assert.equal(countryOfCall({ quay: null }), null);
  // the number the shops take, from the ids the app holds (the engine's, and the bare numbers of old)
  assert.equal(uicNumberOf('st:Parent8000261'), '8000261');
  assert.equal(uicNumberOf('st:Parentch:1:sloid:7000'), '8507000');
  assert.equal(uicNumberOf('st:ch:1:sloid:91187'), '8591187', 'a Swiss stop without a parent row');
  assert.equal(uicNumberOf('8000261'), '8000261');
  assert.equal(uicNumberOf('st:de:09162:6'), null);
  assert.equal(uicNumberOf('st:at:49:1349'), null);
  assert.equal(uicNumberOf(null), null);
});

// regions as an engine covering the three would list them (the features it has data for: contracts.md)
const region = (id: string, countries: string[], features: string[], feed: string): Region => ({ ...SWITZERLAND, id, name: id, countries, features: new Set(features), feeds: [{ ...SWITZERLAND.feeds[0], id: feed }] });
const DACH = [SWITZERLAND, region('de', ['de'], ['live', 'platforms'], 'delfi'), region('at', ['at'], ['platforms'], 'mvo-rail')];
test('what the data has: a trip\'s by its feed, a stop\'s by its country\'s region', () => {
  // Switzerland alone (an engine without regions): everything, as before
  setRegions(null);
  assert.equal(feedHas('', 'formation'), true);
  assert.deepEqual([...coveredCountries()], ['ch', 'li']);
  setRegions(DACH);
  // a coach order and a forecast are the Swiss feed's trips', wherever they stop
  assert.equal(feedHas('', 'formation'), true);
  assert.equal(feedHas('ch', 'occupancy'), true);
  assert.equal(feedHas('delfi', 'formation'), false);
  assert.equal(feedHas('delfi', 'live'), true);
  assert.equal(feedHas('mvo-rail', 'live'), false);
  assert.equal(hasAtStop({ quay: { stationId: 'st:at:49:1349' } }, 'fare'), false);
  assert.equal(hasAtStop({ quay: { stationId: 'st:de:06412:10' } }, 'fare'), false);
  // a station no region lists (the Swiss timetable's Milano Centrale), or none known: the first region's (Swiss)
  assert.equal(hasAtStop({ quay: { stationId: 'st:Parent8300046' } }, 'fare'), true);
  assert.equal(hasAtStop({ quay: null }, 'fare'), true);
  assert.deepEqual([...coveredCountries()].sort(), ['at', 'ch', 'de', 'li']);
  setRegions(null);
});

test('Switzerland: sbb.ch for this connection, as before', () => {
  const t = ticketLinkFor({ name: 'Bern', id: 'st:Parentch:1:sloid:7000' }, { name: 'Zürich HB', id: 'st:Parentch:1:sloid:3000' }, at10)!;
  assert.equal(t.shop, 'sbb');
  assert.equal(t.label, 'sbb.ch');
  assert.equal(t.url, 'https://www.sbb.ch/en/offer?stops=Bern_I8507000%7EZ%C3%BCrich+HB_I8503000&day=2026-12-20&time=10_00&moment=dep&trip=0_0');
  assert.equal(t.exact, true);
});

test('starting in Switzerland, ending in Germany: still sbb.ch', () => {
  const t = ticketLinkFor({ name: 'Basel SBB', id: 'st:Parentch:1:sloid:10' }, { name: 'Freiburg(Breisgau) Hbf', id: 'st:Parent8000107' }, at10)!;
  assert.equal(t.shop, 'sbb');
  assert.match(t.url, /stops=Basel\+SBB_I8500010%7EFreiburg%28Breisgau%29\+Hbf_I8000107/);
});

test('Germany: bahn.de with both EVA numbers (Berlin Hbf → München Hbf, seen in Brave)', () => {
  const t = ticketLinkFor({ name: 'Berlin Hbf', id: 'st:Parent8011160' }, { name: 'München Hbf', id: 'st:Parent8000261' }, at10)!;
  assert.equal(t.shop, 'db');
  assert.equal(t.label, 'bahn.de');
  assert.equal(t.url, 'https://www.bahn.de/buchung/fahrplan/suche#sts=true&so=Berlin%20Hbf&zo=M%C3%BCnchen%20Hbf'
    + '&soid=A%3D1%40L%3D8011160%40&zoid=A%3D1%40L%3D8000261%40&hd=2026-12-20T10%3A00%3A00&hza=D&kl=2');
  assert.equal(t.exact, true);
});

test('Germany without EVA numbers: bahn.de\'s search, not a link that finds nothing', () => {
  const t = ticketLinkFor({ name: 'Hamburg Hbf', id: 'st:de:02000:10950' }, { name: 'Köln Hbf', id: 'st:de:05315:11201' }, at10)!;
  assert.equal(t.shop, 'db');
  assert.equal(t.url, 'https://www.bahn.de/buchung/fahrplan/suche');
  assert.equal(t.exact, false);
});

test('Germany and Austria by registry key: the number the engine sends with the quay (EVA, not UIC)', () => {
  // Frankfurt (Main) Hbf is EVA 8000105 (UIC 8011068), Wien Hbf EVA 8103000 (UIC 8101003)
  const fra = { name: 'Frankfurt (Main) Hbf', id: 'st:de:06412:10', number: 8000105 };
  const wien = { name: 'Wien Hbf', id: 'st:at:49:1349', number: 8103000 };
  const db = ticketLinkFor(fra, wien, at10)!;
  assert.equal(db.shop, 'db');
  assert.equal(db.exact, true);
  assert.match(db.url, /&soid=A%3D1%40L%3D8000105%40&zoid=A%3D1%40L%3D8103000%40&/);
  assert.equal(ticketLinkFor(wien, fra, at10)!.url, 'https://shop.oebbtickets.at/de/ticket?stationOrigEva=8103000&stationDestEva=8000105&outwardDateTime=2026-12-20T10%3A00');
  // one end without a number: as before
  assert.equal(ticketLinkFor(fra, { ...wien, number: null }, at10)!.exact, false);
  // the number an id carries stays the id's (a Swiss station's: the engine sends none for it)
  assert.match(ticketLinkFor({ name: 'Bern', id: 'st:Parentch:1:sloid:7000' }, fra, at10)!.url, /Bern_I8507000%7EFrankfurt\+%28Main%29\+Hbf_I8000105/);
});

test('Austria: ÖBB by EVA numbers, else by names (both seen in Brave)', () => {
  const t = ticketLinkFor({ name: 'Wien Hbf', id: 'st:Parent8103000' }, { name: 'Salzburg Hbf', id: 'st:Parent8100002' }, at10)!;
  assert.equal(t.shop, 'oebb');
  assert.equal(t.label, 'ÖBB');
  assert.equal(t.url, 'https://shop.oebbtickets.at/de/ticket?stationOrigEva=8103000&stationDestEva=8100002&outwardDateTime=2026-12-20T10%3A00');
  const byName = ticketLinkFor({ name: 'Innsbruck Hbf', id: 'st:x', country: 'at' }, { name: 'Graz Hbf', id: 'st:at:46:2' }, at10)!;
  assert.equal(byName.url, 'https://shop.oebbtickets.at/de/ticket?stationOrigName=Innsbruck%20Hbf&stationDestName=Graz%20Hbf&outwardDateTime=2026-12-20T10%3A00');
  assert.equal(byName.exact, true);
});

test('cross-border: the shop of the country the journey starts in', () => {
  assert.equal(shopFor({ name: 'München Hbf', id: 'st:Parent8000261' }), 'db');
  assert.equal(ticketLinkFor({ name: 'München Hbf', id: 'st:Parent8000261' }, { name: 'Zürich HB', id: 'st:Parentch:1:sloid:3000' }, at10)!.shop, 'db');
  assert.equal(ticketLinkFor({ name: 'Salzburg Hbf', id: 'st:Parent8100002' }, { name: 'München Hbf', id: 'st:Parent8000261' }, at10)!.shop, 'oebb');
  assert.equal(ticketLinkFor({ name: 'Zürich HB', id: 'st:Parentch:1:sloid:3000' }, { name: 'Wien Hbf', id: 'st:Parent8103000' }, at10)!.shop, 'sbb');
});

test('sbb.ch where the Swiss timetable starts a journey abroad, or the id does not say; nothing without a time', () => {
  assert.equal(shopFor({ name: 'Milano Centrale', id: 'st:Parent8300046' }), 'sbb');
  assert.equal(ticketLinkFor({ name: 'Somewhere', id: 'x:1' }, { name: 'Bern', id: 'st:Parentch:1:sloid:7000' }, at10)!.shop, 'sbb');
  assert.equal(shopFor({ name: 'Wien Hbf', id: 'st:at:49:1349' }), 'oebb');
  assert.equal(ticketLinkFor({ name: 'Bern', id: 'st:Parentch:1:sloid:7000' }, { name: 'Thun', id: 'st:Parentch:1:sloid:7100' }, NaN), null);
});

test('summer time: the wall clock of the three countries (CEST)', () => {
  const t = ticketLinkFor({ name: 'Berlin Hbf', id: 'st:Parent8011160' }, { name: 'München Hbf', id: 'st:Parent8000261' }, Date.UTC(2027, 6, 1, 6, 5))!;
  assert.match(t.url, /hd=2027-07-01T08%3A05%3A00/);
});

console.log(`\n${n} passed`);
