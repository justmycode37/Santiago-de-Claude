// Small helpers for the page's elements, shared by the page, its other pages and the add-ons.

/** A new element, with its class and text. */
export const mk = <K extends keyof HTMLElementTagNameMap>(tag: K, cls?: string | null, text?: string | null): HTMLElementTagNameMap[K] => {
  const e = document.createElement(tag);
  if (cls) e.className = cls;
  if (text != null) e.textContent = text;
  return e;
};

// The developer options: Settings reflects the saved switch on the document, so lazy-loaded views share it too
export const developerMode = () => typeof document !== 'undefined' && document.documentElement.classList.contains('dev-mode');
export function serviceUnavailable(service: string, reason: 'off' | 'down'): string {
  // (no connection at all, as the phone sees it: in a tunnel, underground, airplane mode; they come by themselves
  // when it is back, where the page asks again on 'online')
  if (reason === 'down' && typeof navigator !== 'undefined' && navigator.onLine === false) return `No connection. ${service} load once you're back online.`;
  if (!developerMode()) return service + ' unavailable right now.';
  return service + (reason === 'off' ? ' unavailable: the Kante engine is switched off.' : ' unavailable: the Kante engine is not responding.');
}

/** Larger text (Android's font size, the browser's text scaling) reaches the page as a larger root font, which the
 *  layout's px widths do not follow: from 115 % on, the document is marked `big-text` and a few crowded rows give
 *  way (index.html). Again as the window changes, and as the page comes back in sight (the Android app also sends
 *  'resize' when the font size changes as it runs: MainActivity). */
export function watchTextScale() {
  const root = document.documentElement;
  // a text of 16 px as it comes out: Android's text zoom scales it, a browser's default font size (which the page's
  // px sizes do not follow) does not
  const probe = mk('span');
  probe.setAttribute('aria-hidden', 'true');
  probe.style.cssText = 'position:absolute;visibility:hidden;pointer-events:none;font-size:16px';
  document.body.append(probe);
  const check = () => root.classList.toggle('big-text', parseFloat(getComputedStyle(probe).fontSize) >= 16 * 1.15);
  check();
  addEventListener('resize', check);
  document.addEventListener('visibilitychange', check); // (back from Android's settings, the font size changed there)
}
