// Builds src/line-color-data.ts: the colour each public transport line is known by (Bern's tram 9 is yellow,
// Zürich's tram 10 pink), for the badges, the rides on the map and the live vehicles (src/line-colors.ts).
//
//   node tools/build-line-colors.mts                 # download everything (about a minute)
//   node tools/build-line-colors.mts --osm FILE.json # use an Overpass answer already on disk
//   node tools/build-line-colors.mts --conflicts     # also list what was left out, and why
//
// Sources (see docs/line-colours.md):
//   - tools/line-colors-official.json: colours read from the operators' own network plans, line icons and
//     stylesheets, with where each was read. They count before OpenStreetMap's.
//   - OpenStreetMap: the `colour` of public transport route relations in and around Switzerland (Overpass)
//   - opentransportdata.swiss ATLAS business organisations: the operators' abbreviations, which is how
//     OpenStreetMap names them ("VBZ", "TPG", "BOS/wimo"), with the number the timetable knows them by
//   - the national GTFS timetable: the operators' names as the Kante engine gives them, and their lines
//     (only agency.txt and routes.txt are read, by range requests: the archive is 290 MB)
//
// From OpenStreetMap a line gets a colour when relations of its operator carry its number and agree on the colour.
// A number an operator has for several lines (SBB's S1 of Basel and of Zürich, PostAuto's 2 in four towns) gets none: the
// app is only told the operator and the number, so it could not tell them apart.
import { readFileSync, writeFileSync } from 'node:fs';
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
const QUERY = '[out:json][timeout:120];relation["type"~"^(route|route_master)$"]["colour"](45.8,5.9,47.85,10.55);out tags;';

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
/** Files of a zip archive on a server, read by range requests: the directory at its end, then each file's bytes. */
async function zipFiles(url: string, names: string[]): Promise<Record<string, string>> {
  const tail = Buffer.from(await (await get(url, { headers: { Range: 'bytes=-65536' } })).arrayBuffer());
  const out: Record<string, string> = {};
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
      const part = Buffer.from(await (await get(url, { headers: { Range: `bytes=${offset}-${offset + 30 + nameLen + 1024 + size}` } })).arrayBuffer());
      const start = 30 + part.readUInt16LE(26) + part.readUInt16LE(28);
      const data = part.subarray(start, start + size);
      out[name] = (method === 0 ? data : inflateRawSync(data)).toString('utf8');
    }
    at += 46 + nameLen + extraLen + commentLen;
    if (at + 46 > tail.length) break;
  }
  for (const n of names) if (!(n in out)) throw new Error(`timetable: no ${n} in the archive`);
  return out;
}
async function timetable() {
  const dataset = `timetable-${timetableYear()}-gtfs2020`;
  // the permalink leads to the newest archive; ranges are asked of where it ends up
  const url = (await get(`${OTD}/en/dataset/${dataset}/permalink`, { headers: { Range: 'bytes=0-0' } })).url;
  const files = await zipFiles(url, ['agency.txt', 'routes.txt', 'feed_info.txt']);
  return { dataset, agencies: csv(files['agency.txt'], ','), routes: csv(files['routes.txt'], ','), feed: csv(files['feed_info.txt'], ',')[0] || {} };
}

interface Relation { tags: Record<string, string> }
async function relations(file: string | undefined): Promise<Relation[]> {
  if (file) return (JSON.parse(readFileSync(file, 'utf8')) as { elements: Relation[] }).elements;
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
const [orgs, tt, rels] = await Promise.all([organisations(), timetable(), relations(arg('--osm'))]);

const agencyName = new Map(tt.agencies.map((a) => [a.agency_id, a.agency_name.trim()]));
/** agency id → line number → the kinds of line it has under that number. */
const lines = new Map<string, Map<string, Set<Kind>>>();
/**
 * operator name (several agencies may share one) → line number and kind → how many lines it has under it (a route
 * each). A tram and the bus that replaces it are one line; two bus lines "2" are not.
 */
const shared = new Map<string, Map<string, number>>();
/** …and the kinds of the relations that gave it a colour: those are the lines the colour is of. */
const coloured = new Map<string, Set<Kind>>();
const several = (operator: string, ref: string) => [...(coloured.get(`${operator}\n${ref}`) || [])].some((k) => (shared.get(operator)?.get(`${ref} ${k}`) || 0) > 1);
for (const r of tt.routes) {
  if (!r.route_short_name || !agencyName.has(r.agency_id)) continue;
  const of = lines.get(r.agency_id) || new Map<string, Set<Kind>>();
  lines.set(r.agency_id, of);
  const ref = refOf(r.route_short_name), name = agencyName.get(r.agency_id)!, kind = gtfsKind(Number(r.route_type));
  of.set(ref, (of.get(ref) || new Set<Kind>()).add(kind));
  const n = shared.get(name) || new Map<string, number>();
  shared.set(name, n);
  n.set(`${ref} ${kind}`, (n.get(`${ref} ${kind}`) || 0) + 1);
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

/** operator name → line number → colour ("RRGGBB" or "RRGGBB TTTTTT") → how many relations say so. */
const votes = new Map<string, Map<string, Map<string, number>>>();
let used = 0, unknownOperator = 0;
for (const { tags } of rels) {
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
      for (const id of ids) {
        const byRef = votes.get(agencyName.get(id)!) || new Map<string, Map<string, number>>();
        votes.set(agencyName.get(id)!, byRef);
        const by = byRef.get(ref) || new Map<string, number>();
        byRef.set(ref, by);
        by.set(colour, (by.get(colour) || 0) + 1);
        const at = `${agencyName.get(id)!}\n${ref}`;
        coloured.set(at, (coloured.get(at) || new Set<Kind>()).add(kind));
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

const data: Record<string, Record<string, string>> = {};
let nLines = 0, nConflicts = 0, nShared = 0;
const conflicts: string[] = [];
for (const [operator, byRef] of [...votes].sort((a, b) => (a[0] < b[0] ? -1 : 1))) {
  const out: Record<string, string> = {};
  const tally = new Map<string, number>(); // colour → how many of the operator's numbers have it
  for (const [ref, by] of [...byRef].sort((a, b) => a[0].localeCompare(b[0], 'en', { numeric: true }))) {
    const c = agreed(by);
    if (c) tally.set(c, (tally.get(c) || 0) + 1);
    if (several(operator, ref)) nShared++;
    else if (c) out[ref] = c;
    else { nConflicts++; conflicts.push(`${operator} ${ref}: ${[...by].map(([k, n]) => `${k}×${n}`).join(', ')}`); }
  }
  // An operator that paints nearly every line the same (the yellow of PostAuto): its other lines have that colour too
  const [top, n] = [...tally].sort((a, b) => b[1] - a[1])[0] || ['', 0];
  const counted = [...tally.values()].reduce((x, y) => x + y, 0);
  if (counted >= 8 && n / counted >= 0.85) {
    for (const r of Object.keys(out)) if (out[r] === top) delete out[r];
    out['*'] = top;
  }
  const refs = Object.keys(out);
  if (!refs.length) continue;
  nLines += refs.length;
  data[operator.toLowerCase()] = out;
}

// ---------------------------------------------------------------- the operators' own colours

/** A network of tools/line-colors-official.json: what one source says, by operator (as the timetable names it) and line. */
interface OfficialNetwork {
  name: string;
  source: string;
  /** The days its colours hold, for a network that is renumbered at a timetable change (ISO dates, both inclusive). */
  from?: string;
  until?: string;
  operators: Record<string, Record<string, string>>;
}
const today = new Date().toISOString().slice(0, 10);
const operators = new Set(agencyName.values());
const taken = new Set<string>(); // operator and line an earlier network has
const dropped: string[] = [];
let nOfficial = 0, nNew = 0, nChanged = 0;
for (const net of (JSON.parse(readFileSync(OFFICIAL, 'utf8')) as { networks: OfficialNetwork[] }).networks) {
  if ((net.from && today < net.from) || (net.until && today > net.until)) continue;
  for (const [operator, of] of Object.entries(net.operators)) {
    if (!operators.has(operator)) { dropped.push(`${net.name}: the timetable has no operator "${operator}"`); continue; }
    for (const [line, colour] of Object.entries(of)) {
      const ref = refOf(line), at = `${operator}\n${ref}`;
      if (taken.has(at)) continue;
      if (!/^[0-9A-F]{6}( [0-9A-F]{6})?$/.test(colour)) { dropped.push(`${net.name}: ${operator} ${line} is "${colour}", no colour`); continue; }
      // how many lines the operator has under the number, by kind: none is a line the timetable does not have (any
      // more); a tram with the buses that replace it is one line, two bus lines are not
      const n = (['rail', 'road', 'water', 'air'] as Kind[]).map((k) => shared.get(operator)?.get(`${ref} ${k}`) || 0).filter(Boolean);
      if (!n.length) { dropped.push(`${net.name}: the timetable has no line ${line} of ${operator}`); continue; }
      if (!n.includes(1)) { dropped.push(`${net.name}: ${operator} has several lines ${line}`); continue; }
      taken.add(at);
      const out = (data[operator.toLowerCase()] ||= {});
      const was = out[ref] || out['*'];
      if (!was) nNew++; else if (apart(was.slice(0, 6), colour.slice(0, 6)) > 60) nChanged++;
      out[ref] = colour;
      nOfficial++;
    }
  }
}
// in the order of the numbers, the operator's colour for the rest last
for (const [op, of] of Object.entries(data)) {
  const keys = Object.keys(of).filter((k) => k !== '*').sort((a, b) => a.localeCompare(b, 'en', { numeric: true }));
  data[op] = Object.fromEntries([...keys.map((k) => [k, of[k]]), ...(of['*'] ? [['*', of['*']]] : [])]);
}
nLines = Object.values(data).reduce((s, of) => s + Object.keys(of).filter((k) => k !== '*').length, 0);

const total = [...lines].reduce((s, [, of]) => s + of.size, 0);
const body = Object.entries(data).sort((a, b) => (a[0] < b[0] ? -1 : 1)).map(([op, of]) => `  ${JSON.stringify(op)}: ${JSON.stringify(of)},`).join('\n');
writeFileSync(OUT, `// Generated by tools/build-line-colors.mts on ${today}; do not edit (see docs/line-colours.md).
// Line colours: the operators' own (tools/line-colors-official.json), else © OpenStreetMap contributors (ODbL).
// Operators and lines: opentransportdata.swiss (${tt.dataset}, version ${tt.feed.feed_version || '?'}).

/**
 * The colour each line is known by: the operator as the timetable names it, in lower case → the line's number
 * ("9", "S7") → "RRGGBB", or "RRGGBB TTTTTT" where the colour of the text is known too. "*": the operator's
 * other lines.
 */
export const LINE_COLOR_DATA: Record<string, Record<string, string>> = {
${body}
};
`);
console.error(`${rels.length} relations with a colour: ${used} of the timetable's operators and lines, ${unknownOperator} of operators it does not have`);
console.error(`  left out: ${nShared} numbers an operator has for several lines, ${nConflicts} whose relations disagree`);
console.error(`${nOfficial} lines with the operator's own colour: ${nNew} that had none, ${nChanged} that had a clearly different one; ${dropped.length} left out`);
console.error(`${nLines} lines of ${Object.keys(data).length} operators are listed with a colour (the timetable has ${total} lines of ${lines.size} operators)`);
if (process.argv.includes('--conflicts')) console.error([...conflicts, ...dropped].join('\n'));
