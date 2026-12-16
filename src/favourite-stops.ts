// The stops you keep close: the ones you star on a departure board, and the lines you pin at them ("the 9 towards
// Wabern from here"), on this device only (localStorage, next to the saved places). The search shows each with its
// next departures when nothing is typed (src/app/favourite-stops-ui.ts); Settings › Your stops orders and removes
// them; the star and the pins are on the board's card (src/app/board-favourites.ts). Like the saved places they do not
// depend on "Remember searches", and clearing the search history or resetting the settings leaves them. This module
// does nothing as it loads and touches no part of the page. docs/search-history.md#your-stops has the rules.
import { storedList } from './store.ts';

/** A line pinned at a stop: its label as the badges read it ("9", "S7", "IC 8") and where it goes ('' = wherever). */
export interface FavLine { line: string; to: string }
/** A kept stop: its UIC number (what the board and the platform data know it by), its name and what stops there as
 *  the platform data has them, the lines pinned at it (none: all of them are shown), when it was starred. */
export interface FavStop { id: string; name: string; mode: string; lines?: FavLine[]; t: number }
/** What the home screen needs of one departure of a board. */
export interface FavDep { time: number; line: string; to: string; cancelled?: boolean }

/** At most this many stops. */
export const MAX_STOPS = 12;
/** At most this many pinned lines at one stop. */
export const MAX_LINES = 8;
/** The next departures shown for a stop. */
export const SHOWN_DEPS = 3;
/** A stop's departures are asked for no more often than this, as often as an open board asks (platforms.ts). */
export const REFRESH_MS = 30000;
/** Answers older than this are shown greyed, with their age. */
export const STALE_MS = 90000;
const MAX_NAME = 120;

// ---- Reading and writing: every value checked, what is not right left out ----
const text = (v: unknown, max: number): v is string => typeof v === 'string' && v.length <= max;
function cleanLine(v: unknown): FavLine | null {
  if (!v || typeof v !== 'object') return null;
  const o = v as Record<string, unknown>;
  return text(o.line, 20) && o.line.trim() && text(o.to, 80) ? { line: o.line, to: o.to } : null;
}
function clean(v: unknown): FavStop | null {
  if (!v || typeof v !== 'object') return null;
  const o = v as Record<string, unknown>;
  if (typeof o.id !== 'string' || !/^\d{1,9}$/.test(o.id) || !text(o.name, MAX_NAME) || !o.name.trim() || !text(o.mode, 12)) return null;
  if (typeof o.t !== 'number' || !Number.isFinite(o.t) || o.t <= 0) return null;
  const e: FavStop = { id: o.id, name: o.name, mode: o.mode, t: o.t };
  const lines = Array.isArray(o.lines) ? uniqueLines(o.lines.map(cleanLine).filter((l): l is FavLine => !!l)) : [];
  if (lines.length) e.lines = lines;
  return e;
}
const norm = (s: string) => s.trim().toLowerCase();
/** The same line towards the same place (a pin without a destination is the line wherever it goes). */
export const sameLine = (a: FavLine, b: FavLine) => norm(a.line) === norm(b.line) && norm(a.to) === norm(b.to);
function uniqueLines(lines: FavLine[]): FavLine[] {
  const out: FavLine[] = [];
  for (const l of lines) if (!out.some((x) => sameLine(x, l))) out.push(l);
  return out.slice(0, MAX_LINES);
}
/** What is kept: { v: 1, items: FavStop[] }, in the order you want them. */
const KEY = storedList('favourite-stops-v1', clean);
/** Every kept stop in your order; [] when storage is blocked. One entry per stop; the first MAX_STOPS. */
export function list(): FavStop[] {
  const seen = new Set<string>();
  return KEY.get().filter((e) => !seen.has(e.id) && !!seen.add(e.id)).slice(0, MAX_STOPS);
}
/** (full or blocked: they stay as they were, and false) */
const save = (items: FavStop[]) => KEY.set(items);

// ---- Asking ----
export const get = (id: string): FavStop | null => list().find((e) => e.id === id) ?? null;
export const has = (id: string) => !!get(id);
export const count = () => list().length;
/** Whether this line towards this place is pinned at the stop. */
export const hasLine = (id: string, line: FavLine) => !!get(id)?.lines?.some((l) => sameLine(l, line));

// ---- Changing ----
/** Keeps a stop (last in your order). Returns false when it is kept already, when MAX_STOPS are, or it could not be saved. */
export function add(stop: { id: string; name: string; mode: string }, now = Date.now()): boolean {
  const e = clean({ id: stop.id, name: stop.name, mode: stop.mode, t: now });
  const items = list();
  if (!e || items.length >= MAX_STOPS || items.some((x) => x.id === e.id)) return false;
  return save([...items, e]);
}
/** Forgets a stop and the lines pinned at it. Returns whether that could be saved (a stop not kept: true). */
export function remove(id: string): boolean {
  const items = list();
  const left = items.filter((e) => e.id !== id);
  return left.length === items.length || save(left);
}
/** Moves a stop one place up (-1) or down (1) in your order. Returns whether that could be saved. */
export function move(id: string, by: -1 | 1): boolean {
  const items = list();
  const i = items.findIndex((e) => e.id === id), j = i + by;
  if (i < 0 || j < 0 || j >= items.length) return false;
  [items[i], items[j]] = [items[j], items[i]];
  return save(items);
}
/** Pins the line at a stop, or takes the pin away when it is there. Returns false when the stop is not kept, when
 *  MAX_LINES are pinned already, or it could not be saved. */
export function toggleLine(id: string, line: FavLine): boolean {
  const items = list();
  const e = items.find((x) => x.id === id);
  if (!e) return false;
  const l = cleanLine(line);
  if (!l) return false;
  const lines = e.lines ?? [];
  if (lines.some((x) => sameLine(x, l))) e.lines = lines.filter((x) => !sameLine(x, l));
  else if (lines.length >= MAX_LINES) return false;
  else e.lines = [...lines, l];
  if (!e.lines.length) delete e.lines;
  return save(items);
}

// ---- What to show for a stop ----
/** The departures to show for a stop, soonest first: at most `n`, none that has left or is cancelled; and, when lines
 *  are pinned at the stop, only those (a line towards a place: only those going there). */
export function pick(stop: Pick<FavStop, 'lines'>, board: FavDep[], now: number, n = SHOWN_DEPS): FavDep[] {
  const pinned = stop.lines ?? [];
  return board
    .filter((d) => !d.cancelled && d.time >= now && (!pinned.length || pinned.some((p) => norm(p.line) === norm(d.line) && (!p.to || norm(p.to) === norm(d.to)))))
    .sort((a, b) => a.time - b.time)
    .slice(0, n);
}
/** Whole minutes until `time` (0: leaving now, within the minute). */
export const minutesTo = (time: number, now: number) => Math.max(0, Math.floor((time - now) / 60000));
/** Whether the departures asked for at `asked` (ms; 0: never answered) are due to be asked again at `now`. */
export const due = (asked: number, now: number) => now - asked >= REFRESH_MS || now < asked;
/** Whether an answer from `at` is old enough to be shown greyed. */
export const stale = (at: number, now: number) => now - at > STALE_MS;

export const FAV_STOPS = { KEY, list, get, has, count, hasLine, add, remove, move, toggleLine };
