import SERVER from '../../../shared/server.json' with { type: 'json' };
import { rulesNow } from './rules.ts';

export interface SharedPlace {
  at?: [number, number];
  name?: string;
  q?: string;
}
export interface Shared {
  title?: string | null;
  text?: string | null;
  url?: string | null;
}
export type IncomingLink =
  | { kind: 'home' | 'work' | 'departures' | 'hikes' }
  | { kind: 'board' | 'recent' | 'saved' | 'savedJourney' | 'search' | 'journey' | 'event' | 'hike'; id: string }
  | { kind: 'skiDay'; id: string; day?: string }
  | { kind: 'settings'; id: 'first' | 'language' | 'addons' | 'privacy' }
  | { kind: 'share'; fields: Shared };

/** The browser has already selected the origin. Read only this page's fragment and search. */
export function incomingLink(hash: string, search = ''): IncomingLink | null {
  if (hash && !hash.startsWith('#')) return null;
  return rulesNow()?.<IncomingLink | null>('incoming', { hash: { hash, search } }) ?? null;
}
export const isLink = (hash: string) => incomingLink(hash)?.kind === 'journey';
export function sharedPlace(fields: Shared): SharedPlace | null {
  const resolve = { fields, site: 'https://justmycode37.github.io/Santiago-de-Claude/', server: SERVER.engine };
  return rulesNow()?.<{ place: SharedPlace | null } | null>('incoming', { resolve })?.place ?? null;
}
export function sharedIn(hash: string, search: string): Shared | null {
  const link = incomingLink(hash, search);
  return link?.kind === 'share' ? link.fields : null;
}
export const withoutShare = (search: string): string =>
  rulesNow()?.<string>('incoming', { withoutShare: search }) ?? search;
