// What the parts of the page Now share: a quiet row, names left as they are, and drawing again without a jump.
import { h, kBtn } from '../app/ui-bits.ts';
import { icon } from './icons.ts';
export const plain = <T extends HTMLElement>(el: T) => Object.assign(el, { translate: false });
/** A name inside a sentence, as showToast() takes it. */
export const quoted = (name: string) => ({ asIs: `“${name}”` });
type Kid = Parameters<typeof h>[2];
/** One line that offers something, without a card's weight. `putAway`: a ✕ at its end, for who does not want it. */
export function quietRow(sign: Node, title: string, detail: Kid, run: () => void, putAway?: () => void) {
  const row = kBtn(
    'now-row',
    null,
    run,
    h('span', 'now-row-sign', sign),
    h('span', 'look-card-text', h('strong', null, title), detail && h('small', null, detail)),
    !putAway && icon('right', 17, 'end'),
  );
  return h('div', 'now-row-in', row, putAway && kBtn('now-row-x', 'Don’t show this again', putAway, icon('close', 18)));
}
export const quietLine = (sign: Node | null, text: string) => h('p', 'now-line', sign, h('span', null, text));
/** Puts `made` (each with its data-key) into `box`; one that looks as before stays the element it is, with its focus. */
export function putKeyed(box: HTMLElement, made: HTMLElement[]) {
  const old = new Map([...box.children].map((el) => [(el as HTMLElement).dataset.key, el as HTMLElement])),
    html = (el: HTMLElement) => shown.get(el) ?? '';
  const next = made.map((el) => {
    const was = old.get(el.dataset.key),
      now = el.outerHTML;
    if (was && html(was) === now) return was;
    shown.set(el, now);
    return el;
  });
  if (next.length === box.children.length && next.every((el, i) => el === box.children[i])) return;
  const at = document.activeElement as HTMLElement | null,
    held =
      at && box.contains(at)
        ? [(at.closest('[data-key]') as HTMLElement | null)?.dataset.key, at.dataset.do ?? '']
        : null;
  // (only what is another one is moved: an element put in anew loses its focus)
  next.forEach((el, i) => {
    if (box.children[i] !== el) box.insertBefore(el, box.children[i] ?? null);
  });
  while (box.children.length > next.length) box.lastElementChild!.remove();
  if (held && !box.contains(document.activeElement)) {
    const el = next.find((x) => x.dataset.key === held[0]) ?? next[0];
    (
      (el?.matches('button')
        ? el
        : el?.querySelector<HTMLElement>(held[1] ? `[data-do="${held[1]}"]` : 'button')) as HTMLElement | null
    )?.focus({ preventScroll: true });
  }
}
const shown = new WeakMap<HTMLElement, string>();
/** What is read stays where it is on the screen, whatever changes above it. */
export function steady(host: HTMLElement, items: () => Iterable<Element>, change: () => void) {
  if (host.scrollTop < 1) return change();
  const top = host.getBoundingClientRect().top,
    seen = [...items()].map((el) => ({ el, at: el.getBoundingClientRect() })).find(({ at }) => at.bottom > top + 60),
    y = host.scrollTop;
  change();
  if (!seen?.el.isConnected) return;
  // (a browser that keeps it by itself has done so by now, as the place is read anew)
  const by = seen.el.getBoundingClientRect().top - seen.at.top;
  if (Math.abs(by) > 0.5 && host.scrollTop === y) host.scrollTop = y + by;
}
/** The elements glide from where they were to where they are now. */
export function glide(items: () => Iterable<Element>, change: () => void) {
  if (matchMedia('(prefers-reduced-motion: reduce)').matches) return change();
  const was = new Map([...items()].map((el) => [el, el.getBoundingClientRect()]));
  change();
  for (const el of items()) {
    const a = was.get(el),
      b = el.getBoundingClientRect(),
      motion = { duration: 340, easing: 'cubic-bezier(.32,.72,0,1)' };
    if (!a) el.animate([{ opacity: 0, transform: 'scale(.97)' }, {}], motion);
    else if (Math.hypot(a.left - b.left, a.top - b.top) > 0.5)
      el.animate([{ transform: `translate(${a.left - b.left}px, ${a.top - b.top}px)` }, {}], motion);
  }
}
