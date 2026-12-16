// Tests for DACH core modules: regions, stop-resolve, shown-line, holidays/opening-hours, and de-variants.
// `--dump de-DE` or `--dump de-AT` prints every string of de.json changed by that German variant.
//
//   node tools/test_dach_core.mts [--dump de-DE|de-AT]
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { create } from '@bufbuild/protobuf';
import { MetaSchema } from '../src/gen/kante/v1/engine_pb.js';
import {
  SWITZERLAND, coverageBounds, creditLines, feedHas, fromStored, inCoverage, onRegions, regionHas,
  regionOfCountry, regionOfFeed, regions, regionsAt, regionsOfMeta, setRegions, toStored,
} from '../src/regions.ts';
import { RESOLVE_M, nameWords, pickStation, sameName, stopModes, stopSearch } from '../src/stop-resolve.ts';
import { lineLabel, lineParts } from '../src/shown-line.ts';
import { categoryMode } from '../src/line-colors.ts';
import { dayNumber, holidayAreasAt, holidayKind, readHolidays, useHolidays } from '../src/holidays.ts';
import { openState } from '../src/opening-hours.ts';
import { GOOGLE_FIXES, germanFor, germanOfTag, stopWord, stopWordsIn } from '../src/i18n/de-variants.ts';
import { checkDeep, checkEq, checkFn, checkFnN, pbBox } from './dach-test-helpers.mts';

const deJson = JSON.parse(fs.readFileSync(new URL('../src/i18n/de.json', import.meta.url), 'utf8')) as Record<string, string>;
const dumpArg = process.argv.indexOf('--dump');
if (dumpArg > 0) {
  const variant = process.argv[dumpArg + 1] as 'de-DE' | 'de-AT';
  for (const text of Object.values(deJson)) { const out = germanFor(text, variant); if (out !== text) console.log(`${text}\n  → ${out}`); }
  process.exit(0);
}

// ---- regions.ts ----
{
  const CH: [[number, number], [number, number]] = [[5.7, 45.6], [10.7, 48]];
  const inCh = ([x, y]: [number, number]) => x >= CH[0][0] && x <= CH[1][0] && y >= CH[0][1] && y <= CH[1][1];
  for (const p of [[7.4474, 46.948], [5.7, 45.6], [10.7, 48], [5.69, 46], [10.71, 47], [8, 48.01], [8, 45.59], [13.4, 52.5], [16.37, 48.2], [9.52, 47.14]] as [number, number][]) assert.strictEqual(inCoverage(p), inCh(p), `default inCoverage(${p.join(',')})`);
  const meta = create(MetaSchema, {
    regions: [
      { id: 'ch', name: 'Switzerland and Liechtenstein', countries: ['ch', 'li'], bounds: pbBox(5.7, 45.6, 10.7, 48), validFrom: '2026-12-13', validTo: '2027-12-11', features: ['live', 'platforms', 'formation', 'occupancy', 'walk'], attribution: ['A', 'OSM'], feeds: [{ id: 'ch', name: 'opentransportdata.swiss', version: '20261210', realtime: { enabled: true } }] },
      { id: 'de', name: 'Germany', countries: ['de'], bounds: pbBox(5.8, 47.2, 15.1, 55.1), features: ['live', 'platforms', 'walk', 'fare', 'a-new-one'], fareNetworks: ['mvv'], attribution: ['B', 'OSM'], feeds: [{ id: 'delfi', realtime: {} }] },
      { id: 'at', name: 'Austria', countries: ['at'], bounds: pbBox(9.5, 46.3, 17.2, 49.1), features: ['platforms'], attribution: ['C'], feeds: [{ id: 'oebb' }, { id: 'wl' }] },
    ],
  });
  const rlist = regionsOfMeta(meta)!;
  checkEq([
    [regions().length, 1, 'default 1 region'], [regions()[0], SWITZERLAND, 'default SWITZERLAND'],
    [regionHas(regionsAt([7.44, 46.95])[0], 'formation'), true, 'CH formation'], [feedHas('', 'live'), true, 'default live'],
    [feedHas(undefined, 'occupancy'), true, 'default occupancy'], [feedHas('ch', 'fare'), true, 'ch fare'],
    [regionsAt([13.4, 52.5]).length, 0, 'Berlin uncovered'], [regionHas(null, 'live'), false, 'null region'],
    [rlist[0].validFrom, '2026-12-13', 'validFrom'], [rlist[0].feeds[0].live, true, 'CH live'], [rlist[1].feeds[0].live, true, 'DE live'],
    [rlist[2].feeds[0].live, false, 'AT live'], [regionsOfMeta(create(MetaSchema, {})), null, 'empty meta'],
    [regionsOfMeta(null), null, 'null meta'], [regionsOfMeta({ regions: [{ id: 'xx' }, { id: '', bounds: pbBox(1, 1, 2, 2) }, { id: 'yy', bounds: pbBox(2, 2, 1, 1) }] }), null, 'invalid regions'],
  ]);
  assert.deepStrictEqual(coverageBounds(), CH, 'default bounds CH');

  let told = 0;
  const off = onRegions(() => told++);
  setRegions(rlist); setRegions(regionsOfMeta(meta));
  const back = fromStored(JSON.parse(JSON.stringify(toStored(regions()))))!;
  checkFn(inCoverage, [[[13.4, 52.5], true], [[16.37, 48.2], true], [[7.44, 46.95], true], [[2.35, 48.85], false], [[12.5, 41.9], false]], 'inCoverage');
  checkFn((ll: [number, number]) => regionsAt(ll).map((r) => r.id), [[[13.4, 52.5], ['de']], [[16.37, 48.2], ['at']], [[7.44, 46.95], ['ch']], [[9.6, 47.5], ['ch', 'de', 'at']]], 'regionsAt');
  checkFn((f: string) => regionOfFeed(f)?.id, [['', 'ch'], ['delfi', 'de'], ['wl', 'at'], ['nope', undefined]], 'regionOfFeed');
  checkFnN(feedHas, [[['', 'formation'], true], [['delfi', 'formation'], false], [['delfi', 'live'], true], [['oebb', 'live'], false], [['nope', 'live'], false]], 'feedHas');
  checkFn((c: string | null) => regionOfCountry(c)?.id, [['li', 'ch'], ['de', 'de'], ['at', 'at'], ['fr', undefined], [null, undefined]], 'regionOfCountry');
  checkFn(fromStored, [[null, null], [[], null], [[{ id: 'ch' }], null], [[{ id: 'ch', bounds: [[1, 1], [0, 2]] }], null], ['x', null]], 'fromStored invalid');
  checkDeep([
    [rlist.map((r) => r.id), ['ch', 'de', 'at'], 'meta order'], [rlist[1].bounds, [[5.8, 47.2], [15.1, 55.1]], 'DE bounds'],
    [coverageBounds(), [[5.7, 45.6], [17.2, 55.1]], 'DACH bounds'], [creditLines(), ['A', 'OSM', 'B', 'C'], 'creditLines'],
    [regions().map((r) => r.fareNetworks), [[], ['mvv'], []], 'fareNetworks'], [SWITZERLAND.fareNetworks, [], 'SWITZERLAND fareNetworks'],
    [toStored(back), toStored(regions()), 'stored round-trip'], [back[1].fareNetworks, ['mvv'], 'restored fareNetworks'],
  ]);
  checkEq([[told, 1, 'no re-notify'], [regionOfCountry('at')?.name, 'Austria', 'AT name'], [regions()[1].features.has('a-new-one'), true, 'future feature kept'], [back[0].features.has('formation'), true, 'restored CH formation'], [back[1].features.has('formation'), false, 'restored DE formation']]);
  setRegions(null);
  checkEq([[told, 2, 'reset notifies'], [regions()[0], SWITZERLAND, 'reset SWITZERLAND'], [inCoverage([13.4, 52.5]), false, 'Berlin uncovered']]);
  off(); setRegions(rlist);
  assert.strictEqual(told, 2, 'unsubscribed not notified');
  setRegions(null);
}

// ---- stop-resolve.ts ----
{
  checkFn(nameWords, [
    ['Berlin Hbf', ['berlin', 'haupt', 'bahnhof']], ['S+U Berlin Hauptbahnhof', ['s', 'u', 'berlin', 'haupt', 'bahnhof']],
    ['Ostbf', ['ost', 'bahnhof']], ['Königstraße', ['konig', 'strasse']], ['Königstr.', ['konig', 'strasse']], ['Marienplatz', ['marienplatz']],
  ], 'nameWords');
  for (const [a, b, want] of [
    ['Berlin Hauptbahnhof', 'S+U Berlin Hauptbahnhof', true], ['Hauptbahnhof', 'Berlin, Hauptbahnhof', true], ['München Hbf', 'München Hauptbahnhof', true],
    ['Wien Hauptbahnhof', 'Wien Hbf', true], ['Bahnhof', 'Konstanz, Bahnhof', true], ['Basel Badischer Bahnhof', 'Basel Badischer Bf', true],
    ['Königstraße', 'Stuttgart, Königstr.', true], ['Hauptbahnhof (Tram)', 'Hauptbahnhof', true], ['ZOB', 'ZOB', true], ['München Ostbahnhof', 'München Ost Bf', true],
    ['Hauptbahnhof', 'Ostbahnhof', false], ['Berlin Hauptbahnhof', 'Berlin Ostbahnhof', false], ['Marienplatz', 'Karlsplatz', false],
    ['Konstanz', 'Kreuzlingen', false], ['', 'Bern', false], ['Rathaus', 'Rathausplatz', false], ['Rathaus', 'Rathausstraße', false],
    ['Bahnhof', 'Hauptbahnhof', false], ['Konstanz', 'Konstanz, Bahnhof', false], ['Berlin Hauptbahnhof', 'Berlin Hauptbahnhof (tief)', false],
  ] as const) {
    assert.strictEqual(sameName(a, b), want, `sameName("${a}", "${b}")`);
    assert.strictEqual(sameName(b, a), want, `sameName("${b}", "${a}")`);
  }
  const hbf = { name: ' Berlin Hauptbahnhof ', ll: [13.3695, 52.5251] as [number, number], cls: 'railway' }, q = stopSearch(hbf);
  const mLat = ((q.box[3] - q.box[1]) / 2) * 111_320, mLng = ((q.box[2] - q.box[0]) / 2) * 111_320 * Math.cos((52.5251 * Math.PI) / 180);
  const at = (de: number, dn: number): [number, number] => [hbf.ll[0] + de / (111_320 * Math.cos((52.5251 * Math.PI) / 180)), hbf.ll[1] + dn / 111_320];
  const S = (id: string, name: string, ll: [number, number], modes?: number[]) => ({ id, name, ll, ...(modes ? { modes } : {}) });
  const berlin = S('st:de:11000:900003201', 'S+U Berlin Hauptbahnhof', at(120, -60)), RAIL = 1, TRAM = 2, BUS = 3, METRO = 4, BOAT = 5, ON_DEMAND = 10;
  const konstanz = [
    S('st:de:08335:6554', 'Konstanz Bahnhof', [9.177333, 47.65874], [RAIL, BUS]), S('st:Parentch:1:sloid:1101535', 'Konstanz, Bahnhof', [9.1769913, 47.6593454], [BUS, ON_DEMAND]),
    S('st:de:08335:11812', 'Konstanz Bodanplatz', [9.173838, 47.658135], [BUS]), S('st:de:08335:11904', 'Konstanz Bürgerbüro', [9.172401, 47.662419], [BUS]),
    S('st:de:08335:11301', 'Konstanz Hafen', [9.178527, 47.660186], [BOAT]), S('st:de:08335:11882', 'Konstanz Bahnhof (Bus)', [9.176632, 47.658008], [BUS, ON_DEMAND]),
    S('st:Parentch:1:sloid:1101615', 'Konstanz, Schweizer Bahnhof', [9.1767937, 47.6585467], [BUS]),
  ];
  const sym = { name: 'Konstanz', ll: [9.17722, 47.65887] as [number, number], cls: 'railway', sub: 'station' };
  const twoKinds = [S('tram', 'Hauptbahnhof', at(10, 0), [TRAM, BUS]), S('rail', 'Berlin Hauptbahnhof', at(150, 0), [RAIL])];
  checkFn(stopModes, [[sym, [1, 8, 4, 6]], [{ ...sym, sub: 'tram_stop' }, [TRAM, METRO]], [{ ...sym, cls: 'bus', sub: 'bus_stop' }, [BUS, ON_DEMAND]], [{ name: 'x', ll: [0, 0] }, []], [{ ...sym, sub: '' }, []]], 'stopModes');
  checkFnN((a: string, b: string) => sameName(a, b, true), [
    [['Konstanz', 'Konstanz Bahnhof'], true], [['Lindau-Insel', 'Lindau Inselbahnhof'], true], [['Bahnhof', 'Hauptbahnhof'], false], [['Konstanz', 'Kreuzlingen Bahnhof'], false], [['Bahnhof', 'Konstanz, Bahnhof'], true],
  ], 'sameName(rail)');
  checkEq([
    [q.q, 'Berlin Hauptbahnhof', 'stopSearch trims'], [q.limit, 12, 'stopSearch limit'], [Math.abs(mLat - RESOLVE_M) < 1 && Math.abs(mLng - RESOLVE_M) < 1, true, 'box spans RESOLVE_M'],
    [pickStation(hbf, [S('st:de:11000:900003202', 'Berlin, Invalidenpark', at(30, 20)), berlin])?.id, berlin.id, 'matching name'],
    [pickStation(hbf, [S('a', 'Berlin Hauptbahnhof (tief)', at(200, 0)), S('b', 'Berlin Hauptbahnhof', at(90, 0))])?.id, 'b', 'nearer exact'],
    [pickStation(hbf, [S('a', 'Berlin Hauptbahnhof', at(RESOLVE_M + 30, 0))]), null, 'beyond RESOLVE_M'],
    [pickStation({ name: 'ZOB', ll: hbf.ll }, [S('a', 'Busbahnhof', at(20, 10)), S('b', 'Hauptbahnhof', at(60, 0))])?.id, 'a', 'same-spot fallback'],
    [pickStation({ name: 'ZOB', ll: hbf.ll }, [S('a', 'Busbahnhof', at(90, 10))]), null, 'no unnamed fallback at 90 m'],
    [pickStation(hbf, []), null, 'empty candidates'],
    [pickStation({ name: 'Konstanz', ll: [9.1773, 47.6588] }, [S('bus', 'Konstanz, Bahnhof', [9.17699, 47.65935]), S('rail', 'Konstanz', [9.17731, 47.65875])])?.id, 'rail', 'Konstanz rail'],
    [pickStation(sym, konstanz)?.id, 'st:de:08335:6554', 'Konstanz railway symbol'],
    [pickStation({ name: 'Bahnhof', ll: [9.17699, 47.65935], cls: 'bus', sub: 'bus_stop' }, konstanz)?.id, 'st:Parentch:1:sloid:1101535', 'Konstanz bus symbol'],
    [pickStation({ name: 'Hafen', ll: [9.1786, 47.6602] }, konstanz)?.id, 'st:de:08335:11301', 'Konstanz Hafen'],
    [pickStation({ ...hbf, name: 'Hauptbahnhof', sub: 'halt' }, twoKinds)?.id, 'rail', 'halt prefers rail'],
    [pickStation({ ...hbf, name: 'Hauptbahnhof', sub: 'tram_stop' }, twoKinds)?.id, 'tram', 'tram symbol'],
    [pickStation({ ...hbf, name: 'Hauptbahnhof', sub: 'halt' }, [S('bus', 'Hauptbahnhof', at(120, 0), [BUS])])?.id, 'bus', 'other-mode exact fallback'],
    [pickStation({ ...hbf, name: 'Hauptbahnhof', sub: 'tram_stop' }, [S('rail', 'Wien Hauptbahnhof', at(120, 0), [RAIL])])?.id, 'rail', 'other-mode city prefix'],
    [pickStation({ ...hbf, name: 'Hauptbahnhof', sub: 'halt' }, [S('bus', 'Berlin Hauptbahnhof Nord', at(120, 0), [BUS])]), null, 'reject extra word'],
    [pickStation(sym, [konstanz[4]]), null, 'Hafen != railway'],
    [pickStation({ ...hbf, name: 'Hauptbahnhof', sub: 'halt' }, [S('a', 'Berlin Hauptbahnhof', at(90, 0))])?.id, 'a', 'no-modes candidate matches'],
  ]);
  assert.deepStrictEqual(q.near, hbf.ll, 'stopSearch near');
}

// ---- shown-line.ts ----
{
  type Row = [number, string, string, string, string, string?];
  const checkRows = (rows: Row[], noOverride = false) => {
    for (const [mode, category, name, wantLabel, wantKind, tripNum] of rows) {
      const parts = lineParts({ mode, category, name });
      const label = lineLabel(tripNum == null ? parts : { ...parts, number: parts.number || (mode === 2 || mode === 3 ? '' : tripNum) });
      assert.strictEqual(label, wantLabel, `label ${name}/${category}${tripNum != null ? ` (${tripNum})` : ''}`);
      assert.strictEqual(categoryMode(parts.category), wantKind, `kind ${name}/${category}`);
      if (noOverride) assert.ok(!parts.label, `Swiss ${name}/${category} has no override label`);
    }
  };
  checkRows([[1, 'IC', 'IC8', 'IC 8', 'train'], [1, 'IR', 'IR15', 'IR 15', 'train'], [1, 'S', 'S7', 'S7', 'train'], [1, 'RE', 'RE24', 'RE 24', 'train'], [1, 'EC', 'EC', 'EC', 'train'], [1, 'R', 'R', 'R', 'train'], [1, 'SN', 'SN1', 'SN1', 'train'], [2, 'T', '9', '9', 'tram'], [3, 'B', '31', '31', 'bus'], [3, 'B', 'N8', 'N8', 'bus'], [3, 'B', '000063', '63', 'bus'], [4, 'M', 'M2', 'M 2', 'tram'], [5, 'BAT', 'BAT', 'BAT', 'boat'], [1, 'PE', 'PE', 'PE', 'train']], true);
  checkRows([
    [1, 'ICE', '12', 'ICE 12', 'train'], [1, 'RE', 'RE1', 'RE 1', 'train'], [1, 'RB', 'RB14', 'RB 14', 'train'], [1, 'S', 'S5', 'S5', 'train'], [1, 'MEX', 'MEX16', 'MEX 16', 'train'], [1, 'CJX', 'CJX9', 'CJX 9', 'train'], [1, 'REX', 'REX1', 'REX 1', 'train'], [1, 'IC', '91N', 'IC 91N', 'train'],
    [1, 'WB', 'WB1-W', 'WB 1-W', 'train'], [1, 'RE', 'RE14a', 'RE 14a', 'train'], [1, 'R', '7', 'R 7', 'train'], [1, 'FLX', 'FLX10', 'FLX 10', 'train'], [1, 'FEX', 'FEX', 'FEX', 'train'], [1, 'THA', 'THA', 'THA', 'train'], [1, 'SLB', 'SLB', 'SLB', 'train'], [1, 'DRF', 'DRF', 'DRF', 'train'],
    [2, 'M', 'M5', 'M5', 'tram'], [2, 'T', '18', '18', 'tram'], [2, 'O', 'O', 'O', 'tram'], [2, 'STB', 'STB', 'STB', 'tram'], [3, 'M', 'M41', 'M41', 'bus'], [3, 'N', 'N60', 'N60', 'bus'], [3, 'K', 'K', 'K', 'bus'], [3, 'F', 'F', 'F', 'bus'],
    [3, 'B', '69A', '69A', 'bus'], [3, 'B', '147', '147', 'bus'], [3, 'B', 'Lufthansa Express Bus', 'Lufthansa Express Bus', 'bus'], [3, 'EV', 'EV3', 'EV3', 'bus'], [4, 'U', 'U5', 'U5', 'tram'], [5, 'KAT', 'KAT', 'KAT', 'boat'],
    [1, 'IC', 'IC', 'IC 747', 'train', 'IC 747'], [1, 'NJ', 'NJ', 'NJ 420', 'train', 'NJ 420'], [1, 'NJ', 'NJ', 'NJ 403', 'train', '000403'], [1, 'EC', 'EC', 'EC 96', 'train', '96'], [1, 'RJX', 'RJX', 'RJX 764', 'train', 'RJX 764'], [1, 'ICE', '12', 'ICE 12', 'train', '000273'],
    [1, 'S', 'S80', 'S80', 'train', 'S 25064'], [1, 'IR', 'IR75', 'IR 75', 'train', '2138'], [1, 'SLB', 'SLB', 'SLB', 'train', 'SLB 67'], [3, 'K', 'K', 'K', 'bus', ''], [2, 'M', 'M8', 'M8', 'tram', ''],
  ]);
  checkFn(lineLabel, [
    [lineParts(undefined), ''], [{ category: 'IC', number: 'IC' }, 'IC'], [{ category: 'ic', number: 'IC 5' }, 'IC 5'], [{ category: 'R', number: 'RE5' }, 'R RE5'],
    [{ category: 'S', number: 'SEV' }, 'SSEV'], [{ category: 'B', number: '?' }, 'B'], [{ category: '', number: '12' }, '12'], [{}, ''], [{ category: 'R', number: 'FEX', label: 'FEX' }, 'FEX'],
  ], 'lineLabel');
  checkEq([
    [JSON.stringify(lineParts({ mode: 1, category: 'IC', name: 'IC1' })), '{"category":"IC","number":"1"}', 'IC1 key order'],
    [JSON.stringify(lineParts({ mode: 3, category: 'B', name: '31' })), '{"category":"B","number":"31"}', 'Bus 31 key order'],
    [JSON.stringify(lineParts(null)), '{"category":"","number":""}', 'null line key order'],
  ]);
}

// ---- holidays.ts & opening-hours.ts ----
{
  const day = (iso: string) => new Date(iso + 'T00:00:00Z'), dn = (iso: string) => dayNumber(day(iso));
  const sp = (a: string, b = a, part = false) => ({ fromDay: dn(a), toDay: dn(b), part });
  const cells = new Array(48).fill(0), runs: number[] = [];
  for (const [x, y, s] of [[8, 47, 1], [8, 46, 2], [11, 48, 3], [13, 51, 4], [12, 50, 5]]) cells[(y - 46) * 8 + (x - 7)] = s;
  for (const c of cells) runs.length && runs[runs.length - 2] === c ? runs[runs.length - 1]++ : runs.push(c, 1);
  const wire = {
    firstDay: dn('2026-01-01'), lastDay: dn('2027-12-31'),
    areas: [
      { code: 'CH-ZH', name: 'Zürich', public: [sp('2026-05-01'), sp('2026-08-01')], school: [sp('2026-07-11', '2026-08-15')] },
      { code: 'CH-TI', name: 'Ticino', public: [sp('2026-06-29'), sp('2026-08-01')], school: [] },
      { code: 'DE-BY', name: 'Bayern', public: [sp('2026-06-04'), sp('2026-08-15', '2026-08-15', true)], school: [sp('2026-08-03', '2026-09-14')] },
      { code: 'DE-SN', name: 'Sachsen', public: [sp('2026-06-04', '2026-06-04', true), sp('2026-10-31')], school: [sp('2026-07-04', '2026-08-14', true)] },
    ],
    grid: { west: 7, south: 46, step: 1, cols: 8, rows: 6, runs, sets: [[], [0], [1], [2], [3], [2, 3]].map((areas) => ({ areas })) },
  };
  useHolidays(null);
  const hol = readHolidays(wire)!;
  checkEq([
    [holidayAreasAt([8.54, 47.38]), null, 'unloaded areas null'], [holidayKind(day('2026-11-25'), null), 'some', 'unloaded uncertain'],
    [openState('Mo-Fr 08:00-18:00; PH off', new Date('2026-11-25T10:00:00Z'), [8.54, 47.38]), null, 'PH uncertain before load'],
    [openState('Mo-Fr 08:00-18:00', new Date('2026-11-25T10:00:00Z'), [8.54, 47.38])?.open, true, 'non-PH works before load'],
    [hol.cells.length, 48, '48 cells'], [hol.cells[9], 1, 'ZH cell set 1'],
    [readHolidays({ ...wire, grid: { ...wire.grid, runs: [0, 47] } }), null, 'short runs'],
    [readHolidays({ ...wire, grid: { ...wire.grid, sets: [{ areas: [] }, { areas: [9] }] } }), null, 'bad area index'],
    [readHolidays({ ...wire, grid: undefined }), null, 'missing grid'],
  ]);
  useHolidays(hol);
  const ZH: LngLat = [8.54, 47.38], TI: LngLat = [8.95, 46], BY: LngLat = [11.575, 48.137], SN: LngLat = [13.737, 51.05], BD: LngLat = [12.5, 50.5];
  checkFn(holidayAreasAt, [[ZH, [0]], [TI, [1]], [BY, [2]], [BD, [2, 3]], [[10.5, 49.5], [0, 1, 2, 3]], [[20, 60], [0, 1, 2, 3]], [undefined, [0, 1, 2, 3]]], 'holidayAreasAt');
  const hk = (iso: string, ll?: LngLat, sch = false) => holidayKind(day(iso), holidayAreasAt(ll), sch);
  checkFnN(hk, [
    [['2026-10-31', SN], 'all'], [['2026-10-31', BY], ''], [['2026-10-31', BD], 'some'], [['2026-06-04', BY], 'all'], [['2026-06-04', SN], 'some'],
    [['2026-08-15', BY], 'some'], [['2026-08-01', ZH], 'all'], [['2026-08-01'], 'some'], [['2026-05-01', ZH], 'all'], [['2026-05-01', TI], ''],
    [['2026-11-25', ZH], ''], [['2028-01-03', ZH], 'some'], [['2026-08-10', BY, true], 'all'], [['2026-08-10', SN, true], 'some'], [['2026-09-20', BY, true], ''],
  ], 'holidayKind');
  const oh = 'Mo-Sa 08:00-20:00; PH off', refD = new Date('2026-10-31T10:00:00Z'), labD = new Date('2026-05-01T10:00:00Z');
  checkFnN((d: Date, ll?: LngLat) => openState(oh, d, ll)?.open ?? null, [
    [[refD, SN], false], [[refD, BY], true], [[refD, BD], null], [[labD, ZH], false], [[labD, TI], true], [[labD, undefined], null],
  ], 'openState');
}

// ---- de-variants.ts ----
{
  const ss = new Set<string>(), holes = (s: string) => (s.match(/\{\d+\}/g) || []).sort().join();
  for (const text of Object.values(deJson)) {
    assert.strictEqual(germanFor(text, 'de-CH'), text, `de-CH preserves "${text}"`);
    for (const v of ['de-DE', 'de-AT'] as const) assert.strictEqual(holes(germanFor(text, v)), holes(text), `${v} placeholders`);
    for (const w of text.match(/\p{L}*ss\p{L}*/gu) || []) ss.add(w);
  }
  assert.deepStrictEqual([...ss].filter((w) => germanFor(w, 'de-DE').includes('ß')).sort(), ['aussen', 'ausserhalb', 'draussen', 'ermässigte', 'Ermässigte', 'Ferienschliessungen', 'Fuss', 'Fussweg', 'Fusswege', 'Fusswegkarte', 'Fusswegs', 'gleichmässig', 'Gruppengrösse', 'heisst', 'planmässig', 'schliessen', 'Schliessen', 'Schliessfächer', 'Schliesst', 'Schliessungen', 'Strasse', 'Strassenniveau', 'Strassenseite'].sort(), 'exact de.json ss->ß set');
  for (const keep of ['Klasse', 'geschlossen', 'dass', 'Anschluss', 'lassen', 'Adresse', 'Kompass', 'passieren', 'Fluss', 'muss', 'wissen', 'Schlüssel', 'unzuverlässig', 'verpasst', 'Essen', 'Hindernisse']) assert.strictEqual(germanFor(keep, 'de-DE'), keep, `short-vowel ss kept: ${keep}`);
  checkFnN(germanFor, [
    [['Grosse Strasse, grösser, Grüsse, bloss, Spass, gemäss, Massnahme', 'de-AT'], 'Große Straße, größer, Grüße, bloß, Spaß, gemäß, Maßnahme'],
    [['Stosszeit, stossen, Anstoss', 'de-DE'], 'Stoßzeit, stoßen, Anstoß'], [['Stosszeit, stossen', 'de-AT'], 'Stoßzeit, stoßen'],
    [['Spital', 'de-DE'], 'Krankenhaus'], [['Spital', 'de-AT'], 'Krankenhaus'], [[deJson.Ticket, 'de-DE'], 'Ticket'], [[deJson['Get ticket'], 'de-DE'], 'Ticket kaufen'],
    [['Velo', 'de-DE'], 'Fahrrad'], [['Velo', 'de-AT'], 'Rad'], [['Perronkanten in schematischer Breite', 'de-DE'], 'Bahnsteigkanten in schematischer Breite'],
    [['Trottoir', 'de-AT'], 'Gehsteig'], [['Trottoir', 'de-DE'], 'Gehweg'], [['Umsteigen auf Kante A', 'de-DE'], 'Umsteigen auf Steig A'],
    [['Gleis oder Kante unbekannt.', 'de-AT'], 'Gleis oder Steig unbekannt.'], [['Halbtax', 'de-DE'], 'Halbtax'],
    [['Migrationsämter zuoberst in der Suche', 'de-DE'], 'Migrationsämter ganz oben in der Suche'], [['Rollstuhlgängig, rollstuhlgängigen', 'de-AT'], 'Rollstuhlgerecht, rollstuhlgerechten'],
    [['Rückgängig', 'de-AT'], 'Rückgängig'], [['Die Kante-Engine antwortet nicht', 'de-DE'], 'Die Kante-Engine antwortet nicht'],
    [['Die Wände sind aus den Kanten der Ebenen gezeichnet', 'de-DE'], 'Die Wände sind aus den Kanten der Ebenen gezeichnet'],
  ], 'germanFor');
  checkFnN(stopWord, [
    [['Platform {1}', 'de'], 'Gleis {1}'], [['Platform {1}', 'at'], 'Bahnsteig {1}'], [['Platform {1}', 'ch'], 'Gleis {1}'], [['Pl.', 'at'], 'Bstg.'],
    [['Bay', 'ch'], 'Kante'], [['Bay', 'de'], 'Steig'], [['Platform', null], undefined], [['Platform', 'it'], undefined], [['Leave now', 'de'], undefined],
  ], 'stopWord');
  for (const k of ['Platform', 'Pl.', 'Bay', 'Pier', 'Platform {1}']) assert.strictEqual(stopWord(k, 'ch'), deJson[k], `Swiss stopWord ${k}`);
  checkFn(germanOfTag, [['de-DE', 'de-DE'], ['de-AT', 'de-AT'], ['de-CH', 'de-CH'], ['de-LI', 'de-CH'], ['de', 'de-CH'], ['de-LU', 'de-DE'], ['fr-CH', null]], 'germanOfTag');
  const gfix = (t: string, v: 'de-CH' | 'de-DE' | 'de-AT') => GOOGLE_FIXES[v].reduce((s, [re, to]) => s.replace(re, to), t);
  checkFnN(gfix, [[['Die Straße zur Bucht', 'de-CH'], 'Die Strasse zur Kante'], [['Die Straße zur Bucht', 'de-DE'], 'Die Straße zur Steig'], [['Fahrkarte', 'de-AT'], 'Fahrkarte']], 'GOOGLE_FIXES');
  checkFnN(stopWordsIn, [
    [['Der IC 8 fährt jetzt ab Gleis {2}.', 'de-DE', 'at'], 'Der IC 8 fährt jetzt ab Bahnsteig {2}.'], [['Zu Kante {1} gehen', 'de-CH', 'de'], 'Zu Steig {1} gehen'],
    [['Zu Steig {1} gehen', 'de-AT', 'ch'], 'Zu Kante {1} gehen'], [['Ab Gleis {1}', 'de-CH', 'li'], 'Ab Gleis {1}'],
    [['Gleisbau {1}, Gleis 3', 'de-DE', 'at'], 'Gleisbau {1}, Gleis 3'], [['Ab Gleis {1}', 'de-DE', null], 'Ab Gleis {1}'],
  ], 'stopWordsIn');
}

console.log('dach core: ok');
