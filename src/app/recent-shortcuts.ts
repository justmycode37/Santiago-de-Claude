// ---- The Android app's icon, long pressed: beside Home and Work (the app's res/xml/shortcuts.xml), the last places
//      or trips you went to (src/recent-shortcuts.ts). Each opens the address '#go=recent&id=…', which plans that
//      trip again from where you are, as the Home shortcut does (main.ts reads it; search-history-ui.ts
//      openRecent()). Given to the app (its AppBridge plugin) as the page goes out of sight, and only when they
//      changed; with the search history off or cleared, none. Not in a browser: a web app's shortcuts are fixed in
//      its manifest. ----
import { recentShortcuts, type RecentShortcut } from '../recent-shortcuts.ts';

interface ShortcutsPlugin { shortcuts?(o: { items: RecentShortcut[] }): Promise<unknown> }
const plugin = () => (window as unknown as { Capacitor?: { Plugins?: { AppBridge?: ShortcutsPlugin } } }).Capacitor?.Plugins?.AppBridge;

let given = '';
function give() {
  const p = plugin();
  if (!p?.shortcuts) return;
  const items = recentShortcuts();
  const key = JSON.stringify(items);
  if (key === given) return;
  given = key;
  p.shortcuts({ items }).catch(() => { given = ''; });
}

/** What this part of the page does when it starts (main.ts calls it, in the order the parts start). */
export function start() {
  if (!plugin()?.shortcuts) return;
  give(); // (those of an earlier visit, or none if the history was switched off meanwhile)
  document.addEventListener('visibilitychange', () => { if (document.visibilityState === 'hidden') give(); });
}
