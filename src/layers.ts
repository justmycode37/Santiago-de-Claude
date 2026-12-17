// History-backed UI layer stack: synchronizes open overlays with Browser Back/Forward and hash URLs.
import { addressOf, arrive, isMark, planHistory, type HistoryMark, type LayerEntry } from './layer-rule.ts';
export interface LayerPart { d?: unknown; h?: string }
export interface LayerKind { close(): void; reopen?(part: LayerPart): boolean; within?: readonly string[]; stays?: boolean }
export interface Layer { readonly kind: string; open(part?: LayerPart): void; close(): void; closed(): void; out(): void; isOpen(): boolean }
export type AddressLayers = { k: string; part: LayerPart }[];

const kinds = new Map<string, LayerKind>(), parked = new Set<string>(), touches = new Set<number>();
const listeners: (() => void)[] = [], readers: { rank: number; read: (url: URL) => AddressLayers }[] = [];
let stack: LayerEntry[] = [], at: HistoryMark = { pos: 0, floor: 0, layers: [] };
let pending = false, pendingTimer = 0, queued = false, started = false, settled = false, seq = 0, cancelled = false, cancelTimer = 0;
let unclaimed: ((hash: string) => void) | null = null, unclaimedHash = '';

const newId = () => `${Date.now().toString(36)}-${(++seq).toString(36)}`;
const urlOf = (layers: readonly LayerEntry[]) => addressOf(location.pathname, location.search, layers, []);
const holding = () => touches.size > 0 || cancelled;
const hashUrl = (hash: string) => Object.assign(new URL(location.href), { hash });
const safeClose = (k: LayerKind | undefined) => { try { k?.close(); } catch (err) { console.warn(err); } };
const setCancel = (ms = 0) => {
  clearTimeout(cancelTimer);
  cancelled = ms > 0;
  if (ms) cancelTimer = window.setTimeout(release, ms);
};
const addSub = <T>(list: T[], item: T) => {
  list.push(item);
  return () => {
    const i = list.indexOf(item);
    if (i >= 0) list.splice(i, 1);
  };
};
const entryOf = (kind: string, part: LayerPart | undefined, id = newId()): LayerEntry => ({
  k: kind, id, ...(part && part.d !== undefined ? { d: part.d } : {}), ...(part?.h ? { h: part.h } : {}),
});
function write(op: 'push' | 'replace', mark: HistoryMark) {
  try { history[op === 'push' ? 'pushState' : 'replaceState']({ layers: mark }, '', urlOf(mark.layers)); } catch {}
  at = mark;
}
function schedule() {
  if (queued || !started) return;
  queued = true;
  queueMicrotask(() => {
    queued = false;
    sync();
  });
}
function goBack(n: number) {
  pending = true;
  clearTimeout(pendingTimer);
  pendingTimer = window.setTimeout(() => {
    if (!pending) return;
    pending = false;
    if (isMark(history.state?.layers)) at = history.state.layers;
    sync();
  }, 1500);
  history.go(-n);
}
function release() {
  setCancel(0);
  if (!holding()) schedule();
}
function watchTouches() {
  const opt = { capture: true, passive: true };
  addEventListener('pointerdown', (e) => {
    if (e.pointerType !== 'touch') return;
    cancelled = false;
    touches.add(e.pointerId);
  }, opt);
  addEventListener('pointerup', (e) => { if (touches.delete(e.pointerId) && !touches.size) release(); }, opt);
  addEventListener('pointercancel', (e) => { if (touches.delete(e.pointerId) && !touches.size) setCancel(10000); }, opt);
  addEventListener('keydown', () => { if (cancelled) release(); }, opt);
}
function sync() {
  if (pending) return;
  for (const op of planHistory(at, stack)) {
    if (op.op === 'back') return holding() ? undefined : goBack(op.n);
    write(op.op, op.mark);
  }
  listeners.forEach((fn) => fn());
}
function closeTo(depth: number, alsoGone?: string) {
  const closing = stack.slice(depth);
  for (let n = closing.length - 1; n >= 0; n--) {
    const i = stack.findIndex((s) => s.id === closing[n].id);
    if (i < 0) continue;
    const [e] = stack.splice(i, 1);
    if (parked.delete(e.id)) continue;
    const k = kinds.get(e.k), below = [...(alsoGone ? [alsoGone] : []), ...closing.slice(0, n).map((c) => c.k)];
    if (!k?.within?.some((w) => below.includes(w))) safeClose(k);
  }
}
function reopen(entries: readonly LayerEntry[]) {
  for (let n = 0; n < entries.length; n++) {
    const e = entries[n], k = kinds.get(e.k);
    if (!k && !settled) {
      const rest = entries.slice(n);
      stack.push(...rest);
      rest.forEach((w) => parked.add(w.id));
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
  if (first < 0 || (!kinds.has(stack[first].k) && !settled)) return;
  const waiting = stack.slice(first);
  waiting.forEach((e) => parked.delete(e.id));
  stack = stack.slice(0, first);
  reopen(waiting);
  schedule();
}
function onPop(ev: PopStateEvent) {
  const s = ev.state?.layers;
  if ((ev as PopStateEvent & { hasUAVisualTransition?: boolean }).hasUAVisualTransition) {
    document.documentElement.classList.add('ua-back');
    requestAnimationFrame(() => requestAnimationFrame(() => document.documentElement.classList.remove('ua-back')));
  }
  if (cancelled) setCancel(0);
  if (pending) {
    pending = false;
    clearTimeout(pendingTimer);
    if (isMark(s)) at = s;
    return sync();
  }
  if (!isMark(s)) {
    closeTo(0);
    reopen(fromAddress(new URL(location.href)));
    write('replace', { pos: at.pos + 1, floor: stack.length, layers: stack.slice() });
    return listeners.forEach((fn) => fn());
  }
  const was = at;
  at = s;
  const a = arrive(stack, was, s);
  if (a.kind === 'stale') return goBack(a.n);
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
  const whenOpen = (fn: (i: number) => void) => () => {
    const i = index();
    if (i < 0) return;
    fn(i);
    schedule();
  };
  return {
    kind, isOpen: () => index() >= 0, close: whenOpen((i) => closeTo(i)),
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
    closed: whenOpen((i) => {
      const staying = stack.slice(i + 1).filter((e) => kinds.get(e.k)?.stays);
      stack = stack.filter((e) => !staying.includes(e));
      closeTo(i + 1, kind);
      stack.splice(i, 1);
      stack.push(...staying);
    }),
    out: whenOpen((i) => {
      parked.delete(stack[i].id);
      stack.splice(i, 1);
    }),
  };
}
export function popupLayer(popup: { on(type: 'open' | 'close', fn: () => void): unknown; remove(): unknown }, kind: string): Layer {
  const L = LAYERS.kind(kind, { close: () => { popup.remove(); } });
  let gone = false;
  popup.on('open', () => {
    gone = false;
    L.open();
  });
  popup.on('close', () => (LAYERS.top() === kind || !L.isOpen() ? L.closed() : (gone = true)));
  LAYERS.onChange(() => {
    if (!gone || LAYERS.top() !== kind) return;
    gone = false;
    L.closed();
  });
  return L;
}
const applyAddress = (entries: readonly LayerEntry[]) => {
  reopen(entries);
  schedule();
};
export const LAYERS = {
  of: (kind: string): Layer => handle(kind),
  onUnclaimed(fn: (hash: string) => void) { unclaimed = fn; },
  top: (): string | null => (stack.length ? stack[stack.length - 1].k : null),
  onChange: (fn: () => void) => addSub(listeners, fn),
  kind(kind: string, k: LayerKind): Layer {
    kinds.set(kind, k);
    if (started) queueMicrotask(unpark);
    return handle(kind);
  },
  drop(kind: string) {
    const e = stack.find((s) => s.k === kind), shown = !!e && !parked.has(e.id);
    handle(kind).out();
    if (shown) safeClose(kinds.get(kind));
    kinds.delete(kind);
  },
  readAddress(rank: number, read: (url: URL) => AddressLayers): () => void {
    const off = addSub(readers, { rank, read });
    if (started && unclaimedHash && !settled) {
      const found = read(hashUrl(unclaimedHash)).map(({ k, part }) => entryOf(k, part));
      if (found.length) {
        unclaimedHash = '';
        applyAddress(found);
      }
    }
    return off;
  },
  openAddress: (hash: string) => applyAddress(fromAddress(hashUrl(hash)).filter((e) => !stack.some((s) => s.k === e.k))),
  replaceAddress(hash: string) {
    touches.clear();
    setCancel(0);
    closeTo(0);
    applyAddress(fromAddress(hashUrl(hash)));
  },
  settle(): string {
    if (settled) return '';
    const left = unclaimedHash;
    [settled, unclaimedHash] = [true, ''];
    unpark();
    return left;
  },
  start(resume?: LayerEntry[] | null) {
    if (started) return;
    started = true;
    addEventListener('popstate', onPop);
    watchTouches();
    const s = history.state?.layers, early = stack;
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
