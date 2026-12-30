// Shared helpers for tools/ data builders and CLI scripts (docs/places-data.md).
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import crypto from 'node:crypto';
import { once } from 'node:events';
import fs from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createInterface } from 'node:readline';
import { Readable } from 'node:stream';
import { pipeline } from 'node:stream/promises';
import { fileURLToPath } from 'node:url';
import vm from 'node:vm';
import zlib from 'node:zlib';
import { createClient, type Client } from '@connectrpc/connect';
import { createGrpcWebTransport } from '@connectrpc/connect-web';
import { Engine, LocalEngine } from '../apps/web/src/gen/kante/v1/engine_pb.js';
import { local } from '../engine/client/local.mjs';

export type R = Record<string, any>;
export interface LatLon {
  lat: number;
  lon: number;
}
export type LonLat = [lon: number, lat: number];
export type OsmTags = Record<string, string>;
export interface OverpassElement {
  type: 'node' | 'way' | 'relation';
  id: number;
  lat?: number;
  lon?: number;
  center?: LatLon;
  tags?: OsmTags;
}
export type Located = OverpassElement & { canton: string };
export interface OsmJob {
  id: string;
  statements: string[];
  canton: string | null;
  bbox?: string;
}
export interface RegAddress {
  e: number;
  n: number;
  street: string;
  nr: string;
  zip: string;
}
export type PlaceGroup =
  'lodging' | 'health' | 'food_drink' | 'attractions_culture' | 'worship' | 'shopping' | 'services' | 'leisure_sport';
/** The server's address, as the apps have it. */
export const ENGINE_URL: string = JSON.parse(
  fs.readFileSync(new URL('../shared/server.json', import.meta.url), 'utf8'),
).engine;
export const BERN = { S: 46.9, W: 7.34, N: 46.99, E: 7.5 },
  BERN_BBOX = '46.9,7.34,46.99,7.5';
export const CH = { S: 45.8, W: 5.95, N: 47.81, E: 10.5 },
  CH_WIDE = { S: 45.8, W: 5.9, N: 47.9, E: 10.6 };
export const CANTONS = 'AG AI AR BE BL BS FR GE GL GR JU LU NE NW OW SG SH SO SZ TG TI UR VD VS ZG ZH'.split(' '),
  ORDER = { node: 0, way: 1, relation: 2 };
export const FEE_FREE = /gebührenfrei|kostenlos|gratis|gratuit|gratuito|unentgeltlich|\bfree\b/i;
export const FEE_NOT_FREE = /(?:eurokey|pissoir)\s*(?:gratis|kostenlos)|(?:gratis|kostenlos)\s*mit\s*eurokey/gi;
export const FEE_PAID =
  /kostenpflichtig|payant|a pagamento|gebühr(?!enfrei)|münz|kreditkart|franken|\b(?:fr|chf|sfr)\.?\s*\d|\d\s*(?:chf|fr\.|rp\.?)(?!\w)|\d\.[-–]/i;
export const pyBin = () => process.env.PYTHON ?? (process.platform === 'win32' ? 'python' : 'python3');
export const todayIso = () => new Date().toISOString().slice(0, 10);
export const words = (...p: string[]) => new Set(p.join(' ').split(' '));
export const kv = (s: string, sep = '|', eq = ':'): Record<string, string> =>
  Object.fromEntries(s.split(sep).map((p) => p.split(eq)));
export const inBox = (p: LatLon, b: { S: number; W: number; N: number; E: number }) =>
  p.lat >= b.S && p.lat <= b.N && p.lon >= b.W && p.lon <= b.E;
export const sleep = (ms: number) => new Promise<void>((r) => setTimeout(r, ms));
export const r6 = (x: number) => Math.round(x * 1e6) / 1e6;
export const sum = (xs: readonly number[]) => xs.reduce((a, b) => a + b, 0);
export const mean = (xs: readonly number[]) => sum(xs) / xs.length;
export const sortObj = <T,>(e: [string, T][]) => Object.fromEntries(e.sort(([a], [b]) => (a < b ? -1 : 1)));
export const metres = (a: LatLon, b: LatLon, k = 111320) =>
  Math.hypot((a.lat - b.lat) * k, (a.lon - b.lon) * k * Math.cos((a.lat * Math.PI) / 180));
export const opt = (k: string, def = '', argv = process.argv.slice(2)) =>
  (argv.indexOf(k) >= 0 && argv[argv.indexOf(k) + 1]) || def;
export const ensure = <K, V>(m: Map<K, V>, k: K, init: () => V) => m.get(k) ?? m.set(k, init()).get(k)!;
export const inc = (m: Map<string, number>, k: string, d = 1) => m.set(k, (m.get(k) || 0) + d);
export const pct = (k: number, n: number, d = 1) => `${k} (${n ? ((k / n) * 100).toFixed(d) : 0}%)`;
export const sha1 = (s: string | Buffer) => crypto.createHash('sha1').update(s).digest('hex');
export const fold = (s: string, ascii = false) =>
  s
    .normalize(ascii ? 'NFKD' : 'NFD')
    .replace(/[\u0300-\u036f]/g, '')
    .toLowerCase()
    .replace(ascii ? /[^a-z0-9]+/g : /[^\p{L}\p{N}]+/gu, ' ')
    .trim();
export const quantile = (xs: readonly number[], q: number) =>
  xs.length ? xs.slice().sort((a, b) => a - b)[Math.min(xs.length - 1, Math.floor(q * xs.length))] : NaN;
export function die(msg: string, code = 1): never {
  console.error(msg);
  process.exit(code);
}
export const runCmd = (
  cmds: Record<string, (argv: string[]) => unknown>,
  usage: string,
  exitCode = 1,
  [cmd, ...rest] = process.argv.slice(2),
) => (cmds[cmd] ? cmds[cmd](rest) : die(usage, exitCode));
export function loadPlatforms(
  file: string | URL = new URL('../data/stops/platforms.js', import.meta.url),
): PlatformData {
  const sb: { window: { PLATFORM_DATA?: PlatformData } } = { window: {} };
  vm.runInNewContext(fs.readFileSync(file, 'utf8'), sb);
  return sb.window.PLATFORM_DATA!;
}
export const loadPlatformMap = (
  keyOf: (ref: string) => string,
  file?: string | URL,
  modes = kv('t:train|m:tram|b:bus|s:boat|c:cable'),
) =>
  new Map(
    Object.entries(loadPlatforms(file).stops).map(([id, [name, m, raw]]) => [
      id,
      {
        name,
        mode: (modes[m] || 'bus') as 'train' | 'tram' | 'bus' | 'boat' | 'cable',
        edges: Array.from(raw, ([x, y, ref = '', bearing = null]) => ({
          ref: ref || '',
          key: keyOf(ref),
          bearing,
          ll: [x / 1e5, y / 1e5] as LngLat,
        })),
      },
    ]),
  );
export const pickTags = (t: R, keys: string | readonly string[], fn: (v: any) => any = (v) => v ?? null) =>
  Object.fromEntries((typeof keys === 'string' ? keys.split(' ') : keys).map((k) => [k, fn(t[k])]));
export const feeStatus = (
  t: string,
  mixed = false,
  free = FEE_FREE.test(t.replace(FEE_NOT_FREE, '')),
  paid = FEE_PAID.test(t),
): 'free' | 'paid' | 'mixed' | null => (mixed && free && paid ? 'mixed' : free ? 'free' : paid ? 'paid' : null);
export function groupBy<T>(items: Iterable<T>, keyOf: (x: T) => string) {
  const m = new Map<string, T[]>();
  for (const x of items) ensure(m, keyOf(x), () => []).push(x);
  return m;
}
export const countBy = <T,>(items: Iterable<T>, keyOf: (x: T) => string): Record<string, number> =>
  Object.fromEntries([...groupBy(items, keyOf)].map(([k, v]) => [k, v.length]));
export function checkBox(list: (LatLon & { id: string })[], box: { S: number; W: number; N: number; E: number }) {
  assert.equal(new Set(list.map((i) => i.id)).size, list.length, 'duplicate ids');
  for (const i of list) assert(Number.isFinite(i.lat) && Number.isFinite(i.lon) && inBox(i, box), `bad coords ${i.id}`);
}
export async function pool<T>(items: T[], n: number, fn: (x: T) => Promise<void>) {
  let i = 0;
  await Promise.all(
    Array.from({ length: Math.min(n, items.length) }, async () => {
      while (i < items.length) await fn(items[i++]);
    }),
  );
}
export function spatialGrid<T>(items: Iterable<T>, cell: number, xy: (t: T) => [number, number]) {
  const key = (x: number, y: number) => `${Math.floor(x / cell)},${Math.floor(y / cell)}`,
    cells = groupBy(items, (t) => key(...xy(t)));
  return {
    add: (t: T) => ensure(cells, key(...xy(t)), () => []).push(t),
    query(x: number, y: number, r = 1) {
      const cx = Math.floor(x / cell),
        cy = Math.floor(y / cell),
        out: T[] = [];
      for (let dx = -r; dx <= r; dx++)
        for (let dy = -r; dy <= r; dy++) out.push(...(cells.get(`${cx + dx},${cy + dy}`) ?? []));
      return out;
    },
  };
}
export function kanteClient(
  baseUrl: string,
  agent = 'santiago-de-claude-tools/1.0',
  doFetch = fetch,
): Client<typeof Engine> & Client<typeof LocalEngine> & { close(): void } {
  const download: typeof fetch = (input, init) =>
    doFetch(input, {
      ...init,
      headers: new Headers([
        ...new Headers(init?.headers),
        ['User-Agent', agent],
        ['Accept-Encoding', 'gzip, deflate, br'],
      ]),
    });
  const session = local(baseUrl, download);
  const remote = createClient(Engine, createGrpcWebTransport({ baseUrl, useBinaryFormat: true, fetch: download }));
  return { ...remote, ...createClient(LocalEngine, session), close: session.close };
}
export const readJson = <T,>(f: string): T =>
  JSON.parse((f.endsWith('.gz') ? zlib.gunzipSync(fs.readFileSync(f)) : fs.readFileSync(f)).toString('utf8')) as T;
export const writeJson = (file: string, value: unknown, json = JSON.stringify(value)) => {
  fs.writeFileSync(file, file.endsWith('.gz') ? zlib.gzipSync(json, { level: 9 }) : json);
  return Buffer.byteLength(json);
};
export function parseCsv<Row = Record<string, string>>(text: string, sep = ';'): Row[] {
  const rows: string[][] = [[]],
    t = text.replace(/^\uFEFF/, ''),
    re = new RegExp(`(?:"((?:[^"]|"")*)"|([^"${sep}\\r\\n]*))(${sep}|\\r?\\n|$)`, 'g');
  for (let m: RegExpExecArray | null; re.lastIndex < t.length && (m = re.exec(t)); ) {
    rows.at(-1)!.push(m[1] != null ? m[1].replace(/""/g, '"') : m[2]);
    if (m[3].includes('\n')) rows.push([]);
  }
  const head = rows.shift() || [];
  return rows.filter((r) => r.length > 1).map((r) => Object.fromEntries(head.map((h, i) => [h, r[i] ?? ''])) as Row);
}
/** ATLAS CSV, split at every ";" and line break: its free text has unescaped quotes that parseCsv would lose. */
export const readCsv = <Row extends object = Record<string, string>>(file: string): Row[] => {
  const [head, ...lines] = fs
      .readFileSync(file, 'utf8')
      .replace(/^\uFEFF/, '')
      .split(/\r?\n/)
      .filter(Boolean),
    cols = head.split(';');
  return lines.map((l) => {
    const v = l.split(';');
    return Object.fromEntries(cols.map((c, i) => [c, v[i] ?? ''])) as Row;
  });
};
const RAW = 'data/raw';
export function get(url: string, as: 'buf'): Promise<Buffer>;
export function get<T>(url: string, as?: 'json'): Promise<T>;
export async function get(url: string, as = 'json'): Promise<unknown> {
  for (let attempt = 1; ; attempt++) {
    try {
      const res = await fetch(url, {
        headers: { 'User-Agent': 'Mozilla/5.0 (bern-access-hackathon)' },
        signal: AbortSignal.timeout(120000),
      });
      if (!res.ok) throw new Error(`HTTP ${res.status}`);
      if (as === 'buf') return Buffer.from(await res.arrayBuffer());
      const j = (await res.json()) as { error?: unknown };
      if (j.error) throw new Error(JSON.stringify(j.error));
      return j;
    } catch (e) {
      if (attempt === 3) throw new Error(`${url}: ${(e as Error).message}`);
      await sleep(2000 * attempt);
    }
  }
}
export async function otdFileUrl(dataset: string, file: string): Promise<string> {
  const text = await (
    await fetch(`https://data.opentransportdata.swiss/dataset/${dataset}`, { headers: { 'User-Agent': 'Mozilla/5.0' } })
  ).text();
  const url = text.match(new RegExp(`https://[^"'\\s]*/download/${file.replace(/\./g, '\\.')}(?=["'\\s])`))?.[0];
  assert.ok(url, `opentransportdata.swiss ${dataset}: no ${file}`);
  return url;
}
export async function atlasCsv(file: 'service-point.csv' | 'actual-date-toilet.csv') {
  const p = `${RAW}/${file}`,
    [pkg, suffix] =
      file === 'service-point.csv' ? ['service-point-v2', 'actual-date-swiss-service-point.csv'] : ['toilet-v2', file];
  if (!fs.existsSync(p)) {
    fs.mkdirSync(RAW, { recursive: true });
    fs.writeFileSync(p, await get(await otdFileUrl(pkg, suffix), 'buf'));
  }
  return p;
}
export const overpassQuery = (statements: string[], canton: string | null, bbox = BERN_BBOX) =>
  canton
    ? `[out:json];\narea["ISO3166-2"="CH-${canton}"][admin_level=4]->.a;\n(\n${statements.map((s) => `  ${s}(area.a);`).join('\n')}\n);\nout center tags;`
    : `[out:json][bbox:${bbox}];\n(\n${statements.map((s) => `  ${s};`).join('\n')}\n);\nout center tags;`;
export async function osmQueries(jobs: OsmJob[], cache?: string | null): Promise<Map<string, OverpassElement[]>> {
  const dir = cache ?? fs.mkdtempSync(join(tmpdir(), 'osm-')),
    file = (id: string) => join(dir, `${id}.json.gz`),
    todo = jobs.filter((j) => !fs.existsSync(file(j.id)));
  try {
    if (todo.length) {
      if (cache) fs.mkdirSync(dir, { recursive: true });
      const child = spawn(pyBin(), [fileURLToPath(new URL('./osm_pbf.py', import.meta.url)), '--out-dir', dir], {
        stdio: ['pipe', 'inherit', 'inherit'],
      });
      child.stdin.end(
        JSON.stringify(Object.fromEntries(todo.map((j) => [j.id, overpassQuery(j.statements, j.canton, j.bbox)]))),
      );
      assert.equal((await once(child, 'exit'))[0], 0, 'tools/osm_pbf.py failed');
    }
    return new Map(jobs.map((j) => [j.id, readJson<OverpassElement[]>(file(j.id))]));
  } finally {
    if (!cache) fs.rmSync(dir, { recursive: true, force: true });
  }
}
export async function osmFetch(jobs: OsmJob[], cache?: string | null, logAll = false) {
  const answers = await osmQueries(jobs, cache),
    byId = new Map<string, Located>();
  for (const j of jobs) {
    const els = answers.get(j.id)!;
    if (logAll || j.canton) console.error(`${j.id}: ${els.length}${logAll ? '' : ' elements'}`);
    for (const el of els)
      if (!byId.has(`${el.type}/${el.id}`)) byId.set(`${el.type}/${el.id}`, { ...el, canton: j.canton ?? '' });
  }
  return [...byId.entries()].sort((a, b) => ORDER[a[1].type] - ORDER[b[1].type]);
}
export const osmAddress = (
  t: OsmTags,
  street = t['addr:street'] ?? t['addr:place'],
  housenumber = t['addr:housenumber'],
  postcode = t['addr:postcode'],
  city = t['addr:city'],
  line1 = [street, housenumber].filter(Boolean).join(' '),
) => ({
  street,
  housenumber,
  postcode,
  city,
  line1,
  address: [line1, [postcode, city].filter(Boolean).join(' ')].filter(Boolean).join(', '),
});
export const prefixed = (
  t: OsmTags,
  p: string,
  e = Object.entries(t)
    .filter(([k]) => k.startsWith(p))
    .map(([k, v]) => [k.slice(p.length), v]),
) => (e.length ? Object.fromEntries(e) : null);
const rx = (s: Iterable<string>) => `"^(${[...s].join('|')})$"`,
  EXTRA_Q = ['nwr[amenity=vending_machine][vending~"public_transport_tickets"]', 'nwr[office=diplomatic]'];
const S = {
  lodge: words('hotel hostel guest_house apartment motel camp_site caravan_site chalet alpine_hut'),
  health: words('doctors dentist pharmacy hospital clinic veterinary'),
  food: words('restaurant cafe fast_food bar pub biergarten ice_cream food_court nightclub'),
  foodShop: words(
    'bakery pastry confectionery deli butcher cheese chocolate coffee tea wine alcohol beverages greengrocer farm health_food seafood',
  ),
  cultA: words('theatre cinema arts_centre library events_venue conference_centre music_venue casino planetarium'),
  cultT: words('attraction museum gallery viewpoint artwork zoo theme_park aquarium'),
  svc: words(
    'post_office bank car_rental car_wash fuel charging_station courthouse childcare kindergarten school university college language_school driving_school',
    'music_school dancing_school prep_school research_institute community_centre social_facility social_centre police fire_station townhall bureau_de_change',
    'money_transfer bicycle_rental car_sharing',
  ),
  leis: words(
    'park garden sports_centre fitness_centre swimming_pool stadium ice_rink pitch dog_park nature_reserve water_park miniature_golf bowling_alley sauna',
    'golf_course escape_game amusement_arcade dance horse_riding sports_hall marina',
  ),
  priv: words('private no permit residents employees delivery agricultural forestry'),
  same: (
    'bench shelter shower post_office post_box bank bureau_de_change money_transfer police townhall social_facility place_of_worship dentist veterinary telephone ' +
    'public_bookcase bicycle_repair_station bicycle_parking recycling water_point internet_cafe car_sharing taxi bicycle_rental food_sharing give_box embassy'
  ).split(' '),
  core: words('pharmacy hospital clinic doctors library atm community_centre'),
  lockers: ['locker', 'lockers', 'luggage_locker'],
};
export const UNNAMED_OK = words('parking fuel charging_station');
export const CH_BASIC = words(
  'toilets drinking_water pharmacy hospital clinic doctors library atm community_centre supermarket wifi aed emergency_phone shelter shower post_office',
  'bureau_de_change money_transfer police social_facility dentist public_bookcase bicycle_repair_station food_sharing give_box lockers phone_charging',
  'disabled_parking playground elevator',
);
const PLACE_SETS: [string, Set<string>, PlaceGroup][] = [
  ['tourism', S.lodge, 'lodging'],
  ['amenity', S.health, 'health'],
  ['amenity', S.food, 'food_drink'],
  ['shop', S.foodShop, 'food_drink'],
  ['amenity', S.cultA, 'attractions_culture'],
  ['tourism', S.cultT, 'attractions_culture'],
];
export function categorizePlace(t: OsmTags): [PlaceGroup, string] | null {
  for (const [k, s, g] of PLACE_SETS) if (s.has(t[k])) return [g, t[k]];
  const a = t.amenity,
    priv = S.priv.has(t.access),
    s = t.shop;
  if (a === 'parking') return !priv && (t.capacity || t.name) ? ['services', a] : null;
  if (S.leis.has(t.leisure)) return priv ? null : ['leisure_sport', t.leisure];
  return t.tourism === 'information' && t.information === 'office'
    ? ['attractions_culture', 'tourist_information']
    : a === 'place_of_worship' || a === 'marketplace'
      ? [a === 'marketplace' ? 'shopping' : 'worship', a]
      : a === 'recycling' && t.recycling_type === 'centre'
        ? ['services', 'recycling_centre']
        : a === 'coworking_space' || t.office === 'coworking'
          ? ['services', 'coworking']
          : a === 'embassy' || t.office === 'diplomatic'
            ? ['services', 'embassy']
            : S.svc.has(a) || s === 'car' || s === 'car_repair'
              ? ['services', S.svc.has(a) ? a : s]
              : s && s !== 'vacant' && s !== 'no'
                ? ['shopping', s]
                : t.healthcare
                  ? ['health', t.healthcare]
                  : t.office || t.craft
                    ? ['services', t.office || t.craft]
                    : t.historic
                      ? ['attractions_culture', t.historic]
                      : null;
}
const AMENITY_LO: Record<string, string> = {
  ...Object.fromEntries(S.same.map((k) => [k, k])),
  ...kv(
    'locker:lockers|lockers:lockers|luggage_locker:lockers|device_charging_station:phone_charging|charging_station:ev_charging|changing_table:baby_changing',
  ),
};
export function categorizeAmenity(t: OsmTags, only?: Set<string>) {
  const a = t.amenity,
    drink = a === 'drinking_water' || ((a === 'fountain' || t.man_made === 'water_tap') && t.drinking_water === 'yes');
  const dis =
    (a === 'parking_space' && t.parking_space === 'disabled') ||
    (a === 'parking' && !['', 'no', '0'].includes(t['capacity:disabled'] ?? ''));
  return (
    [
      a === 'toilets' && 'toilets',
      drink && 'drinking_water',
      S.core.has(a) && a,
      t.shop === 'supermarket' && 'supermarket',
      t.internet_access === 'wlan' && t['internet_access:fee'] === 'no' && 'wifi',
      t.emergency === 'defibrillator' && 'aed',
      t.emergency === 'phone' && 'emergency_phone',
      AMENITY_LO[a],
      t.office === 'diplomatic' && 'embassy',
      a === 'vending_machine' && /public_transport_tickets/.test(t.vending ?? '') && 'ticket_machine',
      dis && 'disabled_parking',
      t.leisure === 'playground' && 'playground',
      t.highway === 'elevator' && 'elevator',
    ].find((c): c is string => Boolean(c) && (!only || only.has(c as string))) ?? null
  );
}
export const amenityStatements = (ch: boolean) => [
  'nwr[amenity=toilets]',
  'nwr[amenity=drinking_water]',
  'nwr[amenity=fountain][drinking_water=yes]',
  'nwr[man_made=water_tap][drinking_water=yes]',
  `nwr[amenity~${rx(S.core)}]`,
  'nwr[internet_access=wlan]["internet_access:fee"=no]',
  'nwr[shop=supermarket]',
  'nwr[emergency~"^(defibrillator|phone)$"]',
  'nwr[leisure=playground]',
  'nwr[highway=elevator]',
  'nwr[amenity=parking_space][parking_space=disabled]',
  'nwr[amenity=parking]["capacity:disabled"]',
  `nwr[amenity~${rx([...S.same.filter((a) => !ch || CH_BASIC.has(a)), ...S.lockers, 'device_charging_station', ...(ch ? [] : ['charging_station', 'changing_table'])])}]`,
  ...(ch
    ? [
        'nwr[toilets=yes][amenity!=toilets]',
        'nwr[tourism=alpine_hut]',
        'nwr["toilets:wheelchair"~"^(yes|designated|limited)$"][amenity!=toilets]',
        'nwr["toilets:access"][amenity!=toilets]',
        'nwr[drinking_water=yes]',
        'nwr[shower=yes][amenity!=shower]',
      ]
    : EXTRA_Q),
];
export const placeStatements = (ch: boolean): Record<string, string[]> => ({
  food: [`nwr[amenity~${rx(S.food)}][name]`, `nwr[shop~${rx(S.foodShop)}][name]`],
  shops: ['nwr[shop][name]', 'nwr[amenity=marketplace][name]'],
  culture: ['nwr[tourism][name]', 'nwr[historic][name]', `nwr[amenity~${rx(S.cultA)}][name]`],
  leisure_health: [
    `nwr[leisure~${rx(S.leis)}][name]`,
    `nwr[amenity~${rx(S.health)}][name]`,
    'nwr[amenity=place_of_worship][name]',
    'nwr[healthcare][name]',
  ],
  services: [
    `nwr[amenity~${rx(S.svc)}][name]`,
    'nwr[amenity~"^(fuel|charging_station)$"]',
    'nwr[amenity=parking][~"^(name|capacity)$"~"."]',
    'nwr[amenity~"^(recycling|coworking_space|embassy)$"][name]',
    'nwr[office][name]',
    'nwr[craft][name]',
  ],
  ...(ch
    ? {
        amenities: [
          `nwr[amenity~${rx([...S.same.filter((a) => !CH_BASIC.has(a) && a !== 'bench'), 'charging_station', 'changing_table'])}]`,
          ...EXTRA_Q,
        ],
        benches: ['nwr[amenity=bench]'],
      }
    : {}),
});
export function amenityDeduper(seen = new Set<string>(), named = new Map<string, LatLon[]>()) {
  return (category: string, name: string | undefined, p: LatLon) => {
    const k = `${category},${p.lat.toFixed(5)},${p.lon.toFixed(5)}`,
      same = name ? ensure(named, `${category}|${name}`, () => []) : null;
    if (seen.has(k) || same?.some((o) => metres(o, p) < 15)) return false;
    seen.add(k);
    same?.push(p);
    return true;
  };
}
export const lv95ToWgs = (e: number, n: number, Y = (e - 2600000) / 1e6, X = (n - 1200000) / 1e6): LonLat => [
  ((2.6779094 + 4.728982 * Y + 0.791484 * Y * X + 0.1306 * Y * X * X - 0.0436 * Y ** 3) * 100) / 36,
  ((16.9023892 + 3.238272 * X - 0.270978 * Y * Y - 0.002528 * X * X - 0.0447 * Y * Y * X - 0.014 * X ** 3) * 100) / 36,
];
export const toLV95 = (
  lat: number,
  lon: number,
  p = (lat * 3600 - 169028.66) / 10000,
  l = (lon * 3600 - 26782.5) / 10000,
): [e: number, n: number] => [
  2600072.37 + 211455.93 * l - 10938.51 * l * p - 0.36 * l * p * p - 44.54 * l ** 3,
  1200147.07 + 308807.95 * p + 3745.25 * l * l + 76.63 * p * p - 194.56 * l * l * p + 119.79 * p ** 3,
];
assert.ok(
  Math.hypot(...toLV95(46.951082877, 7.438632495).map((v, i) => v - [2600000, 1200000][i])) < 2,
  'LV95 conversion',
);
export function zipEntries(cd: Buffer, startAt = 0) {
  const out: { name: string; nameLen: number; method: number; size: number; offset: number }[] = [];
  const u16 = (o: number) => cd.readUInt16LE(o),
    u32 = (o: number) => cd.readUInt32LE(o);
  for (let p = startAt; p >= 0 && p + 46 <= cd.length && u32(p) === 0x02014b50; ) {
    const nameLen = u16(p + 28),
      extraLen = u16(p + 30),
      commentLen = u16(p + 32);
    let size = u32(p + 20),
      offset = u32(p + 42);
    for (let x = p + 46 + nameLen, end = x + extraLen; x + 4 <= end; x += 4 + u16(x + 2)) {
      if (u16(x) !== 1) continue;
      let o = x + 4 + (u32(p + 24) === 0xffffffff ? 8 : 0);
      if (size === 0xffffffff) size = Number(cd.readBigUInt64LE((o += 8) - 8));
      if (offset === 0xffffffff) offset = Number(cd.readBigUInt64LE(o));
    }
    out.push({ name: cd.toString('utf8', p + 46, p + 46 + nameLen), nameLen, method: u16(p + 10), size, offset });
    p += 46 + nameLen + extraLen + commentLen;
  }
  return out;
}
export function unzip(buf: Buffer, want: (name: string) => boolean) {
  const eocd = buf.lastIndexOf(Buffer.from([0x50, 0x4b, 0x05, 0x06]), buf.length - 22);
  const e = zipEntries(buf, buf.readUInt32LE(eocd + 16)).find((x) => want(x.name));
  if (!e) throw new Error('wanted entry not in zip');
  const start = e.offset + 30 + buf.readUInt16LE(e.offset + 26) + buf.readUInt16LE(e.offset + 28),
    data = buf.subarray(start, start + e.size);
  return e.method === 8 ? zlib.inflateRawSync(data) : data;
}
export function gpkgXY(b: Buffer) {
  const envType = (b[3] >> 1) & 7,
    o = 8 + [0, 32, 48, 48, 64][envType],
    le = b[o] === 1;
  const f64 = (i: number, off: number) => (i ? b.readDoubleLE(off) : b.readDoubleBE(off)),
    type = le ? b.readUInt32LE(o + 1) : b.readUInt32BE(o + 1);
  if (type % 1000 === 1) return [f64(+le, o + 5), f64(+le, o + 13)];
  assert(envType >= 1, `non-point geometry (WKB ${type}) without envelope`);
  return [(f64(b[3] & 1, 8) + f64(b[3] & 1, 16)) / 2, (f64(b[3] & 1, 24) + f64(b[3] & 1, 32)) / 2];
}
const REGISTER = `${RAW}/gebaeudeadressen-ch.csv.gz`,
  REGISTER_ZIP = `${RAW}/gebaeudeadressen_ch.csv.zip`;
const REGISTER_URL =
  'https://data.geo.admin.ch/ch.swisstopo.amtliches-gebaeudeadressverzeichnis' +
  '/amtliches-gebaeudeadressverzeichnis_ch/amtliches-gebaeudeadressverzeichnis_ch_2056.csv.zip';
export async function readRegister(keep: (a: RegAddress) => boolean) {
  if (!fs.existsSync(REGISTER)) {
    fs.mkdirSync(RAW, { recursive: true });
    if (!fs.existsSync(REGISTER_ZIP)) {
      const res = await fetch(REGISTER_URL);
      assert.ok(res.ok, `register download HTTP ${res.status}`);
      await pipeline(
        Readable.fromWeb(res.body! as import('node:stream/web').ReadableStream),
        fs.createWriteStream(REGISTER_ZIP + '.part'),
      );
      fs.renameSync(REGISTER_ZIP + '.part', REGISTER_ZIP);
    }
    const gz = zlib.createGzip({ level: 6 }),
      done = gz.pipe(fs.createWriteStream(REGISTER + '.part'));
    const proc = spawn('unzip', ['-p', REGISTER_ZIP], { stdio: ['ignore', 'pipe', 'inherit'] });
    let H: Record<string, number> | undefined,
      cols = 0,
      kept = 0,
      bad = 0,
      buf: string[] = [];
    const flush = () => (!gz.write(buf.splice(0).join('')) ? once(gz, 'drain') : undefined);
    for await (const line of createInterface({ input: proc.stdout })) {
      const c = line.split(';');
      if (!H)
        [H, cols] = [
          Object.fromEntries(
            line
              .replace(/^\uFEFF/, '')
              .split(';')
              .map((x, i) => [x, i]),
          ),
          c.length,
        ];
      else if (c.length !== cols) bad++;
      else if (c[H.ADR_STATUS] === 'real' && c[H.STN_LABEL] && c[H.ADR_NUMBER] && +c[H.ADR_EASTING] > 0) {
        buf.push(
          `${(+c[H.ADR_EASTING]).toFixed(1)};${(+c[H.ADR_NORTHING]).toFixed(1)};${c[H.STN_LABEL]};${c[H.ADR_NUMBER]};${c[H.ZIP_LABEL]}\n`,
        );
        if (++kept % 20000 === 0) await flush();
      }
    }
    await flush();
    gz.end();
    await once(done, 'finish');
    assert.ok(kept > 2_500_000 && bad < 100, `register cache invalid (${kept} kept, ${bad} bad)`);
    fs.renameSync(REGISTER + '.part', REGISTER);
  }
  const out: RegAddress[] = [];
  let total = 0;
  for await (const line of createInterface({ input: fs.createReadStream(REGISTER).pipe(zlib.createGunzip()) })) {
    total++;
    const [e, n, street, nr, zip] = line.split(';'),
      a = { e: +e, n: +n, street, nr, zip };
    if (keep(a)) out.push(a);
  }
  assert.ok(total > 2_500_000, 'register cache truncated');
  return { addresses: out, total };
}
