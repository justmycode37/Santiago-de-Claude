// The follow camera is always easing. A tile arrives between two camera updates.
import assert from 'node:assert/strict';
import { mock } from 'node:test';
const app = new URL('../src/app/', import.meta.url);
const edge = 8531 / 16384 * 360 - 180;
const path: LngLat[] = [[edge - .001, 46.95], [edge, 46.95], [edge + .001, 46.95]];
const journeyRailParts = new WeakMap<LngLat[], { under: boolean }[]>();
const steps = [{ type: 'ride', path, stops: [], s: { legs: [{ line: { mode: 'tram' } }] } }];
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
for (const [file, exports] of [['map.ts', { map }], ['state.ts', { journey: { steps } }],
  ['journey-steps.ts', { journeyRailParts, stepFeatures: () => [feature] }]] as const) mock.module(new URL(file, app).href, { exports });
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
console.log('Journey tunnel refresh passed during continuous follow and after settling.');

const { stationPieces } = await import(new URL('route-stations.ts', app).href);
const points = [[0,0,0],[8,0,-1],[40,0,-1],[48,0,0]];
const segments = ['stairs','walk','stairs'].map((kind,i) => ({ kind, from: i, to: i+1 }));
const pieces = stationPieces([7,47], { points, steps: segments }, (level: number) => level*5);
const paths = pieces.filter((piece: { properties: { surface: string } }) => piece.properties.surface === 'path');
assert.equal(paths[0].properties.metres, .4, 'level landing covers the first 10% of the 8 m stair');
assert.equal(paths[0].properties.top, 5.14, 'landing retains the full modelled rise');
assert.ok(paths[0].properties.top > paths[1].properties.top);
assert.ok(paths.at(-1).properties.top > paths.at(-2).properties.top);
assert.ok(paths[0].properties.metres < paths.at(-1).properties.metres);
console.log('Station ribbon follows the descent and climb in travel order.');
