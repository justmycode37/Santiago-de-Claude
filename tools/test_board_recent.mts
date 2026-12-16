// src/engine-departures.ts: a stop's board loaded in the last minute (KANTE_BOARD.recent()), shown at once when the
// stop is tapped again or another of its edges. The engine is stubbed. Exit code 1 on any failure.
//
//   node --experimental-test-module-mocks tools/test_board_recent.mts
import assert from 'node:assert/strict';
import { mock } from 'node:test';
import { Mode, QuayPrecision, coord } from '../src/kante-api.ts';

// a stop with two edges, A and B, 30 m apart; the engine's board has one departure from each, and A's own quay
// (asked by itself when an edge has few departures on the board) one more
const st = { name: 'Here', edges: [{ key: 'A', ll: [7.44, 46.95] as LngLat }, { key: 'B', ll: [7.4404, 46.95] as LngLat }] };
const now = Math.floor(Date.now() / 1000);
const dep = (quayId: string, seq: number, inMin: number) => ({ quayId, tripId: 't' + seq, serviceDate: '20261209', seq, dep: now + inMin * 60,
  cancelled: false, live: false, headsign: 'There', number: '', line: { mode: Mode.BUS, category: 'B', name: String(seq), operator: '' } });
const quays = [{ id: 'qA', label: 'A', precision: QuayPrecision.EDGE, pos: coord(st.edges[0].ll) },
  { id: 'qB', label: 'B', precision: QuayPrecision.EDGE, pos: coord(st.edges[1].ll) }];
let asked = 0, quaysAsked = 0;
// an engine with "departures-top-up" (topUps: true) gives each quay's own next ones in the board's answer
let topUps = false;
// and later a cancelled departure (from B, planned from A)
let cancelled = false;
const KANTE = {
  stationIdOf: (uic: string | number) => `st:${uic}`,
  failure: () => null,
  has: (f: string) => topUps && f === 'departures-top-up',
  departures: async (req: { at: { case: string; value: string }; topUp?: number }) => {
    asked++;
    if (req.at.case === 'quay') { quaysAsked++; return { departures: req.at.value === 'qA' ? [dep('qA', 3, 30)] : [], quays }; }
    const given = req.topUp ? [{ quayId: 'qA', departures: [dep('qA', 3, 30)] }, { quayId: 'qB', departures: [] }] : [];
    const more = cancelled ? [{ ...dep('qB', 4, 9), cancelled: true, plannedLabel: 'A' }] : [];
    return { departures: [dep('qA', 1, 5), dep('qB', 2, 7), ...more], quays, topUps: given };
  },
};
mock.module(new URL('../src/engine.ts', import.meta.url).href, { exports: { KANTE } });
// (by its URL: it is the page's, typed against the DOM, which the tools' type check has not got)
type Board = { tripId: string; edges: number[]; label: string; cancelled: boolean; plannedLabel?: string }[];
const { KANTE_BOARD }: { KANTE_BOARD: {
  load(uic: number, stop: typeof st, edge?: number | null): Promise<Board>;
  recent(uic: number, stop: typeof st, edge?: number | null): Board | null;
  recentAt(uic: number, edge?: number | null): number | null;
} } = await import(new URL('../src/engine-departures.ts', import.meta.url).href);
const titles = (b: { tripId: string }[] | null) => (b ? b.map((d) => d.tripId).join(' ') : null);

assert.equal(KANTE_BOARD.recent(8500001, st, 0), null, 'nothing loaded yet: no board to show');
const a = await KANTE_BOARD.load(8500001, st, 0);
assert.equal(titles(a), 't1 t2 t3', "edge A's board: the stop's, and A's own next one");
asked = 0;
assert.equal(titles(KANTE_BOARD.recent(8500001, st, 0)), 't1 t2 t3', 'A again: its board as loaded');
assert.equal(titles(KANTE_BOARD.recent(8500001, st, 1)), 't1 t2', "B: the stop's board, without A's own");
assert.equal(titles(KANTE_BOARD.recent(8500001, st, null)), 't1 t2', 'the whole stop: the same');
assert.deepEqual(KANTE_BOARD.recent(8500001, st, 1)!.map((d) => d.edges), [[0], [1]], 'each departure on its edge');
assert.equal(KANTE_BOARD.recent(8500002, st, 0), null, 'another stop: none');
assert.equal(asked, 0, 'recent() asks the engine nothing');

const real = Date.now;
// when it was asked: the real time of the answer, not the time it is looked at (a caller shows the age by it)
const answered = KANTE_BOARD.recentAt(8500001, 0)!;
assert.ok(answered <= real() && real() - answered < 5000, 'recentAt(): when the board was asked');
assert.equal(KANTE_BOARD.recentAt(8500002, 0), null, 'another stop: none');
Date.now = () => real() + 45000;
try {
  assert.equal(KANTE_BOARD.recentAt(8500001, 0), answered, '45 s later it is still the time it was asked');
} finally { Date.now = real; }
Date.now = () => real() + 61000;
try {
  assert.equal(KANTE_BOARD.recentAt(8500001, 0), null, 'a minute later: none');
  assert.equal(KANTE_BOARD.recent(8500001, st, 0), null, 'a minute later: none');
  assert.equal(KANTE_BOARD.recent(8500001, st, 1), null, 'for no edge');
} finally { Date.now = real; }
// the same board in one answer from an engine with the feature: no quay asked by itself
topUps = true;
asked = 0; quaysAsked = 0;
assert.equal(titles(await KANTE_BOARD.load(8500001, st, 0)), 't1 t2 t3', "edge A's board, its own from the board's answer");
assert.deepEqual([asked, quaysAsked], [1, 0], 'one call');
asked = 0;
assert.equal(titles(await KANTE_BOARD.load(8500001, st, null)), 't1 t2', 'the whole stop: none of its quays');

// a cancelled departure stays on the board, marked (the card says so); each one has its boarding point's name, and a
// moved one the name of the one planned
cancelled = true;
const c = await KANTE_BOARD.load(8500003, st, null);
assert.equal(titles(c), 't1 t2 t4', 'the cancelled one is on the board');
assert.deepEqual(c.map((d) => d.cancelled), [false, false, true], 'marked cancelled');
assert.deepEqual(c.map((d) => d.label), ['A', 'B', 'B'], "each with its quay's name");
assert.deepEqual(c.map((d) => d.plannedLabel), [undefined, undefined, 'A'], 'the moved one with the one planned');
console.log('board recent: all passed');
