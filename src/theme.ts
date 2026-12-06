// The theme, light or dark: picked before the first paint (src/inline/theme.ts), then changed in Settings
// (src/settings.ts) or by the system's setting (src/app/map-view.ts). The map's style follows it.
import { textKey } from './store.ts';
import { THEME } from './storage-names.ts';

export type Theme = 'light' | 'dark';
/** The theme you picked in Settings ('light', 'dark'); none: the system's. Reset all settings removes it. */
export const THEME_KEY = textKey(THEME, { resets: true });

export const root = document.documentElement;
export const themeMeta = document.querySelector<HTMLMetaElement>('meta[name="theme-color"]')!;
export const currentTheme = () => root.dataset.theme === 'dark' ? 'dark' : 'light';

const followers: ((theme: Theme) => void)[] = [];
/** fn(theme) at every change of theme, after the page has taken it (the map's style: src/app/map-view.ts). */
export function onThemeChange(fn: (theme: Theme) => void) { followers.push(fn); }

export function setTheme(theme: Theme, persist: boolean) {
  root.dataset.theme = theme;
  themeMeta.setAttribute('content', getComputedStyle(root).getPropertyValue('--page-bg').trim());
  if (persist) THEME_KEY.set(theme);
  for (const fn of followers) fn(theme);
}
