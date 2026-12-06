// Pick the theme before first paint: saved choice, else the system setting
import { THEME } from '../storage-names.ts';

(function () {
  let saved = null;
  try { saved = localStorage.getItem(THEME); } catch (e) {}
  const sys = window.matchMedia as typeof matchMedia | undefined && matchMedia('(prefers-color-scheme: dark)').matches ? 'dark' : 'light';
  document.documentElement.dataset.theme = saved === 'dark' || saved === 'light' ? saved : sys;
})();
