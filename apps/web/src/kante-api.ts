import type { Code } from '@connectrpc/connect';
import type { Coord, PoiInfo } from './gen/kante/v1/engine_pb.js';
import { Mode } from './gen/kante/v1/engine_api.js';
export * from './gen/kante/v1/engine_api.js';
export type * from './gen/kante/v1/engine_pb.js';
export const CODE = {
  Aborted: 10,
  DeadlineExceeded: 4,
  FailedPrecondition: 9,
  Internal: 13,
  InvalidArgument: 3,
  NotFound: 5,
  OutOfRange: 11,
  ResourceExhausted: 8,
  Unavailable: 14,
  Unimplemented: 12,
} as const satisfies Record<string, Code>;
/** Said of a private question that lacks only the footpaths for few stairs and none. */
export const NO_PATHS = 'the paths without stairs are missing';
export const REQUEST_HEADERS: Readonly<Record<string, string>> = {
  'content-type': 'application/grpc-web+proto',
  'x-grpc-web': '1',
  'x-user-agent': 'connect-es/2.3.0',
};
export const HOP_PRECISION = 5;
// Arithmetic rather than bit ops: doubled 1e7 longitudes exceed 31-bit signed ints.
export function decodePath(s: string | null | undefined, precision = 7): LngLat[] {
  if (!s) return [];
  const out: LngLat[] = [],
    f = 10 ** precision;
  let i = 0,
    lat = 0,
    lon = 0;
  const next = () => {
    let r = 0,
      m = 1;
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
  const enc = (r: number): string =>
    String.fromCharCode((r >= 0x20 ? (r % 32) | 0x20 : r) + 63) + (r >= 0x20 ? enc(Math.floor(r / 32)) : '');
  let out = '',
    plat = 0,
    plon = 0;
  for (const [x, y] of pts) {
    const lat = Math.round(y * f),
      lon = Math.round(x * f),
      dLat = lat - plat,
      dLon = lon - plon;
    out += enc(dLat < 0 ? -2 * dLat - 1 : 2 * dLat) + enc(dLon < 0 ? -2 * dLon - 1 : 2 * dLon);
    [plat, plon] = [lat, lon];
  }
  return out;
}
export const ll = (c: Coord | null | undefined): LngLat => (c ? [c.lonE7 / 1e7, c.latE7 / 1e7] : [NaN, NaN]);
export const coord = (p: LngLat | readonly number[]): Coord => ({
  $typeName: 'kante.v1.Coord',
  latE7: Math.round(p[1] * 1e7),
  lonE7: Math.round(p[0] * 1e7),
});
export const sameCoord = (a: Coord | null | undefined, b: Coord | null | undefined) =>
  a?.latE7 === b?.latE7 && a?.lonE7 === b?.lonE7;
export const lls = (path: string | null | undefined): LngLat[] => decodePath(path),
  pathOf = encodePath;
export type ModeWord =
  'rail' | 'tram' | 'bus' | 'metro' | 'boat' | 'funicular' | 'cableway' | 'rack' | 'lift' | 'ondemand' | 'other';
const WORDS: Record<Mode, ModeWord> = {
  [Mode.UNSPECIFIED]: 'other',
  [Mode.RAIL]: 'rail',
  [Mode.TRAM]: 'tram',
  [Mode.BUS]: 'bus',
  [Mode.METRO]: 'metro',
  [Mode.BOAT]: 'boat',
  [Mode.FUNICULAR]: 'funicular',
  [Mode.CABLEWAY]: 'cableway',
  [Mode.RACK]: 'rack',
  [Mode.LIFT]: 'lift',
  [Mode.ON_DEMAND]: 'ondemand',
  [Mode.OTHER]: 'other',
};
const BY_WORD = new Map<string, Mode>(
  Object.entries(WORDS)
    .filter(([m]) => +m !== Mode.UNSPECIFIED)
    .map(([m, w]) => [w, +m as Mode]),
);
export const modeWord = (m: Mode | null | undefined): ModeWord => WORDS[m ?? Mode.UNSPECIFIED] || 'other';
export const modeOf = (w: string | null | undefined): Mode => BY_WORD.get(String(w || '')) ?? Mode.UNSPECIFIED;
export const wordOf = (e: Record<number, string>, v: number | null | undefined): string =>
  v ? e[v]?.toLowerCase().replace(/_/g, '-') || '' : '';
export type PlaceInfo = { -readonly [K in Exclude<keyof PoiInfo, '$typeName' | '$unknown'>]?: string };
export const placeInfo = (i: PoiInfo | null | undefined): PlaceInfo | undefined =>
  ((es) => (es.length ? (Object.fromEntries(es) as PlaceInfo) : undefined))(
    i ? Object.entries(i).filter(([k, v]) => !k.startsWith('$') && typeof v === 'string' && v) : [],
  );
