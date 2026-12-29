// Lightweight interactive Now shell mounted immediately before the full app and MapLibre load.
// It imports the symbols only, so that main.js runs without waiting for the app's chunks.
import { drawn, type IconName } from './drawings.ts';

export type BootPage = 'now' | 'map' | 'explore';
export type BootIntent =
  | { type: 'page'; page: BootPage }
  | { type: 'menu' }
  | { type: 'search' }
  | { type: 'searchFrom' }
  | { type: 'locate' }
  | { type: 'layers' }
  | { type: 'settings' };

export interface BootHandle {
  consume(): { scrollTop: number; page: BootPage; intent: BootIntent | null };
}

const PAGES: readonly BootPage[] = ['now', 'map', 'explore'];
const PAGE_NAME: Record<BootPage, string> = { now: 'Now', map: 'Map', explore: 'Explore' };
const tpl = document.createElement('template');
function svgIcon(name: IconName, size = 24, cls = ''): SVGSVGElement {
  tpl.innerHTML = drawn(name, size, cls);
  return tpl.content.firstChild as SVGSVGElement;
}

function el<K extends keyof HTMLElementTagNameMap>(
  tag: K,
  cls?: string,
  ...kids: (Node | string)[]
): HTMLElementTagNameMap[K] {
  const n = document.createElement(tag);
  if (cls) n.className = cls;
  if (kids.length) n.append(...kids);
  return n;
}

function btn(cls: string, label: string | null, onClick: () => void, ...kids: (Node | string)[]): HTMLButtonElement {
  const b = el('button', cls, ...kids);
  b.type = 'button';
  if (label) b.setAttribute('aria-label', label);
  b.addEventListener('click', onClick);
  return b;
}

export function bootNow(
  onIntent: (intent: BootIntent) => void,
  words: readonly [string, string] = ['Now', 'Where to?'],
  winW = innerWidth,
): BootHandle {
  const root = document.documentElement,
    body = document.body;
  const isDesktop = winW >= 1000;
  let intent: BootIntent | null = null,
    page: BootPage = 'now',
    at = 0;

  const fire = (next: BootIntent) => {
    intent = next;
    onIntent(next);
  };

  // Preserve translated Now / Where to? words from .look-still if present, else use passed language pair
  const still = document.querySelector('.look-still');
  const nowWord = still?.querySelector('h1')?.textContent || words[0];
  const whereWord = still?.querySelector('.look-strip-go span')?.textContent || words[1];

  const menuBtn = btn('look-round look-glass look-menu-btn', 'Menu', () => fire({ type: 'menu' }), svgIcon('menu'));
  const selectPage = (p: BootPage, i: number) => {
    if (p !== page) {
      page = p;
      root.dataset.page = p;
      nav.dataset.way = i > at ? 'on' : 'back';
      nav.style.setProperty('--at', String(i));
      tabs.forEach((t, k) => (k === i ? t.setAttribute('aria-current', 'page') : t.removeAttribute('aria-current')));
      at = i;
    }
    fire({ type: 'page', page: p });
  };
  const tabs = PAGES.map((p, i) => {
    const b = btn('look-tab', PAGE_NAME[p], () => selectPage(p, i), svgIcon(p, 29), svgIcon(`${p}-on`, 29, 'on'));
    if (i === 0) b.setAttribute('aria-current', 'page');
    return b;
  });
  const nav = el('nav', 'look-tabs', el('span', 'look-pill'), ...tabs);
  nav.setAttribute('aria-label', 'Pages');
  nav.style.setProperty('--at', '0');
  if (isDesktop) nav.inert = true;

  const strip = el(
    'div',
    'look-strip look-glass',
    btn('look-strip-go', null, () => fire({ type: 'search' }), svgIcon('pin', 26), el('span', undefined, whereWord)),
    btn('look-strip-from', 'Choose where the trip starts', () => fire({ type: 'searchFrom' }), svgIcon('turn')),
  );

  const layersBtn = btn(
    'look-round look-glass look-layers-btn',
    'Map layers',
    () => fire({ type: 'layers' }),
    svgIcon('layers', 23),
  );

  const nowPage = el('main', 'look-page look-now', el('div', 'look-now-in', el('h1', undefined, nowWord)));

  const shell = el(
    'div',
    'look-shell look-boot',
    menuBtn,
    nav,
    strip,
    layersBtn,
    nowPage,
    el('div', 'look-edge top'),
    el('div', 'look-edge foot'),
  );

  let sideRail: HTMLElement | null = null;
  if (isDesktop) {
    const sidePages = PAGES.map((p, i) => {
      const b = btn(
        'look-menu-row big',
        PAGE_NAME[p],
        () => selectPage(p, i),
        svgIcon(p, 26),
        svgIcon(`${p}-on`, 26, 'on'),
        el('span', undefined, PAGE_NAME[p]),
      );
      if (i === 0) b.setAttribute('aria-current', 'page');
      return b;
    });
    const tools = el(
      'div',
      'look-menu-tools look-glass',
      btn(
        'look-plus',
        'New trip',
        () => fire({ type: 'searchFrom' }),
        svgIcon('plus'),
        el('span', undefined, 'New trip'),
      ),
      btn('', 'Settings', () => fire({ type: 'settings' }), svgIcon('gear')),
    );
    sideRail = el(
      'div',
      'look-menu side look-boot-side',
      el('div', 'look-blur more icons'),
      el('div', 'look-blur most icons'),
      el('div', 'look-menu-in', el('nav', 'look-menu-words', ...sidePages), el('div', 'look-menu-foot', tools)),
    );
  }

  root.dataset.page = 'now';
  root.dataset.size = isDesktop ? 'desktop' : winW < 700 ? 'phone' : 'between';
  if (isDesktop) root.dataset.sidebar = 'narrow';
  still?.remove();
  body.prepend(shell);
  if (sideRail) body.append(sideRail);
  root.setAttribute('data-shell', '');

  const locate = document.getElementById('locateBtn');
  const onLocate = () => {
    if (!isDesktop && page !== 'map') {
      page = 'map';
      root.dataset.page = 'map';
    }
    fire({ type: 'locate' });
  };
  locate?.addEventListener('click', onLocate, true);

  return {
    consume() {
      const scrollTop = nowPage.scrollTop;
      locate?.removeEventListener('click', onLocate, true);
      shell.remove();
      sideRail?.remove();
      const taken = intent,
        bootPage = page;
      intent = null;
      return { scrollTop, page: bootPage, intent: taken };
    },
  };
}
