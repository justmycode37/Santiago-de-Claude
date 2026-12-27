// Lightweight interactive Now shell mounted immediately before the full app and MapLibre load.
// Zero external module imports so main.js loads in a single request with no chunk waterfall.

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
const SVG_PATHS: Record<string, [number, string]> = {
  menu: [24, '<path d="M4.5 9h15M4.5 15h15"/>'],
  now: [29, '<circle cx="12" cy="12" r="8.2"/><path d="M12 7.5V12l3.2 2"/>'],
  'now-on': [29, '<path fill="currentColor" stroke="none" fill-rule="evenodd" d="M12 3.2A8.8 8.8 0 1 0 12 20.8A8.8 8.8 0 1 0 12 3.2ZM11.2 7.2h1.6v4.3l3 1.9-.85 1.35L11.2 12.4V7.2Z"/>'],
  map: [29, '<path d="M3.5 6.4 9 4.2 15 6.4 20.5 4.2v13.4L15 19.8 9 17.6 3.5 19.8Z"/><path d="M9 4.2v13.4M15 6.4v13.4"/>'],
  'map-on': [29, '<path fill="currentColor" stroke="none" d="M3.5 6.4 8.5 4.4v13.2L3.5 19.6ZM9.5 4.4l5 1.8v13.2l-5-1.8ZM15.5 6.2l5-2v13.4l-5 2Z"/>'],
  explore: [29, '<circle cx="12" cy="12" r="8.2"/><path d="m15.2 8.8-2 4.4-4.4 2 2-4.4Z"/>'],
  'explore-on': [29, '<path fill="currentColor" stroke="none" fill-rule="evenodd" d="M12 3.2A8.8 8.8 0 1 0 12 20.8A8.8 8.8 0 1 0 12 3.2ZM15.6 8.4l-2.3 5-5 2.3 2.3-5 5-2.3Z"/>'],
  pin: [26, '<path d="M12 20.4s-6-5.2-6-10.2a6 6 0 1 1 12 0c0 5-6 10.2-6 10.2Z"/><circle cx="12" cy="10.2" r="2.2"/>'],
  turn: [24, '<path d="M6.5 19.5V12a3.5 3.5 0 0 1 3.5-3.5h8.5"/><path d="m14.8 4.8 3.7 3.7-3.7 3.7"/>'],
  layers: [23, '<path d="m12 3.6 8.4 4.4-8.4 4.4-8.4-4.4Z"/><path d="m3.6 12 8.4 4.4 8.4-4.4"/><path d="m3.6 16 8.4 4.4 8.4-4.4"/>'],
  plus: [24, '<path d="M12 5v14M5 12h14"/>'],
  gear: [24, '<circle cx="12" cy="12" r="3"/><path d="M19.4 15a1.6 1.6 0 0 0 .3 1.8l.1.1a2 2 0 1 1-2.8 2.8l-.1-.1a1.6 1.6 0 0 0-1.8-.3 1.6 1.6 0 0 0-1 1.5V21a2 2 0 1 1-4 0v-.1a1.6 1.6 0 0 0-1-1.5 1.6 1.6 0 0 0-1.8.3l-.1.1a2 2 0 1 1-2.8-2.8l.1-.1a1.6 1.6 0 0 0 .3-1.8 1.6 1.6 0 0 0-1.5-1H3a2 2 0 1 1 0-4h.1a1.6 1.6 0 0 0 1.5-1 1.6 1.6 0 0 0-.3-1.8l-.1-.1a2 2 0 1 1 2.8-2.8l.1.1a1.6 1.6 0 0 0 1.8.3H9a1.6 1.6 0 0 0 1-1.5V3a2 2 0 1 1 4 0v.1a1.6 1.6 0 0 0 1 1.5 1.6 1.6 0 0 0 1.8-.3l.1-.1a2 2 0 1 1 2.8 2.8l-.1.1a1.6 1.6 0 0 0-.3 1.8V9a1.6 1.6 0 0 0 1.5 1H21a2 2 0 1 1 0 4h-.1a1.6 1.6 0 0 0-1.5 1Z"/>'],
};

const tpl = document.createElement('template');
function svgIcon(name: string, cls = '', sizeOverride?: number): SVGSVGElement {
  const [size, inner] = SVG_PATHS[name];
  const s = sizeOverride ?? size;
  tpl.innerHTML = `<svg class="look-icon${cls ? ' ' + cls : ''}" width="${s}" height="${s}" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">${inner}</svg>`;
  return tpl.content.firstChild as SVGSVGElement;
}

function el<K extends keyof HTMLElementTagNameMap>(tag: K, cls?: string, ...kids: (Node | string)[]): HTMLElementTagNameMap[K] {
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

export function bootNow(onIntent: (intent: BootIntent) => void, words: readonly [string, string] = ['Now', 'Where to?'], winW = innerWidth): BootHandle {
  const root = document.documentElement, body = document.body;
  const isDesktop = winW >= 1000;
  let intent: BootIntent | null = null, page: BootPage = 'now', at = 0;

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
    const b = btn('look-tab', PAGE_NAME[p], () => selectPage(p, i), svgIcon(p), svgIcon(`${p}-on`, 'on'));
    if (i === 0) b.setAttribute('aria-current', 'page');
    return b;
  });
  const nav = el('nav', 'look-tabs', el('span', 'look-pill'), ...tabs);
  nav.setAttribute('aria-label', 'Pages');
  nav.style.setProperty('--at', '0');
  if (isDesktop) nav.inert = true;

  const strip = el('div', 'look-strip look-glass',
    btn('look-strip-go', null, () => fire({ type: 'search' }), svgIcon('pin'), el('span', undefined, whereWord)),
    btn('look-strip-from', 'Choose where the trip starts', () => fire({ type: 'searchFrom' }), svgIcon('turn')));

  const layersBtn = btn('look-round look-glass look-layers-btn', 'Map layers', () => fire({ type: 'layers' }), svgIcon('layers'));

  const wait = el('div', 'now-wait', el('span', 'sr-only', 'Loading departures…'), el('i'), el('i'), el('i'));
  const nowPage = el('main', 'look-page look-now',
    el('div', 'look-now-in', el('h1', undefined, nowWord), el('section', 'look-here kj', el('h2', undefined, 'From here'), el('div', 'now-stops', wait))));

  const shell = el('div', 'look-shell look-boot', menuBtn, nav, strip, layersBtn, nowPage, el('div', 'look-edge top'), el('div', 'look-edge foot'));

  let sideRail: HTMLElement | null = null;
  if (isDesktop) {
    const sidePages = PAGES.map((p, i) => {
      const b = btn('look-menu-row big', PAGE_NAME[p], () => selectPage(p, i), svgIcon(p, '', 26), svgIcon(`${p}-on`, 'on', 26), el('span', undefined, PAGE_NAME[p]));
      if (i === 0) b.setAttribute('aria-current', 'page');
      return b;
    });
    const tools = el('div', 'look-menu-tools look-glass',
      btn('look-plus', 'New trip', () => fire({ type: 'searchFrom' }), svgIcon('plus'), el('span', undefined, 'New trip')),
      btn('', 'Settings', () => fire({ type: 'settings' }), svgIcon('gear')));
    sideRail = el('div', 'look-menu side look-boot-side',
      el('div', 'look-blur more icons'), el('div', 'look-blur most icons'),
      el('div', 'look-menu-in', el('nav', 'look-menu-words', ...sidePages), el('div', 'look-menu-foot', tools)));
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
      const taken = intent, bootPage = page;
      intent = null;
      return { scrollTop, page: bootPage, intent: taken };
    },
  };
}
