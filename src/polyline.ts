// A path as the engine's API sends one (kante/proto/kante/v1/engine.proto): Google's encoded polyline, latitude first,
// each point as the difference from the one before; at precision 7 (10⁷ of a degree, as a Coord), except a vehicle's
// way between two stops (HopWay.path) at precision 5. The one place it is read and written; nothing else is imported,
// so the lines worker takes it without the API's schema.

/** The precision of a vehicle's way between two stops (HopWay.path); every other path's is 7. */
export const HOP_PRECISION = 5;

/** A path → its points, [longitude, latitude]. */
export function decodePath(s: string | null | undefined, precision = 7): LngLat[] {
  const out: LngLat[] = [];
  if (!s) return out;
  let i = 0, lat = 0, lon = 0;
  const f = 10 ** precision;
  // arithmetic, not bit operations: a longitude's 10⁷ of a degree, doubled, needs more than JavaScript's 31 bits
  const next = () => {
    let r = 0, m = 1, b;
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

/** Points ([longitude, latitude]) → a path. */
export function encodePath(pts: readonly (readonly number[])[], precision = 7): string {
  let out = '', plat = 0, plon = 0;
  const f = 10 ** precision;
  const put = (v: number) => {
    let r = v < 0 ? -2 * v - 1 : 2 * v;
    while (r >= 0x20) { out += String.fromCharCode(((r % 32) | 0x20) + 63); r = Math.floor(r / 32); }
    out += String.fromCharCode(r + 63);
  };
  for (const p of pts) {
    const lat = Math.round(p[1] * f), lon = Math.round(p[0] * f);
    put(lat - plat);
    put(lon - plon);
    plat = lat; plon = lon;
  }
  return out;
}
