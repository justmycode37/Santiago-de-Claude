import { LOOK } from '../storage-names.ts';
import { LOOK_13, readLook } from '../shell/look.ts';

let saved: string | null = null;
try { saved = localStorage.getItem(LOOK); } catch {}
const look = readLook(location.search, saved);
if (look.keep !== undefined) {
  try { localStorage.setItem(LOOK, look.keep); } catch {}
  history.replaceState(history.state, '', location.pathname + look.search + location.hash);
}
if (look.on) {
  const root = document.documentElement;
  root.dataset.look = LOOK_13;
  // (the browser's own bars, until src/theme.ts reads --page-bg: --l-page in shell.css)
  document.querySelector('meta[name="theme-color"]')?.setAttribute('content', root.dataset.theme === 'dark' ? '#151515' : '#FFFFFF');
  const css = Object.assign(document.createElement('link'), { rel: 'stylesheet', href: 'shell.css' });
  css.setAttribute('blocking', 'render');
  document.head.append(css);
}
