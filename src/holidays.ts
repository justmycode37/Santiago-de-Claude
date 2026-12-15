// ---- Public and school holidays by where a place is: the engine's (GetHolidays, its feature "holidays"), the regions'
//      calendars (OpenHolidays) on their areas (a German or Austrian state, a Swiss canton, Liechtenstein) as
//      OpenStreetMap's boundaries draw them (docs/regions.md, "Public and school holidays"). src/opening-hours.ts asks
//      whether a day is one at a place, to read "PH off" and the like.
//
// A place is in the areas of its grid cell (about a kilometre): one, or more along a border. The answer is 'all' when
// the day is a holiday in the whole of each of them, 'some' when in one of them or in part of one (some of its
// municipalities, some school types, half the day), '' in none. A place in no area (abroad, a lake), or no place, may
// be in any of them; and while the holidays are not known (not loaded yet, no engine, a day outside those loaded)
// every day is 'some': nothing is said that a holiday could make wrong. Pure: no DOM, nothing runs as it loads (the
// page hands the engine's answer to useHolidays(): src/app/holidays-load.ts). ----

export type HolidayKind = 'all' | 'some' | '';

/** Days `from` to `to` (days since 1970-01-01, both included): a holiday in the whole area, or in part of it. */
export interface HolidaySpan { from: number; to: number; part: boolean }
export interface HolidayArea { code: string; name: string; public: HolidaySpan[]; school: HolidaySpan[] }
export interface Holidays {
  /** The days known, both included. */
  first: number; last: number;
  areas: HolidayArea[];
  west: number; south: number; step: number; cols: number; rows: number;
  /** Each cell's set (row by row from the south); a set is its areas' indexes, sets[0] none. */
  cells: Uint16Array; sets: number[][];
}

type WireSpan = { fromDay: number; toDay: number; part: boolean };
/** The engine's answer (kante.v1.Holidays) as the app reads it: the cells from their runs. null: not a whole grid. */
export function readHolidays(h: {
  firstDay: number; lastDay: number;
  areas: { code: string; name: string; public: WireSpan[]; school: WireSpan[] }[];
  grid?: { west: number; south: number; step: number; cols: number; rows: number; runs: number[]; sets: { areas: number[] }[] };
}): Holidays | null {
  const g = h.grid;
  if (!g) return null;
  const cells = new Uint16Array(g.cols * g.rows);
  let at = 0;
  for (let i = 0; i + 1 < g.runs.length; i += 2) {
    cells.fill(g.runs[i], at, Math.min(at + g.runs[i + 1], cells.length));
    at += g.runs[i + 1];
  }
  if (at !== cells.length || g.sets.some((s) => s.areas.some((a) => a >= h.areas.length)) || cells.some((c) => c >= g.sets.length)) return null;
  const spans = (v: WireSpan[]) => v.map((s) => ({ from: s.fromDay, to: s.toDay, part: s.part }));
  return {
    first: h.firstDay, last: h.lastDay,
    areas: h.areas.map((a) => ({ code: a.code, name: a.name, public: spans(a.public), school: spans(a.school) })),
    west: g.west, south: g.south, step: g.step, cols: g.cols, rows: g.rows, cells, sets: g.sets.map((s) => s.areas),
  };
}

let data: Holidays | null = null;
/** Uses these holidays (src/app/holidays-load.ts; the tests); null: none known. */
export function useHolidays(h: Holidays | null) { data = h; }
/** Whether holidays are known (loaded). */
export const holidaysKnown = (): boolean => !!data;

/** The areas a place may be in (indexes into the holidays' areas): its cell's, or every area where it is in none or
 *  there is no place; null while no holidays are known. */
export function holidayAreasAt(ll?: LngLat | null): number[] | null {
  const h = data;
  if (!h) return null;
  if (ll) {
    const col = Math.floor((ll[0] - h.west) / h.step), row = Math.floor((ll[1] - h.south) / h.step);
    if (col >= 0 && row >= 0 && col < h.cols && row < h.rows) {
      const set = h.sets[h.cells[row * h.cols + col]];
      if (set?.length) return set;
    }
  }
  return h.areas.map((_, i) => i);
}

/** The day of a date (its UTC fields: the Swiss wall clock, as src/swiss-time.ts gives it), counted from 1970-01-01. */
export const dayNumber = (date: Date): number => Math.round(Date.UTC(date.getUTCFullYear(), date.getUTCMonth(), date.getUTCDate()) / 86_400_000);

/** How much of an area a day is a holiday in: 'all', 'some' (part of it) or ''. */
function inArea(spans: HolidaySpan[], day: number): HolidayKind {
  let lo = 0, hi = spans.length;
  while (lo < hi) { const mid = (lo + hi) >> 1; if (spans[mid].to < day) lo = mid + 1; else hi = mid; }
  const s = spans[lo];
  return s && s.from <= day ? (s.part ? 'some' : 'all') : '';
}

/**
 * Whether a day is a public holiday (`school`: in the school holidays) at a place that may be in any of the areas
 * `areas` (as holidayAreasAt() gives them): 'all' in the whole of each, 'some' in one of them or in part of one, '' in
 * none; 'some' when it is not known (`areas` null, or a day the holidays loaded do not have).
 */
export function holidayKind(date: Date, areas: number[] | null, school = false): HolidayKind {
  const h = data, day = dayNumber(date);
  if (!h || !areas || day < h.first || day > h.last) return 'some';
  let all = areas.length > 0, any = false;
  for (const a of areas) {
    const area = h.areas[a];
    const k = area ? inArea(school ? area.school : area.public, day) : '';
    if (k !== 'all') all = false;
    if (k) any = true;
  }
  return all ? 'all' : any ? 'some' : '';
}
