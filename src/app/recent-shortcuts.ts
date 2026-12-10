// ---- The Android app's icon, long pressed: beside Home, Work and Departures (the app's res/xml/shortcuts.xml), the last places
//      or trips you went to (src/recent-shortcuts.ts). Each opens the address '#go=recent&id=…', which plans that
//      trip again from where you are, as the Home shortcut does (main.ts reads it; search-history-ui.ts
//      openRecent()). Given to the app (its AppBridge plugin) as the app starts, a moment after the history, your
//      saved places or the setting to remember searches change, and as the page goes out of sight; only when they
//      changed since the last ones Android took (it may refuse, the app out of sight above all: then they are given
//      again next time). With the search history off or cleared, none. Not in a browser: a web app's shortcuts are
//      fixed in its manifest. ----
import { recentShortcuts, type RecentShortcut } from '../recent-shortcuts.ts';
import { SEARCH_HISTORY } from '../search-history.ts';
import { SAVED_PLACES } from '../saved-places.ts';
import { SETTINGS } from '../settings.ts';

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
  p.shortcuts({ items }).catch(() => { if (given === key) given = ''; }); // (refused: tried again)
}
/** A change: given a moment later (a search is recorded as you pick, and may be followed by another). */
let soon: ReturnType<typeof setTimeout> | undefined;
const giveSoon = () => { clearTimeout(soon); soon = setTimeout(give, 2000); };

/** What this part of the page does when it starts (main.ts calls it, in the order the parts start). */
export function start() {
  if (!plugin()?.shortcuts) return;
  give(); // (those of an earlier visit, or none if the history was switched off meanwhile)
  document.addEventListener('visibilitychange', () => { if (document.visibilityState === 'hidden') { clearTimeout(soon); give(); } });
  SEARCH_HISTORY.KEY.onChange(giveSoon);
  SAVED_PLACES.KEY.onChange(giveSoon);
  SETTINGS.onChange((patch) => { if ('searchHistory' in patch) giveSoon(); });
}
