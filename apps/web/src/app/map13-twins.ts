// The new look's map writes a stop's name once (?look=13): swisstopo has a point for each side of the street, and for each railway of a station, all with one name.
// The second of them loses its name, and at a station its sign too, by a mark on the point (`twin`), so no tile is made anew. `twins` is pure: tests/test_look_map.mts
import type { StyleSpecification } from 'maplibre-gl';
import { distM, type LngLat } from '../geo.ts';
export type Stop = { id: string | number; name: string; at: LngLat };
const APART_M = 250,
  LAYERS = ['stations', 'stops_near'];
/** Those that lie near one of the same name; which of them stays does not depend on the order they come in. */
export function twins(stops: Stop[]): Stop['id'][] {
  const kept = new Map<string, LngLat[]>(),
    seen = new Set<Stop['id']>(),
    out: Stop['id'][] = [];
  for (const s of [...stops].sort((a, b) => (String(a.id) < String(b.id) ? -1 : 1))) {
    if (seen.has(s.id)) continue;
    seen.add(s.id);
    const same = kept.get(s.name) ?? [];
    if (same.some((p) => distM(p, s.at) < APART_M)) out.push(s.id);
    else kept.set(s.name, [...same, s.at]);
  }
  return out;
}
const once = ['case', ['boolean', ['feature-state', 'twin'], false], 0, 1];
/** Has the style ready for the marks: the stops' points known by their number, and a marked one's name unseen. */
export function markable(style: StyleSpecification): void {
  for (const l of style.layers)
    if (LAYERS.includes(l.id) && l.type === 'symbol' && l['source-layer']) {
      const source = style.sources[l.source];
      if (source?.type === 'vector')
        source.promoteId = {
          ...(source.promoteId as Record<string, string> | undefined),
          [l['source-layer']]: 'feature_id',
        };
      l.paint = {
        ...l.paint,
        'text-opacity': once,
        ...(l.id === 'stations' ? { 'icon-opacity': once } : {}),
      } as typeof l.paint;
    }
}
type Map = import('maplibre-gl').Map;
export function start(map: Map): void {
  let marked = new Set<Stop['id']>(),
    due = 0;
  const mark = () => {
    due = 0;
    if (map.getZoom() < 11) return;
    for (const id of LAYERS) {
      const l = map.getLayer(id) as { source: string; sourceLayer?: string } | undefined;
      if (!l?.sourceLayer || (id === 'stops_near' && map.getZoom() < 15.5)) continue;
      const stops = map
        .querySourceFeatures(l.source, {
          sourceLayer: l.sourceLayer,
          filter: map.getFilter(id) ?? undefined,
          validate: false,
        })
        .flatMap((f): Stop[] =>
          f.id == null || f.geometry.type !== 'Point'
            ? []
            : [{ id: f.id, name: String(f.properties['name:latin'] ?? ''), at: f.geometry.coordinates as LngLat }],
        );
      for (const twin of twins(stops))
        if (!marked.has(twin))
          marked.add(twin),
            map.setFeatureState({ source: l.source, sourceLayer: l.sourceLayer, id: twin }, { twin: true });
    }
  };
  const later = () => {
    due ||= window.setTimeout(mark, 120);
  };
  map.on('moveend', later);
  map.on('sourcedata', (e) => {
    if (e.tile && e.sourceId === (map.getLayer('stations') as { source?: string } | undefined)?.source) later();
  });
  map.on('style.load', () => {
    marked = new Set();
    later();
  });
  later();
}
