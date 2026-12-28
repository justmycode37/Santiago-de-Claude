import { THEME } from '../storage-names.ts';

let saved: string | null = null;
try {
  saved = localStorage.getItem(THEME);
} catch {}
const sys =
  (window.matchMedia as typeof matchMedia | undefined) && matchMedia('(prefers-color-scheme: dark)').matches
    ? 'dark'
    : 'light';
if ((document.documentElement.dataset.theme = saved === 'dark' || saved === 'light' ? saved : sys) === 'dark') {
  document.querySelector('meta[name="theme-color"]')?.setAttribute('content', '#1c1f24');
}
