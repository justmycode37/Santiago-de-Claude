import { distM, metresPerPixel, type LngLat } from './geo.ts';

/** Only show separate stop rings when the stops are far enough apart on
 * screen. Keep ride endpoints longer than intermediate stops. */
export function stopZoom(stops: LngLat[], i: number) {
  const p = stops[i];
  if (!p || stops.length < 2) return 0;
  const end = i === 0 || i === stops.length - 1;
  const span = end ? distM(stops[0], stops[stops.length - 1])
    : Math.min(distM(stops[i - 1], p), distM(p, stops[i + 1]));
  if (end && span < 1) return 0; // a loop
  const spacing = end ? 16 : 24;
  return Math.min(16, Math.ceil(Math.log2(spacing * metresPerPixel(p[1], 0) / Math.max(1, span))));
}

/** Within one city the signed local stop name is enough. Keep the locality
 * on intercity rides and calls in another municipality. */
export function rideStopLabel(from: string, to: string, name = to) {
  const comma = from.indexOf(', ');
  if (comma < 1) return name;
  const city = from.slice(0, comma + 2);
  return to.startsWith(city) && name.startsWith(city) ? name.slice(city.length) : name;
}
