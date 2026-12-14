// ---------- The engine's line as the page reads one ----------
// The page tells a line's kind (its icon, its colour's fallback, its word) from a timetable category ("IC", "S",
// "B": categoryMode() in src/line-colors.ts) and writes it as that category and a number ("IC 8", "S7", "31":
// lineLabel() in src/app/journey-steps.ts). The engine gives a line as { name: "IC8", category: "IC", mode }. Here
// is the one place the first is made of the second, for a ride (engine-journey.ts lineOf()), a departure
// (engine-departures.ts) and a vehicle (live.ts journeyLike()), so that the three write one line one way.
// The Swiss feed's categories are a closed list the page knows. A German or Austrian feed has none: the engine takes
// the letters a line's name starts with ("FEX", "M5" → M, "N60" → N), which are no kind of vehicle. So the kind is
// the engine's mode, never the category's alone.
import { Mode } from './gen/kante/v1/engine_api.js';
import { categoryMode } from './line-colors.ts';

type PageMode = ReturnType<typeof categoryMode>;
const PAGE_MODE: Partial<Record<Mode, PageMode>> = { [Mode.RAIL]: 'train', [Mode.RACK]: 'train', [Mode.TRAM]: 'tram', [Mode.METRO]: 'tram', [Mode.BOAT]: 'boat',
  [Mode.FUNICULAR]: 'cable', [Mode.CABLEWAY]: 'cable', [Mode.LIFT]: 'cable' };
/** The category that says no more than the kind of vehicle. */
const PLAIN_CATEGORY: Record<PageMode, string> = { train: 'R', tram: 'T', bus: 'B', boat: 'BAT', cable: 'FUN' };

/** A line's category and number as the page reads them, and its `label` where the two do not write it. */
export interface LineParts { category: string; number: string; label?: string }
/**
 * - A category the page would take for another kind of vehicle than the engine says it is ("FEX", a train; "M41",
 *   a bus, where M is a metro's): the plain category of the engine's kind, and the line's name as it stands is what
 *   is written (`label`: "FEX", not "R FEX").
 * - A bus or a tram keeps its whole name as its number ("31", "M5", "N60", "EV3"): its letters are the line's own.
 * - Anything else is its name without the category in front ("S7" → 7, "IC8" → 8, "IC" → none: a train without a
 *   line number, which a departure writes with its train number).
 */
export function lineParts(line: { name?: string; category?: string; mode?: Mode } | null | undefined): LineParts {
  const mode = (line?.mode != null && PAGE_MODE[line.mode]) || 'bus';
  const name = line?.name || '', category = (line?.category || '').toUpperCase();
  if (categoryMode(category) !== mode) return name ? { category: PLAIN_CATEGORY[mode], number: name, label: name } : { category: PLAIN_CATEGORY[mode], number: '' };
  if (line?.mode === Mode.BUS || line?.mode === Mode.TRAM) return { category, number: name };
  return { category, number: category && name.toUpperCase().startsWith(category) ? name.slice(category.length).trim() : name };
}

/** A line as it is written on a badge: "IC 8", "S7", "31". */
export function lineLabel(j: { category?: string | null; number?: string | null; label?: string | null }): string {
  if (j.label) return j.label;
  const c = (j.category || '').toUpperCase();
  // "000063" → "63"; a placeholder like "?" (replacement buses) is no number
  const n = /[A-Za-z0-9]/.test(j.number || '') ? String(j.number).replace(/^0+(?=\d)/, '') : '';
  if (!n) return c;
  // the number has the category in it already: once ("IC 747" of an IC that goes by its train number, the tram "M5"
  // of the category M, the rail replacement bus "EV3" of EV)
  if (c && n.toUpperCase().startsWith(c) && !/[A-Za-z]/.test(n.charAt(c.length))) return n;
  // (an U-Bahn line is written like an S-Bahn one, "U2"; a tram as STR is its bare number, like T and TRAM)
  if (/^(S|SN|U|R|RE|IR|IC|EC|ICE)$/.test(c)) return /^(S|SN|U)$/.test(c) ? c + n : `${c} ${n}`;
  if (c === 'B' || c === 'T' || c === 'BUS' || c === 'TRAM' || c === 'STR') return n;
  return `${c} ${n}`.trim();
}
