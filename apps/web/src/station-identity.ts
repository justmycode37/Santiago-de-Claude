import { rulesNow } from './rules.ts';

type Platform = { key: string; num: string; sectors: string; keys: string[] };
const platforms = new Map<string, Platform>();

// Station meshes and maps reuse the same few references. Never cache a
// missing answer while the local rules are still loading.
function platform(label: string) {
  const known = platforms.get(label);
  if (known) return known;
  const answer = rulesNow()?.<Platform>('identity', { platform: label });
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
export const splitQuay = (label = '', sectors = '') =>
  rulesNow()?.<{ num: string; sectors: string }>('identity', { quay: [label, sectors] }) ?? { num: label, sectors };
export const samePlatform = (a: string, b: string) => rulesNow()?.<boolean>('identity', { same: [a, b] }) ?? false;
export const platformGroups = (keys: string[]) =>
  rulesNow()?.<{ key: string; indices: number[] }[]>('board', { platforms: { keys } }) ?? [];
export const platformChanged = (was?: string | null, now?: string | null) =>
  rulesNow()?.<boolean>('identity', { changed: [was ?? '', now ?? ''] }) ?? false;

export const uicOf = (...ids: (string | null | undefined)[]) =>
  rulesNow()?.<string | null>('identity', { uic: ids.filter((id) => id != null) }) ?? null;
export const stationIdOf = (uic: string | number) =>
  rulesNow()?.<string[]>('identity', { stationIds: String(uic) })[0] ?? null;
export const stationCandidates = (id: string) => rulesNow()?.<string[]>('identity', { candidates: id }) ?? [id];
export const ticketNumber = (id: string | null | undefined) =>
  rulesNow()?.<string | null>('identity', { ticket: id ?? '' });
