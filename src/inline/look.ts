import { LOOK } from '../storage-names.ts';
import { LOOK_13, readLook } from '../shell/look.ts';

declare const __LOOK_SHELL__: string, __LOOK_PAGES__: string;
let saved: string | null = null;
try { saved = localStorage.getItem(LOOK); } catch {}
const look = readLook(location.search, saved);
if (look.keep !== undefined) {
  try { look.keep ? localStorage.setItem(LOOK, look.keep) : localStorage.removeItem(LOOK); } catch {}
  history.replaceState(history.state, '', location.pathname + look.search + location.hash);
}
if (look.on) {
  document.documentElement.dataset.look = LOOK_13;
  // (asked for at once; look-css.ts puts them where they belong)
  for (const href of [__LOOK_SHELL__, __LOOK_PAGES__]) document.head.append(Object.assign(document.createElement('link'), { rel: 'preload', as: 'style', href }));
}
