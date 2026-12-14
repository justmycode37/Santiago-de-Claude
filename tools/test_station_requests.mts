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
/** What this engine answers for a station's departures, where it is not an empty board. */
const answers = new Map<string, object>();
/** The engine's no to a trip: it does not know the station ("unknown station st:…"), or it finds no route. */
const no = (id?: string) => Object.assign(new Error(id ? 'engine: unknown station ' + id : 'engine: no route'), { reason: 'refused', code: 3 });
const KANTE = {
  engineIdOf, engineIdsOf, stopKeyOf,
  failure: (e: { reason?: string }) => e?.reason ?? null,
  has: () => false,
  departures: async (req: Asked) => { asked.push(req); if (!known.has(req.at!.value)) throw refused; return answers.get(req.at!.value) ?? { departures: [], quays: [], topUps: [] }; },
  plan: async (req: Asked) => { asked.push(req); throw no(req.to?.id && !known.has(req.to.id) ? req.to.id : undefined); },
};
mock.module(new URL('../src/engine.ts', import.meta.url).href, { exports: { KANTE } });
mock.module(new URL('../src/settings.ts', import.meta.url).href, { exports: { SETTINGS: { prefs: () => ({ walkKmh: 4.7, maxWalkMin: 15, extraChangeMin: 0 }), transportations: () => [] } } });
const { KANTE_BOARD }: { KANTE_BOARD: { load(key: string | number, st: object, edge?: number | null): Promise<unknown[]>; stationId(key: string | number): string | null;
  station(key: string | number): Promise<{ name: string; mode: string; ll: [number, number]; edges: unknown[] } | null> } } =
  await import(new URL('../src/engine-departures.ts', import.meta.url).href);
const { KanteJourney, lineOf }: { KanteJourney: { plans(from: [number, number], dest: { lngLat: [number, number]; kanteId?: string }): Promise<unknown> }; lineOf(line: object, to: string): object } =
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

// ---- a station the app has no platforms of, as the engine's answer describes it: one request, which is its board too
{
  const at = (lng: number, lat: number) => ({ lonE7: Math.round(lng * 1e7), latE7: Math.round(lat * 1e7) });
  // (as the reference engine answers for Konstanz: the station, its own stop, and platforms it places at the station)
  answers.set('st:Parent8014586', { station: { id: 'st:Parent8014586', name: 'Konstanz', pos: at(9.1773147, 47.6587524), modes: [1, 3] }, departures: [], topUps: [],
    quays: [{ id: '8014586', label: '', precision: 3, stationName: 'Konstanz', pos: at(9.1773147, 47.6587524), modes: [1, 3] },
      { id: '8014586_gen:missingSLOID_pf:1', label: '1', precision: 2, stationName: 'Konstanz', pos: at(9.1773147, 47.6587524), modes: [1] }] });
  // (an engine that says nothing of the station itself: its own stop says where it is; without one, its boarding points)
  answers.set('st:at:49:1349', { departures: [], topUps: [], quays: [{ id: 'at:49:1349', label: '', precision: 3, stationName: 'Wien Hbf', pos: at(16.3759, 48.1853), modes: [1] },
    { id: 'at:49:1349:0:1', label: '1', precision: 1, stationName: 'Wien Hbf', pos: at(16.3770, 48.1860), modes: [1] }] });
  answers.set('st:de:11000:900003201', { departures: [], topUps: [], quays: [{ id: 'de:11000:900003201:2:8', label: '8', precision: 1, stationName: 'S+U Berlin Hauptbahnhof', pos: at(13.3690, 52.5250), modes: [2] },
    { id: 'de:11000:900003201:2:9', label: '9', precision: 1, stationName: 'S+U Berlin Hauptbahnhof', pos: at(13.3700, 52.5254), modes: [3] }] });
  const konstanz = await KANTE_BOARD.station('st:Parent8014586');
  assert.deepEqual(konstanz, { name: 'Konstanz', mode: 'train', ll: [9.1773147, 47.6587524], edges: [] }, 'Konstanz: the answer\'s own station; no platform made up for it');
  assert.deepEqual(stations(), ['st:Parent8014586'], 'one request');
  assert.deepEqual(await KANTE_BOARD.load('st:Parent8014586', konstanz!), [], 'its board opens from that answer');
  assert.deepEqual(stations(), [], '... without asking again');
  await KANTE_BOARD.load('st:Parent8014586', konstanz!);
  assert.deepEqual(stations(), ['st:Parent8014586'], 'the next time it is asked afresh');
  const wien = await KANTE_BOARD.station('st:at:49:1349');
  assert.deepEqual([wien?.name, wien?.mode, wien?.ll, wien?.edges], ['Wien Hbf', 'train', [16.3759, 48.1853], []], 'Wien: where its own stop is');
  const berlin = await KANTE_BOARD.station('st:de:11000:900003201');
  assert.deepEqual([berlin?.name, berlin?.mode, berlin?.ll.map((v) => Math.round(v * 1e4) / 1e4)], ['S+U Berlin Hauptbahnhof', 'tram', [13.3695, 52.5252]], 'Berlin: the middle of its boarding points, the first of its modes');
  stations();
  assert.equal(await KANTE_BOARD.station('st:de:08335:6554'), null, 'one the engine does not have: none');
  assert.deepEqual(stations(), [], '(known not to be there: not asked again)');
  assert.equal(await KANTE_BOARD.station('st:de:09162:6'), null);
  assert.deepEqual(stations(), ['st:de:09162:6'], 'asked once');
  answers.clear();
}

// ---- a station of the engine's tiles: its edges are the engine's own boarding points, so a departure's quay is found
//      by its id (a sector part: the track's one dot), else by its name as the timetable writes it ("41/42" is no "41")
{
  const at = (lng: number, lat: number) => ({ lonE7: Math.round(lng * 1e7), latE7: Math.round(lat * 1e7) });
  const quay = (id: string, label: string, precision = 1) => ({ id, label, precision, stationName: 'L', pos: at(8.31, 47.05), modes: [1] });
  const dep = (quayId: string, dep: number, line: object = {}) => ({ quayId, dep, number: '1', headsign: 'X', line: { name: 'S1', category: 'S', mode: 1, operator: 'Y', ...line } });
  known.add('st:de:1:1');
  answers.set('st:de:1:1', { topUps: [], quays: [quay('q5', '5'), quay('q5ac', '5'), quay('q4142', '41/42'), quay('q41', '41'), quay('new4142', '41/42'), quay('q18', '18', 2), quay('q7', '7')],
    departures: [dep('q5', 100), dep('q5ac', 200), dep('q4142', 300), dep('q41', 400), dep('new4142', 500), dep('q18', 600), dep('q7', 700, { color: 'e2002a', textColor: '#ffffff' }), dep('q7', 800, { color: '', textColor: '' }), dep('q7', 900, { color: 'red' })] });
  const edge = (key: string, ref: string, ids: string[]) => ({ key, ref, id: ids[0], ids, ll: [8.31, 47.05] });
  const tileStop = { name: 'L', edges: [edge('5', '5', ['q5', 'q5ac', 'q5df']), edge('41', '41/42', ['q4142']), edge('41', '41', ['q41']), edge('7', '7', ['other7'])] };
  const board = await KANTE_BOARD.load('st:de:1:1', tileStop) as { edges: number[]; shown: { color?: string; textColor?: string } }[];
  assert.deepEqual(board.slice(0, 2).map((d) => d.edges), [[0], [0]], 'a track and its sector part: the track\'s one edge');
  assert.deepEqual(board.slice(2, 5).map((d) => d.edges), [[1], [2], [1]], '"41/42" and "41": each its own edge, by id, and by the name as written for a boarding point the tile has not yet');
  assert.deepEqual(board[5].edges, [], 'a track the engine places at the station: on no edge');
  assert.deepEqual(board[6].edges, [3], 'a name the same as written: that edge');
  // the line's own colours, where the engine gives them (Line.color, Line.text_color: not in the API yet)
  assert.deepEqual([board[6].shown.color, board[6].shown.textColor], ['#E2002A', '#FFFFFF'], 'a line\'s colours as the engine gives them');
  assert.ok(!('color' in board[0].shown) && !('color' in board[7].shown) && !('color' in board[8].shown), 'none given, empty, or no colour: nothing added (the app\'s tables say it)');
  // a Swiss stop of the file: edges without ids, matched as ever (both "41" edges share a quay named "41/42" by its key)
  const fileStop = { name: 'L', edges: [{ key: '5', ll: [8.31, 47.05] }, { key: '41', ll: [8.31, 47.05] }, { key: '41', ll: [8.31, 47.05] }] };
  const old = await KANTE_BOARD.load('st:de:1:1', fileStop) as { edges: number[] }[];
  assert.deepEqual(old.slice(0, 5).map((d) => d.edges), [[0], [0], [1, 2], [1, 2], [1, 2]], 'a stop of the file: by the key, as it always was');
  stations();
  answers.clear();
  // a ride's line: the same
  assert.deepEqual(lineOf({ name: 'IC1', category: 'IC', mode: 1, operator: 'SBB' }, 'Chur'), { name: 'IC 1', category: 'IC', number: '1', operator: 'SBB', to: 'Chur' }, 'a line without colours: as it has always been read');
  assert.deepEqual(lineOf({ name: 'RJX 162', category: 'RJX', mode: 1, operator: 'ÖBB', color: '#E2002A', textColor: '' }, 'Wien Hbf'),
    { name: 'RJX 162', category: 'RJX', number: '162', operator: 'ÖBB', to: 'Wien Hbf', color: '#E2002A' }, 'a line with the engine\'s colour: kept with it');
}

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
