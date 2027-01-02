export type HChild = Node | string | number | false | null | undefined | HChild[];
type HLeaf = Exclude<HChild, HChild[]>;

export function mk<K extends keyof HTMLElementTagNameMap>(
  tag: K,
  cls?: string | null,
  text?: string | null,
): HTMLElementTagNameMap[K] {
  const e = document.createElement(tag);
  if (cls) e.className = cls;
  if (text != null) e.textContent = text;
  return e;
}

export function h<K extends keyof HTMLElementTagNameMap>(
  tag: K,
  cls?: string | null,
  ...kids: HChild[]
): HTMLElementTagNameMap[K] {
  const e = mk(tag, cls);
  for (const k of (kids as unknown[]).flat(Infinity) as HLeaf[])
    if (k != null && k !== false && k !== '') e.append(typeof k === 'object' ? k : String(k));
  return e;
}

export const kBtn = (cls: string, label: string | null, onClick: (e: MouseEvent) => void, ...kids: HChild[]) => {
  const b = Object.assign(h('button', cls, ...kids), { type: 'button' });
  if (label) b.setAttribute('aria-label', label);
  b.addEventListener('click', onClick);
  return b;
};

export function lateMark(min: number, cls: string): HTMLSpanElement {
  const n = Math.abs(min),
    early = min < 0,
    e = mk('span', early ? `${cls} early` : cls),
    seen = mk('span', null, `${early ? '−' : '+'}${n}′`);
  seen.setAttribute('aria-hidden', 'true');
  e.append(seen, mk('span', 'sr-only', ` ${n} ${n === 1 ? 'minute' : 'minutes'} ${early ? 'early' : 'late'}`));
  return e;
}

export function subtitleNodes(sub: string, kind?: string): (Node | string)[] {
  if (!sub || kind === 'address') return [sub];
  const [what, ...rest] = sub.split(' · ');
  const out = what
    .split(', ')
    .flatMap((w, i): (Node | string)[] => (i ? [', ', mk('span', null, w)] : [mk('span', null, w)]));
  return rest.length ? [...out, ' · ' + rest.join(' · ')] : out;
}

export const developerMode = () =>
  typeof document !== 'undefined' && document.documentElement.classList.contains('dev-mode');

export function serviceUnavailable(service: string, reason: 'off' | 'down'): string {
  if (reason === 'down' && typeof navigator !== 'undefined' && navigator.onLine === false)
    return `No connection. ${service} load once you're back online.`;
  if (!developerMode()) return `${service} unavailable right now.`;
  return `${service} unavailable: the Kante engine is ${reason === 'off' ? 'switched off' : 'not responding'}.`;
}
