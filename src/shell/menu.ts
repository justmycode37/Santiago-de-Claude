// The side menu: its words on a blur that is stronger the further left, with nothing dimmed. On a phone it slides over the page and closes
// again; on a desktop it is the sidebar and stays, until the two lines fold it away.
import { h, kBtn } from '../app/sheet.ts';
import { EXTENSIONS } from '../extensions/runtime.ts';
import { eventsBtn } from '../app/overlays.ts';
import { LAYERS } from '../layers.ts';
import { SETTINGS } from '../settings.ts';
import { currentTheme, onThemeChange, setTheme } from '../theme.ts';
import { showToast } from '../toast.ts';
import { icon, type IconName } from './icons.ts';
import { PAGES, currentPage, go, onPage, type Page } from './pages.ts';
import { BESIDE, OVER, masks } from './menu-veil.ts';
import { openSearch, openSearchFrom } from './strip.ts';
export const PAGE_NAME: Record<Page, string> = { now: 'Now', map: 'Map', explore: 'Explore' };
/** Sun while it is dark, moon while it is light. */
export function themeButton(cls: string): HTMLButtonElement {
  const b = kBtn(cls, 'Switch to dark', () => setTheme(currentTheme() === 'dark' ? 'light' : 'dark', true));
  const draw = () => ((dark) => (b.replaceChildren(icon(dark ? 'sun' : 'moon')), b.setAttribute('aria-label', dark ? 'Switch to light' : 'Switch to dark')))(currentTheme() === 'dark');
  onThemeChange(draw);
  draw();
  return b;
}
/** Goes to the map with an add-on's hint, or to the add-ons while it is off. */
const withAddon = (id: string, hint: string) => () => (EXTENSIONS.isOn(id) ? (go('map'), showToast(hint, 6000)) : SETTINGS.open('', 'addons'));
export function showEvents() {
  if (eventsBtn.hidden) return SETTINGS.open('', 'addons');
  go('map');
  if (eventsBtn.getAttribute('aria-pressed') !== 'true') eventsBtn.click();
}
function followTrain() {
  go('map');
  if (!SETTINGS.prefs().liveVehicles) SETTINGS.set({ liveVehicles: true });
  showToast('Tap a vehicle on the map to follow it', 6000);
}
const MORE: [string, IconName, () => void][] = [
  ['Stations in 3D', 'cube', withAddon('station-3d', 'Tap a platform on the map to see its station in 3D')],
  ['AR camera', 'camera', withAddon('ar', 'Plan a journey to use the AR camera.')],
  ['Follow a train', 'train', followTrain],
  ['Saved places', 'star', () => SETTINGS.open('savedPlacesHead')],
  ['Events', 'calendar', showEvents],
  ['Add-ons', 'puzzle', () => SETTINGS.open('', 'addons')],
];
export interface Menu { open(): void; close(): void; isOpen(): boolean; sidebar(after: HTMLElement | null, folded: boolean): void }
/** @param show a page tapped */
export function start(show: (page: Page) => void = go): Menu {
  let side = false;
  const closed = (run: () => void) => () => (side || layer.close(), run());
  const row = (cls: string, name: string, ic: IconName, run: () => void) => kBtn('look-menu-row ' + cls, null, closed(run), icon(ic, 26), h('span', null, name));
  const pages = PAGES.map((p) => row('big', PAGE_NAME[p], p, () => show(p)));
  pages.forEach((b, i) => b.firstElementChild!.after(icon(`${PAGES[i]}-on`, 26, 'on')));
  const words = h('nav', 'look-menu-words', ...pages, h('h2', null, 'More'), ...MORE.map(([name, ic, run]) => row('', name, ic, run)));
  // The sidebar's plus grows into "New trip" under the mouse (shell.css); on a phone that button stands beside the tools and they have the search
  const plusWord = h('span', null, 'New trip'), plus = kBtn('look-plus', null, closed(openSearchFrom), icon('plus'), plusWord);
  new ResizeObserver(() => plus.style.setProperty('--word', `${Math.ceil(plusWord.offsetWidth)}px`)).observe(plusWord);
  const tools = h('div', 'look-menu-tools look-glass', plus, kBtn('look-menu-search', 'Search', closed(openSearch), icon('search')), themeButton(''), kBtn('', 'Settings', closed(() => SETTINGS.open()), icon('gear')));
  const foot = h('div', 'look-menu-foot',
    kBtn('look-new', null, closed(openSearchFrom), icon('plus', 20), h('span', null, 'New trip')),
    tools);
  const blurs = [h('div', 'look-blur more'), h('div', 'look-blur most')];
  const menu = h('div', 'look-menu', h('div', 'look-blur soft'), ...blurs, h('div', 'look-menu-in', words, foot));
  words.setAttribute('aria-label', 'Menu');
  const dialog = [['role', 'dialog'], ['aria-modal', 'true'], ['aria-label', 'Menu']];
  for (const [k, v] of [...dialog, ['inert', '']]) menu.setAttribute(k, v);
  const mark = () => pages.forEach((b, i) => (PAGES[i] === currentPage() ? b.setAttribute('aria-current', 'page') : b.removeAttribute('aria-current')));
  let behind: HTMLElement[] = [], from: HTMLElement | null = null;
  function set(open: boolean) {
    if (open === menu.classList.contains('open')) return;
    menu.classList.toggle('open', open);
    menu.inert = !open;
    if (open) shape();
    if (open) {
      from = document.activeElement instanceof HTMLElement ? document.activeElement : null;
      behind = [...document.body.children].filter((el): el is HTMLElement => el instanceof HTMLElement && el !== menu && !el.inert && el.id !== 'toast');
      behind.forEach((el) => { el.inert = true; });
      pages[0].focus({ preventScroll: true });
    } else {
      behind.forEach((el) => { el.inert = false; });
      behind = [];
      from?.focus({ preventScroll: true });
    }
  }
  const layer = LAYERS.kind('look-menu', { close: () => set(false) });
  menu.addEventListener('click', (e) => { if (!side && !(e.target as Element).closest('button')) layer.close(); });
  menu.addEventListener('keydown', (e) => { if (e.key === 'Escape' && !side) layer.close(); });
  onPage(mark);
  mark();
  document.body.append(menu);
  /** Over a photo the words are white, each for itself while the photo scrolls away under them. */
  const cover = () => [...document.querySelectorAll<HTMLElement>('.look-page:not([inert]) .look-cover')].find((el) => el.checkVisibility());
  let due = 0;
  function shade() {
    due = 0;
    const end = side ? (cover()?.getBoundingClientRect().bottom ?? 0) - 60 : 0;
    for (const el of [document.querySelector('.look-menu-btn')!, ...words.children]) el.classList.toggle('on-photo', el.getBoundingClientRect().bottom < end);
  }
  /** The blur follows the words: made again when they, the window or the list move. */
  let drawn = '';
  function shape() {
    const box = blurs[0].getBoundingClientRect(), lines = [...menu.querySelectorAll('.look-menu-words span, .look-menu-words h2, .look-menu-foot > *')].map((el) => {
      const range = document.createRange();
      range.selectNodeContents(el);
      const r = el.matches('.look-menu-foot > *') ? el.getBoundingClientRect() : range.getBoundingClientRect();
      return { right: Math.round(r.right - box.left), top: Math.round(r.top), bottom: Math.round(r.bottom) };
    }).filter((l) => l.right > 0 && l.bottom > 0 && l.top < box.height), key = JSON.stringify([side, box.width, box.height, lines]);
    if (!box.width || key === drawn) return;
    drawn = key;
    masks(box.width, box.height, side ? lines : lines.filter((l) => l.top < box.height - 100), side ? BESIDE : OVER).forEach((m, i) => { blurs[i].style.maskImage = m; });
  }
  new ResizeObserver(() => menu.inert || shape()).observe(words);
  words.addEventListener('scroll', () => requestAnimationFrame(shape), { passive: true });
  const shadeSoon = () => { if (side) due ||= requestAnimationFrame(shade); };
  document.addEventListener('scroll', shadeSoon, { capture: true, passive: true });
  /** On a desktop the menu is the sidebar: in the page behind the button `after`, or folded away. Without it, the phone's menu again. */
  function sidebar(after: HTMLElement | null, folded: boolean) {
    if (side !== !!after) {
      if (layer.isOpen()) layer.close();
      side = !!after;
      menu.classList.toggle('side', side);
      for (const [k, v] of dialog) (side ? menu.removeAttribute(k) : menu.setAttribute(k, v));
      if (after) after.after(menu);
      else document.body.append(menu);
    }
    menu.inert = side ? folded : !menu.classList.contains('open');
    if (side) shape();
    shadeSoon();
  }
  return { open: () => (set(true), layer.open()), close: () => layer.close(), isOpen: () => layer.isOpen(), sidebar };
}
