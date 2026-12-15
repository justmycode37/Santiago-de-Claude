// Tests for the bridges' WebGL layer (src/app/bridge-layer.ts) as the bridges are found again while their meshes are
// still being made: a bridge with an old mesh is drawn with it until all in view are made, one new to the view is
// drawn at once, and found again and again before they are all made (following a vehicle) the old meshes are no more
// than one a bridge (none left on the GPU, no deck drawn twice). The module is imported as it is, with the map, the
// bridges' finding and shaping and WebGL stubbed. Offline; exit code 1 on any failure.
//
//   node --experimental-test-module-mocks tools/test_bridge_layer.mts
import { mock } from 'node:test';

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };

const APP = new URL('../src/app/', import.meta.url);
const [major, minor] = process.versions.node.split('.').map(Number);
const hasExports = major > 25 || (major === 25 && minor >= 9) || (major === 24 && minor >= 15);
const shape = (exports: Record<string, unknown>) => (hasExports ? { exports } : { namedExports: exports }) as Parameters<typeof mock.module>[1];
const fake = (file: string, exports: Record<string, unknown>) => mock.module(new URL(file, APP).href, shape(exports));
const nothing = () => {};

type B = { cls: string; pts: [number, number][]; box: [number, number, number, number] };
let layer: { onAdd(m: unknown, g: unknown): void; prerender(g: unknown): void; render(g: unknown, a: unknown): void } | null = null;
const map = {
  getBounds: () => ({ getWest: () => 8, getSouth: () => 47, getEast: () => 9, getNorth: () => 48 }),
  getCenter: () => ({ lng: 8.5, lat: 47.4 }), triggerRepaint: nothing, on: nothing,
  getSource: () => ({}), getLayer: () => undefined, getLayersOrder: () => [],
  addLayer: (l: typeof layer) => { layer = l; },
};
mock.module('maplibre-gl', shape({ MercatorCoordinate: { fromLngLat: () => ({ meterInMercatorCoordinateUnits: () => 1 }) } }));
fake('map.ts', { map });
fake('terrain.ts', { overDraped: () => undefined });
fake('ghost-layer.ts', { LAYER: 'ghost' });
fake('../theme.ts', { currentTheme: () => 'light' });
fake('buildings.ts', {
  LAYER: 'buildings', LIT: '', LOOKS: { light: { wall: [1, 1, 1], roof: [1, 1, 1] } }, RISE_MS: 450, ease: (x: number) => x,
  eye: () => ({ east: 0, north: 0, up: 0 }), mul: nothing, program: () => ({ p: {}, u: {} }), risen: () => 1,
});
/** The bridges found, and those whose meshes may be made (the rest are left for a later frame). */
let found: B[] = [];
const ready = new Set<B>(), made = new Map<B, object>();
fake('bridge-3d.ts', {
  anyBridges: () => true, BRIDGE_CLASSES: ['rail'], collected: () => found, startBridges: nothing,
  meshOf: (_v: unknown, b: B) => {
    if (!made.has(b) && ready.has(b)) made.set(b, { origin: b.pts[0], data: new Float32Array(4), tris: 3, lines: 0 });
    return made.get(b);
  },
});
fake('vehicle-3d.ts', { BRIDGE_ZOOM: 14, drawBridgesWith: nothing, view3D: () => ({}) });

// WebGL: the vertex arrays alive, and which a frame draws
let nextVao = 0, drawn: number[] = [];
const alive = new Set<number>();
let bound = -1;
const gl = new Proxy({
  isContextLost: () => false,
  createVertexArray: () => { const v = ++nextVao; alive.add(v); return v; },
  deleteVertexArray: (v: number) => { alive.delete(v); },
  bindVertexArray: (v: number | null) => { bound = v ?? -1; },
  drawArrays: (mode: string) => { if (mode === 'TRIANGLES') drawn.push(bound); },
  TRIANGLES: 'TRIANGLES', LINES: 'LINES',
} as Record<string | symbol, unknown>, { get: (t, k) => (k in t ? t[k] : nothing) });

const L = await import(new URL('bridge-layer.ts', APP).href) as { startBridgeLayer(): void };
L.startBridgeLayer();
layer!.onAdd(map, gl);
/** One frame: the vertex arrays it draws. */
const frame = () => { drawn = []; layer!.prerender(gl); layer!.render(gl, { defaultProjectionData: { mainMatrix: new Float64Array(16) } }); return drawn; };
const bridge = (x: number): B => ({ cls: 'rail', pts: [[x, 47.5], [x + 0.001, 47.5]], box: [x, 47.5, x + 0.001, 47.5] });

const a1 = bridge(8.1), b1 = bridge(8.2);
found = [a1, b1]; ready.add(a1); ready.add(b1);
const first = frame();
check(first.length === 2, 'two bridges, two meshes drawn');

// found again (new objects): a's new mesh not made yet, b's made, c new to the view
const a2 = bridge(8.1), b2 = bridge(8.2), c2 = bridge(8.3);
found = [a2, b2, c2]; ready.add(b2); ready.add(c2);
const second = frame();
check(second.length === 3, `three decks drawn, none twice (${second.length})`);
check(second.includes(first[0]) && second.includes(first[1]), "a's and b's old meshes drawn while a's new one is not made");
check(second.some((v) => !first.includes(v)), 'c, which had no old mesh, drawn at once');

// found again and again before a's is made: its old mesh kept, the half-made ones let go or kept as old (one a bridge)
for (let i = 0; i < 20; i++) {
  const a = bridge(8.1), b = bridge(8.2), c = bridge(8.3);
  found = [a, b, c]; ready.add(b); ready.add(c);
  frame();
}
const busy = frame();
check(busy.length === 3, `still three decks drawn (${busy.length})`);
check(alive.size <= 6, `no more than two meshes a bridge on the GPU (${alive.size})`);

// a's made at last: the new ones only, the old let go
for (const b of found) ready.add(b);
const done = frame();
check(done.length === 3 && alive.size === 3, `all made: three drawn, three on the GPU (${done.length}, ${alive.size})`);

// a bridge found again grown (a tile more of it), then found again before all are made: one old deck of it, not the
// grown one's and the short one's both
const span = (x0: number, x1: number): B => ({ cls: 'rail', pts: [[x0, 47.5], [x1, 47.5]], box: [x0, 47.5, x1, 47.5] });
found = [span(8.4, 8.401)]; ready.add(found[0]);
frame();
found = [span(8.4, 8.402), bridge(8.6)]; ready.add(found[0]); // (8.6 never made: the rebuild goes on)
frame();
found = [span(8.4, 8.402), bridge(8.6)]; ready.add(found[0]);
const grown = frame();
check(grown.length === 1, `the grown bridge drawn once (${grown.length})`);
check(alive.size === 2, `its newest old mesh and its new one on the GPU, the short one let go (${alive.size})`);

// another grown, then at once shrunk back before all are made: still one old deck of it
found = [span(8.7, 8.701), bridge(8.6)]; ready.add(found[0]);
frame();
found = [span(8.7, 8.702), bridge(8.6)]; ready.add(found[0]);
frame();
found = [span(8.7, 8.701), bridge(8.6)]; ready.add(found[0]);
const shrunk = frame();
check(shrunk.length === 1, `the shrunk bridge drawn once (${shrunk.length})`);

console.log(`\n${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
