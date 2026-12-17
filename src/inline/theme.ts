import { THEME } from '../storage-names.ts';

(function () {
  let saved = null;
  try { saved = localStorage.getItem(THEME); } catch {}
  const sys = window.matchMedia as typeof matchMedia | undefined && matchMedia('(prefers-color-scheme: dark)').matches ? 'dark' : 'light';
  const theme = document.documentElement.dataset.theme = saved === 'dark' || saved === 'light' ? saved : sys;
  if (theme === 'dark') document.querySelector('meta[name="theme-color"]')?.setAttribute('content', '#1c1f24');
})();
