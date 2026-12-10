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

/** The theme picked in this visit: 'light', 'dark', or null for the system's; undefined: as kept (THEME_KEY). Kept here
 *  as well, for a page whose storage is off (the choice would not be read back). */
let chosen: Theme | null | undefined;
/** Your choice in Settings: 'light', 'dark', or null (like your device). */
export function themeChoice(): Theme | null {
  if (chosen !== undefined) return chosen;
  const k = THEME_KEY.get();
  return k === 'dark' || k === 'light' ? k : null;
}
/** The system's theme (the device's dark mode). */
export const systemTheme = (): Theme =>
  (window.matchMedia as typeof matchMedia | undefined) && matchMedia('(prefers-color-scheme: dark)').matches ? 'dark' : 'light';

export function setTheme(theme: Theme, persist: boolean) {
  root.dataset.theme = theme;
  themeMeta.setAttribute('content', getComputedStyle(root).getPropertyValue('--page-bg').trim());
  if (persist) { chosen = theme; THEME_KEY.set(theme); }
  for (const fn of followers) fn(theme);
}
/** Like your device: your choice forgotten (here and as kept), the system's theme from now on. */
export function followSystem() {
  chosen = null;
  THEME_KEY.remove();
  setTheme(systemTheme(), false);
}
// another tab chose a theme, or followed the system again (Reset all settings there too): this one follows
THEME_KEY.onChange((elsewhere) => {
  if (!elsewhere) return;
  chosen = undefined;
  setTheme(themeChoice() ?? systemTheme(), false);
});
