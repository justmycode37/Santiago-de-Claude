import { CHECK_STYLES, map } from '../../app/map.ts';
import { EMPTY_FC, platformPopup } from '../../app/platforms.ts';
import { featuresOf, loadBox, openPlace, tileLoaded, type PlaceDotProps } from '../../app/map-places.ts';
import { overlayGroups, OVERLAY_MIN_ZOOM } from '../../app/overlays.ts';
import { popup } from '../../app/state.ts';
import { MAP_LAYERS, type MapGroupKey } from '../../map-layers.ts';
import type { Theme } from '../../theme.ts';
import type { ExtensionContext } from '../host.ts';

const SOURCE = 'places', LAYER = 'places', PLACE_MIN_ZOOM = OVERLAY_MIN_ZOOM;
const GROUPS: MapGroupKey[] = MAP_LAYERS.GROUPS.map((g) => g.key).filter((k) => k !== 'events');
const PLACE_SPACING: maplibregl.ExpressionSpecification = ['interpolate', ['linear'], ['zoom'], 13, 16, 17, 8, 18.5, 3];
const PLACES_FC: GeoJSON.FeatureCollection<GeoJSON.Point, PlaceDotProps> = { type: 'FeatureCollection', features: [] };
let placesOnMap = false, viewReq = 0, shownTiles = '';

const placeGroupsShown = (): MapGroupKey[] => overlayGroups().filter((k) => GROUPS.includes(k));
const placeFilter = (groups: MapGroupKey[]): maplibregl.FilterSpecification => ['all', ['in', ['get', 'g'], ['literal', groups]], ['!=', ['get', 'gl'], 'sign']];

function placeLayers(theme: Theme): maplibregl.LayerSpecification[] {
  const dark = theme === 'dark', groups = placeGroupsShown();
  return [{
    id: LAYER, type: 'symbol', source: SOURCE, minzoom: PLACE_MIN_ZOOM, filter: placeFilter(groups),
    layout: {
      visibility: groups.length ? 'visible' : 'none',
      'icon-image': ['concat', 'pl|', ['get', 'gl'], '|', ['get', 'c'], '|' + theme],
      'icon-size': ['interpolate', ['linear'], ['zoom'], PLACE_MIN_ZOOM, .8, 17, 1],
      'icon-padding': PLACE_SPACING, 'symbol-sort-key': ['get', 'o'],
      'text-field': ['step', ['zoom'], '', 18, ['coalesce', ['get', 'n'], '']],
      'text-font': ['Frutiger Neue Regular'], 'text-size': 12, 'text-anchor': 'top', 'text-offset': [0, 1.15], 'text-max-width': 9, 'text-optional': true,
    },
    paint: {
      'icon-opacity': ['interpolate', ['linear'], ['zoom'], PLACE_MIN_ZOOM, 0, PLACE_MIN_ZOOM + .4, 1],
      'text-color': dark ? '#E5E5EA' : '#1C1C1E', 'text-halo-color': dark ? '#1C1C1E' : '#FFFFFF', 'text-halo-width': 1.4,
    },
  }];
}

async function showPlacesIfNeeded() {
  const id = ++viewReq;
  if (!placeGroupsShown().length || map.getZoom() < PLACE_MIN_ZOOM - .5) return;
  const b = map.getBounds(), w = b.getEast() - b.getWest(), h = b.getNorth() - b.getSouth();
  const keys = await loadBox([b.getWest() - w / 4, b.getSouth() - h / 4, b.getEast() + w / 4, b.getNorth() + h / 4]);
  if (id !== viewReq || !placeGroupsShown().length) return;
  const shown = keys.filter(tileLoaded), src = map.getSource(SOURCE) as maplibregl.GeoJSONSource | undefined;
  if (shown.join() === shownTiles && src) return;
  PLACES_FC.features = shown.flatMap(featuresOf);
  placesOnMap = true;
  shownTiles = src ? shown.join() : '';
  src?.setData(PLACES_FC);
}

function updatePlaces() {
  const groups = placeGroupsShown();
  showPlacesIfNeeded();
  if (map.getLayer(LAYER)) {
    map.setLayoutProperty(LAYER, 'visibility', groups.length ? 'visible' : 'none');
    map.setFilter(LAYER, placeFilter(groups), { validate: CHECK_STYLES });
  }
  if (popup.place && !groups.includes(popup.place)) { popup.place = null; platformPopup.remove(); }
}

export function activate(ctx: ExtensionContext): void {
  PLACES_FC.features = []; placesOnMap = false; shownTiles = '';
  ctx.contribute('map.overlays', {
    id: 'places', label: 'Places', groups: GROUPS,
    sources: () => ({ [SOURCE]: { type: 'geojson', data: placesOnMap ? PLACES_FC : EMPTY_FC } }),
    layers: placeLayers, tapLayers: [LAYER],
    onTap: (f) => openPlace((f.properties as PlaceDotProps).i),
    update: updatePlaces,
  });
  const onMove = () => { showPlacesIfNeeded(); };
  const onStyle = () => { if (placesOnMap && !shownTiles && map.getSource(SOURCE)) showPlacesIfNeeded(); };
  let over = false;
  const enter = () => { over = true; map.getCanvas().style.cursor = 'pointer'; };
  const leave = () => { over = false; map.getCanvas().style.cursor = ''; };
  map.on('moveend', onMove); map.on('styledata', onStyle); map.on('mouseenter', LAYER, enter); map.on('mouseleave', LAYER, leave);
  ctx.onDispose(() => {
    viewReq++;
    map.off('moveend', onMove); map.off('styledata', onStyle); map.off('mouseenter', LAYER, enter); map.off('mouseleave', LAYER, leave);
    if (over) leave();
    if (popup.place) { popup.place = null; platformPopup.remove(); }
  });
}
