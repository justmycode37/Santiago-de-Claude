import { projectOnSeg, type LngLat } from './geo.ts';

/** Simplify only the display line between calls. Keep significant bends on
 * long rides and pin each stop and the cut at the current position. */
export function overviewPath(path: LngLat[], stops: LngLat[], indices: number[] | undefined, offset = 0) {
  if (path.length < 3 || !indices || indices.length !== stops.length) return path;
  const points = [path[0]];
  let start = 0;
  function section(a: number, b: number, end: LngLat) {
    const from = points[points.length - 1];
    let best = 700, at = -1;
    for (let i = a + 1; i < b; i++) {
      const { d } = projectOnSeg(path[i], from, end);
      if (d > best) { best = d; at = i; }
    }
    if (at > a) {
      section(a, at, path[at]);
      section(at, b, end);
    } else points.push(end);
  }
  indices.forEach((index, n) => {
    const at = index - offset;
    if (at > start && at < path.length - 1) {
      section(start, at, stops[n]);
      start = at;
    }
  });
  section(start, path.length - 1, path[path.length - 1]);
  return points;
}

/** Within one city the signed local stop name is enough. Keep the locality
 * on intercity rides and calls in another municipality. */
export function rideStopLabel(from: string, to: string, name = to) {
  const comma = from.indexOf(', ');
  if (comma < 1) return name;
  const city = from.slice(0, comma + 2);
  return to.startsWith(city) && name.startsWith(city) ? name.slice(city.length) : name;
}
