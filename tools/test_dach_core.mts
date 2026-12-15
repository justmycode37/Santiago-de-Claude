// Tests for DACH core modules: regions, stop-resolve, shown-line, holidays/opening-hours, and de-variants.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { create } from '@bufbuild/protobuf';
import { MetaSchema } from '../src/gen/kante/v1/engine_pb.js';
import { SWITZERLAND, coverageBounds, creditLines, feedHas, fromStored, inCoverage, onRegions, regionHas, regionOfCountry, regionOfFeed, regions, regionsAt, regionsOfMeta, setRegions, toStored } from '../src/regions.ts';
import { RESOLVE_M, nameWords, pickStation, sameName, stopModes, stopSearch } from '../src/stop-resolve.ts';
import { lineLabel, lineParts } from '../src/shown-line.ts';
import { categoryMode } from '../src/line-colors.ts';
import { dayNumber, holidayAreasAt, holidayKind, readHolidays, useHolidays } from '../src/holidays.ts';
import { openState } from '../src/opening-hours.ts';
import { GOOGLE_FIXES, germanFor, germanOfTag, stopWord, stopWordsIn } from '../src/i18n/de-variants.ts';

// ---- regions.ts ----
const CH: [[number, number], [number, number]] = [[5.7, 45.6], [10.7, 48]];
const inCh = ([x, y]: [number, number]) => x >= CH[0][0] && x <= CH[1][0] && y >= CH[0][1] && y <= CH[1][1];
assert.ok(regions().length === 1 && regions()[0] === SWITZERLAND && JSON.stringify(coverageBounds()) === JSON.stringify(CH));
for (const p of [[7.4474, 46.948], [5.7, 45.6], [10.7, 48], [5.69, 46], [10.71, 47], [8, 48.01], [8, 45.59], [13.4, 52.5], [16.37, 48.2], [9.52, 47.14]] as [number, number][]) assert.equal(inCoverage(p), inCh(p));
assert.ok(regionHas(regionsAt([7.44, 46.95])[0], 'formation') && feedHas('', 'live') && feedHas(undefined, 'occupancy') && feedHas('ch', 'fare') && !regionsAt([13.4, 52.5]).length && !regionHas(null, 'live'));
const cc = (lat: number, lon: number) => ({ latE7: Math.round(lat * 1e7), lonE7: Math.round(lon * 1e7) });
const bx = (w: number, s: number, e: number, n: number) => ({ southWest: cc(s, w), northEast: cc(n, e) });
const meta = create(MetaSchema, {
  regions: [
    { id: 'ch', name: 'Switzerland and Liechtenstein', countries: ['ch', 'li'], bounds: bx(5.7, 45.6, 10.7, 48), validFrom: '2026-12-13', validTo: '2027-12-11', features: ['live', 'platforms', 'formation', 'occupancy', 'walk'], attribution: ['A', 'OSM'], feeds: [{ id: 'ch', name: 'opentransportdata.swiss', version: '20261210', realtime: { enabled: true } }] },
    { id: 'de', name: 'Germany', countries: ['de'], bounds: bx(5.8, 47.2, 15.1, 55.1), features: ['live', 'platforms', 'walk', 'fare', 'a-new-one'], fareNetworks: ['mvv'], attribution: ['B', 'OSM'], feeds: [{ id: 'delfi', realtime: {} }] },
    { id: 'at', name: 'Austria', countries: ['at'], bounds: bx(9.5, 46.3, 17.2, 49.1), features: ['platforms'], attribution: ['C'], feeds: [{ id: 'oebb' }, { id: 'wl' }] },
  ],
});
const rlist = regionsOfMeta(meta)!;
assert.deepEqual(rlist.map((r) => r.id), ['ch', 'de', 'at']);
assert.deepEqual([rlist[1].bounds, rlist[0].validFrom, rlist[0].feeds[0].live, rlist[1].feeds[0].live, rlist[2].feeds[0].live], [[[5.8, 47.2], [15.1, 55.1]], '2026-12-13', true, true, false]);
assert.deepEqual([regionsOfMeta(create(MetaSchema, {})), regionsOfMeta(null), regionsOfMeta({ regions: [{ id: 'xx' }, { id: '', bounds: bx(1, 1, 2, 2) }, { id: 'yy', bounds: bx(2, 2, 1, 1) }] })], [null, null, null]);
let told = 0; const off = onRegions(() => told++);
setRegions(rlist); setRegions(regionsOfMeta(meta));
assert.ok(told === 1 && regions().length === 3 && JSON.stringify(coverageBounds()) === JSON.stringify([[5.7, 45.6], [17.2, 55.1]]));
assert.ok(inCoverage([13.4, 52.5]) && inCoverage([16.37, 48.2]) && inCoverage([7.44, 46.95]) && !inCoverage([2.35, 48.85]) && !inCoverage([12.5, 41.9]));
assert.deepEqual([regionsAt([13.4, 52.5])[0]?.id, regionsAt([16.37, 48.2])[0]?.id, regionsAt([7.44, 46.95])[0]?.id, regionsAt([9.6, 47.5]).map((r) => r.id)], ['de', 'at', 'ch', ['ch', 'de', 'at']]);
assert.deepEqual([regionOfFeed('')?.id, regionOfFeed('delfi')?.id, regionOfFeed('wl')?.id, regionOfFeed('nope'), feedHas('', 'formation'), feedHas('delfi', 'formation'), feedHas('delfi', 'live'), feedHas('oebb', 'live'), feedHas('nope', 'live')], ['ch', 'de', 'at', null, true, false, true, false, false]);
assert.deepEqual([regionOfCountry('li')?.id, regionOfCountry('de')?.id, regionOfCountry('fr'), regionOfCountry(null), regionOfCountry('at')?.name, creditLines(), regions()[1].features.has('a-new-one'), regions()[1].fareNetworks, regions()[0].fareNetworks, SWITZERLAND.fareNetworks], ['ch', 'de', null, null, 'Austria', ['A', 'OSM', 'B', 'C'], true, ['mvv'], [], []]);
const back = fromStored(JSON.parse(JSON.stringify(toStored(regions()))))!;
assert.deepEqual(toStored(back), toStored(regions()));
for (const bad of [null, [], [{ id: 'ch' }], [{ id: 'ch', bounds: [[1, 1], [0, 2]] }], 'x']) assert.equal(fromStored(bad), null);
setRegions(null); assert.equal(told, 2); assert.ok(regions()[0] === SWITZERLAND && !inCoverage([13.4, 52.5]));
off(); setRegions(rlist); assert.equal(told, 2); setRegions(null);

// ---- stop-resolve.ts ----
assert.deepEqual([nameWords('Berlin Hbf'), nameWords('S+U Berlin Hauptbahnhof'), nameWords('Ostbf'), nameWords('Königstraße'), nameWords('Königstr.'), nameWords('Marienplatz')],
  [['berlin', 'haupt', 'bahnhof'], ['s', 'u', 'berlin', 'haupt', 'bahnhof'], ['ost', 'bahnhof'], ['konig', 'strasse'], ['konig', 'strasse'], ['marienplatz']]);
for (const [a, b] of [['Berlin Hauptbahnhof', 'S+U Berlin Hauptbahnhof'], ['Hauptbahnhof', 'Berlin, Hauptbahnhof'], ['München Hbf', 'München Hauptbahnhof'], ['Wien Hauptbahnhof', 'Wien Hbf'], ['Bahnhof', 'Konstanz, Bahnhof'], ['Basel Badischer Bahnhof', 'Basel Badischer Bf'], ['Königstraße', 'Stuttgart, Königstr.'], ['Hauptbahnhof (Tram)', 'Hauptbahnhof'], ['ZOB', 'ZOB'], ['München Ostbahnhof', 'München Ost Bf']]) assert.ok(sameName(a, b) && sameName(b, a));
for (const [a, b] of [['Hauptbahnhof', 'Ostbahnhof'], ['Berlin Hauptbahnhof', 'Berlin Ostbahnhof'], ['Marienplatz', 'Karlsplatz'], ['Konstanz', 'Kreuzlingen'], ['', 'Bern'], ['Rathaus', 'Rathausplatz'], ['Rathaus', 'Rathausstraße'], ['Bahnhof', 'Hauptbahnhof'], ['Konstanz', 'Konstanz, Bahnhof'], ['Berlin Hauptbahnhof', 'Berlin Hauptbahnhof (tief)']]) assert.ok(!sameName(a, b) && !sameName(b, a));
const hbf = { name: ' Berlin Hauptbahnhof ', ll: [13.3695, 52.5251] as [number, number], cls: 'railway' }, q = stopSearch(hbf);
assert.ok(q.q === 'Berlin Hauptbahnhof' && q.limit === 12 && Math.abs((q.box[3] - q.box[1]) / 2 * 111_320 - RESOLVE_M) < 1 && Math.abs((q.box[2] - q.box[0]) / 2 * 111_320 * Math.cos(52.5251 * Math.PI / 180) - RESOLVE_M) < 1);
const at = (de: number, dn: number): [number, number] => [hbf.ll[0] + de / (111_320 * Math.cos(52.5251 * Math.PI / 180)), hbf.ll[1] + dn / 111_320];
const S = (id: string, name: string, ll: [number, number], modes?: number[]) => ({ id, name, ll, ...(modes ? { modes } : {}) });
const berlin = S('st:de:11000:900003201', 'S+U Berlin Hauptbahnhof', at(120, -60));
assert.equal(pickStation(hbf, [S('st:de:11000:900003202', 'Berlin, Invalidenpark', at(30, 20)), berlin])?.id, berlin.id);
assert.equal(pickStation(hbf, [S('a', 'Berlin Hauptbahnhof (tief)', at(200, 0)), S('b', 'Berlin Hauptbahnhof', at(90, 0))])?.id, 'b');
assert.equal(pickStation(hbf, [S('a', 'Berlin Hauptbahnhof', at(RESOLVE_M + 30, 0))]), null);
assert.equal(pickStation({ name: 'ZOB', ll: hbf.ll }, [S('a', 'Busbahnhof', at(20, 10)), S('b', 'Hauptbahnhof', at(60, 0))])?.id, 'a');
assert.equal(pickStation({ name: 'ZOB', ll: hbf.ll }, [S('a', 'Busbahnhof', at(90, 10))]), null);
assert.equal(pickStation(hbf, []), null);
assert.equal(pickStation({ name: 'Konstanz', ll: [9.1773, 47.6588] }, [S('bus', 'Konstanz, Bahnhof', [9.17699, 47.65935]), S('rail', 'Konstanz', [9.17731, 47.65875])])?.id, 'rail');
const kn = [S('st:de:08335:6554', 'Konstanz Bahnhof', [9.177333, 47.65874], [1, 3]), S('st:Parentch:1:sloid:1101535', 'Konstanz, Bahnhof', [9.1769913, 47.6593454], [3, 10]), S('st:de:08335:11812', 'Konstanz Bodanplatz', [9.173838, 47.658135], [3]), S('st:de:08335:11301', 'Konstanz Hafen', [9.178527, 47.660186], [5])];
const sym = { name: 'Konstanz', ll: [9.17722, 47.65887] as [number, number], cls: 'railway', sub: 'station' };
assert.deepEqual([stopModes(sym), stopModes({ ...sym, sub: 'tram_stop' }), stopModes({ ...sym, cls: 'bus', sub: 'bus_stop' }), stopModes({ name: 'x', ll: [0, 0] }), stopModes({ ...sym, sub: '' })], [[1, 8, 4, 6], [2, 4], [3, 10], [], []]);
assert.equal(pickStation(sym, kn)?.id, 'st:de:08335:6554');
assert.equal(pickStation({ name: 'Bahnhof', ll: [9.17699, 47.65935], cls: 'bus', sub: 'bus_stop' }, kn)?.id, 'st:Parentch:1:sloid:1101535');
assert.equal(pickStation({ name: 'Hafen', ll: [9.1786, 47.6602] }, kn)?.id, 'st:de:08335:11301');
assert.ok(sameName('Konstanz', 'Konstanz Bahnhof', true) && sameName('Lindau-Insel', 'Lindau Inselbahnhof', true) && !sameName('Bahnhof', 'Hauptbahnhof', true) && !sameName('Konstanz', 'Kreuzlingen Bahnhof', true) && sameName('Bahnhof', 'Konstanz, Bahnhof', true));
const twoKinds = [S('tram', 'Hauptbahnhof', at(10, 0), [2, 3]), S('rail', 'Berlin Hauptbahnhof', at(150, 0), [1])];
assert.deepEqual([pickStation({ ...hbf, name: 'Hauptbahnhof', sub: 'halt' }, twoKinds)?.id, pickStation({ ...hbf, name: 'Hauptbahnhof', sub: 'tram_stop' }, twoKinds)?.id,
  pickStation({ ...hbf, name: 'Hauptbahnhof', sub: 'halt' }, [S('bus', 'Hauptbahnhof', at(120, 0), [3])])?.id, pickStation({ ...hbf, name: 'Hauptbahnhof', sub: 'tram_stop' }, [S('rail', 'Wien Hauptbahnhof', at(120, 0), [1])])?.id,
  pickStation({ ...hbf, name: 'Hauptbahnhof', sub: 'halt' }, [S('bus', 'Berlin Hauptbahnhof Nord', at(120, 0), [3])]), pickStation(sym, [kn[3]]), pickStation({ ...hbf, name: 'Hauptbahnhof', sub: 'halt' }, [S('a', 'Berlin Hauptbahnhof', at(90, 0))])?.id],
  ['rail', 'tram', 'bus', 'rail', null, null, 'a']);

// ---- shown-line.ts ----
type Row = [number, string, string, string, string, string?];
const wr = (r: Row) => { const p = lineParts({ mode: r[0], category: r[1], name: r[2] }); return [lineLabel(r[5] == null ? p : { ...p, number: p.number || (r[0] === 2 || r[0] === 3 ? '' : r[5]) }), categoryMode(p.category)]; };
const ROWS: Row[] = [
  [1, 'IC', 'IC8', 'IC 8', 'train'], [1, 'IR', 'IR15', 'IR 15', 'train'], [1, 'S', 'S7', 'S7', 'train'], [1, 'RE', 'RE24', 'RE 24', 'train'], [1, 'EC', 'EC', 'EC', 'train'], [1, 'R', 'R', 'R', 'train'], [1, 'SN', 'SN1', 'SN1', 'train'], [2, 'T', '9', '9', 'tram'], [3, 'B', '31', '31', 'bus'], [3, 'B', 'N8', 'N8', 'bus'], [3, 'B', '000063', '63', 'bus'], [4, 'M', 'M2', 'M 2', 'tram'], [5, 'BAT', 'BAT', 'BAT', 'boat'], [1, 'PE', 'PE', 'PE', 'train'],
  [1, 'ICE', '12', 'ICE 12', 'train'], [1, 'RE', 'RE1', 'RE 1', 'train'], [1, 'RB', 'RB14', 'RB 14', 'train'], [1, 'S', 'S5', 'S5', 'train'], [1, 'MEX', 'MEX16', 'MEX 16', 'train'], [1, 'CJX', 'CJX9', 'CJX 9', 'train'], [1, 'REX', 'REX1', 'REX 1', 'train'], [1, 'IC', '91N', 'IC 91N', 'train'], [1, 'WB', 'WB1-W', 'WB 1-W', 'train'], [1, 'RE', 'RE14a', 'RE 14a', 'train'], [1, 'R', '7', 'R 7', 'train'], [1, 'FLX', 'FLX10', 'FLX 10', 'train'],
  [1, 'FEX', 'FEX', 'FEX', 'train'], [1, 'THA', 'THA', 'THA', 'train'], [1, 'SLB', 'SLB', 'SLB', 'train'], [1, 'DRF', 'DRF', 'DRF', 'train'],
  [2, 'M', 'M5', 'M5', 'tram'], [2, 'T', '18', '18', 'tram'], [2, 'O', 'O', 'O', 'tram'], [2, 'STB', 'STB', 'STB', 'tram'], [3, 'M', 'M41', 'M41', 'bus'], [3, 'N', 'N60', 'N60', 'bus'], [3, 'K', 'K', 'K', 'bus'], [3, 'F', 'F', 'F', 'bus'], [3, 'B', '69A', '69A', 'bus'], [3, 'B', '147', '147', 'bus'], [3, 'B', 'Lufthansa Express Bus', 'Lufthansa Express Bus', 'bus'], [3, 'EV', 'EV3', 'EV3', 'bus'], [4, 'U', 'U5', 'U5', 'tram'], [5, 'KAT', 'KAT', 'KAT', 'boat'],
  [1, 'IC', 'IC', 'IC 747', 'train', 'IC 747'], [1, 'NJ', 'NJ', 'NJ 420', 'train', 'NJ 420'], [1, 'NJ', 'NJ', 'NJ 403', 'train', '000403'], [1, 'EC', 'EC', 'EC 96', 'train', '96'], [1, 'RJX', 'RJX', 'RJX 764', 'train', 'RJX 764'], [1, 'ICE', '12', 'ICE 12', 'train', '000273'], [1, 'S', 'S80', 'S80', 'train', 'S 25064'], [1, 'IR', 'IR75', 'IR 75', 'train', '2138'], [1, 'SLB', 'SLB', 'SLB', 'train', 'SLB 67'], [3, 'K', 'K', 'K', 'bus', ''], [2, 'M', 'M8', 'M8', 'tram', ''],
];
for (const r of ROWS) assert.deepEqual(wr(r), [r[3], r[4]], `${r[2]}/${r[1]}`);
assert.deepEqual([lineParts({ mode: 1, category: 'IC', name: 'IC1' }), lineParts({ mode: 3, category: 'B', name: '31' }), lineParts(null), lineLabel(lineParts(undefined)),
  lineLabel({ category: 'IC', number: 'IC' }), lineLabel({ category: 'ic', number: 'IC 5' }), lineLabel({ category: 'R', number: 'RE5' }), lineLabel({ category: 'S', number: 'SEV' }), lineLabel({ category: 'B', number: '?' }), lineLabel({ category: '', number: '12' }), lineLabel({}), lineLabel({ category: 'R', number: 'FEX', label: 'FEX' })],
  [{ category: 'IC', number: '1' }, { category: 'B', number: '31' }, { category: '', number: '' }, '', 'IC', 'IC 5', 'R RE5', 'SSEV', 'B', '12', '', 'FEX']);

// ---- holidays.ts & opening-hours.ts ----
const day = (iso: string) => new Date(iso + 'T00:00:00Z'), dn = (iso: string) => dayNumber(day(iso)), sp = (a: string, b = a, part = false) => ({ fromDay: dn(a), toDay: dn(b), part });
const cells = new Array(48).fill(0), runs: number[] = [];
for (const [x, y, s] of [[8, 47, 1], [8, 46, 2], [11, 48, 3], [13, 51, 4], [12, 50, 5]]) cells[(y - 46) * 8 + (x - 7)] = s;
for (const c of cells) if (runs.length && runs[runs.length - 2] === c) runs[runs.length - 1]++; else runs.push(c, 1);
const wire = { firstDay: dn('2026-01-01'), lastDay: dn('2027-12-31'), areas: [
  { code: 'CH-ZH', name: 'Zürich', public: [sp('2026-05-01'), sp('2026-08-01')], school: [sp('2026-07-11', '2026-08-15')] },
  { code: 'CH-TI', name: 'Ticino', public: [sp('2026-06-29'), sp('2026-08-01')], school: [] },
  { code: 'DE-BY', name: 'Bayern', public: [sp('2026-06-04'), sp('2026-08-15', '2026-08-15', true)], school: [sp('2026-08-03', '2026-09-14')] },
  { code: 'DE-SN', name: 'Sachsen', public: [sp('2026-06-04', '2026-06-04', true), sp('2026-10-31')], school: [sp('2026-07-04', '2026-08-14', true)] },
], grid: { west: 7, south: 46, step: 1, cols: 8, rows: 6, runs, sets: [[], [0], [1], [2], [3], [2, 3]].map((areas) => ({ areas })) } };
useHolidays(null);
assert.deepEqual([holidayAreasAt([8.54, 47.38]), holidayKind(day('2026-11-25'), null), openState('Mo-Fr 08:00-18:00; PH off', new Date('2026-11-25T10:00:00Z'), [8.54, 47.38]), openState('Mo-Fr 08:00-18:00', new Date('2026-11-25T10:00:00Z'), [8.54, 47.38])?.open], [null, 'some', null, true]);
const hol = readHolidays(wire)!;
assert.ok(hol && hol.cells.length === 48 && hol.cells[9] === 1 && !readHolidays({ ...wire, grid: { ...wire.grid, runs: [0, 47] } }) && !readHolidays({ ...wire, grid: { ...wire.grid, sets: [{ areas: [] }, { areas: [9] }] } }) && !readHolidays({ ...wire, grid: undefined }));
useHolidays(hol);
assert.deepEqual([holidayAreasAt([8.54, 47.38]), holidayAreasAt([8.95, 46]), holidayAreasAt([11.575, 48.137]), holidayAreasAt([12.5, 50.5]), holidayAreasAt([10.5, 49.5]), holidayAreasAt([20, 60]), holidayAreasAt()], [[0], [1], [2], [2, 3], [0, 1, 2, 3], [0, 1, 2, 3], [0, 1, 2, 3]]);
const hk = (iso: string, ll?: LngLat, sch = false) => holidayKind(day(iso), holidayAreasAt(ll), sch);
assert.deepEqual([hk('2026-10-31', [13.737, 51.05]), hk('2026-10-31', [11.575, 48.137]), hk('2026-10-31', [12.5, 50.5]), hk('2026-06-04', [11.575, 48.137]), hk('2026-06-04', [13.737, 51.05]), hk('2026-08-15', [11.575, 48.137]), hk('2026-08-01', [8.54, 47.38]), hk('2026-08-01'), hk('2026-05-01', [8.54, 47.38]), hk('2026-05-01', [8.95, 46]), hk('2026-11-25', [8.54, 47.38]), hk('2028-01-03', [8.54, 47.38]), hk('2026-08-10', [11.575, 48.137], true), hk('2026-08-10', [13.737, 51.05], true), hk('2026-09-20', [11.575, 48.137], true)],
  ['all', '', 'some', 'all', 'some', 'some', 'all', 'some', 'all', '', '', 'some', 'all', 'some', '']);
const oh = 'Mo-Sa 08:00-20:00; PH off', refD = new Date('2026-10-31T10:00:00Z'), labD = new Date('2026-05-01T10:00:00Z');
assert.deepEqual([openState(oh, refD, [13.737, 51.05])?.open, openState(oh, refD, [11.575, 48.137])?.open, openState(oh, refD, [12.5, 50.5]), openState(oh, labD, [8.54, 47.38])?.open, openState(oh, labD, [8.95, 46])?.open, openState(oh, labD)], [false, true, null, false, true, null]);

// ---- de-variants.ts ----
const de = JSON.parse(fs.readFileSync(new URL('../src/i18n/de.json', import.meta.url), 'utf8')) as Record<string, string>;
const ss = new Set<string>(), holes = (s: string) => (s.match(/\{\d+\}/g) || []).sort().join();
for (const t of Object.values(de)) {
  assert.equal(germanFor(t, 'de-CH'), t);
  for (const v of ['de-DE', 'de-AT'] as const) assert.equal(holes(germanFor(t, v)), holes(t));
  for (const w of t.match(/\p{L}*ss\p{L}*/gu) || []) ss.add(w);
}
assert.deepEqual([...ss].filter((w) => germanFor(w, 'de-DE').includes('ß')).sort(),
  ['aussen', 'ausserhalb', 'draussen', 'ermässigte', 'Ermässigte', 'Ferienschliessungen', 'Fuss', 'Fussweg', 'Fusswege', 'Fusswegkarte', 'Fusswegs', 'gleichmässig', 'Gruppengrösse', 'heisst', 'planmässig', 'schliessen', 'Schliessen', 'Schliessfächer', 'Schliesst', 'Schliessungen', 'Strasse', 'Strassenniveau', 'Strassenseite'].sort());
for (const k of ['Klasse', 'geschlossen', 'dass', 'Anschluss', 'lassen', 'Adresse', 'Kompass', 'passieren', 'Fluss', 'muss', 'wissen', 'Schlüssel', 'unzuverlässig', 'verpasst', 'Essen', 'Hindernisse']) assert.equal(germanFor(k, 'de-DE'), k);
assert.equal(germanFor('Grosse Strasse, grösser, Grüsse, bloss, Spass, gemäss, Massnahme', 'de-AT'), 'Große Straße, größer, Grüße, bloß, Spaß, gemäß, Maßnahme');
for (const [src, v, want] of [[de.Ticket, 'de-DE', 'Ticket'], [de['Get ticket'], 'de-DE', 'Ticket kaufen'], ['Velo', 'de-DE', 'Fahrrad'], ['Velo', 'de-AT', 'Rad'], ['Perronkanten in schematischer Breite', 'de-DE', 'Bahnsteigkanten in schematischer Breite'],
  ['Trottoir', 'de-AT', 'Gehsteig'], ['Trottoir', 'de-DE', 'Gehweg'], ['Umsteigen auf Kante A', 'de-DE', 'Umsteigen auf Steig A'], ['Gleis oder Kante unbekannt.', 'de-AT', 'Gleis oder Steig unbekannt.'], ['Halbtax', 'de-DE', 'Halbtax'],
  ['Migrationsämter zuoberst in der Suche', 'de-DE', 'Migrationsämter ganz oben in der Suche'], ['Rollstuhlgängig, rollstuhlgängigen', 'de-AT', 'Rollstuhlgerecht, rollstuhlgerechten'], ['Rückgängig', 'de-AT', 'Rückgängig'],
  ['Die Kante-Engine antwortet nicht', 'de-DE', 'Die Kante-Engine antwortet nicht'], ['Die Wände sind aus den Kanten der Ebenen gezeichnet', 'de-DE', 'Die Wände sind aus den Kanten der Ebenen gezeichnet']] as const) {
  assert.equal(germanFor(src, v), want);
}
for (const [k, c, w] of [['Platform {1}', 'de', 'Gleis {1}'], ['Platform {1}', 'at', 'Bahnsteig {1}'], ['Platform {1}', 'ch', 'Gleis {1}'], ['Pl.', 'at', 'Bstg.'], ['Bay', 'ch', 'Kante'], ['Bay', 'de', 'Steig'], ['Platform', null, undefined], ['Platform', 'it', undefined], ['Leave now', 'de', undefined]] as const) assert.equal(stopWord(k, c), w);
for (const k of ['Platform', 'Pl.', 'Bay', 'Pier', 'Platform {1}']) assert.equal(stopWord(k, 'ch'), de[k]);
assert.deepEqual(['de-DE', 'de-AT', 'de-CH', 'de-LI', 'de', 'de-LU', 'fr-CH'].map(germanOfTag), ['de-DE', 'de-AT', 'de-CH', 'de-CH', 'de-CH', 'de-DE', null]);
const gfix = (t: string, v: 'de-CH' | 'de-DE' | 'de-AT') => GOOGLE_FIXES[v].reduce((s, [re, to]) => s.replace(re, to), t);
assert.deepEqual([gfix('Die Straße zur Bucht', 'de-CH'), gfix('Die Straße zur Bucht', 'de-DE'), gfix('Fahrkarte', 'de-AT')], ['Die Strasse zur Kante', 'Die Straße zur Steig', 'Fahrkarte']);
assert.deepEqual([stopWordsIn('Der IC 8 fährt jetzt ab Gleis {2}.', 'de-DE', 'at'), stopWordsIn('Zu Kante {1} gehen', 'de-CH', 'de'), stopWordsIn('Zu Steig {1} gehen', 'de-AT', 'ch'), stopWordsIn('Ab Gleis {1}', 'de-CH', 'li'), stopWordsIn('Gleisbau {1}, Gleis 3', 'de-DE', 'at'), stopWordsIn('Ab Gleis {1}', 'de-DE', null)],
  ['Der IC 8 fährt jetzt ab Bahnsteig {2}.', 'Zu Steig {1} gehen', 'Zu Kante {1} gehen', 'Ab Gleis {1}', 'Gleisbau {1}, Gleis 3', 'Ab Gleis {1}']);
console.log('dach core: ok');
