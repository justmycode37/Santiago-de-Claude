// Tests for src/map-regions.ts: the area the app covers (Switzerland by default, and the regions the engine names),
// where a remembered place counts (src/map-start.ts) and how far the map goes. Offline; exit code 1 on any failure.
//
//   node tools/test_map_regions.mts
import { SWISS, coverage, coverageBox, inCoverage, mapLimits, metaRegions, onCoverage, setCoverage, swissOnly } from '../src/map-regions.ts';
import { regions } from '../src/regions.ts';
import { cleanLocation } from '../src/map-start.ts';

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };
const BERN: LngLat = [7.4474, 46.948], VADUZ: LngLat = [9.521, 47.141], BERLIN: LngLat = [13.405, 52.52], VIENNA: LngLat = [16.373, 48.208],
  HAMBURG: LngLat = [9.993, 53.551], MUNICH: LngLat = [11.575, 48.137], INNSBRUCK: LngLat = [11.4, 47.26], PARIS: LngLat = [2.35, 48.86];

// ---- Switzerland alone: as the app always was ----
check(swissOnly() && coverage().length === 1 && JSON.stringify(coverage()[0]) === JSON.stringify(SWISS) && JSON.stringify(SWISS) === '{"id":"ch","bounds":[5.7,45.6,10.7,48]}',
  'without a word from the engine: Switzerland (with Liechtenstein)');
check(inCoverage(BERN) && inCoverage(VADUZ) && !inCoverage(BERLIN) && !inCoverage(VIENNA) && !inCoverage(PARIS), 'Bern and Vaduz are in it, Berlin, Vienna and Paris are not');
const swiss = mapLimits();
check(JSON.stringify(swiss) === JSON.stringify({ maxBounds: [[4.5, 44.9], [12.2, 48.6]], minZoom: 6 }), 'the map\'s limits are the ones it had');
check(cleanLocation(BERN) === BERN && cleanLocation(BERLIN) === null, 'a remembered place in Berlin is not used');
check(cleanLocation([7.4]) === null && cleanLocation('x') === null && cleanLocation([NaN, 47]) === null, 'nor one that is no point');

// ---- what the engine's meta names (src/regions.ts reads it) ----
const e7 = (lng: number, lat: number) => ({ lonE7: Math.round(lng * 1e7), latE7: Math.round(lat * 1e7) });
const region = (id: string, w: number, s: number, e: number, n: number) => ({ id, name: id, countries: [id], bounds: { southWest: e7(w, s), northEast: e7(e, n) }, features: ['walk'] });
let heard = 0;
const stop = onCoverage(() => heard++);
metaRegions({ regions: [region('ch', 5.7, 45.6, 10.7, 48.0), region('by', 9, 47.3, 13.8, 50.6)] });
check(heard === 1 && !swissOnly() && JSON.stringify(coverage().map((r) => r.id)) === '["ch","by"]' && JSON.stringify(coverage()[1].bounds) === '[9,47.3,13.8,50.6]',
  'the regions the meta lists are the ones covered, with their own boxes');
check(inCoverage(MUNICH) && !inCoverage(BERLIN) && JSON.stringify(coverageBox()) === '[5.7,45.6,13.8,50.6]', 'Munich is in it then, Berlin is not');
metaRegions({ regions: [] });
check(heard === 2 && swissOnly() && regions().length === 1, 'a meta that lists none: Switzerland and Liechtenstein');
metaRegions(null);
check(heard === 2 && swissOnly(), '… and no meta changes nothing');
stop();

// ---- Germany and Austria too ----
let told = 0;
const off = onCoverage(() => told++);
check(setCoverage(['CH', 'li', ' de', 'at', 'nowhere']) && told === 1 && !swissOnly() && JSON.stringify(coverage().map((r) => r.id)) === '["ch","de","at"]',
  'regions named for a test, by id: the map is told');
metaRegions({ regions: [region('ch', 5.7, 45.6, 10.7, 48.0)] });
check(told === 1 && !swissOnly(), '… and the engine\'s are not taken meanwhile');
setCoverage(['ch', 'li', 'de', 'at']);
check(told === 1, '…not when they are named again unchanged');
check([BERN, VADUZ, BERLIN, VIENNA, HAMBURG, MUNICH, INNSBRUCK].every(inCoverage) && !inCoverage(PARIS), 'Berlin, Hamburg, Munich, Vienna and Innsbruck are in it, Paris is not');
check(cleanLocation(BERLIN) === BERLIN && cleanLocation(VIENNA) === VIENNA, 'a remembered place in Berlin or Vienna is where the map opens');
const box = coverageBox(), dach = mapLimits();
check(box[0] === 5.7 && box[1] === 45.6 && box[2] === 17.2 && box[3] === 55.1, `the box round all of them (${box})`);
check(dach.maxBounds[0][0] < box[0] && dach.maxBounds[0][1] < box[1] && dach.maxBounds[1][0] > box[2] && dach.maxBounds[1][1] > box[3], 'the map can be moved a little beyond it');
// (512 px tiles: the box's width in px at the zoom the map can be zoomed out to)
const widthPx = ((box[2] - box[0]) / 360) * 512 * 2 ** dach.minZoom;
check(dach.minZoom < 6 && widthPx <= 360 && widthPx > 180, `zoomed out, all of it fits across a phone (${dach.minZoom}: ${Math.round(widthPx)} px)`);
off();
check(!setCoverage(null) && swissOnly() && told === 1 && mapLimits().minZoom === 6, 'no regions named: Switzerland again');
check(!setCoverage(['nowhere']) && swissOnly(), 'nor with none that is known');

console.log(`${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
