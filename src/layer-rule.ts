// The rule Back follows, as pure functions (no DOM, no history): what the history entries hold, how the history is
// brought in line with the layers on screen, and what a history entry the browser goes to asks for. src/layers.ts
// applies it to the page; tools/test_layers.mts tests it. docs/back.md says it in words.
//
// The rule: everything that opens over the map is a layer, and every layer has one history entry of its own,
// pushed when it opens. The entry holds the whole stack of layers open in it, bottom first, and its address is made
// of theirs. Back takes the top layer off. A layer closed any other way (its close button, Escape, a tap on the
// map, the app closing it to open something else) goes back in the history just as far, so the history is always
// what Back would have left. Layers opened from a link or brought back by a reload have no entries of their own:
// they share the first one (the "floor"), and closing one of them rewrites that entry instead of going back.

/** A layer as its history entry keeps it. */
export interface LayerEntry {
  /** Its kind ('plan', 'search', 'settings', …): what reopens it on Forward and after a reload. */
  k: string;
  /** Who it is: the same layer has the same id in every entry it is in, while what it shows (`d`) may change. */
  id: string;
  /** What reopens it (JSON). */
  d?: unknown;
  /** Its part of the address: query parameters, and a hash ('settings', 'event/…'). */
  q?: Record<string, string>;
  h?: string;
}
/** What one of our history entries holds (history.state.layers). */
export interface HistoryMark {
  /** Its place among our entries: one more than the entry before it (which way the browser went). */
  pos: number;
  /** How many of its layers (from the bottom) have no entry of their own: those opened by a link or an address typed
   *  in. Every layer above them has the entry just below this one's, so going back n entries takes n layers off. */
  floor: number;
  layers: LayerEntry[];
}
/** One step to bring the history in line: go back `n` entries, rewrite the current one, or add one. */
export type HistoryOp =
  | { op: 'back'; n: number }
  | { op: 'replace'; mark: HistoryMark }
  | { op: 'push'; mark: HistoryMark };

/** How many layers two stacks share from the bottom (the same ids in the same places). */
export function sharedDepth(a: readonly LayerEntry[], b: readonly LayerEntry[]): number {
  let i = 0;
  while (i < a.length && i < b.length && a[i].id === b[i].id) i++;
  return i;
}
const same = (a: LayerEntry, b: LayerEntry) => a.id === b.id && a.k === b.k && JSON.stringify([a.d, a.q, a.h]) === JSON.stringify([b.d, b.q, b.h]);
const sameStack = (a: readonly LayerEntry[], b: readonly LayerEntry[]) => a.length === b.length && a.every((e, i) => same(e, b[i]));

/**
 * The steps that take the history from the entry it is on (`at`) to the layers on screen (`want`). Every entry past
 * the first holds one layer more than the one before it, so going back n entries takes n layers off. A layer that
 * closed while another opened in its place (a search that became a journey) has its entry rewritten for the new one,
 * so no entry is added straight after going back: Chrome skips entries a page adds without a tap in between.
 */
export function planHistory(at: HistoryMark, want: readonly LayerEntry[]): HistoryOp[] {
  const ops: HistoryOp[] = [];
  const shared = sharedDepth(at.layers, want);
  const keep = Math.max(shared, at.floor); // the first entry's layers cannot be gone back past, only rewritten
  let back = at.layers.length - keep;
  let pos = at.pos - back, floor = at.floor;
  let have = keep; // layers of `want` the entry reached holds once rewritten
  const add = want.length - shared;
  if (back > 0 && add > 0 && shared >= at.floor) {
    // the entry of the lowest layer that closed is rewritten for the first that opened
    back--;
    pos++;
    have = shared + 1;
  } else if (shared < at.floor) {
    floor = shared; // layers of the first entry close: it is rewritten without them
    have = shared;
  } else have = shared;
  if (back > 0) ops.push({ op: 'back', n: back });
  const entryNow = back > 0 ? at.layers.slice(0, at.layers.length - back) : at.layers;
  const rewritten = want.slice(0, have);
  if (!sameStack(entryNow, rewritten) || floor !== at.floor) ops.push({ op: 'replace', mark: { pos, floor, layers: rewritten } });
  for (let i = have; i < want.length; i++) ops.push({ op: 'push', mark: { pos: ++pos, floor, layers: want.slice(0, i + 1) } });
  return ops;
}

/** What to do when the browser has gone to one of our entries by itself (Back, Forward, the history list). */
export type Arrival =
  /** Back: these layers close, top first; the rest stay (with what they show now). */
  | { kind: 'close'; close: number }
  /** Forward: these layers open again on top of the ones on screen. */
  | { kind: 'reopen'; open: LayerEntry[] }
  /** An entry from before something below it was changed (Forward past a layer that was since replaced): left
   *  again, `n` entries back to where we were. */
  | { kind: 'stale'; n: number }
  /** The same layers as on screen. */
  | { kind: 'same' };
export function arrive(onScreen: readonly LayerEntry[], wasAt: HistoryMark | null, to: HistoryMark): Arrival {
  const shared = sharedDepth(onScreen, to.layers);
  if (shared === onScreen.length && shared === to.layers.length) return { kind: 'same' };
  if (shared === to.layers.length) return { kind: 'close', close: onScreen.length - shared };
  if (shared === onScreen.length) return { kind: 'reopen', open: to.layers.slice(shared) };
  if (wasAt && to.pos > wasAt.pos) return { kind: 'stale', n: to.pos - wasAt.pos };
  // (not expected: an entry below has other layers) what is not in it closes, what it has opens
  return { kind: 'close', close: onScreen.length - shared };
}

/** The address of an entry: the page's own (path, the parameters that are not ours) with its layers' parts. */
export function addressOf(path: string, search: string, layers: readonly LayerEntry[], ours: readonly string[]): string {
  const key = (part: string) => { try { return decodeURIComponent(part.split('=')[0].replace(/\+/g, ' ')); } catch (e) { return part; } };
  // the page's own parameters exactly as they were written (?dev, ?kante=…)
  const kept = search.replace(/^\?/, '').split('&').filter((part) => part && !ours.includes(key(part)));
  const q: Record<string, string> = {};
  let hash = '';
  for (const l of layers) {
    if (l.q) Object.assign(q, l.q);
    if (l.h) hash = l.h;
  }
  // ours with their separators readable (to=Bern~46.94897,7.43913~st:8507000)
  const enc = (v: string) => encodeURIComponent(v).replace(/%2C/g, ',').replace(/%7E/g, '~').replace(/%3A/g, ':');
  const s = [...kept, ...Object.entries(q).map(([k, v]) => enc(k) + '=' + enc(v))].join('&');
  return path + (s ? '?' + s : '') + (hash ? '#' + hash : '');
}

/** Whether `v` is one of our marks (history.state.layers), as an entry of this or an earlier visit wrote it. */
export function isMark(v: unknown): v is HistoryMark {
  const m = v as HistoryMark | null;
  return !!m && typeof m === 'object' && Number.isInteger(m.pos) && Number.isInteger(m.floor) && Array.isArray(m.layers)
    && m.floor >= 0 && m.floor <= m.layers.length
    && m.layers.every((l) => !!l && typeof l.k === 'string' && typeof l.id === 'string');
}
