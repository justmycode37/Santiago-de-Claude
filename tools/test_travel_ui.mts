import assert from 'node:assert/strict';
import { nearbyServices } from '../src/nearby.ts';
import { rideStopLabel, stopZoom } from '../src/ride-overview.ts';
import { changedElsewhere, textKey, useBackend } from '../src/store.ts';

const dep = (time: number, headsign: string, cancelled = false) =>
  ({ time, headsign, cancelled, shown: { category: 'S', number: '1' } });
const board = [dep(9, 'Past'), dep(10, 'Bern', true), dep(11, 'Bern'), dep(12, 'Bern'), dep(13, 'Thun'), dep(14, 'Fribourg'), dep(15, 'Neuchâtel')];
assert.deepEqual([...nearbyServices(board, 10).values()].map(d => d.time), [10, 11, 13, 14]);
assert.deepEqual([...nearbyServices(board, 12).values()].map(d => d.time), [12, 13, 14, 15]);
assert.equal(nearbyServices(board, 16).size, 0);

const tram: LngLat[] = [[8.554, 47.377], [8.552, 47.375], [8.549, 47.377]];
const rail: LngLat[] = [[8.54, 47.378], [8.05, 47.39], [7.44, 46.948]];
assert.ok(stopZoom(rail, 0) <= 7, 'Keep train endpoints at regional scale');
assert.ok(stopZoom(tram, 0) > 9, 'Collapse stops that would overlap at regional scale');
assert.ok(stopZoom(tram, 1) > stopZoom(tram, 0), 'Show endpoints before the closely spaced calls');
assert.ok(stopZoom(tram, 1) <= 14, 'Reveal intermediate stops at city scale');
assert.ok(Number.isFinite(stopZoom([tram[0], tram[0], tram[2]], 1)));

assert.equal(rideStopLabel('Zürich, ETH', 'Zürich, Voltastrasse', 'Zürich, Platte'), 'Platte');
assert.equal(rideStopLabel('Zürich, ETH', 'Zürich, Voltastrasse'), 'Voltastrasse');
assert.equal(rideStopLabel('Bern, Bahnhof', 'Zürich, Bahnhof'), 'Zürich, Bahnhof');
assert.equal(rideStopLabel('Bern, Bahnhof', 'Bern, Bahnhof', 'Muri, Bahnhof'), 'Muri, Bahnhof');

// Load by address as this test project has no DOM types.
const { snapTo } = await import(new URL('../src/app/sheet-motion.ts', import.meta.url).href);
const pos = { low: 720, mid: 380, full: 60 };
assert.equal(snapTo(pos, 'low', 690, -.8), 'mid');
assert.equal(snapTo(pos, 'low', 106, -.8), 'full');
assert.equal(snapTo(pos, 'full', 80, .8), 'mid');
assert.equal(snapTo(pos, 'mid', 320, -.1), 'mid');
assert.equal(snapTo({ ...pos, mid: pos.low }, 'low', 700, -.8), 'full');

const values = new Map<string, string>();
useBackend({ getItem: k => values.get(k) ?? null, setItem: (k, v) => values.set(k, v), removeItem: k => values.delete(k) });
const main = textKey('theme');
main.set('dark');
Object.defineProperty(globalThis, 'location', { configurable: true, value: { pathname: '/Santiago-de-Claude/preview/' } });
const preview = textKey('theme');
assert.equal(preview.get(), null);
preview.set('light');
let changes = 0;
preview.onChange(() => changes++);
changedElsewhere(main.name);
assert.equal(changes, 0);
changedElsewhere(preview.name);
assert.equal(changes, 1);
assert.equal(main.get(), 'dark');
assert.equal(preview.get(), 'light');
console.log('Nearby services, zoom-dependent stop spacing, sheet gestures and preview settings passed.');
