// The follow camera is always easing. A tile arrives between two camera updates.
import assert from 'node:assert/strict';
import { mock } from 'node:test';
import { Mode } from '../src/kante-api.ts';
const app = new URL('../src/app/', import.meta.url);
const edge = 8531 / 16384 * 360 - 180;
const path: LngLat[] = [[edge - .001, 46.95], [edge, 46.95], [edge + .001, 46.95]];
const journeyRailParts = new WeakMap<LngLat[], { under: boolean }[]>();
const steps = [{ type: 'ride', path, stops: [], s: { legs: [{ line: { mode: Mode.TRAM } }] } }];
const feature = { properties: { kind: 'ride' } };
const events = new Map();
let scheduled: (() => void) | undefined, writes = 0, reads = 0, moving = true;
Object.assign(globalThis, { document: { getElementById: () => ({}) } });
Object.assign(globalThis, { window: { setTimeout: (fn: () => void) => { scheduled = fn; return 1; } } });
const tile = (key: string, features: ReturnType<typeof rail>[], z = 14) => ({ tileID: { canonical: {
  key, z, x: (key === 'first' ? 8530 : 8531) >> (14 - z), y: 5766 >> (14 - z) } },
  querySourceFeatures(out: ReturnType<typeof rail>[]) { reads++; out.push(...features); } });
const rail = (tunnel: boolean, coords: LngLat[]) => ({ properties: { class: 'rail', brunnel: tunnel ? 'tunnel' : '' },
  geometry: { type: 'LineString', coordinates: coords } });
const tiles = [tile('first', [rail(false, path.slice(0, 2))])];
const manager = { getRenderableIds: () => tiles.map((_, i) => i), getTileByID: (i: number) => tiles[i] };
const map = { on: (e: string, fn: () => void) => events.set(e, fn), getZoom: () => 16, isMoving: () => moving,
  style: { tileManagers: { 'base_v1.0.0': manager }, projection: {} },
  getBounds: () => ({ getWest: () => 7.43, getEast: () => 7.45, getSouth: () => 46.94, getNorth: () => 46.96 }),
  getSource: () => ({ setData: () => writes++ }), querySourceFeatures: () => tiles.flatMap(t => { const out: ReturnType<typeof rail>[] = []; t.querySourceFeatures(out); return out; }) };
// (the base map's sources that have tracks, src/app/map.ts: swisstopo's, and the one outside Switzerland once it is there)
const sources = [{ id: 'base_v1.0.0', outside: false }];
for (const [file, exports] of [['map.ts', { map, baseSources: () => sources }], ['state.ts', { journey: { steps } }],
  ['journey-steps.ts', { journeyRailParts, stepFeatures: () => [feature] }],
  ['../settings.ts', { SETTINGS: { prefs: () => ({ stations3dMap: true }), onChange: () => 0 } }]] as const) mock.module(new URL(file, app).href, { exports });
const { setRoute } = await import(new URL('journey-map.ts', app).href);
function flush() { const fn = scheduled; scheduled = undefined; fn?.(); }
setRoute([feature]); flush();
assert.equal(writes, 1, 'surface-only tiles leave the original route in place');
tiles.push(tile('next', [rail(true, path.slice(1))]));
events.get('sourcedata')({ sourceId: 'base_v1.0.0', tile: tiles[1] }); flush();
assert.ok(journeyRailParts.get(path)?.some(p => p.under), 'follow picks up the next tunnel while moving');
assert.equal(writes, 2);
moving = false;
events.get('moveend')(); flush();
assert.equal(reads, 2, 'settling reads neither tile again');
assert.equal(writes, 2, 'unchanged coverage leaves the route source alone');
tiles.push(tile('parent', [], 13));
events.get('sourcedata')({ sourceId: 'base_v1.0.0', tile: tiles[2] }); flush();
assert.equal(reads, 3, 'only the additional coverage is decoded');
assert.equal(writes, 2, 'new coverage with the same tunnel parts leaves the route source alone');
// ---- a ride outside Switzerland: its tunnel is read from the base map there (Berlin: no tile of swisstopo's) ----
const berlin: LngLat[] = [[13.41, 52.52], [13.411, 52.52], [13.412, 52.52]]; // (in tile 14/8802/5373)
steps[0] = { ...steps[0], path: berlin };
const outTiles = [{ tileID: { canonical: { key: 'berlin', z: 14, x: 8802, y: 5373 } }, querySourceFeatures(out: ReturnType<typeof rail>[]) { reads++; out.push(rail(false, berlin.slice(0, 2)), rail(true, berlin.slice(1))); } }];
(map.style.tileManagers as Record<string, unknown>).outside = { getRenderableIds: () => [0], getTileByID: () => outTiles[0] };
sources.push({ id: 'outside', outside: true });
events.get('sourcedata')({ sourceId: 'outside', tile: outTiles[0] }); flush();
assert.ok(journeyRailParts.get(berlin)?.some(p => p.under), 'a tunnel outside Switzerland is read from the outside base map\'s tile');
console.log('Journey tunnel refresh passed during continuous follow and after settling.');
