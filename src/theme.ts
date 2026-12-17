import { textKey } from './store.ts';
import { THEME } from './storage-names.ts';

export type Theme = 'light' | 'dark';
export const THEME_KEY = textKey(THEME, { resets: true });
export const root = document.documentElement;
export const themeMeta = document.querySelector<HTMLMetaElement>('meta[name="theme-color"]')!;
export const currentTheme = () => (root.dataset.theme === 'dark' ? 'dark' : 'light');

const followers: ((theme: Theme) => void)[] = [];
export const onThemeChange = (fn: (theme: Theme) => void) => { followers.push(fn); };

let chosen: Theme | null | undefined;
export function themeChoice(): Theme | null {
  if (chosen !== undefined) return chosen;
  const k = THEME_KEY.get();
  return k === 'dark' || k === 'light' ? k : null;
}

export const systemTheme = (): Theme =>
  (window.matchMedia as typeof matchMedia | undefined) && matchMedia('(prefers-color-scheme: dark)').matches ? 'dark' : 'light';

export function setTheme(theme: Theme, persist: boolean) {
  root.dataset.theme = theme;
  themeMeta.setAttribute('content', getComputedStyle(root).getPropertyValue('--page-bg').trim());
  if (persist) { chosen = theme; THEME_KEY.set(theme); }
  for (const fn of followers) fn(theme);
}

export function followSystem() {
  chosen = null;
  THEME_KEY.remove();
  setTheme(systemTheme(), false);
}

THEME_KEY.onChange((elsewhere) => {
  if (!elsewhere) return;
  chosen = undefined;
  setTheme(themeChoice() ?? systemTheme(), false);
});
