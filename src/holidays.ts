// ---- Public holidays: Switzerland's cantons (as the app always had them), Germany's states and Austria, by where a
//      place is (docs/regions.md, "Public holidays"). src/opening-hours.ts asks whether a day is one at a place, to read
//      "PH off" and the like.
//
// Where a place is: a 0.1-degree grid made from the timetables' stops (tools/build_holiday_grid.py; a German stop's
// DHID names its state), loaded only once the app covers Germany or Austria. A cell on a border has both sides; a
// cell without stops takes the cells round it (up to two cells, about 15 to 20 km). The answer is 'all' when the day
// is a holiday in every region the place may be in, 'some' when in one of them, '' in none, so a place whose state
// is not known is careful: nothing is said on a day that is a holiday in some states only. Without a place, and with
// Switzerland alone, everything is as it was: Switzerland's holidays. ----
import { load } from './lazy.ts';
import { coveredCountries } from './stop-region.ts';

export type HolidayKind = 'all' | 'some' | '';

/** Easter Sunday of a year, as [month (0 = January), day] (Gregorian calendar). */
export function easter(y: number): [number, number] {
  const a = y % 19, b = Math.floor(y / 100), c = y % 100;
  const h = (19 * a + b - Math.floor(b / 4) - Math.floor((b - Math.floor((b + 8) / 25) + 1) / 3) + 15) % 30;
  const l = (32 + 2 * (b % 4) + 2 * Math.floor(c / 4) - h - (c % 4)) % 7;
  const m = Math.floor((a + 11 * h + 22 * l) / 451);
  const n = h + l - 7 * m + 114;
  return [Math.floor(n / 31) - 1, (n % 31) + 1];
}
/** The day as month * 100 + day (January = 1), and its distance in days from Easter Sunday. */
function dayOf(date: Date) {
  const y = date.getUTCFullYear(), month = date.getUTCMonth(), day = date.getUTCDate();
  const [em, ed] = easter(y);
  return { y, month, day, key: (month + 1) * 100 + day, em, ed, fromEaster: Math.round((Date.UTC(y, month, day) - Date.UTC(y, em, ed)) / 86400000) };
}

// ---- Switzerland (C) ----
/** Fixed holidays as month * 100 + day (January = 1): everywhere in Switzerland, and in some cantons. */
const CH_EVERYWHERE = new Set([101, 801, 1225]);
const CH_SOMEWHERE = new Set([102, 106, 301, 319, 501, 623, 629, 815, 922, 925, 1101, 1208, 1226, 1231]);
/**
 * Days from Easter Sunday: Good Friday, Easter Sunday and Monday, Whit Sunday and Monday, Corpus Christi (Ascension,
 * +39, is everywhere). The Sundays are holidays by some cantons' laws, and a place open on Sundays may close on them.
 */
const CH_BY_EASTER = [-2, 0, 1, 49, 50, 60];
/**
 * Whether a day is a public holiday in Switzerland: 'all' in every canton, 'some' in at least one (the fixed days,
 * those counted from Easter, Näfelser Fahrt, the Jeûne genevois, the federal fast and its Monday), '' in none.
 */
export function swissHoliday(date: Date): HolidayKind {
  const { y, month, day, key, em, ed, fromEaster } = dayOf(date);
  if (CH_EVERYWHERE.has(key)) return 'all';
  if (fromEaster === 39) return 'all';
  if (CH_SOMEWHERE.has(key) || CH_BY_EASTER.includes(fromEaster)) return 'some';
  const firstSunday = (m: number) => 1 + (7 - new Date(Date.UTC(y, m, 1)).getUTCDay()) % 7;
  const firstThursday = (m: number) => 1 + (11 - new Date(Date.UTC(y, m, 1)).getUTCDay()) % 7;
  // Näfelser Fahrt (Glarus): April's first Thursday, a week later when that is Maundy Thursday
  const fahrt = firstThursday(3);
  if (month === 3 && day === (em === 3 && ed - 3 === fahrt ? fahrt + 7 : fahrt)) return 'some';
  // Jeûne genevois: the Thursday after September's first Sunday; the federal fast: its third Sunday, and the Monday after
  if (month === 8 && [4, 14, 15].includes(day - firstSunday(8))) return 'some';
  return '';
}

// ---- Austria (A): the same everywhere (the states' patron saints' days are not public holidays) ----
const AT_FIXED = new Set([101, 106, 501, 815, 1026, 1101, 1208, 1225, 1226]);
const AT_BY_EASTER = [1, 39, 50, 60]; // Easter Monday, Ascension, Whit Monday, Corpus Christi
export const austrianHoliday = (date: Date): boolean => {
  const { key, fromEaster } = dayOf(date);
  return AT_FIXED.has(key) || AT_BY_EASTER.includes(fromEaster);
};

// ---- Germany: the states by their AGS number, 1 Schleswig-Holstein … 16 Thüringen (a … p in the grid) ----
const SH = 1, HH = 2, NI = 3, HB = 4, NW = 5, HE = 6, RP = 7, BW = 8, BY = 9, SL = 10, BE = 11, BB = 12, MV = 13, SN = 14, ST = 15, TH = 16;
const DE_FIXED = new Set([101, 501, 1003, 1225, 1226]);
const DE_BY_EASTER = [-2, 1, 39, 50]; // Good Friday, Easter Monday, Ascension, Whit Monday
/** The holidays of some states: where it is one in all of the state, and where in parts of it (by town). */
const DE_STATES: { key?: number; fromEaster?: number; states: number[]; part?: number[] }[] = [
  { key: 106, states: [BW, BY, ST] },
  { key: 308, states: [BE, MV] }, // International Women's Day
  { fromEaster: 0, states: [BB] }, // Easter Sunday and Whit Sunday, by Brandenburg's law
  { fromEaster: 49, states: [BB] },
  { fromEaster: 60, states: [BW, BY, HE, NW, RP, SL], part: [SN, TH] }, // Corpus Christi
  { key: 808, states: [], part: [BY] }, // Augsburger Hohes Friedensfest (Augsburg)
  { key: 815, states: [SL], part: [BY] }, // Assumption (Bavaria's Catholic towns)
  { key: 920, states: [TH] }, // World Children's Day
  { key: 1031, states: [BB, MV, SN, ST, TH, HB, HH, NI, SH] }, // Reformation Day
  { key: 1101, states: [BW, BY, NW, RP, SL] },
];
/** Whether a day is a public holiday in German state `state`: in all of it (true), in parts ('part'), or not. */
export function germanHoliday(date: Date, state: number): boolean | 'part' {
  const { y, month, day, key, fromEaster } = dayOf(date);
  if (DE_FIXED.has(key) || DE_BY_EASTER.includes(fromEaster)) return true;
  // Day of Repentance and Prayer (Saxony): the Wednesday before 23 November
  if (state === SN && month === 10 && day >= 16 && day <= 22 && new Date(Date.UTC(y, month, day)).getUTCDay() === 3) return true;
  for (const h of DE_STATES) {
    if (h.key !== undefined ? h.key !== key : h.fromEaster !== fromEaster) continue;
    if (h.states.includes(state)) return true;
    if (h.part?.includes(state)) return 'part';
  }
  return false;
}

// ---- A place's regions ----
const STATE_CODES = 'abcdefghijklmnop';
/** Every code: a place whose region is not known may be in any of them. */
const ANYWHERE = 'CA' + STATE_CODES;
/** Whether the day is a holiday in the region of `code`: in all of it, in parts, or not ('x', another country: not
 *  known, never said). */
function holidayIn(code: string, date: Date): boolean | 'part' {
  if (code === 'C') { const k = swissHoliday(date); return k === 'all' ? true : k === 'some' ? 'part' : false; }
  if (code === 'A') return austrianHoliday(date);
  const state = STATE_CODES.indexOf(code) + 1;
  return state ? germanHoliday(date, state) : false;
}
/** Whether a day is a public holiday at a place that may be in any of the regions `codes` (as holidayCodesAt() gives
 *  them; 'C', Switzerland, by default): 'all' in each, 'some' in at least one or in parts, '' in none. */
export function holidayKind(date: Date, codes = 'C'): HolidayKind {
  let all = codes.length > 0, any = false;
  for (const code of codes) {
    const v = holidayIn(code, date);
    if (v !== true) all = false;
    if (v) any = true;
  }
  return all ? 'all' : any ? 'some' : '';
}

interface Grid { west: number; south: number; step: number; cols: number; rows: number; cells: string[] }
let grid: Grid | null = null;
let loading: Promise<void> | null = null;
/** The grid as tools/build_holiday_grid.py writes it: runs of a cell's codes ("." none), a count after a run. */
export function readGrid(g: { west: number; south: number; step: number; cols: number; rows: number; cells: string }): Grid {
  const cells: string[] = [];
  for (const token of g.cells.split(' ')) {
    const m = /^([^\d]+)(\d*)$/.exec(token);
    if (!m) continue;
    for (let i = Number(m[2] || 1); i > 0; i--) cells.push(m[1] === '.' ? '' : m[1]);
  }
  return { ...g, cells };
}
/** Uses this grid (the tests; the page loads its own: holidayCodesAt()). */
export function useHolidayGrid(g: Grid | null) { grid = g; }
function loadGrid() {
  loading ||= load(import.meta.url, () => import('./holiday-grid-data.ts'))
    .then(({ HOLIDAY_GRID }) => { grid = readGrid(HOLIDAY_GRID); }, () => { loading = null; }); // (asked again next time)
}

/**
 * The regions a place may be in, as codes: 'C' Switzerland, 'A' Austria, 'a' … 'p' a German state ('x' another
 * country). Without a place, or while the app covers Switzerland alone: 'C', as always. Otherwise from the grid
 * (loaded at the first call: until it is, and where it has no stop near, any region).
 */
export function holidayCodesAt(ll?: LngLat | null): string {
  if (!ll || !grid && !coversMore()) return 'C';
  if (!grid) { loadGrid(); return ANYWHERE; }
  const col = Math.floor((ll[0] - grid.west) / grid.step), row = Math.floor((ll[1] - grid.south) / grid.step);
  if (col < 0 || row < 0 || col >= grid.cols || row >= grid.rows) return 'C';
  for (let r = 0; r <= 2; r++) {
    const codes = new Set<string>();
    for (let dy = -r; dy <= r; dy++) for (let dx = -r; dx <= r; dx++) {
      if (Math.max(Math.abs(dx), Math.abs(dy)) !== r) continue; // (the ring at distance r)
      const y = row + dy, x = col + dx;
      if (y < 0 || x < 0 || y >= grid.rows || x >= grid.cols) continue;
      for (const c of grid.cells[y * grid.cols + x]) codes.add(c);
    }
    if (codes.size) return [...codes].sort().join('');
  }
  return ANYWHERE;
}
const coversMore = () => { const c = coveredCountries(); return c.has('de') || c.has('at'); };
