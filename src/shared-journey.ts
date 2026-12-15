import type { JourneyDest, JourneyVia } from './app/state.ts';
import type { JourneyQuery } from './app/time-picker.ts';
import { swissParts } from './swiss-time.ts';
import { TimeMode, coord as posOf, ll, type PlanOptionsSchema, type SharedJourney as SharedMessage, type SharedJourneySchema } from './kante-api.ts';
import type { MessageInitShape } from '@bufbuild/protobuf';
import { distKm } from './geo.ts';

/** The sender's routing options, as the engine's PlanOptions (a plain object; any of them may be missing). */
export type SharedOptions = MessageInitShape<typeof PlanOptionsSchema>;

export interface SharedJourney {
  from: JourneyDest;
  to: JourneyDest;
  mode: JourneyQuery['mode'];
  at: number; // Unix seconds for the selected connection
  /** ridesOf() of the connection, or (from a '#r=' link) its ridesKey(); empty for a walk */
  rides: string;
  /** What the journey was, line by line ("14:05 – 15:10 · IC 8 → Tram 6", then a line a ride); not in '#r=' links */
  description?: string;
  /** The sender's routing settings (walking speed, changes, stairs: KanteJourney.options()), when the engine keeps the
   *  journey: the rides are looked for with them when the receiver's own settings do not offer them */
  options?: SharedOptions;
  /** The rides that make the connection what it is (KanteJourney.coreOf(): a bus, tram or metro to the first train or
   *  from the last left out), when that is not all of them: the receiver may get there by another bus. */
  core?: string;
  /** The place it was planned through (a station, or any place: "via_place"), and the least stay there (journey.via). */
  via?: JourneyVia;
}

// ---- Three kinds of link. The short one, '#s=' + an id, names a journey the Kante engine keeps whole (SaveShare and
//      GetShare, kante/engine/crates/server/src/shares.rs); the engine's /s/<id> page leads to it, and that page
//      is the link people pass on: https://kante.omniroute.app/s/Ab3dE6fG9h. Without the engine at share time the
//      link is '#r=' (below), and the first links, '#journey=' + JSON, still open. ----
export const shareId = (hash: string) => /^#s=([0-9A-Za-z]{10})$/.exec(hash)?.[1] || null;
/** The page a shared link is made from: the page itself (`href`), or, when config.js names the address the app is
 *  published at (`appUrl`: a copy no one else can open, an app package serving it at https://localhost), that one. */
export function linkPage(href: string, appUrl?: unknown): string {
  if (typeof appUrl !== 'string' || !/^https?:\/\//i.test(appUrl)) return href;
  try { return new URL(appUrl).href; } catch { return href; }
}
/** The link for a journey the engine keeps as `id`: its /s/ page when that leads to this app (`app`, which the engine
 *  names), else this page itself (a development copy, which the engine's page would not reach). */
export function shortShareUrl(page: string, app: string, engine: string, id: string): string {
  const url = new URL(page);
  if (url.origin + url.pathname === app) return `${engine}/s/${id}`;
  url.hash = 's=' + id;
  return url.href;
}
/** What the engine keeps of a shared journey (it takes nothing else): its SharedJourney message. */
export function shareRecord(s: SharedJourney): MessageInitShape<typeof SharedJourneySchema> {
  const end = (e: JourneyDest) => ({ title: e.title, subtitle: e.subtitle, kanteId: e.kanteId, pos: posOf(e.lngLat) });
  return { from: end(s.from), to: end(s.to), mode: s.mode === 'arr' ? TimeMode.ARRIVE : TimeMode.DEPART, at: s.at, rides: s.rides,
    description: s.description || '', options: s.options, core: s.core || undefined, via: s.via && end(s.via), viaStayS: s.via?.stayS || 0 };
}
/** A journey the engine gave back (GetShare), checked like a link. */
export function sharedFromRecord(m: SharedMessage | null | undefined): SharedJourney | null {
  if (!m || !m.from || !m.to) return null;
  const end = (e: NonNullable<SharedMessage['from']>): JourneyDest => ({ title: e.title, subtitle: e.subtitle, kanteId: e.kanteId, lngLat: ll(e.pos) });
  const mode = m.mode === TimeMode.ARRIVE ? 'arr' : m.mode === TimeMode.DEPART ? 'dep' : null;
  return valid({ from: end(m.from), to: end(m.to), mode: mode as SharedJourney['mode'], at: m.at, rides: m.rides,
    description: m.description || undefined, options: m.options, core: m.core, via: m.via && { ...end(m.via), stayS: m.viaStayS } as JourneyVia });
}

/** Whether a connection's rides (ridesOf()) are the shared ones: in full, or by their key from a '#r=' link. */
export const sameRides = (rides: string, shared: string) => (shared.includes('|') ? rides === shared : ridesKey(rides) === shared);
/** Whether a connection makes the shared rides: all of them, in order. With the receiver's settings (a slower walk, a
 *  shorter longest walk) it may take a bus to the first of them, or from the last: still the connection shared. By the
 *  key of a '#r=' link only the same rides are. */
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

// The connection, told apart from the others the same search offers: a hash of its rides (ridesOf()), up to 7
// characters, in place of their trip ids (some 25 characters a ride)
export function ridesKey(rides: string): string {
  if (!rides) return '';
  let h = 0x811c9dc5; // FNV-1a
  for (let i = 0; i < rides.length; i++) h = Math.imul(h ^ rides.charCodeAt(i), 0x01000193);
  return (h >>> 0).toString(36);
}

// Search results can contain photos, place data and other fields unrelated to routing.
function endpoint({ title, lngLat, kanteId, subtitle }: JourneyDest): JourneyDest {
  return { title, lngLat, kanteId, subtitle: withoutDistance(subtitle) };
}
/** A place's grey line without the distance in it ("Train · 158.8 km" → "Train"): that is how far it was from the
 *  sender's map, nothing to the one who opens the link (known bugs). */
export function withoutDistance(sub: string | undefined): string | undefined {
  if (sub == null) return sub;
  return sub.split(' · ').filter((p) => !/^\d+(?:[.,']\d+)*\s?k?m$/.test(p.trim())).join(' · ') || undefined;
}

// The same place at both ends makes no trip: the same stop or place of the engine, or two points a few metres apart
// (two stations by their ids alone: two of them side by side are two places, as the engine has them)
const SAME_M = 25;
export function sameEnds(a: JourneyDest | null | undefined, b: JourneyDest | null | undefined) {
  if (!a || !b) return false;
  if (a.kanteId?.startsWith('st:') && b.kanteId?.startsWith('st:')) return a.kanteId === b.kanteId;
  return (!!a.kanteId && a.kanteId === b.kanteId) || distKm(a.lngLat, b.lngLat) * 1000 < SAME_M;
}

// ---- The link without the engine: '#r=' and eleven fields, separated by '~' (escaped inside a field): d|a + the time in base 36 ~ the
//      rides' key ~ start ~ its subtitle ~ destination ~ its subtitle ~ the destination's station id ~ start lng ~ lat
//      ~ destination lng ~ lat (6 decimals, about 10 cm: with 5, about a metre, a walk could be routed along another
//      path than the sender's; last, so the link ends in a digit that chat apps keep in it). Subtitles go without
//      their distance (withoutDistance). Text keeps ',', ':' and '/' and writes spaces as '+'. The share text says what the journey is; this link
//      carries only what is needed to plan it again and pick the same connection. A journey through a via has five
//      fields more: its name ~ its station id (empty for another place) ~ the least stay there (seconds, base 36) ~
//      its lng ~ lat. The start's station id goes in (a field more, after the destination's) only where the receiver
//      would need it to tell the start from a station beside it (sameEnds(): two stations a few metres apart, Bern
//      Matte and Münsterplattform), the destination or the via: links that need none open in readers made before it. ----
const SEP = '~';
const enc = (s: string | undefined) => encodeURIComponent(s || '').replace(/%2C/g, ',').replace(/%3A/g, ':').replace(/%2F/g, '/').replace(/%20/g, '+').replace(/~/g, '%7E');
const dec = (s: string) => decodeURIComponent(s.replace(/\+/g, ' '));
const coord = (n: number) => String(Math.round(n * 1e6) / 1e6);
const opt = (s: string) => s || undefined;

export function sharedJourneyUrl(page: string, shared: SharedJourney): string {
  const url = new URL(page);
  url.search = '';
  const { from, to } = shared;
  // (without its id the start is any place: one end beside it would be the start itself)
  const bare = { ...from, kanteId: undefined };
  const fromId = from.kanteId?.startsWith('st:') && [to, shared.via].some((e) => !!e && !sameEnds(e, from) && sameEnds(e, bare)) ? [enc(from.kanteId)] : [];
  url.hash = 'r=' + [(shared.mode === 'arr' ? 'a' : 'd') + shared.at.toString(36), enc(shared.rides.includes('|') ? ridesKey(shared.rides) : shared.rides),
    enc(from.title), enc(withoutDistance(from.subtitle)), enc(to.title), enc(withoutDistance(to.subtitle)), enc(to.kanteId?.startsWith('st:') ? to.kanteId : ''),
    ...fromId, ...[...from.lngLat, ...to.lngLat].map(coord),
    ...(shared.via ? [enc(shared.via.title), enc(shared.via.kanteId?.startsWith('st:') ? shared.via.kanteId : ''), shared.via.stayS.toString(36), ...shared.via.lngLat.map(coord)] : [])].join(SEP);
  return url.href;
}

function validEnd(end: JourneyDest | null): boolean {
  return !!end && typeof end.title === 'string' && !!end.title.trim()
    && Array.isArray(end.lngLat) && end.lngLat.length === 2 && end.lngLat.every(Number.isFinite)
    && Math.abs(end.lngLat[0]) <= 180 && Math.abs(end.lngLat[1]) <= 90
    && (end.subtitle === undefined || typeof end.subtitle === 'string')
    && (end.kanteId === undefined || typeof end.kanteId === 'string');
}
/** A journey checked as a link's is (both ends, the mode, the time…), tidied; null when it is not right. */
export function valid(s: SharedJourney): SharedJourney | null {
  if (!validEnd(s.from) || !validEnd(s.to) || (s.mode !== 'dep' && s.mode !== 'arr')
    || !Number.isSafeInteger(s.at) || !Number.isFinite(new Date(s.at * 1000).getTime()) || typeof s.rides !== 'string'
    || (s.description !== undefined && typeof s.description !== 'string')
    || (s.options !== undefined && (!s.options || typeof s.options !== 'object' || Array.isArray(s.options)))
    || (s.core !== undefined && typeof s.core !== 'string')
    || (s.via !== undefined && !(validEnd(s.via) && Number.isInteger(s.via.stayS) && s.via.stayS >= 0 && s.via.stayS <= 43200))) return null;
  return { from: endpoint(s.from), to: endpoint(s.to), mode: s.mode, at: s.at, rides: s.rides, description: s.description || undefined,
    options: s.options, core: s.core || undefined,
    ...(s.via ? { via: { ...endpoint(s.via), kanteId: s.via.kanteId, stayS: s.via.stayS } } : {}) };
}

function readShort(body: string): SharedJourney | null {
  const f = body.split(SEP);
  // (eleven fields; sixteen with a via; the start's station id one more, after the destination's)
  const fromId = f.length === 12 || f.length === 17 ? dec(f.splice(7, 1)[0]) : undefined;
  if ((fromId !== undefined && !fromId.startsWith('st:')) || (f.length !== 11 && f.length !== 16) || !/^[da][0-9a-z]+$/.test(f[0]) || !/^[0-9a-z]*$/.test(f[1]) || (f[13] && !/^[0-9a-z]+$/.test(f[13]))) return null;
  const [flng, flat, tlng, tlat, , , , vlng, vlat] = f.slice(7).map((c) => (/^-?\d+(\.\d+)?$/.test(c) ? Number(c) : NaN));
  return valid({
    from: { title: dec(f[2]), subtitle: opt(dec(f[3])), kanteId: fromId, lngLat: [flng, flat] },
    to: { title: dec(f[4]), subtitle: opt(dec(f[5])), kanteId: opt(dec(f[6])), lngLat: [tlng, tlat] },
    mode: f[0][0] === 'a' ? 'arr' : 'dep', at: parseInt(f[0].slice(1), 36), rides: f[1],
    ...(f.length === 16 ? { via: { title: dec(f[11]), kanteId: opt(dec(f[12])), stayS: parseInt(f[13], 36), lngLat: [vlng, vlat] } } : {}),
  });
}

export function readSharedJourney(hash: string): SharedJourney | null {
  try {
    if (hash.startsWith('#r=')) return readShort(hash.slice(3));
    // The first links: the whole journey as JSON
    if (hash.startsWith('#journey=')) return valid(JSON.parse(decodeURIComponent(hash.slice('#journey='.length))) as SharedJourney);
  } catch { /* a link cut short or mistyped */ }
  return null;
}

// The receiver plans with their own settings: a slower walk to the first stop leaves before the time shared (after it,
// for "arrive by"), so the connection is looked for from earlier (later) on too: `shiftMin` minutes
export function sharedQuery(s: SharedJourney, shiftMin = 0): JourneyQuery {
  // The time picker reads Swiss wall time. Round outwards to keep this connection inside the search.
  const at = s.mode === 'arr' ? s.at + shiftMin * 60 : s.at - shiftMin * 60;
  const ms = (s.mode === 'arr' ? Math.ceil(at / 60) : Math.floor(at / 60)) * 60000;
  const { date, time } = swissParts(ms);
  return { mode: s.mode, date, time, at: ms };
}
