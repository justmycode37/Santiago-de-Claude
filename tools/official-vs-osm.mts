// Usage: node tools/official-vs-osm.mts [--ch-only] [--official FILE] [--report FILE] [--uniques DIR]
// Measurement, not a build: which official open-data portals could go because OpenStreetMap (the Geofabrik extract)
// already has the same things (docs/external-services.md, "Measurement: official portals vs OpenStreetMap").
// For every source of data/ch/official-ch.json (and the Bern lists of data/official-places.json that have an OSM
// counterpart) it counts
//   - the items with no OSM element of the same kind within the radius ("unique": a loss if the source goes), and
//   - the attributes the source gives matched items that the OSM elements nearby lack (Eurokey, 24-hour access,
//     wheelchair, fee, opening status, ...): a gain only the source has.
// A source is droppable only when both are about zero. Also: which source's items another official source has too.
// Needs the Geofabrik extract and `pip install osmium shapely` (tools/osm_pbf.py). Reads the committed official files.
import fs from "node:fs";
import { spawnSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import { readJson, metres } from "./lib.mts";
import type { LatLon, OsmTags } from "./lib.mts";

const args = process.argv.slice(2);
const arg = (name: string) => (args.includes(name) ? args[args.indexOf(name) + 1] : undefined);
const CACHE = "data/raw/official-vs-osm";
const REPORT = arg("--report");
const UNIQUES = arg("--uniques");
const OFFICIAL_CH = arg("--official") ?? "data/ch/official-ch.json"; // e.g. the file as committed, when the working copy has sources removed
const CH_BOX = "45.8,5.95,47.81,10.5", BERN_BOX = "46.9,7.34,46.99,7.5";

// ---------- OSM kinds: what counts as "the same kind of thing" ----------
type Pred = (t: OsmTags) => boolean;
const is = (k: string, ...vs: string[]) => (t: OsmTags) => vs.includes(t[k]);
const any = (...ps: Pred[]) => (t: OsmTags) => ps.some((p) => p(t));
/** kind → [Overpass statements that fetch it, test that sorts a fetched element into it] */
const KINDS: Record<string, { box: "ch" | "bern"; statements: string[]; test: Pred; /** read the answer of another kind and sort it with `test` */ from?: string }> = {
  toilets: { box: "ch", statements: ["nwr[amenity=toilets]"], test: is("amenity", "toilets") },
  shower: { box: "ch", statements: ["nwr[amenity=shower]", "nwr[amenity=toilets][shower=yes]"], test: (t) => t.amenity === "shower" || (t.amenity === "toilets" && t.shower === "yes") },
  // fountains, drinking-water taps, wells: whatever a water point is mapped as (the official lists mix drinking and decorative ones)
  water: { box: "ch", statements: ['nwr[amenity~"^(drinking_water|fountain|water_point)$"]', 'nwr[man_made~"^(water_tap|water_well)$"]'], test: any(is("amenity", "drinking_water", "fountain", "water_point"), is("man_made", "water_tap", "water_well")) },
  // what tools/lib.mts categorizeAmenity() calls drinking_water: the app shows no other water point as drinking water
  drinking: { box: "ch", statements: [], from: "water", test: (t) => t.amenity === "drinking_water" || ((t.amenity === "fountain" || t.man_made === "water_tap") && t.drinking_water === "yes") },
  aed: { box: "ch", statements: ["nwr[emergency=defibrillator]"], test: is("emergency", "defibrillator") },
  hospital: { box: "ch", statements: ['nwr[amenity~"^(hospital|clinic)$"]', 'nwr[healthcare~"^(hospital|clinic)$"]'], test: any(is("amenity", "hospital", "clinic"), is("healthcare", "hospital", "clinic")) },
  helipad: { box: "ch", statements: ['nwr[aeroway~"^(helipad|heliport)$"]'], test: is("aeroway", "helipad", "heliport") },
  assembly: { box: "ch", statements: ["nwr[emergency=assembly_point]"], test: is("emergency", "assembly_point") },
  wifi: { box: "ch", statements: ["nwr[internet_access=wlan]"], test: is("internet_access", "wlan") },
  tickets: { box: "ch", statements: ["nwr[amenity=vending_machine][vending~ticket]"], test: (t) => t.amenity === "vending_machine" && /ticket/.test(t.vending ?? "") },
  waiting: { box: "ch", statements: ['nwr[amenity~"^(waiting_room|shelter)$"]'], test: is("amenity", "waiting_room", "shelter") },
  pharmacy: { box: "ch", statements: ["nwr[amenity=pharmacy]", "nwr[healthcare=pharmacy]"], test: any(is("amenity", "pharmacy"), is("healthcare", "pharmacy")) },
  post_office: { box: "ch", statements: ["nwr[amenity=post_office]"], test: is("amenity", "post_office") },
  library: { box: "ch", statements: ["nwr[amenity=library]"], test: is("amenity", "library") },
  // Bern box only (the Bern lists)
  playground: { box: "bern", statements: ["nwr[leisure=playground]"], test: is("leisure", "playground") },
  pool: { box: "bern", statements: ['nwr[leisure~"^(swimming_pool|water_park)$"]', "nwr[sport=swimming]"], test: (t) => ["swimming_pool", "water_park"].includes(t.leisure) || t.sport === "swimming" },
  ice_rink: { box: "bern", statements: ["nwr[leisure=ice_rink]"], test: is("leisure", "ice_rink") },
  bike_repair: { box: "bern", statements: ["nwr[amenity=bicycle_repair_station]"], test: is("amenity", "bicycle_repair_station") },
  bike_rental: { box: "bern", statements: ["nwr[amenity=bicycle_rental]"], test: is("amenity", "bicycle_rental") },
  bike_parking: { box: "bern", statements: ["nwr[amenity=bicycle_parking]"], test: is("amenity", "bicycle_parking") },
  taxi: { box: "bern", statements: ["nwr[amenity=taxi]"], test: is("amenity", "taxi") },
  car_sharing: { box: "bern", statements: ["nwr[amenity=car_sharing]"], test: is("amenity", "car_sharing") },
  recycling: { box: "bern", statements: ["nwr[amenity=recycling]"], test: is("amenity", "recycling") },
  charging: { box: "bern", statements: ["nwr[amenity=charging_station]"], test: is("amenity", "charging_station") },
  disabled_parking: { box: "bern", statements: ["nwr[amenity=parking_space][parking_space=disabled]", 'nwr[amenity=parking]["capacity:disabled"]'], test: (t) => (t.amenity === "parking_space" && t.parking_space === "disabled") || (t.amenity === "parking" && !!t["capacity:disabled"]) },
  parking: { box: "bern", statements: ["nwr[amenity=parking]"], test: is("amenity", "parking") },
  school: { box: "bern", statements: ['nwr[amenity~"^(school|college|university)$"]'], test: is("amenity", "school", "college", "university") },
  kindergarten: { box: "bern", statements: ['nwr[amenity~"^(kindergarten|childcare)$"]'], test: is("amenity", "kindergarten", "childcare") },
  elderly: { box: "bern", statements: ['nwr[amenity~"^(nursing_home|social_facility)$"]'], test: is("amenity", "nursing_home", "social_facility") },
  community: { box: "bern", statements: ["nwr[amenity=community_centre]"], test: is("amenity", "community_centre") },
  tourist_info: { box: "bern", statements: ["nwr[tourism=information][information=office]"], test: (t) => t.tourism === "information" && t.information === "office" },
  market: { box: "bern", statements: ["nwr[amenity=marketplace]"], test: is("amenity", "marketplace") },
  artwork: { box: "bern", statements: ["nwr[tourism=artwork]"], test: is("tourism", "artwork") },
  cemetery: { box: "bern", statements: ["nwr[landuse=cemetery]", "nwr[amenity=grave_yard]"], test: (t) => t.landuse === "cemetery" || t.amenity === "grave_yard" },
  park: { box: "bern", statements: ['nwr[leisure~"^(park|garden)$"]'], test: is("leisure", "park", "garden") },
  stop: { box: "bern", statements: ['nwr[public_transport~"^(platform|stop_position|station)$"]', "nwr[highway=bus_stop]", 'nwr[railway~"^(tram_stop|station|halt)$"]'], test: (t) => !!t.public_transport || t.highway === "bus_stop" || ["tram_stop", "station", "halt"].includes(t.railway) },
  office: { box: "bern", statements: ["nwr[amenity=townhall]", "nwr[office=government]"], test: (t) => t.amenity === "townhall" || t.office === "government" },
};

// ---------- OSM extract → cached answers ----------
function fetchOsm() {
  const jobs: Record<string, string> = {};
  for (const [kind, k] of Object.entries(KINDS)) {
    const file = `${CACHE}/${kind}.json.gz`;
    if (k.from || fs.existsSync(file)) continue;
    jobs[kind] = `[out:json][bbox:${k.box === "ch" ? CH_BOX : BERN_BOX}];\n(\n${k.statements.map((s) => `  ${s};`).join("\n")}\n);\nout center tags;`;
  }
  if (!Object.keys(jobs).length) return;
  fs.mkdirSync(CACHE, { recursive: true });
  const python = process.env.PYTHON ?? (process.platform === "win32" ? "python" : "python3");
  const r = spawnSync(python, [fileURLToPath(new URL("./osm_pbf.py", import.meta.url)), "--out-dir", CACHE], { input: JSON.stringify(jobs), stdio: ["pipe", "inherit", "inherit"] });
  if (r.status !== 0) throw new Error("tools/osm_pbf.py failed (pip install osmium shapely; the Geofabrik extract must be in data/raw/osm/ or ~/.cache/station3d/)");
}
interface Osm extends LatLon { id: string; t: OsmTags }
fetchOsm();
const osmOf = (kind: string): Osm[] => readJson<{ type: string; id: number; lat?: number; lon?: number; center?: LatLon; tags?: OsmTags }[]>(`${CACHE}/${KINDS[kind].from ?? kind}.json.gz`)
  .map((e) => ({ id: `${e.type}/${e.id}`, lat: (e.lat ?? e.center?.lat)!, lon: (e.lon ?? e.center?.lon)!, t: e.tags ?? {} }))
  .filter((e) => e.lat != null && KINDS[kind].test(e.t));

// ---------- spatial index ----------
const CELL = 0.004; // ~440 m in latitude, ~300 m in longitude: ±1 cell covers any radius used below (≤ 250 m)
class Index<T extends LatLon> {
  private cells = new Map<string, T[]>();
  constructor(items: T[]) { for (const i of items) { const k = this.key(i); (this.cells.get(k) ?? this.cells.set(k, []).get(k)!).push(i); } }
  private key = (p: LatLon) => `${Math.floor(p.lat / CELL)},${Math.floor(p.lon / CELL)}`;
  near(p: LatLon, radius: number): [T, number][] {
    const cy = Math.floor(p.lat / CELL), cx = Math.floor(p.lon / CELL), out: [T, number][] = [];
    for (let y = cy - 1; y <= cy + 1; y++) for (let x = cx - 1; x <= cx + 1; x++)
      for (const i of this.cells.get(`${y},${x}`) ?? []) { const d = metres(p, i); if (d <= radius) out.push([i, d]); }
    return out.sort((a, b) => a[1] - b[1]);
  }
}

// ---------- the official items ----------
interface Official extends LatLon {
  id: string; source: string; category: string; name: string | null; address: string | null; opening_hours: string | null; fee?: string | null;
  wheelchair?: string | null; wheelchair_or_accessibility?: string | null; phone: string | null; website: string | null; props: Record<string, unknown>;
}
const ch = readJson<{ generated: string; items: Official[] }>(OFFICIAL_CH);
const bern = readJson<{ generated: string; items: Official[] }>("data/official-places.json");

/** Official category → OSM kind (primary radius, relaxed radius where the official point is a building/station/area centre). */
interface KindOf { kind: string; relaxed: number; /** the kind that answers "is there one of this kind near it at all" (default: kind) */ wide?: string }
const KIND_OF: Record<string, KindOf> = {
  toilets: { kind: "toilets", relaxed: 30 }, shower: { kind: "shower", relaxed: 30 }, drinking_water: { kind: "drinking", relaxed: 30, wide: "water" }, fountain: { kind: "water", relaxed: 30 },
  aed: { kind: "aed", relaxed: 30 }, hospital: { kind: "hospital", relaxed: 150 }, emergency_department: { kind: "hospital", relaxed: 150 },
  hospital_helipad: { kind: "helipad", relaxed: 100 }, emergency_meeting_point: { kind: "assembly", relaxed: 30 }, wifi: { kind: "wifi", relaxed: 100 },
  ticket_machine: { kind: "tickets", relaxed: 50 }, waiting_room: { kind: "waiting", relaxed: 100 }, pharmacy: { kind: "pharmacy", relaxed: 75 },
  post_office: { kind: "post_office", relaxed: 75 }, library: { kind: "library", relaxed: 75 },
};
/** The Bern lists: category → OSM kind. Areas and buildings are points here (centroid), so the relaxed radius is wider. */
const BERN_KIND_OF: Record<string, KindOf> = {
  playground: { kind: "playground", relaxed: 100 }, swimming_pool: { kind: "pool", relaxed: 100 }, ice_rink: { kind: "ice_rink", relaxed: 100 },
  bicycle_pump: { kind: "bike_repair", relaxed: 30 }, bicycle_rental: { kind: "bike_rental", relaxed: 30 }, bike_share: { kind: "bike_rental", relaxed: 30 },
  bicycle_parking: { kind: "bike_parking", relaxed: 30 }, bicycle_station: { kind: "bike_parking", relaxed: 100 }, taxi: { kind: "taxi", relaxed: 30 },
  car_sharing: { kind: "car_sharing", relaxed: 30 }, recycling: { kind: "recycling", relaxed: 30 }, ev_parking: { kind: "charging", relaxed: 30 },
  disabled_parking: { kind: "disabled_parking", relaxed: 30 }, parking_garage: { kind: "parking", relaxed: 100 }, school: { kind: "school", relaxed: 100 },
  secondary_school: { kind: "school", relaxed: 100 }, vocational_school: { kind: "school", relaxed: 100 }, university: { kind: "school", relaxed: 100 },
  kindergarten: { kind: "kindergarten", relaxed: 100 }, childcare: { kind: "kindergarten", relaxed: 100 }, elderly_care: { kind: "elderly", relaxed: 100 },
  community_centre: { kind: "community", relaxed: 100 }, tourist_info: { kind: "tourist_info", relaxed: 100 }, market: { kind: "market", relaxed: 100 },
  public_art: { kind: "artwork", relaxed: 30 }, cemetery: { kind: "cemetery", relaxed: 100 }, park: { kind: "park", relaxed: 100 },
  transit_stop: { kind: "stop", relaxed: 30 }, railway_station: { kind: "stop", relaxed: 100 },
  city_office: { kind: "office", relaxed: 100 }, cantonal_office: { kind: "office", relaxed: 100 }, federal_office: { kind: "office", relaxed: 100 },
  // the same kinds as the Switzerland-wide lists (Bern box)
  hospital: { kind: "hospital", relaxed: 150 }, aed: { kind: "aed", relaxed: 30 }, wifi: { kind: "wifi", relaxed: 100 }, ticket_machine: { kind: "tickets", relaxed: 50 },
  waiting_room: { kind: "waiting", relaxed: 100 },
};

// ---------- attributes: what the source says, and whether an OSM element nearby already says it ----------
const has = (...keys: string[]) => (t: OsmTags) => keys.some((k) => t[k] != null && t[k] !== "");
const str = (v: unknown) => (v == null ? "" : String(v));
const p = (o: Official, k: string) => o.props?.[k];
const wheel = (o: Official) => o.wheelchair ?? o.wheelchair_or_accessibility ?? null;
/** 24-hour access as the sources write it */
const h24 = (o: Official) => /^(24\s?h|24\/7|24\/365|24 std)/i.test(str(o.opening_hours)) || p(o, "H24") === "OUI";
const eurokey = (o: Official) => p(o, "eurokey") === true || p(o, "EUROKEY_resolved") === "Ja" || /eurokey/i.test(str(o.fee));
interface Attr { name: string; official: (o: Official) => boolean; osm: (t: OsmTags) => boolean }
const COMMON: Attr[] = [
  { name: "opening_hours", official: (o) => !!o.opening_hours, osm: has("opening_hours") },
  { name: "wheelchair", official: (o) => !!wheel(o), osm: has("wheelchair", "toilets:wheelchair") },
  { name: "phone", official: (o) => !!o.phone, osm: has("phone", "contact:phone") },
  { name: "website", official: (o) => !!o.website, osm: has("website", "contact:website", "url") },
];
const ATTRS: Record<string, Attr[]> = {
  toilets: [
    ...COMMON.filter((a) => ["opening_hours", "wheelchair"].includes(a.name)), // toilets-ch.json takes no phone or website from a city list
    { name: "fee", official: (o) => !!o.fee, osm: has("fee", "charge", "fee:conditional") },
    { name: "eurokey", official: eurokey, osm: (t) => t.centralkey === "eurokey" || t.access === "centralkey" || /eurokey/i.test(`${t["toilets:access"] ?? ""}${t.fee ?? ""}${t.note ?? ""}${t.description ?? ""}`) },
  ],
  shower: [...COMMON.filter((a) => ["opening_hours", "wheelchair"].includes(a.name)), { name: "fee", official: (o) => !!o.fee, osm: has("fee", "charge") }],
  water: [
    ...COMMON.slice(0, 1),
    { name: "drinkable", official: (o) => o.category === "drinking_water", osm: (t) => t.amenity === "drinking_water" || ["yes", "conditional"].includes(t.drinking_water) },
    { name: "season/shut-off status", official: (o) => !!o.opening_hours, osm: has("opening_hours", "seasonal", "disused", "operational_status") },
  ],
  aed: [
    ...COMMON.slice(0, 1),
    { name: "24h access", official: h24, osm: (t) => /24\/7/.test(t.opening_hours ?? "") },
  ],
  hospital: [...COMMON, { name: "emergency", official: (o) => o.category === "emergency_department" || p(o, "emergency_department") === true, osm: has("emergency") }],
};
// every other kind: the common four
const attrsOf = (kind: string) => ATTRS[kind === "drinking" ? "water" : kind] ?? COMMON;
/** What the map shows from data/ch/official-ch.json: build-map-places.mts OFFICIAL_CH_KINDS, and the toilets of build-toilets.mts (not showers). */
const SHOWN = new Set(["toilets", "drinking_water", "aed", "ticket_machine", "waiting_room", "wifi", "pharmacy", "post_office", "library"]);

// ---------- the measurement ----------
interface Row { source: string; items: number; hidden: number; at30: number; unique30: number; relaxed: number; uniqueR: number; unique250: number; gains: Record<string, number>; gainItems: number; uniques: Official[]; kinds: string }
const osmIndex: Record<string, Index<Osm>> = {};
const indexOf = (kind: string) => (osmIndex[kind] ??= new Index(osmOf(kind)));

function measure(items: Official[], kindOf: Record<string, KindOf>, shown: Set<string> | null): Row[] {
  const bySource = new Map<string, Official[]>();
  for (const o of items) (bySource.get(o.source) ?? bySource.set(o.source, []).get(o.source)!).push(o);
  const rows: Row[] = [];
  for (const [source, list] of bySource) {
    const row: Row = { source, items: list.length, hidden: 0, at30: 0, unique30: 0, relaxed: 0, uniqueR: 0, unique250: 0, gains: {}, gainItems: 0, uniques: [], kinds: "" };
    const cats = new Set<string>(), hiddenCats = new Set<string>();
    // a phone number or web address that is the same on (nearly) every item is the portal's, not the item's: not a gain
    const generic = (field: "phone" | "website") => new Set(list.map((o) => o[field]).filter(Boolean)).size <= 3;
    const genericPhone = generic("phone"), genericWebsite = generic("website");
    for (const o of list) {
      const k = kindOf[o.category];
      if (!k) continue; // no OSM counterpart kind: not measured
      if (shown && !shown.has(o.category)) { row.hidden++; hiddenCats.add(`${o.category}*`); continue; } // the map does not show these: nothing is lost with them
      cats.add(o.category);
      const idx = indexOf(k.kind), R = SOURCE_RELAXED[source] ?? k.relaxed;
      row.relaxed = R;
      const wide = indexOf(k.wide ?? k.kind).near(o, 250), near = idx.near(o, R), near30 = near.filter(([, d]) => d <= 30);
      if (near30.length) row.at30++; else row.unique30++;
      if (!wide.length) row.unique250++; // not even an OSM one of the kind (a loose one for drinking water) within 250 m
      if (!near.length) { row.uniqueR++; row.uniques.push(o); continue; }
      let gained = false;
      for (const a of attrsOf(k.kind)) {
        if (!a.official(o) || near.some(([e]) => a.osm(e.t))) continue; // the source lacks it, or an OSM element nearby has it
        if ((a.name === "phone" && genericPhone) || (a.name === "website" && genericWebsite)) continue;
        row.gains[a.name] = (row.gains[a.name] ?? 0) + 1;
        gained = true;
      }
      if (gained) row.gainItems++;
    }
    row.kinds = [...cats, ...hiddenCats].join("+"); // * = not on the map
    if (cats.size || row.hidden) rows.push(row);
  }
  return rows;
}

/** ATLAS gives the station centre, and tools/build-toilets.mts matches it to OSM toilets within 100 m (ATLAS_M) */
const SOURCE_RELAXED: Record<string, number> = { "atlas.toilet": 100 };
const chRows = measure(ch.items, KIND_OF, SHOWN);
const bernRows = args.includes("--ch-only") ? [] : measure(bern.items, BERN_KIND_OF, null);

// ---------- redundancy between official sources ----------
/** Share of source A's items that source B has too (same OSM kind, within `radius`). */
function overlaps(items: Official[], kindOf: Record<string, KindOf>, min = 0.9) {
  const out: string[] = [];
  const by = new Map<string, Official[]>();
  for (const o of items) if (kindOf[o.category]) (by.get(o.source) ?? by.set(o.source, []).get(o.source)!).push(o);
  const idx = new Map([...by].map(([s, l]) => [s, new Index(l)]));
  for (const [a, la] of by) for (const [b] of by) {
    if (a === b || la.length < 5) continue;
    const R = Math.max(...la.map((o) => kindOf[o.category].relaxed));
    const same = (o: Official, e: Official) => kindOf[o.category].kind === kindOf[e.category].kind;
    const k = la.filter((o) => idx.get(b)!.near(o, kindOf[o.category].relaxed).some(([e]) => same(o, e))).length;
    if (k / la.length >= min) out.push(`${a} (${la.length}) → ${b}: ${k} (${((k / la.length) * 100).toFixed(0)} %), radius ${R} m`);
  }
  return out;
}

// ---------- the same source in both official files (Bern list inside the Switzerland-wide one) ----------
const bernInChOverlap: string[] = [];
{
  const pairs: [string, string][] = [["kantonbern.aedsto_aedsto", "kantonbern.aed"], ["sbb.wifistation", "sbb.wifistation"], ["sbb.billetautomat", "sbb.billetautomat"],
    ["sbb.haltestelle-wartehallen", "sbb.haltestelle-wartehallen"], ["kantonbern.spital_spitklin", "kantonbern.spital"]];
  for (const [a, b] of pairs) {
    const la = bern.items.filter((o) => o.source === a), idx = new Index(ch.items.filter((o) => o.source === b));
    const k = la.filter((o) => idx.near(o, 30).length).length;
    bernInChOverlap.push(`data/official-places.json ${a} (${la.length}) in data/ch/official-ch.json ${b}: ${k} within 30 m`);
  }
}

// ---------- the report ----------
const gainText = (r: Row) => Object.entries(r.gains).map(([k, v]) => `${k} ${v}`).join(", ") || "none";
const lines: string[] = [];
const table = (title: string, rows: Row[]) => {
  lines.push(`\n### ${title}\n`, "| source | kind | items | not on the map | OSM within 30 m | unique @30 m | unique @app radius | no OSM of the kind within 250 m | attributes OSM lacks (items) | items gaining |", "|---|---|---:|---:|---:|---:|---:|---:|---|---:|");
  for (const r of rows.sort((a, b) => (a.source < b.source ? -1 : 1)))
    lines.push(`| ${r.source} | ${r.kinds} | ${r.items} | ${r.hidden} | ${r.at30} | ${r.unique30} | ${r.uniqueR} (@${r.relaxed} m) | ${r.unique250} | ${gainText(r)} | ${r.gainItems} |`);
};
lines.push(`official-ch.json of ${ch.generated}, official-places.json of ${bern.generated}`);
table("Switzerland-wide lists", chRows);
if (bernRows.length) table("Bern lists (Bern box)", bernRows);
lines.push("\n### Official items another official source has too (>= 90 %)\n", ...overlaps(ch.items, KIND_OF).map((l) => `- ${l}`));
lines.push("\n### The Bern lists inside the Switzerland-wide ones\n", ...bernInChOverlap.map((l) => `- ${l}`));
const text = lines.join("\n");
console.log(text);
if (REPORT) fs.writeFileSync(REPORT, text);
if (UNIQUES) {
  fs.mkdirSync(UNIQUES, { recursive: true });
  for (const r of [...chRows, ...bernRows]) if (r.uniques.length)
    fs.writeFileSync(`${UNIQUES}/${r.source.replace(/[^\w.-]/g, "_")}.tsv`, r.uniques.map((o) => [o.id, o.lat, o.lon, o.name, o.address, o.opening_hours].join("\t")).join("\n"));
}
