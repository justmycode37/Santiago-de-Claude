// Tests for DACH ticket links, stop-region gating, passes, pass advice, and euro pricing history.
import assert from 'node:assert/strict';
import { shopFor, ticketLinkFor } from '../src/ticket-links.ts';
import { uicNumberOf } from '../src/station-id.ts';
import { SWITZERLAND, countryOfCall, coveredCountries, feedHas, hasAtStop, setRegions, type Region } from '../src/regions.ts';
import { PASS_PRICES, PASS_PRICES_AS_OF, covers, coveringPasses, heldPasses, holdPass, passAdvice, passPrice, type PassId, type PassRide } from '../src/passes.ts';
import { PRICING_HISTORY, keepTripsWhen } from '../src/pricing-history.ts';
import { checkDeep, checkEq, checkFn, checkFnN, memStore } from './dach-test-helpers.mts';

const at10 = Date.UTC(2026, 11, 20, 9, 0);

// ---- countryOfCall, uicNumberOf, region features ----
{
  const mkR = (id: string, countries: string[], features: string[], feed: string): Region =>
    ({ ...SWITZERLAND, id, name: id, countries, features: new Set(features), feeds: [{ ...SWITZERLAND.feeds[0], id: feed }] });
  setRegions(null);
  assert.deepStrictEqual([...coveredCountries()], ['ch', 'li'], 'default covered countries');
  const defFormation = feedHas('', 'formation');
  setRegions([SWITZERLAND, mkR('de', ['de'], ['live', 'platforms'], 'delfi'), mkR('at', ['at'], ['platforms'], 'mvo-rail')]);
  assert.deepStrictEqual([...coveredCountries()].sort(), ['at', 'ch', 'de', 'li'], 'DACH covered countries');
  checkFn(countryOfCall, [[{ quay: { stationId: 'st:Parentch:1:sloid:7000' } }, 'ch'], [{ quay: { stationId: 'de:09162:6' } }, 'de'], [{ quay: { stationId: 'x', sloid: 'at:49:1349:0:1' } }, 'at'], [{ quay: null }, null]], 'countryOfCall');
  checkFn(uicNumberOf, [['st:Parent8000261', '8000261'], ['st:Parentch:1:sloid:7000', '8507000'], ['st:ch:1:sloid:91187', '8591187'], ['8000261', '8000261'], ['st:de:09162:6', null], ['st:at:49:1349', null], [null, null]], 'uicNumberOf');
  checkFnN(feedHas, [[['', 'formation'], true], [['ch', 'occupancy'], true], [['delfi', 'formation'], false], [['delfi', 'live'], true], [['mvo-rail', 'live'], false]], 'feedHas');
  checkFn((q: Parameters<typeof hasAtStop>[0]) => hasAtStop(q, 'fare'), [[{ quay: { stationId: 'st:at:49:1349' } }, false], [{ quay: { stationId: 'st:de:06412:10' } }, false], [{ quay: { stationId: 'st:Parent8300046' } }, true], [{ quay: null }, true]], 'hasAtStop(fare)');
  assert.strictEqual(defFormation, true, 'default feed has formation');
  setRegions(null);
}

// ---- ticket links ----
{
  const bern = { name: 'Bern', id: 'st:Parentch:1:sloid:7000' }, zh = { name: 'Zürich HB', id: 'st:Parentch:1:sloid:3000' };
  const ber = { name: 'Berlin Hbf', id: 'st:Parent8011160' }, muc = { name: 'München Hbf', id: 'st:Parent8000261' };
  const fra = { name: 'Frankfurt (Main) Hbf', id: 'st:de:06412:10', number: 8000105 }, wien = { name: 'Wien Hbf', id: 'st:at:49:1349', number: 8103000 };
  const chDe = ticketLinkFor({ name: 'Basel SBB', id: 'st:Parentch:1:sloid:10' }, { name: 'Freiburg(Breisgau) Hbf', id: 'st:Parent8000107' }, at10)!;
  const fraToWien = ticketLinkFor(fra, wien, at10)!;
  checkDeep([
    [ticketLinkFor(bern, zh, at10), { shop: 'sbb', label: 'sbb.ch', exact: true, url: 'https://www.sbb.ch/en/offer?stops=Bern_I8507000%7EZ%C3%BCrich+HB_I8503000&day=2026-12-20&time=10_00&moment=dep&trip=0_0' }, 'CH domestic sbb.ch'],
    [ticketLinkFor(ber, muc, at10), { shop: 'db', label: 'bahn.de', exact: true, url: 'https://www.bahn.de/buchung/fahrplan/suche#sts=true&so=Berlin%20Hbf&zo=M%C3%BCnchen%20Hbf&soid=A%3D1%40L%3D8011160%40&zoid=A%3D1%40L%3D8000261%40&hd=2026-12-20T10%3A00%3A00&hza=D&kl=2' }, 'DE domestic bahn.de'],
    [ticketLinkFor({ name: 'Hamburg Hbf', id: 'st:de:02000:10950' }, { name: 'Köln Hbf', id: 'st:de:05315:11201' }, at10), { shop: 'db', label: 'bahn.de', exact: false, url: 'https://www.bahn.de/buchung/fahrplan/suche' }, 'DE without EVA'],
    [ticketLinkFor({ name: 'Wien Hbf', id: 'st:Parent8103000' }, { name: 'Salzburg Hbf', id: 'st:Parent8100002' }, at10), { shop: 'oebb', label: 'ÖBB', exact: true, url: 'https://shop.oebbtickets.at/de/ticket?stationOrigEva=8103000&stationDestEva=8100002&outwardDateTime=2026-12-20T10%3A00' }, 'AT domestic ÖBB'],
    [ticketLinkFor({ name: 'Innsbruck Hbf', id: 'st:x', country: 'at' }, { name: 'Graz Hbf', id: 'st:at:46:2' }, at10), { shop: 'oebb', label: 'ÖBB', exact: true, url: 'https://shop.oebbtickets.at/de/ticket?stationOrigName=Innsbruck%20Hbf&stationDestName=Graz%20Hbf&outwardDateTime=2026-12-20T10%3A00' }, 'ÖBB name-based'],
  ]);
  checkFn(shopFor, [[muc, 'db'], [{ name: 'Milano Centrale', id: 'st:Parent8300046' }, 'sbb'], [{ name: 'Wien Hbf', id: 'st:at:49:1349' }, 'oebb']], 'shopFor');
  checkEq([
    [chDe.shop, 'sbb', 'CH -> DE shop'], [fraToWien.shop, 'db', 'DE -> AT shop'], [fraToWien.exact, true, 'DE -> AT exact'],
    [ticketLinkFor(wien, fra, at10)!.url, 'https://shop.oebbtickets.at/de/ticket?stationOrigEva=8103000&stationDestEva=8000105&outwardDateTime=2026-12-20T10%3A00', 'AT -> DE ÖBB EVA'],
    [ticketLinkFor(fra, { ...wien, number: null }, at10)!.exact, false, 'missing dest EVA'],
    [ticketLinkFor(muc, zh, at10)!.shop, 'db', 'DE -> CH'], [ticketLinkFor({ name: 'Salzburg Hbf', id: 'st:Parent8100002' }, muc, at10)!.shop, 'oebb', 'AT -> DE'],
    [ticketLinkFor(zh, { name: 'Wien Hbf', id: 'st:Parent8103000' }, at10)!.shop, 'sbb', 'CH -> AT'],
    [ticketLinkFor({ name: 'Somewhere', id: 'x:1' }, bern, at10)!.shop, 'sbb', 'unknown origin -> sbb'],
    [ticketLinkFor(bern, { name: 'Thun', id: 'st:Parentch:1:sloid:7100' }, NaN), null, 'NaN timestamp -> null'],
  ]);
  assert.match(chDe.url, /stops=Basel\+SBB_I8500010%7EFreiburg%28Breisgau%29\+Hbf_I8000107/, 'CH -> DE stops');
  assert.match(fraToWien.url, /&soid=A%3D1%40L%3D8000105%40&zoid=A%3D1%40L%3D8103000%40&/, 'DE -> AT EVA');
  assert.match(ticketLinkFor(bern, fra, at10)!.url, /Bern_I8507000%7EFrankfurt\+%28Main%29\+Hbf_I8000105/, 'CH -> DE mixed');
  assert.match(ticketLinkFor(ber, muc, Date.UTC(2027, 6, 1, 6, 5))!.url, /hd=2027-07-01T08%3A05%3A00/, 'CEST wall clock');
}

// ---- passes, advice, held passes, euro pricing history ----
{
  const de = (category: string, operator = ''): PassRide => ({ from: 'de', to: 'de', category, operator });
  const at = (category: string, operator = ''): PassRide => ({ from: 'at', to: 'at', category, operator });
  for (const c of ['RE', 'RB', 'S', 'U', 'STR', 'Bus', 'B', 'T', 'MEX', 'IRE', 'RS']) assert.strictEqual(covers('deutschlandticket', de(c)), true, `D-Ticket covers ${c}`);
  for (const c of ['ICE', 'IC', 'EC', 'ECE', 'FLX', 'NJ', 'RJX', 'ALT', 'AST', 'Fähre', 'FUN']) assert.strictEqual(covers('deutschlandticket', de(c)), false, `D-Ticket excludes ${c}`);
  for (const c of ['RJX', 'RJ', 'CJX', 'REX', 'S', 'U', 'Tram', 'Bus']) assert.strictEqual(covers('klimaticket', at(c)), true, `KlimaTicket covers ${c}`);
  for (const [id, p] of Object.entries(PASS_PRICES)) assert.ok(p.eur > 0 && (p.kind === 'discount') === (p.off != null), `PASS_PRICES[${id}]`);

  checkFnN(covers, [
    [['deutschlandticket', { from: 'de', to: 'at', category: 'RE' }], false], [['deutschlandticket', { from: 'de', to: null, category: 'RE' }], false],
    [['bahncard100', de('ICE', 'DB Fernverkehr AG')], true], [['bahncard100', de('S')], true], [['bahncard100', de('FLX', 'FlixTrain-de')], false], [['bahncard100', de('U')], false],
    [['klimaticket', at('WB', 'WESTbahn')], true], [['klimaticket', at('NJ')], false], [['klimaticket', at('S', 'City Airport Train')], false],
    [['klimaticket', de('RE')], false], [['klimaticket-vor', at('S')], false],
  ], 'covers');
  checkFnN(coveringPasses, [
    [[[de('S'), de('RE'), de('U')], ['deutschlandticket']], ['deutschlandticket']], [[[de('S'), de('ICE')], ['deutschlandticket']], null],
    [[[de('ICE'), de('U')], ['deutschlandticket', 'bahncard100']], ['bahncard100', 'deutschlandticket']], [[[de('ICE'), de('RE')], ['deutschlandticket', 'bahncard100']], ['bahncard100']],
    [[[at('RJX')], ['vorteilscard', 'bahncard25']], null], [[[], ['klimaticket']], null],
  ], 'coveringPasses');
  checkFnN((p: PassId, d: string) => passPrice(p, d), [
    [['deutschlandticket', '2026-12-14'], 63], [['deutschlandticket', '2027-01-01'], 66.8], [['klimaticket', '2027-03-01'], 1428], [['bahncard50', '2027-03-01'], 244],
  ], 'passPrice');

  const days = new Set(['2026-12-01', '2026-12-02', '2026-12-03']);
  const trips = [{ date: '2026-12-01', country: 'de', regional: true, fare: 40 }, { date: '2026-12-02', country: 'de', regional: true, fare: 30 }, { date: '2026-11-01', country: 'de', regional: true, fare: 500 }, { date: '2026-12-03', country: 'at', fare: 20 }];
  const adv = passAdvice(trips, days, [], '2026-12-14'), dt = adv.find((x) => x.pass === 'deutschlandticket')!;
  const store = memStore(), h0 = heldPasses();
  holdPass('deutschlandticket', true); holdPass('bahncard25', true); holdPass('bahncard50', true); const h1 = heldPasses();
  holdPass('deutschlandticket', false); const h2 = heldPasses();
  store.data.set('passes-v1', JSON.stringify(['klimaticket', 'gold card', 7])); const h3 = heldPasses();
  holdPass('klimaticket', false);

  // (that the Swiss suggestions leave euro trips out, pricing-panel.ts recommendFromHistory, is not tested here: the
  // panel is DOM code, which the tools' type check does not load)
  keepTripsWhen(() => true);
  const ride = (from: string, to: string, at: string) => ({ from, to, departure: at, rides: [['RE 1', from, to, at]] });
  const rDe = PRICING_HISTORY.confirm({ ...ride('Hamburg Hbf', 'Lübeck Hbf', '2026-12-10T08:00:00Z'), fare: 16.5, halfFare: null, currency: 'EUR', country: 'de', regional: true });
  const [tDe] = PRICING_HISTORY.list();
  const rCh = PRICING_HISTORY.confirm({ ...ride('Bern', 'Thun', '2026-12-11T08:00:00Z'), fare: 13.2, halfFare: 6.6 });
  const tCh = PRICING_HISTORY.list().find((x) => x.from === 'Bern')!;

  checkEq([
    [PASS_PRICES_AS_OF, '2026-12', 'PASS_PRICES_AS_OF'], [dt.cost, 63, 'D-Ticket cost'], [dt.worth, 70, 'D-Ticket worth'], [dt.per, 'month', 'D-Ticket per'],
    [adv.find((x) => x.pass === 'bahncard25')!.worth, 210, 'BC25 worth'], [passAdvice(trips, days, ['deutschlandticket'], '2026-12-14').some((x) => x.pass === 'deutschlandticket'), false, 'held omitted'],
    [passAdvice(trips, days, [], '2027-01-14').some((x) => x.pass === 'deutschlandticket'), true, 'worthwhile in 2027'], [store.data.has('passes-v1'), false, 'clearing last deletes key'],
    [rDe, 'saved', 'EUR saved'], [rCh, 'saved', 'CHF saved'], ['currency' in tCh || 'country' in tCh || 'regional' in tCh, false, 'Swiss omits EUR fields'],
  ]);
  checkDeep([
    [adv.map((x) => x.pass), ['bahncard50', 'bahncard25', 'deutschlandticket', 'vorteilscard'], 'passAdvice ranking'],
    [passAdvice([{ date: '2026-12-01', country: 'de', regional: true, fare: 5 }], days, [], '2026-12-14'), [], 'small spend recommends none'],
    [[h0, h1, h2, h3], [[], ['deutschlandticket', 'bahncard50'], ['bahncard50'], ['klimaticket']], 'heldPasses transitions'],
    [[tDe.fare, tDe.halfFare, tDe.currency, tDe.country, tDe.regional], [16.5, null, 'EUR', 'de', true], 'DE trip fields'],
  ]);
}

console.log('dach fares: ok');
