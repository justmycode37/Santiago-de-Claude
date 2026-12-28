// Unified OpenStreetMap data builder & comparison CLI (docs/places-data.md, docs/external-services.md).
// Usage: node tools/build-osm.mts <amenities|places|enrich|compare> [options]
import assert from 'node:assert/strict';
import fs from 'node:fs';
import {
  BERN,
  BERN_BBOX,
  CANTONS,
  CH,
  CH_BASIC,
  UNNAMED_OK,
  amenityDeduper,
  amenityStatements,
  categorizeAmenity,
  categorizePlace,
  checkBox,
  countBy,
  groupBy,
  inBox,
  kv,
  metres,
  opt,
  osmAddress,
  osmFetch,
  osmQueries,
  pct,
  pickTags,
  placeStatements,
  prefixed,
  quantile,
  r6,
  readJson,
  readRegister,
  runCmd,
  sortObj,
  spatialGrid,
  toLV95,
  writeJson,
  type LatLon,
  type Located,
  type OsmTags,
  type PlaceGroup,
  type R,
} from './lib.mts';

const countCat = (list: { category: string }[]) => countBy(list, (i) => i.category);
const contact = (t: OsmTags) => ({
  phone: t.phone ?? t['contact:phone'] ?? null,
  website: t.website ?? t['contact:website'] ?? null,
});
const elXY = (e: R) => [e.lat ?? e.center?.lat, e.lon ?? e.center?.lon] as const;
const stripTags = (t: OsmTags, re: RegExp) => Object.fromEntries(Object.entries(t).filter(([k]) => !re.test(k)));
const chOut = (args: string[], chDef: string, bernDef: string, ch = args.includes('--ch')) => ({
  ch,
  OUT: args.find((a) => a !== '--ch') ?? (ch ? chDef : bernDef),
});
await runCmd(
  {
    amenities: buildAmenities,
    places: buildPlaces,
    enrich: enrichAddresses,
    compare: compareOfficialVsOsm,
    'official-vs-osm': compareOfficialVsOsm,
  },
  'Usage: node tools/build-osm.mts <amenities|places|enrich|compare> [options]',
);
async function buildAmenities(args: string[]) {
  const { ch, OUT } = chOut(args, 'data/places/ch/osm-amenities.json.gz', 'data/places/amenities.json');
  const paid = (
    t: OsmTags,
    fee = t.fee?.trim().toLowerCase(),
    n = t.charge?.match(/\d+(?:[.,]\d+)?/)?.[0],
  ): 'free' | 'paid' | null =>
    fee === 'no' || fee === '0'
      ? 'free'
      : fee === 'yes'
        ? 'paid'
        : n == null
          ? null
          : +n.replace(',', '.') > 0
            ? 'paid'
            : 'free';
  for (const [t, want] of [
    [{ fee: 'no', charge: '1 CHF' }, 'free'],
    [{ charge: '0.50 CHF' }, 'paid'],
    [{ charge: 'CHF 0' }, 'free'],
    [{ fee: 'donation' }, null],
  ] as [OsmTags, string | null][])
    assert.equal(paid(t), want);
  const els = await osmFetch(
    (ch ? CANTONS : [null]).map((canton) => ({ id: canton ?? 'Bern', statements: amenityStatements(ch), canton })),
  );
  const keep = amenityDeduper(),
    hostOf = (t: OsmTags, ks: string[]) => ks.map((k) => t[k] && `${k}=${t[k]}`).find(Boolean);
  const HOSTS = 'amenity tourism man_made natural leisure highway'.split(' ');
  const SITE_KEYS =
    'tourism amenity shop leisure highway aerialway railway office healthcare club craft building'.split(' ');
  const HOST_INFO = kv(
    [
      'amenity=toilets:stoilet|amenity=shelter:wshelter|amenity=watering_place:wwatering trough|amenity=water_point:wwater point|amenity=public_bath:spublic bath',
      'tourism=alpine_hut:smountain hut|tourism=wilderness_hut:sunstaffed hut|tourism=camp_site:bcampsite|tourism=caravan_site:bcaravan site|tourism=picnic_site:wpicnic site',
      'man_made=water_well:wwell|natural=spring:wspring|highway=rest_area:wrest area|leisure=marina:smarina|leisure=sports_centre:ssports centre',
      'leisure=bathing_place:sbathing place|leisure=beach_resort:slido|leisure=swimming_area:sbathing place',
    ].join('|'),
  );
  const CH_KEYS =
    'name opening_hours fee access wheelchair changing_table unisex operator level indoor drinking_water check_date';
  const BERN_KEYS = `${CH_KEYS} description male female covered backrest capacity`;
  const SKIP_SITE = /^(brothel|stripclub|swingerclub|school|kindergarten|childcare|prison|place_of_worship)$/;
  const chRec = (
    id: string,
    lat: number,
    lon: number,
    canton: string,
    t: OsmTags,
    extra: R = {},
    a = osmAddress(t),
  ) => ({
    id,
    lat: r6(lat),
    lon: r6(lon),
    canton,
    address: a.line1 || null,
    postcode: a.postcode ?? null,
    city: a.city ?? null,
    ...pickTags(t, CH_KEYS),
    toilets_wheelchair: t['toilets:wheelchair'] ?? null,
    ...contact(t),
    ...extra,
  });
  const secondary: [string, Located, string][] = [],
    items: R[] = [],
    byCat: Record<string, R[]> = {};
  for (const [id, el] of els) {
    const t = el.tags ?? {},
      category = categorizeAmenity(t, ch ? CH_BASIC : undefined),
      [lat, lon] = elXY(el);
    if (lat == null || lon == null) continue;
    if (ch && inBox({ lat, lon }, CH)) {
      const siteHost = hostOf(t, SITE_KEYS) ?? null;
      const toiletTags =
        t.toilets !== 'no' &&
        (!t.shop || /^(mall|department_store)$/.test(t.shop)) &&
        (/^(yes|designated|limited)$/.test(t['toilets:wheelchair'] ?? '') ||
          !/^(no|private)?$/.test(t['toilets:access'] ?? ''));
      const isHut =
        t.tourism === 'alpine_hut' &&
        t.toilets !== 'no' &&
        !t.shelter_type &&
        !/bivouac|biwak|bivacc/i.test(t.name ?? '');
      const disused = siteHost == null && Object.keys(t).some((k) => /^(disused|abandoned|was):/.test(k));
      if (
        t.type !== 'route' &&
        t.amenity !== 'toilets' &&
        !SKIP_SITE.test(t.amenity ?? '') &&
        t.leisure !== 'swimming_pool' &&
        t.building !== 'school' &&
        !disused &&
        (t.toilets === 'yes' || toiletTags || isHut)
      ) {
        (byCat.toilets_on_site ??= []).push(
          chRec(id, lat, lon, el.canton, t, {
            fee: t['toilets:fee'] ?? null,
            access: t['toilets:access'] ?? (t.access !== 'yes' ? (t.access ?? null) : null),
            unisex: null,
            level: null,
            indoor: null,
            host: siteHost,
            toilets_tagged: t.toilets === 'yes' || toiletTags,
          }),
        );
      }
      if (!/^(no|private|employees|military|closed)$/.test(t.access ?? '')) {
        const host = hostOf(t, HOSTS) ?? '',
          hi = HOST_INFO[host];
        if (hi && hi[0] !== 's' && category !== 'drinking_water' && t.drinking_water === 'yes')
          secondary.push(['drinking_water', el, host]);
        if (hi && hi[0] !== 'w' && category !== 'shower' && t.shower === 'yes') secondary.push(['shower', el, host]);
      }
    }
    if (!category || !keep(category, t.name, { lat, lon })) continue;
    if (!ch)
      items.push({
        id,
        lat,
        lon,
        category,
        address: osmAddress(t, t['addr:street'] ?? '').address || null,
        ...contact(t),
        toilets_wheelchair: t['toilets:wheelchair'] ?? null,
        toilets_disposal: t['toilets:disposal'] ?? null,
        ...pickTags(t, BERN_KEYS),
        tags: stripTags(t, /^(source|note|fixme|created_by)/i),
      });
    else
      (byCat[category] ??= []).push(
        chRec(
          id,
          lat,
          lon,
          el.canton,
          t,
          category === 'toilets' || category === 'shower'
            ? {
                charge: t.charge ?? null,
                fee_conditional: t['fee:conditional'] ?? null,
                payment_coins: t['payment:coins'] ?? null,
                paid: paid(t),
              }
            : {},
        ),
      );
  }
  const added: Record<string, number> = {};
  for (const [category, el, host] of ch ? secondary : []) {
    const t = el.tags ?? {},
      [lat, lon] = elXY(el),
      p = { lat: lat!, lon: lon! },
      list = (byCat[category] ??= []);
    if (list.some((i) => Math.abs(i.lat - p.lat) < 0.001 && metres(i as LatLon, p) <= 50)) continue;
    const shower = category === 'shower',
      showerPaid = t['shower:fee'] === 'no' ? 'free' : t['shower:fee'] === 'yes' ? 'paid' : null;
    const guests = shower
      ? !/^(amenity=toilets|leisure=(bathing_place|swimming_area))$/.test(host)
      : /^tourism=(camp_site|caravan_site)$/.test(host);
    list.push(
      chRec(`${el.type}/${el.id}#${category}`, p.lat, p.lon, el.canton, t, {
        fee: shower ? (t['shower:fee'] ?? null) : null,
        access: t.access && t.access !== 'yes' ? t.access : guests ? 'customers' : null,
        wheelchair: null,
        toilets_wheelchair: null,
        changing_table: null,
        unisex: null,
        level: null,
        indoor: null,
        drinking_water: shower ? null : 'yes',
        ...(shower && { charge: null, fee_conditional: null, payment_coins: null, paid: showerPaid }),
        host,
        description: `${shower ? 'Showers' : 'Drinking water'} of this ${HOST_INFO[host].slice(1)}.`,
      }),
    );
    added[category] = (added[category] ?? 0) + 1;
  }
  const all = ch ? Object.entries(byCat).flatMap(([c, l]) => (c === 'toilets_on_site' ? [] : l)) : items,
    generated = new Date().toISOString();
  checkBox(all as (LatLon & { id: string })[], ch ? CH : BERN);
  if (!ch) {
    assert(items.length > 955, `only ${items.length} items`);
    writeJson(OUT, { generated, source: 'OpenStreetMap contributors (ODbL), Geofabrik extract', items });
    return void console.log(items.length, 'items', countCat(items as { category: string }[]));
  }
  assert.equal(
    new Set(byCat.toilets_on_site?.map((i) => i.id)).size,
    byCat.toilets_on_site?.length,
    'duplicate toilets_on_site ids',
  );
  for (const c of ['toilets', 'drinking_water', 'pharmacy']) assert(byCat[c]?.length > 0, `no ${c}`);
  const bern = byCat.toilets.filter((i) => inBox(i as LatLon, BERN)).length;
  assert(added.drinking_water > 300 && added.shower > 150 && byCat.toilets_on_site?.length > 2500 && bern > 100);
  const categories = sortObj(Object.entries(byCat)),
    counts = Object.fromEntries(Object.entries(categories).map(([c, l]) => [c, l.length]));
  const bytes = writeJson(OUT, {
    generated,
    source: 'OpenStreetMap contributors, Geofabrik extract',
    licence: 'ODbL',
    counts,
    categories,
  });
  console.log(
    counts,
    'secondary:',
    added,
    `total ${all.length} (${(bytes / 1e6).toFixed(1)} MB), Bern toilets ${bern}`,
  );
}
async function buildPlaces(rawArgs: string[]) {
  const args = [...rawArgs],
    cacheAt = args.indexOf('--cache'),
    CACHE = cacheAt >= 0 ? args.splice(cacheAt, 2)[1] : null;
  const { ch, OUT } = chOut(args, 'data/places/ch/osm-places.json.gz', 'data/places/places.json');
  const QUERIES = placeStatements(ch),
    started = Date.now(),
    box = ch ? CH : BERN,
    keepAmenity = amenityDeduper();
  const jobs = (ch ? CANTONS : [null]).flatMap((c) =>
    Object.entries(QUERIES).map(([k, statements]) => ({ id: `${c ?? 'bern'}-${k}`, canton: c, statements })),
  );
  const els = await osmFetch(jobs, CACHE, true);
  console.error(`${jobs.length} queries in ${((Date.now() - started) / 60000).toFixed(1)} min`);
  const slim = <T extends object>(o: T): T =>
    Object.fromEntries(Object.entries(o).filter(([, v]) => v != null && v !== '')) as T;
  const places: (R &
    LatLon & { id: string; group: PlaceGroup; category: string; name?: string | null; tagCount: number })[] = [];
  const amenities: (R & LatLon & { id: string; category: string })[] = [];
  const PLACE_TAGS =
    'name brand operator opening_hours wheelchair cuisine outdoor_seating takeaway delivery level internet_access wikidata description check_date';
  const EXTRA_TAGS =
    'name opening_hours fee access wheelchair operator level description changing_table covered backrest capacity check_date';
  let outside = 0;
  for (const [id, el] of els) {
    const t = el.tags ?? {},
      [lat, lon] = elXY(el);
    if (lat == null || lon == null) continue;
    if (!inBox({ lat, lon }, box)) {
      outside++;
      continue;
    }
    const a = osmAddress(t),
      { phone, website } = contact(t),
      pc = categorizePlace(t);
    if (pc && (t.name || UNNAMED_OK.has(pc[1]))) {
      const p: R = {
        id,
        lat: ch ? r6(lat) : lat,
        lon: ch ? r6(lon) : lon,
        group: pc[0],
        category: pc[1],
        ...(ch && { canton: el.canton }),
        address: a.address || null,
        street: a.street ?? null,
        housenumber: a.housenumber ?? null,
        postcode: a.postcode ?? null,
        city: a.city ?? null,
        phone: phone ?? t['contact:mobile'] ?? null,
        email: t.email ?? t['contact:email'] ?? null,
        website: website ?? t.url ?? null,
        wheelchair_description: t['wheelchair:description'] ?? null,
        toilets_wheelchair: t['toilets:wheelchair'] ?? null,
        diet: prefixed(t, 'diet:'),
        payment: prefixed(t, 'payment:'),
        ...pickTags(t, PLACE_TAGS),
        ...(!ch && { tags: stripTags(t, /^(source|note$|fixme$|FIXME$|created_by$)/) }),
      };
      places.push({ ...(ch ? slim(p) : p), tagCount: Object.keys(t).length } as any);
    }
    const ac = ch ? categorizeAmenity(t) : null;
    if (ac && !CH_BASIC.has(ac) && keepAmenity(ac, t.name, { lat, lon })) {
      amenities.push(
        slim({
          id,
          lat: r6(lat),
          lon: r6(lon),
          category: ac,
          canton: el.canton,
          address: a.address,
          website,
          phone,
          ...pickTags(t, EXTRA_TAGS),
        }),
      );
    }
  }
  const dropped = new Set<object>();
  for (const list of groupBy(
    places.filter((p) => p.name),
    (p) => `${p.category}|${p.name}`,
  ).values()) {
    if (list.length <= 1) continue;
    list.sort((a, b) => a.lat - b.lat);
    for (let x = 0; x < list.length; x++)
      for (let y = x + 1; y < list.length && list[y].lat - list[x].lat < 0.0003; y++) {
        const [p, q] = [list[x], list[y]];
        if (!dropped.has(p) && !dropped.has(q) && metres(p, q) <= 25) dropped.add(p.tagCount >= q.tagCount ? q : p);
      }
  }
  const kept = places.filter((p) => !dropped.has(p)).map(({ tagCount: _, ...p }) => p);
  const generated = new Date().toISOString(),
    groups = [...new Set(kept.map((p) => p.group))].sort();
  checkBox(kept, box);
  checkBox(amenities, box);
  if (!ch) {
    assert.ok(kept.length > 1000, `too few items: ${kept.length}`);
    const byGroup = Object.fromEntries(groups.map((g) => [g, countCat(kept.filter((p) => p.group === g))]));
    const out = {
      generated,
      source: 'OpenStreetMap contributors (ODbL), Geofabrik extract',
      bbox: BERN_BBOX,
      counts: byGroup,
      items: kept,
    };
    if (Buffer.byteLength(JSON.stringify(out)) > 15e6) {
      const totals = countCat(kept),
        big = Object.keys(totals).filter((c) => totals[c] > 1000);
      for (const i of kept) if (big.includes(i.category)) delete i.tags;
      console.log('over 15 MB: dropped tags for', big);
    }
    return void console.log(
      kept.length,
      'items,',
      dropped.size,
      'doubles dropped,',
      (writeJson(OUT, out) / 1e6).toFixed(1),
      'MB',
      byGroup,
    );
  }
  const cnt = (list: { category: string }[], c: string) => list.filter((i) => i.category === c).length;
  const chk = (list: { category: string }[], s: string) => {
    for (const [c, m] of Object.entries(kv(s, ' '))) assert(cnt(list, c) >= +m, `only ${cnt(list, c)} ${c}`);
  };
  chk(kept, 'restaurant:8000 cafe:2000 hotel:2000 bakery:1000 hairdresser:2000 school:2000 place_of_worship:3000');
  chk(amenities, 'bench:50000 bicycle_parking:8000 recycling:4000 post_box:3000 ev_charging:1000');
  const bern = readJson<{ items: { category: string }[] }>('data/places/places.json');
  for (const c of ['restaurant', 'cafe', 'hairdresser'])
    assert(
      kept.filter((p) => p.category === c && inBox(p, BERN)).length >= cnt(bern.items, c) * 0.8,
      `${c} count drop`,
    );
  const entries: [string, { category: string }[]][] = [
    ['amenities', amenities],
    ...groups.map((g): [string, { category: string }[]] => [g, kept.filter((p) => p.group === g)]),
  ];
  const sorted = sortObj(entries.map(([g, l]) => [g, { counts: countCat(l), items: l }]));
  const bytes = writeJson(OUT, {
    generated,
    source: 'OpenStreetMap contributors, Geofabrik extract',
    licence: 'ODbL',
    groups: sorted,
  });
  console.log(
    `outside ${outside}; places ${kept.length} (${dropped.size} doubles), amenities ${amenities.length}, ${(bytes / 1e6).toFixed(1)} MB:`,
    countCat(amenities),
  );
}
async function enrichAddresses(rawArgs: string[]) {
  const ch = rawArgs.includes('--ch'),
    rest = rawArgs.filter((a) => a !== '--ch'),
    FILL_M = 25,
    CHECK_M = 50,
    CELL = 50;
  const FILES = rest.length
    ? rest
    : ch
      ? ['data/places/ch/osm-amenities.json.gz', 'data/places/ch/official-ch.json', 'data/places/ch/toilets-ch.json']
      : ['data/places/places.json', 'data/places/amenities.json'];
  type Doc = { items?: R[]; categories?: Record<string, R[]> };
  const itemsOf = (d: Doc) => d.items ?? Object.values(d.categories!).flat();
  const normStreet = (s: string) =>
    s
      .normalize('NFC')
      .replace(/\s+\d+\s*[a-z]?$/i, '')
      .toLowerCase()
      .replace(/ß/g, 'ss')
      .replace(/str\.?(?=\s|$)/g, 'strasse')
      .replace(/[^\p{L}\p{N}]/gu, '');
  assert.ok(
    normStreet('Flughafenstr. ') === normStreet('Flughafenstrasse') &&
      normStreet('Rain 13') === normStreet('Rain') &&
      normStreet('Strasse 3a') === 'strasse' &&
      normStreet('Flughafenstrasse') !== normStreet('Flugplatzstrasse'),
  );
  const docs = FILES.map((file) => ({ file, doc: readJson<Doc>(file) })),
    wanted = new Set<string>();
  const cellOf = (e: number, n: number) => [Math.floor(e / CELL), Math.floor(n / CELL)];
  for (const { doc } of docs)
    for (const it of itemsOf(doc)) {
      if (ch && it.address != null && it.address_source !== 'derived:gwr') continue;
      const [gx, gy] = cellOf(...toLV95(it.lat, it.lon));
      for (let x = gx - 1; x <= gx + 1; x++) for (let y = gy - 1; y <= gy + 1; y++) wanted.add(`${x},${y}`);
    }
  const { addresses, total } = await readRegister((a) => wanted.has(cellOf(a.e, a.n).join(','))),
    grid = spatialGrid(addresses, CELL, (a) => [a.e, a.n]);
  console.log(`register: ${total} real addresses, ${addresses.length} near items`);
  const near = (lat: number, lon: number, r: number, [e, n] = toLV95(lat, lon)) =>
    grid
      .query(e, n, 1)
      .map((a) => [Math.hypot(a.e - e, a.n - n), a] as const)
      .filter(([d]) => d <= r)
      .sort((p, q) => p[0] - q[0]);
  let totals = { n: 0, before: 0, after: 0 };
  for (const { file, doc } of docs) {
    const items = itemsOf(doc),
      bern = !ch,
      mismatches: string[] = [],
      dists: number[] = [];
    const before = items.filter((i) => i.address != null && i.address_source !== 'derived:gwr').length;
    const dropKeys = bern
      ? ['address_source', 'address_distance_m', 'address_check', 'address_official']
      : ['address_source', 'address_distance_m'];
    let derived = 0,
      checked = 0;
    for (const it of items) {
      if (it.address_source === 'derived:gwr') {
        it.address = null;
        if (bern) for (const f of ['street', 'housenumber', 'postcode', 'city']) if (f in it) it[f] = null;
      }
      for (const k of dropKeys) delete it[k];
      const hits = near(it.lat, it.lon, bern ? CHECK_M : FILL_M);
      if (it.address) {
        const street = bern && (it.street ?? it.tags?.['addr:street'] ?? it.tags?.['addr:place']);
        if (!street || !hits.length) continue;
        checked++;
        if (!hits.some(([, a]) => normStreet(a.street) === normStreet(street))) {
          Object.assign(it, {
            address_check: 'street_mismatch',
            address_official: `${hits[0][1].street} ${hits[0][1].nr}, ${hits[0][1].zip}`,
          });
          mismatches.push(
            `${it.id} "${it.name}": OSM "${it.address}" -> register "${it.address_official}" (${hits[0][0].toFixed(0)} m)`,
          );
        }
      } else if (hits.length && hits[0][0] <= FILL_M) {
        const [d, a] = hits[0],
          [postcode, ...city] = a.zip.split(' '),
          dist = Math.round(d * 10) / 10;
        const patch = bern
          ? {
              address: `${a.street} ${a.nr}, ${a.zip}`,
              ...('street' in it && { street: a.street, housenumber: a.nr, postcode, city: city.join(' ') }),
            }
          : { address: `${a.street} ${a.nr}`, postcode, city: city.join(' ') };
        Object.assign(it, { ...patch, address_source: 'derived:gwr', address_distance_m: dist });
        derived++;
        dists.push(d);
      }
    }
    const fills = items.filter((i) => i.address_source === 'derived:gwr');
    assert.ok(fills.every((i) => i.address && i.address_distance_m <= FILL_M && (bern || /^\d{4}$/.test(i.postcode))));
    assert.ok(items.filter((i) => i.address_check).every((i) => i.address && i.address_official && !i.address_source));
    for (const it of fills.slice(0, 20)) {
      const [e, n] = toLV95(it.lat, it.lon),
        best = addresses.reduce((b, a) => Math.min(b, Math.hypot(a.e - e, a.n - n)), Infinity);
      assert.ok(Math.abs(best - it.address_distance_m) <= 0.05, `grid check ${it.id}`);
    }
    writeJson(file, doc);
    const med = dists.length ? quantile(dists, 0.5).toFixed(1) : '-',
      extra = bern ? `; checked ${checked}, mismatch ${mismatches.length}` : '';
    console.log(
      `${file}: ${items.length} items, address ${pct(before, items.length)} → ${pct(before + derived, items.length)} (+${derived}, median ${med} m)${extra}`,
    );
    for (const m of mismatches.slice(0, 10)) console.log('   ', m);
    totals = { n: totals.n + items.length, before: totals.before + before, after: totals.after + before + derived };
  }
  console.log(`total ${totals.n} items, address ${pct(totals.before, totals.n)} → ${pct(totals.after, totals.n)}`);
}
async function compareOfficialVsOsm(args: string[]) {
  const CACHE = 'data/raw/official-vs-osm',
    REPORT = opt('--report', '', args),
    UNIQUES = opt('--uniques', '', args);
  const OFFICIAL_CH = opt('--official', 'data/places/ch/official-ch.json', args),
    CH_BOX = '45.8,5.95,47.81,10.5';
  type Clause = { k: string; op: string; vals: string[]; re: RegExp | null };
  type KindDef = { box: 'ch' | 'bern'; statements: string[]; test: (t: OsmTags) => boolean; from?: string };
  const clauses = (box: 'ch' | 'bern', expr: string, from?: string): KindDef => {
    const qk = (k: string) => (k.includes(':') ? `"${k}"` : k);
    const groups = expr.split(',').map((g) =>
      g.split('&').map((a): Clause => {
        const m = a.match(/^([^=~]+)([=~])(.+)$/);
        return !m
          ? { k: a, op: '?', vals: [], re: null }
          : {
              k: m[1],
              op: m[2],
              vals: m[2] === '=' ? m[3].split('|') : [],
              re: m[2] === '~' ? new RegExp(m[3]) : null,
            };
      }),
    );
    const fmtC = (c: Clause) =>
      c.op === '?'
        ? `[${qk(c.k)}]`
        : c.op === '~'
          ? `[${qk(c.k)}~${c.re!.source}]`
          : c.vals.length === 1
            ? `[${qk(c.k)}=${c.vals[0]}]`
            : `[${qk(c.k)}~"^(${c.vals.join('|')})$"]`;
    const testC = (t: OsmTags, c: Clause) =>
      c.op === '?' ? Boolean(t[c.k]) : c.op === '~' ? c.re!.test(t[c.k] ?? '') : c.vals.includes(t[c.k]);
    return {
      box,
      from,
      statements: from ? [] : groups.map((g) => 'nwr' + g.map(fmtC).join('')),
      test: (t) => groups.some((g) => g.every((c) => testC(t, c))),
    };
  };
  const SPEC = [
    'toilets:ch:amenity=toilets aed:ch:emergency=defibrillator helipad:ch:aeroway=helipad|heliport assembly:ch:emergency=assembly_point wifi:ch:internet_access=wlan',
    'waiting:ch:amenity=waiting_room|shelter post_office:ch:amenity=post_office library:ch:amenity=library',
    'water:ch:amenity=drinking_water|fountain|water_point,man_made=water_tap|water_well hospital:ch:amenity=hospital|clinic,healthcare=hospital|clinic',
    'pharmacy:ch:amenity=pharmacy,healthcare=pharmacy shower:ch:amenity=shower,amenity=toilets&shower=yes tickets:ch:amenity=vending_machine&vending~ticket',
    'playground:bern:leisure=playground ice_rink:bern:leisure=ice_rink bike_repair:bern:amenity=bicycle_repair_station bike_rental:bern:amenity=bicycle_rental',
    'drinking:ch@water:amenity=drinking_water,amenity=fountain&drinking_water=yes,man_made=water_tap&drinking_water=yes bike_parking:bern:amenity=bicycle_parking',
    'taxi:bern:amenity=taxi car_sharing:bern:amenity=car_sharing recycling:bern:amenity=recycling charging:bern:amenity=charging_station parking:bern:amenity=parking',
    'school:bern:amenity=school|college|university kindergarten:bern:amenity=kindergarten|childcare elderly:bern:amenity=nursing_home|social_facility',
    'community:bern:amenity=community_centre market:bern:amenity=marketplace artwork:bern:tourism=artwork park:bern:leisure=park|garden',
    'cemetery:bern:landuse=cemetery,amenity=grave_yard pool:bern:leisure=swimming_pool|water_park,sport=swimming office:bern:amenity=townhall,office=government',
    'tourist_info:bern:tourism=information&information=office stop:bern:public_transport=platform|stop_position|station,highway=bus_stop,railway=tram_stop|station|halt',
    'disabled_parking:bern:amenity=parking_space&parking_space=disabled,amenity=parking&capacity:disabled',
  ].join(' ');
  const KINDS: Record<string, KindDef> = Object.fromEntries(
    SPEC.split(' ').map((s) => {
      const i1 = s.indexOf(':'),
        i2 = s.indexOf(':', i1 + 1),
        [box, from] = s.slice(i1 + 1, i2).split('@');
      return [s.slice(0, i1), clauses(box as 'ch' | 'bern', s.slice(i2 + 1), from)];
    }),
  );
  await osmQueries(
    Object.entries(KINDS)
      .filter(([, k]) => !k.from)
      .map(([id, k]) => ({ id, statements: k.statements, canton: null, bbox: k.box === 'ch' ? CH_BOX : BERN_BBOX })),
    CACHE,
  );
  interface Osm extends LatLon {
    id: string;
    t: OsmTags;
  }
  const makeIdx =
    <T extends LatLon>(items: T[], g = spatialGrid(items, 0.004, (p) => [p.lat, p.lon])) =>
    (p: LatLon, r: number) =>
      g
        .query(p.lat, p.lon, 1)
        .map((i): [T, number] => [i, metres(p, i)])
        .filter(([, d]) => d <= r)
        .sort((a, b) => a[1] - b[1]);
  const osmIdx: Record<string, ReturnType<typeof makeIdx<Osm>>> = {};
  const indexOf = (kind: string) =>
    (osmIdx[kind] ??= makeIdx(
      readJson<R[]>(`${CACHE}/${KINDS[kind].from ?? kind}.json.gz`)
        .map((e) => ({ id: `${e.type}/${e.id}`, lat: elXY(e)[0], lon: elXY(e)[1], t: e.tags ?? {} }))
        .filter((e) => e.lat != null && KINDS[kind].test(e.t)),
    ));
  type KindOf = [string, number, string?];
  const parseKinds = (parts: string[]): Record<string, KindOf> =>
    Object.fromEntries(
      parts
        .join(' ')
        .split(' ')
        .flatMap((x) => {
          const p = x.split(':'),
            [cs, k, r, w] = /^\d+$/.test(p[1]) ? [p[0], p[0], p[1], p[2]] : p;
          return cs.split(',').map((c) => [c, [k, +r, w] as KindOf]);
        }),
    );
  const KIND_OF = parseKinds([
    'toilets:30 shower:30 drinking_water:drinking:30:water fountain:water:30 aed:30 hospital,emergency_department:hospital:150 hospital_helipad:helipad:100',
    'emergency_meeting_point:assembly:30 wifi:100 ticket_machine:tickets:50 waiting_room:waiting:100 pharmacy:75 post_office:75 library:75',
  ]);
  const BERN_KIND_OF = {
    ...Object.fromEntries(['hospital', 'aed', 'wifi', 'ticket_machine', 'waiting_room'].map((k) => [k, KIND_OF[k]])),
    ...parseKinds([
      'playground:100 swimming_pool:pool:100 ice_rink:100 bicycle_pump:bike_repair:30 bicycle_rental,bike_share:bike_rental:30 bicycle_parking:bike_parking:30',
      'bicycle_station:bike_parking:100 taxi:30 car_sharing:30 recycling:30 ev_parking:charging:30 disabled_parking:30 parking_garage:parking:100 public_art:artwork:30',
      'cemetery:100 park:100 school,secondary_school,vocational_school,university:school:100 kindergarten,childcare:kindergarten:100 elderly_care:elderly:100',
      'community_centre:community:100 tourist_info:100 market:100 transit_stop:stop:30 railway_station:stop:100 city_office,cantonal_office,federal_office:office:100',
    ]),
  };
  const has =
    (...ks: string[]) =>
    (t: OsmTags) =>
      ks.some((k) => t[k] != null && t[k] !== '');
  type Attr = [string, (o: R) => boolean, (t: OsmTags) => boolean];
  const COMMON: Attr[] = [
    ['opening_hours', (o) => Boolean(o.opening_hours), has('opening_hours')],
    [
      'wheelchair',
      (o) => Boolean(o.wheelchair ?? o.wheelchair_or_accessibility),
      has('wheelchair', 'toilets:wheelchair'),
    ],
    ['phone', (o) => Boolean(o.phone), has('phone', 'contact:phone')],
    ['website', (o) => Boolean(o.website), has('website', 'contact:website', 'url')],
  ];
  const ATTRS: Record<string, Attr[]> = {
    toilets: [
      ...COMMON.slice(0, 2),
      ['fee', (o) => Boolean(o.fee), has('fee', 'charge', 'fee:conditional')],
      [
        'eurokey',
        (o) => o.props?.eurokey === true || o.props?.EUROKEY_resolved === 'Ja' || /eurokey/i.test(String(o.fee ?? '')),
        (t) =>
          t.centralkey === 'eurokey' ||
          t.access === 'centralkey' ||
          /eurokey/i.test(`${t['toilets:access'] ?? ''}${t.fee ?? ''}${t.note ?? ''}${t.description ?? ''}`),
      ],
    ],
    shower: [...COMMON.slice(0, 2), ['fee', (o) => Boolean(o.fee), has('fee', 'charge')]],
    water: [
      COMMON[0],
      [
        'drinkable',
        (o) => o.category === 'drinking_water',
        (t) => t.amenity === 'drinking_water' || ['yes', 'conditional'].includes(t.drinking_water),
      ],
      [
        'season/shut-off status',
        (o) => Boolean(o.opening_hours),
        has('opening_hours', 'seasonal', 'disused', 'operational_status'),
      ],
    ],
    aed: [
      COMMON[0],
      [
        '24h access',
        (o) => /^(24\s?h|24\/7|24\/365|24 std)/i.test(String(o.opening_hours ?? '')) || o.props?.H24 === 'OUI',
        (t) => /24\/7/.test(t.opening_hours ?? ''),
      ],
    ],
    hospital: [
      ...COMMON,
      [
        'emergency',
        (o) => o.category === 'emergency_department' || o.props?.emergency_department === true,
        has('emergency'),
      ],
    ],
  };
  const SHOWN = new Set(
    'toilets drinking_water aed ticket_machine waiting_room wifi pharmacy post_office library'.split(' '),
  );
  type Row = {
    source: string;
    items: number;
    hidden: number;
    at30: number;
    unique30: number;
    relaxed: number;
    uniqueR: number;
    unique250: number;
    gains: Record<string, number>;
    gainItems: number;
    uniques: R[];
    kinds: string;
  };
  const measure = (items: R[], kindOf: Record<string, KindOf>, shown: Set<string> | null): Row[] =>
    [...groupBy(items, (o) => o.source)].flatMap(([source, list]) => {
      const row: Row = {
        source,
        items: list.length,
        hidden: 0,
        at30: 0,
        unique30: 0,
        relaxed: 0,
        uniqueR: 0,
        unique250: 0,
        gains: {},
        gainItems: 0,
        uniques: [],
        kinds: '',
      };
      const cats = new Set<string>(),
        hiddenCats = new Set<string>();
      const genPhone = new Set(list.map((o) => o.phone).filter(Boolean)).size <= 3,
        genWeb = new Set(list.map((o) => o.website).filter(Boolean)).size <= 3;
      for (const o of list) {
        const k = kindOf[o.category];
        if (!k) continue;
        if (shown && !shown.has(o.category)) {
          row.hidden++;
          hiddenCats.add(`${o.category}*`);
          continue;
        }
        cats.add(o.category);
        const [kind, baseR, wide] = k,
          rad = (row.relaxed = source === 'atlas.toilet' ? 100 : baseR),
          near = indexOf(kind)(o as LatLon, rad);
        row[near.some(([, d]) => d <= 30) ? 'at30' : 'unique30']++;
        if (!indexOf(wide ?? kind)(o as LatLon, 250).length) row.unique250++;
        if (!near.length) {
          row.uniqueR++;
          row.uniques.push(o);
        } else {
          const gained = (ATTRS[kind === 'drinking' ? 'water' : kind] ?? COMMON).filter(
            ([name, offFn, osmFn]) =>
              offFn(o) &&
              !near.some(([e]) => osmFn(e.t)) &&
              !(name === 'phone' && genPhone) &&
              !(name === 'website' && genWeb),
          );
          for (const [name] of gained) row.gains[name] = (row.gains[name] ?? 0) + 1;
          if (gained.length) row.gainItems++;
        }
      }
      row.kinds = [...cats, ...hiddenCats].join('+');
      return cats.size || row.hidden ? [row] : [];
    });
  const chDoc = readJson<{ generated: string; items: R[] }>(OFFICIAL_CH),
    bernDoc = readJson<{ generated: string; items: R[] }>('data/places/official-places.json');
  const chRows = measure(chDoc.items, KIND_OF, SHOWN),
    bernRows = args.includes('--ch-only') ? [] : measure(bernDoc.items, BERN_KIND_OF, null);
  const bySource = groupBy(
    chDoc.items.filter((o) => KIND_OF[o.category]),
    (o) => o.source,
  );
  const srcIdx = new Map([...bySource].map(([s, l]) => [s, makeIdx(l as (R & LatLon)[])]));
  const overlaps = [...bySource].flatMap(([a, la]) =>
    la.length < 5
      ? []
      : [...bySource.keys()]
          .filter((b) => b !== a)
          .flatMap((b) => {
            const k = la.filter((o) =>
              srcIdx.get(b)!(o as LatLon, KIND_OF[o.category][1]).some(
                ([e]) => KIND_OF[o.category][0] === KIND_OF[e.category][0],
              ),
            ).length;
            const rad = Math.max(...la.map((o) => KIND_OF[o.category][1]));
            return k / la.length >= 0.9
              ? [`- ${a} (${la.length}) → ${b}: ${k} (${((k / la.length) * 100).toFixed(0)} %), radius ${rad} m`]
              : [];
          }),
  );
  const bernInCh =
    'kantonbern.aedsto_aedsto:kantonbern.aed sbb.wifistation sbb.billetautomat sbb.haltestelle-wartehallen kantonbern.spital_spitklin:kantonbern.spital'
      .split(' ')
      .map((p) => {
        const [a, b = a] = p.split(':'),
          la = bernDoc.items.filter((o) => o.source === a);
        const idx = makeIdx(chDoc.items.filter((o) => o.source === b) as (R & LatLon)[]),
          n = la.filter((o) => idx(o as LatLon, 30).length).length;
        return `- data/places/official-places.json ${a} (${la.length}) in data/places/ch/official-ch.json ${b}: ${n} within 30 m`;
      });
  const lines = [`official-ch.json of ${chDoc.generated}, official-places.json of ${bernDoc.generated}`];
  const table = (title: string, rows: Row[]) =>
    lines.push(
      `\n### ${title}\n`,
      '| source | kind | items | not on map | OSM <=30m | unique @30m | unique @app radius | no OSM <=250m | attributes OSM lacks | items gaining |',
      '|---|---|---:|---:|---:|---:|---:|---:|---|---:|',
      ...rows
        .sort((a, b) => (a.source < b.source ? -1 : 1))
        .map(
          (r) =>
            `| ${r.source} | ${r.kinds} | ${r.items} | ${r.hidden} | ${r.at30} | ${r.unique30} | ${r.uniqueR} (@${r.relaxed} m) | ${r.unique250} | ` +
            `${
              Object.entries(r.gains)
                .map(([k, v]) => `${k} ${v}`)
                .join(', ') || 'none'
            } | ${r.gainItems} |`,
        ),
    );
  table('Switzerland-wide lists', chRows);
  if (bernRows.length) table('Bern lists (Bern box)', bernRows);
  const text = [
    ...lines,
    '\n### Official overlap (>= 90 %)\n',
    ...overlaps,
    '\n### Bern lists in CH lists\n',
    ...bernInCh,
  ].join('\n');
  console.log(text);
  if (REPORT) fs.writeFileSync(REPORT, text);
  if (UNIQUES) {
    fs.mkdirSync(UNIQUES, { recursive: true });
    for (const r of [...chRows, ...bernRows])
      if (r.uniques.length)
        fs.writeFileSync(
          `${UNIQUES}/${r.source.replace(/[^\w.-]/g, '_')}.tsv`,
          r.uniques.map((o) => [o.id, o.lat, o.lon, o.name, o.address, o.opening_hours].join('\t')).join('\n'),
        );
  }
}
