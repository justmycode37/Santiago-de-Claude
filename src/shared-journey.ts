import type { JourneyDest } from './app/state.ts';
import type { JourneyQuery } from './app/time-picker.ts';
import { swissParts } from './swiss-time.ts';
import { TimeMode, coord as posOf, ll, type PlanOptionsSchema, type SharedJourney as SharedMessage, type SharedJourneySchema } from './kante-api.ts';
import type { MessageInitShape } from '@bufbuild/protobuf';

export type SharedOptions = MessageInitShape<typeof PlanOptionsSchema>;

export interface SharedJourney {
  from: JourneyDest;
  to: JourneyDest;
  mode: JourneyQuery['mode'];
  at: number;
  rides: string;
  description?: string;
  options?: SharedOptions;
  core?: string;
}

export const shareId = (hash: string) => /^#s=([0-9A-Za-z]{10})$/.exec(hash)?.[1] || null;

export function linkPage(href: string, appUrl?: unknown): string {
  if (typeof appUrl !== 'string' || !/^https?:\/\//i.test(appUrl)) return href;
  try { return new URL(appUrl).href; } catch { return href; }
}

export function shortShareUrl(page: string, app: string, engine: string, id: string): string {
  const url = new URL(page);
  if (url.origin + url.pathname === app) return `${engine}/s/${id}`;
  url.hash = 's=' + id;
  return url.href;
}

export function shareRecord(s: SharedJourney): MessageInitShape<typeof SharedJourneySchema> {
  const end = (e: JourneyDest) => ({ title: e.title, subtitle: e.subtitle, kanteId: e.kanteId, pos: posOf(e.lngLat) });
  return {
    from: end(s.from), to: end(s.to), mode: s.mode === 'arr' ? TimeMode.ARRIVE : TimeMode.DEPART,
    at: s.at, rides: s.rides, description: s.description || '', options: s.options, core: s.core || undefined,
  };
}

export function sharedFromRecord(m: SharedMessage | null | undefined): SharedJourney | null {
  if (!m?.from || !m.to) return null;
  const end = (e: NonNullable<SharedMessage['from']>): JourneyDest => ({ title: e.title, subtitle: e.subtitle, kanteId: e.kanteId, lngLat: ll(e.pos) });
  const mode = m.mode === TimeMode.ARRIVE ? 'arr' : m.mode === TimeMode.DEPART ? 'dep' : null;
  return valid({
    from: end(m.from), to: end(m.to), mode: mode as SharedJourney['mode'], at: m.at, rides: m.rides,
    description: m.description || undefined, options: m.options, core: m.core,
  });
}

export const sameRides = (rides: string, shared: string) => (shared.includes('|') ? rides === shared : ridesKey(rides) === shared);

export function makesRides(rides: string, shared: string) {
  if (sameRides(rides, shared)) return true;
  if (!shared.includes('|')) return false;
  const have = rides.split(' ');
  let at = 0;
  for (const r of shared.split(' ')) {
    at = have.indexOf(r, at);
    if (at < 0) return false;
    at++;
  }
  return true;
}

export function ridesKey(rides: string): string {
  if (!rides) return '';
  let h = 0x811c9dc5;
  for (let i = 0; i < rides.length; i++) h = Math.imul(h ^ rides.charCodeAt(i), 0x01000193);
  return (h >>> 0).toString(36);
}

const endpoint = ({ title, lngLat, kanteId, subtitle }: JourneyDest): JourneyDest => ({ title, lngLat, kanteId, subtitle: withoutDistance(subtitle) });

export function withoutDistance(sub: string | undefined): string | undefined {
  if (sub == null) return sub;
  return sub.split(' · ').filter((p) => !/^\d+(?:[.,']\d+)*\s?k?m$/.test(p.trim())).join(' · ') || undefined;
}

const SEP = '~';
const enc = (s: string | undefined) => encodeURIComponent(s || '').replace(/%2C/g, ',').replace(/%3A/g, ':').replace(/%2F/g, '/').replace(/%20/g, '+').replace(/~/g, '%7E');
const dec = (s: string) => decodeURIComponent(s.replace(/\+/g, ' '));
const coord = (n: number) => String(Math.round(n * 1e6) / 1e6);
const opt = (s: string) => s || undefined;

export function sharedJourneyUrl(page: string, shared: SharedJourney): string {
  const url = new URL(page);
  url.search = '';
  const { from, to } = shared;
  url.hash = 'r=' + [
    (shared.mode === 'arr' ? 'a' : 'd') + shared.at.toString(36),
    enc(shared.rides.includes('|') ? ridesKey(shared.rides) : shared.rides),
    enc(from.title), enc(withoutDistance(from.subtitle)),
    enc(to.title), enc(withoutDistance(to.subtitle)), enc(to.kanteId?.startsWith('st:') ? to.kanteId : ''),
    ...[...from.lngLat, ...to.lngLat].map(coord),
  ].join(SEP);
  return url.href;
}

function validEnd(end: JourneyDest | null): boolean {
  return !!end && typeof end.title === 'string' && !!end.title.trim()
    && Array.isArray(end.lngLat) && end.lngLat.length === 2 && end.lngLat.every(Number.isFinite)
    && Math.abs(end.lngLat[0]) <= 180 && Math.abs(end.lngLat[1]) <= 90
    && (end.subtitle === undefined || typeof end.subtitle === 'string')
    && (end.kanteId === undefined || typeof end.kanteId === 'string');
}

export function valid(s: SharedJourney): SharedJourney | null {
  if (!validEnd(s.from) || !validEnd(s.to) || (s.mode !== 'dep' && s.mode !== 'arr')
    || !Number.isSafeInteger(s.at) || !Number.isFinite(new Date(s.at * 1000).getTime()) || typeof s.rides !== 'string'
    || (s.description !== undefined && typeof s.description !== 'string')
    || (s.options !== undefined && (!s.options || typeof s.options !== 'object' || Array.isArray(s.options)))
    || (s.core !== undefined && typeof s.core !== 'string')) return null;
  return {
    from: endpoint(s.from), to: endpoint(s.to), mode: s.mode, at: s.at, rides: s.rides,
    description: s.description || undefined, options: s.options, core: s.core || undefined,
  };
}

function readShort(body: string): SharedJourney | null {
  const f = body.split(SEP);
  if (f.length !== 11 || !/^[da][0-9a-z]+$/.test(f[0]) || !/^[0-9a-z]*$/.test(f[1])) return null;
  const [flng, flat, tlng, tlat] = f.slice(7).map((c) => (/^-?\d+(\.\d+)?$/.test(c) ? Number(c) : NaN));
  return valid({
    from: { title: dec(f[2]), subtitle: opt(dec(f[3])), lngLat: [flng, flat] },
    to: { title: dec(f[4]), subtitle: opt(dec(f[5])), kanteId: opt(dec(f[6])), lngLat: [tlng, tlat] },
    mode: f[0][0] === 'a' ? 'arr' : 'dep', at: parseInt(f[0].slice(1), 36), rides: f[1],
  });
}

export function readSharedJourney(hash: string): SharedJourney | null {
  try {
    if (hash.startsWith('#r=')) return readShort(hash.slice(3));
    if (hash.startsWith('#journey=')) return valid(JSON.parse(decodeURIComponent(hash.slice(9))) as SharedJourney);
  } catch { /* ignore malformed hash */ }
  return null;
}

export function sharedQuery(s: SharedJourney, shiftMin = 0): JourneyQuery {
  const at = s.mode === 'arr' ? s.at + shiftMin * 60 : s.at - shiftMin * 60;
  const ms = (s.mode === 'arr' ? Math.ceil(at / 60) : Math.floor(at / 60)) * 60000;
  const { date, time } = swissParts(ms);
  return { mode: s.mode, date, time, at: ms };
}
