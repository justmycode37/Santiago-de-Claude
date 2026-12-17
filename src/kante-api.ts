import type { Coord, PoiInfo } from './gen/kante/v1/engine_pb.js';
import { Mode } from './gen/kante/v1/engine_api.js';
import { decodePath, encodePath } from './polyline.ts';

export * from './gen/kante/v1/engine_api.js';
export type * from './gen/kante/v1/engine_pb.js';

export const ll = (c: Coord | null | undefined): LngLat => (c ? [c.lonE7 / 1e7, c.latE7 / 1e7] : [NaN, NaN]);
export const coord = (p: LngLat | readonly number[]): Coord => ({ $typeName: 'kante.v1.Coord', latE7: Math.round(p[1] * 1e7), lonE7: Math.round(p[0] * 1e7) });
export const sameCoord = (a: Coord | null | undefined, b: Coord | null | undefined) => a?.latE7 === b?.latE7 && a?.lonE7 === b?.lonE7;
export const lls = (path: string | null | undefined): LngLat[] => decodePath(path);
export const pathOf = encodePath;

export type ModeWord = 'rail' | 'tram' | 'bus' | 'metro' | 'boat' | 'funicular' | 'cableway' | 'rack' | 'lift' | 'ondemand' | 'other';
const WORDS: Record<Mode, ModeWord> = {
  [Mode.UNSPECIFIED]: 'other', [Mode.RAIL]: 'rail', [Mode.TRAM]: 'tram', [Mode.BUS]: 'bus', [Mode.METRO]: 'metro',
  [Mode.BOAT]: 'boat', [Mode.FUNICULAR]: 'funicular', [Mode.CABLEWAY]: 'cableway', [Mode.RACK]: 'rack',
  [Mode.LIFT]: 'lift', [Mode.ON_DEMAND]: 'ondemand', [Mode.OTHER]: 'other',
};
export const modeWord = (m: Mode | null | undefined): ModeWord => WORDS[m ?? Mode.UNSPECIFIED] || 'other';
const BY_WORD = new Map<string, Mode>(Object.entries(WORDS).filter(([m]) => Number(m) !== Mode.UNSPECIFIED).map(([m, w]) => [w, Number(m) as Mode]));
export const modeOf = (w: string | null | undefined): Mode => BY_WORD.get(String(w || '')) ?? Mode.UNSPECIFIED;

export const wordOf = (e: Record<number, string>, v: number | null | undefined): string => {
  const name = v == null || v === 0 ? '' : e[v];
  return name ? name.toLowerCase().replace(/_/g, '-') : '';
};

export type PlaceInfo = { -readonly [K in Exclude<keyof PoiInfo, '$typeName' | '$unknown'>]?: string };
export function placeInfo(i: PoiInfo | null | undefined): PlaceInfo | undefined {
  if (!i) return undefined;
  const out: PlaceInfo = {};
  for (const [k, v] of Object.entries(i)) if (!k.startsWith('$') && typeof v === 'string' && v) out[k as keyof PlaceInfo] = v;
  return Object.keys(out).length ? out : undefined;
}
