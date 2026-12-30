import { swissParts } from './swiss-time.ts';
import { rulesNow } from './rules.ts';
import { sameEnds } from './geo.ts';
export { sameEnds };
export interface JourneyDest {
  title: string;
  subtitle?: string;
  lngLat: LngLat;
  origin?: string;
  kanteId?: string;
  own?: JourneyDest;
}
/** `next`: the via after it, so that whatever passes a via on passes them all. */
export interface JourneyVia extends JourneyDest {
  stayS: number;
  next?: JourneyVia;
}
/** As many as the engine takes (MAX_VIA), and the longest they may be stayed at together. */
export const MAX_VIAS = 3,
  MAX_STAY_S = 43200;
/** This via and those after it, each with its own `next`. */
export const viasOf = (via: JourneyVia | null | undefined): JourneyVia[] => (via ? [via, ...viasOf(via.next)] : []);
export const chainVias = (vias: readonly JourneyVia[]) =>
  vias.reduceRight<JourneyVia | null>((next, { next: _, ...v }) => (next ? { ...v, next } : v), null);
/** No via in `now` that `was` did not have. */
export const viasKept = (now: JourneyVia | null, was: JourneyVia | null) =>
  viasOf(now).every((v) => viasOf(was).some((w) => v === w || sameEnds(v, w)));
export interface SharedJourney {
  from: JourneyDest;
  to: JourneyDest;
  mode: 'dep' | 'arr';
  at: number;
  /** As `ridesOf` names them; "" on foot. */
  rides: string;
  description?: string;
  via?: JourneyVia;
}
export function linkPage(href: string, appUrl?: unknown): string {
  try {
    return typeof appUrl === 'string' && /^https?:\/\//i.test(appUrl) ? new URL(appUrl).href : href;
  } catch {
    return href;
  }
}
export const senders = (title: string) => title === 'Your location' || title === 'Map centre';
/** `s` for whoever opens it, to whom "Your location" is their own: the stop it boards or gets off at instead, if given. */
export const namedForAll = (s: SharedJourney, board?: JourneyDest, alight?: JourneyDest): SharedJourney => ({
  ...s,
  ...(senders(s.from.title) && { from: board || { ...s.from, title: 'Shared start' } }),
  ...(senders(s.to.title) && { to: alight || { ...s.to, title: 'Shared destination' } }),
});
/** A trip as the rules write it into a link and read it out of one (docs/shared-trips.md). */
export interface LinkEnd {
  id?: string;
  lat?: number;
  lon?: number;
  title?: string;
}
export interface LinkTrip {
  from: LinkEnd;
  to: LinkEnd;
  via: (LinkEnd & { stay: number })[];
  /** null: a link of before December 2026 does not say which. */
  rides: string | null;
  at: number;
  arrive_by: boolean;
}
const linkEnd = ({ kanteId: id, lngLat: [lon, lat] }: JourneyDest): LinkEnd =>
  id?.startsWith('st:') ? { id } : { lat, lon };
/** The trip of it as the rules take it. */
export const linkTrip = (s: SharedJourney) => ({
  from: linkEnd(s.from),
  to: linkEnd(s.to),
  via: viasOf(s.via).map((v) => ({ ...linkEnd(v), stay: Math.round(v.stayS) })),
  rides: s.rides,
  at: Math.floor(s.at),
});
/** What stands after the "#" of its link. Null: it cannot be said in one, or the rules are not loaded. */
export const linkOf = (s: SharedJourney): string | null =>
  rulesNow()?.('share', { write: { trip: linkTrip(s) } }) ?? null;
export const withoutDistance = (sub: string | undefined): string | undefined =>
  sub == null
    ? sub
    : sub
        .split(' · ')
        .filter((p) => !/^\d+(?:[.,']\d+)*\s?k?m$/.test(p.trim()))
        .join(' · ') || undefined;
const endpoint = ({ title, lngLat, kanteId, subtitle }: JourneyDest): JourneyDest => ({
  title,
  lngLat,
  kanteId,
  subtitle: withoutDistance(subtitle),
});
const validEnd = (end: JourneyDest | null) =>
  !!end &&
  typeof end.title === 'string' &&
  !!end.title.trim() &&
  Array.isArray(end.lngLat) &&
  end.lngLat.length === 2 &&
  end.lngLat.every(Number.isFinite) &&
  Math.abs(end.lngLat[0]) <= 180 &&
  Math.abs(end.lngLat[1]) <= 90 &&
  (end.subtitle === undefined || typeof end.subtitle === 'string') &&
  (end.kanteId === undefined || typeof end.kanteId === 'string');
export function valid(s: SharedJourney): SharedJourney | null {
  const vias = viasOf(s.via);
  if (
    !validEnd(s.from) ||
    !validEnd(s.to) ||
    (s.mode !== 'dep' && s.mode !== 'arr') ||
    !Number.isSafeInteger(s.at) ||
    !Number.isFinite(new Date(s.at * 1000).getTime()) ||
    typeof s.rides !== 'string' ||
    (s.description !== undefined && typeof s.description !== 'string') ||
    (s.via !== undefined &&
      !(
        validEnd(s.via) &&
        vias.length <= MAX_VIAS &&
        vias.every((v) => validEnd(v) && Number.isInteger(v.stayS) && v.stayS >= 0) &&
        vias.reduce((sum, v) => sum + v.stayS, 0) <= MAX_STAY_S
      ))
  )
    return null;
  return {
    from: endpoint(s.from),
    to: endpoint(s.to),
    mode: s.mode,
    at: s.at,
    rides: s.rides,
    description: s.description || undefined,
    ...(s.via ? { via: chainVias(vias.map((v) => ({ ...endpoint(v), stayS: v.stayS })))! } : {}),
  };
}
export function sharedQuery(s: SharedJourney): { mode: 'dep' | 'arr'; date: string; time: string; at: number } {
  const at = (s.mode === 'arr' ? Math.ceil(s.at / 60) : Math.floor(s.at / 60)) * 60000,
    { date, time } = swissParts(at);
  return { mode: s.mode, date, time, at };
}
export {
  incomingLink,
  isLink,
  sharedIn,
  sharedPlace,
  withoutShare,
  type Shared,
  type SharedPlace,
} from './incoming.ts';
