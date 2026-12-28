import { swissParts } from './swiss-time.ts';
import {
  TimeMode,
  coord as posOf,
  ll,
  type PlanOptionsSchema,
  type SharedJourney as SharedMessage,
  type SharedJourneySchema,
} from './kante-api.ts';
import type { MessageInitShape } from '@bufbuild/protobuf';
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
export type SharedOptions = MessageInitShape<typeof PlanOptionsSchema>;
export interface SharedJourney {
  from: JourneyDest;
  to: JourneyDest;
  mode: 'dep' | 'arr';
  at: number;
  rides: string;
  description?: string;
  options?: SharedOptions;
  core?: string;
  via?: JourneyVia;
}
export const shareId = (hash: string) => /^#s=([0-9A-Za-z]{10})$/.exec(hash)?.[1] || null;
export function linkPage(href: string, appUrl?: unknown): string {
  try {
    return typeof appUrl === 'string' && /^https?:\/\//i.test(appUrl) ? new URL(appUrl).href : href;
  } catch {
    return href;
  }
}
export const shortShareUrl = (page: string, app: string, engine: string, id: string): string =>
  ((url) => (url.origin + url.pathname === app ? `${engine}/s/${id}` : Object.assign(url, { hash: 's=' + id }).href))(
    new URL(page),
  );
const senders = (title: string) => title === 'Your location' || title === 'Map centre';
/** `s` for whoever opens it, to whom "Your location" is their own: the stop it boards or gets off at instead, if given. */
export const namedForAll = (s: SharedJourney, board?: JourneyDest, alight?: JourneyDest): SharedJourney => ({
  ...s,
  ...(senders(s.from.title) && { from: board || { ...s.from, title: 'Shared start' } }),
  ...(senders(s.to.title) && { to: alight || { ...s.to, title: 'Shared destination' } }),
});
const recordEnd = (e: JourneyDest) => ({
  title: e.title,
  subtitle: e.subtitle,
  kanteId: e.kanteId,
  pos: posOf(e.lngLat),
});
export const shareRecord = (s: SharedJourney): MessageInitShape<typeof SharedJourneySchema> => ({
  from: recordEnd(s.from),
  to: recordEnd(s.to),
  mode: s.mode === 'arr' ? TimeMode.ARRIVE : TimeMode.DEPART,
  at: s.at,
  rides: s.rides,
  description: s.description || '',
  options: s.options,
  core: s.core || undefined,
  via: s.via && recordEnd(s.via),
  viaStayS: s.via?.stayS || 0,
});
export function sharedFromRecord(m: SharedMessage | null | undefined): SharedJourney | null {
  if (!m?.from || !m.to) return null;
  const end = (e: NonNullable<SharedMessage['from']>): JourneyDest => ({
    title: e.title,
    subtitle: e.subtitle,
    kanteId: e.kanteId,
    lngLat: ll(e.pos),
  });
  return valid({
    from: end(m.from),
    to: end(m.to),
    mode: (m.mode === TimeMode.ARRIVE ? 'arr' : m.mode === TimeMode.DEPART ? 'dep' : null) as SharedJourney['mode'],
    at: m.at,
    rides: m.rides,
    description: m.description || undefined,
    options: m.options,
    core: m.core,
    via: m.via && ({ ...end(m.via), stayS: m.viaStayS } as JourneyVia),
  });
}
export const sameRides = (rides: string, shared: string) =>
  shared.includes('|') ? rides === shared : ridesKey(rides) === shared;
export function makesRides(rides: string, shared: string) {
  if (sameRides(rides, shared)) return true;
  if (!shared.includes('|')) return false;
  const have = rides.split(' ');
  let at = 0;
  return shared.split(' ').every((r) => (at = have.indexOf(r, at)) >= 0 && ++at > 0);
}
export function ridesKey(rides: string): string {
  if (!rides) return '';
  let h = 0x811c9dc5;
  for (let i = 0; i < rides.length; i++) h = Math.imul(h ^ rides.charCodeAt(i), 0x01000193);
  return (h >>> 0).toString(36);
}
export const withoutDistance = (sub: string | undefined): string | undefined =>
  sub == null
    ? sub
    : sub
        .split(' · ')
        .filter((p) => !/^\d+(?:[.,']\d+)*\s?k?m$/.test(p.trim()))
        .join(' · ') || undefined;
const SEP = '~',
  coord = (n: number) => String(Math.round(n * 1e6) / 1e6),
  dec = (s: string) => decodeURIComponent(s.replace(/\+/g, ' '));
const endpoint = ({ title, lngLat, kanteId, subtitle }: JourneyDest): JourneyDest => ({
  title,
  lngLat,
  kanteId,
  subtitle: withoutDistance(subtitle),
});
const enc = (s: string | undefined) =>
  encodeURIComponent(s || '')
    .replace(/%2C/g, ',')
    .replace(/%3A/g, ':')
    .replace(/%2F/g, '/')
    .replace(/%20/g, '+')
    .replace(/~/g, '%7E');
const stId = (id: string | undefined) => (id?.startsWith('st:') ? id : '');
export function sharedJourneyUrl(page: string, shared: SharedJourney): string {
  const { from, to, via } = shared,
    put = <T extends JourneyDest>(e: T): T => ({ ...e, lngLat: e.lngLat.map((n) => Number(coord(n))) as LngLat });
  const sent = put(from),
    bare = { ...sent, kanteId: undefined };
  const vias = viasOf(via),
    fromId =
      stId(from.kanteId) && [to, ...vias].some((e) => !!e && !sameEnds(put(e), sent) && sameEnds(put(e), bare))
        ? [enc(from.kanteId)]
        : [];
  const fields = [
    (shared.mode === 'arr' ? 'a' : 'd') + shared.at.toString(36),
    enc(shared.rides.includes('|') ? ridesKey(shared.rides) : shared.rides),
    enc(from.title),
    enc(withoutDistance(from.subtitle)),
    enc(to.title),
    enc(withoutDistance(to.subtitle)),
    enc(stId(to.kanteId)),
    ...fromId,
    ...[...from.lngLat, ...to.lngLat].map(coord),
    ...vias.flatMap((v) => [enc(v.title), enc(stId(v.kanteId)), v.stayS.toString(36), ...v.lngLat.map(coord)]),
  ];
  return Object.assign(new URL(page), { search: '', hash: 'r=' + fields.join(SEP) }).href;
}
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
    (s.core !== undefined && typeof s.core !== 'string') ||
    (s.options !== undefined && (!s.options || typeof s.options !== 'object' || Array.isArray(s.options))) ||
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
    options: s.options,
    core: s.core || undefined,
    ...(s.via ? { via: chainVias(vias.map((v) => ({ ...endpoint(v), stayS: v.stayS })))! } : {}),
  };
}
function readShort(body: string): SharedJourney | null {
  const f = (body.includes(SEP) ? body : body.replace(/%7E/gi, SEP)).split(SEP),
    fromId = f.length > 11 && f.length % 5 === 2 ? dec(f.splice(7, 1)[0]) : undefined;
  if (
    (fromId !== undefined && !fromId.startsWith('st:')) ||
    f.length < 11 ||
    f.length % 5 !== 1 ||
    !/^[da][0-9a-z]+$/.test(f[0]) ||
    !/^[0-9a-z]*$/.test(f[1])
  )
    return null;
  const num = (c: string) => (/^-?\d+(\.\d+)?$/.test(c) ? Number(c) : NaN),
    [flng, flat, tlng, tlat] = f.slice(7).map(num);
  const vias = Array.from(
    { length: (f.length - 11) / 5 },
    (_, i): JourneyVia =>
      (([title, id, stay, lng, lat]) => ({
        title: dec(title),
        kanteId: dec(id) || undefined,
        stayS: /^[0-9a-z]+$/.test(stay) ? parseInt(stay, 36) : NaN,
        lngLat: [num(lng), num(lat)],
      }))(f.slice(11 + 5 * i)),
  );
  return valid({
    from: { title: dec(f[2]), subtitle: dec(f[3]) || undefined, kanteId: fromId, lngLat: [flng, flat] },
    to: { title: dec(f[4]), subtitle: dec(f[5]) || undefined, kanteId: dec(f[6]) || undefined, lngLat: [tlng, tlat] },
    mode: f[0][0] === 'a' ? 'arr' : 'dep',
    at: parseInt(f[0].slice(1), 36),
    rides: f[1],
    ...(vias.length ? { via: chainVias(vias)! } : {}),
  });
}
export function readSharedJourney(hash: string): SharedJourney | null {
  try {
    return hash.startsWith('#r=')
      ? readShort(hash.slice(3))
      : hash.startsWith('#journey=')
        ? valid(JSON.parse(decodeURIComponent(hash.slice(9))) as SharedJourney)
        : null;
  } catch {
    return null;
  }
}
export function sharedQuery(
  s: SharedJourney,
  shiftMin = 0,
): { mode: 'dep' | 'arr'; date: string; time: string; at: number } {
  const at = s.at + (s.mode === 'arr' ? 1 : -1) * shiftMin * 60,
    ms = (s.mode === 'arr' ? Math.ceil(at / 60) : Math.floor(at / 60)) * 60000;
  const { date, time } = swissParts(ms);
  return { mode: s.mode, date, time, at: ms };
}
// Parser for shared places (geo: links, map URLs, coordinates, DMS, and Swiss addresses).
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
const MAX_Q = 120,
  MAX_FIELD = 4000,
  FIELDS = ['title', 'text', 'url'] as const;
const num = '(-?\\d{1,3}(?:\\.\\d+)?)',
  decNum = '(-?\\d{1,3}\\.\\d+)',
  END = '(?![\\d.])(?=\\s*(?:$|[,&#/;?(]))';
const GEO = new RegExp(`geo:${num},${num}[^?\\s]*(?:\\?([^\\n]*))?`, 'i');
const LINK_AT = new RegExp(
  `[?&](?:q|ll|query|destination|daddr|center|coordinate|pin)=(?:loc:\\s*)?${decNum}(?:\\s*,\\s*|\\s+)${decNum}${END}`,
  'i',
);
const PIN_AT = /!3d(-?\d{1,3}\.\d+)!4d(-?\d{1,3}\.\d+)(?![\d.])/,
  VIEW_AT = new RegExp(`@${decNum},\\s*${decNum}${END}`),
  SEARCH_LINK = /\/maps\/search\//i;
const OSM_AT = new RegExp(
  `#map=\\d{1,2}(?:\\.\\d+)?/${decNum}/${decNum}${END}|[?&]m?lat=${decNum}&m?(?:lon|lng)=${decNum}${END}`,
  'i',
);
const LINK_NAMES = [/[?&]name=([^&#\s]+)/i, /\/maps\/place\/([^/@?#\s]+)/i, /[?&](?:q|query)=([^&#\s]+)/i];
const LINK_Q = /[?&](?:q|query|destination|daddr|address)=([^&#\s]+)|\/maps\/search\/([^/@?#\s]+)/i;
const TEXT_AT = /(?<![\d.])(-?\d{1,2}\.\d{3,})\s*[,;]\s*(-?\d{1,3}\.\d{3,})(?![\d.])/;
const DMS_PART = `(\\d{1,2})°\\s*(\\d{1,2})['′’‘]\\s*(\\d{1,2}(?:\\.\\d+)?)(?:["″”“]|['’]{2})?\\s*`;
const DMS = new RegExp(`${DMS_PART}([NS])[\\s,]+${DMS_PART.replace('1,2', '1,3')}([EW])`, 'i');
const URL_RE = /https?:\/\/\S+|geo:[^\s?]*(?:\?[^\n]*)?/gi,
  COUNTRY = /(?:^|,)\s*(?:Switzerland|Schweiz|Suisse|Svizzera|Svizra|CH)\s*$/i;
const LABEL =
  /^(?:(?:my |current |live |shared )?location|dropped pin|pin|(?:mein )?standort|ort|adresse|address|position|lieu|emplacement|posizione|indirizzo|luogo|coordinates|koordinaten|treffpunkt|meeting point|here|hier|map|karte|link)\s*(?::\s*|$)/i;
const NUMBER = '\\d{1,4}\\s*[a-z]?(?:\\s*(?:bis|ter))?(?:\\s*[-/–]\\s*\\d{1,4}\\s*[a-z]?)?';
const STREET = new RegExp(`^\\p{L}.*?\\p{L}{3}\\.?\\s+${NUMBER}$`, 'iu'),
  POSTCODE = /(?<![\p{L}\d.])(?:CH-)?[1-9]\d{3}\s+\p{L}/u;
const NUMBER_FIRST = new RegExp(
  `(^|,\\s*)(${NUMBER})\\s*,?\\s+((?:rue|ruelle|place|pl\\.|avenue|av\\.|chemin|ch\\.|route|rte\\.?|boulevard|bd|quai|allée|impasse|passage|promenade|sentier|via|viale|piazza|vicolo|strada)(?=\\s)[^,]*)`,
  'giu',
);
const point = (lat: string | number, lng: string | number): [number, number] | undefined =>
  ((a, o) =>
    Number.isFinite(a) && Number.isFinite(o) && Math.abs(a) <= 90 && Math.abs(o) <= 180 && (a !== 0 || o !== 0)
      ? [o, a]
      : undefined)(Number(lat), Number(lng));
const pointOf = (m: RegExpExecArray | null) =>
  ((g) => (g[0] !== undefined && g[1] !== undefined ? point(g[0], g[1]) : undefined))(
    m ? m.slice(1).filter((x) => x !== undefined) : [],
  );
const decode = (s: string) =>
  s.replace(/\+/g, ' ').replace(/(?:%[0-9a-f]{2})+/gi, (e) => {
    try {
      return decodeURIComponent(e);
    } catch {
      return e;
    }
  });
const tidy = (s: string) =>
  s
    .replace(/\s+/g, ' ')
    .replace(/[ :;,–-]+$/, '')
    .replace(COUNTRY, '')
    .trim()
    .slice(0, MAX_Q)
    .replace(/[ :;,–-]+$/, '')
    .trim();
const withName = (at: [number, number], name?: string): SharedPlace => (name ? { at, name } : { at });
function linkPoint(raw: string): { at: [number, number]; name?: string } | undefined {
  const link = decode(raw);
  const at =
    pointOf(PIN_AT.exec(link)) ??
    pointOf(LINK_AT.exec(link)) ??
    pointOf(OSM_AT.exec(link)) ??
    (SEARCH_LINK.test(link) ? undefined : pointOf(VIEW_AT.exec(link)));
  if (!at) return undefined;
  for (const re of LINK_NAMES) {
    const m = re.exec(raw),
      name = m ? tidy(decode(m[1])) : '';
    if (/\p{L}/u.test(name) && !/\d\.\d/.test(name)) return { at, name };
  }
  return { at };
}
interface LineAddress {
  text: string;
  town?: string;
  before?: string;
  street: boolean;
  post: boolean;
}
function addressInLine(line: string): LineAddress | undefined {
  const parts = line
    .replace(NUMBER_FIRST, (_, before: string, n: string, street: string) => `${before}${street.trim()} ${n.trim()}`)
    .split(/\s*,\s*/);
  const post = parts.map((p) => POSTCODE.exec(p)?.index),
    street = parts.map((p, i) => STREET.test(p) || !!post[i]);
  const first = parts.findIndex((_, i) => street[i] || post[i] !== undefined);
  if (first < 0) return undefined;
  const lastPost = post.findLastIndex((at) => at !== undefined),
    hasStreet = street.includes(true);
  const to = lastPost >= 0 ? Math.max(lastPost, street.lastIndexOf(true)) : parts.length - 1;
  return {
    text: parts.slice(hasStreet ? first : 0, to + 1).join(', '),
    street: hasStreet,
    post: lastPost >= 0,
    town:
      lastPost >= 0
        ? parts
            .slice(
              post.findIndex((at) => at !== undefined),
              to + 1,
            )
            .join(', ')
        : undefined,
    before: hasStreet && first > 0 ? parts.slice(0, first).join(', ') : undefined,
  };
}
function addressIn(found: (LineAddress | undefined)[]): { q: string; used: number[]; before?: string } | undefined {
  const pi = found.findIndex((a) => a?.post);
  if (pi >= 0) {
    const a = found[pi]!,
      above = found[pi - 1];
    return !a.street && above?.street && !above.post
      ? { q: `${above.text}, ${a.town}`.slice(0, MAX_Q), used: [pi - 1, pi], before: above.before }
      : { q: a.text, used: [pi], before: a.before };
  }
  const i = found.findIndex((a) => a?.street);
  return i < 0 ? undefined : { q: found[i]!.text, used: [i], before: found[i]!.before };
}
function geoQuery(query: string, place: SharedPlace) {
  const q = /(?:^|&)q=([^&]*)/.exec(query),
    text = q ? decode(q[1]) : '';
  const m = text ? new RegExp(`^${num}\\s*,\\s*${num}\\s*(?:\\((.*)\\))?$`).exec(text.trim()) : null,
    at = m && point(m[1], m[2]);
  if (at) Object.assign(place, { at, ...(m[3] ? { name: tidy(m[3]) } : {}) });
  else if (text.trim()) place[place.at ? 'name' : 'q'] = tidy(text);
}
export function sharedPlace(shared: Shared): SharedPlace | null {
  const field = (s: string | null | undefined) => (s ?? '').slice(0, MAX_FIELD).trim();
  const title = field(shared.title),
    text = field(shared.text),
    url = field(shared.url),
    all = [text, url, title].filter(Boolean).join('\n');
  if (!all) return null;
  const links = (all.match(URL_RE) ?? []).map((l) => l.replace(/[.,;:!?"']+$/, ''));
  const lines = [text, title]
    .join('\n')
    .replace(URL_RE, ' ')
    .split(/\n+/)
    .map((l) => tidy(l).replace(LABEL, ''))
    .filter((l) => /\p{L}/u.test(l) && !DMS.test(l));
  const found = lines.map(addressInLine),
    address = addressIn(found);
  const name =
    lines.find((_, i) => !address?.used.includes(i) && !found[i]?.post) ??
    (address?.before && !/\d/.test(address.before) ? address.before : undefined);
  const label = name ?? address?.q,
    geo = GEO.exec(all);
  if (geo) {
    const place: SharedPlace = {},
      at = point(geo[1], geo[2]);
    if (at) place.at = at;
    if (geo[3]) geoQuery(geo[3], place);
    if (place.at && !place.name && label) place.name = label;
    if (place.at || place.q) return place;
  }
  for (const link of links) {
    const p = linkPoint(link);
    if (p) return withName(p.at, name ?? p.name ?? address?.q);
  }
  const at = pointOf(TEXT_AT.exec(all.replace(URL_RE, ' ')));
  if (at) return withName(at, label);
  const d = DMS.exec(all),
    deg = (a: string, b: string, c: string, side: string) => (+a + +b / 60 + +c / 3600) * (/[SW]/i.test(side) ? -1 : 1);
  const dmsAt = d && point(deg(d[1], d[2], d[3], d[4]), deg(d[5], d[6], d[7], d[8]));
  if (dmsAt) return withName(dmsAt, label);
  const fromLink = LINK_Q.exec(url) ?? LINK_Q.exec(all),
    q = address?.q ?? (fromLink ? tidy(decode(fromLink[1] ?? fromLink[2])) : '');
  return q ? (name && name !== q ? { q, name } : { q }) : name ? { q: name } : null;
}
const readFields = (p: URLSearchParams): Shared => ({ title: p.get('title'), text: p.get('text'), url: p.get('url') });
export function sharedIn(hash: string, search: string): Shared | null {
  if (hash === '#go=share' || hash.startsWith('#go=share&')) return readFields(new URLSearchParams(hash.slice(1)));
  const p = new URLSearchParams(search);
  return FIELDS.some((k) => p.has(k)) ? readFields(p) : null;
}
export function withoutShare(search: string): string {
  const p = new URLSearchParams(search);
  if (!FIELDS.some((k) => p.has(k))) return search;
  FIELDS.forEach((k) => p.delete(k));
  return p.toString() ? '?' + p.toString() : '';
}
