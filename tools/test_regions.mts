// Tests for the regions the engine covers (src/regions.ts): the default is Switzerland and Liechtenstein with the box
// the app has always had, a meta's regions are read, kept and read back, and the helpers that take the place of
// CH_BOUNDS, inSwitzerland() and cleanLocation() answer as those did while the regions are the default (the three as
// the app had them are written out here: the map's stand-in, src/map-regions.ts, has taken their place meanwhile).
// Offline; exit code 1 on any failure.
//
//   node tools/test_regions.mts
import { create } from '@bufbuild/protobuf';
import { MetaSchema } from '../src/gen/kante/v1/engine_pb.js';
import { SWISS } from '../src/map-regions.ts';
import {
  SWITZERLAND, coverageBounds, coveredLocation, creditLines, feedHas, fromStored, hasAt, inCoverage, onRegions, regionAt, regionById, regionHas,
  regionOfCountry, regionOfFeed, regions, regionsAt, regionsOfMeta, setRegions, toStored,
} from '../src/regions.ts';

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };
const same = (a: unknown, b: unknown) => JSON.stringify(a) === JSON.stringify(b);

// ---- the default: as the app has always been
const CH_BOUNDS: [[number, number], [number, number]] = [[5.7, 45.6], [10.7, 48.0]];
const cleanLocation = (v: unknown): [number, number] | null => Array.isArray(v) && v.length === 2 && v.every(Number.isFinite)
  && v[0] >= CH_BOUNDS[0][0] && v[0] <= CH_BOUNDS[1][0] && v[1] >= CH_BOUNDS[0][1] && v[1] <= CH_BOUNDS[1][1] ? v as [number, number] : null;
check(same(SWITZERLAND.bounds.flat(), SWISS.bounds), 'the same box as the map\'s stand-in has for Switzerland');
check(regions().length === 1 && regions()[0] === SWITZERLAND, 'without a meta: Switzerland and Liechtenstein');
check(same(coverageBounds(), CH_BOUNDS), 'the one box round the default is CH_BOUNDS');
const places: [number, number][] = [[7.4474, 46.948], [5.7, 45.6], [10.7, 48.0], [5.69, 46], [10.71, 47], [8, 48.01], [8, 45.59], [13.4, 52.5], [16.37, 48.2], [9.52, 47.14]];
const inSwitzerland = ([lng, lat]: [number, number]) => lng >= CH_BOUNDS[0][0] && lng <= CH_BOUNDS[1][0] && lat >= CH_BOUNDS[0][1] && lat <= CH_BOUNDS[1][1];
check(places.every((p) => inCoverage(p) === inSwitzerland(p)), 'inCoverage() answers as inSwitzerland() did');
check(places.every((p) => same(coveredLocation(p), cleanLocation(p))) && coveredLocation('x') === null && coveredLocation([1, NaN]) === null && coveredLocation([7, 47, 1]) === null,
  'coveredLocation() answers as cleanLocation() did');
check(regionHas(regionAt([7.44, 46.95]), 'formation') && feedHas('', 'live') && feedHas(undefined, 'occupancy') && feedHas('ch', 'fare'), 'the default has everything: nothing is hidden');
check(regionAt([13.4, 52.5]) === null && !hasAt([13.4, 52.5], 'live') && !regionHas(null, 'live'), 'Berlin is not covered by default');

// ---- a meta's regions
const coord = (lat: number, lon: number) => ({ latE7: Math.round(lat * 1e7), lonE7: Math.round(lon * 1e7) });
const box = (w: number, s: number, e: number, n: number) => ({ southWest: coord(s, w), northEast: coord(n, e) });
const meta = create(MetaSchema, {
  regions: [
    { id: 'ch', name: 'Switzerland and Liechtenstein', countries: ['ch', 'li'], bounds: box(5.7, 45.6, 10.7, 48.0), validFrom: '2026-12-13', validTo: '2027-12-11',
      features: ['live', 'platforms', 'formation', 'occupancy', 'walk'], attribution: ['A', 'OSM'], feeds: [{ id: 'ch', name: 'opentransportdata.swiss', version: '20261210', realtime: { enabled: true } }] },
    { id: 'de', name: 'Germany', countries: ['de'], bounds: box(5.8, 47.2, 15.1, 55.1), features: ['live', 'platforms', 'walk', 'a-new-one'], attribution: ['B', 'OSM'], feeds: [{ id: 'delfi', realtime: {} }] },
    { id: 'at', name: 'Austria', countries: ['at'], bounds: box(9.5, 46.3, 17.2, 49.1), features: ['platforms'], attribution: ['C'], feeds: [{ id: 'oebb' }, { id: 'wl' }] },
  ],
});
const list = regionsOfMeta(meta)!;
check(list.length === 3 && same(list.map((r) => r.id), ['ch', 'de', 'at']), 'three regions, in the engine\'s order');
check(same(list[1].bounds, [[5.8, 47.2], [15.1, 55.1]]) && list[0].validFrom === '2026-12-13', 'their boxes and days');
check(list[0].feeds[0].live && list[1].feeds[0].live && !list[2].feeds[0].live, 'a feed with a realtime entry has live data, one without has none');
check(regionsOfMeta(create(MetaSchema, {})) === null && regionsOfMeta(null) === null, 'a meta without regions: none (the default stays)');
check(regionsOfMeta({ regions: [{ id: 'xx' }, { id: '', bounds: box(1, 1, 2, 2) }, { id: 'yy', bounds: box(2, 2, 1, 1) }] }) === null, 'a region without an id or a box is passed over');

let told = 0;
const off = onRegions(() => told++);
setRegions(list);
setRegions(regionsOfMeta(meta));
check(told === 1 && regions().length === 3, 'listeners are told once when the regions change, not when they are set the same');
check(same(coverageBounds(), [[5.7, 45.6], [17.2, 55.1]]), 'one box round all three');
check(inCoverage([13.4, 52.5]) && inCoverage([16.37, 48.2]) && inCoverage([7.44, 46.95]) && !inCoverage([2.35, 48.85]) && !inCoverage([12.5, 41.9]), 'Berlin, Vienna and Bern are covered, Paris and Rome are not');
check(regionAt([13.4, 52.5])?.id === 'de' && regionAt([16.37, 48.2])?.id === 'at' && regionAt([7.44, 46.95])?.id === 'ch', 'the region at a place');
check(same(regionsAt([9.6, 47.5]).map((r) => r.id), ['ch', 'de', 'at']) && regionAt([9.6, 47.5])?.id === 'ch', 'at the borders the boxes overlap: every region, Switzerland first');
check(regionOfFeed('')?.id === 'ch' && regionOfFeed('delfi')?.id === 'de' && regionOfFeed('wl')?.id === 'at' && regionOfFeed('nope') === null, 'a trip\'s feed names its region; none: the first');
check(feedHas('', 'formation') && !feedHas('delfi', 'formation') && feedHas('delfi', 'live') && !feedHas('oebb', 'live') && !feedHas('nope', 'live'), 'what a trip of a feed can have');
check(hasAt([9.6, 47.5], 'formation') && !hasAt([13.4, 52.5], 'formation') && !hasAt([16.37, 48.2], 'live') && hasAt([13.4, 52.5], 'live'), 'what there is at a place');
check(regionOfCountry('li')?.id === 'ch' && regionOfCountry('de')?.id === 'de' && regionOfCountry('fr') === null && regionOfCountry(null) === null && regionById('at')?.name === 'Austria', 'a region by country and by id');
check(same(creditLines(), ['A', 'OSM', 'B', 'C']), 'the credits, each once');
check(regions()[1].features.has('a-new-one'), 'a feature the app does not know is kept and harms nothing');

// ---- kept between visits
const stored = JSON.parse(JSON.stringify(toStored(regions())));
const back = fromStored(stored)!;
check(same(toStored(back), toStored(regions())) && back[0].features.has('formation') && !back[1].features.has('formation'), 'kept as plain data and read back the same');
check(fromStored(null) === null && fromStored([]) === null && fromStored([{ id: 'ch' }]) === null && fromStored([{ id: 'ch', bounds: [[1, 1], [0, 2]] }]) === null && fromStored('x') === null, 'what is not that is not read');
setRegions(null);
check(regions()[0] === SWITZERLAND && told === 2 && !inCoverage([13.4, 52.5]), 'set to nothing: the default again');
off();
setRegions(list);
check(told === 2, 'a removed listener is not told');
setRegions(null);

console.log(`\n${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
