// Builds src/line-color-data.ts: the colour each public transport line is known by (Bern's tram 9 is yellow,
// Zürich's tram 10 pink), for the badges, the rides on the map and the live vehicles (src/line-colors.ts).
//
//   node tools/build-line-colors.mts                       # download everything (a minute or two)
//   node tools/build-line-colors.mts --osm FILE.json       # use an Overpass answer already on disk
//   node tools/build-line-colors.mts --pbf [FILE.osm.pbf]  # ask the Geofabrik extract (tools/osm_pbf.py) instead of Overpass
//   node tools/build-line-colors.mts --timetable FILE.zip  # use a timetable archive already on disk
//   node tools/build-line-colors.mts --conflicts           # also list what was left out, and why
//
// Sources (see docs/line-colours.md):
//   - tools/line-colors-official.json: colours read from the operators' own network plans, line icons and
//     stylesheets, with where each was read. They count before OpenStreetMap's.
//   - OpenStreetMap: the `colour` of public transport route relations in and around Switzerland (Overpass; --pbf reads
//     the Swiss extract, which lacks the relations beyond the border: 8 of 1,810 lines in December 2026, docs/line-colours.md)
//   - opentransportdata.swiss ATLAS business organisations: the operators' abbreviations, which is how
//     OpenStreetMap names them ("VBZ", "TPG", "BOS/wimo"), with the number the timetable knows them by
//   - the national GTFS timetable: the operators' names as the Kante engine gives them, their lines, and where
//     each line goes (agency.txt, routes.txt, trips.txt and stops.txt, by range requests: 56 MB of the archive's 290)
//
// From OpenStreetMap a line gets a colour when relations of its operator carry its number and agree on the colour.
// The app is only told a line's operator and number, and an operator may have several lines under one number (SBB's
// S3 of Zürich, of Basel and of Luzern; PostAuto's 2 in four towns). Those are told apart by where they go: the
// table lists each with the destinations of its trips, and the app knows where a ride goes (its headsign).
import { execFileSync } from 'node:child_process';
import { closeSync, fstatSync, openSync, readFileSync, readSync, writeFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { inflateRawSync } from 'node:zlib';

const OUT = new URL('../src/line-color-data.ts', import.meta.url);
const OFFICIAL = new URL('./line-colors-official.json', import.meta.url);
const UA = 'Mozilla/5.0 (line colours builder)'; // opentransportdata.swiss turns away clients without a browser's
const CKAN = 'https://ckan.opendata.swiss/api/3/action/package_show?id=';
const OTD = 'https://data.opentransportdata.swiss';
// The Swiss server last: it has no relations beyond the border (the lines of Annemasse or Lörrach that the timetable has)
const OVERPASS = ['https://overpass-api.de/api/interpreter', 'https://overpass.kumi.systems/api/interpreter', 'https://overpass.osm.ch/api/interpreter'];
const OVERPASS_UA = 'line-colours-builder/1.0'; // overpass-api.de answers 406 to a script that calls itself a browser
// Switzerland and the lines that cross its border; relations of operators the timetable does not have are dropped
// (`center`: the middle of the relation's extent, which says which of an operator's lines "3" it is)
const QUERY = '[out:json][timeout:180];relation["type"~"^(route|route_master)$"]["colour"](45.8,5.9,47.85,10.55);out tags center;';

// Operators OpenStreetMap names by something the register does not list → the register's abbreviation
const ALIAS: Record<string, string> = {
  bernmobil: 'svb auto', paz: 'pag', 'pag graubunden': 'pag', 'blt auto': 'blt', tn: 'trn tn', 'trn auto rvt': 'trn rvt',
  'bos wimo': 'bos', 'bos rtb': 'bos', 'bos bsw': 'bos', 'ava szr': 'ava', lemanis: 'sbb',
};

/** How a line runs, as far as matching needs it: a bus line "10" is not the tram "10". */
type Kind = 'rail' | 'road' | 'water' | 'air';
const OSM_KIND: Record<string, Kind> = {
  train: 'rail', tram: 'rail', light_rail: 'rail', subway: 'rail', monorail: 'rail', funicular: 'rail',
  bus: 'road', trolleybus: 'road', share_taxi: 'road', ferry: 'water', aerialway: 'air',
};
function gtfsKind(type: number): Kind {
  if (type === 1000) return 'water';
  if (type === 1300 || type === 1303) return 'air';
  if ((type >= 200 && type < 300) || (type >= 700 && type < 800) || type === 1500) return 'road';
  return 'rail';
}

const NAMED: Record<string, string> = {
  red: 'FF0000', blue: '0000FF', green: '008000', yellow: 'FFFF00', violet: 'EE82EE', orange: 'FFA500', white: 'FFFFFF',
  yellowgreen: '9ACD32', grey: '808080', gray: '808080', brown: 'A52A2A', pink: 'FFC0CB', maroon: '800000', teal: '008080',
  navy: '000080', magenta: 'FF00FF', aqua: '00FFFF', fuchsia: 'FF00FF', lightblue: 'ADD8E6', black: '000000',
  purple: '800080', lime: '00FF00', cyan: '00FFFF', silver: 'C0C0C0', olive: '808000', gold: 'FFD700',
};
/** "#fdc210", "#abc", "red" → "FDC210"; null for what is no colour ("rot", "#ffa50"). */
function hex(text: string | undefined): string | null {
  const s = (text || '').trim().toLowerCase();
  if (/^#[0-9a-f]{6}$/.test(s)) return s.slice(1).toUpperCase();
  if (/^#[0-9a-f]{3}$/.test(s)) return [...s.slice(1)].map((c) => c + c).join('').toUpperCase();
  return NAMED[s] || null;
}
const rgb = (h: string) => [0, 2, 4].map((i) => parseInt(h.slice(i, i + 2), 16));
const apart = (a: string, b: string) => Math.max(...rgb(a).map((v, i) => Math.abs(v - rgb(b)[i])));
/** Names compared without case, accents and punctuation: "BOS/wimo" → "bos wimo". */
const norm = (s: string) => s.normalize('NFKD').replace(/[̀-ͯ]/g, '').toLowerCase().replace(/[^a-z0-9]+/g, ' ').trim();
/** A line's number as both sides write it: "S 7" → "S7", "007" → "7". */
const refOf = (s: string) => s.replace(/\s+/g, '').toUpperCase().replace(/^0+(?=\d)/, '');
const list = (s: string | undefined) => (s || '').split(';').map((x) => x.trim()).filter(Boolean);

async function get(url: string, init: RequestInit = {}): Promise<Response> {
  const res = await fetch(url, { ...init, headers: { 'User-Agent': UA, ...init.headers }, signal: AbortSignal.timeout(180000) });
  if (!res.ok) throw new Error(`HTTP ${res.status} for ${url}`);
  return res;
}
/** A semicolon- or comma-separated file with a header, quoted fields allowed → one record per row. */
function csv(text: string, sep: string): Record<string, string>[] {
  const rows: string[][] = [];
  let row: string[] = [], cell = '', quoted = false;
  const t = text.replace(/^﻿/, '');
  for (let i = 0; i < t.length; i++) {
    const ch = t[i];
    if (quoted) {
      if (ch === '"' && t[i + 1] === '"') { cell += '"'; i++; } else if (ch === '"') quoted = false; else cell += ch;
    } else if (ch === '"') quoted = true;
    else if (ch === sep) { row.push(cell); cell = ''; }
    else if (ch === '\n') { row.push(cell); rows.push(row); row = []; cell = ''; }
    else if (ch !== '\r') cell += ch;
  }
  if (cell || row.length) { row.push(cell); rows.push(row); }
  const head = rows.shift() || [];
  return rows.filter((r) => r.length > 1).map((r) => Object.fromEntries(head.map((h, i) => [h, r[i] ?? ''])));
}

// ---------------------------------------------------------------- the three sources

/** ATLAS: the business organisations in force today. */
async function organisations() {
  const meta = await (await get(CKAN + 'business-organisation-v2')).json() as { result: { resources: { download_url?: string; url?: string }[] } };
  const url = meta.result.resources.map((r) => r.download_url || r.url || '').find((u) => u.endsWith('actual-date-business-organisation.csv'));
  if (!url) throw new Error('ATLAS: no actual-date-business-organisation.csv');
  return csv(await (await get(url)).text(), ';');
}

/** The timetable year in force on a day: it changes on the second Sunday of December (as kante/scripts/fetch-data.sh). */
function timetableYear(d = new Date()) {
  const y = d.getUTCFullYear(), dow = new Date(Date.UTC(y, 11, 1)).getUTCDay(); // 0 = Sunday
  const change = Date.UTC(y, 11, ((7 - dow) % 7) + 1 + 7);
  return d.getTime() >= change ? y + 1 : y;
}
/** Bytes of an archive: its last `n`, or those from `from` to `to` (inclusive). On a server by range requests. */
interface Archive { tail(n: number): Promise<Buffer>; range(from: number, to: number): Promise<Buffer> }
function archiveAt(url: string): Archive {
  const ask = async (range: string) => Buffer.from(await (await get(url, { headers: { Range: `bytes=${range}` } })).arrayBuffer());
  return { tail: (n) => ask(`-${n}`), range: (from, to) => ask(`${from}-${to}`) };
}
function archiveOnDisk(file: string): Archive {
  const read = (from: number, to: number) => {
    const fd = openSync(file, 'r');
    try {
      const size = fstatSync(fd).size, start = Math.max(0, from < 0 ? size + from : from), buf = Buffer.alloc(Math.min(to, size - 1) - start + 1);
      readSync(fd, buf, 0, buf.length, start);
      return buf;
    } finally { closeSync(fd); }
  };
  return { tail: async (n) => read(-n, Infinity), range: async (from, to) => read(from, to) };
}
/** Files of a zip archive: the directory at its end, then each file's bytes. */
async function zipFiles(zip: Archive, names: string[]): Promise<Record<string, Buffer>> {
  const tail = await zip.tail(65536);
  const out: Record<string, Buffer> = {};
  for (let at = tail.indexOf(Buffer.from('PK\x01\x02', 'latin1')); at >= 0 && tail.readUInt32LE(at) === 0x02014b50;) {
    const nameLen = tail.readUInt16LE(at + 28), extraLen = tail.readUInt16LE(at + 30), commentLen = tail.readUInt16LE(at + 32);
    const name = tail.toString('utf8', at + 46, at + 46 + nameLen);
    let size = tail.readUInt32LE(at + 20), offset = tail.readUInt32LE(at + 42);
    // sizes and offsets past 4 GB are in the zip64 extra field, in the order: size, packed size, offset
    for (let x = at + 46 + nameLen, end = x + extraLen; x + 4 <= end; x += 4 + tail.readUInt16LE(x + 2)) {
      if (tail.readUInt16LE(x) !== 1) continue;
      let p = x + 4;
      if (tail.readUInt32LE(at + 24) === 0xffffffff) p += 8;
      if (size === 0xffffffff) { size = Number(tail.readBigUInt64LE(p)); p += 8; }
      if (offset === 0xffffffff) offset = Number(tail.readBigUInt64LE(p));
    }
    if (names.includes(name)) {
      const method = tail.readUInt16LE(at + 10);
      // the local header repeats the name and has an extra field of its own length
      const part = await zip.range(offset, offset + 30 + nameLen + 1024 + size);
      const start = 30 + part.readUInt16LE(26) + part.readUInt16LE(28);
      const data = part.subarray(start, start + size);
      out[name] = method === 0 ? data : inflateRawSync(data);
    }
    at += 46 + nameLen + extraLen + commentLen;
    if (at + 46 > tail.length) break;
  }
  for (const n of names) if (!(n in out)) throw new Error(`timetable: no ${n} in the archive`);
  return out;
}
/**
 * trips.txt (400 MB, every field quoted) → route → where its trips go (the headsign) → how many do. Read line by
 * line off the bytes: as one string it would be near the longest a string can be.
 */
function destinations(trips: Buffer): Map<string, Map<string, number>> {
  const out = new Map<string, Map<string, number>>();
  let at = trips.indexOf(10) + 1; // past the header: route_id,service_id,trip_id,trip_headsign,…
  while (at < trips.length) {
    let end = trips.indexOf(10, at);
    if (end < 0) end = trips.length;
    // the first four fields are within the line's first few hundred bytes
    const f = trips.toString('utf8', at, Math.min(end, at + 400)).split('","');
    if (f.length > 3) {
      const route = f[0].slice(1), to = out.get(route) || new Map<string, number>();
      out.set(route, to);
      to.set(f[3], (to.get(f[3]) || 0) + 1);
    }
    at = end + 1;
  }
  return out;
}
async function timetable(file: string | undefined) {
  const dataset = `timetable-${timetableYear()}-gtfs2020`;
  // the permalink leads to the newest archive; ranges are asked of where it ends up
  const zip = file ? archiveOnDisk(file) : archiveAt((await get(`${OTD}/en/dataset/${dataset}/permalink`, { headers: { Range: 'bytes=0-0' } })).url);
  const files = await zipFiles(zip, ['agency.txt', 'routes.txt', 'feed_info.txt', 'trips.txt', 'stops.txt']);
  const text = (name: string) => csv(files[name].toString('utf8'), ',');
  /** stop name → where it is, [latitude, longitude] */
  const stops = new Map<string, number[]>();
  for (const s of text('stops.txt')) if (!stops.has(s.stop_name) && s.stop_lat) stops.set(s.stop_name, [Number(s.stop_lat), Number(s.stop_lon)]);
  return { dataset, agencies: text('agency.txt'), routes: text('routes.txt'), feed: text('feed_info.txt')[0] || {}, to: destinations(files['trips.txt']), stops };
}

interface Relation { tags: Record<string, string>; center?: { lat: number; lon: number } }
async function relations(file: string | undefined, pbf: boolean): Promise<Relation[]> {
  if (file) return (JSON.parse(readFileSync(file, 'utf8')) as { elements: Relation[] }).elements;
  if (pbf) {
    // the same query, answered from the extract (about a minute)
    const next = process.argv[process.argv.indexOf('--pbf') + 1];
    const args = [fileURLToPath(new URL('./osm_pbf.py', import.meta.url)), ...(next && !next.startsWith('--') ? ['--pbf', next] : [])];
    const out = execFileSync(process.env.PYTHON ?? (process.platform === 'win32' ? 'python' : 'python3'), args, { input: QUERY, maxBuffer: 1 << 30, stdio: ['pipe', 'pipe', 'inherit'] });
    return (JSON.parse(out.toString('utf8')) as { elements: Relation[] }).elements;
  }
  // the public servers are often full: each in turn, a few rounds
  for (let round = 0; round < 4; round++) for (const api of OVERPASS) {
    try {
      const text = await (await get(api, { method: 'POST', body: new URLSearchParams({ data: QUERY }), headers: { 'User-Agent': OVERPASS_UA } })).text();
      const data = JSON.parse(text) as { elements: Relation[]; remark?: string };
      if (data.remark) throw new Error(data.remark);
      return data.elements;
    } catch (e) { console.error(`  ${api}: ${(e as Error).message.slice(0, 80)}`); }
  }
  throw new Error('OpenStreetMap: no Overpass server answered');
}

// ---------------------------------------------------------------- matching

const arg = (name: string) => { const i = process.argv.indexOf(name); return i > 0 ? process.argv[i + 1] : undefined; };
console.error('reading the operators, the timetable and the routes…');
const [orgs, tt, rels] = await Promise.all([organisations(), timetable(arg('--timetable')), relations(arg('--osm'), process.argv.includes('--pbf'))]);

const agencyName = new Map(tt.agencies.map((a) => [a.agency_id, a.agency_name.trim()]));
/** agency id → line number → the kinds of line it has under that number. */
const lines = new Map<string, Map<string, Set<Kind>>>();
/**
 * One line of an operator: the timetable's routes that go by one number in one place (the tram and the bus that
 * replaces it, a line the timetable has in two parts). Two bus lines "2" in two towns are two.
 */
interface Line {
  kinds: Set<Kind>;
  trips: number;
  /** Where its trips go, by name → how many of them. */
  to: Map<string, number>;
  /** …and where the most frequent of those places are, [latitude, longitude]: what tells it from its namesakes. */
  at: number[][];
  /** colour ("RRGGBB" or "RRGGBB TTTTTT") → how many of OpenStreetMap's relations say so. */
  votes: Map<string, number>;
  /** What those agree on (null: they disagree). */
  osm?: string | null;
  /** The operator's own (tools/line-colors-official.json). */
  own?: string;
}
/** operator name (several agencies may share one) → line number → its lines of that number. */
const linesOf = new Map<string, Map<string, Line[]>>();
const SAME_KM = 3;  // routes of one number that end this near each other are one line
const NEAR_KM = 60; // a relation is of the line that goes nearest its middle, if within this
const km = (a: number[], b: number[]) => Math.hypot((a[0] - b[0]) * 111.2, (a[1] - b[1]) * 111.2 * Math.cos(((a[0] + b[0]) * Math.PI) / 360));
const farness = (l: Line, p: number[]) => Math.min(Infinity, ...l.at.map((q) => km(p, q)));
/** Where a line mostly goes: the places of at least a fiftieth of its trips, the eight most frequent at most. */
const places = (l: Line) => [...l.to].sort((a, b) => b[1] - a[1] || (a[0] < b[0] ? -1 : 1)).filter(([, n]) => n * 50 >= l.trips).slice(0, 8)
  .map(([place]) => tt.stops.get(place)).filter((x): x is number[] => !!x);
function join(a: Line, b: Line): Line {
  for (const k of b.kinds) a.kinds.add(k);
  for (const [place, n] of b.to) a.to.set(place, (a.to.get(place) || 0) + n);
  a.trips += b.trips;
  a.at.push(...b.at);
  return a;
}
for (const r of tt.routes) {
  if (!r.route_short_name || !agencyName.has(r.agency_id)) continue;
  const ref = refOf(r.route_short_name), name = agencyName.get(r.agency_id)!, kind = gtfsKind(Number(r.route_type));
  const of = lines.get(r.agency_id) || new Map<string, Set<Kind>>();
  lines.set(r.agency_id, of);
  of.set(ref, (of.get(ref) || new Set<Kind>()).add(kind));
  // "Langnau i.E. | Langenthal": a train that divides goes to both
  const to = new Map<string, number>();
  let trips = 0;
  for (const [sign, n] of tt.to.get(r.route_id) || []) {
    trips += n;
    for (const place of sign.split(' | ')) if (place) to.set(place, (to.get(place) || 0) + n);
  }
  const byRef = linesOf.get(name) || new Map<string, Line[]>();
  linesOf.set(name, byRef);
  byRef.set(ref, [...(byRef.get(ref) || []), { kinds: new Set([kind]), trips, to, at: [], votes: new Map() }]);
}
for (const byRef of linesOf.values()) for (const [ref, routes] of byRef) {
  if (routes.length < 2) continue;
  for (const l of routes) l.at = places(l);
  const ls = routes.filter((l) => l.at.length).sort((a, b) => b.trips - a.trips);
  for (let again = true; again;) {
    again = false;
    for (let i = 0; i < ls.length && !again; i++) for (let j = i + 1; j < ls.length && !again; j++) {
      if (!ls[i].at.some((p) => farness(ls[j], p) <= SAME_KM)) continue;
      join(ls[i], ls[j]);
      ls.splice(j, 1);
      again = true;
    }
  }
  // A route that goes where the stops' list has no place of that name ("Inselbahnhof") is a line of its own, which
  // only its destinations tell apart; one that does not run this year goes with the main line.
  const all = [...ls, ...routes.filter((l) => !l.at.length && l.trips)];
  if (!all.length) all.push(routes[0]);
  for (const l of routes) if (!l.at.length && !l.trips && l !== all[0]) join(all[0], l);
  for (const l of all) l.at = places(l);
  byRef.set(ref, all);
}
// What an operator may be called → the agencies it is: by its own names (exact), or by its company's (the VBZ's
// trams run under "VBZ Fpl"; the lines of Neuchâtel and of La Chaux-de-Fonds are both TRN's, with the same numbers)
const exact = new Map<string, Set<string>>(), company = new Map<string, Set<string>>();
const add = (m: Map<string, Set<string>>, key: string, id: string) => { const k = norm(key); if (k) m.set(k, (m.get(k) || new Set<string>()).add(id)); };
for (const o of orgs) {
  const id = o.organisationNumber;
  if (!agencyName.has(id)) continue;
  for (const k of ['abbreviationDe', 'abbreviationFr', 'abbreviationIt', 'abbreviationEn', 'descriptionDe', 'descriptionFr', 'descriptionIt', 'descriptionEn']) add(exact, o[k], id);
  for (const k of ['transportCompanyAbbreviation', 'transportCompanyBusinessRegisterName']) add(company, o[k], id);
}
for (const [id, name] of agencyName) add(exact, name, id);

let used = 0, unknownOperator = 0, nUnplaced = 0;
for (const { tags, center } of rels) {
  const kind = OSM_KIND[tags.route || tags.route_master || ''], bg = hex(tags.colour);
  if (!kind || !bg || !tags.ref) continue;
  const text = hex(tags.text_colour || tags['colour:text']);
  const colour = text && apart(text, bg) > 60 ? `${bg} ${text}` : bg;
  let hit = false, known = false;
  for (const op of list(tags.operator)) {
    // "TPG: Globe Limo" runs lines of the TPG
    const key = norm(op), short = norm(op.split(':')[0]);
    const name = [key, ALIAS[key], short, ALIAS[short]].find((k) => k && (exact.has(k) || company.has(k)));
    if (!name) continue;
    known = true;
    for (const ref of list(tags.ref).map(refOf)) {
      const has = (id: string) => !!lines.get(id)?.get(ref)?.has(kind);
      // the agency of that name with this line, else one of its company
      let ids = [...(exact.get(name) || [])].filter(has);
      if (!ids.length) ids = [...(company.get(name) || [])].filter(has);
      for (const operator of new Set(ids.map((id) => agencyName.get(id)!))) {
        // which of the operator's lines of that number: the only one, else the one that goes nearest the relation
        const ls = (linesOf.get(operator)?.get(ref) || []).filter((l) => l.kinds.has(kind));
        let line: Line | undefined = ls[0];
        if (ls.length > 1) {
          const p = center && [center.lat, center.lon];
          line = p ? ls.reduce((a, b) => (farness(b, p) < farness(a, p) ? b : a)) : undefined;
          if (!line || farness(line, p!) > NEAR_KM) { nUnplaced++; continue; }
        }
        if (!line) continue;
        line.votes.set(colour, (line.votes.get(colour) || 0) + 1);
        hit = true;
      }
    }
  }
  if (hit) used++; else if (!known) unknownOperator++;
}

/** The colour most relations give, counting shades a few steps apart as one; null when they disagree. */
function agreed(by: Map<string, number>): string | null {
  const groups: { colour: string; n: number; top: number }[] = [];
  for (const [colour, n] of [...by].sort((a, b) => b[1] - a[1] || (a[0] < b[0] ? -1 : 1))) {
    const g = groups.find((x) => apart(x.colour.slice(0, 6), colour.slice(0, 6)) <= 16);
    if (g) g.n += n; else groups.push({ colour, n, top: n });
  }
  groups.sort((a, b) => b.n - a.n);
  const all = groups.reduce((s, g) => s + g.n, 0);
  return groups[0].n / all >= 0.75 ? groups[0].colour : null;
}

const byName = <T,>(m: Map<string, T>) => [...m].sort((a, b) => (a[0] < b[0] ? -1 : 1));
const byNumber = <T,>(m: Map<string, T>) => [...m].sort((a, b) => a[0].localeCompare(b[0], 'en', { numeric: true }));
/** A line by where it goes, for the lists of what was left out. */
const goes = (l: Line) => [...l.to].sort((a, b) => b[1] - a[1]).slice(0, 3).map(([place]) => place).join(' / ');
/** operator → the colour of nearly all its lines (the yellow of PostAuto): its other lines have that colour too. */
const house = new Map<string, string>();
let nConflicts = 0;
const conflicts: string[] = [];
for (const [operator, byRef] of byName(linesOf)) {
  const tally = new Map<string, number>(); // colour → how many of the operator's lines have it
  for (const [ref, ls] of byNumber(byRef)) for (const l of ls) {
    if (!l.votes.size) continue;
    l.osm = agreed(l.votes);
    if (l.osm) tally.set(l.osm, (tally.get(l.osm) || 0) + 1);
    else { nConflicts++; conflicts.push(`${operator} ${ref}: ${[...l.votes].map(([k, n]) => `${k}×${n}`).join(', ')}`); }
  }
  const [top, n] = [...tally].sort((a, b) => b[1] - a[1])[0] || ['', 0];
  const counted = [...tally.values()].reduce((x, y) => x + y, 0);
  if (counted >= 8 && n / counted >= 0.85) house.set(operator, top);
}

// ---------------------------------------------------------------- the operators' own colours

/** A network of tools/line-colors-official.json: what one source says, by operator (as the timetable names it) and line. */
interface OfficialNetwork {
  name: string;
  source: string;
  /** The days its colours hold, for a network that is renumbered at a timetable change (ISO dates, both inclusive). */
  from?: string;
  until?: string;
  /** Line "9", or "S3 @ Wetzikon ZH": the operator's S3 that goes to Wetzikon, where it has several. */
  operators: Record<string, Record<string, string>>;
}
const today = new Date().toISOString().slice(0, 10);
const dropped: string[] = [];
let nOfficial = 0, nNew = 0, nChanged = 0;
for (const net of (JSON.parse(readFileSync(OFFICIAL, 'utf8')) as { networks: OfficialNetwork[] }).networks) {
  if ((net.from && today < net.from) || (net.until && today > net.until)) continue;
  for (const [operator, of] of Object.entries(net.operators)) {
    const byRef = linesOf.get(operator);
    if (!byRef) { dropped.push(`${net.name}: the timetable has no operator "${operator}"`); continue; }
    for (const [key, colour] of Object.entries(of)) {
      const [number, place] = key.split(' @ ');
      if (!/^[0-9A-F]{6}( [0-9A-F]{6})?$/.test(colour)) { dropped.push(`${net.name}: ${operator} ${key} is "${colour}", no colour`); continue; }
      const ls = byRef.get(refOf(number)) || [];
      if (!ls.length) { dropped.push(`${net.name}: the timetable has no line ${number} of ${operator}`); continue; }
      // (a train that divides goes to both its ends: "Langnau i.E. | Langenthal" is either)
      const mine = place ? ls.filter((l) => place.split(' | ').some((p) => l.to.has(p))) : ls;
      if (!mine.length) { dropped.push(`${net.name}: no line ${number} of ${operator} goes to "${place}" (they go to ${ls.map(goes).join('; ')})`); continue; }
      if (mine.length > 1) { dropped.push(`${net.name}: ${operator} has several lines ${key}, to ${mine.map(goes).join('; ')}: say which ("${number} @ a place only it goes to")`); continue; }
      const line = mine[0];
      if (line.own) { // an earlier network has it; say so where the two disagree
        if (apart(line.own.slice(0, 6), colour.slice(0, 6)) > 24) dropped.push(`${net.name}: ${operator} ${key} is ${colour}, an earlier network has ${line.own}`);
        continue;
      }
      const was = line.osm || house.get(operator);
      if (!was) nNew++; else if (apart(was.slice(0, 6), colour.slice(0, 6)) > 60) nChanged++;
      line.own = colour;
      nOfficial++;
    }
  }
}

// ---------------------------------------------------------------- the table

/**
 * The places that tell a line from its namesakes: where at least a hundredth of its trips go (twelve places at
 * most), without those another line of the number goes to as well.
 */
const signs = (l: Line, others: Line[]) => [...l.to].sort((a, b) => b[1] - a[1] || (a[0] < b[0] ? -1 : 1))
  .filter(([place, n]) => n * 100 >= l.trips && !/[|;@]/.test(place) && !others.some((o) => (o.to.get(place) || 0) * 4 > n))
  .slice(0, 12).map(([place]) => place);
const data: Record<string, Record<string, string>> = {};
let nLines = 0, nPlaced = 0;
for (const [operator, byRef] of byName(linesOf)) {
  const out: Record<string, string> = {}, top = house.get(operator) || '';
  // a line in the operator's colour needs no entry of its own
  const colourOf = (l: Line) => { const c = l.own || l.osm || ''; return c === top ? '' : c; };
  for (const [ref, ls] of byNumber(byRef)) {
    const coloured = ls.filter(colourOf);
    if (!coloured.length) continue;
    if (ls.every((l) => colourOf(l) === colourOf(ls[0]))) { out[ref] = colourOf(ls[0]); nLines += ls.length; continue; }
    // several lines of the number: each that has a colour, with the places it goes to
    const alts = coloured.map((l) => ({ colour: colourOf(l), to: signs(l, ls.filter((o) => o !== l)) })).filter((a) => a.to.length);
    if (!alts.length) continue;
    out[ref] = alts.map((a) => `${a.colour}@${a.to.join(';')}`).join('|');
    nLines += alts.length;
    nPlaced++;
  }
  if (top) out['*'] = top;
  if (Object.keys(out).length) data[operator.toLowerCase()] = out;
}

const total = [...linesOf.values()].reduce((s, byRef) => s + [...byRef.values()].reduce((n, ls) => n + ls.length, 0), 0);
const body = Object.entries(data).map(([op, of]) => `  ${JSON.stringify(op)}: ${JSON.stringify(of)},`).join('\n');
writeFileSync(OUT, `// Generated by tools/build-line-colors.mts on ${today}; do not edit (see docs/line-colours.md).
// Line colours: the operators' own (tools/line-colors-official.json), else © OpenStreetMap contributors (ODbL).
// Operators and lines: opentransportdata.swiss (${tt.dataset}, version ${tt.feed.feed_version || '?'}).

/**
 * The colour each line is known by: the operator as the timetable names it, in lower case → the line's number
 * ("9", "S7") → "RRGGBB", or "RRGGBB TTTTTT" where the colour of the text is known too. "*": the operator's
 * other lines.
 *
 * A number the operator has for several lines (the S3 of Zürich, of Basel and of Luzern) lists those that have a
 * colour, "|" between: "COLOUR@PLACE;PLACE…", the colour and where the line's rides go (their headsigns): a ride
 * is of the line that goes where it goes.
 */
export const LINE_COLOR_DATA: Record<string, Record<string, string>> = {
${body}
};
`);
console.error(`${rels.length} relations with a colour: ${used} of the timetable's operators and lines, ${unknownOperator} of operators it does not have`);
console.error(`  left out: ${nUnplaced} of a number the operator has for several lines, nowhere near one of them; ${nConflicts} lines whose relations disagree`);
console.error(`${nOfficial} lines with the operator's own colour: ${nNew} that had none, ${nChanged} that had a clearly different one; ${dropped.length} left out`);
console.error(`${nLines} lines of ${Object.keys(data).length} operators are listed with a colour, ${nPlaced} numbers by where the line runs (the timetable has ${total} lines of ${linesOf.size} operators)`);
if (process.argv.includes('--conflicts')) console.error([...conflicts, ...dropped].join('\n'));
