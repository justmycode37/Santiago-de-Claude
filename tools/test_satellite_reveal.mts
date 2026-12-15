// A late tile, a moving camera, errors and cancellation must all leave one normal-sized map.
import assert from 'node:assert/strict';
import type { Map as LibreMap, StyleSpecification } from 'maplibre-gl';
import { renderSatellite } from '../src/app/satellite-reveal.ts';

let expanded = false, covered = false, loaded = false, moving = false, draws = 0;
let reduced = false, fadeDuration = 0, stopped = false;
let fade: { onfinish?: () => void; cancel: () => void; finish: () => void };
const handlers = new Map<string, (e?: object) => void>();
const emit = (name: string, event?: object) => handlers.get(name)?.(event);
const map = {
  getContainer: () => ({ classList: {
    toggle: (_: string, on: boolean) => { expanded = on; },
    contains: () => expanded,
    remove: (name: string) => assert.equal(name, 'satellite-loading'),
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
Object.assign(globalThis, { matchMedia: () => ({ matches: reduced }), document: { createElement: () => ({
  style: {},
  setAttribute() {},
  getContext: () => ({ drawImage() {} }),
  animate(keyframes: { opacity: number[] }, options: { duration: number }) {
    assert.ok(covered && !expanded && loaded, 'only fade once the normal-sized render is ready');
    assert.deepEqual(keyframes.opacity, [1, 0]);
    fadeDuration = options.duration;
    stopped = false;
    fade = { cancel() { stopped = true; }, finish() { fade.onfinish!(); } };
    return fade;
  },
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
assert.ok(covered && fadeDuration >= 1000, 'the previous frame stays in place for a slow dissolve');
assert.ok(!handlers.has('render') && !handlers.has('idle'), 'additional frames do not restart the fade');
emit('movestart', {});
assert.ok(covered, 'automatic map updates do not interrupt the fade');
emit('movestart', { originalEvent: {} });
assert.ok(!covered, 'a pan releases the frozen frame');
await first.ready;
clean();
reduced = true;
const interrupted = start();
await Promise.resolve();
emit('idle');
await Promise.resolve();
emit('idle');
assert.ok(covered && fadeDuration <= 200, 'reduced motion uses a short dissolve');
interrupted.controller.abort();
await interrupted.ready;
assert.ok(stopped, 'reversing during the fade stops the animation');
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
