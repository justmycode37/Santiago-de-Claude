// Desktop hover preview of a Now card's route on the MapLibre map (loaded with app-boot).
import { map } from './map.ts';
import type { Journey } from '../engine-journey.ts';
import { buildSteps, stepCoords, stepFeatures } from './journey-steps.ts';
import { fitCoords } from './pill.ts';
import { journey } from './state.ts';

const REST_MS = 160,
  WAY = 'now-way',
  NOTHING: GeoJSON.FeatureCollection = { type: 'FeatureCollection', features: [] };
let shown: Journey | null = null,
  timer = 0,
  was: { center: LngLat; zoom: number; bearing: number; pitch: number } | null = null;
const free = () => !journey.conn && !journey.dest;

function draw(data: GeoJSON.FeatureCollection) {
  const source = map.getSource(WAY) as maplibregl.GeoJSONSource | undefined,
    petrol = getComputedStyle(document.documentElement).getPropertyValue('--l-accent').trim() || '#176B87';
  if (source) {
    source.setData(data);
    if (map.getLayer(`${WAY}-walk`)) map.setPaintProperty(`${WAY}-walk`, 'line-color', petrol);
    return;
  }
  if (!data.features.length) return;
  map.addSource(WAY, { type: 'geojson', data });
  const names = map.getStyle().layers.find((l) => l.type === 'symbol')?.id,
    layout = { 'line-cap': 'round', 'line-join': 'round' } as const;
  map.addLayer(
    {
      id: `${WAY}-ride`,
      type: 'line',
      source: WAY,
      filter: ['==', ['get', 'kind'], 'ride'],
      layout,
      paint: {
        'line-color': ['coalesce', ['get', 'color'], petrol],
        'line-width': ['interpolate', ['linear'], ['zoom'], 8, 4, 15, 7],
      },
    },
    names,
  );
  map.addLayer(
    {
      id: `${WAY}-walk`,
      type: 'line',
      source: WAY,
      filter: ['==', ['get', 'kind'], 'walk'],
      layout,
      paint: {
        'line-color': petrol,
        'line-width': ['interpolate', ['linear'], ['zoom'], 8, 3.5, 15, 6],
        'line-dasharray': [0, 1.8],
      },
    },
    names,
  );
}

function line(j: Journey | null) {
  const features = j
    ? stepFeatures(buildSteps(j, ''), false).filter((f) => f.properties.kind === 'ride' || f.properties.kind === 'walk')
    : [];
  try {
    draw(features.length ? { type: 'FeatureCollection', features } : NOTHING);
  } catch (e) {
    console.warn(e);
  }
}

export function showWayOnMap(j: Journey) {
  clearTimeout(timer);
  if (j === shown) return;
  timer = window.setTimeout(() => {
    if (!free()) return;
    const center = map.getCenter().toArray() as LngLat;
    was ??= { center, zoom: map.getZoom(), bearing: map.getBearing(), pitch: map.getPitch() };
    shown = j;
    line(j);
    fitCoords(buildSteps(j, '').flatMap(stepCoords), 16);
  }, REST_MS);
}

export function hideWayOnMap() {
  clearTimeout(timer);
  if (!shown) return;
  timer = window.setTimeout(() => {
    const back = was;
    [shown, was] = [null, null];
    line(null);
    if (back && free()) map.easeTo({ ...back, duration: 900 }, { look: true });
  }, REST_MS);
}
