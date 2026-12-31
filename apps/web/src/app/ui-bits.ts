// Lightweight UI primitives, icons, badges, and text helpers shared across shell & app (without the map).
import { mk, type HChild } from '../dom.ts';
import { lineLabel, lineVars, modeOf, type LineLike, type LineMode } from './line-ui.ts';
import { KICON, kIcon, type KIconName } from './kicon.ts';

export { KICON, kIcon, type KIconName };
type HLeaf = Exclude<HChild, HChild[]>;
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
const attr = <T extends Element>(el: T, map: Record<string, string>) => (
  Object.entries(map).forEach(([k, v]) => el.setAttribute(k, v)), el
);

export const MODE_K: Record<LineMode, KIconName> = {
  train: 'rail',
  tram: 'tram',
  bus: 'bus',
  boat: 'boat',
  cable: 'cable',
};
export const MODE_NAME = { train: 'Train', tram: 'Tram', bus: 'Bus', boat: 'Boat', cable: 'Cable car' };
export const STEP_K = {
  depart: 'nav',
  walk: 'walk',
  'stairs-up': 'stairs-up',
  'stairs-down': 'stairs-down',
  arrive: 'flag',
} as const;

export const kSaid = (text: string) => h('span', 'sr-only', text);
export const slashBreaks = (name: string): (Node | string)[] =>
  name.split(/(?<=\/)(?=.)/).flatMap((part, k) => (k ? [document.createElement('wbr'), part] : [part]));
export const nameSpan = (name: string) => attr(h('span', null, slashBreaks(name)), { translate: 'no' });
export const kSeen = (...kids: HChild[]) => attr(h('span', null, ...kids), { 'aria-hidden': 'true' });
export const kDelay = (min: number) =>
  min
    ? h(
        'span',
        'delay ' + (min > 0 ? 'late' : 'early'),
        kSeen(`${min > 0 ? '+' : '−'}${Math.abs(min)} min`),
        kSaid(` ${Math.abs(min)} ${Math.abs(min) === 1 ? 'minute' : 'minutes'} ${min > 0 ? 'late' : 'early'}`),
      )
    : null;
export function kBadge(j: LineLike, size?: 'lg' | null, withIcon?: boolean) {
  const label = lineLabel(j),
    mode = modeOf(j.category);
  return lineVars(
    attr(
      h(
        'span',
        'badge' + (size ? ' ' + size : ''),
        withIcon || !label ? kIcon(MODE_K[mode] || 'bus', size === 'lg' ? 16 : 13) : null,
        label,
      ),
      {
        role: 'img',
        'aria-label': mode === 'train' ? label : `${MODE_NAME[mode] || 'Bus'} ${label}`,
      },
    ),
    j,
  );
}
export const chainIcon = (j: LineLike) => !(modeOf(j.category) === 'train' && /[A-Za-z]/.test(lineLabel(j)));
