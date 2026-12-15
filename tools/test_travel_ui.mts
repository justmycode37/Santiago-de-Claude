import assert from 'node:assert/strict';
import { nearbyServices } from '../src/nearby.ts';
import { overviewPath, rideStopLabel } from '../src/ride-overview.ts';
import { changedElsewhere, textKey, useBackend } from '../src/store.ts';

const dep = (time: number, headsign: string, cancelled = false) =>
  ({ time, headsign, cancelled, shown: { category: 'S', number: '1' } });
const board = [dep(9, 'Past'), dep(10, 'Bern', true), dep(11, 'Bern'), dep(12, 'Bern'), dep(13, 'Thun'), dep(14, 'Fribourg'), dep(15, 'Neuchâtel')];
assert.deepEqual([...nearbyServices(board, 10).values()].map(d => d.time), [10, 11, 13, 14]);
assert.deepEqual([...nearbyServices(board, 12).values()].map(d => d.time), [12, 13, 14, 15]);
assert.equal(nearbyServices(board, 16).size, 0);

const track: LngLat[] = [[7, 47], [7.01, 47.001], [7.02, 47], [7.03, 47], [7.04, 47.03], [7.05, 47]];
const stops = [track[0], track[2], track[5]];
const indices = [0, 2, 5];
assert.deepEqual(overviewPath(track, stops, indices), [track[0], track[2], track[4], track[5]], 'Keep stops and major bends');
const gps: LngLat = [7.025, 47];
assert.deepEqual(overviewPath([...track.slice(0, 3), gps], stops, indices).at(-1), gps);
assert.deepEqual(overviewPath([gps, ...track.slice(3)], stops, indices, 2), [gps, track[4], track[5]], 'Keep the progress cut and never reinsert a passed stop');
assert.equal(overviewPath(track, stops, undefined), track, 'Unmatched geometry stays intact');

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
console.log('Nearby services, schematic stop anchors, progress cuts and preview settings passed.');
