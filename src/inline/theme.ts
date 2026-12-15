// Pick the theme before first paint: saved choice, else the system setting
import { THEME, storageName } from '../storage-names.ts';

(function () {
  let saved = null;
  try { saved = localStorage.getItem(storageName(THEME)); } catch (e) {}
  const sys = window.matchMedia as typeof matchMedia | undefined && matchMedia('(prefers-color-scheme: dark)').matches ? 'dark' : 'light';
  const theme = document.documentElement.dataset.theme = saved === 'dark' || saved === 'light' ? saved : sys;
  // the bars' colour from the start (the Android app paints its status bar, navigation bar and window with it): the
  // page's --page-bg of index.html, dark #1c1f24 (src/theme.ts sets it from the style once the page runs)
  if (theme === 'dark') document.querySelector('meta[name="theme-color"]')?.setAttribute('content', '#1c1f24');
})();
