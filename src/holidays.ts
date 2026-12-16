// Regional public & school holidays (GetHolidays, OpenHolidays on ~1 km area grid, docs/regions.md) for src/opening-hours.ts.
// Returns 'all' (holiday in all matching areas), 'some' (partial/uncertain/unloaded), or '' (none). Pure (no DOM).
export type HolidayKind = 'all' | 'some' | '';
export interface HolidaySpan { from: number; to: number; part: boolean } // epoch days, inclusive
export interface HolidayArea { code: string; name: string; public: HolidaySpan[]; school: HolidaySpan[] }
export interface Holidays {
  first: number; last: number; areas: HolidayArea[]; // known epoch-day range, inclusive
  west: number; south: number; step: number; cols: number; rows: number;
  cells: Uint16Array; sets: number[][]; // row-major from south; sets[0] = empty
}
type WireSpan = { fromDay: number; toDay: number; part: boolean };

export function readHolidays(h: {
  firstDay: number; lastDay: number; areas: { code: string; name: string; public: WireSpan[]; school: WireSpan[] }[];
  grid?: { west: number; south: number; step: number; cols: number; rows: number; runs: number[]; sets: { areas: number[] }[] };
}): Holidays | null {
  const g = h.grid;
  if (!g) return null;
  const cells = new Uint16Array(g.cols * g.rows);
  let at = 0;
  for (let i = 0; i + 1 < g.runs.length; i += 2) { cells.fill(g.runs[i], at, Math.min(at + g.runs[i + 1], cells.length)); at += g.runs[i + 1]; }
  if (at !== cells.length || g.sets.some((s) => s.areas.some((a) => a >= h.areas.length)) || cells.some((c) => c >= g.sets.length)) return null;
  const spans = (v: WireSpan[]) => v.map((s) => ({ from: s.fromDay, to: s.toDay, part: s.part }));
  return {
    first: h.firstDay, last: h.lastDay, west: g.west, south: g.south, step: g.step, cols: g.cols, rows: g.rows, cells,
    areas: h.areas.map((a) => ({ code: a.code, name: a.name, public: spans(a.public), school: spans(a.school) })),
    sets: g.sets.map((s) => s.areas),
  };
}

let data: Holidays | null = null;
export function useHolidays(h: Holidays | null) { data = h; }
export const holidaysKnown = (): boolean => !!data;

/** Area indices at `ll` (falls back to all areas if outside grid/empty cell; null while unloaded). */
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
/** Epoch days from UTC wall-clock date (src/swiss-time.ts). */
export const dayNumber = (date: Date): number => Math.round(Date.UTC(date.getUTCFullYear(), date.getUTCMonth(), date.getUTCDate()) / 86_400_000);
function inArea(spans: HolidaySpan[], day: number): HolidayKind {
  let lo = 0, hi = spans.length;
  while (lo < hi) { const mid = (lo + hi) >> 1; if (spans[mid].to < day) lo = mid + 1; else hi = mid; }
  const s = spans[lo];
  return s && s.from <= day ? (s.part ? 'some' : 'all') : '';
}
/** Holiday status for `date` across `areas` ('all' | 'some' | ''; 'some' when unloaded or out of date range). */
export function holidayKind(date: Date, areas: number[] | null, school = false): HolidayKind {
  const h = data, day = dayNumber(date);
  if (!h || !areas || day < h.first || day > h.last) return 'some';
  let all = areas.length > 0, any = false;
  for (const a of areas) {
    const area = h.areas[a], k = area ? inArea(school ? area.school : area.public, day) : '';
    if (k !== 'all') all = false;
    if (k) any = true;
  }
  return all ? 'all' : any ? 'some' : '';
}
