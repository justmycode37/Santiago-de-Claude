// Clearing the search history, with a way back for a moment.
import { SEARCH_HISTORY } from './search-history.ts';
import { showToast } from './toast.ts';
const UNDO_MS = 8000;
/** `changed`: what shows the history draws itself anew. */
export function clearHistory(changed: () => void): boolean {
  const old = SEARCH_HISTORY.list();
  if (!SEARCH_HISTORY.clear()) return false;
  changed();
  if (old.length)
    showToast('Search history cleared.', UNDO_MS, {
      label: 'Undo',
      run: () => {
        SEARCH_HISTORY.restore(old);
        changed();
      },
    });
  return true;
}
