// Usage: node tools/build-places.mts [--ch] [out] [--cache <dir>]
// Google-Maps-style places from OpenStreetMap (overpass.osm.ch): food, shops, hotels, culture, sport, services, health,
// worship (docs/places-data.md). Data: (c) OpenStreetMap contributors, ODbL.
//   Bern (default): data/places.json, with the raw tags.
//   --ch: all of Switzerland, one query per canton and group → data/ch/osm-places.json.gz: slim records (untagged
//         fields left out) with their canton, by group, plus under "amenities" the amenity categories that
//         data/ch/osm-amenities.json.gz leaves out (benches, post boxes, banks, bike parking, recycling, EV charging, …).
// --cache keeps each Overpass answer, so a run that fails half-way picks up where it stopped.
import assert from "node:assert/strict";
import {
  AMENITY_SAME, BERN, BERN_BBOX, CANTONS, CH_BASIC, CULTURE_AMENITY, FOOD_AMENITY, FOOD_SHOP, HEALTH_AMENITY, LEISURE, ORDER, SERVICE_AMENITY,
  UNNAMED_OK, amenityDeduper, categorizeAmenity, categorizePlace, inBox, metres, osmAddress, overpass, prefixed, r6, readJson, rx, sleep, writeJson,
} from "./lib.mts";
import type { LatLon, Located, OsmTags, PlaceGroup } from "./lib.mts";

const args = process.argv.slice(2);
const cacheAt = args.indexOf("--cache");
const CACHE = cacheAt >= 0 ? args.splice(cacheAt, 2)[1] : null;
const ch = args.includes("--ch");
const OUT = args.find((a) => a !== "--ch") ?? (ch ? "data/ch/osm-places.json.gz" : "data/places.json");
const CH = { S: 45.8, W: 5.95, N: 47.81, E: 10.5 };
const MAX_BYTES = 15e6; // Bern: keep the file loadable in a browser

/** A record of data/places.json; in data/ch/osm-places.json.gz the same plus canton, untagged fields left out. */
interface Place {
  id: string; // "node/123", "way/456"
  lat: number;
  lon: number;
  group: PlaceGroup;
  category: string; // the value of the tag that put it in its group: "restaurant", "bakery", "museum"
  canton?: string;
  name: string | null;
  brand: string | null;
  operator: string | null;
  address: string | null; // "Neuengasse 15, 3011 Bern": the four parts below in one line
  street: string | null;
  housenumber: string | null;
  postcode: string | null;
  city: string | null;
  phone: string | null;
  email: string | null;
  website: string | null;
  opening_hours: string | null;
  wheelchair: string | null;
  wheelchair_description: string | null;
  toilets_wheelchair: string | null;
  cuisine: string | null;
  diet: Record<string, string> | null; // the diet:* tags without the prefix: { vegan: "yes" }
  outdoor_seating: string | null;
  takeaway: string | null;
  delivery: string | null;
  payment: Record<string, string> | null; // the payment:* tags without the prefix: { cash: "yes", twint: "yes" }
  level: string | null;
  internet_access: string | null;
  wikidata: string | null;
  description: string | null;
  check_date: string | null;
  tags?: OsmTags; // Bern: all tags but the mappers' own notes; left out for the big categories when the file would pass MAX_BYTES
}
/** An amenity of data/ch/osm-places.json.gz: the fields of data/amenities.json without the raw tags, plus the canton. */
type ChAmenity = Partial<Record<"name" | "address" | "opening_hours" | "fee" | "access" | "wheelchair" | "website" | "operator" | "phone" | "level"
  | "description" | "changing_table" | "covered" | "backrest" | "capacity" | "check_date", string>> & { id: string; lat: number; lon: number; category: string; canton: string };

// The amenities of the Bern build that data/ch/osm-amenities.json.gz lacks: fetched unnamed too
const EXTRA_AMENITY = [...AMENITY_SAME.filter((a) => !CH_BASIC.has(a) && a !== "bench"), "charging_station", "changing_table"];
// One query per group so none times out. Named only where categorizePlace() would drop the unnamed anyway: every place
// but parking (with a name or a capacity), fuel and EV charging needs a name (UNNAMED_OK).
const QUERIES: Record<string, string[]> = {
  food: [`nwr[amenity~${rx(FOOD_AMENITY)}][name]`, `nwr[shop~${rx(FOOD_SHOP)}][name]`],
  shops: ["nwr[shop][name]", "nwr[amenity=marketplace][name]"],
  culture: ["nwr[tourism][name]", "nwr[historic][name]", `nwr[amenity~${rx(CULTURE_AMENITY)}][name]`],
  leisure_health: [`nwr[leisure~${rx(LEISURE)}][name]`, `nwr[amenity~${rx(HEALTH_AMENITY)}][name]`, "nwr[amenity=place_of_worship][name]", "nwr[healthcare][name]"],
  services: [`nwr[amenity~${rx(SERVICE_AMENITY)}][name]`, 'nwr[amenity~"^(fuel|charging_station)$"]', 'nwr[amenity=parking][~"^(name|capacity)$"~"."]',
    'nwr[amenity~"^(recycling|coworking_space|embassy)$"][name]', "nwr[office][name]", "nwr[craft][name]"],
  ...(ch ? {
    amenities: [`nwr[amenity~${rx(EXTRA_AMENITY)}]`, 'nwr[amenity=vending_machine][vending~"public_transport_tickets"]', "nwr[office=diplomatic]"],
    benches: ["nwr[amenity=bench]"],
  } : {}),
};

// Two queries at a time (the Swiss instance takes that), 2 s between the starts of a worker's queries
const jobs = (ch ? CANTONS : [null]).flatMap((canton) => Object.keys(QUERIES).map((key) => ({ canton, key })));
const answers = new Map<string, Located[]>();
let next = 0, done = 0;
const started = Date.now();
async function worker() {
  while (next < jobs.length) {
    const { canton, key } = jobs[next++], label = `${canton ?? "Bern"} ${key}`;
    const els = await overpass(QUERIES[key], canton, label, CACHE && `${CACHE}/${canton ?? "bern"}-${key}.json.gz`);
    answers.set(label, els.map((el) => ({ ...el, canton: canton ?? "" })));
    console.error(`[${++done}/${jobs.length} ${((Date.now() - started) / 60000).toFixed(1)} min] ${label}: ${els.length}`);
    await sleep(2000);
  }
}
await Promise.all([worker(), worker()]);
const byId = new Map<string, Located>(); // ways crossing a canton border: the first canton wins
for (const { canton, key } of jobs) for (const el of answers.get(`${canton ?? "Bern"} ${key}`)!) if (!byId.has(`${el.type}/${el.id}`)) byId.set(`${el.type}/${el.id}`, el);

const slim = <T extends object>(o: T): T => Object.fromEntries(Object.entries(o).filter(([, v]) => v != null && v !== "")) as T;
const DROP = /^(source|note$|fixme$|FIXME$|created_by$)/;
const box = ch ? CH : BERN;
const places: (Place & { tagCount: number })[] = [], amenities: ChAmenity[] = [];
const keepAmenity = amenityDeduper();
let outside = 0;
for (const [id, el] of [...byId].sort((a, b) => ORDER[a[1].type] - ORDER[b[1].type])) {
  const t = el.tags ?? {};
  const lat = el.lat ?? el.center?.lat, lon = el.lon ?? el.center?.lon;
  if (lat == null || lon == null) continue;
  if (!inBox({ lat, lon }, box)) { outside++; continue; } // a way along the edge can have its centre outside
  const a = osmAddress(t), phone = t.phone ?? t["contact:phone"], website = t.website ?? t["contact:website"];
  const pc = categorizePlace(t);
  if (pc && (t.name || UNNAMED_OK.has(pc[1]))) {
    const p: Place = {
      id, lat: ch ? r6(lat) : lat, lon: ch ? r6(lon) : lon, group: pc[0], category: pc[1], ...(ch ? { canton: el.canton } : {}),
      name: t.name ?? null, brand: t.brand ?? null, operator: t.operator ?? null, address: a.address || null,
      street: a.street ?? null, housenumber: a.housenumber ?? null, postcode: a.postcode ?? null, city: a.city ?? null,
      phone: phone ?? t["contact:mobile"] ?? null, email: t.email ?? t["contact:email"] ?? null, website: website ?? t.url ?? null,
      opening_hours: t.opening_hours ?? null, wheelchair: t.wheelchair ?? null, wheelchair_description: t["wheelchair:description"] ?? null,
      toilets_wheelchair: t["toilets:wheelchair"] ?? null, cuisine: t.cuisine ?? null, diet: prefixed(t, "diet:"),
      outdoor_seating: t.outdoor_seating ?? null, takeaway: t.takeaway ?? null, delivery: t.delivery ?? null, payment: prefixed(t, "payment:"),
      level: t.level ?? null, internet_access: t.internet_access ?? null, wikidata: t.wikidata ?? null, description: t.description ?? null,
      check_date: t.check_date ?? null,
      ...(ch ? {} : { tags: Object.fromEntries(Object.entries(t).filter(([k]) => !DROP.test(k))) }),
    };
    places.push({ ...(ch ? slim(p) : p), tagCount: Object.keys(t).length });
  }
  // CH: an amenity of the Bern build that data/ch/osm-amenities.json.gz lacks
  const ac = ch ? categorizeAmenity(t) : null;
  if (ac && !CH_BASIC.has(ac) && keepAmenity(ac, t.name, { lat, lon })) {
    amenities.push(slim<ChAmenity>({
      id, lat: r6(lat), lon: r6(lon), category: ac, canton: el.canton, name: t.name, address: a.address, opening_hours: t.opening_hours,
      fee: t.fee, access: t.access, wheelchair: t.wheelchair, website, operator: t.operator, phone, level: t.level, description: t.description,
      changing_table: t.changing_table, covered: t.covered, backrest: t.backrest, capacity: t.capacity, check_date: t.check_date,
    }));
  }
}

// Node + way of the same place (a shop's point inside its building): same name + category within 25 m → keep the one with more tags
const buckets = new Map<string, (Place & { tagCount: number })[]>();
for (const p of places) if (p.name) {
  const k = `${p.category}|${p.name}`;
  (buckets.get(k) ?? buckets.set(k, []).get(k)!).push(p);
}
const dropped = new Set<Place>();
for (const list of buckets.values()) {
  if (list.length < 2) continue;
  list.sort((a, b) => a.lat - b.lat);
  for (let x = 0; x < list.length; x++) for (let y = x + 1; y < list.length && list[y].lat - list[x].lat < 0.0003; y++) {
    const [p, q] = [list[x], list[y]];
    if (dropped.has(p) || dropped.has(q) || metres(p, q) > 25) continue;
    dropped.add(p.tagCount >= q.tagCount ? q : p);
  }
}
const kept: Place[] = places.filter((p) => !dropped.has(p)).map(({ tagCount, ...p }) => p);

// Self-check: a bad build fails loudly instead of shipping an empty or broken file
for (const list of [kept, amenities] as { id: string; lat: number; lon: number }[][]) {
  assert.equal(new Set(list.map((i) => i.id)).size, list.length, "duplicate ids");
  for (const i of list) assert(inBox(i, box), `${i.id} outside the box`);
}
const count = (list: { category: string }[], c: string) => list.filter((i) => i.category === c).length;
const counts = (list: { category: string }[]) => {
  const o: Record<string, number> = {};
  for (const i of list) o[i.category] = (o[i.category] ?? 0) + 1;
  return o;
};
const generated = new Date().toISOString();
const groups = [...new Set(kept.map((p) => p.group))].sort();
if (!ch) {
  assert.ok(kept.length > 1000, `suspiciously few items: ${kept.length}`);
  const byGroup = Object.fromEntries(groups.map((g) => [g, counts(kept.filter((p) => p.group === g))]));
  const out = { generated, source: "OpenStreetMap contributors (ODbL) via overpass.osm.ch", bbox: BERN_BBOX, counts: byGroup, items: kept };
  if (Buffer.byteLength(JSON.stringify(out)) > MAX_BYTES) { // big categories lose their raw tags
    const totals = counts(kept), big = Object.keys(totals).filter((c) => totals[c] > 1000);
    for (const i of kept) if (big.includes(i.category)) delete i.tags;
    console.log("over 15 MB: dropped tags for", big);
  }
  const bytes = writeJson(OUT, out);
  console.log(kept.length, "items,", dropped.size, "node/way duplicates dropped,", (bytes / 1e6).toFixed(1), "MB", byGroup);
} else {
  for (const [c, min] of [["restaurant", 8000], ["cafe", 2000], ["hotel", 2000], ["bakery", 1000], ["hairdresser", 2000], ["school", 2000], ["place_of_worship", 3000]] as const)
    assert(count(kept, c) >= min, `only ${count(kept, c)} ${c} (expected ${min}+)`);
  for (const [c, min] of [["bench", 50000], ["bicycle_parking", 8000], ["recycling", 4000], ["post_box", 3000], ["ev_charging", 1000]] as const)
    assert(count(amenities, c) >= min, `only ${count(amenities, c)} ${c} (expected ${min}+)`);
  const bern = readJson<{ items: { category: string }[] }>("data/places.json");
  for (const c of ["restaurant", "cafe", "hairdresser"]) { // about what the Bern build has in its box
    const ours = kept.filter((p) => p.category === c && inBox(p, BERN)).length, theirs = count(bern.items, c);
    assert(ours >= theirs * 0.8, `${c} in the Bern box: ${ours}, the Bern build has ${theirs}`);
  }
  const all: Record<string, { counts: Record<string, number>; items: object[] }> = { amenities: { counts: counts(amenities), items: amenities } };
  for (const g of groups) { const items = kept.filter((p) => p.group === g); all[g] = { counts: counts(items), items }; }
  const bytes = writeJson(OUT, { generated, source: "OpenStreetMap contributors via overpass.osm.ch", licence: "ODbL", groups: Object.fromEntries(Object.entries(all).sort(([a], [b]) => (a < b ? -1 : 1))) });
  console.log(`outside the box: ${outside}; places ${kept.length} (${dropped.size} node/way doubles dropped), amenities ${amenities.length}, ${(bytes / 1e6).toFixed(1)} MB:`, counts(amenities));
}
