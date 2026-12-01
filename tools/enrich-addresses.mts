// Usage: node tools/enrich-addresses.mts [--ch] [files...]
// Fills missing addresses from the official building address register (swisstopo "Amtliches Gebäudeadressverzeichnis",
// docs/places-data.md#addresses-from-the-register): an item without an address takes the nearest register address within
// 25 m (address_source = "derived:gwr", address_distance_m). Rewrites the files in place; idempotent (derived values are redone).
//   Bern (default: data/places.json, data/amenities.json; run after tools/build-places.mts and tools/build-amenities.mts):
//     address = "Street Nr, PLZ City"; an OSM address whose street the register does not know within 50 m gets
//     address_check = "street_mismatch" and address_official = the nearest register address.
//   --ch (default: data/ch/osm-amenities.json.gz, official-ch.json, toilets-ch.json; run after their builders):
//     address = "Street Nr", and postcode and city.
// Needs `unzip` on PATH the first time, to cache the register (data/raw/gebaeudeadressen-ch.csv.gz).
import assert from "node:assert/strict";
import { readJson, readRegister, toLV95, writeJson } from "./lib.mts";
import type { RegAddress } from "./lib.mts";

const ch = process.argv.includes("--ch");
const args = process.argv.slice(2).filter((a) => a !== "--ch");
const FILES = args.length ? args : ch ? ["data/ch/osm-amenities.json.gz", "data/ch/official-ch.json", "data/ch/toilets-ch.json"] : ["data/places.json", "data/amenities.json"];
const FILL_M = 25, CHECK_M = 50, CELL = 50; // CELL >= both radii, so the cells around an item's are enough

/** A record of a data file, as far as it is read and changed here. */
interface Item {
  id: string;
  name?: string | null;
  lat: number;
  lon: number;
  address: string | null; // Bern: "Neuengasse 15, 3011 Bern"; CH: "Neuengasse 15"
  street?: string | null; // the parts of the address: places.json, and postcode and city in the CH files
  housenumber?: string | null;
  postcode?: string | null;
  city?: string | null;
  tags?: Record<string, string>;
  address_source?: "derived:gwr"; // the address is the register's nearest one, not the source's
  address_distance_m?: number;
  address_check?: "street_mismatch"; // Bern: the register knows no street of OpenStreetMap's name within CHECK_M
  address_official?: string; // the nearest register address, for a street_mismatch
}
type Doc = { items?: Item[]; categories?: Record<string, Item[]> };
const itemsOf = (d: Doc) => d.items ?? Object.values(d.categories!).flat();

// Comparable street key; drops a trailing house number some OSM items put inside addr:street ("Rain 13").
const normStreet = (s: string) => s.normalize("NFC").replace(/\s+\d+\s*[a-z]?$/i, "").toLowerCase().replace(/ß/g, "ss")
  .replace(/str\.?(?=\s|$)/g, "strasse").replace(/[^\p{L}\p{N}]/gu, "");
assert.equal(normStreet("Flughafenstr. "), normStreet("Flughafenstrasse"));
assert.equal(normStreet("Rain 13"), normStreet("Rain"));
assert.equal(normStreet("Strasse 3a"), "strasse");
assert.notEqual(normStreet("Flughafenstrasse"), normStreet("Flugplatzstrasse"));

// Load the files first, so only the register cells near the items that are looked up are kept in memory.
const docs = FILES.map((file) => ({ file, doc: readJson<Doc>(file) }));
const need = (it: Item) => it.address == null || it.address_source === "derived:gwr";
const cellOf = (e: number, n: number) => [Math.floor(e / CELL), Math.floor(n / CELL)];
const wanted = new Set<string>();
for (const { doc } of docs) for (const it of itemsOf(doc)) if (!ch || need(it)) {
  const [gx, gy] = cellOf(...toLV95(it.lat, it.lon));
  for (let x = gx - 1; x <= gx + 1; x++) for (let y = gy - 1; y <= gy + 1; y++) wanted.add(`${x},${y}`);
}
const { addresses, total } = await readRegister((a) => wanted.has(cellOf(a.e, a.n).join(",")));
const grid = new Map<string, RegAddress[]>();
for (const a of addresses) { const k = cellOf(a.e, a.n).join(","); (grid.get(k) ?? grid.set(k, []).get(k)!).push(a); }
console.log(`register: ${total} real addresses, ${addresses.length} near the items`);

/** The register addresses within r metres, nearest first. */
function near(lat: number, lon: number, r: number) {
  const [e, n] = toLV95(lat, lon), [gx, gy] = cellOf(e, n);
  const hits: [d: number, a: RegAddress][] = [];
  for (let x = gx - 1; x <= gx + 1; x++) for (let y = gy - 1; y <= gy + 1; y++)
    for (const a of grid.get(`${x},${y}`) ?? []) { const d = Math.hypot(a.e - e, a.n - n); if (d <= r) hits.push([d, a]); }
  return hits.sort((p, q) => p[0] - q[0]);
}

const pct = (k: number, n: number) => `${k} (${n ? ((k / n) * 100).toFixed(1) : 0}%)`;
let totals = { n: 0, before: 0, after: 0 };
for (const { file, doc } of docs) {
  const items = itemsOf(doc), bern = !ch;
  const before = items.filter((i) => i.address != null && i.address_source !== "derived:gwr").length;
  let derived = 0, checked = 0;
  const mismatches: string[] = [], dists: number[] = [];
  for (const it of items) {
    if (it.address_source === "derived:gwr") { // undo a previous run
      it.address = null;
      if (bern) for (const f of ["street", "housenumber", "postcode", "city"] as const) if (f in it) it[f] = null;
    }
    delete it.address_source; delete it.address_distance_m;
    if (bern) { delete it.address_check; delete it.address_official; }
    const hits = near(it.lat, it.lon, bern ? CHECK_M : FILL_M);
    if (it.address) {
      if (!bern) continue;
      const street = it.street ?? it.tags?.["addr:street"] ?? it.tags?.["addr:place"];
      if (!street || !hits.length) continue; // nothing to compare against
      checked++;
      if (!hits.some(([, a]) => normStreet(a.street) === normStreet(street))) {
        it.address_check = "street_mismatch";
        it.address_official = `${hits[0][1].street} ${hits[0][1].nr}, ${hits[0][1].zip}`;
        mismatches.push(`${it.id} "${it.name}": OSM "${it.address}" -> register "${it.address_official}" (${hits[0][0].toFixed(0)} m)`);
      }
    } else if (hits.length && hits[0][0] <= FILL_M) {
      const [d, a] = hits[0], [postcode, ...city] = a.zip.split(" ");
      Object.assign(it, bern
        ? { address: `${a.street} ${a.nr}, ${a.zip}`, address_source: "derived:gwr", address_distance_m: Math.round(d * 10) / 10,
            ...("street" in it ? { street: a.street, housenumber: a.nr, postcode, city: city.join(" ") } : {}) }
        : { address: `${a.street} ${a.nr}`, postcode, city: city.join(" "), address_source: "derived:gwr", address_distance_m: Math.round(d * 10) / 10 });
      derived++;
      dists.push(d);
    }
  }
  // self-checks
  const fills = items.filter((i) => i.address_source === "derived:gwr");
  assert.ok(fills.every((i) => i.address && i.address_distance_m! <= FILL_M && (bern || /^\d{4}$/.test(i.postcode!))));
  assert.ok(items.filter((i) => i.address_check).every((i) => i.address && i.address_official && !i.address_source));
  for (const it of fills.slice(0, 20)) { // the grid lookup agrees with brute force
    const [e, n] = toLV95(it.lat, it.lon);
    let best = Infinity;
    for (const a of addresses) best = Math.min(best, Math.hypot(a.e - e, a.n - n));
    assert.ok(Math.abs(best - it.address_distance_m!) <= 0.05, `grid vs brute force ${it.id}`);
  }
  writeJson(file, doc);
  dists.sort((a, b) => a - b);
  const median = dists.length ? dists[dists.length >> 1].toFixed(1) : "-";
  console.log(`${file}: ${items.length} items, address ${pct(before, items.length)} → ${pct(before + derived, items.length)} (+${derived}, median ${median} m)`
    + (bern ? `; OSM addresses checked ${checked}, street_mismatch ${mismatches.length}` : ""));
  for (const m of mismatches.slice(0, 10)) console.log("   ", m);
  totals = { n: totals.n + items.length, before: totals.before + before, after: totals.after + before + derived };
}
console.log(`total ${totals.n} items, address ${pct(totals.before, totals.n)} → ${pct(totals.after, totals.n)}`);
