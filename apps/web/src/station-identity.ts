import { rulesNow, type Rules } from './rules.ts';
import * as Identity from './identity-wire.ts';

function read<T, R>(query: (ask: Rules, input: T) => R, input: NoInfer<T>) {
  const ask = rulesNow();
  return ask && query(ask, input);
}
const platforms = new Map<string, Identity.Platform>();

// Station meshes and maps reuse the same few references. Never cache a
// missing answer while the local rules are still loading.
function platform(label: string) {
  const known = platforms.get(label);
  if (known) return known;
  const answer = read(Identity.platform, label);
  if (answer) {
    if (platforms.size >= 512) platforms.clear();
    platforms.set(label, answer);
  }
  return answer;
}

export const platformKey = (p: string | number | null | undefined) => platform(String(p ?? ''))?.key ?? '';
export function signMatches(label: string, ref?: string) {
  return !!ref && !!platform(label)?.keys.includes(platformKey(ref));
}
export function splitPlatform(p: string | null | undefined) {
  const { num, sectors } = platform(p ?? '') ?? { num: p ?? '', sectors: '' };
  return { num, sectors };
}
export const splitQuay = (label = '', sectors = '') => read(Identity.quay, [label, sectors]) ?? { num: label, sectors };
export const samePlatform = (a: string, b: string) => read(Identity.same, [a, b]) ?? false;
export const platformGroups = (keys: string[]) =>
  rulesNow()?.<{ key: string; indices: number[] }[]>('board', { platforms: { keys } }) ?? [];
export const platformChanged = (was?: string | null, now?: string | null) =>
  read(Identity.changed, [was ?? '', now ?? '']) ?? false;

/** What the signs call a level of a station, or a place on the stairs between two. */
export const floorNumber = (levels: { id: number; number?: number }[], id: number) =>
  read(Identity.floorNumbers, { floors: levels.map(({ id, number = id }) => ({ id, number })), at: [id] })?.[0] ?? id;

export const uicOf = (...ids: (string | null | undefined)[]) =>
  read(
    Identity.uic,
    ids.filter((id) => id != null),
  ) ?? null;
export const stationIdOf = (uic: string | number) => read(Identity.stationIds, String(uic))?.[0] ?? null;
export const stationCandidates = (id: string) => read(Identity.candidates, id) ?? [id];
export const ticketNumber = (id: string | null | undefined) => read(Identity.ticket, id ?? '');
