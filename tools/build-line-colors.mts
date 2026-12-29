// Builds apps/web/src/line-color-data.ts from tools/line-colors-official.json, OSM route relations, ATLAS orgs & GTFS timetable.
// Usage: node tools/build-line-colors.mts [--osm FILE.json] [--pbf FILE.osm.pbf] [--timetable FILE.zip] [--conflicts]
import { execFileSync } from 'node:child_process';
import { closeSync, fstatSync, openSync, readFileSync, readSync, writeFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { inflateRawSync } from 'node:zlib';
import { ensure, fold, inc, kv, opt, otdFileUrl, parseCsv, pyBin, sum, todayIso, zipEntries } from './lib.mts';

const OUT = new URL('../apps/web/src/line-color-data.ts', import.meta.url),
  OFFICIAL = new URL('./line-colors-official.json', import.meta.url);
const UA = 'Mozilla/5.0 (line colours builder)',
  OTD = 'https://data.opentransportdata.swiss';
const QUERY =
  '[out:json][timeout:180];relation["type"~"^(route|route_master)$"]["colour"](45.8,5.9,47.85,10.55);out tags center;';
const ALIAS = kv(
  'bernmobil:svb auto|paz:pag|pag graubunden:pag|blt auto:blt|tn:trn tn|trn auto rvt:trn rvt|bos wimo:bos|bos rtb:bos|bos bsw:bos|ava szr:ava|lemanis:sbb',
);
type Kind = 'rail' | 'road' | 'water' | 'air';
const OSM_KIND = kv(
  'train:rail|tram:rail|light_rail:rail|subway:rail|monorail:rail|funicular:rail|bus:road|trolleybus:road|share_taxi:road|ferry:water|aerialway:air',
) as Record<string, Kind>;
const gtfsKind = (t: number): Kind =>
  t === 1000
    ? 'water'
    : t === 1300 || t === 1303
      ? 'air'
      : (t >= 200 && t < 300) || (t >= 700 && t < 800) || t === 1500
        ? 'road'
        : 'rail';
const NAMED = kv(
  [
    'red:FF0000 blue:0000FF green:008000 yellow:FFFF00 violet:EE82EE orange:FFA500 white:FFFFFF yellowgreen:9ACD32 grey:808080 gray:808080 brown:A52A2A',
    'pink:FFC0CB maroon:800000 teal:008080 navy:000080 magenta:FF00FF aqua:00FFFF fuchsia:FF00FF lightblue:ADD8E6 black:000000 purple:800080 lime:00FF00',
    'cyan:00FFFF silver:C0C0C0 olive:808000 gold:FFD700',
  ].join(' '),
  ' ',
);
const hex = (text: string | undefined, s = (text || '').trim().toLowerCase()) =>
  /^#[0-9a-f]{6}$/.test(s)
    ? s.slice(1).toUpperCase()
    : /^#[0-9a-f]{3}$/.test(s)
      ? [...s.slice(1)]
          .map((c) => c + c)
          .join('')
          .toUpperCase()
      : NAMED[s] || null;
const apart = (a: string, b: string) =>
  Math.max(...[0, 2, 4].map((i) => Math.abs(parseInt(a.slice(i, i + 2), 16) - parseInt(b.slice(i, i + 2), 16))));
const norm = (s: string) => fold(s, true),
  refOf = (s: string) =>
    s
      .replace(/\s+/g, '')
      .toUpperCase()
      .replace(/^0+(?=\d)/, '');
const list = (s: string | undefined) =>
  (s || '')
    .split(';')
    .map((x) => x.trim())
    .filter(Boolean);
const sortVal = (m: Map<string, number>) => [...m].sort((a, b) => b[1] - a[1] || (a[0] < b[0] ? -1 : 1));
const get = async (url: string, init: RequestInit = {}) => {
  const res = await fetch(url, {
    ...init,
    headers: { 'User-Agent': UA, ...init.headers },
    signal: AbortSignal.timeout(180000),
  });
  if (!res.ok) throw new Error(`HTTP ${res.status} for ${url}`);
  return res;
};
async function timetable(file: string) {
  const d = new Date(),
    y = d.getUTCFullYear(),
    dow = new Date(Date.UTC(y, 11, 1)).getUTCDay();
  const dataset = `timetable-${d.getTime() >= Date.UTC(y, 11, ((7 - dow) % 7) + 8) ? y + 1 : y}-gtfs2020`;
  const urlP = file
    ? null
    : get(`${OTD}/en/dataset/${dataset}/permalink`, { headers: { Range: 'bytes=0-0' } }).then((r) => r.url);
  async function fetchRange(from: number, to?: number) {
    if (!file)
      return Buffer.from(
        await (
          await get(await urlP!, { headers: { Range: `bytes=${to == null ? from : `${from}-${to}`}` } })
        ).arrayBuffer(),
      );
    const fd = openSync(file, 'r');
    try {
      const size = fstatSync(fd).size,
        start = Math.max(0, from < 0 ? size + from : from),
        buf = Buffer.alloc(Math.min(to ?? Infinity, size - 1) - start + 1);
      readSync(fd, buf, 0, buf.length, start);
      return buf;
    } finally {
      closeSync(fd);
    }
  }
  const tail = await fetchRange(-65536),
    names = ['agency.txt', 'routes.txt', 'feed_info.txt', 'trips.txt', 'stops.txt'];
  const files: Record<string, Buffer> = {},
    cdAt = tail.indexOf(Buffer.from('PK\x01\x02', 'latin1'));
  for (const e of cdAt >= 0 ? zipEntries(tail, cdAt) : []) {
    if (!names.includes(e.name)) continue;
    const part = await fetchRange(e.offset, e.offset + 30 + e.nameLen + 1024 + e.size);
    const start = 30 + part.readUInt16LE(26) + part.readUInt16LE(28),
      slice = part.subarray(start, start + e.size);
    files[e.name] = e.method === 0 ? slice : inflateRawSync(slice);
  }
  for (const n of names) if (!(n in files)) throw new Error(`timetable: no ${n} in archive`);
  const text = (n: string) => parseCsv(files[n].toString('utf8'), ','),
    to = new Map<string, Map<string, number>>(),
    trips = files['trips.txt'];
  for (let at = trips.indexOf(10) + 1; at < trips.length; ) {
    const nl = trips.indexOf(10, at),
      end = nl < 0 ? trips.length : nl,
      f = trips.toString('utf8', at, Math.min(end, at + 400)).split('","');
    if (f.length > 3)
      inc(
        ensure(to, f[0].slice(1), () => new Map()),
        f[3],
      );
    at = end + 1;
  }
  const stops = new Map<string, number[]>();
  for (const s of text('stops.txt'))
    if (!stops.has(s.stop_name) && s.stop_lat) stops.set(s.stop_name, [+s.stop_lat, +s.stop_lon]);
  return {
    dataset,
    agencies: text('agency.txt'),
    routes: text('routes.txt'),
    feed: text('feed_info.txt')[0] || {},
    to,
    stops,
  };
}
type Relation = { tags: Record<string, string>; center?: { lat: number; lon: number } };
const osmFile = opt('--osm'),
  pbf = opt('--pbf');
console.error('reading operators, timetable and OSM routes…');
const [orgs, tt, rels] = await Promise.all([
  otdFileUrl('business-organisation-v2', 'actual-date-business-organisation.csv').then(async (u) =>
    parseCsv(await (await get(u)).text(), ';'),
  ),
  timetable(opt('--timetable')),
  (async (): Promise<Relation[]> => {
    const args = [fileURLToPath(new URL('./osm_pbf.py', import.meta.url)), '--around', ...(pbf ? ['--pbf', pbf] : [])];
    const raw = osmFile
      ? readFileSync(osmFile, 'utf8')
      : execFileSync(pyBin(), args, { input: QUERY, maxBuffer: 1 << 30, stdio: ['pipe', 'pipe', 'inherit'] }).toString(
          'utf8',
        );
    return (JSON.parse(raw) as { elements: Relation[] }).elements;
  })(),
]);
interface Line {
  kinds: Set<Kind>;
  trips: number;
  to: Map<string, number>;
  at: number[][];
  votes: Map<string, number>;
  osm?: string | null;
  own?: string;
}
const agencyName = new Map(tt.agencies.map((a) => [a.agency_id, a.agency_name.trim()]));
const lines = new Map<string, Map<string, Set<Kind>>>(),
  linesOf = new Map<string, Map<string, Line[]>>();
const km = (a: number[], b: number[]) =>
  Math.hypot((a[0] - b[0]) * 111.2, (a[1] - b[1]) * 111.2 * Math.cos(((a[0] + b[0]) * Math.PI) / 360));
const farness = (l: Line, p: number[]) => Math.min(Infinity, ...l.at.map((q) => km(p, q)));
const places = (l: Line) =>
  sortVal(l.to)
    .filter(([, n]) => n * 50 >= l.trips)
    .slice(0, 8)
    .map(([p]) => tt.stops.get(p))
    .filter((x): x is number[] => Boolean(x));
function joinLine(a: Line, b: Line) {
  for (const k of b.kinds) a.kinds.add(k);
  for (const [p, n] of b.to) inc(a.to, p, n);
  a.trips += b.trips;
  a.at.push(...b.at);
}
for (const r of tt.routes) {
  if (!r.route_short_name || !agencyName.has(r.agency_id)) continue;
  const ref = refOf(r.route_short_name),
    name = agencyName.get(r.agency_id)!,
    kind = gtfsKind(+r.route_type),
    to = new Map<string, number>();
  ensure(
    ensure(lines, r.agency_id, () => new Map()),
    ref,
    () => new Set(),
  ).add(kind);
  let trips = 0;
  for (const [sign, n] of tt.to.get(r.route_id) || []) {
    trips += n;
    for (const p of sign.split(' | ')) if (p) inc(to, p, n);
  }
  ensure(
    ensure(linesOf, name, () => new Map()),
    ref,
    () => [],
  ).push({ kinds: new Set([kind]), trips, to, at: [], votes: new Map() });
}
for (const byRef of linesOf.values())
  for (const [ref, routes] of byRef) {
    if (routes.length <= 1) continue;
    for (const l of routes) l.at = places(l);
    const ls = routes.filter((l) => l.at.length).sort((a, b) => b.trips - a.trips);
    for (let i = 0; i < ls.length; i++) {
      const j = ls.findIndex((b, idx) => idx > i && ls[i].at.some((p) => farness(b, p) <= 3));
      if (j >= 0) {
        joinLine(ls[i], ls.splice(j, 1)[0]);
        i = -1;
      }
    }
    const all = [...ls, ...routes.filter((l) => !l.at.length && l.trips)];
    if (!all.length) all.push(routes[0]);
    for (const l of routes) if (!l.at.length && !l.trips && l !== all[0]) joinLine(all[0], l);
    for (const l of all) l.at = places(l);
    byRef.set(ref, all);
  }
const exact = new Map<string, Set<string>>(),
  company = new Map<string, Set<string>>();
const addName = (m: Map<string, Set<string>>, key: string, id: string) =>
  norm(key) && ensure(m, norm(key), () => new Set()).add(id);
const ORG_COLS =
  'abbreviationDe abbreviationFr abbreviationIt abbreviationEn descriptionDe descriptionFr descriptionIt descriptionEn'.split(
    ' ',
  );
for (const o of orgs)
  if (agencyName.has(o.organisationNumber)) {
    for (const k of ORG_COLS) addName(exact, o[k], o.organisationNumber);
    for (const k of ['transportCompanyAbbreviation', 'transportCompanyBusinessRegisterName'])
      addName(company, o[k], o.organisationNumber);
  }
for (const [id, name] of agencyName) addName(exact, name, id);
let used = 0,
  unknownOperator = 0,
  nUnplaced = 0,
  nConflicts = 0,
  nOfficial = 0,
  nNew = 0,
  nChanged = 0;
for (const { tags, center } of rels) {
  const kind = OSM_KIND[tags.route || tags.route_master || ''],
    bg = hex(tags.colour);
  if (!kind || !bg || !tags.ref) continue;
  const text = hex(tags.text_colour || tags['colour:text']),
    colour = text && apart(text, bg) > 60 ? `${bg} ${text}` : bg;
  let hit = false,
    known = false;
  for (const op of list(tags.operator)) {
    const key = norm(op),
      short = norm(op.split(':')[0]),
      name = [key, ALIAS[key], short, ALIAS[short]].find((k) => k && (exact.has(k) || company.has(k)));
    if (!name) continue;
    known = true;
    for (const ref of list(tags.ref).map(refOf)) {
      const has = (id: string) => Boolean(lines.get(id)?.get(ref)?.has(kind)),
        ids = [...(exact.get(name) || [])].filter(has);
      const matched = ids.length ? ids : [...(company.get(name) || [])].filter(has);
      for (const operator of new Set(matched.map((id) => agencyName.get(id)!))) {
        const ls = (linesOf.get(operator)?.get(ref) || []).filter((l) => l.kinds.has(kind)),
          p = center && [center.lat, center.lon];
        const line =
          ls.length <= 1 ? ls[0] : p ? ls.reduce((a, b) => (farness(b, p) < farness(a, p) ? b : a)) : undefined;
        if (ls.length > 1 && (!line || farness(line, p!) > 60)) nUnplaced++;
        else if (line) {
          inc(line.votes, colour);
          hit = true;
        }
      }
    }
  }
  if (hit) used++;
  else if (!known) unknownOperator++;
}
function agreed(by: Map<string, number>) {
  const groups: { colour: string; n: number }[] = [];
  for (const [colour, n] of sortVal(by)) {
    const g = groups.find((x) => apart(x.colour.slice(0, 6), colour.slice(0, 6)) <= 16);
    if (g) g.n += n;
    else groups.push({ colour, n });
  }
  groups.sort((a, b) => b.n - a.n);
  return groups[0].n / sum(groups.map((g) => g.n)) >= 0.75 ? groups[0].colour : null;
}
const byName = <T,>(m: Map<string, T>) => [...m].sort((a, b) => (a[0] < b[0] ? -1 : 1));
const byNumber = <T,>(m: Map<string, T>) => [...m].sort((a, b) => a[0].localeCompare(b[0], 'en', { numeric: true }));
const goes = (l: Line) =>
  sortVal(l.to)
    .slice(0, 3)
    .map(([p]) => p)
    .join(' / ');
const house = new Map<string, string>(),
  conflicts: string[] = [],
  dropped: string[] = [];
for (const [operator, byRef] of byName(linesOf)) {
  const tally = new Map<string, number>();
  for (const [ref, ls] of byNumber(byRef))
    for (const l of ls)
      if (l.votes.size) {
        if ((l.osm = agreed(l.votes))) inc(tally, l.osm);
        else {
          nConflicts++;
          conflicts.push(`${operator} ${ref}: ${[...l.votes].map(([k, n]) => `${k}×${n}`).join(', ')}`);
        }
      }
  const [top, n] = [...tally].sort((a, b) => b[1] - a[1])[0] || ['', 0],
    counted = sum([...tally.values()]);
  if (counted >= 8 && n / counted >= 0.85) house.set(operator, top);
}
const today = todayIso();
type OfficialNet = {
  name: string;
  source: string;
  from?: string;
  until?: string;
  operators: Record<string, Record<string, string>>;
};
for (const net of (JSON.parse(readFileSync(OFFICIAL, 'utf8')) as { networks: OfficialNet[] }).networks) {
  if ((net.from && today < net.from) || (net.until && today > net.until)) continue;
  for (const [operator, of] of Object.entries(net.operators)) {
    const byRef = linesOf.get(operator);
    if (!byRef) {
      dropped.push(`${net.name}: no operator "${operator}"`);
      continue;
    }
    for (const [key, colour] of Object.entries(of)) {
      const [number, place] = key.split(' @ '),
        ls = byRef.get(refOf(number)) || [];
      const mine = place ? ls.filter((l) => place.split(' | ').some((p) => l.to.has(p))) : ls;
      if (!/^[0-9A-F]{6}( [0-9A-F]{6})?$/.test(colour))
        dropped.push(`${net.name}: ${operator} ${key} bad colour "${colour}"`);
      else if (mine.length !== 1)
        dropped.push(
          `${net.name}: ${operator} ${key} matched ${mine.length} (${(mine.length ? mine : ls).map(goes).join('; ')})`,
        );
      else if (mine[0].own) {
        if (apart(mine[0].own.slice(0, 6), colour.slice(0, 6)) > 24)
          dropped.push(`${net.name}: ${operator} ${key} ${colour} vs ${mine[0].own}`);
      } else {
        const was = mine[0].osm || house.get(operator);
        if (!was) nNew++;
        else if (apart(was.slice(0, 6), colour.slice(0, 6)) > 60) nChanged++;
        [mine[0].own, nOfficial] = [colour, nOfficial + 1];
      }
    }
  }
}
const signs = (l: Line, others: Line[]) =>
  sortVal(l.to)
    .filter(([p, n]) => n * 100 >= l.trips && !/[|;@]/.test(p) && !others.some((o) => (o.to.get(p) || 0) * 4 > n))
    .slice(0, 12)
    .map(([p]) => p);
const data: Record<string, Record<string, string>> = {};
let nLines = 0,
  nPlaced = 0;
for (const [operator, byRef] of byName(linesOf)) {
  const out: Record<string, string> = {},
    top = house.get(operator) || '';
  const colourOf = (l: Line) => ((l.own || l.osm || '') === top ? '' : l.own || l.osm || '');
  for (const [ref, ls] of byNumber(byRef)) {
    const coloured = ls.filter(colourOf);
    if (!coloured.length) continue;
    if (ls.every((l) => colourOf(l) === colourOf(ls[0]))) [out[ref], nLines] = [colourOf(ls[0]), nLines + ls.length];
    else {
      const alts = coloured
        .map((l) => ({
          colour: colourOf(l),
          to: signs(
            l,
            ls.filter((o) => o !== l),
          ),
        }))
        .filter((a) => a.to.length);
      if (alts.length)
        [out[ref], nLines, nPlaced] = [
          alts.map((a) => `${a.colour}@${a.to.join(';')}`).join('|'),
          nLines + alts.length,
          nPlaced + 1,
        ];
    }
  }
  if (top) out['*'] = top;
  if (Object.keys(out).length) data[operator.toLowerCase()] = out;
}
const total = sum([...linesOf.values()].map((byRef) => sum([...byRef.values()].map((ls) => ls.length))));
const body = Object.entries(data)
  .map(([op, of]) => `  ${JSON.stringify(op)}: ${JSON.stringify(of)},`)
  .join('\n');
const header =
  `// Generated by tools/build-line-colors.mts on ${today}; do not edit (see docs/line-colours.md).\n` +
  `// Line colours: the operators' own (tools/line-colors-official.json), else © OpenStreetMap contributors (ODbL).\n` +
  `// Operators and lines: opentransportdata.swiss (${tt.dataset}, version ${tt.feed.feed_version || '?'}).\n\n` +
  `/**
 * The colour each line is known by: the operator as the timetable names it, in lower case → the line's number
 * ("9", "S7") → "RRGGBB", or "RRGGBB TTTTTT" where the colour of the text is known too. "*": the operator's
 * other lines.
 *
 * A number the operator has for several lines (the S3 of Zürich, of Basel and of Luzern) lists those that have a
 * colour, "|" between: "COLOUR@PLACE;PLACE…", the colour and where the line's rides go (their headsigns): a ride
 * is of the line that goes where it goes.
 */`;
writeFileSync(
  OUT,
  `${header}\nexport const LINE_COLOR_DATA: Record<string, Record<string, string>> = {\n${body}\n};\n`,
);
console.error(
  `${rels.length} relations: ${used} matched, ${unknownOperator} unknown op, ${nUnplaced} unplaced, ${nConflicts} conflicts; ` +
    `${nOfficial} official (${nNew} new, ${nChanged} changed, ${dropped.length} dropped); ` +
    `wrote ${nLines} lines / ${Object.keys(data).length} ops (${nPlaced} placed; timetable ${total}/${linesOf.size})`,
);
if (process.argv.includes('--conflicts')) console.error([...conflicts, ...dropped].join('\n'));
