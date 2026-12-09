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
/** The most read of each field: a message with an address in it fits, and a huge one is not read to its end. */
const MAX_FIELD = 4000;

// ---- Points: in a geo: link, in a map's link, or in the text ----

const num = '(-?\\d{1,3}(?:\\.\\d+)?)';
/** A coordinate in a map's link has decimals: a whole number there is a count, a size or a price ("3,5-Zimmer"). */
const dec = '(-?\\d{1,3}\\.\\d+)';
/** What may follow a point in a link: the link's end, a zoom (",17z"), the link's next part or a label "(…)"; not
 *  more of a number, nor a word ("-Zimmer", "+CHF"). */
const END = '(?![\\d.])(?=\\s*(?:$|[,&#/;?(]))';
/** geo:47.37,8.54 · geo:0,0?q=47.37,8.54(Kunsthaus) · geo:0,0?q=Heimplatz+1,+Zürich (RFC 5870, and Android's q=) */
const GEO = new RegExp(`geo:${num},${num}[^?\\s]*(?:\\?([^\\n]*))?`, 'i'); // (a name in q= may have spaces)
/** A point a link names: ?q=47.37,8.54, ?q=loc:47.37+8.54, ?ll=, ?query=, ?destination= (Google, Apple), Apple's
 *  coordinate=, OsmAnd's pin= */
const LINK_AT = new RegExp(`[?&](?:q|ll|query|destination|daddr|center|coordinate|pin)=(?:loc:\\s*)?${dec}(?:\\s*,\\s*|\\s+)${dec}${END}`, 'i');
/** Google's pin in a place's link: …/data=…!3d47.3702!4d8.5486 (the place itself; the link's @ is its view's middle) */
const PIN_AT = /!3d(-?\d{1,3}\.\d+)!4d(-?\d{1,3}\.\d+)(?![\d.])/;
/** OpenStreetMap's #map=17/47.37/8.54 (also a zoom of 17.5) and ?mlat=47.37&mlon=8.54; OsmAnd's ?lat=47.37&lon=8.54 */
const OSM_AT = new RegExp(`#map=\\d{1,2}(?:\\.\\d+)?/${dec}/${dec}${END}|[?&]m?lat=${dec}&m?(?:lon|lng)=${dec}${END}`, 'i');
/** The middle of a map's view: Google's …/@47.37,8.54,17z (the place, in a link to a place; not in a search's) */
const VIEW_AT = new RegExp(`@${dec},\\s*${dec}${END}`);
const SEARCH_LINK = /\/maps\/search\//i;
/** A name a link gives its point: Apple's name=, Google's /maps/place/Name/, a label in q= (not the point itself) */
const LINK_NAMES = [/[?&]name=([^&#\s]+)/i, /\/maps\/place\/([^/@?#\s]+)/i, /[?&](?:q|query)=([^&#\s]+)/i];
/** A place's text in a map's link: ?q=Kunsthaus+Zürich, ?query=, ?destination=, ?daddr=, Apple's ?address=,
 *  Google's /maps/search/Kunsthaus+Zürich/ */
const LINK_Q = /[?&](?:q|query|destination|daddr|address)=([^&#\s]+)|\/maps\/search\/([^/@?#\s]+)/i;
/** Plain coordinates in the text: "47.3769, 8.5417" (a decimal point on both: not a time or a price) */
const TEXT_AT = /(?<![\d.])(-?\d{1,2}\.\d{3,})\s*[,;]\s*(-?\d{1,3}\.\d{3,})(?![\d.])/;
/** Degrees, minutes and seconds, as a map shares a dropped pin: 47°22'36.8"N 8°32'30.1"E (also with curly quotes) */
const DMS = /(\d{1,2})°\s*(\d{1,2})['′’‘]\s*(\d{1,2}(?:\.\d+)?)(?:["″”“]|['’]{2})?\s*([NS])[\s,]+(\d{1,3})°\s*(\d{1,2})['′’‘]\s*(\d{1,2}(?:\.\d+)?)(?:["″”“]|['’]{2})?\s*([EW])/i;
/** A link in the text (also one glued to a word: "Bern:https://…"). A geo: link runs to its line's end: a name in its
 *  q= may have spaces. */
const URL_RE = /https?:\/\/\S+|geo:[^\s?]*(?:\?[^\n]*)?/gi;
/** What a sentence leaves at a link's end ("…?q=47.37,8.54."): not part of it. */
const AFTER_LINK = new Set(['.', ',', ';', ':', '!', '?', '"', "'"]);

function point(lat: string, lng: string): [number, number] | undefined {
  const a = Number(lat), o = Number(lng);
  if (!Number.isFinite(a) || !Number.isFinite(o) || Math.abs(a) > 90 || Math.abs(o) > 180) return undefined;
  if (a === 0 && o === 0) return undefined; // (geo:0,0?q=… names the place by its text)
  return [o, a];
}
/** The point in a match of two numbers, latitude first, from whichever of the expression's alternatives matched. */
function pointOf(m: RegExpExecArray | null): [number, number] | undefined {
  const [lat, lng] = m ? m.slice(1).filter((g) => g !== undefined) : [];
  return lat !== undefined && lng !== undefined ? point(lat, lng) : undefined;
}
/** A link's text as read: '+' a space, each run of %-escapes decoded (one that is not UTF-8 left as it is). */
function decode(s: string): string {
  return s.replace(/\+/g, ' ').replace(/(?:%[0-9a-f]{2})+/gi, (e) => { try { return decodeURIComponent(e); } catch { return e; } });
}
/** s without the characters of a set at its end: a loop, where an expression such as /[\s:;,–-]+$/ would try again
 *  from each character of a long run (seconds, on a long message). */
function trimEnd(s: string, chars: ReadonlySet<string>): string {
  let end = s.length;
  while (end > 0 && chars.has(s.charAt(end - 1))) end--;
  return s.slice(0, end);
}
/** The point a map's link names, and the name it gives it. */
function linkPoint(raw: string): { at: [number, number]; name?: string } | undefined {
  const link = decode(raw);
  const at = pointOf(PIN_AT.exec(link)) ?? pointOf(LINK_AT.exec(link)) ?? pointOf(OSM_AT.exec(link)) ??
    (SEARCH_LINK.test(link) ? undefined : pointOf(VIEW_AT.exec(link)));
  if (!at) return undefined;
  for (const re of LINK_NAMES) {
    const m = re.exec(raw);
    const name = m ? tidy(decode(m[1])) : '';
    if (/\p{L}/u.test(name) && !/\d\.\d/.test(name)) return { at, name };
  }
  return { at };
}

// ---- Text: a place's name, and its address ----

/** The characters a line's end loses: a space, and what a message leaves after a place (also before a link). */
const TRAILING = new Set([' ', ':', ';', ',', '–', '-']);
const COUNTRY = /(?:^|,)\s*(?:Switzerland|Schweiz|Suisse|Svizzera|Svizra|CH)\s*$/i;
/** A word that only says what follows ("Location: geo:…", "Dropped pin"): no name. */
const LABEL = /^(?:(?:my |current |live |shared )?location|dropped pin|pin|(?:mein )?standort|ort|adresse|address|position|lieu|emplacement|posizione|indirizzo|luogo|coordinates|koordinaten|treffpunkt|meeting point|here|hier|map|karte|link)\s*(?::\s*|$)/i;
/** A house number: 12, 12a, 42 bis, 12-14, 12/14. */
const NUMBER = '\\d{1,4}\\s*[a-z]?(?:\\s*(?:bis|ter))?(?:\\s*[-/–]\\s*\\d{1,4}\\s*[a-z]?)?';
/** A part of a line that is a street and its number: "Kramgasse 12", "Rue du Rhône 42 bis", "Seestrasse 12-14". */
const STREET = new RegExp(`^\\p{L}.*?\\p{L}{3}\\.?\\s+${NUMBER}$`, 'iu');
/** A French or Italian address's number before its street ("6, Place du Petit-Saconnex"), put after it, as the
 *  search finds it ("Place du Petit-Saconnex 6"). */
const NUMBER_FIRST = new RegExp(`(^|,\\s*)(${NUMBER})\\s*,?\\s+((?:rue|ruelle|place|pl\\.|avenue|av\\.|chemin|ch\\.|route|rte\\.?|boulevard|bd|quai|allée|impasse|passage|promenade|sentier|via|viale|piazza|vicolo|strada)(?=\\s)[^,]*)`, 'giu');
/** A Swiss postcode and its town: "3011 Bern", "CH-8001 Zürich". */
const POSTCODE = /(?<![\p{L}\d.])(?:CH-)?[1-9]\d{3}\s+\p{L}/u; // (not the decimals of "8.3093 at")

const tidy = (s: string) => trimEnd(trimEnd(s.replace(/\s+/g, ' '), TRAILING).replace(COUNTRY, '').trim().slice(0, MAX_Q), TRAILING).trim();

/** The address in a line: from its street to its postcode and town (what is after them is a floor or a note), the
 *  whole line where it has a postcode and no street; whether it has each; its town alone; and what is before its
 *  street (a name, or a message: "Treffpunkt @19.30, 15. Mai"). */
interface LineAddress { text: string; town?: string; before?: string; street: boolean; post: boolean }
function addressInLine(line: string): LineAddress | undefined {
  const parts = line.replace(NUMBER_FIRST, (_, before: string, n: string, street: string) => `${before}${street.trim()} ${n.trim()}`).split(/\s*,\s*/);
  const post = parts.map((p) => POSTCODE.exec(p)?.index);
  const street = parts.map((p, i) => STREET.test(p) || !!post[i]); // ("Heimplatz 1 8001 Zürich": both in one part)
  const first = parts.findIndex((_, i) => street[i] || post[i] !== undefined);
  if (first < 0) return undefined;
  const lastPost = post.findLastIndex((at) => at !== undefined), hasStreet = street.includes(true);
  const to = lastPost >= 0 ? Math.max(lastPost, street.lastIndexOf(true)) : parts.length - 1;
  const text = parts.slice(hasStreet ? first : 0, to + 1).join(', ');
  const town = lastPost >= 0 ? parts.slice(post.findIndex((at) => at !== undefined), to + 1).join(', ') : undefined;
  const before = hasStreet && first > 0 ? parts.slice(0, first).join(', ') : undefined;
  return { text, town, before, street: hasStreet, post: lastPost >= 0 };
}
/** The address in the lines, and which lines it takes: a postcode and town first (with its street from the line
 *  before, where the street is on a line of its own), else a street and its number. */
function addressIn(found: (LineAddress | undefined)[]): { q: string; used: number[]; before?: string } | undefined {
  for (let i = 0; i < found.length; i++) {
    const a = found[i], above = found[i - 1];
    if (!a?.post) continue;
    if (!a.street && above?.street && !above.post) return { q: `${above.text}, ${a.town}`.slice(0, MAX_Q), used: [i - 1, i], before: above.before };
    return { q: a.text, used: [i], before: a.before };
  }
  const i = found.findIndex((a) => a?.street);
  return i < 0 ? undefined : { q: found[i]!.text, used: [i], before: found[i]!.before };
}

/** Where a geo: link's q= points: "47.37,8.54(Name)", or a text: the point's name where the link has a point, else
 *  the text to search for. */
function geoQuery(query: string, place: SharedPlace) {
  const q = /(?:^|&)q=([^&]*)/.exec(query);
  if (!q) return;
  const text = decode(q[1]);
  const m = new RegExp(`^${num}\\s*,\\s*${num}\\s*(?:\\((.*)\\))?$`).exec(text.trim());
  const at = m && point(m[1], m[2]);
  if (at) { place.at = at; if (m[3]) place.name = tidy(m[3]); return; }
  if (!text.trim()) return;
  if (place.at) place.name = tidy(text); // (geo:47.37,8.54?q=Kunsthaus+Zürich: the point's name)
  else place.q = tidy(text);
}

// ---- The place in a share ----

/** The place in what was shared, or null when it names none. */
export function sharedPlace(shared: Shared): SharedPlace | null {
  const field = (s: string | null | undefined) => (s ?? '').slice(0, MAX_FIELD).trim();
  const title = field(shared.title), text = field(shared.text), url = field(shared.url);
  const all = [text, url, title].filter(Boolean).join('\n');
  if (!all) return null;
  const links = (all.match(URL_RE) ?? []).map((l) => trimEnd(l, AFTER_LINK));
  // the lines of text that are not links: a place's name first, then (often) its address
  const lines = [text, title].join('\n').replace(URL_RE, ' ').split(/\n+/)
    .map((l) => tidy(l).replace(LABEL, '')).filter((l) => /\p{L}/u.test(l) && !DMS.test(l));
  const found = lines.map(addressInLine);
  const address = addressIn(found);
  // a line of its own, else what is before the street on the address's line, where it has no digit (a time, a date)
  const name = lines.find((_, i) => !address?.used.includes(i) && !found[i]?.post) ??
    (address?.before && !/\d/.test(address.before) ? address.before : undefined);
  const place: SharedPlace = {};

  const geo = GEO.exec(all);
  if (geo) {
    const at = point(geo[1], geo[2]);
    if (at) place.at = at;
    if (geo[3]) geoQuery(geo[3], place);
    const label = name ?? address?.q;
    if (place.at && !place.name && label) place.name = label;
    if (place.at || place.q) return place;
  }
  for (const link of links) {
    const p = linkPoint(link);
    if (!p) continue;
    const label = name ?? p.name ?? address?.q;
    return label ? { at: p.at, name: label } : { at: p.at };
  }
  const prose = all.replace(URL_RE, ' ');
  const at = pointOf(TEXT_AT.exec(prose));
  const label = name ?? address?.q;
  if (at) return label ? { at, name: label } : { at };
  const d = DMS.exec(all);
  if (d) {
    const deg = (a: string, b: string, c: string, side: string) => (Number(a) + Number(b) / 60 + Number(c) / 3600) * (/[SW]/i.test(side) ? -1 : 1);
    const at = point(String(deg(d[1], d[2], d[3], d[4])), String(deg(d[5], d[6], d[7], d[8])));
    if (at) return label ? { at, name: label } : { at };
  }
  // no point: the text to search for, its address first (what the search finds best), else its name
  const fromLink = LINK_Q.exec(url) ?? LINK_Q.exec(all);
  const q = address?.q ?? (fromLink ? tidy(decode(fromLink[1] ?? fromLink[2])) : '');
  if (q) return name && name !== q ? { q, name } : { q };
  return name ? { q: name } : null;
}

// ---- In the page's address ----

const FIELDS = ['title', 'text', 'url'];

/** A share in a page's address ('#go=share&…', or a share target's query), or null. */
export function sharedIn(hash: string, search: string): Shared | null {
  if (hash === '#go=share' || hash.startsWith('#go=share&')) {
    const p = new URLSearchParams(hash.slice(1));
    return { title: p.get('title'), text: p.get('text'), url: p.get('url') };
  }
  const p = new URLSearchParams(search);
  if (!FIELDS.some((k) => p.has(k))) return null;
  return { title: p.get('title'), text: p.get('text'), url: p.get('url') };
}
/** The query without a share target's fields (the rest kept): written back, so a reload does not share again. A query
 *  without them is given back as it is. */
export function withoutShare(search: string): string {
  const p = new URLSearchParams(search);
  if (!FIELDS.some((k) => p.has(k))) return search;
  for (const k of FIELDS) p.delete(k);
  const s = p.toString();
  return s ? '?' + s : '';
}
