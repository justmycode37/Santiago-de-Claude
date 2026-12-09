// What the place builders of tools/ share (docs/places-data.md): downloads with retries, OSM from the Geofabrik extract, opendata.swiss raw
// files, Swiss coordinates, zip and GeoPackage reading, the official address register, gzip-aware JSON, and how an
// OpenStreetMap object is sorted into a category (one source of truth for every OSM build, Bern and Switzerland).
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

export interface LatLon { lat: number; lon: number }
/** The box of the Bern builds: City of Bern plus edges of Köniz, Muri, Ostermundigen, Ittigen. */
export const BERN = { S: 46.9, W: 7.34, N: 46.99, E: 7.5 };
export const BERN_BBOX = "46.9,7.34,46.99,7.5"; // S,W,N,E
/** The Switzerland-wide builds ask for one canton at a time: the area drops Büsingen/Campione/Liechtenstein and names the canton. */
export const CANTONS = ["AG", "AI", "AR", "BE", "BL", "BS", "FR", "GE", "GL", "GR", "JU", "LU", "NE", "NW", "OW", "SG", "SH", "SO", "SZ", "TG", "TI", "UR", "VD", "VS", "ZG", "ZH"];
export const inBox = (p: LatLon, b: { S: number; W: number; N: number; E: number }) => p.lat >= b.S && p.lat <= b.N && p.lon >= b.W && p.lon <= b.E;
export const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));
export const r6 = (x: number) => Math.round(x * 1e6) / 1e6;
/** Metres between two points, flat-earth (fine below a few km). `k` = metres per degree (the toilet builds use 111195). */
export const metres = (a: LatLon, b: LatLon, k = 111320) => Math.hypot((a.lat - b.lat) * k, (a.lon - b.lon) * k * Math.cos((a.lat * Math.PI) / 180));

// ---- Files ----

/** A JSON file, gunzipped when its name ends in .gz. */
export const readJson = <T,>(file: string): T => {
  const raw = fs.readFileSync(file);
  return JSON.parse((file.endsWith(".gz") ? zlib.gunzipSync(raw) : raw).toString("utf8")) as T;
};
/** Writes JSON, gzipped (level 9) when the name ends in .gz; returns the bytes before gzip. */
export function writeJson(file: string, value: unknown) {
  const json = JSON.stringify(value);
  fs.writeFileSync(file, file.endsWith(".gz") ? zlib.gzipSync(json, { level: 9 }) : json);
  return Buffer.byteLength(json);
}
/** A ";"-separated CSV with a header row (ATLAS exports): one object per row, "" for an empty cell. */
export function readCsv<Row = Record<string, string>>(file: string): Row[] {
  const [head, ...lines] = fs.readFileSync(file, "utf8").replace(/^﻿/, "").split(/\r?\n/).filter(Boolean);
  const cols = head.split(";");
  return lines.map((l) => { const v = l.split(";"); return Object.fromEntries(cols.map((c, i) => [c, v[i] ?? ""])) as Row; });
}

// ---- Downloads ----

const BROWSER_UA = "Mozilla/5.0 (bern-access-hackathon)"; // map.bern.ch answers plain clients with "Access Denied"
/** GET with three tries: JSON (an `error` member counts as a failure) or the raw bytes. */
export function get(url: string, as: "buf"): Promise<Buffer>;
export function get<T>(url: string, as?: "json"): Promise<T>;
export async function get(url: string, as = "json"): Promise<unknown> {
  for (let attempt = 1; ; attempt++) {
    try {
      const res = await fetch(url, { headers: { "User-Agent": BROWSER_UA }, signal: AbortSignal.timeout(120000) });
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

const RAW = "data/raw"; // downloads, not committed (.gitignore)
/** The current address of a file of an opentransportdata.swiss dataset: the resource ids change when the data is
 *  republished, so it is read from the dataset's page (as kante/scripts/fetch-data.sh atlas_url). */
export async function otdFileUrl(dataset: string, file: string): Promise<string> {
  const page = await (await fetch(`https://data.opentransportdata.swiss/dataset/${dataset}`, { headers: { "User-Agent": "Mozilla/5.0" } })).text();
  const url = page.match(new RegExp(`https://[^"'\\s]*/download/${file.replace(/\./g, "\\.")}(?=["'\\s])`))?.[0];
  assert.ok(url, `opentransportdata.swiss ${dataset}: no ${file} on the dataset's page`);
  return url;
}

/** data/raw/<file>: an ATLAS "actual date" export, downloaded when missing (otdFileUrl()). */
export async function atlasCsv(file: "service-point.csv" | "actual-date-toilet.csv") {
  const path = `${RAW}/${file}`;
  if (fs.existsSync(path)) return path;
  const [pkg, suffix] = file === "service-point.csv" ? ["service-point-v2", "actual-date-swiss-service-point.csv"] : ["toilet-v2", file];
  const ua = { headers: { "User-Agent": "Mozilla/5.0" } }; // opentransportdata.swiss answers 403 without one
  const url = await otdFileUrl(pkg, suffix);
  const res = await fetch(url, ua);
  assert.ok(res.ok, `${url}: HTTP ${res.status}`);
  fs.mkdirSync(RAW, { recursive: true });
  fs.writeFileSync(path, Buffer.from(await res.arrayBuffer()));
  return path;
}

// ---- OpenStreetMap, from the Geofabrik extract (tools/osm_pbf.py answers Overpass-style queries) ----

export type OsmTags = Record<string, string>;
/** An element of an Overpass answer (`out center tags`): a node has its own position, a way or relation its center. */
interface OverpassElement { type: "node" | "way" | "relation"; id: number; lat?: number; lon?: number; center?: LatLon; tags?: OsmTags }
/** The element with the canton whose query returned it ("" for the Bern builds). */
export type Located = OverpassElement & { canton: string };
export const ORDER = { node: 0, way: 1, relation: 2 }; // nodes first, so a node wins over the way of the same thing

/** The query for `statements` ("nwr[amenity=toilets]"), in the Bern box or (canton given) one canton's area. */
export const overpassQuery = (statements: string[], canton: string | null) => canton
  ? `[out:json];\narea["ISO3166-2"="CH-${canton}"][admin_level=4]->.a;\n(\n${statements.map((s) => `  ${s}(area.a);`).join("\n")}\n);\nout center tags;`
  : `[out:json][bbox:${BERN_BBOX}];\n(\n${statements.map((s) => `  ${s};`).join("\n")}\n);\nout center tags;`;

/** A query to ask of the extract: `id` names its answer, `canton` null is the Bern box. */
export interface OsmJob { id: string; statements: string[]; canton: string | null }

/**
 * Answers the jobs from the Geofabrik extract of Switzerland, all in one reading of the file (about 2 minutes for the
 * 26 cantons). With `cache`, each answer is kept there as `<id>.json.gz` and a job whose file exists is not asked
 * again. Same rules as the Overpass server this replaced: a way crossing a canton's border is in both cantons.
 */
export async function osmQueries(jobs: OsmJob[], cache?: string | null): Promise<Map<string, OverpassElement[]>> {
  const dir = cache ?? fs.mkdtempSync(join(tmpdir(), "osm-"));
  const file = (id: string) => join(dir, `${id}.json.gz`);
  const todo = jobs.filter((j) => !fs.existsSync(file(j.id)));
  try {
    if (todo.length) {
      const python = process.env.PYTHON ?? (process.platform === "win32" ? "python" : "python3");
      const child = spawn(python, [fileURLToPath(new URL("./osm_pbf.py", import.meta.url)), "--out-dir", dir], { stdio: ["pipe", "inherit", "inherit"] });
      child.stdin.end(JSON.stringify(Object.fromEntries(todo.map((j) => [j.id, overpassQuery(j.statements, j.canton)]))));
      const [code] = await once(child, "exit");
      assert.equal(code, 0, "tools/osm_pbf.py failed (needs `pip install osmium shapely` and the Geofabrik extract, see its header)");
    }
    return new Map(jobs.map((j) => [j.id, readJson<OverpassElement[]>(file(j.id))]));
  } finally {
    if (!cache) fs.rmSync(dir, { recursive: true, force: true });
  }
}

/** Address parts of OSM tags: "Neuengasse 15", "3011 Bern", and both in one line. */
export function osmAddress(t: OsmTags) {
  const street = t["addr:street"] ?? t["addr:place"], housenumber = t["addr:housenumber"], postcode = t["addr:postcode"], city = t["addr:city"];
  const line1 = [street, housenumber].filter(Boolean).join(" "), line2 = [postcode, city].filter(Boolean).join(" ");
  return { street, housenumber, postcode, city, line1, address: [line1, line2].filter(Boolean).join(", ") };
}
/** The tags under a prefix, without it ("diet:vegan" → vegan), or null. */
export const prefixed = (t: OsmTags, p: string) => {
  const o = Object.fromEntries(Object.entries(t).filter(([k]) => k.startsWith(p)).map(([k, v]) => [k.slice(p.length), v]));
  return Object.keys(o).length ? o : null;
};

// ---- OSM categories: places (data/places.json, data/ch/osm-places.json.gz) ----

/** The eight kinds of place the places files are grouped by. */
export type PlaceGroup = "lodging" | "health" | "food_drink" | "attractions_culture" | "worship" | "shopping" | "services" | "leisure_sport";
const set = (s: string) => new Set(s.split(" "));
const LODGING = set("hotel hostel guest_house apartment motel camp_site caravan_site chalet alpine_hut");
export const HEALTH_AMENITY = set("doctors dentist pharmacy hospital clinic veterinary");
export const FOOD_AMENITY = set("restaurant cafe fast_food bar pub biergarten ice_cream food_court nightclub");
export const FOOD_SHOP = set("bakery pastry confectionery deli butcher cheese chocolate coffee tea wine alcohol beverages greengrocer farm health_food seafood");
export const CULTURE_AMENITY = set("theatre cinema arts_centre library events_venue conference_centre music_venue casino planetarium");
const CULTURE_TOURISM = set("attraction museum gallery viewpoint artwork zoo theme_park aquarium");
export const SERVICE_AMENITY = set("post_office bank car_rental car_wash fuel charging_station courthouse childcare kindergarten school university college language_school driving_school music_school dancing_school prep_school research_institute community_centre social_facility social_centre police fire_station townhall bureau_de_change money_transfer bicycle_rental car_sharing");
export const LEISURE = set("park garden sports_centre fitness_centre swimming_pool stadium ice_rink pitch dog_park nature_reserve water_park miniature_golf bowling_alley sauna golf_course escape_game amusement_arcade dance horse_riding sports_hall marina");
export const PRIVATE = set("private no permit residents employees delivery agricultural forestry");
/** Places kept without a name; everything else must have one. */
export const UNNAMED_OK = set("parking fuel charging_station");
/** A set as an Overpass value regex: "^(a|b|c)$" with its quotes. */
export const rx = (s: Set<string> | string[]) => `"^(${[...s].join("|")})$"`;

// Precedence (first match wins): lodging > health amenity > food amenity/shop > culture amenity/tourism > worship >
// marketplace > services (amenity, office=coworking/diplomatic, shop=car/car_repair) > leisure > other shop > healthcare=* > office=* > craft=* > historic=*.
export function categorizePlace(t: OsmTags): [group: PlaceGroup, category: string] | null {
  const a = t.amenity, priv = PRIVATE.has(t.access);
  if (LODGING.has(t.tourism)) return ["lodging", t.tourism];
  if (HEALTH_AMENITY.has(a)) return ["health", a];
  if (FOOD_AMENITY.has(a)) return ["food_drink", a];
  if (FOOD_SHOP.has(t.shop)) return ["food_drink", t.shop];
  if (CULTURE_AMENITY.has(a)) return ["attractions_culture", a];
  if (CULTURE_TOURISM.has(t.tourism)) return ["attractions_culture", t.tourism];
  if (t.tourism === "information" && t.information === "office") return ["attractions_culture", "tourist_information"];
  if (a === "place_of_worship") return ["worship", "place_of_worship"];
  if (a === "marketplace") return ["shopping", "marketplace"];
  if (a === "parking") return !priv && (t.capacity || t.name) ? ["services", "parking"] : null;
  if (a === "recycling" && t.recycling_type === "centre") return ["services", "recycling_centre"];
  if (a === "coworking_space" || t.office === "coworking") return ["services", "coworking"];
  if (a === "embassy" || t.office === "diplomatic") return ["services", "embassy"];
  if (SERVICE_AMENITY.has(a)) return ["services", a];
  if (t.shop === "car" || t.shop === "car_repair") return ["services", t.shop];
  if (LEISURE.has(t.leisure)) return priv ? null : ["leisure_sport", t.leisure];
  if (t.shop && t.shop !== "vacant" && t.shop !== "no") return ["shopping", t.shop];
  if (t.healthcare) return ["health", t.healthcare];
  if (t.office) return ["services", t.office];
  if (t.craft) return ["services", t.craft];
  if (t.historic) return ["attractions_culture", t.historic];
  return null;
}

// ---- OSM categories: amenities (data/amenities.json, data/ch/osm-amenities.json.gz, the amenities of data/ch/osm-places.json.gz) ----

/** amenity=<value> that becomes category <value> as-is */
export const AMENITY_SAME = ["bench", "shelter", "shower", "post_office", "post_box", "bank", "bureau_de_change", "money_transfer", "police", "townhall",
  "social_facility", "place_of_worship", "dentist", "veterinary", "telephone", "public_bookcase", "bicycle_repair_station", "bicycle_parking",
  "recycling", "water_point", "internet_cafe", "car_sharing", "taxi", "bicycle_rental", "food_sharing", "give_box", "embassy"];
const LOCKERS = ["locker", "lockers", "luggage_locker"];
/** The basic needs: the categories of data/ch/osm-amenities.json.gz. The CH places build fetches the others. */
export const CH_BASIC = new Set(["toilets", "drinking_water", "pharmacy", "hospital", "clinic", "doctors", "library", "atm", "community_centre",
  "supermarket", "wifi", "aed", "emergency_phone", "shelter", "shower", "post_office", "bureau_de_change", "money_transfer", "police",
  "social_facility", "dentist", "public_bookcase", "bicycle_repair_station", "food_sharing", "give_box", "lockers", "phone_charging",
  "disabled_parking", "playground", "elevator"]);
// [the category the tags give (null: none), …] in order, first match wins, so a library with free wifi stays a library.
// New categories come after wifi so every element categorized by the first build keeps its category.
const AMENITY_RULES: ((t: OsmTags) => string | null)[] = [
  (t) => (t.amenity === "toilets" ? "toilets" : null),
  (t) => (t.amenity === "drinking_water" || ((t.amenity === "fountain" || t.man_made === "water_tap") && t.drinking_water === "yes") ? "drinking_water" : null),
  (t) => (["pharmacy", "hospital", "clinic", "doctors", "library", "atm", "community_centre"].includes(t.amenity) ? t.amenity : null),
  (t) => (t.shop === "supermarket" ? "supermarket" : null),
  (t) => (t.internet_access === "wlan" && t["internet_access:fee"] === "no" ? "wifi" : null),
  (t) => (t.emergency === "defibrillator" ? "aed" : null),
  (t) => (t.emergency === "phone" ? "emergency_phone" : null),
  (t) => (AMENITY_SAME.includes(t.amenity) ? t.amenity : null),
  (t) => (t.office === "diplomatic" ? "embassy" : null),
  (t) => (LOCKERS.includes(t.amenity) ? "lockers" : null),
  (t) => (t.amenity === "device_charging_station" ? "phone_charging" : null),
  (t) => (t.amenity === "charging_station" ? "ev_charging" : null),
  (t) => (t.amenity === "changing_table" ? "baby_changing" : null),
  (t) => (t.amenity === "vending_machine" && /public_transport_tickets/.test(t.vending ?? "") ? "ticket_machine" : null),
  (t) => (t.amenity === "parking_space" && t.parking_space === "disabled" ? "disabled_parking" : null),
  (t) => (t.amenity === "parking" && t["capacity:disabled"] && !["no", "0"].includes(t["capacity:disabled"]) ? "disabled_parking" : null),
  (t) => (t.leisure === "playground" ? "playground" : null),
  (t) => (t.highway === "elevator" ? "elevator" : null),
];
/** The amenity category of an object; with `only`, the rules giving another category are skipped (the CH basic build). */
export function categorizeAmenity(t: OsmTags, only?: Set<string>) {
  for (const rule of AMENITY_RULES) {
    const c = rule(t);
    if (c && (!only || only.has(c))) return c;
  }
  return null;
}
/** The Overpass statements of the amenity builds; `ch` only those of the basic needs (CH_BASIC). */
export const amenityStatements = (ch: boolean) => [
  "nwr[amenity=toilets]", "nwr[amenity=drinking_water]", "nwr[amenity=fountain][drinking_water=yes]", "nwr[man_made=water_tap][drinking_water=yes]",
  'nwr[amenity~"^(pharmacy|hospital|clinic|doctors|library|atm|community_centre)$"]', 'nwr[internet_access=wlan]["internet_access:fee"=no]',
  "nwr[shop=supermarket]", 'nwr[emergency~"^(defibrillator|phone)$"]', "nwr[leisure=playground]", "nwr[highway=elevator]",
  "nwr[amenity=parking_space][parking_space=disabled]", 'nwr[amenity=parking]["capacity:disabled"]',
  `nwr[amenity~${rx([...AMENITY_SAME.filter((a) => !ch || CH_BASIC.has(a)), ...LOCKERS, "device_charging_station", ...(ch ? [] : ["charging_station", "changing_table"])])}]`,
  ...(ch ? ["nwr[toilets=yes][amenity!=toilets]", "nwr[tourism=alpine_hut]", 'nwr["toilets:wheelchair"~"^(yes|designated|limited)$"][amenity!=toilets]',
    'nwr["toilets:access"][amenity!=toilets]', "nwr[drinking_water=yes]", "nwr[shower=yes][amenity!=shower]"] : ['nwr[amenity=vending_machine][vending~"public_transport_tickets"]', "nwr[office=diplomatic]"]),
];
/** Keeps an amenity once: the same category at the same spot (~1 m), or the same category and name within 15 m (feed nodes first). */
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

// ---- Swiss coordinates (swisstopo's approximate formulas, ~1 m) ----

export type LonLat = [lon: number, lat: number];
function lv03ToWgs(y: number, x: number): LonLat {
  const Y = (y - 600000) / 1e6, X = (x - 200000) / 1e6;
  const lon = 2.6779094 + 4.728982 * Y + 0.791484 * Y * X + 0.1306 * Y * X * X - 0.0436 * Y ** 3;
  const lat = 16.9023892 + 3.238272 * X - 0.270978 * Y * Y - 0.002528 * X * X - 0.0447 * Y * Y * X - 0.014 * X ** 3;
  return [(lon * 100) / 36, (lat * 100) / 36];
}
export const lv95ToWgs = (e: number, n: number) => lv03ToWgs(e - 2000000, n - 1000000);
/** WGS84 → LV95 metres, so distances are plain metres. */
export function toLV95(lat: number, lon: number): [e: number, n: number] {
  const p = (lat * 3600 - 169028.66) / 10000, l = (lon * 3600 - 26782.5) / 10000;
  return [
    2600072.37 + 211455.93 * l - 10938.51 * l * p - 0.36 * l * p * p - 44.54 * l ** 3,
    1200147.07 + 308807.95 * p + 3745.25 * l * l + 76.63 * p * p - 194.56 * l * l * p + 119.79 * p ** 3,
  ];
}
assert.ok(Math.hypot(...toLV95(46.951082877, 7.438632495).map((v, i) => v - [2600000, 1200000][i])) < 2, "LV95 conversion");

// ---- zip and GeoPackage ----

/** The entry of a zip whose name passes `want` (deflate or store; zip64 sizes via the 0x0001 extra field). */
export function unzip(buf: Buffer, want: (name: string) => boolean) {
  let eocd = buf.length - 22;
  while (eocd >= 0 && buf.readUInt32LE(eocd) !== 0x06054b50) eocd--;
  let p = buf.readUInt32LE(eocd + 16);
  for (let i = 0; i < buf.readUInt16LE(eocd + 10); i++) {
    const nameLen = buf.readUInt16LE(p + 28), extraLen = buf.readUInt16LE(p + 30), name = buf.toString("utf8", p + 46, p + 46 + nameLen);
    if (want(name)) {
      let size = buf.readUInt32LE(p + 20), lh = buf.readUInt32LE(p + 42);
      const usize = buf.readUInt32LE(p + 24), method = buf.readUInt16LE(p + 10);
      for (let x = p + 46 + nameLen; x < p + 46 + nameLen + extraLen; x += 4 + buf.readUInt16LE(x + 2)) {
        if (buf.readUInt16LE(x) !== 1) continue;
        let o = x + 4;
        if (usize === 0xffffffff) o += 8;
        if (size === 0xffffffff) { size = Number(buf.readBigUInt64LE(o)); o += 8; }
        if (lh === 0xffffffff) lh = Number(buf.readBigUInt64LE(o));
      }
      const data = buf.subarray(lh + 30 + buf.readUInt16LE(lh + 26) + buf.readUInt16LE(lh + 28)).subarray(0, size);
      return method === 8 ? zlib.inflateRawSync(data) : data;
    }
    p += 46 + nameLen + extraLen + buf.readUInt16LE(p + 32);
  }
  throw new Error("wanted entry not in zip");
}
/** A GPKG geometry blob ('GP' header, optional envelope, then WKB): a point's x,y; anything else its envelope's centre. */
export function gpkgXY(b: Buffer) {
  const envType = (b[3] >> 1) & 7, o = 8 + [0, 32, 48, 48, 64][envType], le = b[o] === 1;
  const type = le ? b.readUInt32LE(o + 1) : b.readUInt32BE(o + 1);
  if (type % 1000 === 1) return le ? [b.readDoubleLE(o + 5), b.readDoubleLE(o + 13)] : [b.readDoubleBE(o + 5), b.readDoubleBE(o + 13)];
  assert(envType >= 1, `non-point geometry (WKB ${type}) without envelope`);
  const d = (i: number) => (b[3] & 1 ? b.readDoubleLE(8 + 8 * i) : b.readDoubleBE(8 + 8 * i));
  return [(d(0) + d(1)) / 2, (d(2) + d(3)) / 2];
}

// ---- The official building address register (swisstopo, Amtliches Gebäudeadressverzeichnis) ----

const REGISTER_ZIP = `${RAW}/gebaeudeadressen_ch.csv.zip`;
const REGISTER_URL = "https://data.geo.admin.ch/ch.swisstopo.amtliches-gebaeudeadressverzeichnis/amtliches-gebaeudeadressverzeichnis_ch/amtliches-gebaeudeadressverzeichnis_ch_2056.csv.zip";
/** E;N;street;nr;zip label — the real addresses only, ~10% of the zip's CSV; delete it to re-read the zip. */
const REGISTER = `${RAW}/gebaeudeadressen-ch.csv.gz`;
/** An address of the register, in LV95 metres. */
export interface RegAddress { e: number; n: number; street: string; nr: string; /** "3011 Bern" */ zip: string }

/** Makes REGISTER the first time: downloads the national zip (~143 MB) and streams it through `unzip -p`. */
async function ensureRegister() {
  if (fs.existsSync(REGISTER)) return;
  fs.mkdirSync(RAW, { recursive: true });
  if (!fs.existsSync(REGISTER_ZIP)) {
    console.log("downloading", REGISTER_URL);
    const res = await fetch(REGISTER_URL);
    assert.ok(res.ok, `download failed: HTTP ${res.status}`);
    await pipeline(Readable.fromWeb(res.body! as import("node:stream/web").ReadableStream), fs.createWriteStream(REGISTER_ZIP + ".part"));
    fs.renameSync(REGISTER_ZIP + ".part", REGISTER_ZIP);
  }
  const unzipped = spawn("unzip", ["-p", REGISTER_ZIP], { stdio: ["ignore", "pipe", "inherit"] });
  const gz = zlib.createGzip({ level: 6 });
  const done = gz.pipe(fs.createWriteStream(REGISTER + ".part"));
  let H: Record<string, number> | undefined, kept = 0, bad = 0, buf: string[] = [];
  const flush = async () => { if (!gz.write(buf.join(""))) await once(gz, "drain"); buf = []; };
  for await (const line of createInterface({ input: unzipped.stdout })) {
    if (!H) { H = Object.fromEntries(line.replace(/^﻿/, "").split(";").map((c, i) => [c, i])); continue; }
    const c = line.split(";");
    if (c.length !== Object.keys(H).length) { bad++; continue; } // shortcut: ~4 rows with ";" inside a field are skipped
    if (c[H.ADR_STATUS] !== "real" || !c[H.STN_LABEL] || !c[H.ADR_NUMBER] || !(+c[H.ADR_EASTING] > 0)) continue; // planned/outdated
    buf.push(`${(+c[H.ADR_EASTING]).toFixed(1)};${(+c[H.ADR_NORTHING]).toFixed(1)};${c[H.STN_LABEL]};${c[H.ADR_NUMBER]};${c[H.ZIP_LABEL]}\n`);
    if (++kept % 20000 === 0) await flush();
  }
  await flush();
  gz.end();
  await once(done, "finish");
  assert.ok(kept > 2_500_000, `register cache too small (${kept} rows) - is unzip installed?`);
  assert.ok(bad < 100, `${bad} malformed register rows`);
  fs.renameSync(REGISTER + ".part", REGISTER);
}
/** The register's addresses that pass `keep`; also returns how many it has in all. */
export async function readRegister(keep: (a: RegAddress) => boolean) {
  await ensureRegister();
  const out: RegAddress[] = [];
  let total = 0;
  for await (const line of createInterface({ input: fs.createReadStream(REGISTER).pipe(zlib.createGunzip()) })) {
    total++;
    const c = line.split(";"), a = { e: +c[0], n: +c[1], street: c[2], nr: c[3], zip: c[4] };
    if (keep(a)) out.push(a);
  }
  assert.ok(total > 2_500_000, "register cache truncated");
  return { addresses: out, total };
}
