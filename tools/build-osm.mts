// Unified OpenStreetMap data builder & comparison CLI (docs/places-data.md, docs/external-services.md).
// Usage: node tools/build-osm.mts <amenities|places|enrich|compare> [options]
import fs from "node:fs";
import assert from "node:assert/strict";
import {
  AMENITY_SAME, BERN, BERN_BBOX, CANTONS, CH, CH_BASIC, CULTURE_AMENITY, FOOD_AMENITY, FOOD_SHOP,
  HEALTH_AMENITY, LEISURE, ORDER, SERVICE_AMENITY, UNNAMED_OK, amenityDeduper, amenityStatements,
  categorizeAmenity, categorizePlace, groupBy, inBox, metres, opt, osmAddress, osmQueries, prefixed,
  r6, readJson, readRegister, rx, spatialGrid, toLV95, writeJson,
  type LatLon, type Located, type OsmTags, type PlaceGroup,
} from "./lib.mts";

type R = Record<string, any>;
const [cmd, ...argv] = process.argv.slice(2);
function countBy(list: { category: string }[]) {
  const o: Record<string, number> = {};
  for (const i of list) o[i.category] = (o[i.category] ?? 0) + 1;
  return o;
}
const pickTags = (t: OsmTags, keys: string) => Object.fromEntries(keys.split(" ").map((k) => [k, t[k] ?? null]));

if (cmd === "amenities") await buildAmenities(argv);
else if (cmd === "places") await buildPlaces(argv);
else if (cmd === "enrich") await enrichAddresses(argv);
else if (cmd === "compare" || cmd === "official-vs-osm") await compareOfficialVsOsm(argv);
else {
  console.error("Usage: node tools/build-osm.mts <amenities|places|enrich|compare> [options]");
  process.exit(1);
}

async function buildAmenities(args: string[]) {
  const ch = args.includes("--ch"), OUT = args.find((a) => a !== "--ch") ?? (ch ? "data/ch/osm-amenities.json.gz" : "data/amenities.json");
  const paid = (t: OsmTags): "free" | "paid" | null => {
    const fee = t.fee?.trim().toLowerCase(), n = t.charge?.match(/\d+(?:[.,]\d+)?/)?.[0];
    return fee === "no" || fee === "0" ? "free" : fee === "yes" ? "paid" : n == null ? null : Number(n.replace(",", ".")) > 0 ? "paid" : "free";
  };
  const paidTests: [OsmTags, string | null][] = [
    [{ fee: "no", charge: "1 CHF" }, "free"], [{ charge: "0.50 CHF" }, "paid"],
    [{ charge: "CHF 0" }, "free"], [{ fee: "donation" }, null],
  ];
  for (const [t, want] of paidTests) assert.equal(paid(t), want);

  const byId = new Map<string, Located>(), cantons = ch ? CANTONS : [null];
  const answers = await osmQueries(cantons.map((canton) => ({ id: canton ?? "Bern", statements: amenityStatements(ch), canton })));
  for (const canton of cantons) {
    const els = answers.get(canton ?? "Bern")!;
    for (const el of els) if (!byId.has(`${el.type}/${el.id}`)) byId.set(`${el.type}/${el.id}`, { ...el, canton: canton ?? "" });
    if (canton) console.error(`${canton}: ${els.length} elements`);
  }

  const keep = amenityDeduper(), HOSTS = "amenity tourism man_made natural leisure highway".split(" ");
  const SITE_KEYS = "tourism amenity shop leisure highway aerialway railway office healthcare club craft building".split(" ");
  const WATER_HOST = new RegExp(
    "^(amenity=(shelter|watering_place|water_point)|tourism=(camp_site|caravan_site|picnic_site)"
      + "|man_made=water_well|natural=spring|highway=rest_area)$",
  );
  const SHOWER_HOST = new RegExp(
    "^(amenity=(toilets|public_bath)|tourism=(alpine_hut|wilderness_hut|camp_site|caravan_site)"
      + "|leisure=(marina|sports_centre|bathing_place|beach_resort|swimming_area))$",
  );
  const PART_OF: Record<string, string> = {
    "amenity=toilets": "toilet", "amenity=shelter": "shelter", "amenity=watering_place": "watering trough",
    "amenity=water_point": "water point", "amenity=public_bath": "public bath", "tourism=alpine_hut": "mountain hut",
    "tourism=wilderness_hut": "unstaffed hut", "tourism=camp_site": "campsite", "tourism=caravan_site": "caravan site",
    "tourism=picnic_site": "picnic site", "man_made=water_well": "well", "natural=spring": "spring",
    "highway=rest_area": "rest area", "leisure=marina": "marina", "leisure=sports_centre": "sports centre",
    "leisure=bathing_place": "bathing place", "leisure=beach_resort": "lido", "leisure=swimming_area": "bathing place",
  };
  const CH_KEYS = "name opening_hours fee access wheelchair changing_table unisex operator level indoor drinking_water check_date";
  const BERN_KEYS = "name opening_hours fee wheelchair level access operator description "
    + "changing_table unisex male female drinking_water covered backrest capacity indoor check_date";
  function chRec(id: string, lat: number, lon: number, canton: string, t: OsmTags, extra: R = {}) {
    const a = osmAddress(t);
    return {
      id, lat: r6(lat), lon: r6(lon), canton, address: a.line1 || null, postcode: a.postcode ?? null, city: a.city ?? null,
      ...pickTags(t, CH_KEYS), toilets_wheelchair: t["toilets:wheelchair"] ?? null,
      phone: t.phone ?? t["contact:phone"] ?? null, website: t.website ?? t["contact:website"] ?? null, ...extra,
    };
  }

  const secondary: [string, Located, string][] = [], items: R[] = [], byCat: Record<string, R[]> = {};
  const SKIP_SITE = /^(brothel|stripclub|swingerclub|school|kindergarten|childcare|prison|place_of_worship)$/;
  for (const el of [...byId.values()].sort((a, b) => ORDER[a.type] - ORDER[b.type])) {
    const t = el.tags ?? {}, category = categorizeAmenity(t, ch ? CH_BASIC : undefined), lat = el.lat ?? el.center?.lat, lon = el.lon ?? el.center?.lon;
    const siteHost = SITE_KEYS.map((k) => t[k] && `${k}=${t[k]}`).find(Boolean) ?? null;
    const toiletTags = t.toilets !== "no" && (!t.shop || /^(mall|department_store)$/.test(t.shop))
      && (/^(yes|designated|limited)$/.test(t["toilets:wheelchair"] ?? "") || !/^(no|private)?$/.test(t["toilets:access"] ?? ""));
    const isHut = t.tourism === "alpine_hut" && t.toilets !== "no" && !t.shelter_type && !/bivouac|biwak|bivacc/i.test(t.name ?? "");
    const disused = siteHost == null && Object.keys(t).some((k) => /^(disused|abandoned|was):/.test(k));
    if (
      ch && lat != null && lon != null && inBox({ lat, lon }, CH) && t.type !== "route" && t.amenity !== "toilets"
      && !SKIP_SITE.test(t.amenity ?? "") && t.leisure !== "swimming_pool" && t.building !== "school"
      && !disused && (t.toilets === "yes" || toiletTags || isHut)
    ) {
      (byCat.toilets_on_site ??= []).push(chRec(`${el.type}/${el.id}`, lat, lon, el.canton, t, {
        fee: t["toilets:fee"] ?? null, access: t["toilets:access"] ?? (t.access !== "yes" ? t.access ?? null : null),
        unisex: null, level: null, indoor: null, host: siteHost, toilets_tagged: t.toilets === "yes" || toiletTags,
      }));
    }
    if (ch && lat != null && lon != null && inBox({ lat, lon }, CH) && !/^(no|private|employees|military|closed)$/.test(t.access ?? "")) {
      const host = HOSTS.map((k) => t[k] && `${k}=${t[k]}`).find(Boolean) ?? "";
      if (category !== "drinking_water" && t.drinking_water === "yes" && WATER_HOST.test(host)) secondary.push(["drinking_water", el, host]);
      if (category !== "shower" && t.shower === "yes" && SHOWER_HOST.test(host)) secondary.push(["shower", el, host]);
    }
    if (!category || lat == null || lon == null || !keep(category, t.name, { lat, lon })) continue;
    const id = `${el.type}/${el.id}`;
    if (!ch) {
      items.push({
        id, lat, lon, category, address: osmAddress(t).address || null,
        website: t.website ?? t["contact:website"] ?? null, phone: t.phone ?? t["contact:phone"] ?? null,
        toilets_wheelchair: t["toilets:wheelchair"] ?? null, toilets_disposal: t["toilets:disposal"] ?? null,
        ...pickTags(t, BERN_KEYS),
        tags: Object.fromEntries(Object.entries(t).filter(([k]) => !/^(source|note|fixme|created_by)/i.test(k))),
      });
    } else {
      const wash = category === "toilets" || category === "shower"
        ? { charge: t.charge ?? null, fee_conditional: t["fee:conditional"] ?? null, payment_coins: t["payment:coins"] ?? null, paid: paid(t) }
        : {};
      (byCat[category] ??= []).push(chRec(id, lat, lon, el.canton, t, wash));
    }
  }

  const added: Record<string, number> = {};
  for (const [category, el, host] of ch ? secondary : []) {
    const t = el.tags ?? {}, p = { lat: el.lat ?? el.center!.lat, lon: el.lon ?? el.center!.lon }, list = (byCat[category] ??= []);
    if (list.some((i) => Math.abs(i.lat - p.lat) < 0.001 && metres(i as LatLon, p) <= 50)) continue;
    const shower = category === "shower";
    const guests = shower ? !/^(amenity=toilets|leisure=(bathing_place|swimming_area))$/.test(host) : /^tourism=(camp_site|caravan_site)$/.test(host);
    const showerPaid = t["shower:fee"] === "no" ? "free" : t["shower:fee"] === "yes" ? "paid" : null;
    list.push(chRec(`${el.type}/${el.id}#${category}`, p.lat, p.lon, el.canton, t, {
      fee: shower ? t["shower:fee"] ?? null : null, access: t.access && t.access !== "yes" ? t.access : guests ? "customers" : null,
      wheelchair: null, toilets_wheelchair: null, changing_table: null, unisex: null, level: null, indoor: null,
      drinking_water: shower ? null : "yes",
      ...(shower ? { charge: null, fee_conditional: null, payment_coins: null, paid: showerPaid } : {}),
      host, description: `${shower ? "Showers" : "Drinking water"} of this ${PART_OF[host]}.`,
    }));
    added[category] = (added[category] ?? 0) + 1;
  }

  const all = ch ? Object.entries(byCat).flatMap(([c, l]) => (c === "toilets_on_site" ? [] : l)) : items;
  const generated = new Date().toISOString();
  assert.equal(new Set(all.map((i) => i.id)).size, all.length, "duplicate ids");
  if (ch) assert.equal(new Set(byCat.toilets_on_site?.map((i) => i.id)).size, byCat.toilets_on_site?.length, "duplicate toilets_on_site ids");
  for (const i of all) assert(inBox(i as LatLon, ch ? CH : BERN), `${i.id} outside box`);
  if (!ch) {
    assert(items.length > 955, `only ${items.length} items`);
    writeJson(OUT, { generated, source: "OpenStreetMap contributors (ODbL), Geofabrik extract", items });
    console.log(items.length, "items", countBy(items as { category: string }[]));
  } else {
    for (const c of ["toilets", "drinking_water", "pharmacy"]) assert(byCat[c]?.length > 0, `no ${c}`);
    const bern = byCat.toilets.filter((i) => inBox(i as LatLon, BERN)).length;
    assert(added.drinking_water > 300 && added.shower > 150 && byCat.toilets_on_site?.length > 2500 && bern > 100);
    const categories = Object.fromEntries(Object.entries(byCat).sort(([a], [b]) => (a < b ? -1 : 1)));
    const counts = Object.fromEntries(Object.entries(categories).map(([c, l]) => [c, l.length]));
    const bytes = writeJson(OUT, { generated, source: "OpenStreetMap contributors, Geofabrik extract", licence: "ODbL", counts, categories });
    console.log(counts, "secondary:", added, `total ${all.length} (${(bytes / 1e6).toFixed(1)} MB), Bern toilets ${bern}`);
  }
}

async function buildPlaces(rawArgs: string[]) {
  const args = [...rawArgs], cacheAt = args.indexOf("--cache"), CACHE = cacheAt >= 0 ? args.splice(cacheAt, 2)[1] : null;
  const ch = args.includes("--ch"), OUT = args.find((a) => a !== "--ch") ?? (ch ? "data/ch/osm-places.json.gz" : "data/places.json");
  const EXTRA = [...AMENITY_SAME.filter((a) => !CH_BASIC.has(a) && a !== "bench"), "charging_station", "changing_table"];
  const QUERIES: Record<string, string[]> = {
    food: [`nwr[amenity~${rx(FOOD_AMENITY)}][name]`, `nwr[shop~${rx(FOOD_SHOP)}][name]`],
    shops: ["nwr[shop][name]", "nwr[amenity=marketplace][name]"],
    culture: ["nwr[tourism][name]", "nwr[historic][name]", `nwr[amenity~${rx(CULTURE_AMENITY)}][name]`],
    leisure_health: [
      `nwr[leisure~${rx(LEISURE)}][name]`, `nwr[amenity~${rx(HEALTH_AMENITY)}][name]`,
      "nwr[amenity=place_of_worship][name]", "nwr[healthcare][name]",
    ],
    services: [
      `nwr[amenity~${rx(SERVICE_AMENITY)}][name]`, 'nwr[amenity~"^(fuel|charging_station)$"]',
      'nwr[amenity=parking][~"^(name|capacity)$"~"."]', 'nwr[amenity~"^(recycling|coworking_space|embassy)$"][name]',
      "nwr[office][name]", "nwr[craft][name]",
    ],
    ...(ch ? {
      amenities: [`nwr[amenity~${rx(EXTRA)}]`, 'nwr[amenity=vending_machine][vending~"public_transport_tickets"]', "nwr[office=diplomatic]"],
      benches: ["nwr[amenity=bench]"],
    } : {}),
  };

  const jobs = (ch ? CANTONS : [null]).flatMap((canton) => Object.keys(QUERIES).map((key) => ({ canton, key, id: `${canton ?? "bern"}-${key}` })));
  const started = Date.now(), found = await osmQueries(jobs.map(({ id, canton, key }) => ({ id, canton, statements: QUERIES[key] })), CACHE);
  const byId = new Map<string, Located>();
  for (const { canton, id } of jobs) {
    const els = found.get(id)!;
    console.error(`${id}: ${els.length}`);
    for (const el of els) if (!byId.has(`${el.type}/${el.id}`)) byId.set(`${el.type}/${el.id}`, { ...el, canton: canton ?? "" });
  }
  console.error(`${jobs.length} queries in ${((Date.now() - started) / 60000).toFixed(1)} min`);

  const slim = <T extends object>(o: T): T => Object.fromEntries(Object.entries(o).filter(([, v]) => v != null && v !== "")) as T;
  const box = ch ? CH : BERN, keepAmenity = amenityDeduper();
  const places: (R & { id: string; lat: number; lon: number; group: PlaceGroup; category: string; name?: string | null; tagCount: number })[] = [];
  const amenities: (R & { id: string; lat: number; lon: number; category: string })[] = [];
  const PLACE_TAGS = "name brand operator opening_hours wheelchair cuisine outdoor_seating "
    + "takeaway delivery level internet_access wikidata description check_date";
  const EXTRA_TAGS = "name opening_hours fee access wheelchair operator level description changing_table covered backrest capacity check_date";
  let outside = 0;

  for (const [id, el] of [...byId].sort((a, b) => ORDER[a[1].type] - ORDER[b[1].type])) {
    const t = el.tags ?? {}, lat = el.lat ?? el.center?.lat, lon = el.lon ?? el.center?.lon;
    if (lat == null || lon == null) continue;
    if (!inBox({ lat, lon }, box)) {
      outside++;
      continue;
    }
    const a = osmAddress(t), phone = t.phone ?? t["contact:phone"], website = t.website ?? t["contact:website"], pc = categorizePlace(t);
    if (pc && (t.name || UNNAMED_OK.has(pc[1]))) {
      const p: R = {
        id, lat: ch ? r6(lat) : lat, lon: ch ? r6(lon) : lon, group: pc[0], category: pc[1], ...(ch ? { canton: el.canton } : {}),
        address: a.address || null, street: a.street ?? null, housenumber: a.housenumber ?? null, postcode: a.postcode ?? null, city: a.city ?? null,
        phone: phone ?? t["contact:mobile"] ?? null, email: t.email ?? t["contact:email"] ?? null, website: website ?? t.url ?? null,
        wheelchair_description: t["wheelchair:description"] ?? null, toilets_wheelchair: t["toilets:wheelchair"] ?? null,
        diet: prefixed(t, "diet:"), payment: prefixed(t, "payment:"), ...pickTags(t, PLACE_TAGS),
        ...(ch ? {} : { tags: Object.fromEntries(Object.entries(t).filter(([k]) => !/^(source|note$|fixme$|FIXME$|created_by$)/.test(k))) }),
      };
      places.push({ ...(ch ? slim(p) : p), tagCount: Object.keys(t).length } as any);
    }
    const ac = ch ? categorizeAmenity(t) : null;
    if (ac && !CH_BASIC.has(ac) && keepAmenity(ac, t.name, { lat, lon })) {
      amenities.push(slim({
        id, lat: r6(lat), lon: r6(lon), category: ac, canton: el.canton, address: a.address, website, phone, ...pickTags(t, EXTRA_TAGS),
      }));
    }
  }

  const dropped = new Set<object>();
  for (const list of groupBy(places.filter((p) => p.name), (p) => `${p.category}|${p.name}`).values()) {
    if (list.length <= 1) continue;
    list.sort((a, b) => a.lat - b.lat);
    for (let x = 0; x < list.length; x++) {
      for (let y = x + 1; y < list.length && list[y].lat - list[x].lat < 0.0003; y++) {
        const [p, q] = [list[x], list[y]];
        if (!dropped.has(p) && !dropped.has(q) && metres(p, q) <= 25) dropped.add(p.tagCount >= q.tagCount ? q : p);
      }
    }
  }
  const kept = places.filter((p) => !dropped.has(p)).map(({ tagCount: _, ...p }) => p);
  const generated = new Date().toISOString(), groups = [...new Set(kept.map((p) => p.group))].sort();
  for (const list of [kept, amenities]) {
    assert.equal(new Set(list.map((i) => i.id)).size, list.length, "duplicate ids");
    for (const i of list) assert(inBox(i, box), `${i.id} outside box`);
  }
  if (!ch) {
    assert.ok(kept.length > 1000, `too few items: ${kept.length}`);
    const byGroup = Object.fromEntries(groups.map((g) => [g, countBy(kept.filter((p) => p.group === g))]));
    const out = { generated, source: "OpenStreetMap contributors (ODbL), Geofabrik extract", bbox: BERN_BBOX, counts: byGroup, items: kept };
    if (Buffer.byteLength(JSON.stringify(out)) > 15e6) {
      const totals = countBy(kept), big = Object.keys(totals).filter((c) => totals[c] > 1000);
      for (const i of kept) if (big.includes(i.category)) delete i.tags;
      console.log("over 15 MB: dropped tags for", big);
    }
    console.log(kept.length, "items,", dropped.size, "doubles dropped,", (writeJson(OUT, out) / 1e6).toFixed(1), "MB", byGroup);
  } else {
    const cnt = (list: { category: string }[], c: string) => list.filter((i) => i.category === c).length;
    const pMins = [
      ["restaurant", 8000], ["cafe", 2000], ["hotel", 2000], ["bakery", 1000],
      ["hairdresser", 2000], ["school", 2000], ["place_of_worship", 3000],
    ] as const;
    const aMins = [["bench", 50000], ["bicycle_parking", 8000], ["recycling", 4000], ["post_box", 3000], ["ev_charging", 1000]] as const;
    for (const [c, min] of pMins) assert(cnt(kept, c) >= min, `only ${cnt(kept, c)} ${c}`);
    for (const [c, min] of aMins) assert(cnt(amenities, c) >= min, `only ${cnt(amenities, c)} ${c}`);
    const bern = readJson<{ items: { category: string }[] }>("data/places.json");
    for (const c of ["restaurant", "cafe", "hairdresser"]) {
      assert(kept.filter((p) => p.category === c && inBox(p, BERN)).length >= cnt(bern.items, c) * 0.8, `${c} count drop`);
    }
    const all: Record<string, { counts: Record<string, number>; items: object[] }> = { amenities: { counts: countBy(amenities), items: amenities } };
    for (const g of groups) {
      const gItems = kept.filter((p) => p.group === g);
      all[g] = { counts: countBy(gItems), items: gItems };
    }
    const sorted = Object.fromEntries(Object.entries(all).sort(([a], [b]) => (a < b ? -1 : 1)));
    const bytes = writeJson(OUT, { generated, source: "OpenStreetMap contributors, Geofabrik extract", licence: "ODbL", groups: sorted });
    console.log(
      `outside ${outside}; places ${kept.length} (${dropped.size} doubles), amenities ${amenities.length},`
        + ` ${(bytes / 1e6).toFixed(1)} MB:`,
      countBy(amenities),
    );
  }
}

async function enrichAddresses(rawArgs: string[]) {
  const ch = rawArgs.includes("--ch"), rest = rawArgs.filter((a) => a !== "--ch");
  const FILES = rest.length ? rest : ch
    ? ["data/ch/osm-amenities.json.gz", "data/ch/official-ch.json", "data/ch/toilets-ch.json"]
    : ["data/places.json", "data/amenities.json"];
  const FILL_M = 25, CHECK_M = 50, CELL = 50;
  type Doc = { items?: R[]; categories?: Record<string, R[]> };
  const itemsOf = (d: Doc) => d.items ?? Object.values(d.categories!).flat();
  const normStreet = (s: string) => s.normalize("NFC").replace(/\s+\d+\s*[a-z]?$/i, "").toLowerCase()
    .replace(/ß/g, "ss").replace(/str\.?(?=\s|$)/g, "strasse").replace(/[^\p{L}\p{N}]/gu, "");
  assert.ok(
    normStreet("Flughafenstr. ") === normStreet("Flughafenstrasse") && normStreet("Rain 13") === normStreet("Rain")
    && normStreet("Strasse 3a") === "strasse" && normStreet("Flughafenstrasse") !== normStreet("Flugplatzstrasse"),
  );

  const docs = FILES.map((file) => ({ file, doc: readJson<Doc>(file) })), wanted = new Set<string>();
  const cellOf = (e: number, n: number) => [Math.floor(e / CELL), Math.floor(n / CELL)];
  for (const { doc } of docs) {
    for (const it of itemsOf(doc)) {
      if (ch && it.address != null && it.address_source !== "derived:gwr") continue;
      const [gx, gy] = cellOf(...toLV95(it.lat, it.lon));
      for (let x = gx - 1; x <= gx + 1; x++) for (let y = gy - 1; y <= gy + 1; y++) wanted.add(`${x},${y}`);
    }
  }
  const { addresses, total } = await readRegister((a) => wanted.has(cellOf(a.e, a.n).join(",")));
  const grid = spatialGrid(addresses, CELL, (a) => [a.e, a.n]);
  console.log(`register: ${total} real addresses, ${addresses.length} near items`);

  function near(lat: number, lon: number, r: number) {
    const [e, n] = toLV95(lat, lon);
    return grid.query(e, n, 1).map((a) => [Math.hypot(a.e - e, a.n - n), a] as const).filter(([d]) => d <= r).sort((p, q) => p[0] - q[0]);
  }
  const pct = (k: number, n: number) => `${k} (${n ? ((k / n) * 100).toFixed(1) : 0}%)`;
  let totals = { n: 0, before: 0, after: 0 };
  for (const { file, doc } of docs) {
    const items = itemsOf(doc), bern = !ch;
    const before = items.filter((i) => i.address != null && i.address_source !== "derived:gwr").length;
    const mismatches: string[] = [], dists: number[] = [];
    let derived = 0, checked = 0;
    for (const it of items) {
      if (it.address_source === "derived:gwr") {
        it.address = null;
        if (bern) for (const f of ["street", "housenumber", "postcode", "city"]) if (f in it) it[f] = null;
      }
      delete it.address_source;
      delete it.address_distance_m;
      if (bern) {
        delete it.address_check;
        delete it.address_official;
      }
      const hits = near(it.lat, it.lon, bern ? CHECK_M : FILL_M);
      if (it.address) {
        const street = bern && (it.street ?? it.tags?.["addr:street"] ?? it.tags?.["addr:place"]);
        if (!street || !hits.length) continue;
        checked++;
        if (!hits.some(([, a]) => normStreet(a.street) === normStreet(street))) {
          it.address_check = "street_mismatch";
          it.address_official = `${hits[0][1].street} ${hits[0][1].nr}, ${hits[0][1].zip}`;
          mismatches.push(`${it.id} "${it.name}": OSM "${it.address}" -> register "${it.address_official}" (${hits[0][0].toFixed(0)} m)`);
        }
      } else if (hits.length && hits[0][0] <= FILL_M) {
        const [d, a] = hits[0], [postcode, ...city] = a.zip.split(" "), dist = Math.round(d * 10) / 10;
        Object.assign(it, bern
          ? {
              address: `${a.street} ${a.nr}, ${a.zip}`, address_source: "derived:gwr", address_distance_m: dist,
              ...("street" in it ? { street: a.street, housenumber: a.nr, postcode, city: city.join(" ") } : {}),
            }
          : { address: `${a.street} ${a.nr}`, postcode, city: city.join(" "), address_source: "derived:gwr", address_distance_m: dist });
        derived++;
        dists.push(d);
      }
    }
    const fills = items.filter((i) => i.address_source === "derived:gwr");
    assert.ok(fills.every((i) => i.address && i.address_distance_m <= FILL_M && (bern || /^\d{4}$/.test(i.postcode))));
    assert.ok(items.filter((i) => i.address_check).every((i) => i.address && i.address_official && !i.address_source));
    for (const it of fills.slice(0, 20)) {
      const [e, n] = toLV95(it.lat, it.lon);
      const best = addresses.reduce((b, a) => Math.min(b, Math.hypot(a.e - e, a.n - n)), Infinity);
      assert.ok(Math.abs(best - it.address_distance_m) <= 0.05, `grid check ${it.id}`);
    }
    writeJson(file, doc);
    dists.sort((a, b) => a - b);
    const med = dists.length ? dists[dists.length >> 1].toFixed(1) : "-", extra = bern ? `; checked ${checked}, mismatch ${mismatches.length}` : "";
    console.log(
      `${file}: ${items.length} items, address ${pct(before, items.length)} → ${pct(before + derived, items.length)}`
        + ` (+${derived}, median ${med} m)${extra}`,
    );
    for (const m of mismatches.slice(0, 10)) console.log("   ", m);
    totals = { n: totals.n + items.length, before: totals.before + before, after: totals.after + before + derived };
  }
  console.log(`total ${totals.n} items, address ${pct(totals.before, totals.n)} → ${pct(totals.after, totals.n)}`);
}

async function compareOfficialVsOsm(args: string[]) {
  const CACHE = "data/raw/official-vs-osm", REPORT = opt("--report", "", args), UNIQUES = opt("--uniques", "", args);
  const OFFICIAL_CH = opt("--official", "data/ch/official-ch.json", args), CH_BOX = "45.8,5.95,47.81,10.5";
  type KindDef = { box: "ch" | "bern"; statements: string[]; test: (t: OsmTags) => boolean; from?: string };
  function clauses(box: "ch" | "bern", expr: string): KindDef {
    const parts = expr.split(",").map((p) => {
      const [k, v] = p.split("=");
      return [k, v.split("|")] as const;
    });
    return {
      box, statements: parts.map(([k, vs]) => (vs.length === 1 ? `nwr[${k}=${vs[0]}]` : `nwr[${k}~"^(${vs.join("|")})$"]`)),
      test: (t) => parts.some(([k, vs]) => vs.includes(t[k])),
    };
  }
  const SPEC = [
    "toilets:ch:amenity=toilets aed:ch:emergency=defibrillator helipad:ch:aeroway=helipad|heliport assembly:ch:emergency=assembly_point",
    "wifi:ch:internet_access=wlan waiting:ch:amenity=waiting_room|shelter post_office:ch:amenity=post_office library:ch:amenity=library",
    "water:ch:amenity=drinking_water|fountain|water_point,man_made=water_tap|water_well hospital:ch:amenity=hospital|clinic,healthcare=hospital|clinic",
    "pharmacy:ch:amenity=pharmacy,healthcare=pharmacy playground:bern:leisure=playground ice_rink:bern:leisure=ice_rink",
    "bike_repair:bern:amenity=bicycle_repair_station bike_rental:bern:amenity=bicycle_rental bike_parking:bern:amenity=bicycle_parking",
    "taxi:bern:amenity=taxi car_sharing:bern:amenity=car_sharing recycling:bern:amenity=recycling charging:bern:amenity=charging_station",
    "parking:bern:amenity=parking school:bern:amenity=school|college|university kindergarten:bern:amenity=kindergarten|childcare",
    "elderly:bern:amenity=nursing_home|social_facility community:bern:amenity=community_centre market:bern:amenity=marketplace",
    "artwork:bern:tourism=artwork park:bern:leisure=park|garden pool:bern:leisure=swimming_pool|water_park,sport=swimming",
    "cemetery:bern:landuse=cemetery,amenity=grave_yard office:bern:amenity=townhall,office=government",
    "stop:bern:public_transport=platform|stop_position|station,highway=bus_stop,railway=tram_stop|station|halt",
  ].join(" ");
  const KINDS: Record<string, KindDef> = {
    ...Object.fromEntries(SPEC.split(" ").map((s) => {
      const [id, box, expr] = s.split(":");
      return [id, clauses(box as "ch" | "bern", expr)];
    })),
    shower: {
      box: "ch", statements: ["nwr[amenity=shower]", "nwr[amenity=toilets][shower=yes]"],
      test: (t) => t.amenity === "shower" || (t.amenity === "toilets" && t.shower === "yes"),
    },
    drinking: {
      box: "ch", statements: [], from: "water",
      test: (t) => t.amenity === "drinking_water" || ((t.amenity === "fountain" || t.man_made === "water_tap") && t.drinking_water === "yes"),
    },
    tickets: {
      box: "ch", statements: ["nwr[amenity=vending_machine][vending~ticket]"],
      test: (t) => t.amenity === "vending_machine" && /ticket/.test(t.vending ?? ""),
    },
    disabled_parking: {
      box: "bern", statements: ["nwr[amenity=parking_space][parking_space=disabled]", 'nwr[amenity=parking]["capacity:disabled"]'],
      test: (t) => (t.amenity === "parking_space" && t.parking_space === "disabled") || (t.amenity === "parking" && Boolean(t["capacity:disabled"])),
    },
    tourist_info: {
      box: "bern", statements: ["nwr[tourism=information][information=office]"],
      test: (t) => t.tourism === "information" && t.information === "office",
    },
  };
  await osmQueries(
    Object.entries(KINDS).filter(([, k]) => !k.from).map(([id, k]) => ({
      id, statements: k.statements, canton: null, bbox: k.box === "ch" ? CH_BOX : BERN_BBOX,
    })),
    CACHE,
  );

  interface Osm extends LatLon { id: string; t: OsmTags }
  function makeIdx<T extends LatLon>(items: T[]) {
    const g = spatialGrid(items, 0.004, (p) => [p.lat, p.lon]);
    return (p: LatLon, r: number) =>
      g.query(p.lat, p.lon, 1).map((i) => [i, metres(p, i)] as [T, number]).filter(([, d]) => d <= r).sort((a, b) => a[1] - b[1]);
  }
  const osmIdx: Record<string, ReturnType<typeof makeIdx<Osm>>> = {};
  const indexOf = (kind: string) => (osmIdx[kind] ??= makeIdx(
    readJson<R[]>(`${CACHE}/${KINDS[kind].from ?? kind}.json.gz`)
      .map((e) => ({ id: `${e.type}/${e.id}`, lat: e.lat ?? e.center?.lat, lon: e.lon ?? e.center?.lon, t: e.tags ?? {} }))
      .filter((e) => e.lat != null && KINDS[kind].test(e.t)),
  ));

  type KindOf = [string, number, string?];
  const parseKinds = (parts: string[]): Record<string, KindOf> => Object.fromEntries(
    parts.join(" ").split(" ").map((x) => {
      const [c, k, r, w] = x.split(":");
      return [c, [k, +r, w] as KindOf];
    }),
  );
  const KIND_OF = parseKinds([
    "toilets:toilets:30 shower:shower:30 drinking_water:drinking:30:water fountain:water:30 aed:aed:30 hospital:hospital:150",
    "emergency_department:hospital:150 hospital_helipad:helipad:100 emergency_meeting_point:assembly:30 wifi:wifi:100",
    "ticket_machine:tickets:50 waiting_room:waiting:100 pharmacy:pharmacy:75 post_office:post_office:75 library:library:75",
  ]);
  const BERN_KIND_OF = parseKinds([
    "playground:playground:100 swimming_pool:pool:100 ice_rink:ice_rink:100 bicycle_pump:bike_repair:30 bicycle_rental:bike_rental:30",
    "bike_share:bike_rental:30 bicycle_parking:bike_parking:30 bicycle_station:bike_parking:100 taxi:taxi:30 car_sharing:car_sharing:30",
    "recycling:recycling:30 ev_parking:charging:30 disabled_parking:disabled_parking:30 parking_garage:parking:100 school:school:100",
    "secondary_school:school:100 vocational_school:school:100 university:school:100 kindergarten:kindergarten:100 childcare:kindergarten:100",
    "elderly_care:elderly:100 community_centre:community:100 tourist_info:tourist_info:100 market:market:100 public_art:artwork:30",
    "cemetery:cemetery:100 park:park:100 transit_stop:stop:30 railway_station:stop:100 city_office:office:100 cantonal_office:office:100",
    "federal_office:office:100 hospital:hospital:150 aed:aed:30 wifi:wifi:100 ticket_machine:tickets:50 waiting_room:waiting:100",
  ]);
  const has = (...ks: string[]) => (t: OsmTags) => ks.some((k) => t[k] != null && t[k] !== "");
  type Attr = [string, (o: R) => boolean, (t: OsmTags) => boolean];
  const COMMON: Attr[] = [
    ["opening_hours", (o) => Boolean(o.opening_hours), has("opening_hours")],
    ["wheelchair", (o) => Boolean(o.wheelchair ?? o.wheelchair_or_accessibility), has("wheelchair", "toilets:wheelchair")],
    ["phone", (o) => Boolean(o.phone), has("phone", "contact:phone")],
    ["website", (o) => Boolean(o.website), has("website", "contact:website", "url")],
  ];
  const ATTRS: Record<string, Attr[]> = {
    toilets: [
      ...COMMON.slice(0, 2), ["fee", (o) => Boolean(o.fee), has("fee", "charge", "fee:conditional")],
      [
        "eurokey", (o) => o.props?.eurokey === true || o.props?.EUROKEY_resolved === "Ja" || /eurokey/i.test(String(o.fee ?? "")),
        (t) => t.centralkey === "eurokey" || t.access === "centralkey"
          || /eurokey/i.test(`${t["toilets:access"] ?? ""}${t.fee ?? ""}${t.note ?? ""}${t.description ?? ""}`),
      ],
    ],
    shower: [...COMMON.slice(0, 2), ["fee", (o) => Boolean(o.fee), has("fee", "charge")]],
    water: [
      COMMON[0],
      ["drinkable", (o) => o.category === "drinking_water", (t) => t.amenity === "drinking_water" || ["yes", "conditional"].includes(t.drinking_water)],
      ["season/shut-off status", (o) => Boolean(o.opening_hours), has("opening_hours", "seasonal", "disused", "operational_status")],
    ],
    aed: [
      COMMON[0],
      [
        "24h access",
        (o) => /^(24\s?h|24\/7|24\/365|24 std)/i.test(String(o.opening_hours ?? "")) || o.props?.H24 === "OUI",
        (t) => /24\/7/.test(t.opening_hours ?? ""),
      ],
    ],
    hospital: [...COMMON, ["emergency", (o) => o.category === "emergency_department" || o.props?.emergency_department === true, has("emergency")]],
  };
  const SHOWN = new Set("toilets drinking_water aed ticket_machine waiting_room wifi pharmacy post_office library".split(" "));
  type Row = {
    source: string; items: number; hidden: number; at30: number; unique30: number; relaxed: number;
    uniqueR: number; unique250: number; gains: Record<string, number>; gainItems: number; uniques: R[]; kinds: string;
  };

  function measure(items: R[], kindOf: Record<string, KindOf>, shown: Set<string> | null): Row[] {
    const rows: Row[] = [];
    for (const [source, list] of groupBy(items, (o) => o.source)) {
      const row: Row = {
        source, items: list.length, hidden: 0, at30: 0, unique30: 0, relaxed: 0,
        uniqueR: 0, unique250: 0, gains: {}, gainItems: 0, uniques: [], kinds: "",
      };
      const cats = new Set<string>(), hiddenCats = new Set<string>();
      const genPhone = new Set(list.map((o) => o.phone).filter(Boolean)).size <= 3, genWeb = new Set(list.map((o) => o.website).filter(Boolean)).size <= 3;
      for (const o of list) {
        const k = kindOf[o.category];
        if (!k) continue;
        if (shown && !shown.has(o.category)) {
          row.hidden++;
          hiddenCats.add(`${o.category}*`);
          continue;
        }
        cats.add(o.category);
        const [kind, baseR, wide] = k, R = source === "atlas.toilet" ? 100 : baseR, near = indexOf(kind)(o as LatLon, R);
        row.relaxed = R;
        if (near.some(([, d]) => d <= 30)) row.at30++;
        else row.unique30++;
        if (!indexOf(wide ?? kind)(o as LatLon, 250).length) row.unique250++;
        if (!near.length) {
          row.uniqueR++;
          row.uniques.push(o);
          continue;
        }
        let gained = false;
        for (const [name, offFn, osmFn] of ATTRS[kind === "drinking" ? "water" : kind] ?? COMMON) {
          if (!offFn(o) || near.some(([e]) => osmFn(e.t)) || (name === "phone" && genPhone) || (name === "website" && genWeb)) continue;
          row.gains[name] = (row.gains[name] ?? 0) + 1;
          gained = true;
        }
        if (gained) row.gainItems++;
      }
      row.kinds = [...cats, ...hiddenCats].join("+");
      if (cats.size || row.hidden) rows.push(row);
    }
    return rows;
  }

  const chDoc = readJson<{ generated: string; items: R[] }>(OFFICIAL_CH), bernDoc = readJson<{ generated: string; items: R[] }>("data/official-places.json");
  const chRows = measure(chDoc.items, KIND_OF, SHOWN), bernRows = args.includes("--ch-only") ? [] : measure(bernDoc.items, BERN_KIND_OF, null);
  const bySource = groupBy(chDoc.items.filter((o) => KIND_OF[o.category]), (o) => o.source);
  const srcIdx = new Map([...bySource].map(([s, l]) => [s, makeIdx(l as (R & LatLon)[])]));
  const overlaps: string[] = [];
  for (const [a, la] of bySource) {
    for (const [b] of bySource) {
      if (a === b || la.length < 5) continue;
      const k = la.filter((o) => srcIdx.get(b)!(o as LatLon, KIND_OF[o.category][1]).some(([e]) => KIND_OF[o.category][0] === KIND_OF[e.category][0])).length;
      if (k / la.length >= 0.9) {
        const rad = Math.max(...la.map((o) => KIND_OF[o.category][1]));
        overlaps.push(`- ${a} (${la.length}) → ${b}: ${k} (${((k / la.length) * 100).toFixed(0)} %), radius ${rad} m`);
      }
    }
  }
  const bernPairs = [
    ["kantonbern.aedsto_aedsto", "kantonbern.aed"], ["sbb.wifistation", "sbb.wifistation"],
    ["sbb.billetautomat", "sbb.billetautomat"], ["sbb.haltestelle-wartehallen", "sbb.haltestelle-wartehallen"],
    ["kantonbern.spital_spitklin", "kantonbern.spital"],
  ];
  const bernInCh = bernPairs.map(([a, b]) => {
    const la = bernDoc.items.filter((o) => o.source === a), idx = makeIdx(chDoc.items.filter((o) => o.source === b) as (R & LatLon)[]);
    const n = la.filter((o) => idx(o as LatLon, 30).length).length;
    return `- data/official-places.json ${a} (${la.length}) in data/ch/official-ch.json ${b}: ${n} within 30 m`;
  });

  const lines = [`official-ch.json of ${chDoc.generated}, official-places.json of ${bernDoc.generated}`];
  function table(title: string, rows: Row[]) {
    lines.push(
      `\n### ${title}\n`,
      "| source | kind | items | not on map | OSM <=30m | unique @30m | unique @app radius | no OSM <=250m | attributes OSM lacks | items gaining |",
      "|---|---|---:|---:|---:|---:|---:|---:|---|---:|",
    );
    for (const r of rows.sort((a, b) => (a.source < b.source ? -1 : 1))) {
      const gains = Object.entries(r.gains).map(([k, v]) => `${k} ${v}`).join(", ") || "none";
      lines.push(
        `| ${r.source} | ${r.kinds} | ${r.items} | ${r.hidden} | ${r.at30} | ${r.unique30}`
          + ` | ${r.uniqueR} (@${r.relaxed} m) | ${r.unique250} | ${gains} | ${r.gainItems} |`,
      );
    }
  }
  table("Switzerland-wide lists", chRows);
  if (bernRows.length) table("Bern lists (Bern box)", bernRows);
  lines.push("\n### Official overlap (>= 90 %)\n", ...overlaps, "\n### Bern lists in CH lists\n", ...bernInCh);
  const text = lines.join("\n");
  console.log(text);
  if (REPORT) fs.writeFileSync(REPORT, text);
  if (UNIQUES) {
    fs.mkdirSync(UNIQUES, { recursive: true });
    for (const r of [...chRows, ...bernRows]) {
      if (!r.uniques.length) continue;
      fs.writeFileSync(
        `${UNIQUES}/${r.source.replace(/[^\w.-]/g, "_")}.tsv`,
        r.uniques.map((o) => [o.id, o.lat, o.lon, o.name, o.address, o.opening_hours].join("\t")).join("\n"),
      );
    }
  }
}
