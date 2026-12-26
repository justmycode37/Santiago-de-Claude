// A card's way on the map beside the page (desktop), while the mouse or the keyboard is on the card; and a card's place on the map.
import { map } from '../app/map.ts';
import type { Journey } from '../engine-journey.ts';
import type { HistoryPlace } from '../search-history.ts';
import { buildSteps, stepCoords, stepFeatures } from '../app/journey-steps.ts';
import { fitCoords } from '../app/pill.ts';
import { endQuickLine, quickLine } from '../app/quick-line.ts';
import type { SearchResult } from '../app/search.ts';
import { journey } from '../app/state.ts';
import { openPlaceResult } from '../app/trip-ends.ts';
import { currentTheme } from '../theme.ts';
import { currentSize, go } from './pages.ts';
const REST_MS = 160;
let shown: Journey | null = null, timer = 0, was: { center: LngLat; zoom: number; bearing: number; pitch: number } | null = null, again = 0;
const free = () => !journey.conn && !journey.dest;
function line(j: Journey) {
  try { quickLine(stepFeatures(buildSteps(j, ''), false), currentTheme() === 'dark'); } catch (e) { console.warn(e); }
}
export function showWay(j: Journey) {
  clearTimeout(timer);
  if (currentSize() !== 'desktop' || j === shown) return;
  // (a mouse that only passes moves nothing)
  timer = window.setTimeout(() => {
    if (!free()) return;
    const center = map.getCenter().toArray() as LngLat;
    was ??= { center, zoom: map.getZoom(), bearing: map.getBearing(), pitch: map.getPitch() };
    shown = j;
    line(j);
    fitCoords(buildSteps(j, '').flatMap(stepCoords), 16);
    clearInterval(again);
    again = window.setInterval(() => shown && free() && line(shown), 7000); // (the line is a passing one, gone after 8 s)
  }, REST_MS);
}
/** The map goes back to where it was, unless a journey has it now. */
export function hideWay() {
  clearTimeout(timer);
  if (!shown) return;
  timer = window.setTimeout(() => {
    clearInterval(again);
    const back = was;
    [shown, was] = [null, null];
    if (!free()) return;
    endQuickLine();
    if (back) map.easeTo({ ...back, duration: 420 }, { look: true });
  }, REST_MS);
}
export function showOnMap(p: HistoryPlace) {
  hideWay();
  if (currentSize() !== 'desktop') go('map');
  openPlaceResult({ title: p.title, subtitle: p.sub, kind: p.kind, origin: p.origin, lngLat: p.ll, ...(p.kanteId && { kanteId: p.kanteId }) } as SearchResult);
}
