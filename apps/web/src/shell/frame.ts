// The frame of the new look: pages, tabs or sidebar, strip, menu, soft edges. What is on each page is in the page's own file. docs/look-13.md
import { getMap, isAppReady, runApp, visit, whenApp, whenMap } from '../app/app-bridge.ts';
import { SETTINGS } from '../settings.ts';
import { mapSpace } from '../app/map-space.ts';
import { inputs } from '../app/search-dom.ts';
import { h, kBtn } from '../app/ui-bits.ts';
import { layoutTop } from '../app/layout-top.ts';
import { startGeoCore } from '../app/geo-core.ts';
import { LAYERS } from '../layers.ts';
import { load } from '../lazy.ts';
import { textKey } from '../store.ts';
import { needsFrame } from '../resume.ts';
import { icon } from './icons.ts';
import * as keys from './keys.ts';
import * as mapButtons from './map-buttons.ts';
import * as mapHint from './map-hint.ts';
import * as menu from './menu.ts';
import * as now from './now.ts';
import {
  PAGES,
  currentPage,
  currentSize,
  foldsAtFirst,
  go,
  isBusy,
  onPage,
  shownPage,
  sideOf,
  spaceOf,
  startPages,
  type Page,
} from './pages.ts';
import { failed } from './failed.ts';
import * as strip from './strip.ts';
import type { BootHandle } from './boot-now.ts';
const root = document.documentElement,
  body = document.body,
  SIDEBAR_KEY = textKey('look-sidebar');
export const needsImmediateTrip = () =>
  needsFrame(history.state) || visit.asked || body.matches('.plan-open, .searching, .journey-mode, .following');
export const preloadTrip = () => strip.preloadSearchTrip().then(() => undefined);
export function start(boot?: BootHandle | null) {
  startGeoCore();
  // (nothing translates what belongs to a canvas)
  whenMap((m) => window.APP_LANG?.say('Map', (t) => m.getCanvas().setAttribute('aria-label', t)));
  startPages();
  const sideMenu = menu.start(tap, tell),
    locate = document.getElementById('locateBtn')!;
  const menuBtn = kBtn(
    'look-round look-glass look-menu-btn',
    'Menu',
    () => (currentSize() !== 'desktop' ? sideMenu.open() : side === 'narrow' ? sideMenu.hold() : fold(!folded)),
    icon('menu', 24),
  );
  const tab = (p: Page) => kBtn('look-tab', menu.PAGE_NAME[p], () => tap(p), icon(p, 29), icon(`${p}-on`, 29, 'on'));
  const tabs = PAGES.map(tab),
    nav = h('nav', 'look-tabs', h('span', 'look-pill'), ...tabs);
  nav.setAttribute('aria-label', 'Pages');
  const pages = { now: h('main', 'look-page look-now'), explore: h('main', 'look-page look-explore') };
  const shell = h(
    'div',
    'look-shell',
    menuBtn,
    nav,
    pages.now,
    pages.explore,
    h('div', 'look-edge top'),
    h('div', 'look-edge foot'),
  );
  strip.start(shell);
  nav.after(shell.querySelector('.look-strip')!); // (the keyboard meets it before the page)
  mapButtons.start(shell);
  mapHint.start(shell);
  const taken = boot?.consume() ?? null;
  document.querySelector('.look-still')?.remove();
  body.prepend(shell);
  let exploreLoading: Promise<void> | null = null;
  const ensureExplore = () => {
    if (!exploreLoading) {
      exploreLoading = load(import.meta.url, () => import('../explore/index.ts'))
        .then((m) => {
          pages.explore.replaceChildren();
          return m.start(pages.explore);
        })
        .catch((e) => {
          exploreLoading = null;
          console.warn(e);
          const say = failed(e);
          const retry = () => {
            removeEventListener('online', retry);
            if (currentPage() === 'explore') ensureExplore();
          };
          pages.explore.replaceChildren(
            h(
              'div',
              'look-now-in',
              h('p', null, say.text),
              kBtn('look-new', null, () => (say.reload ? location.reload() : retry()), say.button),
            ),
          );
          if (!say.reload) addEventListener('online', retry, { once: true });
        });
    }
  };
  let busy = false,
    at = -1,
    started = false,
    soon = 0;
  // The sidebar as it was left; in a narrow window it starts folded, and what is chosen there counts for this visit only
  let folded = foldsAtFirst(innerWidth) || SIDEBAR_KEY.get() === 'folded',
    wasNarrow = foldsAtFirst(innerWidth),
    side = sideOf(currentSize(), currentPage(), false, folded);
  function fold(to: boolean) {
    folded = to;
    if (!foldsAtFirst(innerWidth)) to ? SIDEBAR_KEY.set('folded') : SIDEBAR_KEY.remove();
    sync();
  }
  /** The page on show tapped again: back to its top. */
  function tap(p: Page) {
    if (p === currentPage() && !busy && p !== 'map')
      pages[p].scrollTo({
        top: 0,
        behavior: matchMedia('(prefers-reduced-motion: reduce)').matches ? 'auto' : 'smooth',
      });
    go(p);
  }
  function pad() {
    Object.assign(mapSpace, spaceOf(side, currentPage()));
    const m = getMap();
    // (along with your own dot, what lies over the map is counted by who goes along: src/app/here-follow.ts)
    if (!m || busy || m.isMoving() || body.classList.contains('following-here')) return;
    const left = currentSize() === 'desktop' ? mapSpace.side - 48 : 0,
      was = m.getPadding(),
      padding = { top: 0, right: 0, bottom: 0, left };
    if (was.left !== left || was.bottom || was.top)
      started ? m.easeTo({ padding, duration: 300, easing: (t) => 1 - (1 - t) ** 4 }) : m.setPadding(padding);
  }
  /** Said of the two lines: what they open is open. */
  function tell() {
    for (const [k, v] of [
      ['aria-haspopup', side ? null : 'dialog'],
      ['aria-expanded', side && String(side === 'open' || sideMenu.isOver())],
    ] as const)
      v === null ? menuBtn.removeAttribute(k) : menuBtn.setAttribute(k, v);
  }
  let tripRetryWired = false;
  const loadTripBg = () =>
    void strip.ensureSearchTrip().catch(() => {
      if (tripRetryWired) return;
      tripRetryWired = true;
      addEventListener(
        'online',
        () => {
          tripRetryWired = false;
          loadTripBg();
        },
        { once: true },
      );
    });
  function sync() {
    const size = currentSize(),
      page = shownPage(currentPage(), LAYERS.top(), size),
      i = PAGES.indexOf(page);
    busy = isBusy(body, LAYERS.top(), size);
    if (busy && body.matches('.plan-open, .searching, .journey-mode, .following')) loadTripBg();
    root.dataset.page = page;
    root.dataset.size = size;
    root.toggleAttribute('data-busy', busy);
    const isDesktop = size === 'desktop',
      narrow = foldsAtFirst(innerWidth);
    if (narrow !== wasNarrow) [folded, wasNarrow] = [narrow || SIDEBAR_KEY.get() === 'folded', narrow];
    side = sideOf(size, page, busy, folded);
    if (side) root.dataset.sidebar = side;
    else delete root.dataset.sidebar;
    if (at !== i) {
      nav.dataset.way = i > at ? 'on' : 'back';
      nav.style.setProperty('--at', String(i));
      tabs.forEach((b, k) => (k === i ? b.setAttribute('aria-current', 'page') : b.removeAttribute('aria-current')));
      at = i;
    }
    pages.now.inert = page !== 'now' || busy;
    pages.explore.inert = page !== 'explore' || busy;
    if (page === 'explore') ensureExplore();
    nav.inert = busy || isDesktop;
    sideMenu.sidebar(menuBtn, side);
    tell();
    // The strip stands for the search's field, which the keyboard then need not meet as well
    inputs.to.tabIndex = busy ? 0 : -1;
    pad();
    layoutTop();
  }
  // (from Now the button first shows the map it moves; it does so before the map's own click)
  let located = 0;
  locate.addEventListener(
    'click',
    () => {
      if (!busy && currentPage() !== 'map' && currentSize() !== 'desktop') go('map');
      // (what it does comes with the app: the last tap before that is made again then)
      if (isAppReady()) return;
      const tap = ++located;
      runApp(() => {
        if (tap === located) locate.click();
      });
    },
    true,
  );
  onPage(sync);
  LAYERS.onChange(sync);
  new MutationObserver(sync).observe(body, { attributes: true, attributeFilter: ['class'] });
  addEventListener('resize', sync);
  // (not within the move that ends: another may be about to begin, whose centre this one would undo)
  whenMap((m) => {
    const wasStarted = started;
    started = false;
    pad();
    started = wasStarted;
    m.on('moveend', () => (clearTimeout(soon), (soon = window.setTimeout(pad, 60))));
  });
  now.start(pages.now);
  if (taken?.scrollTop) {
    pages.now.scrollTop = taken.scrollTop;
    requestAnimationFrame(() => {
      if (!pages.now.scrollTop) pages.now.scrollTop = taken.scrollTop;
    });
  }
  keys.start();
  const immediateTrip = needsImmediateTrip();
  sync();
  started = true;
  root.setAttribute('data-shell', '');
  if (taken) {
    if (taken.page !== 'now' && taken.intent?.type !== 'page') go(taken.page);
    const it = taken.intent;
    if (it) {
      if (it.type === 'page') tap(it.page);
      else if (it.type === 'menu')
        currentSize() !== 'desktop' ? sideMenu.open() : side === 'narrow' ? sideMenu.hold() : fold(!folded);
      else if (it.type === 'search') strip.openSearch();
      else if (it.type === 'searchFrom') strip.openSearchFrom();
      else if (it.type === 'locate') {
        if (currentSize() !== 'desktop') go('map');
        locate.click();
      } else if (it.type === 'layers') shell.querySelector<HTMLButtonElement>('.look-layers-btn')?.click();
      else if (it.type === 'settings') SETTINGS.open();
    }
  }
  if (immediateTrip) loadTripBg();
  else whenApp(() => setTimeout(loadTripBg, 400)); // (not in the way of the map and the app)
}
