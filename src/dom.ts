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
  if (!developerMode()) return service + ' unavailable right now.';
  return service + (reason === 'off' ? ' unavailable: the Kante engine is switched off.' : ' unavailable: the Kante engine is not responding.');
}
