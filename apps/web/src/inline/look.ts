import { askedFor } from '../extensions/start-time.ts';
import { LOOK } from '../storage-names.ts';
import { LOOK_13, readLook } from '../shell/look.ts';

declare const __LOOK_SHELL__: string, __LOOK_PAGES__: string, __LOOK_FIRST__: string[];
declare const __MAP_FIRST__: string[] | undefined,
  __APP_BOOT__: string[] | undefined,
  __SEARCH__: string[] | undefined,
  __MAPLIBRE_JS__: string | undefined,
  __MAPLIBRE_WORKER__: string | undefined;
let saved: string | null = null;
try {
  saved = localStorage.getItem(LOOK);
} catch {}
const look = readLook(location.search, saved);
if (look.keep !== undefined) {
  try {
    localStorage.setItem(LOOK, look.keep);
  } catch {}
  history.replaceState(history.state, '', location.pathname + look.search + location.hash);
}
const root = document.documentElement;
const isPhone = typeof innerWidth === 'number' && innerWidth < 1000;
const seen = new Set<string>();
const preload = (href: string, low = false) => {
  if (seen.has(href)) return;
  seen.add(href);
  const el = Object.assign(document.createElement('link'), { rel: 'modulepreload', href });
  if (low) el.fetchPriority = 'low';
  // (src/lazy.ts goes by it: a file that did not come is asked for again)
  el.setAttribute('data-ahead', '');
  el.onload = () => {
    el.setAttribute('data-ahead', 'came');
  };
  el.onerror = () => el.remove();
  document.head.append(el);
};
const preloadMapLibre = (low: boolean) => {
  if (typeof __MAPLIBRE_JS__ === 'string') {
    const el = Object.assign(document.createElement('link'), {
      rel: 'modulepreload',
      href: __MAPLIBRE_JS__,
      crossOrigin: 'anonymous',
    });
    if (low) el.fetchPriority = 'low';
    document.head.append(el);
  }
  if (typeof __MAPLIBRE_WORKER__ === 'string') {
    document.head.append(
      Object.assign(document.createElement('link'), {
        rel: 'preload',
        as: 'fetch',
        href: __MAPLIBRE_WORKER__,
        crossOrigin: 'anonymous',
        fetchPriority: low ? 'low' : 'auto',
      }),
    );
  }
};
if (look.on && root.dataset.lookLost === undefined) {
  // (said by the service worker, of a copy kept without the look's files)
  root.dataset.look = LOOK_13;
  // (the browser's own bars, until src/theme.ts reads --page-bg: --l-page in shell.css)
  document
    .querySelector('meta[name="theme-color"]')
    ?.setAttribute('content', root.dataset.theme === 'dark' ? '#151515' : '#FFFFFF');
  // (asked for at once; look-css.ts puts them where they belong)
  for (const href of [__LOOK_SHELL__, __LOOK_PAGES__])
    document.head.append(Object.assign(document.createElement('link'), { rel: 'preload', as: 'style', href }));
  // (a link opens the search or a trip, which needs all of it, and waits for the map's first picture: MapLibre first, and nothing waits
  // for the scripts that would ask for the rest)
  const asked = askedFor(location.hash, location.search, history.state);
  if (asked) preloadMapLibre(false);
  // (the lightweight real shell at high priority; map + MapLibre at high priority on desktop, low on phone so the shell paints & runs first)
  for (const href of __LOOK_FIRST__) preload(href);
  if (typeof __MAP_FIRST__ !== 'undefined') for (const href of __MAP_FIRST__) preload(href, isPhone && !asked);
  if (isPhone && !asked) preloadMapLibre(true);
  if (asked && typeof __APP_BOOT__ !== 'undefined' && typeof __SEARCH__ !== 'undefined')
    for (const href of [...__APP_BOOT__, ...__SEARCH__]) preload(href);
} else if (typeof __APP_BOOT__ !== 'undefined') {
  if (isPhone) preloadMapLibre(false);
  for (const href of __APP_BOOT__) preload(href);
}
