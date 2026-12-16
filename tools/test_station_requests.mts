// Tests engine station/departure/journey requests, quay-to-edge matching, and Line.color/textColor.
import assert from 'node:assert/strict';
import { mock } from 'node:test';
import { engineIdOf, engineIdsOf, stopKeyOf } from '../src/station-id.ts';
import { checkDeep, checkEq, pbCoord } from './dach-test-helpers.mts';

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

const { KANTE_BOARD } = (await import(new URL('../src/engine-departures.ts', import.meta.url).href)) as {
  KANTE_BOARD: { load(k: string | number, st: object): Promise<unknown[]>; stationId(k: string | number): string | null; station(k: string | number): Promise<{ name: string; mode: string; ll: [number, number]; edges: unknown[] } | null> };
};
const { KanteJourney, lineOf } = (await import(new URL('../src/engine-journey.ts', import.meta.url).href)) as {
  KanteJourney: { plans(from: [number, number], dest: { lngLat: [number, number]; kanteId?: string }): Promise<unknown> }; lineOf(l: object, to: string): object;
};
const st = { name: 'x', edges: [] }, drain = () => asked.splice(0).map((a) => a.at?.value), at = (lng: number, lat: number) => pbCoord([lng, lat]);

known = new Set(['st:Parentch:1:sloid:7000', 'st:ch:1:sloid:91187']);
for (const [k, want, msg] of [
  ['8507000', ['st:Parentch:1:sloid:7000'], 'Bern string UIC'], [8507000, ['st:Parentch:1:sloid:7000'], 'Bern numeric UIC'],
  ['8591187', ['st:Parentch:1:sloid:91187', 'st:ch:1:sloid:91187'], 'Swiss non-parent fallback'], ['8591187', ['st:ch:1:sloid:91187'], 'resolved remembered'],
  ['8500001', ['st:Parentch:1:sloid:1', 'st:ch:1:sloid:1'], 'unknown tries both'], ['8500001', [], 'unknown not re-asked'],
] as const) { assert.deepStrictEqual(await KANTE_BOARD.load(k, st), [], `${msg}: empty`); assert.deepStrictEqual(drain(), want, msg); }
assert.strictEqual(KANTE_BOARD.stationId('8591187'), 'st:ch:1:sloid:91187', 'stationId resolved');

known = new Set(['st:de:11000:900003201', 'st:at:49:1349', 'st:Parent8014586']);
for (const id of known) { await KANTE_BOARD.load(stopKeyOf(id), st); assert.deepStrictEqual(drain(), [id], `asks ${id}`); assert.strictEqual(KANTE_BOARD.stationId(stopKeyOf(id)), id, `stationId ${id}`); }
await KANTE_BOARD.load('st:de:08335:6554', st); assert.deepStrictEqual(drain(), ['st:de:08335:6554'], 'unknown DE asked once');

answers.set('st:Parent8014586', {
  station: { id: 'st:Parent8014586', name: 'Konstanz', pos: at(9.1773147, 47.6587524), modes: [1, 3] }, departures: [], topUps: [],
  quays: [{ id: '8014586', label: '', precision: 3, stationName: 'Konstanz', pos: at(9.1773147, 47.6587524), modes: [1, 3] }, { id: '8014586_gen:missingSLOID_pf:1', label: '1', precision: 2, stationName: 'Konstanz', pos: at(9.1773147, 47.6587524), modes: [1] }],
});
answers.set('st:at:49:1349', { departures: [], topUps: [], quays: [{ id: 'at:49:1349', label: '', precision: 3, stationName: 'Wien Hbf', pos: at(16.3759, 48.1853), modes: [1] }, { id: 'at:49:1349:0:1', label: '1', precision: 1, stationName: 'Wien Hbf', pos: at(16.377, 48.186), modes: [1] }] });
answers.set('st:de:11000:900003201', { departures: [], topUps: [], quays: [{ id: 'de:11000:900003201:2:8', label: '8', precision: 1, stationName: 'S+U Berlin Hauptbahnhof', pos: at(13.369, 52.525), modes: [2] }, { id: 'de:11000:900003201:2:9', label: '9', precision: 1, stationName: 'S+U Berlin Hauptbahnhof', pos: at(13.37, 52.5254), modes: [3] }] });

const kn = await KANTE_BOARD.station('st:Parent8014586'), askKn = drain();
const b1 = await KANTE_BOARD.load('st:Parent8014586', kn!), askCached = drain();
await KANTE_BOARD.load('st:Parent8014586', kn!);
const askFresh = drain(), wn = await KANTE_BOARD.station('st:at:49:1349'), bl = await KANTE_BOARD.station('st:de:11000:900003201'); drain();
const missKnown = await KANTE_BOARD.station('st:de:08335:6554'), askMissKnown = drain(), missUnk = await KANTE_BOARD.station('st:de:09162:6'), askMissUnk = drain();
answers.clear();
checkDeep([
  [kn, { name: 'Konstanz', mode: 'train', ll: [9.1773147, 47.6587524], edges: [] }, 'Konstanz'], [askKn, ['st:Parent8014586'], '1 req'], [b1, [], 'cached board'],
  [askCached, [], 'cached no req'], [askFresh, ['st:Parent8014586'], 'fresh req'], [wn, { name: 'Wien Hbf', mode: 'train', ll: [16.3759, 48.1853], edges: [] }, 'Wien'],
  [bl?.ll.map((v) => Math.round(v * 1e4) / 1e4), [13.3695, 52.5252], 'Berlin avg'], [askMissKnown, [], 'known-missing no req'], [askMissUnk, ['st:de:09162:6'], 'unknown once'],
]);
checkEq([[bl?.name, 'S+U Berlin Hauptbahnhof', 'Berlin name'], [bl?.mode, 'tram', 'Berlin mode'], [missKnown, null, 'known-missing null'], [missUnk, null, 'unknown null']]);

{
  const q = (id: string, label: string, precision = 1) => ({ id, label, precision, stationName: 'L', pos: at(8.31, 47.05), modes: [1] });
  const dep = (quayId: string, d: number, line: object = {}) => ({ quayId, dep: d, number: '1', headsign: 'X', line: { name: 'S1', category: 'S', mode: 1, operator: 'Y', ...line } });
  const ed = (key: string, ref: string, ids: string[]) => ({ key, ref, id: ids[0], ids, ll: [8.31, 47.05] });
  known.add('st:de:1:1');
  answers.set('st:de:1:1', {
    topUps: [], quays: [q('q5', '5'), q('q5ac', '5'), q('q4142', '41/42'), q('q41', '41'), q('new4142', '41/42'), q('q18', '18', 2), q('q7', '7')],
    departures: [dep('q5', 100), dep('q5ac', 200), dep('q4142', 300), dep('q41', 400), dep('new4142', 500), dep('q18', 600), dep('q7', 700, { color: 'e2002a', textColor: '#ffffff' }), dep('q7', 800, { color: '', textColor: '' }), dep('q7', 900, { color: 'red' })],
  });
  const board = (await KANTE_BOARD.load('st:de:1:1', { name: 'L', edges: [ed('5', '5', ['q5', 'q5ac', 'q5df']), ed('41', '41/42', ['q4142']), ed('41', '41', ['q41']), ed('7', '7', ['other7'])] })) as { edges: number[]; shown: { color?: string; textColor?: string } }[];
  const old = (await KANTE_BOARD.load('st:de:1:1', { name: 'L', edges: [{ key: '5', ll: [8.31, 47.05] }, { key: '41', ll: [8.31, 47.05] }, { key: '41', ll: [8.31, 47.05] }] })) as { edges: number[] }[];
  drain(); answers.clear();
  checkDeep([
    [board.slice(0, 7).map((d) => d.edges), [[0], [0], [1], [2], [1], [], [3]], 'quay/edge mapping'],
    [old.slice(0, 5).map((d) => d.edges), [[0], [0], [1, 2], [1, 2], [1, 2]], 'file stop key mapping'],
    [lineOf({ name: 'IC1', category: 'IC', mode: 1, operator: 'SBB' }, 'Chur'), { name: 'IC 1', category: 'IC', number: '1', operator: 'SBB', to: 'Chur' }, 'lineOf no colors'],
    [lineOf({ name: 'RJX 162', category: 'RJX', mode: 1, operator: 'ÖBB', color: '#E2002A', textColor: '' }, 'Wien Hbf'), { name: 'RJX 162', category: 'RJX', number: '162', operator: 'ÖBB', to: 'Wien Hbf', color: '#E2002A' }, 'lineOf hex color'],
  ]);
  checkEq([[board[6].shown.color, '#E2002A', 'hex color'], [board[6].shown.textColor, '#FFFFFF', 'hex textColor'], ['color' in board[0].shown, false, 'omitted'], ['color' in board[7].shown, false, 'empty'], ['color' in board[8].shown, false, 'non-hex']]);
}

known = new Set(['st:Parentch:1:sloid:3000', 'st:ch:1:sloid:91187', 'st:Parent8014586', 'st:de:11000:900003201', 'st:at:49:1349']);
const to = async (kanteId?: string) => (await KanteJourney.plans([7.44, 46.95], { lngLat: [8.54, 47.38], kanteId }), asked.splice(0).map((a) => a.to?.id));
for (const [id, want, label] of [
  ['st:Parentch:1:sloid:3000', ['st:Parentch:1:sloid:3000'], 'Zürich HB'], ['st:ch:1:sloid:91187', ['st:ch:1:sloid:91187'], 'Swiss non-parent'],
  ['st:Parent8014586', ['st:Parent8014586'], 'Konstanz UIC'], ['st:de:11000:900003201', ['st:de:11000:900003201'], 'Berlin Hbf'],
  ['st:at:49:1349', ['st:at:49:1349'], 'Wien'], ['st:8503000', ['st:Parentch:1:sloid:3000'], 'legacy st: UIC'],
  ['addr:123', [undefined], 'address'], ['poi:n1', [undefined], 'POI'], [undefined, [undefined], 'pin'],
  ['st:Parent8014586x', ['st:Parent8014586x', undefined], 'stale station retries coords'], ['st:de:08335:6554', ['st:de:08335:6554', undefined], 'unknown DE retries coords'],
] as [string | undefined, (string | undefined)[], string][]) assert.deepStrictEqual(await to(id), want, label);
console.log('station requests: ok');
