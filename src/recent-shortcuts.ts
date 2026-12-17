import { isOn, recent, entryTitle, type HistoryEntry } from './search-history.ts';
import { notSaved } from './saved-places.ts';

export const RECENT_SHORTCUTS = 2;
export interface RecentShortcut { id: string; label: string; link: string }

export function recentShortcuts(): RecentShortcut[] {
  if (!isOn()) return [];
  const unsaved = notSaved();
  return recent(RECENT_SHORTCUTS, (e: HistoryEntry) => e.k === 'j' || (e.k === 'p' && unsaved(e)))
    .map((e) => ({ id: e.id, label: entryTitle(e), link: `#go=recent&id=${e.id}` }));
}

export const recentOf = (hash: string): string | null => /^#go=recent&id=([0-9a-z]{1,16})$/.exec(hash)?.[1] ?? null;
