// Parser for shared places (geo: links, map URLs, coordinates, DMS, and Swiss addresses).
export interface SharedPlace { at?: [number, number]; name?: string; q?: string }
export interface Shared { title?: string | null; text?: string | null; url?: string | null }

const MAX_Q = 120;
const MAX_FIELD = 4000;
const num = '(-?\\d{1,3}(?:\\.\\d+)?)';
const dec = '(-?\\d{1,3}\\.\\d+)';
const END = '(?![\\d.])(?=\\s*(?:$|[,&#/;?(]))';

const GEO = new RegExp(`geo:${num},${num}[^?\\s]*(?:\\?([^\\n]*))?`, 'i');
const LINK_AT = new RegExp(`[?&](?:q|ll|query|destination|daddr|center|coordinate|pin)=(?:loc:\\s*)?${dec}(?:\\s*,\\s*|\\s+)${dec}${END}`, 'i');
const PIN_AT = /!3d(-?\d{1,3}\.\d+)!4d(-?\d{1,3}\.\d+)(?![\d.])/;
const OSM_AT = new RegExp(`#map=\\d{1,2}(?:\\.\\d+)?/${dec}/${dec}${END}|[?&]m?lat=${dec}&m?(?:lon|lng)=${dec}${END}`, 'i');
const VIEW_AT = new RegExp(`@${dec},\\s*${dec}${END}`);
const SEARCH_LINK = /\/maps\/search\//i;
const LINK_NAMES = [/[?&]name=([^&#\s]+)/i, /\/maps\/place\/([^/@?#\s]+)/i, /[?&](?:q|query)=([^&#\s]+)/i];
const LINK_Q = /[?&](?:q|query|destination|daddr|address)=([^&#\s]+)|\/maps\/search\/([^/@?#\s]+)/i;
const TEXT_AT = /(?<![\d.])(-?\d{1,2}\.\d{3,})\s*[,;]\s*(-?\d{1,3}\.\d{3,})(?![\d.])/;
const DMS = /(\d{1,2})°\s*(\d{1,2})['′’‘]\s*(\d{1,2}(?:\.\d+)?)(?:["″”“]|['’]{2})?\s*([NS])[\s,]+(\d{1,3})°\s*(\d{1,2})['′’‘]\s*(\d{1,2}(?:\.\d+)?)(?:["″”“]|['’]{2})?\s*([EW])/i;
const URL_RE = /https?:\/\/\S+|geo:[^\s?]*(?:\?[^\n]*)?/gi;
const AFTER_LINK = new Set(['.', ',', ';', ':', '!', '?', '"', "'"]);
const TRAILING = new Set([' ', ':', ';', ',', '–', '-']);
const COUNTRY = /(?:^|,)\s*(?:Switzerland|Schweiz|Suisse|Svizzera|Svizra|CH)\s*$/i;
const LABEL = /^(?:(?:my |current |live |shared )?location|dropped pin|pin|(?:mein )?standort|ort|adresse|address|position|lieu|emplacement|posizione|indirizzo|luogo|coordinates|koordinaten|treffpunkt|meeting point|here|hier|map|karte|link)\s*(?::\s*|$)/i;
const NUMBER = '\\d{1,4}\\s*[a-z]?(?:\\s*(?:bis|ter))?(?:\\s*[-/–]\\s*\\d{1,4}\\s*[a-z]?)?';
const STREET = new RegExp(`^\\p{L}.*?\\p{L}{3}\\.?\\s+${NUMBER}$`, 'iu');
const NUMBER_FIRST = new RegExp(`(^|,\\s*)(${NUMBER})\\s*,?\\s+((?:rue|ruelle|place|pl\\.|avenue|av\\.|chemin|ch\\.|route|rte\\.?|boulevard|bd|quai|allée|impasse|passage|promenade|sentier|via|viale|piazza|vicolo|strada)(?=\\s)[^,]*)`, 'giu');
const POSTCODE = /(?<![\p{L}\d.])(?:CH-)?[1-9]\d{3}\s+\p{L}/u;
const FIELDS = ['title', 'text', 'url'];

function point(lat: string, lng: string): [number, number] | undefined {
  const a = Number(lat);
  const o = Number(lng);
  if (!Number.isFinite(a) || !Number.isFinite(o) || Math.abs(a) > 90 || Math.abs(o) > 180 || (a === 0 && o === 0)) return undefined;
  return [o, a];
}

function pointOf(m: RegExpExecArray | null): [number, number] | undefined {
  const [lat, lng] = m ? m.slice(1).filter((g) => g !== undefined) : [];
  return lat !== undefined && lng !== undefined ? point(lat, lng) : undefined;
}

const decode = (s: string) => s.replace(/\+/g, ' ').replace(/(?:%[0-9a-f]{2})+/gi, (e) => { try { return decodeURIComponent(e); } catch { return e; } });

function trimEnd(s: string, chars: ReadonlySet<string>): string {
  let end = s.length;
  while (end > 0 && chars.has(s.charAt(end - 1))) end--;
  return s.slice(0, end);
}

const tidy = (s: string) => trimEnd(trimEnd(s.replace(/\s+/g, ' '), TRAILING).replace(COUNTRY, '').trim().slice(0, MAX_Q), TRAILING).trim();

function linkPoint(raw: string): { at: [number, number]; name?: string } | undefined {
  const link = decode(raw);
  const at = pointOf(PIN_AT.exec(link)) ?? pointOf(LINK_AT.exec(link)) ?? pointOf(OSM_AT.exec(link))
    ?? (SEARCH_LINK.test(link) ? undefined : pointOf(VIEW_AT.exec(link)));
  if (!at) return undefined;
  for (const re of LINK_NAMES) {
    const m = re.exec(raw);
    const name = m ? tidy(decode(m[1])) : '';
    if (/\p{L}/u.test(name) && !/\d\.\d/.test(name)) return { at, name };
  }
  return { at };
}

interface LineAddress { text: string; town?: string; before?: string; street: boolean; post: boolean }

function addressInLine(line: string): LineAddress | undefined {
  const parts = line.replace(NUMBER_FIRST, (_, before: string, n: string, street: string) => `${before}${street.trim()} ${n.trim()}`).split(/\s*,\s*/);
  const post = parts.map((p) => POSTCODE.exec(p)?.index);
  const street = parts.map((p, i) => STREET.test(p) || !!post[i]);
  const first = parts.findIndex((_, i) => street[i] || post[i] !== undefined);
  if (first < 0) return undefined;
  const lastPost = post.findLastIndex((at) => at !== undefined);
  const hasStreet = street.includes(true);
  const to = lastPost >= 0 ? Math.max(lastPost, street.lastIndexOf(true)) : parts.length - 1;
  return {
    text: parts.slice(hasStreet ? first : 0, to + 1).join(', '),
    town: lastPost >= 0 ? parts.slice(post.findIndex((at) => at !== undefined), to + 1).join(', ') : undefined,
    before: hasStreet && first > 0 ? parts.slice(0, first).join(', ') : undefined,
    street: hasStreet,
    post: lastPost >= 0,
  };
}

function addressIn(found: (LineAddress | undefined)[]): { q: string; used: number[]; before?: string } | undefined {
  for (let i = 0; i < found.length; i++) {
    const a = found[i];
    const above = found[i - 1];
    if (!a?.post) continue;
    if (!a.street && above?.street && !above.post) return { q: `${above.text}, ${a.town}`.slice(0, MAX_Q), used: [i - 1, i], before: above.before };
    return { q: a.text, used: [i], before: a.before };
  }
  const i = found.findIndex((a) => a?.street);
  return i < 0 ? undefined : { q: found[i]!.text, used: [i], before: found[i]!.before };
}

function geoQuery(query: string, place: SharedPlace) {
  const q = /(?:^|&)q=([^&]*)/.exec(query);
  if (!q) return;
  const text = decode(q[1]);
  const m = new RegExp(`^${num}\\s*,\\s*${num}\\s*(?:\\((.*)\\))?$`).exec(text.trim());
  const at = m && point(m[1], m[2]);
  if (at) { place.at = at; if (m[3]) place.name = tidy(m[3]); return; }
  if (!text.trim()) return;
  if (place.at) place.name = tidy(text);
  else place.q = tidy(text);
}

export function sharedPlace(shared: Shared): SharedPlace | null {
  const field = (s: string | null | undefined) => (s ?? '').slice(0, MAX_FIELD).trim();
  const title = field(shared.title);
  const text = field(shared.text);
  const url = field(shared.url);
  const all = [text, url, title].filter(Boolean).join('\n');
  if (!all) return null;
  const links = (all.match(URL_RE) ?? []).map((l) => trimEnd(l, AFTER_LINK));
  const lines = [text, title].join('\n').replace(URL_RE, ' ').split(/\n+/)
    .map((l) => tidy(l).replace(LABEL, '')).filter((l) => /\p{L}/u.test(l) && !DMS.test(l));
  const found = lines.map(addressInLine);
  const address = addressIn(found);
  const name = lines.find((_, i) => !address?.used.includes(i) && !found[i]?.post)
    ?? (address?.before && !/\d/.test(address.before) ? address.before : undefined);
  const label = name ?? address?.q;

  const geo = GEO.exec(all);
  if (geo) {
    const place: SharedPlace = {};
    const at = point(geo[1], geo[2]);
    if (at) place.at = at;
    if (geo[3]) geoQuery(geo[3], place);
    if (place.at && !place.name && label) place.name = label;
    if (place.at || place.q) return place;
  }
  for (const link of links) {
    const p = linkPoint(link);
    if (!p) continue;
    const lbl = name ?? p.name ?? address?.q;
    return lbl ? { at: p.at, name: lbl } : { at: p.at };
  }
  const at = pointOf(TEXT_AT.exec(all.replace(URL_RE, ' ')));
  if (at) return label ? { at, name: label } : { at };
  const d = DMS.exec(all);
  if (d) {
    const deg = (a: string, b: string, c: string, side: string) => (Number(a) + Number(b) / 60 + Number(c) / 3600) * (/[SW]/i.test(side) ? -1 : 1);
    const dmsAt = point(String(deg(d[1], d[2], d[3], d[4])), String(deg(d[5], d[6], d[7], d[8])));
    if (dmsAt) return label ? { at: dmsAt, name: label } : { at: dmsAt };
  }
  const fromLink = LINK_Q.exec(url) ?? LINK_Q.exec(all);
  const q = address?.q ?? (fromLink ? tidy(decode(fromLink[1] ?? fromLink[2])) : '');
  if (q) return name && name !== q ? { q, name } : { q };
  return name ? { q: name } : null;
}

export function sharedIn(hash: string, search: string): Shared | null {
  if (hash === '#go=share' || hash.startsWith('#go=share&')) {
    const p = new URLSearchParams(hash.slice(1));
    return { title: p.get('title'), text: p.get('text'), url: p.get('url') };
  }
  const p = new URLSearchParams(search);
  return FIELDS.some((k) => p.has(k)) ? { title: p.get('title'), text: p.get('text'), url: p.get('url') } : null;
}

export function withoutShare(search: string): string {
  const p = new URLSearchParams(search);
  if (!FIELDS.some((k) => p.has(k))) return search;
  for (const k of FIELDS) p.delete(k);
  const s = p.toString();
  return s ? '?' + s : '';
}
