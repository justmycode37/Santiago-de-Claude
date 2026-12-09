// Usage: node tools/build-amenities.mts [--ch] [out]
// Amenities from OpenStreetMap (the Geofabrik extract, via tools/osm_pbf.py), docs/places-data.md. Data: (c) OpenStreetMap contributors, ODbL.
//   Bern (default): every amenity category in the Bern box → data/amenities.json, with the raw tags.
//   --ch: the basic needs (CH_BASIC) of all of Switzerland, one query per canton → data/ch/osm-amenities.json.gz, slim
//         records with their canton, grouped by category. The other amenities are in data/ch/osm-places.json.gz.
import assert from "node:assert/strict";
import { BERN, CANTONS, CH_BASIC, ORDER, amenityDeduper, amenityStatements, categorizeAmenity, inBox, osmAddress, osmQueries, r6, writeJson } from "./lib.mts";
import type { Located, OsmTags } from "./lib.mts";

const ch = process.argv.includes("--ch");
const OUT = process.argv.slice(2).find((a) => a !== "--ch") ?? (ch ? "data/ch/osm-amenities.json.gz" : "data/amenities.json");
const CH = { S: 45.8, W: 5.95, N: 47.81, E: 10.5 };

/** A record of data/amenities.json. The values are OpenStreetMap's own strings; null = not tagged. */
interface Amenity {
  id: string; // "node/123", "way/456"
  lat: number;
  lon: number;
  category: string; // what categorizeAmenity() makes of the tags: "toilets", "drinking_water", "wifi", …
  name: string | null;
  opening_hours: string | null;
  fee: string | null;
  wheelchair: string | null;
  website: string | null;
  address: string | null; // "Neuengasse 15, 3011 Bern"
  level: string | null;
  access: string | null;
  operator: string | null;
  phone: string | null;
  description: string | null;
  changing_table: string | null;
  unisex: string | null;
  male: string | null;
  female: string | null;
  toilets_wheelchair: string | null;
  toilets_disposal: string | null;
  drinking_water: string | null;
  covered: string | null;
  backrest: string | null;
  capacity: string | null;
  indoor: string | null;
  check_date: string | null;
  tags: OsmTags; // all tags but the mappers' own notes (source, note, fixme, created_by)
}
/** A record of data/ch/osm-amenities.json.gz, under its category. null = not tagged. */
interface ChAmenity {
  id: string;
  lat: number;
  lon: number;
  name: string | null;
  address: string | null; // street and house number: "Neuengasse 15"
  postcode: string | null;
  city: string | null;
  canton: string; // "BE"
  opening_hours: string | null;
  fee: string | null;
  access: string | null;
  wheelchair: string | null;
  toilets_wheelchair: string | null;
  changing_table: string | null;
  unisex: string | null;
  operator: string | null;
  phone: string | null;
  website: string | null;
  level: string | null;
  indoor: string | null;
  drinking_water: string | null;
  check_date: string | null;
  // toilets and showers only
  charge?: string | null;
  fee_conditional?: string | null;
  payment_coins?: string | null;
  paid?: "free" | "paid" | null; // from fee, then charge; null = unknown
}

// "free" / "paid" / null from fee + charge, so toilets and showers can be filtered by cost. fee wins over charge.
function paid(t: OsmTags) {
  const fee = t.fee?.trim().toLowerCase();
  if (fee === "no" || fee === "0") return "free";
  if (fee === "yes") return "paid";
  const n = t.charge?.match(/\d+(?:[.,]\d+)?/)?.[0];
  return n == null ? null : Number(n.replace(",", ".")) > 0 ? "paid" : "free";
}
assert.equal(paid({ fee: "no", charge: "1 CHF" }), "free");
assert.equal(paid({ charge: "0.50 CHF" }), "paid");
assert.equal(paid({ charge: "CHF 0" }), "free");
assert.equal(paid({ fee: "donation" }), null);

const byId = new Map<string, Located>(); // ways crossing a canton border come back from both cantons: the first canton wins
const cantons = ch ? CANTONS : [null];
const answers = await osmQueries(cantons.map((canton) => ({ id: canton ?? "Bern", statements: amenityStatements(ch), canton })));
for (const canton of cantons) {
  const els = answers.get(canton ?? "Bern")!;
  for (const el of els) if (!byId.has(`${el.type}/${el.id}`)) byId.set(`${el.type}/${el.id}`, { ...el, canton: canton ?? "" });
  if (canton) console.error(`${canton}: ${els.length} elements`);
}

const keep = amenityDeduper();
const items: Amenity[] = [], byCat: Record<string, ChAmenity[]> = {};
for (const el of [...byId.values()].sort((a, b) => ORDER[a.type] - ORDER[b.type])) {
  const t = el.tags ?? {};
  const category = categorizeAmenity(t, ch ? CH_BASIC : undefined);
  const lat = el.lat ?? el.center?.lat, lon = el.lon ?? el.center?.lon;
  if (!category || lat == null || lon == null || !keep(category, t.name, { lat, lon })) continue;
  const id = `${el.type}/${el.id}`;
  if (!ch) {
    const join = (sep: string, ...xs: (string | null | undefined)[]) => xs.filter(Boolean).join(sep) || null;
    items.push({
      id, lat, lon, category, name: t.name ?? null, opening_hours: t.opening_hours ?? null, fee: t.fee ?? null,
      wheelchair: t.wheelchair ?? null, website: t.website ?? t["contact:website"] ?? null,
      address: join(", ", join(" ", t["addr:street"], t["addr:housenumber"]), join(" ", t["addr:postcode"], t["addr:city"])),
      level: t.level ?? null, access: t.access ?? null, operator: t.operator ?? null,
      phone: t.phone ?? t["contact:phone"] ?? null, description: t.description ?? null,
      changing_table: t.changing_table ?? null, unisex: t.unisex ?? null, male: t.male ?? null, female: t.female ?? null,
      toilets_wheelchair: t["toilets:wheelchair"] ?? null, toilets_disposal: t["toilets:disposal"] ?? null,
      drinking_water: t.drinking_water ?? null, covered: t.covered ?? null, backrest: t.backrest ?? null,
      capacity: t.capacity ?? null, indoor: t.indoor ?? null, check_date: t.check_date ?? null,
      tags: Object.fromEntries(Object.entries(t).filter(([key]) => !/^(source|note|fixme|created_by)/i.test(key))),
    });
    continue;
  }
  const a = osmAddress(t);
  (byCat[category] ??= []).push({
    id, lat: r6(lat), lon: r6(lon), name: t.name ?? null, address: a.line1 || null, postcode: a.postcode ?? null, city: a.city ?? null,
    canton: el.canton, opening_hours: t.opening_hours ?? null, fee: t.fee ?? null, access: t.access ?? null, wheelchair: t.wheelchair ?? null,
    toilets_wheelchair: t["toilets:wheelchair"] ?? null, changing_table: t.changing_table ?? null, unisex: t.unisex ?? null,
    operator: t.operator ?? null, phone: t.phone ?? t["contact:phone"] ?? null, website: t.website ?? t["contact:website"] ?? null,
    level: t.level ?? null, indoor: t.indoor ?? null, drinking_water: t.drinking_water ?? null, check_date: t.check_date ?? null,
    ...(category === "toilets" || category === "shower"
      ? { charge: t.charge ?? null, fee_conditional: t["fee:conditional"] ?? null, payment_coins: t["payment:coins"] ?? null, paid: paid(t) }
      : {}),
  });
}

// Self-check: a bad build fails loudly instead of shipping an empty or broken layer.
const all: (Amenity | ChAmenity)[] = ch ? Object.values(byCat).flat() : items;
assert.equal(new Set(all.map((i) => i.id)).size, all.length, "duplicate ids");
for (const i of all) assert(inBox(i, ch ? CH : BERN), `${i.id} outside the box`);
const generated = new Date().toISOString();
if (!ch) {
  assert(items.length > 955, `only ${items.length} items, expected more than the first build`);
  writeJson(OUT, { generated, source: "OpenStreetMap contributors (ODbL), Geofabrik extract", items });
  const counts: Record<string, number> = {};
  for (const i of items) counts[i.category] = (counts[i.category] ?? 0) + 1;
  console.log(items.length, "items", counts);
} else {
  for (const c of ["toilets", "drinking_water", "pharmacy"]) assert(byCat[c]?.length > 0, `no ${c}`);
  const bern = byCat.toilets.filter((i) => inBox(i, BERN)).length;
  assert(bern > 100, `only ${bern} toilets in the Bern box`); // the Bern build has ~165
  const categories = Object.fromEntries(Object.entries(byCat).sort(([a], [b]) => (a < b ? -1 : 1)));
  const counts = Object.fromEntries(Object.entries(categories).map(([c, l]) => [c, l.length]));
  const bytes = writeJson(OUT, { generated, source: "OpenStreetMap contributors, Geofabrik extract", licence: "ODbL", counts, categories });
  const cost: Record<string, number> = {};
  for (const i of byCat.toilets) cost[String(i.paid)] = (cost[String(i.paid)] ?? 0) + 1;
  console.log(counts);
  console.log(`total ${all.length} (${(bytes / 1e6).toFixed(1)} MB); toilets in the Bern box: ${bern}; toilets paid:`, cost);
}
