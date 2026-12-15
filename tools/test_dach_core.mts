// Tests for DACH core modules: regions, stop-resolve, shown-line, holidays/opening-hours, and de-variants.
// `--dump de-DE` or `--dump de-AT` prints every string of de.json changed by that German variant.
//
//   node tools/test_dach_core.mts [--dump de-DE|de-AT]
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { create } from '@bufbuild/protobuf';
import { MetaSchema } from '../src/gen/kante/v1/engine_pb.js';
import {
  SWITZERLAND,
  coverageBounds,
  creditLines,
  feedHas,
  fromStored,
  inCoverage,
  onRegions,
  regionHas,
  regionOfCountry,
  regionOfFeed,
  regions,
  regionsAt,
  regionsOfMeta,
  setRegions,
  toStored,
} from '../src/regions.ts';
import { RESOLVE_M, nameWords, pickStation, sameName, stopModes, stopSearch } from '../src/stop-resolve.ts';
import { lineLabel, lineParts } from '../src/shown-line.ts';
import { categoryMode } from '../src/line-colors.ts';
import { dayNumber, holidayAreasAt, holidayKind, readHolidays, useHolidays } from '../src/holidays.ts';
import { openState } from '../src/opening-hours.ts';
import { GOOGLE_FIXES, germanFor, germanOfTag, stopWord, stopWordsIn } from '../src/i18n/de-variants.ts';

const deJson = JSON.parse(
  fs.readFileSync(new URL('../src/i18n/de.json', import.meta.url), 'utf8'),
) as Record<string, string>;

const dumpArg = process.argv.indexOf('--dump');
if (dumpArg > 0) {
  const variant = process.argv[dumpArg + 1] as 'de-DE' | 'de-AT';
  for (const text of Object.values(deJson)) {
    const out = germanFor(text, variant);
    if (out !== text) console.log(`${text}\n  → ${out}`);
  }
  process.exit(0);
}

// ---- regions.ts ----
{
  const CH: [[number, number], [number, number]] = [[5.7, 45.6], [10.7, 48]];
  const inCh = ([x, y]: [number, number]) => x >= CH[0][0] && x <= CH[1][0] && y >= CH[0][1] && y <= CH[1][1];
  assert.strictEqual(regions().length, 1, 'default has 1 region');
  assert.strictEqual(regions()[0], SWITZERLAND, 'default region is SWITZERLAND');
  assert.deepStrictEqual(coverageBounds(), CH, 'default coverage bounds match CH');
  const testPoints: [number, number][] = [
    [7.4474, 46.948],
    [5.7, 45.6],
    [10.7, 48],
    [5.69, 46],
    [10.71, 47],
    [8, 48.01],
    [8, 45.59],
    [13.4, 52.5],
    [16.37, 48.2],
    [9.52, 47.14],
  ];
  for (const p of testPoints) {
    assert.strictEqual(inCoverage(p), inCh(p), `default inCoverage(${p.join(',')})`);
  }
  assert.strictEqual(regionHas(regionsAt([7.44, 46.95])[0], 'formation'), true, 'default CH region has formation');
  assert.strictEqual(feedHas('', 'live'), true, 'default feed has live');
  assert.strictEqual(feedHas(undefined, 'occupancy'), true, 'undefined feed falls back to default region');
  assert.strictEqual(feedHas('ch', 'fare'), true, 'ch feed has fare in default');
  assert.strictEqual(regionsAt([13.4, 52.5]).length, 0, 'Berlin uncovered by default');
  assert.strictEqual(regionHas(null, 'live'), false, 'null region has no features');

  const cc = (lat: number, lon: number) => ({ latE7: Math.round(lat * 1e7), lonE7: Math.round(lon * 1e7) });
  const bx = (w: number, s: number, e: number, n: number) => ({ southWest: cc(s, w), northEast: cc(n, e) });
  const meta = create(MetaSchema, {
    regions: [
      {
        id: 'ch',
        name: 'Switzerland and Liechtenstein',
        countries: ['ch', 'li'],
        bounds: bx(5.7, 45.6, 10.7, 48),
        validFrom: '2026-12-13',
        validTo: '2027-12-11',
        features: ['live', 'platforms', 'formation', 'occupancy', 'walk'],
        attribution: ['A', 'OSM'],
        feeds: [{ id: 'ch', name: 'opentransportdata.swiss', version: '20261210', realtime: { enabled: true } }],
      },
      {
        id: 'de',
        name: 'Germany',
        countries: ['de'],
        bounds: bx(5.8, 47.2, 15.1, 55.1),
        features: ['live', 'platforms', 'walk', 'fare', 'a-new-one'],
        fareNetworks: ['mvv'],
        attribution: ['B', 'OSM'],
        feeds: [{ id: 'delfi', realtime: {} }],
      },
      {
        id: 'at',
        name: 'Austria',
        countries: ['at'],
        bounds: bx(9.5, 46.3, 17.2, 49.1),
        features: ['platforms'],
        attribution: ['C'],
        feeds: [{ id: 'oebb' }, { id: 'wl' }],
      },
    ],
  });

  const rlist = regionsOfMeta(meta)!;
  assert.deepStrictEqual(rlist.map((r) => r.id), ['ch', 'de', 'at'], 'regions parsed in meta order');
  assert.deepStrictEqual(rlist[1].bounds, [[5.8, 47.2], [15.1, 55.1]], 'DE bounds decoded');
  assert.strictEqual(rlist[0].validFrom, '2026-12-13', 'CH validFrom preserved');
  assert.strictEqual(rlist[0].feeds[0].live, true, 'CH feed realtime enabled');
  assert.strictEqual(rlist[1].feeds[0].live, true, 'DE feed with realtime object counts as live');
  assert.strictEqual(rlist[2].feeds[0].live, false, 'AT feed without realtime is not live');
  assert.strictEqual(regionsOfMeta(create(MetaSchema, {})), null, 'empty meta returns null');
  assert.strictEqual(regionsOfMeta(null), null, 'null meta returns null');
  assert.strictEqual(
    regionsOfMeta({ regions: [{ id: 'xx' }, { id: '', bounds: bx(1, 1, 2, 2) }, { id: 'yy', bounds: bx(2, 2, 1, 1) }] }),
    null,
    'invalid regions are ignored',
  );

  let told = 0;
  const off = onRegions(() => told++);
  setRegions(rlist);
  setRegions(regionsOfMeta(meta));
  assert.strictEqual(told, 1, 'identical region update does not re-notify listeners');
  assert.strictEqual(regions().length, 3, 'three active regions');
  assert.deepStrictEqual(coverageBounds(), [[5.7, 45.6], [17.2, 55.1]], 'combined DACH coverage bounds');
  assert.strictEqual(inCoverage([13.4, 52.5]), true, 'Berlin covered');
  assert.strictEqual(inCoverage([16.37, 48.2]), true, 'Wien covered');
  assert.strictEqual(inCoverage([7.44, 46.95]), true, 'Bern covered');
  assert.strictEqual(inCoverage([2.35, 48.85]), false, 'Paris uncovered');
  assert.strictEqual(inCoverage([12.5, 41.9]), false, 'Rome uncovered');

  assert.strictEqual(regionsAt([13.4, 52.5])[0]?.id, 'de', 'Berlin maps to DE');
  assert.strictEqual(regionsAt([16.37, 48.2])[0]?.id, 'at', 'Wien maps to AT');
  assert.strictEqual(regionsAt([7.44, 46.95])[0]?.id, 'ch', 'Bern maps to CH');
  assert.deepStrictEqual(regionsAt([9.6, 47.5]).map((r) => r.id), ['ch', 'de', 'at'], 'border overlap lists CH first');

  assert.strictEqual(regionOfFeed('')?.id, 'ch', 'empty feed maps to first region');
  assert.strictEqual(regionOfFeed('delfi')?.id, 'de', 'delfi maps to DE');
  assert.strictEqual(regionOfFeed('wl')?.id, 'at', 'wl maps to AT');
  assert.strictEqual(regionOfFeed('nope'), null, 'unknown feed returns null');
  assert.strictEqual(feedHas('', 'formation'), true, 'CH feed has formation');
  assert.strictEqual(feedHas('delfi', 'formation'), false, 'delfi lacks formation');
  assert.strictEqual(feedHas('delfi', 'live'), true, 'delfi has live');
  assert.strictEqual(feedHas('oebb', 'live'), false, 'oebb lacks live');
  assert.strictEqual(feedHas('nope', 'live'), false, 'unknown feed has no features');

  assert.strictEqual(regionOfCountry('li')?.id, 'ch', 'LI maps to CH');
  assert.strictEqual(regionOfCountry('de')?.id, 'de', 'DE maps to DE');
  assert.strictEqual(regionOfCountry('fr'), null, 'FR returns null');
  assert.strictEqual(regionOfCountry(null), null, 'null country returns null');
  assert.strictEqual(regionOfCountry('at')?.name, 'Austria', 'AT region name');
  assert.deepStrictEqual(creditLines(), ['A', 'OSM', 'B', 'C'], 'credit lines deduplicated in order');
  assert.strictEqual(regions()[1].features.has('a-new-one'), true, 'unknown future feature preserved');
  assert.deepStrictEqual(regions()[1].fareNetworks, ['mvv'], 'DE fareNetworks preserved');
  assert.strictEqual(regions()[0].fareNetworks.length, 0, 'CH fareNetworks empty');
  assert.strictEqual(regions()[2].fareNetworks.length, 0, 'AT fareNetworks empty');
  assert.strictEqual(SWITZERLAND.fareNetworks.length, 0, 'SWITZERLAND default fareNetworks empty');

  const back = fromStored(JSON.parse(JSON.stringify(toStored(regions()))))!;
  assert.deepStrictEqual(toStored(back), toStored(regions()), 'stored regions round-trip');
  assert.strictEqual(back[0].features.has('formation'), true, 'restored CH keeps formation feature');
  assert.strictEqual(back[1].features.has('formation'), false, 'restored DE lacks formation feature');
  assert.deepStrictEqual(back[1].fareNetworks, ['mvv'], 'restored DE keeps fareNetworks');

  for (const bad of [null, [], [{ id: 'ch' }], [{ id: 'ch', bounds: [[1, 1], [0, 2]] }], 'x']) {
    assert.strictEqual(fromStored(bad), null, `invalid stored regions rejected: ${JSON.stringify(bad)}`);
  }
  setRegions(null);
  assert.strictEqual(told, 2, 'reset to null notifies listener');
  assert.strictEqual(regions()[0], SWITZERLAND, 'reset restores SWITZERLAND');
  assert.strictEqual(inCoverage([13.4, 52.5]), false, 'Berlin uncovered after reset');
  off();
  setRegions(rlist);
  assert.strictEqual(told, 2, 'unsubscribed listener not notified');
  setRegions(null);
}

// ---- stop-resolve.ts ----
{
  assert.deepStrictEqual(nameWords('Berlin Hbf'), ['berlin', 'haupt', 'bahnhof'], 'expands Hbf');
  assert.deepStrictEqual(nameWords('S+U Berlin Hauptbahnhof'), ['s', 'u', 'berlin', 'haupt', 'bahnhof'], 'splits S+U');
  assert.deepStrictEqual(nameWords('Ostbf'), ['ost', 'bahnhof'], 'expands -bf suffix');
  assert.deepStrictEqual(nameWords('Königstraße'), ['konig', 'strasse'], 'folds umlaut and ß');
  assert.deepStrictEqual(nameWords('Königstr.'), ['konig', 'strasse'], 'expands -str.');
  assert.deepStrictEqual(nameWords('Marienplatz'), ['marienplatz'], 'keeps plain name');

  const samePairs: readonly [string, string][] = [
    ['Berlin Hauptbahnhof', 'S+U Berlin Hauptbahnhof'],
    ['Hauptbahnhof', 'Berlin, Hauptbahnhof'],
    ['München Hbf', 'München Hauptbahnhof'],
    ['Wien Hauptbahnhof', 'Wien Hbf'],
    ['Bahnhof', 'Konstanz, Bahnhof'],
    ['Basel Badischer Bahnhof', 'Basel Badischer Bf'],
    ['Königstraße', 'Stuttgart, Königstr.'],
    ['Hauptbahnhof (Tram)', 'Hauptbahnhof'],
    ['ZOB', 'ZOB'],
    ['München Ostbahnhof', 'München Ost Bf'],
  ];
  for (const [a, b] of samePairs) {
    assert.strictEqual(sameName(a, b), true, `sameName("${a}", "${b}")`);
    assert.strictEqual(sameName(b, a), true, `sameName("${b}", "${a}")`);
  }

  const diffPairs: readonly [string, string][] = [
    ['Hauptbahnhof', 'Ostbahnhof'],
    ['Berlin Hauptbahnhof', 'Berlin Ostbahnhof'],
    ['Marienplatz', 'Karlsplatz'],
    ['Konstanz', 'Kreuzlingen'],
    ['', 'Bern'],
    ['Rathaus', 'Rathausplatz'],
    ['Rathaus', 'Rathausstraße'],
    ['Bahnhof', 'Hauptbahnhof'],
    ['Konstanz', 'Konstanz, Bahnhof'],
    ['Berlin Hauptbahnhof', 'Berlin Hauptbahnhof (tief)'],
  ];
  for (const [a, b] of diffPairs) {
    assert.strictEqual(sameName(a, b), false, `!sameName("${a}", "${b}")`);
    assert.strictEqual(sameName(b, a), false, `!sameName("${b}", "${a}")`);
  }

  const hbf = { name: ' Berlin Hauptbahnhof ', ll: [13.3695, 52.5251] as [number, number], cls: 'railway' };
  const q = stopSearch(hbf);
  assert.strictEqual(q.q, 'Berlin Hauptbahnhof', 'stopSearch trims query');
  assert.deepStrictEqual(q.near, hbf.ll, 'stopSearch passes exact near coordinate');
  assert.strictEqual(q.limit, 12, 'stopSearch limit is 12');
  const mLat = ((q.box[3] - q.box[1]) / 2) * 111_320;
  const mLng = ((q.box[2] - q.box[0]) / 2) * 111_320 * Math.cos((52.5251 * Math.PI) / 180);
  assert.ok(Math.abs(mLat - RESOLVE_M) < 1 && Math.abs(mLng - RESOLVE_M) < 1, 'stopSearch box spans RESOLVE_M north and east');

  const at = (de: number, dn: number): [number, number] => [
    hbf.ll[0] + de / (111_320 * Math.cos((52.5251 * Math.PI) / 180)),
    hbf.ll[1] + dn / 111_320,
  ];
  const S = (id: string, name: string, ll: [number, number], modes?: number[]) => ({
    id,
    name,
    ll,
    ...(modes ? { modes } : {}),
  });
  const berlin = S('st:de:11000:900003201', 'S+U Berlin Hauptbahnhof', at(120, -60));
  assert.strictEqual(
    pickStation(hbf, [S('st:de:11000:900003202', 'Berlin, Invalidenpark', at(30, 20)), berlin])?.id,
    berlin.id,
    'prefers matching name over nearer unrelated stop',
  );
  assert.strictEqual(
    pickStation(hbf, [S('a', 'Berlin Hauptbahnhof (tief)', at(200, 0)), S('b', 'Berlin Hauptbahnhof', at(90, 0))])?.id,
    'b',
    'prefers nearer exact match',
  );
  assert.strictEqual(
    pickStation(hbf, [S('a', 'Berlin Hauptbahnhof', at(RESOLVE_M + 30, 0))]),
    null,
    'rejects match beyond RESOLVE_M',
  );
  assert.strictEqual(
    pickStation({ name: 'ZOB', ll: hbf.ll }, [S('a', 'Busbahnhof', at(20, 10)), S('b', 'Hauptbahnhof', at(60, 0))])?.id,
    'a',
    'falls back to stop right on spot when name differs',
  );
  assert.strictEqual(
    pickStation({ name: 'ZOB', ll: hbf.ll }, [S('a', 'Busbahnhof', at(90, 10))]),
    null,
    'does not pick unnamed fallback 90 m away',
  );
  assert.strictEqual(pickStation(hbf, []), null, 'empty candidates returns null');
  assert.strictEqual(
    pickStation(
      { name: 'Konstanz', ll: [9.1773, 47.6588] },
      [S('bus', 'Konstanz, Bahnhof', [9.17699, 47.65935]), S('rail', 'Konstanz', [9.17731, 47.65875])],
    )?.id,
    'rail',
    'Konstanz picks rail station over bus stop',
  );

  const RAIL = 1;
  const TRAM = 2;
  const BUS = 3;
  const METRO = 4;
  const BOAT = 5;
  const ON_DEMAND = 10;
  const konstanz = [
    S('st:de:08335:6554', 'Konstanz Bahnhof', [9.177333, 47.65874], [RAIL, BUS]),
    S('st:Parentch:1:sloid:1101535', 'Konstanz, Bahnhof', [9.1769913, 47.6593454], [BUS, ON_DEMAND]),
    S('st:de:08335:11812', 'Konstanz Bodanplatz', [9.173838, 47.658135], [BUS]),
    S('st:de:08335:11904', 'Konstanz Bürgerbüro', [9.172401, 47.662419], [BUS]),
    S('st:de:08335:11301', 'Konstanz Hafen', [9.178527, 47.660186], [BOAT]),
    S('st:de:08335:11882', 'Konstanz Bahnhof (Bus)', [9.176632, 47.658008], [BUS, ON_DEMAND]),
    S('st:Parentch:1:sloid:1101615', 'Konstanz, Schweizer Bahnhof', [9.1767937, 47.6585467], [BUS]),
  ];
  const sym = { name: 'Konstanz', ll: [9.17722, 47.65887] as [number, number], cls: 'railway', sub: 'station' };
  assert.deepStrictEqual(stopModes(sym), [1, 8, 4, 6], 'railway station modes');
  assert.deepStrictEqual(stopModes({ ...sym, sub: 'tram_stop' }), [TRAM, METRO], 'tram_stop modes');
  assert.deepStrictEqual(stopModes({ ...sym, cls: 'bus', sub: 'bus_stop' }), [BUS, ON_DEMAND], 'bus_stop modes');
  assert.deepStrictEqual(stopModes({ name: 'x', ll: [0, 0] }), [], 'symbol without subclass has no modes');
  assert.deepStrictEqual(stopModes({ ...sym, sub: '' }), [], 'empty subclass has no modes');

  assert.strictEqual(pickStation(sym, konstanz)?.id, 'st:de:08335:6554', 'Konstanz railway symbol picks Konstanz Bahnhof');
  assert.strictEqual(
    pickStation({ name: 'Bahnhof', ll: [9.17699, 47.65935], cls: 'bus', sub: 'bus_stop' }, konstanz)?.id,
    'st:Parentch:1:sloid:1101535',
    'Konstanz bus symbol picks bus stop',
  );
  assert.strictEqual(
    pickStation({ name: 'Hafen', ll: [9.1786, 47.6602] }, konstanz)?.id,
    'st:de:08335:11301',
    'Konstanz Hafen picks boat pier',
  );

  assert.strictEqual(sameName('Konstanz', 'Konstanz Bahnhof', true), true, 'rail mode treats Bahnhof suffix as optional');
  assert.strictEqual(sameName('Lindau-Insel', 'Lindau Inselbahnhof', true), true, 'rail mode matches Inselbahnhof');
  assert.strictEqual(sameName('Bahnhof', 'Hauptbahnhof', true), false, 'Bahnhof != Hauptbahnhof even in rail mode');
  assert.strictEqual(sameName('Konstanz', 'Kreuzlingen Bahnhof', true), false, 'different town never matches');
  assert.strictEqual(sameName('Bahnhof', 'Konstanz, Bahnhof', true), true, 'town prefix matches in rail mode');

  const twoKinds = [
    S('tram', 'Hauptbahnhof', at(10, 0), [TRAM, BUS]),
    S('rail', 'Berlin Hauptbahnhof', at(150, 0), [RAIL]),
  ];
  assert.strictEqual(pickStation({ ...hbf, name: 'Hauptbahnhof', sub: 'halt' }, twoKinds)?.id, 'rail', 'halt symbol prefers rail over nearer tram');
  assert.strictEqual(pickStation({ ...hbf, name: 'Hauptbahnhof', sub: 'tram_stop' }, twoKinds)?.id, 'tram', 'tram symbol picks tram');
  assert.strictEqual(
    pickStation({ ...hbf, name: 'Hauptbahnhof', sub: 'halt' }, [S('bus', 'Hauptbahnhof', at(120, 0), [BUS])])?.id,
    'bus',
    'falls back to other mode with exact name',
  );
  assert.strictEqual(
    pickStation({ ...hbf, name: 'Hauptbahnhof', sub: 'tram_stop' }, [S('rail', 'Wien Hauptbahnhof', at(120, 0), [RAIL])])?.id,
    'rail',
    'falls back to other mode with city-prefixed name',
  );
  assert.strictEqual(
    pickStation({ ...hbf, name: 'Hauptbahnhof', sub: 'halt' }, [S('bus', 'Berlin Hauptbahnhof Nord', at(120, 0), [BUS])]),
    null,
    'rejects extra trailing word on other mode',
  );
  assert.strictEqual(pickStation(sym, [konstanz[4]]), null, 'Konstanz Hafen alone does not match Konstanz railway');
  assert.strictEqual(
    pickStation({ ...hbf, name: 'Hauptbahnhof', sub: 'halt' }, [S('a', 'Berlin Hauptbahnhof', at(90, 0))])?.id,
    'a',
    'candidate without modes matches any symbol kind',
  );
}

// ---- shown-line.ts ----
{
  type Row = [number, string, string, string, string, string?];
  const written = (r: Row) => {
    const parts = lineParts({ mode: r[0], category: r[1], name: r[2] });
    const label = lineLabel(r[5] == null ? parts : { ...parts, number: parts.number || (r[0] === 2 || r[0] === 3 ? '' : r[5]) });
    return { label, kind: categoryMode(parts.category), parts };
  };

  const SWISS_ROWS: Row[] = [
    [1, 'IC', 'IC8', 'IC 8', 'train'],
    [1, 'IR', 'IR15', 'IR 15', 'train'],
    [1, 'S', 'S7', 'S7', 'train'],
    [1, 'RE', 'RE24', 'RE 24', 'train'],
    [1, 'EC', 'EC', 'EC', 'train'],
    [1, 'R', 'R', 'R', 'train'],
    [1, 'SN', 'SN1', 'SN1', 'train'],
    [2, 'T', '9', '9', 'tram'],
    [3, 'B', '31', '31', 'bus'],
    [3, 'B', 'N8', 'N8', 'bus'],
    [3, 'B', '000063', '63', 'bus'],
    [4, 'M', 'M2', 'M 2', 'tram'],
    [5, 'BAT', 'BAT', 'BAT', 'boat'],
    [1, 'PE', 'PE', 'PE', 'train'],
  ];
  for (const r of SWISS_ROWS) {
    const w = written(r);
    assert.strictEqual(w.label, r[3], `Swiss label for ${r[2]}/${r[1]}`);
    assert.strictEqual(w.kind, r[4], `Swiss kind for ${r[2]}/${r[1]}`);
    assert.ok(!w.parts.label, `Swiss ${r[2]}/${r[1]} has no override label`);
  }

  assert.strictEqual(
    JSON.stringify(lineParts({ mode: 1, category: 'IC', name: 'IC1' })),
    '{"category":"IC","number":"1"}',
    'IC1 parts key order and fields',
  );
  assert.strictEqual(
    JSON.stringify(lineParts({ mode: 3, category: 'B', name: '31' })),
    '{"category":"B","number":"31"}',
    'Bus 31 parts key order and fields',
  );
  assert.strictEqual(
    JSON.stringify(lineParts(null)),
    '{"category":"","number":""}',
    'null line parts key order and fields',
  );
  assert.strictEqual(lineLabel(lineParts(undefined)), '', 'undefined line produces empty label');

  const DACH_AND_NUMBERED: Row[] = [
    [1, 'ICE', '12', 'ICE 12', 'train'],
    [1, 'RE', 'RE1', 'RE 1', 'train'],
    [1, 'RB', 'RB14', 'RB 14', 'train'],
    [1, 'S', 'S5', 'S5', 'train'],
    [1, 'MEX', 'MEX16', 'MEX 16', 'train'],
    [1, 'CJX', 'CJX9', 'CJX 9', 'train'],
    [1, 'REX', 'REX1', 'REX 1', 'train'],
    [1, 'IC', '91N', 'IC 91N', 'train'],
    [1, 'WB', 'WB1-W', 'WB 1-W', 'train'],
    [1, 'RE', 'RE14a', 'RE 14a', 'train'],
    [1, 'R', '7', 'R 7', 'train'],
    [1, 'FLX', 'FLX10', 'FLX 10', 'train'],
    [1, 'FEX', 'FEX', 'FEX', 'train'],
    [1, 'THA', 'THA', 'THA', 'train'],
    [1, 'SLB', 'SLB', 'SLB', 'train'],
    [1, 'DRF', 'DRF', 'DRF', 'train'],
    [2, 'M', 'M5', 'M5', 'tram'],
    [2, 'T', '18', '18', 'tram'],
    [2, 'O', 'O', 'O', 'tram'],
    [2, 'STB', 'STB', 'STB', 'tram'],
    [3, 'M', 'M41', 'M41', 'bus'],
    [3, 'N', 'N60', 'N60', 'bus'],
    [3, 'K', 'K', 'K', 'bus'],
    [3, 'F', 'F', 'F', 'bus'],
    [3, 'B', '69A', '69A', 'bus'],
    [3, 'B', '147', '147', 'bus'],
    [3, 'B', 'Lufthansa Express Bus', 'Lufthansa Express Bus', 'bus'],
    [3, 'EV', 'EV3', 'EV3', 'bus'],
    [4, 'U', 'U5', 'U5', 'tram'],
    [5, 'KAT', 'KAT', 'KAT', 'boat'],
    [1, 'IC', 'IC', 'IC 747', 'train', 'IC 747'],
    [1, 'NJ', 'NJ', 'NJ 420', 'train', 'NJ 420'],
    [1, 'NJ', 'NJ', 'NJ 403', 'train', '000403'],
    [1, 'EC', 'EC', 'EC 96', 'train', '96'],
    [1, 'RJX', 'RJX', 'RJX 764', 'train', 'RJX 764'],
    [1, 'ICE', '12', 'ICE 12', 'train', '000273'],
    [1, 'S', 'S80', 'S80', 'train', 'S 25064'],
    [1, 'IR', 'IR75', 'IR 75', 'train', '2138'],
    [1, 'SLB', 'SLB', 'SLB', 'train', 'SLB 67'],
    [3, 'K', 'K', 'K', 'bus', ''],
    [2, 'M', 'M8', 'M8', 'tram', ''],
  ];
  for (const r of DACH_AND_NUMBERED) {
    const w = written(r);
    assert.strictEqual(w.label, r[3], `DACH label for ${r[2]}/${r[1]}${r[5] != null ? ` (${r[5]})` : ''}`);
    assert.strictEqual(w.kind, r[4], `DACH kind for ${r[2]}/${r[1]}`);
  }

  assert.strictEqual(lineLabel({ category: 'IC', number: 'IC' }), 'IC', 'category repeated as number written once');
  assert.strictEqual(lineLabel({ category: 'ic', number: 'IC 5' }), 'IC 5', 'case-insensitive category prefix');
  assert.strictEqual(lineLabel({ category: 'R', number: 'RE5' }), 'R RE5', 'R + RE5 keeps R');
  assert.strictEqual(lineLabel({ category: 'S', number: 'SEV' }), 'SSEV', 'S + SEV keeps S');
  assert.strictEqual(lineLabel({ category: 'B', number: '?' }), 'B', 'unknown number ? dropped');
  assert.strictEqual(lineLabel({ category: '', number: '12' }), '12', 'number without category');
  assert.strictEqual(lineLabel({}), '', 'empty line object produces empty string');
  assert.strictEqual(lineLabel({ category: 'R', number: 'FEX', label: 'FEX' }), 'FEX', 'explicit label wins');
}

// ---- holidays.ts & opening-hours.ts ----
{
  const day = (iso: string) => new Date(iso + 'T00:00:00Z');
  const dn = (iso: string) => dayNumber(day(iso));
  const sp = (a: string, b = a, part = false) => ({ fromDay: dn(a), toDay: dn(b), part });
  const cells = new Array(48).fill(0);
  const runs: number[] = [];
  for (const [x, y, s] of [[8, 47, 1], [8, 46, 2], [11, 48, 3], [13, 51, 4], [12, 50, 5]]) {
    cells[(y - 46) * 8 + (x - 7)] = s;
  }
  for (const c of cells) {
    if (runs.length && runs[runs.length - 2] === c) runs[runs.length - 1]++;
    else runs.push(c, 1);
  }
  const wire = {
    firstDay: dn('2026-01-01'),
    lastDay: dn('2027-12-31'),
    areas: [
      { code: 'CH-ZH', name: 'Zürich', public: [sp('2026-05-01'), sp('2026-08-01')], school: [sp('2026-07-11', '2026-08-15')] },
      { code: 'CH-TI', name: 'Ticino', public: [sp('2026-06-29'), sp('2026-08-01')], school: [] },
      { code: 'DE-BY', name: 'Bayern', public: [sp('2026-06-04'), sp('2026-08-15', '2026-08-15', true)], school: [sp('2026-08-03', '2026-09-14')] },
      { code: 'DE-SN', name: 'Sachsen', public: [sp('2026-06-04', '2026-06-04', true), sp('2026-10-31')], school: [sp('2026-07-04', '2026-08-14', true)] },
    ],
    grid: { west: 7, south: 46, step: 1, cols: 8, rows: 6, runs, sets: [[], [0], [1], [2], [3], [2, 3]].map((areas) => ({ areas })) },
  };

  useHolidays(null);
  assert.strictEqual(holidayAreasAt([8.54, 47.38]), null, 'no holidays loaded: areas null');
  assert.strictEqual(holidayKind(day('2026-11-25'), null), 'some', 'no holidays loaded: day is uncertain ("some")');
  assert.strictEqual(openState('Mo-Fr 08:00-18:00; PH off', new Date('2026-11-25T10:00:00Z'), [8.54, 47.38]), null, 'PH rule uncertain before load');
  assert.strictEqual(openState('Mo-Fr 08:00-18:00', new Date('2026-11-25T10:00:00Z'), [8.54, 47.38])?.open, true, 'non-PH hours still work before load');

  const hol = readHolidays(wire);
  assert.ok(hol, 'valid holidays wire decodes');
  assert.strictEqual(hol.cells.length, 48, 'decoded grid has 48 cells');
  assert.strictEqual(hol.cells[9], 1, 'Zürich cell maps to set 1');
  assert.strictEqual(readHolidays({ ...wire, grid: { ...wire.grid, runs: [0, 47] } }), null, 'short runs return exact null');
  assert.strictEqual(
    readHolidays({ ...wire, grid: { ...wire.grid, sets: [{ areas: [] }, { areas: [9] }] } }),
    null,
    'out-of-range area index returns exact null',
  );
  assert.strictEqual(readHolidays({ ...wire, grid: undefined }), null, 'missing grid returns exact null');
  useHolidays(hol);

  assert.deepStrictEqual(holidayAreasAt([8.54, 47.38]), [0], 'Zürich cell -> ZH');
  assert.deepStrictEqual(holidayAreasAt([8.95, 46]), [1], 'Lugano cell -> TI');
  assert.deepStrictEqual(holidayAreasAt([11.575, 48.137]), [2], 'München cell -> BY');
  assert.deepStrictEqual(holidayAreasAt([12.5, 50.5]), [2, 3], 'border cell -> BY + SN');
  assert.deepStrictEqual(holidayAreasAt([10.5, 49.5]), [0, 1, 2, 3], 'empty cell -> all areas');
  assert.deepStrictEqual(holidayAreasAt([20, 60]), [0, 1, 2, 3], 'off-grid -> all areas');
  assert.deepStrictEqual(holidayAreasAt(), [0, 1, 2, 3], 'no coordinate -> all areas');

  const hk = (iso: string, ll?: LngLat, sch = false) => holidayKind(day(iso), holidayAreasAt(ll), sch);
  assert.strictEqual(hk('2026-10-31', [13.737, 51.05]), 'all', 'Reformation Day in Dresden');
  assert.strictEqual(hk('2026-10-31', [11.575, 48.137]), '', 'Reformation Day not in München');
  assert.strictEqual(hk('2026-10-31', [12.5, 50.5]), 'some', 'Reformation Day on BY/SN border');
  assert.strictEqual(hk('2026-06-04', [11.575, 48.137]), 'all', 'Corpus Christi in Bavaria');
  assert.strictEqual(hk('2026-06-04', [13.737, 51.05]), 'some', 'Corpus Christi in parts of Saxony');
  assert.strictEqual(hk('2026-08-15', [11.575, 48.137]), 'some', 'Assumption in parts of Bavaria');
  assert.strictEqual(hk('2026-08-01', [8.54, 47.38]), 'all', '1 August in Zürich');
  assert.strictEqual(hk('2026-08-01'), 'some', '1 August without location is uncertain');
  assert.strictEqual(hk('2026-05-01', [8.54, 47.38]), 'all', '1 May in Zürich');
  assert.strictEqual(hk('2026-05-01', [8.95, 46]), '', '1 May not in Ticino');
  assert.strictEqual(hk('2026-11-25', [8.54, 47.38]), '', 'ordinary day in Zürich');
  assert.strictEqual(hk('2028-01-03', [8.54, 47.38]), 'some', 'out-of-range year is uncertain');
  assert.strictEqual(hk('2026-08-10', [11.575, 48.137], true), 'all', 'school holiday in Bavaria');
  assert.strictEqual(hk('2026-08-10', [13.737, 51.05], true), 'some', 'partial school holiday in Saxony');
  assert.strictEqual(hk('2026-09-20', [11.575, 48.137], true), '', 'non-school-holiday in Bavaria');

  const oh = 'Mo-Sa 08:00-20:00; PH off';
  const refD = new Date('2026-10-31T10:00:00Z');
  const labD = new Date('2026-05-01T10:00:00Z');
  assert.strictEqual(openState(oh, refD, [13.737, 51.05])?.open, false, 'Dresden closed on Reformation Day');
  assert.strictEqual(openState(oh, refD, [11.575, 48.137])?.open, true, 'München open on Reformation Day');
  assert.strictEqual(openState(oh, refD, [12.5, 50.5]), null, 'BY/SN border uncertain on Reformation Day');
  assert.strictEqual(openState(oh, labD, [8.54, 47.38])?.open, false, 'Zürich closed on 1 May');
  assert.strictEqual(openState(oh, labD, [8.95, 46])?.open, true, 'Lugano open on 1 May');
  assert.strictEqual(openState(oh, labD), null, 'no location uncertain on 1 May');
}

// ---- de-variants.ts ----
{
  const ss = new Set<string>();
  const holes = (s: string) => (s.match(/\{\d+\}/g) || []).sort().join();
  for (const text of Object.values(deJson)) {
    assert.strictEqual(germanFor(text, 'de-CH'), text, `de-CH preserves "${text}"`);
    for (const v of ['de-DE', 'de-AT'] as const) {
      assert.strictEqual(holes(germanFor(text, v)), holes(text), `${v} preserves placeholders in "${text}"`);
    }
    for (const w of text.match(/\p{L}*ss\p{L}*/gu) || []) ss.add(w);
  }

  assert.deepStrictEqual(
    [...ss].filter((w) => germanFor(w, 'de-DE').includes('ß')).sort(),
    [
      'aussen',
      'ausserhalb',
      'draussen',
      'ermässigte',
      'Ermässigte',
      'Ferienschliessungen',
      'Fuss',
      'Fussweg',
      'Fusswege',
      'Fusswegkarte',
      'Fusswegs',
      'gleichmässig',
      'Gruppengrösse',
      'heisst',
      'planmässig',
      'schliessen',
      'Schliessen',
      'Schliessfächer',
      'Schliesst',
      'Schliessungen',
      'Strasse',
      'Strassenniveau',
      'Strassenseite',
    ].sort(),
    'exact set of de.json ss->ß words in de-DE',
  );

  for (const keep of [
    'Klasse',
    'geschlossen',
    'dass',
    'Anschluss',
    'lassen',
    'Adresse',
    'Kompass',
    'passieren',
    'Fluss',
    'muss',
    'wissen',
    'Schlüssel',
    'unzuverlässig',
    'verpasst',
    'Essen',
    'Hindernisse',
  ]) {
    assert.strictEqual(germanFor(keep, 'de-DE'), keep, `short-vowel ss kept: ${keep}`);
  }

  assert.strictEqual(
    germanFor('Grosse Strasse, grösser, Grüsse, bloss, Spass, gemäss, Massnahme', 'de-AT'),
    'Große Straße, größer, Grüße, bloß, Spaß, gemäß, Maßnahme',
    'long-vowel ss->ß in de-AT',
  );
  assert.strictEqual(germanFor('Stosszeit, stossen, Anstoss', 'de-DE'), 'Stoßzeit, stoßen, Anstoß', 'stoss without word boundary -> stoß');
  assert.strictEqual(germanFor('Stosszeit, stossen', 'de-AT'), 'Stoßzeit, stoßen', 'stoss -> stoß in de-AT');
  assert.strictEqual(germanFor('Spital', 'de-DE'), 'Krankenhaus', 'Spital -> Krankenhaus in de-DE');
  assert.strictEqual(germanFor('Spital', 'de-AT'), 'Krankenhaus', 'Spital -> Krankenhaus in de-AT (matching original rule order)');

  const vocabCases: readonly [string, 'de-DE' | 'de-AT', string][] = [
    [deJson.Ticket, 'de-DE', 'Ticket'],
    [deJson['Get ticket'], 'de-DE', 'Ticket kaufen'],
    ['Velo', 'de-DE', 'Fahrrad'],
    ['Velo', 'de-AT', 'Rad'],
    ['Perronkanten in schematischer Breite', 'de-DE', 'Bahnsteigkanten in schematischer Breite'],
    ['Trottoir', 'de-AT', 'Gehsteig'],
    ['Trottoir', 'de-DE', 'Gehweg'],
    ['Umsteigen auf Kante A', 'de-DE', 'Umsteigen auf Steig A'],
    ['Gleis oder Kante unbekannt.', 'de-AT', 'Gleis oder Steig unbekannt.'],
    ['Halbtax', 'de-DE', 'Halbtax'],
    ['Migrationsämter zuoberst in der Suche', 'de-DE', 'Migrationsämter ganz oben in der Suche'],
    ['Rollstuhlgängig, rollstuhlgängigen', 'de-AT', 'Rollstuhlgerecht, rollstuhlgerechten'],
    ['Rückgängig', 'de-AT', 'Rückgängig'],
    ['Die Kante-Engine antwortet nicht', 'de-DE', 'Die Kante-Engine antwortet nicht'],
    ['Die Wände sind aus den Kanten der Ebenen gezeichnet', 'de-DE', 'Die Wände sind aus den Kanten der Ebenen gezeichnet'],
  ];
  for (const [src, v, want] of vocabCases) {
    assert.strictEqual(germanFor(src, v), want, `germanFor(${JSON.stringify(src)}, ${v})`);
  }

  const stopWordCases: readonly [string, string | null, string | undefined][] = [
    ['Platform {1}', 'de', 'Gleis {1}'],
    ['Platform {1}', 'at', 'Bahnsteig {1}'],
    ['Platform {1}', 'ch', 'Gleis {1}'],
    ['Pl.', 'at', 'Bstg.'],
    ['Bay', 'ch', 'Kante'],
    ['Bay', 'de', 'Steig'],
    ['Platform', null, undefined],
    ['Platform', 'it', undefined],
    ['Leave now', 'de', undefined],
  ];
  for (const [k, c, w] of stopWordCases) {
    assert.strictEqual(stopWord(k, c), w, `stopWord(${JSON.stringify(k)}, ${JSON.stringify(c)})`);
  }
  for (const k of ['Platform', 'Pl.', 'Bay', 'Pier', 'Platform {1}']) {
    assert.strictEqual(stopWord(k, 'ch'), deJson[k], `Swiss stopWord matches de.json for ${k}`);
  }

  const tagCases: readonly [string, string | null][] = [
    ['de-DE', 'de-DE'],
    ['de-AT', 'de-AT'],
    ['de-CH', 'de-CH'],
    ['de-LI', 'de-CH'],
    ['de', 'de-CH'],
    ['de-LU', 'de-DE'],
    ['fr-CH', null],
  ];
  for (const [tag, want] of tagCases) {
    assert.strictEqual(germanOfTag(tag), want, `germanOfTag(${tag})`);
  }

  const gfix = (t: string, v: 'de-CH' | 'de-DE' | 'de-AT') =>
    GOOGLE_FIXES[v].reduce((s, [re, to]) => s.replace(re, to), t);
  assert.strictEqual(gfix('Die Straße zur Bucht', 'de-CH'), 'Die Strasse zur Kante', 'Google fix de-CH');
  assert.strictEqual(gfix('Die Straße zur Bucht', 'de-DE'), 'Die Straße zur Steig', 'Google fix de-DE');
  assert.strictEqual(gfix('Fahrkarte', 'de-AT'), 'Fahrkarte', 'Google fix de-AT');

  assert.strictEqual(
    stopWordsIn('Der IC 8 fährt jetzt ab Gleis {2}.', 'de-DE', 'at'),
    'Der IC 8 fährt jetzt ab Bahnsteig {2}.',
    'stopWordsIn Gleis -> Bahnsteig in AT',
  );
  assert.strictEqual(stopWordsIn('Zu Kante {1} gehen', 'de-CH', 'de'), 'Zu Steig {1} gehen', 'stopWordsIn Kante -> Steig in DE');
  assert.strictEqual(stopWordsIn('Zu Steig {1} gehen', 'de-AT', 'ch'), 'Zu Kante {1} gehen', 'stopWordsIn Steig -> Kante in CH');
  assert.strictEqual(stopWordsIn('Ab Gleis {1}', 'de-CH', 'li'), 'Ab Gleis {1}', 'stopWordsIn LI reads as CH');
  assert.strictEqual(stopWordsIn('Gleisbau {1}, Gleis 3', 'de-DE', 'at'), 'Gleisbau {1}, Gleis 3', 'stopWordsIn only rewrites masked placeholder');
  assert.strictEqual(stopWordsIn('Ab Gleis {1}', 'de-DE', null), 'Ab Gleis {1}', 'stopWordsIn null country keeps original');
}

console.log('dach core: ok');
