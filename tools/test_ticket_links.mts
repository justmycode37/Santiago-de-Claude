// Tests for src/ticket-links.ts and src/region-standin.ts: the ticket is bought from the shop of the country the
// journey starts in, with the formats seen in a real browser (docs/dach/tickets.md). Offline.
//
//   node tools/test_ticket_links.mts
import assert from 'node:assert/strict';
import { shopFor, ticketLinkFor } from '../src/ticket-links.ts';
import { capsAt, capsAtId, capsOf, countryOfCall, countryOfId, coveredCountries, evaOf } from '../src/region-standin.ts';

let n = 0;
const test = (name: string, fn: () => void) => { fn(); n++; console.log(`  ok    ${name}`); };
// Sunday 20 December 2026, 10:00 in Berlin, Vienna and Zürich (CET, UTC+1)
const at10 = Date.UTC(2026, 11, 20, 9, 0);

test('the country of a station by its id', () => {
  assert.equal(countryOfId('st:Parentch:1:sloid:7000'), 'CH');
  assert.equal(countryOfId('ch:1:sloid:3000'), 'CH');
  assert.equal(countryOfId('8507000'), 'CH');
  assert.equal(countryOfId('8011160'), 'DE');
  assert.equal(countryOfId('de:11000:900003201'), 'DE');
  assert.equal(countryOfId('at:49:1349:0:1'), 'AT');
  assert.equal(countryOfId('8103000'), 'AT');
  assert.equal(countryOfId('12345'), null);
  assert.equal(countryOfId(''), null);
  assert.equal(countryOfCall({ quay: { stationId: 'x', country: 'at' } }), 'AT', 'the engine\'s own word first');
  assert.equal(countryOfCall({ quay: { stationId: 'de:09162:6' } }), 'DE');
  assert.equal(evaOf('8000261'), '8000261');
  assert.equal(evaOf('de:09162:6'), null);
});

test('what each country\'s data has (plan decision 12)', () => {
  assert.equal(capsOf('CH').formation, true);
  assert.equal(capsOf('DE').formation, false);
  assert.equal(capsOf('DE').occupancy, false);
  assert.equal(capsOf('DE').farePerJourney, false);
  assert.equal(capsOf('AT').live, false);
  assert.equal(capsOf(null).farePerJourney, false);
  // at a stop: one the id does not place (the Swiss timetable's Milano Centrale) keeps what it had
  assert.equal(capsAtId('8300046').formation, true);
  assert.equal(capsAtId('8000105').formation, false);
  assert.equal(capsAt({ quay: { stationId: 'de:06412:10' } }).occupancy, false);
  assert.equal(capsAt({ quay: null }).farePerJourney, true);
  assert.deepEqual([...coveredCountries('')], ['CH', 'LI']);
  assert.deepEqual([...coveredCountries('?regions=CH,DE,AT')].sort(), ['AT', 'CH', 'DE', 'LI']);
});

test('Switzerland: sbb.ch for this connection, as before', () => {
  const t = ticketLinkFor({ name: 'Bern', id: '8507000' }, { name: 'Zürich HB', id: '8503000' }, at10)!;
  assert.equal(t.shop, 'sbb');
  assert.equal(t.label, 'sbb.ch');
  assert.equal(t.url, 'https://www.sbb.ch/en/offer?stops=Bern_I8507000%7EZ%C3%BCrich+HB_I8503000&day=2026-12-20&time=10_00&moment=dep&trip=0_0');
  assert.equal(t.exact, true);
});

test('starting in Switzerland, ending in Germany: still sbb.ch', () => {
  const t = ticketLinkFor({ name: 'Basel SBB', id: '8500010' }, { name: 'Freiburg(Breisgau) Hbf', id: '8000107' }, at10)!;
  assert.equal(t.shop, 'sbb');
  assert.match(t.url, /stops=Basel\+SBB_I8500010%7EFreiburg%28Breisgau%29\+Hbf_I8000107/);
});

test('Germany: bahn.de with both EVA numbers (Berlin Hbf → München Hbf, seen in Brave)', () => {
  const t = ticketLinkFor({ name: 'Berlin Hbf', id: '8011160' }, { name: 'München Hbf', id: '8000261' }, at10)!;
  assert.equal(t.shop, 'db');
  assert.equal(t.label, 'bahn.de');
  assert.equal(t.url, 'https://www.bahn.de/buchung/fahrplan/suche#sts=true&so=Berlin%20Hbf&zo=M%C3%BCnchen%20Hbf'
    + '&soid=A%3D1%40L%3D8011160%40&zoid=A%3D1%40L%3D8000261%40&hd=2026-12-20T10%3A00%3A00&hza=D&kl=2');
  assert.equal(t.exact, true);
});

test('Germany without EVA numbers: bahn.de\'s search, not a link that finds nothing', () => {
  const t = ticketLinkFor({ name: 'Hamburg Hbf', id: 'de:02000:10950' }, { name: 'Köln Hbf', id: 'de:05315:11201' }, at10)!;
  assert.equal(t.shop, 'db');
  assert.equal(t.url, 'https://www.bahn.de/buchung/fahrplan/suche');
  assert.equal(t.exact, false);
});

test('Austria: ÖBB by EVA numbers, else by names (both seen in Brave)', () => {
  const t = ticketLinkFor({ name: 'Wien Hbf', id: '8103000' }, { name: 'Salzburg Hbf', id: '8100002' }, at10)!;
  assert.equal(t.shop, 'oebb');
  assert.equal(t.label, 'ÖBB');
  assert.equal(t.url, 'https://shop.oebbtickets.at/de/ticket?stationOrigEva=8103000&stationDestEva=8100002&outwardDateTime=2026-12-20T10%3A00');
  const byName = ticketLinkFor({ name: 'Innsbruck Hbf', id: 'at:47:1', country: 'AT' }, { name: 'Graz Hbf', id: 'at:46:2' }, at10)!;
  assert.equal(byName.url, 'https://shop.oebbtickets.at/de/ticket?stationOrigName=Innsbruck%20Hbf&stationDestName=Graz%20Hbf&outwardDateTime=2026-12-20T10%3A00');
  assert.equal(byName.exact, true);
});

test('cross-border: the shop of the country the journey starts in', () => {
  assert.equal(shopFor({ name: 'München Hbf', id: '8000261' }), 'db');
  assert.equal(ticketLinkFor({ name: 'München Hbf', id: '8000261' }, { name: 'Zürich HB', id: '8503000' }, at10)!.shop, 'db');
  assert.equal(ticketLinkFor({ name: 'Salzburg Hbf', id: '8100002' }, { name: 'München Hbf', id: '8000261' }, at10)!.shop, 'oebb');
  assert.equal(ticketLinkFor({ name: 'Zürich HB', id: '8503000' }, { name: 'Wien Hbf', id: '8103000' }, at10)!.shop, 'sbb');
});

test('no shop where the start\'s country is not known, nor without a time', () => {
  assert.equal(ticketLinkFor({ name: 'Somewhere', id: 'x:1' }, { name: 'Bern', id: '8507000' }, at10), null);
  assert.equal(ticketLinkFor({ name: 'Bern', id: '8507000' }, { name: 'Thun', id: '8507100' }, NaN), null);
});

test('summer time: the wall clock of the three countries (CEST)', () => {
  const t = ticketLinkFor({ name: 'Berlin Hbf', id: '8011160' }, { name: 'München Hbf', id: '8000261' }, Date.UTC(2027, 6, 1, 6, 5))!;
  assert.match(t.url, /hd=2027-07-01T08%3A05%3A00/);
});

console.log(`\n${n} passed`);
