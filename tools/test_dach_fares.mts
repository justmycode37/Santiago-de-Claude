// Tests for DACH ticket links, stop-region gating, passes, pass advice, and euro pricing history.
import assert from 'node:assert/strict';
import { shopFor, ticketLinkFor } from '../src/ticket-links.ts';
import { uicNumberOf } from '../src/station-id.ts';
import { SWITZERLAND, countryOfCall, coveredCountries, feedHas, hasAtStop, setRegions, type Region } from '../src/regions.ts';
import { useBackend } from '../src/store.ts';
import { PASS_PRICES, PASS_PRICES_AS_OF, covers, coveringPasses, heldPasses, holdPass, passAdvice, passPrice, type PassRide } from '../src/passes.ts';
import { PRICING_HISTORY, keepTripsWhen } from '../src/pricing-history.ts';

const at10 = Date.UTC(2026, 11, 20, 9, 0);

// ---- countryOfCall, uicNumberOf, region features ----
assert.deepEqual([countryOfCall({ quay: { stationId: 'st:Parentch:1:sloid:7000' } }), countryOfCall({ quay: { stationId: 'de:09162:6' } }), countryOfCall({ quay: { stationId: 'x', sloid: 'at:49:1349:0:1' } }), countryOfCall({ quay: null })], ['ch', 'de', 'at', null]);
assert.deepEqual(['st:Parent8000261', 'st:Parentch:1:sloid:7000', 'st:ch:1:sloid:91187', '8000261', 'st:de:09162:6', 'st:at:49:1349', null].map(uicNumberOf), ['8000261', '8507000', '8591187', '8000261', null, null, null]);
const mkR = (id: string, countries: string[], features: string[], feed: string): Region => ({ ...SWITZERLAND, id, name: id, countries, features: new Set(features), feeds: [{ ...SWITZERLAND.feeds[0], id: feed }] });
setRegions(null); assert.ok(feedHas('', 'formation') && JSON.stringify([...coveredCountries()]) === '["ch","li"]');
setRegions([SWITZERLAND, mkR('de', ['de'], ['live', 'platforms'], 'delfi'), mkR('at', ['at'], ['platforms'], 'mvo-rail')]);
assert.deepEqual([feedHas('', 'formation'), feedHas('ch', 'occupancy'), feedHas('delfi', 'formation'), feedHas('delfi', 'live'), feedHas('mvo-rail', 'live'),
  hasAtStop({ quay: { stationId: 'st:at:49:1349' } }, 'fare'), hasAtStop({ quay: { stationId: 'st:de:06412:10' } }, 'fare'), hasAtStop({ quay: { stationId: 'st:Parent8300046' } }, 'fare'), hasAtStop({ quay: null }, 'fare'), [...coveredCountries()].sort()],
  [true, true, false, true, false, false, false, true, true, ['at', 'ch', 'de', 'li']]);
setRegions(null);

// ---- ticket links ----
const sbb = ticketLinkFor({ name: 'Bern', id: 'st:Parentch:1:sloid:7000' }, { name: 'Zürich HB', id: 'st:Parentch:1:sloid:3000' }, at10)!;
assert.deepEqual([sbb.shop, sbb.label, sbb.exact, sbb.url], ['sbb', 'sbb.ch', true, 'https://www.sbb.ch/en/offer?stops=Bern_I8507000%7EZ%C3%BCrich+HB_I8503000&day=2026-12-20&time=10_00&moment=dep&trip=0_0']);
const chDe = ticketLinkFor({ name: 'Basel SBB', id: 'st:Parentch:1:sloid:10' }, { name: 'Freiburg(Breisgau) Hbf', id: 'st:Parent8000107' }, at10)!;
assert.ok(chDe.shop === 'sbb' && /stops=Basel\+SBB_I8500010%7EFreiburg%28Breisgau%29\+Hbf_I8000107/.test(chDe.url));
const db = ticketLinkFor({ name: 'Berlin Hbf', id: 'st:Parent8011160' }, { name: 'München Hbf', id: 'st:Parent8000261' }, at10)!;
assert.deepEqual([db.shop, db.label, db.exact, db.url], ['db', 'bahn.de', true, 'https://www.bahn.de/buchung/fahrplan/suche#sts=true&so=Berlin%20Hbf&zo=M%C3%BCnchen%20Hbf&soid=A%3D1%40L%3D8011160%40&zoid=A%3D1%40L%3D8000261%40&hd=2026-12-20T10%3A00%3A00&hza=D&kl=2']);
const dbNoEva = ticketLinkFor({ name: 'Hamburg Hbf', id: 'st:de:02000:10950' }, { name: 'Köln Hbf', id: 'st:de:05315:11201' }, at10)!;
assert.deepEqual([dbNoEva.shop, dbNoEva.exact, dbNoEva.url], ['db', false, 'https://www.bahn.de/buchung/fahrplan/suche']);
const fra = { name: 'Frankfurt (Main) Hbf', id: 'st:de:06412:10', number: 8000105 }, wien = { name: 'Wien Hbf', id: 'st:at:49:1349', number: 8103000 };
assert.ok(ticketLinkFor(fra, wien, at10)!.exact && /&soid=A%3D1%40L%3D8000105%40&zoid=A%3D1%40L%3D8103000%40&/.test(ticketLinkFor(fra, wien, at10)!.url));
assert.equal(ticketLinkFor(wien, fra, at10)!.url, 'https://shop.oebbtickets.at/de/ticket?stationOrigEva=8103000&stationDestEva=8000105&outwardDateTime=2026-12-20T10%3A00');
assert.equal(ticketLinkFor(fra, { ...wien, number: null }, at10)!.exact, false);
assert.match(ticketLinkFor({ name: 'Bern', id: 'st:Parentch:1:sloid:7000' }, fra, at10)!.url, /Bern_I8507000%7EFrankfurt\+%28Main%29\+Hbf_I8000105/);
const oebb = ticketLinkFor({ name: 'Wien Hbf', id: 'st:Parent8103000' }, { name: 'Salzburg Hbf', id: 'st:Parent8100002' }, at10)!;
const oebbName = ticketLinkFor({ name: 'Innsbruck Hbf', id: 'st:x', country: 'at' }, { name: 'Graz Hbf', id: 'st:at:46:2' }, at10)!;
assert.deepEqual([oebb.shop, oebb.label, oebb.url, oebbName.exact, oebbName.url], ['oebb', 'ÖBB', 'https://shop.oebbtickets.at/de/ticket?stationOrigEva=8103000&stationDestEva=8100002&outwardDateTime=2026-12-20T10%3A00', true, 'https://shop.oebbtickets.at/de/ticket?stationOrigName=Innsbruck%20Hbf&stationDestName=Graz%20Hbf&outwardDateTime=2026-12-20T10%3A00']);
assert.deepEqual([shopFor({ name: 'München Hbf', id: 'st:Parent8000261' }), ticketLinkFor({ name: 'München Hbf', id: 'st:Parent8000261' }, { name: 'Zürich HB', id: 'st:Parentch:1:sloid:3000' }, at10)!.shop,
  ticketLinkFor({ name: 'Salzburg Hbf', id: 'st:Parent8100002' }, { name: 'München Hbf', id: 'st:Parent8000261' }, at10)!.shop, ticketLinkFor({ name: 'Zürich HB', id: 'st:Parentch:1:sloid:3000' }, { name: 'Wien Hbf', id: 'st:Parent8103000' }, at10)!.shop,
  shopFor({ name: 'Milano Centrale', id: 'st:Parent8300046' }), ticketLinkFor({ name: 'Somewhere', id: 'x:1' }, { name: 'Bern', id: 'st:Parentch:1:sloid:7000' }, at10)!.shop, shopFor({ name: 'Wien Hbf', id: 'st:at:49:1349' }),
  ticketLinkFor({ name: 'Bern', id: 'st:Parentch:1:sloid:7000' }, { name: 'Thun', id: 'st:Parentch:1:sloid:7100' }, NaN)], ['db', 'db', 'oebb', 'sbb', 'sbb', 'sbb', 'oebb', null]);
assert.match(ticketLinkFor({ name: 'Berlin Hbf', id: 'st:Parent8011160' }, { name: 'München Hbf', id: 'st:Parent8000261' }, Date.UTC(2027, 6, 1, 6, 5))!.url, /hd=2027-07-01T08%3A05%3A00/);

// ---- passes & advice ----
const de = (category: string, operator = ''): PassRide => ({ from: 'de', to: 'de', category, operator });
const at = (category: string, operator = ''): PassRide => ({ from: 'at', to: 'at', category, operator });
for (const c of ['RE', 'RB', 'S', 'U', 'STR', 'Bus', 'B', 'T', 'MEX', 'IRE', 'RS']) assert.equal(covers('deutschlandticket', de(c)), true);
for (const c of ['ICE', 'IC', 'EC', 'ECE', 'FLX', 'NJ', 'RJX', 'ALT', 'AST', 'Fähre', 'FUN']) assert.equal(covers('deutschlandticket', de(c)), false);
assert.ok(!covers('deutschlandticket', { from: 'de', to: 'at', category: 'RE' }) && !covers('deutschlandticket', { from: 'de', to: null, category: 'RE' }));
assert.deepEqual([coveringPasses([de('S'), de('RE'), de('U')], ['deutschlandticket']), coveringPasses([de('S'), de('ICE')], ['deutschlandticket']),
  covers('bahncard100', de('ICE', 'DB Fernverkehr AG')), covers('bahncard100', de('S')), covers('bahncard100', de('FLX', 'FlixTrain-de')), covers('bahncard100', de('U')),
  coveringPasses([de('ICE'), de('U')], ['deutschlandticket', 'bahncard100']), coveringPasses([de('ICE'), de('RE')], ['deutschlandticket', 'bahncard100'])],
  [['deutschlandticket'], null, true, true, false, false, ['bahncard100', 'deutschlandticket'], ['bahncard100']]);
for (const c of ['RJX', 'RJ', 'CJX', 'REX', 'S', 'U', 'Tram', 'Bus']) assert.equal(covers('klimaticket', at(c)), true);
assert.deepEqual([covers('klimaticket', at('WB', 'WESTbahn')), covers('klimaticket', at('NJ')), covers('klimaticket', at('S', 'City Airport Train')), covers('klimaticket', de('RE')), covers('klimaticket-vor', at('S')), coveringPasses([at('RJX')], ['vorteilscard', 'bahncard25']), coveringPasses([], ['klimaticket'])],
  [true, false, false, false, false, null, null]);
assert.deepEqual([PASS_PRICES_AS_OF, passPrice('deutschlandticket', '2026-12-14'), passPrice('deutschlandticket', '2027-01-01'), passPrice('klimaticket', '2027-03-01'), passPrice('bahncard50', '2027-03-01')], ['2026-12', 63, 66.8, 1428, 244]);
for (const p of Object.values(PASS_PRICES)) assert.ok(p.eur > 0 && (p.kind === 'discount') === (p.off != null));
const days = new Set(['2026-12-01', '2026-12-02', '2026-12-03']);
const trips = [{ date: '2026-12-01', country: 'de', regional: true, fare: 40 }, { date: '2026-12-02', country: 'de', regional: true, fare: 30 }, { date: '2026-11-01', country: 'de', regional: true, fare: 500 }, { date: '2026-12-03', country: 'at', fare: 20 }];
const adv = passAdvice(trips, days, [], '2026-12-14'), dt = adv.find((x) => x.pass === 'deutschlandticket')!;
assert.deepEqual([adv.map((x) => x.pass), [dt.cost, dt.worth, dt.per], adv.find((x) => x.pass === 'bahncard25')!.worth, passAdvice(trips, days, ['deutschlandticket'], '2026-12-14').some((x) => x.pass === 'deutschlandticket'), passAdvice(trips, days, [], '2027-01-14').some((x) => x.pass === 'deutschlandticket'), passAdvice([{ date: '2026-12-01', country: 'de', regional: true, fare: 5 }], days, [], '2026-12-14')],
  [['bahncard50', 'bahncard25', 'deutschlandticket', 'vorteilscard'], [63, 70, 'month'], 210, false, true, []]);

// ---- held passes & euro pricing history ----
const m = new Map<string, string>();
useBackend({ getItem: (k) => m.get(k) ?? null, setItem: (k, v) => void m.set(k, v), removeItem: (k) => void m.delete(k) });
assert.deepEqual(heldPasses(), []);
holdPass('deutschlandticket', true); holdPass('bahncard25', true); holdPass('bahncard50', true);
assert.deepEqual(heldPasses(), ['deutschlandticket', 'bahncard50']);
holdPass('deutschlandticket', false); assert.deepEqual(heldPasses(), ['bahncard50']);
m.set('passes-v1', JSON.stringify(['klimaticket', 'gold card', 7])); assert.deepEqual(heldPasses(), ['klimaticket']);
holdPass('klimaticket', false); assert.equal(m.has('passes-v1'), false);

keepTripsWhen(() => true);
const ride = (from: string, to: string, at: string) => ({ from, to, departure: at, rides: [['RE 1', from, to, at]] });
assert.equal(PRICING_HISTORY.confirm({ ...ride('Hamburg Hbf', 'Lübeck Hbf', '2026-12-10T08:00:00Z'), fare: 16.5, halfFare: null, currency: 'EUR', country: 'de', regional: true }), 'saved');
const [tDe] = PRICING_HISTORY.list();
assert.deepEqual([tDe.fare, tDe.halfFare, tDe.currency, tDe.country, tDe.regional], [16.5, null, 'EUR', 'de', true]);
assert.equal(PRICING_HISTORY.confirm({ ...ride('Bern', 'Thun', '2026-12-11T08:00:00Z'), fare: 13.2, halfFare: 6.6 }), 'saved');
const tCh = PRICING_HISTORY.list().find((x) => x.from === 'Bern')!;
assert.equal('currency' in tCh || 'country' in tCh || 'regional' in tCh, false);
console.log('dach fares: ok');
