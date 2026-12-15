// Tests engine station/departure/journey requests, quay-to-edge matching, and Line.color/textColor.
import assert from 'node:assert/strict';
import { mock } from 'node:test';
import { engineIdOf, engineIdsOf, stopKeyOf } from '../src/station-id.ts';

type Asked = { at?: { case: string; value: string }; to?: { id?: string } };
const asked: Asked[] = [], answers = new Map<string, object>();
let known = new Set<string>();
const err = (msg: string) => Object.assign(new Error(msg), { reason: 'refused', code: 3 });
const KANTE = {
  engineIdOf, engineIdsOf, stopKeyOf, failure: (e: { reason?: string }) => e?.reason ?? null, has: () => false,
  departures: async (r: Asked) => { asked.push(r); if (!known.has(r.at!.value)) throw err('unknown station'); return answers.get(r.at!.value) ?? { departures: [], quays: [], topUps: [] }; },
  plan: async (r: Asked) => { asked.push(r); throw err(r.to?.id && !known.has(r.to.id) ? 'engine: unknown station ' + r.to.id : 'engine: no route'); },
};
mock.module(new URL('../src/engine.ts', import.meta.url).href, { exports: { KANTE } });
mock.module(new URL('../src/settings.ts', import.meta.url).href, { exports: { SETTINGS: { prefs: () => ({ walkKmh: 4.7, maxWalkMin: 15, extraChangeMin: 0 }), transportations: () => [] } } });
const { KANTE_BOARD } = await import(new URL('../src/engine-departures.ts', import.meta.url).href) as {
  KANTE_BOARD: { load(k: string | number, st: object): Promise<unknown[]>; stationId(k: string | number): string | null; station(k: string | number): Promise<{ name: string; mode: string; ll: [number, number]; edges: unknown[] } | null> };
};
const { KanteJourney, lineOf } = await import(new URL('../src/engine-journey.ts', import.meta.url).href) as {
  KanteJourney: { plans(from: [number, number], dest: { lngLat: [number, number]; kanteId?: string }): Promise<unknown> }; lineOf(l: object, to: string): object;
};
const st = { name: 'x', edges: [] }, drain = () => asked.splice(0).map((a) => a.at?.value), at = (lng: number, lat: number) => ({ lonE7: Math.round(lng * 1e7), latE7: Math.round(lat * 1e7) });

known = new Set(['st:Parentch:1:sloid:7000', 'st:ch:1:sloid:91187']);
await KANTE_BOARD.load('8507000', st); assert.deepEqual(drain(), ['st:Parentch:1:sloid:7000']);
await KANTE_BOARD.load(8507000, st); assert.deepEqual(drain(), ['st:Parentch:1:sloid:7000']);
await KANTE_BOARD.load('8591187', st); assert.deepEqual(drain(), ['st:Parentch:1:sloid:91187', 'st:ch:1:sloid:91187']);
await KANTE_BOARD.load('8591187', st); assert.deepEqual(drain(), ['st:ch:1:sloid:91187']);
assert.equal(KANTE_BOARD.stationId('8591187'), 'st:ch:1:sloid:91187');
assert.deepEqual(await KANTE_BOARD.load('8500001', st), []); assert.deepEqual(drain(), ['st:Parentch:1:sloid:1', 'st:ch:1:sloid:1']);
await KANTE_BOARD.load('8500001', st); assert.deepEqual(drain(), []);

known = new Set(['st:de:11000:900003201', 'st:at:49:1349', 'st:Parent8014586']);
for (const id of known) { await KANTE_BOARD.load(stopKeyOf(id), st); assert.deepEqual(drain(), [id]); assert.equal(KANTE_BOARD.stationId(stopKeyOf(id)), id); }
await KANTE_BOARD.load('st:de:08335:6554', st); assert.deepEqual(drain(), ['st:de:08335:6554']);

answers.set('st:Parent8014586', { station: { id: 'st:Parent8014586', name: 'Konstanz', pos: at(9.1773147, 47.6587524), modes: [1, 3] }, departures: [], topUps: [],
  quays: [{ id: '8014586', label: '', precision: 3, stationName: 'Konstanz', pos: at(9.1773147, 47.6587524), modes: [1, 3] }, { id: '8014586_pf:1', label: '1', precision: 2, stationName: 'Konstanz', pos: at(9.1773147, 47.6587524), modes: [1] }] });
answers.set('st:at:49:1349', { departures: [], topUps: [], quays: [{ id: 'at:49:1349', label: '', precision: 3, stationName: 'Wien Hbf', pos: at(16.3759, 48.1853), modes: [1] }, { id: 'at:49:1349:0:1', label: '1', precision: 1, stationName: 'Wien Hbf', pos: at(16.377, 48.186), modes: [1] }] });
answers.set('st:de:11000:900003201', { departures: [], topUps: [], quays: [{ id: 'de:11000:900003201:2:8', label: '8', precision: 1, stationName: 'S+U Berlin Hauptbahnhof', pos: at(13.369, 52.525), modes: [2] }, { id: 'de:11000:900003201:2:9', label: '9', precision: 1, stationName: 'S+U Berlin Hauptbahnhof', pos: at(13.37, 52.5254), modes: [3] }] });
const kn = await KANTE_BOARD.station('st:Parent8014586');
assert.deepEqual(kn, { name: 'Konstanz', mode: 'train', ll: [9.1773147, 47.6587524], edges: [] }); assert.deepEqual(drain(), ['st:Parent8014586']);
assert.deepEqual(await KANTE_BOARD.load('st:Parent8014586', kn!), []); assert.deepEqual(drain(), []);
await KANTE_BOARD.load('st:Parent8014586', kn!); assert.deepEqual(drain(), ['st:Parent8014586']);
const wn = await KANTE_BOARD.station('st:at:49:1349'), bl = await KANTE_BOARD.station('st:de:11000:900003201');
assert.deepEqual([wn?.name, wn?.mode, wn?.ll, wn?.edges], ['Wien Hbf', 'train', [16.3759, 48.1853], []]);
assert.deepEqual([bl?.name, bl?.mode, bl?.ll.map((v) => Math.round(v * 1e4) / 1e4)], ['S+U Berlin Hauptbahnhof', 'tram', [13.3695, 52.5252]]);
drain(); assert.equal(await KANTE_BOARD.station('st:de:08335:6554'), null); assert.deepEqual(drain(), []);
assert.equal(await KANTE_BOARD.station('st:de:09162:6'), null); assert.deepEqual(drain(), ['st:de:09162:6']); answers.clear();

const q = (id: string, label: string, precision = 1) => ({ id, label, precision, stationName: 'L', pos: at(8.31, 47.05), modes: [1] });
const dep = (quayId: string, d: number, line: object = {}) => ({ quayId, dep: d, number: '1', headsign: 'X', line: { name: 'S1', category: 'S', mode: 1, operator: 'Y', ...line } });
known.add('st:de:1:1');
answers.set('st:de:1:1', { topUps: [], quays: [q('q5', '5'), q('q5ac', '5'), q('q4142', '41/42'), q('q41', '41'), q('new4142', '41/42'), q('q18', '18', 2), q('q7', '7')],
  departures: [dep('q5', 100), dep('q5ac', 200), dep('q4142', 300), dep('q41', 400), dep('new4142', 500), dep('q18', 600), dep('q7', 700, { color: 'e2002a', textColor: '#ffffff' }), dep('q7', 800, { color: '', textColor: '' }), dep('q7', 900, { color: 'red' })] });
const ed = (key: string, ref: string, ids: string[]) => ({ key, ref, id: ids[0], ids, ll: [8.31, 47.05] });
const board = await KANTE_BOARD.load('st:de:1:1', { name: 'L', edges: [ed('5', '5', ['q5', 'q5ac', 'q5df']), ed('41', '41/42', ['q4142']), ed('41', '41', ['q41']), ed('7', '7', ['other7'])] }) as { edges: number[]; shown: { color?: string; textColor?: string } }[];
assert.deepEqual(board.slice(0, 7).map((d) => d.edges), [[0], [0], [1], [2], [1], [], [3]]);
assert.deepEqual([board[6].shown.color, board[6].shown.textColor], ['#E2002A', '#FFFFFF']);
assert.ok(!('color' in board[0].shown) && !('color' in board[7].shown) && !('color' in board[8].shown));
const old = await KANTE_BOARD.load('st:de:1:1', { name: 'L', edges: [{ key: '5', ll: [8.31, 47.05] }, { key: '41', ll: [8.31, 47.05] }, { key: '41', ll: [8.31, 47.05] }] }) as { edges: number[] }[];
assert.deepEqual(old.slice(0, 5).map((d) => d.edges), [[0], [0], [1, 2], [1, 2], [1, 2]]); drain(); answers.clear();
assert.deepEqual(lineOf({ name: 'IC1', category: 'IC', mode: 1, operator: 'SBB' }, 'Chur'), { name: 'IC 1', category: 'IC', number: '1', operator: 'SBB', to: 'Chur' });
assert.deepEqual(lineOf({ name: 'RJX 162', category: 'RJX', mode: 1, operator: 'ÖBB', color: '#E2002A', textColor: '' }, 'Wien Hbf'), { name: 'RJX 162', category: 'RJX', number: '162', operator: 'ÖBB', to: 'Wien Hbf', color: '#E2002A' });

known = new Set(['st:Parentch:1:sloid:3000', 'st:ch:1:sloid:91187', 'st:Parent8014586', 'st:de:11000:900003201', 'st:at:49:1349']);
const to = async (kanteId?: string) => { await KanteJourney.plans([7.44, 46.95], { lngLat: [8.54, 47.38], kanteId }); return asked.splice(0).map((a) => a.to?.id); };
for (const [id, want] of [['st:Parentch:1:sloid:3000', ['st:Parentch:1:sloid:3000']], ['st:ch:1:sloid:91187', ['st:ch:1:sloid:91187']], ['st:Parent8014586', ['st:Parent8014586']],
  ['st:de:11000:900003201', ['st:de:11000:900003201']], ['st:at:49:1349', ['st:at:49:1349']], ['st:8503000', ['st:Parentch:1:sloid:3000']],
  ['addr:123', [undefined]], ['poi:n1', [undefined]], [undefined, [undefined]], ['st:Parent8014586x', ['st:Parent8014586x', undefined]], ['st:de:08335:6554', ['st:de:08335:6554', undefined]]] as [string | undefined, (string | undefined)[]][]) {
  assert.deepEqual(await to(id), want);
}
console.log('station requests: ok');
