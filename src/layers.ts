// ---------- Back: the layers over the map and their history entries ----------
// Everything that opens over the map (the search, a journey, a step of it, a place card, a popup on the map, the
// time picker, Settings and its pages, an event page, the 3D station view, AR…) is a layer of this one stack, and
// goes through here to open and to close. The rule (src/layer-rule.ts, docs/back.md): each layer has a history entry
// of its own, Back takes the top one off, and a layer closed any other way goes back in the history as far as Back
// would have, so mixing the two never leaves an entry behind. The address of an entry is its top layer's that has
// one (#settings, #event/…, a journey's #r=…). A reload opens the layers of its entry again; a link, those its
// address names.
//
// A part of the page makes its layer once (`const L = LAYERS.kind('time', { close, reopen })`; an add-on with
// ctx.layer()) and then:
//   L.open(part)  as it opens (or when what it shows changes: its entry is rewritten),
//   L.close()     from its close button: it and everything above it close, and the history goes back,
//   L.closed()    when it has closed by itself (the code that closes it is shared with other paths): the history
//                 follows, and the layers above it close too.
// `close` (given to kind()) closes it on the screen and nothing else; it is called by Back and by close(). Nothing
// here does anything as the module loads: start() (main.ts, after every part has started) reads the address.
import { addressOf, arrive, isMark, planHistory } from './layer-rule.ts';
import type { HistoryMark, LayerEntry } from './layer-rule.ts';

/** A layer's part of the address (a hash: 'settings', 'event/…'), and what reopens it (JSON). */
export interface LayerPart {
  d?: unknown;
  h?: string;
}
export interface LayerKind {
  /** Closes it on the screen (Back, or a layer below it closing). It must not touch the history. */
  close(): void;
  /** Opens it again from its entry (Forward, a reload, a link). false: it cannot be, and stays closed. The entry is
   *  there already: calling open() from here only updates what it holds. */
  reopen?(part: LayerPart): boolean;
  /** Kinds it belongs to (a step of a journey belongs to the journey): closing with one of them, it is left to that
   *  one's close() (ending the journey ends its step too), and its own is not called. */
  within?: readonly string[];
  /** A layer below it that closes by itself (closed()) leaves it open, and it moves down: the search being typed in
   *  as the journey under it ends (its destination cleared). Back still closes it first. */
  stays?: boolean;
}
export interface Layer {
  readonly kind: string;
  /** Opens it on top, or (open already) keeps it where it is with what it shows now. */
  open(part?: LayerPart): void;
  /** Its close button: it and the layers above close; the history goes back to before it. */
  close(): void;
  /** It has closed by itself: the layers above close, and the history goes back to before it. */
  closed(): void;
  /** It has gone by itself from under layers that stay open (it gave way to them): only its entry goes, they move
   *  down. open() after it puts it on top again. */
  out(): void;
  isOpen(): boolean;
}
/** What an address asks for: the layers a reader found in it (bottom first). */
export type AddressLayers = { k: string; part: LayerPart }[];

const kinds = new Map<string, LayerKind>();
/** The layers on screen, bottom first. */
let stack: LayerEntry[] = [];
/** The entry the history is on, as we last wrote or read it. */
let at: HistoryMark = { pos: 0, floor: 0, layers: [] };
/** Gone back in the history ourselves and not arrived yet: what else is to change waits for the 'popstate'. */
let pending = false;
let pendingTimer = 0;
let queued = false;
let started = false;
let seq = 0;
const newId = () => Date.now().toString(36) + '-' + (++seq).toString(36);
const listeners: (() => void)[] = [];
/** Layers of a reloaded entry whose kind is an add-on's that has not started yet: they open once it has (until
 *  settle(); then they are given up, and the history goes back past them). Kept in the stack meanwhile. */
const parked = new Set<string>();
let settled = false;

function entryOf(kind: string, part: LayerPart | undefined, id = newId()): LayerEntry {
  const e: LayerEntry = { k: kind, id };
  if (part && part.d !== undefined) e.d = part.d;
  if (part && part.h) e.h = part.h;
  return e;
}
const urlOf = (layers: readonly LayerEntry[]) => addressOf(location.pathname, location.search, layers, []);
function write(op: 'push' | 'replace', mark: HistoryMark) {
  const state = { layers: mark };
  try {
    if (op === 'push') history.pushState(state, '', urlOf(mark.layers));
    else history.replaceState(state, '', urlOf(mark.layers));
  } catch (e) { /* (too many in a short time: the screen is still right) */ }
  at = mark;
}

// The history follows the stack, once what the current task changes is done: a search closing as a journey opens
// rewrites the search's entry instead of going back and adding one
function schedule() {
  if (queued || !started) return;
  queued = true;
  queueMicrotask(() => { queued = false; sync(); });
}
function goBack(n: number) {
  pending = true;
  clearTimeout(pendingTimer);
  // (the 'popstate' should come at once; if it never does, carry on from wherever the history is)
  pendingTimer = window.setTimeout(() => { if (pending) { pending = false; const s = history.state && history.state.layers; if (isMark(s)) at = s; sync(); } }, 1500);
  history.go(-n);
}
// A back swipe from the edge of the screen (Android, iOS) reaches the page as a touch until the system takes it over
// (a 'pointercancel'), and only goes back when the finger lifts. What that touch closes meanwhile (moving the map
// closes the menu, the search) must not go back in the history as well, or the two together go back twice, out of
// the app. So the history goes back only once no touch is down, and after a touch the system cancelled, once the
// Back has come or the next touch or key shows it never will.
const touches = new Set<number>();
let cancelled = false;
let cancelTimer = 0;
const holding = () => touches.size > 0 || cancelled;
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
  // Native vertical scrolling cancels the pointer too, but ends with
  // touchend. A system edge swipe sends touchcancel and still waits for Back.
  addEventListener('touchend', (e) => { if (cancelled && !e.touches.length) release(); }, opt);
  addEventListener('keydown', () => { if (cancelled) release(); }, opt);
}

function sync() {
  if (pending) return;
  for (const op of planHistory(at, stack)) {
    if (op.op === 'back') { if (!holding()) goBack(op.n); return; } // the rest once we are there
    write(op.op, op.mark);
  }
  listeners.forEach((fn) => fn());
}

// Takes layers off the top down to `depth`, closing each on the screen, top first. `alsoGone`: the layer below that
// has closed by itself (closed()), whose own layers are left to it. A layer that one of them opens as it closes
// (Settings' "Set" focusing the search) stays: only those that were open are taken off.
function closeTo(depth: number, alsoGone?: string) {
  const closing = stack.slice(depth);
  for (let n = closing.length - 1; n >= 0; n--) {
    // (by id: one of them may have been rewritten meanwhile, or closed already by another's close)
    const i = stack.findIndex((s) => s.id === closing[n].id);
    if (i < 0) continue;
    const e = stack[i];
    stack.splice(i, 1);
    if (parked.delete(e.id)) continue;
    const k = kinds.get(e.k);
    const below = [...(alsoGone ? [alsoGone] : []), ...closing.slice(0, n).map((c) => c.k)];
    if (k && k.within && k.within.some((w) => below.includes(w))) continue;
    try { if (k) k.close(); } catch (err) { console.warn(err); }
  }
}
// Opens these layers again, as they are in the entry the history is on; stops at the first that cannot be. One of an
// add-on not started yet (while the page starts): it and those above it wait for it.
function reopen(entries: readonly LayerEntry[]) {
  for (let n = 0; n < entries.length; n++) {
    const e = entries[n];
    const k = kinds.get(e.k);
    if (!k && !settled) {
      for (const w of entries.slice(n)) { stack.push(w); parked.add(w.id); }
      return true;
    }
    stack.push(e); // first: what it opens on top of it while reopening goes above it
    let ok = false;
    try { ok = !!(k && k.reopen && k.reopen({ d: e.d, h: e.h })); } catch (err) { console.warn(err); }
    if (!ok) {
      const i = stack.indexOf(e);
      if (i >= 0) closeTo(i);
      return false;
    }
  }
  return true;
}
// A kind has come (an add-on started): its parked layers open, and those parked above them as far as they can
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
  const s = ev.state && ev.state.layers;
  // a picture of the page before was already slid in by the browser (Android's back gesture): the sheet goes at once
  if ((ev as PopStateEvent & { hasUAVisualTransition?: boolean }).hasUAVisualTransition) {
    const html = document.documentElement;
    html.classList.add('ua-back');
    requestAnimationFrame(() => requestAnimationFrame(() => html.classList.remove('ua-back')));
  }
  if (cancelled) { cancelled = false; clearTimeout(cancelTimer); } // (the Back a cancelled touch was)
  if (pending) {
    pending = false;
    clearTimeout(pendingTimer);
    if (isMark(s)) at = s;
    sync();
    return;
  }
  if (!isMark(s)) {
    // an entry the page did not write (an address typed or pasted, a link to #…): what its address names, on the map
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
  if (a.kind === 'stale') {
    goBack(a.n); // Forward to an entry made before what is below it changed: back to where we were
    return;
  }
  if (a.kind === 'close') closeTo(stack.length - a.close);
  if (a.kind === 'reopen' || (a.kind === 'close' && stack.length < s.layers.length)) reopen(s.layers.slice(stack.length));
  sync(); // (a layer that could not open again: back past its entry; what changed: written into this one)
}

// The layers an address asks for (a link, an address typed in): each part that reads addresses says what it finds.
// A hash none of them takes is handed to `unclaimed` (an add-on's link while it is off: runtime.ts offers it).
const readers: { rank: number; read: (url: URL) => AddressLayers }[] = [];
let unclaimed: ((hash: string) => void) | null = null;
let unclaimedHash = '';
function fromAddress(url: URL): LayerEntry[] {
  const found = readers.slice().sort((a, b) => a.rank - b.rank).flatMap((r) => r.read(url)).map(({ k, part }) => entryOf(k, part));
  if (url.hash.length > 1 && !found.some((e) => e.h)) {
    if (!settled) unclaimedHash = url.hash; // (an add-on that has not started yet may take it)
    else if (unclaimed) unclaimed(url.hash);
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

/** A popup on the map (maplibre's) as a layer: open while it is, closed by Back. */
export function popupLayer(popup: { on(type: 'open' | 'close', fn: () => void): unknown; remove(): unknown }, kind: string): Layer {
  const L = LAYERS.kind(kind, { close: () => { popup.remove(); } });
  // gone by itself under another layer (a vehicle leaving the map under Settings): that one stays open, and this one's
  // entry goes once it is on top again
  let gone = false;
  popup.on('open', () => { gone = false; L.open(); });
  popup.on('close', () => { if (LAYERS.top() === kind || !L.isOpen()) L.closed(); else gone = true; });
  LAYERS.onChange(() => { if (gone && LAYERS.top() === kind) { gone = false; L.closed(); } });
  return L;
}

export const LAYERS = {
  /** Makes a kind of layer (once, as its part of the page starts, or as an add-on starts): its handle. */
  kind(kind: string, k: LayerKind): Layer {
    kinds.set(kind, k);
    if (started) queueMicrotask(unpark);
    return handle(kind);
  },
  /** The handle of a kind made elsewhere (to close it from here). */
  of: (kind: string): Layer => handle(kind),
  /** An add-on's kind going away (switched off): it closes, and stops being one. Only its own layer goes: Settings
   *  over it (switching it off there), or another add-on's, stays. */
  drop(kind: string) {
    const e = stack.find((s) => s.k === kind), shown = !!e && !parked.has(e.id); // (a parked one never opened)
    handle(kind).out();
    if (shown) try { kinds.get(kind)?.close(); } catch (err) { console.warn(err); }
    kinds.delete(kind);
  },
  /** `read` says which layers an address asks for (a link, an address typed in); `rank` puts them in order, bottom
   *  first (a journey 0, Settings and the event page above it). One that comes once the page has started (an
   *  add-on's) reads the address the page was opened with, if nothing took it. */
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
  /** Opens what an address names on top of what is open (a link an add-on answers, once it has been switched on). */
  openAddress(hash: string) {
    const url = new URL(location.href);
    url.hash = hash;
    // (those of its layers open already stay as they are: Settings, under its Add-ons page)
    reopen(fromAddress(url).filter((e) => !stack.some((s) => s.k === e.k)));
    schedule();
  },
  /** Replaces open layers with what a warm external link names (Android shortcut, widget, share, shared journey),
   *  without pushing a zombie WebView history entry or losing the link while a pop is in flight. */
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
  /** `fn` gets the hash of an address that nothing takes (a link to an add-on that is off), from settle() on. */
  onUnclaimed(fn: (hash: string) => void) { unclaimed = fn; },
  /** The add-ons have started (or will not): layers still waiting for theirs are given up. Returns the hash of the
   *  address the page was opened with if nothing took it. */
  settle(): string {
    if (settled) return '';
    settled = true;
    const left = unclaimedHash;
    unclaimedHash = '';
    unpark();
    return left;
  },
  /** The top layer, if any (its kind). */
  top: (): string | null => (stack.length ? stack[stack.length - 1].k : null),
  /** Called whenever the history has caught up with the layers. Returns what stops it (an add-on switched off). */
  onChange: (fn: () => void) => {
    listeners.push(fn);
    return () => { const i = listeners.indexOf(fn); if (i >= 0) listeners.splice(i, 1); };
  },
  /** Reads the address, opens what it asks for (or what this tab's entry had open before a reload), and from then
   *  on follows Back and Forward. `resume`: the layers of a page that was ended and started again without its history
   *  (the Android app: src/app/resume.ts), opened in place of the address's. */
  start(resume?: LayerEntry[] | null, initial?: string) {
    if (started) return;
    started = true;
    addEventListener('popstate', onPop);
    watchTouches();
    const s = history.state && history.state.layers;
    const early = stack; // (opened as the page loaded, before this)
    stack = [];
    if (isMark(s)) {
      // a reload, or the tab coming back: the entry's layers again, as far as they can be (a search or a popup cannot)
      at = s;
      reopen(s.layers);
    } else {
      // a new visit: the map first, then each layer the address names gets an entry of its own, so Back closes them
      // one at a time down to the map (Chrome lets Back skip these entries until the first tap on the page)
      const want = resume ?? fromAddress(new URL(location.href));
      write('replace', { pos: 0, floor: 0, layers: [] });
      // An initially raised phone sheet sits above the bare map. A reload
      // keeps its actual position, including an intentionally collapsed sheet.
      if (initial && !resume && !want.length && !early.length) reopen([entryOf(initial, undefined)]);
      reopen(want);
    }
    stack.push(...early);
    sync();
  },
};
