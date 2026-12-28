// Official (non-OSM) open data builders: Bern (data/places/official-places.json) and --ch (data/places/ch/official-ch.json).
// Usage: node tools/build-official.mts [--ch] [out]
import assert from 'node:assert/strict';
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import {
  BERN,
  CH_WIDE,
  atlasCsv,
  checkBox,
  feeStatus,
  get,
  gpkgXY,
  groupBy,
  inBox,
  kv,
  lv95ToWgs,
  mean,
  metres,
  pickTags,
  readCsv,
  sum,
  todayIso,
  unzip,
  words,
  writeJson,
  type LatLon,
  type R,
} from './lib.mts';

const ch = process.argv.includes('--ch'),
  OUT =
    process.argv.slice(2).find((a) => a !== '--ch') ??
    (ch ? 'data/places/ch/official-ch.json' : 'data/places/official-places.json');
const TERMS_OPEN = 'opendata.swiss terms_open (https://opendata.swiss/terms-of-use#terms_open)';
const TERMS_BY =
  'opendata.swiss terms_by: free use, source must be cited (https://opendata.swiss/terms-of-use#terms_by)';
const CC_BY = 'CC BY 4.0 (https://creativecommons.org/licenses/by/4.0/)';
type LvCheck = [lat: number, lon: number, e: number, n: number];
interface SourceRecord {
  key: string;
  name: string;
  url: string | null;
  licence: string | null;
  count: number;
  fetched_ok: boolean;
  error?: string;
}
const isBlank = (v: unknown) =>
  v == null || (typeof v === 'string' && (ch ? ['', '-', 'n.a.', 'unbekannt'] : ['', '-']).includes(v.trim()));
const pk = <T,>(...vs: T[]) => vs.find((v) => !isBlank(v)) ?? null,
  jn = (sep: string, ...vs: unknown[]) => vs.filter((v) => !isBlank(v)).join(sep) || null;
const web = (u: string | null | undefined) =>
  isBlank(u)
    ? null
    : /^https?:/.test(u!)
      ? u!.replace('https://https://', 'https://')
      : `https://${u!.trim().replace(/^www,/, 'www.')}`;
const idBy = (keys: string) => (r: R) =>
    keys
      .split('|')
      .map((k) => r[k])
      .find((v) => v != null),
  lv1 = (v: number[]) => v.map((x) => +x.toFixed(1));
const src = <T,>(
  key: string,
  name: string,
  url: string,
  licence: string,
  load: (u: string) => Promise<(T | null)[]>,
) => ({ key, run: async () => ({ name, url, licence, items: await load(url) }) });
async function arcgisPages(baseQueryUrl: string): Promise<R[]> {
  const feats: R[] = [];
  for (let off = 0; ; off += 1000) {
    const fc = await get<{ features: R[] }>(
      `${baseQueryUrl}&outFields=*&outSR=4326&f=geojson&resultOffset=${off}&resultRecordCount=1000`,
    );
    feats.push(...fc.features);
    if (fc.features.length < 1000) return feats;
  }
}
async function gpkgRows(url: string, table: string, checkSrs = false) {
  const dir = mkdtempSync(join(tmpdir(), 'gpkg-')),
    file = join(dir, 'x.gpkg');
  try {
    writeFileSync(
      file,
      unzip(await get(url, 'buf'), (n) => n.endsWith('.gpkg')),
    );
    const db = new DatabaseSync(file, { readOnly: true });
    const meta = checkSrs
      ? (db.prepare('select column_name, srs_id from gpkg_geometry_columns where table_name = ?').get(table) as R)
      : null;
    if (meta) assert.equal(meta.srs_id, 2056, `${table}: unexpected SRS ${meta.srs_id}`);
    const col: string = meta?.column_name ?? 'geometry',
      rows = db
        .prepare(`select * from "${table}"`)
        .all()
        .map((row: R) => {
          const { [col]: g, ...props } = row,
            [e, n] = gpkgXY(Buffer.from(g as Uint8Array)),
            [lon, lat] = lv95ToWgs(e, n);
          return { lat, lon, lv95: [e, n] as [number, number], props };
        });
    db.close();
    return rows;
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}
const sbbSrc = <T,>(
  id: string,
  defaultLicence: string,
  mapRow: (r: R, lat: number, lon: number, nid: string) => T | null,
  idKeys: string,
  group?: (rows: R[]) => R[],
  only?: typeof BERN,
) => ({
  key: `sbb.${id}`,
  async run() {
    const base = `https://data.sbb.ch/api/explore/v2.1/catalog/datasets/${id}`,
      getId = idBy(idKeys);
    const [meta, rows] = await Promise.all([get<R>(base), get<R[]>(`${base}/exports/json`)]);
    const seen: Record<string, number> = {},
      items: (T | null)[] = [];
    for (const r of group ? group(rows) : rows) {
      if (!r.geopos) continue;
      const [lat, lon] = r.geopos.lat < r.geopos.lon ? [r.geopos.lon, r.geopos.lat] : [r.geopos.lat, r.geopos.lon];
      if (only && !inBox({ lat, lon }, only)) continue; // Bern numbers repeated ids among its own only
      const rawId = String(getId(r) ?? (only ? null : 'x')),
        n = (seen[rawId] = (seen[rawId] ?? 0) + 1);
      items.push(mapRow(r, lat, lon, n > 1 ? `${rawId}#${n}` : rawId));
    }
    return {
      key: `sbb.${id}`,
      name: `SBB data.sbb.ch: ${meta.metas.default.title}`,
      url: `${base}/exports/json`,
      licence: meta.metas.default.license ?? defaultLicence,
      items,
    };
  },
});
async function runSources<T extends LatLon & { id: string }>(
  defs: {
    key: string;
    run: () => Promise<{ key?: string; name: string; url: string; licence: string; items: (T | null)[] }>;
  }[],
  box: { S: number; W: number; N: number; E: number },
  lvCheck: LvCheck[],
) {
  const sources: SourceRecord[] = [],
    items: T[] = [];
  for (const s of defs) {
    try {
      const r = await s.run(),
        ok = r.items.filter(Boolean) as T[],
        key = r.key ?? s.key;
      sources.push({ key, name: r.name, url: r.url, licence: r.licence, count: ok.length, fetched_ok: true });
      items.push(...ok);
      console.log(`${key}: ${ok.length}`);
    } catch (e) {
      const error = (e as Error).message;
      sources.push({ key: s.key, name: s.key, url: null, licence: null, count: 0, fetched_ok: false, error });
      console.error(`FAILED ${s.key}: ${error}`);
    }
  }
  checkBox(items, box);
  const worst = lvCheck.length
    ? Math.max(
        ...lvCheck.map(([lat, lon, e, n]) => {
          const [lo, la] = lv95ToWgs(e, n);
          return metres({ lat, lon }, { lat: la, lon: lo });
        }),
      )
    : Infinity;
  assert(lvCheck.length > 100 && worst < 5, `LV95 check: ${lvCheck.length} pts, worst ${worst} m`);
  return { sources, items, worst, ok: sources.filter((s) => s.fetched_ok).length };
}
const SBB_COMMON: [string, string, string, (r: R) => R, (r: R) => R][] = [
  [
    'wifistation',
    'bpuic',
    'wifi',
    (r) => ({ name: `SBB Wifi@Station ${r.standort}` }),
    (r) => ({ name: `SBB Wifi@Station ${r.standort}` }),
  ],
  [
    'billetautomat',
    'id_automat',
    'ticket_machine',
    (r) => ({ name: `Billetautomat ${r.bps_name}`, description: jn('; ', r.typ_text, r.eigentumer, r.sprache) }),
    (r) => ({ name: `Billetautomat ${r.bps_name}` }),
  ],
  [
    'haltestelle-wartehallen',
    'globalid|sloid',
    'waiting_room',
    (r) => ({
      name: jn(' ', r.gebaudename, r.bezeichnung_offiziell),
      address: jn(', ', r.strasse, jn(' ', r.plz, r.ort)),
      description: jn('; ', r.gebaudetyp, r.status),
    }),
    (r) => ({
      name: jn(' ', r.gebaudename, r.bezeichnung_offiziell),
      address: r.strasse,
      postcode: r.plz,
      city: r.ort,
    }),
  ],
];
if (ch) await swiss();
else await bern();
async function bern() {
  const flags = (r: R, labels: Record<string, string>) =>
    Object.entries(labels)
      .map(([k, l]) => `${l}: ${r[k] === 1 ? 'Ja' : r[k] === 0 ? 'Nein' : null}`)
      .join('; ');
  const addr = (r: R) => jn(', ', r.adresse ?? r.lokalisat, jn(' ', r.plz, r.ortschaft));
  const item = (source: string, id: string | number | null, lat: number, lon: number, f: R) => ({
    id: `${source}/${id}`,
    source,
    lat: +lat.toFixed(7),
    lon: +lon.toFixed(7),
    category: f.category as string,
    name: (f.name ?? null) as string | null,
    ...pickTags(f, 'address opening_hours phone website email description'),
    wheelchair_or_accessibility: f.access ?? null,
    geometry_type: f.geometry_type ?? 'Point',
    props: f.props as R,
  });
  const xyOf = (g: { coordinates: any }, c: number[] = g.coordinates.flat(Infinity)) =>
    [c.filter((_, i) => !(i & 1)), c.filter((_, i) => i & 1)] as const;
  function center(g: { type: string; coordinates: any }): [number, number] {
    const rings: number[][][] =
      g.type === 'Polygon' ? [g.coordinates[0]] : g.type === 'MultiPolygon' ? g.coordinates.map((p: any) => p[0]) : [];
    let a = 0,
      cx = 0,
      cy = 0;
    for (const r of rings)
      for (let i = 0; i + 1 < r.length; i++) {
        const [x0, y0] = r[i],
          [x1, y1] = r[i + 1],
          k = x0 * y1 - x1 * y0;
        [a, cx, cy] = [a + k, cx + (x0 + x1) * k, cy + (y0 + y1) * k];
      }
    if (a) return [cx / (3 * a), cy / (3 * a)];
    const [xs, ys] = xyOf(g);
    return [mean(xs), mean(ys)];
  }
  const bboxOf = (g: { coordinates: any }, [xs, ys] = xyOf(g)) => [
    Math.min(...xs),
    Math.min(...ys),
    Math.max(...xs),
    Math.max(...ys),
  ];
  const CITY = [
    'Sportanlagen:sports Spielplaetze:playground Schwimmbaeder:swimming_pool Kunsteisbahnen:ice_rink Touristeninformation:tourist_info Quartierangebote:community_centre',
    'Maerkte:market Velopumpenstandorte:bicycle_pump Velomiete:bicycle_rental Schlauchautomate:bicycle_tube_vending Parkanlagen:1:park Kindertagesstaetten:childcare',
    'Infostaende_und_Kastanienkioske:info_stand_kiosk Abfallsammelstellen:recycling OekoInfoMobil:recycling_mobile Akustische_Uebergangssignale:acoustic_crossing_signal',
    'Taktil_visuelle_Markierungen:1:tactile_paving Haltestellen:transit_stop Bahnhoefe:railway_station Parkplaetze_oeffentlich:5:disabled_parking',
    'Parkplaetze_oeffentlich:4:bicycle_station Parkplaetze_oeffentlich:3:bicycle_parking Parkplaetze_oeffentlich:2:taxi Parkplaetze_oeffentlich:6:car_sharing',
    'Parkplaetze_oeffentlich:7:ev_parking Parkhaeuser:parking_garage Stadtverwaltungen:city_office Kantonsverwaltungen:cantonal_office Bundesverwaltungen:federal_office',
    'Stimmlokale:polling_station Kindesschutz:child_protection Kinderangebote:children_services Jugendangebote:youth_services Kindergaerten:kindergarten',
    'Volksschulen:school Mittelschulen:secondary_school Berufsschulen:vocational_school Hochschulen:university Sehenswuerdigkeiten:attraction',
    'Kunst_im_oeffentlichen_Raum:public_art Messegelaende:exhibition_centre Friedhoefe:1:cemetery Krematorium:crematorium Familiengaerten:1:allotments',
  ]
    .join(' ')
    .split(' ')
    .map(
      (s) =>
        (s.split(':').length === 3 ? s.split(':') : [s.split(':')[0], '0', s.split(':')[1]]) as [
          string,
          string,
          string,
        ],
    );
  const HOURS = /\b\d{1,2}[.:]\d{2}\s*(-|–|bis)\s*\d{1,2}[.:]?\d{0,2}|\b(Mo|Di|Mi|Do|Fr|Sa|So)[a-z]*\b.*\d/,
    lvCheck: LvCheck[] = [];
  async function city(svc: string, layer: number, category: string) {
    const base = `https://map.bern.ch/arcgis/rest/services/Geoportal/${svc}/MapServer/${layer}`;
    const meta = await get<{ name: string; copyrightText?: string }>(`${base}?f=json`),
      key = `stadtbern.${meta.name}`,
      items = [];
    const q = `${base}/query?where=1%3D1&geometry=${BERN.W},${BERN.S},${BERN.E},${BERN.N}&geometryType=esriGeometryEnvelope&inSR=4326&spatialRel=esriSpatialRelIntersects`;
    for (const f of await arcgisPages(q)) {
      if (!f.geometry) continue;
      const p: R = f.properties,
        lp = Object.fromEntries(Object.entries(p).map(([k, v]) => [k.toLowerCase(), v]));
      const g = (k: string) => lp[k],
        pks = (...ks: string[]) => pk(...ks.map(g)),
        [lon, lat] = center(f.geometry);
      if (!inBox({ lat, lon }, BERN)) continue;
      const h = pks('h_coord', 'hkoord'),
        v = pks('v_coord', 'vkoord');
      if (f.geometry.type === 'Point' && h > 2e6) lvCheck.push([lat, lon, h, v]);
      const numName = g('nummer') != null ? `${meta.name.replace(/_/g, ' ')} ${g('nummer')}` : null;
      const divH = ['divattr1', 'divattr2', 'divattr3', 'divattr4']
        .map(g)
        .find((x) => typeof x === 'string' && HOURS.test(x));
      items.push(
        item(key, pk(g('objectid'), f.id), lat, lon, {
          category,
          name: pk(
            pks('punktname', 'name', 'name_grundflaeche', 'werktitel', 'gebaeudename'),
            numName,
            pks('art_beschrieb', 'rubrik_desc'),
          ),
          address: jn(', ', jn(' ', g('strasse'), g('hausnummer')), jn(' ', g('plz'), g('ort'))),
          opening_hours: pk(g('haltezeiten'), divH),
          access: jn('; ', g('zugang_hindernisfrei_desc'), g('zugang_bemerkung')),
          phone: pk(g('telefon')),
          email: pk(g('email')),
          website: pks('url', 'url1', 'spaziergang_url'),
          description: pks('beschrieb', 'kurztext', 'material', 'art_beschrieb', 'flaeche_art_beschrieb'),
          geometry_type: f.geometry.type,
          props: f.geometry.type === 'Point' ? p : { ...p, geometry_bbox: bboxOf(f.geometry) },
        }),
      );
    }
    return {
      key,
      name: `Stadt Bern geoportal: ${svc}${layer ? ` / ${meta.name}` : ''}`,
      url: `${base}/query`,
      licence: `${TERMS_OPEN}; © ${meta.copyrightText || 'Geodaten Stadt Bern'}`,
      items,
    };
  }
  const groupMobiliar = (rows: R[]) =>
    [...groupBy(rows, (r) => String(r.bpuic)).values()].map((rs) => ({
      bpuic: rs[0].bpuic,
      bezeichnung_offiziell: rs[0].bezeichnung_offiziell,
      geopos: rs[0].geopos,
      rows: rs,
      inventory: Object.fromEntries(
        [...groupBy(rs, (r) => String(r.bezeichnung))].map(([k, v]) => [k, sum(v.map((r) => r.flame2 ?? 0))]),
      ),
    }));
  const ilv = (t: string, category: string, labels: Record<string, string>): [string, string, string, (r: R) => R] => [
    'ILV',
    t,
    `Kanton Bern Leistungserbringung Alter und Behinderung (ILV / ${t})`,
    (r) => ({
      category,
      name: r.iname,
      address: addr(r),
      phone: r.telefon,
      email: r.email,
      website: web(r.url),
      description: jn('; ', r.trname && `Träger: ${r.trname}`, flags(r, labels)),
    }),
  ];
  const CANTON_BERN: [string, string, string, (r: R) => R][] = [
    [
      'AEDSTO',
      'aedsto_aedsto_vw',
      'Kanton Bern AED-Standorte (AEDSTO)',
      (r) => ({
        category: 'aed',
        name: r.titel,
        address: addr(r),
        phone: r.telefon,
        description: r.beschreib,
        opening_hours: jn(': ', r.zugzeit, r.zugang),
      }),
    ],
    [
      'SPITAL',
      'spital_spitklin_vw',
      'Kanton Bern Spitäler und Kliniken (SPITAL)',
      (r) => ({
        category: 'hospital',
        name: pk(r.bez_sto, r.bez_firma),
        address: addr(r),
        website: web(r.url),
        description: jn(
          '; ',
          r.bez_firma,
          flags(r, {
            akut: 'Akutspital',
            geburt: 'Geburtshilfe',
            psychklin: 'Psychiatrische Klinik',
            rehaklin: 'Rehaklinik',
          }),
        ),
      }),
    ],
    ilv('ilv_stoalter_vw', 'elderly_care', {
      altersheim: 'Alters-/Pflegeheim',
      tagestbeta: 'Tagesstätte',
      wohnmitdl: 'Wohnen mit Dienstleistungen',
    }),
    ilv('ilv_stoerwb_vw', 'disability_services', {
      tagstemb: 'Tagesstätte',
      werkstemb: 'Werkstätte',
      wheimemb: 'Wohnheim',
    }),
  ];
  const SBB_BERN: [string, string, string, (r: R) => R, ((rows: R[]) => R[])?][] = [
    ...SBB_COMMON.map(([id, k, cat, f]): [string, string, string, (r: R) => R] => [id, k, cat, f]),
    [
      'billetentwerter',
      'ipid',
      'ticket_validator',
      (r) => ({ name: `Billetentwerter ${r.bps_name}`, description: jn('; ', r.befestigungsart, r.bemerkung) }),
    ],
    [
      'sektortafel',
      'fid',
      'platform_sector_sign',
      (r) => ({
        description: r.montage_an,
        name: `${r.bps_name} Gleis ${r.kundengleisnummer ?? '?'} Sektor ${jn('/', r.sektor_vorderseite, r.sektor_ruckseiter)}`,
      }),
    ],
    [
      '12093_lautsprecher-akkustikbox',
      'uuid',
      'acoustic_info_box',
      (r) => ({ name: `${r.typ_auswahl} ${r.bps_name}`, description: jn('; ', r.montage_an, r.bemerkung) }),
    ],
    [
      'haltestelle-visuell-taktile-sicherheitslinie',
      'sloid|bpuic',
      'tactile_safety_line',
      (r) => ({
        name: r.bezeichnung_offiziell,
        description: r.bemerkungen,
        access: `visuell-taktile Sicherheitslinie (Stand 01.01.2018): ${r.tsli_am_01_01_2018}`,
      }),
    ],
    [
      'mobiliar-im-bahnhof',
      'bpuic',
      'station_inventory',
      (r) => ({
        name: `${r.bezeichnung_offiziell} (SBB station furniture)`,
        description: Object.entries(r.inventory as Record<string, number>)
          .map(([k, v]) => `${k}: ${v}`)
          .join('; '),
      }),
      groupMobiliar,
    ],
  ];
  const { sources, items, worst, ok } = await runSources(
    [
      ...CITY.map(([svc, l, cat]) => ({ key: `stadtbern.${svc}/${l}`, run: () => city(svc, +l, cat) })),
      ...CANTON_BERN.map(([code, table, name, map]) =>
        src(
          `kantonbern.${table.replace(/_vw$/, '')}`,
          name,
          `https://geofiles.be.ch/geoportal/pub/download/${code}/${code.toLowerCase()}.gpkg.zip`,
          `${TERMS_OPEN}; terms_of_use_de.pdf inside the zip`,
          async (u) =>
            (await gpkgRows(u, `geodb.${table}`))
              .filter((r) => inBox(r, BERN))
              .map(({ lat, lon, lv95, props }) => {
                if (props.lat_deg) lvCheck.push([props.lat_deg, props.long_deg, ...lv95]);
                return item(`kantonbern.${table.replace(/_vw$/, '')}`, props.objectid, lat, lon, {
                  ...map(props),
                  props: { ...props, lv95 },
                });
              }),
        ),
      ),
      ...SBB_BERN.map(([id, idKeys, category, f, group]) =>
        sbbSrc(
          id,
          'not stated on dataset (portal licence https://data.sbb.ch/page/licence)',
          (r, lat, lon, nid) => item(`sbb.${id}`, nid, lat, lon, { category, ...f(r), props: r }),
          idKeys,
          group,
          BERN,
        ),
      ),
      src(
        'velospot',
        'Velospot (ex-PubliBike) GBFS 3.0 via MobiData BW',
        'https://api.mobidata-bw.de/sharing/gbfs/v3/velospot_ch/gbfs',
        'not stated in the feed (system_information has no license_url)',
        async () => {
          const base = 'https://api.mobidata-bw.de/sharing/gbfs/v3/velospot_ch';
          const [info, status] = await Promise.all([
            get<R>(`${base}/station_information`),
            get<R>(`${base}/station_status`),
          ]);
          const st = new Map((status.data.stations as R[]).map((s) => [s.station_id, s]));
          return (info.data.stations as R[])
            .filter((s) => inBox(s as LatLon, BERN))
            .map((s) => {
              const title: string | undefined = s.name?.[0]?.text;
              return item('velospot', s.station_id, s.lat, s.lon, {
                category: 'bike_share',
                name: title?.replace(/^Open from \S+ to \S+ - /, ''),
                opening_hours:
                  title
                    ?.match(/^Open from (\S+) to (\S+) - /)
                    ?.slice(1)
                    .join('-') ?? null,
                address: jn(', ', s.address, s.post_code),
                website: s.rental_uris?.web,
                description: jn(
                  '; ',
                  s.capacity != null && `capacity ${s.capacity}`,
                  s.is_virtual_station && 'virtual station (no dock)',
                ),
                props: {
                  ...s,
                  status_snapshot: st.get(s.station_id) ?? null,
                  status_last_updated: status.last_updated,
                },
              });
            });
        },
      ),
    ],
    BERN,
    lvCheck,
  );
  const bhf = items.find((i) => i.source === 'stadtbern.Bahnhof' && i.name === 'Bern');
  if (bhf) assert(metres(bhf, { lat: 46.949, lon: 7.4392 }) < 150, 'Bern Bahnhof position');
  writeJson(OUT, { generated: new Date().toISOString(), sources, items });
  console.log(
    `wrote ${OUT}: ${items.length} items from ${ok}/${sources.length} sources; LV95 worst ${worst.toFixed(2)} m`,
  );
}
async function swiss() {
  const TODAY = todayIso();
  const clean = (v: unknown) =>
    isBlank(v)
      ? null
      : String(v)
          .replace(/<br\s*\/?>/gi, '; ')
          .replace(/<[^>]+>/g, '')
          .replace(/\s+/g, ' ')
          .trim() || null;
  const plzOrt = (s: unknown, m = clean(s)?.match(/(?:^|[\s,])(\d{4})\s+([^\d,]+)$/)) =>
    m ? { postcode: m[1], city: m[2].trim() } : {};
  const PRICE =
    /(?:CHF|SFr\.?|Fr\.)\s*\d+(?:[.,]\d+)?(?:\.?[-–]+)?|\d+(?:[.,]\d+)?\s*(?:CHF|Fr\.|Rp\.?|Franken)(?!\w)/i;
  const feeOf = (raw: unknown, t = clean(raw)) =>
    t
      ? { fee: t, paid: feeStatus(t) as 'free' | 'paid' | null, price: t.match(PRICE)?.[0] ?? null }
      : { fee: null, paid: null as 'free' | 'paid' | null, price: null };
  for (const [s, paid, price] of [
    ['Gebührenfrei', 'free', null],
    ['Fr. 1.-, Eurokey Gratis', 'paid'],
    ['Gebühr Fr. 1.--. Pissoir gratis.', 'paid'],
    [
      'Rollstuhlgängiges-WC Fr. 1.--, Eurokey oder Kreditkartenzahlung möglich, Multifunktions-WC kostenlos benutzbar',
      'free',
      'Fr. 1.--',
    ],
    ['Behinderten- und Familienmodul 1 Franken', 'paid', '1 Franken'],
    ['kostenpflichtig', 'paid'],
    ['Gratuit de 8h à 20h, payant de 20h à 8h', 'free'],
    ['CHF 0.50', 'paid', 'CHF 0.50'],
    [null, null, null],
  ] as [string | null, string | null, (string | null)?][]) {
    const f = feeOf(s);
    assert.equal(f.paid, paid, String(s));
    if (price !== undefined) assert.equal(f.price, price, String(s));
  }
  assert.deepEqual(plzOrt('26 route de chêne 1207 genève'), { postcode: '1207', city: 'genève' });
  const PRIVATE = words(
    'editor vorname name mobile ccmail name_verantw_person vorname_verantw_person CODE_DEBLOQUAGE_BOITIER',
    'TYPE_DEBLOQUAGE_BOITIER TELEPHONE_CONTACT TELEPHONE_ENTREPRISE telefon_aed',
  );
  const DROP_KEYS = words('geo_shape geometry geo_point_2d geopos gx_media_links'),
    YN = kv('yes:yes|limited:limited|no:no'),
    WC = kv('YES:yes|NO:no|PARTIALLY:limited');
  const trim = (p: R, keepName = false) =>
    Object.fromEntries(
      Object.entries(p)
        .filter(([k, v]) => !((PRIVATE.has(k) && !(keepName && k === 'name')) || isBlank(v) || DROP_KEYS.has(k)))
        .map(([k, v]) => [k, typeof v === 'string' && v.length > 300 ? `${v.slice(0, 300)}…` : v]),
    );
  const lvCheck: LvCheck[] = [];
  let dropped = 0;
  function item(source: string, nativeId: string | number, lat: number | undefined, lon: number | undefined, f: R) {
    if (!Number.isFinite(lat) || !Number.isFinite(lon) || !inBox({ lat: lat!, lon: lon! }, CH_WIDE)) {
      dropped++;
      return null;
    }
    const { fee, paid, price } =
        f.category === 'toilets' || f.category === 'shower'
          ? feeOf(f.fee)
          : { fee: clean(f.fee), paid: null, price: null },
      pc = plzOrt(f.address);
    return {
      id: `${source}/${nativeId}`,
      source,
      category: f.category as string,
      lat: +lat!.toFixed(6),
      lon: +lon!.toFixed(6),
      name: clean(f.name),
      address: clean(f.address),
      postcode: f.postcode != null ? String(f.postcode) : (pc.postcode ?? null),
      city: clean(f.city) ?? pc.city ?? null,
      canton: (f.canton ?? null) as string | null,
      opening_hours: clean(f.opening_hours),
      fee,
      paid,
      price,
      wheelchair: YN[f.wheelchair] ?? null,
      phone: clean(f.phone),
      website: web(f.website),
      props: f.props as R,
    };
  }
  type ChItem = NonNullable<ReturnType<typeof item>>;
  const ll = (r: R): { lat?: number; lon?: number } => r.geo_point_2d ?? r.koordinaten ?? {};
  const zhSrc = (key: string, svc: string, layers: string[], name: string, idKey: string, map: (p: R) => R | null) =>
    src<ChItem>(key, name, `https://www.ogd.stadt-zuerich.ch/wfs/geoportal/${svc}`, TERMS_OPEN, async (u) =>
      (
        await Promise.all(
          layers.map(async (l) =>
            (
              await get<{ features: R[] }>(
                `${u}?service=WFS&version=1.1.0&request=GetFeature&outputFormat=GeoJSON&srsName=EPSG:4326&typename=${l}`,
              )
            ).features.filter((f) => f.geometry),
          ),
        )
      )
        .flat()
        .map(({ geometry: g, properties: p }) => {
          const f = map(p);
          return f && item(key, p[idKey], g.coordinates[1], g.coordinates[0], { city: 'Zürich', canton: 'ZH', ...f });
        }),
    );
  const SITG: [string, string, string, string, (p: R) => R][] = [
    [
      'VDG_WC_PUBLIC',
      'ge.wc',
      'Ville de Genève: WC publics (SITG)',
      'toilets',
      (p) => ({
        name: p.INTITULE,
        address: p.ADRESSE,
        city: 'Genève',
        fee: /gratuit|payant/i.test(p.REMARQUES ?? '') ? p.REMARQUES : null,
        opening_hours: jn('; ', p.OUVERTURE, /ouvert|h\b|\dh/i.test(p.REMARQUES ?? '') ? p.REMARQUES : null),
        wheelchair: /Handicap/.test(p.USAGER ?? '') ? 'yes' : p.USAGER ? 'no' : null,
      }),
    ],
    [
      'DEAS_144_DEFIBRILLATEURS',
      'ge.aed',
      'Canton de Genève: Défibrillateurs en libre accès (SITG)',
      'aed',
      (p) => ({
        name: jn(' – ', p.TYPE_DE_LIEU, p.POSITION),
        address: p.ADRESSE,
        opening_hours: p.H24 === 'OUI' ? '24/7' : p.HORAIRE,
      }),
    ],
    [
      'GEO_SANTE_VACCINATION_PHARM',
      'ge.pharmacies',
      'Canton de Genève: Lieux de vaccination (pharmacies) (SITG)',
      'pharmacy',
      (p) => ({ name: p.NOM_SITE, address: p.ADRESSE, phone: p.CONTACT?.replace(/^Tel\s*:\s*/i, '') }),
    ],
    [
      'GEO_POSTE_PT',
      'ge.poste',
      'Canton de Genève: Offices postaux (SITG)',
      'post_office',
      (p) => ({ name: p.DESCRIPTION1, postcode: p.NO_POSTAL, city: p.NOM, website: p.LIEN_WWW }),
    ],
  ];
  type OdsDef = [
    string,
    string,
    string,
    string,
    string | ((r: R, i: number) => string | number),
    (r: R) => R,
    { lic?: string; filter?: (r: R) => boolean; keepName?: boolean }?,
  ];
  const ODS: OdsDef[] = [
    [
      'bs.wc',
      'data.bs.ch',
      '100031',
      'Kanton Basel-Stadt: Sanitäre Anlagen (public toilets, pissoirs, showers)',
      'id',
      (r) => ({
        category: r.typ === 'Dusche' ? 'shower' : 'toilets',
        name: r.bezeichnung,
        address: r.strasse,
        postcode: r.plz,
        city: r.ort,
        canton: 'BS',
        fee: r.gebuehr,
        website: r.link,
        opening_hours: r.status === 'saisonal geschlossen' ? 'saisonal geschlossen' : null,
        wheelchair: r.typ === 'rollstuhlgängig' ? 'yes' : /nicht rollstuhlgängig|Pissoir/.test(r.typ) ? 'no' : null,
      }),
      { filter: (r) => r.status !== 'geschlossen' },
    ],
    [
      'sg.wc',
      'daten.stadt.sg.ch',
      'points-of-interest-',
      'Stadt St.Gallen: Points of Interest, category Öffentliche WC',
      (_, i) => `${i + 1}`,
      (r) => ({
        category: 'toilets',
        name: r.bezeichnun,
        address: r.adresse,
        postcode: r.plz,
        city: r.ort ?? 'St.Gallen',
        canton: 'SG',
        opening_hours: r.oeffnungsz,
        fee: /gebühr|kosten|gratis|fr\./i.test(r.informatio ?? '') ? r.informatio : null,
        phone: r.telefon,
      }),
      { filter: (r) => r.kategorie === 'Öffentliche WC' },
    ],
    [
      'sg.brunnen',
      'daten.stadt.sg.ch',
      'brunnenkataster',
      'Stadt St.Gallen: Brunnenkataster',
      (r) => r.name.split(',')[0].trim(),
      (r) => ({
        category: r.trinkwasse === 'Ja' ? 'drinking_water' : 'fountain',
        name: r.name,
        city: 'St.Gallen',
        canton: 'SG',
      }),
      { keepName: true },
    ],
    [
      'bs.aed',
      'data.bs.ch',
      '100019',
      'Kanton Basel-Stadt: Defibrillatoren',
      'id',
      (r) => ({
        category: 'aed',
        name: r.standort,
        address: jn(' ', r.strasse, r.hausnummer),
        postcode: r.plz,
        city: r.ort,
        canton: r.kanton ?? 'BS',
        opening_hours: r.verfuegbarkeit,
      }),
    ],
    [
      'bl.apotheken',
      'data.bl.ch',
      '10320',
      'Kanton Basel-Landschaft: Apotheken mit Betriebsbewilligung',
      'gln_betrieb',
      (r) => ({
        category: 'pharmacy',
        name: r.betriebsname,
        address: jn(' ', r.strasse, r.hausnummer),
        postcode: r.plz,
        city: r.ort,
        canton: 'BL',
      }),
      { lic: TERMS_BY },
    ],
  ];
  const { sources, items, worst, ok } = await runSources<ChItem>(
    [
      src(
        'atlas.toilet',
        'ATLAS toilets (BAV/SBB) joined to ATLAS service points, valid today',
        'https://opentransportdata.swiss/de/dataset/toilet-v2',
        'opentransportdata.swiss terms of use (free, attribution)',
        async () => {
          const valid = (r: R) => r.validFrom <= TODAY && r.validTo >= TODAY;
          const sp = new Map(
            readCsv(await atlasCsv('service-point.csv'))
              .filter(valid)
              .map((r) => [r.sloid, r]),
          );
          for (const p of [...sp.values()].filter((p) => p.isoCountryCode === 'CH' && p.lv95East).slice(0, 2000)) {
            lvCheck.push([+p.wgs84North, +p.wgs84East, +p.lv95East, +p.lv95North]);
          }
          return readCsv(await atlasCsv('actual-date-toilet.csv'))
            .filter((r) => valid(r) && !/keine? (toilette|wc)/i.test(r.additionalInformation))
            .map((r) => {
              const p = sp.get(r.parentSloidServicePoint);
              return p
                ? item('atlas.toilet', r.sloid, +p.wgs84North, +p.wgs84East, {
                    category: 'toilets',
                    name: `${p.designationOfficial} – ${r.designation}`,
                    city: pk(p.localityName, p.municipalityName),
                    canton: pk(p.cantonAbbreviation),
                    wheelchair: WC[r.wheelchairToilet],
                    props: trim({
                      ...r,
                      operator: p.businessOrganisationDescriptionDe,
                      position_note: 'station centre, ATLAS has no toilet coordinates',
                    }),
                  })
                : null;
            });
        },
      ),
      zhSrc(
        'zh.zueriwc',
        'Zueri_WC',
        ['poi_zueriwc_view', 'poi_zueriwc_rs_view', 'poi_zueriwc_mobil_view', 'poi_zueriwc_mobil_rs_view'],
        'Stadt Zürich: Züri WC (fixed and mobile public toilets)',
        'poi_id',
        (p) => ({
          category: 'toilets',
          name: jn(' – ', p.name, p.namenzus),
          address: p.adresse,
          postcode: p.plz,
          city: p.ort ?? 'Zürich',
          phone: p.tel,
          website: p.www,
          opening_hours: pk(p.oeffnungsz, p.bemerkung),
          fee: pk(p.gebuehren, /gebühr|kostenlos|fr\.\s*\d/i.test(p.bemerkung ?? '') ? p.bemerkung : null),
          wheelchair: /nicht rollstuhlgängig/.test(p.kategorie)
            ? 'no'
            : /\(rollstuhlgängig\)/.test(p.kategorie)
              ? /erschwert/i.test(p.bemerkung ?? '')
                ? 'limited'
                : 'yes'
              : null,
          props: trim(Object.fromEntries(Object.entries(p).filter(([k]) => !k.startsWith('oeffnungszeiten_')))),
        }),
      ),
      zhSrc(
        'zh.brunnen',
        'Brunnen',
        ['wvz_brunnen'],
        'Stadt Zürich Wasserversorgung: Brunnen (public, non-private fountains)',
        'objectid',
        (p) =>
          p.art === 'privat'
            ? null
            : {
                category: /Züriwasser|Quellwasser/.test(p.wasserart) ? 'drinking_water' : 'fountain',
                name: jn(' – ', p.standort, p.ortsbezeichnung) ?? `Brunnen ${p.brunnennummer}`,
                opening_hours: p.abgestellt === 'ja' ? `abgestellt (${p.grund_abstellung ?? '?'})` : null,
                props: trim(Object.fromEntries(Object.entries(p).filter(([k]) => k !== 'foto'))),
              },
      ),
      ...ODS.map(([key, host, ds, name, idOf, map, o = {}]) =>
        src(key, name, `https://${host}/explore/dataset/${ds}/`, o.lic ?? CC_BY, async () => {
          const rows = await get<R[]>(`https://${host}/api/v2/catalog/datasets/${ds}/exports/json`);
          return (o.filter ? rows.filter(o.filter) : rows).map((r, i) =>
            item(key, typeof idOf === 'string' ? r[idOf] : idOf(r, i), ll(r).lat, ll(r).lon, {
              ...map(r),
              props: trim(r, o.keepName),
            }),
          );
        }),
      ),
      ...SITG.map(([svc, key, name, category, map]) =>
        src(key, name, `https://vector.sitg.ge.ch/arcgis/rest/services/${svc}/MapServer/0`, TERMS_OPEN, async (u) =>
          (await arcgisPages(`${u}/query?where=1%3D1`))
            .filter((f) => f.geometry)
            .map(({ geometry: g, properties: p }) =>
              item(key, p.ID_LOM ?? p.OBJECTID, g.coordinates[1], g.coordinates[0], {
                category,
                canton: 'GE',
                ...map(p),
                props: trim(p),
              }),
            ),
        ),
      ),
      ...SBB_COMMON.map(([id, idKeys, category, , f]) =>
        sbbSrc(
          id,
          'https://data.sbb.ch/page/licence',
          (r, lat, lon, nid) => item(`sbb.${id}`, nid, lat, lon, { category, ...f(r), props: trim(r) }),
          idKeys,
        ),
      ),
      src(
        'lu.wc',
        'Stadt Luzern: WC-Anlagen (in Betrieb; incl. Nette Toilette)',
        'https://map.stadtluzern.ch/ogd/ogddownload/gis/toilette/toilette/toilette_gpkg.zip',
        TERMS_OPEN,
        async (u) =>
          (await gpkgRows(u, 'TOILETTE', true))
            .filter((r) => r.props.IN_BETRIEB === 1)
            .map(({ lat, lon, lv95, props: p }) =>
              item('lu.wc', p.GlobalID.replace(/[{}]/g, ''), lat, lon, {
                category: 'toilets',
                name: p.NAME,
                postcode: p.PLZ,
                city: 'Luzern',
                canton: 'LU',
                wheelchair: p.HINDERNISFREI === 1 ? 'yes' : p.HINDERNISFREI === 0 ? 'no' : null,
                props: trim({ ...p, lv95: lv1(lv95) }),
              }),
            ),
      ),
      src(
        'zg.stadtmobiliar',
        'Stadt Zug: Stadtmobiliar (WC-Anlagen, Wasserzapfstellen und Brunnen)',
        'https://data.zg.ch/store/13/resource/105',
        TERMS_BY,
        async (u) => {
          const CAT = kv('WC-Anlagen:toilets|Wasserzapfstellen und Brunnen:fountain');
          return (await get<{ features: R[] }>(u)).features
            .filter((f) => CAT[f.properties.kategorie])
            .map(({ geometry: g, properties: p }) =>
              item('zg.stadtmobiliar', p.id, g.coordinates[1], g.coordinates[0], {
                category: CAT[p.kategorie],
                city: 'Zug',
                canton: 'ZG',
                props: trim(p),
                name: `${p.kategorie === 'WC-Anlagen' ? 'WC-Anlage' : 'Wasserzapfstelle/Brunnen'} ${p.invnummer}`,
              }),
            );
        },
      ),
      src(
        'biel.brunnen',
        'Stadt Biel/Bienne: Brunnen / Fontaines (potable + gourde flags)',
        'https://sig.biel-bienne.ch/datastore/E322_Brunnen-Fontaines/e322_brunnen.json',
        TERMS_OPEN,
        async (u) =>
          (await get<{ brunnen: { features: R[] } }>(u)).brunnen.features.map(({ geometry: g, properties: p }) => {
            const [lon, lat] = lv95ToWgs(g.coordinates[0], g.coordinates[1]);
            return item('biel.brunnen', p.ident, lat, lon, {
              category: p.potable === 1 ? 'drinking_water' : 'fountain',
              name: p.remarque ?? `Brunnen ${p.ident}`,
              city: 'Biel/Bienne',
              canton: 'BE',
              props: trim({ ...p, lv95: lv1(g.coordinates) }),
            });
          }),
      ),
      src(
        'kantonbern.aed',
        'Kanton Bern: AED-Standorte (AEDSTO), whole canton',
        'https://geofiles.be.ch/geoportal/pub/download/AEDSTO/aedsto.gpkg.zip',
        TERMS_OPEN,
        async (u) => {
          const rows = await gpkgRows(u, 'geodb.aedsto_aedsto_vw', true);
          for (const r of rows.slice(0, 500))
            if (r.props.lat_deg)
              lvCheck.push([r.props.lat_deg, r.props.long_deg, ...(lv1(r.lv95) as [number, number])]);
          return rows.map(({ lat, lon, lv95, props: p }) =>
            item('kantonbern.aed', p.sto_id ?? p.objectid, lat, lon, {
              category: 'aed',
              name: p.titel,
              address: p.adresse,
              postcode: p.plz,
              city: p.ortschaft,
              canton: 'BE',
              opening_hours: jn(': ', p.zugzeit, p.zugang),
              props: trim({ ...p, telefon: null, lv95: lv1(lv95) }),
            }),
          );
        },
      ),
    ],
    CH_WIDE,
    lvCheck,
  );
  for (const i of items)
    assert(
      i.paid === null || ((i.category === 'toilets' || i.category === 'shower') && ['free', 'paid'].includes(i.paid)),
      `invalid item ${i.id}`,
    );
  mkdirSync(dirname(OUT), { recursive: true });
  const mb = writeJson(OUT, { generated: new Date().toISOString(), sources, items }) / 1e6;
  assert(mb < 40, `${OUT} is ${mb.toFixed(1)} MB: split per category`);
  console.log(`categories: ${[...groupBy(items, (i) => i.category)].map(([k, v]) => `${k} ${v.length}`).join(', ')}`);
  for (const [s, v] of groupBy(
    items.filter((i) => i.category === 'toilets' || i.category === 'shower'),
    (i) => i.source,
  )) {
    const cnt = (p: string | null) => v.filter((i) => i.paid === p).length;
    console.log(`paid ${s}: free ${cnt('free')}, paid ${cnt('paid')}, unknown ${cnt(null)}`);
  }
  console.log(
    `wrote ${OUT}: ${items.length} items (${mb.toFixed(2)} MB) from ${ok}/${sources.length} sources; dropped ${dropped}; LV95 worst ${worst.toFixed(2)} m`,
  );
}
