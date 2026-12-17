export const HOP_PRECISION = 5;

export function decodePath(s: string | null | undefined, precision = 7): LngLat[] {
  const out: LngLat[] = [];
  if (!s) return out;
  const f = 10 ** precision;
  let i = 0, lat = 0, lon = 0;
  // Arithmetic rather than bit ops: doubled 1e7 longitudes exceed 31-bit signed ints.
  const next = () => {
    let r = 0, m = 1, b: number;
    do { b = s.charCodeAt(i++) - 63; r += (b & 0x1f) * m; m *= 32; } while (b >= 0x20 && i < s.length);
    return r % 2 ? -(r + 1) / 2 : r / 2;
  };
  while (i < s.length) {
    lat += next();
    lon += next();
    out.push([lon / f, lat / f]);
  }
  return out;
}

export function encodePath(pts: readonly (readonly number[])[], precision = 7): string {
  const f = 10 ** precision;
  let out = '', plat = 0, plon = 0;
  const put = (v: number) => {
    let r = v < 0 ? -2 * v - 1 : 2 * v;
    while (r >= 0x20) { out += String.fromCharCode(((r % 32) | 0x20) + 63); r = Math.floor(r / 32); }
    out += String.fromCharCode(r + 63);
  };
  for (const [x, y] of pts) {
    const lat = Math.round(y * f), lon = Math.round(x * f);
    put(lat - plat);
    put(lon - plon);
    plat = lat;
    plon = lon;
  }
  return out;
}
