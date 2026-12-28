// Merges toilet sources into data/places/toilets.json (Bern) or data/places/ch/toilets-ch.json (--ch), docs/places-data.md#toilets.
// Usage: node tools/build-toilets.mts [--ch] [out]
import assert from 'node:assert/strict';
import fs from 'node:fs';
import {
  BERN,
  BERN_BBOX,
  CH_WIDE,
  atlasCsv,
  checkBox,
  feeStatus,
  inBox,
  kv,
  lv95ToWgs,
  metres as metresK,
  pct,
  pickTags,
  readCsv,
  readJson,
  readRegister,
  sum,
  todayIso,
  writeJson,
  type LatLon,
  type R,
} from './lib.mts';

const ch = process.argv.includes('--ch'),
  BERN_FILE = 'data/places/toilets.json';
const OUT = process.argv.slice(2).find((a) => a !== '--ch') ?? (ch ? 'data/places/ch/toilets-ch.json' : BERN_FILE);
const metres = (a: LatLon, b: LatLon) => metresK(a, b, 111195),
  nn = <T,>(v: T) => (v == null || v === '' || v === 'unknown' ? null : v);
const pc = (k: number, n: number) => pct(k, n, 0),
  pick = (src: R, keys: readonly string[]) => pickTags(src, keys, nn);
const mkRec = (fields: readonly string[], id: string, lat: number, lon: number, extra: R): R => ({
  id,
  lat,
  lon,
  ...Object.fromEntries(fields.map((f) => [f, null])),
  ...extra,
});
const sharing = (generic: string, skip = new Set(generic.split(' '))) => {
  const toks = (s: string | null | undefined) =>
    (s ?? '')
      .toLowerCase()
      .split(/[^\p{L}]+/u)
      .filter((w) => w.length >= 4 && !skip.has(w))
      .map((w) => w.normalize('NFD').replace(/\p{M}|h/gu, ''));
  return (a: string | null | undefined, b: string | null | undefined, tb = toks(b)) =>
    toks(a).some((w) => tb.some((v) => v.startsWith(w.slice(0, 5)) || w.startsWith(v.slice(0, 5))));
};
const NETTE_NOTE =
  "Nette Toilette (Stadt Bern): free to use without buying anything, during the business's opening hours";
const ATLAS_WC = kv('YES:yes|NO:no|PARTIALLY:limited'),
  ATLAS_POS_NOTE = 'position is the station centre (ATLAS has no toilet coordinates)';
const checkCases = <T, U>(fn: (x: T) => U, cases: readonly (readonly [T, U])[]) => {
  for (const [x, want] of cases) assert.equal(fn(x), want, String(x));
};
const srcMeta = (key: string, name: string, licence: string | null, count: number, url?: string) => ({
  key,
  name,
  ...(url && { url }),
  licence,
  count,
});
function absorbRec(
  it: R,
  rec: R,
  d: number,
  src: string,
  fields: string[],
  o: {
    addr?: string[];
    officialWins?: boolean;
    wins?: Set<string>;
    conflicts?: Set<string>;
    distAll?: boolean;
  },
) {
  const addrSet = new Set(o.addr ?? []),
    stated = (x: R) => x.address != null && x.address_source == null;
  if (o.addr && rec.address != null && (it.address == null || (!stated(it) && stated(rec))))
    for (const f of o.addr) it[f] = rec[f];
  let nConflicts = 0;
  for (const f of fields) {
    if (rec[f] == null || addrSet.has(f)) continue;
    if (it[f] == null) it[f] = rec[f];
    else if (
      rec[f] !== it[f] &&
      !(o.addr && f.includes('wheelchair') && [rec[f], it[f]].every((v) => v === 'yes' || v === 'designated'))
    ) {
      if (o.conflicts ? o.conflicts.has(f) : f.includes('wheelchair')) {
        it.notes.push(`${o.officialWins ? 'OSM' : src} says ${f}=${o.officialWins ? it[f] : rec[f]}`);
        nConflicts++;
      }
      if (o.officialWins && o.wins?.has(f)) it[f] = rec[f];
    }
  }
  if (o.officialWins && rec.paid != null) it.price = rec.price;
  it.sources.push(...(rec.sources as string[]).map((s, k) => (o.distAll || k === 0 ? `${s} (${d.toFixed(0)} m)` : s)));
  it.notes.push(...rec.notes);
  return nConflicts;
}
if (!ch) await bern();
else chWide();
async function bern() {
  const FIELDS =
    'name address access wheelchair toilets_wheelchair eurokey changing_table fee opening_hours unisex operator level check_date'.split(
      ' ',
    );
  const NETTE_URL =
    'https://www.bern.ch/mediencenter/medienmitteilungen/aktuell_ptk/nette-toiletten-gehoeren-definitiv-zu-bern-1/dokumente/flyer-nette-toilette.pdf';
  const NETTE = [
    'Bar-Club Propeller Bar|Aarbergergasse|30',
    'Restaurant Schmiedstube|Schmiedenplatz|5',
    'Hotel Nydeck – Junkere Bar|Gerechtigkeitsgasse|1',
    'Ristorante Santa Lucia|Bärenplatz|7',
    'The Beef Steakhouse & Bar|Kramgasse|74',
    'Confiserie Monnier|Schauplatzgasse|26',
    'Restaurationsbetriebe Reitschule|Neubrückstrasse|8',
    'Restaurant Mülirad|Gerberngasse|4',
    'Hotel-Restaurant National|Hirschengraben|24',
    'Restaurant Brésil|Bollwerk|15',
    'Restaurant Brasserie Ringgenberg|Kornhausplatz|19',
    'Café Tscharni|Waldmannstrasse|17',
  ].map((s) => s.split('|') as [string, string, string]);
  const norm = (s: string | null | undefined) =>
    (s ?? '')
      .normalize('NFC')
      .toLowerCase()
      .replace(/ß/g, 'ss')
      .replace(/[^\p{L}\p{N}]/gu, '');
  const sharesName = sharing(
    'restaurant ristorante hotel bar cafe café club the und brasserie confiserie steakhouse betriebe',
  );
  assert.ok(
    sharesName('Restaurant Mülirad', 'Restaurant Mühlirad') && !sharesName('Restaurant Brésil', 'Restaurant Kramer'),
  );
  const osm = readJson<{ items: R[] }>('data/places/amenities.json').items.filter((i) => i.category === 'toilets');
  const items: R[] = osm.map((t) =>
    mkRec(FIELDS, t.id, t.lat, t.lon, {
      ...pickTags(t, FIELDS),
      toilets_wheelchair: t.toilets_wheelchair ?? t.wheelchair,
      eurokey: t.tags?.centralkey === 'eurokey' ? 'yes' : null,
      check_date: t.check_date ?? t.tags?.['check_date:wheelchair'] ?? null,
      sources: [`osm:${t.id}`],
      notes: [t.description, t.tags?.['description:de']].filter(Boolean),
    }),
  );
  const before = {
    wheel: items.filter((i) => i.toilets_wheelchair != null).length,
    oh: items.filter((i) => i.opening_hours != null).length,
    n: items.length,
  };
  const stats = { atlas: 0, nette: 0, matched: { atlas: 0, nette: 0 }, nette_place: 0, conflicts: 0 };
  function merge(rec: R, src: 'atlas' | 'nette', radius = 30) {
    const hit = items
      .filter((i) => !(i.sources as string[]).some((s) => s.startsWith(src + ':')))
      .map((i): [number, R] => [metres(i as LatLon, rec as LatLon), i])
      .filter(([d]) => d <= radius)
      .sort((a, b) => a[0] - b[0])[0];
    if (!hit) return !items.push(rec);
    stats.matched[src]++;
    stats.conflicts += absorbRec(hit[1], rec, hit[0], src, FIELDS, { distAll: true });
    return true;
  }
  const sp = new Map(readCsv(await atlasCsv('service-point.csv')).map((r) => [r.sloid, r])),
    today = todayIso();
  for (const r of readCsv(await atlasCsv('actual-date-toilet.csv'))) {
    const p = sp.get(r.parentSloidServicePoint),
      pos = p && { lat: +p.wgs84North, lon: +p.wgs84East };
    if (!pos || r.validTo < today || r.validFrom > today || !inBox(pos, BERN)) continue;
    stats.atlas++;
    const rec = mkRec(FIELDS, `atlas/${r.sloid}`, pos.lat, pos.lon, {
      name: `${p.designationOfficial} – ${r.designation}`,
      toilets_wheelchair: ATLAS_WC[r.wheelchairToilet] ?? null,
      operator: p.businessOrganisationDescriptionDe || null,
      sources: [`atlas:${r.sloid}`],
      notes: [r.additionalInformation].filter(Boolean),
    });
    if (!merge(rec, 'atlas', 100)) rec.notes.unshift(ATLAS_POS_NOTE);
  }
  const wanted = new Set(NETTE.map(([, street, nr]) => `${norm(street)}|${nr}`));
  const reg = new Map(
    (await readRegister((a) => a.zip.endsWith(' Bern') && wanted.has(`${norm(a.street)}|${a.nr}`))).addresses.map(
      (a) => [`${norm(a.street)}|${a.nr}`, a],
    ),
  );
  const places = readJson<{ items: R[] }>('data/places/places.json').items;
  NETTE.forEach(([name, street, nr], k) => {
    const a = reg.get(`${norm(street)}|${nr}`);
    assert.ok(a, `Nette Toilette address not in register: ${street} ${nr}`);
    const [lon, lat] = lv95ToWgs(a.e, a.n),
      pos = { lat, lon };
    const rec = mkRec(FIELDS, `nette/${k + 1}`, lat, lon, {
      name,
      address: `${a.street} ${a.nr}, ${a.zip}`,
      access: 'yes',
      fee: 'no',
      operator: name,
      sources: [`nette:${k + 1}`],
      notes: [NETTE_NOTE],
    });
    const place = places
      .filter((p) => metres(p as LatLon, pos) <= 30 && sharesName(p.name, name))
      .sort((p, q) => metres(p as LatLon, pos) - metres(q as LatLon, pos))[0];
    if (place) {
      Object.assign(rec, {
        wheelchair: place.wheelchair,
        toilets_wheelchair: place.toilets_wheelchair,
        opening_hours: place.opening_hours,
      });
      rec.sources.push(`osm-place:${place.id}`);
      stats.nette_place++;
    }
    stats.nette++;
    merge(rec, 'nette');
  });
  checkBox(items as (LatLon & { id: string })[], BERN);
  assert.ok(
    items.every((i) => i.sources.length) && osm.length > 100 && stats.atlas > 0 && stats.nette === NETTE.length,
  );
  assert.equal(items.length, osm.length + stats.atlas + stats.nette - stats.matched.atlas - stats.matched.nette);
  writeJson(OUT, {
    generated: new Date().toISOString(),
    bbox: BERN_BBOX,
    sources: [
      srcMeta('osm', 'OpenStreetMap amenity=toilets', 'ODbL 1.0', osm.length, 'https://www.openstreetmap.org'),
      srcMeta(
        'atlas',
        'ATLAS toilets (BAV/SBB) via opentransportdata.swiss',
        'opentransportdata.swiss terms of use (free, attribution)',
        stats.atlas,
        'https://opentransportdata.swiss/de/dataset/toilet-v2',
      ),
      srcMeta(
        'nette',
        'Stadt Bern, Nette Toilette flyer (2018)',
        'public city information (facts)',
        stats.nette,
        NETTE_URL,
      ),
    ],
    items: items.map((i) =>
      ((pick: (k: string[]) => ReturnType<typeof pickTags>) => ({
        id: i.id,
        lat: +i.lat.toFixed(6),
        lon: +i.lon.toFixed(6),
        ...pick(FIELDS.slice(0, 3)),
        sources: i.sources,
        ...pick(FIELDS.slice(3)),
        notes: i.notes.length ? i.notes.join('; ') : null,
      }))((k) => pickTags(i, k, (v) => (v === 'unknown' ? null : (v ?? null)))),
    ),
  });
  const wA = pc(items.filter((i) => i.toilets_wheelchair != null).length, items.length),
    oA = pc(items.filter((i) => i.opening_hours != null).length, items.length);
  console.log(
    `osm ${osm.length}, atlas ${stats.atlas} (${stats.matched.atlas}), nette ${stats.nette} (${stats.matched.nette}, places ${stats.nette_place}); ` +
      `merged ${items.length}, conflicts ${stats.conflicts}; wheel ${pc(before.wheel, before.n)} -> ${wA}; oh ${pc(before.oh, before.n)} -> ${oA}; wrote ${OUT}`,
  );
}
function chWide() {
  const ADDR = ['address', 'postcode', 'city', 'address_source', 'address_distance_m'];
  const FIELDS = [
    'name',
    ...ADDR,
    ...'canton access paid price wheelchair toilets_wheelchair eurokey changing_table unisex opening_hours operator level check_date'.split(
      ' ',
    ),
  ];
  for (const f of ['data/places/ch/osm-amenities.json.gz', 'data/places/ch/official-ch.json', BERN_FILE])
    assert.ok(fs.existsSync(f), `missing ${f}`);
  const sharesName = sharing(
    'restaurant ristorante hotel toilette toiletten toilettes bahnhof station public publique publics öffentliche',
  );
  const paidOf = (t: string | null | undefined) => (t ? feeStatus(t, true) : null),
    num = (s: string) => +s.replace(',', '.');
  function priceOf(t: string | null | undefined) {
    if (!t) return null;
    let m =
      t.match(/(?:CHF|SFr\.?|Fr\.?)\s*(\d+(?:[.,]\d+)?)/i) ??
      t.match(/(\d+(?:[.,]\d+)?)\s*(?:CHF|Fr\.|Franken|\.[-–])/i) ??
      t.match(/^\s*(\d+(?:[.,]\d+)?)\s*$/);
    if (m) return `CHF ${num(m[1]).toFixed(2)}`;
    if ((m = t.match(/(\d+)\s*Rp\.?/i))) return `CHF ${(num(m[1]) / 100).toFixed(2)}`;
    return (m = t.match(/(\d+(?:[.,]\d+)?)\s*(?:EUR|€|Euro)|(?:EUR|€)\s*(\d+(?:[.,]\d+)?)/i))
      ? `EUR ${num(m[1] ?? m[2]).toFixed(2)}`
      : null;
  }
  checkCases(paidOf, [
    ['Gebührenfrei', 'free'],
    ['kostenlos', 'free'],
    ['kostenpflichtig', 'paid'],
    ['Behinderten-WC Fr. 1.-- oder Eurokey, Multifunktions-WC gratis', 'mixed'],
    [
      'Rollstuhlgängiges-WC: CHF 1.-- / 1 Euro (Kreditkartenzahlung möglich) oder kostenlos mit Eurokey. Multifunktions-WC: kostenlos.',
      'mixed',
    ],
    ['Gebührenfrei. Behinderten-WC mit Eurokey oder Fr. 1.--.', 'mixed'],
    ['06:00-22:00 Gratis. Nachts 1.- oder Eurokey', 'mixed'],
    ['Gratuit de 8h à 20h, payant de 20h à 8h', 'mixed'],
    ['Gebührenfrei, Behinderten-WC nur mit Eurokey', 'free'],
    ['Fr. 1.-, Eurokey Gratis', 'paid'],
    ['Fr. 1.-, mit Eurokey gratis', 'paid'],
    ['Gebühr Fr. 1.--. Pissoir gratis.', 'paid'],
    ['Geöffnet 24h. Behinderten-WC ohne Eurokey von 06.00-22.00 Uhr.', null],
  ]);
  checkCases(priceOf, [
    ['Fr. 1.--', 'CHF 1.00'],
    ['1 Franken', 'CHF 1.00'],
    ['Nachts 1.- oder Eurokey', 'CHF 1.00'],
    ['0,5 CHF', 'CHF 0.50'],
    ['1EUR / 1CHF', 'CHF 1.00'],
    ['1.50 CHf', 'CHF 1.50'],
    ['0.5', 'CHF 0.50'],
    ['1 EUR', 'EUR 1.00'],
    ['50 Rp.', 'CHF 0.50'],
    ['Fr. 1/Eurokey', 'CHF 1.00'],
    ['Gebührenfrei', null],
    ['06:00-22:00 Gratis', null],
  ]);
  assert.ok(sharesName('Bahnhof Wattwil', 'WC Bahnhof Wattwil') && !sharesName('Bahnhof Baar', 'Bahnhof Zug'));
  const OFFICIAL_WINS = new Set(['paid', 'price', 'wheelchair', 'toilets_wheelchair', 'eurokey']),
    NOTE_CONFLICT = new Set(['paid', 'wheelchair', 'toilets_wheelchair']);
  const bern = readJson<{ items: R[] }>(BERN_FILE).items,
    bernEurokey = new Set(bern.filter((i) => i.eurokey === 'yes').map((i) => i.id));
  const { toilets: osm, toilets_on_site: sites } = readJson<{ categories: { toilets: R[]; toilets_on_site?: R[] } }>(
    'data/places/ch/osm-amenities.json.gz',
  ).categories;
  assert.ok(sites?.length, 'data/places/ch/osm-amenities.json.gz has no toilets_on_site');
  const OSM_COPY =
    'name address postcode city canton access wheelchair changing_table unisex opening_hours operator level check_date address_source address_distance_m'.split(
      ' ',
    );
  const items: R[] = osm.map((t) => {
    const paid = t.fee === 'donation' ? 'free' : nn(t.paid);
    return mkRec(FIELDS, t.id, t.lat, t.lon, {
      ...pick(t, OSM_COPY),
      paid,
      price: paid === 'paid' ? priceOf(t.charge) : null,
      toilets_wheelchair: nn(t.toilets_wheelchair) ?? nn(t.wheelchair),
      eurokey: bernEurokey.has(t.id) || t.access === 'centralkey' ? 'yes' : null,
      sources: [`osm:${t.id}`],
      notes: [
        t.fee === 'donation' && 'OSM fee=donation',
        t.fee_conditional && `OSM fee:conditional=${t.fee_conditional}`,
        t.charge && !priceOf(t.charge) && `OSM charge=${t.charge}`,
        t.charge && /customers/i.test(t.charge) && `OSM charge=${t.charge}`,
      ].filter(Boolean),
    });
  });
  const osmById = new Map(items.map((i) => [i.id, i]));
  const officialDoc = readJson<{ sources: { key: string; licence?: string }[]; items: R[] }>(
    'data/places/ch/official-ch.json',
  );
  const offRecs: R[] = officialDoc.items
    .filter((i) => i.category === 'toilets' && !/keine toiletten/i.test(i.name))
    .map((o) => {
      const p = o.props ?? {},
        atlas = o.source === 'atlas.toilet';
      const nette = p.ART_resolved === 'Nette Toilette' || /nette toilette/i.test(p.typ ?? ''),
        paid = paidOf(o.fee) ?? (nette ? 'free' : null);
      return mkRec(FIELDS, o.id, o.lat, o.lon, {
        ...pick(o, ADDR),
        name: o.name,
        canton: o.canton,
        access: atlas ? null : 'yes',
        paid,
        price: paid === 'paid' || paid === 'mixed' ? priceOf(o.fee) : null,
        wheelchair: atlas ? null : o.wheelchair,
        toilets_wheelchair: o.wheelchair,
        opening_hours: o.opening_hours,
        operator: atlas ? (p.operator ?? null) : null,
        eurokey: p.eurokey === true || p.EUROKEY_resolved === 'Ja' || /eurokey/i.test(o.fee ?? '') ? 'yes' : null,
        sources: [o.id],
        atlas,
        station: atlas ? o.name.split(' – ')[0] : null,
        notes: [
          o.fee && !/^(gebührenfrei|kostenlos|kostenpflichtig)\.?$/i.test(o.fee) && `fee (${o.source}): ${o.fee}`,
          nette && "Nette Toilette: free to use without buying anything, during the business's opening hours",
          atlas && p.additionalInformation,
        ].filter(Boolean),
      });
    });
  const netteRecs: R[] = bern
    .filter((i) => (i.sources as string[]).some((s) => s.startsWith('nette:')))
    .map((i) => {
      const id = `nette/${(i.sources as string[]).find((s) => s.startsWith('nette:'))!.match(/nette:(\d+)/)![1]}`;
      return mkRec(FIELDS, id, i.lat, i.lon, {
        ...pick(i, FIELDS),
        osmId: i.id.startsWith('nette/') ? null : i.id,
        canton: 'BE',
        paid: 'free',
        price: null,
        address: i.address?.replace(/, \d{4} .*$/, '') ?? null,
        postcode: i.address?.match(/, (\d{4}) /)?.[1] ?? null,
        city: i.address?.match(/, \d{4} (.*)$/)?.[1] ?? null,
        address_source: null,
        address_distance_m: null,
        sources: [id, ...(i.sources as string[]).filter((s) => s.startsWith('osm-place:'))],
        notes: [NETTE_NOTE],
      });
    });
  const stats = { matched: {} as Record<string, number>, conflicts: 0 };
  const absorb = (it: R, rec: R, d: number, src: string, officialWins: boolean) => {
    stats.matched[src] = (stats.matched[src] ?? 0) + 1;
    stats.conflicts += absorbRec(it, rec, d, src, FIELDS, {
      addr: ADDR,
      officialWins,
      wins: OFFICIAL_WINS,
      conflicts: NOTE_CONFLICT,
    });
  };
  function matchAll(
    recs: R[],
    radius: number,
    score: (r: R, o: R, d: number) => number,
    src: string,
    officialWins: boolean,
  ) {
    const pairs = recs
      .flatMap((r) =>
        osm
          .map((o) => [metres(r as LatLon, o as LatLon), o] as const)
          .filter(([d]) => d <= radius)
          .map(([d, o]) => [score(r, osmById.get(o.id)!, d), d, r, osmById.get(o.id)!] as [number, number, R, R]),
      )
      .sort((a, b) => a[0] - b[0]);
    const usedR = new Set<R>(),
      usedO = new Set<R>();
    for (const [, d, r, o] of pairs) {
      if (usedR.has(r) || usedO.has(o)) continue;
      usedR.add(r);
      usedO.add(o);
      absorb(o, r, d, src, officialWins);
    }
    return recs.filter((r) => !usedR.has(r));
  }
  const city = offRecs.filter((r) => !r.atlas),
    atlas = offRecs.filter((r) => r.atlas);
  const STATIONY =
    /bahnhof|\bbf\b|station|gare|stazione|sbb|cff|ffs|bls|rhb|sob|\bzb\b|mgb|bahn|perron|gleis|quai|binario|unterführung/i;
  const unCity = matchAll(city, 30, (_r, _o, d) => d, 'official', true);
  const unAtlas = matchAll(
    atlas,
    100,
    (r, o, d) =>
      d -
      (STATIONY.test(`${o.name ?? ''} ${o.operator ?? ''}`) || sharesName(o.name, r.station) || o.level != null
        ? 50
        : 0),
    'atlas',
    false,
  );
  for (const r of unAtlas) r.notes.unshift(ATLAS_POS_NOTE);
  const netteById = netteRecs.filter((r) => r.osmId && osmById.has(r.osmId));
  for (const r of netteById)
    absorb(osmById.get(r.osmId)!, r, metres(r as LatLon, osmById.get(r.osmId)! as LatLon), 'nette', true);
  items.push(
    ...unCity,
    ...unAtlas,
    ...matchAll(
      netteRecs.filter((r) => !netteById.includes(r)),
      30,
      (_r, _o, d) => d,
      'nette',
      true,
    ),
  );
  const PUBLIC_HOST = new RegExp(
    '^(tourism=(wilderness_hut|picnic_site|viewpoint|information)|amenity=(parking|townhall|library|community_centre|shelter|public_bath|marketplace|bbq)' +
      '|leisure=(bathing_place|park|beach_resort|playground|nature_reserve)|highway=rest_area|aerialway=.*|railway=.*|building=(toilets|train_station|transportation))$',
  );
  const ACCESS_MAP: Record<string, string | null> = {
    yes: null,
    public: null,
    kunde: 'customers',
    kunden: 'customers',
    client: 'customers',
    clients: 'customers',
    guests: 'customers',
    restricted: 'permit',
    closed: 'no',
  };
  const VALID_ACC = /^(customers|private|permit|permissive|no|key|centralkey|wheelchair|employees|military)$/;
  function siteAccess(s: { host: string | null; name?: string | null; access?: string | null }) {
    const a = s.access?.trim().toLowerCase();
    if (a && a !== 'unknown') {
      if (a in ACCESS_MAP) return ACCESS_MAP[a];
      if (VALID_ACC.test(a)) return a;
    }
    return PUBLIC_HOST.test(s.host ?? '') ||
      (/^tourism=(alpine_hut|wilderness_hut)$/.test(s.host ?? '') && /bivouac|biwak|bivacc/i.test(s.name ?? ''))
      ? null
      : 'customers';
  }
  for (const [host, name, access, want] of [
    ['tourism=alpine_hut', 'Monte Rosa Hütte', null, 'customers'],
    ['tourism=alpine_hut', 'Bivouac du Dolent', null, null],
    ['shop=mall', null, null, 'customers'],
    ['amenity=parking', null, null, null],
    ['tourism=wilderness_hut', null, null, null],
    ['amenity=nightclub', null, null, 'customers'],
    ['highway=rest_area', 'Rastplatz Grauholz', null, null],
    [null, 'UBS', null, 'customers'],
    ['building=apartments', null, null, 'customers'],
    ['tourism=camp_site', 'Camping le Bivouac', null, 'customers'],
    ['tourism=alpine_hut', 'Alpinhütte Bäregg', 'restricted', 'permit'],
    ['amenity=restaurant', 'Schafräti', 'Kunde', 'customers'],
    ['amenity=restaurant', null, 'odd', 'customers'],
    ['amenity=parking', null, 'yes', null],
  ] as [string | null, string | null, string | null, string | null][])
    assert.equal(siteAccess({ host, name, access }), want, `${host} ${name} ${access}`);
  const SITE_COPY =
    'name address postcode city canton wheelchair changing_table opening_hours operator check_date address_source address_distance_m'.split(
      ' ',
    );
  const siteStats = { tagged: 0, huts: 0 };
  for (const s of sites) {
    if (items.some((i) => metres(i as LatLon, s as LatLon) <= 50)) continue;
    siteStats[s.toilets_tagged ? 'tagged' : 'huts']++;
    items.push(
      mkRec(FIELDS, s.id, s.lat, s.lon, {
        ...pick(s, SITE_COPY),
        access: siteAccess(s as any),
        paid: s.fee === 'no' ? 'free' : s.fee === 'yes' ? 'paid' : null,
        toilets_wheelchair: nn(s.toilets_wheelchair),
        sources: [`osm:${s.id}`],
        notes: [
          s.toilets_tagged
            ? 'The toilet of this place, in or by the building.'
            : 'Staffed mountain hut: a toilet for guests is assumed, it is not mapped.',
        ],
      }),
    );
  }
  const out: R[] = items.map(({ address_source, address_distance_m, atlas: _a, station: _s, osmId: _o, ...i }) => ({
    ...i,
    lat: +i.lat.toFixed(6),
    lon: +i.lon.toFixed(6),
    notes: i.notes.length ? [...new Set(i.notes)].join('; ') : null,
    ...(address_source && { address_source, address_distance_m }),
  }));
  checkBox(out as (LatLon & { id: string })[], CH_WIDE);
  assert.ok(
    out.every(
      (i) =>
        i.sources.length &&
        [null, 'free', 'paid', 'mixed'].includes(i.paid) &&
        (i.price == null || (/^(CHF|EUR) \d+\.\d\d$/.test(i.price) && i.paid !== 'free')) &&
        /^[A-Z]{2}$/.test(i.canton ?? ''),
    ),
    'output invariants',
  );
  assert.equal(
    out.length,
    osm.length +
      offRecs.length +
      netteRecs.length -
      sum(Object.values(stats.matched)) +
      siteStats.tagged +
      siteStats.huts,
    'item count',
  );
  assert.ok(
    siteStats.tagged > 500 &&
      siteStats.huts > 300 &&
      osm.length > 5000 &&
      city.length > 400 &&
      atlas.length > 500 &&
      netteRecs.length === 12 &&
      out.filter((i) => i.paid === 'mixed').length > 30,
  );
  const bytes = writeJson(OUT, {
    generated: new Date().toISOString(),
    sources: [
      srcMeta(
        'osm',
        'OpenStreetMap amenity=toilets (data/places/ch/osm-amenities.json.gz)',
        'ODbL 1.0',
        osm.length,
        'https://www.openstreetmap.org',
      ),
      ...[...new Set(offRecs.map((r) => r.id.split('/')[0]))].map((k) =>
        srcMeta(
          k,
          `${k} via data/places/ch/official-ch.json (see docs/places-data.md)`,
          officialDoc.sources.find((s) => s.key === k)?.licence ?? null,
          offRecs.filter((r) => r.id.startsWith(k + '/')).length,
        ),
      ),
      srcMeta(
        'nette',
        'Stadt Bern, Nette Toilette flyer (2018), via data/places/toilets.json',
        'public city information (facts)',
        netteRecs.length,
      ),
      srcMeta(
        'osm.site',
        'OpenStreetMap toilets=yes on a place, and staffed mountain huts (tourism=alpine_hut)',
        'ODbL 1.0',
        siteStats.tagged + siteStats.huts,
        'https://www.openstreetmap.org',
      ),
    ],
    items: out,
  });
  assert.ok(bytes < 40e6, 'file too large');
  const paidRow = (a: R[]) =>
    ['free', 'paid', 'mixed', null].map((p) => a.filter((i) => i.paid === p).length).join(' / ');
  console.log(
    `inputs: osm ${osm.length}, city ${city.length}, atlas ${atlas.length}, nette ${netteRecs.length}; matched ${JSON.stringify(stats.matched)}; ` +
      `sites +${siteStats.tagged}/+${siteStats.huts}; merged ${out.length} (${(bytes / 1e6).toFixed(2)} MB); paid ${paidRow(out)}; ` +
      `wheel ${pc(out.filter((i) => i.toilets_wheelchair).length, out.length)}; eurokey ${out.filter((i) => i.eurokey).length}`,
  );
}
