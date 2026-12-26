import { LOOK } from '../storage-names.ts';
import { LOOK_13, readLook } from '../shell/look.ts';

declare const __LOOK_SHELL__: string, __LOOK_PAGES__: string, __LOOK_FIRST__: string[];
let saved: string | null = null;
try { saved = localStorage.getItem(LOOK); } catch {}
const look = readLook(location.search, saved);
if (look.keep !== undefined) {
  try { localStorage.setItem(LOOK, look.keep); } catch {}
  history.replaceState(history.state, '', location.pathname + look.search + location.hash);
}
const root = document.documentElement;
if (look.on && root.dataset.lookLost === undefined) { // (said by the service worker, of a copy kept without the look's files)
  root.dataset.look = LOOK_13;
  // (the browser's own bars, until src/theme.ts reads --page-bg: --l-page in shell.css)
  document.querySelector('meta[name="theme-color"]')?.setAttribute('content', root.dataset.theme === 'dark' ? '#151515' : '#FFFFFF');
  // (asked for at once; look-css.ts puts them where they belong)
  for (const href of [__LOOK_SHELL__, __LOOK_PAGES__]) document.head.append(Object.assign(document.createElement('link'), { rel: 'preload', as: 'style', href }));
  // (the frame and what the page Now asks with, which would else wait until the app runs)
  for (const href of __LOOK_FIRST__) document.head.append(Object.assign(document.createElement('link'), { rel: 'modulepreload', href }));
}
