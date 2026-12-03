import type { JourneyDest } from './app/state.ts';
import type { JourneyQuery } from './app/time-picker.ts';

export interface SharedJourney {
  from: JourneyDest;
  to: JourneyDest;
  mode: JourneyQuery['mode'];
  at: number; // Unix seconds for the selected connection
  rides: string; // ridesKey() of the connection; empty for a walk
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
  return { title, lngLat, kanteId, subtitle };
}

// ---- The link: '#r=' and eleven fields, separated by '~' (escaped inside a field): d|a + the time in base 36 ~ the
//      rides' key ~ start ~ its subtitle ~ destination ~ its subtitle ~ the destination's station id ~ start lng ~ lat
//      ~ destination lng ~ lat (5 decimals, about a metre; last, so the link ends in a digit that chat apps keep in
//      it). Text keeps ',', ':' and '/' and writes spaces as '+'. The share text says what the journey is; the link
//      carries only what is needed to plan it again and pick the same connection. ----
const SEP = '~';
const enc = (s: string | undefined) => encodeURIComponent(s || '').replace(/%2C/g, ',').replace(/%3A/g, ':').replace(/%2F/g, '/').replace(/%20/g, '+').replace(/~/g, '%7E');
const dec = (s: string) => decodeURIComponent(s.replace(/\+/g, ' '));
const coord = (n: number) => String(Math.round(n * 1e5) / 1e5);
const opt = (s: string) => s || undefined;

export function sharedJourneyUrl(page: string, shared: SharedJourney): string {
  const url = new URL(page);
  url.search = '';
  const { from, to } = shared;
  url.hash = 'r=' + [(shared.mode === 'arr' ? 'a' : 'd') + shared.at.toString(36), enc(shared.rides),
    enc(from.title), enc(from.subtitle), enc(to.title), enc(to.subtitle), enc(to.kanteId?.startsWith('st:') ? to.kanteId : ''),
    ...[...from.lngLat, ...to.lngLat].map(coord)].join(SEP);
  return url.href;
}

function validEnd(end: JourneyDest | null): boolean {
  return !!end && typeof end.title === 'string' && !!end.title.trim()
    && Array.isArray(end.lngLat) && end.lngLat.length === 2 && end.lngLat.every(Number.isFinite)
    && Math.abs(end.lngLat[0]) <= 180 && Math.abs(end.lngLat[1]) <= 90
    && (end.subtitle === undefined || typeof end.subtitle === 'string')
    && (end.kanteId === undefined || typeof end.kanteId === 'string');
}
function valid(s: SharedJourney): SharedJourney | null {
  if (!validEnd(s.from) || !validEnd(s.to) || (s.mode !== 'dep' && s.mode !== 'arr')
    || !Number.isSafeInteger(s.at) || !Number.isFinite(new Date(s.at * 1000).getTime()) || typeof s.rides !== 'string') return null;
  return { from: endpoint(s.from), to: endpoint(s.to), mode: s.mode, at: s.at, rides: s.rides };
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
    // The first links: the whole journey as JSON, its rides in full (the description is left out: the share text has it)
    if (hash.startsWith('#journey=')) {
      const s = valid(JSON.parse(decodeURIComponent(hash.slice('#journey='.length))) as SharedJourney);
      return s && { ...s, rides: ridesKey(s.rides) };
    }
  } catch { /* a link cut short or mistyped */ }
  return null;
}

export function sharedQuery(s: SharedJourney): JourneyQuery {
  // The time picker reads local wall time. Round outwards to keep this connection inside the search.
  const date = new Date((s.mode === 'arr' ? Math.ceil(s.at / 60) : Math.floor(s.at / 60)) * 60000);
  const pad = (n: number) => String(n).padStart(2, '0');
  return { mode: s.mode, date: `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())}`,
    time: `${pad(date.getHours())}:${pad(date.getMinutes())}` };
}
