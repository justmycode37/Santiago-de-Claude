// Merges toilet sources into data/toilets.json (Bern) or data/ch/toilets-ch.json (--ch), docs/places-data.md#toilets.
// Usage: node tools/build-toilets.mts [--ch] [out]
import fs from "node:fs";
import assert from "node:assert/strict";
import {
  BERN, BERN_BBOX, CH_WIDE, FEE_FREE, FEE_NOT_FREE, FEE_PAID,
  atlasCsv, inBox, lv95ToWgs, metres as metresK, readCsv, readJson, readRegister, type LatLon,
} from "./lib.mts";

type R = Record<string, any>;
const ch = process.argv.includes("--ch"), BERN_FILE = "data/toilets.json";
const OUT = process.argv.slice(2).find((a) => a !== "--ch") ?? (ch ? "data/ch/toilets-ch.json" : BERN_FILE);
const metres = (a: LatLon, b: LatLon) => metresK(a, b, 111195);
const nn = <T,>(v: T) => (v == null || v === "" || v === "unknown" ? null : v);
const pc = (k: number, n: number) => `${k} (${((k / n) * 100).toFixed(0)}%)`;
const pick = (src: R, keys: readonly string[]) => Object.fromEntries(keys.map((f) => [f, nn(src[f])]));
const blankOf = (keys: readonly string[]) => Object.fromEntries(keys.map((f) => [f, null]));

function sharing(generic: string) {
  const skip = new Set(generic.split(" "));
  const toks = (s: string | null | undefined) => (s ?? "").toLowerCase().split(/[^\p{L}]+/u)
    .filter((w) => w.length >= 4 && !skip.has(w)).map((w) => w.normalize("NFD").replace(/\p{M}|h/gu, ""));
  return (a: string | null | undefined, b: string | null | undefined) => {
    const tb = toks(b);
    return toks(a).some((w) => tb.some((v) => v.startsWith(w.slice(0, 5)) || w.startsWith(v.slice(0, 5))));
  };
}

const NETTE_NOTE = "Nette Toilette (Stadt Bern): free to use without buying anything, during the business's opening hours";
const ATLAS_WC: Record<string, string> = { YES: "yes", NO: "no", PARTIALLY: "limited" };

if (!ch) await bern();
else chWide();

async function bern() {
  const FIELDS = "name address access wheelchair toilets_wheelchair eurokey changing_table fee opening_hours unisex operator level check_date".split(" ");
  const NETTE_URL = "https://www.bern.ch/mediencenter/medienmitteilungen/aktuell_ptk"
    + "/nette-toiletten-gehoeren-definitiv-zu-bern-1/dokumente/flyer-nette-toilette.pdf";
  const NETTE: [string, string, string][] = [
    ["Bar-Club Propeller Bar", "Aarbergergasse", "30"], ["Restaurant Schmiedstube", "Schmiedenplatz", "5"],
    ["Hotel Nydeck – Junkere Bar", "Gerechtigkeitsgasse", "1"], ["Ristorante Santa Lucia", "Bärenplatz", "7"],
    ["The Beef Steakhouse & Bar", "Kramgasse", "74"], ["Confiserie Monnier", "Schauplatzgasse", "26"],
    ["Restaurationsbetriebe Reitschule", "Neubrückstrasse", "8"], ["Restaurant Mülirad", "Gerberngasse", "4"],
    ["Hotel-Restaurant National", "Hirschengraben", "24"], ["Restaurant Brésil", "Bollwerk", "15"],
    ["Restaurant Brasserie Ringgenberg", "Kornhausplatz", "19"], ["Café Tscharni", "Waldmannstrasse", "17"],
  ];
  const norm = (s: string | null | undefined) => (s ?? "").normalize("NFC").toLowerCase().replace(/ß/g, "ss").replace(/[^\p{L}\p{N}]/gu, "");
  const sharesName = sharing("restaurant ristorante hotel bar cafe café club the und brasserie confiserie steakhouse betriebe");
  assert.ok(sharesName("Restaurant Mülirad", "Restaurant Mühlirad") && !sharesName("Restaurant Brésil", "Restaurant Kramer"));

  const osm = readJson<{ items: R[] }>("data/amenities.json").items.filter((i) => i.category === "toilets");
  const items: R[] = osm.map((t) => ({
    id: t.id, lat: t.lat, lon: t.lon, ...blankOf(FIELDS), ...pick(t, FIELDS),
    toilets_wheelchair: t.toilets_wheelchair ?? t.wheelchair, eurokey: t.tags?.centralkey === "eurokey" ? "yes" : null,
    check_date: t.check_date ?? t.tags?.["check_date:wheelchair"] ?? null, sources: [`osm:${t.id}`],
    notes: [t.description, t.tags?.["description:de"]].filter(Boolean),
  }));
  const before = {
    wheel: items.filter((i) => i.toilets_wheelchair != null).length,
    oh: items.filter((i) => i.opening_hours != null).length, n: items.length,
  };
  const stats = { atlas: 0, nette: 0, matched: { atlas: 0, nette: 0 }, nette_place: 0, conflicts: 0 };

  function merge(rec: R, src: "atlas" | "nette", radius = 30) {
    const hit = items.filter((i) => !(i.sources as string[]).some((s) => s.startsWith(src + ":")))
      .map((i): [number, R] => [metres(i as LatLon, rec as LatLon), i])
      .filter(([d]) => d <= radius).sort((a, b) => a[0] - b[0])[0];
    if (!hit) {
      items.push(rec);
      return false;
    }
    const [d, it] = hit;
    stats.matched[src]++;
    for (const f of FIELDS) {
      if (it[f] == null) it[f] = rec[f];
      else if (rec[f] != null && f.includes("wheelchair") && rec[f] !== it[f]) {
        it.notes.push(`${src} says ${f}=${rec[f]}`);
        stats.conflicts++;
      }
    }
    it.sources.push(...(rec.sources as string[]).map((s) => `${s} (${d.toFixed(0)} m)`));
    it.notes.push(...rec.notes);
    return true;
  }

  const sp = new Map(readCsv(await atlasCsv("service-point.csv")).map((r) => [r.sloid, r]));
  const today = new Date().toISOString().slice(0, 10);
  for (const r of readCsv(await atlasCsv("actual-date-toilet.csv"))) {
    const p = sp.get(r.parentSloidServicePoint), pos = p && { lat: +p.wgs84North, lon: +p.wgs84East };
    if (!pos || r.validTo < today || r.validFrom > today || !inBox(pos, BERN)) continue;
    stats.atlas++;
    const rec: R = {
      id: `atlas/${r.sloid}`, ...pos, ...blankOf(FIELDS), name: `${p.designationOfficial} – ${r.designation}`,
      toilets_wheelchair: ATLAS_WC[r.wheelchairToilet] ?? null, operator: p.businessOrganisationDescriptionDe || null,
      sources: [`atlas:${r.sloid}`], notes: [r.additionalInformation].filter(Boolean),
    };
    if (!merge(rec, "atlas", 100)) rec.notes.unshift("position is the station centre (ATLAS has no toilet coordinates)");
  }

  const wanted = new Set(NETTE.map(([, street, nr]) => `${norm(street)}|${nr}`));
  const regList = (await readRegister((a) => a.zip.endsWith(" Bern") && wanted.has(`${norm(a.street)}|${a.nr}`))).addresses;
  const reg = new Map(regList.map((a) => [`${norm(a.street)}|${a.nr}`, a]));
  const places = readJson<{ items: R[] }>("data/places.json").items;
  NETTE.forEach(([name, street, nr], k) => {
    const a = reg.get(`${norm(street)}|${nr}`);
    assert.ok(a, `Nette Toilette address not in register: ${street} ${nr}`);
    const [lon, lat] = lv95ToWgs(a.e, a.n), pos = { lat, lon };
    const rec: R = {
      id: `nette/${k + 1}`, ...pos, ...blankOf(FIELDS), name, address: `${a.street} ${a.nr}, ${a.zip}`,
      access: "yes", fee: "no", operator: name, sources: [`nette:${k + 1}`], notes: [NETTE_NOTE],
    };
    const place = places.filter((p) => metres(p as LatLon, pos) <= 30 && sharesName(p.name, name))
      .sort((p, q) => metres(p as LatLon, pos) - metres(q as LatLon, pos))[0];
    if (place) {
      Object.assign(rec, { wheelchair: place.wheelchair, toilets_wheelchair: place.toilets_wheelchair, opening_hours: place.opening_hours });
      rec.sources.push(`osm-place:${place.id}`);
      stats.nette_place++;
    }
    stats.nette++;
    merge(rec, "nette");
  });

  assert.equal(new Set(items.map((i) => i.id)).size, items.length, "duplicate ids");
  assert.ok(items.every((i) => inBox(i as LatLon, BERN) && i.sources.length) && osm.length > 100 && stats.atlas > 0 && stats.nette === NETTE.length);
  assert.equal(items.length, osm.length + stats.atlas + stats.nette - stats.matched.atlas - stats.matched.nette);
  fs.writeFileSync(OUT, JSON.stringify({
    generated: new Date().toISOString(), bbox: BERN_BBOX,
    sources: [
      { key: "osm", name: "OpenStreetMap amenity=toilets", url: "https://www.openstreetmap.org", licence: "ODbL 1.0", count: osm.length },
      {
        key: "atlas", name: "ATLAS toilets (BAV/SBB) via opentransportdata.swiss",
        url: "https://opentransportdata.swiss/de/dataset/toilet-v2",
        licence: "opentransportdata.swiss terms of use (free, attribution)", count: stats.atlas,
      },
      { key: "nette", name: "Stadt Bern, Nette Toilette flyer (2018)", url: NETTE_URL, licence: "public city information (facts)", count: stats.nette },
    ],
    items: items.map((i) => ({
      id: i.id, lat: +i.lat.toFixed(6), lon: +i.lon.toFixed(6), ...pick(i, FIELDS),
      sources: i.sources, notes: i.notes.length ? i.notes.join("; ") : null,
    })),
  }));
  const wheelAfter = pc(items.filter((i) => i.toilets_wheelchair != null).length, items.length);
  const ohAfter = pc(items.filter((i) => i.opening_hours != null).length, items.length);
  console.log(
    `osm ${osm.length}, atlas ${stats.atlas} (${stats.matched.atlas}), nette ${stats.nette} (${stats.matched.nette}, places ${stats.nette_place});`
      + ` merged ${items.length}, conflicts ${stats.conflicts}; wheel ${pc(before.wheel, before.n)} -> ${wheelAfter};`
      + ` oh ${pc(before.oh, before.n)} -> ${ohAfter}; wrote ${OUT}`,
  );
}

function chWide() {
  const ADDR = ["address", "postcode", "city", "address_source", "address_distance_m"];
  const FIELDS = [
    "name", ...ADDR,
    ..."canton access paid price wheelchair toilets_wheelchair eurokey changing_table unisex opening_hours operator level check_date".split(" "),
  ];
  for (const f of ["data/ch/osm-amenities.json.gz", "data/ch/official-ch.json", BERN_FILE]) assert.ok(fs.existsSync(f), `missing ${f}`);
  const sharesName = sharing("restaurant ristorante hotel toilette toiletten toilettes bahnhof station public publique publics öffentliche");
  function paidOf(t: string | null | undefined) {
    if (!t) return null;
    const free = FEE_FREE.test(t.replace(FEE_NOT_FREE, "")), paid = FEE_PAID.test(t);
    return free && paid ? "mixed" : free ? "free" : paid ? "paid" : null;
  }
  const num = (s: string) => +s.replace(",", ".");
  function priceOf(t: string | null | undefined) {
    if (!t) return null;
    let m = t.match(/(?:CHF|SFr\.?|Fr\.?)\s*(\d+(?:[.,]\d+)?)/i)
      ?? t.match(/(\d+(?:[.,]\d+)?)\s*(?:CHF|Fr\.|Franken|\.[-–])/i) ?? t.match(/^\s*(\d+(?:[.,]\d+)?)\s*$/);
    if (m) return `CHF ${num(m[1]).toFixed(2)}`;
    if ((m = t.match(/(\d+)\s*Rp\.?/i))) return `CHF ${(num(m[1]) / 100).toFixed(2)}`;
    return (m = t.match(/(\d+(?:[.,]\d+)?)\s*(?:EUR|€|Euro)|(?:EUR|€)\s*(\d+(?:[.,]\d+)?)/i)) ? `EUR ${num(m[1] ?? m[2]).toFixed(2)}` : null;
  }
  const paidCases: [string, string | null][] = [
    ["Gebührenfrei", "free"], ["kostenlos", "free"], ["kostenpflichtig", "paid"],
    ["Behinderten-WC Fr. 1.-- oder Eurokey, Multifunktions-WC gratis", "mixed"],
    ["Rollstuhlgängiges-WC: CHF 1.-- / 1 Euro (Kreditkartenzahlung möglich) oder kostenlos mit Eurokey. Multifunktions-WC: kostenlos.", "mixed"],
    ["Gebührenfrei. Behinderten-WC mit Eurokey oder Fr. 1.--.", "mixed"], ["06:00-22:00 Gratis. Nachts 1.- oder Eurokey", "mixed"],
    ["Gratuit de 8h à 20h, payant de 20h à 8h", "mixed"], ["Gebührenfrei, Behinderten-WC nur mit Eurokey", "free"],
    ["Fr. 1.-, Eurokey Gratis", "paid"], ["Fr. 1.-, mit Eurokey gratis", "paid"], ["Gebühr Fr. 1.--. Pissoir gratis.", "paid"],
    ["Geöffnet 24h. Behinderten-WC ohne Eurokey von 06.00-22.00 Uhr.", null],
  ];
  for (const [t, p] of paidCases) assert.equal(paidOf(t), p, t);
  const priceCases: [string, string | null][] = [
    ["Fr. 1.--", "CHF 1.00"], ["1 Franken", "CHF 1.00"], ["Nachts 1.- oder Eurokey", "CHF 1.00"], ["0,5 CHF", "CHF 0.50"],
    ["1EUR / 1CHF", "CHF 1.00"], ["1.50 CHf", "CHF 1.50"], ["0.5", "CHF 0.50"], ["1 EUR", "EUR 1.00"], ["50 Rp.", "CHF 0.50"],
    ["Fr. 1/Eurokey", "CHF 1.00"], ["Gebührenfrei", null], ["06:00-22:00 Gratis", null],
  ];
  for (const [t, p] of priceCases) assert.equal(priceOf(t), p, t);
  assert.ok(sharesName("Bahnhof Wattwil", "WC Bahnhof Wattwil") && !sharesName("Bahnhof Baar", "Bahnhof Zug"));

  const OFFICIAL_WINS = new Set(["paid", "price", "wheelchair", "toilets_wheelchair", "eurokey"]);
  const NOTE_CONFLICT = new Set(["paid", "wheelchair", "toilets_wheelchair"]), addrSet = new Set(ADDR);
  const bern = readJson<{ items: R[] }>(BERN_FILE).items, bernEurokey = new Set(bern.filter((i) => i.eurokey === "yes").map((i) => i.id));
  const { toilets: osm, toilets_on_site: sites } = readJson<{ categories: { toilets: R[]; toilets_on_site?: R[] } }>(
    "data/ch/osm-amenities.json.gz",
  ).categories;
  assert.ok(sites?.length, "data/ch/osm-amenities.json.gz has no toilets_on_site");

  const OSM_COPY = ("name address postcode city canton access wheelchair changing_table unisex "
    + "opening_hours operator level check_date address_source address_distance_m").split(" ");
  const items: R[] = osm.map((t) => {
    const paid = t.fee === "donation" ? "free" : nn(t.paid);
    return {
      id: t.id, lat: t.lat, lon: t.lon, ...blankOf(FIELDS), ...pick(t, OSM_COPY), paid, price: paid === "paid" ? priceOf(t.charge) : null,
      toilets_wheelchair: nn(t.toilets_wheelchair) ?? nn(t.wheelchair), eurokey: bernEurokey.has(t.id) || t.access === "centralkey" ? "yes" : null,
      sources: [`osm:${t.id}`],
      notes: [
        t.fee === "donation" && "OSM fee=donation", t.fee_conditional && `OSM fee:conditional=${t.fee_conditional}`,
        t.charge && !priceOf(t.charge) && `OSM charge=${t.charge}`, t.charge && /customers/i.test(t.charge) && `OSM charge=${t.charge}`,
      ].filter(Boolean),
    };
  });
  const osmById = new Map(items.map((i) => [i.id, i]));
  const officialDoc = readJson<{ sources: { key: string; licence?: string }[]; items: R[] }>("data/ch/official-ch.json");
  const offRecs: R[] = officialDoc.items.filter((i) => i.category === "toilets" && !/keine toiletten/i.test(i.name)).map((o) => {
    const p = o.props ?? {}, atlas = o.source === "atlas.toilet";
    const nette = p.ART_resolved === "Nette Toilette" || /nette toilette/i.test(p.typ ?? ""), paid = paidOf(o.fee) ?? (nette ? "free" : null);
    return {
      id: o.id, lat: o.lat, lon: o.lon, ...blankOf(FIELDS), ...pick(o, ADDR), name: o.name, canton: o.canton, access: atlas ? null : "yes",
      paid, price: paid === "paid" || paid === "mixed" ? priceOf(o.fee) : null, wheelchair: atlas ? null : o.wheelchair, toilets_wheelchair: o.wheelchair,
      eurokey: p.eurokey === true || p.EUROKEY_resolved === "Ja" || /eurokey/i.test(o.fee ?? "") ? "yes" : null,
      opening_hours: o.opening_hours, operator: atlas ? p.operator ?? null : null, sources: [o.id], atlas,
      station: atlas ? o.name.split(" – ")[0] : null,
      notes: [
        o.fee && !/^(gebührenfrei|kostenlos|kostenpflichtig)\.?$/i.test(o.fee) && `fee (${o.source}): ${o.fee}`,
        nette && "Nette Toilette: free to use without buying anything, during the business's opening hours",
        atlas && p.additionalInformation,
      ].filter(Boolean),
    };
  });
  const netteRecs: R[] = bern.filter((i) => (i.sources as string[]).some((s) => s.startsWith("nette:"))).map((i) => {
    const id = `nette/${(i.sources as string[]).find((s) => s.startsWith("nette:"))!.match(/nette:(\d+)/)![1]}`;
    return {
      ...blankOf(FIELDS), ...pick(i, FIELDS), id, osmId: i.id.startsWith("nette/") ? null : i.id, lat: i.lat, lon: i.lon,
      canton: "BE", paid: "free", price: null, address: i.address?.replace(/, \d{4} .*$/, "") ?? null,
      postcode: i.address?.match(/, (\d{4}) /)?.[1] ?? null, city: i.address?.match(/, \d{4} (.*)$/)?.[1] ?? null,
      address_source: null, address_distance_m: null,
      sources: [id, ...(i.sources as string[]).filter((s) => s.startsWith("osm-place:"))], notes: [NETTE_NOTE],
    };
  });

  const stats = { matched: {} as Record<string, number>, conflicts: 0 };
  function absorb(it: R, rec: R, d: number, src: string, officialWins: boolean) {
    stats.matched[src] = (stats.matched[src] ?? 0) + 1;
    const stated = (x: R) => x.address != null && x.address_source == null;
    if (rec.address != null && (it.address == null || (!stated(it) && stated(rec)))) for (const f of ADDR) it[f] = rec[f];
    for (const f of FIELDS) {
      if (rec[f] == null || addrSet.has(f)) continue;
      if (it[f] == null) {
        it[f] = rec[f];
        continue;
      }
      if (rec[f] === it[f] || (f.includes("wheelchair") && [rec[f], it[f]].every((v) => v === "yes" || v === "designated"))) continue;
      if (NOTE_CONFLICT.has(f)) {
        it.notes.push(`${officialWins ? "OSM" : src} says ${f}=${officialWins ? it[f] : rec[f]}`);
        stats.conflicts++;
      }
      if (officialWins && OFFICIAL_WINS.has(f)) it[f] = rec[f];
    }
    if (officialWins && rec.paid != null) it.price = rec.price;
    it.sources.push(...(rec.sources as string[]).map((s, k) => (k === 0 ? `${s} (${d.toFixed(0)} m)` : s)));
    it.notes.push(...rec.notes);
  }
  function matchAll(recs: R[], radius: number, score: (r: R, o: R, d: number) => number, src: string, officialWins: boolean) {
    const pairs: [number, number, R, R][] = [];
    for (const r of recs) {
      for (const o of osm) {
        const d = metres(r as LatLon, o as LatLon);
        if (d <= radius) {
          const to = osmById.get(o.id)!;
          pairs.push([score(r, to, d), d, r, to]);
        }
      }
    }
    pairs.sort((a, b) => a[0] - b[0]);
    const usedR = new Set<R>(), usedO = new Set<R>();
    for (const [, d, r, o] of pairs) {
      if (usedR.has(r) || usedO.has(o)) continue;
      usedR.add(r);
      usedO.add(o);
      absorb(o, r, d, src, officialWins);
    }
    return recs.filter((r) => !usedR.has(r));
  }

  const city = offRecs.filter((r) => !r.atlas), atlas = offRecs.filter((r) => r.atlas);
  const STATIONY = /bahnhof|\bbf\b|station|gare|stazione|sbb|cff|ffs|bls|rhb|sob|\bzb\b|mgb|bahn|perron|gleis|quai|binario|unterführung/i;
  const unCity = matchAll(city, 30, (_r, _o, d) => d, "official", true);
  const unAtlas = matchAll(
    atlas, 100,
    (r, o, d) => d - (STATIONY.test(`${o.name ?? ""} ${o.operator ?? ""}`) || sharesName(o.name, r.station) || o.level != null ? 50 : 0),
    "atlas", false,
  );
  for (const r of unAtlas) r.notes.unshift("position is the station centre (ATLAS has no toilet coordinates)");
  const netteById = netteRecs.filter((r) => r.osmId && osmById.has(r.osmId));
  for (const r of netteById) absorb(osmById.get(r.osmId)!, r, metres(r as LatLon, osmById.get(r.osmId)! as LatLon), "nette", true);
  items.push(...unCity, ...unAtlas, ...matchAll(netteRecs.filter((r) => !netteById.includes(r)), 30, (_r, _o, d) => d, "nette", true));

  const PUBLIC_HOST = new RegExp(
    "^(tourism=(wilderness_hut|picnic_site|viewpoint|information)"
      + "|amenity=(parking|townhall|library|community_centre|shelter|public_bath|marketplace|bbq)"
      + "|leisure=(bathing_place|park|beach_resort|playground|nature_reserve)"
      + "|highway=rest_area|aerialway=.*|railway=.*|building=(toilets|train_station|transportation))$",
  );
  function siteAccess(s: { host: string | null; name?: string | null; access?: string | null }) {
    const a = s.access?.trim().toLowerCase();
    if (a && a !== "unknown") {
      if (/^(yes|public)$/.test(a)) return null;
      if (/^(kunden?|clients?|guests)$/.test(a)) return "customers";
      if (a === "restricted") return "permit";
      if (a === "closed") return "no";
      if (/^(customers|private|permit|permissive|no|key|centralkey|wheelchair|employees|military)$/.test(a)) return a;
    }
    const biv = /^tourism=(alpine_hut|wilderness_hut)$/.test(s.host ?? "") && /bivouac|biwak|bivacc/i.test(s.name ?? "");
    return PUBLIC_HOST.test(s.host ?? "") || biv ? null : "customers";
  }
  const accessCases = [
    ["tourism=alpine_hut", "Monte Rosa Hütte", null, "customers"], ["tourism=alpine_hut", "Bivouac du Dolent", null, null],
    ["shop=mall", null, null, "customers"], ["amenity=parking", null, null, null], ["tourism=wilderness_hut", null, null, null],
    ["amenity=nightclub", null, null, "customers"], ["highway=rest_area", "Rastplatz Grauholz", null, null],
    [null, "UBS", null, "customers"], ["building=apartments", null, null, "customers"],
    ["tourism=camp_site", "Camping le Bivouac", null, "customers"], ["tourism=alpine_hut", "Alpinhütte Bäregg", "restricted", "permit"],
    ["amenity=restaurant", "Schafräti", "Kunde", "customers"], ["amenity=restaurant", null, "odd", "customers"], ["amenity=parking", null, "yes", null],
  ] as const;
  for (const [host, name, access, want] of accessCases) assert.equal(siteAccess({ host, name, access }), want, `${host} ${name} ${access}`);

  const SITE_COPY = ("name address postcode city canton wheelchair changing_table opening_hours "
    + "operator check_date address_source address_distance_m").split(" ");
  const siteStats = { tagged: 0, huts: 0 };
  for (const s of sites) {
    if (items.some((i) => metres(i as LatLon, s as LatLon) <= 50)) continue;
    siteStats[s.toilets_tagged ? "tagged" : "huts"]++;
    items.push({
      id: s.id, lat: s.lat, lon: s.lon, ...blankOf(FIELDS), ...pick(s, SITE_COPY), access: siteAccess(s as any),
      paid: s.fee === "no" ? "free" : s.fee === "yes" ? "paid" : null, toilets_wheelchair: nn(s.toilets_wheelchair), sources: [`osm:${s.id}`],
      notes: [
        s.toilets_tagged
          ? "The toilet of this place, in or by the building."
          : "Staffed mountain hut: a toilet for guests is assumed, it is not mapped.",
      ],
    });
  }

  const out: R[] = items.map(({ address_source, address_distance_m, atlas: _a, station: _s, osmId: _o, ...i }) => ({
    ...i, lat: +i.lat.toFixed(6), lon: +i.lon.toFixed(6), notes: i.notes.length ? [...new Set(i.notes)].join("; ") : null,
    ...(address_source ? { address_source, address_distance_m } : {}),
  }));
  assert.equal(new Set(out.map((i) => i.id)).size, out.length, "duplicate ids");
  assert.ok(out.every((i) =>
    inBox(i as LatLon, CH_WIDE) && i.sources.length && [null, "free", "paid", "mixed"].includes(i.paid)
    && (i.price == null || (/^(CHF|EUR) \d+\.\d\d$/.test(i.price) && i.paid !== "free")) && /^[A-Z]{2}$/.test(i.canton ?? ""),
  ), "output invariants");
  const matched = Object.values(stats.matched).reduce((a, b) => a + b, 0);
  assert.equal(out.length, osm.length + offRecs.length + netteRecs.length - matched + siteStats.tagged + siteStats.huts, "item count");
  assert.ok(
    siteStats.tagged > 500 && siteStats.huts > 300 && osm.length > 5000 && city.length > 400
    && atlas.length > 500 && netteRecs.length === 12 && out.filter((i) => i.paid === "mixed").length > 30,
  );

  const enc = JSON.stringify({
    generated: new Date().toISOString(),
    sources: [
      {
        key: "osm", name: "OpenStreetMap amenity=toilets (data/ch/osm-amenities.json.gz)",
        url: "https://www.openstreetmap.org", licence: "ODbL 1.0", count: osm.length,
      },
      ...[...new Set(offRecs.map((r) => r.id.split("/")[0]))].map((k) => ({
        key: k, name: `${k} via data/ch/official-ch.json (see docs/places-data.md)`,
        licence: officialDoc.sources.find((s) => s.key === k)?.licence ?? null,
        count: offRecs.filter((r) => r.id.startsWith(k + "/")).length,
      })),
      {
        key: "nette", name: "Stadt Bern, Nette Toilette flyer (2018), via data/toilets.json",
        licence: "public city information (facts)", count: netteRecs.length,
      },
      {
        key: "osm.site", name: "OpenStreetMap toilets=yes on a place, and staffed mountain huts (tourism=alpine_hut)",
        url: "https://www.openstreetmap.org", licence: "ODbL 1.0", count: siteStats.tagged + siteStats.huts,
      },
    ],
    items: out,
  });
  assert.ok(enc.length < 40e6, "file too large");
  fs.writeFileSync(OUT, enc);
  const paidRow = (a: R[]) => ["free", "paid", "mixed", null].map((p) => a.filter((i) => i.paid === p).length).join(" / ");
  console.log(
    `inputs: osm ${osm.length}, city ${city.length}, atlas ${atlas.length}, nette ${netteRecs.length};`
      + ` matched ${JSON.stringify(stats.matched)}; sites +${siteStats.tagged}/+${siteStats.huts};`
      + ` merged ${out.length} (${(enc.length / 1e6).toFixed(2)} MB); paid ${paidRow(out)};`
      + ` wheel ${pc(out.filter((i) => i.toilets_wheelchair).length, out.length)}; eurokey ${out.filter((i) => i.eurokey).length}`,
  );
}
