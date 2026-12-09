// Usage: node tools/build-toilets.mts [--ch] [out]
// Merges every toilet record we have into one list (docs/places-data.md#toilets). Values are OpenStreetMap-style strings; null = unknown.
//
// Bern (default) → data/toilets.json, the Bern box:
//   osm    - amenity=toilets from data/amenities.json (run tools/enrich-addresses.mts first)
//   atlas  - ATLAS/SBB station toilets (data/raw/actual-date-toilet.csv joined to service-point.csv, downloaded when missing)
//   nette  - Stadt Bern "Nette Toilette" programme (restaurants open their WC to everyone), 12 addresses from the city
//            flyer, geocoded exactly with the official address register
//   Records of different sources within 30 m (ATLAS: 100 m) are one toilet. OSM values win; the other source fills gaps, and a
//   wheelchair disagreement is kept in `notes`. Nette restaurants also take opening hours / wheelchair from the matching
//   restaurant in data/places.json (the WC is usable during business hours).
//
// --ch → data/ch/toilets-ch.json, all of Switzerland (offline, <1 s):
//   osm      - the toilets of data/ch/osm-amenities.json.gz (tools/build-amenities.mts --ch)
//   official - city WC registries (zh.zueriwc, bs.wc, ge.wc, lu.wc, sg.wc, zg.stadtmobiliar) and ATLAS station toilets
//              (atlas.toilet, position = station centre), data/ch/official-ch.json (tools/build-official.mts --ch)
//   nette    - the Nette Toilette restaurants of Bern's data/toilets.json
//   Matching is one-to-one, nearest pair first: city WC <-> OSM toilet within 30 m (same site); ATLAS <-> OSM within 100 m,
//   preferring OSM toilets that look like station toilets; Nette <-> OSM by id, else within 30 m. Unmatched records stay as
//   their own items. Precedence: official city data > OSM > none for paid/price/wheelchair/eurokey (disagreement -> notes);
//   OSM wins for name, address, opening_hours (machine-readable), access, operator; ATLAS only fills gaps.
//   `paid` is "free" | "paid" | "mixed" (site has both a free and a paying WC, by cabin or time of day) | null (unknown).
//   Nothing is excluded: customers/private toilets stay, flagged by `access`.
import fs from "node:fs";
import assert from "node:assert/strict";
import { BERN, atlasCsv, inBox, lv95ToWgs, metres as metresK, readCsv, readJson, readRegister } from "./lib.mts";
import type { LatLon } from "./lib.mts";

const ch = process.argv.includes("--ch");
const OUT = process.argv.slice(2).find((a) => a !== "--ch") ?? (ch ? "data/ch/toilets-ch.json" : "data/toilets.json");
const BERN_FILE = "data/toilets.json";
const metres = (a: LatLon, b: LatLon) => metresK(a, b, 111195);
// loose on purpose: accents and "h" dropped so "Mülirad" ~ "Mühlirad"
const tokens = (generic: Set<string>) => (s: string | null | undefined) => new Set((s ?? "").toLowerCase().split(/[^\p{L}]+/u).filter((w) => w.length >= 4 && !generic.has(w))
  .map((w) => w.normalize("NFD").replace(/\p{M}|h/gu, "")));
const sharing = (nameTokens: ReturnType<typeof tokens>) => (a: string | null | undefined, b: string | null | undefined) =>
  [...nameTokens(a)].some((w) => [...nameTokens(b)].some((v) => v.startsWith(w.slice(0, 5)) || w.startsWith(v.slice(0, 5))));
const pc = (k: number, n: number) => `${k} (${((k / n) * 100).toFixed(0)}%)`;
const NETTE_NOTE = "Nette Toilette (Stadt Bern): free to use without buying anything, during the business's opening hours";

/** A record of data/toilets.json (Bern). */
interface BernRecord extends LatLon {
  id: string; // the OpenStreetMap id ("node/123"), or "atlas/<sloid>", "nette/<n>" for a toilet OpenStreetMap lacks
  name: string | null;
  address: string | null; // "Neuengasse 15, 3011 Bern"
  access: string | null; // OpenStreetMap's access=*: "yes", "customers", "private"
  sources: string[]; // "osm:node/123", "atlas:<sloid> (40 m)", "nette:3 (2 m)", "osm-place:node/456 (2 m)"
  wheelchair: string | null; // step-free access to the place
  toilets_wheelchair: string | null; // there is a toilet for wheelchair users: "yes", "no", "limited"
  eurokey: string | null; // "yes" or unknown
  changing_table: string | null;
  fee: string | null;
  opening_hours: string | null;
  unisex: string | null;
  operator: string | null;
  level: string | null;
  check_date: string | null;
  notes: string | null; // the sources' remarks and their disagreements, joined with "; "
}

if (!ch) await bern(); else chWide();

async function bern() {
  const MATCH_M = 30, ATLAS_MATCH_M = 100; // ATLAS gives the station centre, not the toilet; its WC is typically 30-80 m away
  const NETTE_URL = "https://www.bern.ch/mediencenter/medienmitteilungen/aktuell_ptk/nette-toiletten-gehoeren-definitiv-zu-bern-1/dokumente/flyer-nette-toilette.pdf";
  // From the flyer (press release 11.07.2018). shortcut: hand-copied list, re-check the flyer if the programme changes.
  const NETTE = [
    ["Bar-Club Propeller Bar", "Aarbergergasse", "30"], ["Restaurant Schmiedstube", "Schmiedenplatz", "5"],
    ["Hotel Nydeck – Junkere Bar", "Gerechtigkeitsgasse", "1"], ["Ristorante Santa Lucia", "Bärenplatz", "7"],
    ["The Beef Steakhouse & Bar", "Kramgasse", "74"], ["Confiserie Monnier", "Schauplatzgasse", "26"],
    ["Restaurationsbetriebe Reitschule", "Neubrückstrasse", "8"], ["Restaurant Mülirad", "Gerberngasse", "4"],
    ["Hotel-Restaurant National", "Hirschengraben", "24"], ["Restaurant Brésil", "Bollwerk", "15"],
    ["Restaurant Brasserie Ringgenberg", "Kornhausplatz", "19"], ["Café Tscharni", "Waldmannstrasse", "17"],
  ];
  type Field = Exclude<keyof BernRecord, "id" | "lat" | "lon" | "sources" | "notes">;
  type Toilet = Omit<BernRecord, "notes"> & { notes: string[] };
  /** data/amenities.json, as far as it is read here: OpenStreetMap's amenity=toilets. */
  type Amenity = LatLon & Record<Field | "category" | "description", string | null> & { id: string; tags?: Record<string, string> };
  /** data/places.json, as far as it is read here: the restaurant behind a Nette Toilette. */
  type PlaceItem = LatLon & Record<"name" | "wheelchair" | "toilets_wheelchair" | "opening_hours", string | null> & { id: string };
  /** ATLAS CSV rows: the columns that are read. */
  type ServicePointRow = Record<"sloid" | "designationOfficial" | "businessOrganisationDescriptionDe" | "wgs84North" | "wgs84East", string>;
  type AtlasToiletRow = Record<"sloid" | "parentSloidServicePoint" | "designation" | "wheelchairToilet" | "additionalInformation" | "validFrom" | "validTo", string>;

  const norm = (s: string | null | undefined) => (s ?? "").normalize("NFC").toLowerCase().replace(/ß/g, "ss").replace(/[^\p{L}\p{N}]/gu, "");
  const sharesName = sharing(tokens(new Set(["restaurant", "ristorante", "hotel", "bar", "cafe", "café", "club", "the", "und", "brasserie", "confiserie", "steakhouse", "betriebe"])));
  assert.ok(sharesName("Restaurant Mülirad", "Restaurant Mühlirad") && !sharesName("Restaurant Brésil", "Restaurant Kramer"));
  const FIELDS: Field[] = ["name", "address", "access", "wheelchair", "toilets_wheelchair", "eurokey", "changing_table", "fee", "opening_hours", "unisex", "operator", "level", "check_date"];
  const blank = () => Object.fromEntries(FIELDS.map((f) => [f, null])) as Record<Field, null>;

  // --- OSM
  const osm = readJson<{ items: Amenity[] }>("data/amenities.json").items.filter((i) => i.category === "toilets");
  const items: Toilet[] = osm.map((t) => ({
    id: t.id, lat: t.lat, lon: t.lon, ...blank(),
    name: t.name, address: t.address, access: t.access, wheelchair: t.wheelchair,
    toilets_wheelchair: t.toilets_wheelchair ?? t.wheelchair, // on a standalone toilet, wheelchair=* describes the toilet itself
    eurokey: t.tags?.centralkey === "eurokey" ? "yes" : null,
    changing_table: t.changing_table, fee: t.fee, opening_hours: t.opening_hours, unisex: t.unisex,
    operator: t.operator, level: t.level, check_date: t.check_date ?? t.tags?.["check_date:wheelchair"] ?? null,
    sources: [`osm:${t.id}`], notes: [t.description, t.tags?.["description:de"]].filter(Boolean) as string[],
  }));
  const before = { wheel: items.filter((i) => i.toilets_wheelchair != null).length, oh: items.filter((i) => i.opening_hours != null).length, n: items.length };

  const stats = { atlas: 0, nette: 0, matched: { atlas: 0, nette: 0 }, nette_place: 0, conflicts: 0 };
  function merge(rec: Toilet, src: "atlas" | "nette", radius = MATCH_M) {
    const hit = items.filter((i) => !i.sources.some((s) => s.startsWith(src + ":"))).map((i): [number, Toilet] => [metres(i, rec), i])
      .filter(([d]) => d <= radius).sort((a, b) => a[0] - b[0])[0];
    if (!hit) { items.push(rec); return false; }
    const [d, it] = hit;
    stats.matched[src]++;
    for (const f of FIELDS) {
      if (it[f] == null) it[f] = rec[f];
      else if (rec[f] != null && f.includes("wheelchair") && rec[f] !== it[f]) { it.notes.push(`${src} says ${f}=${rec[f]}`); stats.conflicts++; }
    }
    it.sources.push(...rec.sources.map((s) => `${s} (${d.toFixed(0)} m)`));
    it.notes.push(...rec.notes);
    return true;
  }

  // --- ATLAS / SBB
  const sp = new Map(readCsv<ServicePointRow>(await atlasCsv("service-point.csv")).map((r) => [r.sloid, r]));
  const today = new Date().toISOString().slice(0, 10);
  const ATLAS_WC: Record<string, string> = { YES: "yes", NO: "no", PARTIALLY: "limited" }; // NOT_APPLICABLE -> null
  for (const r of readCsv<AtlasToiletRow>(await atlasCsv("actual-date-toilet.csv"))) {
    const p = sp.get(r.parentSloidServicePoint);
    if (!p || r.validTo < today || r.validFrom > today) continue;
    const pos = { lat: +p.wgs84North, lon: +p.wgs84East };
    if (!inBox(pos, BERN)) continue;
    stats.atlas++;
    const rec = {
      id: `atlas/${r.sloid}`, ...pos, ...blank(), name: `${p.designationOfficial} – ${r.designation}`,
      toilets_wheelchair: ATLAS_WC[r.wheelchairToilet] ?? null,
      operator: p.businessOrganisationDescriptionDe || null, // editionDate is a bulk-edit date, not a survey: no check_date
      sources: [`atlas:${r.sloid}`], notes: [r.additionalInformation].filter(Boolean),
    };
    if (!merge(rec, "atlas", ATLAS_MATCH_M)) rec.notes.unshift("position is the station centre (ATLAS has no toilet coordinates)");
  }

  // --- Stadt Bern "Nette Toilette"
  const wanted = new Set(NETTE.map(([, street, nr]) => `${norm(street)}|${nr}`));
  const reg = new Map((await readRegister((a) => a.zip.endsWith(" Bern") && wanted.has(`${norm(a.street)}|${a.nr}`))).addresses.map((a) => [`${norm(a.street)}|${a.nr}`, a]));
  const places = readJson<{ items: PlaceItem[] }>("data/places.json").items;
  NETTE.forEach(([name, street, nr], k) => {
    const a = reg.get(`${norm(street)}|${nr}`);
    assert.ok(a, `Nette Toilette address not in register: ${street} ${nr}`);
    const [lon, lat] = lv95ToWgs(a.e, a.n), pos = { lat, lon };
    const rec = {
      id: `nette/${k + 1}`, ...pos, ...blank(), name, address: `${a.street} ${a.nr}, ${a.zip}`, access: "yes", fee: "no", operator: name,
      sources: [`nette:${k + 1}`], notes: [NETTE_NOTE],
    };
    const place = places.filter((p) => metres(p, pos) <= MATCH_M && sharesName(p.name, name)).sort((p, q) => metres(p, pos) - metres(q, pos))[0];
    if (place) {
      Object.assign(rec, { wheelchair: place.wheelchair, toilets_wheelchair: place.toilets_wheelchair, opening_hours: place.opening_hours });
      rec.sources.push(`osm-place:${place.id}`);
      stats.nette_place++;
    }
    stats.nette++;
    merge(rec, "nette");
  });

  // self-checks
  assert.equal(new Set(items.map((i) => i.id)).size, items.length, "duplicate ids");
  assert.ok(items.every((i) => inBox(i, BERN) && i.sources.length), "item outside bbox or without source");
  assert.equal(items.length, osm.length + stats.atlas + stats.nette - stats.matched.atlas - stats.matched.nette);
  assert.ok(osm.length > 100 && stats.atlas > 0 && stats.nette === NETTE.length);

  const cov = (f: (i: Toilet) => boolean) => items.filter(f).length;
  const after = { wheel: cov((i) => i.toilets_wheelchair != null), oh: cov((i) => i.opening_hours != null), n: items.length };
  const nul = (v: string | null) => (v === "unknown" ? null : v); // OSM "unknown" means no data
  fs.writeFileSync(OUT, JSON.stringify({
    generated: new Date().toISOString(),
    bbox: "46.9,7.34,46.99,7.5",
    sources: [
      { key: "osm", name: "OpenStreetMap amenity=toilets", url: "https://www.openstreetmap.org", licence: "ODbL 1.0", count: osm.length },
      { key: "atlas", name: "ATLAS toilets (BAV/SBB) via opentransportdata.swiss", url: "https://opentransportdata.swiss/de/dataset/toilet-v2", licence: "opentransportdata.swiss terms of use (free, attribution)", count: stats.atlas },
      { key: "nette", name: "Stadt Bern, Nette Toilette flyer (2018)", url: NETTE_URL, licence: "public city information (facts)", count: stats.nette },
    ],
    // access kept so customers-only/private toilets are not shown as public
    items: items.map((i): BernRecord => ({
      id: i.id, lat: +i.lat.toFixed(6), lon: +i.lon.toFixed(6), name: nul(i.name), address: nul(i.address), access: nul(i.access), sources: i.sources,
      wheelchair: nul(i.wheelchair), toilets_wheelchair: nul(i.toilets_wheelchair), eurokey: nul(i.eurokey), changing_table: nul(i.changing_table),
      fee: nul(i.fee), opening_hours: nul(i.opening_hours), unisex: nul(i.unisex), operator: nul(i.operator), level: nul(i.level),
      check_date: nul(i.check_date), notes: i.notes.length ? i.notes.join("; ") : null,
    })),
  }));
  console.log(`sources: osm ${osm.length}, atlas ${stats.atlas} (matched ${stats.matched.atlas}), nette ${stats.nette} (matched ${stats.matched.nette}, restaurant found in places.json ${stats.nette_place})`);
  console.log(`merged items: ${items.length}, wheelchair conflicts noted: ${stats.conflicts}, eurokey=yes: ${cov((i) => i.eurokey === "yes")}`);
  console.log(`toilets_wheelchair known: OSM only ${pc(before.wheel, before.n)} -> merged ${pc(after.wheel, after.n)}`);
  console.log(`opening_hours known:      OSM only ${pc(before.oh, before.n)} -> merged ${pc(after.oh, after.n)}; wrote ${OUT}`);
}

function chWide() {
  const CITY_M = 30, ATLAS_M = 100, ATLAS_BONUS_M = 50; // a station-looking OSM toilet beats a closer anonymous one by up to 50 m
  const CH = { S: 45.8, W: 5.9, N: 47.9, E: 10.6 };
  /** "mixed" = the site has a free and a paying toilet, by cabin or by time of day. */
  type Paid = "free" | "paid" | "mixed";
  /** What is known about a toilet: the fields that are merged across the sources (FIELDS). */
  interface ToiletFields {
    name: string | null;
    address: string | null; // street and number
    postcode: string | null;
    city: string | null;
    address_source: string | null; // "derived:gwr" where the address is the register's nearest one (tools/enrich-addresses.mts --ch)
    address_distance_m: number | null;
    canton: string | null; // "BE", "ZH"; the build fails when one is missing
    access: string | null;
    paid: Paid | null;
    price: string | null; // "CHF 1.00"
    wheelchair: string | null;
    toilets_wheelchair: string | null;
    eurokey: string | null;
    changing_table: string | null;
    unisex: string | null;
    opening_hours: string | null;
    operator: string | null;
    level: string | null;
    check_date: string | null;
  }
  type Field = keyof ToiletFields;
  /** A toilet while its sources are merged: the notes still one by one. */
  interface Toilet extends ToiletFields, LatLon {
    id: string; // the OpenStreetMap id ("node/123"), or the source's own: "zh.zueriwc/wc041", "atlas.toilet/ch:1:sloid:…", "nette/1"
    sources: string[]; // "osm:node/123", "zh.zueriwc/wc041 (8 m)", "nette/3 (12 m)", "osm-place:node/456 (2 m)"
    notes: string[];
  }
  /** A toilet of official-ch.json: of a city's list, or of the station list (ATLAS), which knows the station but not where in it. */
  interface OfficialToilet extends Toilet { atlas: boolean; station: string | null }
  /** A Nette Toilette of Bern, with the OpenStreetMap toilet Bern's file merged it into, if any. */
  interface NetteToilet extends Toilet { osmId: string | null }
  type FieldValues = Record<Field, string | number | null>;
  /** A record of data/ch/toilets-ch.json. */
  interface ToiletRecord extends Omit<Toilet, "notes" | "address_source" | "address_distance_m"> {
    notes: string | null;
    address_source?: string; // the next two: only where the address is the register's
    address_distance_m?: number | null;
  }
  /** A toilet of data/ch/osm-amenities.json.gz, as far as it is read here. */
  type OsmToilet = LatLon & Record<"id" | "name" | "address" | "postcode" | "city" | "canton" | "access" | "wheelchair" | "toilets_wheelchair"
    | "changing_table" | "unisex" | "opening_hours" | "operator" | "level" | "check_date" | "fee" | "charge" | "fee_conditional", string | null>
    & { paid: "free" | "paid" | null; address_source?: string; address_distance_m?: number };
  /** A place of data/ch/osm-amenities.json.gz's toilets_on_site: fee/access/toilets_wheelchair are its toilets:* tags. */
  type SiteToilet = OsmToilet & { host: string | null; toilets_tagged: boolean };
  /** A record of data/ch/official-ch.json, as far as it is read here. */
  type OfficialItem = LatLon & Record<"id" | "source" | "category" | "name" | "address" | "postcode" | "city" | "canton" | "opening_hours" | "fee" | "wheelchair", string | null>
    & { props?: { ART_resolved?: string; typ?: string; eurokey?: boolean; EUROKEY_resolved?: string; operator?: string; additionalInformation?: string } };
  interface OfficialFile { sources: { key: string; licence?: string }[]; items: OfficialItem[] }
  /** A record of data/toilets.json (Bern), with the CH fields it lacks reading as undefined. */
  type BernToilet = LatLon & Partial<Record<Field, string | null>> & { id: string; sources: string[] };

  for (const f of ["data/ch/osm-amenities.json.gz", "data/ch/official-ch.json", BERN_FILE])
    assert.ok(fs.existsSync(f), `missing ${f}: run tools/build-amenities.mts --ch, tools/build-official.mts --ch, tools/build-toilets.mts first`);
  const nn = <T,>(v: T) => (v == null || v === "" || v === "unknown" ? null : v);
  const sharesName = sharing(tokens(new Set(["restaurant", "ristorante", "hotel", "toilette", "toiletten", "toilettes", "bahnhof", "station", "public", "publique", "publics", "öffentliche"])));

  // --- fee text -> paid. The regexes of tools/build-official.mts feeOf(), but there "free" also covers sites where one WC is
  // free and another costs; here that is "mixed". `\d.-` added so "Nachts 1.-" counts as paid.
  const FREE = /gebührenfrei|kostenlos|gratis|gratuit|gratuito|unentgeltlich|\bfree\b/i;
  const NOT_FREE = /(?:eurokey|pissoir)\s*(?:gratis|kostenlos)|(?:gratis|kostenlos)\s*mit\s*eurokey/gi;
  const PAID = /kostenpflichtig|payant|a pagamento|gebühr(?!enfrei)|münz|kreditkart|franken|\b(?:fr|chf|sfr)\.?\s*\d|\d\s*(?:chf|fr\.|rp\.?)(?!\w)|\d\.[-–]/i;
  function paidOf(t: string | null | undefined) {
    if (!t) return null;
    const free = FREE.test(t.replace(NOT_FREE, "")), paid = PAID.test(t);
    return free && paid ? "mixed" : free ? "free" : paid ? "paid" : null;
  }
  // fee/charge text -> "CHF 1.00" (CHF amount preferred over EUR; Rp. = cents; a bare number is CHF)
  const num = (s: string) => +s.replace(",", ".");
  function priceOf(t: string | null | undefined) {
    if (!t) return null;
    let m = t.match(/(?:CHF|SFr\.?|Fr\.?)\s*(\d+(?:[.,]\d+)?)/i) ?? t.match(/(\d+(?:[.,]\d+)?)\s*(?:CHF|Fr\.|Franken|\.[-–])/i) ?? t.match(/^\s*(\d+(?:[.,]\d+)?)\s*$/);
    if (m) return `CHF ${num(m[1]).toFixed(2)}`;
    if ((m = t.match(/(\d+)\s*Rp\.?/i))) return `CHF ${(num(m[1]) / 100).toFixed(2)}`;
    if ((m = t.match(/(\d+(?:[.,]\d+)?)\s*(?:EUR|€|Euro)|(?:EUR|€)\s*(\d+(?:[.,]\d+)?)/i))) return `EUR ${num(m[1] ?? m[2]).toFixed(2)}`;
    return null;
  }
  for (const [t, p] of [["Gebührenfrei", "free"], ["kostenlos", "free"], ["kostenpflichtig", "paid"], ["Behinderten-WC Fr. 1.-- oder Eurokey, Multifunktions-WC gratis", "mixed"],
    ["Rollstuhlgängiges-WC: CHF 1.-- / 1 Euro (Kreditkartenzahlung möglich) oder kostenlos mit Eurokey. Multifunktions-WC: kostenlos.", "mixed"],
    ["Gebührenfrei. Behinderten-WC mit Eurokey oder Fr. 1.--.", "mixed"], ["06:00-22:00 Gratis. Nachts 1.- oder Eurokey", "mixed"],
    ["Gratuit de 8h à 20h, payant de 20h à 8h", "mixed"], ["Gebührenfrei, Behinderten-WC nur mit Eurokey", "free"], ["Fr. 1.-, Eurokey Gratis", "paid"],
    ["Fr. 1.-, mit Eurokey gratis", "paid"], ["Gebühr Fr. 1.--. Pissoir gratis.", "paid"], ["Geöffnet 24h. Behinderten-WC ohne Eurokey von 06.00-22.00 Uhr.", null],
  ] as [string, string | null][]) assert.equal(paidOf(t), p, t);
  for (const [t, p] of [["Fr. 1.--", "CHF 1.00"], ["1 Franken", "CHF 1.00"], ["Nachts 1.- oder Eurokey", "CHF 1.00"], ["0,5 CHF", "CHF 0.50"],
    ["1EUR / 1CHF", "CHF 1.00"], ["1.50 CHf", "CHF 1.50"], ["0.5", "CHF 0.50"], ["1 EUR", "EUR 1.00"], ["50 Rp.", "CHF 0.50"],
    ["Fr. 1/Eurokey", "CHF 1.00"], ["Gebührenfrei", null], ["06:00-22:00 Gratis", null]] as [string, string | null][]) assert.equal(priceOf(t), p, t);
  assert.ok(sharesName("Bahnhof Wattwil", "WC Bahnhof Wattwil") && !sharesName("Bahnhof Baar", "Bahnhof Zug"));

  const ADDR: Field[] = ["address", "postcode", "city", "address_source", "address_distance_m"]; // merged as one unit
  const FIELDS: Field[] = ["name", ...ADDR, "canton", "access", "paid", "price", "wheelchair", "toilets_wheelchair", "eurokey",
    "changing_table", "unisex", "opening_hours", "operator", "level", "check_date", "address_source", "address_distance_m"];
  const OFFICIAL_WINS = new Set(["paid", "price", "wheelchair", "toilets_wheelchair", "eurokey"]); // city data only, ATLAS just fills
  const NOTE_CONFLICT = new Set(["paid", "wheelchair", "toilets_wheelchair"]);
  const blank = () => Object.fromEntries(FIELDS.map((f) => [f, null])) as Record<Field, null>;

  // --- OSM (Bern's merged file knows OSM centralkey=eurokey, which the slim CH file dropped)
  const bern = readJson<{ items: BernToilet[] }>(BERN_FILE).items;
  const bernEurokey = new Set(bern.filter((i) => i.eurokey === "yes").map((i) => i.id));
  const osmCats = readJson<{ categories: { toilets: OsmToilet[]; toilets_on_site?: SiteToilet[] } }>("data/ch/osm-amenities.json.gz").categories;
  const osm = osmCats.toilets, sites = osmCats.toilets_on_site;
  assert.ok(sites?.length, "data/ch/osm-amenities.json.gz has no toilets_on_site: run tools/build-amenities.mts --ch");
  const items: Toilet[] = osm.map((t) => {
    const paid = t.fee === "donation" ? "free" : nn(t.paid);
    return {
      id: t.id!, lat: t.lat, lon: t.lon, ...blank(),
      ...Object.fromEntries(["name", "address", "postcode", "city", "canton", "access", "wheelchair", "changing_table", "unisex", "opening_hours",
        "operator", "level", "check_date", "address_source", "address_distance_m"].map((f) => [f, nn(t[f as keyof OsmToilet])])),
      paid, price: paid === "paid" ? priceOf(t.charge) : null,
      toilets_wheelchair: nn(t.toilets_wheelchair) ?? nn(t.wheelchair), // on a standalone toilet, wheelchair=* describes the toilet itself
      eurokey: bernEurokey.has(t.id!) || t.access === "centralkey" ? "yes" : null,
      sources: [`osm:${t.id}`],
      notes: [t.fee === "donation" && "OSM fee=donation", t.fee_conditional && `OSM fee:conditional=${t.fee_conditional}`,
        t.charge && !priceOf(t.charge) && `OSM charge=${t.charge}`, t.charge && /customers/i.test(t.charge) && `OSM charge=${t.charge}`].filter(Boolean) as string[],
    };
  });
  const osmById = new Map(items.map((i) => [i.id, i]));

  // --- official records -> toilet records
  const officialDoc = readJson<OfficialFile>("data/ch/official-ch.json");
  const official = officialDoc.items.filter((i) => i.category === "toilets");
  const TRIVIAL_FEE = /^(gebührenfrei|kostenlos|kostenpflichtig)\.?$/i;
  function fromOfficial(o: OfficialItem): OfficialToilet {
    const p = o.props ?? {}, atlas = o.source === "atlas.toilet";
    const nette = p.ART_resolved === "Nette Toilette" || /nette toilette/i.test(p.typ ?? "");
    const eurokey = p.eurokey === true || p.EUROKEY_resolved === "Ja" || /eurokey/i.test(o.fee ?? "") ? "yes" : null;
    const paid = paidOf(o.fee) ?? (nette ? "free" : null);
    return {
      id: o.id!, lat: o.lat, lon: o.lon, ...blank(),
      ...Object.fromEntries(ADDR.map((f) => [f, o[f as keyof OfficialItem] ?? null])), name: o.name, canton: o.canton,
      access: atlas ? null : "yes", // city registries list public WCs; Nette = open to everyone
      paid, price: paid === "paid" || paid === "mixed" ? priceOf(o.fee) : null,
      wheelchair: atlas ? null : o.wheelchair, toilets_wheelchair: o.wheelchair, eurokey,
      opening_hours: o.opening_hours, operator: atlas ? p.operator ?? null : null,
      sources: [o.id!], atlas, station: atlas ? o.name!.split(" – ")[0] : null,
      notes: [o.fee && !TRIVIAL_FEE.test(o.fee) && `fee (${o.source}): ${o.fee}`, nette && "Nette Toilette: free to use without buying anything, during the business's opening hours",
        atlas && p.additionalInformation].filter(Boolean) as string[],
    };
  }
  const offRecs = official.filter((o) => !/keine toiletten/i.test(o.name!)).map(fromOfficial);

  // --- Nette Toilette (Bern): every record of data/toilets.json that has a nette source
  const netteRecs = bern.filter((i) => i.sources.some((s) => s.startsWith("nette:"))).map((i): NetteToilet => {
    const id = `nette/${i.sources.find((s) => s.startsWith("nette:"))!.match(/nette:(\d+)/)![1]}`;
    return {
      ...blank(), ...Object.fromEntries(FIELDS.map((f) => [f, nn(i[f])])),
      id, osmId: i.id.startsWith("nette/") ? null : i.id, lat: i.lat, lon: i.lon, canton: "BE", paid: "free", price: null,
      // Bern writes "Street Nr, PLZ City"; split into the CH fields
      address: i.address?.replace(/, \d{4} .*$/, "") ?? null, postcode: i.address?.match(/, (\d{4}) /)?.[1] ?? null, city: i.address?.match(/, \d{4} (.*)$/)?.[1] ?? null,
      address_source: null, address_distance_m: null,
      sources: [id, ...i.sources.filter((s) => s.startsWith("osm-place:"))], notes: [NETTE_NOTE],
    };
  });

  const stats = { matched: {} as Record<string, number>, conflicts: 0 };
  function absorb(it: Toilet, rec: Toilet, d: number, src: string, officialWins: boolean) {
    stats.matched[src] = (stats.matched[src] ?? 0) + 1;
    // address: a stated one beats one derived from the register; OSM's beats the other source's
    const stated = (x: Toilet) => x.address != null && x.address_source == null;
    if (rec.address != null && (it.address == null || (!stated(it) && stated(rec)))) for (const f of ADDR) (it as FieldValues)[f] = rec[f];
    for (const f of FIELDS) {
      if (rec[f] == null || ADDR.includes(f)) continue;
      if (it[f] == null) { (it as FieldValues)[f] = rec[f]; continue; }
      if (rec[f] === it[f] || (f.includes("wheelchair") && [rec[f], it[f]].every((v) => v === "yes" || v === "designated"))) continue;
      if (NOTE_CONFLICT.has(f)) { it.notes.push(`${officialWins ? "OSM" : src} says ${f}=${officialWins ? it[f] : rec[f]}`); stats.conflicts++; }
      if (officialWins && OFFICIAL_WINS.has(f)) (it as FieldValues)[f] = rec[f];
    }
    if (officialWins && rec.paid != null) it.price = rec.price; // price belongs to the paid verdict that won
    it.sources.push(...rec.sources.map((s, k) => (k === 0 ? `${s} (${d.toFixed(0)} m)` : s)));
    it.notes.push(...rec.notes);
  }
  // One-to-one matching, best (lowest score) pair first. An OSM toilet takes at most one record per group.
  function matchAll<R extends Toilet>(recs: R[], radius: number, score: (r: R, o: Toilet, d: number) => number, src: string, officialWins: boolean) {
    const pairs: [score: number, d: number, r: R, o: Toilet][] = [];
    for (const r of recs) for (const o of osm) {
      const d = metres(r, o);
      if (d <= radius) pairs.push([score(r, osmById.get(o.id!)!, d), d, r, osmById.get(o.id!)!]);
    }
    pairs.sort((a, b) => a[0] - b[0]);
    const usedR = new Set(), usedO = new Set();
    for (const [, d, r, o] of pairs) {
      if (usedR.has(r) || usedO.has(o)) continue;
      usedR.add(r); usedO.add(o);
      absorb(o, r, d, src, officialWins);
    }
    return recs.filter((r) => !usedR.has(r));
  }

  const city = offRecs.filter((r) => !r.atlas), atlas = offRecs.filter((r) => r.atlas);
  const STATIONY = /bahnhof|\bbf\b|station|gare|stazione|sbb|cff|ffs|bls|rhb|sob|\bzb\b|mgb|bahn|perron|gleis|quai|binario|unterführung/i;
  const unCity = matchAll(city, CITY_M, (r, o, d) => d, "official", true);
  const unAtlas = matchAll(atlas, ATLAS_M, (r, o, d) => d - (STATIONY.test(`${o.name ?? ""} ${o.operator ?? ""}`) || sharesName(o.name, r.station) || o.level != null ? ATLAS_BONUS_M : 0), "atlas", false);
  for (const r of unAtlas) r.notes.unshift("position is the station centre (ATLAS has no toilet coordinates)");
  const netteById = netteRecs.filter((r) => r.osmId && osmById.has(r.osmId));
  for (const r of netteById) absorb(osmById.get(r.osmId!)!, r, metres(r, osmById.get(r.osmId!)!), "nette", true);
  const unNette = matchAll(netteRecs.filter((r) => !netteById.includes(r)), CITY_M, (r, o, d) => d, "nette", true);
  items.push(...unCity, ...unAtlas, ...unNette);

  // --- places with a WC but no toilet mapped on its own (OSM toilets=yes on a hut, restaurant, campsite), and staffed mountain
  // huts, which all have one for guests: added where no toilet (nor another such place) is within SITE_M. Who may use it: its
  // toilets:access, else the place's access, else customers; open to all only at a public place or an unstaffed bivouac.
  // An unknown place (no host, office=*, a hospital building) is a business: customers, never public (review of 2026-12-10).
  const SITE_M = 50;
  const PUBLIC_HOST = /^(tourism=(wilderness_hut|picnic_site|viewpoint|information)|amenity=(parking|townhall|library|community_centre|shelter|public_bath|marketplace|bbq)|leisure=(bathing_place|park|beach_resort|playground|nature_reserve)|highway=rest_area|aerialway=.*|railway=.*|building=(toilets|train_station|transportation))$/;
  const BIVOUAC = /bivouac|biwak|bivacc/i; // an unstaffed hut: only with toilets=yes, and open to all
  // OSM access → ours: undefined = not stated or not understood (the host decides), null = anyone
  const siteAccessTag = (v: string | null | undefined) => {
    const a = v?.trim().toLowerCase();
    if (!a || a === "unknown") return undefined;
    if (/^(yes|public)$/.test(a)) return null;
    if (/^(kunden?|clients?|guests)$/.test(a)) return "customers";
    if (a === "restricted") return "permit";
    if (a === "closed") return "no";
    return /^(customers|private|permit|permissive|no|key|centralkey|wheelchair|employees|military)$/.test(a) ? a : undefined;
  };
  const siteAccess = (s: SiteToilet) => {
    const a = siteAccessTag(s.access);
    if (a !== undefined) return a;
    return PUBLIC_HOST.test(s.host ?? "") || (/^tourism=(alpine_hut|wilderness_hut)$/.test(s.host ?? "") && BIVOUAC.test(s.name ?? "")) ? null : "customers";
  };
  for (const [host, name, access, want] of [["tourism=alpine_hut", "Monte Rosa Hütte", null, "customers"], ["tourism=alpine_hut", "Bivouac du Dolent", null, null],
    ["shop=mall", null, null, "customers"], ["amenity=parking", null, null, null], ["tourism=wilderness_hut", null, null, null], ["amenity=nightclub", null, null, "customers"],
    ["highway=rest_area", "Rastplatz Grauholz", null, null], [null, "UBS", null, "customers"], ["building=apartments", null, null, "customers"],
    ["tourism=camp_site", "Camping le Bivouac", null, "customers"], ["tourism=alpine_hut", "Alpinhütte Bäregg", "restricted", "permit"],
    ["amenity=restaurant", "Schafräti", "Kunde", "customers"], ["amenity=restaurant", null, "odd", "customers"], ["amenity=parking", null, "yes", null]] as const)
    assert.equal(siteAccess({ host, name, access } as SiteToilet), want, `${host} ${name} ${access}`);
  const siteStats = { tagged: 0, huts: 0 };
  for (const s of sites) {
    if (items.some((i) => metres(i, s) <= SITE_M)) continue;
    siteStats[s.toilets_tagged ? "tagged" : "huts"]++;
    items.push({
      id: s.id!, lat: s.lat, lon: s.lon, ...blank(),
      ...Object.fromEntries(["name", "address", "postcode", "city", "canton", "wheelchair", "changing_table", "opening_hours", "operator", "check_date",
        "address_source", "address_distance_m"].map((f) => [f, nn(s[f as keyof SiteToilet])])),
      access: siteAccess(s),
      paid: s.fee === "no" ? "free" : s.fee === "yes" ? "paid" : null, toilets_wheelchair: nn(s.toilets_wheelchair),
      sources: [`osm:${s.id}`],
      notes: [s.toilets_tagged ? "The toilet of this place, in or by the building." : "Staffed mountain hut: a toilet for guests is assumed, it is not mapped."],
    });
  }

  const out = items.map((i): ToiletRecord => ({
    id: i.id, lat: +i.lat.toFixed(6), lon: +i.lon.toFixed(6), name: i.name, address: i.address, postcode: i.postcode, city: i.city, canton: i.canton,
    sources: i.sources, access: i.access, paid: i.paid, price: i.price, wheelchair: i.wheelchair, toilets_wheelchair: i.toilets_wheelchair,
    eurokey: i.eurokey, changing_table: i.changing_table, unisex: i.unisex, opening_hours: i.opening_hours, operator: i.operator, level: i.level,
    check_date: i.check_date, notes: i.notes.length ? [...new Set(i.notes)].join("; ") : null,
    ...(i.address_source ? { address_source: i.address_source, address_distance_m: i.address_distance_m } : {}),
  }));

  // self-checks
  assert.equal(new Set(out.map((i) => i.id)).size, out.length, "duplicate ids");
  assert.ok(out.every((i) => inBox(i, CH) && i.sources.length), "item outside CH or without source");
  assert.ok(out.every((i) => [null, "free", "paid", "mixed"].includes(i.paid)), "bad paid value");
  assert.ok(out.every((i) => i.price == null || (/^(CHF|EUR) \d+\.\d\d$/.test(i.price) && i.paid !== "free")), "bad price");
  assert.ok(out.every((i) => i.canton && /^[A-Z]{2}$/.test(i.canton)), "missing canton");
  const nMatched = Object.values(stats.matched).reduce((a, b) => a + b, 0);
  assert.equal(out.length, osm.length + offRecs.length + netteRecs.length - nMatched + siteStats.tagged + siteStats.huts, "item count");
  assert.ok(siteStats.tagged > 500 && siteStats.huts > 300, "too few places with a WC added");
  assert.ok(osm.length > 5000 && city.length > 400 && atlas.length > 500 && netteRecs.length === 12);
  assert.ok(out.filter((i) => i.paid === "mixed").length > 30, "Zürich mixed sites not detected");
  const enc = JSON.stringify({
    generated: new Date().toISOString(),
    sources: [
      { key: "osm", name: "OpenStreetMap amenity=toilets (data/ch/osm-amenities.json.gz)", url: "https://www.openstreetmap.org", licence: "ODbL 1.0", count: osm.length },
      ...[...new Set(offRecs.map((r) => r.id.split("/")[0]))].map((k) => ({ key: k, name: `${k} via data/ch/official-ch.json (see docs/places-data.md)`,
        licence: officialDoc.sources.find((s) => s.key === k)?.licence ?? null, count: offRecs.filter((r) => r.id.startsWith(k + "/")).length })),
      { key: "nette", name: "Stadt Bern, Nette Toilette flyer (2018), via data/toilets.json", licence: "public city information (facts)", count: netteRecs.length },
      { key: "osm.site", name: "OpenStreetMap toilets=yes on a place, and staffed mountain huts (tourism=alpine_hut)", url: "https://www.openstreetmap.org", licence: "ODbL 1.0", count: siteStats.tagged + siteStats.huts },
    ],
    items: out,
  });
  assert.ok(enc.length < 40e6, "file too large");
  fs.writeFileSync(OUT, enc);

  const paidRow = (a: ToiletRecord[]) => ["free", "paid", "mixed", null].map((p) => a.filter((i) => i.paid === p).length).join(" / ");
  console.log(`inputs: osm ${osm.length}, city WC ${city.length}, atlas ${atlas.length} (dropped "Keine Toiletten": ${official.length - offRecs.length}), nette ${netteRecs.length}`);
  console.log(`matched: city->OSM ${stats.matched.official ?? 0}, atlas->OSM ${stats.matched.atlas ?? 0}, nette->OSM ${stats.matched.nette ?? 0}; conflicts noted ${stats.conflicts}`);
  console.log(`places with a WC: ${sites.length}, added ${siteStats.tagged} tagged toilets=yes + ${siteStats.huts} mountain huts (the rest have a toilet within ${SITE_M} m)`);
  console.log(`merged items: ${out.length}; paid free/paid/mixed/unknown: ${paidRow(out)}; price known ${out.filter((i) => i.price).length}`);
  console.log(`toilets_wheelchair known ${pc(out.filter((i) => i.toilets_wheelchair).length, out.length)}, eurokey=yes ${out.filter((i) => i.eurokey).length}`);
  for (const k of ["osm", ...new Set(offRecs.map((r) => r.id.split("/")[0])), "nette"]) {
    const a = out.filter((i) => i.sources.some((s) => s.startsWith(k === "osm" ? "osm:" : k + "/")));
    console.log(`  ${k.padEnd(18)} ${String(a.length).padStart(5)}: ${paidRow(a)} | wheelchair known ${pc(a.filter((i) => i.toilets_wheelchair).length, a.length)}`);
  }
  console.log(`wrote ${OUT} (${(enc.length / 1e6).toFixed(2)} MB)`);
}
