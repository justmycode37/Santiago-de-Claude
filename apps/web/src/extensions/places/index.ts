import { map } from '../../app/map.ts';
import { platformPopup } from '../../app/platforms.ts';
import { loadBox, marksOf, tileLoaded } from '../../app/map-places.ts';
import { overlayGroups, OVERLAY_MIN_ZOOM } from '../../app/overlays.ts';
import { popup } from '../../app/state.ts';
import { inWords } from '../../app/journey-steps.ts';
import { transit } from '../../app/transit.ts';
import { MAP_LAYERS, type MapGroupKey } from '../../map-layers.ts';
import { mapOn, type ExtensionContext } from '../host.ts';
const GROUPS: MapGroupKey[] = MAP_LAYERS.GROUPS.map((g) => g.key).filter((k) => k !== 'events');
let viewReq = 0,
  shown = '';
const placeGroupsShown = (): MapGroupKey[] => overlayGroups().filter((k) => GROUPS.includes(k));
async function showPlacesIfNeeded() {
  const id = ++viewReq,
    groups = placeGroupsShown();
  if (!groups.length) return hidePlaces();
  if (map.getZoom() < OVERLAY_MIN_ZOOM - 0.5) return;
  const b = map.getBounds(),
    w = (b.getEast() - b.getWest()) / 4,
    h = (b.getNorth() - b.getSouth()) / 4;
  const keys = await loadBox([b.getWest() - w, b.getSouth() - h, b.getEast() + w, b.getNorth() + h]);
  if (id !== viewReq) return;
  const tiles = keys.filter(tileLoaded),
    sig = [...tiles, ...groups].join();
  if (sig === shown) return;
  shown = sig;
  transit(
    'places',
    tiles
      .flatMap(marksOf)
      .filter((p) => groups.includes(p.group))
      .sort((p, q) => p.order - q.order)
      .map(({ label, ...p }) => {
        const said = inWords(label);
        return { ...p, spoken: p.name || said, kinds: [label, said] };
      }),
  );
}
function hidePlaces() {
  if (shown) transit('places', []);
  shown = '';
}
function clearPopup() {
  popup.place = null;
  platformPopup.remove();
}
function updatePlaces() {
  void showPlacesIfNeeded();
  if (popup.place && !placeGroupsShown().includes(popup.place)) clearPopup();
}
export function activate(ctx: ExtensionContext): void {
  ctx.contribute('map.overlays', { id: 'places', label: 'Places', groups: GROUPS, update: updatePlaces });
  mapOn(ctx, map, [['moveend', () => void showPlacesIfNeeded()]]);
  ctx.onDispose(() => {
    viewReq++;
    hidePlaces();
    if (popup.place) clearPopup();
  });
}
