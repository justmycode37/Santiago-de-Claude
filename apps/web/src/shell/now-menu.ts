// What a card of the page Now offers on a right click or a long press.
import { h, kBtn } from '../app/ui-bits.ts';
import { LAYERS } from '../layers.ts';
export interface CardAction {
  label: string;
  sign: Node;
  run: () => void;
  alert?: boolean;
}
const HOLD_MS = 480;
let menu: HTMLElement | null = null,
  opener: HTMLElement | null = null;
const layer = LAYERS.kind('now-menu', { close: () => shut() });
function shut() {
  const had = menu?.contains(document.activeElement);
  menu?.remove();
  menu = null;
  if (had) opener?.focus({ preventScroll: true });
}
function open(at: { x: number; y: number }, from: HTMLElement, actions: CardAction[]) {
  shut();
  opener = from;
  const rows = actions.map((a) => {
    const b = kBtn(
      'now-menu-row' + (a.alert ? ' alert' : ''),
      null,
      () => {
        layer.close();
        a.run();
      },
      h('span', null, a.label),
      a.sign,
    );
    b.setAttribute('role', 'menuitem');
    return b;
  });
  menu = h('div', 'now-menu look-glass', rows);
  menu.setAttribute('role', 'menu');
  menu.addEventListener('keydown', (e) => {
    const i = rows.indexOf(document.activeElement as HTMLButtonElement),
      to = { ArrowDown: i + 1, ArrowUp: i - 1, Home: 0, End: rows.length - 1 }[e.key];
    if (to != null) e.preventDefault(), rows[(to + rows.length) % rows.length].focus();
    else if (e.key === 'Escape' || e.key === 'Tab') e.preventDefault(), e.stopPropagation(), layer.close();
  });
  menu.addEventListener('contextmenu', (e) => e.preventDefault());
  document.querySelector('.look-shell')!.append(menu);
  const box = { width: menu.offsetWidth, height: menu.offsetHeight }; // (it is still growing)
  menu.style.left = `${Math.max(8, Math.min(at.x, innerWidth - box.width - 8))}px`;
  menu.style.top = `${Math.max(8, at.y + box.height > innerHeight - 8 ? Math.min(at.y, innerHeight - 8) - box.height : at.y)}px`;
  layer.open();
  rows[0].focus({ preventScroll: true });
}
addEventListener(
  'pointerdown',
  (e) => {
    if (menu && !menu.contains(e.target as Node)) layer.close();
  },
  true,
);
export function cardMenu(card: HTMLElement, actions: () => CardAction[]) {
  const face = card.querySelector<HTMLElement>('.now-face')!;
  let timer = 0,
    from = { x: 0, y: 0 },
    held = false;
  const drop = () => clearTimeout(timer);
  card.addEventListener('contextmenu', (e) => {
    e.preventDefault();
    drop();
    if (menu && held) return;
    const box = face.getBoundingClientRect(),
      key = !e.clientX && !e.clientY;
    open(key ? { x: box.left + 24, y: box.bottom - 24 } : { x: e.clientX, y: e.clientY }, face, actions());
  });
  // (iOS sends no "contextmenu" for a finger that stays)
  card.addEventListener('pointerdown', (e) => {
    [held, from] = [false, { x: e.clientX, y: e.clientY }];
    drop();
    if (e.pointerType !== 'mouse')
      timer = window.setTimeout(() => {
        held = true;
        open(from, face, actions());
      }, HOLD_MS);
  });
  card.addEventListener('pointermove', (e) => {
    if (Math.hypot(e.clientX - from.x, e.clientY - from.y) > 8) drop();
  });
  for (const ev of ['pointerup', 'pointercancel'] as const) card.addEventListener(ev, drop);
  face.addEventListener(
    'click',
    (e) => {
      if (held) e.preventDefault(), e.stopImmediatePropagation(), (held = false);
    },
    true,
  );
}
