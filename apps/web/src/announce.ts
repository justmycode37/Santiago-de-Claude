type ElLike = { contains(n: unknown): boolean };
type Focusable = {
  isConnected: boolean;
  tabIndex: number;
  hasAttribute(n: string): boolean;
  classList: { add(c: string): void };
  focus(o?: { preventScroll?: boolean }): void;
};
type AnnounceHost = {
  document?: {
    getElementById?(id: string): { textContent: string | null } | null;
    activeElement?: unknown;
    body?: unknown;
    visibilityState?: string;
  };
  APP_LANG?: { say?(t: string, fn: (s: string) => void): void };
  navigator?: { vibrate?: (pattern: number[]) => boolean };
  Capacitor?: { Plugins?: { AppBridge?: { vibrate?: (opts: { pattern: number[] }) => Promise<unknown> } } };
};
export type Said = string | { asIs: string };
let timer: ReturnType<typeof setTimeout> | undefined,
  last = '',
  lastAt = 0,
  seq = 0;
const textOf = (p: Said) => (typeof p === 'string' ? p : p.asIs);
export function announce(parts: string | readonly Said[], quietMs = 0) {
  const g = globalThis as AnnounceHost,
    el = typeof g.document?.getElementById === 'function' ? g.document.getElementById('srSay') : null;
  const all = (typeof parts === 'string' ? [parts] : parts).filter((p) => textOf(p).trim()),
    list = all.map(textOf),
    text = list.join(' '),
    now = Date.now();
  if (!el || !text || (text === last && now - lastAt < quietMs)) return;
  const id = ++seq;
  [last, lastAt, el.textContent] = [text, now, ''];
  clearTimeout(timer);
  let said = false;
  const put = (t: string) =>
    !said &&
    id === seq &&
    ((said = true),
    (el.textContent = t),
    setTimeout(() => {
      if (id === seq) el.textContent = '';
    }, 7000));
  timer = setTimeout(() => {
    const say = g.APP_LANG?.say;
    if (!say) return void put(text);
    const got: string[] = [];
    let left = list.length;
    all.forEach((p, i) => {
      const done = (t: string) => got[i] === undefined && ((got[i] = t), !--left && put(got.join(' ')));
      typeof p === 'string' ? say(p, done) : done(p.asIs);
    });
    setTimeout(() => put(list.map((p, i) => got[i] ?? p).join(' ')), 2000);
  }, 120);
}
export function focusOn(el: Focusable | null | undefined, within?: ElLike | null | (ElLike | null)[]) {
  const doc = (globalThis as AnnounceHost).document,
    a = doc?.activeElement;
  if (!el?.isConnected || !doc || (a && a !== doc.body && ![within].flat().some((w) => w?.contains(a)))) return;
  if (el.tabIndex < 0 && !el.hasAttribute('tabindex')) (el.tabIndex = -1), el.classList.add('sr-focus');
  el.focus({ preventScroll: true });
}
export const BUZZ = [180, 120, 180];
const buzzed = new WeakMap<object, Set<string>>();
export const buzzDue = (trip: object, ride: string, following: boolean, on: boolean): boolean =>
  following &&
  on &&
  ((done) => !done.has(ride) && !!done.add(ride))(buzzed.get(trip) ?? buzzed.set(trip, new Set()).get(trip)!);
export function buzzAtStop(trip: object, ride: string, following: boolean, on: boolean): boolean {
  const g = globalThis as AnnounceHost;
  if (g.document?.visibilityState === 'hidden' || !buzzDue(trip, ride, following, on)) return false;
  try {
    if (g.navigator?.vibrate?.(BUZZ)) return true;
  } catch {}
  const nativeVib = g.Capacitor?.Plugins?.AppBridge?.vibrate;
  return typeof nativeVib === 'function' && (void nativeVib({ pattern: BUZZ }).catch(() => {}), true);
}
