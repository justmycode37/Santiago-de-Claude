// A station at the start of a trip is sent as a point so the walk to the platform is included.
// Only fresh directory results carry this permission. History, shared links and restored trips
// can have the very same station ID. Reading their coordinates back does not restore permission.
const points = new WeakSet<LngLat>();
export function publicPoint([lon, lat]: LngLat): LngLat {
  const point: LngLat = [lon, lat];
  points.add(point);
  Object.freeze(point);
  return point;
}
export const publicRoute = (from: LngLat, to: LngLat, via: { lngLat: LngLat }[] = []) =>
  points.has(from) && points.has(to) && via.every((v) => points.has(v.lngLat));
