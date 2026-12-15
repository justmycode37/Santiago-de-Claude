// Tests engine station/departure/journey requests, quay-to-edge matching, and Line.color/textColor.
import assert from 'node:assert/strict';
import { mock } from 'node:test';
import { engineIdOf, engineIdsOf, stopKeyOf } from '../src/station-id.ts';

type Asked = { at?: { case: string; value: string }; to?: { id?: string } };
const asked: Asked[] = [];
const answers = new Map<string, object>();
let known = new Set<string>();
const err = (msg: string) => Object.assign(new Error(msg), { reason: 'refused', code: 3 });

const KANTE = {
  engineIdOf,
  engineIdsOf,
  stopKeyOf,
  failure: (e: { reason?: string }) => e?.reason ?? null,
  has: () => false,
  departures: async (r: Asked) => {
    asked.push(r);
    if (!known.has(r.at!.value)) throw err('unknown station');
    return answers.get(r.at!.value) ?? { departures: [], quays: [], topUps: [] };
  },
  plan: async (r: Asked) => {
    asked.push(r);
    throw err(r.to?.id && !known.has(r.to.id) ? 'engine: unknown station ' + r.to.id : 'engine: no route');
  },
};

mock.module(new URL('../src/engine.ts', import.meta.url).href, { exports: { KANTE } });
mock.module(new URL('../src/settings.ts', import.meta.url).href, {
  exports: {
    SETTINGS: {
      prefs: () => ({ walkKmh: 4.7, maxWalkMin: 15, extraChangeMin: 0 }),
      transportations: () => [],
    },
  },
});

const { KANTE_BOARD } = (await import(new URL('../src/engine-departures.ts', import.meta.url).href)) as {
  KANTE_BOARD: {
    load(k: string | number, st: object): Promise<unknown[]>;
    stationId(k: string | number): string | null;
    station(k: string | number): Promise<{ name: string; mode: string; ll: [number, number]; edges: unknown[] } | null>;
  };
};
const { KanteJourney, lineOf } = (await import(new URL('../src/engine-journey.ts', import.meta.url).href)) as {
  KanteJourney: { plans(from: [number, number], dest: { lngLat: [number, number]; kanteId?: string }): Promise<unknown> };
  lineOf(l: object, to: string): object;
};

const st = { name: 'x', edges: [] };
const drain = () => asked.splice(0).map((a) => a.at?.value);
const at = (lng: number, lat: number) => ({ lonE7: Math.round(lng * 1e7), latE7: Math.round(lat * 1e7) });

// ---- Swiss stop boards ----
known = new Set(['st:Parentch:1:sloid:7000', 'st:ch:1:sloid:91187']);
await KANTE_BOARD.load('8507000', st);
assert.deepStrictEqual(drain(), ['st:Parentch:1:sloid:7000'], 'Bern string UIC asks parent row');
await KANTE_BOARD.load(8507000, st);
assert.deepStrictEqual(drain(), ['st:Parentch:1:sloid:7000'], 'Bern numeric UIC asks parent row once');
await KANTE_BOARD.load('8591187', st);
assert.deepStrictEqual(
  drain(),
  ['st:Parentch:1:sloid:91187', 'st:ch:1:sloid:91187'],
  'Swiss stop without parent falls back to non-parent sloid',
);
await KANTE_BOARD.load('8591187', st);
assert.deepStrictEqual(drain(), ['st:ch:1:sloid:91187'], 'resolved non-parent Swiss stop remembered');
assert.strictEqual(KANTE_BOARD.stationId('8591187'), 'st:ch:1:sloid:91187', 'stationId exposes resolved id');
assert.deepStrictEqual(await KANTE_BOARD.load('8500001', st), [], 'unknown Swiss UIC returns empty departures');
assert.deepStrictEqual(drain(), ['st:Parentch:1:sloid:1', 'st:ch:1:sloid:1'], 'unknown Swiss UIC tries both forms');
await KANTE_BOARD.load('8500001', st);
assert.deepStrictEqual(drain(), [], 'unknown Swiss UIC not re-asked');

// ---- Non-Swiss station boards ----
known = new Set(['st:de:11000:900003201', 'st:at:49:1349', 'st:Parent8014586']);
for (const id of known) {
  await KANTE_BOARD.load(stopKeyOf(id), st);
  assert.deepStrictEqual(drain(), [id], `board load asks ${id} directly`);
  assert.strictEqual(KANTE_BOARD.stationId(stopKeyOf(id)), id, `stationId returns ${id}`);
}
await KANTE_BOARD.load('st:de:08335:6554', st);
assert.deepStrictEqual(drain(), ['st:de:08335:6554'], 'unknown German station asked once without Swiss fallback');

// ---- KANTE_BOARD.station() synthesis & board cache reuse ----
answers.set('st:Parent8014586', {
  station: { id: 'st:Parent8014586', name: 'Konstanz', pos: at(9.1773147, 47.6587524), modes: [1, 3] },
  departures: [],
  topUps: [],
  quays: [
    { id: '8014586', label: '', precision: 3, stationName: 'Konstanz', pos: at(9.1773147, 47.6587524), modes: [1, 3] },
    { id: '8014586_gen:missingSLOID_pf:1', label: '1', precision: 2, stationName: 'Konstanz', pos: at(9.1773147, 47.6587524), modes: [1] },
  ],
});
answers.set('st:at:49:1349', {
  departures: [],
  topUps: [],
  quays: [
    { id: 'at:49:1349', label: '', precision: 3, stationName: 'Wien Hbf', pos: at(16.3759, 48.1853), modes: [1] },
    { id: 'at:49:1349:0:1', label: '1', precision: 1, stationName: 'Wien Hbf', pos: at(16.377, 48.186), modes: [1] },
  ],
});
answers.set('st:de:11000:900003201', {
  departures: [],
  topUps: [],
  quays: [
    { id: 'de:11000:900003201:2:8', label: '8', precision: 1, stationName: 'S+U Berlin Hauptbahnhof', pos: at(13.369, 52.525), modes: [2] },
    { id: 'de:11000:900003201:2:9', label: '9', precision: 1, stationName: 'S+U Berlin Hauptbahnhof', pos: at(13.37, 52.5254), modes: [3] },
  ],
});

const kn = await KANTE_BOARD.station('st:Parent8014586');
assert.deepStrictEqual(kn, { name: 'Konstanz', mode: 'train', ll: [9.1773147, 47.6587524], edges: [] }, 'Konstanz synthesized from station field');
assert.deepStrictEqual(drain(), ['st:Parent8014586'], 'station() made one request');
assert.deepStrictEqual(await KANTE_BOARD.load('st:Parent8014586', kn!), [], 'load() consumes cached station() response');
assert.deepStrictEqual(drain(), [], 'cached response requires no second request');
await KANTE_BOARD.load('st:Parent8014586', kn!);
assert.deepStrictEqual(drain(), ['st:Parent8014586'], 'subsequent load() fetches afresh');

const wn = await KANTE_BOARD.station('st:at:49:1349');
assert.strictEqual(wn?.name, 'Wien Hbf', 'Wien name from precision-3 quay');
assert.strictEqual(wn?.mode, 'train', 'Wien mode');
assert.deepStrictEqual(wn?.ll, [16.3759, 48.1853], 'Wien position from precision-3 quay');
assert.deepStrictEqual(wn?.edges, [], 'Wien synthesized stop has empty edges');

const bl = await KANTE_BOARD.station('st:de:11000:900003201');
assert.strictEqual(bl?.name, 'S+U Berlin Hauptbahnhof', 'Berlin name from quays');
assert.strictEqual(bl?.mode, 'tram', 'Berlin mode from first quay');
assert.deepStrictEqual(
  bl?.ll.map((v) => Math.round(v * 1e4) / 1e4),
  [13.3695, 52.5252],
  'Berlin position averaged across edge quays',
);

drain();
assert.strictEqual(await KANTE_BOARD.station('st:de:08335:6554'), null, 'known-missing station returns null');
assert.deepStrictEqual(drain(), [], 'known-missing station triggers no request');
assert.strictEqual(await KANTE_BOARD.station('st:de:09162:6'), null, 'unknown station returns null');
assert.deepStrictEqual(drain(), ['st:de:09162:6'], 'unknown station asked once');
answers.clear();

// ---- Quay-to-edge matching & line colors ----
{
  const q = (id: string, label: string, precision = 1) => ({ id, label, precision, stationName: 'L', pos: at(8.31, 47.05), modes: [1] });
  const dep = (quayId: string, d: number, line: object = {}) => ({
    quayId,
    dep: d,
    number: '1',
    headsign: 'X',
    line: { name: 'S1', category: 'S', mode: 1, operator: 'Y', ...line },
  });
  known.add('st:de:1:1');
  answers.set('st:de:1:1', {
    topUps: [],
    quays: [q('q5', '5'), q('q5ac', '5'), q('q4142', '41/42'), q('q41', '41'), q('new4142', '41/42'), q('q18', '18', 2), q('q7', '7')],
    departures: [
      dep('q5', 100),
      dep('q5ac', 200),
      dep('q4142', 300),
      dep('q41', 400),
      dep('new4142', 500),
      dep('q18', 600),
      dep('q7', 700, { color: 'e2002a', textColor: '#ffffff' }),
      dep('q7', 800, { color: '', textColor: '' }),
      dep('q7', 900, { color: 'red' }),
    ],
  });
  const ed = (key: string, ref: string, ids: string[]) => ({ key, ref, id: ids[0], ids, ll: [8.31, 47.05] });
  const board = (await KANTE_BOARD.load('st:de:1:1', {
    name: 'L',
    edges: [ed('5', '5', ['q5', 'q5ac', 'q5df']), ed('41', '41/42', ['q4142']), ed('41', '41', ['q41']), ed('7', '7', ['other7'])],
  })) as { edges: number[]; shown: { color?: string; textColor?: string } }[];

  assert.deepStrictEqual(board.slice(0, 2).map((d) => d.edges), [[0], [0]], 'track and sector map to same dot edge');
  assert.deepStrictEqual(board.slice(2, 5).map((d) => d.edges), [[1], [2], [1]], '41/42 and 41 resolve distinctly by id and exact ref');
  assert.deepStrictEqual(board[5].edges, [], 'precision-2 quay matches no edge');
  assert.deepStrictEqual(board[6].edges, [3], 'exact ref matches track 7');
  assert.strictEqual(board[6].shown.color, '#E2002A', 'hex line color normalized');
  assert.strictEqual(board[6].shown.textColor, '#FFFFFF', 'hex textColor normalized');
  assert.strictEqual('color' in board[0].shown, false, 'omitted color not added');
  assert.strictEqual('color' in board[7].shown, false, 'empty color not added');
  assert.strictEqual('color' in board[8].shown, false, 'non-hex color ignored');

  const old = (await KANTE_BOARD.load('st:de:1:1', {
    name: 'L',
    edges: [{ key: '5', ll: [8.31, 47.05] }, { key: '41', ll: [8.31, 47.05] }, { key: '41', ll: [8.31, 47.05] }],
  })) as { edges: number[] }[];
  assert.deepStrictEqual(old.slice(0, 5).map((d) => d.edges), [[0], [0], [1, 2], [1, 2], [1, 2]], 'file stop without ids matches by key');
  drain();
  answers.clear();

  assert.deepStrictEqual(
    lineOf({ name: 'IC1', category: 'IC', mode: 1, operator: 'SBB' }, 'Chur'),
    { name: 'IC 1', category: 'IC', number: '1', operator: 'SBB', to: 'Chur' },
    'lineOf without colors',
  );
  assert.deepStrictEqual(
    lineOf({ name: 'RJX 162', category: 'RJX', mode: 1, operator: 'ÖBB', color: '#E2002A', textColor: '' }, 'Wien Hbf'),
    { name: 'RJX 162', category: 'RJX', number: '162', operator: 'ÖBB', to: 'Wien Hbf', color: '#E2002A' },
    'lineOf preserves valid hex color',
  );
}

// ---- Journey planning destination ids ----
known = new Set(['st:Parentch:1:sloid:3000', 'st:ch:1:sloid:91187', 'st:Parent8014586', 'st:de:11000:900003201', 'st:at:49:1349']);
const to = async (kanteId?: string) => {
  await KanteJourney.plans([7.44, 46.95], { lngLat: [8.54, 47.38], kanteId });
  return asked.splice(0).map((a) => a.to?.id);
};
const destCases: readonly [string | undefined, (string | undefined)[], string][] = [
  ['st:Parentch:1:sloid:3000', ['st:Parentch:1:sloid:3000'], 'Zürich HB engine id'],
  ['st:ch:1:sloid:91187', ['st:ch:1:sloid:91187'], 'Swiss non-parent engine id'],
  ['st:Parent8014586', ['st:Parent8014586'], 'Konstanz foreign UIC id'],
  ['st:de:11000:900003201', ['st:de:11000:900003201'], 'Berlin Hbf id'],
  ['st:at:49:1349', ['st:at:49:1349'], 'Wien id'],
  ['st:8503000', ['st:Parentch:1:sloid:3000'], 'legacy st: UIC normalized'],
  ['addr:123', [undefined], 'address goes by coordinates'],
  ['poi:n1', [undefined], 'POI goes by coordinates'],
  [undefined, [undefined], 'pin goes by coordinates'],
  ['st:Parent8014586x', ['st:Parent8014586x', undefined], 'stale station id retries by coordinates'],
  ['st:de:08335:6554', ['st:de:08335:6554', undefined], 'unknown German station retries by coordinates'],
];
for (const [id, want, label] of destCases) {
  assert.deepStrictEqual(await to(id), want, label);
}

console.log('station requests: ok');
