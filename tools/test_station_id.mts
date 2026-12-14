// Tests for a station's identity (src/station-id.ts): every spelling the app holds or is given of one station (the
// engine's id, the id kept in share links and saved journeys, the UIC number, a registry key) is one StationId; the
// Swiss services get its UIC number (uicOf(), as the engine's client once gave it), and none for a station they do not have. Offline;
// exit code 1 on any failure.
//
//   node tools/test_station_id.mts
import { countryOf, engineIdOf, engineIdsOf, isStation, isStationId, registryKeyOf, sameStation, spellingsOf, stationId, stationOfUic, stopKeyOf, uicOf } from '../src/station-id.ts';

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };
const same = (a: unknown, b: unknown) => JSON.stringify(a) === JSON.stringify(b);

const BERN = 'st:Parentch:1:sloid:7000';
// ---- Switzerland: one id for every spelling
for (const raw of [BERN, 'st:8507000', '8507000', 8507000, 'ch:1:sloid:7000', 'st:ch:1:sloid:7000', 'Parentch:1:sloid:7000', 'ch:1:sloid:7000:4:7', 'ch:1:sloid:7000_gen:missingSLOID_pf:1', ' 8507000 ', '08507000']) {
  check(stationId(raw) === BERN, `${JSON.stringify(raw)} is Bern`);
}
check(stationId(BERN) === BERN, 'an engine id goes to the engine as it is');
check(uicOf(BERN) === '8507000' && uicOf('st:8507000') === '8507000' && uicOf(8507000) === '8507000' && uicOf('ch:1:sloid:7000') === '8507000', 'its UIC number, from any spelling');
check(registryKeyOf('st:8507000') === 'ch:1:sloid:7000' && countryOf(8507000) === 'ch', 'its registry key and country');
check(stationOfUic('8507000') === BERN && stationOfUic(8507000) === BERN && stationOfUic('8014584') === null && stationOfUic('x') === null && stationOfUic(null) === null, 'from a Swiss UIC number, and no other');
check(sameStation('st:8507000', BERN) && sameStation(8507000, 'ch:1:sloid:7000') && !sameStation(BERN, 'st:Parentch:1:sloid:7001') && !sameStation(null, null) && !sameStation('x', 'x'), 'two spellings of one station are the same; nothing equals nothing');
check(same(spellingsOf('8507000'), [BERN, 'st:8507000', '8507000']) && same(spellingsOf('st:de:11000:900003201'), ['st:de:11000:900003201']) && same(spellingsOf(''), []), 'the spellings an older build may hold');

// ---- as the engine's client's uicOf and stationIdOf gave them (the two this took the place of)
const oldUicOf = (stationId: string | null | undefined) => { const m = /^st:Parentch:1:sloid:(\d{1,5})$/.exec(stationId || ''); return m ? String(8500000 + Number(m[1])) : null; };
const oldStationIdOf = (uic: string | number) => { const n = Number(uic); return n > 8500000 && n < 8600000 ? 'st:Parentch:1:sloid:' + (n - 8500000) : null; };
const engineIds = [BERN, 'st:Parentch:1:sloid:1', 'st:Parentch:1:sloid:99999', 'st:Parent8014584', 'st:ch:1:sloid:91187', 'st:de:11000:900003201', 'st:at:49:1349', 'addr:123', 'poi:n1', '', null, undefined];
check(engineIds.filter((id) => oldUicOf(id) !== null).every((id) => uicOf(id) === oldUicOf(id)), 'uicOf() gives every number the old one gave');
check(engineIds.filter((id) => oldUicOf(id) === null && !String(id).startsWith('st:ch:1:sloid:')).every((id) => uicOf(id) === null), 'and none where the old one gave none (but a Swiss station without a parent row, which now has its number)');
check([8507000, '8503000', 8500001, 8599999, 8014584, 8600000, 8500000, 'x', 0].every((u) => stationOfUic(u) === oldStationIdOf(u)), 'stationOfUic() is the old stationIdOf');

// ---- Germany and Austria
const BERLIN = 'st:de:11000:900003201', WIEN = 'st:at:49:1349';
for (const raw of [BERLIN, 'de:11000:900003201', 'de:11000:900003201:2:8', 'de:11000:900003201::1', 'de:11000:900003201_G', 'st:de:11000:900003201_G']) check(stationId(raw) === BERLIN, `${raw} is Berlin Hbf`);
for (const raw of [WIEN, 'at:49:1349', 'at:49:1349:0:1', 'Pat:49:1349', 'st:Pat:49:1349']) check(stationId(raw) === WIEN, `${raw} is the Austrian station`);
check(uicOf(BERLIN) === null && uicOf(WIEN) === null, 'no UIC number for them: the Swiss services do not have them');
check(countryOf(BERLIN) === 'de' && countryOf('at:49:1349:0:1') === 'at' && registryKeyOf(BERLIN) === 'de:11000:900003201' && registryKeyOf('at:49:1349:0:1') === 'at:49:1349', 'country and registry key from the id');

// ---- stations abroad in the Swiss timetable: by UIC number
check(stationId('st:Parent8014584') === 'st:Parent8014584' && stationId('8014584') === 'st:Parent8014584' && stationId('st:8014584') === 'st:Parent8014584', 'Konstanz-Petershausen by its number');
check(countryOf('8014584') === 'de' && countryOf('st:Parent8101236') === 'at' && countryOf(8727100) === 'fr' && countryOf(8300046) === 'it', 'its country from the number');
check(uicOf('8014584') === null && registryKeyOf('8014584') === null, 'no Swiss number, no registry key');

// ---- what is no station
for (const raw of [null, undefined, '', '  ', 'addr:123', 'poi:n42', '46.9,7.4', 'Bern', 'de:11000', 123, 'st:', 'st: x', 85070000]) check(stationId(raw) === null, `${JSON.stringify(raw)} is no station`);
check(stationId('st:someFeedsOwnId_17') === 'st:someFeedsOwnId_17' && countryOf('st:someFeedsOwnId_17') === null && registryKeyOf('st:someFeedsOwnId_17') === null, 'an id the engine gave that says nothing more is kept as it is');

// ---- what goes to the engine: an id it gave is sent back as it is, never respelled
for (const id of [BERN, 'st:ch:1:sloid:91187', 'st:Parent8014586', 'st:Parentch:1:sloid:1101535', BERLIN, WIEN, 'st:Pat:49:1349', 'st:someFeedsOwnId_17', 'st:test']) check(engineIdOf(id) === id, `${id} goes to the engine as it is`);
check(engineIdOf('st:8507000') === BERN && engineIdOf('8507000') === BERN && engineIdOf(8507000) === BERN && engineIdOf('ch:1:sloid:7000') === BERN, 'a number or a key of old as the id the station has now');
check(engineIdOf('de:11000:900003201:2:8') === BERLIN && engineIdOf('st:8014584') === 'st:Parent8014584', 'a boarding point\'s key as its station; a number abroad as the Swiss feed has it');
for (const raw of [null, undefined, '', 'addr:123', 'poi:n42', 'st:', 'st: x', 'Bern']) check(engineIdOf(raw) === null && !isStation(raw), `${JSON.stringify(raw)}: nothing to send`);
check(isStation(BERN) && isStation('st:test') && isStation(8507000) && isStation(BERLIN), 'what names a station');
check(isStationId(BERN) && isStationId(BERLIN) && isStationId('st:ch:1:sloid:91187') && !isStationId('ch:1:sloid:7000') && !isStationId('addr:1') && !isStationId('st:') && !isStationId(undefined), 'an engine\'s id of a station is "st:…": not a boarding point\'s key, an address or nothing');
// ---- the key the app's lists go by: the UIC number in Switzerland (platforms.bin, 3D stations, Scan, the widget)
check(stopKeyOf(BERN) === '8507000' && stopKeyOf('st:8507000') === '8507000' && stopKeyOf('8507000') === '8507000' && stopKeyOf('st:ch:1:sloid:91187') === '8591187', 'a Swiss station by its number');
check(stopKeyOf(BERLIN) === BERLIN && stopKeyOf('st:Parent8014586') === 'st:Parent8014586' && stopKeyOf('st:Parentch:1:sloid:1101535') === 'st:Parentch:1:sloid:1101535', 'any other station by the engine\'s id of it (also a stop abroad with a Swiss SLOID)');
check(stopKeyOf(null) === '' && stopKeyOf('') === '' && stopKeyOf('x1') === 'x1', 'nothing is nothing; what names no station is kept');
for (const id of [BERN, BERLIN, WIEN, 'st:Parent8014586']) check(sameStation(stopKeyOf(id), id) && engineIdsOf(stopKeyOf(id))[0] === id, `${id}: its key leads back to it`);
// ---- the ids a key is asked by: a Swiss number's two (with a parent row, and without), else the one
check(same(engineIdsOf('8507000'), [BERN, 'st:ch:1:sloid:7000']) && same(engineIdsOf(8507000), [BERN, 'st:ch:1:sloid:7000']), 'a Swiss number: the station\'s row, then the stop\'s own');
check(same(engineIdsOf(BERLIN), [BERLIN]) && same(engineIdsOf('st:Parent8014586'), ['st:Parent8014586']) && same(engineIdsOf('st:ch:1:sloid:91187'), ['st:ch:1:sloid:91187']), 'an engine id: itself, once');
check(same(engineIdsOf(''), []) && same(engineIdsOf('addr:1'), []) && same(engineIdsOf(null), []), 'no station: none');

console.log(`\n${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
