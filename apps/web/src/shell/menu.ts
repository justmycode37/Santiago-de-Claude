// The side menu: its words on a blur that is stronger the further left, with nothing dimmed. On a phone it slides over the page and closes
// again; on a desktop it is the sidebar and stays, until the two lines fold it away. Beside a column only its icons are left, and it opens over the page.
import { h, kBtn } from '../app/ui-bits.ts';
import { runApp } from '../app/app-bridge.ts';
import { LAYERS } from '../layers.ts';
import { load, reloadNote } from '../lazy.ts';
import { SETTINGS } from '../settings.ts';
import { currentTheme, onThemeChange, setTheme } from '../theme.ts';
import { showToast } from '../toast.ts';
import { icon, type IconName } from './icons.ts';
import { PAGES, currentPage, go, onPage, type Page, type Side } from './pages.ts';
import { BESIDE, COLUMN, ICONS, OVER, masks, type Veil, type Word } from './menu-veil.ts';
import { sideOver } from './side-over.ts';
import { openSearch, openSearchFrom } from './strip.ts';
export const PAGE_NAME: Record<Page, string> = { now: 'Now', map: 'Map', explore: 'Explore' };
/** Sun while it is dark, moon while it is light. */
export function themeButton(cls: string): HTMLButtonElement {
  const b = kBtn(cls, 'Switch to dark', () => setTheme(currentTheme() === 'dark' ? 'light' : 'dark', true));
  const draw = () =>
    ((dark) => (
      b.replaceChildren(icon(dark ? 'sun' : 'moon')),
      b.setAttribute('aria-label', dark ? 'Switch to light' : 'Switch to dark')
    ))(currentTheme() === 'dark');
  onThemeChange(draw);
  draw();
  return b;
}
/** Goes to the map with an add-on's hint, or to the add-ons while it is off. */
const withAddon = (id: string, hint: string) => () =>
  runApp(
    (a) =>
      void a
        .addonsStarted()
        .then(() => (a.isAddonOn(id) ? (go('map'), showToast(hint, 6000)) : SETTINGS.open('', 'addons'))),
  );
export function showEvents() {
  runApp(
    (a) =>
      void a.addonsStarted().then(() => {
        const eventsBtn = document.getElementById('eventsBtn')!;
        if (eventsBtn.hidden) return SETTINGS.open('', 'addons');
        go('map');
        if (eventsBtn.getAttribute('aria-pressed') !== 'true') eventsBtn.click();
      }),
  );
}
function followTrain() {
  go('map');
  if (!SETTINGS.prefs().liveVehicles) SETTINGS.set({ liveVehicles: true });
  showToast('Tap a vehicle on the map to follow it', 6000);
}
const openStations = () =>
  void load(import.meta.url, () => import('../app/levels/list.ts'))
    .then((m) => m.open())
    .catch((e: unknown) => showToast(reloadNote(e, 'to see the stations') ?? 'The stations could not be loaded.'));
const MORE: [string, IconName, () => void][] = [
  ['Stations in 3D', 'cube', openStations],
  ['AR camera', 'camera', withAddon('ar', 'Plan a journey to use the AR camera.')],
  ['Follow a train', 'train', followTrain],
  ['Saved places', 'star', () => SETTINGS.open('savedPlacesHead')],
  ['Events', 'calendar', showEvents],
  ['Add-ons', 'puzzle', () => SETTINGS.open('', 'addons')],
];
export interface Menu {
  open(): void;
  close(): void;
  isOpen(): boolean;
  sidebar(button: HTMLElement, side: Side | null): void;
  hold(): void;
  isOver(): boolean;
}
/** @param show a page tapped  @param onOver the narrow sidebar opened or closed over the page */
export function start(show: (page: Page) => void = go, onOver: () => void = () => {}): Menu {
  let side: Side | null = null,
    button: HTMLElement | null = null;
  const closed = (run: () => void) => () => (side ? over.done() : layer.close(), run());
  const row = (cls: string, name: string, ic: IconName, run: () => void) =>
    kBtn('look-menu-row ' + cls, null, closed(run), icon(ic, 26), h('span', null, name));
  const pages = PAGES.map((p) => row('big', PAGE_NAME[p], p, () => show(p)));
  pages.forEach((b, i) => b.firstElementChild!.after(icon(`${PAGES[i]}-on`, 26, 'on')));
  const words = h(
    'nav',
    'look-menu-words',
    ...pages,
    h('h2', null, 'More'),
    ...MORE.map(([name, ic, run]) => row('', name, ic, run)),
  );
  // The sidebar's plus grows into "New trip" under the mouse (shell.css); on a phone that button stands beside the tools and they have the search
  const plusWord = h('span', null, 'New trip'),
    plus = kBtn('look-plus', null, closed(openSearchFrom), icon('plus'), plusWord);
  new ResizeObserver(() => plus.style.setProperty('--word', `${Math.ceil(plusWord.offsetWidth)}px`)).observe(plusWord);
  const tools = h(
    'div',
    'look-menu-tools look-glass',
    plus,
    kBtn('look-menu-search', 'Search', closed(openSearch), icon('search')),
    themeButton(''),
    kBtn(
      '',
      'Settings',
      closed(() => SETTINGS.open()),
      icon('gear'),
    ),
  );
  const foot = h(
    'div',
    'look-menu-foot',
    kBtn('look-new', null, closed(openSearchFrom), icon('plus', 20), h('span', null, 'New trip')),
    tools,
  );
  // (each state has its two blurs, so that one can fade into the other)
  const pair = (cls: string) => [h('div', `look-blur more ${cls}`), h('div', `look-blur most ${cls}`)],
    whole = pair('whole'),
    icons = pair('icons'),
    wide = pair('wide');
  const menu = h(
    'div',
    'look-menu',
    h('div', 'look-blur soft'),
    ...whole,
    ...icons,
    ...wide,
    h('div', 'look-menu-area'),
    h('div', 'look-menu-in', words, foot),
  );
  words.setAttribute('aria-label', 'Menu');
  const dialog = [
    ['role', 'dialog'],
    ['aria-modal', 'true'],
    ['aria-label', 'Menu'],
  ];
  for (const [k, v] of [...dialog, ['inert', '']]) menu.setAttribute(k, v);
  const mark = () =>
    pages.forEach((b, i) =>
      PAGES[i] === currentPage() ? b.setAttribute('aria-current', 'page') : b.removeAttribute('aria-current'),
    );
  let behind: HTMLElement[] = [],
    from: HTMLElement | null = null;
  function set(open: boolean) {
    if (open === menu.classList.contains('open')) return;
    menu.classList.toggle('open', open);
    menu.inert = !open;
    if (open) shape();
    if (open) {
      from = document.activeElement instanceof HTMLElement ? document.activeElement : null;
      behind = [...document.body.children].filter(
        (el): el is HTMLElement => el instanceof HTMLElement && el !== menu && !el.inert && el.id !== 'toast',
      );
      behind.forEach((el) => {
        el.inert = true;
      });
      pages[0].focus({ preventScroll: true });
    } else {
      behind.forEach((el) => {
        el.inert = false;
      });
      behind = [];
      from?.focus({ preventScroll: true });
    }
  }
  const layer = LAYERS.kind('look-menu', { close: () => set(false) });
  menu.addEventListener('click', (e) => {
    if (!side && !(e.target as Element).closest('button')) layer.close();
  });
  menu.addEventListener('keydown', (e) => {
    if (e.key === 'Escape' && !side) layer.close();
  });
  onPage(mark);
  mark();
  document.body.append(menu);
  /** Over a photo the words are white, each for itself while the photo scrolls away under them. */
  const cover = () =>
    [...document.querySelectorAll<HTMLElement>('.look-page:not([inert]) .look-cover')].find((el) =>
      el.checkVisibility(),
    );
  let due = 0;
  function shade() {
    due = 0;
    const end = side ? (cover()?.getBoundingClientRect().bottom ?? 0) - 60 : 0;
    for (const el of [document.querySelector('.look-menu-btn')!, ...words.children])
      el.classList.toggle('on-photo', el.getBoundingClientRect().bottom < end);
  }
  /** The blur follows the words: made again when they, the window or the list move. */
  const drawn = new Map<HTMLElement[], string>();
  function paint(blurs: HTMLElement[], words: Word[], veil: Veil) {
    const { width, height } = blurs[0].getBoundingClientRect(),
      key = JSON.stringify([width, height, words, veil]);
    if (!width || drawn.get(blurs) === key) return;
    drawn.set(blurs, key);
    masks(width, height, words, veil).forEach((m, i) => {
      blurs[i].style.maskImage = m;
    });
  }
  function shape() {
    if (side === 'narrow') paint(icons, [], ICONS);
    const height = innerHeight,
      lines = [...menu.querySelectorAll('.look-menu-words span, .look-menu-words h2, .look-menu-foot > *')]
        .map((el) => {
          const range = document.createRange();
          range.selectNodeContents(el);
          const r = el.matches('.look-menu-foot > *') ? el.getBoundingClientRect() : range.getBoundingClientRect();
          return { right: Math.round(r.right), top: Math.round(r.top), bottom: Math.round(r.bottom) };
        })
        .filter((l) => l.right > 0 && l.bottom > 0 && l.top < height);
    if (side === 'narrow') paint(wide, lines, COLUMN);
    else paint(whole, side ? lines : lines.filter((l) => l.top < height - 100), side ? BESIDE : OVER);
  }
  new ResizeObserver(() => menu.inert || shape()).observe(words);
  words.addEventListener('scroll', () => requestAnimationFrame(shape), { passive: true });
  const shadeSoon = () => {
    if (side) due ||= requestAnimationFrame(shade);
  };
  document.addEventListener('scroll', shadeSoon, { capture: true, passive: true });
  // Narrow, it opens over the page
  const over = sideOver((open) => (menu.classList.toggle('over', open), onOver())),
    mine = (el: EventTarget | null) => el instanceof Node && (menu.contains(el) || !!button?.contains(el));
  /** (a tool under the mouse is a whole button already: opening would move it away from there) */
  const hover = (e: PointerEvent) => {
    if (e.pointerType === 'mouse' && !e.buttons)
      over.hover(over.isOpen() || !(e.target as Element).closest('.look-menu-tools button'));
  };
  const leave = (e: PointerEvent) => {
    if (e.pointerType === 'mouse' && !mine(e.relatedTarget)) over.hover(false);
  };
  menu.addEventListener('focusin', (e) => {
    if (side && (e.target as Element).matches(':focus-visible')) over.focus(true);
  });
  menu.addEventListener('focusout', (e) => {
    if (!side || mine(e.relatedTarget)) return;
    over.focus(false);
    if (e.relatedTarget) over.release();
  });
  addEventListener(
    'pointerdown',
    (e) => {
      if (!mine(e.target)) over.release();
    },
    true,
  );
  addEventListener(
    'keydown',
    (e) => {
      if (e.key === 'Escape' && over.isOpen()) e.preventDefault(), e.stopPropagation(), over.done();
    },
    true,
  );
  /** On a desktop the menu is the sidebar, in the page behind the two `lines`. Without a `state`, the phone's menu again. */
  function sidebar(lines: HTMLElement, state: Side | null) {
    if (!side !== !state) {
      if (layer.isOpen()) layer.close();
      menu.classList.toggle('side', !!state);
      for (const [k, v] of dialog) state ? menu.removeAttribute(k) : menu.setAttribute(k, v);
      if (state) lines.after(menu);
      else document.body.append(menu);
    }
    if (!button)
      for (const el of [menu, (button = lines)])
        el.addEventListener('pointerover', hover), el.addEventListener('pointerleave', leave);
    side = state;
    menu.inert = side ? side === 'folded' : !menu.classList.contains('open');
    over.allow(side === 'narrow');
    if (side) shape();
    shadeSoon();
  }
  return {
    open: () => (set(true), layer.open()),
    close: () => layer.close(),
    isOpen: () => layer.isOpen(),
    sidebar,
    hold: over.hold,
    isOver: over.isOpen,
  };
}
