// Tests for src/holidays.ts (the engine's holidays: areas by a grid, their days) and the public holidays of
// src/opening-hours.ts by where a place is. Offline: the engine's answer is a fixture in its shape (kante.v1.Holidays).
//
//   node tools/test_holidays.mts
import assert from 'node:assert/strict';
import { dayNumber, holidayAreasAt, holidayKind, readHolidays, useHolidays } from '../src/holidays.ts';
import { openState } from '../src/opening-hours.ts';

let n = 0;
const test = (name: string, fn: () => void) => { fn(); n++; console.log(`  ok    ${name}`); };
const day = (iso: string) => new Date(iso + 'T00:00:00Z');
const d = (iso: string) => dayNumber(day(iso));
const span = (from: string, to = from, part = false) => ({ fromDay: d(from), toDay: d(to), part });

// Four areas on a grid of 1° cells from 7° E, 46° N (8 × 6): Zürich in its cell, Ticino south of it, Bavaria round
// München, Saxony round Dresden, and a cell on the border of Bavaria and Saxony.
const ZH = 0, TI = 1, BY = 2, SN = 3;
const sets = [[], [ZH], [TI], [BY], [SN], [BY, SN]];
const cells = new Array(8 * 6).fill(0);
const put = (lng: number, lat: number, set: number) => { cells[(lat - 46) * 8 + (lng - 7)] = set; };
put(8, 47, 1); put(8, 46, 2); put(11, 48, 3); put(13, 51, 4); put(12, 50, 5);
const runs: number[] = [];
for (const c of cells) { if (runs.length && runs[runs.length - 2] === c) runs[runs.length - 1]++; else runs.push(c, 1); }
const wire = {
  firstDay: d('2026-01-01'), lastDay: d('2027-12-31'),
  areas: [
    { code: 'CH-ZH', name: 'Zürich', public: [span('2026-05-01'), span('2026-08-01')], school: [span('2026-07-11', '2026-08-15')] },
    { code: 'CH-TI', name: 'Ticino', public: [span('2026-06-29'), span('2026-08-01')], school: [] },
    { code: 'DE-BY', name: 'Bayern', public: [span('2026-06-04'), span('2026-08-15', '2026-08-15', true)], school: [span('2026-08-03', '2026-09-14')] },
    { code: 'DE-SN', name: 'Sachsen', public: [span('2026-06-04', '2026-06-04', true), span('2026-10-31')], school: [span('2026-07-04', '2026-08-14', true)] },
  ],
  grid: { west: 7, south: 46, step: 1, cols: 8, rows: 6, runs, sets: sets.map((areas) => ({ areas })) },
};

test('not known yet: no areas, and every day maybe a holiday', () => {
  useHolidays(null);
  assert.equal(holidayAreasAt([8.54, 47.38]), null);
  assert.equal(holidayKind(day('2026-11-25'), null), 'some');
  assert.equal(openState('Mo-Fr 08:00-18:00; PH off', new Date('2026-11-25T10:00:00Z'), [8.54, 47.38]), null, 'holiday hours that differ: not said');
  assert.equal(openState('Mo-Fr 08:00-18:00', new Date('2026-11-25T10:00:00Z'), [8.54, 47.38])?.open, true, 'without holiday hours: as ever');
});

test('the engine\'s answer read: the cells from their runs, and a broken one refused', () => {
  const h = readHolidays(wire);
  assert.ok(h);
  assert.equal(h.cells.length, 48);
  assert.equal(h.cells[(47 - 46) * 8 + 1], 1);
  assert.equal(readHolidays({ ...wire, grid: { ...wire.grid, runs: [0, 47] } }), null, 'one cell short');
  assert.equal(readHolidays({ ...wire, grid: { ...wire.grid, sets: [{ areas: [] }, { areas: [9] }] } }), null, 'an area that is not there');
  assert.equal(readHolidays({ ...wire, grid: undefined }), null);
  useHolidays(h);
});

test('a place\'s areas: its cell\'s, both on a border, every one elsewhere', () => {
  assert.deepEqual(holidayAreasAt([8.54, 47.38]), [ZH], 'Zürich');
  assert.deepEqual(holidayAreasAt([8.95, 46.0]), [TI], 'Lugano');
  assert.deepEqual(holidayAreasAt([11.575, 48.137]), [BY], 'München');
  assert.deepEqual(holidayAreasAt([12.5, 50.5]), [BY, SN], 'a cell on the border');
  assert.deepEqual(holidayAreasAt([10.5, 49.5]), [ZH, TI, BY, SN], 'in no area: any of them');
  assert.deepEqual(holidayAreasAt([20, 60]), [ZH, TI, BY, SN], 'off the grid');
  assert.deepEqual(holidayAreasAt(), [ZH, TI, BY, SN], 'no place');
});

test('a day at a place: in the whole of each area, in part, or not', () => {
  const at = (iso: string, ll?: LngLat, school = false) => holidayKind(day(iso), holidayAreasAt(ll), school);
  assert.equal(at('2026-10-31', [13.737, 51.05]), 'all', 'Reformation Day in Dresden');
  assert.equal(at('2026-10-31', [11.575, 48.137]), '', '…not in München');
  assert.equal(at('2026-10-31', [12.5, 50.5]), 'some', '…on the border: in one of its areas');
  assert.equal(at('2026-06-04', [11.575, 48.137]), 'all', 'Corpus Christi in Bavaria');
  assert.equal(at('2026-06-04', [13.737, 51.05]), 'some', '…in parts of Saxony');
  assert.equal(at('2026-08-15', [11.575, 48.137]), 'some', 'Assumption: in part of Bavaria');
  assert.equal(at('2026-08-01', [8.54, 47.38]), 'all', '1 August in Zürich');
  assert.equal(at('2026-08-01'), 'some', '…without a place: not in Germany');
  assert.equal(at('2026-05-01', [8.54, 47.38]), 'all');
  assert.equal(at('2026-05-01', [8.95, 46.0]), '', 'Labour Day: Zürich\'s, not Ticino\'s');
  assert.equal(at('2026-11-25', [8.54, 47.38]), '', 'an ordinary day');
  assert.equal(at('2028-01-03', [8.54, 47.38]), 'some', 'a day the holidays loaded do not have: not known');
  assert.equal(at('2026-08-10', [11.575, 48.137], true), 'all', 'school holidays in Bavaria');
  assert.equal(at('2026-08-10', [13.737, 51.05], true), 'some', '…for some school types in Saxony');
  assert.equal(at('2026-09-20', [11.575, 48.137], true), '');
});

test('opening hours: "PH off" follows the place\'s state or canton', () => {
  const hours = 'Mo-Sa 08:00-20:00; PH off';
  const reformation = new Date('2026-10-31T10:00:00Z'); // a Saturday
  assert.equal(openState(hours, reformation, [13.737, 51.05])?.open, false, 'Dresden: closed on Reformation Day');
  assert.equal(openState(hours, reformation, [11.575, 48.137])?.open, true, 'München: open');
  assert.equal(openState(hours, reformation, [12.5, 50.5]), null, 'on the border: not said');
  const labour = new Date('2026-05-01T10:00:00Z'); // a Friday
  assert.equal(openState(hours, labour, [8.54, 47.38])?.open, false, 'Zürich on 1 May: closed');
  assert.equal(openState(hours, labour, [8.95, 46.0])?.open, true, 'Lugano: open');
  assert.equal(openState(hours, labour), null, 'no place: a holiday in some areas, not said');
});

console.log(`\n${n} passed`);
