// Small helpers for the page's elements, shared by the page, its other pages and the add-ons.

/** A new element, with its class and text. */
export const mk = <K extends keyof HTMLElementTagNameMap>(tag: K, cls?: string | null, text?: string | null): HTMLElementTagNameMap[K] => {
  const e = document.createElement(tag);
  if (cls) e.className = cls;
  if (text != null) e.textContent = text;
  return e;
};

/** An element that is all name (a place, an address, a street): as written, and never sent to the translator
 *  (src/translate.ts). A name inside a sentence: named() in src/names.ts. */
export const nameEl = <K extends keyof HTMLElementTagNameMap>(tag: K, cls: string | null, name: string): HTMLElementTagNameMap[K] => {
  const e = mk(tag, cls, name);
  e.setAttribute('translate', 'no');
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
/**
 * A search result's grey line as the page shows it: what the place is ("Train", "Tram, Bus", "Municipality"), in
 * spans of its own that App language translates, then the rest as written (distances, addresses, names): the
 * line's own text is never translated (src/translate.ts, NAMES). An address's line is all address, and so is a
 * line whose first part has a number in it ("Kramgasse 12", "3011 Bern": a place kept without what it is).
 */
export function subtitleNodes(sub: string, kind?: string): (Node | string)[] {
  if (!sub || kind === 'address') return [sub];
  const [what, ...rest] = sub.split(' · ');
  // (a postcode's own line is "Postcode 3011"; a part marked a name, src/names.ts, is never cut into spans)
  if ((kind !== 'postcode' && /\d/.test(what)) || what.includes('\u2068')) return [sub];
  const out: (Node | string)[] = [];
  what.split(', ').forEach((w, i) => out.push(...(i ? [', '] : []), mk('span', null, w)));
  return rest.length ? [...out, ' · ' + rest.join(' · ')] : out;
}

export const developerMode = () => typeof document !== 'undefined' && document.documentElement.classList.contains('dev-mode');
export function serviceUnavailable(service: string, reason: 'off' | 'down'): string {
  // (no connection at all, as the phone sees it: in a tunnel, underground, airplane mode; they come by themselves
  // when it is back, where the page asks again on 'online')
  if (reason === 'down' && typeof navigator !== 'undefined' && navigator.onLine === false) return `No connection. ${service} load once you're back online.`;
  if (!developerMode()) return service + ' unavailable right now.';
  return service + (reason === 'off' ? ' unavailable: the Kante engine is switched off.' : ' unavailable: the Kante engine is not responding.');
}
