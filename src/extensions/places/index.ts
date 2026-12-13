// ---- The places add-on: toilets, drinking water, health, help… as icons on the map (its MapOverlay, app/overlays.ts),
//      for the groups switched on under Settings › "Events and places"; a tap opens the place's card (core:
//      openPlace in app/map-places.ts, which also loads the data the search uses). ----
import { CHECK_STYLES, map } from '../../app/map.ts';
import { EMPTY_FC, platformPopup } from '../../app/platforms.ts';
import { featuresOf, loadBox, openPlace, tileLoaded, type PlaceDotProps } from '../../app/map-places.ts';
import { overlayGroups, OVERLAY_MIN_ZOOM } from '../../app/overlays.ts';
import { popup } from '../../app/state.ts';
import { MAP_LAYERS, type MapGroupKey } from '../../map-layers.ts';
import type { Theme } from '../../theme.ts';
import type { ExtensionContext } from '../api.ts';

const SOURCE = 'places', LAYER = 'places';
const PLACE_MIN_ZOOM = OVERLAY_MIN_ZOOM;
/** Every group but the events (the events add-on's). */
const GROUPS: MapGroupKey[] = MAP_LAYERS.GROUPS.map((g) => g.key).filter((k) => k !== 'events');
// Even density: about the same number of icons on screen at every zoom (~70 on a phone). Each icon keeps
// PLACE_SPACING px of room around it; where icons would crowd, the higher-ranked ones (map-layers.ts) are placed
// first and the rest appear as you zoom in. The room shrinks with zoom because icons grow (0.8× → 1×), and close
// in, where few places are left to add, it lets nearly all of them show.
const PLACE_SPACING: maplibregl.ExpressionSpecification = ['interpolate', ['linear'], ['zoom'], 13, 16, 17, 8, 18.5, 3];

/** What the map's 'places' source has: the places of the tiles in and around the view, not every tile loaded. */
const PLACES_FC: GeoJSON.FeatureCollection<GeoJSON.Point, PlaceDotProps> = { type: 'FeatureCollection', features: [] };
let placesOnMap = false;
let viewReq = 0, shownTiles = '';

// Place groups to draw now (none while the menu's button is off or a journey is on)
const placeGroupsShown = (): MapGroupKey[] => overlayGroups().filter((k) => GROUPS.includes(k));
// not the 'sign' icons (platform sector signs, station furniture): they would bury the app's own platform dots
const placeFilter = (groups: MapGroupKey[]): maplibregl.FilterSpecification => ['all', ['in', ['get', 'g'], ['literal', groups]], ['!=', ['get', 'gl'], 'sign']];

function placeLayers(theme: Theme): maplibregl.LayerSpecification[] {
  const dark = theme === 'dark';
  const groups = placeGroupsShown();
  return [{
    id: LAYER, type: 'symbol', source: SOURCE, minzoom: PLACE_MIN_ZOOM, filter: placeFilter(groups),
    layout: {
      visibility: groups.length ? 'visible' : 'none',
      'icon-image': ['concat', 'pl|', ['get', 'gl'], '|', ['get', 'c'], '|' + theme],
      'icon-size': ['interpolate', ['linear'], ['zoom'], PLACE_MIN_ZOOM, .8, 17, 1],
      'icon-padding': PLACE_SPACING,
      'symbol-sort-key': ['get', 'o'],
      // names once you are close in, under the icon, dropped where there is no room
      'text-field': ['step', ['zoom'], '', 18, ['coalesce', ['get', 'n'], '']],
      'text-font': ['Frutiger Neue Regular'],
      'text-size': 12,
      'text-anchor': 'top',
      'text-offset': [0, 1.15],
      'text-max-width': 9,
      'text-optional': true,
    },
    paint: {
      'icon-opacity': ['interpolate', ['linear'], ['zoom'], PLACE_MIN_ZOOM, 0, PLACE_MIN_ZOOM + .4, 1],
      'text-color': dark ? '#E5E5EA' : '#1C1C1E',
      'text-halo-color': dark ? '#1C1C1E' : '#FFFFFF',
      'text-halo-width': 1.4,
    },
  }];
}

// The places only go to the map (where building and indexing them keeps the page and a map worker busy) once
// they are to be shown, and only those of the tiles in and around the view: once the map has settled, its tiles are
// loaded and the source gets them in one go (a view the map has left before its tiles came is not drawn).
async function showPlacesIfNeeded() {
  const id = ++viewReq; // (also when nothing is to be shown: a load still on its way is dropped)
  if (!placeGroupsShown().length || map.getZoom() < PLACE_MIN_ZOOM - .5) return;
  const b = map.getBounds(), w = b.getEast() - b.getWest(), h = b.getNorth() - b.getSouth();
  const keys = await loadBox([b.getWest() - w / 4, b.getSouth() - h / 4, b.getEast() + w / 4, b.getNorth() + h / 4]);
  if (id !== viewReq || !placeGroupsShown().length) return; // the map has moved on, or places were switched off, meanwhile
  const shown = keys.filter(tileLoaded);
  const src = map.getSource(SOURCE) as maplibregl.GeoJSONSource | undefined;
  if (shown.join() === shownTiles && src) return;
  PLACES_FC.features = shown.flatMap(featuresOf);
  placesOnMap = true;
  // remembered only once the map has them: a style being rebuilt now (theme, satellite) takes PLACES_FC with it, and
  // the next settle sets them again rather than taking the view as shown
  shownTiles = src ? shown.join() : '';
  if (src) src.setData(PLACES_FC);
}

function updatePlaces() {
  const groups = placeGroupsShown();
  showPlacesIfNeeded();
  if (map.getLayer(LAYER)) {
    map.setLayoutProperty(LAYER, 'visibility', groups.length ? 'visible' : 'none');
    // (checked only where the styles are, map.ts CHECK_STYLES: MapLibre copies the whole style to check a filter)
    map.setFilter(LAYER, placeFilter(groups), { validate: CHECK_STYLES });
  }
  if (popup.place && !groups.includes(popup.place)) { popup.place = null; platformPopup.remove(); }
}

export function activate(ctx: ExtensionContext): void {
  PLACES_FC.features = [];
  placesOnMap = false;
  shownTiles = '';
  ctx.contribute('map.overlays', {
    id: 'places', label: 'Places', groups: GROUPS,
    sources: () => ({ [SOURCE]: { type: 'geojson', data: placesOnMap ? PLACES_FC : EMPTY_FC } }),
    layers: placeLayers,
    tapLayers: [LAYER],
    onTap: (f) => openPlace((f.properties as PlaceDotProps).i),
    update: updatePlaces,
  });
  const onMove = () => { showPlacesIfNeeded(); };
  // a style rebuilt (theme, satellite) while tiles came in: they go onto the new source once it is there
  const onStyle = () => { if (placesOnMap && !shownTiles && map.getSource(SOURCE)) showPlacesIfNeeded(); };
  let over = false; // the pointer cursor is this add-on's (put back when it is switched off)
  const enter = () => { over = true; map.getCanvas().style.cursor = 'pointer'; };
  const leave = () => { over = false; map.getCanvas().style.cursor = ''; };
  map.on('moveend', onMove);
  map.on('styledata', onStyle);
  map.on('mouseenter', LAYER, enter);
  map.on('mouseleave', LAYER, leave);
  ctx.onDispose(() => {
    viewReq++; // a load on its way is dropped
    map.off('moveend', onMove);
    map.off('styledata', onStyle);
    map.off('mouseenter', LAYER, enter);
    map.off('mouseleave', LAYER, leave);
    if (over) leave();
    if (popup.place) { popup.place = null; platformPopup.remove(); }
  });
}
