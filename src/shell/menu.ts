// The side menu: its words on a blur that is stronger the further left, with nothing dimmed. On a desktop the rail opens it.
import { h, kBtn } from '../app/sheet.ts';
import { EXTENSIONS } from '../extensions/runtime.ts';
import { eventsBtn } from '../app/overlays.ts';
import { LAYERS } from '../layers.ts';
import { SETTINGS } from '../settings.ts';
import { currentTheme, onThemeChange, setTheme } from '../theme.ts';
import { showToast } from '../toast.ts';
import { icon, type IconName } from './icons.ts';
import { PAGES, currentPage, go, onPage, type Page } from './pages.ts';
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
export const settingsButton = (cls: string) => kBtn(cls, 'Settings', () => SETTINGS.open(), icon('gear'));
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
export interface Menu { open(): void; close(): void; isOpen(): boolean }
export function start(): Menu {
  const closed = (run: () => void) => () => (layer.close(), run());
  const row = (cls: string, name: string, ic: IconName, run: () => void) => kBtn('look-menu-row ' + cls, null, closed(run), icon(ic, 26), h('span', null, name));
  const pages = PAGES.map((p) => row('big', PAGE_NAME[p], p, () => go(p)));
  const words = h('nav', 'look-menu-words', ...pages, h('h2', null, 'More'), ...MORE.map(([name, ic, run]) => row('', name, ic, run)));
  const foot = h('div', 'look-menu-foot',
    kBtn('look-new', null, closed(openSearchFrom), icon('plus', 20), h('span', null, 'New trip')),
    h('div', 'look-menu-tools look-glass', kBtn('', 'Search', closed(openSearch), icon('search')), themeButton(''), kBtn('', 'Settings', closed(() => SETTINGS.open()), icon('gear'))));
  const menu = h('div', 'look-menu', h('div', 'look-blur soft'), h('div', 'look-blur more'), h('div', 'look-blur most'), h('div', 'look-menu-in', words, foot));
  words.setAttribute('aria-label', 'Menu');
  for (const [k, v] of [['role', 'dialog'], ['aria-modal', 'true'], ['aria-label', 'Menu'], ['inert', '']]) menu.setAttribute(k, v);
  const mark = () => pages.forEach((b, i) => (PAGES[i] === currentPage() ? b.setAttribute('aria-current', 'page') : b.removeAttribute('aria-current')));
  let behind: HTMLElement[] = [], from: HTMLElement | null = null;
  function set(open: boolean) {
    if (open === menu.classList.contains('open')) return;
    menu.classList.toggle('open', open);
    menu.inert = !open;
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
  menu.addEventListener('click', (e) => { if (!(e.target as Element).closest('button')) layer.close(); });
  menu.addEventListener('keydown', (e) => { if (e.key === 'Escape') layer.close(); });
  onPage(mark);
  mark();
  document.body.append(menu);
  return { open: () => (set(true), layer.open()), close: () => layer.close(), isOpen: () => layer.isOpen() };
}
