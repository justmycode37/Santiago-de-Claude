// The Kante engine's API as the app reads it: the messages' types and the enums of its schema
// (kante/proto/kante/v1/engine.proto, made into src/gen/ by `npm run proto`), and the few helpers that turn them into what the rest of the app uses
// (MapLibre's [longitude, latitude], the words of the CSS classes and the line colours). No side effects: the tests
// and the workers import it too. src/engine.ts is the client that asks the engine.
import type { Coord, PoiInfo } from './gen/kante/v1/engine_pb.js';
import { Mode } from './gen/kante/v1/engine_api.js';
import { decodePath, encodePath } from './polyline.ts';

// The enums from engine_api.js (plain objects), the rest as types only: engine_pb.js builds the schema's descriptors
// as it loads, which only the client needs (src/engine-rpc.ts, loaded later). Code that needs a message's schema
// (create(), toBinary(): the tests) imports it from engine_pb.js itself.
export * from './gen/kante/v1/engine_api.js';
export type * from './gen/kante/v1/engine_pb.js';

/** A position as MapLibre takes it, [longitude, latitude] (the API's are in 10⁷ of a degree); [NaN, NaN] when there is none. */
export const ll = (c: Coord | null | undefined): LngLat => (c ? [c.lonE7 / 1e7, c.latE7 / 1e7] : [NaN, NaN]);
/** [longitude, latitude] → a position of the API. */
export const coord = (p: LngLat | readonly number[]): Coord => ({ $typeName: 'kante.v1.Coord', latE7: Math.round(p[1] * 1e7), lonE7: Math.round(p[0] * 1e7) });
/** The same position (to the API's 10⁷ of a degree). */
export const sameCoord = (a: Coord | null | undefined, b: Coord | null | undefined) => a?.latE7 === b?.latE7 && a?.lonE7 === b?.lonE7;
/** The colours the engine gives a line (Line.color and Line.text_color: its feed's own, six hex digits with or without
 *  "#"; docs/line-colours.md, "Germany and Austria") as the badges take them: { color: '#E2002A', textColor: '#FFFFFF' }, textColor only
 *  when given. {} when the engine gives none (a Swiss line; an engine whose Line has no such fields; anything that is
 *  no colour): the app's own tables say the colour then, as they always have (src/line-colors.ts). */
export function engineLineColor(line: object | null | undefined): { color?: string; textColor?: string } {
  const l = (line || {}) as { color?: unknown; textColor?: unknown };
  const hex = (v: unknown) => (typeof v === 'string' && /^#?[0-9a-f]{6}$/i.test(v.trim()) ? '#' + v.trim().replace('#', '').toUpperCase() : '');
  const color = hex(l.color), textColor = hex(l.textColor);
  return color ? (textColor ? { color, textColor } : { color }) : {};
}
/** Every point of a path (the API's encoded polyline: src/polyline.ts), [longitude, latitude]. */
export const lls = (path: string | null | undefined): LngLat[] => decodePath(path);
/** Points ([longitude, latitude]) as a path of the API. */
export const pathOf = encodePath;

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
