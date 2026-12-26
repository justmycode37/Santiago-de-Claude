import { LOOK } from '../storage-names.ts';
import { LOOK_13, readLook } from '../shell/look.ts';

let saved: string | null = null;
try { saved = localStorage.getItem(LOOK); } catch {}
const look = readLook(location.search, saved);
if (look.keep !== undefined) {
  try { look.keep ? localStorage.setItem(LOOK, look.keep) : localStorage.removeItem(LOOK); } catch {}
  history.replaceState(history.state, '', location.pathname + look.search + location.hash);
}
if (look.on) {
  document.documentElement.dataset.look = LOOK_13;
  const css = Object.assign(document.createElement('link'), { rel: 'stylesheet', href: 'shell.css' });
  css.setAttribute('blocking', 'render');
  document.head.append(css);
}
