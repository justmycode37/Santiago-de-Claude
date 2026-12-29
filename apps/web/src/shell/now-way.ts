// A card's way on the map beside the page (desktop), while the mouse or the keyboard is on the card; and a card's place on the map.
import type { Journey } from '../engine-journey.ts';
import type { HistoryPlace } from '../search-history.ts';
import { getAppActions, showOnMapPlace } from '../app/app-bridge.ts';
import { currentSize, go } from './pages.ts';

export function showWay(j: Journey) {
  if (currentSize() !== 'desktop') return;
  getAppActions()?.showWay(j);
}

export function hideWay() {
  getAppActions()?.hideWay();
}

export function showOnMap(p: HistoryPlace) {
  showOnMapPlace(p, () => {
    if (currentSize() !== 'desktop') go('map');
  });
}
