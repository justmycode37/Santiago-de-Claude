// Tests for a reload's journey while its trip is planned again (src/app/journey-nav.ts): what the trip and follow
// layers' reopen() leaves wanted, restoring() ("Try again" after an engine failure), restoreDropped() and
// restored(), and a saved journey opened (openSaved()). journey-nav.ts is imported as it is, with the parts of the
// page it imports stubbed; the Back stack (src/layers.ts) is a tiny fake that keeps each kind's reopen, an open
// flag and when it opened (top()). Offline; exit code 1 on any failure.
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
const marker: { remove(): void; setLngLat(): typeof marker; addTo(): void } = { remove: nothing, setLngLat: () => marker, addTo: nothing };

const toasts: string[] = [];
let shown: object | null = null; // the journey on show (shownJourney())
interface FakeLayer { open: boolean; at: number; opens: number; reopen?: (p: { d?: unknown }) => boolean; part?: { d?: unknown; h?: string } }
const layers: Record<string, FakeLayer> = {};
let seq = 0;
// (opened on top, or kept where it is when open already)
const openLayer = (name: string) => { const l = layers[name] ??= { open: false, at: 0, opens: 0 }; l.opens++; if (!l.open) l.at = ++seq; l.open = true; };
const top = () => Object.keys(layers).filter((k) => layers[k].open).sort((a, b) => layers[b].at - layers[a].at)[0] ?? null;
fake('../src/layers.ts', { LAYERS: { top, kind: (name: string, spec: { reopen?: (p: { d?: unknown }) => boolean }) => {
  const l: FakeLayer = layers[name] = { open: false, at: 0, opens: 0, reopen: spec.reopen };
  return { open: (p?: { d?: unknown; h?: string }) => { openLayer(name); l.part = p; }, closed: () => { l.open = false; }, close: () => { l.open = false; }, isOpen: () => l.open };
} } });
fake('../src/toast.ts', { showToast: (m: string) => toasts.push(m) });
fake('../src/engine.ts', { KANTE: {} });
fake('../src/engine-journey.ts', { ridesOf: () => '' });
fake('../src/app/map.ts', { map: { getZoom: () => 13, jumpTo: nothing } });
fake('../src/app/search.ts', { destMarker: marker, startMarker: marker });
/** The first fix of the visit: come at once, unless a test holds it. */
let located: Promise<void> = Promise.resolve();
fake('../src/app/location.ts', { userLngLat: null, whenLocated: () => located });
// (planning the trip opens its plan layer, as startJourney() does; false: refused)
let taken = true;
const vias: unknown[] = []; // (setVia(): the via station a trip planned again goes through)
fake('../src/app/trip-ends.ts', { chooseTrip: () => { if (taken) openLayer('plan'); return taken; }, setField: nothing, setFollowing: nothing, setPlanOpen: nothing,
  setVia: (v: unknown) => vias.push(v), showDestinationJourney: nothing });
fake('../src/app/routing.ts', { endJourney: nothing });
let followed = 0, tripEnd = Date.now() + 3600_000;
const calls = { showOptions: 0, startFollowing: 0 };
let options = 2; // (optionCount())
fake('../src/app/journey-actions.ts', { overview: nothing, shownJourney: () => shown, startFollowing: () => { followed++; calls.startFollowing++; } });
fake('../src/app/journey-steps.ts', { journeyEnd: () => tripEnd });
fake('../src/app/sheet.ts', { setDetent: nothing });
fake('../src/app/sheet-content.ts', { chosenOnboard: () => null, optionCount: () => options, showOptions: () => { calls.showOptions++; }, showPicked: nothing });
fake('../src/app/journey-copy.ts', { copyGone: nothing, copyLoaded: nothing, reopening: nothing }); // (the copy kept of its journey: test_journey_copy.mts)
fake('../src/app/state.ts', { journey: { options: null }, searchState: {}, ownEnds: () => ({}) });

// (imported by a URL tsc does not follow: the page modules behind it are checked with the DOM's types, not Node's)
const nav: { restoring(): { rides?: string } | undefined; restoreDropped(): void; restored(found: boolean): void;
  openSaved(s: object): void; planClosed(): void; viaDropped(): void } =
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
tripEnd = Date.now() + 3600_000;
calls.startFollowing = 0;

// a saved journey opened from the search (saved-journeys-ui.ts)
const saved = { from: { title: 'Bern', lngLat: [7.44, 46.95] }, to: { title: 'Thun', lngLat: [7.63, 46.75] }, mode: 'dep',
  at: 1e9, rides: 'ic|1', description: 'x' };
layers.trip.open = true;
nav.openSaved(saved);
check(!layers.trip.open && !!nav.restoring() && nav.restoring()!.rides !== 'ic|1', 'openSaved() closes the journey on show, wants the rides by their key');
(globalThis as { location?: object }).location = { href: 'https://example.ch/' }; // (its entry's link)
nav.planClosed(); // Back while it loads (endJourney())
shown = saved; // (what tripOpened() would open)
const tripOpens = layers.trip.opens;
nav.restored(true);
check(nav.restoring() === undefined && !layers.trip.open && layers.trip.opens === tripOpens && !layers.plan.open
  && calls.showOptions === 0 && calls.startFollowing === 0, 'Back while it loads: the late answer opens nothing');
nav.openSaved(saved);
nav.restored(true);
check(layers.trip.open && toasts.length === 1, 'found among several: opened over the trip list');
layers.trip.open = false;
options = 1;
nav.openSaved(saved);
nav.restored(true);
options = 2;
check(!layers.trip.open && toasts.length === 1, 'found, the only journey: no entry for it (Back closes the trip)');
nav.openSaved(saved);
openLayer('time'); // the time picker opened while it loads
nav.restored(true);
check(!layers.trip.open && top() === 'time', 'a layer opened while it loads: the late answer puts nothing above it');
layers.time.open = false;
shown = null;
layers.trip.open = false;
nav.openSaved(saved);
nav.restored(false);
check(toasts.length === 2 && !layers.trip.open, 'not offered any more: the list, with the toast');
taken = false; // both ends the same place
nav.openSaved(saved);
taken = true;
nav.restored(false);
check(nav.restoring() === undefined && toasts.length === 2, 'refused: nothing pending, no toast later');

// a reload of a trip through a via station: planned again through it; one without, through none
const olten = { title: 'Olten', lngLat: [7.9, 47.35], kanteId: 'st:olten', stayS: 600 };
const ends = { to: { title: 'Thun', lngLat: [7.63, 46.75] }, from: { title: 'Bern', lngLat: [7.44, 46.95] } };
layers.plan.reopen!({ d: { ...ends, via: olten } });
await Promise.resolve();
check(vias.at(-1) === olten, 'a plan reopened gets its via station back');
layers.plan.reopen!({ d: ends });
await Promise.resolve();
check(vias.at(-1) === null, 'a plan without one: none');

// a reload of a trip followed from "Your location", through a via, its first fix still to come: the via taken away
// (dropVia()) rewrites its entries and their address without it, and the trip is planned so
{
  located = new Promise(() => {});
  const v = { title: 'Pin', lngLat: [7.5, 47], stayS: 900 };
  const pd = { ...ends, from: null, origin: { ll: [7.44, 46.95], label: 'Your location' }, via: v, query: { mode: 'dep', date: '', time: '' } };
  const fd = { from: ends.from, to: ends.to, mode: 'dep', at: 1800000000, rides: 'x', via: v };
  layers.plan.open = true; layers.follow.open = true;
  layers.plan.reopen!({ d: pd });
  layers.follow.reopen!({ d: fd });
  await Promise.resolve();
  nav.viaDropped();
  const p = layers.plan.part as { d?: { via?: unknown; shared?: unknown }; h?: string }, f = layers.follow.part as { d?: { via?: unknown }; h?: string };
  const fh = (await import(new URL('../src/shared-journey.ts', import.meta.url).href)).readSharedJourney(`#${f?.h}`);
  check(!!p && !p.d?.via && !p.h && !!f && !f.d?.via && !!fh && !fh.via && !(nav.restoring() as { via?: unknown } | undefined)?.via,
    `before the first fix: the plan's entry, the followed one's and its address without it (${JSON.stringify(p?.d?.via)} ${f?.h})`);
  // (the entry as read is left as it was, a copy rewritten: the Back stack sees it change, also with no journey's
  // address to tell it by: a list reloaded)
  check(pd.via === v && p?.d !== pd, 'the entry read not changed in place: its rewrite is seen as a change');
  located = Promise.resolve();
}

console.log(`${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
