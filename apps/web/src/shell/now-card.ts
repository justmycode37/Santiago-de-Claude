// A card of the page Now, of a place or of a journey you saved: its face, what shows behind it as it is moved aside, the pin and the bin for a mouse, its menu and keys.
import { h, kBtn } from '../app/ui-bits.ts';
import { cardMenu, type CardAction } from './now-menu.ts';
import { nowIcon } from './now-icons.ts';
import { keyMeans } from './now-rules.ts';
import type { Swipes } from './now-swipe.ts';
/** `swiped`: by the bin or a swipe, so the card goes to the side first. `atOnce`: a long swipe deletes it. */
export interface CardDoes {
  open(): void;
  pin(): void;
  remove(swiped: boolean): void;
  actions(): CardAction[];
  atOnce(): boolean;
}
const all = new WeakMap<Element, CardDoes>();

export function cardShell(key: string, swipes: Swipes, does: CardDoes) {
  const face = kBtn('look-card now-face', null, () => does.open()),
    acts = h('span', 'now-acts look-glass'),
    ground = h('span', 'now-ground'),
    root = h('div', 'now-card', ground, face, acts);
  root.dataset.key = key;
  all.set(root, does);
  const swipe = swipes.bind(root, face, {
    atOnce: does.atOnce,
    end: (rest) => (rest === 'pinned' ? does.pin() : does.remove(true)),
  });
  cardMenu(root, does.actions);
  const act = (what: string, sign: SVGSVGElement, run: () => void) => {
    const b = kBtn('now-act', what, run, sign);
    b.title = what;
    b.dataset.do = what;
    return b;
  };
  return {
    root,
    face,
    swipe,
    /** The signs for the pin, as it is pinned or not. */
    sign(pinned: boolean) {
      const held = acts.contains(document.activeElement) ? (document.activeElement as HTMLElement).dataset.do : null;
      acts.replaceChildren(
        act(pinned ? 'Unpin' : 'Pin', nowIcon(pinned ? 'unpin' : 'pinned', 20), does.pin),
        act('Remove', nowIcon('bin', 20), () => does.remove(false)),
      );
      if (held) (acts.children[held === 'Remove' ? 1 : 0] as HTMLElement).focus({ preventScroll: true });
      const bin = kBtn('now-bin', 'Remove', () => does.remove(true), nowIcon('bin', 23));
      bin.tabIndex = -1;
      ground.replaceChildren(h('span', 'now-pin', nowIcon(pinned ? 'unpin' : 'pinned', 23)), bin);
    },
  };
}
export type CardShell = ReturnType<typeof cardShell>;
/** P pins the card with the focus, else the one under the mouse; Delete deletes the one the keyboard is on. */
export function cardKeys(host: HTMLElement) {
  addEventListener('keydown', (e) => {
    if (
      e.defaultPrevented ||
      e.metaKey ||
      e.ctrlKey ||
      e.altKey ||
      host.inert ||
      document.querySelector('[aria-modal="true"]:not([hidden], [inert], [aria-hidden="true"]), .now-menu')
    )
      return;
    if (document.activeElement?.closest('input, textarea, select, [contenteditable]')) return;
    const at = (state: string) => host.querySelector<HTMLElement>(`.now-card${state}`),
      keyboard = at(':has(:focus-visible)'),
      mouse = at(':hover');
    const means = keyMeans(e.key, { keyboard: keyboard?.dataset.key ?? null, mouse: mouse?.dataset.key ?? null }),
      card = means && [keyboard, mouse].find((c) => c?.dataset.key === means.id),
      does = card && all.get(card);
    if (does) e.preventDefault(), means.does === 'pin' ? does.pin() : does.remove(false);
  });
}
