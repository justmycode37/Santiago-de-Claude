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
const preload = (href: string) => document.head.append(Object.assign(document.createElement('link'), { rel: 'modulepreload', href }));
const preloadMapLibre = () => {
  if (typeof __MAPLIBRE_JS__ === 'string') {
    document.head.append(Object.assign(document.createElement('link'), {
      rel: 'modulepreload', href: __MAPLIBRE_JS__, crossOrigin: 'anonymous',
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
  // (the frame, the app and the map library, at once: what is not asked for before main.js runs, src/lazy.ts downloads a second time)
  for (const href of __LOOK_FIRST__) preload(href);
  if (typeof __APP_BOOT__ !== 'undefined') for (const href of __APP_BOOT__) preload(href);
  if (isPhone) preloadMapLibre();
} else if (typeof __APP_BOOT__ !== 'undefined') {
  if (isPhone) preloadMapLibre();
  for (const href of __APP_BOOT__) preload(href);
}
