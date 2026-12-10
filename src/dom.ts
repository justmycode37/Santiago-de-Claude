// Small helpers for the page's elements, shared by the page, its other pages and the add-ons.

/** A new element, with its class and text. */
export const mk = <K extends keyof HTMLElementTagNameMap>(tag: K, cls?: string | null, text?: string | null): HTMLElementTagNameMap[K] => {
  const e = document.createElement(tag);
  if (cls) e.className = cls;
  if (text != null) e.textContent = text;
  return e;
};

/** A delay as boards draw it, "+3′", in the class given; a screen reader hears "3 minutes late" instead (TalkBack
 *  reads the drawn sign as "plus 3 prime"). */
export function lateMark(min: number, cls: string): HTMLSpanElement {
  const e = mk('span', cls);
  const seen = mk('span', null, `+${min}′`);
  seen.setAttribute('aria-hidden', 'true');
  e.append(seen, mk('span', 'sr-only', ` ${min} ${min === 1 ? 'minute' : 'minutes'} late`));
  return e;
}

// The developer options: Settings reflects the saved switch on the document, so lazy-loaded views share it too
export const developerMode = () => typeof document !== 'undefined' && document.documentElement.classList.contains('dev-mode');
export function serviceUnavailable(service: string, reason: 'off' | 'down'): string {
  // (no connection at all, as the phone sees it: in a tunnel, underground, airplane mode; they come by themselves
  // when it is back, where the page asks again on 'online')
  if (reason === 'down' && typeof navigator !== 'undefined' && navigator.onLine === false) return `No connection. ${service} load once you're back online.`;
  if (!developerMode()) return service + ' unavailable right now.';
  return service + (reason === 'off' ? ' unavailable: the Kante engine is switched off.' : ' unavailable: the Kante engine is not responding.');
}
