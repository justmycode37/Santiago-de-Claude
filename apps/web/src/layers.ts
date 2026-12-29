export interface LayerEntry {
  k: string;
  id: string;
  d?: unknown;
  q?: Record<string, string>;
  h?: string;
}
/** `flat`: its layers up to `floor` are one step, the first of the site. */
export interface HistoryMark {
  pos: number;
  floor: number;
  layers: LayerEntry[];
  flat?: boolean;
}
export type HistoryOp =
  { op: 'back'; n: number } | { op: 'replace'; mark: HistoryMark } | { op: 'push'; mark: HistoryMark };
export type Arrival =
  | { kind: 'close'; close: number }
  | { kind: 'reopen'; open: LayerEntry[] }
  | { kind: 'stale'; n: number }
  | { kind: 'same' };
export interface LayerPart {
  d?: unknown;
  h?: string;
}
export interface LayerKind {
  close(): void;
  reopen?(part: LayerPart): boolean /** Back while it is on top: true, it stays (and is behind another now). */;
  back?(): boolean;
  /** Back from here leaves the site: it and all below it are the first step. */ first?(d: unknown): boolean;
  /** An address is opened meanwhile (a link, a shortcut): 'beside', it stays and that opens over it; 'kept', it stays and that does not open; else it closes first. */
  address?(hash: string): 'beside' | 'kept' | null;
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
export function sharedDepth(a: readonly LayerEntry[], b: readonly LayerEntry[]): number {
  let i = 0;
  while (i < a.length && i < b.length && a[i].id === b[i].id) i++;
  return i;
}
const sameEntry = (a: LayerEntry, b: LayerEntry) =>
  a.id === b.id && a.k === b.k && JSON.stringify([a.d, a.q, a.h]) === JSON.stringify([b.d, b.q, b.h]);
const sameStack = (a: readonly LayerEntry[], b: readonly LayerEntry[]) =>
  a.length === b.length && a.every((e, i) => sameEntry(e, b[i]));
export function planHistory(atMark: HistoryMark, want: readonly LayerEntry[], first = 0): HistoryOp[] {
  const ops: HistoryOp[] = [],
    shared = sharedDepth(atMark.layers, want),
    flat = first ? { flat: true } : {};
  if (first ? !atMark.flat || atMark.floor !== first || shared < first : atMark.flat) {
    if (atMark.pos > 0) return [{ op: 'back', n: atMark.pos }]; // (and from there on again)
    const steps = want.slice(first).map(
      (_, i): HistoryOp => ({
        op: 'push',
        mark: { pos: i + 1, floor: first, layers: want.slice(0, first + i + 1), ...flat },
      }),
    );
    return [{ op: 'replace', mark: { pos: 0, floor: first, layers: want.slice(0, first), ...flat } }, ...steps];
  }
  let back = atMark.layers.length - Math.max(shared, atMark.floor),
    pos = atMark.pos - back,
    floor = atMark.floor,
    have = shared;
  if (back > 0 && want.length > shared && shared >= atMark.floor) [back, pos, have] = [back - 1, pos + 1, shared + 1];
  else if (shared < atMark.floor) floor = shared;
  if (back > 0) ops.push({ op: 'back', n: back });
  const entryNow = back > 0 ? atMark.layers.slice(0, atMark.layers.length - back) : atMark.layers,
    rewritten = want.slice(0, have);
  if (!sameStack(entryNow, rewritten) || floor !== atMark.floor)
    ops.push({ op: 'replace', mark: { pos, floor, layers: rewritten, ...flat } });
  for (let i = have; i < want.length; i++)
    ops.push({ op: 'push', mark: { pos: ++pos, floor, layers: want.slice(0, i + 1), ...flat } });
  return ops;
}
export function arrive(onScreen: readonly LayerEntry[], wasAt: HistoryMark | null, to: HistoryMark): Arrival {
  if (wasAt?.flat && !to.flat && to.pos > wasAt.pos) return { kind: 'stale', n: to.pos - wasAt.pos }; // (Forward, into what was before all became one step)
  const shared = sharedDepth(onScreen, to.layers);
  if (shared === onScreen.length && shared === to.layers.length) return { kind: 'same' };
  if (shared === to.layers.length) return { kind: 'close', close: onScreen.length - shared };
  if (shared === onScreen.length) return { kind: 'reopen', open: to.layers.slice(shared) };
  return wasAt && to.pos > wasAt.pos
    ? { kind: 'stale', n: to.pos - wasAt.pos }
    : { kind: 'close', close: onScreen.length - shared };
}
export function addressOf(
  path: string,
  search: string,
  layers: readonly LayerEntry[],
  ours: readonly string[],
): string {
  const key = (part: string) => {
    try {
      return decodeURIComponent(part.split('=')[0].replace(/\+/g, ' '));
    } catch {
      return part;
    }
  };
  const kept = search
      .replace(/^\?/, '')
      .split('&')
      .filter((part) => part && !ours.includes(key(part))),
    q: Record<string, string> = {};
  let hash = '';
  layers.forEach((l) => (l.q && Object.assign(q, l.q), l.h && (hash = l.h)));
  const enc = (v: string) => encodeURIComponent(v).replace(/%2C/g, ',').replace(/%7E/g, '~').replace(/%3A/g, ':');
  const s = [...kept, ...Object.entries(q).map(([k, v]) => `${enc(k)}=${enc(v)}`)].join('&');
  return path + (s ? '?' + s : '') + (hash ? '#' + hash : '');
}
export const isMark = (v: unknown): v is HistoryMark =>
  ((m) =>
    !!m &&
    typeof m === 'object' &&
    Number.isInteger(m.pos) &&
    Number.isInteger(m.floor) &&
    Array.isArray(m.layers) &&
    m.floor >= 0 &&
    m.floor <= m.layers.length &&
    m.layers.every((l) => !!l && typeof l.k === 'string' && typeof l.id === 'string'))(v as HistoryMark | null);
/** `v` as a mark without the layers of `gone`, if it is one. */
export function markIn(v: unknown, gone: ReadonlySet<string>): HistoryMark | null {
  if (!isMark(v)) return null;
  const here = (l: LayerEntry) => !gone.has(l.k);
  return v.layers.every(here)
    ? v
    : { ...v, floor: v.layers.slice(0, v.floor).filter(here).length, layers: v.layers.filter(here) };
}
const kinds = new Map<string, LayerKind>(),
  parked = new Set<string>(),
  touches = new Set<number>();
const listeners: (() => void)[] = [],
  readers: { rank: number; read: (url: URL) => AddressLayers }[] = [];
const S = {
  stack: [] as LayerEntry[],
  at: { pos: 0, floor: 0, layers: [] } as HistoryMark,
  unclaimed: null as ((hash: string) => void) | null,
  pending: false,
  pendingTimer: 0,
  queued: false,
  started: false,
  settled: false,
  seq: 0,
  cancelled: false,
  cancelTimer: 0,
  unclaimedHash: '',
  gone: new Set<string>() as ReadonlySet<string>,
};
const newId = () => `${Date.now().toString(36)}-${(++S.seq).toString(36)}`,
  holding = () => touches.size > 0 || S.cancelled;
const urlOf = (layers: readonly LayerEntry[]) => addressOf(location.pathname, location.search, layers, []);
const hashUrl = (hash: string) => Object.assign(new URL(location.href), { hash });
const safeClose = (k: LayerKind | undefined) => {
  try {
    k?.close();
  } catch (err) {
    console.warn(err);
  }
};
const setCancel = (ms = 0) => (
  clearTimeout(S.cancelTimer), (S.cancelled = ms > 0), void (ms && (S.cancelTimer = window.setTimeout(release, ms)))
);
const addSub = <T>(list: T[], item: T) => (
  list.push(item), () => ((i) => i >= 0 && list.splice(i, 1))(list.indexOf(item))
);
const entryOf = (k: string, part: LayerPart | undefined, id = newId()): LayerEntry => ({
  k,
  id,
  ...(part?.d !== undefined && { d: part.d }),
  ...(part?.h && { h: part.h }),
});
function write(op: 'push' | 'replace', mark: HistoryMark) {
  try {
    history[op === 'push' ? 'pushState' : 'replaceState']({ layers: mark }, '', urlOf(mark.layers));
  } catch {}
  S.at = mark;
}
const schedule = () => {
  if (!S.queued && S.started) (S.queued = true), queueMicrotask(() => ((S.queued = false), sync()));
};
function goBack(n: number) {
  S.pending = true;
  clearTimeout(S.pendingTimer);
  S.pendingTimer = window.setTimeout(
    () => S.pending && ((S.pending = false), (S.at = stateMark(history.state) ?? S.at), sync()),
    1500,
  );
  history.go(-n);
}
const stateMark = (state: unknown) => markIn((state as { layers?: unknown } | null)?.layers, S.gone);
const release = () => (setCancel(0), !holding() && schedule());
const watchTouches = () =>
  (
    [
      [
        'pointerdown',
        (e: PointerEvent) => {
          if (e.pointerType === 'touch') (S.cancelled = false), touches.add(e.pointerId);
        },
      ],
      [
        'pointerup',
        (e: PointerEvent) => {
          if (touches.delete(e.pointerId) && !touches.size) release();
        },
      ],
      [
        'pointercancel',
        (e: PointerEvent) => {
          if (touches.delete(e.pointerId) && !touches.size) setCancel(10000);
        },
      ],
      [
        'touchend',
        (e: TouchEvent) => {
          if (S.cancelled && !e.touches.length) release();
        },
      ],
      [
        'keydown',
        () => {
          if (S.cancelled) release();
        },
      ],
    ] as const
  ).forEach(([ev, fn]) => addEventListener(ev, fn as EventListener, { capture: true, passive: true }));
function sync() {
  if (S.pending) return;
  for (const op of planHistory(S.at, S.stack, S.stack.findIndex((e) => kinds.get(e.k)?.first?.(e.d)) + 1)) {
    if (op.op === 'back') return holding() ? undefined : goBack(op.n);
    write(op.op, op.mark);
  }
  listeners.forEach((fn) => fn());
}
function closeTo(depth: number, alsoGone?: string) {
  const closing = S.stack.slice(depth);
  for (let n = closing.length - 1; n >= 0; n--) {
    const i = S.stack.findIndex((s) => s.id === closing[n].id),
      [e] = i < 0 ? [] : S.stack.splice(i, 1);
    if (!e || parked.delete(e.id)) continue;
    const k = kinds.get(e.k),
      below = [...(alsoGone ? [alsoGone] : []), ...closing.slice(0, n).map((c) => c.k)];
    if (!k?.within?.some((w) => below.includes(w))) safeClose(k);
  }
}
function reopen(entries: readonly LayerEntry[]) {
  for (let n = 0; n < entries.length; n++) {
    const e = entries[n],
      k = kinds.get(e.k);
    if (!k && !S.settled)
      return ((rest) => (S.stack.push(...rest), rest.forEach((w) => parked.add(w.id)), true))(entries.slice(n));
    S.stack.push(e);
    let ok = false;
    try {
      ok = !!k?.reopen?.({ d: e.d, h: e.h });
    } catch (err) {
      console.warn(err);
    }
    if (!ok) return (((i) => i >= 0 && closeTo(i))(S.stack.indexOf(e)), false);
  }
  return true;
}
function unpark() {
  const first = S.stack.findIndex((e) => parked.has(e.id));
  if (first < 0 || (!kinds.has(S.stack[first].k) && !S.settled)) return;
  const waiting = S.stack.splice(first);
  waiting.forEach((e) => parked.delete(e.id));
  applyAddress(waiting);
}
function onPop(ev: PopStateEvent) {
  const s = stateMark(ev.state);
  if ((ev as PopStateEvent & { hasUAVisualTransition?: boolean }).hasUAVisualTransition) {
    document.documentElement.classList.add('ua-back');
    requestAnimationFrame(() => requestAnimationFrame(() => document.documentElement.classList.remove('ua-back')));
  }
  if (S.cancelled) setCancel(0);
  if (S.pending) return ((S.pending = false), clearTimeout(S.pendingTimer), s && (S.at = s), sync());
  if (!s) {
    if (!makeWay(location.hash)) return ((S.at = { ...S.at, pos: S.at.pos + 1 }), goBack(1));
    reopen(fromAddress(new URL(location.href)));
    write('replace', { pos: S.at.pos + 1, floor: S.stack.length, layers: S.stack.slice() });
    return listeners.forEach((fn) => fn());
  }
  const under = sharedDepth(S.stack, s.layers) === s.layers.length && S.stack.length > s.layers.length;
  if (under && kinds.get(S.stack.at(-1)!.k)?.back?.()) return ((S.at = s), sync());
  const a = arrive(S.stack, S.at, (S.at = s));
  if (a.kind === 'stale') return goBack(a.n);
  if (a.kind === 'close') closeTo(S.stack.length - a.close);
  if (a.kind === 'reopen' || (a.kind === 'close' && S.stack.length < s.layers.length))
    reopen(s.layers.slice(S.stack.length));
  sync();
}
/** Closes what an address that is opened replaces. False: it is not to open. */
function makeWay(hash: string): boolean {
  const how = S.stack.map((e) => kinds.get(e.k)?.address?.(hash)).find(Boolean);
  if (!how) closeTo(0);
  return how !== 'kept';
}
function fromAddress(url: URL): LayerEntry[] {
  const found = readers
    .slice()
    .sort((a, b) => a.rank - b.rank)
    .flatMap((r) => r.read(url))
    .map(({ k, part }) => entryOf(k, part));
  if (url.hash.length > 1 && !found.some((e) => e.h))
    S.settled ? S.unclaimed?.(url.hash) : (S.unclaimedHash = url.hash);
  return found;
}
function handle(kind: string): Layer {
  const index = () => S.stack.findIndex((e) => e.k === kind);
  const whenOpen = (fn: (i: number) => void) => () => ((i) => i >= 0 && (fn(i), schedule()))(index());
  return {
    kind,
    isOpen: () => index() >= 0,
    close: whenOpen((i) => closeTo(i)),
    open(part) {
      const i = index(),
        e = entryOf(kind, part, i < 0 ? undefined : S.stack[i].id);
      if (i >= 0 && JSON.stringify(e) === JSON.stringify(S.stack[i]) && !parked.has(e.id)) return;
      parked.delete(e.id);
      i < 0 ? S.stack.push(e) : (S.stack[i] = e);
      schedule();
    },
    closed: whenOpen((i) => {
      const staying = S.stack.slice(i + 1).filter((e) => kinds.get(e.k)?.stays);
      S.stack = S.stack.filter((e) => !staying.includes(e));
      closeTo(i + 1, kind);
      S.stack.splice(i, 1);
      S.stack.push(...staying);
    }),
    out: whenOpen((i) => (parked.delete(S.stack[i].id), S.stack.splice(i, 1))),
  };
}
export function popupLayer(
  popup: { on(type: 'open' | 'close', fn: () => void): unknown; remove(): unknown },
  kind: string,
): Layer {
  const L = LAYERS.kind(kind, {
    close: () => {
      popup.remove();
    },
  });
  let gone = false;
  popup.on('open', () => ((gone = false), L.open()));
  popup.on('close', () => (LAYERS.top() === kind || !L.isOpen() ? L.closed() : (gone = true)));
  LAYERS.onChange(() => {
    if (gone && LAYERS.top() === kind) (gone = false), L.closed();
  });
  return L;
}
const applyAddress = (entries: readonly LayerEntry[]) => (reopen(entries), schedule());
export const LAYERS = {
  of: (kind: string): Layer => handle(kind),
  onUnclaimed: (fn: (hash: string) => void) => {
    S.unclaimed = fn;
  },
  top: (): string | null => S.stack.at(-1)?.k ?? null,
  onChange: (fn: () => void) => addSub(listeners, fn),
  kind: (kind: string, k: LayerKind): Layer => (kinds.set(kind, k), S.started && queueMicrotask(unpark), handle(kind)),
  drop(kind: string) {
    const e = S.stack.find((s) => s.k === kind),
      shown = !!e && !parked.has(e.id);
    handle(kind).out();
    if (shown) safeClose(kinds.get(kind));
    kinds.delete(kind);
  },
  readAddress(rank: number, read: (url: URL) => AddressLayers): () => void {
    const off = addSub(readers, { rank, read }),
      found =
        S.started && S.unclaimedHash && !S.settled
          ? read(hashUrl(S.unclaimedHash)).map(({ k, part }) => entryOf(k, part))
          : [];
    if (found.length) (S.unclaimedHash = ''), applyAddress(found);
    return off;
  },
  openAddress: (hash: string) =>
    applyAddress(fromAddress(hashUrl(hash)).filter((e) => !S.stack.some((s) => s.k === e.k))),
  replaceAddress: (hash: string) => (
    touches.clear(), setCancel(0), void (makeWay(hash) && applyAddress(fromAddress(hashUrl(hash))))
  ),
  settle: (): string =>
    S.settled
      ? ''
      : ((left) => (Object.assign(S, { settled: true, unclaimedHash: '' }), unpark(), left))(S.unclaimedHash),
  /** `gone`: kinds that an address or a tab of before may still hold, and that are not there now. */
  start(resume?: LayerEntry[] | null, initial?: string, gone: readonly string[] = []) {
    if (S.started) return;
    S.started = true;
    S.gone = new Set(gone);
    addEventListener('popstate', onPop);
    watchTouches();
    const s = stateMark(history.state),
      early = S.stack,
      kept = resume?.filter((l) => !S.gone.has(l.k)),
      want = s ? s.layers : kept?.length ? kept : fromAddress(new URL(location.href));
    S.stack = [];
    if (s) S.at = s;
    else write('replace', { pos: 0, floor: 0, layers: [] });
    reopen(
      initial && s !== (history.state?.layers ?? null) && !want.length && !early.length
        ? [entryOf(initial, undefined)]
        : want,
    );
    S.stack.push(...early);
    sync();
  },
};
