// Tests that a station is asked of the engine by the id the engine knows it by (stream H, docs/dach/app-identity.md):
// a Swiss stop exactly as before the app knew other countries (the requests byte for byte: the station's row, then
// the stop's own id where it has no parent row), a German or Austrian one by its own id, once; and a trip's end by
// the id kept with it, as it is. The engine is a recorder. Offline; exit code 1 on any failure.
//
//   node --experimental-test-module-mocks tools/test_station_requests.mts
import assert from 'node:assert/strict';
import { mock } from 'node:test';
import { engineIdOf, engineIdsOf, stopKeyOf } from '../src/station-id.ts';

type Asked = { at?: { case: string; value: string }; to?: { id?: string }; limit?: number; topUp?: number };
const asked: Asked[] = [];
/** The stations this engine has. */
let known = new Set<string>();
const refused = Object.assign(new Error('unknown station'), { reason: 'refused' });
/** The engine's no to a trip: it does not know the station ("unknown station st:…"), or it finds no route. */
const no = (id?: string) => Object.assign(new Error(id ? 'engine: unknown station ' + id : 'engine: no route'), { reason: 'refused', code: 3 });
const KANTE = {
  engineIdOf, engineIdsOf, stopKeyOf,
  failure: (e: { reason?: string }) => e?.reason ?? null,
  has: () => false,
  departures: async (req: Asked) => { asked.push(req); if (!known.has(req.at!.value)) throw refused; return { departures: [], quays: [], topUps: [] }; },
  plan: async (req: Asked) => { asked.push(req); throw no(req.to?.id && !known.has(req.to.id) ? req.to.id : undefined); },
};
mock.module(new URL('../src/engine.ts', import.meta.url).href, { exports: { KANTE } });
mock.module(new URL('../src/settings.ts', import.meta.url).href, { exports: { SETTINGS: { prefs: () => ({ walkKmh: 4.7, maxWalkMin: 15, extraChangeMin: 0 }), transportations: () => [] } } });
const { KANTE_BOARD }: { KANTE_BOARD: { load(key: string | number, st: object, edge?: number | null): Promise<unknown[]>; stationId(key: string | number): string | null } } =
  await import(new URL('../src/engine-departures.ts', import.meta.url).href);
const { KanteJourney }: { KanteJourney: { plans(from: [number, number], dest: { lngLat: [number, number]; kanteId?: string }): Promise<unknown> } } =
  await import(new URL('../src/engine-journey.ts', import.meta.url).href);
const st = { name: 'x', edges: [] };
const stations = () => asked.splice(0).map((a) => a.at?.value);

// ---- a Swiss stop's board, by its UIC number: as the app has always asked
known = new Set(['st:Parentch:1:sloid:7000', 'st:ch:1:sloid:91187']);
await KANTE_BOARD.load('8507000', st);
assert.deepEqual(stations(), ['st:Parentch:1:sloid:7000'], 'Bern: the station\'s row');
await KANTE_BOARD.load(8507000, st);
assert.deepEqual(stations(), ['st:Parentch:1:sloid:7000'], 'again (the number as a number): the same, once');
await KANTE_BOARD.load('8591187', st);
assert.deepEqual(stations(), ['st:Parentch:1:sloid:91187', 'st:ch:1:sloid:91187'], 'a stop without a parent row: its row asked first, then its own id');
await KANTE_BOARD.load('8591187', st);
assert.deepEqual(stations(), ['st:ch:1:sloid:91187'], 'known from then on');
assert.equal(KANTE_BOARD.stationId('8591187'), 'st:ch:1:sloid:91187', 'the widget is given the id the engine took');
assert.deepEqual(await KANTE_BOARD.load('8500001', st), [], 'a number the engine does not have: no departures');
assert.deepEqual(stations(), ['st:Parentch:1:sloid:1', 'st:ch:1:sloid:1']);
await KANTE_BOARD.load('8500001', st);
assert.deepEqual(stations(), [], 'and not asked for again');

// ---- a station outside Switzerland, by the engine's id of it: asked once, as it is
known = new Set(['st:de:11000:900003201', 'st:at:49:1349', 'st:Parent8014586']);
for (const id of [...known]) {
  await KANTE_BOARD.load(stopKeyOf(id), st);
  assert.deepEqual(stations(), [id], id);
  assert.equal(KANTE_BOARD.stationId(stopKeyOf(id)), id);
}
await KANTE_BOARD.load('st:de:08335:6554', st);
assert.deepEqual(stations(), ['st:de:08335:6554'], 'one the engine does not have: asked once (no Swiss second spelling)');

// ---- a trip to a station: the id kept with it goes as it is; an older spelling as the id the station has now
known = new Set(['st:Parentch:1:sloid:3000', 'st:ch:1:sloid:91187', 'st:Parent8014586', 'st:de:11000:900003201', 'st:at:49:1349']);
const to = async (kanteId?: string) => { await KanteJourney.plans([7.44, 46.95], { lngLat: [8.54, 47.38], kanteId }); return asked.splice(0).map((a) => a.to?.id); };
assert.deepEqual(await to('st:Parentch:1:sloid:3000'), ['st:Parentch:1:sloid:3000'], 'Zürich HB as the engine named it');
assert.deepEqual(await to('st:ch:1:sloid:91187'), ['st:ch:1:sloid:91187'], 'a stop without a parent row: as the engine named it, not respelled');
assert.deepEqual(await to('st:Parent8014586'), ['st:Parent8014586'], 'Konstanz by its number');
assert.deepEqual(await to('st:de:11000:900003201'), ['st:de:11000:900003201'], 'Berlin Hbf');
assert.deepEqual(await to('st:at:49:1349'), ['st:at:49:1349'], 'an Austrian station');
assert.deepEqual(await to('st:8503000'), ['st:Parentch:1:sloid:3000'], 'a number after "st:" (never an engine\'s id): the station it is');
assert.deepEqual(await to('addr:123'), [undefined], 'an address: by its position, no id');
assert.deepEqual(await to('poi:n1'), [undefined], 'a place: the same');
assert.deepEqual(await to(undefined), [undefined], 'a pin: the same');
// ---- a station kept under an id this engine does not have (another timetable's): asked by its id, then by its
//      position, which every kept place has
assert.deepEqual(await to('st:Parent8014586x'), ['st:Parent8014586x', undefined], 'an id the engine no longer has: the trip goes to the place');
assert.deepEqual(await to('st:de:08335:6554'), ['st:de:08335:6554', undefined], 'a German station on an engine that has only Switzerland: the same');
console.log('station requests: ok');
