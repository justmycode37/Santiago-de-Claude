// Tests for src/holidays.ts and the holidays of src/opening-hours.ts outside Switzerland: Germany's states, Austria,
// and a place's state from the grid of stops (src/holiday-grid-data.ts). Offline.
//
//   node tools/test_holidays.mts
import assert from 'node:assert/strict';
import { austrianHoliday, germanHoliday, holidayCodesAt, holidayKind, readGrid, swissHoliday, useHolidayGrid } from '../src/holidays.ts';
import { HOLIDAY_GRID } from '../src/holiday-grid-data.ts';
import { openState, publicHoliday } from '../src/opening-hours.ts';

let n = 0;
const test = (name: string, fn: () => void) => { fn(); n++; console.log(`  ok    ${name}`); };
const day = (iso: string) => new Date(iso + 'T00:00:00Z');
const BY = 9, SN = 14, TH = 16, BE = 11;

test('Switzerland: as before, also without a place', () => {
  assert.equal(publicHoliday(day('2026-08-01')), 'all');
  assert.equal(publicHoliday(day('2026-12-26')), 'some');
  assert.equal(swissHoliday(day('2026-05-14')), 'all', 'Ascension');
  assert.equal(holidayKind(day('2026-06-04'), 'C'), 'some', 'Corpus Christi: some cantons');
  assert.equal(holidayCodesAt(), 'C');
  assert.equal(holidayCodesAt([8.54, 47.38]), 'C', 'the app covering Switzerland alone: Swiss, wherever');
});

test('Germany: national days, and the states\' own', () => {
  assert.equal(germanHoliday(day('2026-10-03'), BY), true, 'German Unity Day');
  assert.equal(germanHoliday(day('2026-04-03'), BE), true, 'Good Friday');
  assert.equal(germanHoliday(day('2026-10-31'), SN), true, 'Reformation Day in Saxony');
  assert.equal(germanHoliday(day('2026-10-31'), BY), false);
  assert.equal(germanHoliday(day('2026-06-04'), BY), true, 'Corpus Christi in Bavaria');
  assert.equal(germanHoliday(day('2026-06-04'), SN), 'part', '…in parts of Saxony');
  assert.equal(germanHoliday(day('2026-11-18'), SN), true, 'Day of Repentance and Prayer');
  assert.equal(germanHoliday(day('2026-11-18'), TH), false);
  assert.equal(germanHoliday(day('2026-08-15'), BY), 'part', 'Assumption: Bavaria\'s Catholic towns');
  assert.equal(germanHoliday(day('2026-03-08'), BE), true, 'Women\'s Day in Berlin');
  assert.equal(germanHoliday(day('2026-08-01'), BY), false, 'not the Swiss national day');
  assert.equal(holidayKind(day('2026-10-31'), 'n'), 'all');
  assert.equal(holidayKind(day('2026-10-31'), 'in'), 'some', 'a cell on the border of Bavaria and Saxony');
  assert.equal(holidayKind(day('2026-10-31'), 'i'), '');
});

test('Austria: the same everywhere', () => {
  for (const d of ['2026-01-06', '2026-04-06', '2026-06-04', '2026-10-26', '2026-12-08']) assert.equal(austrianHoliday(day(d)), true, d);
  for (const d of ['2026-04-03', '2026-08-01', '2026-10-31']) assert.equal(austrianHoliday(day(d)), false, d);
});

useHolidayGrid(readGrid(HOLIDAY_GRID));
test('a place\'s state from the grid of stops', () => {
  const at = (ll: LngLat) => holidayCodesAt(ll);
  assert.equal(at([11.575, 48.137]), 'i', 'München: Bavaria');
  assert.equal(at([13.737, 51.05]), 'n', 'Dresden: Saxony');
  assert.equal(at([8.682, 50.11]), 'f', 'Frankfurt: Hessen');
  assert.equal(at([16.372, 48.208]), 'A', 'Wien');
  assert.equal(at([11.4, 47.263]), 'A', 'Innsbruck');
  assert.equal(at([8.54, 47.378]), 'C', 'Zürich');
  assert.ok(at([7.59, 47.56]).includes('C') && at([7.59, 47.56]).includes('h'), `Basel: Switzerland or Baden-Württemberg (${at([7.59, 47.56])})`);
  assert.ok(at([13.405, 52.52]).includes('k'), 'Berlin');
});

test('opening hours: "PH off" follows the place\'s state', () => {
  const reformation = new Date('2026-10-31T10:00:00Z'); // a Saturday
  const hours = 'Mo-Sa 08:00-20:00; PH off';
  assert.equal(openState(hours, reformation, [13.737, 51.05])?.open, false, 'Dresden: closed on Reformation Day');
  assert.equal(openState(hours, reformation, [11.575, 48.137])?.open, true, 'München: open');
  const swissDay = new Date('2026-08-01T10:00:00Z');
  assert.equal(openState(hours, swissDay, [11.575, 48.137])?.open, true, 'München on 1 August: open');
  assert.equal(openState(hours, swissDay, [8.54, 47.378])?.open, false, 'Zürich on 1 August: closed');
  assert.equal(openState(hours, swissDay)?.open, false, 'no place: Swiss, as before');
});

console.log(`\n${n} passed`);
