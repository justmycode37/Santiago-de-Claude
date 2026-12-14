// A late tile, a moving camera, errors and cancellation must all leave one normal-sized map.
import assert from 'node:assert/strict';
import type { Map as LibreMap, StyleSpecification } from 'maplibre-gl';
import { renderSatellite } from '../src/app/satellite-reveal.ts';

let expanded = false, covered = false, loaded = false, moving = false, draws = 0;
const handlers = new Map<string, (e?: object) => void>();
const emit = (name: string, event?: object) => handlers.get(name)?.(event);
const map = {
  getContainer: () => ({ classList: {
    toggle: (_: string, on: boolean) => { expanded = on; },
    contains: () => expanded,
  } }),
  getCanvas: () => ({ after() { covered = true; } }),
  on: (name: string, fn: () => void) => handlers.set(name, fn),
  off: (name: string) => handlers.delete(name),
  resize() { assert.ok(covered); },
  redraw() {},
  loaded: () => true,
  areTilesLoaded: () => loaded,
  isMoving: () => moving,
  getSource: (id: string) => id === 'imagery',
  isSourceLoaded: () => loaded,
} as unknown as LibreMap;
Object.assign(globalThis, { document: { createElement: () => ({
  setAttribute() {},
  getContext: () => ({ drawImage() {} }),
  remove() { covered = false; },
}) } });
const load = async (): Promise<StyleSpecification> => ({ version: 8, sources: { imagery: { type: 'raster' } }, layers: [] });
function start() {
  const controller = new AbortController();
  const ready = renderSatellite(map, load, () => { draws++; }, controller.signal);
  return { controller, ready };
}
const clean = () => {
  assert.equal(handlers.size, 0);
  assert.ok(!covered && !expanded);
};
const late = start();
late.controller.abort();
await late.ready;
assert.equal(draws, 0);
clean();
const first = start();
await Promise.resolve();
assert.ok(covered && expanded);
emit('idle');
assert.ok(covered && expanded, 'a pending tile keeps the cover up');
loaded = true;
emit('idle');
await Promise.resolve();
assert.ok(!expanded && covered, 'restoring the canvas size needs another frame');
moving = true;
emit('render');
await first.ready;
clean();
const reversed = start();
await Promise.resolve();
reversed.controller.abort();
await reversed.ready;
clean();
const failed = start();
await Promise.resolve();
emit('error', { sourceId: 'other', error: new Error('unrelated') });
await Promise.resolve();
assert.ok(covered);
emit('error', { sourceId: 'imagery', error: new Error('tile failed') });
await assert.rejects(failed.ready, /tile failed/);
clean();
console.log('Satellite render coverage, cancellation and failure cleanup passed');
