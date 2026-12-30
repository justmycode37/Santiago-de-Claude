// A planned journey's line drawn straight from its points, until MapLibre has laid the same line out in its worker (docs/map-performance.md)
import { map } from './map.ts';
import { mercX, mercY } from '../geo.ts';
import type { RouteFeature } from './journey-map.ts';
import { lookIs13 } from '../shell/look.ts';

type Stroke = { color: string; from: number; to: number; alpha: number; dash?: number[]; dots?: boolean };
type Part = { path: Path2D; points: LngLat[]; strokes: Stroke[] };
const BIG = 2 ** 20,
  TILE = 512,
  GIVE_UP_MS = 8000,
  LINE_WAIT_MS = 3000,
  WALK = '#FFD34B',
  WALK_EDGE = '#14161A';
const look13 = lookIs13();
let shown: { canvas: HTMLCanvasElement; parts: Part[]; handed: boolean; timer: number } | null = null;
const width = (s: Stroke, zoom: number) => s.from + (s.to - s.from) * Math.min(1, Math.max(0, (zoom - 10) / 7)); // as zoomW() in journey-map.ts
/** The strokes of the layers route-ride, route-walk and route-walk-approx, each with its casing. */
function strokesOf(p: RouteFeature['properties'], dark: boolean): Stroke[] {
  if (look13)
    return p.kind === 'ride'
      ? [
          { color: (dark ? p.dedge : p.edge) || '#00000000', from: 9, to: 10.5, alpha: 1 },
          { color: p.color || '#666666', from: 6.5, to: 8, alpha: 1 },
        ]
      : [
          {
            color: dark ? '#E5E5E5' : '#444444',
            from: 3.5,
            to: 6,
            alpha: p.approx ? 0.6 : 1,
            dash: [0.01, 1.75],
            dots: true,
          },
        ];
  if (p.kind === 'ride')
    return [
      { color: (dark ? p.dedge : p.edge) || (dark ? '#0B0D10' : '#FFFFFF'), from: 12, to: 13, alpha: 1 },
      { color: p.color || '#717784', from: 7, to: 8, alpha: 1 },
    ];
  if (p.approx) return [{ color: WALK, from: 3.5, to: 8, alpha: 1, dash: [1, 1.2] }];
  return [
    { color: WALK_EDGE, from: 5, to: 10.5, alpha: 0.75 },
    { color: WALK, from: 3.5, to: 8, alpha: 1 },
  ];
}
function draw() {
  if (!shown) return;
  const { canvas, parts } = shown,
    box = map.getContainer(),
    ratio = Math.min(window.devicePixelRatio || 1, 2);
  const w = Math.round(box.clientWidth * ratio),
    h = Math.round(box.clientHeight * ratio),
    c = canvas.getContext('2d')!;
  if (canvas.width !== w || canvas.height !== h) Object.assign(canvas, { width: w, height: h });
  else c.clearRect(0, 0, w, h);
  const zoom = map.getZoom(),
    flat = map.getPitch() === 0;
  let at: DOMMatrix | null = null;
  if (flat) {
    // the flat map only shifts, turns and scales: one matrix places every point
    const o = map.project(parts[0].points[0]),
      size = (TILE * 2 ** zoom) / BIG;
    at = new DOMMatrix()
      .scaleSelf(ratio, ratio)
      .translateSelf(o.x, o.y)
      .rotateSelf(-map.getBearing())
      .scaleSelf(size, size);
  }
  const placed = parts.map((p) => {
    const path = new Path2D();
    if (at) path.addPath(p.path, at);
    else
      p.points.forEach((q, i) =>
        ((s) => (i ? path.lineTo(s.x * ratio, s.y * ratio) : path.moveTo(s.x * ratio, s.y * ratio)))(map.project(q)),
      );
    return path;
  });
  for (const layer of [0, 1])
    parts.forEach((p, i) => {
      const s = p.strokes[layer];
      if (!s) return;
      const px = width(s, zoom) * ratio;
      Object.assign(c, {
        strokeStyle: s.color,
        lineWidth: px,
        globalAlpha: s.alpha,
        lineCap: s.dash && !s.dots ? 'butt' : 'round',
        lineJoin: 'round',
      });
      c.setLineDash((s.dash || []).map((d) => d * px));
      c.stroke(placed[i]);
    });
}
function onRender() {
  if (!shown) return;
  if (shown.handed && map.getSource('route') && map.isSourceLoaded('route')) return endQuickLine(); // MapLibre's own line is in the frame just drawn
  draw();
}
export function quickLine(features: RouteFeature[], dark: boolean): void {
  endQuickLine();
  const lines = features.filter(
    (f) => f.geometry.type === 'LineString' && (f.properties.kind === 'ride' || f.properties.kind === 'walk'),
  );
  if (!lines.length) return;
  const first = (lines[0].geometry as GeoJSON.LineString).coordinates[0],
    x0 = mercX(first[0]),
    y0 = mercY(first[1]);
  const parts = lines.map((f): Part => {
    const points = (f.geometry as GeoJSON.LineString).coordinates as LngLat[],
      path = new Path2D();
    points.forEach((q, i) =>
      ((x, y) => (i ? path.lineTo(x, y) : path.moveTo(x, y)))((mercX(q[0]) - x0) * BIG, (mercY(q[1]) - y0) * BIG),
    );
    return { path, points, strokes: strokesOf(f.properties, dark) };
  });
  const canvas = Object.assign(document.createElement('canvas'), { className: 'quick-line' });
  canvas.setAttribute('aria-hidden', 'true');
  shown = { canvas, parts, handed: false, timer: window.setTimeout(endQuickLine, GIVE_UP_MS) }; // (that line may never come)
  (document.querySelector('#map #mapPicture') || map.getCanvas()).after(canvas); // over the map and its kept picture, under the markers
  map.on('render', onRender);
  draw();
}
/** MapLibre has been given the line: the quick one goes once that one is drawn. */
export const handOver = (): void => {
  if (shown) shown.handed = true;
};
export function endQuickLine(): void {
  if (!shown) return;
  map.off('render', onRender);
  clearTimeout(shown.timer);
  shown.canvas.remove();
  shown = null;
}
/** After the next frame is on the screen (at once in a hidden page, which draws none). */
export const painted = () =>
  new Promise<void>((done) => {
    if (document.hidden || typeof requestAnimationFrame !== 'function') return done();
    const late = setTimeout(done, 250);
    requestAnimationFrame(() => setTimeout(() => (clearTimeout(late), done()), 0));
  });
/** A journey just planned: once MapLibre has drawn its line and the map under it. A walk through a station holds the page up for some 100 ms. */
export async function lineDrawn(): Promise<void> {
  if (!shown) return;
  const until = performance.now() + LINE_WAIT_MS;
  do await new Promise((done) => setTimeout(done, 60));
  while (!document.hidden && performance.now() < until && (shown || map.isMoving() || !map.areTilesLoaded()));
}
