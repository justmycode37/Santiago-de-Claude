export const HOP_PRECISION = 5;
// Arithmetic rather than bit ops: doubled 1e7 longitudes exceed 31-bit signed ints.
export function decodePath(s: string | null | undefined, precision = 7): LngLat[] {
  if (!s) return [];
  const out: LngLat[] = [], f = 10 ** precision;
  let i = 0, lat = 0, lon = 0;
  const next = () => {
    let r = 0, m = 1;
    for (let b = 0x20; b >= 0x20 && i < s.length; m *= 32) r += ((b = s.charCodeAt(i++) - 63) & 0x1f) * m;
    return r % 2 ? -(r + 1) / 2 : r / 2;
  };
  while (i < s.length) {
    const y = (lat += next()) / f;
    out.push([(lon += next()) / f, y]);
  }
  return out;
}
export function encodePath(pts: readonly (readonly number[])[], precision = 7): string {
  const f = 10 ** precision;
  const enc = (r: number): string => String.fromCharCode((r >= 0x20 ? (r % 32) | 0x20 : r) + 63) + (r >= 0x20 ? enc(Math.floor(r / 32)) : '');
  let out = '', plat = 0, plon = 0;
  for (const [x, y] of pts) {
    const lat = Math.round(y * f), lon = Math.round(x * f), dLat = lat - plat, dLon = lon - plon;
    out += enc(dLat < 0 ? -2 * dLat - 1 : 2 * dLat) + enc(dLon < 0 ? -2 * dLon - 1 : 2 * dLon);
    [plat, plon] = [lat, lon];
  }
  return out;
}
