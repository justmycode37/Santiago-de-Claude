// Public (PH) and school (SH) holiday grid lookup from GetHolidays (OpenHolidays + OSM boundaries, docs/regions.md).
// A place maps to its grid cell's areas (one, or several on a border; all areas when off-grid/unlocated):
// 'all' = holiday across the whole of every area in the cell, 'some' = partial/border/unloaded/out-of-range, '' = none.
export type HolidayKind = 'all' | 'some' | '';
export interface HolidaySpan { from: number; to: number; part: boolean }
export interface HolidayArea { code: string; name: string; public: HolidaySpan[]; school: HolidaySpan[] }
export interface Holidays {
  first: number;
  last: number;
  areas: HolidayArea[];
  west: number;
  south: number;
  step: number;
  cols: number;
  rows: number;
  cells: Uint16Array;
  sets: number[][];
}
type WireSpan = { fromDay: number; toDay: number; part: boolean };

export function readHolidays(h: {
  firstDay: number;
  lastDay: number;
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
    first: h.firstDay,
    last: h.lastDay,
    areas: h.areas.map((a) => ({ code: a.code, name: a.name, public: spans(a.public), school: spans(a.school) })),
    west: g.west,
    south: g.south,
    step: g.step,
    cols: g.cols,
    rows: g.rows,
    cells,
    sets: g.sets.map((s) => s.areas),
  };
}

let data: Holidays | null = null;
export function useHolidays(h: Holidays | null) { data = h; }
export const holidaysKnown = (): boolean => !!data;

export function holidayAreasAt(ll?: LngLat | null): number[] | null {
  const h = data;
  if (!h) return null;
  if (ll) {
    const col = Math.floor((ll[0] - h.west) / h.step);
    const row = Math.floor((ll[1] - h.south) / h.step);
    if (col >= 0 && row >= 0 && col < h.cols && row < h.rows) {
      const set = h.sets[h.cells[row * h.cols + col]];
      if (set?.length) return set;
    }
  }
  return h.areas.map((_, i) => i);
}

/** Days since 1970-01-01 from UTC fields (Swiss wall clock, src/swiss-time.ts). */
export const dayNumber = (date: Date): number =>
  Math.round(Date.UTC(date.getUTCFullYear(), date.getUTCMonth(), date.getUTCDate()) / 86_400_000);

function inArea(spans: HolidaySpan[], day: number): HolidayKind {
  let lo = 0, hi = spans.length;
  while (lo < hi) {
    const mid = (lo + hi) >> 1;
    if (spans[mid].to < day) lo = mid + 1;
    else hi = mid;
  }
  const s = spans[lo];
  return s && s.from <= day ? (s.part ? 'some' : 'all') : '';
}

export function holidayKind(date: Date, areas: number[] | null, school = false): HolidayKind {
  const h = data;
  const day = dayNumber(date);
  if (!h || !areas || day < h.first || day > h.last) return 'some';
  let all = areas.length > 0;
  let any = false;
  for (const a of areas) {
    const area = h.areas[a];
    const k = area ? inArea(school ? area.school : area.public, day) : '';
    if (k !== 'all') all = false;
    if (k) any = true;
  }
  return all ? 'all' : any ? 'some' : '';
}
