// ---------- A stop the base map shows by name only, as the engine's station ----------
// Inside Switzerland the base map's stops carry the station's number. Beyond the border the base map is
// OpenStreetMap's (src/map-outside.ts): a stop there has a name and a place and no id the engine knows. A tap on
// one is answered by asking the engine's search for that name around that place and taking the nearest station of
// the stop's kind whose name is the stop's (docs/dach/contracts.md, "A tap on a stop of the base map"). Pure: the
// search is the caller's (src/app/platforms.ts); here is what to ask and which answer to take.
import { distM } from './geo.ts';
import { Mode } from './gen/kante/v1/engine_api.js';

/** A stop as the base map shows it. cls, sub: OpenMapTiles' class and subclass of it ("railway" and "station",
 *  "halt", "tram_stop" or "subway"; "bus" and "bus_stop"); '' or left out: not said. */
export interface NamedStop { name: string; ll: readonly [lng: number, lat: number]; cls?: string; sub?: string }
/** A station of the engine's answer (Place: kind STATION). modes: what stops there (Place.modes); left out or
 *  empty: not said. */
export interface StationHit { id: string; name: string; ll: readonly [lng: number, lat: number]; modes?: readonly Mode[] }

/** How far from the map's stop the engine's station may be when their names agree: a station's symbol sits on its
 *  building, the engine's place of it on its tracks' middle (Berlin Hbf: 150 m; München Hbf: 250 m). */
export const RESOLVE_M = 400;
/** … and when they do not (the map says "ZOB", the timetable "Busbahnhof"): only what is at the same spot. */
export const SAME_SPOT_M = 40;

/** What to ask the engine's search: the name, around the place, inside the box that reaches RESOLVE_M from it. */
export function stopSearch(stop: NamedStop): { q: string; near: readonly [number, number]; box: [w: number, s: number, e: number, n: number]; limit: number } {
  const dLat = RESOLVE_M / 111_320, dLng = dLat / Math.max(0.2, Math.cos((stop.ll[1] * Math.PI) / 180));
  return { q: stop.name.trim().slice(0, 80), near: stop.ll, box: [stop.ll[0] - dLng, stop.ll[1] - dLat, stop.ll[0] + dLng, stop.ll[1] + dLat], limit: 12 };
}

// What two spellings of one stop's name differ by: a station's short forms, a street's, and what says which kind of
// stop it is (the map names a tram stop "Hauptbahnhof", the timetable "Hauptbahnhof (Tram)").
const WORDS: Record<string, string[]> = { hbf: ['haupt', 'bahnhof'], bf: ['bahnhof'], bhf: ['bahnhof'], str: ['strasse'], st: ['sankt'] };
/** Marks of the kind of stop, and of the network, that one of the two leaves out. */
const NOISE = new Set(['s', 'u', 'tram', 'bus', 'sbahn', 'ubahn', 'bahn', 'zob']);
/** Words that say which place it is: a name that has one more of them than another is another place's ("Rathaus" and
 *  "Rathausstrasse", "Bahnhof" and "Hauptbahnhof", "Hauptbahnhof" and "Hauptbahnhof tief"). */
const DEFINING = new Set(['strasse', 'platz', 'weg', 'gasse', 'allee', 'bahnhof', 'haupt', 'ost', 'west', 'nord', 'sud', 'mitte', 'tief', 'alt', 'neu']);
/** A name as its words: lower case, without accents, "ß" as "ss", short forms written out, "-strasse" and
 *  "-bahnhof" apart (they are what the short forms stand for). */
export function nameWords(name: string): string[] {
  const folded = name.toLowerCase().normalize('NFD').replace(/[̀-ͯ]/g, '').replace(/ß/g, 'ss')
    .replace(/([a-z])str\.(?=[^a-z]|$)/g, '$1 strasse').replace(/([a-z])strasse\b/g, '$1 strasse').replace(/([a-z])bahnhof\b/g, '$1 bahnhof').replace(/([a-z]{3})(hbf|bf)\b/g, '$1 $2');
  return folded.split(/[^a-z0-9]+/).filter(Boolean).flatMap((w) => WORDS[w] ?? [w]);
}
/** A name's words that tell (the marks of the kind of stop count for nothing; `station`: neither does "Bahnhof",
 *  between a railway station of the map and one of the timetable, which both are that). */
function told(name: string, station = false): Set<string> {
  const all = nameWords(name), kept = all.filter((w) => !NOISE.has(w) && !(station && w === 'bahnhof'));
  return new Set(kept.length ? kept : all);
}
/** Whether two names are one stop's: the words of the one that says less are all among the other's, and what the
 *  other says more is where it is, not which place ("Hauptbahnhof" and "Berlin, Hauptbahnhof", "Bahnhof" and
 *  "Konstanz, Bahnhof"; not "Konstanz" and "Konstanz, Bahnhof", the station and the bus stop before it). Marks of the
 *  kind of stop count for nothing. `station`: both are railway stations (the map's "Konstanz" and the timetable's
 *  "Konstanz Bahnhof" are one then; "Bahnhof" and "Hauptbahnhof" still two). */
export function sameName(a: string, b: string, station = false): boolean {
  const same = (x: Set<string>, y: Set<string>) => {
    if (!x.size || !y.size) return false;
    const [few, many] = x.size <= y.size ? [x, y] : [y, x];
    return [...few].every((w) => many.has(w)) && ![...many].some((w) => !few.has(w) && DEFINING.has(w));
  };
  return same(told(a), told(b)) || (station && same(told(a, true), told(b, true)));
}
/** Whether the station's name is the stop's with nothing after it: the same, or with where it is in front ("Wien
 *  Hauptbahnhof" for the map's "Hauptbahnhof"; not "Konstanz Hafen" for "Konstanz", which is another place there). */
const endsWithName = (stop: string, station: string) => { const x = [...told(stop)], y = [...told(station)]; return x.length <= y.length && x.every((w, i) => y[y.length - x.length + i] === w); };

const RAILWAY: readonly Mode[] = [Mode.RAIL, Mode.RACK];
/** What stops at a stop of the map, as the engine's modes: by OpenMapTiles' class and subclass of it. A station of
 *  the map may be an underground one, a tram stop a light rail's. Empty: the map does not say. */
export function stopModes(stop: NamedStop): readonly Mode[] {
  if (stop.cls === 'bus') return [Mode.BUS, Mode.ON_DEMAND];
  if (stop.cls !== 'railway') return [];
  if (stop.sub === 'tram_stop') return [Mode.TRAM, Mode.METRO];
  if (stop.sub === 'subway') return [Mode.METRO, Mode.TRAM, Mode.RAIL];
  return stop.sub === 'station' || stop.sub === 'halt' ? [...RAILWAY, Mode.METRO, Mode.FUNICULAR] : [];
}

/**
 * The engine's station for the map's stop, of those within RESOLVE_M, the nearest first:
 * 1. one of the stop's kind (a station where what the map's symbol says stops there does stop; a station that does
 *    not say what stops there is of every kind) whose name is the stop's: the map's "Konstanz", a railway station,
 *    is the timetable's "Konstanz Bahnhof" and neither the pier "Konstanz Hafen" nor the bus stop "Konstanz, Bahnhof";
 * 2. one of the stop's kind at the very spot, whatever its name (the map says "ZOB", the timetable "Busbahnhof");
 * 3. one of another kind whose name is the stop's and says no more after it (a tram stop "Hauptbahnhof" of the map
 *    where the timetable has the station "Wien Hauptbahnhof" alone), or at the very spot.
 * null when the engine has none of these there.
 */
export function pickStation<T extends StationHit>(stop: NamedStop, stations: readonly T[]): T | null {
  const want = stopModes(stop), station = stop.cls === 'railway' && (stop.sub === 'station' || stop.sub === 'halt');
  const near = stations.map((s) => ({ s, d: distM(stop.ll as [number, number], s.ll as [number, number]) })).filter((x) => x.d <= RESOLVE_M).sort((a, b) => a.d - b.d);
  const ofKind = near.filter((x) => !want.length || !x.s.modes?.length || x.s.modes.some((m) => want.includes(m)));
  const rail = (s: T) => station && !!s.modes?.some((m) => RAILWAY.includes(m));
  return (ofKind.find((x) => sameName(stop.name, x.s.name, rail(x.s))) ?? ofKind.find((x) => x.d <= SAME_SPOT_M)
    ?? near.find((x) => endsWithName(stop.name, x.s.name)) ?? near.find((x) => x.d <= SAME_SPOT_M))?.s ?? null;
}
