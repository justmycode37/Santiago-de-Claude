// ---- Said to a screen reader, with nothing new to see: the number of search results, a toast, a live change to the
//      journey followed. One polite live region (#srSay in index.html): what is said waits for what TalkBack is
//      reading. It is marked translate="no": the words are put there already in the app's language (APP_LANG.say),
//      so TalkBack hears them once, not in English and then again translated. ----
// Touches the page only when called (the tests import modules that import this one without a page).

let timer: ReturnType<typeof setTimeout> | undefined;
let last = '', lastAt = 0, seq = 0;

/** Says `text` once, politely. The same text again within `quietMs` is not said twice. */
export function announce(text: string, quietMs = 0) {
  if (typeof document === 'undefined' || typeof document.getElementById !== 'function') return;
  const el = document.getElementById('srSay');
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
    say(text, put);
    setTimeout(() => put(text), 2000); // no translation in time (no connection): the English
  }, 120);
}
