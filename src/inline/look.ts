import { LOOK } from '../storage-names.ts';
import { LOOK_13, readLook } from '../shell/look.ts';

declare const __LOOK_SHELL__: string, __LOOK_PAGES__: string, __LOOK_FIRST__: string[];
declare const __APP_BOOT__: string[] | undefined, __MAPLIBRE_JS__: string | undefined, __MAPLIBRE_WORKER__: string | undefined;
let saved: string | null = null;
try { saved = localStorage.getItem(LOOK); } catch {}
const look = readLook(location.search, saved);
if (look.keep !== undefined) {
  try { localStorage.setItem(LOOK, look.keep); } catch {}
  history.replaceState(history.state, '', location.pathname + look.search + location.hash);
}
const root = document.documentElement;
const isPhone = typeof innerWidth === 'number' && innerWidth < 1000;
const preload = (href: string, low = false) => document.head.append(
  Object.assign(document.createElement('link'), { rel: 'modulepreload', href, ...(low ? { fetchPriority: 'low' } : {}) }),
);
const preloadMapLibre = (low: boolean) => {
  if (typeof __MAPLIBRE_JS__ === 'string') {
    document.head.append(Object.assign(document.createElement('link'), {
      rel: 'modulepreload', href: __MAPLIBRE_JS__, crossOrigin: 'anonymous', ...(low ? { fetchPriority: 'low' } : {}),
    }));
  }
  if (typeof __MAPLIBRE_WORKER__ === 'string') {
    document.head.append(Object.assign(document.createElement('link'), {
      rel: 'preload', as: 'fetch', href: __MAPLIBRE_WORKER__, crossOrigin: 'anonymous', fetchPriority: 'low',
    }));
  }
};
if (look.on && root.dataset.lookLost === undefined) { // (said by the service worker, of a copy kept without the look's files)
  root.dataset.look = LOOK_13;
  // (the browser's own bars, until src/theme.ts reads --page-bg: --l-page in shell.css)
  document.querySelector('meta[name="theme-color"]')?.setAttribute('content', root.dataset.theme === 'dark' ? '#151515' : '#FFFFFF');
  // (asked for at once; look-css.ts puts them where they belong)
  for (const href of [__LOOK_SHELL__, __LOOK_PAGES__]) document.head.append(Object.assign(document.createElement('link'), { rel: 'preload', as: 'style', href }));
  const deferPhone = isPhone && !location.hash && !location.search;
  if (deferPhone) {
    // On phone Now-on-top, keep the pipe clear for CSS + main.js until the interactive Now shell has painted, then preload frame, app-boot, and MapLibre in parallel.
    const later = () => {
      for (const href of __LOOK_FIRST__) preload(href, true);
      if (typeof __APP_BOOT__ !== 'undefined') for (const href of __APP_BOOT__) preload(href, true);
      preloadMapLibre(true);
    };
    const afterPaint = () => requestAnimationFrame(() => requestAnimationFrame(() => setTimeout(later, 0)));
    document.readyState === 'loading' ? document.addEventListener('DOMContentLoaded', afterPaint, { once: true }) : afterPaint();
  } else {
    // (the frame and what the page Now asks with, which would else wait until the app runs)
    for (const href of __LOOK_FIRST__) preload(href);
    if (typeof __APP_BOOT__ !== 'undefined') for (const href of __APP_BOOT__) preload(href);
    if (isPhone) preloadMapLibre(false);
  }
} else if (typeof __APP_BOOT__ !== 'undefined') {
  if (isPhone) preloadMapLibre(false);
  for (const href of __APP_BOOT__) preload(href);
}
