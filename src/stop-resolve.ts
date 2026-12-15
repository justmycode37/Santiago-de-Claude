// Matches nameless OpenMapTiles outside-border stop POIs to engine stations via bounded Search (docs/map-terrain.md).
import { distM } from './geo.ts';
import { Mode } from './gen/kante/v1/engine_api.js';

export interface NamedStop { name: string; ll: readonly [lng: number, lat: number]; cls?: string; sub?: string }
export interface StationHit { id: string; name: string; ll: readonly [lng: number, lat: number]; modes?: readonly Mode[] }

export const RESOLVE_M = 400;
export const SAME_SPOT_M = 40;

export function stopSearch(stop: NamedStop): { q: string; near: readonly [number, number]; box: [number, number, number, number]; limit: number } {
  const dLat = RESOLVE_M / 111_320;
  const dLng = dLat / Math.max(0.2, Math.cos((stop.ll[1] * Math.PI) / 180));
  return {
    q: stop.name.trim().slice(0, 80),
    near: stop.ll,
    box: [stop.ll[0] - dLng, stop.ll[1] - dLat, stop.ll[0] + dLng, stop.ll[1] + dLat],
    limit: 12,
  };
}

const WORDS: Record<string, string[]> = { hbf: ['haupt', 'bahnhof'], bf: ['bahnhof'], bhf: ['bahnhof'], str: ['strasse'], st: ['sankt'] };
const NOISE = new Set(['s', 'u', 'tram', 'bus', 'sbahn', 'ubahn', 'bahn', 'zob']);
const DEFINING = new Set(['strasse', 'platz', 'weg', 'gasse', 'allee', 'bahnhof', 'haupt', 'ost', 'west', 'nord', 'sud', 'mitte', 'tief', 'alt', 'neu']);
const RAILWAY: readonly Mode[] = [Mode.RAIL, Mode.RACK];

export function nameWords(name: string): string[] {
  return name.toLowerCase().normalize('NFD').replace(/[\u0300-\u036f]/g, '').replace(/ß/g, 'ss')
    .replace(/([a-z])str\.(?=[^a-z]|$)/g, '$1 strasse')
    .replace(/([a-z])strasse\b/g, '$1 strasse')
    .replace(/([a-z])bahnhof\b/g, '$1 bahnhof')
    .replace(/([a-z]{3})(hbf|bf)\b/g, '$1 $2')
    .split(/[^a-z0-9]+/).filter(Boolean).flatMap((w) => WORDS[w] ?? [w]);
}

function told(name: string, station = false): Set<string> {
  const all = nameWords(name);
  const kept = all.filter((w) => !NOISE.has(w) && !(station && w === 'bahnhof'));
  return new Set(kept.length ? kept : all);
}

export function sameName(a: string, b: string, station = false): boolean {
  const eq = (x: Set<string>, y: Set<string>) => {
    if (!x.size || !y.size) return false;
    const [few, many] = x.size <= y.size ? [x, y] : [y, x];
    return [...few].every((w) => many.has(w)) && ![...many].some((w) => !few.has(w) && DEFINING.has(w));
  };
  return eq(told(a), told(b)) || (station && eq(told(a, true), told(b, true)));
}

function endsWithName(stop: string, station: string): boolean {
  const x = [...told(stop)];
  const y = [...told(station)];
  return x.length <= y.length && x.every((w, i) => y[y.length - x.length + i] === w);
}

export function stopModes(stop: NamedStop): readonly Mode[] {
  if (stop.cls === 'bus') return [Mode.BUS, Mode.ON_DEMAND];
  if (stop.cls !== 'railway') return [];
  if (stop.sub === 'tram_stop') return [Mode.TRAM, Mode.METRO];
  if (stop.sub === 'subway') return [Mode.METRO, Mode.TRAM, Mode.RAIL];
  return stop.sub === 'station' || stop.sub === 'halt' ? [...RAILWAY, Mode.METRO, Mode.FUNICULAR] : [];
}

export function pickStation<T extends StationHit>(stop: NamedStop, stations: readonly T[]): T | null {
  const want = stopModes(stop);
  const station = stop.cls === 'railway' && (stop.sub === 'station' || stop.sub === 'halt');
  const near = stations
    .map((s) => ({ s, d: distM(stop.ll as [number, number], s.ll as [number, number]) }))
    .filter((x) => x.d <= RESOLVE_M)
    .sort((a, b) => a.d - b.d);
  const ofKind = near.filter((x) => !want.length || !x.s.modes?.length || x.s.modes.some((m) => want.includes(m)));
  const rail = (s: T) => station && !!s.modes?.some((m) => RAILWAY.includes(m));
  return (ofKind.find((x) => sameName(stop.name, x.s.name, rail(x.s)))
    ?? ofKind.find((x) => x.d <= SAME_SPOT_M)
    ?? near.find((x) => endsWithName(stop.name, x.s.name))
    ?? near.find((x) => x.d <= SAME_SPOT_M))?.s ?? null;
}
