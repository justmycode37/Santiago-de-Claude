// ---- A place another app shares with this one: where it is, or what to search for. Android's share sheet (the
//      APK's MainActivity, or an installed web app's share_target in manifest.webmanifest) hands over a title, a text
//      and a link; a tap on an address elsewhere opens a geo: link. They come as '#go=share&title=…&text=…&url=…'
//      (or a share target's '?title=…&text=…&url=…'), and app/shared-place-ui.ts plans the trip there.
//      No imports: tools/test_shared_place.mts runs it in Node. ----

/** A shared place: its point (longitude, latitude) and name where the share gives one, or the text to search for. */
export interface SharedPlace { at?: [number, number]; name?: string; q?: string }

/** What a share hands over (any of them may be missing). */
export interface Shared { title?: string | null; text?: string | null; url?: string | null }

/** The longest text searched for: a share can carry a whole message. */
const MAX_Q = 120;

const num = '(-?\\d{1,3}(?:\\.\\d+)?)';
/** geo:47.37,8.54 · geo:0,0?q=47.37,8.54(Kunsthaus) · geo:0,0?q=Heimplatz+1,+Zürich (RFC 5870, and Android's q=) */
const GEO = new RegExp(`geo:${num},${num}[^?\\s]*(?:\\?([^\\n]*))?`, 'i'); // (a name in q= may have spaces)
/** A point in a map's link: …/@47.37,8.54,17z, ?q=47.37,8.54, ?ll=, ?destination=, ?query= (Google, Apple, OSM) */
const LINK_AT = new RegExp(`(?:@|[?&](?:q|ll|query|destination|daddr|center)=)${num}(?:,|%2C)\\s*${num}`, 'i');
/** OpenStreetMap's own: #map=17/47.37/8.54, ?mlat=47.37&mlon=8.54 */
const OSM_AT = new RegExp(`#map=\\d+/${num}/${num}|[?&]mlat=${num}&mlon=${num}`, 'i');
/** A place's text in a map's link: ?q=Kunsthaus+Zürich, ?query=, ?destination=, ?daddr= */
const LINK_Q = /[?&](?:q|query|destination|daddr)=([^&#\s]+)/i;
/** Plain coordinates in the text: "47.3769, 8.5417" (a decimal point on both: not a time or a price) */
const TEXT_AT = /(?<![\d.])(-?\d{1,2}\.\d{3,})\s*[,;]\s*(-?\d{1,3}\.\d{3,})(?![\d.])/;
/** Degrees, minutes and seconds, as a map shares a dropped pin: 47°22'36.8"N 8°32'30.1"E */
const DMS = /(\d{1,2})°\s*(\d{1,2})['′]\s*([\d.]+)(?:"|″|'')?\s*([NS])[\s,]+(\d{1,3})°\s*(\d{1,2})['′]\s*([\d.]+)(?:"|″|'')?\s*([EW])/i;
const URL_RE = /(?:https?:\/\/|geo:)\S+/gi; // (also one glued to a word: "Bern:https://…")
/** A line that reads as an address: a Swiss postcode, or a street and its number. */
const ADDRESS = /\b\d{4}\s+\p{L}|\p{L}{3,}\.?\s+\d+\s*[a-z]?\b(?:,|$)/u;
const COUNTRY = /,\s*(?:Switzerland|Schweiz|Suisse|Svizzera|Svizra|CH)\s*$/i;

function point(lat: string, lng: string): [number, number] | undefined {
  const a = Number(lat), o = Number(lng);
  if (!Number.isFinite(a) || !Number.isFinite(o) || Math.abs(a) > 90 || Math.abs(o) > 180) return undefined;
  if (a === 0 && o === 0) return undefined; // (geo:0,0?q=… names the place by its text)
  return [o, a];
}
function decode(s: string): string {
  try { return decodeURIComponent(s.replace(/\+/g, ' ')); } catch { return s.replace(/\+/g, ' '); }
}
const tidy = (s: string) => s.replace(/\s+/g, ' ').replace(/[\s:;,–-]+$/, '').replace(COUNTRY, '').trim().slice(0, MAX_Q).trim();

/** Where a geo: link's q= points: "47.37,8.54(Name)", or a text to search for. */
function geoQuery(query: string, place: SharedPlace) {
  const q = /(?:^|&)q=([^&]*)/.exec(query);
  if (!q) return;
  const text = decode(q[1]);
  const m = new RegExp(`^${num}\\s*,\\s*${num}\\s*(?:\\((.*)\\))?$`).exec(text.trim());
  const at = m && point(m[1], m[2]);
  if (at) { place.at = at; if (m[3]) place.name = tidy(m[3]); } else if (text.trim()) place.q = tidy(text);
}

/** The place in what was shared, or null when it names none. */
export function sharedPlace(shared: Shared): SharedPlace | null {
  const title = (shared.title ?? '').trim(), text = (shared.text ?? '').trim(), url = (shared.url ?? '').trim();
  const all = [text, url, title].filter(Boolean).join('\n');
  if (!all) return null;
  // the lines of text that are not links: a place's name first, then (often) its address
  const lines = [text, title].join('\n').replace(URL_RE, ' ').split(/\n+/).map(tidy).filter((l) => /\p{L}/u.test(l));
  const name = lines.find((l) => !ADDRESS.test(l)) ?? lines[0];
  const place: SharedPlace = {};

  const geo = GEO.exec(all);
  if (geo) {
    const at = point(geo[1], geo[2]);
    if (at) place.at = at;
    if (geo[3]) geoQuery(geo[3], place);
    if (place.at && !place.name && name) place.name = name;
    if (place.at || place.q) return place;
  }
  for (const re of [LINK_AT, OSM_AT, TEXT_AT]) {
    const m = re.exec(all);
    const at = m && (m[1] !== undefined ? point(m[1], m[2]) : point(m[3], m[4]));
    if (at) return name ? { at, name } : { at };
  }
  const d = DMS.exec(all);
  if (d) {
    const deg = (a: string, b: string, c: string, side: string) => (Number(a) + Number(b) / 60 + Number(c) / 3600) * (/[SW]/i.test(side) ? -1 : 1);
    const at = point(String(deg(d[1], d[2], d[3], d[4])), String(deg(d[5], d[6], d[7], d[8])));
    const label = lines.find((l) => !DMS.test(l) && !ADDRESS.test(l));
    if (at) return label ? { at, name: label } : { at };
  }
  // no point: the text to search for, its address first (what the search finds best), else its name
  const address = lines.find((l) => ADDRESS.test(l));
  const fromLink = LINK_Q.exec(url || all);
  const q = address ?? (fromLink ? tidy(decode(fromLink[1])) : '') ?? '';
  if (q) return name && name !== q ? { q, name } : { q };
  return name ? { q: name } : null;
}

/** A share in a page's address ('#go=share&…', or a share target's query), or null. */
export function sharedIn(hash: string, search: string): Shared | null {
  if (hash.startsWith('#go=share')) {
    const p = new URLSearchParams(hash.slice(1));
    return { title: p.get('title'), text: p.get('text'), url: p.get('url') };
  }
  const p = new URLSearchParams(search);
  if (!p.has('text') && !p.has('url') && !p.has('title')) return null;
  return { title: p.get('title'), text: p.get('text'), url: p.get('url') };
}
/** The query without a share target's fields (the rest kept): written back, so a reload does not share again. */
export function withoutShare(search: string): string {
  const p = new URLSearchParams(search);
  for (const k of ['title', 'text', 'url']) p.delete(k);
  const s = p.toString();
  return s ? '?' + s : '';
}
