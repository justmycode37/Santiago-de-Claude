// What the page Now keeps goes with the search history, in both looks: in the old one that page is not there to do it itself.
import { SEARCH_HISTORY } from './search-history.ts';
import type { SETTINGS } from './settings.ts';
import { textKey } from './store.ts';
const KEPT = ['now-answers-v1', 'now-boards-v1'].map((name) => textKey(name));
export function start(settings: Pick<typeof SETTINGS, 'onChange'>) {
  const forget = () => KEPT.forEach((key) => key.remove());
  SEARCH_HISTORY.KEY.onChange(() => !SEARCH_HISTORY.count() && forget());
  settings.onChange((patch) => patch.searchHistory === false && forget());
}
