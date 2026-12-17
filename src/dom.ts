export const mk = <K extends keyof HTMLElementTagNameMap>(tag: K, cls?: string | null, text?: string | null): HTMLElementTagNameMap[K] => {
  const e = document.createElement(tag);
  if (cls) e.className = cls;
  if (text != null) e.textContent = text;
  return e;
};

export function lateMark(min: number, cls: string): HTMLSpanElement {
  const e = mk('span', cls);
  const seen = mk('span', null, `+${min}′`);
  seen.setAttribute('aria-hidden', 'true');
  e.append(seen, mk('span', 'sr-only', ` ${min} ${min === 1 ? 'minute' : 'minutes'} late`));
  return e;
}

export function subtitleNodes(sub: string, kind?: string): (Node | string)[] {
  if (!sub || kind === 'address') return [sub];
  const [what, ...rest] = sub.split(' · ');
  const out: (Node | string)[] = [];
  what.split(', ').forEach((w, i) => out.push(...(i ? [', '] : []), mk('span', null, w)));
  return rest.length ? [...out, ' · ' + rest.join(' · ')] : out;
}

export const developerMode = () => typeof document !== 'undefined' && document.documentElement.classList.contains('dev-mode');

export function serviceUnavailable(service: string, reason: 'off' | 'down'): string {
  if (reason === 'down' && typeof navigator !== 'undefined' && navigator.onLine === false) return `No connection. ${service} load once you're back online.`;
  if (!developerMode()) return service + ' unavailable right now.';
  return service + (reason === 'off' ? ' unavailable: the Kante engine is switched off.' : ' unavailable: the Kante engine is not responding.');
}
