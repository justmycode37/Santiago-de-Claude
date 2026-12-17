// History-backed UI layer stack: synchronizes open overlays with Browser Back/Forward and hash URLs.
import { addressOf, arrive, isMark, planHistory } from './layer-rule.ts';
import type { HistoryMark, LayerEntry } from './layer-rule.ts';

export interface LayerPart { d?: unknown; h?: string }
export interface LayerKind {
  close(): void;
  reopen?(part: LayerPart): boolean;
  within?: readonly string[];
  stays?: boolean;
}
export interface Layer {
  readonly kind: string;
  open(part?: LayerPart): void;
  close(): void;
  closed(): void;
  out(): void;
  isOpen(): boolean;
}
export type AddressLayers = { k: string; part: LayerPart }[];

const kinds = new Map<string, LayerKind>();
const parked = new Set<string>();
const touches = new Set<number>();
const listeners: (() => void)[] = [];
const readers: { rank: number; read: (url: URL) => AddressLayers }[] = [];

let stack: LayerEntry[] = [];
let at: HistoryMark = { pos: 0, floor: 0, layers: [] };
let pending = false;
let pendingTimer = 0;
let queued = false;
let started = false;
let settled = false;
let seq = 0;
let cancelled = false;
let cancelTimer = 0;
let unclaimed: ((hash: string) => void) | null = null;
let unclaimedHash = '';

const newId = () => Date.now().toString(36) + '-' + (++seq).toString(36);
const urlOf = (layers: readonly LayerEntry[]) => addressOf(location.pathname, location.search, layers, []);
const holding = () => touches.size > 0 || cancelled;

function entryOf(kind: string, part: LayerPart | undefined, id = newId()): LayerEntry {
  const e: LayerEntry = { k: kind, id };
  if (part && part.d !== undefined) e.d = part.d;
  if (part?.h) e.h = part.h;
  return e;
}

function write(op: 'push' | 'replace', mark: HistoryMark) {
  try {
    if (op === 'push') history.pushState({ layers: mark }, '', urlOf(mark.layers));
    else history.replaceState({ layers: mark }, '', urlOf(mark.layers));
  } catch { /* ignore history rate limits */ }
  at = mark;
}

function schedule() {
  if (queued || !started) return;
  queued = true;
  queueMicrotask(() => { queued = false; sync(); });
}

function goBack(n: number) {
  pending = true;
  clearTimeout(pendingTimer);
  pendingTimer = window.setTimeout(() => {
    if (!pending) return;
    pending = false;
    const s = history.state?.layers;
    if (isMark(s)) at = s;
    sync();
  }, 1500);
  history.go(-n);
}

function release() {
  cancelled = false;
  clearTimeout(cancelTimer);
  if (!holding()) schedule();
}

function watchTouches() {
  const opt = { capture: true, passive: true };
  addEventListener('pointerdown', (e) => { if (e.pointerType === 'touch') { cancelled = false; touches.add(e.pointerId); } }, opt);
  addEventListener('pointerup', (e) => { if (touches.delete(e.pointerId) && !touches.size) release(); }, opt);
  addEventListener('pointercancel', (e) => {
    if (!touches.delete(e.pointerId) || touches.size) return;
    cancelled = true;
    clearTimeout(cancelTimer);
    cancelTimer = window.setTimeout(release, 10000);
  }, opt);
  addEventListener('keydown', () => { if (cancelled) release(); }, opt);
}

function sync() {
  if (pending) return;
  for (const op of planHistory(at, stack)) {
    if (op.op === 'back') { if (!holding()) goBack(op.n); return; }
    write(op.op, op.mark);
  }
  listeners.forEach((fn) => fn());
}

function closeTo(depth: number, alsoGone?: string) {
  const closing = stack.slice(depth);
  for (let n = closing.length - 1; n >= 0; n--) {
    const i = stack.findIndex((s) => s.id === closing[n].id);
    if (i < 0) continue;
    const e = stack[i];
    stack.splice(i, 1);
    if (parked.delete(e.id)) continue;
    const k = kinds.get(e.k);
    const below = [...(alsoGone ? [alsoGone] : []), ...closing.slice(0, n).map((c) => c.k)];
    if (k?.within?.some((w) => below.includes(w))) continue;
    try { k?.close(); } catch (err) { console.warn(err); }
  }
}

function reopen(entries: readonly LayerEntry[]) {
  for (let n = 0; n < entries.length; n++) {
    const e = entries[n];
    const k = kinds.get(e.k);
    if (!k && !settled) {
      for (const w of entries.slice(n)) { stack.push(w); parked.add(w.id); }
      return true;
    }
    stack.push(e);
    let ok = false;
    try { ok = !!k?.reopen?.({ d: e.d, h: e.h }); } catch (err) { console.warn(err); }
    if (!ok) {
      const i = stack.indexOf(e);
      if (i >= 0) closeTo(i);
      return false;
    }
  }
  return true;
}

function unpark() {
  const first = stack.findIndex((e) => parked.has(e.id));
  if (first < 0 || (kinds.get(stack[first].k) === undefined && !settled)) return;
  const waiting = stack.slice(first);
  waiting.forEach((e) => parked.delete(e.id));
  stack = stack.slice(0, first);
  reopen(waiting);
  schedule();
}

function onPop(ev: PopStateEvent) {
  const s = ev.state?.layers;
  if ((ev as PopStateEvent & { hasUAVisualTransition?: boolean }).hasUAVisualTransition) {
    const html = document.documentElement;
    html.classList.add('ua-back');
    requestAnimationFrame(() => requestAnimationFrame(() => html.classList.remove('ua-back')));
  }
  if (cancelled) { cancelled = false; clearTimeout(cancelTimer); }
  if (pending) {
    pending = false;
    clearTimeout(pendingTimer);
    if (isMark(s)) at = s;
    sync();
    return;
  }
  if (!isMark(s)) {
    closeTo(0);
    const pos = at.pos + 1;
    reopen(fromAddress(new URL(location.href)));
    write('replace', { pos, floor: stack.length, layers: stack.slice() });
    listeners.forEach((fn) => fn());
    return;
  }
  const was = at;
  at = s;
  const a = arrive(stack, was, s);
  if (a.kind === 'stale') { goBack(a.n); return; }
  if (a.kind === 'close') closeTo(stack.length - a.close);
  if (a.kind === 'reopen' || (a.kind === 'close' && stack.length < s.layers.length)) reopen(s.layers.slice(stack.length));
  sync();
}

function fromAddress(url: URL): LayerEntry[] {
  const found = readers.slice().sort((a, b) => a.rank - b.rank).flatMap((r) => r.read(url)).map(({ k, part }) => entryOf(k, part));
  if (url.hash.length > 1 && !found.some((e) => e.h)) {
    if (!settled) unclaimedHash = url.hash;
    else unclaimed?.(url.hash);
  }
  return found;
}

function handle(kind: string): Layer {
  const index = () => stack.findIndex((e) => e.k === kind);
  return {
    kind,
    open(part) {
      const i = index();
      if (i < 0) stack.push(entryOf(kind, part));
      else {
        const e = entryOf(kind, part, stack[i].id);
        if (JSON.stringify(e) === JSON.stringify(stack[i]) && !parked.has(e.id)) return;
        parked.delete(e.id);
        stack[i] = e;
      }
      schedule();
    },
    close() {
      const i = index();
      if (i >= 0) { closeTo(i); schedule(); }
    },
    closed() {
      const i = index();
      if (i < 0) return;
      const staying = stack.slice(i + 1).filter((e) => kinds.get(e.k)?.stays);
      stack = stack.filter((e) => !staying.includes(e));
      closeTo(i + 1, kind);
      stack.splice(i, 1);
      stack.push(...staying);
      schedule();
    },
    out() {
      const i = index();
      if (i < 0) return;
      parked.delete(stack[i].id);
      stack.splice(i, 1);
      schedule();
    },
    isOpen: () => index() >= 0,
  };
}

export function popupLayer(popup: { on(type: 'open' | 'close', fn: () => void): unknown; remove(): unknown }, kind: string): Layer {
  const L = LAYERS.kind(kind, { close: () => { popup.remove(); } });
  let gone = false;
  popup.on('open', () => { gone = false; L.open(); });
  popup.on('close', () => { if (LAYERS.top() === kind || !L.isOpen()) L.closed(); else gone = true; });
  LAYERS.onChange(() => { if (gone && LAYERS.top() === kind) { gone = false; L.closed(); } });
  return L;
}

export const LAYERS = {
  kind(kind: string, k: LayerKind): Layer {
    kinds.set(kind, k);
    if (started) queueMicrotask(unpark);
    return handle(kind);
  },
  of: (kind: string): Layer => handle(kind),
  drop(kind: string) {
    const e = stack.find((s) => s.k === kind);
    const shown = !!e && !parked.has(e.id);
    handle(kind).out();
    if (shown) try { kinds.get(kind)?.close(); } catch (err) { console.warn(err); }
    kinds.delete(kind);
  },
  readAddress(rank: number, read: (url: URL) => AddressLayers): () => void {
    const r = { rank, read };
    readers.push(r);
    if (started && unclaimedHash && !settled) {
      const url = new URL(location.href);
      url.hash = unclaimedHash;
      const found = read(url).map(({ k, part }) => entryOf(k, part));
      if (found.length) { unclaimedHash = ''; reopen(found); schedule(); }
    }
    return () => { const i = readers.indexOf(r); if (i >= 0) readers.splice(i, 1); };
  },
  openAddress(hash: string) {
    const url = new URL(location.href);
    url.hash = hash;
    reopen(fromAddress(url).filter((e) => !stack.some((s) => s.k === e.k)));
    schedule();
  },
  replaceAddress(hash: string) {
    touches.clear();
    cancelled = false;
    clearTimeout(cancelTimer);
    const url = new URL(location.href);
    url.hash = hash;
    closeTo(0);
    reopen(fromAddress(url));
    schedule();
  },
  onUnclaimed(fn: (hash: string) => void) { unclaimed = fn; },
  settle(): string {
    if (settled) return '';
    settled = true;
    const left = unclaimedHash;
    unclaimedHash = '';
    unpark();
    return left;
  },
  top: (): string | null => (stack.length ? stack[stack.length - 1].k : null),
  onChange: (fn: () => void) => {
    listeners.push(fn);
    return () => { const i = listeners.indexOf(fn); if (i >= 0) listeners.splice(i, 1); };
  },
  start(resume?: LayerEntry[] | null) {
    if (started) return;
    started = true;
    addEventListener('popstate', onPop);
    watchTouches();
    const s = history.state?.layers;
    const early = stack;
    stack = [];
    if (isMark(s)) {
      at = s;
      reopen(s.layers);
    } else {
      const want = resume ?? fromAddress(new URL(location.href));
      write('replace', { pos: 0, floor: 0, layers: [] });
      reopen(want);
    }
    stack.push(...early);
    sync();
  },
};
