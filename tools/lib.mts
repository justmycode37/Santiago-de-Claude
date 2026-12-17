// Shared helpers for tools/ data builders and CLI scripts (docs/places-data.md).
import fs from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import zlib from "node:zlib";
import { spawn } from "node:child_process";
import { createInterface } from "node:readline";
import { once } from "node:events";
import { Readable } from "node:stream";
import { pipeline } from "node:stream/promises";
import assert from "node:assert/strict";
import { createClient, type Client } from "@connectrpc/connect";
import { createGrpcWebTransport } from "@connectrpc/connect-web";
import { Engine } from "../src/gen/kante/v1/engine_pb.js";

export interface LatLon { lat: number; lon: number }
export type LonLat = [lon: number, lat: number];
export type OsmTags = Record<string, string>;
export interface OverpassElement {
  type: "node" | "way" | "relation"; id: number; lat?: number; lon?: number; center?: LatLon; tags?: OsmTags;
}
export type Located = OverpassElement & { canton: string };
export interface OsmJob { id: string; statements: string[]; canton: string | null; bbox?: string }
export interface RegAddress { e: number; n: number; street: string; nr: string; zip: string }
export type PlaceGroup =
  | "lodging" | "health" | "food_drink" | "attractions_culture"
  | "worship" | "shopping" | "services" | "leisure_sport";

export const BERN = { S: 46.9, W: 7.34, N: 46.99, E: 7.5 }, BERN_BBOX = "46.9,7.34,46.99,7.5";
export const CH = { S: 45.8, W: 5.95, N: 47.81, E: 10.5 }, CH_WIDE = { S: 45.8, W: 5.9, N: 47.9, E: 10.6 };
export const CANTONS = "AG AI AR BE BL BS FR GE GL GR JU LU NE NW OW SG SH SO SZ TG TI UR VD VS ZG ZH".split(" ");
export const ORDER = { node: 0, way: 1, relation: 2 };
export const FEE_FREE = /gebührenfrei|kostenlos|gratis|gratuit|gratuito|unentgeltlich|\bfree\b/i;
export const FEE_NOT_FREE = /(?:eurokey|pissoir)\s*(?:gratis|kostenlos)|(?:gratis|kostenlos)\s*mit\s*eurokey/gi;
export const FEE_PAID = new RegExp(
  "kostenpflichtig|payant|a pagamento|gebühr(?!enfrei)|münz|kreditkart|franken"
    + "|\\b(?:fr|chf|sfr)\\.?\\s*\\d|\\d\\s*(?:chf|fr\\.|rp\\.?)(?!\\w)|\\d\\.[-–]",
  "i",
);

export const inBox = (p: LatLon, b: { S: number; W: number; N: number; E: number }) =>
  p.lat >= b.S && p.lat <= b.N && p.lon >= b.W && p.lon <= b.E;
export const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));
export const r6 = (x: number) => Math.round(x * 1e6) / 1e6;
export const metres = (a: LatLon, b: LatLon, k = 111320) =>
  Math.hypot((a.lat - b.lat) * k, (a.lon - b.lon) * k * Math.cos((a.lat * Math.PI) / 180));

export function opt(k: string, def = "", argv = process.argv.slice(2)) {
  const i = argv.indexOf(k);
  return i >= 0 && argv[i + 1] ? argv[i + 1] : def;
}

export function groupBy<T>(items: Iterable<T>, keyOf: (x: T) => string) {
  const m = new Map<string, T[]>();
  for (const x of items) {
    const k = keyOf(x), list = m.get(k);
    if (list) list.push(x);
    else m.set(k, [x]);
  }
  return m;
}

export function spatialGrid<T>(items: Iterable<T>, cell: number, xy: (t: T) => [number, number]) {
  const key = (x: number, y: number) => `${Math.floor(x / cell)},${Math.floor(y / cell)}`;
  const cells = groupBy(items, (t) => key(...xy(t)));
  return {
    add(t: T) {
      const k = key(...xy(t)), list = cells.get(k);
      if (list) list.push(t);
      else cells.set(k, [t]);
    },
    query(x: number, y: number, r = 1) {
      const cx = Math.floor(x / cell), cy = Math.floor(y / cell), out: T[] = [];
      for (let dx = -r; dx <= r; dx++) {
        for (let dy = -r; dy <= r; dy++) {
          const list = cells.get(`${cx + dx},${cy + dy}`);
          if (list) out.push(...list);
        }
      }
      return out;
    },
  };
}

export function kanteClient(baseUrl: string, agent = "santiago-de-claude-tools/1.0"): Client<typeof Engine> {
  return createClient(Engine, createGrpcWebTransport({
    baseUrl, useBinaryFormat: true,
    fetch: (input, init) => {
      const headers = new Headers(init?.headers);
      headers.set("User-Agent", agent);
      headers.set("Accept-Encoding", "gzip, deflate, br");
      return fetch(input, { ...init, headers });
    },
  }));
}

export const readJson = <T,>(file: string): T => {
  const raw = fs.readFileSync(file);
  return JSON.parse((file.endsWith(".gz") ? zlib.gunzipSync(raw) : raw).toString("utf8")) as T;
};

export function writeJson(file: string, value: unknown) {
  const json = JSON.stringify(value);
  fs.writeFileSync(file, file.endsWith(".gz") ? zlib.gzipSync(json, { level: 9 }) : json);
  return Buffer.byteLength(json);
}

export function parseCsv<Row = Record<string, string>>(text: string, sep = ";"): Row[] {
  const rows: string[][] = [], t = text.replace(/^\uFEFF/, "");
  let row: string[] = [], cell = "", q = false;
  for (let i = 0; i < t.length; i++) {
    const ch = t[i];
    if (q) {
      if (ch === '"' && t[i + 1] === '"') {
        cell += '"';
        i++;
      } else if (ch === '"') q = false;
      else cell += ch;
    } else if (ch === '"') q = true;
    else if (ch === sep) {
      row.push(cell);
      cell = "";
    } else if (ch === "\n") {
      row.push(cell);
      rows.push(row);
      row = [];
      cell = "";
    } else if (ch !== "\r") cell += ch;
  }
  if (cell || row.length) {
    row.push(cell);
    rows.push(row);
  }
  const head = rows.shift() || [];
  return rows.filter((r) => r.length > 1).map((r) => Object.fromEntries(head.map((h, i) => [h, r[i] ?? ""])) as Row);
}
export const readCsv = <Row = Record<string, string>,>(file: string): Row[] =>
  parseCsv<Row>(fs.readFileSync(file, "utf8"), ";");

const RAW = "data/raw";
export function get(url: string, as: "buf"): Promise<Buffer>;
export function get<T>(url: string, as?: "json"): Promise<T>;
export async function get(url: string, as = "json"): Promise<unknown> {
  for (let attempt = 1; ; attempt++) {
    try {
      const res = await fetch(url, {
        headers: { "User-Agent": "Mozilla/5.0 (bern-access-hackathon)" },
        signal: AbortSignal.timeout(120000),
      });
      if (!res.ok) throw new Error(`HTTP ${res.status}`);
      if (as === "buf") return Buffer.from(await res.arrayBuffer());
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
  const res = await fetch(`https://data.opentransportdata.swiss/dataset/${dataset}`, {
    headers: { "User-Agent": "Mozilla/5.0" },
  });
  const url = (await res.text()).match(
    new RegExp(`https://[^"'\\s]*/download/${file.replace(/\./g, "\\.")}(?=["'\\s])`),
  )?.[0];
  assert.ok(url, `opentransportdata.swiss ${dataset}: no ${file}`);
  return url;
}

export async function atlasCsv(file: "service-point.csv" | "actual-date-toilet.csv") {
  const path = `${RAW}/${file}`;
  if (fs.existsSync(path)) return path;
  const [pkg, suffix] = file === "service-point.csv"
    ? ["service-point-v2", "actual-date-swiss-service-point.csv"]
    : ["toilet-v2", file];
  const res = await fetch(await otdFileUrl(pkg, suffix), { headers: { "User-Agent": "Mozilla/5.0" } });
  assert.ok(res.ok, `${file}: HTTP ${res.status}`);
  fs.mkdirSync(RAW, { recursive: true });
  fs.writeFileSync(path, Buffer.from(await res.arrayBuffer()));
  return path;
}

export const overpassQuery = (statements: string[], canton: string | null, bbox = BERN_BBOX) => canton
  ? `[out:json];\narea["ISO3166-2"="CH-${canton}"][admin_level=4]->.a;\n(\n`
    + `${statements.map((s) => `  ${s}(area.a);`).join("\n")}\n);\nout center tags;`
  : `[out:json][bbox:${bbox}];\n(\n${statements.map((s) => `  ${s};`).join("\n")}\n);\nout center tags;`;

export async function osmQueries(jobs: OsmJob[], cache?: string | null): Promise<Map<string, OverpassElement[]>> {
  const dir = cache ?? fs.mkdtempSync(join(tmpdir(), "osm-"));
  const file = (id: string) => join(dir, `${id}.json.gz`);
  const todo = jobs.filter((j) => !fs.existsSync(file(j.id)));
  try {
    if (todo.length) {
      if (cache) fs.mkdirSync(dir, { recursive: true });
      const py = process.env.PYTHON ?? (process.platform === "win32" ? "python" : "python3");
      const child = spawn(py, [fileURLToPath(new URL("./osm_pbf.py", import.meta.url)), "--out-dir", dir], {
        stdio: ["pipe", "inherit", "inherit"],
      });
      child.stdin.end(JSON.stringify(Object.fromEntries(todo.map((j) => [j.id, overpassQuery(j.statements, j.canton, j.bbox)]))));
      assert.equal((await once(child, "exit"))[0], 0, "tools/osm_pbf.py failed");
    }
    return new Map(jobs.map((j) => [j.id, readJson<OverpassElement[]>(file(j.id))]));
  } finally {
    if (!cache) fs.rmSync(dir, { recursive: true, force: true });
  }
}

export function osmAddress(t: OsmTags) {
  const street = t["addr:street"] ?? t["addr:place"], housenumber = t["addr:housenumber"];
  const postcode = t["addr:postcode"], city = t["addr:city"];
  const line1 = [street, housenumber].filter(Boolean).join(" "), line2 = [postcode, city].filter(Boolean).join(" ");
  return { street, housenumber, postcode, city, line1, address: [line1, line2].filter(Boolean).join(", ") };
}

export const prefixed = (t: OsmTags, p: string) => {
  const entries = Object.entries(t).filter(([k]) => k.startsWith(p)).map(([k, v]) => [k.slice(p.length), v]);
  return entries.length ? Object.fromEntries(entries) : null;
};

const words = (...parts: string[]) => new Set(parts.join(" ").split(" "));
const LODGING = words("hotel hostel guest_house apartment motel camp_site caravan_site chalet alpine_hut");
export const HEALTH_AMENITY = words("doctors dentist pharmacy hospital clinic veterinary");
export const FOOD_AMENITY = words("restaurant cafe fast_food bar pub biergarten ice_cream food_court nightclub");
export const FOOD_SHOP = words(
  "bakery pastry confectionery deli butcher cheese chocolate coffee tea wine alcohol beverages greengrocer farm health_food seafood",
);
export const CULTURE_AMENITY = words("theatre cinema arts_centre library events_venue conference_centre music_venue casino planetarium");
const CULTURE_TOURISM = words("attraction museum gallery viewpoint artwork zoo theme_park aquarium");
export const SERVICE_AMENITY = words(
  "post_office bank car_rental car_wash fuel charging_station courthouse childcare kindergarten school university college",
  "language_school driving_school music_school dancing_school prep_school research_institute community_centre social_facility",
  "social_centre police fire_station townhall bureau_de_change money_transfer bicycle_rental car_sharing",
);
export const LEISURE = words(
  "park garden sports_centre fitness_centre swimming_pool stadium ice_rink pitch dog_park nature_reserve water_park",
  "miniature_golf bowling_alley sauna golf_course escape_game amusement_arcade dance horse_riding sports_hall marina",
);
export const PRIVATE = words("private no permit residents employees delivery agricultural forestry");
export const UNNAMED_OK = words("parking fuel charging_station");
export const rx = (s: Set<string> | string[]) => `"^(${[...s].join("|")})$"`;

const PLACE_SETS: [string, Set<string>, PlaceGroup][] = [
  ["tourism", LODGING, "lodging"], ["amenity", HEALTH_AMENITY, "health"],
  ["amenity", FOOD_AMENITY, "food_drink"], ["shop", FOOD_SHOP, "food_drink"],
  ["amenity", CULTURE_AMENITY, "attractions_culture"], ["tourism", CULTURE_TOURISM, "attractions_culture"],
];

export function categorizePlace(t: OsmTags): [PlaceGroup, string] | null {
  for (const [k, s, g] of PLACE_SETS) if (s.has(t[k])) return [g, t[k]];
  const a = t.amenity, priv = PRIVATE.has(t.access);
  if (t.tourism === "information" && t.information === "office") return ["attractions_culture", "tourist_information"];
  if (a === "place_of_worship" || a === "marketplace") return [a === "marketplace" ? "shopping" : "worship", a];
  if (a === "parking") return !priv && (t.capacity || t.name) ? ["services", a] : null;
  if (a === "recycling" && t.recycling_type === "centre") return ["services", "recycling_centre"];
  if (a === "coworking_space" || t.office === "coworking") return ["services", "coworking"];
  if (a === "embassy" || t.office === "diplomatic") return ["services", "embassy"];
  if (SERVICE_AMENITY.has(a) || t.shop === "car" || t.shop === "car_repair") return ["services", SERVICE_AMENITY.has(a) ? a : t.shop];
  if (LEISURE.has(t.leisure)) return priv ? null : ["leisure_sport", t.leisure];
  if (t.shop && t.shop !== "vacant" && t.shop !== "no") return ["shopping", t.shop];
  if (t.healthcare) return ["health", t.healthcare];
  if (t.office || t.craft) return ["services", t.office || t.craft];
  return t.historic ? ["attractions_culture", t.historic] : null;
}

export const AMENITY_SAME = [
  "bench shelter shower post_office post_box bank bureau_de_change money_transfer police townhall social_facility",
  "place_of_worship dentist veterinary telephone public_bookcase bicycle_repair_station bicycle_parking recycling",
  "water_point internet_cafe car_sharing taxi bicycle_rental food_sharing give_box embassy",
].join(" ").split(" ");
const AMENITY_CORE = words("pharmacy hospital clinic doctors library atm community_centre");
const LOCKERS = ["locker", "lockers", "luggage_locker"];
export const CH_BASIC = words(
  "toilets drinking_water pharmacy hospital clinic doctors library atm community_centre supermarket wifi aed emergency_phone",
  "shelter shower post_office bureau_de_change money_transfer police social_facility dentist public_bookcase",
  "bicycle_repair_station food_sharing give_box lockers phone_charging disabled_parking playground elevator",
);

export function categorizeAmenity(t: OsmTags, only?: Set<string>) {
  const drinking = t.amenity === "drinking_water"
    || ((t.amenity === "fountain" || t.man_made === "water_tap") && t.drinking_water === "yes");
  const disabledParking = (t.amenity === "parking_space" && t.parking_space === "disabled")
    || (t.amenity === "parking" && Boolean(t["capacity:disabled"]) && !["no", "0"].includes(t["capacity:disabled"]));
  const cands: (string | false | undefined)[] = [
    t.amenity === "toilets" && "toilets", drinking && "drinking_water", AMENITY_CORE.has(t.amenity) && t.amenity,
    t.shop === "supermarket" && "supermarket", t.internet_access === "wlan" && t["internet_access:fee"] === "no" && "wifi",
    t.emergency === "defibrillator" && "aed", t.emergency === "phone" && "emergency_phone",
    AMENITY_SAME.includes(t.amenity) && t.amenity, t.office === "diplomatic" && "embassy",
    LOCKERS.includes(t.amenity) && "lockers", t.amenity === "device_charging_station" && "phone_charging",
    t.amenity === "charging_station" && "ev_charging", t.amenity === "changing_table" && "baby_changing",
    t.amenity === "vending_machine" && /public_transport_tickets/.test(t.vending ?? "") && "ticket_machine",
    disabledParking && "disabled_parking", t.leisure === "playground" && "playground", t.highway === "elevator" && "elevator",
  ];
  return cands.find((c): c is string => Boolean(c) && (!only || only.has(c as string))) ?? null;
}

export const amenityStatements = (ch: boolean) => {
  const same = [
    ...AMENITY_SAME.filter((a) => !ch || CH_BASIC.has(a)), ...LOCKERS, "device_charging_station",
    ...(ch ? [] : ["charging_station", "changing_table"]),
  ];
  const extra = ch
    ? [
        "nwr[toilets=yes][amenity!=toilets]", "nwr[tourism=alpine_hut]",
        'nwr["toilets:wheelchair"~"^(yes|designated|limited)$"][amenity!=toilets]',
        'nwr["toilets:access"][amenity!=toilets]', "nwr[drinking_water=yes]", "nwr[shower=yes][amenity!=shower]",
      ]
    : ['nwr[amenity=vending_machine][vending~"public_transport_tickets"]', "nwr[office=diplomatic]"];
  return [
    "nwr[amenity=toilets]", "nwr[amenity=drinking_water]", "nwr[amenity=fountain][drinking_water=yes]",
    "nwr[man_made=water_tap][drinking_water=yes]",
    'nwr[amenity~"^(pharmacy|hospital|clinic|doctors|library|atm|community_centre)$"]',
    'nwr[internet_access=wlan]["internet_access:fee"=no]', "nwr[shop=supermarket]",
    'nwr[emergency~"^(defibrillator|phone)$"]', "nwr[leisure=playground]", "nwr[highway=elevator]",
    "nwr[amenity=parking_space][parking_space=disabled]", 'nwr[amenity=parking]["capacity:disabled"]',
    `nwr[amenity~${rx(same)}]`, ...extra,
  ];
};

export function amenityDeduper() {
  const seen = new Set<string>(), named = new Map<string, LatLon[]>();
  return (category: string, name: string | undefined, p: LatLon) => {
    const k = `${category},${p.lat.toFixed(5)},${p.lon.toFixed(5)}`;
    if (seen.has(k)) return false;
    seen.add(k);
    if (name) {
      const nk = `${category}|${name}`, same = named.get(nk) ?? [];
      if (same.some((o) => metres(o, p) < 15)) return false;
      named.set(nk, [...same, p]);
    }
    return true;
  };
}

export function lv95ToWgs(e: number, n: number): LonLat {
  const Y = (e - 2600000) / 1e6, X = (n - 1200000) / 1e6;
  return [
    ((2.6779094 + 4.728982 * Y + 0.791484 * Y * X + 0.1306 * Y * X * X - 0.0436 * Y ** 3) * 100) / 36,
    ((16.9023892 + 3.238272 * X - 0.270978 * Y * Y - 0.002528 * X * X - 0.0447 * Y * Y * X - 0.014 * X ** 3) * 100) / 36,
  ];
}

export function toLV95(lat: number, lon: number): [e: number, n: number] {
  const p = (lat * 3600 - 169028.66) / 10000, l = (lon * 3600 - 26782.5) / 10000;
  return [
    2600072.37 + 211455.93 * l - 10938.51 * l * p - 0.36 * l * p * p - 44.54 * l ** 3,
    1200147.07 + 308807.95 * p + 3745.25 * l * l + 76.63 * p * p - 194.56 * l * l * p + 119.79 * p ** 3,
  ];
}
assert.ok(
  Math.hypot(...toLV95(46.951082877, 7.438632495).map((v, i) => v - [2600000, 1200000][i])) < 2,
  "LV95 conversion",
);

export function zipEntries(cd: Buffer, startAt = 0) {
  const out: { name: string; nameLen: number; method: number; size: number; offset: number }[] = [];
  for (let p = startAt; p >= 0 && p + 46 <= cd.length && cd.readUInt32LE(p) === 0x02014b50;) {
    const nameLen = cd.readUInt16LE(p + 28), extraLen = cd.readUInt16LE(p + 30), commentLen = cd.readUInt16LE(p + 32);
    let size = cd.readUInt32LE(p + 20), offset = cd.readUInt32LE(p + 42);
    for (let x = p + 46 + nameLen, end = x + extraLen; x + 4 <= end; x += 4 + cd.readUInt16LE(x + 2)) {
      if (cd.readUInt16LE(x) !== 1) continue;
      let o = x + 4 + (cd.readUInt32LE(p + 24) === 0xffffffff ? 8 : 0);
      if (size === 0xffffffff) {
        size = Number(cd.readBigUInt64LE(o));
        o += 8;
      }
      if (offset === 0xffffffff) offset = Number(cd.readBigUInt64LE(o));
    }
    const name = cd.toString("utf8", p + 46, p + 46 + nameLen);
    out.push({ name, nameLen, method: cd.readUInt16LE(p + 10), size, offset });
    p += 46 + nameLen + extraLen + commentLen;
  }
  return out;
}

export function unzip(buf: Buffer, want: (name: string) => boolean) {
  let eocd = buf.length - 22;
  while (eocd >= 0 && buf.readUInt32LE(eocd) !== 0x06054b50) eocd--;
  const e = zipEntries(buf, buf.readUInt32LE(eocd + 16)).find((x) => want(x.name));
  if (!e) throw new Error("wanted entry not in zip");
  const start = e.offset + 30 + buf.readUInt16LE(e.offset + 26) + buf.readUInt16LE(e.offset + 28);
  const data = buf.subarray(start, start + e.size);
  return e.method === 8 ? zlib.inflateRawSync(data) : data;
}

export function gpkgXY(b: Buffer) {
  const envType = (b[3] >> 1) & 7, o = 8 + [0, 32, 48, 48, 64][envType], le = b[o] === 1;
  const type = le ? b.readUInt32LE(o + 1) : b.readUInt32BE(o + 1);
  if (type % 1000 === 1) {
    return le ? [b.readDoubleLE(o + 5), b.readDoubleLE(o + 13)] : [b.readDoubleBE(o + 5), b.readDoubleBE(o + 13)];
  }
  assert(envType >= 1, `non-point geometry (WKB ${type}) without envelope`);
  const d = (i: number) => (b[3] & 1 ? b.readDoubleLE(8 + 8 * i) : b.readDoubleBE(8 + 8 * i));
  return [(d(0) + d(1)) / 2, (d(2) + d(3)) / 2];
}

const REGISTER = `${RAW}/gebaeudeadressen-ch.csv.gz`, REGISTER_ZIP = `${RAW}/gebaeudeadressen_ch.csv.zip`;
const REGISTER_URL = "https://data.geo.admin.ch/ch.swisstopo.amtliches-gebaeudeadressverzeichnis"
  + "/amtliches-gebaeudeadressverzeichnis_ch/amtliches-gebaeudeadressverzeichnis_ch_2056.csv.zip";

export async function readRegister(keep: (a: RegAddress) => boolean) {
  if (!fs.existsSync(REGISTER)) {
    fs.mkdirSync(RAW, { recursive: true });
    if (!fs.existsSync(REGISTER_ZIP)) {
      const res = await fetch(REGISTER_URL);
      assert.ok(res.ok, `register download HTTP ${res.status}`);
      const stream = Readable.fromWeb(res.body! as import("node:stream/web").ReadableStream);
      await pipeline(stream, fs.createWriteStream(REGISTER_ZIP + ".part"));
      fs.renameSync(REGISTER_ZIP + ".part", REGISTER_ZIP);
    }
    const gz = zlib.createGzip({ level: 6 }), done = gz.pipe(fs.createWriteStream(REGISTER + ".part"));
    let H: Record<string, number> | undefined, kept = 0, bad = 0, buf: string[] = [];
    const flush = async () => {
      if (!gz.write(buf.join(""))) await once(gz, "drain");
      buf = [];
    };
    const proc = spawn("unzip", ["-p", REGISTER_ZIP], { stdio: ["ignore", "pipe", "inherit"] });
    for await (const line of createInterface({ input: proc.stdout })) {
      if (!H) {
        H = Object.fromEntries(line.replace(/^\uFEFF/, "").split(";").map((c, i) => [c, i]));
        continue;
      }
      const c = line.split(";");
      if (c.length !== Object.keys(H).length) {
        bad++;
        continue;
      }
      if (c[H.ADR_STATUS] !== "real" || !c[H.STN_LABEL] || !c[H.ADR_NUMBER] || !(+c[H.ADR_EASTING] > 0)) continue;
      buf.push(
        `${(+c[H.ADR_EASTING]).toFixed(1)};${(+c[H.ADR_NORTHING]).toFixed(1)};${c[H.STN_LABEL]};${c[H.ADR_NUMBER]};${c[H.ZIP_LABEL]}\n`,
      );
      if (++kept % 20000 === 0) await flush();
    }
    await flush();
    gz.end();
    await once(done, "finish");
    assert.ok(kept > 2_500_000 && bad < 100, `register cache invalid (${kept} kept, ${bad} bad)`);
    fs.renameSync(REGISTER + ".part", REGISTER);
  }
  const out: RegAddress[] = [];
  let total = 0;
  for await (const line of createInterface({ input: fs.createReadStream(REGISTER).pipe(zlib.createGunzip()) })) {
    total++;
    const [e, n, street, nr, zip] = line.split(";"), a = { e: +e, n: +n, street, nr, zip };
    if (keep(a)) out.push(a);
  }
  assert.ok(total > 2_500_000, "register cache truncated");
  return { addresses: out, total };
}
