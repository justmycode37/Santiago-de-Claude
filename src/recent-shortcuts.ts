// ---- The recent places and trips on the Android app's icon (a long press, beside Home and Work): which entries of
//      the search history they are, and the address each opens. src/app/recent-shortcuts.ts gives them to the app. ----
import { isOn, recent, entryTitle, type HistoryEntry } from './search-history.ts';
import { notSaved } from './saved-places.ts';

/** How many: a launcher shows four or five shortcuts, and Home and Work are two of them. */
export const RECENT_SHORTCUTS = 2;

export interface RecentShortcut { id: string; label: string; link: string }

/** The shortcuts the history gives: the newest places you went to (not one saved as Home, Work or starred: those
 *  have their own) and trips, newest first. None with the history off or empty. */
export function recentShortcuts(): RecentShortcut[] {
  if (!isOn()) return [];
  const unsaved = notSaved();
  return recent(RECENT_SHORTCUTS, (e: HistoryEntry) => e.k === 'j' || (e.k === 'p' && unsaved(e)))
    .map((e) => ({ id: e.id, label: entryTitle(e), link: `#go=recent&id=${e.id}` }));
}

/** The history entry a shortcut's address names, or null. */
export function recentOf(hash: string): string | null {
  const m = /^#go=recent&id=([0-9a-z]{1,16})$/.exec(hash);
  return m ? m[1] : null;
}
