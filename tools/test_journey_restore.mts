// Tests for a reload's journey while its trip is planned again (src/app/journey-nav.ts): what the trip and follow
// layers' reopen() leaves wanted, restoring() ("Try again" after an engine failure), restoreDropped() and
// restored(). journey-nav.ts is imported as it is, with the parts of the page it imports stubbed; the Back stack
// (src/layers.ts) is a tiny fake that keeps each kind's reopen and an open flag. Offline; exit code 1 on any failure.
//
//   node --experimental-test-module-mocks tools/test_journey_restore.mts
import { mock } from 'node:test';

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };

const [major, minor] = process.versions.node.split('.').map(Number);
const hasExports = major > 25 || (major === 25 && minor >= 9) || (major === 24 && minor >= 15);
const fake = (file: string, exports: Record<string, unknown>) => mock.module(new URL(file, import.meta.url).href,
  (hasExports ? { exports } : { namedExports: exports }) as Parameters<typeof mock.module>[1]);
const nothing = () => {};
const marker = { remove: nothing };

const toasts: string[] = [];
interface FakeLayer { open: boolean; reopen?: (p: { d?: unknown }) => boolean }
const layers: Record<string, FakeLayer> = {};
fake('../src/layers.ts', { LAYERS: { kind: (name: string, spec: { reopen?: (p: { d?: unknown }) => boolean }) => {
  const l: FakeLayer = layers[name] = { open: false, reopen: spec.reopen };
  return { open: () => { l.open = true; }, closed: () => { l.open = false; }, close: () => { l.open = false; }, isOpen: () => l.open };
} } });
fake('../src/toast.ts', { showToast: (m: string) => toasts.push(m) });
fake('../src/engine.ts', { KANTE: {} });
fake('../src/engine-journey.ts', { ridesOf: () => '' });
fake('../src/app/map.ts', { map: {} });
fake('../src/app/search.ts', { destMarker: marker, startMarker: marker });
fake('../src/app/location.ts', { userLngLat: null, whenLocated: () => Promise.resolve() });
fake('../src/app/trip-ends.ts', { chooseTrip: nothing, setField: nothing, setFollowing: nothing, setPlanOpen: nothing, showDestinationJourney: nothing });
fake('../src/app/routing.ts', { endJourney: nothing });
let followed = 0, tripEnd = Date.now() + 3600_000;
fake('../src/app/journey-actions.ts', { overview: nothing, shownJourney: () => null, startFollowing: () => { followed++; } });
fake('../src/app/journey-steps.ts', { journeyEnd: () => tripEnd });
fake('../src/app/sheet-content.ts', { chosenOnboard: () => null, showOptions: nothing, showPicked: nothing });
fake('../src/app/journey-copy.ts', { copyGone: nothing, copyLoaded: nothing, reopening: nothing }); // (the copy kept of its journey: test_journey_copy.mts)
fake('../src/app/state.ts', { journey: { options: null }, searchState: {} });

// (imported by a URL tsc does not follow: the page modules behind it are checked with the DOM's types, not Node's)
const nav: { restoring(): object | undefined; restoreDropped(): void; restored(found: boolean): void } =
  await import(new URL('../src/app/journey-nav.ts', import.meta.url).href);
const d = { rides: 'x' };

// a reload wants a journey: the trip layer reopens while there are no journeys yet
check(layers.trip.reopen!({ d }) === true, 'trip reopen with no journeys yet is accepted');
layers.trip.open = true;
check(nav.restoring() === d, 'restoring() gives the journey the reload wants (Try again)');
layers.trip.open = false;
check(nav.restoring() === undefined, 'restoring() is undefined once Back has closed the trip layer');

// dropped: another trip is planned
layers.trip.open = true; layers.follow.open = true;
layers.trip.reopen!({ d });
nav.restoreDropped();
check(!layers.trip.open && !layers.follow.open && toasts.length === 0, 'restoreDropped() closes the trip and follow layers, no toast');
layers.trip.open = true;
check(nav.restoring() === undefined, 'restoreDropped() clears what was wanted');
layers.follow.open = true;
nav.restoreDropped();
check(layers.trip.open && layers.follow.open, 'restoreDropped() with nothing wanted leaves the entries (really following)');
layers.trip.open = false; layers.follow.open = false;

// a reload while following: the follow layer alone reopens
layers.follow.reopen!({ d });
layers.follow.open = true;
check(nav.restoring() === d, 'restoring() gives the followed journey with only the follow layer open');
nav.restoreDropped();

// restored(false): the journey is not offered any more
layers.trip.reopen!({ d });
layers.trip.open = true;
nav.restored(false);
check(toasts.length === 1 && /isn’t offered any more/.test(toasts[0]) && !layers.trip.open, 'restored(false) with a pending restore toasts and closes the trip');
nav.restored(false);
check(toasts.length === 1, 'restored(false) with none pending shows nothing');

// restored(true) while following: followed again, unless the trip ended a while ago (the app reopened hours later)
layers.follow.reopen!({ d });
layers.follow.open = true;
nav.restored(true);
check(followed === 1 && layers.follow.open, 'restored(true) follows the journey again');
tripEnd = Date.now() - 2 * 3600_000;
layers.follow.reopen!({ d });
nav.restored(true);
check(followed === 1 && !layers.follow.open, 'restored(true) of a trip that ended two hours ago opens it without following');

console.log(`${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
