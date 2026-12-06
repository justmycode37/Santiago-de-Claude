// The Kante engine's API as the app reads it: the messages and enums of its schema (kante/proto/kante/v1/engine.proto,
// made into src/gen/ by `npm run proto`), and the few helpers that turn them into what the rest of the app uses
// (MapLibre's [longitude, latitude], the words of the CSS classes and the line colours). No side effects: the tests
// and the workers import it too. src/engine.ts is the client that asks the engine.
import { Mode, type Coord, type PoiInfo } from './gen/kante/v1/engine_pb.js';

export * from './gen/kante/v1/engine_pb.js';

/** A position as MapLibre takes it, [longitude, latitude]; [NaN, NaN] when there is none. */
export const ll = (c: Coord | null | undefined): LngLat => (c ? [c.lon, c.lat] : [NaN, NaN]);
/** [longitude, latitude] → a position of the API. */
export const coord = (p: LngLat | readonly number[]): Coord => ({ $typeName: 'kante.v1.Coord', lat: p[1], lon: p[0] });
/** Every point of a line, [longitude, latitude]. */
export const lls = (cs: readonly Coord[] | null | undefined): LngLat[] => (cs || []).map(ll);

/** A mode as the app names it elsewhere (CSS classes, line colours, settings): 'rail', 'tram', 'ondemand' … */
export type ModeWord = 'rail' | 'tram' | 'bus' | 'metro' | 'boat' | 'funicular' | 'cableway' | 'rack' | 'lift' | 'ondemand' | 'other';
const WORDS: Record<Mode, ModeWord> = {
  [Mode.UNSPECIFIED]: 'other', [Mode.RAIL]: 'rail', [Mode.TRAM]: 'tram', [Mode.BUS]: 'bus', [Mode.METRO]: 'metro',
  [Mode.BOAT]: 'boat', [Mode.FUNICULAR]: 'funicular', [Mode.CABLEWAY]: 'cableway', [Mode.RACK]: 'rack',
  [Mode.LIFT]: 'lift', [Mode.ON_DEMAND]: 'ondemand', [Mode.OTHER]: 'other',
};
/** Mode.RAIL → 'rail'. */
export const modeWord = (m: Mode | null | undefined): ModeWord => WORDS[m ?? Mode.UNSPECIFIED] || 'other';
const BY_WORD = new Map<string, Mode>(Object.entries(WORDS).filter(([m]) => Number(m) !== Mode.UNSPECIFIED).map(([m, w]) => [w, Number(m) as Mode]));
/** 'rail' → Mode.RAIL; anything else Mode.UNSPECIFIED. */
export const modeOf = (w: string | null | undefined): Mode => BY_WORD.get(String(w || '')) ?? Mode.UNSPECIFIED;

/** An enum's value as a word of the app's (CSS classes, keys): DoorKind.MAIN → 'main', WalkStepKind.STAIRS_UP →
 *  'stairs-up'; '' for UNSPECIFIED or a value this build does not know. */
export const wordOf = (e: Record<number, string>, v: number | null | undefined): string => {
  const name = v == null || v === 0 ? '' : e[v];
  return name ? name.toLowerCase().replace(/_/g, '-') : '';
};

/** What a map shows about a place besides its name (PoiInfo), every field missing when not known. The app's own
 *  places and those found online carry it too. */
export type PlaceInfo = { -readonly [K in Exclude<keyof PoiInfo, '$typeName' | '$unknown'>]?: string };
/** The engine's PoiInfo with its empty fields left out (undefined when nothing is known). */
export function placeInfo(i: PoiInfo | null | undefined): PlaceInfo | undefined {
  if (!i) return undefined;
  const out: PlaceInfo = {};
  for (const [k, v] of Object.entries(i)) if (!k.startsWith('$') && typeof v === 'string' && v) out[k as keyof PlaceInfo] = v;
  return Object.keys(out).length ? out : undefined;
}
