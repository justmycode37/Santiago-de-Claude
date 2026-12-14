// ---- Said to a screen reader, with nothing new to see: the number of search results, a toast, a live change to the
//      journey followed. One polite live region (#srSay in index.html): what is said waits for what TalkBack is
//      reading. It is marked translate="no": the words are put there already in the app's language (APP_LANG.say),
//      so TalkBack hears them once, not in English and then again translated. ----
// Touches the page only when called (the tests import modules that import this one without a page).

/** A part said with the country of the stop whose boarding point it names ("ch", "de", "at"; null: none). */
export interface StopSaid { text: string; country: string | null }

let timer: ReturnType<typeof setTimeout> | undefined;
let last = '', lastAt = 0, seq = 0;

/** Says `text` once, politely. The same text again within `quietMs` is not said twice. Parts (["3 of 5.", a
 *  direction]) are put in the app's language each on its own and said together: a part the screen shows too is
 *  translated as it is there, not sent again inside a new sentence. A part that names a stop's boarding point comes
 *  with the stop's country, whose word for it it is said in (src/platform-word.ts). */
export function announce(parts: string | readonly (string | StopSaid)[], quietMs = 0) {
  if (typeof document === 'undefined' || typeof document.getElementById !== 'function') return;
  const el = document.getElementById('srSay');
  const list = (typeof parts === 'string' ? [parts] : parts).map((p) => (typeof p === 'string' ? { text: p, country: null } : p)).filter((p) => p.text);
  const text = list.map((p) => p.text).join(' ');
  if (!el || !text) return;
  const now = Date.now();
  if (text === last && now - lastAt < quietMs) return;
  last = text;
  lastAt = now;
  const id = ++seq;
  // emptied first and filled a moment later: the same words twice are a change too, and are read again
  el.textContent = '';
  clearTimeout(timer);
  let said = false;
  const put = (t: string) => {
    if (said || id !== seq) return;
    said = true;
    el.textContent = t;
    // emptied again after a while (not said: only added words are): nothing old left to find by swiping
    setTimeout(() => { if (id === seq) el.textContent = ''; }, 7000);
  };
  timer = setTimeout(() => {
    const say = typeof window !== 'undefined' ? window.APP_LANG?.say : undefined;
    if (!say) { put(text); return; }
    const got: string[] = [];
    let left = list.length;
    list.forEach((p, i) => say(p.text, (t) => {
      if (got[i] !== undefined) return;
      got[i] = t;
      if (!--left) put(got.join(' '));
    }, p.country));
    // no translation in time (no connection): the parts translated so far, and the English of the others
    setTimeout(() => put(list.map((p, i) => got[i] ?? p.text).join(' ')), 2000);
  }, 120);
}

/** Moves the focus to `el` (a sheet's heading: made focusable for it) as the sheet opens, so that a screen reader goes
 *  on there, not from a button that is gone. Only when the focus is nowhere (on the page's body: what had it has just
 *  gone) or inside `within`: never away from what you are typing in. */
export function focusOn(el: HTMLElement | null | undefined, within?: Element | null | (Element | null)[]) {
  if (!el || typeof document === 'undefined' || !el.isConnected) return;
  const a = document.activeElement, parts = Array.isArray(within) ? within : [within];
  if (a && a !== document.body && !parts.some((w) => w && w.contains(a))) return;
  if (el.tabIndex < 0 && !el.hasAttribute('tabindex')) {
    el.tabIndex = -1;
    el.classList.add('sr-focus'); // (no focus ring on a heading: it is not something to press)
  }
  el.focus({ preventScroll: true });
}
