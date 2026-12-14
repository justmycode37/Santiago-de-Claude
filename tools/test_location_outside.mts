// Tests for fixes outside the area the app covers (src/app/location.ts onPosition(); Switzerland by default,
// src/regions.ts): "You are outside Switzerland" is said once each time you go from inside to outside, not with every fix, and whenLocated() waiters are let go at once (no usable
// location) instead of waiting out their time. location.ts is imported as it is, with the parts of the page it imports
// stubbed. Offline; exit code 1 on any failure.
//
//   node --experimental-test-module-mocks tools/test_location_outside.mts
import { mock } from 'node:test';

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };

const [major, minor] = process.versions.node.split('.').map(Number);
const hasExports = major > 25 || (major === 25 && minor >= 9) || (major === 24 && minor >= 15);
const fake = (file: string, exports: Record<string, unknown>) => mock.module(file.startsWith('.') ? new URL(file, import.meta.url).href : file,
  (hasExports ? { exports } : { namedExports: exports }) as Parameters<typeof mock.module>[1]);
const nothing = () => {};
const el = () => ({ style: {}, className: '', classList: { add: nothing, remove: nothing }, setAttribute: nothing });
(globalThis as Record<string, unknown>).document = { createElement: el, getElementById: el };

const toasts: string[] = [];
class Marker { _map: unknown = null; setLngLat() { return this; } addTo(m: unknown) { this._map = m; return this; } getLngLat() { return { toArray: () => [0, 0] }; } }
fake('maplibre-gl', { Marker });
fake('../src/app/map.ts', { LAST_LOCATION_KEY: { set: nothing }, map: { getZoom: () => 15, isZooming: () => false, jumpTo: nothing } });
fake('../src/toast.ts', { showToast: (m: string) => toasts.push(m), appSettingsAction: () => null });
fake('../src/app/search.ts', { destMarker: {}, startMarker: {}, inputs: { from: {} } });
fake('../src/app/live-line.ts', { scheduleProgress: nothing });
fake('../src/app/state.ts', { journey: {} });
fake('../src/walk-pace.ts', { WALK_PACE: { attach: nothing } });
fake('../src/extensions/slots.ts', { SLOTS: { emit: nothing } });
fake('../src/app/heading.ts', { startHeading: nothing });

// (imported by a URL tsc does not follow: the page modules behind it are checked with the DOM's types, not Node's)
const loc: { onPosition(p: object): void; whenLocated(ms: number): Promise<void>; isOutside(): boolean; userLngLat: unknown; retake(): void;
  outsideText(): string; pinOutsideText(): string } =
  await import(new URL('../src/app/location.ts', import.meta.url).href);

let t = Date.now() - 60000;
const fix = (lng: number, lat: number, simulated = false) => ({ coords: { longitude: lng, latitude: lat, accuracy: 10 }, timestamp: t += 1000, simulated });
const PARIS = [2.35, 48.86] as const, BERN = [7.44, 46.95] as const;
const outside = () => toasts.filter((m) => /outside Switzerland/.test(m)).length;

// a waiter, and fixes from abroad
let released = false;
const waited = loc.whenLocated(60000).then(() => { released = true; });
loc.onPosition(fix(...PARIS));
await Promise.race([waited, new Promise((r) => setTimeout(r, 50))]);
check(released, 'whenLocated() is let go by a fix outside Switzerland (no usable location), not after its 60 s');
check(loc.userLngLat === null, 'a fix outside Switzerland is not where you are');
for (let i = 0; i < 5; i++) loc.onPosition(fix(...PARIS));
check(outside() === 1, `the message comes once for six fixes outside, not with each (${outside()})`);
toasts.push('another message');
loc.onPosition(fix(...PARIS));
check(toasts[toasts.length - 1] === 'another message', 'a later fix outside does not replace another message');

let atOnce = false;
loc.whenLocated(60000).then(() => { atOnce = true; });
await new Promise((r) => setTimeout(r, 0));
check(atOnce, 'whenLocated() asked while outside Switzerland answers at once');

// back in, and out again: said again
loc.onPosition(fix(...BERN));
check(Array.isArray(loc.userLngLat), 'a fix in Switzerland is where you are');
loc.onPosition(fix(...PARIS));
check(outside() === 2, `going out again says it again (${outside()})`);

// an old cached fix in Switzerland, arriving late, does not count as coming back in
loc.onPosition(fix(...BERN));
loc.onPosition(fix(...PARIS));
const said = outside();
loc.onPosition({ ...fix(...BERN), timestamp: t - 30000 });
loc.onPosition(fix(...PARIS));
check(outside() === said, `a late old fix inside does not make the next one outside say it again (${outside() - said} more)`);
// …also when it is newer than the last fix inside but older than the fixes outside since (a coarse fix after a
// precise one near the border)
loc.onPosition(fix(...BERN));
const t1 = t;
loc.onPosition(fix(...PARIS));
loc.onPosition(fix(...PARIS));
const said2 = outside();
loc.onPosition({ ...fix(...BERN), timestamp: t1 + 500 });
check(loc.isOutside(), 'a fix older than the newest outside does not bring you back in');
loc.onPosition(fix(...PARIS));
check(outside() === said2, `…nor makes the next one outside say it again (${outside() - said2} more)`);

// a simulated position (developer options) in Switzerland still counts, and one outside says so once
const before = outside();
loc.onPosition(fix(7.45, 46.96, true));
check(Array.isArray(loc.userLngLat) && (loc.userLngLat as number[])[0] === 7.45, 'a simulated position in Switzerland is where you are');
loc.onPosition(fix(...PARIS, true));
loc.onPosition(fix(...PARIS, true));
check(outside() === before + 1, `a simulated walk out of Switzerland says it once (${outside() - before})`);

// ---- the engine names Germany and Austria too (its meta, src/map-regions.ts metaRegions()): a fix there is where you are ----
const regions: { metaRegions(meta: object): void } = await import(new URL('../src/map-regions.ts', import.meta.url).href);
const { inCoverage }: { inCoverage(ll: readonly number[]): boolean } = await import(new URL('../src/regions.ts', import.meta.url).href);
const e7 = (lng: number, lat: number) => ({ lonE7: Math.round(lng * 1e7), latE7: Math.round(lat * 1e7) });
const region = (id: string, w: number, s: number, e: number, n: number) => ({ id, countries: [id], bounds: { southWest: e7(w, s), northEast: e7(e, n) } });
const BERLIN = [13.405, 52.52] as const, VIENNA = [16.373, 48.208] as const;
loc.onPosition(fix(...BERN));
loc.onPosition(fix(...BERLIN));
check(loc.isOutside() && (loc.userLngLat as number[])[0] === BERN[0], 'Berlin is outside while only Switzerland is covered');
check(loc.outsideText() === 'You are outside Switzerland' && /in Switzerland/.test(loc.pinOutsideText()), 'Switzerland alone: the messages name it');
regions.metaRegions({ regions: [region('ch', 5.7, 45.6, 10.7, 48.0), region('de', 5.8, 47.2, 15.1, 55.1), region('at', 9.5, 46.3, 17.2, 49.1)] });
loc.retake(); // (what the page does when the regions change: start() listens)
check(!loc.isOutside() && (loc.userLngLat as number[])[0] === BERLIN[0], 'once Germany is covered, the fix left out in Berlin is where you are');
loc.onPosition(fix(...VIENNA));
check(!loc.isOutside() && (loc.userLngLat as number[])[0] === VIENNA[0], 'a fix in Vienna is where you are');
check(inCoverage(BERLIN) && inCoverage(VIENNA) && inCoverage(BERN) && !inCoverage(PARIS), 'pins: Berlin, Vienna and Bern are inside, Paris is not');
const n = toasts.length;
loc.onPosition(fix(...PARIS));
check(toasts.length === n + 1 && toasts[n] === 'You are outside the area this app covers', `outside three countries the message names none ("${toasts[n]}")`);
check(loc.pinOutsideText() === 'Pins can only be placed in the area this app covers.', 'nor does the pins\' message');

console.log(`${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
