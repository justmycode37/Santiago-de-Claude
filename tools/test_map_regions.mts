// Tests for src/map-regions.ts: the area the app covers (Switzerland by default, and the regions the engine names),
// where a remembered place counts (src/map-start.ts) and how far the map goes. Offline; exit code 1 on any failure.
//
//   node tools/test_map_regions.mts
import { SWISS, cleanRegions, coverage, coverageBox, inCoverage, mapLimits, onCoverage, setCoverage, swissOnly } from '../src/map-regions.ts';
import { cleanLocation } from '../src/map-start.ts';

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };
const BERN: LngLat = [7.4474, 46.948], VADUZ: LngLat = [9.521, 47.141], BERLIN: LngLat = [13.405, 52.52], VIENNA: LngLat = [16.373, 48.208],
  HAMBURG: LngLat = [9.993, 53.551], MUNICH: LngLat = [11.575, 48.137], INNSBRUCK: LngLat = [11.4, 47.26], PARIS: LngLat = [2.35, 48.86];

// ---- Switzerland alone: as the app always was ----
check(swissOnly() && coverage().length === 1 && coverage()[0] === SWISS, 'without a word from the engine: Switzerland (with Liechtenstein)');
check(inCoverage(BERN) && inCoverage(VADUZ) && !inCoverage(BERLIN) && !inCoverage(VIENNA) && !inCoverage(PARIS), 'Bern and Vaduz are in it, Berlin, Vienna and Paris are not');
const swiss = mapLimits();
check(JSON.stringify(swiss) === JSON.stringify({ maxBounds: [[4.5, 44.9], [12.2, 48.6]], minZoom: 6 }), 'the map\'s limits are the ones it had');
check(cleanLocation(BERN) === BERN && cleanLocation(BERLIN) === null, 'a remembered place in Berlin is not used');
check(cleanLocation([7.4]) === null && cleanLocation('x') === null && cleanLocation([NaN, 47]) === null, 'nor one that is no point');

// ---- what the engine may name ----
check(cleanRegions('ch') === null && cleanRegions([]) === null && cleanRegions([{ id: 'x' }, { id: 'y', bounds: [1, 2, 0, 3] }, 'nowhere']) === null, 'no region that is whole: none');
check(JSON.stringify(cleanRegions(['CH', 'de'])?.map((r) => r.id)) === '["ch","de"]', 'regions named by id');
check(JSON.stringify(cleanRegions([{ id: 'by', bounds: [9, 47.3, 13.8, 50.6], more: 1 }])) === '[{"id":"by","bounds":[9,47.3,13.8,50.6]}]', 'a region with its own bounds');

// ---- Germany and Austria too ----
let told = 0;
const off = onCoverage(() => told++);
setCoverage(['ch', 'li', 'de', 'at']);
check(told === 1 && !swissOnly(), 'the map is told when the regions change');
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
setCoverage(null);
check(swissOnly() && told === 1 && mapLimits().minZoom === 6, 'no regions named: Switzerland again');

console.log(`${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
