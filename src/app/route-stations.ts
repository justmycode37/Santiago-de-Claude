import type { StationRouteStep } from '../station-route.ts';
import type { Theme } from '../theme.ts';

type Surface = 'edge' | 'lift' | 'tread' | 'path' | 'arrow';
type Piece = GeoJSON.Feature<GeoJSON.Polygon, { kind: 'station'; surface: Surface; base: number; top: number; metres: number; below: boolean; stairHeight?: number }>;
export const stationZoom = 17;
export const stairZoom = 16;
export const walkYellow = '#FFD34B';
export const walkInk = '#14161A';
export const passageYellow = '#FFE199';

// Round drawing-only bends on the same floor. Preserve every landing and every change in height.
function roundedWalk(points: XYL[], first: number, last: number): XYL[] {
  const curve: XYL[] = [points[first]];
  for (let i = first + 1; i < last; i++) {
    const a = points[i - 1], b = points[i], c = points[i + 1];
    const ab = Math.hypot(b[0] - a[0], b[1] - a[1]), bc = Math.hypot(c[0] - b[0], c[1] - b[1]);
    if (!ab || !bc || a[2] !== b[2] || c[2] !== b[2]) { curve.push(b); continue; }
    const radius = Math.min(2.5, ab * .45, bc * .45);
    const ax = (a[0] - b[0]) * radius / ab, ay = (a[1] - b[1]) * radius / ab;
    const cx = (c[0] - b[0]) * radius / bc, cy = (c[1] - b[1]) * radius / bc;
    for (const t of [0, .25, .5, .75, 1]) {
      curve.push([b[0] + (1 - t) ** 2 * ax + t * t * cx, b[1] + (1 - t) ** 2 * ay + t * t * cy, b[2]]);
    }
  }
  curve.push(points[last]);
  return curve;
}

// The schematic is cut along the walk. Heights come from its floor table, including fractional
// levels on slopes. Only the narrow walking surface and the connectors it traverses are drawn.
export function stationPieces(origin: LngLat, route: { points: XYL[]; steps: Pick<StationRouteStep, 'from' | 'to' | 'kind'>[] }, z: (level: number) => number): Piece[] {
  const east = 111320 * Math.cos(origin[1] * Math.PI / 180);
  const datum = Math.min(...route.points.map(p => z(p[2])));
  const pieces: Piece[] = [];
  let metres = 0, below = false, nextArrow = 12;
  function add(ring: XY[], surface: Surface, base: number, top: number, stairHeight?: number) {
    const ll = ring.map(([x, y]) => [origin[0] + x / east, origin[1] + y / 110540]);
    pieces.push({ type: 'Feature', properties: { kind: 'station', surface, base, top, metres, below, stairHeight },
      geometry: { type: 'Polygon', coordinates: [[...ll, ll[0]]] } });
  }
  // Join neighbouring strips at the same corner so the passage stays continuous around bends.
  function normal(points: XYL[], i: number, dx: number, dy: number): XY {
    const a = points[Math.max(0, i - 1)], b = points[i], c = points[Math.min(points.length - 1, i + 1)];
    const prev = Math.hypot(b[0] - a[0], b[1] - a[1]), next = Math.hypot(c[0] - b[0], c[1] - b[1]);
    if (!prev || !next) return [-dy, dx];
    const nx = (a[1] - b[1]) / prev + (b[1] - c[1]) / next;
    const ny = (b[0] - a[0]) / prev + (c[0] - b[0]) / next;
    const scale = Math.max(.65, nx * -dy + ny * dx);
    return [nx / scale, ny / scale];
  }
  for (const step of route.steps) {
    if (step.from === step.to) continue;
    const points = step.kind === 'walk' ? roundedWalk(route.points, step.from, step.to) : route.points.slice(step.from, step.to + 1);
    const heights = points.map(p => z(p[2]));
    const low = Math.min(heights[0], heights[heights.length - 1]) - datum;
    const rise = Math.abs(heights[0] - heights[heights.length - 1]);
    for (let i = 0; i + 1 < points.length; i++) {
      const [x, y] = points[i], [ex, ey] = points[i + 1];
      const dx = ex - x, dy = ey - y, len = Math.hypot(dx, dy);
      const segmentStart = metres;
      below = heights[i] < 0 && heights[i + 1] < 0;
      const start = heights[i] - datum, end = heights[i + 1] - datum;
      if (step.kind === 'elevator' && start !== end) {
        add([[x - 1.5, y - 1.5], [x + 1.5, y - 1.5], [x + 1.5, y + 1.5], [x - 1.5, y + 1.5]], 'lift', Math.min(start, end), Math.max(start, end) + .6);
        continue;
      }
      if (len < .01) continue;
      const pos = (along: number, across: number): XY => [x + (along * dx - across * dy) / len, y + (along * dy + across * dx) / len];
      const startNormal = normal(points, i, dx / len, dy / len), endNormal = normal(points, i + 1, dx / len, dy / len);
      const corner = (fraction: number, across: number): XY => {
        if (fraction > 0 && fraction < 1) return pos(len * fraction, across);
        const [nx, ny] = fraction === 0 ? startNormal : endNormal;
        return [x + dx * fraction + nx * across, y + dy * fraction + ny * across];
      };
      const changing = Math.abs(start - end) > .05;
      const stairs = changing && step.kind === 'stairs';
      // At station scale a single drawn tread stands for several physical steps.
      const n = changing ? Math.max(1, Math.ceil(Math.abs(end - start) / (stairs ? .65 : .32))) : 1;
      // Reserve a small level landing at each end of a stair run. The middle 80% carries
      // the full rise, keeping the mapped endpoints and walking distances intact.
      const landing = stairs ? .10 : 0;
      function drawStrip(a: number, b: number, base: number, alternateTread = false) {
        metres = segmentStart + len * (a + b) / 2;
        const strip = (half: number) => [corner(a, -half), corner(b, -half), corner(b, half), corner(a, half)];
        // A hairline casing around the yellow stroke. The riser is exposed only where height changes.
        const height = stairs ? (base - low) / rise : undefined;
        // Broader, light treads at the upper landing narrow into the shaded passage.
        // The casing reaches the next tread, so each riser has a continuous face.
        const width = height === undefined ? 1.06 : 1.35 + .55 * height;
        add(strip(width), 'edge', Math.max(0, base - (changing ? Math.abs(end - start) / n : .04)), base + .10, height);
        add(strip(width - .22), alternateTread ? 'tread' : 'path', base + .10, base + .14, height);
      }
      if (landing) drawStrip(0, landing, start);
      const treadLength = (1 - 2 * landing) / n;
      for (let j = 0; j < n; j++) {
        const a = landing + j * treadLength;
        drawStrip(a, a + treadLength, start + (end - start) * (j + .5) / n, step.kind === 'stairs' && j % 2 === 1);
      }
      if (landing) drawStrip(1 - landing, 1, end);
      // Space the same notched arrow along the route independent of the graph vertex density.
      while (nextArrow <= segmentStart + len) {
        const at = nextArrow - segmentStart;
        const h = start + (end - start) * at / len + .19;
        if (!changing) {
          metres = nextArrow;
          add([pos(at - .70, -.57), pos(at + .65, 0), pos(at - .70, .57), pos(at - .38, 0)], 'arrow', h, h + .02);
        }
        nextArrow += 17;
      }
      metres = segmentStart + len;
    }
  }
  return pieces;
}

export function stationLayers(theme: Theme): maplibregl.LayerSpecification[] {
  const dark = theme === 'dark';
  const ribbon: maplibregl.FillExtrusionLayerSpecification = { id: 'station-route-ribbon', type: 'fill-extrusion', source: 'route', minzoom: stationZoom, filter: ['==', ['get', 'kind'], 'station'],
    paint: { 'fill-extrusion-base': ['get', 'base'], 'fill-extrusion-height': ['get', 'top'],
      'fill-extrusion-color': ['case', ['==', ['get', 'done'], true],
        ['match', ['get', 'surface'], 'edge', dark ? '#445057' : '#69777A', 'tread', dark ? '#68777A' : '#899697',
          'arrow', walkInk, dark ? '#909DA0' : '#AFBABB'], ['match', ['get', 'surface'],
        'path', ['case', ['has', 'stairHeight'], ['interpolate', ['linear'], ['get', 'stairHeight'], 0, '#C59549', 1, '#FFF1AD'], ['get', 'below'], passageYellow, walkYellow],
        'tread', ['interpolate', ['linear'], ['get', 'stairHeight'], 0, '#986B2C', 1, '#E5B14F'],
        'lift', dark ? '#b5bfc3' : '#697679', walkInk]] } };
  return [ribbon, { ...ribbon, id: 'station-route-stairs', minzoom: stairZoom, maxzoom: stationZoom, filter: ['has', 'stairHeight'] }];
}
