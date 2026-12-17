export interface LayerEntry {
  k: string;
  id: string;
  d?: unknown;
  q?: Record<string, string>;
  h?: string;
}

export interface HistoryMark {
  pos: number;
  floor: number;
  layers: LayerEntry[];
}

export type HistoryOp =
  | { op: 'back'; n: number }
  | { op: 'replace'; mark: HistoryMark }
  | { op: 'push'; mark: HistoryMark };

export function sharedDepth(a: readonly LayerEntry[], b: readonly LayerEntry[]): number {
  let i = 0;
  while (i < a.length && i < b.length && a[i].id === b[i].id) i++;
  return i;
}

const same = (a: LayerEntry, b: LayerEntry) => a.id === b.id && a.k === b.k && JSON.stringify([a.d, a.q, a.h]) === JSON.stringify([b.d, b.q, b.h]);
const sameStack = (a: readonly LayerEntry[], b: readonly LayerEntry[]) => a.length === b.length && a.every((e, i) => same(e, b[i]));

export function planHistory(at: HistoryMark, want: readonly LayerEntry[]): HistoryOp[] {
  const ops: HistoryOp[] = [];
  const shared = sharedDepth(at.layers, want);
  const keep = Math.max(shared, at.floor);
  let back = at.layers.length - keep;
  let pos = at.pos - back, floor = at.floor, have = shared;
  if (back > 0 && want.length > shared && shared >= at.floor) {
    back--;
    pos++;
    have = shared + 1;
  } else if (shared < at.floor) {
    floor = shared;
  }
  if (back > 0) ops.push({ op: 'back', n: back });
  const entryNow = back > 0 ? at.layers.slice(0, at.layers.length - back) : at.layers;
  const rewritten = want.slice(0, have);
  if (!sameStack(entryNow, rewritten) || floor !== at.floor) ops.push({ op: 'replace', mark: { pos, floor, layers: rewritten } });
  for (let i = have; i < want.length; i++) ops.push({ op: 'push', mark: { pos: ++pos, floor, layers: want.slice(0, i + 1) } });
  return ops;
}

export type Arrival =
  | { kind: 'close'; close: number }
  | { kind: 'reopen'; open: LayerEntry[] }
  | { kind: 'stale'; n: number }
  | { kind: 'same' };

export function arrive(onScreen: readonly LayerEntry[], wasAt: HistoryMark | null, to: HistoryMark): Arrival {
  const shared = sharedDepth(onScreen, to.layers);
  if (shared === onScreen.length && shared === to.layers.length) return { kind: 'same' };
  if (shared === to.layers.length) return { kind: 'close', close: onScreen.length - shared };
  if (shared === onScreen.length) return { kind: 'reopen', open: to.layers.slice(shared) };
  if (wasAt && to.pos > wasAt.pos) return { kind: 'stale', n: to.pos - wasAt.pos };
  return { kind: 'close', close: onScreen.length - shared };
}

export function addressOf(path: string, search: string, layers: readonly LayerEntry[], ours: readonly string[]): string {
  const key = (part: string) => { try { return decodeURIComponent(part.split('=')[0].replace(/\+/g, ' ')); } catch { return part; } };
  const kept = search.replace(/^\?/, '').split('&').filter((part) => part && !ours.includes(key(part)));
  const q: Record<string, string> = {};
  let hash = '';
  for (const l of layers) {
    if (l.q) Object.assign(q, l.q);
    if (l.h) hash = l.h;
  }
  const enc = (v: string) => encodeURIComponent(v).replace(/%2C/g, ',').replace(/%7E/g, '~').replace(/%3A/g, ':');
  const s = [...kept, ...Object.entries(q).map(([k, v]) => enc(k) + '=' + enc(v))].join('&');
  return path + (s ? '?' + s : '') + (hash ? '#' + hash : '');
}

export function isMark(v: unknown): v is HistoryMark {
  const m = v as HistoryMark | null;
  return !!m && typeof m === 'object' && Number.isInteger(m.pos) && Number.isInteger(m.floor) && Array.isArray(m.layers)
    && m.floor >= 0 && m.floor <= m.layers.length
    && m.layers.every((l) => !!l && typeof l.k === 'string' && typeof l.id === 'string');
}
