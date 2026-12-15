// Tests for DACH ticket links, stop-region gating, passes, pass advice, and euro pricing history.
import assert from 'node:assert/strict';
import { shopFor, ticketLinkFor } from '../src/ticket-links.ts';
import { uicNumberOf } from '../src/station-id.ts';
import { SWITZERLAND, countryOfCall, coveredCountries, feedHas, hasAtStop, setRegions, type Region } from '../src/regions.ts';
import { useBackend } from '../src/store.ts';
import {
  PASS_PRICES,
  PASS_PRICES_AS_OF,
  covers,
  coveringPasses,
  heldPasses,
  holdPass,
  passAdvice,
  passPrice,
  type PassRide,
} from '../src/passes.ts';
import { PRICING_HISTORY, keepTripsWhen } from '../src/pricing-history.ts';

const at10 = Date.UTC(2026, 11, 20, 9, 0);

// ---- countryOfCall, uicNumberOf, region features ----
{
  assert.strictEqual(countryOfCall({ quay: { stationId: 'st:Parentch:1:sloid:7000' } }), 'ch', 'Swiss sloid call country');
  assert.strictEqual(countryOfCall({ quay: { stationId: 'de:09162:6' } }), 'de', 'German IFOPT call country');
  assert.strictEqual(countryOfCall({ quay: { stationId: 'x', sloid: 'at:49:1349:0:1' } }), 'at', 'Austrian sloid fallback country');
  assert.strictEqual(countryOfCall({ quay: null }), null, 'null quay country');

  const uicCases: readonly [string | null, string | null][] = [
    ['st:Parent8000261', '8000261'],
    ['st:Parentch:1:sloid:7000', '8507000'],
    ['st:ch:1:sloid:91187', '8591187'],
    ['8000261', '8000261'],
    ['st:de:09162:6', null],
    ['st:at:49:1349', null],
    [null, null],
  ];
  for (const [id, want] of uicCases) {
    assert.strictEqual(uicNumberOf(id), want, `uicNumberOf(${JSON.stringify(id)})`);
  }

  const mkR = (id: string, countries: string[], features: string[], feed: string): Region => ({
    ...SWITZERLAND,
    id,
    name: id,
    countries,
    features: new Set(features),
    feeds: [{ ...SWITZERLAND.feeds[0], id: feed }],
  });
  setRegions(null);
  assert.strictEqual(feedHas('', 'formation'), true, 'default feed has formation');
  assert.deepStrictEqual([...coveredCountries()], ['ch', 'li'], 'default covered countries');

  setRegions([
    SWITZERLAND,
    mkR('de', ['de'], ['live', 'platforms'], 'delfi'),
    mkR('at', ['at'], ['platforms'], 'mvo-rail'),
  ]);
  assert.strictEqual(feedHas('', 'formation'), true, 'CH default feed has formation');
  assert.strictEqual(feedHas('ch', 'occupancy'), true, 'CH feed has occupancy');
  assert.strictEqual(feedHas('delfi', 'formation'), false, 'delfi lacks formation');
  assert.strictEqual(feedHas('delfi', 'live'), true, 'delfi has live');
  assert.strictEqual(feedHas('mvo-rail', 'live'), false, 'mvo-rail lacks live');
  assert.strictEqual(hasAtStop({ quay: { stationId: 'st:at:49:1349' } }, 'fare'), false, 'AT stop lacks fare');
  assert.strictEqual(hasAtStop({ quay: { stationId: 'st:de:06412:10' } }, 'fare'), false, 'DE stop lacks fare');
  assert.strictEqual(hasAtStop({ quay: { stationId: 'st:Parent8300046' } }, 'fare'), true, 'uncovered foreign stop keeps default fare');
  assert.strictEqual(hasAtStop({ quay: null }, 'fare'), true, 'null quay keeps default fare');
  assert.deepStrictEqual([...coveredCountries()].sort(), ['at', 'ch', 'de', 'li'], 'DACH covered countries');
  setRegions(null);
}

// ---- ticket links ----
{
  const sbb = ticketLinkFor(
    { name: 'Bern', id: 'st:Parentch:1:sloid:7000' },
    { name: 'Zürich HB', id: 'st:Parentch:1:sloid:3000' },
    at10,
  )!;
  assert.strictEqual(sbb.shop, 'sbb', 'Swiss domestic shop is sbb');
  assert.strictEqual(sbb.label, 'sbb.ch', 'Swiss domestic label is sbb.ch');
  assert.strictEqual(sbb.exact, true, 'Swiss domestic link is exact');
  assert.strictEqual(
    sbb.url,
    'https://www.sbb.ch/en/offer?stops=Bern_I8507000%7EZ%C3%BCrich+HB_I8503000&day=2026-12-20&time=10_00&moment=dep&trip=0_0',
    'Swiss domestic sbb.ch URL',
  );

  const chDe = ticketLinkFor(
    { name: 'Basel SBB', id: 'st:Parentch:1:sloid:10' },
    { name: 'Freiburg(Breisgau) Hbf', id: 'st:Parent8000107' },
    at10,
  )!;
  assert.strictEqual(chDe.shop, 'sbb', 'CH -> DE uses sbb');
  assert.match(chDe.url, /stops=Basel\+SBB_I8500010%7EFreiburg%28Breisgau%29\+Hbf_I8000107/, 'CH -> DE sbb.ch stops');

  const db = ticketLinkFor(
    { name: 'Berlin Hbf', id: 'st:Parent8011160' },
    { name: 'München Hbf', id: 'st:Parent8000261' },
    at10,
  )!;
  assert.strictEqual(db.shop, 'db', 'DE domestic shop is db');
  assert.strictEqual(db.label, 'bahn.de', 'DE domestic label is bahn.de');
  assert.strictEqual(db.exact, true, 'DE domestic with EVA numbers is exact');
  assert.strictEqual(
    db.url,
    'https://www.bahn.de/buchung/fahrplan/suche#sts=true&so=Berlin%20Hbf&zo=M%C3%BCnchen%20Hbf&soid=A%3D1%40L%3D8011160%40&zoid=A%3D1%40L%3D8000261%40&hd=2026-12-20T10%3A00%3A00&hza=D&kl=2',
    'DE domestic bahn.de URL',
  );

  const dbNoEva = ticketLinkFor(
    { name: 'Hamburg Hbf', id: 'st:de:02000:10950' },
    { name: 'Köln Hbf', id: 'st:de:05315:11201' },
    at10,
  )!;
  assert.strictEqual(dbNoEva.shop, 'db', 'DE without EVA still picks db');
  assert.strictEqual(dbNoEva.exact, false, 'DE without EVA is not exact');
  assert.strictEqual(dbNoEva.url, 'https://www.bahn.de/buchung/fahrplan/suche', 'DE without EVA opens search page');

  const fra = { name: 'Frankfurt (Main) Hbf', id: 'st:de:06412:10', number: 8000105 };
  const wien = { name: 'Wien Hbf', id: 'st:at:49:1349', number: 8103000 };
  const fraToWien = ticketLinkFor(fra, wien, at10)!;
  assert.strictEqual(fraToWien.shop, 'db', 'DE -> AT via registry key picks db');
  assert.strictEqual(fraToWien.exact, true, 'DE -> AT with quay station numbers is exact');
  assert.match(fraToWien.url, /&soid=A%3D1%40L%3D8000105%40&zoid=A%3D1%40L%3D8103000%40&/, 'DE -> AT embeds EVA numbers');
  assert.strictEqual(
    ticketLinkFor(wien, fra, at10)!.url,
    'https://shop.oebbtickets.at/de/ticket?stationOrigEva=8103000&stationDestEva=8000105&outwardDateTime=2026-12-20T10%3A00',
    'AT -> DE embeds EVA numbers in ÖBB URL',
  );
  assert.strictEqual(ticketLinkFor(fra, { ...wien, number: null }, at10)!.exact, false, 'missing dest EVA makes DB link non-exact');
  assert.match(
    ticketLinkFor({ name: 'Bern', id: 'st:Parentch:1:sloid:7000' }, fra, at10)!.url,
    /Bern_I8507000%7EFrankfurt\+%28Main%29\+Hbf_I8000105/,
    'CH -> DE uses id UIC for Bern and quay number for Frankfurt',
  );

  const oebb = ticketLinkFor(
    { name: 'Wien Hbf', id: 'st:Parent8103000' },
    { name: 'Salzburg Hbf', id: 'st:Parent8100002' },
    at10,
  )!;
  assert.strictEqual(oebb.shop, 'oebb', 'AT domestic shop is oebb');
  assert.strictEqual(oebb.label, 'ÖBB', 'AT domestic label is ÖBB');
  assert.strictEqual(
    oebb.url,
    'https://shop.oebbtickets.at/de/ticket?stationOrigEva=8103000&stationDestEva=8100002&outwardDateTime=2026-12-20T10%3A00',
    'AT domestic ÖBB EVA URL',
  );

  const oebbName = ticketLinkFor(
    { name: 'Innsbruck Hbf', id: 'st:x', country: 'at' },
    { name: 'Graz Hbf', id: 'st:at:46:2' },
    at10,
  )!;
  assert.strictEqual(oebbName.exact, true, 'ÖBB name-based link is exact');
  assert.strictEqual(
    oebbName.url,
    'https://shop.oebbtickets.at/de/ticket?stationOrigName=Innsbruck%20Hbf&stationDestName=Graz%20Hbf&outwardDateTime=2026-12-20T10%3A00',
    'ÖBB name-based URL',
  );

  assert.strictEqual(shopFor({ name: 'München Hbf', id: 'st:Parent8000261' }), 'db', 'shopFor Munich');
  assert.strictEqual(
    ticketLinkFor({ name: 'München Hbf', id: 'st:Parent8000261' }, { name: 'Zürich HB', id: 'st:Parentch:1:sloid:3000' }, at10)!.shop,
    'db',
    'DE -> CH picks db',
  );
  assert.strictEqual(
    ticketLinkFor({ name: 'Salzburg Hbf', id: 'st:Parent8100002' }, { name: 'München Hbf', id: 'st:Parent8000261' }, at10)!.shop,
    'oebb',
    'AT -> DE picks oebb',
  );
  assert.strictEqual(
    ticketLinkFor({ name: 'Zürich HB', id: 'st:Parentch:1:sloid:3000' }, { name: 'Wien Hbf', id: 'st:Parent8103000' }, at10)!.shop,
    'sbb',
    'CH -> AT picks sbb',
  );
  assert.strictEqual(shopFor({ name: 'Milano Centrale', id: 'st:Parent8300046' }), 'sbb', 'IT station defaults to sbb');
  assert.strictEqual(
    ticketLinkFor({ name: 'Somewhere', id: 'x:1' }, { name: 'Bern', id: 'st:Parentch:1:sloid:7000' }, at10)!.shop,
    'sbb',
    'unknown origin defaults to sbb',
  );
  assert.strictEqual(shopFor({ name: 'Wien Hbf', id: 'st:at:49:1349' }), 'oebb', 'Austrian IFOPT picks oebb');
  assert.strictEqual(
    ticketLinkFor({ name: 'Bern', id: 'st:Parentch:1:sloid:7000' }, { name: 'Thun', id: 'st:Parentch:1:sloid:7100' }, NaN),
    null,
    'NaN timestamp returns null',
  );
  assert.match(
    ticketLinkFor({ name: 'Berlin Hbf', id: 'st:Parent8011160' }, { name: 'München Hbf', id: 'st:Parent8000261' }, Date.UTC(2027, 6, 1, 6, 5))!.url,
    /hd=2027-07-01T08%3A05%3A00/,
    'summer time formatted in CEST (UTC+2)',
  );
}

// ---- passes & advice ----
{
  const de = (category: string, operator = ''): PassRide => ({ from: 'de', to: 'de', category, operator });
  const at = (category: string, operator = ''): PassRide => ({ from: 'at', to: 'at', category, operator });

  for (const c of ['RE', 'RB', 'S', 'U', 'STR', 'Bus', 'B', 'T', 'MEX', 'IRE', 'RS']) {
    assert.strictEqual(covers('deutschlandticket', de(c)), true, `Deutschlandticket covers DE ${c}`);
  }
  for (const c of ['ICE', 'IC', 'EC', 'ECE', 'FLX', 'NJ', 'RJX', 'ALT', 'AST', 'Fähre', 'FUN']) {
    assert.strictEqual(covers('deutschlandticket', de(c)), false, `Deutschlandticket excludes DE ${c}`);
  }
  assert.strictEqual(covers('deutschlandticket', { from: 'de', to: 'at', category: 'RE' }), false, 'D-Ticket excludes cross-border ride');
  assert.strictEqual(covers('deutschlandticket', { from: 'de', to: null, category: 'RE' }), false, 'D-Ticket excludes unknown destination country');

  assert.deepStrictEqual(coveringPasses([de('S'), de('RE'), de('U')], ['deutschlandticket']), ['deutschlandticket'], 'D-Ticket covers regional chain');
  assert.strictEqual(coveringPasses([de('S'), de('ICE')], ['deutschlandticket']), null, 'D-Ticket does not cover ICE chain');
  assert.strictEqual(covers('bahncard100', de('ICE', 'DB Fernverkehr AG')), true, 'BahnCard 100 covers DB ICE');
  assert.strictEqual(covers('bahncard100', de('S')), true, 'BahnCard 100 covers S-Bahn');
  assert.strictEqual(covers('bahncard100', de('FLX', 'FlixTrain-de')), false, 'BahnCard 100 excludes FlixTrain');
  assert.strictEqual(covers('bahncard100', de('U')), false, 'BahnCard 100 excludes U-Bahn');
  assert.deepStrictEqual(
    coveringPasses([de('ICE'), de('U')], ['deutschlandticket', 'bahncard100']),
    ['bahncard100', 'deutschlandticket'],
    'BC100 + D-Ticket together cover ICE + U',
  );
  assert.deepStrictEqual(
    coveringPasses([de('ICE'), de('RE')], ['deutschlandticket', 'bahncard100']),
    ['bahncard100'],
    'BC100 alone suffices for ICE + RE',
  );

  for (const c of ['RJX', 'RJ', 'CJX', 'REX', 'S', 'U', 'Tram', 'Bus']) {
    assert.strictEqual(covers('klimaticket', at(c)), true, `KlimaTicket covers AT ${c}`);
  }
  assert.strictEqual(covers('klimaticket', at('WB', 'WESTbahn')), true, 'KlimaTicket covers WESTbahn');
  assert.strictEqual(covers('klimaticket', at('NJ')), false, 'KlimaTicket excludes Nightjet');
  assert.strictEqual(covers('klimaticket', at('S', 'City Airport Train')), false, 'KlimaTicket excludes CAT');
  assert.strictEqual(covers('klimaticket', de('RE')), false, 'KlimaTicket excludes DE ride');
  assert.strictEqual(covers('klimaticket-vor', at('S')), false, 'regional KlimaTicket does not cover whole AT');
  assert.strictEqual(coveringPasses([at('RJX')], ['vorteilscard', 'bahncard25']), null, 'discount cards never fully cover');
  assert.strictEqual(coveringPasses([], ['klimaticket']), null, 'empty ride list returns null');

  assert.strictEqual(PASS_PRICES_AS_OF, '2026-12', 'pass price table date');
  assert.strictEqual(passPrice('deutschlandticket', '2026-12-14'), 63, 'D-Ticket 2026 price');
  assert.strictEqual(passPrice('deutschlandticket', '2027-01-01'), 66.8, 'D-Ticket 2027 price');
  assert.strictEqual(passPrice('klimaticket', '2027-03-01'), 1428, 'KlimaTicket 2027 price');
  assert.strictEqual(passPrice('bahncard50', '2027-03-01'), 244, 'BahnCard 50 price');
  for (const [id, p] of Object.entries(PASS_PRICES)) {
    assert.ok(p.eur > 0, `positive price for ${id}`);
    assert.strictEqual(p.kind === 'discount', p.off != null, `discount flag matches off for ${id}`);
  }

  const days = new Set(['2026-12-01', '2026-12-02', '2026-12-03']);
  const trips = [
    { date: '2026-12-01', country: 'de', regional: true, fare: 40 },
    { date: '2026-12-02', country: 'de', regional: true, fare: 30 },
    { date: '2026-11-01', country: 'de', regional: true, fare: 500 },
    { date: '2026-12-03', country: 'at', fare: 20 },
  ];
  const adv = passAdvice(trips, days, [], '2026-12-14');
  const dt = adv.find((x) => x.pass === 'deutschlandticket')!;
  assert.deepStrictEqual(
    adv.map((x) => x.pass),
    ['bahncard50', 'bahncard25', 'deutschlandticket', 'vorteilscard'],
    'passAdvice ranks worthwhile passes',
  );
  assert.strictEqual(dt.cost, 63, 'D-Ticket cost in Dec 2026');
  assert.strictEqual(dt.worth, 70, 'D-Ticket worth over month');
  assert.strictEqual(dt.per, 'month', 'D-Ticket period is month');
  assert.strictEqual(adv.find((x) => x.pass === 'bahncard25')!.worth, 210, 'BahnCard 25 annual worth');
  assert.strictEqual(
    passAdvice(trips, days, ['deutschlandticket'], '2026-12-14').some((x) => x.pass === 'deutschlandticket'),
    false,
    'already-held pass is not recommended',
  );
  assert.strictEqual(
    passAdvice(trips, days, [], '2027-01-14').some((x) => x.pass === 'deutschlandticket'),
    true,
    'D-Ticket still worthwhile at 2027 price',
  );
  assert.deepStrictEqual(
    passAdvice([{ date: '2026-12-01', country: 'de', regional: true, fare: 5 }], days, [], '2026-12-14'),
    [],
    'small spend recommends no passes',
  );
}

// ---- held passes & euro pricing history ----
{
  const m = new Map<string, string>();
  useBackend({
    getItem: (k) => m.get(k) ?? null,
    setItem: (k, v) => void m.set(k, v),
    removeItem: (k) => void m.delete(k),
  });
  assert.deepStrictEqual(heldPasses(), [], 'initially no held passes');
  holdPass('deutschlandticket', true);
  holdPass('bahncard25', true);
  holdPass('bahncard50', true);
  assert.deepStrictEqual(heldPasses(), ['deutschlandticket', 'bahncard50'], 'BC50 replaces BC25');
  holdPass('deutschlandticket', false);
  assert.deepStrictEqual(heldPasses(), ['bahncard50'], 'removing D-Ticket leaves BC50');
  m.set('passes-v1', JSON.stringify(['klimaticket', 'gold card', 7]));
  assert.deepStrictEqual(heldPasses(), ['klimaticket'], 'unknown/corrupt entries filtered out');
  holdPass('klimaticket', false);
  assert.strictEqual(m.has('passes-v1'), false, 'clearing last pass deletes storage key');

  keepTripsWhen(() => true);
  const ride = (from: string, to: string, at: string) => ({ from, to, departure: at, rides: [['RE 1', from, to, at]] });
  assert.strictEqual(
    PRICING_HISTORY.confirm({
      ...ride('Hamburg Hbf', 'Lübeck Hbf', '2026-12-10T08:00:00Z'),
      fare: 16.5,
      halfFare: null,
      currency: 'EUR',
      country: 'de',
      regional: true,
    }),
    'saved',
    'EUR regional trip saved',
  );
  const [tDe] = PRICING_HISTORY.list();
  assert.strictEqual(tDe.fare, 16.5, 'DE trip fare');
  assert.strictEqual(tDe.halfFare, null, 'DE trip halfFare is null');
  assert.strictEqual(tDe.currency, 'EUR', 'DE trip currency');
  assert.strictEqual(tDe.country, 'de', 'DE trip country');
  assert.strictEqual(tDe.regional, true, 'DE trip regional flag');

  assert.strictEqual(
    PRICING_HISTORY.confirm({ ...ride('Bern', 'Thun', '2026-12-11T08:00:00Z'), fare: 13.2, halfFare: 6.6 }),
    'saved',
    'Swiss trip saved',
  );
  const tCh = PRICING_HISTORY.list().find((x) => x.from === 'Bern')!;
  assert.strictEqual('currency' in tCh || 'country' in tCh || 'regional' in tCh, false, 'Swiss trip omits optional EUR fields');
}

console.log('dach fares: ok');
