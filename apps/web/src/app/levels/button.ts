// The level of the station the map is at, beside the other round buttons, after the iPhone's LevelButton.swift: a tap opens them all under it, the uppermost first, each with its name, until one is
// chosen or the map is tapped.
import { h, kBtn, kSaid } from '../ui-bits.ts';
import { choose, levels, onLevels, type Level, type Shown } from './index.ts';
import { styled } from './style.ts';
import { wordsIn } from './words.ts';

const drawing = (paths: string) => {
  const t = document.createElement('template');
  t.innerHTML = `<svg class="look-icon" width="22" height="22" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">${paths}</svg>`;
  return t.content.firstChild!;
};
const STAIRS = '<path d="M3.6 19.4h4.2v-4.6H12v-4.6h4.2V5.6h4.2"/>',
  UP = '<path d="m6 14.7 6-6 6 6"/>',
  HOUSES =
    '<path d="M5 20V5.4C5 4.6 5.6 4 6.4 4h5.2c.8 0 1.4.6 1.4 1.4V20M13 10h4.6c.8 0 1.4.6 1.4 1.4V20M3.5 20h17M8 8h2M8 12h2M8 16h2M16 14v0M16 17v0"/>';
const wordsOf = (name: string): Node[] =>
  wordsIn(name).map((p) =>
    typeof p === 'string' ? document.createTextNode(p) : Object.assign(h('span', null, p.name), { translate: false }),
  );
let isOpen = false,
  asked: string | null = null,
  started = false;
/** Opens the levels of a station once the map is there (the list of stations leads to it); null: no more. */
export const openAt = (key: string | null) => {
  asked = key;
  draw(levels());
};
let draw: (s: Shown) => void = () => {};

export function start() {
  if (started) return;
  started = true;
  const list = Object.assign(h('div', 'look-levels-list'), { id: 'lookLevelsList' }),
    face = h('span', 'look-levels-face'),
    button = kBtn('look-round look-glass', 'Floors', () => set(!isOpen), face),
    value = Object.assign(h('span', 'sr-only'), { id: 'lookLevel' }),
    box = Object.assign(h('div', 'look-levels', button, value, list), { hidden: true });
  button.setAttribute('aria-describedby', value.id);
  button.setAttribute('aria-controls', list.id);
  list.setAttribute('role', 'group');
  list.setAttribute('aria-label', 'Floors');
  const tagOf = (f: Level) => Object.assign(h('b', null, f.tag), { translate: false });
  const line = (id: number | null, name: string, f: Level | null, on: boolean, isHere: boolean) => {
    const { level, isByHand, here } = levels(),
      b = kBtn(
        `look-level${isHere ? ' here' : ''}`,
        null,
        () => {
          set(false);
          choose(id !== null && level === id && isByHand ? here : id);
        },
        f && kSaid(`Level ${f.tag}`),
        h('span', 'look-level-name', h('span', null, f ? wordsOf(name) : name)),
        isHere && kSaid('You are here'),
        Object.assign(h('span', 'look-level-tag', f ? tagOf(f) : drawing(HOUSES)), { ariaHidden: 'true' }),
      );
    b.setAttribute('aria-pressed', String(on));
    return b;
  };
  let was = '';
  draw = (s) => {
    const { station, level, here } = s;
    if (!station) isOpen = false;
    const comes = !!station && asked === station.key;
    if (comes) [isOpen, asked] = [true, null];
    box.hidden = !station;
    box.classList.toggle('open', isOpen);
    box.classList.toggle('by-hand', s.isByHand && level !== null);
    list.hidden = !isOpen;
    button.setAttribute('aria-expanded', String(isOpen));
    button.setAttribute('aria-label', isOpen ? 'Close' : 'Floors');
    const now = station?.floors.find((f) => f.id === level);
    face.replaceChildren(isOpen ? drawing(UP) : now ? tagOf(now) : drawing(STAIRS));
    face.classList.toggle('here', !isOpen && !!now && here === now.id);
    value.replaceChildren(
      ...(isOpen
        ? []
        : now
          ? [h('span', null, `Level ${now.tag}`), ' ', h('span', null, wordsOf(now.name))]
          : ['From above']),
    );
    const key = JSON.stringify([isOpen, station?.key, level, here, s.isByHand]);
    if (!station || key === was) return;
    was = key;
    if (!isOpen) return list.replaceChildren();
    const at = [...list.children].indexOf(document.activeElement!);
    list.replaceChildren(
      line(null, 'From above', null, level === null, false),
      ...station.floors.map((f) => line(f.id, f.name, f, level === f.id, here === f.id)),
    );
    (list.children[at] as HTMLElement | undefined)?.focus({ preventScroll: true });
    const pressed = list.querySelector<HTMLElement>('[aria-pressed="true"]');
    pressed?.scrollIntoView({ block: 'nearest' });
    // (who chose the station in the list goes on here, and is not left at the top of the page)
    if (comes && (document.activeElement === document.body || document.activeElement?.tagName === 'CANVAS'))
      pressed?.focus({ preventScroll: true });
  };
  function set(open: boolean) {
    const inside = list.contains(document.activeElement);
    isOpen = open;
    draw(levels());
    if (!open && inside) button.focus({ preventScroll: true });
  }
  box.addEventListener('keydown', (e) => {
    if (!isOpen) return;
    if (e.key === 'Escape') return (e.stopPropagation(), set(false), button.focus());
    const step = { ArrowDown: 1, ArrowUp: -1 }[e.key];
    if (!step) return;
    e.preventDefault();
    const all = [button, ...list.children] as HTMLElement[];
    all[(all.indexOf(document.activeElement as HTMLElement) + step + all.length) % all.length].focus();
  });
  addEventListener('pointerdown', (e) => {
    if (isOpen && !box.contains(e.target as Node)) set(false);
  });
  onLevels(draw);
  void styled().then(() => {
    document.querySelector('.look-layers-btn')?.after(box);
    draw(levels());
  });
}
